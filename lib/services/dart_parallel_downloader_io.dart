import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

typedef DartParallelDownloadProgressCallback = void Function(
  int receivedBytes,
  int totalBytes,
  double instantBytesPerSec,
);

/// Thrown when an active `DartParallelDownloader` transfer is cancelled.
class DownloadCancelledException implements Exception {
  final String message;

  const DownloadCancelledException([this.message = 'Download cancelled.']);

  @override
  String toString() => message;
}

/// Final summary returned when `DartParallelDownloader.download` completes.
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

/// Resolved URL, content length, and HTTP Range capability from target probing.
class _ProbeResult {
  final Uri resolvedUri;
  final int totalBytes;
  final bool acceptRanges;

  const _ProbeResult({
    required this.resolvedUri,
    required this.totalBytes,
    required this.acceptRanges,
  });
}

/// Final URI and open HTTP response after manually following redirects.
class _RedirectResponse {
  final Uri uri;
  final HttpClientResponse response;

  const _RedirectResponse({
    required this.uri,
    required this.response,
  });
}

/// Multi-connection HTTP Range downloader for desktop/IO platforms.
///
/// Splits eligible downloads into [connections] parallel `Range` workers, each
/// writing sequentially into its own per-chunk file (`$finalPath.part.$i`)
/// with an in-memory buffer to avoid NTFS sparse-hole zero-fill stalls,
/// validated via atomic JSON sidecar metadata (`.part.meta`). On completion,
/// chunks are sequentially merged into `$finalPath.part` in 4 MB blocks while
/// deleting each merged chunk file to minimize peak disk usage. Includes
/// host-scoped Hugging Face `Authorization` handling across CDN redirects and
/// Windows-safe handle teardown on cancellation.
class DartParallelDownloader {
  static const Set<int> _redirectStatusCodes = <int>{301, 302, 303, 307, 308};
  static const int _mergeBufferBytes = 4 * 1024 * 1024;
  static final RegExp _chunkSuffixRegex = RegExp(r'^\d+$');
  static final RegExp _contentRangeTotalRegex = RegExp(
    r'bytes\s+\d+-\d+/(\d+)',
    caseSensitive: false,
  );

  final int connections;
  final int minParallelBytes;
  final int writeBufferBytes;
  final int maxRedirects;
  final int maxChunkRetries;
  final bool Function(Uri uri)? authHostMatcher;

  bool _cancelled = false;
  bool _deletePartialOnCancel = false;
  HttpClient? _httpClient;

  DartParallelDownloader({
    this.connections = 8,
    this.minParallelBytes = 16 * 1024 * 1024,
    this.writeBufferBytes = 1024 * 1024,
    this.maxRedirects = 8,
    this.maxChunkRetries = 4,
    this.authHostMatcher,
  })  : assert(connections >= 1),
        assert(writeBufferBytes > 0),
        assert(maxRedirects >= 0),
        assert(maxChunkRetries >= 0);

  bool get isCancelled => _cancelled;

  /// Returns `true` only for `huggingface.co` and its subdomains so bearer
  /// tokens are never leaked to third-party CDN hosts on redirect.
  static bool shouldSendAuthHeader(Uri uri) {
    final host = uri.host.toLowerCase();
    return host == 'huggingface.co' || host.endsWith('.huggingface.co');
  }

  bool _allowsAuth(Uri uri) =>
      authHostMatcher != null ? authHostMatcher!(uri) : shouldSendAuthHeader(uri);

  void _applyAuthIfAllowed(
    HttpClientRequest request,
    Uri uri,
    String? hfToken,
  ) {
    final token = hfToken?.trim();
    if (token != null && token.isNotEmpty && _allowsAuth(uri)) {
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    }
  }

  static int _parseContentLength(HttpClientResponse response) {
    if (response.contentLength > 0) {
      return response.contentLength;
    }
    final raw = response.headers.value(HttpHeaders.contentLengthHeader);
    if (raw != null) {
      final parsed = int.tryParse(raw.trim());
      if (parsed != null && parsed > 0) {
        return parsed;
      }
    }
    return -1;
  }

