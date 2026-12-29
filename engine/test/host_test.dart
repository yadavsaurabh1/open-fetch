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

import 'package:openfetch_engine/openfetch_engine.dart';
import 'package:test/test.dart';

import 'fake_web.dart';
import 'partner.dart';

void main() {
  late Directory state, files;
  Engine? engine;
  setUp(() {
    state = Directory.systemTemp.createTempSync('ofh');
    files = Directory.systemTemp.createTempSync('ofhf');
  });
  tearDown(() async {
    await engine?.close();
    engine = null;
    state.deleteSync(recursive: true);
    files.deleteSync(recursive: true);
  });
  Map<String, Object?> rowOf(Engine e, String id) =>
      ((e.last?['rows'] as List?) ?? const [])
          .cast<Map>()
          .where((r) => r['id'] == id)
          .firstOrNull
          ?.cast<String, Object?>() ??
      const {};

  test('the app talks to the engine in its own isolate', () async {
    final f = await FakeWeb.start(3 << 20)
      ..speed = 1 << 20;
    addTearDown(f.stop);
    var e = engine = await Engine.start(state.path, files.path, local: true);
    final seen = await e.call<Map>('inspect', {'text': f.url});
    expect((seen['name'], seen['size']), ('data.bin', 3 << 20));
    final id = await e.call<String>('add', {'url': f.url});
    await until(
      'it runs',
      () => rowOf(e, id)['status'] == 'running' && (rowOf(e, id)['got'] as int) > 0,
      why: () => '${e.last}',
    );
    final d = await e.call<Map>('detail', {'id': id});
    expect(((d['connections'] as List).isNotEmpty, d['url']), (true, f.url));
    jsonEncode(d);

    await expectLater(
      e.call<String>('add', {'url': f.url}),
      throwsA(isA<EngineError>().having((x) => (x.code, x.id), 'code', ('twice', id))),
    );
    await expectLater(
      e.call<String>('add', {'url': 'nope'}),
      throwsA(isA<EngineError>().having((x) => x.code, 'code', 'refused')),
    );
    await expectLater(e.call<Object?>('no such thing'), throwsA(isA<EngineError>()));
    await expectLater(e.call<Object?>('detail', {'id': 'gone'}), throwsA(isA<EngineError>()));

    final s = (await e.call<Map>('settings')).cast<String, Object?>();
    await e.call<Object?>('setSettings', {...s, 'conns': 2});
    await expectLater(e.call<Object?>('setSettings', {...s, 'conns': 0}), throwsA(isA<EngineError>()));

    // closed in the middle and opened again: it carries on by itself
    await e.close();
    f.speed = 0;
    e = engine = await Engine.start(state.path, files.path, local: true);
    expect((await e.call<Map>('settings'))['conns'], 2);
    await until('done', () => rowOf(e, id)['status'] == 'done', why: () => '${e.last}');
    expect(File('${files.path}/data.bin').lengthSync(), 3 << 20);
    await e.close();
    await expectLater(e.call<Object?>('state'), throwsA(isA<EngineError>()));
  });

  test('a film plays while it is still coming in', () async {
    if (Partner.missing) return markTestSkipped('the Go partner is not built');
    final src = Directory.systemTemp.createTempSync('ofhs');
    addTearDown(() => src.deleteSync(recursive: true));
    final made = makeFiles(src, {'Film/film.mkv': 12 << 20, 'Film/note.txt': 50});
    final go = await Partner.start(['-piece', '262144', '-up', '1500000', 'seed', src.path]);
    addTearDown(go.stop);
    final e = engine = await Engine.start(state.path, files.path, local: true);
    final id = await e.call<String>('add', {'url': go.magnet});
    await until('the files are known', () => (rowOf(e, id)['size'] as int? ?? -1) > 0, why: () => '${e.last}');
    final d = await e.call<Map>('detail', {'id': id});
    final film =
        (d['files'] as List).cast<Map>().firstWhere((f) => '${f['path']}'.endsWith('film.mkv'))['index'] as int;
    final url = Uri.parse(await e.call<String>('playUrl', {'id': id, 'file': film}));
    expect(url.host, '127.0.0.1');
    final http = HttpClient();
    addTearDown(() => http.close(force: true));

    // a player first asks for the end of the file, then plays from the start
    final want = made['Film/film.mkv']!;
    Future<(int, Uint8List, HttpHeaders)> get(String? range, [Uri? at]) async {
      final q = await http.getUrl(at ?? url);
      if (range != null) q.headers.set('Range', range);
      final a = await q.close();
      final b = BytesBuilder();
      await a.forEach(b.add);
      return (a.statusCode, b.takeBytes(), a.headers);
    }

    final w = Stopwatch()..start();
    final (code, tail, h) = await get('bytes=${want.length - 100000}-');
    expect(
      (code, h.value('content-range'), h.value('content-type')),
      (206, 'bytes ${want.length - 100000}-${want.length - 1}/${want.length}', 'video/x-matroska'),
    );
    expect(equal(tail, Uint8List.sublistView(want, want.length - 100000)), true);
    expect(
      w.elapsedMilliseconds,
      lessThan(5000),
      reason: 'the end comes first although the torrent has 12 MB at 1.5 MB a second',
    );
    expect(rowOf(e, id)['status'], 'downloading');
    final (code2, head, _) = await get('bytes=0-299999');
    expect((code2, equal(head, Uint8List.sublistView(want, 0, 300000))), (206, true));
    final (code3, whole, _) = await get(null);
    expect((code3, equal(whole, want)), (200, true));

    expect((await get('bytes=${want.length}-')).$1, 416);
    expect(
      (await get(null, url.replace(path: '/wrong${url.path.substring(url.path.indexOf('/', 1))}'))).$1,
      404,
      reason: 'not without the key',
    );
    expect((await get(null, url.replace(pathSegments: [url.pathSegments[0], id, '99', 'x']))).$1, 404);
    expect(await e.call<String>('magnet', {'id': id}), startsWith('magnet:?xt=urn:btih:${go.hash}&dn=Film'));
  }, timeout: const Timeout(Duration(seconds: 90)));
}
