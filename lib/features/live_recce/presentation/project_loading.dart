import 'package:flutter/material.dart';

import '../../../core/theme/app_theme.dart';

/// A soft pulse shared by the placeholders of one screen (one animation, not one per box).
class SkeletonPulse extends StatefulWidget {
  const SkeletonPulse({super.key, required this.child});
  final Widget child;
  @override
  State<SkeletonPulse> createState() => _SkeletonPulseState();
}

class _SkeletonPulseState extends State<SkeletonPulse> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1100))..repeat(reverse: true);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(opacity: Tween(begin: 0.45, end: 1.0).animate(CurvedAnimation(parent: _c, curve: Curves.easeInOut)), child: widget.child);
}

class _Bone extends StatelessWidget {
  const _Bone({required this.width, this.height = 12, this.radius = 6});
  final double width, height, radius;
  @override
  Widget build(BuildContext context) => Container(width: width, height: height, decoration: BoxDecoration(color: const Color(0xFFE6E8EC), borderRadius: BorderRadius.circular(radius)));
}

/// Placeholder with the layout of a shop card: name + status badge, code, address, product line, progress bar, expected date.
class ShopCardSkeleton extends StatelessWidget {
  const ShopCardSkeleton({super.key});
  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(14), border: Border.all(color: const Color(0xFFEDEFF2))),
      child: LayoutBuilder(builder: (context, c) {
        final w = c.maxWidth;
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [_Bone(width: w * 0.45, height: 16), const Spacer(), const _Bone(width: 92, height: 24, radius: 12)]),
          const SizedBox(height: 10),
          _Bone(width: w * 0.3),
          const SizedBox(height: 8),
          _Bone(width: w * 0.85),
          const SizedBox(height: 6),
          _Bone(width: w * 0.55),
          const SizedBox(height: 12),
          Row(children: [Expanded(child: _Bone(width: w, height: 6)), const SizedBox(width: 10), const _Bone(width: 30)]),
          const SizedBox(height: 12),
          _Bone(width: w * 0.4, height: 10),
        ]);
      }),
    );
  }
}

/// Shop list placeholders while the project is not ready (opening or refreshing).
class ShopListSkeleton extends StatelessWidget {
  const ShopListSkeleton({super.key, this.count = 4});
  final int count;
  @override
  Widget build(BuildContext context) => SkeletonPulse(
        child: Column(key: const ValueKey('shop-skeleton'), children: [
          // the Start area
          Container(height: 48, decoration: BoxDecoration(color: const Color(0xFFE6E8EC), borderRadius: BorderRadius.circular(12))),
          const SizedBox(height: 14),
          for (var i = 0; i < count; i++) ...[const ShopCardSkeleton(), const SizedBox(height: 10)],
        ]),
      );
}

/// Placeholder of the bottom End / Complete & End button until the project state is known.
class ActionBarSkeleton extends StatelessWidget {
  const ActionBarSkeleton({super.key});
  @override
  Widget build(BuildContext context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: SkeletonPulse(child: Container(key: const ValueKey('action-skeleton'), height: 48, decoration: BoxDecoration(color: const Color(0xFFE6E8EC), borderRadius: BorderRadius.circular(12)))),
        ),
      );
}

/// Slim, icon-only refresh indicator: a turning refresh icon in the brand red on a light strip. No text: movement alone says it.
/// (No Lottie package or asset exists in the app, so the native animated icon is used instead of adding a dependency.)
class RefreshStrip extends StatefulWidget {
  const RefreshStrip({super.key});
  @override
  State<RefreshStrip> createState() => _RefreshStripState();
}

class _RefreshStripState extends State<RefreshStrip> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 900))..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Container(
        key: const ValueKey('refresh-strip'),
        height: 40,
        margin: const EdgeInsets.fromLTRB(16, 4, 16, 4),
        decoration: BoxDecoration(color: AdinnColors.red.withValues(alpha: 0.06), borderRadius: BorderRadius.circular(12)),
        alignment: Alignment.center,
        child: Semantics(
          label: 'Refreshing',
          child: RotationTransition(turns: _c, child: const Icon(Icons.refresh, color: AdinnColors.red, size: 24)),
        ),
      );
}
