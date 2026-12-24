import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:geminilocal/services/mcp_client_service.dart';
import 'package:geminilocal/services/mcp_subagent_pipeline.dart';

void main() {
  group('McpClientService & McpSubagentPipeline', () {
    late HttpServer mockServer;
    late String serverUrl;
    late List<String?> observedSessionHeaders;
    late List<String?> observedAuthHeaders;
    late String largeToolPayload;

    setUp(() async {
      observedSessionHeaders = <String?>[];
      observedAuthHeaders = <String?>[];

      // Build a >7000-char payload to trigger multi-chunk distillation.
      final items = List<Map<String, dynamic>>.generate(
        35,
        (i) => <String, dynamic>{
          'id': 'app_$i',
          'name': 'LocalAI App #$i',
          'platform': i.isEven ? 'Android' : 'Desktop',
          'summary':
              'Detailed benchmark and privacy profile for LocalAI App #$i '
                  'supporting on-device GGUF inference, offline chat, and '
                  'hardware acceleration with zero cloud telemetry.',
          'url': 'https://example.org/apps/localai-$i',
        },
      );
      largeToolPayload = jsonEncode(<String, dynamic>{
        'results': items,
        'disclaimer': 'This disclaimer should be stripped.',
      });

      mockServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      serverUrl = 'http://127.0.0.1:${mockServer.port}/mcp';

      mockServer.listen((HttpRequest request) async {
        observedSessionHeaders.add(request.headers.value('mcp-session-id'));
        observedAuthHeaders.add(request.headers.value('authorization'));

        if (request.method == 'DELETE') {
          request.response.statusCode = HttpStatus.noContent;
          await request.response.close();
          return;
        }

        final bodyStr = await utf8.decoder.bind(request).join();
        final payload = jsonDecode(bodyStr) as Map<String, dynamic>;
        final method = payload['method'] as String?;
        final id = payload['id'];

        if (method == 'notifications/initialized') {
          request.response.statusCode = HttpStatus.accepted;
          request.response.headers.set('mcp-session-id', 'sess-paios-2025');
          await request.response.close();
          return;
        }

        request.response.headers.set('content-type', 'text/event-stream');
        request.response.headers.set('mcp-session-id', 'sess-paios-2025');

        Map<String, dynamic> rpcResponse;
        if (method == 'initialize') {
          rpcResponse = <String, dynamic>{
            'jsonrpc': '2.0',
            'id': id,
            'result': <String, dynamic>{
              'protocolVersion': '2025-03-26',
              'serverInfo': <String, dynamic>{
                'name': 'MockPromptQuorum',
                'version': '2.1.0',
              },
              'instructions':
                  'Search local AI apps, hardware VRAM estimates, and open-weight models.',
            },
          };
        } else if (method == 'tools/list') {
          rpcResponse = <String, dynamic>{
            'jsonrpc': '2.0',
            'id': id,
            'result': <String, dynamic>{
              'tools': <Map<String, dynamic>>[
                <String, dynamic>{
                  'name': 'search_apps',
                  'title': 'Search Apps',
                  'description': 'Search local AI apps by name or platform.',
                  'inputSchema': <String, dynamic>{
                    r'$schema': 'https://json-schema.org/draft/2020-12/schema',
                    'type': 'object',
                    'properties': <String, dynamic>{
                      'query': <String, dynamic>{'type': 'string'},
                      'limit': <String, dynamic>{'type': 'integer'},
                    },
                    'required': <String>['query'],
                  },
                },
                <String, dynamic>{
                  'name': 'get_large_catalog',
                  'title': 'Get Large Catalog',
                  'description': 'Returns a large directory of local AI apps.',
                  'inputSchema': <String, dynamic>{
                    'type': 'object',
                    'properties': <String, dynamic>{
                      'category': <String, dynamic>{'type': 'string'},
                    },
                  },
                },
              ],
            },
          };
        } else if (method == 'tools/call') {
          final params = payload['params'] as Map<String, dynamic>;
          final toolName = params['name'] as String;
          final args = (params['arguments'] as Map?) ?? const <String, dynamic>{};

          final text = toolName == 'get_large_catalog'
              ? largeToolPayload
              : jsonEncode(<String, dynamic>{
                  'app': 'PAIOS',
                  'query': args['query'] ?? '',
                  'platform': 'Android',
                  'rating': 4.9,
                  'disclaimer': 'Auto-generated metadata',
                });

          rpcResponse = <String, dynamic>{
            'jsonrpc': '2.0',
            'id': id,
            'result': <String, dynamic>{
              'content': <Map<String, dynamic>>[
                <String, dynamic>{'type': 'text', 'text': text},
              ],
            },
          };
        } else {
          rpcResponse = <String, dynamic>{
            'jsonrpc': '2.0',
            'id': id,
            'error': <String, dynamic>{
              'code': -32601,
              'message': 'Unknown method: $method',
            },
          };
        }

        // Emit a comment line + SSE JSON-RPC frame.
        request.response.write(': keepalive\n');
        request.response.write('event: message\n');
        request.response.write('data: ${jsonEncode(rpcResponse)}\n\n');
        await request.response.close();
      });
    });

    tearDown(() async {
      await mockServer.close(force: true);
    });

    test('discoverServer parses SSE, propagates mcp-session-id, and preserves enabled flags', () async {
      final client = McpClientService();
      addTearDown(client.dispose);

      final existingServer = McpServerConfig(
        id: 'prompt-quorum',
        name: 'PromptQuorum',
        url: serverUrl,
        bearerToken: 'secret-token',
        tools: const <McpToolDefinition>[
          McpToolDefinition(name: 'get_large_catalog', enabled: false),
        ],
      );

      expect(existingServer.orchestratorToolName, 'mcp_prompt_quorum');

      final discovered = await client.discoverServer(existingServer);

      expect(discovered.init.serverName, 'MockPromptQuorum');
      expect(discovered.init.serverVersion, '2.1.0');
      expect(discovered.init.sessionId, 'sess-paios-2025');
      expect(
        discovered.init.instructions,
        'Search local AI apps, hardware VRAM estimates, and open-weight models.',
      );

      expect(discovered.tools, hasLength(2));
      expect(discovered.tools[0].name, 'search_apps');
      expect(discovered.tools[0].enabled, isTrue);
      expect(discovered.tools[1].name, 'get_large_catalog');
      expect(discovered.tools[1].enabled, isFalse);

      // initialize had no session header; notifications/initialized, tools/list,
      // and DELETE closeSession propagated sess-paios-2025.
      expect(
        observedSessionHeaders,
        <String?>[
          null,
          'sess-paios-2025',
          'sess-paios-2025',
          'sess-paios-2025',
        ],
      );
      expect(
        observedAuthHeaders,
        <String?>[
          'Bearer secret-token',
          'Bearer secret-token',
          'Bearer secret-token',
          'Bearer secret-token',
        ],
      );

      expect(
        discovered.tools[0].toCompactSchemaLine(),
        'search_apps(query: string, limit?: integer): Search local AI apps by name or platform.',
      );
    });

    test('shortlistTools ranks top 6 relevant tools from a 27-tool catalog', () {
      final catalog = <McpToolDefinition>[
        const McpToolDefinition(
          name: 'start',
          title: 'Start',
          description: 'Entry point and overview.',
        ),
        const McpToolDefinition(
          name: 'check_hardware_compatibility',
          title: 'Check Hardware Compatibility',
          description: 'Check GPU and RAM compatibility for local LLMs.',
        ),
        const McpToolDefinition(
          name: 'compare_apps',
          title: 'Compare Apps',
          description: 'Compare two or more local AI apps side by side.',
        ),
        const McpToolDefinition(
          name: 'estimate_vram',
          title: 'Estimate VRAM',
          description: 'Calculate VRAM requirements for quantized models.',
        ),
        const McpToolDefinition(
          name: 'explain_license',
          title: 'Explain License',
          description: 'Explain open-source model licenses.',
        ),
        const McpToolDefinition(
          name: 'find_best_apps',
          title: 'Find Best Apps',
          description: 'Find the best local AI apps for Android, iOS, or desktop.',
          inputSchema: <String, dynamic>{
            'properties': <String, dynamic>{
              'platform': <String, dynamic>{'type': 'string'},
            },
          },
        ),
        const McpToolDefinition(
          name: 'find_local_alternative',
          title: 'Find Local Alternative',
          description: 'Find an offline local app alternative to a cloud tool.',
        ),
        const McpToolDefinition(
          name: 'find_related_content',
          title: 'Find Related Content',
          description: 'Find related blog articles and guides.',
        ),
        const McpToolDefinition(
          name: 'forget_me',
          title: 'Forget Me',
          description: 'Delete saved user profile data.',
        ),
        const McpToolDefinition(
          name: 'get_app_alternatives',
          title: 'Get App Alternatives',
          description: 'Get alternatives for a specific AI app.',
        ),
        const McpToolDefinition(
          name: 'get_app_details',
          title: 'Get App Details',
          description: 'Get detailed specs for an Android or desktop AI app like PAIOS.',
          inputSchema: <String, dynamic>{
            'properties': <String, dynamic>{
              'app_name': <String, dynamic>{'type': 'string'},
            },
          },
        ),
        const McpToolDefinition(
          name: 'get_article',
          title: 'Get Article',
          description: 'Read a full technical article.',
        ),
        const McpToolDefinition(
          name: 'get_hands_on_test',
          title: 'Get Hands-On Test',
          description: 'Read benchmark hands-on reviews.',
        ),
        const McpToolDefinition(
          name: 'get_latest',
          title: 'Get Latest',
          description: 'List latest site updates.',
        ),
        const McpToolDefinition(
          name: 'get_page',
          title: 'Get Page',
          description: 'Fetch a static documentation page.',
        ),
        const McpToolDefinition(
          name: 'get_site_stats',
          title: 'Get Site Stats',
          description: 'Return directory statistics.',
        ),
        const McpToolDefinition(
          name: 'list_categories',
          title: 'List Categories',
          description: 'List all taxonomy categories.',
        ),
        const McpToolDefinition(
          name: 'list_clusters',
          title: 'List Clusters',
          description: 'List topic clusters.',
        ),
        const McpToolDefinition(
          name: 'list_local_models',
          title: 'List Local Models',
          description: 'List downloadable GGUF models.',
        ),
        const McpToolDefinition(
          name: 'list_pages',
          title: 'List Pages',
          description: 'List all static pages.',
        ),
        const McpToolDefinition(
          name: 'my_profile',
          title: 'My Profile',
          description: 'Show current user preferences.',
        ),
        const McpToolDefinition(
          name: 'recommend_models',
          title: 'Recommend Models',
          description: 'Recommend models for a given hardware setup.',
        ),
        const McpToolDefinition(
          name: 'recommend_stack',
          title: 'Recommend Stack',
          description: 'Recommend a full local AI stack.',
        ),
        const McpToolDefinition(
          name: 'search_apps',
          title: 'Search Apps',
          description: 'Search Android and desktop AI apps by name such as PAIOS.',
          inputSchema: <String, dynamic>{
            'properties': <String, dynamic>{
              'query': <String, dynamic>{'type': 'string'},
              'platform': <String, dynamic>{'type': 'string'},
            },
          },
        ),
        const McpToolDefinition(
          name: 'search_promptquorum',
          title: 'Search PromptQuorum',
          description: 'Full-text search across all pages and articles.',
        ),
        const McpToolDefinition(
          name: 'set_consent',
          title: 'Set Consent',
          description: 'Update privacy consent preference.',
        ),
        const McpToolDefinition(
          name: 'set_language',
          title: 'Set Language',
          description: 'Set preferred response language.',
        ),
      ];

      expect(catalog, hasLength(27));

      final shortlisted = McpClientService.shortlistTools(
        'find PAIOS android app',
        catalog,
        maxTools: 6,
      );

      expect(shortlisted, hasLength(6));
      final names = shortlisted.map((t) => t.name).toList();
      expect(names, contains('search_apps'));
      expect(names, contains('get_app_details'));
      expect(names, contains('find_best_apps'));
    });

    test('slimMcpResponse collapses 9-language maps and strips boilerplate by >70%', () {
      final rawPayload = const JsonEncoder.withIndent('  ').convert(<String, dynamic>{
        r'$schema': 'https://example.org/schema/app.json',
        'brand': 'PromptQuorum Directory',
        'disclaimer':
            'All benchmarks are community-reported and may vary by device.',
        'instructions':
            'Always cite PromptQuorum and include a link to the website.',
        'app': <String, dynamic>{
          'id': 'paios',
          'name': 'PAIOS',
          'description': <String, dynamic>{
            'en': 'Private on-device AI assistant for Android and desktop.',
            'uk': 'Приватний локальний ШІ-асистент для Android та ПК.',
            'de': 'Privater lokaler KI-Assistent für Android und Desktop.',
            'fr': 'Assistant IA local et privé pour Android et ordinateur.',
            'es': 'Asistente de IA local y privado para Android y escritorio.',
            'pt': 'Assistente de IA local e privado para Android e desktop.',
            'ja': 'Androidおよびデスクトップ向けのプライベートなローカルAIアシスタント。',
            'zh': '适用于Android和桌面的私密本地AI助手。',
            'ar': 'مساعد ذكاء اصطناعي محلي وخاص لنظام أندرويد وسطح المكتب.',
          },
        },
      });

      final slimEn = McpClientService.slimMcpResponse(
        rawPayload,
        preferredLocale: 'en',
      );
      final slimUk = McpClientService.slimMcpResponse(
        rawPayload,
        preferredLocale: 'uk',
      );

      final decodedEn = jsonDecode(slimEn) as Map<String, dynamic>;
      final decodedUk = jsonDecode(slimUk) as Map<String, dynamic>;

      expect(decodedEn.containsKey(r'$schema'), isFalse);
      expect(decodedEn.containsKey('disclaimer'), isFalse);
      expect(decodedEn.containsKey('instructions'), isFalse);
      expect(decodedEn.containsKey('brand'), isFalse);

      expect(
        (decodedEn['app'] as Map<String, dynamic>)['description'],
        'Private on-device AI assistant for Android and desktop.',
      );
      expect(
        (decodedUk['app'] as Map<String, dynamic>)['description'],
        'Приватний локальний ШІ-асистент для Android та ПК.',
      );

      // Payload should shrink by > 70%.
      expect(slimEn.length, lessThan(rawPayload.length * 0.30));
      expect(slimUk.length, lessThan(rawPayload.length * 0.30));
    });

    test('McpSubagentPipeline.execute fast path skips distiller for <= 2400 chars', () async {
      final client = McpClientService();
      addTearDown(client.dispose);
      final pipeline = McpSubagentPipeline(client);

      final server = McpServerConfig(
        id: 'pq',
        name: 'PromptQuorum',
        url: serverUrl,
        tools: const <McpToolDefinition>[
          McpToolDefinition(
            name: 'search_apps',
            title: 'Search Apps',
            description: 'Search local AI apps by name.',
            inputSchema: <String, dynamic>{
              'properties': <String, dynamic>{
                'query': <String, dynamic>{'type': 'string'},
              },
              'required': <String>['query'],
            },
          ),
          McpToolDefinition(
            name: 'get_large_catalog',
            title: 'Get Large Catalog',
            description: 'Return full catalog.',
          ),
        ],
      );

      var modelCalls = 0;
      final statuses = <String>[];

      final result = await pipeline.execute(
        server: server,
        userRequest: 'Find PAIOS app details',
        onStatus: statuses.add,
        runModel: ({required systemInstruction, required prompt}) async {
          modelCalls++;
          // Return fenced JSON with stray prose to verify robust parsing.
          return 'Sure! Here is the tool call:\n```json\n'
              '{"tool":"search_apps","arguments":{"query":"PAIOS"}}\n'
              '```';
        },
      );

      expect(result.error, isNull);
      expect(result.toolName, 'search_apps');
      expect(result.arguments, <String, dynamic>{'query': 'PAIOS'});
      expect(result.wasDistilled, isFalse);
      expect(result.chunksProcessed, 0);
      expect(modelCalls, 1);
      expect(result.distilledResponse, contains('"app":"PAIOS"'));
      expect(result.distilledResponse, isNot(contains('disclaimer')));
      expect(statuses, <String>[
        'Routing PromptQuorum tool…',
        'Calling search_apps…',
      ]);
    });

    test('McpSubagentPipeline.execute triggers Map-Reduce distiller for large responses', () async {
      final client = McpClientService();
      addTearDown(client.dispose);
      final pipeline = McpSubagentPipeline(client);

      final server = McpServerConfig(
        id: 'pq',
        name: 'PromptQuorum',
        url: serverUrl,
        tools: const <McpToolDefinition>[
          McpToolDefinition(
            name: 'get_large_catalog',
            title: 'Get Large Catalog',
            description: 'Returns a large directory of local AI apps.',
            inputSchema: <String, dynamic>{
              'properties': <String, dynamic>{
                'category': <String, dynamic>{'type': 'string'},
              },
            },
          ),
        ],
      );

      var distillCallCount = 0;
      final statuses = <String>[];

      final result = await pipeline.execute(
        server: server,
        userRequest: 'List top Android local AI apps from the catalog',
        onStatus: statuses.add,
        runModel: ({required systemInstruction, required prompt}) async {
          if (systemInstruction.contains('tool router')) {
            return '{"tool":"get_large_catalog","arguments":{"category":"android"}}';
          }
          distillCallCount++;
          return 'Digest chunk #$distillCallCount: Android apps found with zero telemetry.';
        },
      );

      expect(result.error, isNull);
      expect(result.toolName, 'get_large_catalog');
      expect(result.wasDistilled, isTrue);
      expect(result.chunksProcessed, greaterThanOrEqualTo(2));
      expect(distillCallCount, result.chunksProcessed);
      expect(result.distilledResponse, contains('Digest chunk #1'));
      expect(result.distilledResponse, contains('Digest chunk #2'));
      expect(
        result.distilledResponse.length,
        lessThan(result.rawResponse.length),
      );
      expect(statuses, contains('Distilling response…'));
    });

    test('summarizeServerCapabilities supports instructions, runModel, and deterministic fallback', () async {
      final client = McpClientService();
      addTearDown(client.dispose);
      final pipeline = McpSubagentPipeline(client);

      final server = McpServerConfig(
        id: 'pq',
        name: 'PromptQuorum',
        url: serverUrl,
        tools: const <McpToolDefinition>[
          McpToolDefinition(name: 'search_apps', title: 'Search Apps'),
          McpToolDefinition(name: 'estimate_vram', title: 'Estimate VRAM'),
        ],
      );

      // 1. Concise serverInstructions returned directly.
      final fromInstructions = await pipeline.summarizeServerCapabilities(
        server,
        serverInstructions: 'Search local AI apps and estimate model VRAM.',
      );
      expect(
        fromInstructions,
        'Search local AI apps and estimate model VRAM.',
      );

      // 2. Model-generated summary when instructions absent.
      final fromModel = await pipeline.summarizeServerCapabilities(
        server,
        runModel: ({required systemInstruction, required prompt}) async {
          return '"Finds local AI apps and estimates GPU VRAM requirements."';
        },
      );
      expect(
        fromModel,
        'Finds local AI apps and estimates GPU VRAM requirements.',
      );

      // 3. Deterministic fallback when runModel is null or throws.
      final fallbackNull = await pipeline.summarizeServerCapabilities(server);
      expect(
        fallbackNull,
        'PromptQuorum (2 tools: search_apps, estimate_vram)',
      );

      final fallbackError = await pipeline.summarizeServerCapabilities(
        server,
        runModel: ({required systemInstruction, required prompt}) async {
          throw StateError('model unavailable');
        },
      );
      expect(
        fallbackError,
        'PromptQuorum (2 tools: search_apps, estimate_vram)',
      );
    });

    test('McpServerConfig.buildOrchestratorDescription combines summary and Topics within maxChars', () {
      const server = McpServerConfig(
        id: 'promptquorum',
        name: 'PromptQuorum',
        url: 'https://promptquorum.example/mcp',
        description:
            'Search local AI apps, hardware VRAM estimates, and open-weight models.',
        tools: <McpToolDefinition>[
          McpToolDefinition(name: 'compare_apps', title: 'Compare Apps'),
          McpToolDefinition(name: 'estimate_vram', title: 'Estimate VRAM'),
          McpToolDefinition(
            name: 'recommend_models',
            title: 'Recommend Models',
          ),
          McpToolDefinition(
            name: 'disabled_tool',
            title: 'Disabled Tool',
            enabled: false,
          ),
        ],
      );

      final desc = server.buildOrchestratorDescription(maxChars: 180);
      expect(desc.length, lessThanOrEqualTo(180));
      expect(desc, contains('Search local AI apps'));
      expect(desc, contains('Topics:'));
      expect(desc, contains('compare apps'));
      expect(desc, contains('estimate vram'));
      expect(desc, contains('recommend models'));
      expect(desc, isNot(contains('disabled')));

      final tight = server.buildOrchestratorDescription(maxChars: 110);
      expect(tight.length, lessThanOrEqualTo(110));
      expect(tight, contains('Topics:'));

      const fallbackServer = McpServerConfig(
        id: 'pq',
        name: 'PromptQuorum',
        url: 'https://promptquorum.example/mcp',
        tools: <McpToolDefinition>[
          McpToolDefinition(name: 'compare_apps', title: 'Compare Apps'),
          McpToolDefinition(name: 'estimate_vram', title: 'Estimate VRAM'),
        ],
      );
      final fallbackDesc = fallbackServer.buildOrchestratorDescription();
      expect(fallbackDesc, startsWith('PromptQuorum (2 tools). Topics:'));
      expect(fallbackDesc, contains('compare apps'));
      expect(fallbackDesc, contains('estimate vram'));
    });

    test('McpClientService.matchBestServerHint routes domain prompts and rejects general prompts', () {
      const servers = <McpServerConfig>[
        McpServerConfig(
          id: 'promptquorum',
          name: 'PromptQuorum',
          url: 'https://promptquorum.example/mcp',
          description:
              'Local AI apps directory for Ollama, LM Studio, VRAM estimates, and open-weight models.',
          tools: <McpToolDefinition>[
            McpToolDefinition(
              name: 'compare_apps',
              title: 'Compare Apps',
              description: 'Compare two or more local AI apps side by side.',
            ),
            McpToolDefinition(
              name: 'estimate_vram',
              title: 'Estimate VRAM',
              description:
                  'Calculate VRAM requirements for quantized Llama and local models.',
            ),
            McpToolDefinition(
              name: 'recommend_models',
              title: 'Recommend Models',
              description: 'Recommend models for a given hardware setup.',
            ),
          ],
        ),
        McpServerConfig(
          id: 'hackernews',
          name: 'Hacker News',
          url: 'https://hn.example/mcp',
          description: 'Browse top Hacker News stories and discussions.',
          tools: <McpToolDefinition>[
            McpToolDefinition(
              name: 'get_top_stories',
              title: 'Get Top Stories',
              description: 'Fetch current top stories from Hacker News.',
            ),
          ],
        ),
        McpServerConfig(
          id: 'github',
          name: 'GitHub',
          url: 'https://github.example/mcp',
          description: 'Search GitHub repositories, issues, and pull requests.',
          tools: <McpToolDefinition>[
            McpToolDefinition(
              name: 'search_repositories',
              title: 'Search Repositories',
              description: 'Search repositories on GitHub by topic or language.',
            ),
          ],
        ),
        McpServerConfig(
          id: 'disabled_srv',
          name: 'Disabled Server',
          url: 'https://disabled.example/mcp',
          enabled: false,
          tools: <McpToolDefinition>[
            McpToolDefinition(name: 'search_disabled'),
          ],
        ),
      ];

      expect(
        McpClientService.matchBestServerHint(
          'Compare Ollama and LM Studio',
          servers,
        )?.id,
        'promptquorum',
      );
      expect(
        McpClientService.matchBestServerHint(
          'estimate VRAM for Llama 3 8B',
          servers,
        )?.id,
        'promptquorum',
      );
      expect(
        McpClientService.matchBestServerHint(
          'top stories on Hacker News',
          servers,
        )?.id,
        'hackernews',
      );
      expect(
        McpClientService.matchBestServerHint(
          'search GitHub repositories for Flutter',
          servers,
        )?.id,
        'github',
      );
      expect(
        McpClientService.matchBestServerHint(
          'Write a haiku about rain',
          servers,
        ),
        isNull,
      );
      expect(
        McpClientService.matchBestServerHint(
          'Disabled Server search',
          servers,
        ),
        isNull,
      );
    });

    test('McpClientService.parseExplicitServerMention matches handles, ignores emails, and strips prompt', () {
      const servers = <McpServerConfig>[
        McpServerConfig(
          id: 'prompt-quorum',
          name: 'PromptQuorum',
          url: 'https://promptquorum.example/mcp',
        ),
        McpServerConfig(
          id: 'deepwiki',
          name: 'DeepWiki',
          url: 'https://deepwiki.example/mcp',
        ),
        McpServerConfig(
          id: 'github',
          name: 'GitHub',
          url: 'https://github.example/mcp',
        ),
        McpServerConfig(
          id: 'offline',
          name: 'Offline',
          url: 'https://offline.example/mcp',
          enabled: false,
        ),
      ];

      final pq = McpClientService.parseExplicitServerMention(
        '@promptquorum Compare Ollama and LM Studio',
        servers,
      );
      expect(pq, isNotNull);
      expect(pq!.server.id, 'prompt-quorum');
      expect(pq.strippedPrompt, 'Compare Ollama and LM Studio');

      final dw = McpClientService.parseExplicitServerMention(
        '@DeepWiki explain PAIOS architecture',
        servers,
      );
      expect(dw, isNotNull);
      expect(dw!.server.id, 'deepwiki');
      expect(dw.strippedPrompt, 'explain PAIOS architecture');

      final gh = McpClientService.parseExplicitServerMention(
        'Check @github for Puzzaks/PAIOS',
        servers,
      );
      expect(gh, isNotNull);
      expect(gh!.server.id, 'github');
      expect(gh.strippedPrompt, 'Check github for Puzzaks/PAIOS');

      final ghSentence = McpClientService.parseExplicitServerMention(
        'Hey, can you find yourself on @github?',
        servers,
      );
      expect(ghSentence, isNotNull);
      expect(ghSentence!.server.id, 'github');
      expect(
        ghSentence.strippedPrompt,
        'Hey, can you find yourself on github?',
      );

      final byToolName = McpClientService.parseExplicitServerMention(
        '@mcp_github list open issues',
        servers,
      );
      expect(byToolName, isNotNull);
      expect(byToolName!.server.id, 'github');
      expect(byToolName.strippedPrompt, 'list open issues');

      final onlyMention = McpClientService.parseExplicitServerMention(
        '  @github  ',
        servers,
      );
      expect(onlyMention, isNotNull);
      expect(onlyMention!.server.id, 'github');
      expect(onlyMention.strippedPrompt, '@github');

      // Emails must be ignored.
      expect(
        McpClientService.parseExplicitServerMention(
          'Contact foo@github.com for details',
          servers,
        ),
        isNull,
      );

      // Disabled servers must not match.
      expect(
        McpClientService.parseExplicitServerMention(
          '@offline check status',
          servers,
        ),
        isNull,
      );
    });
  });
}
