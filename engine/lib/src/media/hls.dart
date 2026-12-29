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

import 'dart:typed_data';

/// One quality of a stream, as its list of qualities names it.
class Variant {
  final Uri url;
  final int bandwidth, width, height;
  final String codecs, audio;
  final double frames;
  const Variant(
    this.url, {
    this.bandwidth = 0,
    this.width = 0,
    this.height = 0,
    this.codecs = '',
    this.audio = '',
    this.frames = 0,
  });

  bool get audioOnly =>
      height == 0 &&
      codecs.isNotEmpty &&
      !codecs.contains('avc') &&
      !codecs.contains('hvc') &&
      !codecs.contains('hev') &&
      !codecs.contains('vp0') &&
      !codecs.contains('av01');
}

/// A separate sound track that goes with some of the qualities.
class Track {
  final String group, name, language;
  final Uri? url;
  final bool usual;
  const Track(this.group, this.name, this.language, this.url, this.usual);
}

class Master {
  final List<Variant> variants;
  final List<Track> audio;
  const Master(this.variants, this.audio);
}

class Key {
  final Uri url;
  final Uint8List? iv;
  const Key(this.url, this.iv);
}

class Segment {
  final Uri url;
  final double seconds;

  /// Only a stretch of the address, when the stream is one big file: first byte and length.
  final int from, length;
  final Key? key;
  final int number;
  const Segment(this.url, this.seconds, this.number, {this.from = -1, this.length = -1, this.key});
}

class Playlist {
  final List<Segment> segments;

  /// What has to stand in front of the segments for them to play, with fragmented MP4.
  final Segment? start;
  final bool ended;
  const Playlist(this.segments, this.start, this.ended);

  double get seconds => segments.fold(0, (a, s) => a + s.seconds);
}

class StreamProblem implements Exception {
  final String text;
  const StreamProblem(this.text);
  @override
  String toString() => text;
}

/// The settings on a tag line: NAME=value,NAME="value, with commas".
Map<String, String> attributes(String s) {
  final out = <String, String>{};
  for (final m in RegExp(r'([A-Z0-9-]+)=("[^"]*"|[^,]*)').allMatches(s)) {
    var v = m[2]!;
    if (v.startsWith('"')) v = v.substring(1, v.length - 1);
    out[m[1]!] = v;
  }
  return out;
}

bool isMaster(String text) => text.contains('#EXT-X-STREAM-INF');

List<String> _lines(String text) {
  final lines = [for (final l in text.split('\n')) l.trim()];
  if (lines.isEmpty || !lines.first.startsWith('#EXTM3U')) throw const StreamProblem('This is not a stream list');
  return lines;
}

Master readMaster(String text, Uri at) {
  final lines = _lines(text);
  final variants = <Variant>[], audio = <Track>[];
  for (var i = 0; i < lines.length; i++) {
    final l = lines[i];
    if (l.startsWith('#EXT-X-MEDIA:')) {
      final a = attributes(l.substring(13));
      if (a['TYPE'] == 'AUDIO') {
        audio.add(
          Track(
            a['GROUP-ID'] ?? '',
            a['NAME'] ?? '',
            a['LANGUAGE'] ?? '',
            a['URI'] == null ? null : at.resolve(a['URI']!),
            a['DEFAULT'] == 'YES',
          ),
        );
      }
    } else if (l.startsWith('#EXT-X-STREAM-INF:')) {
      final a = attributes(l.substring(18));
      var next = i + 1;
      while (next < lines.length && (lines[next].isEmpty || lines[next].startsWith('#'))) {
        next++;
      }
      if (next >= lines.length) break;
      final size = (a['RESOLUTION'] ?? '').split('x');
      variants.add(
        Variant(
          at.resolve(lines[next]),
          bandwidth: int.tryParse(a['AVERAGE-BANDWIDTH'] ?? a['BANDWIDTH'] ?? '') ?? 0,
          width: size.length == 2 ? int.tryParse(size[0]) ?? 0 : 0,
          height: size.length == 2 ? int.tryParse(size[1]) ?? 0 : 0,
          codecs: a['CODECS'] ?? '',
          audio: a['AUDIO'] ?? '',
          frames: double.tryParse(a['FRAME-RATE'] ?? '') ?? 0,
        ),
      );
      i = next;
    }
  }
  if (variants.isEmpty) throw const StreamProblem('The stream list names no quality');
  return Master(variants, audio);
}

