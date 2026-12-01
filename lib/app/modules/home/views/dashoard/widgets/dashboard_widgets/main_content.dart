import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../../../../theme/app_theme.dart';
import '../../../../../../widgets/navigation_rail.dart';
import '../../../../controller/dashboard_controller.dart';
import '../cart_panel.dart';
import 'food_items_grid.dart';

class MainContent extends GetView<DashboardController> {
  const MainContent({super.key, this.showOrderContext = true});

  final bool showOrderContext;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return LayoutBuilder(
      builder: (context, viewport) {
        final showRail = viewport.maxWidth >= 620 && viewport.maxHeight >= 340;
        final toolbar = _CatalogToolbar(
          controller: controller,
          showOrderContext: showOrderContext,
        );
        return Stack(
          fit: StackFit.expand,
          children: [
            if (showRail)
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  toolbar,
                  Expanded(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _Categories(controller: controller, vertical: true),
                        const Expanded(child: FoodItemsGrid()),
                      ],
                    ),
                  ),
                ],
              )
            else
              FoodItemsGrid(
                header: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    toolbar,
                    _Categories(controller: controller, vertical: false),
                  ],
                ),
              ),
            Obx(() {
              if (!controller.isLoadingDetails.value) {
                return const SizedBox.shrink();
              }
              return const Stack(
                alignment: Alignment.center,
                children: [
                  ModalBarrier(dismissible: false, color: Colors.black26),
                  Center(child: CircularProgressIndicator()),
                ],
              );
            }),
            Obx(() {
              if (!controller.showLocalError.value) {
                return const SizedBox.shrink();
              }
              final scheme = Theme.of(context).colorScheme;
              return PositionedDirectional(
                bottom: 12,
                start: 12,
                end: 12,
                child: Semantics(
                  liveRegion: true,
                  child: Material(
                    color: scheme.errorContainer,
                    borderRadius: BorderRadius.circular(12),
                    child: Padding(
                      padding: const EdgeInsetsDirectional.fromSTEB(
                        14,
                        6,
                        4,
                        6,
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.warning_amber_rounded,
                            color: scheme.onErrorContainer,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text.rich(
                              TextSpan(
                                style: TextStyle(
                                  color: scheme.onErrorContainer,
                                ),
                                children: [
                                  TextSpan(
                                    text: controller.localErrorTitle.value.tr,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  TextSpan(
                                    text:
                                        '\n${controller.localErrorMessage.value.tr}',
                                  ),
                                ],
                              ),
                            ),
                          ),
                          IconButton(
                            tooltip: MaterialLocalizations.of(
                              context,
                            ).closeButtonTooltip,
                            color: colors.text,
                            onPressed: () =>
                                controller.showLocalError.value = false,
                            icon: const Icon(Icons.close),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            }),
          ],
        );
      },
    );
  }
}

class _CatalogToolbar extends StatelessWidget {
  const _CatalogToolbar({
    required this.controller,
    required this.showOrderContext,
  });

  final DashboardController controller;
  final bool showOrderContext;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final accent = posNavigationAccent(context);
    final outline = OutlineInputBorder(
      borderRadius: BorderRadius.circular(10),
      borderSide: BorderSide(color: colors.border),
    );
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.card,
        border: Border(bottom: BorderSide(color: colors.border)),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (showOrderContext) const DashboardOrderContext(compact: true),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: controller.searchController,
                    focusNode: controller.searchFocusNode,
                    textInputAction: TextInputAction.search,
                    onChanged: controller.updateSearch,
                    style: TextStyle(color: colors.text),
                    decoration: InputDecoration(
                      hintText: 'search_products'.tr,
                      hintMaxLines: 1,
                      hintStyle: TextStyle(color: colors.subtext),
                      filled: true,
                      fillColor: colors.textField,
                      contentPadding: const EdgeInsets.symmetric(vertical: 12),
                      prefixIcon: Icon(Icons.search, color: accent, size: 20),
                      suffixIcon: Obx(() {
                        if (controller.searchKeyword.value.isEmpty) {
                          return const SizedBox.shrink();
                        }
                        return IconButton(
                          tooltip: 'checkout_clear'.tr,
                          color: colors.subtext,
                          icon: const Icon(Icons.close, size: 19),
                          onPressed: () {
                            controller.searchController.clear();
                            controller.updateSearch('');
                          },
                        );
                      }),
                      border: outline,
                      enabledBorder: outline,
                      focusedBorder: outline.copyWith(
                        borderSide: BorderSide(color: accent),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                _FavoritesFilter(controller),
                IconButton(
                  tooltip: 'dashboard_sync_catalog'.tr,
                  color: accent,
                  icon: const Icon(Icons.sync_rounded),
                  onPressed: controller.refreshDashboard,
                ),
              ],
            ),
            const SizedBox(height: 4),
            Obx(() {
              final active = controller.selectedDiet.value;
              return Wrap(
                spacing: 6,
                children: [
                  for (final (diet, label, icon) in [
                    (FoodDiet.veg, 'dashboard_veg', Icons.eco_outlined),
                    (
                      FoodDiet.nonVeg,
                      'dashboard_non_veg',
                      Icons.restaurant_outlined,
                    ),
                  ])
                    FilterChip(
                      avatar: Icon(
                        icon,
                        size: 16,
                        color: active == diet ? accent : colors.subtext,
                      ),
                      label: Text(label.tr),
                      selected: active == diet,
                      selectedColor: accent.withValues(alpha: .14),
                      labelStyle: TextStyle(
                        color: active == diet ? accent : colors.text,
                      ),
                      onSelected: (selected) => controller.selectedDiet.value =
                          selected ? diet : null,
                    ),
                ],
              );
            }),
          ],
        ),
      ),
    );
  }
}

