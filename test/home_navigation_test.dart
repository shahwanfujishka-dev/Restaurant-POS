import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:get_storage/get_storage.dart';
import 'package:restaurant_pos/app/data/Device_Roles/device_roles.dart';
import 'package:restaurant_pos/app/data/models/order_type.dart';
import 'package:restaurant_pos/app/data/translations/app_translations.dart';
import 'package:restaurant_pos/app/modules/cart/controller/cart_controller.dart';
import 'package:restaurant_pos/app/modules/home/controller/dashboard_controller.dart';
import 'package:restaurant_pos/app/modules/home/controller/home_controller.dart';
import 'package:restaurant_pos/app/modules/home/controller/settings_controller.dart';
import 'package:restaurant_pos/app/modules/home/home_view.dart';
import 'package:restaurant_pos/app/modules/order_type/controller/order_type_controller.dart';
import 'package:restaurant_pos/app/theme/app_theme.dart';
import 'package:restaurant_pos/app/theme/theme_controller.dart';
import 'package:restaurant_pos/app/widgets/navigation_rail.dart';

class _Home extends HomeController {
  _Home({required this.scrollableDashboard});

  final bool scrollableDashboard;

  @override
  List<Widget> get pages => [
    if (scrollableDashboard)
      Column(
        children: [
          const SizedBox(key: ValueKey('dashboard-top'), height: 44),
          Expanded(
            child: ListView.builder(
              itemExtent: 64,
              itemCount: 50,
              itemBuilder: (_, index) => Text('Product $index'),
            ),
          ),
        ],
      )
    else
      const _DashboardContent(),
    const Center(child: Text('Table content')),
    const Center(child: Text('Order content')),
    const Center(child: Text('Printer content')),
    const Center(child: Text('Settings content')),
  ];
}

class _DashboardContent extends StatefulWidget {
  const _DashboardContent();

  @override
  State<_DashboardContent> createState() => _DashboardContentState();
}

class _DashboardContentState extends State<_DashboardContent> {
  int count = 0;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: TextButton(
        onPressed: () => setState(() => count++),
        child: Text('Dashboard count: $count'),
      ),
    );
  }
}

class _OrderMode extends OrderTypeController {
  @override
  Future<void> selectOrderType(OrderType type) async {
    selectedType.value = type;
  }
}

class _Cart extends GetxController implements CartController {
  final count = 3.obs;

  @override
  bool get isEditing => false;

