import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:get/get.dart';
import '../../../../../data/utils/AppState.dart';
import '../../../../../theme/app_theme.dart';
import '../../../../../theme/app_typography.dart';

class CashierWidgets {
  CashierWidgets._();

  static Color accent(AppColors colors) =>
      colors.isDark ? const Color(0xFF82D99C) : const Color(0xFF176C4D);

  static Color tint(AppColors colors) => colors.isDark
      ? Color.alphaBlend(accent(colors).withValues(alpha: 0.12), colors.card)
      : const Color(0xFFE8F3EC);

  static Color warning(AppColors colors) =>
      colors.isDark ? AppTheme.accentAmber : const Color(0xFF875600);

  static Duration motion(BuildContext context) =>
      MediaQuery.disableAnimationsOf(context)
      ? Duration.zero
      : const Duration(milliseconds: 180);

  static Widget panel({
    required String title,
    required AppColors colors,
    required List<Widget> children,
    Widget? trailing,
    IconData? icon,
    String? description,
    bool bare = false,
  }) {
    final content = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            if (icon != null) ...[
              Icon(icon, color: accent(colors), size: 15),
              const SizedBox(width: 12),
            ],
            Expanded(
              child: Text(
                title,
                style: TextStyle(
                  color: colors.text,
                  fontWeight: FontWeight.w700,
                  fontSize: AppTypography.sizeText,
                ),
              ),
            ),
            if (trailing != null) ...[const SizedBox(width: 8), trailing],
          ],
        ),
        if (description != null) ...[
          const SizedBox(height: 6),
          Text(description, style: TextStyle(color: colors.subtext, fontSize: 13)),
        ],
        const SizedBox(height: 10),
        ...children,
      ],
    );
    if (bare) return content;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: colors.card,
        border: Border.all(color: colors.border),
        borderRadius: BorderRadius.circular(12),
      ),
      child: content,
    );
  }

  static Widget badge(String label, AppColors colors, {bool warning = false}) {
    final foreground = warning ? CashierWidgets.warning(colors) : colors.subtext;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: warning && !colors.isDark
            ? const Color(0xFFFFF2D8)
            : Color.alphaBlend(foreground.withValues(alpha: .10), colors.card),
        borderRadius: BorderRadius.circular(30),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Text(label, style: TextStyle(color: foreground, fontSize: 11)),
      ),
    );
  }

  static Widget checkoutProgress(Color foreground) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Text('checkout_step_review'.tr, style: TextStyle(color: foreground.withValues(alpha: .72), fontSize: 13)),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Icon(Icons.arrow_forward, size: 15, color: foreground.withValues(alpha: .55)),
      ),
      Text('checkout_step_payment'.tr, style: TextStyle(color: foreground, fontSize: 13, fontWeight: FontWeight.w700)),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Icon(Icons.arrow_forward, size: 15, color: foreground.withValues(alpha: .55)),
      ),
      Text('checkout_step_complete'.tr, style: TextStyle(color: foreground.withValues(alpha: .72), fontSize: 13)),
    ],
  );

  static IconData _paymentIcon(String method) => switch (method) {
    'Cash' => Icons.payments_outlined,
    'Card' => Icons.credit_card_outlined,
    'Bank' => Icons.account_balance_outlined,
    'Credit' => Icons.badge_outlined,
    _ => Icons.call_split,
  };

  static Widget paymentSummary(
    String method,
    double total, {
    required double cash,
    required double bank,
    required AppColors colors,
  }) => Builder(
    builder: (context) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('checkout_payment_summary'.tr.toUpperCase(), style: TextStyle(
          color: colors.subtext, fontSize: 11, fontWeight: FontWeight.w700,
        )),
        const SizedBox(height: 12),
        for (final (label, value) in method == 'Multiple'
            ? [('Cash', cash), ('Bank', bank)]
            : [(method, total)])
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Row(
              children: [
                Icon(_paymentIcon(label), color: accent(colors), size: 18),
                const SizedBox(width: 10),
                Expanded(child: Text(label.tr)),
                Flexible(child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: AlignmentDirectional.centerEnd,
                  child: amount(context, value, colors.text, 16),
                )),
              ],
            ),
          ),
      ],
    ),
  );

  static Widget amount(
    BuildContext context,
    double value,
    Color color,
    double size,
  ) => AnimatedSwitcher(
    duration: motion(context),
    switchInCurve: Curves.easeOut,
    layoutBuilder: (current, previous) => Stack(
      alignment: AlignmentDirectional.centerEnd,
      children: [...previous, ?current],
    ),
    child: Text(
      value.toStringAsFixed(2),
      key: ValueKey(value.toStringAsFixed(2)),
      maxLines: 1,
      style: TextStyle(
        color: color,
        fontSize: size,
        fontWeight: FontWeight.w700,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    ),
  );

  static Widget paymentMethods(
    List<String> methods,
    RxString current,
    AppColors colors,
    ValueChanged<String> onSelect, {
    bool compact = false,
  }) => LayoutBuilder(
    builder: (context, constraints) {
      if (methods.isEmpty) return const SizedBox.shrink();
      final count = !compact && constraints.maxWidth >= 560
          ? methods.length
          : constraints.maxWidth < 240 ? 2 : 3;
      final gap = compact ? 8.0 : 12.0;
      double widthFor(int index) {
        final remainder = methods.length % count;
        final lastRow = remainder > 0 && index >= methods.length - remainder;
        final columns = compact && lastRow ? remainder : count;
        return (constraints.maxWidth - gap * (columns - 1)) / columns;
      }
      return Obx(() {
        final selected = current.value;
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: [
            for (final (index, method) in methods.indexed)
              SizedBox(
                width: widthFor(index),
                child: Semantics(
                  selected: method == selected,
                  child: AnimatedContainer(
                    duration: motion(context),
                    curve: Curves.easeOutCubic,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(10),
                      color: method == selected ? tint(colors) : colors.card,
                      border: Border.all(
                        color: method == selected ? accent(colors) : colors.border,
                        width: method == selected ? 2 : 1,
                        strokeAlign: BorderSide.strokeAlignInside,
                      ),
                    ),
                    child: Material(
                      color: Colors.transparent,
                      child: InkWell(
                        onTap: () => onSelect(method),
                        borderRadius: BorderRadius.circular(10),
                        child: Padding(
                          padding: EdgeInsets.symmetric(
                            vertical: compact ? 11 : 14,
                            horizontal: compact ? 4 : 12,
                          ),
                          child: Column(
                            crossAxisAlignment: compact
                                ? CrossAxisAlignment.center
                                : CrossAxisAlignment.start,
                            children: [
                              if (!compact) ...[
                                Row(
                                  children: [
                                    Icon(
                                      _paymentIcon(method),
                                      size: 21,
                                      color: method == selected ? accent(colors) : colors.subtext,
                                    ),
                                    const Spacer(),
                                    AnimatedOpacity(
                                      opacity: method == selected ? 1 : 0,
                                      duration: motion(context),
                                      child: Icon(Icons.check_circle, color: accent(colors), size: 18),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 12),
                              ],
                              Text(
                                compact && method == selected
                                    ? '✓ ${method.tr}'
                                    : method.tr,
                                textAlign: compact ? TextAlign.center : TextAlign.start,
                                style: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  color: method == selected
                                      ? accent(colors)
                                      : colors.text,
                                  fontSize: compact ? 14 : null,
                                ),
                              ),
                              if (!compact) const SizedBox(height: 6),
                              if (!compact) Text(
                                (method == selected
                                        ? 'checkout_method_selected'
                                        : 'checkout_method_${method.toLowerCase()}')
                                    .tr,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11,
                                  color: method == selected
                                      ? accent(colors)
                                      : colors.subtext,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      });
    },
  );

  static Widget customerSection(
    RxString paymentMethod,
    RxBool isCustomerSelectEnabled,
    Rx<Map<String, dynamic>?> selectedCustomer,
    TextEditingController customerNameController,
    TextEditingController customerMobileController,
    TextEditingController customerAddressController,
    TextEditingController customerVatController,
    List<Map<String, dynamic>> customers,
    Function(Map<String, dynamic>?) onCustomerSelected,
    AppColors colors, {
    bool bare = false,
  }) => Obx(() {
    final method = paymentMethod.value;
    final useAccount = isCustomerSelectEnabled.value;
    final customerField = method == 'Credit'
        ? minimalCustomerField(
            'customer'.tr,
            customerNameController,
            colors,
            isReadOnly: true,
            keyboardType: TextInputType.name,
          )
        : useAccount
            ? minimalCustomerSelector(
                selectedCustomer, customers, onCustomerSelected, colors,
              )
            : minimalCustomerField(
                'customer'.tr,
                customerNameController,
                colors,
                keyboardType: TextInputType.name,
              );
    final mobileField = minimalCustomerField(
      'mobile'.tr, customerMobileController, colors, keyboardType: TextInputType.phone,
    );
    return panel(
      title: 'customer_info'.tr,
      bare: bare,
      icon: Icons.person_outline,
      description: 'checkout_customer_hint'.tr,
      trailing: method == 'Credit'
          ? null
          : method == 'Card'
          ? Tooltip(
              message: 'select_customer'.tr,
              child: Switch(
                value: useAccount,
                onChanged: (value) => isCustomerSelectEnabled.value = value,
              ),
            )
          : badge('checkout_optional'.tr, colors),
      colors: colors,
      children: [
        LayoutBuilder(
          builder: (context, constraints) => constraints.maxWidth >= 420
              ? Row(
                  children: [
                    Expanded(child: customerField),
                    const SizedBox(width: 16),
                    Expanded(child: mobileField),
                  ],
                )
              : Column(
                  children: [customerField, const SizedBox(height: 12), mobileField],
                ),
        ),
        const SizedBox(height: 16),
        if (useAccount) ...[
          minimalCustomerField(
            (AppState.cmpTaxType == 1 ? 'vat' : 'gstin').tr,
            customerVatController,
            colors,
            keyboardType: AppState.cmpTaxType == 1
                ? TextInputType.number
                : TextInputType.text,
          ),
          const SizedBox(height: 10),
        ],
        minimalCustomerField(
          'address'.tr,
          customerAddressController,
          colors,
          keyboardType: TextInputType.streetAddress,
        ),
      ],
    );
  });

  static Widget minimalCustomerSelector(
    Rx<Map<String, dynamic>?> selectedCustomer,
    Iterable<Map<String, dynamic>> customers,
    Function(Map<String, dynamic>?) onCustomerSelected,
    AppColors colors, {
    String emptyMessage = 'checkout_no_matching_customers',
  }) {
    return GestureDetector(
      onTap: () => showCustomerSearch(
        selectedCustomer,
        customers,
        onCustomerSelected,
        colors,
        emptyMessage: emptyMessage,
      ),
      child: Container(
        padding: EdgeInsets.symmetric(horizontal: AppTypography.smallText, vertical: AppTypography.smallText),
        decoration: BoxDecoration(
          color: colors.bg,
          borderRadius: BorderRadius.circular(8.r),
          border: Border.all(color: colors.border.withValues(alpha: 0.5)),
        ),
        child: Row(
          children: [
            Icon(
              Icons.search,
              size: AppTypography.smallText,
              color: colors.subtext,
            ),
            SizedBox(width: AppTypography.smallText),
            Expanded(
              child: Obx(
                () => Text(
                  selectedCustomer.value?['name'] ?? "select_customer".tr,
                  style: AppTypography.cardSubtitle.copyWith(
                    color: selectedCustomer.value != null
                        ? colors.text
                        : colors.subtext,
                    fontWeight: FontWeight.w500,
                    // fontSize: AppTypography.sizeText,
                  ),
                ),
              ),
            ),
            Icon(
              Icons.arrow_drop_down,
              size: AppTypography.sizeCategory,
              color: colors.subtext,
            ),
          ],
        ),
      ),
    );
  }

  // ─────────────────────────────────────────────
  // MINIMAL CUSTOMER FIELD
  // ─────────────────────────────────────────────
  static Widget minimalCustomerField(
    String label,
    TextEditingController ctrl,
    dynamic colors, {
    int maxLines = 1,
    bool isReadOnly = false,
    required TextInputType keyboardType,
  }) {
    return TextField(
      controller: ctrl,
      readOnly: isReadOnly,
      maxLines: maxLines,
      keyboardType: keyboardType,
      style: TextStyle(color: colors.text, fontSize: 14),
      decoration: _fieldDecoration(
        colors,
        label: label,
        hint: 'enter_label'.trParams({'label': label}),
      ),
    );
  }

  static InputDecoration _fieldDecoration(
    AppColors colors, {
    String? label,
    String? hint,
    String? prefix,
    bool emphasized = false,
  }) {
    final shape = OutlineInputBorder(
      borderRadius: BorderRadius.circular(10),
      borderSide: BorderSide(color: emphasized ? accent(colors) : colors.border),
    );
    return InputDecoration(
      labelText: label,
      floatingLabelBehavior: FloatingLabelBehavior.always,
      hintText: hint,
      prefixText: prefix,
      filled: true,
      fillColor: emphasized ? colors.card : colors.textField,
      contentPadding: EdgeInsets.symmetric(
        horizontal: 14,
        vertical: emphasized ? 15 : 11,
      ),
      enabledBorder: shape,
      border: shape,
      focusedBorder: shape.copyWith(
        borderSide: BorderSide(color: accent(colors), width: 2),
      ),
      labelStyle: TextStyle(color: colors.subtext),
      hintStyle: TextStyle(color: colors.subtext),
    );
  }

  static Widget summaryRow(String label, String value, AppColors colors) => Row(
    children: [
      Expanded(
        child: Text(
          label.tr,
          style: AppTypography.cardSubtitle.copyWith(color: colors.subtext),
        ),
      ),
      Text(
        value,
        style: AppTypography.cardSubtitle.copyWith(
          color: colors.text,
          fontWeight: FontWeight.w600,
        ),
      ),
    ],
  );

  static Widget grandTotalCard(double total, AppColors colors) => Builder(
    builder: (context) => Container(
      width: double.infinity,
      padding: EdgeInsets.symmetric(
        horizontal: AppTypography.foodIcon,
        vertical: AppTypography.sizeText,
      ),
      decoration: BoxDecoration(
        color: tint(colors),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Flexible(
            child: Text(
              'checkout_total_due'.tr,
              style: TextStyle(
                color: accent(colors),
                fontSize: 14,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Flexible(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: AlignmentDirectional.centerEnd,
              child: amount(
                context,
                total,
                accent(colors),
                AppTypography.iconLarge,
              ),
            ),
          ),
        ],
      ),
    ),
  );

  static Widget minimalDiscountInput(
    TextEditingController controller,
    ValueChanged<String> onChanged,
    AppColors colors,
  ) => _adjustment(
    'discount',
    controller,
    onChanged,
    colors,
    sign: Icon(Icons.remove, size: AppTypography.smallText),
  );

  static final _roundOffPattern = RegExp(r'^0?(?:\.[0-9]{0,2})?$');

  static final _roundOffDigits = RegExp(r'^[0-9]{1,2}$');

  static final roundOffFormatter = TextInputFormatter.withFunction(
    (oldValue, newValue) {
      final replacingAll = oldValue.selection.start == 0 &&
          oldValue.selection.end == oldValue.text.length;
      if ((oldValue.text.isEmpty || replacingAll) &&
          _roundOffDigits.hasMatch(newValue.text)) {
        final text = '.${newValue.text}';
        return TextEditingValue(
          text: text,
          selection: TextSelection.collapsed(offset: text.length),
        );
      }
      return _roundOffPattern.hasMatch(newValue.text) ? newValue : oldValue;
    },
  );

  static Widget minimalRoundOffInput(
    TextEditingController controller,
    ValueChanged<String> onChanged,
    RxBool isNegative,
    ValueChanged<bool> onSignChanged,
    AppColors colors,
  ) => Obx(() {
    final negative = isNegative.value;
    return _adjustment(
      'round_off',
      controller,
      onChanged,
      colors,
      inputFormatter: roundOffFormatter,
      sign: IconButton.filledTonal(
        tooltip:
            (negative ? 'checkout_make_positive' : 'checkout_make_negative').tr,
        onPressed: () => onSignChanged(!negative),
        style: IconButton.styleFrom(
          backgroundColor: tint(colors),
          foregroundColor: accent(colors),
        ),
        icon: Icon(
          negative ? Icons.remove : Icons.add,
          size: AppTypography.smallText,
        ),
      ),
    );
  });

  static Widget _adjustment(
    String label,
    TextEditingController controller,
    ValueChanged<String> onChanged,
    AppColors colors, {
    required Widget sign,
    TextInputFormatter? inputFormatter,
  }) => Row(
    children: [
      Expanded(
        child: Text(
          label.tr,
          style: AppTypography.cardSubtitle.copyWith(color: colors.subtext),
        ),
      ),
      Expanded(
        child: Align(
          alignment: AlignmentDirectional.centerEnd,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: (AppTypography.sizeText * 10)
                  .clamp(120.0, 180.0)
                  .toDouble() +
                  kMinInteractiveDimension,
            ),
            child: TextField(
              controller: controller,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              inputFormatters: [
                inputFormatter ??
                    FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
              ],
              textAlign: TextAlign.end,
              selectAllOnFocus: true,
              onTapAlwaysCalled: true,
              onTap: () {
                controller.selection = TextSelection(
                  baseOffset: 0,
                  extentOffset: controller.text.length,
                );
              },
              onChanged: onChanged,
              style: AppTypography.cardSubtitle.copyWith(color: colors.text),
              decoration: _fieldDecoration(colors, hint: '0.00').copyWith(
                prefixIcon: Center(widthFactor: 1, heightFactor: 1, child: sign),
              ),
            ),
          ),
        ),
      ),
    ],
  );

  static Widget cashEntry(
    TextEditingController controller,
    ValueChanged<String> onChanged,
    RxDouble received,
    double total,
    AppColors colors, {
    bool compact = false,
  }) => _CashEntry(
    controller: controller,
    onChanged: onChanged,
    received: received,
    total: total,
    colors: colors,
    compact: compact,
  );

  static Widget inputFieldRow(
    String label,
    TextEditingController ctrl,
    Function(String) onChg,
    dynamic colors, {
    bool isNumber = false,
    bool readOnly = false,
    List<TextInputFormatter>? inputFormatters,
  }) {
    return SizedBox(
      height: 40.h,
      child: TextField(
        controller: ctrl,
        readOnly: readOnly,
        keyboardType: TextInputType.numberWithOptions(decimal: !isNumber),
        inputFormatters: inputFormatters,
        onChanged: readOnly ? null : onChg,
        textAlign: TextAlign.right,
        style: AppTypography.cardTitle.copyWith(
          color: readOnly ? colors.subtext : colors.text,
        ),
        decoration: InputDecoration(
          labelText: label.tr,
          labelStyle: AppTypography.cardSubtitle.copyWith(
            color: readOnly ? colors.subtext : colors.text,
          ),
          floatingLabelStyle: TextStyle(
            color: readOnly ? colors.subtext : AppTheme.primaryGreen,
          ),
          contentPadding: EdgeInsets.symmetric(horizontal: 12.w),
          filled: true,
          fillColor: colors.card,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(8.r),
            borderSide: BorderSide(color: colors.border),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(8.r),
            borderSide: BorderSide(color: colors.border),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(8.r),
            borderSide: const BorderSide(color: AppTheme.primaryGreen),
          ),
        ),
      ),
    );
  }

  // ─────────────────────────────────────────────
  // DROPDOWN
  // ─────────────────────────────────────────────
  static Widget minimalDropdown(
    String label,
    List<Map<String, dynamic>> items,
    int selected,
    ValueChanged<int?> onChanged,
    AppColors colors,
  ) {
    final ledgers = {
      for (final item in items) (item['ledger_id'] as num).toInt(): item,
    };
    return InputDecorator(
      decoration: _fieldDecoration(colors, label: label.tr).copyWith(
        prefixIcon: Icon(
          _paymentIcon(label == 'cash_account' ? 'Cash' : 'Bank'),
          color: accent(colors),
          size: 18,
        ),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<int>(
          isDense: true,
          isExpanded: true,
          value: ledgers.containsKey(selected) ? selected : null,
          hint: Text('select_acc'.tr, overflow: TextOverflow.ellipsis),
          dropdownColor: colors.card,
          items: [
            for (final entry in ledgers.entries)
              DropdownMenuItem(
                value: entry.key,
                child: Text(
                  entry.value['ledger_name']?.toString() ?? '',
                  overflow: TextOverflow.ellipsis,
                ),
              ),
          ],
          onChanged: ledgers.isEmpty ? null : onChanged,
        ),
      ),
    );
  }

  static Widget inlineAmountField(
    String label,
    TextEditingController ctrl,
    Function(String) onChg,
    dynamic colors, {
    required Color highlightColor,
    required bool readOnly,
  }) {
    return Row(
      children: [
        Expanded(
          flex: 4,
          child: Text(
            label.tr,
            style: AppTypography.cardSubtitle.copyWith(
              color: readOnly ? colors.subtext : colors.text,
              fontWeight: FontWeight.w600,
              // fontSize: AppTypography.sizeCategory,
            ),
          ),
        ),
        Expanded(
          flex: 6,
          child: SizedBox(
            height: 34.h,
            child: TextField(
              controller: ctrl,
              readOnly: readOnly,
              selectAllOnFocus: !readOnly,
              onTapAlwaysCalled: true,
              onTap: readOnly
                  ? null
                  : () {
                      ctrl.selection = TextSelection(
                        baseOffset: 0,
                        extentOffset: ctrl.text.length,
                      );
                    },
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              onChanged: readOnly ? null : onChg,
              textAlign: TextAlign.right,
              style: AppTypography.cardSubtitle.copyWith(
                color: readOnly ? colors.subtext : highlightColor,
                fontWeight: FontWeight.bold,
                // fontSize: AppTypography.sizeCategory,
              ),
              decoration: InputDecoration(
                hintText: "0.00",
                contentPadding: EdgeInsets.symmetric(horizontal: 8.w),
                filled: true,
                fillColor: readOnly
                    ? colors.card
                    : highlightColor.withValues(alpha: 0.06),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(6.r),
                  borderSide: BorderSide(
                    color: readOnly
                        ? colors.border
                        : highlightColor.withValues(alpha: 0.4),
                  ),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(6.r),
                  borderSide: BorderSide(
                    color: readOnly
                        ? colors.border
                        : highlightColor.withValues(alpha: 0.4),
                  ),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(6.r),
                  borderSide: BorderSide(
                    color: readOnly ? colors.border : highlightColor,
                    width: readOnly ? 1 : 1.5,
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  // ─────────────────────────────────────────────
  // MULTI TOTAL ROW
  // ─────────────────────────────────────────────
  static Widget multiTotalRow(
    RxDouble multiCashAmount,
    RxDouble multiBankAmount,
    double totalToPay,
    AppColors colors,
  ) {
    return Obx(() {
      final entered = multiCashAmount.value + multiBankAmount.value;
      final total = totalToPay;
      final remaining = total - entered;
      final isValid = remaining <= 0;

      return Container(
        padding: EdgeInsets.symmetric(horizontal: 10.w, vertical: 8.h),
        decoration: BoxDecoration(
          color: isValid
              ? AppTheme.primaryGreen.withValues(alpha: 0.08)
              : Colors.orange.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(6.r),
          border: Border.all(
            color: isValid
                ? AppTheme.primaryGreen.withValues(alpha: 0.4)
                : Colors.orange.withValues(alpha: 0.4),
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              isValid ? "change".tr : "remaining".tr,
              style: AppTypography.cardSubtitle.copyWith(
                color: isValid ? accent(colors) : warning(colors),
                fontWeight: FontWeight.w600,
                // fontSize: AppTypography.sizeCategory,
              ),
            ),
            Text(
              isValid
                  ? (entered - total).toStringAsFixed(2)
                  : remaining.toStringAsFixed(2),
              style: AppTypography.cardSubtitle.copyWith(
                color: isValid ? accent(colors) : warning(colors),
                fontWeight: FontWeight.bold,
                // fontSize: AppTypography.sizeCategory,
              ),
            ),
          ],
        ),
      );
    });
  }

  // ─────────────────────────────────────────────
  // SPLIT AMOUNT EDIT ROW
  // ─────────────────────────────────────────────
  // ─────────────────────────────────────────────
  // SPLIT AMOUNT EDIT ROW (aligned to match inputFieldRow / Grand Total)
  // ─────────────────────────────────────────────
  static Widget splitAmountEditRow(
    int index,
    TextEditingController ctrl,
    Function(String) onChg,
    dynamic colors,
    double vatAmount,
  ) {
    return Padding(
      padding: EdgeInsets.only(bottom: 8.h),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${'person'.tr} ${index + 1}',
                style: AppTypography.cardSubtitle.copyWith(
                  color: colors.text,
                  fontWeight: FontWeight.w600,
                ),
              ),
              SizedBox(height: 2.h),
              Text(
                AppState.cmpTaxType == 1
                    ? 'VAT: ${vatAmount.toStringAsFixed(2)}'
                    : 'CGST: ${(vatAmount / 2).toStringAsFixed(2)} | SGST: ${(vatAmount / 2).toStringAsFixed(2)}',
                style: AppTypography.cardInfo.copyWith(color: colors.subtext),
              ),
            ],
          ),
          SizedBox(
            width: 120.w,
            height: 32.h,
            child: TextField(
              controller: ctrl,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              onChanged: onChg,
              readOnly: true,
              textAlign: TextAlign.right,
              style: AppTypography.cardSubtitle.copyWith(
                color: AppTheme.primaryGreen,
                fontWeight: FontWeight.bold,
              ),
              decoration: InputDecoration(
                hintText: "0.00",
                isDense: true,
                contentPadding: EdgeInsets.symmetric(
                  horizontal: 8.w,
                  vertical: 6.h,
                ),
                filled: true,
                fillColor: colors.bg,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(6.r),
                  borderSide: BorderSide(color: colors.border),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(6.r),
                  borderSide: BorderSide(color: colors.border),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(6.r),
                  borderSide: const BorderSide(color: AppTheme.primaryGreen),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ─────────────────────────────────────────────
  // SPLIT SUMMARY ROW
  // ─────────────────────────────────────────────
  static Widget splitSummaryRow(
    double currentTotal,
    double diff,
    double currentVatTotal,
    AppColors colors,
  ) {
    final bool balanced = diff.abs() < 0.01;
    final statusColor = balanced
        ? accent(colors)
        : (colors.isDark ? const Color(0xFFFFB4AB) : const Color(0xFF9E3834));
    return Container(
      padding: EdgeInsets.symmetric(horizontal: 12.w, vertical: 10.h),
      decoration: BoxDecoration(
        color: statusColor.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(8.r),
        border: Border.all(color: statusColor),
      ),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                "total_split".tr,
                style: AppTypography.cardSubtitle.copyWith(
                  color: colors.text,
                  fontWeight: FontWeight.bold,
                ),
              ),
              Text(
                currentTotal.toStringAsFixed(2),
                style: AppTypography.cardSubtitle.copyWith(
                  color: colors.text,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ),
          SizedBox(height: 4.h),
          if (AppState.cmpTaxType == 1) ...[
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  "VAT Total",
                  style: AppTypography.cardInfo.copyWith(
                    fontWeight: FontWeight.w600,
                    color: colors.subtext,
                  ),
                ),
                Text(
                  currentVatTotal.toStringAsFixed(2),
                  style: AppTypography.cardInfo.copyWith(
                    fontWeight: FontWeight.w600,
                    color: colors.subtext,
                  ),
                ),
              ],
            ),
          ] else ...[
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  "CGST Total",
                  style: AppTypography.cardInfo.copyWith(
                    fontWeight: FontWeight.w600,
                    color: colors.subtext,
                  ),
                ),
                Text(
                  (currentVatTotal / 2).toStringAsFixed(2),
                  style: AppTypography.cardInfo.copyWith(
                    fontWeight: FontWeight.w600,
                    color: colors.subtext,
                  ),
                ),
              ],
            ),
            SizedBox(height: 4.h),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  "SGST Total",
                  style: AppTypography.cardInfo.copyWith(
                    fontWeight: FontWeight.w600,
                    color: colors.subtext,
                  ),
                ),
                Text(
                  (currentVatTotal / 2).toStringAsFixed(2),
                  style: AppTypography.cardInfo.copyWith(
                    fontWeight: FontWeight.w600,
                    color: colors.subtext,
                  ),
                ),
              ],
            ),
          ],
          if (!balanced) ...[
            SizedBox(height: 4.h),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  diff > 0 ? "under_by".tr : "over_by".tr,
                  style: AppTypography.cardInfo.copyWith(
                    color: statusColor,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                Text(
                  diff.abs().toStringAsFixed(2),
                  style: AppTypography.cardInfo.copyWith(
                    color: statusColor,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  // ─────────────────────────────────────────────
  // CUSTOMER SEARCH
  // ─────────────────────────────────────────────
  static void showCustomerSearch(
    Rx<Map<String, dynamic>?> selectedCustomer,
    Iterable<Map<String, dynamic>> customers,
    Function(Map<String, dynamic>?) onCustomerSelected,
    AppColors colors, {
    String emptyMessage = 'checkout_no_matching_customers',
  }) {
    final query = ''.obs;

    Get.bottomSheet(
      Container(
        height: Get.height * 0.7,
        decoration: BoxDecoration(
          color: colors.bg,
          borderRadius: BorderRadius.vertical(top: Radius.circular(20.r)),
        ),
        child: Column(
          children: [
            Padding(
              padding: EdgeInsets.all(16.w),
              child: TextField(
                decoration: InputDecoration(
                  hintText: "search_customer".tr,
                  prefixIcon: const Icon(Icons.search, size: 20),
                  filled: true,
                  fillColor: colors.card,
                  contentPadding: EdgeInsets.symmetric(
                    horizontal: 12.w,
                    vertical: 12.h,
                  ),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12.r),
                    borderSide: BorderSide.none,
                  ),
                ),
                onChanged: (value) => query.value = value.trim().toLowerCase(),
              ),
            ),
            Expanded(
              child: Obx(() {
                final search = query.value;
                final filteredCustomers = customers.where((customer) {
                  final name = customer['name']?.toString().toLowerCase() ?? '';
                  final mobile = customer['mobile']?.toString() ?? '';
                  return name.contains(search) || mobile.contains(search);
                }).toList();
                if (filteredCustomers.isEmpty) {
                  return Center(
                    child: Text(
                      (search.isEmpty ? emptyMessage : 'checkout_no_matching_customers').tr,
                    ),
                  );
                }
                final selected = selectedCustomer.value;
                return ListView.separated(
                  itemCount: filteredCustomers.length,
                  separatorBuilder: (_, _) =>
                      Divider(height: 1, color: colors.border),
                  itemBuilder: (context, index) {
                    final customer = filteredCustomers[index];
                    return ListTile(
                      selected: selected == customer,
                      leading: CircleAvatar(
                        radius: 18.r,
                        backgroundColor: AppTheme.primaryGreen.withValues(
                          alpha: 0.1,
                        ),
                        child: Icon(
                          Icons.person,
                          size: AppTypography.sizeCategory,
                          color: AppTheme.primaryGreen,
                        ),
                      ),
                      title: Text(
                        customer['name'] ?? "",
                        style: AppTypography.cardSubtitle.copyWith(
                          color: colors.text,
                        ),
                      ),
                      subtitle: Text(
                        customer['mobile'] ?? "no_mobile".tr,
                        style: AppTypography.cardInfo.copyWith(
                          color: colors.subtext,
                        ),
                      ),
                      onTap: () {
                        onCustomerSelected(customer);
                        Get.back();
                      },
                    );
                  },
                );
              }),
            ),
          ],
        ),
      ),
      isScrollControlled: true,
    );
  }
}

class _CashEntry extends StatelessWidget {
  const _CashEntry({
    required this.controller,
    required this.onChanged,
    required this.received,
    required this.total,
    required this.colors,
    required this.compact,
  });

  final bool compact;
  final TextEditingController controller;
  final ValueChanged<String> onChanged;
  final RxDouble received;
  final double total;
  final AppColors colors;

  static final _money = RegExp(r'^\d{0,12}(\.\d{0,2})?$');
  static const _keys = [
    '1',
    '2',
    '3',
    '4',
    '5',
    '6',
    '7',
    '8',
    '9',
    '.',
    '0',
    '⌫',
  ];

  void _setAmount(String text, {bool selectAll = false, int? caret}) {
    controller.value = TextEditingValue(
      text: text,
      selection: selectAll
          ? TextSelection(baseOffset: 0, extentOffset: text.length)
          : TextSelection.collapsed(offset: caret ?? text.length),
    );
    onChanged(text);
  }

  void _press(String key) {
    final text = controller.text;
    final selection = controller.selection;
    var start = selection.isValid
        ? selection.start.clamp(0, text.length).toInt()
        : 0;
    final end = selection.isValid
        ? selection.end.clamp(0, text.length).toInt()
        : text.length;
    if (key == '⌫' && start == end && start > 0) start--;
    final insert = key == '⌫' ? '' : key;
    final next = text.replaceRange(start, end, insert);
    if (_money.hasMatch(next)) _setAmount(next, caret: start + insert.length);
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final wide = !compact && constraints.maxWidth >= 500;
      final presets = {
        for (final step in [50, 100, 500]) (total ~/ step + 1) * step,
      }.toList()..sort();
      final entry = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (compact)
            Row(
              children: [
                Expanded(child: Text('cash_received'.tr)),
                TextButton(
                  onPressed: () => _setAmount(''),
                  child: Text('checkout_clear'.tr),
                ),
              ],
            ),
          TextField(
            controller: controller,
            selectAllOnFocus: true,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            inputFormatters: [
              TextInputFormatter.withFunction(
                (oldValue, newValue) =>
                    _money.hasMatch(newValue.text) ? newValue : oldValue,
              ),
            ],
            onChanged: onChanged,
            style: TextStyle(
              color: colors.text,
              fontSize: 30,
              fontWeight: FontWeight.w700,
            ),
            decoration: CashierWidgets._fieldDecoration(
              colors,
              label: compact ? null : 'cash_received'.tr,
              hint: '0.00',
              emphasized: true,
            ),
          ),
          if (compact) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(child: _preset('checkout_exact'.tr, total, exact: true)),
                for (final preset in presets) ...[
                  const SizedBox(width: 8),
                  Expanded(child: _preset(preset.toString(), preset.toDouble())),
                ],
              ],
            ),
          ],
          const SizedBox(height: 12),
          Obx(() {
            final difference = received.value - total;
            final enough = difference >= 0;
            final color = enough
                ? CashierWidgets.accent(colors)
                : colors.isDark
                    ? Theme.of(context).colorScheme.error
                    : const Color(0xFF9E3834);
            return AnimatedContainer(
              duration: CashierWidgets.motion(context),
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: enough
                    ? CashierWidgets.tint(colors)
                    : colors.isDark
                        ? Color.alphaBlend(color.withValues(alpha: 0.12), colors.card)
                        : const Color(0xFFFFEFED),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      (enough
                              ? 'checkout_change_to_return'
                              : 'checkout_remaining')
                          .tr,
                      style: TextStyle(
                        color: color,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: AlignmentDirectional.centerEnd,
                      child: CashierWidgets.amount(
                        context,
                        difference.abs(),
                        color,
                        26,
                      ),
                    ),
                  ),
                ],
              ),
            );
          }),
        ],
      );
      final keypad = Column(
        children: [
          if (!compact) Row(
            children: [
              Expanded(
                child: Text(
                  'checkout_quick_entry'.tr,
                  style: TextStyle(color: colors.subtext),
                ),
              ),
              TextButton(
                onPressed: () => _setAmount(''),
                child: Text('checkout_clear'.tr),
              ),
            ],
          ),
          for (var row = 0; row < 4; row++) ...[
            if (row > 0) const SizedBox(height: 8),
            Row(
              children: [
                for (var col = 0; col < 3; col++) ...[
                  if (col > 0) const SizedBox(width: 8),
                  Expanded(child: _key(_keys[row * 3 + col])),
                ],
              ],
            ),
          ],
        ],
      );
      return wide
          ? Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: entry,
                  ),
                ),
                const SizedBox(width: 20),
                Expanded(child: keypad),
              ],
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [entry, const SizedBox(height: 8), keypad],
            );
    },
  );

  Widget _preset(String label, double value, {bool exact = false}) =>
      OutlinedButton(
        onPressed: () => _setAmount(value.toStringAsFixed(2), selectAll: true),
        style: OutlinedButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          backgroundColor: exact ? CashierWidgets.tint(colors) : colors.card,
          foregroundColor: exact ? CashierWidgets.accent(colors) : colors.text,
          side: BorderSide(color: colors.border),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        ),
        child: Text(label),
      );

  Widget _key(String key) => OutlinedButton(
    onPressed: () => _press(key),
    style: OutlinedButton.styleFrom(
      minimumSize: Size(0, compact ? 60 : 56),
      padding: EdgeInsets.zero,
      backgroundColor: key == '⌫'
          ? CashierWidgets.tint(colors)
          : compact ? colors.card : colors.textField,
      foregroundColor: colors.text,
      side: BorderSide(color: colors.border),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
    ),
    child: key == '⌫'
        ? Icon(
            Icons.backspace_outlined,
            size: 20,
            semanticLabel: 'checkout_backspace'.tr,
          )
        : Text(
            key,
            style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w600),
          ),
  );
}
