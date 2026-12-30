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

// Pictures of every screen, for looking at the design. Run with:
// flutter test integration_test/shots_test.dart -d macos --dart-define=SHOTS=/some/folder
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openfetch/core/updates.dart';
import 'package:openfetch/core/app.dart';
import 'package:openfetch/main.dart';

import 'app_test.dart' show filmSite, serve;

const out = String.fromEnvironment('SHOTS');

/// Without a window (test/shots_test.dart runs it that way, with --dart-define=HEADLESS=true): the
/// pictures are drawn in memory, in Roboto, so they can be taken while the screen is in use.
const headless = bool.fromEnvironment('HEADLESS');

Future<void> _fonts() async {
  final from = '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts';
  Future<void> load(String family, List<String> files) async {
    final l = FontLoader(family);
    for (final f in files) {
      final b = await File(f).readAsBytes();
      l.addFont(Future.value(ByteData.sublistView(b)));
    }
    await l.load();
  }

  // text without a family of its own, on buttons for one, would come out in the test font's boxes
  for (final family in const ['Roboto', 'FlutterTest']) {
    await load(family, [
      for (final w in const ['Regular', 'Medium', 'Bold', 'Black', 'Light']) '$from/Roboto-$w.ttf',
    ]);
  }
  await load('MaterialIcons', ['$from/MaterialIcons-Regular.otf']);
  if (File('/System/Library/Fonts/SFNSMono.ttf').existsSync()) {
    await load('monospace', ['/System/Library/Fonts/SFNSMono.ttf']);
  }
}

