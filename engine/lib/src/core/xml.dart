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

/// One element of a document. Names are kept without their prefix: torrent:magnetURI is magnetURI.
class Node {
  final String name;
  final attributes = <String, String>{};
  final children = <Node>[];
  final _text = StringBuffer();
  Node(this.name);

  String get text => _text.toString().trim();
  Node? child(String name) => children.where((c) => c.name == name).firstOrNull;
  Iterable<Node> all(String name) => children.where((c) => c.name == name);
  String textOf(String name) => child(name)?.text ?? '';
}

const _named = {'amp': '&', 'lt': '<', 'gt': '>', 'quot': '"', 'apos': "'", 'nbsp': ' '};

String _plain(String s) => s.replaceAllMapped(RegExp(r'&(#x[0-9a-fA-F]+|#\d+|\w+);'), (m) {
  final e = m[1]!;
  if (e.startsWith('#')) {
    final n = e[1] == 'x' ? int.tryParse(e.substring(2), radix: 16) : int.tryParse(e.substring(1));
    return n == null || n > 0x10ffff ? m[0]! : String.fromCharCode(n);
  }
  return _named[e] ?? m[0]!;
});

String _local(String name) => name.substring(name.indexOf(':') + 1);

String decodeText(Uint8List b) {
  final head = latin1.decode(b.sublist(0, b.length < 200 ? b.length : 200));
  final named = RegExp(r'''encoding=["']([\w-]+)["']''').firstMatch(head)?[1]?.toLowerCase() ?? 'utf-8';
  if (named.startsWith('iso-8859') || named.startsWith('windows-125') || named == 'latin1') return latin1.decode(b);
  if (b.length > 1 && (b[0] == 0xff && b[1] == 0xfe || b[0] == 0xfe && b[1] == 0xff)) {
    final little = b[0] == 0xff;
    return String.fromCharCodes([
      for (var i = 2; i + 1 < b.length; i += 2) little ? b[i] | b[i + 1] << 8 : b[i] << 8 | b[i + 1],
    ]);
  }
  return utf8.decode(b, allowMalformed: true);
}

/// Reads a document the forgiving way that feeds need: a tag that is never closed, or closed
/// twice, does not end the reading. Null when there is no element at all.
Node? readXml(String s) {
  final root = Node('');
  final open = [root];
  var i = 0;
  while (i < s.length) {
    final lt = s.indexOf('<', i);
    if (lt < 0) {
      open.last._text.write(_plain(s.substring(i)));
      break;
    }
    if (lt > i) open.last._text.write(_plain(s.substring(i, lt)));
    if (s.startsWith('<!--', lt)) {
      final end = s.indexOf('-->', lt);
      i = end < 0 ? s.length : end + 3;
    } else if (s.startsWith('<![CDATA[', lt)) {
      final end = s.indexOf(']]>', lt);
      open.last._text.write(s.substring(lt + 9, end < 0 ? s.length : end));
      i = end < 0 ? s.length : end + 3;
    } else if (s.startsWith('<?', lt) || s.startsWith('<!', lt)) {
      final end = s.indexOf('>', lt);
      i = end < 0 ? s.length : end + 1;
    } else {
      final end = _tagEnd(s, lt);
      if (end < 0) break;
      var tag = s.substring(lt + 1, end);
      i = end + 1;
      if (tag.startsWith('/')) {
        final name = _local(tag.substring(1).trim());
        final at = open.lastIndexWhere((n) => n.name == name);
        if (at > 0) open.removeRange(at, open.length);
        continue;
      }
      final alone = tag.endsWith('/');
      if (alone) tag = tag.substring(0, tag.length - 1);
      final m = RegExp(r'^\s*([^\s]+)').firstMatch(tag);
      if (m == null) continue;
      final n = Node(_local(m[1]!));
      for (final a in RegExp(r'''([^\s=]+)\s*=\s*("([^"]*)"|'([^']*)'|[^\s]+)''').allMatches(tag.substring(m.end))) {
        n.attributes[_local(a[1]!)] = _plain(a[3] ?? a[4] ?? a[2]!);
      }
      open.last.children.add(n);
      if (!alone) open.add(n);
      if (open.length > 200) return null;
    }
  }
  return root.children.firstOrNull;
}

int _tagEnd(String s, int from) {
  String? quote;
  for (var i = from + 1; i < s.length; i++) {
    final c = s[i];
    if (quote != null) {
      if (c == quote) quote = null;
    } else if (c == '"' || c == "'") {
      quote = c;
    } else if (c == '>') {
      return i;
    }
  }
  return -1;
}
