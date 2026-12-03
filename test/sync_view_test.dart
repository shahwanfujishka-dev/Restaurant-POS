import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:restaurant_pos/app/data/translations/app_translations.dart';
import 'package:restaurant_pos/app/modules/auth/controllers/sync_controller.dart';
import 'package:restaurant_pos/app/modules/auth/views/sync_view.dart';
import 'package:restaurant_pos/app/theme/app_theme.dart';

class _PreviewSyncController extends GetxController implements SyncController {
  _PreviewSyncController({required this.isCaptain});

  @override
  final bool isCaptain;
  @override
  final stage = SyncStage.connection.obs;
  @override
  final progress = 0.0.obs;
  @override
  final statusMessage = 'sync_saving_tables'.obs;
  @override
  final hasError = false.obs;
  @override
  final isComplete = false.obs;
  @override
  final reconnectingRequests = 0.obs;
  @override
  final slowRequests = 0.obs;
  @override
  final retrySeconds = 0.obs;

  @override
  void retryNow() => retrySeconds.value = 0;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void _expectTextContrast(WidgetTester tester, Finder label, Color surface) {
  final text = tester.widget<Text>(label);
  final panel = tester.element(label).findAncestorWidgetOfExactType<DecoratedBox>()!;
  expect((panel.decoration as BoxDecoration).color, surface);
  final foreground = text.style!.color!.computeLuminance();
  final background = surface.computeLuminance();
  final contrast = (foreground > background)
      ? (foreground + 0.05) / (background + 0.05)
      : (background + 0.05) / (foreground + 0.05);
  expect(contrast, greaterThanOrEqualTo(4.5));
}

void main() {
  for (final (size, isCaptain, textScale) in [
    (const Size(1440, 900), true, 1.0),
    (const Size(900, 600), false, 1.0),
    (const Size(390, 844), false, 1.0),
    (const Size(320, 568), true, 2.0),
  ]) {
    testWidgets('sync fits $size at ${textScale}x text', (tester) async {
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      addTearDown(Get.reset);
      final sync = Get.put<SyncController>(
        _PreviewSyncController(isCaptain: isCaptain),
      );
      sync.stage.value = SyncStage.tables;
      sync.progress.value = .62;

      await tester.pumpWidget(
        GetMaterialApp(
          theme: AppTheme.lightTheme,
          darkTheme: AppTheme.darkTheme,
          translations: AppTranslations(),
          locale: const Locale('en', 'US'),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(textScale),
            ),
            child: child!,
          ),
          home: const SyncView(),
        ),
      );

      await tester.pumpAndSettle();

      expect(find.text(isCaptain ? 'Captain workspace' : 'User workspace'), findsOneWidget);
      expect(find.text(isCaptain ? 'Preparing your floor' : 'Preparing your station'), findsOneWidget);
      expect(find.text('62%'), findsOneWidget);
      expect(find.text('Step 2 of 5'), findsOneWidget);
      expect(tester.takeException(), isNull);

      sync.reconnectingRequests.value = 1;
      sync.retrySeconds.value = 4;
      await tester.pump();
      final retry = find.text('Retry Sync');
      await tester.ensureVisible(retry);
      expect(retry.hitTestable(), findsOneWidget);
      expect(find.text('Retrying in 4 s'), findsOneWidget);
      await tester.tap(retry);
      await tester.pump();
      expect(find.text('Reconnecting…'), findsOneWidget);
      expect(tester.takeException(), isNull);

      final screen = find.descendant(
        of: find.byType(SyncView),
        matching: find.byType(Scaffold),
      );
      expect(tester.widget<Scaffold>(screen).backgroundColor, const Color(0xFFF4F6F1));

      final statusHeading = find.text('Reconnecting…');
      _expectTextContrast(tester, statusHeading, AppColors.light.card);

      final dispatcher = tester.binding.platformDispatcher;
      addTearDown(dispatcher.clearPlatformBrightnessTestValue);
      dispatcher.platformBrightnessTestValue = Brightness.dark;
      await tester.pumpAndSettle();

      expect(tester.widget<Scaffold>(screen).backgroundColor, AppTheme.darkBg);
      final ring = tester.widget<CircularProgressIndicator>(
        find.byType(CircularProgressIndicator),
      );
      expect(ring.color, AppTheme.darkTheme.colorScheme.primary);
      _expectTextContrast(tester, statusHeading, AppColors.dark.card);
      expect(find.text('Reconnecting…'), findsOneWidget);
      expect(find.text('62%'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
