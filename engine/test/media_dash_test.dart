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

@Timeout(Duration(seconds: 90))
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:openfetch_engine/src/core/core.dart';
import 'package:openfetch_engine/src/media/tool.dart';
import 'package:openfetch_engine/src/net/network.dart';
import 'package:test/test.dart';

import 'partner.dart';

Uint8List piece(String name, [int length = 30000]) =>
    Uint8List.fromList(List.generate(length, (k) => (k * 5 + name.hashCode) & 255));

String mpd({bool live = false, bool locked = false}) =>
    '''
<?xml version="1.0"?>
<MPD xmlns="urn:mpeg:dash:schema:mpd:2011" type="${live ? 'dynamic' : 'static'}" mediaPresentationDuration="PT12S">
  <Period>
    <AdaptationSet contentType="video" mimeType="video/mp4">
      ${locked ? '<ContentProtection schemeIdUri="urn:mpeg:dash:mp4protection:2011"/>' : ''}
      <SegmentTemplate initialization="\$RepresentationID\$/init.mp4" media="\$RepresentationID\$/\$Number\$.m4s" duration="4" startNumber="1"/>
      <Representation id="big" width="1280" height="720" bandwidth="2000000"/>
      <Representation id="small" width="640" height="360" bandwidth="600000"/>
    </AdaptationSet>
    <AdaptationSet contentType="audio" mimeType="audio/mp4" lang="en">
      ${locked ? '<ContentProtection schemeIdUri="urn:mpeg:dash:mp4protection:2011"/>' : ''}
      <SegmentTemplate initialization="\$RepresentationID\$/init.mp4" media="\$RepresentationID\$/\$Number\$.m4s" duration="4" startNumber="1"/>
      <Representation id="voice" bandwidth="128000"/>
    </AdaptationSet>
  </Period>
</MPD>
''';

