part of '../llama_local_service.dart';

/// Android Tensor G4 and G6 NPU kernel pack download, cleanup, and pack-cache
/// management for `LlamaLocalService`.
extension _LlamaNpuKernels on LlamaLocalService {
  /// Clears compiled NPU weight-pack cache files via the Android MethodChannel.
  Future<int> _clearNpuPackCacheImpl() async {
    if (!LlamaLocalService._isAndroidPlatform) return 0;
    try {
      final res = await LlamaLocalService._methodChannel
          .invokeMethod<dynamic>('clearNpuPackCache');
      final freed = LlamaLocalService._parseFreedBytes(res);
      _log('info', 'GGUF: Cleared NPU pack cache ($freed bytes)');
      await refreshStatus();
      return freed;
    } on MissingPluginException {
      return 0;
    } on UnsupportedError {
      return 0;
    } catch (e) {
      _lastError = e.toString();
      _safeNotifyListeners();
      return 0;
    }
  }

  /// Downloads Tensor G6 EdgeTPU kernel files from Hugging Face into `kernelsDir`.
  Future<bool> _downloadG6NpuKernelsImpl() async {
    if (_isDownloading) return false;
    if (_deviceInfo == null || _deviceInfo!.kernelsDir.isEmpty) {
      await refreshStatus();
    }
    final kernelsDir = _deviceInfo?.kernelsDir ?? '';
    if (kernelsDir.isEmpty) {
      _lastError = 'Kernels directory is unavailable.';
      _safeNotifyListeners();
      return false;
    }

    _isDownloading = true;
    _activeDownloadId = 'g6_kernels';
    _activeDownloadName = 'Tensor G6 NPU Kernels';
    _downloadProgress = 0.0;
    _downloadReceivedBytes = 0;
    _downloadTotalBytes = 0;
    _resetDownloadSpeedState();
    _downloadStatusText = '0 / 0';
    _lastError = null;
    _downloadCancelled = false;
    _safeNotifyListeners();
    _log('info', 'GGUF: Downloading Tensor G6 NPU kernels');

    final client = http.Client();
    _activeHttpClient = client;

    try {
      const modelsTreeUrl =
          'https://huggingface.co/api/models/xThr45hx/Tensor_G6-NPU-kernels/tree/main?recursive=true';
      const datasetsTreeUrl =
          'https://huggingface.co/api/datasets/xThr45hx/Tensor_G6-NPU-kernels/tree/main?recursive=true';

      String rawBaseUrl =
          'https://huggingface.co/xThr45hx/Tensor_G6-NPU-kernels/resolve/main/';
      http.Response treeResp = await client.get(Uri.parse(modelsTreeUrl));
      if (treeResp.statusCode != 200) {
        rawBaseUrl =
            'https://huggingface.co/datasets/xThr45hx/Tensor_G6-NPU-kernels/resolve/main/';
        treeResp = await client.get(Uri.parse(datasetsTreeUrl));
      }

      if (_downloadCancelled || _disposed) {
        _log('warning', 'GGUF: Tensor G6 NPU kernel download cancelled');
        return false;
      }

      if (treeResp.statusCode != 200) {
        _lastError =
            'Failed to list G6 NPU kernels (HTTP ${treeResp.statusCode}).';
        _log('error', 'GGUF: Tensor G6 NPU kernel download failed: $_lastError');
        return false;
      }

      final decoded = jsonDecode(treeResp.body);
      if (decoded is! List) {
        _lastError = 'Unexpected kernel repository listing format.';
        _log('error', 'GGUF: Tensor G6 NPU kernel download failed: $_lastError');
        return false;
      }

      final filePaths = <String>[];
      for (final item in decoded) {
        if (item is! Map) continue;
        if (item['type']?.toString() != 'file') continue;
        final relPath = item['path']?.toString().trim() ?? '';
        if (relPath.isEmpty) continue;
        final segments = relPath.split('/');
        if (segments.any((s) => s == '..' || s.isEmpty)) continue;
        final baseLower = segments.last.toLowerCase();
        if (baseLower == '.gitattributes' || baseLower == 'readme.md') {
          continue;
        }
        filePaths.add(relPath);
      }

      if (filePaths.isEmpty) {
        _lastError = 'No kernel files found in repository.';
        _log('error', 'GGUF: Tensor G6 NPU kernel download failed: $_lastError');
        return false;
      }

      final rootDir = Directory(kernelsDir);
      if (!await rootDir.exists()) {
        await rootDir.create(recursive: true);
      }

      final int totalFiles = filePaths.length;
      int completed = 0;
      _downloadStatusText = '0 / $totalFiles';
      _safeNotifyListeners();

      for (final relPath in filePaths) {
        if (_downloadCancelled || _disposed) {
          _log('warning', 'GGUF: Tensor G6 NPU kernel download cancelled');
          return false;
        }

        final encodedPath = relPath
            .split('/')
            .map(Uri.encodeComponent)
            .join('/');
        final fileUrl = Uri.parse('$rawBaseUrl$encodedPath');
        final outFile = File(
          '$kernelsDir${Platform.pathSeparator}${relPath.replaceAll('/', Platform.pathSeparator)}',
        );
        if (!await outFile.parent.exists()) {
          await outFile.parent.create(recursive: true);
        }

        final request = http.Request('GET', fileUrl);
        final streamed = await client.send(request);
        if (streamed.statusCode != 200) {
          _lastError =
              'Failed to download kernel "$relPath" (HTTP ${streamed.statusCode}).';
          _log('error', 'GGUF: Tensor G6 NPU kernel download failed: $_lastError');
          return false;
        }

        final sink = outFile.openWrite();
        try {
          await for (final chunk in streamed.stream) {
            if (_downloadCancelled || _disposed) break;
            sink.add(chunk);
          }
          await sink.flush();
        } finally {
          await sink.close();
        }

        if (_downloadCancelled || _disposed) {
          _log('warning', 'GGUF: Tensor G6 NPU kernel download cancelled');
          return false;
        }

        completed++;
        _downloadProgress = (completed / totalFiles).clamp(0.0, 1.0);
        _downloadStatusText = '$completed / $totalFiles';
        _safeNotifyListeners();
      }

      _log('info', 'GGUF: Downloaded Tensor G6 NPU kernels ($totalFiles files)');
      await refreshStatus();
      return true;
    } catch (e) {
      if (_downloadCancelled) {
        _log('warning', 'GGUF: Tensor G6 NPU kernel download cancelled');
      } else {
        _lastError = e.toString();
        _log('error', 'GGUF: Tensor G6 NPU kernel download failed: $_lastError');
      }
      return false;
    } finally {
      try {
        client.close();
      } catch (_) {
        // Best-effort cleanup of HTTP client.
      }
      if (identical(_activeHttpClient, client)) {
        _activeHttpClient = null;
      }
      _isDownloading = false;
      _activeDownloadId = null;
      _activeDownloadName = null;
      _activeDownloadFilename = null;
      _resetDownloadSpeedState();
      _safeNotifyListeners();
      if (!_disposed) {
        Future.microtask(_pumpDownloadQueue);
      }
    }
  }