  static Future<void> _drainSafely(HttpClientResponse response) async {
    try {
      await response.drain<void>();
    } catch (_) {
      // Ignore stream drain errors during redirect/error teardown.
    }
  }

  static Future<void> _abortResponse(HttpClientResponse response) async {
    try {
      final sub = response.listen((_) {}, onError: (_) {});
      await sub.cancel();
    } catch (_) {
      // Ignore abort errors when discarding an unwanted response body.
    }
  }

  /// Follows HTTP redirects manually up to `maxRedirects`, stripping the HF
  /// `Authorization` header whenever a redirect leaves an allowed host.
  Future<_RedirectResponse> _openWithRedirects(
    HttpClient client,
    String method,
    Uri startUri, {
    String? hfToken,
    Map<String, String>? headers,
  }) async {
    Uri currentUri = startUri;
    for (int hop = 0; hop <= maxRedirects; hop++) {
      if (_cancelled) {
        throw const DownloadCancelledException();
      }
      final request = await client.openUrl(method, currentUri);
      request.followRedirects = false;
      _applyAuthIfAllowed(request, currentUri, hfToken);
      if (headers != null) {
        headers.forEach(request.headers.set);
      }

      final response = await request.close();
      if (_redirectStatusCodes.contains(response.statusCode)) {
        final location = response.headers.value(HttpHeaders.locationHeader);
        await _drainSafely(response);
        if (location == null || location.trim().isEmpty) {
          throw HttpException(
            'Redirect without Location header (HTTP ${response.statusCode}).',
            uri: currentUri,
          );
        }
        if (hop == maxRedirects) {
          throw HttpException(
            'Too many redirects (>$maxRedirects).',
            uri: currentUri,
          );
        }
        currentUri = currentUri.resolve(location.trim());
        continue;
      }

      return _RedirectResponse(uri: currentUri, response: response);
    }

    throw HttpException(
      'Too many redirects (>$maxRedirects).',
      uri: currentUri,
    );
  }

