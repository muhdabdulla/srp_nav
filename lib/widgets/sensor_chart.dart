import 'package:flutter/material.dart';

/// Small white line chart with dots (sensor magnitude over the session).
class SensorChart extends StatelessWidget {
  const SensorChart({super.key, required this.values});

  final List<double> values;

  @override
  Widget build(BuildContext context) {
    return Container(
      color: Colors.white,
      child: CustomPaint(painter: _ChartPainter(values), child: const SizedBox.expand()),
    );
  }
}

class _ChartPainter extends CustomPainter {
  _ChartPainter(this.values);
  final List<double> values;

  static const _blue = Color(0xFF3F8FCB);

  @override
  void paint(Canvas canvas, Size size) {
    if (values.isEmpty) return;

    // Bucket-average down to at most 24 points.
    const maxPts = 24;
    final data = <double>[];
    if (values.length <= maxPts) {
      data.addAll(values);
    } else {
      final per = values.length / maxPts;
      for (var i = 0; i < maxPts; i++) {
        final a = (i * per).floor();
        final b = ((i + 1) * per).floor().clamp(a + 1, values.length);
        var sum = 0.0;
        for (var j = a; j < b; j++) {
          sum += values[j];
        }
        data.add(sum / (b - a));
      }
    }

    var lo = data.reduce((a, b) => a < b ? a : b);
    var hi = data.reduce((a, b) => a > b ? a : b);
    if (hi - lo < 1e-6) {
      lo -= 1;
      hi += 1;
    }
    const padX = 6.0, padY = 8.0;
    Offset pt(int i) {
      final x = data.length == 1
          ? size.width / 2
          : padX + (size.width - 2 * padX) * i / (data.length - 1);
      final y = size.height - padY - (size.height - 2 * padY) * (data[i] - lo) / (hi - lo);
      return Offset(x, y);
    }

    final path = Path()..moveTo(pt(0).dx, pt(0).dy);
    for (var i = 1; i < data.length; i++) {
      path.lineTo(pt(i).dx, pt(i).dy);
    }
    canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..color = _blue
          ..strokeWidth = 1.2);
    final dot = Paint()..color = _blue;
    for (var i = 0; i < data.length; i++) {
      canvas.drawCircle(pt(i), 2.2, dot);
    }
  }

  @override
  bool shouldRepaint(covariant _ChartPainter old) => old.values != values;
}
