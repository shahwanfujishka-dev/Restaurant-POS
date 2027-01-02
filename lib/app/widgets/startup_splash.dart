import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// The startup coordinator replaces this root as soon as a route is ready.
class StartupSplash extends StatefulWidget {
  const StartupSplash({super.key});

  @override
  State<StartupSplash> createState() => _StartupSplashState();
}

class _StartupSplashState extends State<StartupSplash> {
  late final Timer _timer;
  bool _waiting = false;

  @override
  void initState() {
    super.initState();
    _timer = Timer(const Duration(milliseconds: 600), () {
      setState(() => _waiting = true);
    });
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reduced = MediaQuery.disableAnimationsOf(context);
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light.copyWith(
        statusBarColor: Colors.transparent,
        systemNavigationBarColor: const Color(0xff003528),
      ),
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: DecoratedBox(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [Color(0xff006646), Color(0xff003d2d), Color(0xff003528)],
            ),
          ),
          child: Center(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: SizedBox(
                width: 300,
                height: 300,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    const CustomPaint(size: Size.square(192), painter: _Mark()),
                    Positioned(
                      top: 218,
                      child: TweenAnimationBuilder<double>(
                        tween: Tween(begin: reduced ? 1.0 : 0.0, end: 1.0),
                        duration: reduced ? Duration.zero : const Duration(milliseconds: 450),
                        curve: Curves.easeOutCubic,
                        builder: (_, value, child) => Opacity(
                          opacity: value,
                          child: Transform.translate(offset: Offset(0, 8 * (1 - value)), child: child),
                        ),
                        child: const Text('FujiDine',
                          textScaler: TextScaler.noScaling,
                          style: TextStyle(color: Colors.white, fontSize: 28,
                            fontWeight: FontWeight.w600, letterSpacing: 0.5)),
                      ),
                    ),
                    if (_waiting)
                      Positioned(
                        bottom: 8,
                        child: reduced
                            ? const Text('Opening…', style: TextStyle(color: Colors.white))
                            : const SizedBox.square(
                                dimension: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2, color: Colors.white70,
                                  semanticsLabel: 'Opening FujiDine',
                                ),
                              ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// Same geometry as the Android adaptive icon, ready on the first frame.
class _Mark extends CustomPainter {
  const _Mark();

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 3168, size.height / 3168);
    final mark = Path()
      ..moveTo(1137, 892)
      ..cubicTo(1196, 726, 1371, 667, 1522, 767)
      ..cubicTo(1598, 843, 1592, 944, 1515, 1005)
      ..cubicTo(1542, 1045, 1563, 1091, 1576, 1139)
      ..cubicTo(1415, 1161, 1274, 1264, 1227, 1428)
      ..lineTo(1085, 1268)
      ..cubicTo(960, 1289, 871, 1196, 881, 1078)
      ..cubicTo(889, 949, 1004, 865, 1137, 892)
      ..close()
      ..moveTo(1250, 2443)
      ..lineTo(1250, 1599)
      ..cubicTo(1240, 1376, 1386, 1214, 1619, 1179)
      ..lineTo(2284, 1179)
      ..cubicTo(2275, 1340, 2188, 1461, 2018, 1477)
      ..lineTo(1725, 1478)
      ..cubicTo(1616, 1480, 1562, 1562, 1572, 1674)
      ..lineTo(1973, 1674)
      ..cubicTo(1962, 1813, 1888, 1915, 1780, 1930)
      ..lineTo(1569, 1934)
      ..lineTo(1569, 2176)
      ..cubicTo(1568, 2349, 1454, 2462, 1250, 2443)
      ..close();
    canvas.drawPath(mark, Paint()..color = Colors.white);
  }

  @override
  bool shouldRepaint(_Mark oldDelegate) => false;
}
