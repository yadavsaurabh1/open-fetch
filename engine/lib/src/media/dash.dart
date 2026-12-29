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

import 'dart:math';

import '../core/xml.dart';
import 'hls.dart';

const _most = 100000;
const _tooMany = StreamProblem('The stream list names more pieces than OpenFetch takes');

class DashPiece {
  final Uri url;

  /// Only a stretch of the address, when the piece is part of a bigger file: first and last byte.
  final int? from, to;
  const DashPiece(this.url, [this.from, this.to]);
}

/// One quality of a stream, picture or sound.
class Rep {
  final String id, codecs, mime, lang;
  final int width, height, bandwidth;
  final double frames;
  final bool protected;

  /// In the order they play. What has to stand in front of the others comes first, when there is such a piece.
  final List<DashPiece> pieces;
  const Rep(
    this.id,
    this.pieces, {
    this.codecs = '',
    this.mime = '',
    this.lang = '',
    this.width = 0,
    this.height = 0,
    this.bandwidth = 0,
    this.frames = 0,
    this.protected = false,
  });
}

class Mpd {
  /// How long the listed pieces play. 0 when the list does not say.
  final double seconds;
  final bool live;
  final List<Rep> video, audio;
  const Mpd(this.seconds, this.live, this.video, this.audio);
}

bool looksLikeDash(String? contentType, Uri at) {
  final t = (contentType ?? '').toLowerCase();
  return t.contains('dash+xml') || at.path.toLowerCase().endsWith('.mpd');
}

Mpd readMpd(String text, Uri at) {
  final root = readXml(text);
  if (root == null || root.name != 'MPD') throw const StreamProblem('This is not a stream list');
  final live = root.attributes['type'] == 'dynamic';
  final whole = _seconds(root.attributes['mediaPresentationDuration']);
  final periods = root.all('Period').toList();
  if (periods.isEmpty) throw const StreamProblem('The stream list is empty');

  final spans = <double>[];
  double? clock = 0;
  for (var i = 0; i < periods.length; i++) {
    final start = _seconds(periods[i].attributes['start']) ?? clock;
    var span = _seconds(periods[i].attributes['duration']);
    if (span == null && start != null) {
      final end = i + 1 < periods.length ? _seconds(periods[i + 1].attributes['start']) : whole;
      if (end != null && end > start) span = end - start;
    }
    spans.add(span ?? 0);
    clock = span == null || start == null ? null : start + span;
  }

  var video = <Rep>[], audio = <Rep>[];
  var seconds = 0.0, all = true;
  for (var i = 0; i < periods.length; i++) {
    final (v, a) = _period(root, periods[i], at, spans[i], live);
    if (video.isEmpty && audio.isEmpty) {
      video = v;
      audio = a;
    } else if (_same([...video, ...audio], [...v, ...a])) {
      _append(video, v);
      _append(audio, a);
    } else {
      all = false;
      break;
    }
    seconds += spans[i];
  }
  if (video.isEmpty && audio.isEmpty) throw const StreamProblem('The stream list names no quality');
  video.sort((a, b) => a.height != b.height ? b.height - a.height : b.bandwidth - a.bandwidth);
  audio.sort((a, b) => b.bandwidth - a.bandwidth);
  return Mpd(all && whole != null ? whole : seconds, live, video, audio);
}

bool _same(List<Rep> a, List<Rep> b) {
  final ids = {for (final r in a) r.id};
  return ids.length == a.length && b.length == a.length && ids.containsAll(b.map((r) => r.id));
}

void _append(List<Rep> to, List<Rep> more) {
  for (final r in to) {
    final next = more.firstWhere((m) => m.id == r.id).pieces;
    final first = r.pieces.first;
    // A later part usually repeats the start piece of the first, and one copy is enough.
    final again = next.first.url == first.url && next.first.from == first.from && next.first.to == first.to;
    if (r.pieces.length + next.length > _most) throw _tooMany;
    r.pieces.addAll(again ? next.skip(1) : next);
  }
}

