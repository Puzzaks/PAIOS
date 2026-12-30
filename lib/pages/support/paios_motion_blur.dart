import 'package:flutter/material.dart';
import 'package:m3x/m3x.dart' show MotionBlurContainer;
import 'package:provider/provider.dart';

import '../../engine.dart';

/// Wraps [MotionBlurContainer] with PAIOS's user-configurable motion blur
/// toggle and intensity multiplier from [AIEngine].
///
/// Falls back to enabled at `1.0x` when [AIEngine] is not present in the
/// widget tree (e.g. Flutter Web / `RemotePaiosController` hosts).
class PaiosMotionBlur extends StatelessWidget {
  final Widget child;

  const PaiosMotionBlur({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    bool enabled = true;
    double intensity = 1.0;
    try {
      final engine = context.watch<AIEngine>();
      enabled = engine.motionBlurEnabled;
      intensity = engine.motionBlurIntensity.clamp(0.25, 2.0).toDouble();
    } catch (_) {
      enabled = true;
      intensity = 1.0;
    }

    return MotionBlurContainer(
      enabled: enabled,
      blurFactor: 0.0035 * intensity,
      maxBlur: 8.0 * intensity,
      child: child,
    );
  }
}