class _FavoritesFilter extends StatelessWidget {
  const _FavoritesFilter(this.controller);

  final DashboardController controller;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final accent = posNavigationAccent(context);
    return Obx(() {
      final favorites = controller.favorites.toList();
      final selected = controller.selectedFavoriteId.value;
      if (controller.isLoadingFavorites.value && favorites.isEmpty) {
        return const Padding(
          padding: EdgeInsets.symmetric(horizontal: 12),
          child: SizedBox.square(
            dimension: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        );
      }
      if (favorites.isEmpty && selected == null) return const SizedBox.shrink();
      final activeName = favorites
          .firstWhereOrNull((favorite) => favorite.id == selected)
          ?.name;
      return PopupMenuButton<({int? id})>(
        tooltip: activeName == null
            ? 'dashboard_favorites'.tr
            : '${'dashboard_favorites'.tr} · $activeName',
        color: colors.card,
        initialValue: (id: selected),
        onSelected: (value) => controller.setFavorite(value.id),
        icon: Icon(
          selected == null ? Icons.favorite_border : Icons.favorite,
          color: selected == null ? colors.subtext : accent,
        ),
        itemBuilder: (context) => [
          CheckedPopupMenuItem(
            value: (id: null),
            checked: selected == null,
            child: Text('all'.tr),
          ),
          for (final favorite in favorites)
            CheckedPopupMenuItem(
              value: (id: favorite.id),
              checked: favorite.id == selected,
              child: Text(favorite.name),
            ),
        ],
      );
    });
  }
}

class _Categories extends StatelessWidget {
  const _Categories({required this.controller, required this.vertical});

  final DashboardController controller;
  final bool vertical;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final accent = posNavigationAccent(context);
    final height = MediaQuery.textScalerOf(context).scale(14) + 42;
    return Obx(() {
      if (controller.selectedFavoriteId.value != null) {
        return const SizedBox.shrink();
      }
      final categories = controller.categories.toList();
      final selected = controller.selectedCategoryId.value;
      final loadingMore = controller.isMoreLoadingCategories.value;
      final loading = controller.isLoadingCategories.value;

      if (categories.isEmpty) {
        return SizedBox(
          width: vertical ? 156 : double.infinity,
          height: vertical ? null : height,
          child: Center(
            child: loading
                ? const CircularProgressIndicator(strokeWidth: 2)
                : Text(
                    'no_categories'.tr,
                    textAlign: TextAlign.center,
                    style: TextStyle(color: colors.subtext),
                  ),
          ),
        );
      }

      return Container(
        width: vertical ? 156 : null,
        height: vertical ? null : height,
        decoration: BoxDecoration(
          border: vertical
              ? BorderDirectional(end: BorderSide(color: colors.border))
              : null,
        ),
        child: ListView.separated(
          key: ValueKey(vertical),
          controller: controller.categoryScrollController,
          padding: vertical
              ? const EdgeInsets.fromLTRB(10, 12, 10, 12)
              : const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
          scrollDirection: vertical ? Axis.vertical : Axis.horizontal,
          itemCount: categories.length + (loadingMore ? 1 : 0),
          separatorBuilder: (_, _) =>
              vertical ? const SizedBox(height: 6) : const SizedBox(width: 6),
          itemBuilder: (context, index) {
            if (index == categories.length) {
              return const Center(
                child: Padding(
                  padding: EdgeInsets.all(10),
                  child: SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
              );
            }
            final category = categories[index];
            final active = category.id == selected;
            return Semantics(
              selected: active,
              child: Material(
                color: active ? accent.withValues(alpha: .14) : colors.card,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(9),
                  side: BorderSide(
                    color: active
                        ? accent.withValues(alpha: .45)
                        : colors.border,
                  ),
                ),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: () => controller.selectCategory(category.id),
                  child: Container(
                    constraints: const BoxConstraints(
                      minHeight: 44,
                      maxWidth: 220,
                    ),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    alignment: vertical
                        ? AlignmentDirectional.centerStart
                        : Alignment.center,
                    child: Text(
                      category.name.tr,
                      maxLines: vertical ? null : 1,
                      overflow: vertical ? null : TextOverflow.ellipsis,
                      style: TextStyle(
                        color: active ? accent : colors.text,
                        fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      );
    });
  }
}
