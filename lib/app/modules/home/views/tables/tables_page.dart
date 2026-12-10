import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../../theme/app_theme.dart';
import '../../../../widgets/navigation_rail.dart';
import '../../controller/table_controller.dart';
import 'widgets/table_card.dart';
import 'widgets/table_shimmer.dart';

class TablesPage extends StatefulWidget {
  const TablesPage({super.key});

  @override
  State<TablesPage> createState() => _TablesPageState();
}

class _TablesPageState extends State<TablesPage> {
  TableStatus? _filter;
  final _selectedFloorKey = GlobalKey();
  (int, int)? _revealedFloor;

  void _revealSelectedFloor((int, int)? floor) {
    if (_revealedFloor == floor) return;
    _revealedFloor = floor;
    if (floor == null) return;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _revealedFloor != floor) return;
      final tabContext = _selectedFloorKey.currentContext;
      final tab = tabContext?.findRenderObject();
      if (tabContext == null || tab == null || !tab.attached) return;

      final scrollable = Scrollable.maybeOf(tabContext, axis: Axis.horizontal);
      scrollable?.position.ensureVisible(
        tab,
        alignment: 0.5,
        duration: MediaQuery.disableAnimationsOf(tabContext)
            ? Duration.zero
            : const Duration(milliseconds: 200),
        curve: Curves.easeOutCubic,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final controller = Get.find<TablesController>();
    final colors = AppColors.of(context);
    final accent = posNavigationAccent(context);
    return ColoredBox(
      color: colors.bg,
      child: Obx(() {
        final loading = controller.isLoading.value;
        final areas = controller.areas.toList();
        final selectedArea = controller.selectedArea.value;
        final selectedIndex = areas.indexWhere((area) => area.id == selectedArea?.id);
        _revealSelectedFloor(
          selectedIndex < 0 ? null : (areas[selectedIndex].id, selectedIndex),
        );
        final tables = controller.visibleTables;
        final counts = <TableStatus, int>{};
        final visible = [
          for (final table in tables)
            if (_filter == null || table.status == _filter) table,
        ];
        for (final table in tables) {
          final status = table.status;
          counts.update(status, (count) => count + 1, ifAbsent: () => 1);
        }
        return RefreshIndicator(
          onRefresh: loading ? () async {} : controller.refreshTables,
          child: LayoutBuilder(
            builder: (context, viewport) {
              final scaledText = MediaQuery.textScalerOf(context).scale(14);
              final largeText = scaledText > 19;
              final width = viewport.maxWidth;
              final columns = ((width - 16) / (width < 520 ? 150 : 218))
                  .floor()
                  .clamp(1, 6);
              final tableHeight = 172.0 + (scaledText - 14).clamp(0, 5) * 5;
              return CustomScrollView(
                physics: const AlwaysScrollableScrollPhysics(),
                slivers: [
                  if (areas.isNotEmpty)
                    SliverToBoxAdapter(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: colors.card,
                          border: Border(bottom: BorderSide(color: colors.border)),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Padding(
                              padding: const EdgeInsets.fromLTRB(14, 6, 8, 0),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: ScrollConfiguration(
                                      behavior: ScrollConfiguration.of(context).copyWith(
                                        dragDevices: {PointerDeviceKind.touch, PointerDeviceKind.mouse, PointerDeviceKind.trackpad},
                                      ),
                                      child: SingleChildScrollView(
                                        scrollDirection: Axis.horizontal,
                                        child: Row(
                                          children: [
                                            for (final area in areas)
                                              Padding(
                                                padding: const EdgeInsetsDirectional.only(end: 8),
                                                key: ValueKey(area.id),
                                                child: ChoiceChip(
                                                  key: selectedArea?.id == area.id
                                                      ? _selectedFloorKey
                                                      : null,
                                                  label: Text(area.name.tr),
                                                  selected: selectedArea?.id == area.id,
                                                  showCheckmark: false,
                                                  selectedColor: accent.withValues(alpha: .15),
                                                  labelStyle: TextStyle(
                                                    color: selectedArea?.id == area.id ? accent : colors.text,
                                                    fontWeight: FontWeight.w600,
                                                  ),
                                                  onSelected: (selected) {
                                                    if (selected) {
                                                      setState(() => _filter = null);
                                                      controller.selectArea(area);
                                                    }
                                                  },
                                                ),
                                              ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                  IconButton(
                                    tooltip: 'tables_refresh'.tr,
                                    onPressed: loading ? null : controller.refreshTables,
                                    icon: Icon(Icons.refresh, color: accent),
                                  ),
                                ],
                              ),
                            ),
                            Padding(
                              padding: const EdgeInsets.fromLTRB(14, 2, 14, 8),
                              child: Wrap(
                                spacing: 6,
                                runSpacing: 2,
                                children: [
                                  _statusFilter(context, null, tables.length, accent),
                                  for (final status in TableStatus.values)
                                    _statusFilter(context, status, counts[status] ?? 0, status.accent(context)),
                                ],
                              ),
                            ),
                            if (loading) const LinearProgressIndicator(minHeight: 2),
                          ],
                        ),
                      ),
                    ),
                  if (loading && tables.isEmpty)
                    SliverToBoxAdapter(
                      child: TableShimmer(
                        columns: largeText ? 1 : columns,
                        tileHeight: tableHeight,
                        showAreaPlaceholder: areas.isEmpty,
                      ),
                    )
                  else if (visible.isEmpty)
                    SliverFillRemaining(
                      hasScrollBody: false,
                      child: Center(
                        child: Padding(
                          padding: const EdgeInsets.all(20),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.table_restaurant_outlined, size: 38, color: colors.subtext),
                              const SizedBox(height: 12),
                              Text(
                                (_filter == null ? 'no_tables_found' : 'tables_no_status_matches').tr,
                                textAlign: TextAlign.center,
                                style: TextStyle(color: colors.text, fontSize: 17, fontWeight: FontWeight.w700),
                              ),
                              const SizedBox(height: 8),
                              TextButton(
                                onPressed: _filter == null
                                    ? controller.refreshTables
                                    : () => setState(() => _filter = null),
                                child: Text((_filter == null ? 'retry' : 'all').tr),
                              ),
                            ],
                          ),
                        ),
                      ),
                    )
                  else
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(14, 12, 14, 20),
                      sliver: largeText
                          ? SliverList.builder(
                              itemCount: visible.length,
                              itemBuilder: (context, index) => Padding(
                                padding: const EdgeInsets.only(bottom: 10),
                                child: _tableCard(controller, visible[index]),
                              ),
                            )
                          : SliverGrid.builder(
                              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                                crossAxisCount: columns,
                                mainAxisExtent: tableHeight,
                                mainAxisSpacing: 10,
                                crossAxisSpacing: 10,
                              ),
                              itemCount: visible.length,
                              itemBuilder: (context, index) => _tableCard(controller, visible[index]),
                            ),
                    ),
                ],
              );
            },
          ),
        );
      }),
    );
  }

  Widget _statusFilter(BuildContext context, TableStatus? status, int count, Color accent) {
    return FilterChip(
      label: Text('${(status?.labelKey ?? 'all').tr} · $count'),
      avatar: status == null ? null : Icon(Icons.circle, size: 8, color: accent),
      labelStyle: TextStyle(color: accent, fontWeight: FontWeight.w600),
      selected: _filter == status,
      selectedColor: accent.withValues(alpha: .14),
      checkmarkColor: accent,
      onSelected: (selected) => setState(() => _filter = selected ? status : null),
    );
  }

  Widget _tableCard(TablesController controller, TableModel table) {
    return TableCard(
      key: ValueKey(table.id),
      table: table,
      onTap: () => controller.selectTable(table),
    );
  }
}
