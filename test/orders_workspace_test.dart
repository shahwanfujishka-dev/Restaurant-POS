import 'dart:async';
import 'dart:io';
import 'dart:ui' show PointerDeviceKind;

import 'package:esc_pos_utils_plus/esc_pos_utils_plus.dart' show CapabilityProfile;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:get_storage/get_storage.dart';
import 'package:restaurant_pos/app/data/models/order_model.dart';
import 'package:restaurant_pos/app/data/translations/app_translations.dart';
import 'package:restaurant_pos/app/modules/home/controller/dashboard_controller.dart';
import 'package:restaurant_pos/app/modules/home/controller/order_controller.dart';
import 'package:restaurant_pos/app/modules/home/controller/printer_controller.dart';
import 'package:restaurant_pos/app/modules/home/views/dashoard/models/dashboard_models.dart';
import 'package:restaurant_pos/app/modules/home/views/orders/orders_page.dart';
import 'package:restaurant_pos/app/modules/home/views/orders/widgets/esc_pos_ticket.dart';
import 'package:restaurant_pos/app/theme/app_theme.dart';

class _Orders extends GetxController implements OrdersController {
  final _active = <OrderModel>[_order('1', 'BR-100', 0), _order('2', 'BR-200', 1)].obs;
  final _paid = <OrderModel>[_order('3', 'BR-300', 0, status: OrderStatus.paid)].obs;
  @override
  final soldOrders = <OrderModel>[
    _order('4', 'BR-400', 0, status: OrderStatus.paid, created: DateTime.now()),
    _order('5', 'BR-500', 0, status: OrderStatus.paid,
        created: DateTime.now().subtract(const Duration(days: 15))),
  ].obs;
  final detailState = OrderDetailsState.loaded.obs;
  final clock = '03:10'.obs;
  String? paidId;
  int detailRequests = 0;

  @override
  final isLoading = false.obs;
  @override
  final isLoadingPaidOrders = false.obs;
  @override
  final loadingOrderDetailsIds = <String>{}.obs;
  @override
  final printingOrderIds = <String>{}.obs;
  @override
  final selectedSoldDate = DateTime(2026, 10, 5).obs;

  @override
  List<OrderModel> get dineInOrders => _active.where((order) => order.sales_odr_order_type == 0).toList();
  @override
  List<OrderModel> get deliveryOrders => _active.where((order) => order.sales_odr_order_type == 1).toList();
  @override
  List<OrderModel> get pickupOrders => _active.where((order) => order.sales_odr_order_type == 2).toList();
  @override
  List<OrderModel> get paidOrders => _history.value ? [soldOrders.first] : _paid.toList();
  final _history = false.obs;
  @override
  final hasMorePaid = false.obs;
  int pageRequests = 0;
  @override
  Future<void> loadMorePaid() async {
    if (!hasMorePaid.value) return;
    pageRequests++;
    hasMorePaid.value = false;
    _paid.add(_order('901', 'BR-901', 0, status: OrderStatus.paid));
  }
  @override
  Future<void> filterPaid({required bool history, required String query}) async {
    _history.value = history;
  }

  @override
  String getElapsedTime(DateTime createdAt) => clock.value;
  @override
  OrderDetailsState detailsState(OrderModel ref) => detailState.value;
  @override
  OrderModel resolveOrder(OrderModel ref) => ref;
  @override
  Future<void> fetchOrderDetails(OrderModel order) async {
    detailRequests++;
  }
  @override
  Future<void> goToCashier(OrderModel order) async => paidId = order.id;
  @override
  Future<void> fetchOrdersSafely() async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);

  static OrderModel _order(String id, String invoice, int type, {OrderStatus status = OrderStatus.pending, DateTime? created}) {
    final date = created ?? DateTime(2026, 10, 5, 13);
    return OrderModel(
      id: id,
      invNo: id,
      branchInv: invoice,
      tableId: 't$id',
      tableName: 'Table $id',
      chairNumber: 1,
      sales_odr_pos_status: 1,
      items: [
        OrderItem(
          product: FoodItemModel(id: 'rice', name: 'Rice bowl', categoryId: '', price: 15, prd_tax: 0, image: '', unitDisplay: ''),
          unit: ProductUnit(unitId: 1, unitName: 'Each', unitDisplay: 'Each', rate: 15, unitBaseQty: 1, existAddOns: []),
          quantity: 2,
          priceAtOrder: 15,
          tokenPrinterId: 1,
        ),
      ],
      status: status,
      createdAt: date,
      orderTime: date,
      totalAmount: 30,
      totalTax: 0,
      sales_odr_order_type: type,
    );
  }
}

