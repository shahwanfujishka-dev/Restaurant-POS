import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:get_storage/get_storage.dart';
import 'package:restaurant_pos/app/data/translations/app_translations.dart';
import 'package:restaurant_pos/app/modules/home/controller/dashboard_controller.dart';
import 'package:restaurant_pos/app/modules/home/controller/printer_controller.dart';
import 'package:restaurant_pos/app/modules/home/views/dashoard/models/dashboard_models.dart';
import 'package:restaurant_pos/app/modules/home/views/printers/printers_page.dart';
import 'package:restaurant_pos/app/theme/app_theme.dart';

class _Dashboard extends GetxController implements DashboardController {
  @override
  final allCategoriesForPrinters = [
    CategoryModel(id: '1', cat_pos: '1', name: 'Kitchen', tokenPrinterId: 1),
    CategoryModel(id: '2', cat_pos: '1', name: 'Bar', tokenPrinterId: 2),
  ].obs;

  @override
  final isFetchingAllCategories = false.obs;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Printers extends PrinterController {
  int? savedToken;

  // The widget test supplies discovery results without platform plugins.
  @override
  // ignore: must_call_super
  void onInit() {}

  @override
  Future<({bool saved, bool connected, String message})> updateTokenPrinter(
    int tokenPrinterId,
    PrinterModel printer,
  ) async {
    savedToken = tokenPrinterId;
    tokenPrinterAssignments.add(
      TokenPrinterAssignment(
        tokenPrinterId: tokenPrinterId,
        address: printer.address,
        name: printer.name,
        type: printer.type,
      ),
    );
    return (saved: true, connected: true, message: 'Saved');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final directory = await Directory.systemTemp.createTemp('printer_view_test_');
    messenger.setMockMethodCallHandler(channel, (_) async => directory.path);
    await GetStorage.init();
    addTearDown(() async {
      messenger.setMockMethodCallHandler(channel, null);
      await directory.delete(recursive: true);
    });
  });

  for (final (size, textScale) in [
    (const Size(1180, 850), 1.0),
    (const Size(390, 844), 1.0),
    (const Size(320, 568), 1.5),
  ]) {
    testWidgets('printer assignment flow fits $size at ${textScale}x text', (tester) async {
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      addTearDown(Get.reset);
      Get.put<DashboardController>(_Dashboard());
      final printers = _Printers();
      Get.put<PrinterController>(printers);
      printers.tokenPrinterAssignments.add(
        TokenPrinterAssignment(
          tokenPrinterId: 1,
          address: '192.168.1.20',
          name: 'Kitchen device',
          type: 'wifi',
        ),
      );
      printers.printerConnections[('wifi', '192.168.1.20')] = false;
      printers.wifiPrinters.add(
        PrinterModel(name: 'Bar device', address: '192.168.1.21', type: 'wifi'),
      );
      printers.bluetoothPrinters.add(
        PrinterModel(
          name: 'Paired thermal printer',
          address: '00:11:22:33:44:55',
          type: 'bluetooth',
        ),
      );
      await tester.pumpWidget(
        GetMaterialApp(
          theme: AppTheme.lightTheme,
          darkTheme: AppTheme.darkTheme,
          themeMode: size.width > 800 ? ThemeMode.dark : ThemeMode.light,
          translations: AppTranslations(),
          locale: const Locale('en', 'US'),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              size: size,
              textScaler: TextScaler.linear(textScale),),
            child: child!,
          ),
          home: const Scaffold(body: PrintersPage()),
        ),
      );

      expect(find.text('Grant Permissions'), findsNothing);
      printers.isBluetoothPermissionGranted.value = false;
      await tester.pump();
      expect(find.text('Grant Permissions'), findsOneWidget);
      printers.bluetoothPermissionBlocked.value = true;
      await tester.pump();
      expect(find.text('Open app settings'), findsOneWidget);
      printers.isBluetoothPermissionGranted.value = true;
      printers.bluetoothPermissionBlocked.value = false;
      await tester.pump();

      expect(find.text('Kitchen is offline'), findsOneWidget);
      expect(find.text('1 of 2 assigned'), findsOneWidget);
      expect(find.text('Using fallback'), findsOneWidget);
      expect(find.byType(Dialog), findsNothing);
      expect(tester.takeException(), isNull);

      final open = find.text('Assign printer');
      await tester.ensureVisible(open);
      await tester.tap(open);
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), size.width > 800 ? findsOneWidget : findsNothing);
      expect(find.text('Choose a device'), findsOneWidget);
      expect(printers.savedToken, isNull);
      final candidate = find.text('Bar device');
      await tester.scrollUntilVisible(
        candidate,
        120,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.scrollUntilVisible(
        find.text('Paired thermal printer'),
        100,
        scrollable: find.byType(Scrollable).last,
      );
      expect(find.text('Paired thermal printer'), findsOneWidget);
      await tester.pumpAndSettle();
      await Scrollable.ensureVisible(tester.element(candidate), alignment: 0.5);
      await tester.pumpAndSettle();
      await tester.tap(candidate.hitTestable());
      await tester.pumpAndSettle();
      expect(printers.savedToken, isNull);
      expect(find.text('The current assignment stays until you save.'), findsOneWidget);
      final save = find.ancestor(
        of: find.text('Assign printer'),
        matching: find.byWidgetPredicate((widget) => widget is FilledButton),
      ).hitTestable();
      await tester.tap(save);
      await tester.pump();
      expect(printers.savedToken, 2);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      expect(find.text('2 of 2 assigned'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
