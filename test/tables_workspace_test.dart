import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:restaurant_pos/app/data/translations/app_translations.dart';
import 'package:restaurant_pos/app/modules/home/controller/table_controller.dart';
import 'package:restaurant_pos/app/modules/home/views/tables/tables_page.dart';
import 'package:restaurant_pos/app/theme/app_theme.dart';

final _window = TableModel(
  id: 1, name: 'Window', chairCount: 4, availableSeatCount: 4, processingTable: [],
);
final _patio = TableModel(
  id: 2, name: 'Patio', chairCount: 4, availableSeatCount: 3, processingTable: [],
);

class _Tables extends GetxController implements TablesController {
  @override
  final areas = [
    AreaModel(id: 1, name: 'Main floor', isDefault: 1, priceGroupID: 0, tables: [_window, _patio]),
  ].obs;

  @override
  final selectedArea = Rxn<AreaModel>();
  @override
  final isLoading = false.obs;
  @override
  final selectedChairCount = 0.obs;

  final counts = <int, int>{2: 1}.obs;
  int? confirmed;

  @override
  List<TableModel> get visibleTables => selectedArea.value?.tables ?? [];

  @override
  int getOccupiedCountForTable(TableModel table, {bool includeCurrentSelection = true}) =>
      counts[table.id] ?? 0;

  @override
  Future<void> refreshTables() async {
    final area = selectedArea.value!;
    final refreshed = AreaModel(
      id: area.id,
      name: area.name,
      isDefault: area.isDefault,
      priceGroupID: area.priceGroupID,
      tables: [
        _window,
        TableModel(
          id: _patio.id,
          name: _patio.name,
          chairCount: _patio.chairCount,
          availableSeatCount: _patio.chairCount,
          processingTable: [],
        ),
      ],
    );
    areas[0] = refreshed;
    selectedArea.value = refreshed;
  }

  @override
  void selectArea(AreaModel area) => selectedArea.value = area;

  @override
  void selectTable(TableModel table) {
    selectedChairCount.value = 0;
    Get.dialog<void>(
      ChairSelectionDialog(table: table, occupiedCount: getOccupiedCountForTable(table)),
    );
  }

  @override
  void confirmSelection(TableModel table) {
    confirmed = selectedChairCount.value;
    Get.back<void>();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets('selected floor scrolls into view without scrolling the tables', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 568);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(Get.reset);

    final tables = _Tables();
    tables.areas.addAll([
      for (var id = 2; id <= 10; id++)
        AreaModel(id: id, name: 'Floor $id', isDefault: 0, priceGroupID: 0, tables: []),
    ]);
    tables.selectedArea.value = tables.areas.last;
    Get.put<TablesController>(tables);

    await tester.pumpWidget(
      GetMaterialApp(
        theme: AppTheme.lightTheme,
        home: const Scaffold(body: TablesPage()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.widgetWithText(ChoiceChip, 'Floor 10').hitTestable(), findsOneWidget);

    tables.selectArea(tables.areas.first);
    await tester.pumpAndSettle();
    expect(find.widgetWithText(ChoiceChip, 'Main floor').hitTestable(), findsOneWidget);
    expect(find.widgetWithText(ChoiceChip, 'Floor 10').hitTestable(), findsNothing);

    final page = tester.state<ScrollableState>(
      find.descendant(
        of: find.byType(CustomScrollView),
        matching: find.byType(Scrollable),
      ).first,
    );
    expect(page.position.pixels, 0);
  });

  for (final (size, scale) in [
    (const Size(1280, 800), 1.0),
    (const Size(820, 600), 1.0),
    (const Size(320, 568), 2.0),
  ]) {
    testWidgets('table filters and seat picker fit $size at ${scale}x text', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(Get.reset);
      final tables = _Tables();
      tables.selectedArea.value = tables.areas.first;
      Get.put<TablesController>(tables);

      await tester.pumpWidget(
        GetMaterialApp(
          theme: AppTheme.lightTheme,
          darkTheme: AppTheme.darkTheme,
          themeMode: size.width > 1000 ? ThemeMode.dark : ThemeMode.light,
          translations: AppTranslations(),
          locale: const Locale('en', 'US'),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(scale),
              disableAnimations: size.width < 600,
            ),
            child: child!,
          ),
          home: const Scaffold(body: TablesPage()),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Vacant · 1'), findsOneWidget);
      expect(find.text('Partial · 1'), findsOneWidget);
      await tester.tap(find.text('Partial · 1'));
      await tester.pumpAndSettle();
      expect(find.text('Window'), findsNothing);
      expect(find.text('Patio'), findsOneWidget);
      await tester.tap(find.text('Patio'));
      await tester.pumpAndSettle();
      expect(find.text('3 of 4 seats free'), findsWidgets);
      final confirm = find.widgetWithText(FilledButton, 'Confirm');
      expect(tester.widget<FilledButton>(confirm).onPressed, isNull);
      final twoSeats = find.widgetWithText(ChoiceChip, '2');
      await tester.ensureVisible(twoSeats);
      await tester.pumpAndSettle();
      bool highlighted(int count) => tester.widget<ChoiceChip>(
        find.widgetWithText(ChoiceChip, '$count'),
      ).selected;
      await tester.tap(twoSeats);
      await tester.pumpAndSettle();
      expect([highlighted(1), highlighted(2), highlighted(3)], [true, true, false]);

      await tester.tap(find.widgetWithText(ChoiceChip, '1'));
      await tester.pumpAndSettle();
      expect([highlighted(1), highlighted(2), highlighted(3)], [true, false, false]);

      await tester.tap(twoSeats);
      await tester.pumpAndSettle();
      await tester.tap(confirm);
      await tester.pumpAndSettle();
      expect(tables.confirmed, 2);

      await tester.tap(find.byTooltip('Refresh tables'));
      await tester.pumpAndSettle();
      expect(find.text('Vacant · 2'), findsOneWidget);
      expect(find.text('No tables with this status'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
