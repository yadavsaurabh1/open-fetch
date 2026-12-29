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
import 'dart:io';
import 'dart:typed_data';

import 'package:openfetch_engine/src/core/rss.dart';
import 'package:openfetch_engine/src/core/settings.dart';
import 'package:openfetch_engine/src/core/store.dart';
import 'package:openfetch_engine/src/core/xml.dart';
import 'package:test/test.dart';

Uint8List b(String s) => utf8.encode(s);

final root = Platform.isWindows ? r'C:\of' : '/of';

void main() {
  group('settings', () {
    test('defaults are fine and survive saving', () {
      final s = Settings(root)
        ..rules = [Schedule(from: 60, to: 120, down: 5)]
        ..folders = {'video': '$root${Platform.pathSeparator}v'}
        ..ratio = 1.5;
      expect(s.check(), null);
      final back = Settings.fromJson(jsonDecode(jsonEncode(s.toJson())) as Map<String, dynamic>, '${root}2');
      expect(jsonEncode(back.toJson()), jsonEncode(s.toJson()));
      expect(Settings.fromJson({}, root).check(), null, reason: 'an empty file gives the defaults');
    });

    test('nonsense is refused with words', () {
      expect((Settings('relative')).check(), contains('folder'));
      expect((Settings(root)..conns = 0).check(), contains('Connections'));
      expect((Settings(root)..active = 99).check(), contains('at a time'));
      expect((Settings(root)..warpAddress = 'nowhere').check(), contains('WARP'));
      expect((Settings(root)..warpTorrents = Warp.fallback).check(), contains('Torrents'));
      expect((Settings(root)..encryption = 'maybe').check(), contains('encryption'));
      expect((Settings(root)..rules = [Schedule(from: 1440)]).check(), contains('schedule'));
      expect((Settings(root)..down = -1).check(), contains('negative'));
    });

    test('the schedule: days, past midnight, first entry wins', () {
      final night = Schedule(
        from: 23 * 60,
        to: 6 * 60,
        down: 100,
        days: [false, true, false, false, false, false, false],
      );
      final s = Settings(root)
        ..down = 7
        ..rules = [night, Schedule(from: 0, to: 12 * 60, pause: true), Schedule(on: false, from: 0, to: 1439, down: 1)];
      // 4 Jan 2027 is a Monday
      expect(s.at(DateTime(2027, 1, 4, 23, 30)).down, 100);
      expect(s.at(DateTime(2027, 1, 5, 5, 59)).down, 100, reason: 'Tuesday morning still belongs to Monday night');
      expect((s.at(DateTime(2027, 1, 5, 6, 0)).paused, s.at(DateTime(2027, 1, 5, 6, 0)).rule), (true, 1));
      expect(s.at(DateTime(2027, 1, 5, 23, 30)).down, 7, reason: 'Tuesday night is not in it');
      expect((s.at(DateTime(2027, 1, 6, 13, 0)).down, s.at(DateTime(2027, 1, 6, 13, 0)).rule), (7, -1));
    });

    test('kinds of files', () {
      expect(
        [kindOf('a.MKV'), kindOf('b.tar.gz'), kindOf('c'), kindOf('d.xyz'), kindOf('e.pdf')],
        ['video', 'archives', 'other', 'other', 'documents'],
      );
    });
  });

  test('state files: written whole, damaged ones moved aside', () async {
    final dir = Directory.systemTemp.createTempSync('ofstore');
    final p = '${dir.path}/deep/x.json';
    expect(readJson(p), null);
    await writeJson(p, {'a': 1});
    await writeJson(p, {'a': 2});
    expect(readJson(p), {'a': 2});
    expect(File('$p.new').existsSync(), false);
    File(p).writeAsStringSync('{"a": ');
    expect((readJson(p), File(p).existsSync(), File('$p.damaged').existsSync()), (null, false, true));
    dir.deleteSync(recursive: true);
  });

  group('feeds', () {
    test('RSS with enclosures, magnets and odd dates', () {
      final f = parseFeed(
        b('''<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:torrent="http://xmlns.ezrss.it/0.1/"><channel><title>Linux &amp; more</title>
<item><title><![CDATA[Ubuntu 26.04 <desktop>]]></title><guid isPermaLink="false">g1</guid>
 <link>https://example.org/page/1</link><enclosure url="https://example.org/u.torrent" length="1234" type="application/x-bittorrent"/>
 <pubDate>Mon, 04 Jan 2027 10:00:00 +0530</pubDate></item>
<item><title>Debian 14</title><link>https://example.org/page/2</link>
 <torrent:magnetURI><![CDATA[magnet:?xt=urn:btih:abc&dn=x]]></torrent:magnetURI><torrent:contentLength>99</torrent:contentLength></item>
<item><title>Only a page</title><link>https://example.org/file.zip</link><pubDate>4 Jan 27 09:00 GMT</pubDate></item>
<item><title>Nothing to fetch</title></item>
</channel></rss>'''),
      );
      expect(f.title, 'Linux & more');
      expect(f.items.map((i) => (i.id, i.title, i.link, i.size)).toList(), [
        ('g1', 'Ubuntu 26.04 <desktop>', 'https://example.org/u.torrent', 1234),
        ('magnet:?xt=urn:btih:abc&dn=x', 'Debian 14', 'magnet:?xt=urn:btih:abc&dn=x', 99),
        ('https://example.org/file.zip', 'Only a page', 'https://example.org/file.zip', 0),
      ]);
      expect(f.items[0].at, DateTime.utc(2027, 1, 4, 4, 30).millisecondsSinceEpoch);
      expect(
        (f.items[0].page, f.items[2].at),
        ('https://example.org/page/1', DateTime.utc(2027, 1, 4, 9).millisecondsSinceEpoch),
      );
    });

    test('Atom', () {
      final f = parseFeed(
        b(
          '''<feed xmlns="http://www.w3.org/2005/Atom"><title>Releases</title>
<entry><title>v1 &#8211; first</title><id>tag:1</id><updated>2027-01-04T10:00:00Z</updated>
 <link rel="alternate" href="https://example.org/v1"/><link rel="enclosure" href="https://example.org/v1.iso" length="5"/></entry></feed>''',
        ),
      );
      expect(
        (f.title, f.items.single.id, f.items.single.title, f.items.single.link),
        ('Releases', 'tag:1', 'v1 – first', 'https://example.org/v1.iso'),
      );
      expect(f.items.single.at, DateTime.utc(2027, 1, 4, 10).millisecondsSinceEpoch);
    });

    test('things that are not feeds, and broken ones', () {
      for (final s in ['', 'hello', '<html><body><item><link>x</link></item></body></html>', '{"a":1}', '<rss']) {
        expect(() => parseFeed(b(s)), throwsFormatException, reason: s);
      }
      // a tag that is never closed and one that is closed twice
      final f = parseFeed(
        b(
          '<rss><channel><title>T</title><item><title>A<br></title><link>http://a/x</link></item></item><item><title>B</title><link>http://a/y</link></item></channel></rss>',
        ),
      );
      expect(f.items.map((i) => i.title), ['A', 'B']);
      expect(readXml('<a>${'<b>' * 500}</a>'), null, reason: 'nesting without end is refused');
      final latin = Uint8List.fromList([
        ...'<?xml version="1.0" encoding="ISO-8859-1"?><rss><channel><title>Caf'.codeUnits,
        0xe9,
        ...'</title></channel></rss>'.codeUnits,
      ]);
      expect(parseFeed(latin).title, 'Café');
    });

    test('rules', () {
      final r = FeedRule(include: 'ubuntu 26.04', exclude: 'beta server');
      expect(
        [
          r.matches('Ubuntu 26.04 Desktop'),
          r.matches('ubuntu 25.10'),
          r.matches('Ubuntu 26.04 BETA'),
          r.matches('Ubuntu 26.04 Server'),
        ],
        [true, false, false, false],
      );
      final p = FeedRule(include: r'/s\d+e\d+.*1080p/');
      expect([p.matches('Show S01E02 1080p'), p.matches('Show S01E02 720p')], [true, false]);
      expect(FeedRule(include: '').check(), contains('what to look for'));
      expect(FeedRule(include: '/(/').check(), contains('pattern'));
      expect(FeedRule(include: '/(/').matches('('), false);
    });
  });
}
