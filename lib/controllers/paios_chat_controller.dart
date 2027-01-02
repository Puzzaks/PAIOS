import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:geminilocal/parts/translator.dart';
import 'package:geminilocal/services/inference_backend.dart';

export 'package:geminilocal/services/inference_backend.dart';

/// No-op `ValueListenable<int>` returned for controllers without stream ticks.
class _StaticZeroListenable implements ValueListenable<int> {
  const _StaticZeroListenable();

  @override
  int get value => 0;

  @override
  void addListener(VoidCallback listener) {}

  @override
  void removeListener(VoidCallback listener) {}
}

/// Optional interface implemented by controllers (such as `AIEngine`) that emit
/// high-frequency streaming token, thought-chunk, and prefill updates on a
/// dedicated [ValueListenable] instead of notifying the entire widget tree.
abstract interface class PaiosStreamTickProvider {
  ValueListenable<int> get streamTick;
}

/// Uniform access to [streamTick] on any [PaiosChatController] without forcing
/// remote/web implementations to override it.
extension PaiosChatControllerStreamTick on PaiosChatController {
  ValueListenable<int> get streamTick {
    final Object self = this;
    if (self is PaiosStreamTickProvider) {
      return self.streamTick;
    }
    return const _StaticZeroListenable();
  }
}

/// Platform-agnostic controller contract for the PAIOS chat interface.
///
/// Implemented natively by `AIEngine` on Android/Desktop/VM and by remote
/// web controllers on Flutter Web without importing `dart:io`.
abstract class PaiosChatController extends ChangeNotifier {
  PaiosBackendState get backendState => const PaiosBackendState(
        id: PaiosBackendId.aicore,
        isReady: false,
        activeModelName: '',
        statusMessage: '',
        capabilities: PaiosBackendCapabilities(
          supportsVision: false,
          supportsAudio: false,
          supportsThinking: false,
          supportsBackgroundExecution: false,
          supportsIsolatedSubagent: false,
          requiresAndroid: true,
        ),
      );
  bool get isBackendReady => backendState.isReady;
  bool get supportsImageAttachment => backendState.supportsVision;
  String get activeModelName => backendState.activeModelName;

  String get assistantAuthorLabel;
  String? get lastImagePath;
  Map get chats;
  List get context;
  set context(List value);
  int get contextSize;
  set contextSize(int value);
  int get cumulativeGenerationMs;
  int get cumulativeTokenCount;
  String get currentChat;
  set currentChat(String value);
  String get currentThoughtChunk;
  Dictionary get dict;
  bool get downsampleImages;
  List<({String id, String name, String description})>
      get enabledMcpMentionTargets => const [];
  bool get isAiCoreAvailable;
  bool get isContinuing;
  bool get isDemoMode;
  bool get isError;
  bool get isGenerating;
  bool get isLoading;
  set isLoading(bool value);
  bool get isSpeechAvailable;
  bool get isSwitchingModelConfig;
  bool get isVoiceListening;
  bool get isVoiceSpeaking;
  String get lastPrompt;
  List get modelDownloadLog;
  Map get modelInfo;
  Uint8List? get pendingImageBytes;
  set pendingImageBytes(Uint8List? value);
  String? get pendingImageName;
  set pendingImageName(String? value);
  TextEditingController get prompt;
  int? get responseGenerationTimeMs;
  int? get responseTokenCount;
  String get responseText;
  ScrollController get scroller;
  bool get showPerformanceStats => false;
  int? get speakingMessageIndex;
  String get status;
  DateTime? get streamingMessageTime;
  DateTime? get streamingUserMessageTime;
  double get voiceRmsDb;
  bool get isRemoteDisconnected;
  String? get remoteBaseUrl;

  Future<void> cancelGeneration();
  Future<void> cancelVoiceInput();
  Future<void> checkEngine({bool isAutoRetry = false});
  void clearImageAttachment();
  Future<void> generateStream();
  Future<void> pickImageAttachment();
  dynamic scrollChatlog(Duration speed);
  Future<void> selectChat(String chatId);
  Future<void> setDemoMode(bool enabled, {bool seedIfEmpty = true});
  Future<void> speakMessage(String rawText, {int? messageIndex});
  void startNewChat();
  Future<void> stopSpeaking();
  Future<void> stopVoiceInput();
  Future<void> toggleVoiceInput();
  Future<void> reconnectRemote();
}
