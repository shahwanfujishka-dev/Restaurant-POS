import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:get/get.dart';
import 'package:restaurant_pos/app/modules/home/views/cashier/widgets/cashier_widgets.dart';
import 'package:restaurant_pos/app/theme/app_theme.dart';

void main() {
  test('Round off inserts a decimal before the first digit', () {
    final format = CashierWidgets.roundOffFormatter.formatEditUpdate;
    const empty = TextEditingValue.empty;
    final first = format(empty, const TextEditingValue(text: '0'));
    expect(first.text, '.0');
    expect(first.selection, const TextSelection.collapsed(offset: 2));
    final second = format(first, const TextEditingValue(text: '.05'));
    expect(second.text, '.05');
    expect(format(second, empty).text, isEmpty);
    expect(format(empty, const TextEditingValue(text: '5')).text, '.5');
    expect(format(empty, const TextEditingValue(text: '50')).text, '.50');
    expect(format(empty, const TextEditingValue(text: '0.50')).text, '0.50');
  });

  test('Round off accepts only fractional amounts up to 0.99', () {
    final formatter = CashierWidgets.roundOffFormatter;
    const previous = TextEditingValue(text: '0.35');

    for (final text in ['', '0', '.', '0.', '.35', '0.65', '.99', '0.99']) {
      final input = TextEditingValue(text: text);
      expect(formatter.formatEditUpdate(previous, input), input);
    }

    for (final text in ['1', '1.00', '50', '.999', '0.350', '0..5', '-.35']) {
      final input = TextEditingValue(text: text);
      expect(formatter.formatEditUpdate(previous, input), previous);
    }
  });

  testWidgets('credit customer picker lists and searches available accounts', (
    tester,
  ) async {
    final customers = <Map<String, dynamic>>[
      {'name': 'North Cafe', 'mobile': '5550101', 'ledger_id': 11},
      {'name': 'South Cafe', 'mobile': '5550102', 'ledger_id': 12},
    ].obs;
    final selected = Rxn<Map<String, dynamic>>();
    await tester.pumpWidget(
      ScreenUtilInit(
        builder: (_, _) => GetMaterialApp(
          home: Scaffold(
            body: TextButton(
              onPressed: () => CashierWidgets.showCustomerSearch(
                selected,
                customers,
                (customer) => selected.value = customer,
                AppColors.light,
                emptyMessage: 'checkout_no_credit_customers',
              ),
              child: const Text('Credit'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Credit'));
    await tester.pumpAndSettle();
    expect(find.text('North Cafe'), findsOneWidget);
    expect(find.text('South Cafe'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '5550102');
    await tester.pumpAndSettle();
    expect(find.text('North Cafe'), findsNothing);
    await tester.tap(find.text('South Cafe'));
    await tester.pumpAndSettle();
    expect(selected.value?['ledger_id'], 12);
  });

  for (final width in [320.0, 800.0]) {
    testWidgets('Cash keypad updates change at width $width', (tester) async {
      final amount = TextEditingController(text: '215.00');
      final received = 215.0.obs;
      addTearDown(amount.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: width,
                child: SingleChildScrollView(
                  child: CashierWidgets.cashEntry(
                    amount,
                    (text) => received.value = double.tryParse(text) ?? 0,
                    received,
                    215,
                    AppColors.light,
                    compact: width < 500,
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      Future<void> tap(String label) async {
        final target = find.text(label);
        await tester.ensureVisible(target);
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      await tap('2');
      await tap('5');
      await tap('0');
      await tap('.');
      await tap('5');
      expect(amount.text, '250.5');
      expect(received.value, 250.5);
      expect(find.text('35.50'), findsOneWidget);

      final backspace = find.byIcon(Icons.backspace_outlined);
      await tester.ensureVisible(backspace);
      await tester.tap(backspace);
      await tester.pumpAndSettle();
      expect(amount.text, '250.');
      expect(find.text('35.00'), findsOneWidget);

      await tap('checkout_clear');
      expect(amount.text, isEmpty);
      expect(find.text('checkout_remaining'), findsOneWidget);

      if (width < 500) {
        await tap('checkout_exact');
        expect(amount.text, '215.00');
        expect(received.value, 215);
        expect(find.text('0.00'), findsWidgets);
      } else {
        expect(find.text('checkout_exact'), findsNothing);
      }
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
