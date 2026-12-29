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

import 'bencode.dart';
import 'sha1.dart';

String hex(List<int> b) => [for (final x in b) x.toRadixString(16).padLeft(2, '0')].join();

Uint8List? unhex(String s) {
  if (s.length.isOdd || !RegExp(r'^[0-9a-fA-F]*$').hasMatch(s)) return null;
  return Uint8List.fromList([for (var i = 0; i < s.length; i += 2) int.parse(s.substring(i, i + 2), radix: 16)]);
}

class TorrentFile {
  final List<String> path;
  final int size, offset;

  /// Filler between files (BEP 47). It is all zeroes and never written.
  final bool padding;
  const TorrentFile(this.path, this.size, this.offset, {this.padding = false});
}

/// What a torrent contains: the "info" part, which peers can also send us for a magnet link.
class TorrentInfo {
  final Uint8List raw, hash, _pieces;
  final String name;
  final int pieceSize, size;
  final List<TorrentFile> files;

  /// Only the torrent's own trackers may hand out peers (BEP 27).
  final bool private;

  TorrentInfo._(this.raw, this.hash, this._pieces, this.name, this.pieceSize, this.size, this.files, this.private);

  int get pieces => _pieces.length ~/ 20;
  Uint8List hashOf(int piece) => Uint8List.sublistView(_pieces, piece * 20, piece * 20 + 20);
  int sizeOf(int piece) => piece == pieces - 1 ? size - piece * pieceSize : pieceSize;

  factory TorrentInfo.parse(Uint8List raw) {
    final m = Bencode.decode(raw);
    if (m is! Map<String, Object>) throw const FormatException('Not a torrent');
    final pieceSize = m['piece length'], pieces = m['pieces'];
    if (pieceSize is! int || pieceSize < 1024 || pieceSize > 1 << 28) {
      throw const FormatException('The piece size makes no sense');
    }
    if (pieces is! Uint8List) {
      throw const FormatException('This torrent only has the newer v2 format, which is not supported yet');
    }
    final name = _text(m['name.utf-8'] ?? m['name']) ?? '';
    final files = <TorrentFile>[];
    var at = 0;
    void add(List<String> path, Object? size, Object? attr) {
      if (size is! int || size < 0 || size > 1 << 50) throw const FormatException('A file size makes no sense');
      files.add(TorrentFile(path, size, at, padding: attr is Uint8List && attr.contains(0x70)));
      at += size;
    }

    final list = m['files'];
    if (list is List<Object>) {
      for (final f in list) {
        if (f is! Map<String, Object>) throw const FormatException('A file entry is damaged');
        final parts = f['path.utf-8'] ?? f['path'];
        if (parts is! List<Object> || parts.isEmpty) throw const FormatException('A file has no name');
        add([name, for (final p in parts) _text(p) ?? '_'], f['length'], f['attr']);
      }
    } else {
      add([name], m['length'], null);
    }
    if (pieces.length % 20 != 0 || pieces.length ~/ 20 != (at + pieceSize - 1) ~/ pieceSize || at == 0) {
      throw const FormatException('The pieces do not add up to the files');
    }
    return TorrentInfo._(raw, sha1(raw), pieces, name, pieceSize, at, files, m['private'] == 1);
  }
}

String? _text(Object? v) => v is Uint8List ? utf8.decode(v, allowMalformed: true) : null;

/// A .torrent file or a magnet link: what to get, and where to ask for it.
class Source {
  final Uint8List hash;
  final String? name;
  final TorrentInfo? info;
  final List<List<String>> trackers;
  final List<String> webSeeds, peers;
  const Source(
    this.hash, {
    this.name,
    this.info,
    this.trackers = const [],
    this.webSeeds = const [],
    this.peers = const [],
  });

  factory Source.file(Uint8List bytes) {
    final ({Object value, int end, Map<String, (int, int)> spans}) d;
    try {
      d = Bencode.partial(bytes);
    } on FormatException {
      throw const FormatException('This is not a torrent file');
    }
    final m = d.value, at = d.spans['info'];
    if (m is! Map<String, Object> || at == null) throw const FormatException('This is not a torrent file');
    final info = TorrentInfo.parse(Uint8List.fromList(Uint8List.sublistView(bytes, at.$1, at.$2)));
    final tiers = <List<String>>[];
    if (m['announce-list'] case final List<Object> l) {
      for (final t in l.whereType<List<Object>>()) {
        final urls = [for (final u in t) ?_text(u)];
        if (urls.isNotEmpty) tiers.add(urls);
      }
    }
    if (tiers.isEmpty) {
      if (_text(m['announce']) case final u?) tiers.add([u]);
    }
    final seeds = switch (m['url-list']) {
      final Uint8List one when one.isNotEmpty => [_text(one)!],
      final List<Object> many => [for (final u in many) ?_text(u)],
      _ => <String>[],
    };
    return Source(info.hash, name: info.name, info: info, trackers: tiers, webSeeds: seeds);
  }

  factory Source.magnet(String link) {
    const bad = FormatException('This is not a magnet link');
    final Map<String, List<String>> q;
    try {
      final u = Uri.parse(link.trim());
      if (u.scheme != 'magnet') throw bad;
      q = u.queryParametersAll;
    } on ArgumentError {
      throw bad;
    }
    Uint8List? hash;
    for (final MapEntry(:key, :value) in q.entries) {
      if (key != 'xt' && !key.startsWith('xt.')) continue;
      for (final x in value) {
        final id = x.toLowerCase().startsWith('urn:btih:') ? x.substring(9) : '';
        final h = id.length == 32 ? _base32(id) : unhex(id);
        if (h?.length == 20) hash ??= h;
      }
    }
    if (hash == null) {
      throw q.values.any((v) => v.any((x) => x.startsWith('urn:btmh:')))
          ? const FormatException('This torrent only has the newer v2 format, which is not supported yet')
          : bad;
    }
    return Source(
      hash,
      name: q['dn']?.first,
      trackers: [
        for (final t in {...?q['tr']}) [t],
      ],
      webSeeds: q['ws'] ?? const [],
      peers: q['x.pe'] ?? const [],
    );
  }
}

Uint8List? _base32(String s) {
  const letters = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';
  final out = <int>[];
  var bits = 0, have = 0;
  for (final c in s.toUpperCase().split('')) {
    final v = letters.indexOf(c);
    if (v < 0) return null;
    bits = (bits << 5 | v) & 0xfff;
    if ((have += 5) >= 8) out.add(bits >> (have -= 8) & 0xff);
  }
  return Uint8List.fromList(out);
}
