import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../../../../widgets/content_shimmer.dart';

class CategoryShimmer extends StatelessWidget {
  const CategoryShimmer({super.key, required this.direction});

  final Axis direction;

  @override
  Widget build(BuildContext context) {
    final horizontal = direction == Axis.horizontal;
    return ContentShimmer(
      label: 'please_wait'.tr,
      child: ListView.separated(
        primary: false,
        physics: const NeverScrollableScrollPhysics(),
        scrollDirection: direction,
        padding: horizontal
            ? const EdgeInsets.symmetric(horizontal: 12, vertical: 5)
            : const EdgeInsets.fromLTRB(10, 12, 10, 12),
        itemCount: 8,
        separatorBuilder: (_, _) =>
            horizontal ? const SizedBox(width: 6) : const SizedBox(height: 6),
        itemBuilder: (_, index) => SkeletonBlock(
          width: horizontal ? 62 + (index % 3) * 16 : null,
          height: 44,
          radius: 9,
        ),
      ),
    );
  }
}
