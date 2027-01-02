import 'dart:async';
import 'package:dynamic_color/dynamic_color.dart';
import 'package:firebase_analytics/firebase_analytics.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:geminilocal/pages/chat.dart';
import 'package:geminilocal/pages/chats.dart';
import 'package:geminilocal/pages/intro.dart';
import 'package:geminilocal/pages/settings.dart';
import 'package:geminilocal/pages/settings/ambient_server_dashboard.dart';
import 'package:geminilocal/pages/settings/model_llama.dart';
import 'package:geminilocal/services/keyboard_shortcuts_service.dart';
import 'package:geminilocal/services/runtime_policy.dart';
import 'package:m3x_geofence/m3x_geofence.dart';
import 'package:m3x_ui/m3x_ui.dart' show M3xWindowSizeClass;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'engine.dart';
import 'firebase_options.dart';




final GlobalKey<NavigatorState> paiosNavigatorKey = GlobalKey<NavigatorState>();
final GlobalKey<NavigatorState> appNavigatorKey = paiosNavigatorKey;

Future<void> _initFirebaseNonBlocking() async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
    return;
  }
  try {
    await Firebase.initializeApp(
      options: DefaultFirebaseOptions.currentPlatform,
    ).timeout(const Duration(seconds: 4));
  } catch (_) {}
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final Future<void> firebaseInitFuture = _initFirebaseNonBlocking();
  runApp(ChangeNotifierProvider(
    create: (context) => AIEngine(),
    child: MyApp(firebaseInitFuture: firebaseInitFuture),
  ));
}

class MyApp extends StatefulWidget {
  final Future<void>? firebaseInitFuture;
  const MyApp({super.key, this.firebaseInitFuture});
  @override
  MyAppState createState() => MyAppState();
}

class MyAppState extends State<MyApp> with WidgetsBindingObserver {
  static const MethodChannel _serverChannel =
      MethodChannel('page.puzzak.paios/server');

  AIEngine? _engine;
  int? _lastWrittenPrimary;
  int? _lastWrittenSurface;
  int? _lastWrittenOnSurface;
  bool _pendingAmbientDashboardPush = false;
  String? _pendingLaunchTarget;
  bool _isNavigatingLaunchTarget = false;