(List<Rep>, List<Rep>) _period(Node mpd, Node period, Uri at, double span, bool live) {
  final video = <Rep>[], audio = <Rep>[];
  for (final set in period.all('AdaptationSet')) {
    // Fast forward pictures, not a quality of the film.
    if (set.all('EssentialProperty').any((e) => (e.attributes['schemeIdUri'] ?? '').contains('trickmode'))) continue;
    for (final rep in set.all('Representation')) {
      final path = [mpd, period, set, rep];
      String own(String name) => rep.attributes[name] ?? set.attributes[name] ?? '';
      final mime = own('mimeType'), codecs = own('codecs');
      final height = int.tryParse(own('height')) ?? 0;
      final named = set.attributes['contentType'] ?? set.child('ContentComponent')?.attributes['contentType'];
      final kind = _kind((named ?? mime.split('/').first).toLowerCase(), codecs, height);
      if (kind == null) continue;
      final id = rep.attributes['id'] ?? '';
      final bandwidth = int.tryParse(own('bandwidth')) ?? 0;
      final pieces = _pieces(path, at, id, bandwidth, span, live);
      if (pieces.isEmpty) continue;
      final rate = own('frameRate').split('/');
      final per = rate.length > 1 ? double.tryParse(rate[1]) ?? 1 : 1;
      (kind == 'video' ? video : audio).add(
        Rep(
          id,
          pieces,
          codecs: codecs,
          mime: mime,
          lang: own('lang'),
          width: int.tryParse(own('width')) ?? 0,
          height: height,
          bandwidth: bandwidth,
          frames: per > 0 ? (double.tryParse(rate[0]) ?? 0) / per : 0,
          protected: path.any((n) => n.child('ContentProtection') != null),
        ),
      );
    }
  }
  return (video, audio);
}

String? _kind(String named, String codecs, int height) {
  if (named == 'video' || named == 'audio') return named;
  if (named == 'text' || named == 'image') return null;
  if (height > 0 || RegExp(r'avc|hvc|hev|vp0|vp8|vp9|av01|dvh').hasMatch(codecs)) return 'video';
  if (RegExp(r'mp4a|opus|ac-3|ec-3|vorbis|flac|dts').hasMatch(codecs)) return 'audio';
  return null;
}

List<DashPiece> _pieces(List<Node> path, Uri at, String id, int bandwidth, double span, bool live) {
  var base = at, named = false;
  for (final n in path) {
    final b = n.child('BaseURL')?.text ?? '';
    if (b.isEmpty) continue;
    base = _join(base, b);
    named = true;
  }
  final templates = [for (final n in path) ?n.child('SegmentTemplate')];
  if (templates.isNotEmpty) return _template(templates, base, id, bandwidth, span, live);
  final lists = [for (final n in path) ?n.child('SegmentList')];
  if (lists.isNotEmpty) return _list(lists, base);
  return named ? [DashPiece(base)] : [];
}

