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

import 'dart:io';
import 'dart:typed_data';

import 'package:openfetch_engine/src/core/core.dart';
import 'package:openfetch_engine/src/media/tool.dart';
import 'package:openfetch_engine/src/net/network.dart';
import 'package:test/test.dart';

import 'partner.dart';

Uint8List piece(String track, int i, [int length = 40000]) =>
    Uint8List.fromList(List.generate(length, (k) => (k * 7 + i * 31 + track.codeUnitAt(0)) & 255));

/// A site with a film as a stream: a page, a list of qualities, the lists and the pieces.
class StreamSite {
  late HttpServer server;
  int count = 8;
  bool ended = true, locked = false;

  /// How often a piece fails before it works, by its name; -1 means it is gone for good.
  final fails = <String, int>{};
  final asked = <String, int>{};
  final referers = <String?>[];
  final cookies = <String?>[];
  Duration wait = Duration.zero;
  Directory? tmp;
  final sealed = <String, Uint8List>{};
  String toolSums = '';
  List<int> toolBody = [];
  String get at => 'http://127.0.0.1:${server.port}';

  static Future<StreamSite> start() async {
    final s = StreamSite();
    s.server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    s.server.listen(s._answer);
    return s;
  }

  Future<void> stop() => server.close(force: true);

  String _list(String track) => [
    '#EXTM3U',
    '#EXT-X-VERSION:3',
    '#EXT-X-TARGETDURATION:4',
    if (locked) '#EXT-X-KEY:METHOD=AES-128,URI="/key"',
    for (var i = 0; i < count; i++) ...['#EXTINF:4.0,', '$track$i.ts'],
    if (ended) '#EXT-X-ENDLIST',
  ].join('\n');

  Future<Uint8List> _seal(String track, int i) async {
    final name = '$track$i';
    if (sealed[name] != null) return sealed[name]!;
    tmp ??= Directory.systemTemp.createTempSync('ofseal');
    File('${tmp!.path}/p$name').writeAsBytesSync(piece(track, i));
    final r = await Process.run('openssl', [
      'enc',
      '-aes-128-cbc',
      '-K',
      '000102030405060708090a0b0c0d0e0f',
      '-iv',
      i.toRadixString(16).padLeft(32, '0'),
      '-in',
      '${tmp!.path}/p$name',
      '-out',
      '${tmp!.path}/c$name',
    ]);
    if (r.exitCode != 0) throw StateError('${r.stderr}');
    return sealed[name] = File('${tmp!.path}/c$name').readAsBytesSync();
  }

  Future<void> _answer(HttpRequest q) async {
    final path = q.uri.path, r = q.response;
    asked[path] = (asked[path] ?? 0) + 1;
    try {
      if (path == '/watch') {
        r.headers.contentType = ContentType.html;
        r.write(
          '<html><head><title>A walk in the hills - Films</title><meta property="og:title" content="A walk in the hills">'
          '</head><body><script>var player = {"src":"$at\\/film\\/master.m3u8"};</script></body></html>',
        );
      } else if (path == '/empty') {
        r.headers.contentType = ContentType.html;
        r.write('<html><head><title>Nothing here</title></head><body>words</body></html>');
      } else if (path == '/film/master.m3u8') {
        r.headers.set('content-type', 'application/vnd.apple.mpegurl');
        r.write(
          '#EXTM3U\n'
          '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="snd",NAME="English",DEFAULT=YES,URI="a/list.m3u8"\n'
          '#EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=640x360\nlow/list.m3u8\n'
          '#EXT-X-STREAM-INF:BANDWIDTH=2500000,RESOLUTION=1280x720,AUDIO="snd"\nhigh/list.m3u8\n',
        );
      } else if (path.endsWith('/list.m3u8')) {
        r.headers.set('content-type', 'application/vnd.apple.mpegurl');
        r.write(_list(path.split('/')[2][0]));
      } else if (path.startsWith('/tool/')) {
        final name = path.substring(6);
        if (name == 'SHA2-256SUMS') {
          r.write(toolSums);
        } else {
          r.add(toolBody);
        }
      } else if (path == '/key') {
        cookies.add(q.headers.value('cookie'));
        r.add(List.generate(16, (i) => i));
      } else if (path.endsWith('.ts')) {
        referers.add(q.headers.value('referer'));
        final name = path.split('/').last.replaceAll('.ts', '');
        final left = fails[name] ?? 0;
        if (left != 0) {
          if (left > 0) fails[name] = left - 1;
          r.statusCode = left < 0 ? 404 : 503;
        } else {
          if (wait > Duration.zero) await Future<void>.delayed(wait);
          final i = int.parse(name.substring(1));
          r.add(locked ? await _seal(name[0], i) : piece(name[0], i));
        }
      } else {
        r.statusCode = 404;
      }
      await r.close();
    } catch (_) {
      // the other side left
    }
  }
}