  /// Probes the target via `HEAD` (falling back to `GET Range: bytes=0-0`) to
  /// resolve CDN redirects, total size, and byte-range support.
  Future<_ProbeResult> _probeTarget(
    HttpClient client,
    Uri originalUri, {
    String? hfToken,
    int expectedBytes = 0,
  }) async {
    Uri? headUri;
    int headStatus = -1;
    int headLength = -1;
    bool headAcceptRanges = false;

    try {
      final headResult = await _openWithRedirects(
        client,
        'HEAD',
        originalUri,
        hfToken: hfToken,
      );
      headUri = headResult.uri;
      headStatus = headResult.response.statusCode;
      headLength = _parseContentLength(headResult.response);
      headAcceptRanges = headResult.response.headers
              .value(HttpHeaders.acceptRangesHeader)
              ?.toLowerCase()
              .contains('bytes') ??
          false;
      await _drainSafely(headResult.response);

      if (headStatus == 401 || headStatus == 403) {
        throw HttpException(
          'Download failed (HTTP $headStatus).',
          uri: headUri,
        );
      }
      if (headStatus >= 200 &&
          headStatus < 300 &&
          headAcceptRanges &&
          headLength > 0) {
        return _ProbeResult(
          resolvedUri: headUri,
          totalBytes: headLength,
          acceptRanges: true,
        );
      }
    } on DownloadCancelledException {
      rethrow;
    } on HttpException {
      if (headStatus == 401 || headStatus == 403) {
        rethrow;
      }
      // Fall through to GET Range: bytes=0-0 probe.
    } catch (_) {
      if (_cancelled) {
        throw const DownloadCancelledException();
      }
      // Fall through to GET Range: bytes=0-0 probe.
    }

    // Fallback probe: GET Range: bytes=0-0.
    final Uri probeStart =
        (headUri != null && headStatus >= 200 && headStatus < 300)
            ? headUri
            : originalUri;
    final rangeResult = await _openWithRedirects(
      client,
      'GET',
      probeStart,
      hfToken: hfToken,
      headers: const <String, String>{HttpHeaders.rangeHeader: 'bytes=0-0'},
    );
    final rangeResp = rangeResult.response;
    final int rStatus = rangeResp.statusCode;

    if (rStatus == 401 || rStatus == 403) {
      await _drainSafely(rangeResp);
      throw HttpException(
        'Download failed (HTTP $rStatus).',
        uri: rangeResult.uri,
      );
    }

    if (rStatus == 206) {
      int total = -1;
      final contentRange =
          rangeResp.headers.value(HttpHeaders.contentRangeHeader);
      if (contentRange != null) {
        final match = _contentRangeTotalRegex.firstMatch(contentRange);
        if (match != null) {
          total = int.tryParse(match.group(1)!) ?? -1;
        }
      }
      await _drainSafely(rangeResp);
      if (total > 0) {
        return _ProbeResult(
          resolvedUri: rangeResult.uri,
          totalBytes: total,
          acceptRanges: true,
        );
      }
      return _ProbeResult(
        resolvedUri: rangeResult.uri,
        totalBytes: headLength > 0 ? headLength : expectedBytes,
        acceptRanges: false,
      );
    }

    if (rStatus == 200) {
      final int len = _parseContentLength(rangeResp);
      await _abortResponse(rangeResp);
      final int effectiveTotal =
          len > 0 ? len : (headLength > 0 ? headLength : expectedBytes);
      return _ProbeResult(
        resolvedUri: rangeResult.uri,
        totalBytes: effectiveTotal,
        acceptRanges: false,
      );
    }

    await _drainSafely(rangeResp);
    if (headUri != null && headStatus >= 200 && headStatus < 300) {
      return _ProbeResult(
        resolvedUri: headUri,
        totalBytes: headLength > 0 ? headLength : expectedBytes,
        acceptRanges: false,
      );
    }

    throw HttpException(
      'Download failed (HTTP $rStatus).',
      uri: rangeResult.uri,
    );
  }

