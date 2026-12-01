import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../../../theme/app_theme.dart';
import '../../../../../widgets/navigation_rail.dart';
import '../../../controller/dashboard_controller.dart';
import '../../../../cart/controller/cart_controller.dart';
import '../models/dashboard_models.dart';

class ProductDetailsDialog extends StatefulWidget {
  const ProductDetailsDialog({
    super.key,
    required this.product,
    this.existingItem,
  });

  final FoodItemModel product;
  final CartItem? existingItem;

  @override
  State<ProductDetailsDialog> createState() => _ProductDetailsDialogState();
}

class _ProductDetailsDialogState extends State<ProductDetailsDialog> {
  final _dashboard = Get.find<DashboardController>();
  late final _note = TextEditingController(
    text: widget.existingItem?.note.value ?? '',
  );
  bool _submitted = false;

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  void _submit(ProductUnit unit) {
    final cart = _dashboard.cartController;
    if (_submitted || cart.blockIfProcessing()) return;
    _submitted = true;
    try {
      final addons = [
        for (final addon in unit.existAddOns)
          if (addon.prdaddon_flags == 1)
            addon.copyWith(quantityValue: addon.quantity.value),
        for (final addon in _dashboard.commonAddons)
          if (addon.prdaddon_flags == 1 && addon.quantity.value > 0)
            addon.copyWith(quantityValue: addon.quantity.value),
      ];
      final note = _note.text.trim();
      final item = widget.existingItem;
      if (item == null) {
        cart.addItemWithDetails(widget.product, unit, addons, note: note);
      } else {
        cart.updateItemDetails(item, unit, addons, note: note);
      }
      if (mounted) Navigator.of(context).pop();
    } catch (error) {
      _submitted = false;
      debugPrint('Product options could not be saved: $error');
      Get.snackbar(
        'error'.tr,
        'unexpected_error'.tr,
        snackPosition: SnackPosition.BOTTOM,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final accent = posNavigationAccent(context);
    final compact = MediaQuery.sizeOf(context).width < 520;
    return Dialog(
      insetPadding: EdgeInsets.symmetric(
        horizontal: compact ? 12 : 24,
        vertical: compact ? 12 : 24,
      ),
      constraints: const BoxConstraints(maxWidth: 640),
      backgroundColor: colors.card,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: colors.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final padded = constraints.maxWidth >= 480 ? 22.0 : 14.0;
          final slim = constraints.maxHeight < 400;
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _Header(
                product: widget.product,
                showImage: !slim,
                editing: widget.existingItem != null,
                padding: padded,
              ),
              Divider(height: 1, color: colors.border),
              Flexible(
                child: SingleChildScrollView(
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  padding: EdgeInsets.all(padded),
                  child: Obx(() {
                    final unit = _dashboard.selectedUnit.value;
                    final applyTax = _dashboard.vatType.value == 0;
                    final unitAddons =
                        unit?.existAddOns
                            .where((addon) => addon.prdaddon_flags == 1)
                            .toList() ??
                        [];
                    final paidAddons = _dashboard.commonAddons
                        .where((addon) => addon.prdaddon_flags == 1)
                        .toList();

                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _Section('select_unit'.tr),
                        const SizedBox(height: 8),
                        if (_dashboard.productUnits.isEmpty)
                          Text(
                            'select_unit_msg'.tr,
                            style: TextStyle(color: colors.subtext),
                          ),
                        Wrap(
                          spacing: 8,
                          runSpacing: 6,
                          children: [
                            for (final option in _dashboard.productUnits)
                              ChoiceChip(
                                label: Text(
                                  '${option.unitName} · ${_price(option.rate, widget.product.prd_tax, applyTax)}',
                                ),
                                selected: unit?.unitId == option.unitId,
                                selectedColor: accent.withValues(alpha: .15),
                                backgroundColor: colors.textField,
                                labelStyle: TextStyle(
                                  color: unit?.unitId == option.unitId
                                      ? accent
                                      : colors.text,
                                ),
                                checkmarkColor: accent,
                                onSelected: (selected) {
                                  if (selected) {
                                    _dashboard.selectedUnit.value = option;
                                  }
                                },
                              ),
                          ],
                        ),
                        if (unitAddons.isNotEmpty) ...[
                          const SizedBox(height: 20),
                          _Section('add_ons'.tr),
                          const SizedBox(height: 8),
                          for (final addon in unitAddons)
                            _AddonRow(addon: addon, applyTax: applyTax),
                        ],
                        if (paidAddons.isNotEmpty) ...[
                          const SizedBox(height: 20),
                          _Section('paid_addons'.tr),
                          const SizedBox(height: 8),
                          for (final addon in paidAddons)
                            _AddonRow(addon: addon, applyTax: applyTax),
                        ],
                        const SizedBox(height: 20),
                        _Section('note'.tr),
                        const SizedBox(height: 8),
                        TextField(
                          controller: _note,
                          minLines: 2,
                          maxLines: 3,
                          maxLength: 100,
                          scrollPadding: const EdgeInsets.only(bottom: 20),
                          style: TextStyle(color: colors.text),
                          decoration: InputDecoration(
                            hintText: 'add_notes_hint'.tr,
                            hintStyle: TextStyle(color: colors.subtext),
                            fillColor: colors.textField,
                            filled: true,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(10),
                              borderSide: BorderSide(color: colors.border),
                            ),
                          ),
                        ),
                      ],
                    );
                  }),
                ),
              ),
              DecoratedBox(
                decoration: BoxDecoration(
                  color: colors.card,
                  border: Border(top: BorderSide(color: colors.border)),
                ),
                child: Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: padded,
                    vertical: slim ? 6 : 12,
                  ),
                  child: Obx(() {
                    final unit = _dashboard.selectedUnit.value;
                    final processing =
                        _dashboard.cartController.isProcessing.value;
                    return FilledButton.icon(
                      style: FilledButton.styleFrom(
                        minimumSize: const Size(0, 48),
                        backgroundColor: accent,
                        foregroundColor: colors.isDark
                            ? AppTheme.darkBg
                            : Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                      icon: Icon(
                        widget.existingItem != null
                            ? Icons.check
                            : Icons.add_shopping_cart,
                        size: 19,
                      ),
                      label: Text(
                        (widget.existingItem != null
                                ? 'update_cart'
                                : 'add_to_cart')
                            .tr,
                        textAlign: TextAlign.center,
                      ),
                      onPressed: unit == null || processing
                          ? null
                          : () => _submit(unit),
                    );
                  }),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({
    required this.product,
    required this.showImage,
    required this.editing,
    required this.padding,
  });

  final FoodItemModel product;
  final bool showImage;
  final bool editing;
  final double padding;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final accent = posNavigationAccent(context);
    final placeholder = ColoredBox(
      color: accent.withValues(alpha: .12),
      child: Icon(Icons.restaurant_menu, size: 23, color: accent),
    );
    return Padding(
      padding: EdgeInsetsDirectional.fromSTEB(
        padding,
        showImage ? 15 : 4,
        6,
        showImage ? 15 : 4,
      ),
      child: Row(
        children: [
          if (showImage) ...[
            ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: SizedBox.square(
                dimension: 52,
                child: product.image.isEmpty
                    ? placeholder
                    : CachedNetworkImage(
                        imageUrl: product.image,
                        fit: BoxFit.cover,
                        memCacheWidth: 160,
                        placeholder: (_, _) => placeholder,
                        errorWidget: (_, _, _) => placeholder,
                      ),
              ),
            ),
            const SizedBox(width: 12),
          ],
          Expanded(
            child: Semantics(
              header: true,
              child: Text(
                editing
                    ? 'edit_item'.trParams({'name': product.name})
                    : product.name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: colors.text,
                  fontWeight: FontWeight.w700,
                  fontSize: showImage ? 22 : 17,
                ),
              ),
            ),
          ),
          IconButton(
            tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
            color: colors.subtext,
            onPressed: () => Navigator.of(context).pop(),
            icon: const Icon(Icons.close_rounded),
          ),
        ],
      ),
    );
  }
}

