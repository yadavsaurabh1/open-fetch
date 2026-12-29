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

import 'dart:convert';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import 'format.dart';
import 'theme.dart';

/// A thin line that fills up. It moves smoothly from one value to the next.
class Bar extends StatelessWidget {
  final double value;
  final Color? color;
  final double height;

  /// Something is happening that cannot be counted: a stretch of the bar runs back and forth.
  final bool busy;
  const Bar(this.value, {super.key, this.color, this.height = 4, this.busy = false});

  @override
  Widget build(BuildContext context) {
    final t = Tone.of(context);
    if (busy) return _Busy(value: value, color: color ?? t.accent, track: t.track, height: height);
    return TweenAnimationBuilder<double>(
      tween: Tween(end: value.isNaN ? 0 : value.clamp(0, 1)),
      duration: const Duration(milliseconds: 400),
      curve: Curves.easeOut,
      builder: (_, v, _) =>
          CustomPaint(size: Size(double.infinity, height), painter: _BarPaint(v, color ?? t.accent, t.track)),
    );
  }
}

class _BarPaint extends CustomPainter {
  final double v;
  final Color fill, track;
  _BarPaint(this.v, this.fill, this.track);
  @override
  void paint(Canvas c, Size s) {
    final r = Radius.circular(s.height / 2);
    c.drawRRect(RRect.fromRectAndRadius(Offset.zero & s, r), Paint()..color = track);
    if (v > 0) {
      c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(0, 0, s.width * v, s.height), r), Paint()..color = fill);
    }
  }

  @override
  bool shouldRepaint(_BarPaint o) => o.v != v || o.fill != fill || o.track != track;
}

class _Busy extends StatefulWidget {
  final double value, height;
  final Color color, track;
  const _Busy({required this.value, required this.color, required this.track, required this.height});
  @override
  State<_Busy> createState() => _BusyState();
}

class _BusyState extends State<_Busy> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1400))..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _c,
    builder: (_, _) => CustomPaint(
      size: Size(double.infinity, widget.height),
      painter: _BusyPaint(widget.value.clamp(0, 1).toDouble(), _c.value, widget.color, widget.track),
    ),
  );
}

class _BusyPaint extends CustomPainter {
  final double v, at;
  final Color fill, track;
  _BusyPaint(this.v, this.at, this.fill, this.track);
  @override
  void paint(Canvas c, Size s) {
    final r = Radius.circular(s.height / 2);
    final whole = RRect.fromRectAndRadius(Offset.zero & s, r);
    c.drawRRect(whole, Paint()..color = track);
    if (v > 0) {
      c.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTWH(0, 0, s.width * v, s.height), r),
        Paint()..color = fill.withValues(alpha: 0.45),
      );
    }
    c.save();
    c.clipRRect(whole);
    final w = s.width * 0.28, x = Curves.easeInOut.transform(at) * (s.width + w) - w;
    c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(x, 0, w, s.height), r), Paint()..color = fill);
    c.restore();
  }

  @override
  bool shouldRepaint(_BusyPaint o) => o.v != v || o.at != at || o.fill != fill || o.track != track;
}

/// The whole file as a strip: what is here, and where each connection is working right now.
class RangeMap extends StatelessWidget {
  final int size;
  final List<List<int>> have;
  final List<(int, int)> working;
  const RangeMap({super.key, required this.size, required this.have, this.working = const []});

  @override
  Widget build(BuildContext context) {
    final t = Tone.of(context);
    return CustomPaint(
      size: const Size(double.infinity, 22),
      painter: _RangePaint(size, have, working, t.accent, t.track, t.warn),
    );
  }
}

class _RangePaint extends CustomPainter {
  final int size;
  final List<List<int>> have;
  final List<(int, int)> working;
  final Color fill, track, head;
  _RangePaint(this.size, this.have, this.working, this.fill, this.track, this.head);
  @override
  void paint(Canvas c, Size s) {
    c.drawRRect(RRect.fromRectAndRadius(Offset.zero & s, const Radius.circular(3)), Paint()..color = track);
    if (size <= 0) return;
    c.clipRRect(RRect.fromRectAndRadius(Offset.zero & s, const Radius.circular(3)));
    final p = Paint()..color = fill;
    for (final r in have) {
      final a = r[0] / size * s.width, b = r[1] / size * s.width;
      c.drawRect(Rect.fromLTRB(a, 0, b < a + 0.5 ? a + 0.5 : b, s.height), p);
    }
    final h = Paint()..color = head;
    for (final (at, _) in working) {
      c.drawRect(Rect.fromLTWH((at / size * s.width).clamp(0, s.width - 2), 0, 2, s.height), h);
    }
  }

  @override
  bool shouldRepaint(_RangePaint o) => true;
}

/// Every piece of a torrent as a small square.
class PieceMap extends StatelessWidget {
  final int pieces;
  final String? have;
  const PieceMap({super.key, required this.pieces, required this.have});