/// [templates] runs from the outer element to the inner one, and the inner one wins.
List<DashPiece> _template(List<Node> templates, Uri base, String id, int bandwidth, double span, bool live) {
  String? a(String name) => templates.map((t) => t.attributes[name]).nonNulls.lastOrNull;
  final timescale = max(1, int.tryParse(a('timescale') ?? '') ?? 1);
  final media = a('media'), init = a('initialization');
  var number = int.tryParse(a('startNumber') ?? '') ?? 1;
  final out = <DashPiece>[];
  if (init != null) out.add(DashPiece(_join(base, _fill(init, id, bandwidth, number, 0))));
  if (media == null) return out;
  void add(int time) {
    if (out.length >= _most) throw _tooMany;
    out.add(DashPiece(_join(base, _fill(media, id, bandwidth, number++, time))));
  }

  final line = templates.map((t) => t.child('SegmentTimeline')).nonNulls.lastOrNull;
  if (line != null) {
    final offset = int.tryParse(a('presentationTimeOffset') ?? '') ?? 0;
    final end = span > 0 ? offset + span * timescale : null;
    final marks = line.all('S').toList();
    var time = 0;
    for (var i = 0; i < marks.length; i++) {
      final s = marks[i].attributes;
      time = int.tryParse(s['t'] ?? '') ?? time;
      final d = int.tryParse(s['d'] ?? '') ?? 0;
      if (d <= 0) continue;
      final r = int.tryParse(s['r'] ?? '') ?? 0;
      if (r >= _most) throw _tooMany;
      var n = r + 1;
      if (r < 0) {
        final next = i + 1 < marks.length ? int.tryParse(marks[i + 1].attributes['t'] ?? '') : null;
        final until = next ?? end;
        n = until == null || until <= time ? 1 : ((until - time) / d - 1e-9).ceil();
      }
      if (n > _most - out.length) throw _tooMany;
      for (var k = 0; k < n; k++, time += d) {
        add(time);
      }
    }
    return out;
  }

  final d = double.tryParse(a('duration') ?? '') ?? 0;
  if (d <= 0 || !d.isFinite) return out;
  if (span <= 0) {
    if (live) return out;
    throw const StreamProblem('The stream list does not say how long the stream is');
  }
  // Rounding in the division must not add a piece that is not there.
  final count = span * timescale / d - 1e-9;
  if (!(count <= _most)) throw _tooMany;
  for (var k = 0; k < count.ceil(); k++) {
    add((k * d).round());
  }
  return out;
}

String _fill(String s, String id, int bandwidth, int number, int time) =>
    s.replaceAllMapped(RegExp(r'\$(?:(RepresentationID|Number|Bandwidth|Time)(?:%0(\d+)d)?)?\$'), (m) {
      final v = switch (m[1]) {
        null => r'$',
        'RepresentationID' => id,
        'Number' => '$number',
        'Bandwidth' => '$bandwidth',
        _ => '$time',
      };
      return v.padLeft(min(int.tryParse(m[2] ?? '') ?? 0, 20), '0');
    });

List<DashPiece> _list(List<Node> lists, Uri base) {
  final out = <DashPiece>[];
  final init = lists.map((l) => l.child('Initialization')).nonNulls.lastOrNull;
  if (init != null) out.add(_piece(base, init.attributes['sourceURL'], init.attributes['range']));
  for (final s in lists.last.all('SegmentURL')) {
    if (out.length >= _most) throw _tooMany;
    out.add(_piece(base, s.attributes['media'], s.attributes['mediaRange']));
  }
  return out;
}

DashPiece _piece(Uri base, String? url, String? range) {
  final m = RegExp(r'^\s*(\d+)-(\d+)\s*$').firstMatch(range ?? '');
  return DashPiece(
    url == null ? base : _join(base, url),
    m == null ? null : int.tryParse(m[1]!),
    m == null ? null : int.tryParse(m[2]!),
  );
}

Uri _join(Uri base, String s) {
  try {
    return base.resolve(s.trim());
  } on FormatException {
    throw const StreamProblem('The stream list has an address that cannot be read');
  }
}

/// A length of time as ISO 8601 writes it: PT1H2M3.5S.
double? _seconds(String? s) {
  final m = RegExp(r'^P(?:([\d.]+)Y)?(?:([\d.]+)M)?(?:([\d.]+)D)?(?:T(?:([\d.]+)H)?(?:([\d.]+)M)?(?:([\d.]+)S)?)?$')
      .firstMatch(s?.trim() ?? '');
  if (m == null) return null;
  double n(int i, double each) => (double.tryParse(m[i] ?? '') ?? 0) * each;
  final out = n(1, 31536000) + n(2, 2592000) + n(3, 86400) + n(4, 3600) + n(5, 60) + n(6, 1);
  return out.isFinite ? out : null;
}
