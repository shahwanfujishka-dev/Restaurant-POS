import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:get_storage/get_storage.dart';
import 'package:shimmer/shimmer.dart';
import 'package:restaurant_pos/app/data/models/order_type.dart';
import 'package:restaurant_pos/app/data/services/api_services.dart';
import 'package:restaurant_pos/app/data/translations/app_translations.dart';
import 'package:restaurant_pos/app/modules/cart/controller/cart_controller.dart';
import 'package:restaurant_pos/app/modules/cart/views/cart_view.dart';
import 'package:restaurant_pos/app/modules/home/controller/dashboard_controller.dart';
import 'package:restaurant_pos/app/modules/home/views/dashoard/dashboard_page.dart';
import 'package:restaurant_pos/app/modules/home/views/dashoard/models/dashboard_models.dart';
import 'package:restaurant_pos/app/modules/home/views/dashoard/widgets/cart/cart_items_list.dart';
import 'package:restaurant_pos/app/modules/home/views/dashoard/widgets/cart_panel.dart';
import 'package:restaurant_pos/app/modules/home/views/dashoard/widgets/dashboard_widgets/main_content.dart';
import 'package:restaurant_pos/app/modules/home/views/dashoard/widgets/product_details_dialog.dart';
import 'package:restaurant_pos/app/modules/order_type/controller/order_type_controller.dart';
import 'package:restaurant_pos/app/theme/app_theme.dart';

class _Cart extends CartController {
  @override
  Future<void> loadCaptains() async {}
}

class _Catalog extends GetxController implements DashboardController {
  @override
  bool get refreshesCatalogFromHost => false;

  @override
  final isRefreshingHostCatalog = false.obs;

  _Catalog(this.cartController);

  @override
  final CartController cartController;
  @override
  final searchController = TextEditingController();
  @override
  final searchFocusNode = FocusNode();
  @override
  final categoryScrollController = ScrollController();
  @override
  final searchKeyword = ''.obs;
  @override
  final isLoadingDetails = false.obs;
  @override
  final showLocalError = false.obs;
  @override
  final localErrorTitle = ''.obs;
  @override
  final localErrorMessage = ''.obs;
  @override
  final isLoadingFavorites = false.obs;
  @override
  final selectedFavoriteId = Rxn<int>();
  @override
  final favorites = <FavoriteModel>[].obs;
  @override
  final selectedDiet = Rxn<FoodDiet>();
  @override
  final categories = [
    CategoryModel(id: '', cat_pos: '1', name: 'All', tokenPrinterId: 0),
    CategoryModel(id: 'meals', cat_pos: '1', name: 'Meals', tokenPrinterId: 1),
  ].obs;
  @override
  final selectedCategoryId = ''.obs;
  @override
  final isLoadingCategories = false.obs;
  @override
  final isMoreLoadingCategories = false.obs;
  @override
  final isLoadingProducts = false.obs;
  @override
  final vatType = 0.obs;
  @override
  final productUnits = <ProductUnit>[].obs;
  @override
  final selectedUnit = Rxn<ProductUnit>();
  @override
  final commonAddons = <AddonModel>[].obs;
  @override
  final filteredFoodItems = [
    _product(id: 'rice', name: 'Rice bowl', diet: 1),
    _product(id: 'chicken', name: 'Spiced chicken', diet: 2),
  ].obs;

  static FoodItemModel _product({
    required String id,
    required String name,
    required int diet,
  }) => FoodItemModel(
    id: id,
    name: name,
    categoryId: 'meals',
    price: 10,
    prd_tax: 5,
    image: '',
    unitDisplay: 'Each',
    isVeg: diet,
  );

  @override
  void updateSearch(String value) => searchKeyword.value = value;
  @override
  void selectCategory(String id) => selectedCategoryId.value = id;
  @override
  void setFavorite(int? id) => selectedFavoriteId.value = id;
  @override
  Future<void> refreshDashboard() async {}

