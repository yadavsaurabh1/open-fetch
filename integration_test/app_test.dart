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

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openfetch/core/app.dart';
import 'package:openfetch/main.dart';

/// A small web server with one file that can be fetched in parts.
Future<HttpServer> serve(Uint8List data, {int pause = 0}) async {
  final s = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  s.listen((r) async {
    final m = RegExp(r'bytes=(\d+)-(\d*)').firstMatch(r.headers.value('range') ?? '');
    final from = m == null ? 0 : int.parse(m[1]!), to = m == null || m[2]!.isEmpty ? data.length : int.parse(m[2]!) + 1;
    r.response
      ..statusCode = m == null ? 200 : 206
      ..headers.set('Accept-Ranges', 'bytes')
      ..headers.set('Content-Length', to - from);
    if (m != null) r.response.headers.set('Content-Range', 'bytes $from-${to - 1}/${data.length}');
    try {
      for (var at = from; at < to; at += 32768) {
        r.response.add(Uint8List.sublistView(data, at, at + 32768 > to ? to : at + 32768));
        await r.response.flush();
        if (pause > 0) await Future<void>.delayed(Duration(milliseconds: pause));
      }
      await r.response.close();
    } catch (_) {
      // the app hung up
    }
  });
  return s;
}

/// A site with a film on a page, as a stream in two qualities. [pause] slows the pieces down.
Future<HttpServer> filmSite({int pieces = 6, int pause = 0}) async {
  final s = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  s.listen((q) async {
    final path = q.uri.path, r = q.response;
    if (path.startsWith('/watch')) {
      r.headers.contentType = ContentType.html;
      r.write(
        '<html><head><title>Evening at the harbour</title></head><body>'
        '<video><source src="/film/master.m3u8" type="application/x-mpegURL"></video></body></html>',
      );
    } else if (path == '/film/master.m3u8') {
      r.headers.set('content-type', 'application/vnd.apple.mpegurl');
      r.write(
        '#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=900000,RESOLUTION=640x360\nlow/list.m3u8\n'
        '#EXT-X-STREAM-INF:BANDWIDTH=2800000,RESOLUTION=1280x720\nmid/list.m3u8\n'
        '#EXT-X-STREAM-INF:BANDWIDTH=6000000,RESOLUTION=1920x1080\nhigh/list.m3u8\n',
      );
    } else if (path.endsWith('/list.m3u8')) {
      r.headers.set('content-type', 'application/vnd.apple.mpegurl');
      r.write(
        [
          '#EXTM3U',
          '#EXT-X-TARGETDURATION:6',
          for (var i = 0; i < pieces; i++) ...['#EXTINF:6.0,', 'p$i.bin'],
          '#EXT-X-ENDLIST',
        ].join('\n'),
      );
    } else if (path.endsWith('.bin')) {
      if (pause > 0) await Future<void>.delayed(Duration(milliseconds: pause));
      r.add(Uint8List(200000));
    } else {
      r.statusCode = 404;
    }
    try {
      await r.close();
    } catch (_) {
      // the app hung up
    }
  });
  return s;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  Future<void> until(WidgetTester t, Finder f, {int seconds = 30, String? what}) async {
    final end = DateTime.now().add(Duration(seconds: seconds));
    while (f.evaluate().isEmpty) {
      if (DateTime.now().isAfter(end)) {
        final shown = [for (final e in find.byType(Text).evaluate()) (e.widget as Text).data ?? '']
            .where((x) => x.isNotEmpty)
            .join(' | ');
        final typed = [for (final e in find.byType(EditableText).evaluate()) (e.widget as EditableText).controller.text]
            .join(' | ');
        fail('never appeared: ${what ?? f}. Typed: $typed. On screen: $shown');
      }
      await t.pump(const Duration(milliseconds: 100));
    }
  }

  // a phone has the size it has: only the desktop is tried in both shapes
  for (final wide in [false, if (!Platform.isAndroid) true]) {
    testWidgets('add a download, watch it, look at every detail (${wide ? 'wide' : 'narrow'} window)', (t) async {
      if (!Platform.isAndroid) {
        t.view.physicalSize = wide ? const Size(1300, 800) : const Size(460, 820);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
      }
      // whatever the person at this machine copied last stays out of the test
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async => call.method == 'Clipboard.getData' ? <String, Object?>{'text': ''} : null,
      );
      final state = Directory.systemTemp.createTempSync('ofapp'), files = Directory.systemTemp.createTempSync('ofappf');
      final data = Uint8List.fromList(List.generate(6 << 20, (i) => (i * 31 + i ~/ 977) & 255));
      final server = await serve(data, pause: 150);
      final app = App();
      await t.pumpWidget(OpenFetch(app: app, desktop: false));
      await t.runAsync(() => app.start(const [], stateDir: state.path, downloads: files.path));
      await t.pump();
      expect(app.startProblem, null);
      expect(find.textContaining('Nothing here yet'), findsOneWidget);

      await t.tap(find.text('Add'));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField).last, 'nonsense');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await until(t, find.text('This is not a link'));
      expect(
        t.widget<FilledButton>(find.widgetWithText(FilledButton, 'Download')).onPressed,
        null,
        reason: 'nothing to download yet',
      );

      // typing a link is enough: it is looked at without a button
      t.widget<TextField>(find.byKey(const Key('link'))).controller!.text =
          'http://127.0.0.1:${server.port}/pub/report.pdf';
      await t.pump(const Duration(milliseconds: 700));
      await until(t, find.text('Can be resumed'));
      expect(find.text('report.pdf'), findsWidgets);
      await t.tap(find.widgetWithText(FilledButton, 'Download'));
      await t.pump(const Duration(milliseconds: 300));

      for (var i = 0; i < 50 && find.byKey(const Key('link')).evaluate().isNotEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      await until(t, find.text('report.pdf'));
      await until(t, find.text('Downloading'), what: 'the row says it is downloading');
      await t.tap(find.text('report.pdf').first);
      await t.pump(const Duration(milliseconds: 400));
      await until(t, find.widgetWithText(Tab, 'Connections'));
      await until(t, find.text('What is here'));
      expect(find.textContaining('http://127.0.0.1:${server.port}/pub/report.pdf'), findsOneWidget);
      await t.tap(find.widgetWithText(Tab, 'Connections'));
      await t.pump(const Duration(milliseconds: 400));
      await until(t, find.textContaining('bytes '), what: 'a connection with its range');
      await t.tap(find.widgetWithText(Tab, 'Log'));
      await t.pump(const Duration(milliseconds: 400));
      await until(t, find.textContaining('report.pdf, ${data.length} bytes'));

      for (var i = 0; i < 600 && app.rows.first['status'] != 'done'; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(app.rows.first['status'], 'done');
      final got = File('${files.path}/report.pdf').readAsBytesSync();
      expect(got.length, data.length);
      expect(got.sublist(1000000, 1000100), data.sublist(1000000, 1000100));
      if (!wide) {
        await t.tap(find.byIcon(Icons.arrow_back));
        await t.pumpAndSettle();
      }
      await until(t, find.text('Done'));

      // a page with a film: its qualities are offered, the chosen one is fetched and put together
      final films = await filmSite();
      await t.tap(find.text('Add').first);
      await t.pumpAndSettle();
      t.widget<TextField>(find.byKey(const Key('link'))).controller!.text = 'http://127.0.0.1:${films.port}/watch/1';
      await t.pump(const Duration(milliseconds: 700));
      await until(t, find.text('Quality'), seconds: 60);
      expect(find.text('Evening at the harbour'), findsWidgets);
      expect(find.text('1080p'), findsOneWidget);
      await t.pump(const Duration(milliseconds: 500));
      await t.pump(const Duration(milliseconds: 500));
      await t.tap(find.text('360p'));
      await t.pump(const Duration(milliseconds: 300));
      await t.tap(find.widgetWithText(FilledButton, 'Download'));
      await t.pump(const Duration(milliseconds: 300));
      Map<String, Object?> film() => app.rows.firstWhere((r) => r['kind'] == 'media');
      for (var i = 0; i < 300 && (app.rows.every((r) => r['kind'] != 'media') || film()['status'] != 'done'); i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(film()['status'], 'done', reason: '${app.rows}');
      expect(File('${film()['path']}').lengthSync(), greaterThan(0));
      expect('${film()['path']}', contains('Evening at the harbour'));
      final asked = await t.runAsync(() => app.ask<Map>('detail', {'id': film()['id']}));
      expect('${asked!['choice']}', contains('/film/low/'), reason: 'the quality that was tapped');
      await films.close(force: true);

      // the other pages open and show the engine's own facts
      await t.tap(find.text('Networks'));
      await t.pumpAndSettle();
      expect(find.text('Ways out'), findsOneWidget);
      expect(find.textContaining('nodes'), findsOneWidget);
      await t.tap(find.text('Feeds'));
      await t.pumpAndSettle();
      expect(find.text('Add a feed'), findsOneWidget);
      await t.tap(find.text('Settings').last);
      await t.pumpAndSettle();
      Future<void> section(String name) async {
        await t.tap(wide ? find.text(name).last : find.widgetWithText(ListTile, name));
        await t.pumpAndSettle();
      }

      Future<void> leave() async {
        if (wide) return;
        await t.tap(find.byType(BackButton).last);
        await t.pumpAndSettle();
      }

      await section('General');
      expect(find.text('Main folder'), findsOneWidget);
      expect(find.text(files.path), findsOneWidget);
      await leave();

      // a setting that makes no sense is refused with words next to it, a good one is saved at once
      await section('Downloads');
      final atATime = find.widgetWithText(TextField, '3');
      await t.enterText(atATime.first, '0');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await until(t, find.textContaining('between 1 and 50'));
      expect(app.settings['active'], 3);
      // the way a person does it: click into the box, type, click somewhere else
      final box = t.widget<TextField>(find.widgetWithText(TextField, '0').first);
      box.focusNode!.requestFocus();
      await t.pump(const Duration(milliseconds: 200));
      box.controller!.text = '5';
      await t.pump(const Duration(milliseconds: 200));
      FocusManager.instance.primaryFocus?.unfocus();
      for (var i = 0; i < 100 && app.settings['active'] != 5; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(
        app.settings['active'],
        5,
        reason: [for (final e in find.byType(Text).evaluate()) (e.widget as Text).data ?? ''].join(' | '),
      );
      await t.pump(const Duration(milliseconds: 300));
      expect(find.textContaining('between 1 and 50'), findsNothing);

      await t.runAsync(app.close);
      await server.close(force: true);
      expect(File('${state.path}/settings.json').readAsStringSync(), contains('"active": 5'));
      state.deleteSync(recursive: true);
      files.deleteSync(recursive: true);
    });
  }
}
