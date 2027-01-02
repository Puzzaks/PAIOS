part of '../local_ai_server.dart';

/// System status, model listing, pairing handshake, and remote control routes for `PaiosLocalAiServer`.
extension _RoutesSystemAndPairing on PaiosLocalAiServer {
  String _ggufModelId(LocalGgufModel m) {
    final raw = m.name.trim().isNotEmpty
        ? m.name.trim()
        : m.path.replaceAll('\\', '/').split('/').last;
    if (raw.toLowerCase().endsWith('.gguf')) {
      final stripped = raw.substring(0, raw.length - 5);
      return stripped.isNotEmpty ? stripped : raw;
    }
    return raw;
  }

  /// Matches a requested OpenAI `model` string against installed local GGUF stems, filenames, or paths.
  LocalGgufModel? _findMatchingGgufModel(String? requestedModel) {
    final req = requestedModel?.trim();
    if (req == null || req.isEmpty) return null;
    final reqLower = req.toLowerCase();
    for (final m in engine.llamaService.localModels) {
      final stem = _ggufModelId(m).toLowerCase();
      final fileName = m.name.trim().toLowerCase();
      final pathLower = m.path.trim().toLowerCase();
      if (reqLower == stem ||
          reqLower == fileName ||
          reqLower == pathLower ||
          reqLower == 'gguf/$stem') {
        return m;
      }
    }
    return null;
  }

  /// Resolves the active model ID advertised in `/v1/models`, `/paios/v1/status`, and default completions.
  String _resolveActiveVariantModelId() {
    if (engine.isDemoMode) {
      return 'paios-demo-sim';
    }
    if (engine.isRemoteApiBackend && engine.isRemoteApiReady) {
      return engine.activeRemoteApiModelName;
    }
    if (engine.isLlamaBackend &&
        engine.llamaService.isModelLoaded &&
        (engine.llamaService.loadedModelName ?? '').isNotEmpty) {
      return engine.llamaService.loadedModelName!;
    }
    if (engine.isNanoV4Active) {
      return engine.activePreference == 'fast'
          ? 'gemini-nano-v4-fast'
          : 'gemini-nano-v4-full';
    }
    return 'gemini-nano-v3';
  }

  /// Handles `POST /paios/v1/pair/request`, creating a short-lived 6-digit phone approval request.
  Future<void> _handlePairRequest(
    HttpRequest request,
    LocalServerClientInfo clientInfo,
  ) async {
    Map<String, dynamic> body = <String, dynamic>{};
    try {
      body = await _readJsonBody(request);
    } on PayloadTooLargeException {
      rethrow;
    } catch (_) {
      body = <String, dynamic>{};
    }

    final rawLabel = body['label']?.toString().trim() ?? '';
    final effectiveLabel = rawLabel.isNotEmpty ? rawLabel : clientInfo.label;
    final label = effectiveLabel.length > 80
        ? effectiveLabel.substring(0, 80)
        : effectiveLabel;
    final remoteIp =
        request.connectionInfo?.remoteAddress.address.trim() ?? '127.0.0.1';
    final pairingReq = _authPairing.createPairingRequest(
      label: label,
      remoteIp: remoteIp,
    );

    await _sendJson(
      request,
      HttpStatus.accepted,
      <String, dynamic>{
        'request_id': pairingReq.id,
        'code': pairingReq.code,
        'status': 'pending',
        'expires_in_seconds': PaiosLocalAiServer.pairingRequestTtl.inSeconds,
      },
    );
  }

