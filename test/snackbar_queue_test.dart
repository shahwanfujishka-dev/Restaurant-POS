import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:restaurant_pos/helper/snackbar_helper.dart';

void main() {
  testWidgets('rapid receipt feedback does not close an unmounted snackbar', (tester) async {
    await tester.pumpWidget(MaterialApp(
      scaffoldMessengerKey: posMessengerKey,
      home: const Scaffold(),
    ));
    await tester.pumpAndSettle();
    showSafeSnackbar('Settlement', 'Sale saved');
    showSafeSnackbar('Printer', 'Connection timed out');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('Sale saved'), findsOneWidget);
    var sawPrinterWarning = false;
    for (var i = 0; i < 18; i++) {
      await tester.pump(const Duration(milliseconds: 500));
      sawPrinterWarning |= find.text('Connection timed out').evaluate().isNotEmpty;
    }
    expect(sawPrinterWarning, isTrue);
    expect(tester.takeException(), isNull);
    expect(find.text('Connection timed out'), findsNothing);
  });
}