  @override
  void onProductTapped(FoodItemModel product, {CartItem? existingItem}) {
    cartController.cartItems.add(
      CartItem(
        product: product,
        unit: ProductUnit(
          unitId: 1,
          unitName: 'Each',
          unitDisplay: 'Each',
          rate: product.price,
          unitBaseQty: 1,
          existAddOns: [],
        ),
      ),
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void _configureTypography(Size size) {
  ScreenUtil.configure(
    data: MediaQueryData(size: size),
    designSize: const Size(360, 812),
    minTextAdapt: true,
    splitScreenMode: true,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final directory = await Directory.systemTemp.createTemp(
      'dashboard_workspace_',
    );
    messenger.setMockMethodCallHandler(channel, (_) async => directory.path);
    await GetStorage.init();
    addTearDown(() async {
      messenger.setMockMethodCallHandler(channel, null);
      await directory.delete(recursive: true);
    });
  });

  testWidgets('tablet cart follows additions and counts taps between frames', (tester) async {
    addTearDown(Get.reset);
    _configureTypography(const Size(950, 630));
    Get.put(ApiService());
    final cart = Get.put<CartController>(_Cart());
    final catalog = _Catalog(cart);
    Get.put<DashboardController>(catalog);
    Get.put(OrderTypeController());
    void add() => catalog.onProductTapped(catalog.filteredFoodItems.first);
    add();
    await tester.pumpWidget(GetMaterialApp(
      theme: AppTheme.lightTheme,
      home: Scaffold(body: SizedBox(width: 290, height: 260,
        child: CartItemList(controller: cart, dense: true))),
    ));
    for (var i = 0; i < 6; i++) {
      add();
    }
    await tester.pumpAndSettle();
    final position = tester.state<ScrollableState>(find.byType(Scrollable)).position;
    expect(position.pixels, greaterThan(0));
    expect(position.extentAfter, lessThan(1));
    final plus = find.byIcon(Icons.add_rounded).last;
    final minus = find.byIcon(Icons.remove_rounded).last;
    for (final icon in [plus, minus]) {
      final button = find.ancestor(of: icon, matching: find.byType(IconButton));
      expect(tester.getSize(button).shortestSide, greaterThanOrEqualTo(48));
    }
    final offset = position.pixels;
    for (var i = 0; i < 5; i++) {
      await tester.tap(plus);
    }
    await tester.pumpAndSettle();
    expect(cart.cartItems.last.quantity.value, 6);
    await tester.tap(minus);
    await tester.pumpAndSettle();
    expect(cart.cartItems.last.quantity.value, 5);
    expect(position.pixels, offset);
  });

  for (final (size, textScale, docked) in [
    (const Size(1280, 780), 1.0, true),
    (const Size(806, 520), 1.0, true),
    (const Size(692, 720), 1.0, true),
    (const Size(806, 360), 1.0, false),
    (const Size(390, 740), 1.0, false),
    (const Size(320, 568), 2.0, false),
  ]) {
    testWidgets('catalog and cart respond to $size at ${textScale}x text', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      _configureTypography(size);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(Get.reset);
      Get.put(ApiService());
      final cart = Get.put<CartController>(_Cart());
      final catalog = _Catalog(cart);
      Get.put<DashboardController>(catalog);
      final mode = Get.put(OrderTypeController());
      mode.selectedType.value = OrderType.delivery;

      await tester.pumpWidget(
        GetMaterialApp(
          theme: AppTheme.lightTheme,
          darkTheme: AppTheme.darkTheme,
          themeMode: size.width > 1000 ? ThemeMode.dark : ThemeMode.light,
          locale: const Locale('en', 'US'),
          translations: AppTranslations(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(textScale),
              disableAnimations: size != const Size(806, 520),
            ),
            child: child!,
          ),
          home: const Scaffold(
            appBar: PreferredSize(
              preferredSize: Size.fromHeight(CatalogAppBar.height),
              child: CatalogAppBar(),
            ),
            body: DashboardPage(),
          ),
        ),
      );

      final panel = find.byType(CartPanel);
      final content = find.byType(MainContent);
      double catalogWidth() => tester.getSize(content).width;
      expect(panel, findsNothing);
      expect(catalogWidth(), size.width);

      if (size == const Size(1280, 780)) {
        final firstProduct = find.byKey(const ValueKey('rice'));
        final meals = find.text('Meals');
        expect(
          tester.getRect(meals).right,
          lessThan(tester.getRect(firstProduct).left),
        );
        await tester.tap(meals);
        await tester.pumpAndSettle();
        expect(catalog.selectedCategoryId.value, 'meals');
        await tester.tap(find.text('All'));
        await tester.pumpAndSettle();
      }

      if (size == const Size(806, 520) || size == const Size(1280, 780)) {
        final products = catalog.filteredFoodItems.toList();
        catalog.isLoadingProducts.value = true;
        catalog.filteredFoodItems.clear();
        await tester.pump();

        expect(find.bySemanticsLabel('Loading products'), findsOneWidget);
        expect(find.text('No matching products'), findsNothing);
        expect(
          find.byType(Shimmer),
          size == const Size(806, 520) ? findsOneWidget : findsNothing,
        );

        catalog.isLoadingProducts.value = false;
        await tester.pumpAndSettle();
        expect(find.bySemanticsLabel('Loading products'), findsNothing);
        expect(find.text('No matching products'), findsOneWidget);

        catalog.filteredFoodItems.assignAll(products);
        await tester.pumpAndSettle();
        expect(find.text('Rice bowl'), findsOneWidget);

        catalog.isLoadingDetails.value = true;
        await tester.pump();
        final loadingBarrier = find.descendant(
          of: content,
          matching: find.byType(ModalBarrier),
        );
        expect(tester.widget<ModalBarrier>(loadingBarrier).color, isNull);
        expect(find.byType(LinearProgressIndicator), findsOneWidget);
        expect(find.text('Rice bowl'), findsOneWidget);

        catalog.isLoadingDetails.value = false;
        await tester.pumpAndSettle();
        expect(loadingBarrier, findsNothing);
      }

      if (size.width < 600) {
        Rect categoryBounds(String label) => tester.getRect(
          find.ancestor(
            of: find.text(label),
            matching: find.byType(InkWell),
          ).first,
        );

        final all = categoryBounds('All');
        final meals = categoryBounds('Meals');
        final product = tester.getRect(find.byKey(const ValueKey('rice')));
        expect(all.left, product.left);
        expect(all.width, lessThan(meals.width));
        expect(meals.right, lessThanOrEqualTo(size.width - 12));
        await tester.tap(find.text('Meals'));
        await tester.pump();
        expect(catalog.selectedCategoryId.value, 'meals');

        catalog.categories.addAll([
          for (var i = 0; i < 5; i++)
            CategoryModel(
              id: 'extra-$i',
              cat_pos: '1',
              name: 'Special category $i',
              tokenPrinterId: 0,
            ),
        ]);
        await tester.pump();
        final strip = catalog.categoryScrollController;
        strip.jumpTo(16);
        await tester.pump();
        expect(categoryBounds('All').left, lessThan(0));
        await tester.tap(find.text('All'));
        await tester.pumpAndSettle();
        expect(strip.offset, 0);
      }

      final dietMenu = find.byTooltip('Veg / Non-veg');
      if (dietMenu.evaluate().isNotEmpty) {
        await tester.tap(dietMenu);
        await tester.pumpAndSettle();
        await tester.tap(
          find.ancestor(
            of: find.text('Veg'),
            matching: find.byType(CheckedPopupMenuItem<({FoodDiet? diet})>),
          ),
        );
      } else {
        await tester.tap(
          find.ancestor(of: find.text('Veg'), matching: find.byType(FilterChip)),
        );
      }
      await tester.pumpAndSettle();
      expect(find.text('Spiced chicken'), findsNothing);
      await tester.enterText(find.byType(TextField), 'Rice');
      await tester.pump();
      expect(catalog.searchKeyword.value, 'Rice');
      await tester.tap(find.byTooltip('Clear'));
      await tester.pump();
      expect(catalog.searchKeyword.value, isEmpty);

      final item = find.text('Rice bowl');
      await tester.ensureVisible(item);
      await tester.pump();
      await tester.tap(item);
      if (size == const Size(806, 520)) {
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(catalogWidth(), size.width);
        expect(
          tester.getTopLeft(panel).dx,
          inExclusiveRange(size.width - 273, size.width),
        );
      }
      await tester.pumpAndSettle();
      expect(cart.totalItemsCount, 1);
      if (docked) {
        final cartBounds = tester.getRect(panel);
        expect(
          tester.getRect(find.byType(CatalogAppBar)).bottom,
          cartBounds.top,
        );
        expect(cartBounds.right, size.width);
        expect(cartBounds.height, size.height - CatalogAppBar.height);
        expect(find.text('Your cart is empty'), findsNothing);
        expect(find.text('Subtotal'), findsOneWidget);
        await tester.tap(find.byTooltip('Increase quantity'));
        await tester.pumpAndSettle();
        expect(cart.totalItemsCount, 2);
        if (size == const Size(806, 520)) {
          final grid = tester.widget<SliverGrid>(find.byType(SliverGrid));
          final delegate =
              grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount;
          expect(delegate.crossAxisCount, 4);
          for (var i = 0; i < 4; i++) {
            catalog.onProductTapped(catalog.filteredFoodItems.first);
          }
          await tester.pumpAndSettle();
          final hold = find.text('Hold');
          final place = find.text('Place KOT');
          final print = find.text('KOT & Print');
          final receipt = find.text('Receipt');
          expect(find.text('Subtotal').hitTestable(), findsOneWidget);
          expect(hold.hitTestable(), findsOneWidget);
          expect(place.hitTestable(), findsOneWidget);
          expect(print.hitTestable(), findsOneWidget);
          expect(receipt.hitTestable(), findsOneWidget);
          expect(tester.getCenter(hold).dy, tester.getCenter(place).dy);
          expect(tester.getCenter(print).dy, tester.getCenter(receipt).dy);
          expect(tester.getCenter(print).dy, greaterThan(tester.getCenter(hold).dy));
        }
        final dockedWidth = catalogWidth();
        cart.cartItems.clear();
        if (size == const Size(806, 520)) {
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 120));
          expect(catalogWidth(), size.width);
          expect(
            tester.getTopLeft(panel).dx,
            inExclusiveRange(dockedWidth + 1, size.width),
          );
          expect(panel.hitTestable(), findsNothing);
        }
        await tester.pumpAndSettle();
        expect(panel, findsNothing);
        expect(catalogWidth(), size.width);
      } else {
        expect(panel, findsNothing);
        expect(find.text('Open cart · 1'), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
    });
  }