  @override
  Widget build(BuildContext context) {
    final t = Tone.of(context);
    if (pieces <= 0 || have == null) return Text('Not known yet', style: TextStyle(color: t.muted));
    final Uint8List bits;
    try {
      bits = base64.decode(have!);
    } on FormatException {
      return const SizedBox();
    }
    return LayoutBuilder(
      builder: (_, box) {
        // at most a few thousand squares: beyond that one square stands for several pieces
        final per = (pieces / 4000).ceil(), cells = (pieces / per).ceil();
        final cell = cells > 1500 ? 4.0 : 7.0;
        final cols = (box.maxWidth / cell).floor().clamp(1, 100000), rows = (cells / cols).ceil();
        return CustomPaint(
          size: Size(box.maxWidth, rows * cell),
          painter: _PiecePaint(bits, pieces, per, cols, cell, t.accent, t.track),
        );
      },
    );
  }
}

class _PiecePaint extends CustomPainter {
  final Uint8List bits;
  final int pieces, per, cols;
  final double cell;
  final Color fill, track;
  _PiecePaint(this.bits, this.pieces, this.per, this.cols, this.cell, this.fill, this.track);
  bool _has(int i) => i >> 3 < bits.length && bits[i >> 3] & (0x80 >> (i & 7)) != 0;
  @override
  void paint(Canvas c, Size s) {
    final p = Paint();
    for (var k = 0, i = 0; i < pieces; k++, i += per) {
      var n = 0, of = 0;
      for (var j = i; j < i + per && j < pieces; j++, of++) {
        if (_has(j)) n++;
      }
      p.color = n == of
          ? fill
          : n == 0
          ? track
          : Color.lerp(track, fill, n / of * 0.7)!;
      c.drawRect(Rect.fromLTWH(k % cols * cell, k ~/ cols * cell, cell - 1, cell - 1), p);
    }
  }

  @override
  bool shouldRepaint(_PiecePaint o) => true;
}

/// A label and what it stands for, one under the other in a narrow column of facts.
class Fact extends StatelessWidget {
  final String label, value;
  final bool code;
  const Fact(this.label, this.value, {super.key, this.code = false});

  @override
  Widget build(BuildContext context) {
    final t = Tone.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 130,
            child: Text(label, style: TextStyle(color: t.muted, fontSize: 13)),
          ),
          Expanded(
            child: SelectableText(
              value.isEmpty ? '-' : value,
              style: code ? mono.copyWith(color: t.ink) : TextStyle(fontSize: 13, color: t.ink, fontFeatures: figures),
            ),
          ),
        ],
      ),
    );
  }
}

class Heading extends StatelessWidget {
  final String text;
  final Widget? trailing;
  const Heading(this.text, {super.key, this.trailing});
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 18, bottom: 6),
    child: Row(
      children: [
        Expanded(
          child: Text(
            text,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.4,
              color: Tone.of(context).muted,
            ),
          ),
        ),
        ?trailing,
      ],
    ),
  );
}

/// Lines of a log with their time, newest last.
class LogLines extends StatelessWidget {
  final List<Object?> lines;
  const LogLines(this.lines, {super.key});
  @override
  Widget build(BuildContext context) {
    final t = Tone.of(context);
    if (lines.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(16),
        child: Text('Nothing has happened yet', style: TextStyle(color: t.muted)),
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 16),
      itemCount: lines.length,
      itemBuilder: (_, i) {
        final e = lines[lines.length - 1 - i] as Map;
        final color = switch (e['level']) {
          'error' => t.bad,
          'warn' => t.warn,
          _ => t.ink,
        };
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 70,
                child: Text(clock(e['at'] as num?), style: mono.copyWith(color: t.muted)),
              ),
              Expanded(
                child: SelectableText('${e['text']}', style: TextStyle(fontSize: 13, color: color)),
              ),
            ],
          ),
        );
      },
    );
  }
}

void say(BuildContext context, Object message) {
  ScaffoldMessenger.maybeOf(context)
    ?..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text('$message')));
}

/// Runs something the user asked for and tells them when it did not work.
Future<T?> attempt<T>(BuildContext context, Future<T> Function() what) async {
  try {
    return await what();
  } catch (e) {
    if (context.mounted) say(context, e);
    return null;
  }
}

/// A white sheet with a thin edge that groups things that belong together.
class Panel extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  const Panel({super.key, required this.child, this.padding = EdgeInsets.zero});
  @override
  Widget build(BuildContext context) {
    final t = Tone.of(context);
    return Material(
      color: t.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: t.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(padding: padding, child: child),
    );
  }
}

/// The icon of an entry on a tinted square.
class KindTile extends StatelessWidget {
  final IconData icon;
  final Color color;
  final double size;
  const KindTile(this.icon, this.color, {super.key, this.size = 38});
  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(color: color.withValues(alpha: 0.13), borderRadius: BorderRadius.circular(size * 0.26)),
    child: Icon(icon, size: size * 0.5, color: color),
  );
}

/// A small word on a tinted ground: a state, a count, a kind.
class Chip2 extends StatelessWidget {
  final String text;
  final Color color;
  const Chip2(this.text, this.color, {super.key});
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
    decoration: BoxDecoration(color: color.withValues(alpha: 0.13), borderRadius: BorderRadius.circular(6)),
    child: Text(
      text,
      style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: color, fontFeatures: figures),
    ),
  );
}

