import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../../../../widgets/content_shimmer.dart';

class FoodItemShimmer extends StatelessWidget {
  const FoodItemShimmer({
    super.key,
    required this.columns,
    required this.tileHeight,
    required this.rows,
    this.label,
  });

  final int columns;
  final double tileHeight;
  final int rows;
  final String? label;

  @override
  Widget build(BuildContext context) {
    final base = ContentShimmer.baseColor(context);
    final skeleton = Padding(
      padding: const EdgeInsets.fromLTRB(12, 14, 12, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 10,
        children: [
          _SkeletonBlock(color: base, width: 100, height: 18),
          for (var row = 0; row < rows; row++)
            Row(
              spacing: 10,
              children: [
                for (var column = 0; column < columns; column++)
                  Expanded(
                    child: SizedBox(
                      height: tileHeight,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          border: Border.all(color: base),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Expanded(
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  color: base,
                                  borderRadius: const BorderRadius.vertical(
                                    top: Radius.circular(12),
                                  ),
                                ),
                              ),
                            ),
                            Padding(
                              padding: const EdgeInsets.all(11),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      spacing: 8,
                                      children: [
                                        FractionallySizedBox(
                                          widthFactor: .8,
                                          child: _SkeletonBlock(
                                            color: base,
                                            height: 12,
                                          ),
                                        ),
                                        FractionallySizedBox(
                                          widthFactor: .5,
                                          child: _SkeletonBlock(
                                            color: base,
                                            height: 10,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  _SkeletonBlock(
                                    color: base,
                                    width: 32,
                                    height: 32,
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
        ],
      ),
    );

    return ContentShimmer(
      label: label ?? 'dashboard_loading_products'.tr,
      child: skeleton,
    );
  }
}

class _SkeletonBlock extends StatelessWidget {
  const _SkeletonBlock({
    required this.color,
    required this.height,
    this.width,
  });

  final Color color;
  final double height;
  final double? width;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: width,
      height: height,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(6),
        ),
      ),
    );
  }
}
