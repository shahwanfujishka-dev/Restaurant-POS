import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../../../../theme/app_theme.dart';
import '../../../../../../widgets/navigation_rail.dart';
import '../../../../controller/dashboard_controller.dart';
import '../../models/dashboard_models.dart';

class FoodItemCard extends StatelessWidget {
  const FoodItemCard({super.key, required this.item, this.onTap});

  final FoodItemModel item;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final accent = posNavigationAccent(context);
    final radius = BorderRadius.circular(12);
    final placeholder = ColoredBox(
      color: colors.textField,
      child: Center(
        child: Icon(Icons.restaurant_menu, size: 30, color: colors.subtext),
      ),
    );
    return Material(
      color: colors.card,
      shape: RoundedRectangleBorder(
        borderRadius: radius,
        side: BorderSide(color: colors.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (item.image.isEmpty)
                    placeholder
                  else
                    CachedNetworkImage(
                      imageUrl: item.image,
                      fit: BoxFit.cover,
                      memCacheWidth: 480,
                      fadeInDuration: Duration.zero,
                      fadeOutDuration: Duration.zero,
                      placeholder: (_, _) => placeholder,
                      errorWidget: (_, _, _) => placeholder,
                    ),
                  if (item.isVeg == 1 || item.isVeg == 2)
                    Positioned(
                      top: 17,
                      left: -25,
                      width: 104,
                      height: 20,
                      child: Transform.rotate(
                        angle: -math.pi / 4,
                        child: ColoredBox(
                          color: item.isVeg == 1
                              ? const Color(0xFF246238)
                              : Theme.of(context).colorScheme.error,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 17),
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(
                                (item.isVeg == 1
                                        ? 'dashboard_veg'
                                        : 'dashboard_non_veg')
                                    .tr,
                                style: TextStyle(
                                  color: item.isVeg == 1
                                      ? Colors.white
                                      : Theme.of(context).colorScheme.onError,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(11, 8, 8, 5),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: colors.text,
                      fontSize: 14,
                      height: 1.2,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Row(
                    children: [
                      Expanded(
                        child: Obx(() {
                          final tax =
                              Get.find<DashboardController>().vatType.value == 0
                              ? item.price * item.prd_tax / 100
                              : 0;
                          return Text(
                            (item.price + tax).toStringAsFixed(2),
                            style: TextStyle(
                              color: colors.subtext,
                              fontWeight: FontWeight.w600,
                            ),
                          );
                        }),
                      ),
                      ExcludeSemantics(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: accent.withValues(alpha: .14),
                            borderRadius: BorderRadius.circular(9),
                          ),
                          child: SizedBox.square(
                            dimension: 36,
                            child: Icon(
                              Icons.add_rounded,
                              size: 22,
                              color: accent,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
