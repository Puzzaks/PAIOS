import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:geminilocal/controllers/paios_chat_controller.dart';

/// Compact status pill shown above the chat composer while voice input
/// (STT listening with live RMS bars) or TTS playback is active.
class VoiceStatusPill extends StatelessWidget {
  final PaiosChatController engine;
  final bool isCompactHeight;

  const VoiceStatusPill({
    super.key,
    required this.engine,
    required this.isCompactHeight,
  });

  @override
  Widget build(BuildContext context) {
    if (!engine.isSpeechAvailable ||
        (!engine.isVoiceListening && !engine.isVoiceSpeaking)) {
      return const SizedBox.shrink();
    }

    final ColorScheme scheme = Theme.of(context).colorScheme;
    final TextTheme textTheme = Theme.of(context).textTheme;
    final bool listening = engine.isVoiceListening;
    final double normalizedRms =
        ((engine.voiceRmsDb + 2.0) / 12.0).clamp(0.18, 1.0);
    const List<double> barScales = <double>[0.45, 0.8, 1.0, 0.72, 0.5];

    return Padding(
      padding: EdgeInsets.fromLTRB(
        isCompactHeight ? 16 : 20,
        isCompactHeight ? 4 : 8,
        isCompactHeight ? 16 : 20,
        0,
      ),
      child: Material(
        key: ValueKey<String>(
          listening ? 'voice_listening_pill' : 'voice_speaking_pill',
        ),
        color: listening
            ? scheme.primaryContainer
            : scheme.secondaryContainer,
        borderRadius: BorderRadius.circular(20),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
          child: Row(
            children: [
              if (listening) ...[
                Row(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    for (final scale in barScales)
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 90),
                        margin: const EdgeInsets.symmetric(horizontal: 1.5),
                        width: 3,
                        height: (6 + (16 * normalizedRms * scale))
                            .clamp(6.0, 22.0),
                        decoration: BoxDecoration(
                          color: scheme.onPrimaryContainer,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                  ],
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    engine.dict.value('voice_listening'),
                    style: textTheme.labelLarge?.copyWith(
                      color: scheme.onPrimaryContainer,
                      fontWeight: FontWeight.w600,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                IconButton(
                  key: const ValueKey<String>('voice_cancel_btn'),
                  icon: Icon(
                    Icons.close_rounded,
                    size: 20,
                    color: scheme.onPrimaryContainer,
                  ),
                  tooltip: MaterialLocalizations.of(context).cancelButtonLabel,
                  visualDensity: VisualDensity.compact,
                  onPressed: () {
                    HapticFeedback.lightImpact();
                    engine.cancelVoiceInput();
                  },
                ),
                IconButton(
                  key: const ValueKey<String>('voice_stop_listening_btn'),
                  icon: Icon(
                    Icons.stop_circle_rounded,
                    size: 22,
                    color: scheme.onPrimaryContainer,
                  ),
                  tooltip: engine.dict.value('voice_input'),
                  visualDensity: VisualDensity.compact,
                  onPressed: () {
                    HapticFeedback.lightImpact();
                    engine.stopVoiceInput();
                  },
                ),
              ] else ...[
                Icon(
                  Icons.volume_up_rounded,
                  size: 20,
                  color: scheme.onSecondaryContainer,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    engine.dict.value('voice_speaking'),
                    style: textTheme.labelLarge?.copyWith(
                      color: scheme.onSecondaryContainer,
                      fontWeight: FontWeight.w600,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                TextButton.icon(
                  key: const ValueKey<String>('voice_stop_speaking_pill_btn'),
                  style: TextButton.styleFrom(
                    foregroundColor: scheme.onSecondaryContainer,
                    visualDensity: VisualDensity.compact,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  icon: const Icon(Icons.stop_circle_rounded, size: 18),
                  label: Text(engine.dict.value('voice_stop_speaking')),
                  onPressed: () {
                    HapticFeedback.lightImpact();
                    engine.stopSpeaking();
                  },
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
