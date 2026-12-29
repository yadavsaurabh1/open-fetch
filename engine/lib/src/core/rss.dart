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

import 'dart:io';
import 'dart:typed_data';

import 'xml.dart';

/// What to take from a feed.
class FeedRule {
  String name;

  /// Words that all have to be in the title, or /a pattern/.
  String include;

  /// Any of these words rules a title out.
  String exclude;
  String dir;
  FeedRule({this.name = '', this.include = '', this.exclude = '', this.dir = ''});
  factory FeedRule.fromJson(Map<String, dynamic> m) => FeedRule(
    name: '${m['name'] ?? ''}',
    include: '${m['include'] ?? ''}',
    exclude: '${m['exclude'] ?? ''}',
    dir: '${m['dir'] ?? ''}',
  );
  Map<String, Object?> toJson() => {'name': name, 'include': include, 'exclude': exclude, 'dir': dir};

  bool sameAs(FeedRule o) => name == o.name && include == o.include && exclude == o.exclude && dir == o.dir;

  String? check() {
    for (final s in [include, exclude]) {
      if (_matcher(s) == null) return 'This pattern cannot be read: $s';
    }
    if (include.trim().isEmpty) return 'Say what to look for, or everything in the feed would be downloaded';
    return null;
  }

  bool matches(String title) {
    if (check() != null) return false;
    return _matcher(include)!(title, true) && !(exclude.trim().isNotEmpty && _matcher(exclude)!(title, false));
  }
}

bool Function(String title, bool all)? _matcher(String s) {
  s = s.trim();
  if (s.length > 2 && s.startsWith('/') && s.endsWith('/')) {
    try {
      final re = RegExp(s.substring(1, s.length - 1), caseSensitive: false);
      return (t, _) => re.hasMatch(t);
    } on FormatException {
      return null;
    }
  }
  final words = s.toLowerCase().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
  return (t, all) {
    t = t.toLowerCase();
    final n = words.where(t.contains).length;
    return all ? n == words.length : n > 0;
  };
}

class FeedItem {
  final String id, title;

  /// A magnet, a torrent file or any other file.
  final String link;
  final String page;
  final int size, at;
  bool added;
  FeedItem({
    required this.id,
    required this.title,
    required this.link,
    this.page = '',
    this.size = 0,
    this.at = 0,
    this.added = false,
  });
  factory FeedItem.fromJson(Map<String, dynamic> m) => FeedItem(
    id: '${m['id']}',
    title: '${m['title'] ?? ''}',
    link: '${m['link'] ?? ''}',
    page: '${m['page'] ?? ''}',
    size: m['size'] as int? ?? 0,
    at: m['at'] as int? ?? 0,
    added: m['added'] == true,
  );
  Map<String, Object?> toJson() => {
    'id': id,
    'title': title,
    'link': link,
    'page': page,
    'size': size,
    'at': at,
    'added': added,
  };
}

class Feed {
  String url, name, error = '';
  int minutes, checked = 0;
  bool on;
  List<FeedRule> rules;
  List<String> seen = [];
  List<FeedItem>? items;
  Feed(this.url, {this.name = '', this.minutes = 30, this.on = true, List<FeedRule>? rules}) : rules = rules ?? [];
  factory Feed.fromJson(Map<String, dynamic> m) =>
      Feed(
          '${m['url']}',
          name: '${m['name'] ?? ''}',
          minutes: m['minutes'] as int? ?? 30,
          on: m['on'] != false,
          rules: [for (final r in (m['rules'] as List? ?? const [])) FeedRule.fromJson((r as Map).cast())],
        )
        ..error = '${m['error'] ?? ''}'
        ..checked = m['checked'] as int? ?? 0
        ..seen = [...(m['seen'] as List? ?? const []).map((e) => '$e')]
        ..items = m['items'] == null
            ? null
            : [for (final i in m['items'] as List) FeedItem.fromJson((i as Map).cast())];
  Map<String, Object?> toJson() => {
    'url': url,
    'name': name,
    'minutes': minutes,
    'on': on,
    'rules': [for (final r in rules) r.toJson()],
    'error': error,
    'checked': checked,
    'seen': seen,
    'items': items == null ? null : [for (final i in items!) i.toJson()],
  };
}

