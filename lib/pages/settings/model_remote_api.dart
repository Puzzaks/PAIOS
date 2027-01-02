import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:m3x_ui/m3x_ui.dart' show SliverPageScaffold;
import 'package:provider/provider.dart';

import '../../engine.dart';
import '../../services/remote_openai_service.dart';
import '../support/elements.dart';

/// Configuration page for Remote OpenAI-compatible (BYOK) provider profiles, presets, and model selection.
class RemoteApiModelSettingsPage extends StatefulWidget {
  final bool embedded;

  const RemoteApiModelSettingsPage({super.key, this.embedded = false});

  @override
  State<RemoteApiModelSettingsPage> createState() =>
      _RemoteApiModelSettingsPageState();
}

class _RemoteApiModelSettingsPageState
    extends State<RemoteApiModelSettingsPage> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final engine = context.read<AIEngine>();
      if (engine.remoteApiProfiles.isNotEmpty) {
        engine.syncRemoteApiPingTimer();
        unawaited(engine.pingRemoteApiNow(silent: true));
      }
    });
  }

  IconData _presetIcon(String presetId) {
    switch (presetId) {
      case 'google_ai_studio':
        return Icons.auto_awesome_rounded;
      case 'ollama':
        return Icons.terminal_rounded;
      case 'lm_studio':
        return Icons.computer_rounded;
      case 'openrouter':
        return Icons.hub_rounded;
      case 'openai':
        return Icons.bolt_rounded;
      default:
        return Icons.cloud_outlined;
    }
  }

  /// Opens the modal bottom sheet for creating/editing a Remote API profile and live-testing its `/models` endpoint.
  Future<void> _openProfileEditor(
    BuildContext context,
    AIEngine engine, {
    RemoteApiPreset? preset,
    RemoteApiProviderProfile? existing,
  }) async {
    final bool isEditing = existing != null;
    final String presetId = existing?.presetId ?? preset?.id ?? 'custom';
    final RemoteApiPreset? resolvedPreset =
        preset ?? RemoteOpenAiService.presetById(presetId);

    final nameCtrl = TextEditingController(
      text: existing?.name ?? preset?.name ?? '',
    );
    final baseUrlCtrl = TextEditingController(
      text: existing?.baseUrl ?? preset?.baseUrl ?? '',
    );
    final apiKeyCtrl = TextEditingController(
      text: existing?.apiKey ?? '',
    );
    final modelCtrl = TextEditingController(
      text: existing?.defaultModel ?? preset?.defaultModel ?? '',
    );

    bool obscureKey = true;
    bool isTesting = false;
    bool? testOk;
    int? testLatencyMs;
    String? testError;
    List<String> fetchedModels = List<String>.from(
      existing?.cachedModels ?? const <String>[],
    );

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (BuildContext sheetContext) {
        return StatefulBuilder(
          builder: (BuildContext innerContext, StateSetter setSheetState) {
            final theme = Theme.of(innerContext);
            final colorScheme = theme.colorScheme;
            final textTheme = theme.textTheme;
            final bottomInset = MediaQuery.of(innerContext).viewInsets.bottom;

            RemoteApiProviderProfile buildDraft() {
              final id = existing?.id ??
                  'remote_${DateTime.now().millisecondsSinceEpoch}';
              final trimmedName = nameCtrl.text.trim();
              final trimmedUrl = baseUrlCtrl.text.trim();
              final trimmedModel = modelCtrl.text.trim();
              return RemoteApiProviderProfile(
                id: id,
                name: trimmedName.isNotEmpty
                    ? trimmedName
                    : (resolvedPreset?.name ?? 'Custom API'),
                presetId: presetId,
                baseUrl: trimmedUrl,
                apiKey: apiKeyCtrl.text.trim(),
                defaultModel: trimmedModel,
                cachedModels: List<String>.unmodifiable(fetchedModels),
                customHeaders:
                    existing?.customHeaders ?? const <String, String>{},
              );
            }

            Future<void> runTest() async {
              if (isTesting) return;
              HapticFeedback.lightImpact();
              setSheetState(() {
                isTesting = true;
                testOk = null;
                testError = null;
                testLatencyMs = null;
              });
              final draft = buildDraft();
              final res = await engine.remoteApiService.testConnection(draft);
              if (!innerContext.mounted) return;
              setSheetState(() {
                isTesting = false;
                testOk = res.ok;
                testLatencyMs = res.latencyMs;
                testError = res.error;
                if (res.ok && res.models.isNotEmpty) {
                  fetchedModels = List<String>.from(res.models);
                  if (modelCtrl.text.trim().isEmpty) {
                    modelCtrl.text = res.models.first;
                  }
                }
              });
            }

            Future<void> saveProfile({required bool activate}) async {
              final url = baseUrlCtrl.text.trim();
              if (url.isEmpty) {
                setSheetState(() {
                  testOk = false;
                  testError = 'Base URL is required.';
                });
                return;
              }
              final draft = buildDraft();
              await engine.saveRemoteApiProfile(draft);
              if (activate) {
                final modelToUse = draft.defaultModel.isNotEmpty
                    ? draft.defaultModel
                    : (draft.cachedModels.isNotEmpty
                        ? draft.cachedModels.first
                        : '');
                if (modelToUse.isNotEmpty) {
                  await engine.selectRemoteApiModel(draft.id, modelToUse);
                }
              }
              if (sheetContext.mounted) {
                Navigator.of(sheetContext).pop();
              }
            }

            final bool keyOptional = !(resolvedPreset?.requiresApiKey ?? false);
            final String currentModelVal = modelCtrl.text.trim();
            final String? dropdownValue = fetchedModels.contains(currentModelVal)
                ? currentModelVal
                : null;

            return Padding(
              padding: EdgeInsets.fromLTRB(20, 4, 20, 20 + bottomInset),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Icon(
                          _presetIcon(presetId),
                          color: colorScheme.primary,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            isEditing
                                ? 'Edit Remote API Profile'
                                : 'Add Remote API Profile',
                            style: textTheme.titleLarge?.copyWith(
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    TextField(
                      controller: nameCtrl,
                      textInputAction: TextInputAction.next,
                      decoration: const InputDecoration(
                        labelText: 'Profile Name',
                        hintText: 'e.g. Google AI Studio, Home Ollama',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: baseUrlCtrl,
                      keyboardType: TextInputType.url,
                      textInputAction: TextInputAction.next,
                      decoration: const InputDecoration(
                        labelText: 'Base URL (OpenAI-compatible)',
                        hintText: 'https://api.openai.com/v1',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: apiKeyCtrl,
                      obscureText: obscureKey,
                      autocorrect: false,
                      enableSuggestions: false,
                      textInputAction: TextInputAction.next,
                      decoration: InputDecoration(
                        labelText: keyOptional
                            ? 'API Key (Optional)'
                            : 'API Key',
                        hintText: keyOptional
                            ? 'Leave blank for local Ollama / LM Studio'
                            : 'Paste your provider API key',
                        border: const OutlineInputBorder(),
                        suffixIcon: IconButton(
                          tooltip: obscureKey ? 'Show API Key' : 'Hide API Key',
                          onPressed: () {
                            setSheetState(() {
                              obscureKey = !obscureKey;
                            });
                          },
                          icon: Icon(
                            obscureKey
                                ? Icons.visibility_outlined
                                : Icons.visibility_off_outlined,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    FilledButton.tonalIcon(
                      onPressed: isTesting ? null : runTest,
                      icon: isTesting
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.wifi_tethering_rounded, size: 18),
                      label: Text(
                        isTesting
                            ? 'Testing connection...'
                            : 'Test & Fetch Models',
                      ),
                    ),
                    if (testOk == true) ...[
                      const SizedBox(height: 10),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          color: colorScheme.primaryContainer,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.check_circle_outline_rounded,
                              size: 18,
                              color: colorScheme.onPrimaryContainer,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'Connected (${testLatencyMs ?? 0} ms) • ${fetchedModels.length} models found',
                                style: textTheme.bodySmall?.copyWith(
                                  color: colorScheme.onPrimaryContainer,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ] else if (testOk == false && testError != null) ...[
                      const SizedBox(height: 10),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          color: colorScheme.errorContainer,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(
                              Icons.error_outline_rounded,
                              size: 18,
                              color: colorScheme.onErrorContainer,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                testError!,
                                style: textTheme.bodySmall?.copyWith(
                                  color: colorScheme.onErrorContainer,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                    if (fetchedModels.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      DropdownButtonFormField<String>(
                        key: ValueKey<String>(
                          'remote_models_${fetchedModels.length}_$dropdownValue',
                        ),
                        initialValue: dropdownValue,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'Fetched Models',
                          border: OutlineInputBorder(),
                        ),
                        items: fetchedModels
                            .map(
                              (m) => DropdownMenuItem<String>(
                                value: m,
                                child: Text(
                                  m,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            )
                            .toList(growable: false),
                        onChanged: (val) {
                          if (val == null) return;
                          setSheetState(() {
                            modelCtrl.text = val;
                          });
                        },
                      ),
                    ],
                    const SizedBox(height: 12),
                    TextField(
                      controller: modelCtrl,
                      autocorrect: false,
                      decoration: const InputDecoration(
                        labelText: 'Default Model ID',
                        hintText: 'e.g. gemini-2.5-flash, llama3.2, gpt-4o-mini',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 18),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton(
                            onPressed: () => saveProfile(activate: false),
                            child: const Text('Save'),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: FilledButton.icon(
                            onPressed: () => saveProfile(activate: true),
                            icon: const Icon(Icons.check_rounded, size: 18),
                            label: const Text('Save & Use'),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );

    nameCtrl.dispose();
    baseUrlCtrl.dispose();
    apiKeyCtrl.dispose();
    modelCtrl.dispose();
  }

  Future<void> _confirmDeleteProfile(
    BuildContext context,
    AIEngine engine,
    RemoteApiProviderProfile profile,
  ) async {
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: const Text('Delete Provider Profile?'),
        content: Text(
          'Remove "${profile.name}" (${profile.hostLabel}) and its saved settings from this device?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogCtx).pop(false),
            child: Text(engine.dict.value('cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogCtx).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await engine.deleteRemoteApiProfile(profile.id);
    }
  }

  Widget _buildReachabilityStatusCard(
    BuildContext context,
    AIEngine engine,
    RemoteApiProviderProfile targetProfile,
  ) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final RemotePingResult? ping =
        engine.remoteApiPingResultFor(targetProfile.id) ??
            engine.remoteApiPingResult;
    final bool isPinging = engine.isPingingRemoteApi;

    final Color bgColor;
    final Color fgColor;
    final IconData statusIcon;
    final String statusTitle;
    final String statusSubtitle;

    if (isPinging && ping == null) {
      bgColor = colorScheme.surfaceContainerHighest;
      fgColor = colorScheme.onSurfaceVariant;
      statusIcon = Icons.wifi_tethering_rounded;
      statusTitle = 'Checking reachability...';
      statusSubtitle = '${targetProfile.name} • ${targetProfile.hostLabel}';
    } else if (ping != null && ping.reachable) {
      bgColor = colorScheme.tertiaryContainer;
      fgColor = colorScheme.onTertiaryContainer;
      statusIcon = Icons.cloud_done_rounded;
      final latency = ping.latencyMs != null ? ' • ${ping.latencyMs} ms' : '';
      statusTitle = 'Online$latency';
      statusSubtitle = '${targetProfile.name} • ${targetProfile.hostLabel}';
    } else if (ping != null && !ping.reachable) {
      bgColor = colorScheme.errorContainer;
      fgColor = colorScheme.onErrorContainer;
      statusIcon = Icons.cloud_off_rounded;
      final err = (ping.error != null && ping.error!.trim().isNotEmpty)
          ? ' — ${ping.error}'
          : '';
      statusTitle = 'Unreachable$err';
      statusSubtitle = '${targetProfile.name} • ${targetProfile.hostLabel}';
    } else {
      bgColor = colorScheme.surfaceContainerHighest;
      fgColor = colorScheme.onSurfaceVariant;
      statusIcon = Icons.cloud_queue_rounded;
      statusTitle = 'Status not checked';
      statusSubtitle = '${targetProfile.name} • ${targetProfile.hostLabel}';
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: bgColor,
              borderRadius: BorderRadius.circular(12),
            ),
            child: isPinging && ping == null
                ? Padding(
                    padding: const EdgeInsets.all(10),
                    child: CircularProgressIndicator(
                      strokeWidth: 2.2,
                      color: fgColor,
                    ),
                  )
                : Icon(statusIcon, size: 20, color: fgColor),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  statusTitle,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.bold,
                    color: (ping != null && !ping.reachable)
                        ? colorScheme.error
                        : null,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  statusSubtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          IconButton(
            tooltip: 'Recheck connection',
            onPressed: isPinging
                ? null
                : () {
                    HapticFeedback.lightImpact();
                    unawaited(
                      engine.pingRemoteApiNow(profileOverride: targetProfile),
                    );
                  },
            icon: isPinging
                ? SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: colorScheme.primary,
                    ),
                  )
                : const Icon(Icons.refresh_rounded, size: 20),
          ),
        ],
      ),
    );
  }

  Widget _buildProfileTile(
    BuildContext context,
    AIEngine engine,
    RemoteApiProviderProfile profile,
  ) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final bool isActiveProfile = engine.isRemoteApiBackend &&
        engine.activeRemoteApiProfile?.id == profile.id;
    final RemotePingResult? profilePing =
        engine.remoteApiPingResultFor(profile.id);
    final String effectiveModel = isActiveProfile
        ? engine.activeRemoteApiModelId
        : (profile.defaultModel.isNotEmpty
            ? profile.defaultModel
            : (profile.cachedModels.isNotEmpty
                ? profile.cachedModels.first
                : ''));

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: isActiveProfile
                      ? colorScheme.primaryContainer
                      : colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  _presetIcon(profile.presetId),
                  size: 20,
                  color: isActiveProfile
                      ? colorScheme.onPrimaryContainer
                      : colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            profile.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                        if (isActiveProfile)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: colorScheme.primaryContainer,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Text(
                              'Active',
                              style: textTheme.labelSmall?.copyWith(
                                color: colorScheme.onPrimaryContainer,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      profile.hostLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      children: [
                        if (effectiveModel.isNotEmpty)
                          Text(
                            'Model: $effectiveModel',
                            style: textTheme.labelSmall?.copyWith(
                              color: colorScheme.primary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        Text(
                          profile.hasApiKey ? '• API key saved' : '• No API key',
                          style: textTheme.labelSmall?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                        if (profile.cachedModels.isNotEmpty)
                          Text(
                            '• ${profile.cachedModels.length} cached',
                            style: textTheme.labelSmall?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                        if (profilePing != null)
                          Text(
                            profilePing.reachable
                                ? '• Online${profilePing.latencyMs != null ? ' (${profilePing.latencyMs} ms)' : ''}'
                                : '• Unreachable',
                            style: textTheme.labelSmall?.copyWith(
                              color: profilePing.reachable
                                  ? colorScheme.tertiary
                                  : colorScheme.error,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: FilledButton.tonalIcon(
                  onPressed: effectiveModel.isEmpty
                      ? () => _openProfileEditor(
                            context,
                            engine,
                            existing: profile,
                          )
                      : () {
                          HapticFeedback.lightImpact();
                          unawaited(
                            engine.selectRemoteApiModel(
                              profile.id,
                              effectiveModel,
                            ),
                          );
                        },
                  icon: Icon(
                    isActiveProfile
                        ? Icons.check_circle_rounded
                        : Icons.play_arrow_rounded,
                    size: 18,
                  ),
                  label: Text(
                    effectiveModel.isEmpty
                        ? 'Select Model'
                        : (isActiveProfile ? 'In Use' : 'Use Model'),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              IconButton(
                tooltip: 'Edit profile',
                onPressed: () => _openProfileEditor(
                  context,
                  engine,
                  existing: profile,
                ),
                icon: const Icon(Icons.edit_outlined, size: 20),
              ),
              IconButton(
                tooltip: 'Delete profile',
                onPressed: () => _confirmDeleteProfile(
                  context,
                  engine,
                  profile,
                ),
                icon: Icon(
                  Icons.delete_outline_rounded,
                  size: 20,
                  color: colorScheme.error,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final cards = Cards(context: context);

    return Consumer<AIEngine>(
      builder: (context, engine, _) {
        final profiles = engine.remoteApiProfiles;
        final RemoteApiProviderProfile? statusTarget =
            engine.activeRemoteApiProfile ??
                (profiles.isNotEmpty ? profiles.first : null);

        return SliverPageScaffold(
          title: 'Remote OpenAI API (BYOK)',
          embedded: widget.embedded,
          showBackButton: true,
          bottomSpacing: 40,
          children: [
            const SizedBox(height: 12),
            if (statusTarget != null) ...[
              cards.cardGroup([
                _buildReachabilityStatusCard(context, engine, statusTarget),
              ]),
              const SizedBox(height: 12),
            ],
            cards.cardGroup([
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 18,
                  vertical: 14,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.cloud_done_outlined,
                          color: colorScheme.primary,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'Quick-Add Provider Preset',
                            style: textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Connect Google AI Studio, LAN Ollama/LM Studio, OpenRouter, OpenAI, or any custom /v1 endpoint using your own API key.',
                      style: textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: RemoteOpenAiService.builtInPresets.map((preset) {
                        return ActionChip(
                          avatar: Icon(_presetIcon(preset.id), size: 16),
                          label: Text(preset.name),
                          onPressed: () {
                            HapticFeedback.lightImpact();
                            _openProfileEditor(
                              context,
                              engine,
                              preset: preset,
                            );
                          },
                        );
                      }).toList(growable: false),
                    ),
                  ],
                ),
              ),
            ]),
            Category.settings(
              title: 'Saved Profiles',
              context: context,
            ),
            if (profiles.isEmpty)
              cards.cardGroup([
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: 20,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'No Remote API profiles yet',
                        style: textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Tap any preset above to configure a cloud or LAN OpenAI-compatible server. Your API keys stay on this device.',
                        style: textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ])
            else
              cards.cardGroup(
                profiles
                    .map((p) => _buildProfileTile(context, engine, p))
                    .toList(growable: false),
              ),
          ],
        );
      },
    );
  }
}
