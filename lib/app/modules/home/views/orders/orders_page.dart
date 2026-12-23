import 'dart:async';

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../../data/models/order_model.dart';
import '../../../../data/models/order_type.dart';
import '../../../../data/utils/AppState.dart';
import '../../../../theme/app_theme.dart';
import '../../../../widgets/content_shimmer.dart';
import '../../../../widgets/navigation_rail.dart';
import '../../controller/dashboard_controller.dart';
import '../../controller/order_controller.dart';
import '../../controller/printer_controller.dart';
import '../printers/widgets/printer_card.dart';
import 'widgets/esc_pos_ticket.dart';

enum _OrderTab {
  dineIn('dine_in', Icons.table_restaurant_outlined),
  delivery('delivery', Icons.delivery_dining),
  pickup('pickup', Icons.shopping_bag_outlined),
  paid('paid_tab', Icons.check_circle_outline);

  const _OrderTab(this.label, this.icon);
  final String label;
  final IconData icon;

  Color accent(BuildContext context) {
    final dark = AppColors.of(context).isDark;
    return switch (this) {
      dineIn => _warning(context),
      delivery => dark ? const Color(0xFF8DC9FF) : const Color(0xFF1D5B94),
      pickup => dark ? const Color(0xFFD0B5FF) : const Color(0xFF67409D),
      paid => dark ? const Color(0xFF82DEC7) : const Color(0xFF126859),
    };
  }

  Widget badge(BuildContext context) =>
      _Chip(label.tr, color: accent(context), icon: icon);

  static _OrderTab forOrder(OrderModel order) =>
      order.status.value == OrderStatus.paid ? paid : serviceType(order);

  static _OrderTab serviceType(OrderModel order) {
    return switch (order.sales_odr_order_type) {
      1 => delivery,
      2 => pickup,
      _ => dineIn,
    };
  }

  List<OrderModel> orders(OrdersController controller) => switch (this) {
    dineIn => controller.dineInOrders,
    delivery => controller.deliveryOrders,
    pickup => controller.pickupOrders,
    paid => controller.paidOrders,
  };
}

class OrdersPage extends StatefulWidget {
  const OrdersPage({super.key});

  @override
  State<OrdersPage> createState() => _OrdersPageState();
}

class _OrdersPageState extends State<OrdersPage> {
  final _search = TextEditingController();
  final _query = ValueNotifier('');
  bool _showPaidHistory = false;
  Timer? _paidSearch;

  void _filterPaid() {
    _paidSearch?.cancel();
    unawaited(_controller.filterPaid(history: _showPaidHistory, query: _query.value));
  }
  OrdersController get _controller => Get.find<OrdersController>();

  @override
  void initState() {
    super.initState();
    _search.addListener(() {
      _query.value = _search.text.trim().toLowerCase();
      _paidSearch?.cancel();
      _paidSearch = Timer(const Duration(milliseconds: 250), _filterPaid);
    });
  }

