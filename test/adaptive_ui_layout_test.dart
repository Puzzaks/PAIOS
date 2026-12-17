import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geminilocal/engine.dart';
import 'package:geminilocal/pages/chat.dart';
import 'package:geminilocal/pages/chats.dart';
import 'package:geminilocal/pages/settings.dart';
import 'package:geminilocal/pages/settings/chat.dart';
import 'package:geminilocal/pages/settings/doc_explorer.dart';
import 'package:geminilocal/pages/settings/logs.dart';
import 'package:geminilocal/pages/settings/model.dart';
import 'package:geminilocal/services/demo_ai_service.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Map<String, dynamic> enTranslations;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Hive.openBox('paios_storage', bytes: Uint8List(0));
    final enRaw = await rootBundle.loadString('assets/translations/en.json');
    enTranslations = Map<String, dynamic>.from(jsonDecode(enRaw) as Map);
  });

  tearDownAll(() async {
    await Hive.close();
  });

  Future<AIEngine> createTestEngine() async {
    final box = Hive.box('paios_storage');
    await box.clear();
    final engine = AIEngine();
    engine.dict.locale = 'en';
    engine.dict.dictionary = {'en': enTranslations};
    engine.config.firstLaunch = false;
    engine.appStarted = true;
    await engine.setDemoMode(true, seedIfEmpty: true);
    if (engine.chats.isEmpty) {
      engine.chatData.chats = PaiosDemoService.buildDemoSeedChats();
    }
    return engine;
  }

  Future<void> setViewportSize(WidgetTester tester, Size size) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = size;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
  }

  group('Adaptive Master-Detail Layout Tests', () {
    testWidgets(
      'ChatsPage renders single-pane at 400x800, 2-pane split at 1200x800, and survives live resize 400 -> 1200 -> 400',
      (tester) async {
        final engine = await createTestEngine();

        await tester.pumpWidget(
          ChangeNotifierProvider<AIEngine>.value(
            value: engine,
            child: MaterialApp(
              theme: ThemeData(useMaterial3: true),
              home: const ChatsPage(),
            ),
          ),
        );

        // 1. Phone (400x800): single-pane master list only
        await setViewportSize(tester, const Size(400, 800));
        expect(
          find.byKey(const ValueKey<String>('chats_master_scaffold')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('chats_empty_detail_pane')),
          findsNothing,
        );
        expect(find.byType(ChatPage), findsNothing);
        expect(tester.takeException(), isNull);

        // 2. Live resize to Desktop (1200x800): 2-pane split with master + empty detail hero
        await setViewportSize(tester, const Size(1200, 800));
        expect(
          find.byKey(const ValueKey<String>('chats_master_scaffold')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('chats_empty_detail_pane')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);

        // 3. Tap "New Chat" in empty detail pane -> ChatPage appears side-by-side with master list
        await tester.tap(
          find.byKey(const ValueKey<String>('empty_detail_new_chat_btn')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(
          find.byKey(const ValueKey<String>('chats_master_scaffold')),
          findsOneWidget,
        );
        expect(find.byType(ChatPage), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('chat_toggle_sidebar_btn')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);

        // 4. Toggle sidebar collapse/expand on Desktop
        await tester.tap(
          find.byKey(const ValueKey<String>('chat_toggle_sidebar_btn')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(tester.takeException(), isNull);

        await tester.tap(
          find.byKey(const ValueKey<String>('chat_toggle_sidebar_btn')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(tester.takeException(), isNull);

        // 5. Live resize back to Phone (400x800): retains active ChatPage in compact single-pane without error
        await setViewportSize(tester, const Size(400, 800));
        expect(find.byType(ChatPage), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('chats_master_scaffold')),
          findsNothing,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'SettingsPage renders single-pane at 400x800 and 2-pane split at 1200x800 with smooth section switching',
      (tester) async {
        final engine = await createTestEngine();

        await tester.pumpWidget(
          ChangeNotifierProvider<AIEngine>.value(
            value: engine,
            child: MaterialApp(
              theme: ThemeData(useMaterial3: true),
              home: const SettingsPage(),
            ),
          ),
        );

        // 1. Phone (400x800): single-pane settings list only
        await setViewportSize(tester, const Size(400, 800));
        expect(
          find.byKey(const ValueKey<String>('settings_master_scaffold')),
          findsOneWidget,
        );
        expect(find.byType(ModelSettings), findsNothing);
        expect(tester.takeException(), isNull);

        // 2. Desktop (1200x800): 2-pane split with settings master + embedded ModelSettings detail pane
        await setViewportSize(tester, const Size(1200, 800));
        expect(
          find.byKey(const ValueKey<String>('settings_master_scaffold')),
          findsOneWidget,
        );
        expect(find.byType(ModelSettings), findsOneWidget);
        expect(tester.takeException(), isNull);

        // 3. Scroll master pane and tap Logs row -> LogsPage opens smoothly in right pane
        final masterScrollable = find
            .descendant(
              of: find.byKey(const ValueKey<String>('settings_master_scaffold')),
              matching: find.byType(Scrollable),
            )
            .first;
        final logsTitle = engine.dict.value(
          engine.analytics ? 'logs_with_analytics' : 'logs_no_analytics',
        );
        final logsFinder = find.descendant(
          of: find.byKey(const ValueKey<String>('settings_master_scaffold')),
          matching: find.text(logsTitle),
        );
        await tester.scrollUntilVisible(
          logsFinder,
          200,
          scrollable: masterScrollable,
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        await tester.tap(logsFinder.first);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        expect(find.byType(LogsPage), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('settings_master_scaffold')),
          findsOneWidget,
        );
        expect(find.text('Demo Mode (Lorem Ipsum Simulator)'), findsOneWidget);
        expect(find.text('Reset Demo Chats'), findsOneWidget);
        expect(tester.takeException(), isNull);

        // 4. Resize back to Phone (400x800): LogsPage remains active cleanly in compact single-pane
        await setViewportSize(tester, const Size(400, 800));
        expect(find.byType(LogsPage), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('settings_master_scaffold')),
          findsNothing,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Wide-screen ChatSettings replaces detail pane inline and closes back to ChatPage cleanly',
      (tester) async {
        final engine = await createTestEngine();

        await tester.pumpWidget(
          ChangeNotifierProvider<AIEngine>.value(
            value: engine,
            child: MaterialApp(
              theme: ThemeData(useMaterial3: true),
              home: const ChatsPage(),
            ),
          ),
        );

        await setViewportSize(tester, const Size(1200, 800));

        // Open a new chat in split mode
        await tester.tap(
          find.byKey(const ValueKey<String>('empty_detail_new_chat_btn')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(find.byType(ChatPage), findsOneWidget);
        expect(find.byType(ChatSettingsPage), findsNothing);

        // Tap Chat Settings icon inside ChatPage -> replaces right detail pane inline
        await tester.tap(
          find.byKey(const ValueKey<String>('chat_settings_btn')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(find.byType(ChatSettingsPage), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('embedded_chat_settings_scaffold')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('chats_master_scaffold')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);

        // Tap back button in embedded ChatSettings -> smoothly returns to ChatPage
        await tester.tap(
          find.byKey(const ValueKey<String>('chat_settings_back_btn')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(find.byType(ChatPage), findsOneWidget);
        expect(find.byType(ChatSettingsPage), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Non-Android desktop hides Android-only Play Store and AICore rows',
      (tester) async {
        final engine = await createTestEngine();

        await tester.pumpWidget(
          ChangeNotifierProvider<AIEngine>.value(
            value: engine,
            child: MaterialApp(
              theme: ThemeData(useMaterial3: true),
              home: const SettingsPage(),
            ),
          ),
        );

        await setViewportSize(tester, const Size(1200, 800));

        // SettingsPage (master) + ModelSettings (default detail)
        expect(
          find.text(engine.dict.value('set_as_default_assistant')),
          findsNothing,
        );
        expect(
          find.text(engine.dict.value('review_play_store')),
          findsNothing,
        );
        expect(
          find.text(engine.dict.value('open_aicore_settings')),
          findsNothing,
        );
        expect(
          find.text(engine.dict.value('aicore_dev_settings')),
          findsNothing,
        );
        expect(
          find.text(engine.dict.value('join_aicore_beta')),
          findsNothing,
        );
        expect(tester.takeException(), isNull);

        // DocExplorerPage also hides Android-only AICore / Play Store buttons
        await tester.pumpWidget(
          ChangeNotifierProvider<AIEngine>.value(
            value: engine,
            child: MaterialApp(
              theme: ThemeData(useMaterial3: true),
              home: const DocExplorerPage(embedded: true),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(
          find.text(engine.dict.value('aicore_sys_settings')),
          findsNothing,
        );
        expect(
          find.text(engine.dict.value('check_play_store')),
          findsNothing,
        );
        expect(tester.takeException(), isNull);
      },
    );
  });
}