/// Reads RSS and Atom. Throws [FormatException] for anything else.
({String title, List<FeedItem> items}) parseFeed(Uint8List bytes) {
  const not = FormatException('This is not a feed');
  if (bytes.length > 20 << 20) throw not;
  final doc = readXml(decodeText(bytes));
  if (doc == null || !const {'rss', 'feed', 'RDF'}.contains(doc.name)) throw not;
  final channel = doc.child('channel');
  final entries = [...?channel?.all('item'), ...doc.all('item'), ...doc.all('entry')];
  final title = (channel ?? doc).textOf('title');
  final items = <FeedItem>[];
  for (final e in entries) {
    var link = e.textOf('magnetURI'), page = '';
    var size = int.tryParse(e.textOf('contentLength')) ?? 0;
    for (final c in e.all('enclosure')) {
      if (link.isEmpty) link = c.attributes['url'] ?? '';
      final n = int.tryParse(c.attributes['length'] ?? '') ?? 0;
      if (size == 0 && n > 1) size = n;
    }
    for (final l in e.all('link')) {
      final to = ((l.attributes['href'] ?? '') + l.text).trim();
      if (to.isEmpty) continue;
      if (l.attributes['rel'] == 'enclosure' || to.startsWith('magnet:') || to.toLowerCase().endsWith('.torrent')) {
        if (link.isEmpty || to.startsWith('magnet:')) link = to;
      } else if (page.isEmpty) {
        page = to;
      }
    }
    if (link.isEmpty) link = page;
    if (link.isEmpty) continue;
    final name = e.textOf('title');
    final id = [e.textOf('guid'), e.textOf('id'), link, name].firstWhere((s) => s.isNotEmpty);
    final date = e.textOf('pubDate') + e.textOf('updated') + e.textOf('date');
    items.add(FeedItem(id: id, title: name, link: link, page: page, size: size, at: _date(date)));
  }
  return (title: title, items: items);
}

const _months = ['jan', 'feb', 'mar', 'apr', 'may', 'jun', 'jul', 'aug', 'sep', 'oct', 'nov', 'dec'];

int _date(String s) {
  s = s.trim();
  if (s.isEmpty) return 0;
  final iso = DateTime.tryParse(s);
  if (iso != null) return iso.millisecondsSinceEpoch;
  final m = RegExp(
    r'(\d{1,2})\s+([A-Za-z]{3})[a-z]*\s+(\d{2,4})\s+(\d{1,2}):(\d{2})(?::(\d{2}))?\s*([+-]\d{4}|[A-Z]+)?',
  ).firstMatch(s);
  if (m == null) return 0;
  final month = _months.indexOf(m[2]!.toLowerCase());
  if (month < 0) return 0;
  var year = int.parse(m[3]!);
  if (year < 100) year += year < 70 ? 2000 : 1900;
  var t = DateTime.utc(year, month + 1, int.parse(m[1]!), int.parse(m[4]!), int.parse(m[5]!), int.parse(m[6] ?? '0'));
  final zone = m[7];
  if (zone != null && (zone.startsWith('+') || zone.startsWith('-'))) {
    final off = Duration(hours: int.parse(zone.substring(1, 3)), minutes: int.parse(zone.substring(3)));
    t = zone.startsWith('+') ? t.subtract(off) : t.add(off);
  }
  return t.millisecondsSinceEpoch;
}

/// For callers that want a date header read the same way.
int httpDate(String s) {
  try {
    return HttpDate.parse(s).millisecondsSinceEpoch;
  } on Exception {
    return _date(s);
  }
}
