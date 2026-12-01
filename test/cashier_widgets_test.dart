import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:restaurant_pos/app/modules/home/views/cashier/widgets/cashier_widgets.dart';
import 'package:restaurant_pos/app/theme/app_theme.dart';

void main() {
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