  /// Handles `GET /paios/v1/pair/status/<id>`, delivering the issued session token once on approval.
  Future<void> _handlePairStatus(
    HttpRequest request,
    String requestId,
  ) async {
    final req = _authPairing.getPairingRequest(requestId);
    if (req == null) {
      await _sendJson(
        request,
        HttpStatus.notFound,
        <String, dynamic>{
          'status': 'expired',
          'error': <String, dynamic>{
            'message': 'Pairing request not found or expired',
            'type': 'not_found_error',
          },
        },
      );
      return;
    }

    if (req.status == 'approved') {
      final token = req.takeIssuedToken();
      final payload = <String, dynamic>{
        'request_id': req.id,
        'status': 'approved',
        'session_id': req.sessionId,
      };
      if (token != null) {
        payload['token'] = token;
        request.response.headers.add(
          HttpHeaders.setCookieHeader,
          'paios_token=$token; Path=/; SameSite=Strict',
        );
        request.response.headers.set(
          HttpHeaders.cacheControlHeader,
          'no-store',
        );
      }
      await _sendJson(request, HttpStatus.ok, payload);
      return;
    }

    if (req.status == 'pending') {
      await _sendJson(
        request,
        HttpStatus.ok,
        <String, dynamic>{
          'request_id': req.id,
          'status': 'pending',
          'expires_in_seconds': req.remainingSeconds,
        },
      );
      return;
    }

    await _sendJson(
      request,
      HttpStatus.ok,
      <String, dynamic>{
        'request_id': req.id,
        'status': req.status,
      },
    );
  }

  /// Handles `GET /health` and `/paios/v1/status` with live server, backend, and model telemetry.
  Future<void> _handleStatus(HttpRequest request) async {
    final activeTools = engine.activePromptToolsForServer;
    await _sendJson(
      request,
      HttpStatus.ok,
      <String, dynamic>{
        'ok': true,
        'running': isRunning,
        'port': port,
        'allowLan': _allowLan,
        'webUiEnabled': _webUiEnabled,
        'requireAuth': _authPairing.requireAuth,
        'pairedSessionCount': _authPairing.pairedSessionCount,
        'pendingPairingCount': pendingPairingRequests.length,
        'autoDashboard': engine.localServerAutoDashboard,
        'activeModelName': activeVariantModelId,
        'urls': urls,
        'isAvailable': engine.isAvailable,
        'isInitialized': engine.isInitialized,
        'isGenerating': engine.isGenerating || engine.isLoading,
        'isDemoMode': engine.isDemoMode,
        'modelInfo': engine.modelInfo,
        'modelReleaseStage': engine.modelReleaseStage,
        'modelPreference': engine.modelPreference,
        'enableThinking': engine.enableThinking,
        'activeToolsCount': activeTools.length,
        'activeTools': activeTools,
        'isSpeechAvailable': engine.isSpeechAvailable,
        'currentChat': engine.currentChat,
        'requestsServed': _requestsServed,
        'inferenceBackend': engine.inferenceBackend,
        'llamaModelLoaded': engine.llamaService.isModelLoaded,
        'llamaModelName': engine.llamaService.loadedModelName,
        'llamaNpuActive': engine.llamaService.deviceInfo?.npuActive ?? false,
      },
    );
  }

  /// Handles `GET /paios/v1/config`, returning UI theme, locale, thinking flags, and MCP mention targets.
  Future<void> _handleConfig(HttpRequest request) async {
    await _sendJson(
      request,
      HttpStatus.ok,
      <String, dynamic>{
        'theme': engine.themeSnapshot,
        'locale': engine.dict.locale,
        'activeModelName': activeVariantModelId,
        'isDemoMode': engine.isDemoMode,
        'isBackgrounded': engine.isAppInBackground &&
            !engine.backendState.capabilities.supportsBackgroundExecution,
        'downsampleImages': engine.downsampleImages,
        'enableThinking': engine.enableThinking,
        'thinkingAvailable': engine.isActiveBackendThinkingAvailable,
        'showLiveThoughts': engine.showLiveThoughts,
        'showPerformanceStats': engine.showPerformanceStats,
        'inferenceBackend': engine.inferenceBackend,
        'llamaModelLoaded': engine.llamaService.isModelLoaded,
        'llamaModelName': engine.llamaService.loadedModelName,
        'llamaNpuActive': engine.llamaService.deviceInfo?.npuActive ?? false,
        'mcp_servers': engine.enabledMcpMentionTargets
            .map(
              (s) => <String, dynamic>{
                'id': s.id,
                'name': s.name,
                'description': s.description,
              },
            )
            .toList(),
      },
    );
  }

