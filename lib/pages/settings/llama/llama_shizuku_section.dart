part of '../model_llama.dart';

/// Android Shizuku integration section for background RAM reclamation and Doze whitelisting.
extension _LlamaShizukuSection on _LlamaModelSettingsPageState {
  Future<void> _refreshShizukuStatus() async {
    if (!_isAndroid) return;
    final status = await ShizukuService.instance.getStatus();
    if (!mounted) return;
    _updateState(() {
      _shizukuStatus = status;
    });
    if (mounted) {
      final engine = Provider.of<AIEngine>(context, listen: false);
      unawaited(
        engine.log(
          'shizuku',
          'info',
          'Shizuku status: installed=${status.installed}, binderAlive=${status.binderAlive}, granted=${status.permissionGranted}, uid=${status.uid}, ver=${status.version}',
        ),
      );
    }
  }

  Future<void> _requestShizukuPermission() async {
    if (_shizukuBusy) return;
    _updateState(() => _shizukuBusy = true);
    try {
      await ShizukuService.instance.requestPermission();
      await _refreshShizukuStatus();
    } finally {
      if (mounted) {
        _updateState(() => _shizukuBusy = false);
      }
    }
  }

  /// Triggers Shizuku background RAM reclamation, refreshes llama.cpp memory metrics, and toasts freed bytes.
  Future<void> _reclaimBackgroundRam(
    BuildContext context,
    AIEngine engine,
  ) async {
    if (_shizukuBusy) return;
    _updateState(() => _shizukuBusy = true);
    try {
      final res = await ShizukuService.instance.reclaimBackgroundRam();
      final int beforeMb = (res.availBeforeBytes / (1024 * 1024)).round();
      final int afterMb = (res.availAfterBytes / (1024 * 1024)).round();
      final int freedMb = (res.reclaimedBytes / (1024 * 1024)).round();
      unawaited(
        engine.log(
          'shizuku',
          res.ok ? 'info' : 'warning',
          'Shizuku reclaim_ram: ok=${res.ok}, +$freedMb MB (${beforeMb}MB -> ${afterMb}MB)${res.error != null ? ' err=${res.error}' : ''}',
        ),
      );
      await engine.llamaService.refreshStatus();
      await _refreshShizukuStatus();
      if (!context.mounted) return;
      final String message;
      if (res.ok) {
        if (res.reclaimedBytes > 0) {
          final String freedLabel =
              engine.convertSize(res.reclaimedBytes, false);
          message = engine.dict
              .value('shizuku_reclaim_ram_toast')
              .replaceAll('{amount}', freedLabel);
        } else {
          message = engine.dict.value('shizuku_reclaim_ram_done');
        }
      } else {
        message = engine.dict
            .value('shizuku_action_failed')
            .replaceAll('{error}', res.error ?? 'Unknown error');
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(message)),
      );
    } finally {
      if (mounted) {
        _updateState(() => _shizukuBusy = false);
      }
    }
  }

  Future<void> _whitelistFromDoze(
    BuildContext context,
    AIEngine engine,
  ) async {
    if (_shizukuBusy) return;
    _updateState(() => _shizukuBusy = true);
    try {
      final res = await ShizukuService.instance.whitelistFromDoze();
      unawaited(
        engine.log(
          'shizuku',
          res.ok ? 'info' : 'warning',
          'Shizuku doze_whitelist: ok=${res.ok}${res.error != null ? ' err=${res.error}' : ''}',
        ),
      );
      if (!context.mounted) return;
      final String message = res.ok
          ? engine.dict.value('shizuku_doze_whitelist_toast')
          : engine.dict
              .value('shizuku_action_failed')
              .replaceAll('{error}', res.error ?? 'Unknown error');
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(message)),
      );
    } finally {
      if (mounted) {
        _updateState(() => _shizukuBusy = false);
      }
    }
  }

  /// Builds the Shizuku status card and privileged RAM-reclaim / Doze-whitelist action controls.
  List<Widget> _buildShizukuSection(
    BuildContext context,
    AIEngine engine,
    Cards cards,
  ) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final ShizukuStatus status = _shizukuStatus;

    final String statusText;
    final Color badgeBg;
    final Color badgeFg;
    final IconData statusIcon;

    if (!status.installed) {
      statusText = engine.dict.value('shizuku_status_not_installed');
      badgeBg = colorScheme.surfaceContainerHighest;
      badgeFg = colorScheme.onSurfaceVariant;
      statusIcon = Icons.extension_off_rounded;
    } else if (!status.binderAlive) {
      statusText = engine.dict.value('shizuku_status_not_running');
      badgeBg = colorScheme.surfaceContainerHighest;
      badgeFg = colorScheme.onSurfaceVariant;
      statusIcon = Icons.pause_circle_outline_rounded;
    } else if (!status.permissionGranted) {
      statusText = engine.dict.value('shizuku_status_permission_needed');
      badgeBg = colorScheme.tertiaryContainer;
      badgeFg = colorScheme.onTertiaryContainer;
      statusIcon = Icons.lock_open_rounded;
    } else {
      statusText = engine.dict
          .value('shizuku_status_connected')
          .replaceAll('{uid}', '${status.uid}');
      badgeBg = colorScheme.primaryContainer;
      badgeFg = colorScheme.onPrimaryContainer;
      statusIcon = Icons.verified_user_rounded;
    }

    return <Widget>[
      Category.settings(
        title: engine.dict.value('shizuku_section_title'),
        context: context,
      ),
      cards.cardGroup([
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: badgeBg,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(statusIcon, size: 20, color: badgeFg),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          engine.dict.value('shizuku_status_title'),
                          style: textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          statusText,
                          style: textTheme.bodySmall?.copyWith(
                            color: status.isReady
                                ? colorScheme.primary
                                : colorScheme.onSurfaceVariant,
                            fontWeight: status.isReady
                                ? FontWeight.w600
                                : FontWeight.normal,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: engine.dict.value('shizuku_refresh'),
                    onPressed: _shizukuBusy
                        ? null
                        : () {
                            HapticFeedback.lightImpact();
                            _refreshShizukuStatus();
                          },
                    icon: Icon(
                      Icons.refresh_rounded,
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
              if (status.binderAlive && !status.permissionGranted) ...[
                const SizedBox(height: 10),
                Align(
                  alignment: Alignment.centerRight,
                  child: FilledButton.tonalIcon(
                    onPressed: _shizukuBusy
                        ? null
                        : () {
                            HapticFeedback.lightImpact();
                            _requestShizukuPermission();
                          },
                    icon: const Icon(Icons.key_rounded, size: 18),
                    label: Text(engine.dict.value('shizuku_grant_permission')),
                  ),
                ),
              ],
            ],
          ),
        ),
        if (status.isReady) ...[
          CardContents.tapIcon(
            title: engine.dict.value('shizuku_reclaim_ram_title'),
            subtitle: engine.dict.value('shizuku_reclaim_ram_desc'),
            icon: Icons.cleaning_services_rounded,
            colorBG: colorScheme.primaryContainer,
            color: colorScheme.onPrimaryContainer,
            trailing: _shizukuBusy
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Icon(
                    Icons.play_arrow_rounded,
                    color: colorScheme.onSurfaceVariant,
                  ),
            action: () {
              if (_shizukuBusy) return;
              HapticFeedback.lightImpact();
              _reclaimBackgroundRam(context, engine);
            },
          ),
          CardContents.turn(
            title: engine.dict.value('shizuku_auto_reclaim_title'),
            subtitle: engine.dict.value('shizuku_auto_reclaim_desc'),
            action: () async {
              HapticFeedback.selectionClick();
              _updateState(() {
                engine.config.shizukuAutoReclaimRam =
                    !engine.config.shizukuAutoReclaimRam;
              });
              await engine.config.saveLlamaConfig();
            },
            switcher: (bool value) async {
              HapticFeedback.selectionClick();
              _updateState(() {
                engine.config.shizukuAutoReclaimRam = value;
              });
              await engine.config.saveLlamaConfig();
            },
            value: engine.config.shizukuAutoReclaimRam,
          ),
          CardContents.tapIcon(
            title: engine.dict.value('shizuku_doze_whitelist_title'),
            subtitle: engine.dict.value('shizuku_doze_whitelist_desc'),
            icon: Icons.battery_saver_rounded,
            colorBG: colorScheme.secondaryContainer,
            color: colorScheme.onSecondaryContainer,
            trailing: Icon(
              Icons.check_circle_outline_rounded,
              color: colorScheme.onSurfaceVariant,
            ),
            action: () {
              if (_shizukuBusy) return;
              HapticFeedback.lightImpact();
              _whitelistFromDoze(context, engine);
            },
          ),
        ],
      ]),
    ];
  }
}