  for (final size in const [Size(320, 568), Size(1280, 800)]) {
    testWidgets('product options handle the keyboard at $size', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      _configureTypography(size);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetViewInsets);
      addTearDown(Get.reset);
      Get.put(ApiService());
      final cart = Get.put<CartController>(_Cart());
      final catalog = _Catalog(cart);
      Get.put<DashboardController>(catalog);

      final product = catalog.filteredFoodItems.first;
      final unit = ProductUnit(
        unitId: 1,
        unitName: 'Each',
        unitDisplay: 'Each',
        rate: 10,
        unitBaseQty: 1,
        existAddOns: [],
      );
      final addon = AddonModel(
        id: 5,
        prdId: 5,
        prdaddon_flags: 1,
        name: 'Extra sauce',
        price: 2,
        unitDisplay: 'Each',
      );
      catalog.productUnits.add(unit);
      catalog.selectedUnit.value = unit;
      catalog.commonAddons.add(addon);

      await tester.pumpWidget(
        GetMaterialApp(
          theme: AppTheme.lightTheme,
          darkTheme: AppTheme.darkTheme,
          themeMode: ThemeMode.dark,
          locale: const Locale('en', 'US'),
          translations: AppTranslations(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(2)),
            child: child!,
          ),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (_) => ProductDetailsDialog(product: product),
                ),
                child: const Text('Open options'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open options'));
      await tester.pumpAndSettle();
      final increment = find.byTooltip('Increase quantity · Extra sauce');
      await tester.ensureVisible(increment);
      await tester.tap(increment);
      await tester.pump();
      expect(addon.quantity.value, 1);

      final note = find.byType(TextField);
      await tester.ensureVisible(note);
      await tester.enterText(note, '  On the side  ');
      tester.view.viewInsets = const FakeViewPadding(bottom: 240);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Add to Cart').hitTestable(), findsOneWidget);
      await tester.tap(find.text('Add to Cart'));
      await tester.pumpAndSettle();

      expect(cart.cartItems.single.note.value, 'On the side');
      expect(cart.cartItems.single.selectedAddons.single.name, 'Extra sauce');
      expect(cart.cartItems.single.selectedAddons.single.quantity.value, 1);
    });
  }

  testWidgets(
    'mobile cart keeps receipt actions and expands the tax breakdown',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 760);
      _configureTypography(const Size(390, 760));
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(Get.reset);
      Get.put(ApiService());
      final cart = Get.put<CartController>(_Cart());
      final catalog = _Catalog(cart);
      Get.put<DashboardController>(catalog);
      Get.put(OrderTypeController()).selectedType.value = OrderType.delivery;
      catalog.onProductTapped(catalog.filteredFoodItems.first);

      await tester.pumpWidget(
        GetMaterialApp(
          theme: AppTheme.lightTheme,
          darkTheme: AppTheme.darkTheme,
          themeMode: ThemeMode.dark,
          locale: const Locale('en', 'US'),
          translations: AppTranslations(),
          home: const CartView(),
        ),
      );
      expect(find.text('Rice bowl'), findsOneWidget);
      expect(find.text('Hold'), findsOneWidget);
      expect(find.text('KOT & Print'), findsOneWidget);
      expect(find.text('Receipt'), findsOneWidget);
      expect(find.text('Subtotal'), findsNothing);
      await tester.tap(find.byTooltip('Bill Summary'));
      await tester.pumpAndSettle();
      expect(find.text('Subtotal'), findsOneWidget);
      await tester.tap(find.byTooltip('Clear Cart'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(cart.totalItemsCount, 1);

      await tester.tap(find.byTooltip('Clear Cart'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Clear All'));
      await tester.pumpAndSettle();
      expect(cart.totalItemsCount, 0);
      expect(find.text('Your cart is empty'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
