/// Barrel library preserving backwards-compatible PAIOS UI primitives (`Cards`, `CardContents`,
/// `Category`, `text`/`TextPart`, `ThoughtProcessBubble`, `ToolCallBubble`, and chat helpers).
library;

import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:m3x_chat/m3x_chat.dart';
import 'package:m3x_mesh/m3x_mesh.dart';
import 'package:geminilocal/controllers/paios_chat_controller.dart';
import 'package:geminilocal/parts/translator.dart';
import 'platform_bridge_stub.dart'
    if (dart.library.io) 'platform_bridge_io.dart';
import 'elements/chat_markdown_helpers.dart';
import 'elements/chat_message_actions.dart';

export 'elements/cards.dart';
export 'elements/card_contents.dart';
export 'elements/chat_markdown_helpers.dart'
    show handleGeminiHandoffOutcome, formatTimeAgo;
export 'elements/chat_message_actions.dart' show TapRevealAiMessage;

part 'thought_process_bubble.dart';
part 'tool_call_bubble.dart';
part 'elements/chatlog_builder.dart';