class _Section extends StatelessWidget {
  const _Section(this.title);

  final String title;

  @override
  Widget build(BuildContext context) => Semantics(
    header: true,
    child: Text(
      title,
      style: TextStyle(
        color: AppColors.of(context).text,
        fontSize: 15,
        fontWeight: FontWeight.w700,
      ),
    ),
  );
}

class _AddonRow extends StatelessWidget {
  const _AddonRow({required this.addon, required this.applyTax});

  final AddonModel addon;
  final bool applyTax;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final accent = posNavigationAccent(context);
    final price = _price(addon.price, addon.taxPer, applyTax);
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: colors.bg,
          border: Border.all(color: colors.border),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(12, 8, 8, 8),
          child: LayoutBuilder(
            builder: (context, viewport) {
              final details = Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    addon.name,
                    style: TextStyle(
                      color: colors.text,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    [
                      if (addon.freeQty > 0) '${'free'.tr}: ${addon.freeQty}',
                      if (addon.price != 0)
                        addon.unitDisplay.trim().isEmpty
                            ? '+ $price'
                            : '+ $price / ${addon.unitDisplay}',
                    ].join(' · '),
                    style: TextStyle(color: colors.subtext, fontSize: 12),
                  ),
                ],
              );
              final stepper = Obx(() {
                final quantity = addon.quantity.value;
                return DecoratedBox(
                  decoration: BoxDecoration(
                    color: colors.textField,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        tooltip: '${'dashboard_decrease'.tr} · ${addon.name}',
                        color: colors.subtext,
                        onPressed: quantity > 0
                            ? () => addon.quantity.value--
                            : null,
                        icon: const Icon(Icons.remove, size: 19),
                      ),
                      ConstrainedBox(
                        constraints: const BoxConstraints(minWidth: 24),
                        child: Text(
                          '$quantity',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: colors.text,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: '${'dashboard_increase'.tr} · ${addon.name}',
                        color: accent,
                        onPressed: () => addon.quantity.value++,
                        icon: const Icon(Icons.add, size: 19),
                      ),
                    ],
                  ),
                );
              });
              if (viewport.maxWidth < 345 ||
                  MediaQuery.textScalerOf(context).scale(14) > 20) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    details,
                    const SizedBox(height: 6),
                    Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: stepper,
                    ),
                  ],
                );
              }
              return Row(
                children: [
                  Expanded(child: details),
                  const SizedBox(width: 12),
                  stepper,
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

String _price(double base, double tax, bool applyTax) =>
    (applyTax ? base + base * tax / 100 : base).toStringAsFixed(2);
