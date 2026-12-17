import 'dart:async';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../engine.dart';
import '../../services/local_ai_server.dart';
import '../../services/toast_service.dart';

/// Full-screen, OLED-friendly ambient lockscreen dashboard for the Local AI Server.
///
/// Keeps the screen awake and visible on the Android lockscreen while serving
/// local OpenAI-compatible API and Web UI requests, with an optional screen
/// dimming toggle to reduce OLED burn-in and power draw.
class AmbientServerDashboardPage extends StatefulWidget {
  const AmbientServerDashboardPage({super.key});

  @override
  State<AmbientServerDashboardPage> createState() =>
      _AmbientServerDashboardPageState();
}

class _AmbientServerDashboardPageState extends State<AmbientServerDashboardPage>
    with SingleTickerProviderStateMixin {
  static const MethodChannel _serverChannel =
      MethodChannel('page.puzzak.paios/server');

  static const List<String> _weekdays = <String>[
    'Monday',
    'Tuesday',
    'Wednesday',
    'Thursday',
    'Friday',
    'Saturday',
    'Sunday',
  ];

  static const List<String> _months = <String>[
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];

  bool _dimmed = false;
  DateTime _now = DateTime.now();
  Timer? _clockTimer;
  late final AnimationController _pulseController;

  @override
  void initState() {
    super.initState();
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 950),
    )..repeat(reverse: true);
    _clockTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) {
        setState(() => _now = DateTime.now());
      }
    });
    _setAmbientServerMode(enabled: true, dimScreen: _dimmed);
  }

  @override
  void dispose() {
    _clockTimer?.cancel();
    _pulseController.dispose();
    _setAmbientServerMode(enabled: false, dimScreen: false);
    super.dispose();
  }

  Future<void> _setAmbientServerMode({
    required bool enabled,
    required bool dimScreen,
  }) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    try {
      await _serverChannel.invokeMethod<bool>(
        'setAmbientServerMode',
        <String, dynamic>{
          'enabled': enabled,
          'dimScreen': dimScreen,
        },
      );
    } catch (_) {
      // Ignore if native channel is unavailable on this platform.
    }
  }

  void _toggleDimScreen() {
    HapticFeedback.lightImpact();
    setState(() => _dimmed = !_dimmed);
    _setAmbientServerMode(enabled: true, dimScreen: _dimmed);
  }

  Future<void> _copyUrl(BuildContext context, String value) async {
    HapticFeedback.lightImpact();
    await Clipboard.setData(ClipboardData(text: value));
    if (!context.mounted) return;
    await showAppToast('Copied: $value', context: context);
  }

  String _twoDigits(int value) => value.toString().padLeft(2, '0');

  String _formattedClock(DateTime dt) =>
      '${_twoDigits(dt.hour)}:${_twoDigits(dt.minute)}:${_twoDigits(dt.second)}';

  String _formattedDate(DateTime dt) {
    final weekday = _weekdays[(dt.weekday - 1).clamp(0, 6)];
    final month = _months[(dt.month - 1).clamp(0, 11)];
    return '$weekday, $month ${dt.day}, ${dt.year}';
  }

  String _webUiUrlFromApiUrl(String apiUrl) {
    final uri = Uri.tryParse(apiUrl);
    if (uri != null && uri.host.isNotEmpty) {
      final portPart = uri.hasPort ? ':${uri.port}' : '';
      return '${uri.scheme}://${uri.host}$portPart/';
    }
    if (apiUrl.endsWith('/v1')) {
      return '${apiUrl.substring(0, apiUrl.length - 3)}/';
    }
    return apiUrl.endsWith('/') ? apiUrl : '$apiUrl/';
  }

  IconData _iconForClientLabel(String label) {
    switch (label) {
      case 'Android Studio':
      case 'JetBrains':
      case 'VS Code / Continue':
        return Icons.code_rounded;
      case 'curl':
        return Icons.terminal_rounded;
      case 'Python':
        return Icons.data_object_rounded;
      case 'Open WebUI':
      case 'Browser':
        return Icons.public_rounded;
      default:
        return Icons.devices_rounded;
    }
  }

  Widget _buildStatusPill({
    required bool isRunning,
    required bool isHandling,
    required ColorScheme scheme,
  }) {
    final String label;
    final Color dotColor;
    final Color bgColor;
    final Color fgColor;

    if (!isRunning) {
      label = 'Stopped';
      dotColor = Colors.white38;
      bgColor = const Color(0xFF161616);
      fgColor = Colors.white70;
    } else if (isHandling) {
      label = 'Generating';
      dotColor = scheme.tertiary;
      bgColor = scheme.tertiary.withValues(alpha: 0.18);
      fgColor = scheme.tertiary;
    } else {
      label = 'Serving';
      dotColor = const Color(0xFF4ADE80);
      bgColor = const Color(0xFF4ADE80).withValues(alpha: 0.16);
      fgColor = const Color(0xFF86EFAC);
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(
          color: dotColor.withValues(alpha: 0.45),
          width: 1,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (isRunning && isHandling)
            AnimatedBuilder(
              animation: _pulseController,
              builder: (context, _) {
                final alpha = 0.35 + (_pulseController.value * 0.65);
                return Container(
                  width: 9,
                  height: 9,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: dotColor.withValues(alpha: alpha),
                    boxShadow: [
                      BoxShadow(
                        color: dotColor.withValues(alpha: alpha * 0.6),
                        blurRadius: 8,
                        spreadRadius: 1,
                      ),
                    ],
                  ),
                );
              },
            )
          else
            Container(
              width: 9,
              height: 9,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: dotColor,
              ),
            ),
          const SizedBox(width: 8),
          Text(
            label,
            style: TextStyle(
              color: fgColor,
              fontWeight: FontWeight.w700,
              fontSize: 13,
              letterSpacing: 0.4,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMetricCard({
    required IconData icon,
    required String label,
    required String value,
    required Color accentColor,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      decoration: BoxDecoration(
        color: const Color(0xFF0E0E0E),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: const Color(0xFF1F1F1F)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 16, color: accentColor),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white60,
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 22,
              fontWeight: FontWeight.w700,
              fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildUrlRow(
    BuildContext context, {
    required IconData icon,
    required String tag,
    required String url,
    required Color accentColor,
  }) {
    return Material(
      color: const Color(0xFF141414),
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () => _copyUrl(context, url),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            children: [
              Icon(icon, size: 18, color: accentColor),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      tag,
                      style: const TextStyle(
                        color: Colors.white54,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 0.4,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      url,
                      style: const TextStyle(
                        color: Colors.white,
                        fontFamily: 'monospace',
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Icon(
                Icons.copy_rounded,
                size: 18,
                color: accentColor,
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final seedColor = Theme.of(context).colorScheme.primary;
    final darkScheme = ColorScheme.fromSeed(
      seedColor: seedColor,
      brightness: Brightness.dark,
    );
    final oledTheme = ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      colorScheme: darkScheme,
      scaffoldBackgroundColor: const Color(0xFF000000),
    );

    return Theme(
      data: oledTheme,
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle.light,
        child: Scaffold(
          backgroundColor: const Color(0xFF000000),
          body: SafeArea(
            child: Consumer<AIEngine>(
              builder: (context, engine, _) {
                final server = engine.localAiServer;
                final bool isRunning = engine.localServerRunning;
                final bool isHandling = server.isHandlingRequest;
                final String activeModelId = server.activeVariantModelId;
                final List<LocalServerClientInfo> clients =
                    server.recentClients;
                final List<String> apiUrls = engine.localServerUrls.isNotEmpty
                    ? engine.localServerUrls
                    : <String>[
                        'http://127.0.0.1:${engine.localServerPort}/v1',
                      ];
                final double? lastSpeed = server.lastTokensPerSec;
                final String endpoint =
                    server.activeRequestEndpoint ?? '/v1/chat/completions';
                final String? activeClient = server.activeRequestClient;

                return LayoutBuilder(
                  builder: (context, constraints) {
                    final bool isCompact = constraints.maxWidth < 520;

                    return Column(
                      children: [
                        // Top bar: Status pill, Dim Screen toggle, Exit button
                        Padding(
                          padding: const EdgeInsets.fromLTRB(20, 14, 16, 8),
                          child: Row(
                            children: [
                              _buildStatusPill(
                                isRunning: isRunning,
                                isHandling: isHandling,
                                scheme: darkScheme,
                              ),
                              const Spacer(),
                              IconButton(
                                onPressed: _toggleDimScreen,
                                tooltip: _dimmed
                                    ? 'Restore brightness'
                                    : 'Dim screen',
                                icon: Icon(
                                  _dimmed
                                      ? Icons.brightness_low_rounded
                                      : Icons.brightness_medium_rounded,
                                  color: _dimmed
                                      ? darkScheme.primary
                                      : Colors.white70,
                                ),
                                style: IconButton.styleFrom(
                                  backgroundColor: _dimmed
                                      ? darkScheme.primary
                                          .withValues(alpha: 0.18)
                                      : const Color(0xFF141414),
                                ),
                              ),
                              const SizedBox(width: 8),
                              TextButton.icon(
                                onPressed: () {
                                  HapticFeedback.lightImpact();
                                  Navigator.of(context).pop();
                                },
                                icon: const Icon(
                                  Icons.close_rounded,
                                  size: 18,
                                  color: Colors.white70,
                                ),
                                label: const Text(
                                  'Exit',
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                style: TextButton.styleFrom(
                                  backgroundColor: const Color(0xFF141414),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 14,
                                    vertical: 10,
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(20),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),

                        // Scrollable OLED content
                        Expanded(
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.fromLTRB(20, 12, 20, 28),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                // Digital Clock & Date
                                Padding(
                                  padding:
                                      const EdgeInsets.symmetric(vertical: 16),
                                  child: Column(
                                    children: [
                                      FittedBox(
                                        fit: BoxFit.scaleDown,
                                        child: Text(
                                          _formattedClock(_now),
                                          style: const TextStyle(
                                            color: Colors.white,
                                            fontSize: 64,
                                            fontWeight: FontWeight.w200,
                                            letterSpacing: 2.5,
                                            fontFeatures: <FontFeature>[
                                              FontFeature.tabularFigures(),
                                            ],
                                          ),
                                        ),
                                      ),
                                      const SizedBox(height: 6),
                                      Text(
                                        _formattedDate(_now),
                                        style: const TextStyle(
                                          color: Colors.white54,
                                          fontSize: 15,
                                          fontWeight: FontWeight.w500,
                                          letterSpacing: 0.4,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),

                                const SizedBox(height: 8),

                                // Active Model Badge + Live Request Indicator
                                Container(
                                  padding: const EdgeInsets.all(16),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFF0E0E0E),
                                    borderRadius: BorderRadius.circular(20),
                                    border: Border.all(
                                      color: isHandling
                                          ? darkScheme.tertiary
                                              .withValues(alpha: 0.55)
                                          : const Color(0xFF1F1F1F),
                                    ),
                                  ),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Wrap(
                                        spacing: 8,
                                        runSpacing: 8,
                                        crossAxisAlignment:
                                            WrapCrossAlignment.center,
                                        children: [
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 10,
                                              vertical: 5,
                                            ),
                                            decoration: BoxDecoration(
                                              color: darkScheme.primary
                                                  .withValues(alpha: 0.16),
                                              borderRadius:
                                                  BorderRadius.circular(10),
                                            ),
                                            child: Row(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                Icon(
                                                  Icons.memory_rounded,
                                                  size: 14,
                                                  color: darkScheme.primary,
                                                ),
                                                const SizedBox(width: 6),
                                                Text(
                                                  activeModelId,
                                                  style: TextStyle(
                                                    color: darkScheme.primary,
                                                    fontFamily: 'monospace',
                                                    fontSize: 12,
                                                    fontWeight: FontWeight.w700,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 10,
                                              vertical: 5,
                                            ),
                                            decoration: BoxDecoration(
                                              color: const Color(0xFF181818),
                                              borderRadius:
                                                  BorderRadius.circular(10),
                                            ),
                                            child: Text(
                                              'Port :${engine.localServerPort}',
                                              style: const TextStyle(
                                                color: Colors.white70,
                                                fontFamily: 'monospace',
                                                fontSize: 12,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 12),
                                      if (isHandling)
                                        Row(
                                          children: [
                                            AnimatedBuilder(
                                              animation: _pulseController,
                                              builder: (context, _) {
                                                final alpha = 0.3 +
                                                    (_pulseController.value *
                                                        0.7);
                                                return Container(
                                                  width: 10,
                                                  height: 10,
                                                  decoration: BoxDecoration(
                                                    shape: BoxShape.circle,
                                                    color: darkScheme.tertiary
                                                        .withValues(
                                                      alpha: alpha,
                                                    ),
                                                    boxShadow: [
                                                      BoxShadow(
                                                        color: darkScheme
                                                            .tertiary
                                                            .withValues(
                                                          alpha: alpha * 0.6,
                                                        ),
                                                        blurRadius: 10,
                                                        spreadRadius: 1,
                                                      ),
                                                    ],
                                                  ),
                                                );
                                              },
                                            ),
                                            const SizedBox(width: 10),
                                            Expanded(
                                              child: Text(
                                                activeClient != null &&
                                                        activeClient.isNotEmpty
                                                    ? 'Handling $endpoint • $activeClient'
                                                    : 'Handling $endpoint',
                                                style: TextStyle(
                                                  color: darkScheme.tertiary,
                                                  fontSize: 14,
                                                  fontWeight: FontWeight.w600,
                                                ),
                                              ),
                                            ),
                                          ],
                                        )
                                      else
                                        Row(
                                          children: [
                                            Icon(
                                              isRunning
                                                  ? Icons
                                                      .radio_button_checked_rounded
                                                  : Icons
                                                      .pause_circle_outline_rounded,
                                              size: 16,
                                              color: isRunning
                                                  ? const Color(0xFF4ADE80)
                                                  : Colors.white38,
                                            ),
                                            const SizedBox(width: 8),
                                            Expanded(
                                              child: Text(
                                                isRunning
                                                    ? 'Ready & waiting for incoming requests'
                                                    : 'Local AI Server is currently stopped',
                                                style: const TextStyle(
                                                  color: Colors.white60,
                                                  fontSize: 13,
                                                  fontWeight: FontWeight.w500,
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                    ],
                                  ),
                                ),

                                const SizedBox(height: 14),

                                // Live Metric Cards
                                if (isCompact)
                                  Column(
                                    children: [
                                      Row(
                                        children: [
                                          Expanded(
                                            child: _buildMetricCard(
                                              icon: Icons.swap_vert_rounded,
                                              label: 'Requests Served',
                                              value:
                                                  '${engine.localServerRequestsServed}',
                                              accentColor: darkScheme.primary,
                                            ),
                                          ),
                                          const SizedBox(width: 10),
                                          Expanded(
                                            child: _buildMetricCard(
                                              icon: Icons.speed_rounded,
                                              label: 'Last Speed',
                                              value: lastSpeed != null
                                                  ? '${lastSpeed.toStringAsFixed(1)} tok/s'
                                                  : '—',
                                              accentColor: darkScheme.tertiary,
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 10),
                                      _buildMetricCard(
                                        icon: Icons.devices_rounded,
                                        label: 'Connected Clients',
                                        value: '${clients.length}',
                                        accentColor: darkScheme.secondary,
                                      ),
                                    ],
                                  )
                                else
                                  Row(
                                    children: [
                                      Expanded(
                                        child: _buildMetricCard(
                                          icon: Icons.swap_vert_rounded,
                                          label: 'Requests Served',
                                          value:
                                              '${engine.localServerRequestsServed}',
                                          accentColor: darkScheme.primary,
                                        ),
                                      ),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: _buildMetricCard(
                                          icon: Icons.speed_rounded,
                                          label: 'Last Speed',
                                          value: lastSpeed != null
                                              ? '${lastSpeed.toStringAsFixed(1)} tok/s'
                                              : '—',
                                          accentColor: darkScheme.tertiary,
                                        ),
                                      ),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: _buildMetricCard(
                                          icon: Icons.devices_rounded,
                                          label: 'Connected Clients',
                                          value: '${clients.length}',
                                          accentColor: darkScheme.secondary,
                                        ),
                                      ),
                                    ],
                                  ),

                                const SizedBox(height: 14),

                                // Web UI & API URLs Card
                                Container(
                                  padding: const EdgeInsets.all(16),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFF0E0E0E),
                                    borderRadius: BorderRadius.circular(20),
                                    border: Border.all(
                                      color: const Color(0xFF1F1F1F),
                                    ),
                                  ),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      const Row(
                                        children: [
                                          Icon(
                                            Icons.lan_rounded,
                                            size: 16,
                                            color: Colors.white70,
                                          ),
                                          SizedBox(width: 8),
                                          Text(
                                            'Web UI & API URLs (tap to copy)',
                                            style: TextStyle(
                                              color: Colors.white70,
                                              fontSize: 13,
                                              fontWeight: FontWeight.w700,
                                              letterSpacing: 0.3,
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 12),
                                      for (int i = 0; i < apiUrls.length; i++) ...[
                                        if (i > 0) const SizedBox(height: 10),
                                        _buildUrlRow(
                                          context,
                                          icon: Icons.public_rounded,
                                          tag: 'Web UI',
                                          url: _webUiUrlFromApiUrl(apiUrls[i]),
                                          accentColor: const Color(0xFF4ADE80),
                                        ),
                                        const SizedBox(height: 8),
                                        _buildUrlRow(
                                          context,
                                          icon: Icons.api_rounded,
                                          tag: 'OpenAI API',
                                          url: apiUrls[i],
                                          accentColor: darkScheme.primary,
                                        ),
                                      ],
                                    ],
                                  ),
                                ),

                                const SizedBox(height: 14),

                                // Recent Connected Clients Chips
                                Container(
                                  padding: const EdgeInsets.all(16),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFF0E0E0E),
                                    borderRadius: BorderRadius.circular(20),
                                    border: Border.all(
                                      color: const Color(0xFF1F1F1F),
                                    ),
                                  ),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      const Row(
                                        children: [
                                          Icon(
                                            Icons.hub_rounded,
                                            size: 16,
                                            color: Colors.white70,
                                          ),
                                          SizedBox(width: 8),
                                          Text(
                                            'Recent Connected Clients',
                                            style: TextStyle(
                                              color: Colors.white70,
                                              fontSize: 13,
                                              fontWeight: FontWeight.w700,
                                              letterSpacing: 0.3,
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 12),
                                      if (clients.isEmpty)
                                        const Text(
                                          'No clients connected yet',
                                          style: TextStyle(
                                            color: Colors.white38,
                                            fontSize: 13,
                                            fontStyle: FontStyle.italic,
                                          ),
                                        )
                                      else
                                        Wrap(
                                          spacing: 8,
                                          runSpacing: 8,
                                          children: clients.map((client) {
                                            return Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                horizontal: 12,
                                                vertical: 8,
                                              ),
                                              decoration: BoxDecoration(
                                                color: const Color(0xFF161616),
                                                borderRadius:
                                                    BorderRadius.circular(14),
                                                border: Border.all(
                                                  color:
                                                      const Color(0xFF262626),
                                                ),
                                              ),
                                              child: Row(
                                                mainAxisSize: MainAxisSize.min,
                                                children: [
                                                  Icon(
                                                    _iconForClientLabel(
                                                      client.label,
                                                    ),
                                                    size: 15,
                                                    color: darkScheme.primary,
                                                  ),
                                                  const SizedBox(width: 8),
                                                  Text(
                                                    client.label,
                                                    style: const TextStyle(
                                                      color: Colors.white,
                                                      fontSize: 13,
                                                      fontWeight:
                                                          FontWeight.w600,
                                                    ),
                                                  ),
                                                  const SizedBox(width: 6),
                                                  Text(
                                                    client.ip,
                                                    style: const TextStyle(
                                                      color: Colors.white54,
                                                      fontFamily: 'monospace',
                                                      fontSize: 11,
                                                    ),
                                                  ),
                                                  const SizedBox(width: 8),
                                                  Container(
                                                    padding: const EdgeInsets
                                                        .symmetric(
                                                      horizontal: 6,
                                                      vertical: 2,
                                                    ),
                                                    decoration: BoxDecoration(
                                                      color: darkScheme.primary
                                                          .withValues(
                                                        alpha: 0.2,
                                                      ),
                                                      borderRadius:
                                                          BorderRadius.circular(
                                                        8,
                                                      ),
                                                    ),
                                                    child: Text(
                                                      '${client.requestCount}',
                                                      style: TextStyle(
                                                        color:
                                                            darkScheme.primary,
                                                        fontSize: 11,
                                                        fontWeight:
                                                            FontWeight.w700,
                                                      ),
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            );
                                          }).toList(),
                                        ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    );
                  },
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
