import 'dart:async';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../engine.dart';
import '../../services/local_ai_server.dart';

/// Full-screen, OLED-friendly ambient lockscreen dashboard for the Local AI Server.
///
/// Keeps the screen awake and visible on the Android lockscreen while serving
/// local OpenAI-compatible API and Web UI requests, with an optional screen
/// dimming toggle to reduce OLED burn-in and power draw.
class AmbientServerDashboardPage extends StatefulWidget {
  static bool isOpen = false;

  const AmbientServerDashboardPage({super.key});

  @override
  State<AmbientServerDashboardPage> createState() =>
      _AmbientServerDashboardPageState();
}

class _AmbientServerDashboardPageState extends State<AmbientServerDashboardPage>
    with SingleTickerProviderStateMixin {
  static const MethodChannel _serverChannel =
      MethodChannel('page.puzzak.paios/server');

  static const List<String> _weekdayKeys = <String>[
    'ambient_weekday_1',
    'ambient_weekday_2',
    'ambient_weekday_3',
    'ambient_weekday_4',
    'ambient_weekday_5',
    'ambient_weekday_6',
    'ambient_weekday_7',
  ];

  static const List<String> _monthKeys = <String>[
    'ambient_month_1',
    'ambient_month_2',
    'ambient_month_3',
    'ambient_month_4',
    'ambient_month_5',
    'ambient_month_6',
    'ambient_month_7',
    'ambient_month_8',
    'ambient_month_9',
    'ambient_month_10',
    'ambient_month_11',
    'ambient_month_12',
  ];

  AIEngine? _engine;
  bool _dimmed = false;
  bool _isPulsing = false;
  DateTime _now = DateTime.now();
  Timer? _clockTimer;
  late final AnimationController _pulseController;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _engine = context.read<AIEngine>();
  }

  @override
  void initState() {
    super.initState();
    AmbientServerDashboardPage.isOpen = true;
    FocusManager.instance.primaryFocus?.unfocus();
    SystemChannels.textInput
        .invokeMethod<void>('TextInput.hide')
        .catchError((_) {});
    WidgetsBinding.instance.addPostFrameCallback((_) {
      FocusManager.instance.primaryFocus?.unfocus();
      SystemChannels.textInput
          .invokeMethod<void>('TextInput.hide')
          .catchError((_) {});
    });
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 950),
    );
    _clockTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      final now = DateTime.now();
      if (mounted &&
          (now.minute != _now.minute ||
              now.hour != _now.hour ||
              now.day != _now.day)) {
        setState(() => _now = now);
      }
    });
    _setAmbientServerMode(enabled: true, dimScreen: _dimmed);
  }

  @override
  void dispose() {
    AmbientServerDashboardPage.isOpen = false;
    _engine?.recordPhoneUserInteraction();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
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

  String _twoDigits(int value) => value.toString().padLeft(2, '0');

  String _formattedClock(DateTime dt) =>
      '${_twoDigits(dt.hour)}:${_twoDigits(dt.minute)}';

  void _syncPulseAnimation(bool shouldPulse) {
    if (_isPulsing == shouldPulse) return;
    _isPulsing = shouldPulse;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_isPulsing) {
        if (!_pulseController.isAnimating) {
          _pulseController.repeat(reverse: true);
        }
      } else {
        if (_pulseController.isAnimating) {
          _pulseController.stop();
        }
        if (_pulseController.value != 0.0) {
          _pulseController.reset();
        }
      }
    });
  }

  String _formattedDate(DateTime dt, AIEngine engine) {
    final weekday = engine.dict.value(_weekdayKeys[(dt.weekday - 1).clamp(0, 6)]);
    final month = engine.dict.value(_monthKeys[(dt.month - 1).clamp(0, 11)]);
    return engine.dict
        .value('ambient_date_format')
        .replaceAll('%weekday%', weekday)
        .replaceAll('%month%', month)
        .replaceAll('%day%', '${dt.day}')
        .replaceAll('%year%', '${dt.year}');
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
    required AIEngine engine,
  }) {
    final String label;
    final Color dotColor;
    final Color bgColor;
    final Color fgColor;

    if (!isRunning) {
      label = engine.dict.value('local_server_stopped');
      dotColor = Colors.white38;
      bgColor = const Color(0xFF161616);
      fgColor = Colors.white70;
    } else if (isHandling) {
      label = engine.dict.value('local_server_generating');
      dotColor = scheme.tertiary;
      bgColor = scheme.tertiary.withValues(alpha: 0.18);
      fgColor = scheme.tertiary;
    } else {
      label = engine.dict.value('ambient_status_serving');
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
                _syncPulseAnimation(isRunning && isHandling);
                final String activeModelId = server.activeVariantModelId;
                final List<LocalServerClientInfo> clients =
                    server.recentClients;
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
                                engine: engine,
                              ),
                              const Spacer(),
                              IconButton(
                                onPressed: _toggleDimScreen,
                                tooltip: _dimmed
                                    ? engine.dict
                                        .value('ambient_restore_brightness')
                                    : engine.dict.value('ambient_dim_screen'),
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
                                label: Text(
                                  engine.dict.value('ambient_exit'),
                                  style: const TextStyle(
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
                                        _formattedDate(_now, engine),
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
                                              engine.dict
                                                  .value('ambient_port_label')
                                                  .replaceAll(
                                                    '%port%',
                                                    '${engine.localServerPort}',
                                                  ),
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
                                                    ? engine.dict
                                                        .value(
                                                          'ambient_handling_client',
                                                        )
                                                        .replaceAll(
                                                          '%endpoint%',
                                                          endpoint,
                                                        )
                                                        .replaceAll(
                                                          '%client%',
                                                          activeClient,
                                                        )
                                                    : engine.dict
                                                        .value(
                                                          'ambient_handling_endpoint',
                                                        )
                                                        .replaceAll(
                                                          '%endpoint%',
                                                          endpoint,
                                                        ),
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
                                                    ? engine.dict.value(
                                                        'ambient_ready_waiting',
                                                      )
                                                    : engine.dict.value(
                                                        'ambient_server_stopped_desc',
                                                      ),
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
                                              label: engine.dict.value(
                                                'ambient_requests_served',
                                              ),
                                              value:
                                                  '${engine.localServerRequestsServed}',
                                              accentColor: darkScheme.primary,
                                            ),
                                          ),
                                          const SizedBox(width: 10),
                                          Expanded(
                                            child: _buildMetricCard(
                                              icon: Icons.speed_rounded,
                                              label: engine.dict.value(
                                                'ambient_last_speed',
                                              ),
                                              value: lastSpeed != null
                                                  ? engine.dict
                                                      .value(
                                                        'ambient_tok_per_sec',
                                                      )
                                                      .replaceAll(
                                                        '%speed%',
                                                        lastSpeed
                                                            .toStringAsFixed(1),
                                                      )
                                                  : '—',
                                              accentColor: darkScheme.tertiary,
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 10),
                                      _buildMetricCard(
                                        icon: Icons.devices_rounded,
                                        label: engine.dict.value(
                                          'local_server_connected_clients',
                                        ),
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
                                          label: engine.dict.value(
                                            'ambient_requests_served',
                                          ),
                                          value:
                                              '${engine.localServerRequestsServed}',
                                          accentColor: darkScheme.primary,
                                        ),
                                      ),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: _buildMetricCard(
                                          icon: Icons.speed_rounded,
                                          label: engine.dict.value(
                                            'ambient_last_speed',
                                          ),
                                          value: lastSpeed != null
                                              ? engine.dict
                                                  .value('ambient_tok_per_sec')
                                                  .replaceAll(
                                                    '%speed%',
                                                    lastSpeed
                                                        .toStringAsFixed(1),
                                                  )
                                              : '—',
                                          accentColor: darkScheme.tertiary,
                                        ),
                                      ),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: _buildMetricCard(
                                          icon: Icons.devices_rounded,
                                          label: engine.dict.value(
                                            'local_server_connected_clients',
                                          ),
                                          value: '${clients.length}',
                                          accentColor: darkScheme.secondary,
                                        ),
                                      ),
                                    ],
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
                                      Row(
                                        children: [
                                          const Icon(
                                            Icons.hub_rounded,
                                            size: 16,
                                            color: Colors.white70,
                                          ),
                                          const SizedBox(width: 8),
                                          Text(
                                            engine.dict.value(
                                              'ambient_recent_clients',
                                            ),
                                            style: const TextStyle(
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
                                        Text(
                                          engine.dict.value(
                                            'ambient_no_clients_yet',
                                          ),
                                          style: const TextStyle(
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
