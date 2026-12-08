import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../../../theme/app_theme.dart';
import '../../../../../widgets/content_shimmer.dart';

class TableShimmer extends StatelessWidget {
  const TableShimmer({
    super.key,
    required this.columns,
    required this.tileHeight,
    required this.showAreaPlaceholder,
  });

  final int columns;
  final double tileHeight;
  final bool showAreaPlaceholder;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return ContentShimmer(
      label: 'please_wait'.tr,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 12,
          children: [
            if (showAreaPlaceholder)
              const Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  SkeletonBlock(width: 84, height: 34, radius: 9),
                  SkeletonBlock(width: 104, height: 34, radius: 9),
                  SkeletonBlock(width: 68, height: 34, radius: 9),
                ],
              ),
            GridView.builder(
              primary: false,
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: columns,
                mainAxisExtent: tileHeight,
                mainAxisSpacing: 10,
                crossAxisSpacing: 10,
              ),
              itemCount: columns * 2,
              itemBuilder: (context, _) => DecoratedBox(
                decoration: BoxDecoration(
                  border: Border.all(color: colors.border),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Padding(
                  padding: EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 10,
                    children: [
                      SkeletonBlock(width: 34, height: 34, radius: 9),
                      SkeletonBlock(width: 96, height: 14),
                      SkeletonBlock(width: 68, height: 10),
                      Spacer(),
                      SkeletonBlock(height: 26),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
