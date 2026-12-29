//    OpenFetch
//    Copyright (C) 2026 Saurabh Kumar Yadav
//
//    This program is free software: you can redistribute it and/or modify
//    it under the terms of the GNU General Public License as published by
//    the Free Software Foundation, either version 3 of the License, or
//    (at your option) any later version.
//
//    This program is distributed in the hope that it will be useful,
//    but WITHOUT ANY WARRANTY; without even the implied warranty of
//    MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
//    GNU General Public License for more details.
//
//    You should have received a copy of the GNU General Public License
//    along with this program.  If not, see <https://www.gnu.org/licenses/>.

import 'package:material_ui/material_ui.dart';

import 'theme.dart';

/// The sign of the app: an arrow coming down into a tray.
class Mark extends StatelessWidget {
  final double size;

  /// Without a tile the sign is drawn alone in [color].
  final bool tile;
  final Color? color, background;
  const Mark({super.key, this.size = 28, this.tile = true, this.color, this.background});

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).extension<Tone>();
    return CustomPaint(
      size: Size.square(size),
      painter: MarkPaint(
        tile ? (background ?? t?.accent ?? const Color(0xFFE2512A)) : null,
        color ?? (tile ? (t?.onAccent ?? Colors.white) : (t?.ink ?? Colors.black)),
      ),
    );
  }
}

class MarkPaint extends CustomPainter {
  final Color? tile;
  final Color ink;

  /// How much of the square the tile fills. App icons for some systems want air around it.
  final double fill;
  const MarkPaint(this.tile, this.ink, {this.fill = 1});

  @override
  void paint(Canvas c, Size size) {
    final full = size.shortestSide, s = full * fill, o = (full - s) / 2;
    c.translate(o, o);
    if (tile != null) {
      c.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTWH(0, 0, s, s), Radius.circular(s * 0.235)),
        Paint()..color = tile!,
      );
    }
    // the same on the left and the right, and its weight sits in the middle of the tile:
    // an arrow coming down into a tray. Without a tile it fills the square.
    if (tile == null) {
      c.translate(s / 2, s / 2);
      c.scale(1.5);
      c.translate(-s / 2, -s / 2);
    }
    final p = Paint()
      ..color = ink
      ..style = PaintingStyle.stroke
      ..strokeWidth = s * 0.09
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final x = s / 2, tip = s * 0.575, half = s * 0.135;
    c.drawLine(Offset(x, s * 0.26), Offset(x, tip), p);
    c.drawPath(
      Path()
        ..moveTo(x - half, tip - half)
        ..lineTo(x, tip)
        ..lineTo(x + half, tip - half),
      p,
    );
    final side = s * 0.235, rim = s * 0.635, floor = s * 0.74, bend = s * 0.06;
    c.drawPath(
      Path()
        ..moveTo(x - side, rim)
        ..lineTo(x - side, floor - bend)
        ..quadraticBezierTo(x - side, floor, x - side + bend, floor)
        ..lineTo(x + side - bend, floor)
        ..quadraticBezierTo(x + side, floor, x + side, floor - bend)
        ..lineTo(x + side, rim),
      p,
    );
  }

  @override
  bool shouldRepaint(MarkPaint o) => o.tile != tile || o.ink != ink || o.fill != fill;
}
