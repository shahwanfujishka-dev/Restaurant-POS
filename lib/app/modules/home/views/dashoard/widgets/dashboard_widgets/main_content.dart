import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../../../../theme/app_theme.dart';
import '../../../../../../widgets/navigation_rail.dart';
import '../../../../controller/dashboard_controller.dart';
import '../cart_panel.dart';
import 'category_shimmer.dart';
import 'food_items_grid.dart';

class MainContent extends GetView<DashboardController> {
  const MainContent({
    super.key,
    this.hideOrderContextWhenCartHasItems = false,
    this.toolbarLayoutWidth,
  });

  final bool hideOrderContextWhenCartHasItems;
  final double? toolbarLayoutWidth;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return LayoutBuilder(
      builder: (context, viewport) {
        // Keep the same scroll view and search field while the cart resizes.
        final layoutWidth = toolbarLayoutWidth ?? viewport.maxWidth;
        final showRail = layoutWidth >= 812 && viewport.maxHeight >= 340;
        final orderContext = DashboardOrderContext(
          compact: true,
          hideWhenCartHasItems: hideOrderContextWhenCartHasItems,
        );
        return Stack(
          fit: StackFit.expand,
          children: [
            if (showRail)
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  orderContext,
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
                    orderContext,
                    _Categories(controller: controller, vertical: false),
                  ],
                ),
              ),
            Obx(() {
              if (!controller.isLoadingDetails.value) {
                return const SizedBox.shrink();
              }
              return const Stack(
                fit: StackFit.expand,
                children: [
                  ModalBarrier(dismissible: false),
                  Align(
                    alignment: Alignment.topCenter,
                    child: LinearProgressIndicator(
                      minHeight: 2,
                      backgroundColor: Colors.transparent,
                    ),
                  ),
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

class CatalogAppBar extends GetView<DashboardController> {
  const CatalogAppBar({super.key});

  static const double height = 64;

  static const _diets = [
    (FoodDiet.veg, 'dashboard_veg'),
    (FoodDiet.nonVeg, 'dashboard_non_veg'),
  ];

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final accent = posNavigationAccent(context);
    final outline = OutlineInputBorder(
      borderRadius: BorderRadius.circular(10),
      borderSide: BorderSide(color: colors.border),
    );
    return SizedBox(
      height: height,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: LayoutBuilder(
          builder: (context, viewport) => Row(
            children: [
              Expanded(
                child: ValueListenableBuilder<TextEditingValue>(
                  valueListenable: controller.searchController,
                  builder: (context, value, _) => TextField(
                    controller: controller.searchController,
                    focusNode: controller.searchFocusNode,
                    textInputAction: TextInputAction.search,
                    onChanged: controller.updateSearch,
                    style: TextStyle(color: colors.text, fontSize: 14),
                    decoration: InputDecoration(
                      hintText: 'search_products'.tr,
                      hintMaxLines: 1,
                      hintStyle: TextStyle(color: colors.subtext),
                      filled: true,
                      fillColor: colors.textField,
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(vertical: 10),
                      prefixIcon: Icon(Icons.search, color: accent, size: 20),
                      prefixIconConstraints: const BoxConstraints(minWidth: 40),
                      suffixIcon: value.text.isEmpty
                          ? null
                          : IconButton(
                              tooltip: 'checkout_clear'.tr,
                              icon: const Icon(Icons.close, size: 19),
                              onPressed: () {
                                controller.searchController.clear();
                                controller.updateSearch('');
                              },
                            ),
                      border: outline,
                      enabledBorder: outline,
                      focusedBorder: outline.copyWith(
                        borderSide: BorderSide(color: accent),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Obx(() {
                final active = controller.selectedDiet.value;
                if (viewport.maxWidth >= 600 &&
                    MediaQuery.textScalerOf(context).scale(14) <= 18) {
                  return Wrap(
                    spacing: 6,
                    children: [
                      for (final (diet, label) in _diets)
                        FilterChip(
                          // avatar: Icon(icon, size: 16),
                          label: Text(label.tr),
                          selected: active == diet,
                          selectedColor: accent.withValues(alpha: .14),
                          checkmarkColor: accent,
                          onSelected: (selected) => controller.selectedDiet
                              .value = selected ? diet : null,
                        ),
                    ],
                  );
                }

                return PopupMenuButton<({FoodDiet? diet})>(
                  tooltip: _diets.map((option) => option.$2.tr).join(' / '),
                  position: PopupMenuPosition.under,
                  color: colors.card,
                  // icon: Icon(
                  //   _diets.firstWhereOrNull((option) => option.$1 == active)
                  //           ?.$3 ??
                  //       Icons.tune_rounded,
                  //   color: active == null ? colors.subtext : accent,
                  // ),
                  onSelected: (value) =>
                      controller.selectedDiet.value = value.diet,
                  itemBuilder: (context) => [
                    CheckedPopupMenuItem(
                      value: (diet: null),
                      checked: active == null,
                      child: Text('all'.tr),
                    ),
                    for (final (diet, label) in _diets)
                      CheckedPopupMenuItem(
                        value: (diet: diet),
                        checked: active == diet,
                        child: Text(label.tr),
                      ),
                  ],
                );
              }),
              _FavoritesFilter(controller),
              Obx(() {
                final fromHost = controller.refreshesCatalogFromHost;
                final refreshing = controller.isRefreshingHostCatalog.value;
                return IconButton(
                  tooltip: (fromHost
                      ? 'dashboard_refresh_from_host'
                      : 'dashboard_sync_catalog').tr,
                  color: accent,
                  icon: refreshing
                      ? const SizedBox.square(
                          dimension: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : Icon(fromHost ? Icons.refresh_rounded : Icons.sync_rounded),
                  onPressed: refreshing ? null : controller.refreshDashboard,
                );
              }),
            ],
          ),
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
      if (favorites.isEmpty && selected == null) {
        return IconButton(
          tooltip: 'dashboard_favorites'.tr,
          onPressed: null,
          icon: const Icon(Icons.favorite_border),
        );
      }
      final activeName = favorites
          .firstWhereOrNull((favorite) => favorite.id == selected)
          ?.name;
      return PopupMenuButton<({int? id})>(
        tooltip: activeName == null
            ? 'dashboard_favorites'.tr
            : '${'dashboard_favorites'.tr} · $activeName',
        color: colors.card,
        position: PopupMenuPosition.under,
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

      if (categories.isEmpty && loading) {
        return SizedBox(
          width: vertical ? 156 : double.infinity,
          height: vertical ? null : height,
          child: CategoryShimmer(
            direction: vertical ? Axis.vertical : Axis.horizontal,
          ),
        );
      }
      if (categories.isEmpty) {
        return SizedBox(
          width: vertical ? 156 : double.infinity,
          height: vertical ? null : height,
          child: Center(
            child: Text(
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
            return Builder(
              builder: (chipContext) => Semantics(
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
                    onTap: () {
                      if (!vertical) {
                        final strip = Scrollable.of(chipContext).position;
                        final chip = chipContext.findRenderObject()!;
                        strip.ensureVisible(
                          chip,
                          alignment: .5,
                          duration: MediaQuery.disableAnimationsOf(chipContext)
                              ? Duration.zero
                              : const Duration(milliseconds: 200),
                          curve: Curves.easeOutCubic,
                        );
                      }
                      controller.selectCategory(category.id);
                    },
                    child: Container(
                      constraints: const BoxConstraints(
                        minHeight: 44,
                        maxWidth: 220,
                      ),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      child: Align(
                        widthFactor: vertical ? null : 1,
                        alignment: vertical
                            ? AlignmentDirectional.centerStart
                            : Alignment.center,
                        child: Text(
                          category.name.tr,
                          maxLines: vertical ? null : 1,
                          overflow: vertical ? null : TextOverflow.ellipsis,
                          style: TextStyle(
                            color: active ? accent : colors.text,
                            fontSize: vertical ? null : 13,
                            fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                          ),
                        ),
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