void main() {
  late Directory state, files;
  late StreamSite site;
  final cores = <Core>[];
  var tools = <String, String>{};

  setUp(() async {
    state = Directory.systemTemp.createTempSync('ofm');
    files = Directory.systemTemp.createTempSync('ofmf');
    site = await StreamSite.start();
    tools = {};
  });
  tearDown(() async {
    for (final c in cores) {
      await c.close();
    }
    cores.clear();
    await site.stop();
    site.tmp?.deleteSync(recursive: true);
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

  String about(Core c) => [for (final it in c.items) '${it.id} ${it.status} ${c.row(it)}'].join('; ');
  Future<void> reach(Core c, String id, String status) => until(
    '$id $status',
    () => c.item(id).status == status || (c.item(id).status == 'failed' ? throw StateError(about(c)) : false),
    seconds: 40,
    why: () => about(c),
  );
  List<int> joined(String track, int count) => [for (var i = 0; i < count; i++) ...piece(track, i)];
  Future<String> addChoice(Core c, String link, Map<String, Object?> found, int which, {Map<String, String>? headers}) {
    final ch = (found['choices'] as List)[which] as Map;
    return c.add(
      AddRequest(
        url: link,
        headers: headers,
        media: {
          'how': ch['how'],
          'choice': ch['id'],
          'sound': ch['sound'],
          'title': found['title'],
          'site': found['site'],
        },
      ),
    );
  }

  test('a page with a stream: found, offered by quality, fetched and joined', () async {
    final c = await open();
    final found = await c.inspect(text: '${site.at}/watch');
    expect(found['kind'], 'media');
    expect(found['via'], 'OpenFetch');
    expect(found['title'], 'A walk in the hills');
    final choices = found['choices'] as List;
    expect([for (final x in choices) (x as Map)['label']], ['720p', '360p']);
    expect((choices[0] as Map)['sound'], '${site.at}/film/a/list.m3u8');
    expect((choices[1] as Map)['sound'], null);

    final id = await addChoice(c, '${site.at}/watch', found, 1);
    await reach(c, id, 'done');
    final row = c.row(c.item(id));
    expect(row['kind'], 'media');
    expect(row['type'], 'video');
    final f = File('${row['path']}');
    expect(f.path, '${files.path}${Platform.pathSeparator}A walk in the hills.ts');
    expect(f.readAsBytesSync(), joined('l', 8));
    expect(row['size'], 8 * 40000);
    expect(row['got'], 8 * 40000);
    expect(Directory('${files.path}/A walk in the hills.mp4.parts').existsSync(), false);
    expect(files.listSync().length, 1, reason: '${files.listSync()}');
    expect(site.referers.toSet(), {null});
  });

  test('picture and sound apart, no ffmpeg: two files and a word about it', () async {
    final c = await open();
    final found = await c.inspect(text: '${site.at}/film/master.m3u8');
    expect(found['kind'], 'media');
    final id = await addChoice(c, '${site.at}/film/master.m3u8', found, 0);
    await reach(c, id, 'done');
    final names = [for (final f in files.listSync()) f.uri.pathSegments.last]..sort();
    expect(names, ['film.sound.ts', 'film.video.ts']);
    expect(File('${files.path}/film.video.ts').readAsBytesSync(), joined('h', 8));
    expect(File('${files.path}/film.sound.ts').readAsBytesSync(), joined('a', 8));
    final log = (c.detail(id)['log'] as List).map((e) => (e as Map)['text']).join('\n');
    expect(log, contains('needs ffmpeg'));
  });

  test('locked pieces are opened, and the login goes to the page but its cookie nowhere else', () async {
    site.locked = true;
    final c = await open();
    final found = await c.inspect(text: '${site.at}/film/low/list.m3u8');
    final id = await addChoice(
      c,
      '${site.at}/film/low/list.m3u8',
      found,
      0,
      headers: {'Cookie': 'a=1', 'Referer': 'https://films.example/'},
    );
    await reach(c, id, 'done');
    expect(File('${c.row(c.item(id))['path']}').readAsBytesSync(), joined('l', 8));
    expect(site.asked['/key'], 1, reason: 'one key for all pieces is asked for once');
    expect(site.cookies, ['a=1']);
    expect(site.referers.toSet(), {'https://films.example/'});
  });

  test('pieces that fail a few times are asked for again', () async {
    site.fails.addAll({'l2': 2, 'l5': 3});
    final c = await open();
    final found = await c.inspect(text: '${site.at}/film/low/list.m3u8');
    final id = await addChoice(c, '${site.at}/film/low/list.m3u8', found, 0);
    await reach(c, id, 'done');
    expect(File('${c.row(c.item(id))['path']}').readAsBytesSync(), joined('l', 8));
    expect(site.asked['/film/low/l5.ts'], 4);
  });

  test('a piece that is gone stops it with a reason; starting again fetches only what is missing', () async {
    site.fails['l6'] = -1;
    final c = await open();
    final found = await c.inspect(text: '${site.at}/film/low/list.m3u8');
    final id = await addChoice(c, '${site.at}/film/low/list.m3u8', found, 0);
    await reach(c, id, 'failed');
    final fault = c.row(c.item(id))['fault'] as Map;
    expect(fault['code'], 'link');
    expect(fault['text'], contains('404'));
    await until('given up', () => !c.item(id).want, why: () => about(c));
    final before = Map.of(site.asked);
    site.fails.clear();
    await c.want(id, true);
    await reach(c, id, 'done');
    expect(File('${c.row(c.item(id))['path']}').readAsBytesSync(), joined('l', 8));
    for (final i in [0, 1, 2, 3]) {
      expect(site.asked['/film/low/l$i.ts'], before['/film/low/l$i.ts'], reason: 'piece $i was there already');
    }
  });

  test('pause in the middle, close the app, open it and go on', () async {
    site
      ..count = 30
      ..wait = const Duration(milliseconds: 150);
    first(Core c) => c.settings.conns = 2;
    var c = await open();
    first(c);
    final found = await c.inspect(text: '${site.at}/film/low/list.m3u8');
    final id = await addChoice(c, '${site.at}/film/low/list.m3u8', found, 0);
    await until('some pieces', () => (c.detail(id)['piecesDone'] as int) >= 4, why: () => about(c));
    await c.close();
    cores.clear();
    final had = Directory('${files.path}/low.mp4.parts').listSync().where((f) => !f.path.endsWith('.tmp')).length;
    expect(had, greaterThanOrEqualTo(4));
    expect(had, lessThan(30));
    site.wait = Duration.zero;
    final asked = Map.of(site.asked);
    c = await open();
    expect(c.item(id).media, isNotNull);
    await reach(c, id, 'done');
    expect(File('${c.row(c.item(id))['path']}').readAsBytesSync(), joined('l', 30));
    expect(site.asked['/film/low/l0.ts'], asked['/film/low/l0.ts']);
  });

  test('removing it half way leaves nothing behind', () async {
    site
      ..count = 30
      ..wait = const Duration(milliseconds: 150);
    final c = await open();
    final found = await c.inspect(text: '${site.at}/film/low/list.m3u8');
    final id = await addChoice(c, '${site.at}/film/low/list.m3u8', found, 0);
    await until('some pieces', () => (c.detail(id)['piecesDone'] as int) >= 2, why: () => about(c));
    await c.remove(id, files: true);
    expect(c.items, isEmpty);
    expect(files.listSync(), isEmpty, reason: '${files.listSync()}');
  });

  test('a live stream that still runs is refused with a reason', () async {
    site.ended = false;
    final c = await open();
    final found = await c.inspect(text: '${site.at}/film/low/list.m3u8');
    expect(((found['choices'] as List)[0] as Map)['note'], contains('live'));
    final id = await addChoice(c, '${site.at}/film/low/list.m3u8', found, 0);
    await reach(c, id, 'failed');
    expect((c.row(c.item(id))['fault'] as Map)['text'], contains('live stream'));
  });

  test('the same film is not added twice, and a page with nothing in it stays a page', () async {
    site.wait = const Duration(milliseconds: 300);
    final c = await open();
    final found = await c.inspect(text: '${site.at}/watch');
    await addChoice(c, '${site.at}/watch', found, 1);
    expect(() => addChoice(c, '${site.at}/watch', found, 1), throwsA(isA<Twice>()));
    final plain = await c.inspect(text: '${site.at}/empty');
    expect(plain['kind'], 'file');
    expect(plain['page'], true);
  });

  test('yt-dlp is fetched into the app folder only when its checksum is right', () async {
    final c = await open();
    c
      ..findTool = null
      ..toolSource = '${site.at}/tool';
    final file = Platform.isMacOS
        ? 'yt-dlp_macos'
        : Platform.version.contains('arm64')
        ? 'yt-dlp_linux_aarch64'
        : 'yt-dlp_linux';
    site.toolBody = '#!/bin/sh\necho hello\n'.codeUnits;
    final sum =
        (await Process.run('sh', ['-c', "printf '#!/bin/sh\\necho hello\\n' | shasum -a 256"])).stdout as String;
    site.toolSums = 'aaaa  other\n${'0' * 64}  $file\n';
    await expectLater(c.getTool('yt-dlp'), throwsA(isA<Refused>().having((e) => e.text, 'text', contains('checksum'))));
    expect(Directory('${state.path}/tools').existsSync(), false);
    site.toolSums = 'aaaa  other\n${sum.split(' ').first}  $file\n';
    final path = await c.getTool('yt-dlp');
    expect(path, '${state.path}/tools/yt-dlp');
    expect((await Process.run(path, [])).stdout, 'hello\n');
    expect(c.program('yt-dlp'), path, reason: 'the one in the app folder comes first');
    await expectLater(c.getTool('ffmpeg'), throwsA(isA<Refused>()));
  }, skip: Platform.isWindows ? 'a shell script stands in for the program' : null);

  group('with ffmpeg', () {
    final ffmpeg = findProgram('ffmpeg');

    test('a real stream becomes one mp4 with picture and sound', () async {
      final src = Directory.systemTemp.createTempSync('ofreal');
      addTearDown(() => src.deleteSync(recursive: true));
      Future<void> make(List<String> input, List<String> codec, String name) async {
        final r = await Process.run(ffmpeg!, [
          '-loglevel',
          'error',
          '-f',
          'lavfi',
          '-i',
          ...input,
          '-t',
          '6',
          ...codec,
          '-f',
          'hls',
          '-hls_time',
          '2',
          '-hls_playlist_type',
          'vod',
          '-hls_segment_filename',
          '${src.path}/$name%d.ts',
          '${src.path}/$name.m3u8',
        ]);
        expect(r.exitCode, 0, reason: '${r.stderr}');
      }

      await make(['testsrc=size=320x240:rate=25'], ['-c:v', 'libx264', '-pix_fmt', 'yuv420p', '-g', '50'], 'v');
      await make(['sine=frequency=440'], ['-c:a', 'aac'], 'a');
      File('${src.path}/master.m3u8').writeAsStringSync(
        '#EXTM3U\n#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="s",NAME="Tone",DEFAULT=YES,URI="a.m3u8"\n'
        '#EXT-X-STREAM-INF:BANDWIDTH=300000,RESOLUTION=320x240,AUDIO="s"\nv.m3u8\n',
      );
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((q) async {
        final f = File('${src.path}${q.uri.path}');
        if (!f.existsSync()) {
          q.response.statusCode = 404;
        } else {
          if (f.path.endsWith('.m3u8')) q.response.headers.set('content-type', 'application/x-mpegURL');
          q.response.add(f.readAsBytesSync());
        }
        await q.response.close();
      });
      tools = {'ffmpeg': ffmpeg!};
      final c = await open();
      final link = 'http://127.0.0.1:${server.port}/master.m3u8';
      final found = await c.inspect(text: link);
      expect(((found['choices'] as List)[0] as Map)['label'], '240p');
      final id = await addChoice(c, link, found, 0);
      await reach(c, id, 'done');
      final path = '${c.row(c.item(id))['path']}';
      expect(path, endsWith('.mp4'));
      expect(files.listSync().length, 1, reason: '${files.listSync()}');
      final probe = findProgram('ffprobe');
      if (probe != null) {
        final r = await Process.run(probe, [
          '-v',
          'error',
          '-show_entries',
          'stream=codec_type:format=duration',
          '-of',
          'csv=p=0',
          path,
        ]);
        final out = '${r.stdout}';
        expect(out, contains('video'));
        expect(out, contains('audio'));
        final seconds = double.parse(out.trim().split('\n').last);
        expect(seconds, closeTo(6, 0.5));
      }
    }, skip: ffmpeg == null ? 'ffmpeg is not on this machine' : null);
  });

  group('through yt-dlp', () {
    late String fake;

    /// A stand-in that answers the way yt-dlp does, slowly enough to be paused.
    void script({String failWith = ''}) {
      fake = '${state.path}/yt-dlp';
      File(fake).writeAsStringSync('''#!/bin/sh
echo "\$@" >> "${state.path}/calls"
for a in "\$@"; do last="\$a"; done
case " \$* " in
*" -J "*)
  case "\$last" in
  *nothing*) echo "ERROR: Unsupported URL" >&2; exit 1;;
  esac
  cat <<'JSON'
{"id":"abc","title":"Cats: the film","extractor_key":"CatTube","duration":120,"formats":[
{"format_id":"18","ext":"mp4","vcodec":"avc1","acodec":"mp4a","height":360,"filesize":300000},
{"format_id":"136","ext":"mp4","vcodec":"avc1","acodec":"none","height":720,"filesize":600000},
{"format_id":"140","ext":"m4a","vcodec":"none","acodec":"mp4a","filesize":100000}]}
JSON
  exit 0;;
esac
if [ -n "$failWith" ]; then echo "ERROR: $failWith" >&2; exit 1; fi
dir=""; out=""
while [ \$# -gt 0 ]; do
  case "\$1" in -P) dir="\$2"; shift;; -o) out="\$2"; shift;; esac
  shift
done
base="\$dir/\${out%.%(ext)s}"
start=0
[ -f "\$base.mp4.part" ] && start=\$(wc -c < "\$base.mp4.part" | tr -d ' ')
i=\$((start / 60000))
while [ \$i -lt 10 ]; do
  head -c 60000 /dev/zero >> "\$base.mp4.part"
  i=\$((i + 1))
  echo "OF|downloading|\$((i * 60000))|600000|NA|500000"
  sleep 0.15
done
echo "OF|finished|600000|600000|NA|NA"
i=0
while [ \$i -lt 2 ]; do
  i=\$((i + 1))
  echo "OF|downloading|\$((i * 50000))|100000|NA|500000"
done
mv "\$base.mp4.part" "\$base.mp4"
echo "OFPATH|\$base.mp4"
''');
      Process.runSync('chmod', ['+x', fake]);
      tools = {'yt-dlp': fake};
    }

    test('a site only yt-dlp knows: qualities, progress over two files, the finished file', () async {
      script();
      final c = await open();
      final found = await c.inspect(text: '${site.at}/empty');
      expect(found['kind'], 'media');
      expect(found['via'], 'yt-dlp');
      expect(found['site'], 'CatTube');
      expect(
        [for (final x in found['choices'] as List) (x as Map)['id']],
        ['h360', 'audio'],
        reason: 'no ffmpeg, nothing to join',
      );
      final id = await addChoice(c, '${site.at}/empty', found, 0);
      await until('half way', () => (c.row(c.item(id))['got'] as int) >= 180000, why: () => about(c));
      expect(c.row(c.item(id))['name'], 'Cats: the film');
      await reach(c, id, 'done');
      final row = c.row(c.item(id));
      expect(row['name'], 'Cats_ the film.mp4');
      expect(File('${row['path']}').lengthSync(), 600000);
      expect(row['size'], 600000);
      final calls = File('${state.path}/calls').readAsLinesSync();
      expect(calls.last, contains('-f b[height<=360]/b'));
      expect(calls.last, contains('--no-playlist'));
      expect(calls.last, isNot(contains('--proxy')));
    });

    test('pause stops the program, start goes on where it was', () async {
      script();
      final c = await open();
      final found = await c.inspect(text: '${site.at}/empty');
      final id = await addChoice(c, '${site.at}/empty', found, 0);
      await until('some', () => (c.row(c.item(id))['got'] as int) >= 120000, why: () => about(c));
      await c.want(id, false);
      expect(c.item(id).status, 'paused');
      final part = File('${files.path}/Cats_ the film.mp4.part');
      final had = part.lengthSync();
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(part.lengthSync(), had, reason: 'the program is really gone');
      await c.want(id, true);
      await reach(c, id, 'done');
      expect(File('${files.path}/Cats_ the film.mp4').lengthSync(), 600000);
    });

    test('what yt-dlp says went wrong is shown, and removing clears its leftovers', () async {
      script(failWith: 'Video unavailable. This video is private');
      final c = await open();
      final found = await c.inspect(text: '${site.at}/empty');
      final id = await addChoice(c, '${site.at}/empty', found, 0);
      await reach(c, id, 'failed');
      final fault = c.row(c.item(id))['fault'] as Map;
      expect(fault['code'], 'link');
      expect(fault['text'], 'Video unavailable. This video is private');
      File('${files.path}/Cats_ the film.mp4.part').writeAsStringSync('x');
      await c.remove(id, files: true);
      expect(files.listSync(), isEmpty);
    });

    test('yt-dlp gone after the film was added: said plainly', () async {
      script();
      final c = await open();
      final found = await c.inspect(text: '${site.at}/empty');
      tools = {};
      final id = await addChoice(c, '${site.at}/empty', found, 0);
      await reach(c, id, 'failed');
      expect((c.row(c.item(id))['fault'] as Map)['text'], contains('yt-dlp'));
    });

    test('our own finder wins when yt-dlp knows nothing about the page', () async {
      script();
      final c = await open();
      final found = await c.inspect(text: '${site.at}/watch?nothing');
      expect(found['via'], 'OpenFetch');
    });
  }, skip: Platform.isWindows ? 'the stand-in is a shell script' : null);
}
