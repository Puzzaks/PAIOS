import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:geminilocal/services/dart_parallel_downloader.dart';

Uint8List _makeTestPayload(int length) {
  final data = Uint8List(length);
  // Start with GGUF magic bytes ("GGUF") for realism.
  if (length >= 4) {
    data[0] = 0x47;
    data[1] = 0x47;
    data[2] = 0x55;
    data[3] = 0x46;
  }
  for (int i = 4; i < length; i++) {
    data[i] = ((i * 31) ^ (i >> 3) ^ 0x5A) & 0xFF;
  }
  return data;
}

({int start, int end})? _parseRangeHeader(String? header, int totalLength) {
  if (header == null) return null;
  final match = RegExp(r'^bytes=(\d+)-(\d*)$').firstMatch(header.trim());
  if (match == null) return null;
  final start = int.parse(match.group(1)!);
  final endRaw = match.group(2)!;
  final end = endRaw.isEmpty ? (totalLength - 1) : int.parse(endRaw);
  if (start < 0 || end < start || end >= totalLength) return null;
  return (start: start, end: end);
}

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('paios_parallel_dl_test_');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('8-connection parallel 206 Partial Content download matches byte-for-byte',
      () async {
    // Non-power-of-two size to exercise uneven chunk remainder partitioning.
    final payload = _makeTestPayload(2 * 1024 * 1024 + 137);
    int rangeGetCount = 0;

    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));

    server.listen((HttpRequest req) async {
      final resp = req.response;
      resp.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
      if (req.method == 'HEAD') {
        resp.statusCode = HttpStatus.ok;
        resp.headers.set(HttpHeaders.contentLengthHeader, payload.length);
        await resp.close();
        return;
      }

      final range = _parseRangeHeader(
        req.headers.value(HttpHeaders.rangeHeader),
        payload.length,
      );
      if (range != null) {
        rangeGetCount++;
        final slice = payload.sublist(range.start, range.end + 1);
        resp.statusCode = HttpStatus.partialContent;
        resp.headers.set(HttpHeaders.contentLengthHeader, slice.length);
        resp.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes ${range.start}-${range.end}/${payload.length}',
        );
        resp.add(slice);
        await resp.close();
        return;
      }

      resp.statusCode = HttpStatus.ok;
      resp.headers.set(HttpHeaders.contentLengthHeader, payload.length);
      resp.add(payload);
      await resp.close();
    });

    final finalPath =
        '${tempDir.path}${Platform.pathSeparator}parallel_model.gguf';
    final downloader = DartParallelDownloader(
      connections: 8,
      minParallelBytes: 512 * 1024,
      writeBufferBytes: 64 * 1024,
    );

    int maxReportedReceived = 0;
    final result = await downloader.download(
      url: 'http://127.0.0.1:${server.port}/model.gguf',
      finalPath: finalPath,
      renameOnComplete: true,
      onProgress: (received, total, bps) {
        if (received > maxReportedReceived) {
          maxReportedReceived = received;
        }
      },
    );

    expect(result.usedParallel, isTrue);
    expect(result.resumed, isFalse);
    expect(result.path, finalPath);
    expect(result.receivedBytes, payload.length);
    expect(result.totalBytes, payload.length);
    expect(rangeGetCount, greaterThanOrEqualTo(8));
    expect(maxReportedReceived, payload.length);

    final outFile = File(finalPath);
    expect(await outFile.exists(), isTrue);
    expect(await File('$finalPath.part').exists(), isFalse);
    expect(await File('$finalPath.part.meta').exists(), isFalse);
    for (int i = 0; i < 8; i++) {
      expect(await File('$finalPath.part.$i').exists(), isFalse);
    }

    final downloadedBytes = await outFile.readAsBytes();
    expect(downloadedBytes.length, payload.length);
    expect(downloadedBytes, orderedEquals(payload));
  });

  test('falls back to single-stream when server does not support Range',
      () async {
    final payload = _makeTestPayload(1024 * 1024 + 53);

    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));

    server.listen((HttpRequest req) async {
      final resp = req.response;
      if (req.method == 'HEAD') {
        resp.statusCode = HttpStatus.ok;
        resp.headers.set(HttpHeaders.contentLengthHeader, payload.length);
        // Deliberately omit Accept-Ranges: bytes
        await resp.close();
        return;
      }

      // Deliberately ignore Range header and serve 200 OK.
      resp.statusCode = HttpStatus.ok;
      resp.headers.set(HttpHeaders.contentLengthHeader, payload.length);
      resp.add(payload);
      await resp.close();
    });

    final finalPath =
        '${tempDir.path}${Platform.pathSeparator}single_stream.gguf';
    final downloader = DartParallelDownloader(
      connections: 8,
      minParallelBytes: 256 * 1024,
      writeBufferBytes: 64 * 1024,
    );

    final result = await downloader.download(
      url: 'http://127.0.0.1:${server.port}/model.gguf',
      finalPath: finalPath,
      renameOnComplete: true,
    );

    expect(result.usedParallel, isFalse);
    expect(result.receivedBytes, payload.length);
    expect(result.totalBytes, payload.length);
    expect(await File(finalPath).readAsBytes(), orderedEquals(payload));
  });

  test('mid-download cancel (deletePartial: false) persists meta and resumes cleanly',
      () async {
    final payload = _makeTestPayload(2 * 1024 * 1024 + 99);
    bool throttle = true;

    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));

    server.listen((HttpRequest req) async {
      final resp = req.response;
      resp.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
      if (req.method == 'HEAD') {
        resp.statusCode = HttpStatus.ok;
        resp.headers.set(HttpHeaders.contentLengthHeader, payload.length);
        await resp.close();
        return;
      }

      final range = _parseRangeHeader(
        req.headers.value(HttpHeaders.rangeHeader),
        payload.length,
      );
      if (range != null) {
        final slice = payload.sublist(range.start, range.end + 1);
        resp.statusCode = HttpStatus.partialContent;
        resp.headers.set(HttpHeaders.contentLengthHeader, slice.length);
        resp.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes ${range.start}-${range.end}/${payload.length}',
        );
        if (throttle) {
          const int step = 32 * 1024;
          for (int off = 0; off < slice.length; off += step) {
            final end = (off + step < slice.length) ? off + step : slice.length;
            try {
              resp.add(slice.sublist(off, end));
              await resp.flush();
              await Future<void>.delayed(const Duration(milliseconds: 45));
            } catch (_) {
              return;
            }
          }
        } else {
          resp.add(slice);
        }
        try {
          await resp.close();
        } catch (_) {}
        return;
      }

      resp.statusCode = HttpStatus.ok;
      resp.headers.set(HttpHeaders.contentLengthHeader, payload.length);
      resp.add(payload);
      await resp.close();
    });

    final finalPath =
        '${tempDir.path}${Platform.pathSeparator}resumable_model.gguf';
    final partFile = File('$finalPath.part');
    final metaFile = File('$finalPath.part.meta');

    // Pass 1: start download and cancel mid-flight preserving partial state.
    final firstDownloader = DartParallelDownloader(
      connections: 8,
      minParallelBytes: 512 * 1024,
      writeBufferBytes: 32 * 1024,
    );

    bool triggeredCancel = false;
    await expectLater(
      firstDownloader.download(
        url: 'http://127.0.0.1:${server.port}/model.gguf',
        finalPath: finalPath,
        renameOnComplete: true,
        onProgress: (received, total, bps) {
          if (!triggeredCancel && received > 0 && received < total) {
            triggeredCancel = true;
            firstDownloader.cancel(deletePartial: false);
          }
        },
      ),
      throwsA(isA<DownloadCancelledException>()),
    );

    expect(triggeredCancel, isTrue);
    expect(await partFile.exists(), isFalse);
    expect(await metaFile.exists(), isTrue);

    final metaJson =
        jsonDecode(await metaFile.readAsString()) as Map<String, dynamic>;
    expect(metaJson['totalBytes'], payload.length);
    expect(metaJson['chunks'], 8);

    int savedTotal = 0;
    int existingChunkFiles = 0;
    for (int i = 0; i < 8; i++) {
      final chunkFile = File('$finalPath.part.$i');
      if (await chunkFile.exists()) {
        existingChunkFiles++;
        savedTotal += await chunkFile.length();
      }
    }
    expect(existingChunkFiles, greaterThan(0));
    expect(savedTotal, greaterThan(0));
    expect(savedTotal, lessThan(payload.length));

    // Pass 2: resume from saved .part.0..7 + .part.meta without throttling.
    throttle = false;
    final secondDownloader = DartParallelDownloader(
      connections: 8,
      minParallelBytes: 512 * 1024,
      writeBufferBytes: 32 * 1024,
    );

    final resumedResult = await secondDownloader.download(
      url: 'http://127.0.0.1:${server.port}/model.gguf',
      finalPath: finalPath,
      renameOnComplete: true,
    );

    expect(resumedResult.usedParallel, isTrue);
    expect(resumedResult.resumed, isTrue);
    expect(resumedResult.receivedBytes, payload.length);
    expect(await metaFile.exists(), isFalse);
    expect(await partFile.exists(), isFalse);
    for (int i = 0; i < 8; i++) {
      expect(await File('$finalPath.part.$i').exists(), isFalse);
    }
    expect(await File(finalPath).readAsBytes(), orderedEquals(payload));
  });

  test('cancel with deletePartial: true cleanly removes .part and .part.meta',
      () async {
    final payload = _makeTestPayload(2 * 1024 * 1024);

    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));

    server.listen((HttpRequest req) async {
      final resp = req.response;
      resp.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
      if (req.method == 'HEAD') {
        resp.statusCode = HttpStatus.ok;
        resp.headers.set(HttpHeaders.contentLengthHeader, payload.length);
        await resp.close();
        return;
      }

      final range = _parseRangeHeader(
        req.headers.value(HttpHeaders.rangeHeader),
        payload.length,
      );
      if (range != null) {
        final slice = payload.sublist(range.start, range.end + 1);
        resp.statusCode = HttpStatus.partialContent;
        resp.headers.set(HttpHeaders.contentLengthHeader, slice.length);
        resp.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes ${range.start}-${range.end}/${payload.length}',
        );
        const int step = 16 * 1024;
        for (int off = 0; off < slice.length; off += step) {
          final end = (off + step < slice.length) ? off + step : slice.length;
          try {
            resp.add(slice.sublist(off, end));
            await resp.flush();
            await Future<void>.delayed(const Duration(milliseconds: 60));
          } catch (_) {
            return;
          }
        }
        try {
          await resp.close();
        } catch (_) {}
        return;
      }

      resp.statusCode = HttpStatus.ok;
      resp.add(payload);
      await resp.close();
    });

    final finalPath =
        '${tempDir.path}${Platform.pathSeparator}cancelled_delete.gguf';
    final downloader = DartParallelDownloader(
      connections: 8,
      minParallelBytes: 512 * 1024,
      writeBufferBytes: 32 * 1024,
    );

    bool cancelled = false;
    await expectLater(
      downloader.download(
        url: 'http://127.0.0.1:${server.port}/model.gguf',
        finalPath: finalPath,
        renameOnComplete: true,
        onProgress: (received, total, bps) {
          if (!cancelled && received > 0) {
            cancelled = true;
            downloader.cancel(deletePartial: true);
          }
        },
      ),
      throwsA(isA<DownloadCancelledException>()),
    );

    expect(cancelled, isTrue);
    expect(await File('$finalPath.part').exists(), isFalse);
    expect(await File('$finalPath.part.meta').exists(), isFalse);
    expect(await File('$finalPath.part.meta.tmp').exists(), isFalse);
    for (int i = 0; i < 8; i++) {
      expect(await File('$finalPath.part.$i').exists(), isFalse);
    }
    expect(await File(finalPath).exists(), isFalse);
  });

  test('strips Authorization header on cross-host CDN redirect', () async {
    // 1. Verify default Hugging Face host scoping rules.
    expect(
      DartParallelDownloader.shouldSendAuthHeader(
        Uri.parse('https://huggingface.co/owner/repo/resolve/main/a.gguf'),
      ),
      isTrue,
    );
    expect(
      DartParallelDownloader.shouldSendAuthHeader(
        Uri.parse('https://cdn.huggingface.co/a.gguf'),
      ),
      isTrue,
    );
    expect(
      DartParallelDownloader.shouldSendAuthHeader(
        Uri.parse('https://cas-bridge.xethub.hf.co/blob/123'),
      ),
      isFalse,
    );
    expect(
      DartParallelDownloader.shouldSendAuthHeader(
        Uri.parse('https://evil-huggingface.co/a.gguf'),
      ),
      isFalse,
    );

    // 2. End-to-end redirect test: origin server receives Bearer token and
    // redirects 302 to CDN server, which must NOT receive Authorization.
    final payload = _makeTestPayload(1024 * 1024 + 17);
    final List<String?> originAuthHeaders = <String?>[];
    final List<String?> cdnAuthHeaders = <String?>[];

    final cdnServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => cdnServer.close(force: true));

    cdnServer.listen((HttpRequest req) async {
      cdnAuthHeaders.add(req.headers.value(HttpHeaders.authorizationHeader));
      final resp = req.response;
      resp.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
      if (req.method == 'HEAD') {
        resp.statusCode = HttpStatus.ok;
        resp.headers.set(HttpHeaders.contentLengthHeader, payload.length);
        await resp.close();
        return;
      }
      final range = _parseRangeHeader(
        req.headers.value(HttpHeaders.rangeHeader),
        payload.length,
      );
      if (range != null) {
        final slice = payload.sublist(range.start, range.end + 1);
        resp.statusCode = HttpStatus.partialContent;
        resp.headers.set(HttpHeaders.contentLengthHeader, slice.length);
        resp.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes ${range.start}-${range.end}/${payload.length}',
        );
        resp.add(slice);
        await resp.close();
        return;
      }
      resp.statusCode = HttpStatus.ok;
      resp.headers.set(HttpHeaders.contentLengthHeader, payload.length);
      resp.add(payload);
      await resp.close();
    });

    final originServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => originServer.close(force: true));

    originServer.listen((HttpRequest req) async {
      originAuthHeaders.add(req.headers.value(HttpHeaders.authorizationHeader));
      final resp = req.response;
      resp.statusCode = HttpStatus.found;
      resp.headers.set(
        HttpHeaders.locationHeader,
        'http://127.0.0.1:${cdnServer.port}/cdn/model.gguf',
      );
      await resp.close();
    });

    final finalPath =
        '${tempDir.path}${Platform.pathSeparator}redirected_model.gguf';
    final downloader = DartParallelDownloader(
      connections: 8,
      minParallelBytes: 256 * 1024,
      writeBufferBytes: 64 * 1024,
      // Simulate originServer being huggingface.co and cdnServer being a CDN.
      authHostMatcher: (uri) => uri.port == originServer.port,
    );

    final result = await downloader.download(
      url: 'http://127.0.0.1:${originServer.port}/resolve/main/model.gguf',
      finalPath: finalPath,
      hfToken: 'hf_test_secret_token',
      renameOnComplete: true,
    );

    expect(result.usedParallel, isTrue);
    expect(originAuthHeaders, isNotEmpty);
    expect(
      originAuthHeaders,
      everyElement(equals('Bearer hf_test_secret_token')),
    );
    expect(cdnAuthHeaders, isNotEmpty);
    expect(cdnAuthHeaders, everyElement(isNull));
    expect(await File(finalPath).readAsBytes(), orderedEquals(payload));
  });
}
