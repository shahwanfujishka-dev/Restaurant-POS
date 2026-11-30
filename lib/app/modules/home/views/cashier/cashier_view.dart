import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:restaurant_pos/app/modules/home/controller/cashier_controller.dart';
import 'package:restaurant_pos/app/modules/home/views/cashier/widgets/cashier_widgets.dart';
import 'package:restaurant_pos/app/theme/app_theme.dart';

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
    bg: Color(0xFFF1F5F3),
    card: Color(0xFFFFFEFE),
    border: Color(0xFFD9E5DE),
    text: Color(0xFF172E26),
    subtext: Color(0xFF516C5E),
    textField: Color(0xFFF4F8F6),
    isDark: false,
  );
  static const _header = Color(0xFF14241F);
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
            toolbarHeight: mobile ? 64 : 84,
            titleSpacing: 0,
            title: _bounded(
              Padding(
                padding: EdgeInsets.symmetric(horizontal: mobile ? 12 : 24),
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
                              fontSize: mobile ? 20 : 24,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          if (!mobile) Text(
                            'checkout_review_bill'.tr,
                            style: TextStyle(
                              color: isDark ? colors.subtext : const Color(0xFFBBCDC3),
                              fontSize: 13,
                            ),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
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
                final padding = wide ? 24.0 : 16.0;
                final minHeight = wide && constraints.maxHeight > 48
                    ? constraints.maxHeight - 48
                    : 0.0;
                return SingleChildScrollView(
                  controller: controller.scrollController,
                  padding: EdgeInsets.all(padding),
                  child: _bounded(
                    wide
                        ? Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                flex: 4,
                                child: Column(
                                  children: [
                                    _summary(colors, minHeight: minHeight * .53),
                                    const SizedBox(height: 20),
                                    _customer(
                                      colors,
                                      minHeight: minHeight > 43
                                          ? minHeight * .47 - 20
                                          : 0,
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 24),
                              Expanded(
                                flex: 9,
                                child: _payment(colors, minHeight: minHeight),
                              ),
                            ],
                          )
                        : Column(
                            children: [
                              _summary(colors),
                              const SizedBox(height: 16),
                              _payment(colors),
                              const SizedBox(height: 16),
                              _customer(colors),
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

  Widget _summary(AppColors colors, {double minHeight = 0}) => CashierWidgets.panel(
    title: 'bill_summary'.tr,
    trailing: Text(
      'checkout_unpaid'.tr,
      style: TextStyle(
        color: CashierWidgets.warning(colors),
        fontSize: 12,
      ),
    ),
    colors: colors,
    minHeight: minHeight,
    children: [
      Divider(height: 1, color: colors.border),
      const SizedBox(height: 16),
      Obx(
        () => Column(
          children: [
            CashierWidgets.summaryRow(
              "subtotal",
              controller.subtotal.toStringAsFixed(2),
              colors,
            ),
            SizedBox(height: 8),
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
            SizedBox(height: 8),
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
            Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: Divider(height: 1, color: colors.border),
            ),
            CashierWidgets.grandTotalCard(controller.totalToPay, colors),
          ],
        ),
      ),
    ],
  );

  Widget _customer(AppColors colors, {double minHeight = 0}) => CashierWidgets.customerSection(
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
    minHeight: minHeight,
  );

  Widget _payment(AppColors colors, {double minHeight = 0, bool compact = false}) =>
      CashierWidgets.panel(
    title: 'checkout_payment_method'.tr,
    colors: colors,
    bare: compact,
    minHeight: minHeight,
    children: [
      CashierWidgets.paymentMethods(
        controller.paymentMethods,
        controller.paymentMethod,
        colors,
        controller.setPaymentMethod,
        compact: compact,
      ),
      const SizedBox(height: 16),
      Obx(() {
        final method = controller.paymentMethod.value;
        final showCash = method == 'Cash' || method == 'Multiple';
        final showBank =
            method == 'Card' || method == 'Bank' || method == 'Multiple';
        final showDropdowns = showCash || showBank;
        return Column(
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

            if (method == 'Cash') ...[
              if (!compact) ...[
                Divider(height: 1, color: colors.border),
                const SizedBox(height: 16),
              ],
              CashierWidgets.cashEntry(
                controller.amountController,
                controller.updateReceivedAmount,
                controller.receivedAmount,
                controller.totalToPay,
                colors,
                compact: compact,
              ),
            ],
          ],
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
              final compact = constraints.maxWidth < 700;
              final actions = Wrap(
                spacing: 10,
                runSpacing: 6,
                children: [
                  OutlinedButton(
                    onPressed: busy ? null : controller.handleCompliment,
                    child: Text('checkout_complimentary'.tr),
                  ),
                  OutlinedButton(
                    onPressed: busy
                        ? null
                        : () => controller.toggleSplit(!split),
                    style: OutlinedButton.styleFrom(
                      backgroundColor: split ? CashierWidgets.tint(colors) : null,
                    ),
                    child: Text('split_amount'.tr),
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
                    SizedBox(width: 320, child: _settleButton(context, busy)),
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
