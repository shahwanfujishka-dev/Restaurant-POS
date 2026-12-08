import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:restaurant_pos/app/modules/home/controller/cashier_controller.dart';
import 'package:restaurant_pos/app/modules/home/views/cashier/widgets/cashier_widgets.dart';
import 'package:restaurant_pos/app/theme/app_theme.dart';
import 'package:restaurant_pos/app/theme/app_typography.dart';

import '../../../../data/utils/AppState.dart';

class CashierView extends StatefulWidget {
  const CashierView({super.key});

  @override
  State<CashierView> createState() => _CashierViewState();
}

class _CashierViewState extends State<CashierView> {
  CashierController get controller => Get.find<CashierController>();

  bool _showBill = false;

  void _setBillVisible(bool visible) {
    FocusScope.of(context).unfocus();
    setState(() => _showBill = visible);
  }

  static const _lightColors = AppColors(
    bg: Color(0xFFF0F3F0),
    card: Color(0xFFFFFEFE),
    border: Color(0xFFD9E5DE),
    text: Color(0xFF172E26),
    subtext: Color(0xFF516C5E),
    textField: Color(0xFFF4F8F6),
    isDark: false,
  );
  static const _header = Color(0xFF132B23);
  static const _maxWidth = 1440.0;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final colors = isDark ? AppColors.of(context) : _lightColors;
    final headerText = isDark ? colors.text : Colors.white;
    final mobile = MediaQuery.sizeOf(context).width < 600;
    final showingBill = mobile && _showBill;
    return Theme(
      data: theme.copyWith(
        textTheme: theme.textTheme.apply(
          bodyColor: colors.text,
          displayColor: colors.text,
        ),
        colorScheme: theme.colorScheme.copyWith(
          primary: CashierWidgets.accent(colors),
          onPrimary: isDark ? colors.bg : Colors.white,
        ),
        extensions: [
          ...theme.extensions.values.where((extension) => extension is! AppColors),
          colors,
        ],
      ),
      child: PopScope(
        canPop: !showingBill,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop && showingBill) _setBillVisible(false);
        },
        child: Scaffold(
          backgroundColor: colors.bg,
          appBar: AppBar(
            automaticallyImplyLeading: false,
            backgroundColor: isDark ? colors.card : _header,
            foregroundColor: headerText,
            surfaceTintColor: Colors.transparent,
            systemOverlayStyle: SystemUiOverlayStyle.light,
            toolbarHeight: mobile ? 64 : 88,
            titleSpacing: 0,
            title: _bounded(
              Padding(
                padding: EdgeInsets.symmetric(horizontal: mobile ? 12 : 32),
                child: Row(
                  children: [
                    if (showingBill || Navigator.of(context).canPop()) ...[
                      IconButton.outlined(
                        tooltip: MaterialLocalizations.of(
                          context,
                        ).backButtonTooltip,
                        onPressed: showingBill
                            ? () => _setBillVisible(false)
                            : () => Navigator.of(context).maybePop(),
                        style: IconButton.styleFrom(
                          foregroundColor: headerText,
                          side: BorderSide(
                            color: isDark ? colors.border : const Color(0xFF43584F),
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                        icon: const BackButtonIcon(),
                      ),
                      SizedBox(width: mobile ? 8 : 16),
                    ],
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            (showingBill ? 'checkout_bill_customer' : 'checkout').tr,
                            style: TextStyle(
                              color: headerText,
                              fontSize: 24,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          if (!mobile) Text(
                            'checkout_review_bill'.tr,
                            style: TextStyle(
                              color: isDark ? colors.subtext : const Color(0xFFBBCDC3),
                              fontSize: AppTypography.smallText,
                            ),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                    if (MediaQuery.sizeOf(context).width >= 960)
                      CashierWidgets.checkoutProgress(headerText),
                  ],
                ),
              ),
            ),
          ),
          body: SafeArea(
            top: false,
            bottom: false,
            child: mobile ? _mobileBody(colors, showingBill) : LayoutBuilder(
              builder: (context, constraints) {
                final wide = constraints.maxWidth >= 900;
                final padding = wide ? 16.0 : 20.0;
                return SingleChildScrollView(
                  controller: controller.scrollController,
                  padding: EdgeInsets.all(padding),
                  child: _bounded(
                    wide
                        ? Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                flex: 7,
                                child: _payment(colors),
                              ),
                              const SizedBox(width: 24),
                              Expanded(flex: 3, child: _summary(colors)),
                            ],
                          )
                        : Column(
                            children: [
                              _payment(colors),
                              const SizedBox(height: 16),
                              _summary(colors),
                            ],
                          ),
                  ),
                );
              },
            ),
          ),
          bottomNavigationBar: mobile
              ? _mobileFooter(colors, showingBill)
              : _footer(colors),
        ),
      ),
    );
  }

  Widget _mobileBody(AppColors colors, bool showingBill) =>
      SingleChildScrollView(
        key: PageStorageKey(showingBill ? 'checkout_bill' : 'checkout_payment'),
        controller: controller.scrollController,
        primary: false,
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: showingBill
              ? [
                  _summary(colors),
                  const SizedBox(height: 16),
                  _customer(colors),
                  const SizedBox(height: 16),
                  _mobileBillActions(colors),
                ]
              : [
                  _mobileTotal(colors),
                  const SizedBox(height: 12),
                  _payment(colors, compact: true),
                ],
        ),
      );

  Widget _mobileTotal(AppColors colors) => Material(
    color: colors.card,
    shape: RoundedRectangleBorder(
      side: BorderSide(color: colors.border),
      borderRadius: BorderRadius.circular(12),
    ),
    child: Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(16, 6, 8, 6),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'checkout_total_due'.tr,
                  style: TextStyle(color: colors.subtext, fontSize: 11),
                ),
                Builder(
                  builder: (context) => Obx(
                    () => FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: AlignmentDirectional.centerStart,
                      child: CashierWidgets.amount(
                        context,
                        controller.totalToPay,
                        CashierWidgets.accent(colors),
                        24,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          Flexible(
            flex: 2,
            child: Align(
              alignment: AlignmentDirectional.centerEnd,
              child: TextButton(
                onPressed: () => _setBillVisible(true),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(child: Text('checkout_bill_customer'.tr)),
                    const SizedBox(width: 4),
                    const Icon(Icons.navigate_next, size: 16),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    ),
  );

  Widget _mobileBillActions(AppColors colors) => Obx(() {
    final busy = controller.isProcessing.value;
    final split = controller.isSplit.value;
    final style = OutlinedButton.styleFrom(
      backgroundColor: colors.card,
      foregroundColor: colors.text,
      minimumSize: const Size(0, 52),
      side: BorderSide(color: colors.border),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: OutlinedButton(
                style: split
                    ? style.copyWith(
                        backgroundColor: WidgetStatePropertyAll(
                          CashierWidgets.tint(colors),
                        ),
                      )
                    : style,
                onPressed: busy ? null : () => controller.toggleSplit(!split),
                child: Text('split_amount'.tr, textAlign: TextAlign.center),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: OutlinedButton(
                style: style,
                onPressed: busy ? null : controller.handleCompliment,
                child: Text('checkout_complimentary'.tr, textAlign: TextAlign.center),
              ),
            ),
          ],
        ),
        if (split) _splitDetails(colors),
      ],
    );
  });

  Widget _mobileFooter(AppColors colors, bool showingBill) => Material(
    color: colors.card,
    child: SafeArea(
      top: false,
      minimum: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Obx(() {
        final busy = controller.isProcessing.value;
        final total = controller.totalToPay.toStringAsFixed(2);
        return SizedBox(
          width: double.infinity,
          child: showingBill
              ? FilledButton(
                  style: _settleStyle,
                  onPressed: () => _setBillVisible(false),
                  child: Text('${'checkout_back_to_payment'.tr} · $total'),
                )
              : _settleButton(context, busy, total: total),
        );
      }),
    ),
  );

  Widget _bounded(Widget child) => Center(
    heightFactor: 1,
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: _maxWidth),
      child: child,
    ),
  );

  Widget _summary(AppColors colors) => CashierWidgets.panel(
    title: 'bill_summary'.tr,
    icon: Icons.receipt_long_outlined,
    trailing: CashierWidgets.badge('checkout_unpaid'.tr, colors, warning: true),
    colors: colors,
    children: [
      Divider(height: 1, color: colors.border),
      const SizedBox(height: 14),
      Obx(
        () => Column(
          children: [
            CashierWidgets.summaryRow(
              "subtotal",
              controller.subtotal.toStringAsFixed(2),
              colors,
            ),
            SizedBox(height: 5),
            if (AppState.cmpTaxType == 1) ...[
              CashierWidgets.summaryRow(
                "tax",
                controller.tax.toStringAsFixed(2),
                colors,
              ),
            ] else ...[
              CashierWidgets.summaryRow(
                "cgst",
                (controller.tax / 2).toStringAsFixed(2),
                colors,
              ),
              SizedBox(height: 8),
              CashierWidgets.summaryRow(
                "sgst",
                (controller.tax / 2).toStringAsFixed(2),
                colors,
              ),
            ],
            const SizedBox(height: 16),
            if (MediaQuery.sizeOf(context).width >= 600) ...[
              _tabletAdjustment(
                'discount',
                controller.discountController,
                controller.updateDiscountAmount,
                colors,
                Icon(Icons.remove, size: 18, color: colors.subtext),
              ),
              const SizedBox(height: 8),
              _tabletAdjustment(
                'round_off',
                controller.roundOffController,
                controller.updateRoundOffAmount,
                colors,
                IconButton.filledTonal(
                  tooltip: (controller.roundOffIsNegative.value
                          ? 'checkout_make_positive'
                          : 'checkout_make_negative')
                      .tr,
                  onPressed: () => controller.setRoundOffSign(
                    !controller.roundOffIsNegative.value,
                  ),
                  icon: Icon(
                    controller.roundOffIsNegative.value ? Icons.remove : Icons.add,
                    color: CashierWidgets.accent(colors),
                    size: 18,
                  ),
                ),
              ),
            ] else ...[
              CashierWidgets.minimalDiscountInput(
                controller.discountController,
                controller.updateDiscountAmount,
                colors,
              ),
              SizedBox(height: 8),
              CashierWidgets.minimalRoundOffInput(
                controller.roundOffController,
                controller.updateRoundOffAmount,
                controller.roundOffIsNegative,
                controller.setRoundOffSign,
                colors,
              ),
            ],
            Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: Divider(height: 1, color: colors.border),
            ),
            CashierWidgets.grandTotalCard(controller.totalToPay, colors),
            // const SizedBox(height: 12),
            // CashierWidgets.paymentSummary(
            //   controller.paymentMethod.value,
            //   controller.totalToPay,
            //   cash: controller.multiCashAmount.value,
            //   bank: controller.multiBankAmount.value,
            //   colors: colors,
            // ),
          ],
        ),
      ),
    ],
  );

  Widget _tabletAdjustment(
    String label,
    TextEditingController editingController,
    ValueChanged<String> onChanged,
    AppColors colors,
    Widget sign,
  ) {
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(10),
      borderSide: BorderSide(color: colors.border),
    );
    return Row(
      children: [
        Expanded(
          child: Text(
            label.tr,
            style: TextStyle(
              color: colors.text,
              fontSize: 14,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Align(
            alignment: AlignmentDirectional.centerEnd,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 200),
              child: TextField(
                controller: editingController,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                inputFormatters: [
                  FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
                ],
                textAlign: TextAlign.end,
                selectAllOnFocus: true,
                onChanged: onChanged,
                style: TextStyle(
                  color: colors.text,
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                ),
                decoration: InputDecoration(
                  hintText: '0.00',
                  hintStyle: TextStyle(color: colors.subtext),
                  prefixIcon: Center(widthFactor: 1, heightFactor: 1, child: sign),
                  filled: true,
                  fillColor: colors.textField,
                  enabledBorder: border,
                  border: border,
                  focusedBorder: border.copyWith(
                    borderSide: BorderSide(color: CashierWidgets.accent(colors), width: 2),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _customer(AppColors colors, {bool bare = false}) =>
      CashierWidgets.customerSection(
    controller.paymentMethod,
    controller.isCustomerSelectEnabled,
    controller.selectedCustomer,
    controller.customerNameController,
    controller.customerMobileController,
    controller.customerAddressController,
    controller.customerVatController,
    controller.customers,
    controller.onCustomerSelected,
    colors,
    bare: bare,
  );

  Future<void> _showCustomerInfo(BuildContext context, AppColors colors) {
    FocusScope.of(context).unfocus();
    return showDialog<void>(
      context: context,
      builder: (dialogContext) => Dialog(
        backgroundColor: colors.card,
        constraints: const BoxConstraints(maxWidth: 560),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _customer(colors, bare: true),
              const SizedBox(height: 20),
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: FilledButton(
                  onPressed: () => Navigator.of(dialogContext).pop(),
                  child: Text(
                    MaterialLocalizations.of(dialogContext).closeButtonLabel,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _payment(AppColors colors, {bool compact = false}) =>
      CashierWidgets.panel(
    title: 'checkout_payment_method'.tr,
    colors: colors,
    bare: compact,
    description: compact ? null : 'checkout_choose_method'.tr,
    trailing: compact
        ? null
        : Builder(
            builder: (context) => OutlinedButton.icon(
              onPressed: () => _showCustomerInfo(context, colors),
              icon: Icon(Icons.person_outline, size: 18),
              label: Text('customer_info'.tr),
              style: OutlinedButton.styleFrom(
                side: BorderSide(color: colors.border),
              ),
            ),
          ),
    children: [
      if (compact || MediaQuery.sizeOf(context).width >= 1100)
        CashierWidgets.paymentMethods(
          controller.paymentMethods,
          controller.paymentMethod,
          colors,
          controller.setPaymentMethod,
          compact: compact,
        )
      else
        Obx(() {
          final currentMethod = controller.paymentMethod.value;
          final accent = CashierWidgets.accent(colors);
          return Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              for (final method in controller.paymentMethods)
                ChoiceChip(
                  label: Text(method.tr),
                  labelStyle: TextStyle(
                    color: method == currentMethod ? accent : colors.text,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                  selected: method == currentMethod,
                  showCheckmark: false,
                  backgroundColor: colors.card,
                  selectedColor: CashierWidgets.tint(colors),
                  side: BorderSide(
                    color: method == currentMethod ? accent : colors.border,
                  ),
                  onSelected: (selected) {
                    if (selected) controller.setPaymentMethod(method);
                  },
                ),
            ],
          );
        }),
      const SizedBox(height: 16),
      Obx(() {
        final method = controller.paymentMethod.value;
        final showCash = method == 'Cash' || method == 'Multiple';
        final showBank =
            method == 'Card' || method == 'Bank' || method == 'Multiple';
        final showDropdowns = showCash || showBank;
        return AnimatedSize(
          duration: CashierWidgets.motion(context),
          alignment: Alignment.topCenter,
          curve: Curves.easeOutCubic,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (showDropdowns) ...[
                if (showCash)
                  CashierWidgets.minimalDropdown(
                    "cash_account",
                    controller.cashAccounts,
                    controller.selectedCashLedgerId.value,
                    (val) {
                      if (val != null) {
                        controller.selectedCashLedgerId.value = val;
                      }
                    },
                    colors,
                  ),
                if (showCash && showBank) SizedBox(height: 8),
                if (showBank)
                  CashierWidgets.minimalDropdown(
                    method == 'Multiple' ? "bank_account" : "select_acc",
                    controller.bankAccounts,
                    controller.selectedBankLedgerId.value,
                    (val) {
                      if (val != null) {
                        controller.selectedBankLedgerId.value = val;
                      }
                    },
                    colors,
                  ),
                SizedBox(height: 10),
              ],

              if (method == 'Multiple') ...[
                CashierWidgets.inlineAmountField(
                  "cash_amount",
                  controller.multiCashController,
                  controller.updateMultiCashAmount,
                  colors,
                  highlightColor: CashierWidgets.accent(colors),
                  readOnly: false,
                ),
                SizedBox(height: 8),
                CashierWidgets.inlineAmountField(
                  "bank_amount",
                  controller.multiBankController,
                  controller.updateMultiBankAmount,
                  colors,
                  highlightColor: colors.isDark ? Colors.lightBlue.shade200 : Colors.blue,
                  readOnly: false,
                ),
                SizedBox(height: 8),
                CashierWidgets.multiTotalRow(
                  controller.multiCashAmount,
                  controller.multiBankAmount,
                  controller.totalToPay,
                  colors,
                ),
                SizedBox(height: 10),
              ],

              if (method == 'Cash')
                if (compact)
                  _cashEntry(colors, compact: true)
                else
                  ExpansionTile(
                    key: const PageStorageKey('checkout_cash_received'),
                    tilePadding: EdgeInsets.zero,
                    shape: const Border(),
                    collapsedShape: const Border(),
                    expansionAnimationStyle: AnimationStyle(
                      duration: CashierWidgets.motion(context),
                      curve: Curves.easeOutCubic,
                    ),
                    title: Text('cash_received'.tr),
                    children: [
                      // Give scroll offset and expansion state distinct storage keys.
                      KeyedSubtree(
                        key: const PageStorageKey('checkout_cash_entry_scroll'),
                        child: _cashEntry(colors),
                      ),
                    ],
                  ),
            ],
          ),
        );
      }),
      if (!compact) Obx(() {
        final split = controller.isSplit.value;
        return Builder(
          builder: (context) => AnimatedSize(
            duration: CashierWidgets.motion(context),
            alignment: Alignment.topCenter,
            curve: Curves.easeOutCubic,
            child: split ? _splitDetails(colors) : const SizedBox.shrink(),
          ),
        );
      }),
    ],
  );

  Widget _cashEntry(AppColors colors, {bool compact = false}) =>
      CashierWidgets.cashEntry(
        controller.amountController,
        controller.updateReceivedAmount,
        controller.receivedAmount,
        controller.totalToPay,
        colors,
        compact: compact,
      );

  Widget _splitDetails(AppColors colors) => Obx(
    () => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 16),
        Divider(height: 1, color: colors.border),
        const SizedBox(height: 16),
        CashierWidgets.inputFieldRow(
          "split_count",
          controller.splitCountController,
          controller.updateSplitCount,
          colors,
          isNumber: true,
        ),
        SizedBox(height: 8),
        Text(
          "individual_amounts".tr,
          style: TextStyle(color: colors.subtext, fontWeight: FontWeight.w600),
        ),
        SizedBox(height: 8),
        ...controller.splitControllers.asMap().entries.map((entry) {
          return CashierWidgets.splitAmountEditRow(
            entry.key,
            entry.value,
            (val) => controller.updateSplitAmount(entry.key, val),
            colors,
            controller.getSplitVat(entry.key),
          );
        }),
        SizedBox(height: 12),
        CashierWidgets.splitSummaryRow(
          controller.currentSplitTotal,
          controller.splitDifference,
          controller.currentSplitVatTotal,
          colors,
        ),
      ],
    ),
  );

  Widget _footer(AppColors colors) => Material(
    color: colors.card,
    child: DecoratedBox(
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: colors.border)),
      ),
      child: SafeArea(
        top: false,
        minimum: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: _bounded(
          LayoutBuilder(
            builder: (context, constraints) => Obx(() {
              final busy = controller.isProcessing.value;
              final split = controller.isSplit.value;
              final compact = constraints.maxWidth < 760;
              final actionStyle = OutlinedButton.styleFrom(
                side: BorderSide(color: colors.border),
                minimumSize: const Size(0, 48),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              );
              final actions = Wrap(
                spacing: 10,
                runSpacing: 6,
                children: [
                  OutlinedButton.icon(
                    onPressed: busy ? null : controller.handleCompliment,
                    style: actionStyle,
                    icon: const Icon(Icons.card_giftcard_outlined, size: 18),
                    label: Text('checkout_complimentary'.tr),
                  ),
                  OutlinedButton.icon(
                    onPressed: busy
                        ? null
                        : () => controller.toggleSplit(!split),
                    style: split
                        ? actionStyle.copyWith(
                            backgroundColor: WidgetStatePropertyAll(CashierWidgets.tint(colors)),
                          )
                        : actionStyle,
                    icon: const Icon(Icons.call_split, size: 18),
                    label: Text('split_amount'.tr),
                  ),
                ],
              );
              final amount = Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    'checkout_amount_to_pay'.tr,
                    textAlign: TextAlign.end,
                    style: TextStyle(color: colors.subtext, fontSize: 12),
                  ),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: CashierWidgets.amount(
                      context,
                      controller.totalToPay,
                      colors.text,
                      26,
                    ),
                  ),
                ],
              );
              final payment = Row(
                mainAxisSize: compact ? MainAxisSize.max : MainAxisSize.min,
                children: [
                  if (compact) Flexible(flex: 2, child: amount) else amount,
                  const SizedBox(width: 16),
                  if (compact)
                    Expanded(flex: 3, child: _settleButton(context, busy))
                  else
                    SizedBox(width: 280, child: _settleButton(context, busy)),
                ],
              );
              return compact
                  ? Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [actions, const SizedBox(height: 8), payment],
                    )
                  : Row(
                      children: [
                        Expanded(child: actions),
                        payment,
                      ],
                    );
            }),
          ),
        ),
      ),
    ),
  );

  ButtonStyle get _settleStyle => FilledButton.styleFrom(
    minimumSize: const Size(0, 56),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
  );

  Widget _settleButton(BuildContext context, bool busy, {String? total}) => FilledButton(
    onPressed: busy ? null : controller.settleOrder,
    style: _settleStyle,
    child: AnimatedSwitcher(
      duration: CashierWidgets.motion(context),
      child: busy
          ? const SizedBox.square(
              dimension: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Flexible(
                  child: Text(
                    'settle_order'.tr,
                    textAlign: TextAlign.center,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 8),
                if (total == null)
                  const Icon(Icons.arrow_forward_rounded, size: 20)
                else
                  Flexible(child: Text('·  $total')),
              ],
            ),
    ),
  );
}