void main() {
  headless ? TestWidgetsFlutterBinding.ensureInitialized() : IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  final frame = GlobalKey();

  Future<void> shot(WidgetTester t, String name) async {
    // without a window nothing draws by itself: a few frames carry a tab or a menu to its end
    for (var i = 0; headless && i < 6; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    await t.pump(const Duration(milliseconds: 600));
    final b = frame.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    await t.runAsync(() async {
      final img = await b.toImage(pixelRatio: 1);
      final png = await img.toByteData(format: ui.ImageByteFormat.png);
      File('$out/$name.png')
        ..createSync(recursive: true)
        ..writeAsBytesSync(png!.buffer.asUint8List());
    });
  }

  Future<void> go(WidgetTester t, String page) async {
    await t.tap(find.text(page).first);
    await t.pump(const Duration(milliseconds: 600));
  }

  for (final (shape, size) in [('wide', const Size(1280, 800)), ('narrow', const Size(412, 880))]) {
    for (final dark in [false, true]) {
      testWidgets('pictures, $shape, ${dark ? 'dark' : 'light'}', (t) async {
        t.view.physicalSize = size;
        t.view.devicePixelRatio = 1;
        t.platformDispatcher.platformBrightnessTestValue = dark ? Brightness.dark : Brightness.light;
        addTearDown(t.view.reset);
        // whatever the person at this machine copied last stays out of the test
        t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async => call.method == 'Clipboard.getData' ? <String, Object?>{'text': ''} : null,
        );
        addTearDown(t.platformDispatcher.clearPlatformBrightnessTestValue);
        if (headless) await t.runAsync(_fonts);
        final state = Directory.systemTemp.createTempSync('ofshot'),
            files = Directory.systemTemp.createTempSync('ofshotf');
        final data = Uint8List.fromList(List.generate(24 << 20, (i) => (i * 31 + i ~/ 977) & 255));
        late final HttpServer slow, quick;
        await t.runAsync(() async {
          slow = await serve(data, pause: 120);
          quick = await serve(Uint8List.sublistView(data, 0, 3 << 20));
        });
        final app = App();
        await t.pumpWidget(
          RepaintBoundary(
            key: frame,
            child: OpenFetch(app: app, desktop: false),
          ),
        );
        await t.runAsync(() => app.start(const [], stateDir: state.path, downloads: files.path));
        await t.pump();
        final tag = '${shape}_${dark ? 'dark' : 'light'}';
        await shot(t, '${tag}_0_empty');

        Future<void> add(String link, {bool run = true}) async {
          await t.runAsync(() => app.ask<Object?>('add', {'url': link, 'later': !run}));
        }

        await add('http://127.0.0.1:${quick.port}/books/field-guide-to-birds.epub');
        await add('http://127.0.0.1:${slow.port}/iso/ubuntu-26.10-desktop-amd64.iso');
        await add('http://127.0.0.1:${slow.port}/video/lecture-04-networks.mkv');
        await add('http://127.0.0.1:${slow.port}/music/live-at-the-hall.flac', run: false);
        await add('http://127.0.0.1:1/gone/missing-archive.zip');
        final films = (await t.runAsync(() => filmSite(pieces: 40, pause: 4000)))!;
        await t.runAsync(
          () => app.ask<Object?>('add', {
            'url': 'http://127.0.0.1:${films.port}/watch/2',
            'media': {
              'how': 'hls',
              'choice': 'http://127.0.0.1:${films.port}/film/mid/list.m3u8',
              'title': 'Evening at the harbour',
              'site': 'films.example',
            },
          }),
        );
        await add('magnet:?xt=urn:btih:00112233445566778899aabbccddeeff00112233&dn=debian-13.2.0-amd64-netinst.iso');
        // a torrent whose files are known: made here, added into another folder, so nothing of it is there yet
        final show = Directory('${state.path}/src/Harbour lights (2024)')..createSync(recursive: true);
        for (final (name, n) in [('Episode 1.mkv', 3 << 20), ('Episode 2.mkv', 2 << 20), ('Subs/English.srt', 40000)]) {
          File('${show.path}/$name')
            ..parent.createSync(recursive: true)
            ..writeAsBytesSync(Uint8List.sublistView(data, 0, n));
        }
        await t.runAsync(() async {
          final made = await app.ask<Map>('makeTorrent', {'path': show.path});
          await app.ask<Object?>('add', {'torrent': made['torrent'], 'dir': files.path, 'ordered': true});
        });
        for (var i = 0; i < 30; i++) {
          await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
          await t.pump();
        }
        await shot(t, '${tag}_1_list');

        await t.tap(find.textContaining('ubuntu-26.10').first);
        await t.pump(const Duration(milliseconds: 800));
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 1200)));
        await shot(t, '${tag}_2_detail');
        for (final tab in ['Connections', 'Log']) {
          if (find.widgetWithText(Tab, tab).evaluate().isEmpty) continue;
          await t.tap(find.widgetWithText(Tab, tab));
          await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 1200)));
          await shot(t, '${tag}_2_detail_${tab.toLowerCase()}');
        }
        if (shape == 'narrow') {
          await t.tap(find.byIcon(Icons.arrow_back));
          await t.pump(const Duration(milliseconds: 600));
        }

        await t.tap(find.textContaining('Harbour lights').first);
        await t.pump(const Duration(milliseconds: 800));
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 1200)));
        await shot(t, '${tag}_2_detail_torrent');
        expect(find.widgetWithText(TextButton, 'Sequential'), findsOneWidget);
        await t.tap(find.widgetWithText(Tab, 'Files'));
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 1200)));
        await shot(t, '${tag}_2_detail_torrent_files');
        expect(find.text('Sequential download'), findsOneWidget);
        await t.tap(find.widgetWithText(TextButton, 'Sequential'));
        for (var i = 0; i < 12 && app.row(app.selected!)?['ordered'] != false; i++) {
          await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
          await t.pump();
        }
        expect(app.row(app.selected!)?['ordered'], false, reason: 'the button switches it off');
        await shot(t, '${tag}_2_detail_torrent_off');
        if (shape == 'narrow') {
          await t.tap(find.byIcon(Icons.arrow_back));
          await t.pump(const Duration(milliseconds: 600));
        }

        await t.tap(find.text('Add').first);
        await t.pump(const Duration(milliseconds: 600));
        await shot(t, '${tag}_3_add');
        await t.enterText(
          find.byType(TextField).last,
          'http://127.0.0.1:${slow.port}/films/the-long-road-home-1080p.mp4',
        );
        for (var i = 0; i < 100 && find.text('Save to').evaluate().isEmpty; i++) {
          await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
          await t.pump(const Duration(milliseconds: 100));
        }
        await shot(t, '${tag}_3_add_found');
        t.widget<TextField>(find.byKey(const Key('link'))).controller!.text = 'http://127.0.0.1:${films.port}/watch/3';
        for (var i = 0; i < 200 && find.text('Quality').evaluate().isEmpty; i++) {
          await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
          await t.pump(const Duration(milliseconds: 100));
        }
        await shot(t, '${tag}_3_add_film');
        await t.tap(find.text('Cancel').first);
        await t.pump(const Duration(milliseconds: 600));
        await t.tap(find.textContaining('Evening at the harbour').first);
        await t.pump(const Duration(milliseconds: 800));
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 1200)));
        await shot(t, '${tag}_2_detail_film');
        if (shape == 'narrow') {
          await t.tap(find.byIcon(Icons.arrow_back));
          await t.pump(const Duration(milliseconds: 600));
        }

        await go(t, 'Feeds');
        await shot(t, '${tag}_4_feeds');
        await go(t, 'Networks');
        await shot(t, '${tag}_5_networks');
        // a speed test as it looks when it is over, and half way: the real one needs the internet
        Json row(String name, List<String> ids, num? down, num? up, {num? ms, String stage = 'done', Json? of}) => {
          'name': name,
          'ids': ids,
          'together': ids.length > 1,
          'stage': stage,
          'latency': ms,
          'down': down,
          'up': up,
          'error': null,
          'downOf': of ?? const <String, Object?>{},
          'upOf': const <String, Object?>{},
        };
        void test(bool running, List<Json> rows) {
          app
            ..state = {
              ...app.state,
              'speedTest': {
                'at': DateTime(2027, 1, 4, 21, 14).millisecondsSinceEpoch,
                'running': running,
                'used': 412 << 20,
                'server': 'speed.cloudflare.com',
                'rows': rows,
              },
            }
            ..poke();
        }

        test(true, [
          row('Wi-Fi', ['en0'], 5.2e6, 1.1e6, ms: 14),
          row('Ethernet', ['en5'], 9.8e6, null, stage: 'download'),
          row('All together', ['en0', 'en5'], null, null, stage: 'waiting'),
        ]);
        await t.drag(find.byType(ListView).last, const Offset(0, -260));
        await shot(t, '${tag}_5_networks_testing');
        test(false, [
          row('Wi-Fi', ['en0'], 5.2e6, 1.1e6, ms: 14),
          row('Ethernet', ['en5'], 11.6e6, 2.4e6, ms: 6.4),
          row('All together', ['en0', 'en5'], 16.1e6, 3.3e6, of: {'en0': 4.9e6, 'en5': 11.2e6}),
        ]);
        await shot(t, '${tag}_5_networks_tested');
        // the switch that only Windows has
        app
          ..state = {...app.state, 'keepsBoth': false}
          ..poke();
        await t.pump();
        await t.drag(find.byType(ListView).last, const Offset(0, -2000));
        await t.pump(const Duration(milliseconds: 600));
        expect(find.text('Keep Wi-Fi when a cable is plugged in'), findsOneWidget);
        await shot(t, '${tag}_5_networks_windows');
        await go(t, 'Settings');
        await shot(t, '${tag}_6_settings');
        await t.runAsync(() => app.saveSettings({...app.settings, 'proxyKind': 'socks5', 'proxyHost': '127.0.0.1'}));
        app.setLook('clip', true);
        await t.pump();
        for (final part in ['Behaviour', 'Downloads', 'Speed', 'Networks', 'Torrents', 'About']) {
          await t.tap(shape == 'narrow' ? find.widgetWithText(ListTile, part) : find.text(part).last);
          await t.pump(const Duration(milliseconds: 600));
          await t.pump(const Duration(milliseconds: 600));
          await shot(t, '${tag}_6_settings_${part.toLowerCase()}');
          await t.drag(find.byType(ListView).last, const Offset(0, -620));
          await t.pump(const Duration(milliseconds: 600));
          await shot(t, '${tag}_6_settings_${part.toLowerCase()}_more');
          if (part == 'About') {
            // ffmpeg as a machine without it sees it, half way through fetching
            app
              ..state = {
                ...app.state,
                'tools': {'yt-dlp': '/home/me/.local/share/openfetch/tools/yt-dlp', 'ffmpeg': null, 'deno': null},
                'fetchable': ['yt-dlp', 'ffmpeg'],
                'tool': {'name': 'ffmpeg', 'step': 'Fetching', 'got': 31 << 20, 'size': 66 << 20, 'speed': 2400000},
              }
              ..poke();
            await t.pump();
            expect(find.text('Stop'), findsOneWidget);
            await shot(t, '${tag}_6_settings_about_ffmpeg');
          }
          if (shape == 'narrow') {
            await t.tap(find.byType(BackButton).last);
            await t.pump(const Duration(milliseconds: 600));
            await t.pump(const Duration(milliseconds: 600));
          }
        }

        // an update that asks. It only shows in a build that knows its version:
        // --dart-define=OPENFETCH_VERSION=0.1.0 --dart-define=OPENFETCH_UPDATES=http://127.0.0.1:9/none
        if (updatesItself) {
          app
            ..update = {
              'version': '9.0.0',
              'sizes': {updateKind(): 24 << 20},
            }
            ..updatePrompt = '9.0.0'
            ..poke();
          await t.pump(const Duration(milliseconds: 600));
          await t.pump(const Duration(milliseconds: 600));
          await shot(t, '${tag}_9_update');
          app.dismissUpdate(skip: false);
          await t.pump(const Duration(milliseconds: 600));
          await t.pump(const Duration(milliseconds: 600));
        }

        app
          ..setLook('clip', false)
          ..setLook('compact', true)
          ..setLook('black', true);
        await t.tap(shape == 'narrow' ? find.text('Downloads').last : find.text('All').first);
        await t.pump(const Duration(milliseconds: 600));
        await shot(t, '${tag}_7_compact');
        await t.tap(find.byIcon(Icons.more_horiz_rounded).first);
        await t.pump(const Duration(milliseconds: 600));
        await shot(t, '${tag}_7_menu');
        await t.tap(find.text('Make a torrent').last);
        await t.pump(const Duration(milliseconds: 600));
        await t.pump(const Duration(milliseconds: 600));
        await shot(t, '${tag}_8_make');

        expect(app.told.where((x) => x.startsWith('Finished: ')), isNotEmpty, reason: 'said here, not to the system');
        await t.runAsync(() async {
          await app.close();
          await films.close(force: true);
          await slow.close(force: true);
          await quick.close(force: true);
        });
        state.deleteSync(recursive: true);
        files.deleteSync(recursive: true);
      });
    }
  }
}