class _Dashboard extends GetxController implements DashboardController {
  @override
  final vatType = 0.obs;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Printer extends PrinterController {
  @override
  // Preview tests use the real formatters without starting printer discovery.
  // ignore: must_call_super
  void onInit() {}
}

void main() {
  test('order tokens use cloud and local fields without losing leading zeros', () {
    expect(OrderModel.tokenFrom({'sales_odr_token_no': 92}), '92');
    expect(OrderModel.tokenFrom({'sales_odr_token': ' 007 '}), '007');
    expect(OrderModel.tokenFrom({
      'sales_odr_token_no': 0,
      'sales_odr_token': 'null',
      'token_no': 'o-4',
    }), 'o-4');
    expect(OrderModel.tokenFrom({'token_no': ' '}), isNull);
  });

  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final dir = await Directory.systemTemp.createTemp('pos_orders_view_');
    messenger.setMockMethodCallHandler(channel, (_) async => dir.path);
    await GetStorage.init();
    await CapabilityProfile.ensureProfileLoaded();
    addTearDown(() async {
      messenger.setMockMethodCallHandler(channel, null);
      await dir.delete(recursive: true);
    });
  });

  testWidgets('receipt reset and dot feed preserve item spacing', (tester) async {
    Future<double> spacing(int dots) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 404, // 384 printer dots plus the preview padding.
            child: EscPosTicket(
              paperWidth: 384,
              qrPlaceholder: '',
              bytes: [
                0x1B, 0x40,
                ...'Rice'.codeUnits, 0x0A,
                0x1B, 0x4A, dots,
                ...'Tea'.codeUnits, 0x0A,
              ],
            ),
          ),
        ),
      ));
      return tester.getTopLeft(find.text('Tea')).dy -
          tester.getTopLeft(find.text('Rice')).dy;
    }

    final baseline = await spacing(0);
    expect(await spacing(4), closeTo(baseline + 4, 0.01));
  });

  testWidgets('ticket preview renders a raster strip and hides the payment payload', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: EscPosTicket(
            paperWidth: 384,
            qrPlaceholder: 'Payment QR hidden',
            bytes: const [
              0x1D, 0x76, 0x30, 0, 1, 0, 1, 0, 0x80, // One raster byte.
              0x1D, 0x28, 0x6B, 4, 0, 0x31, 0x50, 0x30, 0x58, // Store QR data.
              0x1D, 0x28, 0x6B, 3, 0, 0x31, 0x51, 0x30, // Print QR.
            ],
          ),
        ),
      ),
    );

    final ticket = find.byType(EscPosTicket);
    expect(
      find.descendant(
        of: ticket,
        matching: find.byWidgetPredicate((widget) => widget is CustomPaint && widget.painter != null),
      ),
      findsOneWidget,
    );
    expect(find.text('Payment QR hidden'), findsOneWidget);
    expect(find.text('X'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  test('kitchen tickets keep each item note and receipts omit notes', () async {
    final original = _Orders._order('1', 'BR-100', 0);
    final item = original.items.single;
    const notes = ['No salt', 'Extra spicy', 'Sauce aside'];
    final order = original.copyWith(
      items: [
        for (final note in notes)
          OrderItem(
            product: item.product,
            unit: item.unit,
            quantity: 1,
            priceAtOrder: item.priceAtOrder,
            notes: note,
          ),
      ],
    );
    final printer = _Printer();
    final kitchen = await printer.buildOrderPrintPreview(order, kitchen: true);
    final receipt = await printer.buildOrderPrintPreview(order, kitchen: false);
    final kitchenText = String.fromCharCodes(kitchen.single.bytes);
    final receiptText = String.fromCharCodes(receipt.single.bytes);

    for (final note in notes) {
      expect(kitchenText, contains('NOTE: $note'));
      expect(receiptText, isNot(contains(note)));
    }
    expect('Rice bowl'.allMatches(receiptText), hasLength(1));
    expect(receiptText, contains('We truly appreciate your visit.'));
    expect(kitchenText, contains('*** Kitchen Copy ***'));

    const feedAndCut = [0x1B, 0x64, 5, 0x1D, 0x56, 0x00];
    for (final bytes in [receipt.single.bytes, kitchen.single.bytes]) {
      expect(bytes.sublist(bytes.length - feedAndCut.length), feedAndCut);
    }
  });

  test('receipts print the customer tax ID only when present', () async {
    final storage = GetStorage();
    final previous = storage.read('cmp_tax_type');
    addTearDown(() => previous == null
        ? storage.remove('cmp_tax_type')
        : storage.write('cmp_tax_type', previous));

    final printer = _Printer();
    final order = _Orders._order('1', 'BR-100', 0, status: OrderStatus.paid);
    Future<String> receipt(OrderModel source) async {
      final preview = await printer.buildOrderPrintPreview(source, kitchen: false);
      return String.fromCharCodes(preview.single.bytes);
    }

    Matcher alignedTaxId(String label, String id) =>
        matches(RegExp('$label[^\\n]*\\x1b\\x24[^\\n]*$id'));

    await storage.write('cmp_tax_type', 1);
    expect(await receipt(order), isNot(contains('Customer VAT')));
    expect(
      await receipt(order.copyWith(customerTaxId: ' 123456789012345 ')),
      alignedTaxId('Customer VAT', '123456789012345'),
    );

    await storage.write('cmp_tax_type', 2);
    expect(await receipt(order.copyWith(customerTaxId: ' ')),
        isNot(contains('Customer GSTIN')));
    expect(
      await receipt(order.copyWith(customerTaxId: '29ABCDE1234F1Z5')),
      alignedTaxId('Customer GSTIN', '29ABCDE1234F1Z5'),
    );
  });

  test('receipts and kitchen tickets rasterize only unsupported text rows', () async {
    final original = _Orders._order('1', 'BR-100', 0);
    final item = original.items.single;
    final order = original.copyWith(
      items: [
        item,
        OrderItem(
          product: FoodItemModel(
            id: 'tea',
            name: 'ചായ',
            categoryId: '',
            price: 15,
            prd_tax: 0,
            image: '',
            unitDisplay: '',
          ),
          unit: item.unit,
          quantity: 1,
          priceAtOrder: 15,
          tokenPrinterId: item.tokenPrinterId,
        ),
      ],
    );
    final printer = _Printer();
    const rasterCommand = '\x1d\x76\x30\x00';
    for (final kitchen in [false, true]) {
      final ascii = await printer.buildOrderPrintPreview(original, kitchen: kitchen);
      final mixed = await printer.buildOrderPrintPreview(order, kitchen: kitchen);
      final asciiText = String.fromCharCodes(ascii.single.bytes);
      final mixedText = String.fromCharCodes(mixed.single.bytes);

      expect(asciiText, contains('Rice bowl'));
      expect(mixedText, contains('Rice bowl'));
      // Receipts use bitmap rules even for ASCII. Adjacent GS v 0 bands
      // form one logical image on printers with small receive buffers.
      List<int> imageHeights(String text) {
        final heights = <int>[];
        var end = 0;
        while (true) {
          final start = text.indexOf(rasterCommand, end);
          if (start < 0) return heights;
          int word(int i) => text.codeUnitAt(i) + 256 * text.codeUnitAt(i + 1);
          final width = word(start + 4);
          final height = word(start + 6);
          expect(width, greaterThan(0));
          expect(height, greaterThan(0));
          if (start == end && heights.isNotEmpty) {
            heights.last += height;
          } else {
            heights.add(height);
          }
          end = start + 8 + width * height;
          expect(end, lessThanOrEqualTo(text.length));
        }
      }

      final rules = imageHeights(asciiText);
      if (kitchen) {
        expect(rules, isEmpty);
      } else {
        expect(rules, isNotEmpty);
        expect(rules, everyElement(lessThan(12)));
      }
      final images = imageHeights(mixedText);
      expect(images.where((height) => height < 12), orderedEquals(rules));
      expect(images.where((height) => height >= 12), hasLength(1));
    }
  });

  testWidgets('unassigned token does not block the assigned kitchen printers', (
    tester,
  ) async {
    addTearDown(Get.reset);
    await tester.pumpWidget(const GetMaterialApp(home: Scaffold()));

    final printer = _Printer();
    final original = _Orders._order('1', 'BR-100', 0);
    final order = original.copyWith(
      items: [
        for (final token in [1, 2, 3])
          OrderItem(
            product: FoodItemModel(
              id: '$token',
              name: 'Dish $token',
              categoryId: '',
              price: 15,
              prd_tax: 0,
              image: '',
              unitDisplay: '',
            ),
            unit: original.items.single.unit,
            quantity: 1,
            priceAtOrder: 15,
            tokenPrinterId: token,
          ),
      ],
    );
    printer.tokenPrinterAssignments.addAll([
      for (final token in [1, 2])
        TokenPrinterAssignment(
          tokenPrinterId: token,
          address: 'station-$token',
          name: 'Kitchen $token',
          type: 'wifi',
        ),
    ]);

    await tester.runAsync(() async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final tickets = <Future<String>>[];
      final listener = server.listen((socket) {
        tickets.add(socket.fold<List<int>>(
          [],
          (bytes, chunk) => bytes..addAll(chunk),
        ).then(String.fromCharCodes).whenComplete(socket.destroy));
      });
      final destinations = <String>[];
      final socketZone = Zone.current;
      try {
        await IOOverrides.runZoned(
          () async {
            expect(await printer.printKOT(order, checkConnections: true), isTrue);
            expect(destinations, ['station-1', 'station-2']);
            destinations.clear();

            expect(await printer.printKOT(order), isTrue);
            expect(destinations, unorderedEquals(['station-1', 'station-2']));
            expect(printer.printIssues[order.id]?.single.target, 'Dish 3 (token 3)');
          },
          socketConnect: (host, port, {sourceAddress, sourcePort = 0, timeout}) {
            destinations.add(host as String);
            return socketZone.run(
              () => Socket.connect(server.address, server.port, timeout: timeout),
            );
          },
        );
        final received = (await Future.wait(tickets)).where((ticket) => ticket.isNotEmpty);
        expect(received, hasLength(2));
        expect(received.where((ticket) => ticket.contains('Dish 1')), hasLength(1));
        expect(received.where((ticket) => ticket.contains('Dish 2')), hasLength(1));
        expect(received.any((ticket) => ticket.contains('Dish 3')), isFalse);
      } finally {
        await listener.cancel();
        await server.close();
      }
    });
    await tester.pumpAndSettle(const Duration(seconds: 7));
  });

  testWidgets('held delivery shows its status without payment actions', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(Get.reset);
    Get.put<DashboardController>(_Dashboard());
    final orders = Get.put<OrdersController>(_Orders()) as _Orders;
    orders._active.assignAll([
      _Orders._order('1', 'BR-100', 1, status: OrderStatus.draft).copyWith(
        tableName: 'Cash Customer',
        customerName: 'Cash Customer',
        captainName: 'Captain Raj',
        tokenNo: '92',
      ),
    ]);

    await tester.pumpWidget(GetMaterialApp(
      theme: AppTheme.lightTheme,
      translations: AppTranslations(),
      locale: const Locale('en', 'US'),
      home: const Scaffold(body: OrdersPage()),
    ));
    await tester.tap(find.text('Delivery'));
    await tester.pumpAndSettle();

    expect(find.text('Captain Raj'), findsOneWidget);
    expect(find.text('Token #92'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '92');
    await tester.pumpAndSettle();
    expect(find.text('BR-100'), findsOneWidget);
    expect(find.text('On hold'), findsOneWidget);
    expect(find.byIcon(Icons.pause_circle_outline), findsOneWidget);
    expect(find.text('PAY'), findsNothing);

    await tester.tap(find.text('BR-100'));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsOneWidget);
    expect(find.text('Rice bowl'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(BottomSheet),
        matching: find.text('Token #92'),
      ),
      findsOneWidget,
    );
    expect(find.text('SETTLE ORDER'), findsNothing);

    orders._active.single.status.value = OrderStatus.pending;
    await tester.pumpAndSettle();
    expect(find.text('SETTLE ORDER'), findsOneWidget);
  });

  for (final (size, textScale) in [
    (const Size(1280, 800), 1.0),
    (const Size(820, 640), 1.0),
    (const Size(320, 568), 2.0),
  ]) {
    testWidgets('orders and details fit $size at ${textScale}x text', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(Get.reset);
      final orders = _Orders();
      Get.put<OrdersController>(orders);
      Get.put<DashboardController>(_Dashboard());
      final printer = Get.put<PrinterController>(_Printer());
      // Render the shared receipt rule on the real engine clock. The preview
      // then uses the printer's cached strip under the widget test clock.
      await tester.runAsync(() => printer.buildOrderPrintPreview(
        orders._active.first, kitchen: false,
      ));
      printer.tokenPrinterAssignments.add(
        TokenPrinterAssignment(
          tokenPrinterId: 1,
          address: '192.0.2.1',
          name: 'Kitchen station',
          type: 'wifi',
        ),
      );

      await tester.pumpWidget(
        GetMaterialApp(
          theme: AppTheme.lightTheme,
          darkTheme: AppTheme.darkTheme,
          themeMode: size.width > 680 ? ThemeMode.dark : ThemeMode.light,
          translations: AppTranslations(),
          locale: const Locale('en', 'US'),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
          home: const Scaffold(body: OrdersPage()),
        ),
      );

      if (size.width == 1280) {
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: tester.getCenter(find.text('Dine In')));
        await tester.pumpAndSettle(const Duration(seconds: 1));
        tester.view.physicalSize = const Size(393, 599);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await mouse.removePointer();
        tester.view.physicalSize = size;
        await tester.pumpAndSettle();
      }

      if (size.width == 820) {
        orders._active.addAll([
          _Orders._order('4', 'BR-400', 0),
          _Orders._order('5', 'BR-500', 0),
        ]);
        await tester.pumpAndSettle();
        final first = tester.getTopLeft(find.byKey(const ValueKey('1')));
        final second = tester.getTopLeft(find.byKey(const ValueKey('4')));
        final third = tester.getTopLeft(find.byKey(const ValueKey('5')));
        expect(second.dy, first.dy);
        expect(third.dy, first.dy);
        expect(second.dx, greaterThan(first.dx));
        expect(third.dx, greaterThan(second.dx));
      }

      await tester.enterText(find.byType(TextField), 'missing');
      await tester.pumpAndSettle();
      expect(find.text('BR-100'), findsNothing);
      final clear = find.widgetWithIcon(IconButton, Icons.close);
      await tester.tap(clear);
      await tester.pumpAndSettle();

      final orderActions = find.byTooltip('Order actions');
      orders.isLoading.value = true;
      await tester.pump();
      expect(orderActions, findsNothing);
      expect(find.text('PAY'), findsNothing);
      orders.isLoading.value = false;
      await tester.pump();
      expect(orderActions, findsWidgets);

      orders.detailState.value = OrderDetailsState.loading;
      await tester.tap(find.text('BR-100'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byIcon(Icons.edit_outlined), findsNothing);
      expect(find.text('Bill preview'), findsNothing);
      expect(find.text('SETTLE ORDER'), findsNothing);
      orders.detailState.value = OrderDetailsState.failed;
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), size.width > 680 ? findsOneWidget : findsNothing);
      expect(find.text('Order Details'), findsOneWidget);
      expect(find.text('Could not load order items.'), findsOneWidget);
      expect(find.text('SETTLE ORDER'), findsNothing);
      final retry = find.text('Retry');
      await tester.ensureVisible(retry);
      await tester.tap(retry);
      expect(orders.detailRequests, 2);
      orders.detailState.value = OrderDetailsState.loaded;
      await tester.pumpAndSettle();
      expect(find.text('Rice bowl'), findsOneWidget);
      expect(tester.takeException(), isNull);
      expect(find.byTooltip('Print Bill'), findsNothing);
      expect(find.byTooltip('Print KOT'), findsNothing);
      if (size.width >= 820) {
        await tester.tap(find.text('KOT preview'));
        await tester.pumpAndSettle();
        final kot = find.byKey(const ValueKey('order-print-preview'));
        expect(find.descendant(of: kot, matching: find.text('KITCHEN ORDER')), findsOneWidget);
        expect(find.descendant(of: kot, matching: find.text('Kitchen station')), findsOneWidget);
        await tester.tap(find.descendant(of: kot, matching: find.byType(TextButton)));
        await tester.pumpAndSettle();
      }
      final preview = find.text('Bill preview');
      await tester.ensureVisible(preview);
      await tester.tap(preview);
      await tester.pumpAndSettle();
      final bill = find.byKey(const ValueKey('order-print-preview'));
      expect(
        find.descendant(of: bill, matching: find.text('NET TOTAL')),
        findsOneWidget,
      );
      expect(
        find.text('Debug preview. Nothing will be sent to a printer.'),
        findsOneWidget,
      );
      await tester.tap(find.descendant(of: bill, matching: find.byType(TextButton)));
      await tester.pumpAndSettle();
      final settle = find.text('SETTLE ORDER');
      await tester.tap(settle);
      await tester.pumpAndSettle();
      expect(orders.paidId, '1');
      if (size.width > 680) {
        await tester.tap(find.text('Paid'));
        await tester.pumpAndSettle();
        expect(find.text('BR-300'), findsOneWidget);
        expect(find.text('Dine In · 1'), findsNothing);
        expect(find.text('Delivery · 0'), findsNothing);
        expect(find.text('PAY'), findsNothing);
        final history = find.text('Last 10 days on device');
        final calendar = find.byKey(const ValueKey('paid-calendar'));
        expect(history, findsNothing);
        orders._paid.add(_Orders._order('del', 'BR-DEL', 1, status: OrderStatus.paid));
        await tester.pumpAndSettle();
        expect(find.text('Dine In · 1'), findsOneWidget);
        expect(find.text('Delivery · 1'), findsOneWidget);
        expect(find.text('Pick Up · 0'), findsNothing);
        orders._paid.removeLast();
        await tester.pumpAndSettle();
        await tester.tap(calendar);
        await tester.pumpAndSettle();
        await tester.tap(history);
        await tester.pumpAndSettle();
        expect(find.text('BR-400'), findsOneWidget);
        expect(find.text('BR-500'), findsNothing);
        await tester.tap(calendar);
        await tester.pumpAndSettle();
        await tester.tap(find.byType(CheckedPopupMenuItem<String>).first);
        await tester.pumpAndSettle();
        expect(history, findsNothing);
        expect(find.text('BR-300'), findsOneWidget);
        if (size.width == 820) {
          orders._paid.addAll(List.generate(49, (i) =>
              _Orders._order('p$i', 'PAID-$i', 0, status: OrderStatus.paid)));
          orders.hasMorePaid.value = true;
          await tester.pumpAndSettle();
          expect(find.text('Loaded orders · 50'), findsOneWidget);
          final scroll = Scrollable.of(tester.element(find.text('BR-300'))).position;
          scroll.jumpTo(scroll.maxScrollExtent);
          await tester.pumpAndSettle();
          expect(orders.pageRequests, 1);
          expect(orders._paid.last.branchInv, 'BR-901');
          scroll.jumpTo(0);
          await tester.pumpAndSettle();
        }
        await tester.tap(find.text('BR-300'));
        await tester.pumpAndSettle();
        expect(find.byTooltip('Print Receipt'), findsNothing);
        orders.detailState.value = OrderDetailsState.loading;
        await tester.pump();
        expect(find.text('Receipt preview'), findsNothing);
        orders.detailState.value = OrderDetailsState.loaded;
        await tester.pumpAndSettle();
        await tester.tap(find.text('Receipt preview'));
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('order-print-preview')),
            matching: find.text('BR-300'),
          ),
          findsOneWidget,
        );
      }
      expect(tester.takeException(), isNull);
    });
  }
}
