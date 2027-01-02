import 'dart:convert';

/// Response formatting, truncation, payload compaction, and citation helpers
/// for PAIOS internal tools.
abstract final class InternalToolFormatter {
  /// Standard error payload returned when an online internal tool runs offline.
  static Map<String, dynamic> offlineErrorMap() => const {
        'error': 'device_offline',
        'message':
            'Device is offline; cannot reach online lookup service right now.',
      };

  /// Trims `text` and truncates with `...` when it exceeds `maxChars`.
  static String truncate(String text, int maxChars) {
    final normalized = text.trim();
    if (normalized.length <= maxChars) return normalized;
    if (maxChars <= 3) return normalized.substring(0, maxChars);
    return '${normalized.substring(0, maxChars - 3).trimRight()}...';
  }

  /// Trims a search result payload map so its serialized JSON stays under [maxChars].
  static void compactSearchResult(
    Map<String, dynamic> result, {
    int maxChars = 900,
  }) {
    while (jsonEncode(result).length > maxChars) {
      if (result.containsKey('results')) {
        final items = result['results'];
        if (items is List && items.length > 1) {
          items.removeLast();
          continue;
        } else if (items is List && items.length == 1 && items.first is Map) {
          final first = items.first as Map;
          final snippet = first['snippet'];
          if (snippet is String && snippet.length > 80) {
            first['snippet'] = truncate(snippet, snippet.length - 40);
            continue;
          }
          if (first.containsKey('url')) {
            first.remove('url');
            continue;
          }
          result.remove('results');
          continue;
        } else {
          result.remove('results');
          continue;
        }
      }
      if (result.containsKey('answer')) {
        final current = result['answer'];
        if (current is String && current.length > 100) {
          result['answer'] = truncate(current, current.length - 50);
          continue;
        }
      }
      if (result.containsKey('related')) {
        final rel = result['related'];
        if (rel is List && rel.length > 1) {
          rel.removeLast();
        } else {
          result.remove('related');
        }
        continue;
      }
      if (result.containsKey('abstract')) {
        final current = result['abstract'] as String;
        if (current.length > 120) {
          result['abstract'] = truncate(current, current.length - 80);
          continue;
        }
      }
      if (result.containsKey('definition')) {
        final current = result['definition'] as String;
        if (current.length > 80) {
          result['definition'] = truncate(current, current.length - 60);
          continue;
        }
        result.remove('definition');
        continue;
      }
      if (result.containsKey('url')) {
        result.remove('url');
        continue;
      }
      break;
    }
  }

