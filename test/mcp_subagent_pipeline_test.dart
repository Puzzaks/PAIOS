import 'package:flutter_test/flutter_test.dart';
import 'package:geminilocal/services/mcp_client_service.dart';
import 'package:geminilocal/services/mcp_subagent_pipeline.dart';

class _RecordedToolCall {
  final String toolName;
  final Map<String, dynamic> arguments;

  const _RecordedToolCall({
    required this.toolName,
    required this.arguments,
  });
}

class _FakeMcpClientService extends McpClientService {
  final Future<({String text, bool isError})> Function(
    String toolName,
    Map<String, dynamic> arguments,
  ) onCallTool;

  final List<_RecordedToolCall> calls = <_RecordedToolCall>[];

  _FakeMcpClientService({required this.onCallTool});

  @override
  Future<McpToolCallResult> callToolDetailed(
    McpServerConfig server, {
    required String toolName,
    required Map<String, dynamic> arguments,
    String? sessionId,
    bool closeSessionOnComplete = true,
  }) async {
    calls.add(
      _RecordedToolCall(
        toolName: toolName,
        arguments: Map<String, dynamic>.from(arguments),
      ),
    );
    final res = await onCallTool(toolName, arguments);
    return McpToolCallResult(
      text: res.text,
      isError: res.isError,
      updatedServer: server,
      sessionId: sessionId,
    );
  }

  @override
  Future<String> callTool(
    McpServerConfig server, {
    required String toolName,
    required Map<String, dynamic> arguments,
    String? sessionId,
  }) async {
    final res = await callToolDetailed(
      server,
      toolName: toolName,
      arguments: arguments,
      sessionId: sessionId,
    );
    return res.text;
  }
}

McpServerConfig _buildDeepWikiServer() {
  return const McpServerConfig(
    id: 'deepwiki',
    name: 'DeepWiki',
    url: 'https://mcp.deepwiki.com/mcp',
    description: 'Ask questions about GitHub repositories.',
    tools: <McpToolDefinition>[
      McpToolDefinition(
        name: 'ask_wiki_question',
        title: 'Ask Wiki Question',
        description: 'Ask a question about a GitHub repository.',
        inputSchema: <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'repoName': <String, dynamic>{'type': 'string'},
            'question': <String, dynamic>{'type': 'string'},
          },
          'required': <String>['repoName', 'question'],
        },
      ),
    ],
  );
}