/// The speed of the last minutes as a filled line.
class Sparkline extends StatelessWidget {
  final List<int> down, up;
  final double height;
  const Sparkline({super.key, required this.down, required this.up, this.height = 44});
  @override
  Widget build(BuildContext context) {
    final t = Tone.of(context);
    return CustomPaint(
      size: Size(double.infinity, height),
      painter: _SparkPaint(List.of(down), List.of(up), t.accent, t.muted, t.line),
    );
  }
}

class _SparkPaint extends CustomPainter {
  final List<int> down, up;
  final Color a, b, line;
  _SparkPaint(this.down, this.up, this.a, this.b, this.line);
  @override
  void paint(Canvas c, Size s) {
    c.drawLine(Offset(0, s.height - 0.5), Offset(s.width, s.height - 0.5), Paint()..color = line);
    var top = 1;
    for (final v in down) {
      if (v > top) top = v;
    }
    for (final v in up) {
      if (v > top) top = v;
    }
    const slots = 120;
    Path path(List<int> v) {
      final p = Path();
      for (var i = 0; i < v.length; i++) {
        final x = s.width - (v.length - 1 - i) * s.width / (slots - 1);
        final y = s.height - 1 - v[i] / top * (s.height - 4);
        i == 0 ? p.moveTo(x, y) : p.lineTo(x, y);
      }
      return p;
    }

    if (down.length > 1) {
      final p = path(down);
      final first = s.width - (down.length - 1) * s.width / (slots - 1);
      c.drawPath(
        Path.from(p)
          ..lineTo(s.width, s.height)
          ..lineTo(first, s.height)
          ..close(),
        Paint()..color = a.withValues(alpha: 0.14),
      );
      c.drawPath(
        p,
        Paint()
          ..color = a
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..strokeJoin = StrokeJoin.round,
      );
    }
    if (up.length > 1 && up.any((v) => v > 0)) {
      c.drawPath(
        path(up),
        Paint()
          ..color = b
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1,
      );
    }
  }

  @override
  bool shouldRepaint(_SparkPaint o) => true;
}

/// What an empty place says: a sign, a line and what to do about it.
class Empty extends StatelessWidget {
  final IconData icon;
  final String title, text;
  final Widget? action;
  const Empty({super.key, required this.icon, required this.title, this.text = '', this.action});
  @override
  Widget build(BuildContext context) {
    final t = Tone.of(context);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(color: t.track, borderRadius: BorderRadius.circular(18)),
              child: Icon(icon, size: 30, color: t.muted),
            ),
            const SizedBox(height: 16),
            Text(title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
            if (text.isNotEmpty) ...[
              const SizedBox(height: 6),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 340),
                child: Text(
                  text,
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 13, color: t.muted, height: 1.4),
                ),
              ),
            ],
            if (action != null) ...[const SizedBox(height: 18), action!],
          ],
        ),
      ),
    );
  }
}

/// An on and off switch in the size the rest of the app is drawn in.
class Toggle extends StatelessWidget {
  final bool value;
  final void Function(bool)? onChanged;
  const Toggle({super.key, required this.value, required this.onChanged});
  @override
  Widget build(BuildContext context) {
    final t = Tone.of(context);
    return Semantics(
      toggled: value,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onChanged == null ? null : () => onChanged!(!value),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 2),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 150),
            curve: Curves.easeOut,
            width: 38,
            height: 22,
            padding: const EdgeInsets.all(2),
            decoration: BoxDecoration(
              color: value ? t.accent : t.track,
              borderRadius: BorderRadius.circular(11),
              border: Border.all(color: value ? t.accent : t.line),
            ),
            child: AnimatedAlign(
              duration: const Duration(milliseconds: 150),
              curve: Curves.easeOut,
              alignment: value ? Alignment.centerRight : Alignment.centerLeft,
              child: Container(
                width: 16,
                height: 16,
                decoration: BoxDecoration(
                  color: value ? t.onAccent : (t.dark ? t.muted : Colors.white),
                  shape: BoxShape.circle,
                  boxShadow: [
                    BoxShadow(color: Colors.black.withValues(alpha: 0.18), blurRadius: 2, offset: const Offset(0, 1)),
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

/// Asks for a line of text. Null when the user thought better of it.
Future<String?> askText(BuildContext context, String title, String value, {String? hint, String action = 'Save'}) {
  final c = TextEditingController(text: value);
  final dot = value.lastIndexOf('.');
  c.selection = TextSelection(baseOffset: 0, extentOffset: dot > 0 ? dot : value.length);
  return showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: SizedBox(
        width: 420,
        child: TextField(
          controller: c,
          autofocus: true,
          decoration: InputDecoration(hintText: hint),
          onSubmitted: (v) => Navigator.pop(context, v.trim().isEmpty ? null : v.trim()),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          onPressed: () => Navigator.pop(context, c.text.trim().isEmpty ? null : c.text.trim()),
          child: Text(action),
        ),
      ],
    ),
  );
}