  Future<void> _handleTheme(HttpRequest request) async {
    await _sendJson(
      request,
      HttpStatus.ok,
      <String, dynamic>{
        'theme': engine.themeSnapshot,
      },
    );
  }

  /// Handles `GET /v1/models`, listing `paios-local`, AICore variants, and installed local GGUF models.
  Future<void> _handleModels(HttpRequest request) async {
    if (engine.llamaService.deviceInfo == null) {
      await engine.llamaService.refreshStatus();
    }
    final createdTs = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final activeVariantId = _resolveActiveVariantModelId();
    final bool activeIsGguf = engine.isLlamaBackend &&
        engine.llamaService.isModelLoaded &&
        (engine.llamaService.loadedModelName ?? '').isNotEmpty;
    final String activeOwnedBy = engine.isRemoteApiBackend
        ? 'remote-api'
        : (engine.isLlamaBackend ? 'llama.cpp' : 'google-aicore');
    final models = <Map<String, dynamic>>[
      <String, dynamic>{
        'id': 'paios-local',
        'object': 'model',
        'created': createdTs,
        'owned_by': 'paios',
      },
      if (!activeIsGguf)
        <String, dynamic>{
          'id': activeVariantId,
          'object': 'model',
          'created': createdTs,
          'owned_by': activeOwnedBy,
        },
    ];
    for (final v in engine.modelVariants) {
      final id = v.internalModelName;
      if (!models.any((m) => m['id'] == id)) {
        models.add(<String, dynamic>{
          'id': id,
          'object': 'model',
          'created': createdTs,
          'owned_by': 'google-aicore',
        });
      }
    }
    for (final gguf in engine.llamaService.localModels) {
      final id = _ggufModelId(gguf);
      if (!models.any((m) => m['id'] == id)) {
        models.add(<String, dynamic>{
          'id': id,
          'object': 'model',
          'created': createdTs,
          'owned_by': 'paios-llama-cpp',
          'loaded': engine.llamaService.loadedModelPath == gguf.path,
          'size_bytes': gguf.sizeBytes,
        });
      }
    }
    if (activeIsGguf && !models.any((m) => m['id'] == activeVariantId)) {
      models.add(<String, dynamic>{
        'id': activeVariantId,
        'object': 'model',
        'created': createdTs,
        'owned_by': 'paios-llama-cpp',
        'loaded': true,
      });
    }
    await _sendJson(
      request,
      HttpStatus.ok,
      <String, dynamic>{
        'object': 'list',
        'data': models,
      },
    );
  }