  @override
  int get totalItemsCount => count.value;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Catalog extends GetxController implements DashboardController {
  @override
  bool get refreshesCatalogFromHost => false;

  @override
  final isRefreshingHostCatalog = false.obs;

  @override
  final searchController = TextEditingController();
  @override
  final searchFocusNode = FocusNode();
  @override
  final selectedDiet = Rxn<FoodDiet>();
  @override
  final selectedFavoriteId = Rxn<int>();
  @override
  final isLoadingFavorites = false.obs;
  @override
  final favorites = <Never>[].obs;

  @override
  void onClose() {
    searchController.dispose();
    searchFocusNode.dispose();
    super.onClose();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Settings extends GetxController implements SettingsController {
  @override
  final operationMode = OperationMode.online.obs;
  @override
  final isHubServerRunning = false.obs;
  @override
  final isHubConnected = false.obs;

  @override
  bool get isHost => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final directory = await Directory.systemTemp.createTemp('home_navigation_');
    messenger.setMockMethodCallHandler(channel, (_) async => directory.path);
    await GetStorage.init();
    addTearDown(() async {
      messenger.setMockMethodCallHandler(channel, null);
      await directory.delete(recursive: true);
    });
  });

  Future<(_Home, _OrderMode, _Settings)> mountHome(
    WidgetTester tester, {
    required Size size,
    double textScale = 1,
    bool rtl = false,
    bool scrollableDashboard = false,
    bool disableAnimations = true,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(Get.reset);
    final home = _Home(scrollableDashboard: scrollableDashboard);
    final mode = _OrderMode();
    final settings = _Settings();
    Get.put<HomeController>(home);
    Get.put<OrderTypeController>(mode);
    Get.put<CartController>(_Cart());
    Get.put<DashboardController>(_Catalog());
    Get.put<SettingsController>(settings);
    Get.put(ThemeController());
    mode.selectedType.value = OrderType.dineIn;
    await tester.pumpWidget(
      GetMaterialApp(
        theme: AppTheme.lightTheme,
        darkTheme: AppTheme.darkTheme,
        themeMode: ThemeMode.dark,
        locale: const Locale('en', 'US'),
        translations: AppTranslations(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(textScale),
            disableAnimations: disableAnimations,
          ),
          child: Directionality(
            textDirection: rtl ? TextDirection.rtl : TextDirection.ltr,
            child: child!,
          ),
        ),
        home: const HomeView(),
      ),
    );
    return (home, mode, settings);
  }

  testWidgets('dashboard toolbar stays fixed during scroll gestures', (
    tester,
  ) async {
    await mountHome(
      tester,
      size: const Size(1024, 720),
      scrollableDashboard: true,
      disableAnimations: false,
    );
    final grid = find.byType(ListView);
    final toolbar = find.byType(AppBar);
    final toolbarBounds = tester.getRect(toolbar);
    final search = find.descendant(of: toolbar, matching: find.byType(TextField));
    final searchBounds = tester.getRect(search);
    expect(find.byTooltip('Sync catalog'), findsOneWidget);

    await tester.drag(grid, const Offset(0, -220));
    await tester.pumpAndSettle();
    expect(tester.getRect(toolbar), toolbarBounds);
    expect(tester.getRect(search), searchBounds);
    expect(tester.getTopLeft(grid).dy, greaterThan(toolbarBounds.bottom));

    await tester.drag(grid, const Offset(0, 160));
    await tester.pumpAndSettle();
    expect(tester.getRect(toolbar), toolbarBounds);
  });

  testWidgets('desktop rail collapses and resizing preserves the active page', (tester) async {
    final (home, _, settings) = await mountHome(tester, size: const Size(1440, 900));
    final rail = find.byType(PosSidebar);
    expect(tester.widget<PosSidebar>(rail).expanded, isTrue);
    expect(find.text('Online Mode'), findsOneWidget);

    await tester.tap(find.byTooltip('Collapse sidebar'));
    await tester.pumpAndSettle();
    expect(tester.widget<PosSidebar>(rail).expanded, isFalse);
    await tester.tap(find.byTooltip('Expand sidebar'));
    await tester.pumpAndSettle();
    expect(tester.widget<PosSidebar>(rail).expanded, isTrue);

    settings.operationMode.value = OperationMode.local;
    await tester.pumpAndSettle();
    expect(find.text('OFFLINE'), findsOneWidget);
    settings.isHubConnected.value = true;
    await tester.pumpAndSettle();
    expect(find.text('CONNECTED'), findsOneWidget);

    await tester.tap(find.text('Dashboard count: 0'));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey(PosDestination.printers)));
    await tester.pumpAndSettle();
    expect(home.selectedIndex.value, 3);
    expect(find.text('Printer content').hitTestable(), findsOneWidget);

    tester.view.physicalSize = const Size(820, 560);
    await tester.pumpAndSettle();
    expect(tester.widget<PosSidebar>(rail).expanded, isFalse);
    expect(find.text('Printer content').hitTestable(), findsOneWidget);

    tester.view.physicalSize = const Size(390, 844);
    await tester.pumpAndSettle();
    expect(rail, findsNothing);
    expect(find.byType(NavigationBar), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey(PosDestination.dashboard)));
    await tester.pumpAndSettle();
    expect(find.text('Dashboard count: 1').hitTestable(), findsOneWidget);
    expect(find.byTooltip('Cart (3)'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('order selector hides Tables and keeps the remaining page mappings on a small RTL phone', (tester) async {
    final (home, mode, _) = await mountHome(
      tester,
      size: const Size(320, 568),
      textScale: 2,
      rtl: true,
    );

    await tester.tap(find.byKey(const ValueKey(PosDestination.tables)));
    await tester.pumpAndSettle();
    expect(home.selectedIndex.value, 1);
    await tester.tap(find.byType(PopupMenuButton<OrderType>));
    await tester.pumpAndSettle();
    final delivery = find.byWidgetPredicate(
      (widget) => widget is CheckedPopupMenuItem<OrderType> &&
          widget.value == OrderType.delivery,
    );
    expect(delivery, findsOneWidget);
    await tester.tap(delivery);
    await tester.pumpAndSettle();
    expect(mode.selectedType.value, OrderType.delivery);
    expect(find.byKey(const ValueKey(PosDestination.tables)), findsNothing);
    await tester.tap(find.byKey(const ValueKey(PosDestination.settings)));
    await tester.pumpAndSettle();
    expect(home.selectedIndex.value, 4);
    expect(find.text('Settings content').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