void main() {
  late Directory state, files;
  late HttpServer server;
  final cores = <Core>[];
  var tools = <String, String>{};
  var list = mpd();
  Directory? real;
  final asked = <String>[], gone = <String>{};

  setUp(() async {
    state = Directory.systemTemp.createTempSync('ofd');
    files = Directory.systemTemp.createTempSync('ofdf');
    tools = {};
    list = mpd();
    real = null;
    asked.clear();
    gone.clear();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((q) async {
      final p = q.uri.path;
      asked.add(p);
      if (gone.contains(p)) {
        q.response.statusCode = 404;
      } else if (p == '/page') {
        q.response.headers.contentType = ContentType.html;
        q.response.write('<html><title>Hills</title><script>play("/film/list.mpd")</script></html>');
      } else if (real != null && File('${real!.path}${p.substring(5)}').existsSync()) {
        if (p.endsWith('.mpd')) q.response.headers.set('content-type', 'application/dash+xml');
        q.response.add(File('${real!.path}${p.substring(5)}').readAsBytesSync());
      } else if (p == '/film/list.mpd') {
        q.response.headers.set('content-type', 'application/dash+xml');
        q.response.write(list);
      } else if (p.startsWith('/film/')) {
        q.response.add(piece(p));
      } else {
        q.response.statusCode = 404;
      }
      await q.response.close();
    });
  });
  tearDown(() async {
    for (final c in cores) {
      await c.close();
    }
    cores.clear();
    await server.close(force: true);
    state.deleteSync(recursive: true);
    files.deleteSync(recursive: true);
  });

  Future<Core> open() async {
    final c = await Core.open(
      state.path,
      files.path,
      prepare: (c) => c
        ..list = (() async => [Network.system])
        ..checkOnline = ((n) async => null)
        ..warpAnswers = ((_) async => false)
        ..findTool = ((n) => tools[n])
        ..tuneTorrents = (s) => s
          ..on = InternetAddress.loopbackIPv4
          ..dhtHelpers = [],
    );
    cores.add(c);
    return c;
  }

  String at() => 'http://127.0.0.1:${server.port}';
  String about(Core c) => [for (final it in c.items) '${it.id} ${it.status} ${c.row(it)}'].join('; ');
  Future<void> reach(Core c, String id, String status) =>
      until('$id $status', () => c.item(id).status == status, seconds: 40, why: () => about(c));
  Future<String> take(Core c, String link, Map<String, Object?> found, int which) {
    final ch = (found['choices'] as List)[which] as Map;
    return c.add(
      AddRequest(
        url: link,
        media: {
          'how': ch['how'],
          'choice': ch['id'],
          'sound': ch['sound'],
          'title': found['title'],
          'audioOnly': ch['audioOnly'],
        },
      ),
    );
  }

  List<int> whole(String rep) => [
    ...piece('/film/$rep/init.mp4'),
    for (var i = 1; i <= 3; i++) ...piece('/film/$rep/$i.m4s'),
  ];

  test('a DASH list: qualities with the sound that goes with them, fetched as two files without ffmpeg', () async {
    final c = await open();
    final found = await c.inspect(text: '${at()}/film/list.mpd');
    expect(found['kind'], 'media');
    final choices = [for (final x in found['choices'] as List) x as Map];
    expect([for (final x in choices) x['label']], ['720p', '360p', 'Sound only']);
    expect(choices[0]['how'], 'dash');
    expect(choices[0]['sound'], '${at()}/film/list.mpd#voice');
    expect(choices[2]['audioOnly'], true);

    final id = await take(c, '${at()}/film/list.mpd', found, 1);
    await reach(c, id, 'done');
    final names = [for (final f in files.listSync()) f.uri.pathSegments.last]..sort();
    expect(names, ['film.sound.m4a', 'film.video.mp4']);
    expect(File('${files.path}/film.video.mp4').readAsBytesSync(), whole('small'));
    expect(File('${files.path}/film.sound.m4a').readAsBytesSync(), whole('voice'));
    expect(asked.where((p) => p.contains('/big/')), isEmpty);

    final only = await take(c, '${at()}/film/list.mpd', found, 2);
    await reach(c, only, 'done');
    final row = c.row(c.item(only));
    expect(row['type'], 'music');
    expect(File('${row['path']}').readAsBytesSync(), whole('voice'));
  });

  test('found in a page, and a piece that is gone keeps the rest for the next try', () async {
    final c = await open();
    final found = await c.inspect(text: '${at()}/page');
    expect((found['kind'], found['title']), ('media', 'Hills'));
    gone.add('/film/big/2.m4s');
    final id = await take(c, '${at()}/page', found, 0);
    await reach(c, id, 'failed');
    expect('${c.row(c.item(id))['fault']}', contains('404'));
    final before = asked.length;
    gone.clear();
    await c.want(id, true);
    await reach(c, id, 'done');
    final again = asked.sublist(before).where((p) => p.endsWith('.m4s') || p.endsWith('init.mp4')).toList();
    expect(again, ['/film/big/2.m4s'], reason: 'only the missing piece is asked for again');
  });

  test('protected and live lists are refused with a reason', () async {
    final c = await open();
    list = mpd(locked: true);
    await expectLater(
      c.inspect(text: '${at()}/film/list.mpd'),
      throwsA(isA<Refused>().having((e) => e.text, 'text', contains('protected'))),
    );
    list = mpd(live: true);
    await expectLater(
      c.inspect(text: '${at()}/film/list.mpd'),
      throwsA(isA<Refused>().having((e) => e.text, 'text', contains('live'))),
    );
    list = 'nonsense';
    await expectLater(c.inspect(text: '${at()}/film/list.mpd'), throwsA(isA<Refused>()));
  });

  test('the list changed after adding: said plainly', () async {
    final c = await open();
    final found = await c.inspect(text: '${at()}/film/list.mpd');
    list = list.replaceAll('id="small"', 'id="tiny"');
    final id = await take(c, '${at()}/film/list.mpd', found, 1);
    await reach(c, id, 'failed');
    expect('${c.row(c.item(id))['fault']}', contains('not in the stream list'));
  });

  group('with ffmpeg', () {
    final ffmpeg = findProgram('ffmpeg');

    test('a real DASH stream becomes one mp4 with picture and sound', () async {
      final src = Directory.systemTemp.createTempSync('ofdash');
      addTearDown(() => src.deleteSync(recursive: true));
      final r = await Process.run(ffmpeg!, [
        '-loglevel',
        'error',
        '-f',
        'lavfi',
        '-i',
        'testsrc=size=320x240:rate=25',
        '-f',
        'lavfi',
        '-i',
        'sine=frequency=440',
        '-t',
        '6',
        '-c:v',
        'libx264',
        '-pix_fmt',
        'yuv420p',
        '-g',
        '50',
        '-c:a',
        'aac',
        '-seg_duration',
        '2',
        '-use_timeline',
        '1',
        '-use_template',
        '1',
        '-f',
        'dash',
        'list.mpd',
      ], workingDirectory: src.path);
      expect(r.exitCode, 0, reason: '${r.stderr}');
      real = src;
      tools = {'ffmpeg': ffmpeg};
      final c = await open();
      final found = await c.inspect(text: '${at()}/real/list.mpd');
      expect(((found['choices'] as List).first as Map)['label'], '240p');
      final id = await take(c, '${at()}/real/list.mpd', found, 0);
      await reach(c, id, 'done');
      final out = '${c.row(c.item(id))['path']}';
      expect(out.endsWith('.mp4'), true);
      final probe = findProgram('ffprobe');
      if (probe != null) {
        final p = await Process.run(probe, [
          '-v',
          'error',
          '-show_entries',
          'stream=codec_name:format=duration',
          '-of',
          'json',
          out,
        ]);
        final j = jsonDecode('${p.stdout}') as Map;
        expect([for (final s in j['streams'] as List) (s as Map)['codec_name']]..sort(), ['aac', 'h264']);
        expect(double.parse('${(j['format'] as Map)['duration']}'), closeTo(6, 0.5));
      }
      expect(files.listSync().length, 1, reason: '${files.listSync()}');
    }, skip: ffmpeg == null ? 'ffmpeg is not on this machine' : null);
  });
}