  @override
  void dispose() {
    _paidSearch?.cancel();
    if ((_showPaidHistory || _query.value.isNotEmpty) && Get.isRegistered<OrdersController>()) {
      unawaited(_controller.filterPaid(history: false, query: ''));
    }
    _search.dispose();
    _query.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final captain = AppState.isCaptain;
    return ColoredBox(
      color: colors.bg,
      child: DefaultTabController(
        length: captain ? 1 : _OrderTab.values.length,
        child: LayoutBuilder(
          builder: (context, viewport) {
            final compact = viewport.maxWidth < 620;
            final inline = !captain &&
                viewport.maxWidth >= 720 &&
                MediaQuery.textScalerOf(context).scale(14) <= 18;
            final tabs = TabBar(
                isScrollable: compact,
                tabAlignment: compact
                    ? TabAlignment.start
                    : TabAlignment.fill,
                labelColor: posNavigationAccent(context),
                unselectedLabelColor: colors.subtext,
                indicatorColor: posNavigationAccent(context),
                dividerColor: Colors.transparent,
                tabs: [
                  for (final tab in _OrderTab.values)
                    Tab(
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            tab.icon,
                            size: 19,
                            color: tab.accent(context),
                          ),
                          const SizedBox(width: 7),
                          Flexible(
                            child: Text(
                              tab.label.tr,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              );
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: colors.card,
                    border: Border(bottom: BorderSide(color: colors.border)),
                  ),
                  child: Flex(
                    direction: inline ? Axis.horizontal : Axis.vertical,
                    crossAxisAlignment: inline
                        ? CrossAxisAlignment.center
                        : CrossAxisAlignment.stretch,
                    children: [
                      if (!captain)
                        Flexible(
                          flex: inline ? 3 : 0,
                          fit: FlexFit.tight,
                          child: tabs,
                        ),
                      Flexible(
                        flex: inline ? 2 : 0,
                        fit: FlexFit.tight,
                        child: _searchBar(context),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: captain
                      ? _results(context, _OrderTab.dineIn)
                      : TabBarView(
                          children: [
                            for (final tab in _OrderTab.values)
                              _results(context, tab),
                          ],
                        ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _searchBar(BuildContext context) {
    final colors = AppColors.of(context);
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(10),
      borderSide: BorderSide(color: colors.border),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 3, 8, 3),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: _search,
              textInputAction: TextInputAction.search,
              onSubmitted: (_) => FocusScope.of(context).unfocus(),
              style: TextStyle(color: colors.text),
              decoration: InputDecoration(
                hintText: 'search_orders'.tr,
                hintStyle: TextStyle(color: colors.subtext),
                prefixIcon: Icon(Icons.search, color: colors.subtext),
                suffixIcon: ValueListenableBuilder<TextEditingValue>(
                  valueListenable: _search,
                  builder: (context, value, _) => value.text.isEmpty
                      ? const SizedBox.shrink()
                      : IconButton(
                          onPressed: _search.clear,
                          tooltip: 'clear_order_search'.tr,
                          icon: const Icon(Icons.close, size: 19),
                        ),
                ),
                filled: true,
                fillColor: colors.textField,
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(vertical: 8),
                border: border,
                enabledBorder: border,
                focusedBorder: border.copyWith(
                  borderSide: BorderSide(color: posNavigationAccent(context)),
                ),
              ),
            ),
          ),
          const SizedBox(width: 6),
          Obx(() {
            final loading = _controller.isLoading.value;
            return IconButton(
              tooltip: 'orders_refresh'.tr,
              onPressed: loading ? null : _controller.fetchOrdersSafely,
              icon: loading
                  ? const SizedBox.square(
                      dimension: 19,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Icon(
                      Icons.refresh_rounded,
                      color: posNavigationAccent(context),
                    ),
            );
          }),
        ],
      ),
    );
  }

  Widget _results(BuildContext context, _OrderTab tab) {
    return Obx(() {
      final history = tab == _OrderTab.paid && _showPaidHistory;
      final orders = tab.orders(_controller);
      final more = tab == _OrderTab.paid && _controller.hasMorePaid.value;
      final loading = _controller.isLoading.value ||
          (tab == _OrderTab.paid && _controller.isLoadingPaidOrders.value);
      final date = tab == _OrderTab.paid
          ? _controller.selectedSoldDate.value
          : null;
      return ValueListenableBuilder<String>(
        valueListenable: _query,
        builder: (context, query, _) {
          final shown = query.isEmpty || tab == _OrderTab.paid
              ? orders
              : orders
                    .where(
                      (order) =>
                          order.invNo.toLowerCase().contains(query) ||
                          _invoice(order).toLowerCase().contains(query) ||
                          (_token(order)?.toLowerCase().contains(query) ?? false) ||
                          (order.sales_odr_order_type == OrderType.dineIn.id &&
                              order.tableName.toLowerCase().contains(query)),
                    )
                    .toList();
          return RefreshIndicator(
            onRefresh: () async {
              if (!_controller.isLoading.value) {
                await _controller.fetchOrdersSafely();
              }
            },
            child: LayoutBuilder(
              builder: (context, viewport) {
                final width = viewport.maxWidth;
                final standardColumns = (width / 300).floor().clamp(1, 5);
                // The tablet workspace is measured after the navigation rail.
                final tabletColumns = width >= 680 && standardColumns == 2
                    ? 3
                    : standardColumns;
                final columns = MediaQuery.textScalerOf(context).scale(14) > 20
                    ? 1
                    : tabletColumns;
                final rowCount = (shown.length + columns - 1) ~/ columns;
                return ListView.builder(
                  key: query.isEmpty
                      ? PageStorageKey((tab, history, date))
                      : ValueKey((tab, history, date, query)),
                  physics: const AlwaysScrollableScrollPhysics(),
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  padding: const EdgeInsets.fromLTRB(14, 8, 14, 18),
                  itemCount: 1 + (shown.isEmpty ? 1 : rowCount) + (more ? 1 : 0),
                  itemBuilder: (context, index) {
                    final colors = AppColors.of(context);
                    if (index == 0) {
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Wrap(
                              spacing: 12,
                              runSpacing: 6,
                              alignment: WrapAlignment.spaceBetween,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Text(
                                  (more ? 'paid_loaded_count' : 'orders_result_count').trParams({
                                    'count': '${shown.length}',
                                  }),
                                  style: TextStyle(
                                    color: colors.subtext,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                if (date != null)
                                  _paidCalendar(context, date, history),
                              ],
                            ),
                            if (tab == _OrderTab.paid &&
                                shown.map(_OrderTab.serviceType).toSet().length > 1) ...[
                              const SizedBox(height: 8),
                              _PaidIndicators(orders: shown),
                            ],
                          ],
                        ),
                      );
                    }
                    if (more && index > rowCount) {
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        if (mounted) unawaited(_controller.loadMorePaid());
                      });
                      return const Center(child: CircularProgressIndicator());
                    }
                    if (shown.isEmpty && loading) {
                      return Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                        child: ContentRowsShimmer(label: 'please_wait'.tr),
                      );
                    }
                    if (shown.isEmpty) {
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 32),
                        child: Center(
                          child: Column(
                              children: [
                                Icon(
                                  query.isEmpty
                                      ? Icons.receipt_long_outlined
                                      : Icons.search_off,
                                  size: 36,
                                  color: colors.subtext,
                                ),
                                const SizedBox(height: 10),
                                Text(
                                  (query.isEmpty
                                          ? 'no_orders'
                                          : 'no_matching_orders')
                                      .tr,
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    color: colors.text,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                if (query.isNotEmpty)
                                  TextButton(
                                    onPressed: _search.clear,
                                    child: Text('clear_order_search'.tr),
                                  ),
                              ],
                            ),
                        ),
                      );
                    }
                    final start = (index - 1) * columns;
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          for (var column = 0; column < columns; column++) ...[
                            if (column > 0) const SizedBox(width: 10),
                            Expanded(
                              child: start + column >= shown.length
                                  ? const SizedBox.shrink()
                                  : _OrderCard(
                                      key: ValueKey(shown[start + column].id),
                                      order: shown[start + column],
                                      controller: _controller,
                                    ),
                            ),
                          ],
                        ],
                      ),
                    );
                  },
                );
              },
            ),
          );
        },
      );
    });
  }

  Widget _paidCalendar(BuildContext context, DateTime date, bool history) {
    final labels = MaterialLocalizations.of(context);
    final day = labels.formatMediumDate(date);
    final range = 'paid_last_ten_days'.tr;
    final accent = _OrderTab.paid.accent(context);
    return PopupMenuButton<String>(
      key: const ValueKey('paid-calendar'),
      tooltip: labels.datePickerHelpText,
      position: PopupMenuPosition.under,
      onSelected: (choice) {
        if (choice == 'pick') {
          _chooseDate(context, date);
          return;
        }
        setState(() => _showPaidHistory = choice == 'history');
        _filterPaid();
      },
      itemBuilder: (_) => [
        CheckedPopupMenuItem(value: 'day', checked: !history, child: Text(day)),
        PopupMenuItem(value: 'pick', child: Text(labels.datePickerHelpText)),
        CheckedPopupMenuItem(value: 'history', checked: history, child: Text(range)),
      ],
      child: Container(
        constraints: const BoxConstraints(minHeight: 48),
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: accent.withValues(alpha: .08),
          border: Border.all(color: accent.withValues(alpha: .45)),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.calendar_today_outlined, size: 17, color: accent),
            const SizedBox(width: 8),
            Flexible(child: Text(history ? range : day,
                style: TextStyle(color: accent, fontWeight: FontWeight.w600))),
            Icon(Icons.arrow_drop_down, color: accent),
          ],
        ),
      ),
    );
  }

  Future<void> _chooseDate(BuildContext context, DateTime date) async {
    final picked = await showDatePicker(
      context: context,
      initialDate: date,
      firstDate: DateTime(2020),
      lastDate: DateTime.now(),
    );
    if (mounted && picked != null) {
      setState(() => _showPaidHistory = false);
      _controller.changeSoldDate(picked);
    }
  }
}

