import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Festive season: 1 December to 6 January.
bool isChristmasSeason([DateTime? now]) {
  final d = now ?? DateTime.now();
  return d.month == 12 || (d.month == 1 && d.day <= 6);
}

/// Wraps a round profile icon and, in the festive season, sets a Christmas
/// cap on it, as the website does on the top-bar profile picture.
class WithSantaHat extends StatelessWidget {
  const WithSantaHat({super.key, required this.size, required this.child});

  final double size;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!isChristmasSeason()) return child;
    final width = size * 1.05;
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned.fill(child: child),
          Positioned(
            left: -size * 0.34,
            top: -size * 0.31,
            width: width,
            height: width * 0.7,
            child: IgnorePointer(child: CustomPaint(painter: _SantaHatPainter())),
          ),
        ],
      ),
    );
  }
}

/// The website's cap, drawn on a 100 x 70 box (its SVG viewBox is 0 20 100 70).
class _SantaHatPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width / 100;
    canvas
      ..save()
      ..scale(s, s)
      ..translate(0, -20)
      ..translate(50, 45)
      ..rotate(-14 * math.pi / 180)
      ..translate(-50, -45);

    final red = Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [Color(0xFFF0353B), Color(0xFFA50D14)],
      ).createShader(const Rect.fromLTWH(14, 26, 80, 56));
    final white = Paint()
      ..shader = const RadialGradient(
        center: Alignment(-0.2, -0.3),
        radius: 0.75,
        colors: [Color(0xFFFFFFFF), Color(0xFFD9DDE3)],
      ).createShader(const Rect.fromLTWH(4, 45, 94, 36));

    // drooping tip
    canvas.drawPath(
      Path()
        ..moveTo(52, 32)
        ..cubicTo(34, 32, 20, 40, 14, 54)
        ..lineTo(24, 57)
        ..cubicTo(28, 46, 38, 41, 58, 40)
        ..close(),
      red,
    );
    // body
    canvas.drawPath(
      Path()
        ..moveTo(22, 70)
        ..cubicTo(24, 52, 40, 30, 62, 28)
        ..cubicTo(84, 26, 93, 48, 91, 70)
        ..close(),
      red,
    );
    canvas.drawPath(
      Path()
        ..moveTo(62, 28)
        ..cubicTo(80, 28, 90, 44, 90, 62),
      Paint()
        ..color = const Color(0xFFFF6B6F).withValues(alpha: 0.35)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3,
    );
    // fur band
    canvas.drawRRect(
      RRect.fromRectAndRadius(const Rect.fromLTWH(14, 62, 84, 19), const Radius.circular(9.5)),
      white,
    );
    // pompom
    canvas.drawCircle(const Offset(14, 56), 10.5, white);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