  /// Deletes installed Tensor G6 NPU kernel files via the Android MethodChannel.
  Future<bool> _deleteG6NpuKernelsImpl() async {
    if (!LlamaLocalService._isAndroidPlatform) return false;
    try {
      final res = await LlamaLocalService._methodChannel
          .invokeMethod<dynamic>('deleteNpuKernels');
      await refreshStatus();
      return res == true;
    } on MissingPluginException {
      return false;
    } on UnsupportedError {
      return false;
    } catch (e) {
      _lastError = e.toString();
      _safeNotifyListeners();
      return false;
    }
  }

  /// Downloads Tensor G4 NPU kernel files from Hugging Face, writing `manifest.txt`
  /// last as an atomic installation completion marker.
  Future<bool> _downloadG4NpuKernelsImpl() async {
    if (_isDownloading) return false;
    if (_deviceInfo == null || (_deviceInfo!.g4KernelsDir ?? '').isEmpty) {
      await refreshStatus();
    }
    final g4KernelsDir = _deviceInfo?.g4KernelsDir ?? '';
    if (g4KernelsDir.isEmpty) {
      _lastError = 'Tensor G4 kernels directory is unavailable.';
      _safeNotifyListeners();
      return false;
    }

    _isDownloading = true;
    _activeDownloadId = 'g4_kernels';
    _activeDownloadName = 'Tensor G4 NPU Kernels';
    _downloadProgress = 0.0;
    _downloadReceivedBytes = 0;
    _downloadTotalBytes = 0;
    _resetDownloadSpeedState();
    _downloadStatusText = '0 / 0';
    _lastError = null;
    _downloadCancelled = false;
    _safeNotifyListeners();
    _log('info', 'GGUF: Downloading Tensor G4 NPU kernels');

    final client = http.Client();
    _activeHttpClient = client;

    try {
      const modelsTreeUrl =
          'https://huggingface.co/api/models/xThr45hx/Tensor_G4-NPU-kernels/tree/main/g4npu_kernels16?recursive=true';
      const datasetsTreeUrl =
          'https://huggingface.co/api/datasets/xThr45hx/Tensor_G4-NPU-kernels/tree/main/g4npu_kernels16?recursive=true';

      String rawBaseUrl =
          'https://huggingface.co/xThr45hx/Tensor_G4-NPU-kernels/resolve/main/';
      http.Response treeResp = await client.get(Uri.parse(modelsTreeUrl));
      if (treeResp.statusCode != 200) {
        rawBaseUrl =
            'https://huggingface.co/datasets/xThr45hx/Tensor_G4-NPU-kernels/resolve/main/';
        treeResp = await client.get(Uri.parse(datasetsTreeUrl));
      }

      if (_downloadCancelled || _disposed) {
        _log('warning', 'GGUF: Tensor G4 NPU kernel download cancelled');
        return false;
      }

      if (treeResp.statusCode != 200) {
        _lastError =
            'Failed to list G4 NPU kernels (HTTP ${treeResp.statusCode}).';
        _log('error', 'GGUF: Tensor G4 NPU kernel download failed: $_lastError');
        return false;
      }

      final decoded = jsonDecode(treeResp.body);
      if (decoded is! List) {
        _lastError = 'Unexpected G4 kernel repository listing format.';
        _log('error', 'GGUF: Tensor G4 NPU kernel download failed: $_lastError');
        return false;
      }

      final filePaths = <String>[];
      for (final item in decoded) {
        if (item is! Map) continue;
        if (item['type']?.toString() != 'file') continue;
        final relPath = item['path']?.toString().trim() ?? '';
        if (relPath.isEmpty) continue;
        final segments = relPath.split('/');
        if (segments.any((s) => s == '..' || s.isEmpty)) continue;
        final baseLower = segments.last.toLowerCase();
        if (baseLower == '.gitattributes' || baseLower == 'readme.md') {
          continue;
        }
        filePaths.add(relPath);
      }

      if (filePaths.isEmpty) {
        _lastError = 'No G4 kernel files found in repository.';
        _log('error', 'GGUF: Tensor G4 NPU kernel download failed: $_lastError');
        return false;
      }

      // Download manifest.txt last so it serves as an atomic completion marker.
      filePaths.sort((a, b) {
        final aIsManifest = a.split('/').last.toLowerCase() == 'manifest.txt';
        final bIsManifest = b.split('/').last.toLowerCase() == 'manifest.txt';
        if (aIsManifest == bIsManifest) return a.compareTo(b);
        return aIsManifest ? 1 : -1;
      });

      final rootDir = Directory(g4KernelsDir);
      if (!await rootDir.exists()) {
        await rootDir.create(recursive: true);
      }

      final int totalFiles = filePaths.length;
      int completed = 0;
      _downloadStatusText = '0 / $totalFiles';
      _safeNotifyListeners();

      const String treePrefix = 'g4npu_kernels16/';
      for (final relPath in filePaths) {
        if (_downloadCancelled || _disposed) {
          _log('warning', 'GGUF: Tensor G4 NPU kernel download cancelled');
          return false;
        }

        final String localRelPath = relPath.startsWith(treePrefix)
            ? relPath.substring(treePrefix.length)
            : relPath;
        if (localRelPath.isEmpty) continue;

        final encodedPath = relPath
            .split('/')
            .map(Uri.encodeComponent)
            .join('/');
        final fileUrl = Uri.parse('$rawBaseUrl$encodedPath');
        final outFile = File(
          '$g4KernelsDir${Platform.pathSeparator}${localRelPath.replaceAll('/', Platform.pathSeparator)}',
        );
        if (!await outFile.parent.exists()) {
          await outFile.parent.create(recursive: true);
        }

        final request = http.Request('GET', fileUrl);
        final streamed = await client.send(request);
        if (streamed.statusCode != 200) {
          _lastError =
              'Failed to download G4 kernel "$relPath" (HTTP ${streamed.statusCode}).';
          _log('error', 'GGUF: Tensor G4 NPU kernel download failed: $_lastError');
          return false;
        }

        final sink = outFile.openWrite();
        try {
          await for (final chunk in streamed.stream) {
            if (_downloadCancelled || _disposed) break;
            sink.add(chunk);
          }
          await sink.flush();
        } finally {
          await sink.close();
        }

        if (_downloadCancelled || _disposed) {
          _log('warning', 'GGUF: Tensor G4 NPU kernel download cancelled');
          return false;
        }

        completed++;
        _downloadProgress = (completed / totalFiles).clamp(0.0, 1.0);
        _downloadStatusText = '$completed / $totalFiles';
        _safeNotifyListeners();
      }

      _log('info', 'GGUF: Downloaded Tensor G4 NPU kernels ($totalFiles files)');
      await refreshStatus();
      return true;
    } catch (e) {
      if (_downloadCancelled) {
        _log('warning', 'GGUF: Tensor G4 NPU kernel download cancelled');
      } else {
        _lastError = e.toString();
        _log('error', 'GGUF: Tensor G4 NPU kernel download failed: $_lastError');
      }
      return false;
    } finally {
      try {
        client.close();
      } catch (_) {
        // Best-effort cleanup of HTTP client.
      }
      if (identical(_activeHttpClient, client)) {
        _activeHttpClient = null;
      }
      _isDownloading = false;
      _activeDownloadId = null;
      _activeDownloadName = null;
      _activeDownloadFilename = null;
      _resetDownloadSpeedState();
      _safeNotifyListeners();
      if (!_disposed) {
        Future.microtask(_pumpDownloadQueue);
      }
    }
  }

  /// Removes installed Tensor G4 NPU kernel files via the Android MethodChannel.
  Future<bool> _removeG4NpuKernelsImpl() async {
    if (!LlamaLocalService._isAndroidPlatform) return false;
    try {
      final res = await LlamaLocalService._methodChannel
          .invokeMethod<dynamic>('removeG4NpuKernels');
      await refreshStatus();
      return res == true;
    } on MissingPluginException {
      return false;
    } on UnsupportedError {
      return false;
    } catch (e) {
      _lastError = e.toString();
      _safeNotifyListeners();
      return false;
    }
  }
}
