/// Web / non-IO stub for [DartParallelDownloader].
///
/// Mirrors the public API of `dart_parallel_downloader_io.dart` without
/// importing `dart:io`, allowing `flutter build web` to compile cleanly.
library;

typedef DartParallelDownloadProgressCallback = void Function(
  int receivedBytes,
  int totalBytes,
  double instantBytesPerSec,
);

class DownloadCancelledException implements Exception {
  final String message;

  const DownloadCancelledException([this.message = 'Download cancelled.']);

  @override
  String toString() => message;
}

class DartParallelDownloadResult {
  final String path;
  final int receivedBytes;
  final int totalBytes;
  final bool usedParallel;
  final bool resumed;

  const DartParallelDownloadResult({
    required this.path,
    required this.receivedBytes,
    required this.totalBytes,
    required this.usedParallel,
    this.resumed = false,
  });
}

class DartParallelDownloader {
  final int connections;
  final int minParallelBytes;
  final int writeBufferBytes;
  final int maxRedirects;
  final int maxChunkRetries;
  final bool Function(Uri uri)? authHostMatcher;

  bool _cancelled = false;

  DartParallelDownloader({
    this.connections = 8,
    this.minParallelBytes = 16 * 1024 * 1024,
    this.writeBufferBytes = 1024 * 1024,
    this.maxRedirects = 8,
    this.maxChunkRetries = 4,
    this.authHostMatcher,
  });

  bool get isCancelled => _cancelled;

  static bool shouldSendAuthHeader(Uri uri) {
    final host = uri.host.toLowerCase();
    return host == 'huggingface.co' || host.endsWith('.huggingface.co');
  }

  Future<DartParallelDownloadResult> download({
    required String url,
    required String finalPath,
    String? hfToken,
    int expectedBytes = 0,
    bool renameOnComplete = false,
    DartParallelDownloadProgressCallback? onProgress,
  }) async {
    throw UnsupportedError(
      'DartParallelDownloader is not supported on this platform.',
    );
  }

  void cancel({bool deletePartial = false}) {
    _cancelled = true;
  }
}