class _PaidIndicators extends StatelessWidget {
  const _PaidIndicators({required this.orders});

  final List<OrderModel> orders;

  @override
  Widget build(BuildContext context) {
    final counts = <_OrderTab, int>{};
    for (final order in orders) {
      final type = _OrderTab.serviceType(order);
      counts.update(type, (count) => count + 1, ifAbsent: () => 1);
    }
    return Wrap(
      spacing: 8,
      runSpacing: 6,
      children: [
        for (final type in [_OrderTab.dineIn, _OrderTab.delivery, _OrderTab.pickup])
          if (counts.containsKey(type))
            _Chip(
              '${type.label.tr} · ${counts[type]}',
              color: type.accent(context),
              icon: type.icon,
            ),
      ],
    );
  }
}

enum _OrderAction { edit, cancel }

class _OrderCard extends StatelessWidget {
  const _OrderCard({super.key, required this.order, required this.controller});

  final OrderModel order;
  final OrdersController controller;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return Obx(() {
      final status = order.status.value;
      final isHeld = status == OrderStatus.draft;
      final accent = isHeld
          ? colors.subtext
          : _OrderTab.serviceType(order).accent(context);
      final time = MaterialLocalizations.of(
        context,
      ).formatTimeOfDay(TimeOfDay.fromDateTime(order.createdAt));
      final canEdit = _canEdit(status);
      final canPay = _canPay(status);
      bool actionsLoading() =>
          controller.isLoading.value ||
          (status == OrderStatus.paid && controller.isLoadingPaidOrders.value) ||
          controller.loadingOrderDetailsIds.contains(order.id) ||
          controller.loadingOrderDetailsIds.contains(order.invNo);
      final busy = actionsLoading();
      return Material(
        color: isHeld
            ? Color.alphaBlend(accent.withValues(alpha: .18), colors.card)
            : colors.card,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(
            color: accent.withValues(alpha: isHeld ? .85 : .42),
            width: isHeld ? 2 : 1,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            InkWell(
              onTap: () => _openDetails(context, controller, order),
              child: Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(14, 12, 8, 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            _identifier(order),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: accent,
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Icon(
                          Icons.chevron_right,
                          textDirection: Directionality.of(context),
                          size: 19,
                          color: colors.subtext,
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      _invoice(order),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: colors.subtext, fontSize: 13),
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 5,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        _Chip(_tokenLabel(order), color: accent),
                        _Status(status),
                      ],
                    ),
                    Wrap(
                      spacing: 8,
                        runSpacing: 5,
                        crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          time,
                          style: TextStyle(color: colors.subtext, fontSize: 12),
                        ),
                        if (canEdit) _Age(controller: controller, order: order),
                        if (order.isUnsynced)
                          _Chip('pending_sync'.tr, color: _warning(context)),
                      ],
                    )
                  ],
                ),
              ),
            ),
            Divider(height: 1, color: colors.border),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 5, 6, 5),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      order.finalTotal.toStringAsFixed(2),
                      style: TextStyle(
                        color: colors.text,
                        fontWeight: FontWeight.w700,
                        fontSize: 17,
                      ),
                    ),
                  ),
                  if (!busy && Get.isRegistered<PrinterController>())
                    PrintIssueBadge(orderId: order.id, compact: true),
                  if (!busy && canPay)
                    FilledButton(
                      style: _primaryStyle(context, accent),
                      onPressed: () {
                        if (!actionsLoading()) controller.goToCashier(order);
                      },
                      child: Text('pay'.tr),
                    ),
                  if (!busy && canEdit)
                    PopupMenuButton<_OrderAction>(
                      tooltip: 'orders_actions'.tr,
                      onSelected: (action) {
                        if (actionsLoading()) return;
                        switch (action) {
                          case _OrderAction.edit:
                            controller.editOrder(order);
                          case _OrderAction.cancel:
                            controller.cancelOrder(order);
                        }
                      },
                      itemBuilder: (context) => [
                        PopupMenuItem(
                          value: _OrderAction.edit,
                          child: Text('edit'.tr),
                        ),
                        PopupMenuItem(
                          value: _OrderAction.cancel,
                          child: Text('cancel_order'.tr),
                        ),
                      ],
                    ),
                ],
              ),
            ),
          ],
        ),
      );
    });
  }
}