Uint8List? _hex(String? s) {
  if (s == null) return null;
  if (s.startsWith('0x') || s.startsWith('0X')) s = s.substring(2);
  s = s.padLeft(32, '0');
  if (s.length != 32) return null;
  final out = Uint8List(16);
  for (var i = 0; i < 16; i++) {
    final b = int.tryParse(s.substring(2 * i, 2 * i + 2), radix: 16);
    if (b == null) return null;
    out[i] = b;
  }
  return out;
}

Playlist readPlaylist(String text, Uri at) {
  final lines = _lines(text);
  final segments = <Segment>[];
  Segment? start;
  Key? key;
  var number = 0, seconds = 0.0, from = -1, length = -1, lastEnd = 0, ended = false;
  for (final l in lines) {
    if (l.isEmpty) continue;
    if (l.startsWith('#EXT-X-MEDIA-SEQUENCE:')) {
      number = int.tryParse(l.substring(22)) ?? 0;
    } else if (l.startsWith('#EXTINF:')) {
      seconds = double.tryParse(l.substring(8).split(',').first) ?? 0;
    } else if (l.startsWith('#EXT-X-BYTERANGE:')) {
      final p = l.substring(17).split('@');
      length = int.tryParse(p[0]) ?? -1;
      from = p.length > 1 ? int.tryParse(p[1]) ?? 0 : lastEnd;
    } else if (l.startsWith('#EXT-X-KEY:')) {
      final a = attributes(l.substring(11));
      final method = a['METHOD'] ?? 'NONE';
      if (method == 'NONE') {
        key = null;
      } else if (method == 'AES-128' && a['URI'] != null) {
        key = Key(at.resolve(a['URI']!), _hex(a['IV']));
      } else {
        throw StreamProblem(
          method == 'SAMPLE-AES' || method == 'SAMPLE-AES-CTR'
              ? 'This stream is copy protected (DRM). OpenFetch does not download those.'
              : 'This stream is locked in a way OpenFetch does not know: $method',
        );
      }
    } else if (l.startsWith('#EXT-X-MAP:')) {
      final a = attributes(l.substring(11));
      if (a['URI'] != null) {
        final r = (a['BYTERANGE'] ?? '').split('@');
        start = Segment(
          at.resolve(a['URI']!),
          0,
          -1,
          length: r.first.isEmpty ? -1 : int.tryParse(r.first) ?? -1,
          from: r.first.isEmpty ? -1 : (r.length > 1 ? int.tryParse(r[1]) ?? 0 : 0),
          key: null,
        );
      }
    } else if (l.startsWith('#EXT-X-ENDLIST')) {
      ended = true;
    } else if (!l.startsWith('#')) {
      segments.add(Segment(at.resolve(l), seconds, number, from: from, length: length, key: key));
      if (length >= 0) lastEnd = from + length;
      number++;
      seconds = 0;
      from = -1;
      length = -1;
    }
  }
  if (segments.isEmpty) throw const StreamProblem('The stream list is empty');
  return Playlist(segments, start, ended);
}

/// The start value a segment is unlocked with when its list gives none: its number, as 16 bytes.
Uint8List ivOf(Segment s) {
  final own = s.key?.iv;
  if (own != null) return own;
  final out = Uint8List(16);
  ByteData.sublistView(out).setUint64(8, s.number);
  return out;
}