  static Future<void> _deleteIfExists(File file) async {
    try {
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {
      // Best-effort file cleanup.
    }
  }

  /// Removes `.part`, `.part.meta`, and any per-chunk `.part.<n>` files.
  static Future<void> _deleteAllPartFiles(
    String finalPath, {
    int chunks = 0,
  }) async {
    await _deleteIfExists(File('$finalPath.part'));
    await _deleteIfExists(File('$finalPath.part.meta'));
    await _deleteIfExists(File('$finalPath.part.meta.tmp'));
    for (int i = 0; i < chunks; i++) {
      await _deleteIfExists(File('$finalPath.part.$i'));
    }
    // Also clean up any stray per-chunk files (e.g., if chunk count changed).
    try {
      final File target = File(finalPath);
      final Directory parent = target.parent;
      if (await parent.exists()) {
        final String prefix = '${target.uri.pathSegments.last}.part.';
        await for (final FileSystemEntity entity in parent.list()) {
          if (entity is! File) continue;
          final String name = entity.uri.pathSegments.last;
          if (name.startsWith(prefix)) {
            final String suffix = name.substring(prefix.length);
            if (_chunkSuffixRegex.hasMatch(suffix)) {
              await _deleteIfExists(entity);
            }
          }
        }
      }
    } catch (_) {
      // Best-effort stray chunk cleanup.
    }
  }

  /// Persists chunk layout metadata via temp-file rename so resume validation
  /// never reads a half-written JSON sidecar.
  static Future<void> _writeMetaAtomically(
    File metaFile,
    int totalBytes,
    int chunks,
  ) async {
    final payload = jsonEncode(<String, dynamic>{
      'totalBytes': totalBytes,
      'chunks': chunks,
    });
    final tmpFile = File('${metaFile.path}.tmp');
    try {
      await tmpFile.writeAsString(payload, flush: true);
      await tmpFile.rename(metaFile.path);
    } catch (_) {
      try {
        await metaFile.writeAsString(payload, flush: true);
      } catch (_) {
        // Best-effort sidecar persistence.
      }
      await _deleteIfExists(tmpFile);
    }
  }

  /// Validates `.part.meta` and existing `.part.<n>` chunk lengths to resume
  /// an interrupted parallel download, returning `null` if state is inconsistent.
  static Future<List<int>?> _tryLoadResumeProgress(
    String finalPath,
    File metaFile,
    int totalBytes,
    int chunks,
    List<int> chunkStarts,
    List<int> chunkEnds,
  ) async {
    try {
      if (!await metaFile.exists()) {
        return null;
      }
      final raw = await metaFile.readAsString();
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      if (decoded['totalBytes'] != totalBytes) return null;
      if (decoded['chunks'] != chunks) return null;

      final parsed = List<int>.filled(chunks, 0);
      bool anyChunkExists = false;
      for (int i = 0; i < chunks; i++) {
        final File chunkFile = File('$finalPath.part.$i');
        final int chunkLength = chunkEnds[i] - chunkStarts[i] + 1;
        final int existingLen;
        if (chunkFile.existsSync()) {
          anyChunkExists = true;
          existingLen = chunkFile.lengthSync();
        } else {
          existingLen = 0;
        }
        if (existingLen < 0 || existingLen > chunkLength) {
          return null;
        }
        parsed[i] = existingLen;
      }
      if (!anyChunkExists) {
        return null;
      }
      return parsed;
    } catch (_) {
      return null;
    }
  }

  /// Downloads `url` into `finalPath` (or `$finalPath.part` when
  /// `renameOnComplete` is `false`), using parallel Range workers when eligible.
  Future<DartParallelDownloadResult> download({
    required String url,
    required String finalPath,
    String? hfToken,
    int expectedBytes = 0,
    bool renameOnComplete = false,
    DartParallelDownloadProgressCallback? onProgress,
  }) async {
    if (_cancelled) {
      throw const DownloadCancelledException();
    }

    final Uri originalUri = Uri.parse(url);
    final File partFile = File('$finalPath.part');
    final File metaFile = File('$finalPath.part.meta');
    final File metaTmpFile = File('$finalPath.part.meta.tmp');

    if (!await partFile.parent.exists()) {
      await partFile.parent.create(recursive: true);
    }

    final client = HttpClient()
      ..maxConnectionsPerHost = connections + 2
      ..autoUncompress = false
      ..connectionTimeout = const Duration(seconds: 30)
      ..idleTimeout = const Duration(seconds: 30);
    _httpClient = client;

    try {
      final _ProbeResult probe = await _probeTarget(
        client,
        originalUri,
        hfToken: hfToken,
        expectedBytes: expectedBytes,
      );

      if (_cancelled) {
        if (_deletePartialOnCancel) {
          await _deleteAllPartFiles(finalPath, chunks: connections);
        }
        throw const DownloadCancelledException();
      }

      if (probe.acceptRanges &&
          probe.totalBytes > 0 &&
          probe.totalBytes >= minParallelBytes) {
        return await _downloadParallel(
          client: client,
          originalUri: originalUri,
          probe: probe,
          finalPath: finalPath,
          partFile: partFile,
          metaFile: metaFile,
          metaTmpFile: metaTmpFile,
          hfToken: hfToken,
          renameOnComplete: renameOnComplete,
          onProgress: onProgress,
        );
      }

      return await _downloadSingleStream(
        client: client,
        originalUri: originalUri,
        probe: probe,
        finalPath: finalPath,
        partFile: partFile,
        metaFile: metaFile,
        metaTmpFile: metaTmpFile,
        hfToken: hfToken,
        expectedBytes: expectedBytes,
        renameOnComplete: renameOnComplete,
        onProgress: onProgress,
      );
    } on DownloadCancelledException {
      if (_deletePartialOnCancel) {
        await _deleteAllPartFiles(finalPath, chunks: connections);
      }
      rethrow;
    } catch (_) {
      if (_cancelled) {
        if (_deletePartialOnCancel) {
          await _deleteAllPartFiles(finalPath, chunks: connections);
        }
        throw const DownloadCancelledException();
      }
      rethrow;
    } finally {
      try {
        client.close(force: _cancelled);
      } catch (_) {
        // Best-effort HTTP client close.
      }
      if (identical(_httpClient, client)) {
        _httpClient = null;
      }
    }
  }

  /// Splits the download across `connections` Range workers writing separate
  /// buffered `.part.<n>` files to avoid NTFS sparse-file stalls, then merges them.
  Future<DartParallelDownloadResult> _downloadParallel({
    required HttpClient client,
    required Uri originalUri,
    required _ProbeResult probe,
    required String finalPath,
    required File partFile,
    required File metaFile,
    required File metaTmpFile,
    required String? hfToken,
    required bool renameOnComplete,
    required DartParallelDownloadProgressCallback? onProgress,
  }) async {
    final int totalBytes = probe.totalBytes;
    final int k = connections.clamp(1, totalBytes);
    final int baseSize = totalBytes ~/ k;
    final int remainder = totalBytes % k;

    final List<int> chunkStarts = List<int>.filled(k, 0);
    final List<int> chunkEnds = List<int>.filled(k, 0);
    int cursor = 0;
    for (int i = 0; i < k; i++) {
      final int len = baseSize + (i < remainder ? 1 : 0);
      chunkStarts[i] = cursor;
      chunkEnds[i] = cursor + len - 1;
      cursor += len;
    }

    final List<int>? resumedProgress = await _tryLoadResumeProgress(
      finalPath,
      metaFile,
      totalBytes,
      k,
      chunkStarts,
      chunkEnds,
    );
    final bool resumed = resumedProgress != null;
    final List<int> chunkProgress =
        resumedProgress ?? List<int>.filled(k, 0);

    if (!resumed) {
      await _deleteAllPartFiles(finalPath, chunks: k);
      await _writeMetaAtomically(metaFile, totalBytes, k);
    }

    Uri activeResolvedUri = probe.resolvedUri;
    bool aborted = false;

    int totalReceived() {
      int sum = 0;
      for (int i = 0; i < k; i++) {
        sum += chunkProgress[i];
      }
      return sum;
    }

    int lastSampleBytes = totalReceived();
    if (resumed && lastSampleBytes > 0) {
      onProgress?.call(lastSampleBytes, totalBytes, 0.0);
    }

    final Stopwatch speedWatch = Stopwatch()..start();

    Future<void> worker(int index) async {
      final int chunkStart = chunkStarts[index];
      final int chunkEnd = chunkEnds[index];
      final int chunkLength = chunkEnd - chunkStart + 1;
      if (chunkProgress[index] >= chunkLength) {
        return;
      }

      final File chunkFile = File('$finalPath.part.$index');
      final RandomAccessFile chunkRaf = await chunkFile.open(
        mode: resumed ? FileMode.append : FileMode.write,
      );

      final Uint8List buffer = Uint8List(writeBufferBytes);
      int attempt = 0;

      try {
        while (chunkProgress[index] < chunkLength) {
          if (_cancelled) {
            throw const DownloadCancelledException();
          }
          if (aborted) {
            return;
          }

          final int rangeStart = chunkStart + chunkProgress[index];
          final int expectedRemaining = chunkEnd - rangeStart + 1;
          int bufferedLen = 0;

          try {
            final result = await _openWithRedirects(
              client,
              'GET',
              activeResolvedUri,
              hfToken: hfToken,
              headers: <String, String>{
                HttpHeaders.rangeHeader: 'bytes=$rangeStart-$chunkEnd',
              },
            );
            final response = result.response;
            final int status = response.statusCode;

            if (status == 401 || status == 403 || status == 410) {
              await _drainSafely(response);
              attempt++;
              if (attempt > maxChunkRetries) {
                throw HttpException(
                  'Chunk $index failed (HTTP $status).',
                  uri: result.uri,
                );
              }
              // Re-resolve from originalUrl (e.g. expired signed CDN URL).
              final refreshed = await _probeTarget(
                client,
                originalUri,
                hfToken: hfToken,
                expectedBytes: totalBytes,
              );
              activeResolvedUri = refreshed.resolvedUri;
              await Future<void>.delayed(
                Duration(milliseconds: 500 * attempt),
              );
              continue;
            }

            if (status != 206) {
              if (status == 200) {
                await _abortResponse(response);
              } else {
                await _drainSafely(response);
              }
              if (status >= 500 || status == 429) {
                attempt++;
                if (attempt > maxChunkRetries) {
                  throw HttpException(
                    'Chunk $index failed (HTTP $status).',
                    uri: result.uri,
                  );
                }
                await Future<void>.delayed(
                  Duration(milliseconds: 500 * attempt),
                );
                continue;
              }
              throw HttpException(
                'Expected HTTP 206 for chunk $index, got HTTP $status.',
                uri: result.uri,
              );
            }

            int bytesReadThisRequest = 0;
            await for (final List<int> data in response) {
              if (_cancelled) {
                throw const DownloadCancelledException();
              }
              if (aborted) {
                return;
              }

              int dataOffset = 0;
              int dataRemaining = data.length;
              if (bytesReadThisRequest + dataRemaining > expectedRemaining) {
                dataRemaining = expectedRemaining - bytesReadThisRequest;
              }

              while (dataRemaining > 0) {
                final int space = writeBufferBytes - bufferedLen;
                final int toCopy =
                    dataRemaining < space ? dataRemaining : space;
                buffer.setRange(
                  bufferedLen,
                  bufferedLen + toCopy,
                  data,
                  dataOffset,
                );
                bufferedLen += toCopy;
                dataOffset += toCopy;
                dataRemaining -= toCopy;
                bytesReadThisRequest += toCopy;

                if (bufferedLen >= writeBufferBytes) {
                  await chunkRaf.writeFrom(buffer, 0, bufferedLen);
                  chunkProgress[index] += bufferedLen;
                  bufferedLen = 0;
                  attempt = 0;
                }
              }

              if (bytesReadThisRequest >= expectedRemaining) {
                break;
              }
            }

            if (!_cancelled && !aborted && bufferedLen > 0) {
              await chunkRaf.writeFrom(buffer, 0, bufferedLen);
              chunkProgress[index] += bufferedLen;
              bufferedLen = 0;
              attempt = 0;
            }

            if (chunkProgress[index] < chunkLength) {
              if (_cancelled) {
                throw const DownloadCancelledException();
              }
              if (aborted) {
                return;
              }
              attempt++;
              if (attempt > maxChunkRetries) {
                throw HttpException(
                  'Chunk $index ended prematurely (${chunkProgress[index]}/$chunkLength bytes).',
                  uri: result.uri,
                );
              }
              await Future<void>.delayed(
                Duration(milliseconds: 500 * attempt),
              );
            }
          } on DownloadCancelledException {
            rethrow;
          } catch (e) {
            if (_cancelled) {
              throw const DownloadCancelledException();
            }
            if (aborted) {
              return;
            }
            // Non-retryable origin auth errors from _probeTarget.
            if (e is HttpException &&
                (e.message.contains('HTTP 401') ||
                    e.message.contains('HTTP 403')) &&
                attempt > maxChunkRetries) {
              aborted = true;
              try {
                client.close(force: true);
              } catch (_) {}
              rethrow;
            }
            attempt++;
            if (attempt > maxChunkRetries) {
              aborted = true;
              try {
                client.close(force: true);
              } catch (_) {}
              rethrow;
            }
            await Future<void>.delayed(Duration(milliseconds: 500 * attempt));
          }
        }
      } finally {
        if (!_deletePartialOnCancel) {
          try {
            await chunkRaf.flush();
          } catch (_) {}
        }
        try {
          await chunkRaf.close();
        } catch (_) {}
      }
    }

    final Timer progressTimer =
        Timer.periodic(const Duration(milliseconds: 250), (_) {
      if (_cancelled || aborted) return;
      final int current = totalReceived();
      final int elapsedMs = speedWatch.elapsedMilliseconds;
      double instantBps = 0.0;
      if (elapsedMs > 0) {
        final int delta = current - lastSampleBytes;
        if (delta >= 0) {
          instantBps = (delta * 1000.0) / elapsedMs;
        }
        lastSampleBytes = current;
        speedWatch.reset();
      }
      onProgress?.call(current, totalBytes, instantBps);
    });

    Object? workerError;
    StackTrace? workerStack;
    try {
      await Future.wait<void>(
        List<Future<void>>.generate(k, worker, growable: false),
      );
    } catch (e, st) {
      workerError = e;
      workerStack = st;
    } finally {
      progressTimer.cancel();
    }

    // All workers have exited and all per-chunk RandomAccessFile handles are closed.
    if (_cancelled || workerError is DownloadCancelledException) {
      if (_deletePartialOnCancel) {
        await _deleteAllPartFiles(finalPath, chunks: k);
      }
      throw const DownloadCancelledException();
    }

    if (workerError != null) {
      Error.throwWithStackTrace(workerError, workerStack!);
    }

    // Assemble per-chunk files sequentially into $finalPath.part with zero 2x copy waste.
    await _assembleChunks(
      finalPath: finalPath,
      partFile: partFile,
      chunks: k,
    );

    // Completed successfully.
    await _deleteIfExists(metaFile);
    await _deleteIfExists(metaTmpFile);
    onProgress?.call(totalBytes, totalBytes, 0.0);

    String outputPath = partFile.path;
    if (renameOnComplete) {
      final targetFile = File(finalPath);
      await _deleteIfExists(targetFile);
      await partFile.rename(finalPath);
      outputPath = finalPath;
    }

    return DartParallelDownloadResult(
      path: outputPath,
      receivedBytes: totalBytes,
      totalBytes: totalBytes,
      usedParallel: true,
      resumed: resumed,
    );
  }

  /// Renames chunk 0 to `$finalPath.part` and appends chunks `1..N-1` in 4 MB
  /// blocks, deleting each source chunk immediately to minimize peak disk usage.
  Future<void> _assembleChunks({
    required String finalPath,
    required File partFile,
    required int chunks,
  }) async {
    if (_cancelled) {
      if (_deletePartialOnCancel) {
        await _deleteAllPartFiles(finalPath, chunks: chunks);
      }
      throw const DownloadCancelledException();
    }

    await _deleteIfExists(partFile);
    final File firstChunk = File('$finalPath.part.0');
    await firstChunk.rename(partFile.path);

    if (chunks <= 1) {
      return;
    }

    final RandomAccessFile outRaf = await partFile.open(mode: FileMode.append);
    final Uint8List mergeBuffer = Uint8List(_mergeBufferBytes);
    try {
      for (int i = 1; i < chunks; i++) {
        if (_cancelled) {
          throw const DownloadCancelledException();
        }
        final File srcFile = File('$finalPath.part.$i');
        final RandomAccessFile srcRaf = await srcFile.open(mode: FileMode.read);
        try {
          while (true) {
            if (_cancelled) {
              throw const DownloadCancelledException();
            }
            final int bytesRead = await srcRaf.readInto(mergeBuffer);
            if (bytesRead <= 0) {
              break;
            }
            await outRaf.writeFrom(mergeBuffer, 0, bytesRead);
          }
        } finally {
          try {
            await srcRaf.close();
          } catch (_) {}
        }
        await _deleteIfExists(srcFile);
      }
      if (!_cancelled) {
        await outRaf.flush();
      }
    } catch (_) {
      if (_cancelled) {
        try {
          await outRaf.close();
        } catch (_) {}
        if (_deletePartialOnCancel) {
          await _deleteAllPartFiles(finalPath, chunks: chunks);
        }
        throw const DownloadCancelledException();
      }
      rethrow;
    } finally {
      try {
        await outRaf.close();
      } catch (_) {}
    }
  }

  /// Fallback single-stream download used when Range requests are unsupported
  /// or the file is smaller than `minParallelBytes`.
  Future<DartParallelDownloadResult> _downloadSingleStream({
    required HttpClient client,
    required Uri originalUri,
    required _ProbeResult probe,
    required String finalPath,
    required File partFile,
    required File metaFile,
    required File metaTmpFile,
    required String? hfToken,
    required int expectedBytes,
    required bool renameOnComplete,
    required DartParallelDownloadProgressCallback? onProgress,
  }) async {
    await _deleteIfExists(metaFile);
    await _deleteIfExists(metaTmpFile);

    final result = await _openWithRedirects(
      client,
      'GET',
      probe.resolvedUri,
      hfToken: hfToken,
    );
    final response = result.response;
    if (response.statusCode != 200 && response.statusCode != 206) {
      await _drainSafely(response);
      throw HttpException(
        'Download failed (HTTP ${response.statusCode}).',
        uri: result.uri,
      );
    }

    final int respLen = _parseContentLength(response);
    final int totalBytes = respLen > 0
        ? respLen
        : (probe.totalBytes > 0 ? probe.totalBytes : expectedBytes);

    final IOSink sink = partFile.openWrite(mode: FileMode.write);
    int receivedBytes = 0;
    int lastSampleBytes = 0;
    final Stopwatch speedWatch = Stopwatch()..start();

    final Timer progressTimer =
        Timer.periodic(const Duration(milliseconds: 250), (_) {
      if (_cancelled) return;
      final int elapsedMs = speedWatch.elapsedMilliseconds;
      double instantBps = 0.0;
      if (elapsedMs > 0) {
        final int delta = receivedBytes - lastSampleBytes;
        if (delta >= 0) {
          instantBps = (delta * 1000.0) / elapsedMs;
        }
        lastSampleBytes = receivedBytes;
        speedWatch.reset();
      }
      onProgress?.call(receivedBytes, totalBytes, instantBps);
    });

    Object? streamError;
    StackTrace? streamStack;
    try {
      await for (final List<int> chunk in response) {
        if (_cancelled) {
          throw const DownloadCancelledException();
        }
        sink.add(chunk);
        receivedBytes += chunk.length;
      }
      if (!_cancelled) {
        await sink.flush();
      }
    } catch (e, st) {
      streamError = e;
      streamStack = st;
    } finally {
      progressTimer.cancel();
      try {
        await sink.close();
      } catch (_) {}
    }

    if (_cancelled || streamError is DownloadCancelledException) {
      if (_deletePartialOnCancel) {
        await _deleteIfExists(partFile);
        await _deleteIfExists(metaFile);
        await _deleteIfExists(metaTmpFile);
      }
      throw const DownloadCancelledException();
    }

    if (streamError != null) {
      Error.throwWithStackTrace(streamError, streamStack!);
    }

    final int effectiveTotal = totalBytes > 0 ? totalBytes : receivedBytes;
    onProgress?.call(receivedBytes, effectiveTotal, 0.0);

    String outputPath = partFile.path;
    if (renameOnComplete) {
      final targetFile = File(finalPath);
      await _deleteIfExists(targetFile);
      await partFile.rename(finalPath);
      outputPath = finalPath;
    }

    return DartParallelDownloadResult(
      path: outputPath,
      receivedBytes: receivedBytes,
      totalBytes: effectiveTotal,
      usedParallel: false,
      resumed: false,
    );
  }

  /// Aborts in-flight sockets and optionally deletes partial chunk files once
  /// all worker file handles have been closed.
  void cancel({bool deletePartial = false}) {
    _cancelled = true;
    if (deletePartial) {
      _deletePartialOnCancel = true;
    }
    try {
      _httpClient?.close(force: true);
    } catch (_) {
      // Best-effort abort of in-flight sockets.
    }
  }
}