  /// Converts a raw tool result (Map or JSON string) into clean, human-readable
  /// notes for synthesis so Gemini Nano does not echo raw JSON keys like
  /// `found`, `title`, `description`, `extract`, or `url`.
  static String formatResultForSynthesis(String toolName, dynamic rawResult) {
    dynamic decoded = rawResult;
    if (rawResult is String) {
      final trimmed = rawResult.trim();
      if (trimmed.isEmpty) return '';
      try {
        decoded = jsonDecode(trimmed);
      } catch (_) {
        return trimmed;
      }
    }
    if (decoded is! Map) {
      return decoded?.toString() ?? '';
    }

    final normalizedTool = toolName.trim().toLowerCase();
    if (decoded['found'] == false) {
      final msg = decoded['message']?.toString().trim();
      if (msg != null && msg.isNotEmpty) return msg;
    }

    if (normalizedTool == 'query_aicore_documentation' ||
        normalizedTool == 'about_paios' ||
        normalizedTool == 'paios_info' ||
        normalizedTool == 'get_paios_info') {
      if (decoded['found'] == false) {
        final content = decoded['content']?.toString().trim() ?? '';
        if (content.isNotEmpty) return content;
      }
      final title = (decoded['sectionTitle']?.toString().trim() ?? '').isNotEmpty
          ? decoded['sectionTitle']!.toString().trim()
          : (decoded['title']?.toString().trim() ?? '');
      final pageTitle = decoded['pageTitle']?.toString().trim() ?? '';
      final content = decoded['content']?.toString().trim() ?? '';
      final lines = <String>[];
      if (title.isNotEmpty) {
        final header = pageTitle.isNotEmpty && pageTitle != title
            ? 'Documentation section: $title ($pageTitle)'
            : 'Documentation section: $title';
        lines.add(header);
      }
      if (content.isNotEmpty) {
        lines.add(content);
      }
      if (lines.isNotEmpty) {
        return lines.join('\n\n');
      }
    }

    if (normalizedTool == 'wikipedia_summary' ||
        normalizedTool == 'wikipedia_details') {
      final title = decoded['title']?.toString().trim() ?? '';
      final description = decoded['description']?.toString().trim() ?? '';
      final extract = decoded['extract']?.toString().trim() ?? '';
      final details = decoded['details']?.toString().trim() ?? '';
      final url = decoded['url']?.toString().trim() ?? '';
      final lines = <String>[];
      if (title.isNotEmpty) {
        final header = description.isNotEmpty
            ? 'Source: Wikipedia — $title ($description)'
            : 'Source: Wikipedia — $title';
        lines.add(header);
      } else {
        lines.add('Source: Wikipedia');
      }
      if (url.isNotEmpty) {
        lines.add('Reference link: $url');
      }
      if (extract.isNotEmpty) {
        lines.add('Summary: $extract');
      }
      if (details.isNotEmpty) {
        lines.add('Details: $details');
      }
      if (lines.isNotEmpty) {
        return lines.join('\n');
      }
    }

    if (normalizedTool == 'web_search' ||
        normalizedTool == 'duckduckgo_search') {
      final source = decoded['source']?.toString().trim().toLowerCase() ?? '';
      final heading = decoded['heading']?.toString().trim() ?? '';
      final answer = decoded['answer']?.toString().trim() ?? '';
      final abstractText = decoded['abstract']?.toString().trim() ?? '';
      final definition = decoded['definition']?.toString().trim() ?? '';
      final url = decoded['url']?.toString().trim() ?? '';
      final results = decoded['results'];
      final related = decoded['related'];
      final sourceLabel = source == 'wikipedia_fallback'
          ? 'Source: Wikipedia'
          : 'Source: Web Search (SearXNG)';
      final lines = <String>[
        heading.isNotEmpty ? '$sourceLabel — $heading' : sourceLabel,
      ];
      if (url.isNotEmpty) lines.add('Reference link: $url');
      if (answer.isNotEmpty) lines.add('Answer: $answer');
      if (abstractText.isNotEmpty) lines.add('Summary: $abstractText');
      if (definition.isNotEmpty) lines.add('Definition: $definition');
      if (results is List && results.isNotEmpty) {
        for (final item in results) {
          if (item is! Map) continue;
          final title = item['title']?.toString().trim() ?? '';
          final snippet =
              (item['snippet'] ?? item['content'] ?? '').toString().trim();
          final itemUrl = item['url']?.toString().trim() ?? '';
          final parts = <String>[];
          if (title.isNotEmpty && snippet.isNotEmpty) {
            parts.add('$title: $snippet');
          } else if (title.isNotEmpty) {
            parts.add(title);
          } else if (snippet.isNotEmpty) {
            parts.add(snippet);
          }
          if (itemUrl.isNotEmpty) {
            parts.add('($itemUrl)');
          }
          if (parts.isNotEmpty) {
            lines.add('• ${parts.join(' ')}');
          }
        }
      }
      if (related is List && related.isNotEmpty) {
        for (final item in related) {
          final text = item?.toString().trim() ?? '';
          if (text.isNotEmpty) lines.add('• $text');
        }
      }
      if (lines.length > 1) return lines.join('\n');
    }

    if (normalizedTool == 'weather_forecast') {
      final loc = decoded['location'];
      final cur = decoded['current'];
      final daily = decoded['daily'];
      final lines = <String>[];
      if (loc is Map) {
        final locParts = [
          loc['name']?.toString().trim(),
          loc['region']?.toString().trim(),
          loc['country']?.toString().trim(),
        ].whereType<String>().where((s) => s.isNotEmpty).toList();
        if (locParts.isNotEmpty) {
          lines.add('Location: ${locParts.join(', ')}');
        }
      }
      if (cur is Map) {
        final cond = cur['condition']?.toString().trim() ?? '';
        final temp = cur['temperature_c'];
        final feels = cur['apparent_temperature_c'];
        final wind = cur['wind_speed_kmh'];
        final hum = cur['humidity_percent'];
        final parts = <String>[
          if (cond.isNotEmpty) cond,
          if (temp != null) '$temp°C',
          if (feels != null) 'feels like $feels°C',
          if (hum != null) 'humidity $hum%',
          if (wind != null) 'wind $wind km/h',
        ];
        if (parts.isNotEmpty) {
          lines.add('Current conditions: ${parts.join(', ')}');
        }
      }
      if (daily is List && daily.isNotEmpty) {
        for (final day in daily) {
          if (day is Map) {
            final date = day['date']?.toString().trim() ?? '';
            final maxT = day['temp_max_c'];
            final minT = day['temp_min_c'];
            final precip = day['precipitation_probability_percent'];
            final dayParts = <String>[
              if (minT != null && maxT != null) '$minT°C to $maxT°C',
              if (precip != null) 'precipitation chance $precip%',
            ];
            if (date.isNotEmpty && dayParts.isNotEmpty) {
              lines.add('Forecast ($date): ${dayParts.join(', ')}');
            }
          }
        }
      }
      if (lines.isNotEmpty) return lines.join('\n');
    }

    // Generic tool map formatter: omit boolean status noise like `found: true`
    const ignoredStatusKeys = {'found', 'success', 'ok'};
    final lines = <String>[];
    decoded.forEach((rawKey, value) {
      final keyStr = rawKey.toString();
      if (ignoredStatusKeys.contains(keyStr.toLowerCase()) && value == true) {
        return;
      }
      final label = _humanizeFieldName(keyStr);
      if (value is Map) {
        final subParts = value.entries
            .where((e) => e.value != null && e.value.toString().isNotEmpty)
            .map((e) => '${_humanizeFieldName(e.key.toString())}: ${e.value}')
            .join(', ');
        if (subParts.isNotEmpty) lines.add('$label: $subParts');
      } else if (value is List) {
        if (value.isEmpty) {
          lines.add('$label: none');
        } else if (value.first is Map) {
          lines.add('$label (${value.length}):');
          for (final item in value.take(5)) {
            if (item is Map) {
              final summary = item.entries
                  .take(4)
                  .map(
                    (e) => '${_humanizeFieldName(e.key.toString())}: ${e.value}',
                  )
                  .join(', ');
              lines.add('• $summary');
            }
          }
          if (value.length > 5) {
            lines.add('• ...and ${value.length - 5} more');
          }
        } else {
          lines.add('$label: ${value.join(', ')}');
        }
      } else if (value != null && value.toString().isNotEmpty) {
        lines.add('$label: $value');
      }
    });
    if (lines.isEmpty) {
      return 'Completed ${toolName.isNotEmpty ? toolName : 'tool'} with no additional details.';
    }
    return lines.join('\n');
  }

  static String _humanizeFieldName(String raw) {
    final cleaned = raw.replaceAll('_', ' ').trim();
    if (cleaned.isEmpty) return raw;
    return cleaned[0].toUpperCase() + cleaned.substring(1);
  }
}
