import 'package:flutter/material.dart';
import 'package:shimmer/shimmer.dart';

import '../theme/app_theme.dart';

class ContentShimmer extends StatelessWidget {
  const ContentShimmer({super.key, required this.label, required this.child});

  final String label;
  final Widget child;

  static Color baseColor(BuildContext context) {
    final colors = AppColors.of(context);
    return Color.alphaBlend(
      colors.text.withValues(alpha: colors.isDark ? .13 : .09),
      colors.card,
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return Semantics(
      label: label,
      liveRegion: true,
      excludeSemantics: true,
      child: RepaintBoundary(
        child: MediaQuery.disableAnimationsOf(context)
            ? child
            : Shimmer.fromColors(
                baseColor: baseColor(context),
                highlightColor: Color.lerp(
                  colors.card,
                  colors.text,
                  colors.isDark ? .23 : .025,
                )!,
                period: const Duration(milliseconds: 1700),
                direction: Directionality.of(context) == TextDirection.rtl
                    ? ShimmerDirection.rtl
                    : ShimmerDirection.ltr,
                child: child,
              ),
      ),
    );
  }
}

class SkeletonBlock extends StatelessWidget {
  const SkeletonBlock({
    super.key,
    this.width,
    required this.height,
    this.radius = 7,
  });

  final double? width;
  final double height;
  final double radius;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: ContentShimmer.baseColor(context),
        borderRadius: BorderRadius.circular(radius),
      ),
    );
  }
}

class ContentRowsShimmer extends StatelessWidget {
  const ContentRowsShimmer({
    super.key,
    required this.label,
    this.rows = 3,
  });

  final String label;
  final int rows;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return ContentShimmer(
      label: label,
      child: Column(
        spacing: 8,
        children: [
          for (var index = 0; index < rows; index++)
            DecoratedBox(
              decoration: BoxDecoration(
                border: Border.all(color: colors.border),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Row(
                  spacing: 12,
                  children: [
                    const SkeletonBlock(width: 34, height: 34, radius: 9),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        spacing: 8,
                        children: [
                          FractionallySizedBox(
                            widthFactor: index.isEven ? .7 : .55,
                            child: const SkeletonBlock(height: 12),
                          ),
                          const FractionallySizedBox(
                            widthFactor: .4,
                            child: SkeletonBlock(height: 9),
                          ),
                        ],
                      ),
                    ),
                    const SkeletonBlock(width: 36, height: 14),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}
