import 'dart:async';

import 'package:flutter/material.dart';
import 'package:geminilocal/controllers/paios_chat_controller.dart';
import 'package:geminilocal/controllers/remote_paios_controller.dart';
import 'package:geminilocal/pages/chats.dart';
import 'package:provider/provider.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const PaiosWebApp());
}

/// Root Material 3 application for the PAIOS Local AI Web UI.
///
/// Mounts the real PAIOS [ChatsPage] 2-pane M3X UI backed by
/// [RemotePaiosController] over HTTP/SSE, syncing the host phone's Material You
/// color scheme automatically.
class PaiosWebApp extends StatefulWidget {
  const PaiosWebApp({super.key});

  @override
  State<PaiosWebApp> createState() => _PaiosWebAppState();
}

class _PaiosWebAppState extends State<PaiosWebApp> {
  late final RemotePaiosController _controller;

  @override
  void initState() {
    super.initState();
    _controller = RemotePaiosController();
    unawaited(_controller.init());
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ChangeNotifierProvider<PaiosChatController>.value(
      value: _controller,
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, _) {
          final darkScheme = _controller.remoteDarkScheme ??
              ColorScheme.fromSeed(
                seedColor: const Color(0xFF7C83FF),
                brightness: Brightness.dark,
                surface: const Color(0xFF121212),
              );
          final lightScheme = _controller.remoteLightScheme ??
              ColorScheme.fromSeed(
                seedColor: const Color(0xFF4F46E5),
                brightness: Brightness.light,
              );

          return MaterialApp(
            title: 'PAIOS — Local AI',
            debugShowCheckedModeBanner: false,
            themeMode: _controller.remoteThemeMode,
            theme: ThemeData(
              useMaterial3: true,
              colorScheme: lightScheme,
              scaffoldBackgroundColor: lightScheme.surface,
            ),
            darkTheme: ThemeData(
              useMaterial3: true,
              colorScheme: darkScheme,
              scaffoldBackgroundColor: darkScheme.surface,
            ),
            home: const ChatsPage(),
          );
        },
      ),
    );
  }
}