  void _onExternalClientConnected() {
    final engine = _engine;
    if (!mounted ||
        engine == null ||
        engine.isBubbleMode ||
        !engine.localServerAutoDashboard ||
        AmbientServerDashboardPage.isOpen ||
        !engine.isPhoneIdleForAmbientDashboard ||
        _pendingAmbientDashboardPush) {
      return;
    }
    _pendingAmbientDashboardPush = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _pendingAmbientDashboardPush = false;
      final nav = paiosNavigatorKey.currentState;
      final currentEngine = _engine;
      if (!mounted ||
          nav == null ||
          currentEngine == null ||
          currentEngine.isBubbleMode ||
          !currentEngine.localServerAutoDashboard ||
          AmbientServerDashboardPage.isOpen ||
          !currentEngine.isPhoneIdleForAmbientDashboard) {
        return;
      }
      nav.push(
        MaterialPageRoute(
          builder: (_) => const AmbientServerDashboardPage(),
          settings: const RouteSettings(name: 'AmbientServerDashboardPage'),
        ),
      );
    });
  }

  void _onBackgroundInferenceBlocked(String client) {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return;
    }
    unawaited(() async {
      try {
        await _serverChannel.invokeMethod<void>(
          'showBackgroundWakeNotification',
          <String, dynamic>{'client': client},
        );
      } catch (_) {}
    }());
  }

  Future<dynamic> _handleServerChannelCall(MethodCall call) async {
    if (call.method == 'onLaunchTarget') {
      final args = call.arguments;
      final target = args is Map ? args['target']?.toString().trim() : null;
      if (target != null && target.isNotEmpty) {
        _queueLaunchTarget(target);
        return true;
      }
    }
    return null;
  }

  Future<void> _checkPendingLaunchTarget() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return;
    }
    try {
      final target =
          await _serverChannel.invokeMethod<String>('getPendingLaunchTarget');
      if (!mounted || target == null || target.trim().isEmpty) return;
      _queueLaunchTarget(target.trim());
    } catch (_) {}
  }

  void _queueLaunchTarget(String target) {
    _pendingLaunchTarget = target;
    _flushPendingLaunchTargetIfReady();
  }

  void _flushPendingLaunchTargetIfReady() {
    final target = _pendingLaunchTarget;
    final engine = _engine;
    if (!mounted ||
        target == null ||
        _isNavigatingLaunchTarget ||
        engine == null ||
        !engine.appStarted ||
        engine.firstLaunch ||
        engine.isBubbleMode) {
      return;
    }
    _pendingLaunchTarget = null;
    if (target == 'model_llama') {
      _isNavigatingLaunchTarget = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _isNavigatingLaunchTarget = false;
        final nav = paiosNavigatorKey.currentState;
        if (nav == null || !mounted) return;
        bool alreadyOpen = false;
        nav.popUntil((route) {
          if (route.settings.name == 'LlamaModelSettingsPage') {
            alreadyOpen = true;
            return true;
          }
          return route.isFirst;
        });
        if (!alreadyOpen) {
          final BuildContext? ctx = paiosNavigatorKey.currentContext;
          final bool isSplit = ctx != null &&
              M3xWindowSizeClass.fromWidth(MediaQuery.sizeOf(ctx).width)
                  .isSplit;
          if (isSplit) {
            nav.push(
              MaterialPageRoute<void>(
                builder: (_) => SettingsPage(
                  initialSection: SettingsSection.model,
                  initialDetailSubpageBuilder: (_) =>
                      const LlamaModelSettingsPage(embedded: true),
                  initialDetailSubpageName: 'LlamaModelSettingsPage',
                ),
                settings: const RouteSettings(name: 'SettingsPage'),
              ),
            );
          } else {
            nav.push(
              MaterialPageRoute(
                builder: (_) => const LlamaModelSettingsPage(),
                settings: const RouteSettings(name: 'LlamaModelSettingsPage'),
              ),
            );
          }
        }
      });
    }
  }

  void _openAssistantChat() {
    void pushChat() {
      final nav = appNavigatorKey.currentState;
      if (nav == null || !mounted) return;
      nav.popUntil((route) => route.isFirst);
      final engine = _engine;
      if (engine != null &&
          !engine.firstLaunch &&
          engine.currentChat != "0" &&
          engine.chats.containsKey(engine.currentChat)) {
        // ChatsPage's M3xAdaptiveMasterDetail automatically opens currentChat
        // in compact or split-pane mode without pushing a duplicate route.
        engine.notify();
        return;
      }
      nav.push(
        MaterialPageRoute(
          builder: (_) => const ChatPage(),
          settings: const RouteSettings(name: 'ChatPage'),
        ),
      );
    }

    if (appNavigatorKey.currentState != null) {
      pushChat();
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) => pushChat());
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    HardwareKeyboard.instance.addHandler(_handleGlobalKeyEvent);
    final engine = Provider.of<AIEngine>(context, listen: false);
    _engine = engine;
    engine.onOpenAssistantChat = _openAssistantChat;
    engine.onExternalClientConnected = _onExternalClientConnected;
    engine.onBackgroundInferenceBlocked = _onBackgroundInferenceBlocked;
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      _serverChannel.setMethodCallHandler(_handleServerChannelCall);
      unawaited(_checkPendingLaunchTarget());
    }
    engine.start();
    widget.firebaseInitFuture?.whenComplete(() {
      if (!mounted) return;
      if (Firebase.apps.isNotEmpty) {
        unawaited(engine.logger.syncCollectionWithFirebase());
      }
      setState(() {});
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _engine?.setAppInBackground(state != AppLifecycleState.resumed);
    if (state == AppLifecycleState.resumed) {
      _engine?.onAppResumed();
      unawaited(_checkPendingLaunchTarget());
    }
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_handleGlobalKeyEvent);
    WidgetsBinding.instance.removeObserver(this);
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      _serverChannel.setMethodCallHandler(null);
    }
    if (_engine?.onOpenAssistantChat == _openAssistantChat) {
      _engine?.onOpenAssistantChat = null;
    }
    if (_engine?.onExternalClientConnected == _onExternalClientConnected) {
      _engine?.onExternalClientConnected = null;
    }
    if (_engine?.onBackgroundInferenceBlocked == _onBackgroundInferenceBlocked) {
      _engine?.onBackgroundInferenceBlocked = null;
    }
    super.dispose();
  }

  void _persistThemeColorsIfChanged(ColorScheme activeDark) {
    final primary = activeDark.primary.toARGB32();
    final surface = activeDark.surface.toARGB32();
    final onSurface = activeDark.onSurface.toARGB32();
    if (_lastWrittenPrimary == primary &&
        _lastWrittenSurface == surface &&
        _lastWrittenOnSurface == onSurface) {
      return;
    }
    _lastWrittenPrimary = primary;
    _lastWrittenSurface = surface;
    _lastWrittenOnSurface = onSurface;
    SharedPreferences.getInstance().then((prefs) {
      if (prefs.getInt('theme_color_primary') != primary) {
        prefs.setInt('theme_color_primary', primary);
      }
      if (prefs.getInt('theme_color_surface') != surface) {
        prefs.setInt('theme_color_surface', surface);
      }
      if (prefs.getInt('theme_color_background') != surface) {
        prefs.setInt('theme_color_background', surface);
      }
      if (prefs.getInt('theme_color_on_surface') != onSurface) {
        prefs.setInt('theme_color_on_surface', onSurface);
      }
    }).catchError((_) {});
  }
  String? _topRouteName(NavigatorState navigator) {
    String? name;
    navigator.popUntil((Route<dynamic> route) {
      name = route.settings.name;
      return true;
    });
    return name;
  }

  void _openSettingsPage({bool clearForward = true}) {
    final NavigatorState? nav = paiosNavigatorKey.currentState;
    if (nav == null) return;
    if (_topRouteName(nav) == 'SettingsPage') return;
    if (clearForward) {
      PaiosNavigationHistory.instance.clearForward();
    }
    nav.push(
      MaterialPageRoute<void>(
        builder: (_) => const SettingsPage(),
        settings: const RouteSettings(name: 'SettingsPage'),
      ),
    );
  }

  bool _handleGlobalKeyEvent(KeyEvent event) {
    if (event is! KeyDownEvent) return false;
    if (PaiosShortcutDispatcher.instance.isCapturingShortcut) return false;
    final engine = _engine;
    if (engine == null || !engine.appStarted || engine.firstLaunch) {
      return false;
    }
    for (final action in PaiosShortcutAction.values) {
      if (!engine.config.shortcutFor(action).matchesEvent(event)) {
        continue;
      }
      switch (action) {
        case PaiosShortcutAction.navigateBack:
          _handleGlobalBack();
          return true;
        case PaiosShortcutAction.navigateForward:
          PaiosNavigationHistory.instance.goForward();
          return true;
        case PaiosShortcutAction.openSettings:
          if (!engine.isBubbleMode) {
            _openSettingsPage();
          }
          return true;
        case PaiosShortcutAction.newChat:
          PaiosShortcutDispatcher.instance.onNewChat?.call();
          return true;
        case PaiosShortcutAction.toggleSidebar:
          PaiosShortcutDispatcher.instance.onToggleSidebar?.call();
          return true;
        case PaiosShortcutAction.switchModel:
          PaiosShortcutDispatcher.instance.onSwitchModel?.call();
          return true;
        case PaiosShortcutAction.focusComposer:
          PaiosShortcutDispatcher.instance.onFocusComposer?.call();
          return true;
      }
    }
    return false;
  }

  void _handleGlobalBack() {
    final NavigatorState? rootNavigator = paiosNavigatorKey.currentState;
    final BuildContext? focusContext =
        FocusManager.instance.primaryFocus?.context;
    final NavigatorState? focusedNavigator =
        focusContext != null ? Navigator.maybeOf(focusContext) : null;

    if (focusedNavigator != null &&
        focusedNavigator != rootNavigator &&
        focusedNavigator.canPop()) {
      unawaited(focusedNavigator.maybePop());
      return;
    }

    if (rootNavigator != null) {
      final String? topName = _topRouteName(rootNavigator);
      unawaited(rootNavigator.maybePop().then((bool popped) {
        if (popped && topName == 'SettingsPage') {
          PaiosNavigationHistory.instance.recordPopped(
            'settings_page',
            () => _openSettingsPage(clearForward: false),
          );
        }
      }));
    }
  }

  @override
  Widget build(BuildContext context) {
    FirebaseAnalytics? analytics;
    try {
      if (Firebase.apps.isNotEmpty) {
        analytics = FirebaseAnalytics.instance;
      }
    } catch (_) {}
    final defaultLightColorScheme = ColorScheme.fromSeed(
      seedColor: Colors.teal,
      brightness: Brightness.light,
    );
    final defaultDarkColorScheme = ColorScheme.fromSeed(
      seedColor: Colors.teal,
      brightness: Brightness.dark,
    );
    ThemeData themeData (colorSheme){
      return ThemeData(
        colorScheme: colorSheme,
        pageTransitionsTheme: const PageTransitionsTheme(
          builders: {
            TargetPlatform.android: PredictiveBackPageTransitionsBuilder(),
          },
        ),
        cardTheme: CardThemeData(
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(20),
            ),
            clipBehavior: Clip.hardEdge,
        ),
        useMaterial3: true,
      );
    }
    return DynamicColorBuilder(builder: (lightColorScheme, darkColorScheme) {
      final activeDark = darkColorScheme ?? defaultDarkColorScheme;
      _persistThemeColorsIfChanged(activeDark);
      return MaterialApp(
        navigatorKey: paiosNavigatorKey,
        actions: <Type, Action<Intent>>{
          ...WidgetsApp.defaultActions,
          DismissIntent: CallbackAction<DismissIntent>(
            onInvoke: (DismissIntent intent) {
              _handleGlobalBack();
              return null;
            },
          ),
        },
        navigatorObservers: [
          if (analytics != null && (_engine?.analytics ?? false))
            FirebaseAnalyticsObserver(
              analytics: analytics,
              nameExtractor: (settings) => settings.name,
            ),
        ],
        theme: themeData(lightColorScheme ?? defaultLightColorScheme),
        darkTheme: themeData(darkColorScheme ?? defaultDarkColorScheme),
        themeMode: ThemeMode.system,
        debugShowCheckedModeBanner: kDebugMode,
        builder: (context, child) {
          final engine = _engine ?? Provider.of<AIEngine>(context, listen: false);
          engine.updateThemeSnapshot(Theme.of(context).colorScheme);
          return Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: (PointerDownEvent event) {
              if (!AmbientServerDashboardPage.isOpen) {
                engine.recordPhoneUserInteraction();
              }
              if ((event.buttons & kBackMouseButton) != 0) {
                _handleGlobalBack();
              } else if ((event.buttons & kForwardMouseButton) != 0) {
                PaiosNavigationHistory.instance.goForward();
              }
            },
            child: child ?? const SizedBox.shrink(),
          );
        },
        initialRoute: 'ChatsPage',
        onGenerateRoute: (settings) {
          return MaterialPageRoute(
            settings: settings,
            builder: (context) {
              return Selector<
                  AIEngine,
                  ({
                    bool appStarted,
                    bool firstLaunch,
                    bool isBubbleMode,
                    bool hasPendingOpenAssistantChat,
                  })>(
                selector: (_, engine) => (
                  appStarted: engine.appStarted,
                  firstLaunch: engine.firstLaunch,
                  isBubbleMode: engine.isBubbleMode,
                  hasPendingOpenAssistantChat:
                      engine.hasPendingOpenAssistantChat,
                ),
                builder: (context, state, _) {
                  final engine =
                      _engine ?? Provider.of<AIEngine>(context, listen: false);
                  if (state.appStarted && state.hasPendingOpenAssistantChat) {
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      engine.flushPendingAssistantChatNavigation();
                    });
                  }
                  if (state.appStarted &&
                      _pendingLaunchTarget != null &&
                      !_isNavigatingLaunchTarget) {
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      _flushPendingLaunchTargetIfReady();
                    });
                  }
                  if (state.appStarted && state.isBubbleMode) {
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      final nav = paiosNavigatorKey.currentState;
                      if (nav != null && nav.canPop()) {
                        nav.popUntil((route) => route.isFirst);
                      }
                    });
                    return const ChatPage(embedded: true, isBubble: true);
                  }
                  final Widget activeChild;
                  if (!state.appStarted) {
                    activeChild = const Center(
                      key: ValueKey<String>('root_loading'),
                      child: CircularProgressIndicator(
                        strokeCap: StrokeCap.round,
                      ),
                    );
                  } else if (state.firstLaunch) {
                    activeChild = const SizedBox.expand(
                      key: ValueKey<String>('root_intro'),
                      child: IntroPage(),
                    );
                  } else {
                    activeChild = SizedBox.expand(
                      key: const ValueKey<String>('root_chats'),
                      child: M3xGeofenceGuard(
                        enabled: true,
                        config: buildRuntimeGeofenceConfig(engine),
                        child: const ChatsPage(),
                      ),
                    );
                  }
                  return AnimatedSwitcher(
                    duration: const Duration(milliseconds: 300),
                    switchInCurve: Curves.easeOut,
                    switchOutCurve: Curves.easeIn,
                    child: activeChild,
                  );
                },
              );
            },
          );
        },
      );
    });
  }
}