void main() {
  group('McpSubagentPipeline.looksLikeCorrectableToolError', () {
    test('returns true for DeepWiki invalid repoName format error', () {
      const deepWikiError =
          'Invalid repoName format: "PAIOS by Puzzak". Expected format is "owner/repo", e.g. "facebook/react".';
      expect(
        McpSubagentPipeline.looksLikeCorrectableToolError(deepWikiError),
        isTrue,
      );
    });

    test('returns true for schema/argument/validation errors', () {
      expect(
        McpSubagentPipeline.looksLikeCorrectableToolError(
          'MCP error -32602: Invalid arguments: Missing required property "repoName".',
        ),
        isTrue,
      );
      expect(
        McpSubagentPipeline.looksLikeCorrectableToolError(
          'Validation error: limit must be a positive integer.',
        ),
        isTrue,
      );
    });

    test('returns false for rate-limit, auth, server, and not-found errors', () {
      expect(
        McpSubagentPipeline.looksLikeCorrectableToolError(
          'HTTP 429 Too Many Requests: Rate limit exceeded.',
        ),
        isFalse,
      );
      expect(
        McpSubagentPipeline.looksLikeCorrectableToolError(
          'Repository not found. You can try indexing it yourself at https://deepwiki.com.',
        ),
        isFalse,
      );
      expect(
        McpSubagentPipeline.looksLikeCorrectableToolError(
          '401 Unauthorized: invalid token.',
        ),
        isFalse,
      );
      expect(
        McpSubagentPipeline.looksLikeCorrectableToolError(
          '503 Service Unavailable: request timed out.',
        ),
        isFalse,
      );
      expect(
        McpSubagentPipeline.looksLikeCorrectableToolError(''),
        isFalse,
      );
    });
  });

  group('McpSubagentPipeline 1-shot self-healing retry', () {
    test('self-heals on DeepWiki format error and returns healed answer + args',
        () async {
      final server = _buildDeepWikiServer();
      final client = _FakeMcpClientService(
        onCallTool: (toolName, args) async {
          if (args['repoName'] == 'PAIOS by Puzzak') {
            return (
              text:
                  'Invalid repoName format: "PAIOS by Puzzak". Expected format is "owner/repo", e.g. "facebook/react".',
              isError: true,
            );
          }
          if (args['repoName'] == 'Puzzaks/PAIOS') {
            return (
              text: 'PAIOS is an on-device local AI Flutter app by Puzzak.',
              isError: false,
            );
          }
          return (
            text: 'Unexpected repoName: ${args['repoName']}',
            isError: true,
          );
        },
      );
      addTearDown(client.dispose);

      final pipeline = McpSubagentPipeline(client);
      final statuses = <String>[];
      final modelCalls = <({String systemInstruction, String prompt})>[];

      final result = await pipeline.execute(
        server: server,
        userRequest: 'Give me an overview of PAIOS',
        onStatus: statuses.add,
        runModel: ({required systemInstruction, required prompt}) async {
          modelCalls.add((
            systemInstruction: systemInstruction,
            prompt: prompt,
          ));
          if (modelCalls.length == 1) {
            // Stage 1 router returns an invalid repoName format.
            return '{"tool":"ask_wiki_question","arguments":{"repoName":"PAIOS by Puzzak","question":"overview"}}';
          }
          // Repair inference fixes repoName using the identity hint + error.
          return '{"tool":"ask_wiki_question","arguments":{"repoName":"Puzzaks/PAIOS","question":"overview"}}';
        },
      );

      // Verify identity hint includes canonical GitHub repo in both router and repair prompts.
      expect(
        modelCalls.first.systemInstruction,
        contains('PAIOS by Puzzak (GitHub repo: Puzzaks/PAIOS)'),
      );
      expect(modelCalls.length, 2);
      expect(
        modelCalls[1].systemInstruction,
        contains('PAIOS by Puzzak (GitHub repo: Puzzaks/PAIOS)'),
      );
      expect(modelCalls[1].prompt, contains('Invalid repoName format'));

      // Verify exact 2 tool calls: failed attempt + 1 healed retry.
      expect(client.calls.length, 2);
      expect(client.calls[0].arguments['repoName'], 'PAIOS by Puzzak');
      expect(client.calls[1].arguments['repoName'], 'Puzzaks/PAIOS');

      // Verify status notification and healed pipeline result.
      expect(statuses, contains('Retrying ask_wiki_question…'));
      expect(result.error, isNull);
      expect(result.toolName, 'ask_wiki_question');
      expect(result.arguments, <String, dynamic>{
        'repoName': 'Puzzaks/PAIOS',
        'question': 'overview',
      });
      expect(
        result.distilledResponse,
        'PAIOS is an on-device local AI Flutter app by Puzzak.',
      );
    });

    test(
        'does NOT execute a second callTool if repair returns identical arguments',
        () async {
      final server = _buildDeepWikiServer();
      const formatError =
          'Invalid repoName format: "PAIOS by Puzzak". Expected format is "owner/repo", e.g. "facebook/react".';

      final client = _FakeMcpClientService(
        onCallTool: (toolName, args) async => (
          text: formatError,
          isError: true,
        ),
      );
      addTearDown(client.dispose);

      final pipeline = McpSubagentPipeline(client);
      int modelTurn = 0;

      final result = await pipeline.execute(
        server: server,
        userRequest: 'Give me an overview of PAIOS',
        runModel: ({required systemInstruction, required prompt}) async {
          modelTurn++;
          // Both router and repair produce the exact same arguments (even with swapped key order).
          if (modelTurn == 1) {
            return '{"tool":"ask_wiki_question","arguments":{"repoName":"PAIOS by Puzzak","question":"overview"}}';
          }
          return '{"tool":"ask_wiki_question","arguments":{"question":"overview","repoName":"PAIOS by Puzzak"}}';
        },
      );

      expect(modelTurn, 2);
      expect(client.calls.length, 1);
      expect(result.error, isNull);
      expect(result.distilledResponse, formatError);
    });

    test('gracefully falls back to original tool result if repair throws',
        () async {
      final server = _buildDeepWikiServer();
      const formatError =
          'Invalid repoName format: "PAIOS by Puzzak". Expected format is "owner/repo".';

      final client = _FakeMcpClientService(
        onCallTool: (toolName, args) async => (
          text: formatError,
          isError: true,
        ),
      );
      addTearDown(client.dispose);

      final pipeline = McpSubagentPipeline(client);
      int modelTurn = 0;

      final result = await pipeline.execute(
        server: server,
        userRequest: 'Give me an overview of PAIOS',
        runModel: ({required systemInstruction, required prompt}) async {
          modelTurn++;
          if (modelTurn == 1) {
            return '{"tool":"ask_wiki_question","arguments":{"repoName":"PAIOS by Puzzak","question":"overview"}}';
          }
          throw StateError('On-device model busy');
        },
      );

      expect(modelTurn, 2);
      expect(client.calls.length, 1);
      expect(result.error, isNull);
      expect(result.distilledResponse, formatError);
    });

    test('never retries more than once even if retried call still returns error',
        () async {
      final server = _buildDeepWikiServer();
      const formatError =
          'Invalid repoName format: bad value. Expected format is "owner/repo".';

      final client = _FakeMcpClientService(
        onCallTool: (toolName, args) async => (
          text: formatError,
          isError: true,
        ),
      );
      addTearDown(client.dispose);

      final pipeline = McpSubagentPipeline(client);
      int modelTurn = 0;

      final result = await pipeline.execute(
        server: server,
        userRequest: 'Give me an overview of PAIOS',
        runModel: ({required systemInstruction, required prompt}) async {
          modelTurn++;
          if (modelTurn == 1) {
            return '{"tool":"ask_wiki_question","arguments":{"repoName":"PAIOS by Puzzak","question":"overview"}}';
          }
          return '{"tool":"ask_wiki_question","arguments":{"repoName":"Puzzaks/PAIOS","question":"overview"}}';
        },
      );

      expect(modelTurn, 2);
      expect(client.calls.length, 2);
      expect(result.arguments['repoName'], 'Puzzaks/PAIOS');
      expect(result.distilledResponse, formatError);
    });
  });
}