  /// Handles `POST /paios/v1/control` actions (`reset_session`, `cancel`, `set_demo_mode`, `set_model_config`, `select_model`).
  Future<void> _handleControl(HttpRequest request) async {
    final body = await _readJsonBody(request);
    final action = body['action']?.toString().trim().toLowerCase() ?? '';

    switch (action) {
      case 'reset_session':
        final sessionId =
            body['session_id']?.toString().trim().isNotEmpty == true
                ? body['session_id'].toString().trim()
                : PaiosLocalAiServer.defaultSessionId;
        final existingKey = _sessionChatKeys.remove(sessionId);
        if (existingKey != null &&
            engine.chatData.chats.containsKey(existingKey)) {
          await engine.deleteChat(existingKey);
        }
        engine.startNewChat();
        await _sendJson(
          request,
          HttpStatus.ok,
          <String, dynamic>{
            'ok': true,
            'action': 'reset_session',
            'session_id': sessionId,
          },
        );
        break;

      case 'cancel':
        await engine.cancelGeneration();
        await _sendJson(
          request,
          HttpStatus.ok,
          <String, dynamic>{'ok': true, 'action': 'cancel'},
        );
        break;

      case 'set_demo_mode':
        final enabled = body['enabled'] == true;
        await engine.setDemoMode(enabled);
        await _sendJson(
          request,
          HttpStatus.ok,
          <String, dynamic>{
            'ok': true,
            'action': 'set_demo_mode',
            'isDemoMode': engine.isDemoMode,
          },
        );
        break;

      case 'set_model_config':
        final releaseStage = body['release_stage']?.toString() ??
            body['releaseStage']?.toString();
        final preference = body['preference']?.toString();
        final backend = (body['inference_backend'] ??
                body['inferenceBackend'] ??
                body['backend'])
            ?.toString()
            .trim()
            .toLowerCase();
        final requestedGguf = (body['llama_model'] ??
                body['llamaModel'] ??
                body['model_path'] ??
                body['modelPath'] ??
                body['model_id'] ??
                body['modelId'])
            ?.toString()
            .trim();
        if (body.containsKey('enable_thinking') ||
            body.containsKey('enableThinking')) {
          final thinking =
              (body['enable_thinking'] ?? body['enableThinking']) == true;
          await engine.setEnableThinking(thinking);
        }
        if (body.containsKey('show_live_thoughts') ||
            body.containsKey('showLiveThoughts')) {
          final live =
              (body['show_live_thoughts'] ?? body['showLiveThoughts']) == true;
          await engine.setShowLiveThoughts(live);
        }
        if (body.containsKey('show_performance_stats') ||
            body.containsKey('showPerformanceStats')) {
          final showPerf =
              (body['show_performance_stats'] ??
                      body['showPerformanceStats']) ==
                  true;
          await engine.setShowPerformanceStats(showPerf);
        }
        if (backend != null &&
            backend.isNotEmpty &&
            (backend == 'aicore' || backend == 'llama_cpp')) {
          await engine.setInferenceBackend(backend);
        }
        if (requestedGguf != null && requestedGguf.isNotEmpty) {
          if (engine.llamaService.deviceInfo == null ||
              engine.llamaService.localModels.isEmpty) {
            await engine.llamaService.refreshStatus();
          }
          final matched = _findMatchingGgufModel(requestedGguf);
          final targetPath = matched?.path ??
              (requestedGguf.toLowerCase().endsWith('.gguf') &&
                      File(requestedGguf).existsSync()
                  ? requestedGguf
                  : null);
          if (targetPath != null) {
            final ok = await engine.loadLlamaModel(targetPath);
            if (!ok) {
              await _sendJson(
                request,
                HttpStatus.internalServerError,
                <String, dynamic>{
                  'ok': false,
                  'error': engine.llamaService.lastError ??
                      'Failed to load GGUF model: $requestedGguf',
                },
              );
              return;
            }
          }
        }
        if (releaseStage != null || preference != null) {
          await engine.setModelConfiguration(
            releaseStage: releaseStage,
            preference: preference,
          );
        }
        broadcastEvent('config_changed', <String, dynamic>{
          'reason': 'set_model_config',
        });
        await _sendJson(
          request,
          HttpStatus.ok,
          <String, dynamic>{
            'ok': true,
            'action': 'set_model_config',
            'modelReleaseStage': engine.modelReleaseStage,
            'modelPreference': engine.modelPreference,
            'enableThinking': engine.enableThinking,
            'thinkingAvailable': engine.isActiveBackendThinkingAvailable,
            'showLiveThoughts': engine.showLiveThoughts,
            'showPerformanceStats': engine.showPerformanceStats,
            'inferenceBackend': engine.inferenceBackend,
            'activeModelName': activeVariantModelId,
            'llamaModelLoaded': engine.llamaService.isModelLoaded,
            'llamaModelName': engine.llamaService.loadedModelName,
          },
        );
        break;

      case 'select_model':
        final rawModel = (body['model_id'] ??
                body['modelId'] ??
                body['model'] ??
                '')
            .toString()
            .trim();
        final ownedBy = (body['owned_by'] ?? body['ownedBy'] ?? '')
            .toString()
            .trim()
            .toLowerCase();
        final explicitBackend = (body['inference_backend'] ??
                body['inferenceBackend'] ??
                body['backend'] ??
                '')
            .toString()
            .trim()
            .toLowerCase();
        if (rawModel.isEmpty && explicitBackend.isEmpty) {
          await _sendJson(
            request,
            HttpStatus.badRequest,
            <String, dynamic>{
              'ok': false,
              'error': 'Missing model_id for select_model',
            },
          );
          return;
        }

        final lowerModel = rawModel.toLowerCase();
        final bool targetAiCore = explicitBackend == 'aicore' ||
            ownedBy == 'google-aicore' ||
            lowerModel.startsWith('gemini-nano');

        if (targetAiCore) {
          if (engine.isLlamaBackend || engine.isRemoteApiBackend) {
            await engine.setInferenceBackend('aicore');
          }
          PaiosModelVariant? matchedVariant;
          for (final v in engine.modelVariants) {
            if (v.internalModelName.toLowerCase() == lowerModel) {
              matchedVariant = v;
              break;
            }
          }
          if (matchedVariant != null) {
            await engine.setModelConfiguration(
              releaseStage: matchedVariant.releaseStage,
              preference: matchedVariant.preference,
            );
          } else if (lowerModel.contains('v4-fast')) {
            await engine.setModelConfiguration(
              releaseStage: 'preview',
              preference: 'fast',
            );
          } else if (lowerModel.contains('v4-full')) {
            await engine.setModelConfiguration(
              releaseStage: 'preview',
              preference: 'full',
            );
          } else if (lowerModel.contains('v3')) {
            await engine.setModelConfiguration(
              releaseStage: 'stable',
              preference: 'full',
            );
          }
        } else if (lowerModel != 'paios-local') {
          if (engine.llamaService.deviceInfo == null ||
              engine.llamaService.localModels.isEmpty) {
            await engine.llamaService.refreshStatus();
          }
          final matchedGguf = _findMatchingGgufModel(rawModel);
          final targetPath = matchedGguf?.path ??
              (lowerModel.endsWith('.gguf') && File(rawModel).existsSync()
                  ? rawModel
                  : null);
          if (targetPath != null) {
            final ok = await engine.loadLlamaModel(targetPath);
            if (!ok) {
              await _sendJson(
                request,
                HttpStatus.internalServerError,
                <String, dynamic>{
                  'ok': false,
                  'error': engine.llamaService.lastError ??
                      'Failed to load GGUF model: $rawModel',
                },
              );
              return;
            }
          } else if (explicitBackend == 'llama_cpp' && rawModel.isEmpty) {
            await engine.setInferenceBackend('llama_cpp');
          } else {
            await _sendJson(
              request,
              HttpStatus.notFound,
              <String, dynamic>{
                'ok': false,
                'error': 'Model not found: $rawModel',
              },
            );
            return;
          }
        }

        broadcastEvent('config_changed', <String, dynamic>{
          'reason': 'select_model',
        });
        await _sendJson(
          request,
          HttpStatus.ok,
          <String, dynamic>{
            'ok': true,
            'action': 'select_model',
            'activeModelName': activeVariantModelId,
            'inferenceBackend': engine.inferenceBackend,
            'llamaModelLoaded': engine.llamaService.isModelLoaded,
            'llamaModelName': engine.llamaService.loadedModelName,
            'enableThinking': engine.enableThinking,
            'thinkingAvailable': engine.isActiveBackendThinkingAvailable,
            'showLiveThoughts': engine.showLiveThoughts,
            'showPerformanceStats': engine.showPerformanceStats,
          },
        );
        break;

      default:
        await _sendJson(
          request,
          HttpStatus.badRequest,
          <String, dynamic>{
            'ok': false,
            'error': 'Unknown control action: $action',
          },
        );
    }
  }
}