void _openDetails(
  BuildContext context,
  OrdersController controller,
  OrderModel order,
) {
  FocusScope.of(context).unfocus();
  controller.fetchOrderDetails(order);
  final compact = MediaQuery.sizeOf(context).width < 680;
  final details = _OrderDetails(controller: controller, order: order);
  if (compact) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      backgroundColor: AppColors.of(context).card,
      builder: (_) => FractionallySizedBox(heightFactor: .86, child: details),
    );
  } else {
    showDialog<void>(
      context: context,
      builder: (context) => Dialog(
        backgroundColor: AppColors.of(context).card,
        surfaceTintColor: Colors.transparent,
        clipBehavior: Clip.antiAlias,
        constraints: const BoxConstraints(maxWidth: 640),
        child: details,
      ),
    );
  }
}

class _OrderDetails extends StatelessWidget {
  const _OrderDetails({required this.controller, required this.order});

  final OrdersController controller;
  final OrderModel order;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final dashboard = Get.find<DashboardController>();
    return Obx(() {
      final current = controller.resolveOrder(order);
      final state = controller.detailsState(order);
      final status = current.status.value;
      bool actionsReady() =>
          !controller.isLoading.value &&
          (status != OrderStatus.paid || !controller.isLoadingPaidOrders.value) &&
          controller.detailsState(order) == OrderDetailsState.loaded;
      final showActions = actionsReady();
      final type = _OrderTab.forOrder(current);
      final accent = type.accent(context);
      final vatDisabled = dashboard.vatType.value == 1;
      final canPay = _canPay(status);
      return SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(16, 10, 6, 9),
              child: Row(
                children: [
                  Expanded(
                    child: Semantics(
                      header: true,
                      child: Text(
                        'order_details'.tr,
                        style: TextStyle(
                          color: colors.text,
                          fontSize: 20,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: MaterialLocalizations.of(
                      context,
                    ).closeButtonTooltip,
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),
            Divider(height: 1, color: colors.border),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      _invoice(current),
                      style: TextStyle(
                        color: colors.text,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      [
                        _identifier(current),
                        if (current.sales_odr_order_type == OrderType.dineIn.id &&
                            current.chairNumber > 0)
                          '${'chair'.tr} ${current.chairNumber}',
                      ].join(' · '),
                      style: TextStyle(color: colors.subtext),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        type.badge(context),
                        _Chip(_tokenLabel(current), color: accent),
                        if (status != OrderStatus.paid) _Status(status),
                        if (_canEdit(status))
                          _Age(controller: controller, order: current),
                        if (current.isUnsynced)
                          _Chip('pending_sync'.tr, color: _warning(context)),
                        if (Get.isRegistered<PrinterController>())
                          PrintIssueBadge(orderId: current.id),
                      ],
                    ),
                    if (showActions)
                      Wrap(
                        spacing: 4,
                        children: [
                          ..._printButtons(context, current),
                          if (_canEdit(status)) ...[
                            IconButton(
                              tooltip: 'edit'.tr,
                              icon: const Icon(Icons.edit_outlined),
                              onPressed: () {
                                if (!actionsReady()) return;
                                Navigator.of(context).pop();
                                controller.editOrder(current);
                              },
                            ),
                            IconButton(
                              tooltip: 'cancel_order'.tr,
                              color: Theme.of(context).colorScheme.error,
                              icon: const Icon(Icons.delete_outline),
                              onPressed: () {
                                if (!actionsReady()) return;
                                Navigator.of(context).pop();
                                controller.cancelOrder(current);
                              },
                            ),
                          ],
                        ],
                      ),
                    Divider(color: colors.border),
                    if (state == OrderDetailsState.loading)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        child: ContentRowsShimmer(label: 'please_wait'.tr, rows: 2),
                      )
                    else if (state == OrderDetailsState.failed)
                      Column(
                        children: [
                          Text(
                            'load_items_error'.tr,
                            textAlign: TextAlign.center,
                            style: TextStyle(color: colors.text),
                          ),
                          TextButton.icon(
                            onPressed: () =>
                                controller.fetchOrderDetails(current),
                            icon: const Icon(Icons.refresh),
                            label: Text('retry'.tr),
                          ),
                        ],
                      )
                    else ...[
                      for (final item in current.items) _DetailLine(item),
                      const SizedBox(height: 12),
                      _Totals(order: current, vatDisabled: vatDisabled),
                    ],
                  ],
                ),
              ),
            ),
            if (canPay && showActions)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                child: FilledButton(
                  style: _primaryStyle(context, accent),
                  onPressed: () {
                    if (!actionsReady()) return;
                    Navigator.of(context).pop();
                    controller.goToCashier(current);
                  },
                  child: Text('settle_order'.tr),
                ),
              ),
          ],
        ),
      );
    });
  }

  List<Widget> _printButtons(BuildContext context, OrderModel current) {
    if (current.items.isEmpty) return const [];
    if (kDebugMode) {
      final paid = current.status.value == OrderStatus.paid;
      return [
        if (!paid &&
            (current.sales_odr_pos_status == 1 || current.sales_odr_pos_status == 2))
          OutlinedButton.icon(
            icon: const Icon(Icons.receipt_outlined, size: 18),
            label: Text('orders_kot_preview'.tr),
            onPressed: () => _openPrintPreview(
              context,
              current,
              'orders_kot_preview'.tr,
              kitchen: true,
            ),
          ),
        OutlinedButton.icon(
          icon: const Icon(Icons.receipt_long_outlined, size: 18),
          label: Text((paid ? 'orders_receipt_preview' : 'orders_bill_preview').tr),
          onPressed: () => _openPrintPreview(
            context,
            current,
            (paid ? 'orders_receipt_preview' : 'orders_bill_preview').tr,
            kitchen: false,
          ),
        ),
      ];
    }

    final printing =
        controller.printingOrderIds.contains(current.id) ||
        (current.invNo.isNotEmpty &&
            controller.printingOrderIds.contains(current.invNo));
    if (printing) {
      return const [
        Padding(
          padding: EdgeInsets.all(14),
          child: SizedBox.square(
            dimension: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      ];
    }
    Widget action(IconData icon, String label, {bool bill = false}) =>
        IconButton(
          tooltip: label.tr,
          icon: Icon(icon, color: posNavigationAccent(context)),
          onPressed: () => controller.handlePrint(current, isBill: bill),
        );
    if (current.status.value == OrderStatus.paid) {
      return [action(Icons.receipt_long_outlined, 'print_receipt')];
    }
    if (current.sales_odr_pos_status == 1 ||
        current.sales_odr_pos_status == 2) {
      return [
        action(Icons.print_outlined, 'print_kot'),
        action(Icons.receipt_long_outlined, 'print_bill', bill: true),
      ];
    }
    return const [];
  }
}

void _openPrintPreview(
  BuildContext context,
  OrderModel order,
  String title, {
  required bool kitchen,
}) {
  final controller = Get.find<OrdersController>();
  final current = controller.resolveOrder(order);
  if (controller.isLoading.value ||
      (current.status.value == OrderStatus.paid &&
          controller.isLoadingPaidOrders.value) ||
      controller.detailsState(current) != OrderDetailsState.loaded ||
      current.items.isEmpty) {
    return;
  }
  final colors = AppColors.of(context);
  final preview = Get.find<PrinterController>()
      .buildOrderPrintPreview(current, kitchen: kitchen)
      .then((pages) => [
        for (final page in pages)
          (
            station: page.station,
            ticket: EscPosTicket(
              paperWidth: page.width,
              bytes: page.bytes,
              qrPlaceholder: 'orders_preview_qr_hidden'.tr,
            ),
          ),
      ]);

  showDialog<void>(
    context: context,
    builder: (context) => Dialog(
      key: const ValueKey('order-print-preview'),
      insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 20),
      constraints: const BoxConstraints(maxWidth: 480),
      backgroundColor: colors.card,
      surfaceTintColor: Colors.transparent,
      child: SizedBox(
        width: 480,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
              child: Semantics(
                header: true,
                child: Text(title, style: Theme.of(context).textTheme.titleLarge),
              ),
            ),
            Divider(height: 1, color: colors.border),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      'orders_preview_debug_notice'.tr,
                      style: TextStyle(color: colors.subtext, fontSize: 13),
                    ),
                    const SizedBox(height: 12),
                    FutureBuilder(
                      future: preview,
                      builder: (context, snapshot) {
                        final pages = snapshot.data;
                        if (snapshot.hasError || (pages != null && pages.isEmpty)) {
                          return Text('orders_preview_unavailable'.tr);
                        }
                        if (pages == null) {
                          return ContentRowsShimmer(label: 'please_wait'.tr, rows: 2);
                        }
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            for (final page in pages) ...[
                              if (page.station case final station?)
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 6),
                                  child: Text(
                                    station.isEmpty ? 'orders_preview_unassigned'.tr : station,
                                    style: TextStyle(color: colors.text, fontWeight: FontWeight.w600),
                                  ),
                                ),
                              page.ticket,
                              if (page != pages.last) const SizedBox(height: 14),
                            ],
                          ],
                        );
                      },
                    ),
                  ],
                ),
              ),
            ),
            Divider(height: 1, color: colors.border),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              child: Align(
                alignment: AlignmentDirectional.centerEnd,
                child: TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: Text(MaterialLocalizations.of(context).closeButtonLabel),
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class _DetailLine extends StatelessWidget {
  const _DetailLine(this.item);

  final OrderItem item;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final amount = item.priceAtOrder * item.quantity;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _Chip('${item.quantity}×', color: posNavigationAccent(context)),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.product.name,
                  style: TextStyle(
                    color: colors.text,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                Text(
                  'orders_unit_price'.trParams({
                    'amount': item.priceAtOrder.toStringAsFixed(2),
                  }),
                  style: TextStyle(color: colors.subtext),
                ),
                if (item.notes.trim().isNotEmpty)
                  Text(
                    '${'note'.tr} · ${item.notes}',
                    style: TextStyle(color: colors.subtext, fontSize: 12),
                  ),
                for (final addon in item.selectedAddons)
                  if (addon.quantity.value > 0)
                    Text(
                      '+ ${addon.name} ×${addon.quantity.value} · ${(addon.price * addon.quantity.value).toStringAsFixed(2)}',
                      style: TextStyle(color: colors.subtext, fontSize: 12),
                    ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              amount.toStringAsFixed(2),
              textAlign: TextAlign.end,
              style: TextStyle(color: colors.text, fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
    );
  }
}

class _Totals extends StatelessWidget {
  const _Totals({required this.order, required this.vatDisabled});

  final OrderModel order;
  final bool vatDisabled;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    var subtotal = 0.0;
    for (final item in order.items) {
      subtotal += item.priceAtOrder * item.quantity;
      for (final addon in item.selectedAddons) {
        subtotal += addon.price * addon.quantity.value;
      }
    }
    final rows = [
      ('subtotal', subtotal),
      if (order.discount > 0) ('discount', -order.discount),
      if (AppState.cmpTaxType == 1) ...[
        if (!vatDisabled || order.totalTax > 0) ('tax', order.totalTax),
      ] else if (!vatDisabled) ...[
        ('sgst', order.totalTax / 2),
        ('cgst', order.totalTax / 2),
      ],
      if (order.roundOff != 0) ('round_off', order.roundOff),
    ];
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.textField,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          children: [
            for (final (label, amount) in rows) _row(context, label, amount),
            Divider(height: 14, color: colors.border),
            _row(context, 'total_amount', order.finalTotal, total: true),
          ],
        ),
      ),
    );
  }

  Widget _row(
    BuildContext context,
    String label,
    double amount, {
    bool total = false,
  }) {
    final colors = AppColors.of(context);
    final style = TextStyle(
      color: total ? colors.text : colors.subtext,
      fontWeight: total ? FontWeight.w700 : FontWeight.w500,
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Expanded(child: Text(label.tr, style: style)),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              amount.toStringAsFixed(2),
              textAlign: TextAlign.end,
              style: style.copyWith(
                color: total ? posNavigationAccent(context) : colors.text,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Age extends StatelessWidget {
  const _Age({required this.controller, required this.order});

  final OrdersController controller;
  final OrderModel order;

  @override
  Widget build(BuildContext context) {
    return Obx(
      () => Tooltip(
        message: 'orders_elapsed'.tr,
        child: _Chip(
          controller.getElapsedTime(order.createdAt),
          color: order.status.value == OrderStatus.draft
              ? AppColors.of(context).subtext
              : _warning(context),
          icon: Icons.timer_outlined,
        ),
      ),
    );
  }
}

class _Status extends StatelessWidget {
  const _Status(this.status);

  final OrderStatus status;

  @override
  Widget build(BuildContext context) {
    final color = switch (status) {
      OrderStatus.cancelled => Theme.of(context).colorScheme.error,
      OrderStatus.pending => _warning(context),
      OrderStatus.draft => AppColors.of(context).subtext,
      OrderStatus.paid => _OrderTab.paid.accent(context),
      _ => posNavigationAccent(context),
    };
    final isHeld = status == OrderStatus.draft;
    return _Chip(
      isHeld ? 'on_hold'.tr : status.name.tr,
      color: color,
      icon: isHeld ? Icons.pause_circle_outline : null,
      filled: isHeld,
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip(this.label, {required this.color, this.icon, this.filled = false});

  final String label;
  final Color color;
  final IconData? icon;
  final bool filled;

  @override
  Widget build(BuildContext context) {
    final foreground = filled ? AppColors.of(context).card : color;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: filled ? color : color.withValues(alpha: .12),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
        child: Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 4,
          children: [
            if (icon != null) Icon(icon, size: 13, color: foreground),
            Text(
              label,
              style: TextStyle(
                color: foreground,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

bool _canEdit(OrderStatus status) =>
    status != OrderStatus.paid && status != OrderStatus.cancelled;
bool _canPay(OrderStatus status) =>
    !AppState.isCaptain && _canEdit(status) && status != OrderStatus.draft;
String _invoice(OrderModel order) =>
    order.displayInvNo.isEmpty ? order.id : order.displayInvNo;
String? _token(OrderModel order) => OrderModel.validToken(order.tokenNo);

String _tokenLabel(OrderModel order) =>
    'orders_token'.trParams({'token': _token(order) ?? '—'});

String _identifier(OrderModel order) {
  if (order.status.value != OrderStatus.paid) {
    final captain = order.captainName?.trim() ?? '';
    if (order.sales_odr_order_type != OrderType.dineIn.id && captain.isNotEmpty) {
      return captain;
    }
    if (order.tableName.trim().isNotEmpty) return order.tableName.trim();
  }
  return OrderType.values
      .firstWhere(
        (type) => type.id == order.sales_odr_order_type,
        orElse: () => OrderType.dineIn,
      )
      .displayName;
}

Color _warning(BuildContext context) => AppColors.of(context).isDark
    ? const Color(0xFFF0C17D)
    : const Color(0xFF81510D);

ButtonStyle _primaryStyle(BuildContext context, Color accent) =>
    FilledButton.styleFrom(
  minimumSize: const Size(0, 44),
  backgroundColor: accent,
  foregroundColor: AppColors.of(context).isDark
      ? AppTheme.darkBg
      : Colors.white,
  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
);
