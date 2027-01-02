import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:restaurant_pos/app/widgets/startup_splash.dart';

void main() {
  testWidgets('startup can finish during the entrance animation', (tester) async {
    await tester.pumpWidget(const StartupSplash());
    expect(find.text('FujiDine'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 3));
    expect(tester.takeException(), isNull);
  });

  testWidgets('only a slow start shows progress', (tester) async {
    await tester.pumpWidget(const StartupSplash());
    await tester.pump(const Duration(milliseconds: 450));
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await tester.pump(const Duration(milliseconds: 150));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('reduced motion uses a static status', (tester) async {
    await tester.pumpWidget(const MediaQuery(
      data: MediaQueryData(disableAnimations: true),
      child: StartupSplash(),
    ));
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('Opening…'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
