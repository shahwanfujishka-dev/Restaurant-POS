import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../../../theme/app_theme.dart';
import '../../../../../widgets/navigation_rail.dart';
import '../../../controller/table_controller.dart';

extension TableStatusStyle on TableStatus {
  String get labelKey => switch (this) {
    TableStatus.vacant => 'vacant',
    TableStatus.partiallyOccupied => 'partial',
    TableStatus.fullyOccupied => 'occupied',
  };

  Color accent(BuildContext context) {
    final colors = AppColors.of(context);
    return switch (this) {
      TableStatus.vacant => colors.isDark ? const Color(0xFF9CCBFF) : const Color(0xFF225D9C),
      TableStatus.partiallyOccupied => posNavigationAccent(context),
      TableStatus.fullyOccupied => Theme.of(context).colorScheme.error,
    };
  }
}

class TableCard extends StatelessWidget {
  const TableCard({super.key, required this.table, required this.occupied, required this.onTap});

  final TableModel table;
  final int occupied;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final status = table.getStatus(occupied);
    final accent = status.accent(context);
    final total = table.chairCount < 0 ? 0 : table.chairCount;
    final occupiedSeats = table.availableSeatCount <= 0 ? total : occupied.clamp(0, total);
    final available = total - occupiedSeats;
    final fill = total == 0 ? 0.0 : occupiedSeats / total;
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 220);
    final radius = BorderRadius.circular(13);
    final seatLabel = 'tables_seats_free'.trParams({
      'available': '$available',
      'total': '$total',
    });

    return AnimatedContainer(
      duration: duration,
      decoration: BoxDecoration(
        color: Color.alphaBlend(accent.withValues(alpha: .05), colors.card),
        border: Border.all(color: accent.withValues(alpha: .33)),
        borderRadius: radius,
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: radius,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.table_restaurant_outlined, color: accent, size: 23),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        table.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: colors.text, fontSize: 16, fontWeight: FontWeight.w700),
                      ),
                    ),
                    Icon(
                      Directionality.of(context) == TextDirection.ltr
                          ? Icons.chevron_right
                          : Icons.chevron_left,
                      size: 17,
                      color: colors.subtext,
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: AnimatedContainer(
                    duration: duration,
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: accent.withValues(alpha: .12),
                      borderRadius: BorderRadius.circular(7),
                    ),
                    child: Text(
                      status.labelKey.tr,
                      style: TextStyle(color: accent, fontSize: 12, fontWeight: FontWeight.w700),
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                Text(seatLabel, style: TextStyle(color: colors.subtext, fontSize: 12)),
                const SizedBox(height: 7),
                ExcludeSemantics(
                  child: TweenAnimationBuilder<double>(
                    tween: Tween(end: fill),
                    duration: duration,
                    curve: Curves.easeOutCubic,
                    builder: (context, value, _) => LinearProgressIndicator(
                      value: value,
                      minHeight: 4,
                      color: accent,
                      backgroundColor: colors.border,
                      borderRadius: BorderRadius.circular(5),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
