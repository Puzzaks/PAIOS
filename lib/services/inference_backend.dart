/// Unified inference backend identifiers, capability metadata, and immutable
/// state snapshots shared across native (`AIEngine`) and remote/web
/// (`RemotePaiosController`) controllers.
library;

/// Supported PAIOS inference backends.
enum PaiosBackendId {
  aicore,
  llamaCpp,
  remoteApi;

  /// Parses the persisted / wire configuration string into a [PaiosBackendId].
  ///
  /// `'llama_cpp'` -> [PaiosBackendId.llamaCpp],
  /// `'remote_api'` -> [PaiosBackendId.remoteApi],
  /// all other values -> [PaiosBackendId.aicore].
  static PaiosBackendId fromConfigString(String raw) {
    switch (raw.trim().toLowerCase()) {
      case 'llama_cpp':
        return PaiosBackendId.llamaCpp;
      case 'remote_api':
        return PaiosBackendId.remoteApi;
      default:
        return PaiosBackendId.aicore;
    }
  }

  /// Canonical configuration / wire value for this backend.
  String get configValue {
    switch (this) {
      case PaiosBackendId.aicore:
        return 'aicore';
      case PaiosBackendId.llamaCpp:
        return 'llama_cpp';
      case PaiosBackendId.remoteApi:
        return 'remote_api';
    }
  }
}

/// Immutable capability matrix for an active inference backend.
class PaiosBackendCapabilities {
  final bool supportsVision;
  final bool supportsAudio;
  final bool supportsThinking;
  final bool supportsBackgroundExecution;
  final bool supportsIsolatedSubagent;
  final bool requiresAndroid;

  const PaiosBackendCapabilities({
    this.supportsVision = false,
    this.supportsAudio = false,
    this.supportsThinking = false,
    this.supportsBackgroundExecution = false,
    this.supportsIsolatedSubagent = false,
    this.requiresAndroid = false,
  });

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is PaiosBackendCapabilities &&
        other.supportsVision == supportsVision &&
        other.supportsAudio == supportsAudio &&
        other.supportsThinking == supportsThinking &&
        other.supportsBackgroundExecution == supportsBackgroundExecution &&
        other.supportsIsolatedSubagent == supportsIsolatedSubagent &&
        other.requiresAndroid == requiresAndroid;
  }

  @override
  int get hashCode => Object.hash(
        supportsVision,
        supportsAudio,
        supportsThinking,
        supportsBackgroundExecution,
        supportsIsolatedSubagent,
        requiresAndroid,
      );

  @override
  String toString() =>
      'PaiosBackendCapabilities('
      'supportsVision: $supportsVision, '
      'supportsAudio: $supportsAudio, '
      'supportsThinking: $supportsThinking, '
      'supportsBackgroundExecution: $supportsBackgroundExecution, '
      'supportsIsolatedSubagent: $supportsIsolatedSubagent, '
      'requiresAndroid: $requiresAndroid)';
}

/// Immutable snapshot describing the currently active inference backend.
class PaiosBackendState {
  final PaiosBackendId id;
  final bool isReady;
  final String activeModelName;
  final String statusMessage;
  final PaiosBackendCapabilities capabilities;

  const PaiosBackendState({
    required this.id,
    required this.isReady,
    required this.activeModelName,
    required this.statusMessage,
    required this.capabilities,
  });

  bool get isAiCore => id == PaiosBackendId.aicore;
  bool get isLlama => id == PaiosBackendId.llamaCpp;
  bool get isRemoteApi => id == PaiosBackendId.remoteApi;
  bool get supportsVision => capabilities.supportsVision;
  bool get supportsThinking => capabilities.supportsThinking;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is PaiosBackendState &&
        other.id == id &&
        other.isReady == isReady &&
        other.activeModelName == activeModelName &&
        other.statusMessage == statusMessage &&
        other.capabilities == capabilities;
  }

  @override
  int get hashCode => Object.hash(
        id,
        isReady,
        activeModelName,
        statusMessage,
        capabilities,
      );

  @override
  String toString() =>
      'PaiosBackendState('
      'id: $id, '
      'isReady: $isReady, '
      'activeModelName: $activeModelName, '
      'statusMessage: $statusMessage, '
      'capabilities: $capabilities)';
}
