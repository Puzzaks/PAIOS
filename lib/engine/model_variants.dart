part of '../engine.dart';

/// Immutable descriptor for an AICore Gemini Nano release-stage and preference
/// variant (e.g. `stable` / `full`) along with its availability status.
class PaiosModelVariant {
  final String releaseStage;
  final String preference;
  final int statusCode;
  final String status;
  final bool available;
  final String? baseModelName;
  final bool isActive;

  const PaiosModelVariant({
    required this.releaseStage,
    required this.preference,
    required this.statusCode,
    required this.status,
    required this.available,
    this.baseModelName,
    this.isActive = false,
  });

  bool get isDownloadable => status == 'downloadable';
  bool get isDownloading => status == 'downloading';
  bool get isUnavailable => status == 'unavailable';
  bool get isSwitchable => !isUnavailable;

  String get authorLabel => AIEngine.formatNanoAuthor({
        if (baseModelName != null) 'baseModelName': baseModelName,
      });

  String get internalModelName {
    final raw = baseModelName?.trim();
    if (raw == null ||
        raw.isEmpty ||
        raw.toLowerCase() == 'null' ||
        raw.toLowerCase() == 'unknown') {
      return '$releaseStage-$preference';
    }
    final lower = raw.toLowerCase();
    if (lower.startsWith('nano-')) {
      return 'gemini-$lower';
    }
    if (lower.contains('gemini-')) {
      return lower;
    }
    return lower;
  }

  PaiosModelVariant copyWith({
    String? releaseStage,
    String? preference,
    int? statusCode,
    String? status,
    bool? available,
    String? baseModelName,
    bool? isActive,
  }) {
    return PaiosModelVariant(
      releaseStage: releaseStage ?? this.releaseStage,
      preference: preference ?? this.preference,
      statusCode: statusCode ?? this.statusCode,
      status: status ?? this.status,
      available: available ?? this.available,
      baseModelName: baseModelName ?? this.baseModelName,
      isActive: isActive ?? this.isActive,
    );
  }

  /// Serializes this variant into a JSON-compatible map for UI/API transport.
  Map<String, dynamic> toMap() => {
        'releaseStage': releaseStage,
        'preference': preference,
        'statusCode': statusCode,
        'status': status,
        'available': available,
        'baseModelName': baseModelName,
        'internalModelName': internalModelName,
        'authorLabel': authorLabel,
        'isActive': isActive,
        'isSwitchable': isSwitchable,
        'isDownloadable': isDownloadable,
        'isDownloading': isDownloading,
      };

  /// Parses a native or wire map into a normalized `PaiosModelVariant`,
  /// reconciling missing status strings or numeric status codes.
  factory PaiosModelVariant.fromMap(Map<dynamic, dynamic> map) {
    final stage = AppConfig.normalizeReleaseStage(map['releaseStage']);
    final pref = AppConfig.normalizePreference(map['preference']);
    final rawStatus = map['status']?.toString().trim().toLowerCase();
    final rawCode = map['statusCode'];
    final int code = rawCode is num
        ? rawCode.toInt()
        : switch (rawStatus) {
            'available' => 3,
            'downloading' => 2,
            'downloadable' => 1,
            _ => (map['available'] == true ? 3 : 0),
          };
    final String status = (rawStatus != null &&
            (rawStatus == 'available' ||
                rawStatus == 'downloadable' ||
                rawStatus == 'downloading' ||
                rawStatus == 'unavailable'))
        ? rawStatus
        : switch (code) {
            3 => 'available',
            2 => 'downloading',
            1 => 'downloadable',
            _ => 'unavailable',
          };
    final bool avail = map['available'] is bool
        ? map['available'] as bool
        : (status == 'available' || code == 3);
    final rawName = map['baseModelName']?.toString().trim();
    final String? name = (rawName != null &&
            rawName.isNotEmpty &&
            rawName.toLowerCase() != 'null' &&
            rawName.toLowerCase() != 'unknown')
        ? rawName
        : null;
    final bool active = map['isActive'] == true;
    return PaiosModelVariant(
      releaseStage: stage,
      preference: pref,
      statusCode: code,
      status: status,
      available: avail,
      baseModelName: name,
      isActive: active,
    );
  }
}

/// Immutable download progress snapshot for a single AICore model variant,
/// keyed by `releaseStage:preference`.
class PaiosVariantDownloadState {
  final String releaseStage;
  final String preference;
  final String variantKey;
  final String status;
  final int bytesDownloaded;
  final int totalBytes;
  final double bytesPerSec;
  final String? error;

  const PaiosVariantDownloadState({
    required this.releaseStage,
    required this.preference,
    String? variantKey,
    this.status = 'idle',
    this.bytesDownloaded = 0,
    this.totalBytes = 0,
    this.bytesPerSec = 0.0,
    this.error,
  }) : variantKey = variantKey ?? '$releaseStage:$preference';

  double get progress {
    if (status == 'completed') return 1.0;
    if (totalBytes <= 0 || bytesDownloaded <= 0) return 0.0;
    return (bytesDownloaded / totalBytes).clamp(0.0, 1.0);
  }

  int get remainingBytes {
    if (totalBytes <= 0) return 0;
    final diff = totalBytes - bytesDownloaded;
    return diff > 0 ? diff : 0;
  }

  bool get isDownloading => status == 'started' || status == 'downloading';
  bool get isCompleted => status == 'completed';
  bool get isFailed => status == 'failed';

  PaiosVariantDownloadState copyWith({
    String? releaseStage,
    String? preference,
    String? variantKey,
    String? status,
    int? bytesDownloaded,
    int? totalBytes,
    double? bytesPerSec,
    String? error,
    bool clearError = false,
  }) {
    final nextStage = releaseStage ?? this.releaseStage;
    final nextPref = preference ?? this.preference;
    return PaiosVariantDownloadState(
      releaseStage: nextStage,
      preference: nextPref,
      variantKey: variantKey ?? '$nextStage:$nextPref',
      status: status ?? this.status,
      bytesDownloaded: bytesDownloaded ?? this.bytesDownloaded,
      totalBytes: totalBytes ?? this.totalBytes,
      bytesPerSec: bytesPerSec ?? this.bytesPerSec,
      error: clearError ? null : (error ?? this.error),
    );
  }
}

