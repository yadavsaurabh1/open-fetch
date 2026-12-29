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

import 'package:openfetch_engine/src/core/core.dart';
import 'package:openfetch_engine/src/core/update.dart';
import 'package:openfetch_engine/src/net/network.dart';
import 'package:test/test.dart';

// A list of updates signed with a key made for these tests. The package it names is [pack].
const testKey = 'VZFTXyuBWoyGOcKujXeAZXGMu3mxaKtkMRmDGKLBQow=';
final listBytes = base64.decode(
  'ewogImZpbGVzIjogewogICJtYWNvcyI6IHsKICAgIm5hbWUiOiAiT3BlbkZldGNoLTAuMi4wLW1hY29zLmRtZyIsCiAgICJzaGEyNTYiOiAiOGI1'
  'ZmMwZTliNTU5YWNkODZhNDkwMTc5NDM3MDdjNTNlMjgzZjI2YmI2MjljYjIwYmNlOTEzYmFjOTk3NWMyMSIsCiAgICJzaXplIjogMzAwMAogIH0s'
  'CiAgInNuZWFreSI6IHsKICAgIm5hbWUiOiAiLi4vb3V0c2lkZSIsCiAgICJzaGEyNTYiOiAiMDAiLAogICAic2l6ZSI6IDEwCiAgfQogfSwKICJ2'
  'ZXJzaW9uIjogIjAuMi4wIgp9Cg==',
);
final listSig = base64.decode(
  'PM+dcBg1kNLpCKF5Ra4UJ4sXsO5sHxEtQdsFnjDXFbBsrsgZwlzmbE4xTwbpSjh01h7OrhsQUI1mJGKQl0UWCQ==',
);
final pack = Uint8List.fromList([for (var i = 0; i < 3000; i++) (i * 31 + 7) & 255]);
const packName = 'OpenFetch-0.2.0-macos.dmg';

void main() {
  late Directory dir;
  late Map<String, Uint8List> there;
  final asked = <String>[];
  setUp(() {
    dir = Directory.systemTemp.createTempSync('ofu');
    asked.clear();
    there = {
      'latest/download/latest.json': listBytes,
      'latest/download/latest.json.sig': listSig,
      'download/v0.2.0/latest.json': listBytes,
      'download/v0.2.0/latest.json.sig': listSig,
      'download/v0.2.0/$packName': pack,
    };
  });
  tearDown(() => dir.deleteSync(recursive: true));

  Updates make({String key = testKey}) => Updates(
    '${dir.path}${Platform.pathSeparator}updates',
    (link, {most = 1 << 20, timeout = const Duration(seconds: 30)}) async {
      final name = link.substring('http://x/'.length);
      asked.add(name);
      final b = there[name];
      if (b == null) throw const SocketException('404');
      if (b.length > most) throw const SocketException('The answer is too long');
      return b;
    },
    source: 'http://x',
    key: key,
  );

  Matcher refuses(String words) => throwsA(isA<UpdateProblem>().having((e) => e.text, 'text', contains(words)));

  test('which version is newer', () {
    expect(isNewer('0.2.0', '0.1.9'), true);
    expect(isNewer('0.1.10', '0.1.9'), true);
    expect(isNewer('1.0', '0.9.9'), true);
    expect(isNewer('0.1.0', '0.1.0'), false);
    expect(isNewer('0.1', '0.1.0'), false);
    expect(isNewer('0.1.9', '0.2.0'), false);
    expect(isNewer('', '0.1.0'), false);
    expect(isNewer('junk', '0.1.0'), false);
  });

  test('a signed list is read, and its package is kept once it is checked', () async {
    final u = make();
    final seen = await u.check();
    expect(seen, {
      'version': '0.2.0',
      'sizes': {'macos': 3000, 'sneaky': 10},
    });
    final path = await u.fetch('macos');
    expect(path, endsWith(packName));
    expect(File(path).readAsBytesSync(), pack);
    expect(File(path).parent.listSync().length, 1, reason: 'nothing half done is left next to it');
    // a second time nothing is fetched again
    asked.clear();
    expect(await u.fetch('macos'), path);
    expect(asked.where((a) => a.endsWith('.dmg')), isEmpty);
    // a file that was damaged since is fetched again
    File(path).writeAsBytesSync(Uint8List(3000));
    expect(await u.fetch('macos'), path);
    expect(File(path).readAsBytesSync(), pack);
    expect((await u.list('0.2.0'))['version'], '0.2.0');
  });

  test('a list that was changed, or signed by someone else, is refused', () async {
    there['latest/download/latest.json'] = Uint8List.fromList(listBytes)..[40] ^= 1;
    await expectLater(make().check(), refuses('not signed by OpenFetch'));
    await expectLater(make().fetch('macos'), refuses('could not be reached'));
    there['latest/download/latest.json'] = listBytes;
    there['latest/download/latest.json.sig'] = Uint8List(64);
    await expectLater(make().check(), refuses('not signed'));
    there['latest/download/latest.json.sig'] = Uint8List(10);
    await expectLater(make().check(), refuses('not signed'));
    there['latest/download/latest.json.sig'] = listSig;
    // the key the app ships with is not the one of these tests
    await expectLater(make(key: Updates.publicKey).check(), refuses('not signed'));
    expect(Directory('${dir.path}${Platform.pathSeparator}updates').existsSync(), false);
  });

  test('a package that is not the released one is not kept', () async {
    final u = make();
    there['download/v0.2.0/$packName'] = Uint8List.fromList(pack)..[2999] ^= 1;
    await expectLater(u.fetch('macos'), refuses('Nothing was kept'));
    there['download/v0.2.0/$packName'] = pack.sublist(0, 2999);
    await expectLater(u.fetch('macos'), refuses('Nothing was kept'));
    there['download/v0.2.0/$packName'] = Uint8List(3001);
    await expectLater(u.fetch('macos'), throwsA(isA<SocketException>()), reason: 'more than the list says is not read');
    final folder = Directory('${dir.path}${Platform.pathSeparator}updates${Platform.pathSeparator}0.2.0');
    expect(folder.listSync(), isEmpty);
  });

  test('a package that is not listed, or has a name that leads elsewhere', () async {
    final u = make();
    await expectLater(u.fetch('windows'), refuses('no package for this system'));
    await expectLater(u.fetch('sneaky'), refuses('cannot be kept'));
    expect(File('${dir.path}${Platform.pathSeparator}outside').existsSync(), false);
    await expectLater(u.list('0.3.0'), throwsA(isA<SocketException>()));
    there['download/v0.3.0/latest.json'] = listBytes;
    there['download/v0.3.0/latest.json.sig'] = listSig;
    await expectLater(
      u.list('0.3.0'),
      refuses('Asked for 0.3.0 and got 0.2.0'),
      reason: 'an older list under a newer name',
    );
  });

  test('packages of older versions are cleared away at the next look', () async {
    final u = make();
    final old = Directory('${dir.path}${Platform.pathSeparator}updates${Platform.pathSeparator}0.1.5')
      ..createSync(recursive: true);
    File('${old.path}${Platform.pathSeparator}OpenFetch-0.1.5-macos.dmg').writeAsStringSync('old');
    final path = await u.fetch('macos');
    await u.check();
    expect(old.existsSync(), false);
    expect(File(path).existsSync(), true);
  });

  test('through the engine, from a web server that sends on like GitHub does', () async {
    final state = Directory.systemTemp.createTempSync('ofus'), files = Directory.systemTemp.createTempSync('ofuf');
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((r) async {
      final p = r.uri.path.substring(1);
      if (p.startsWith('rel/')) {
        // the release page answers with the place the file really is
        r.response.statusCode = 302;
        r.response.headers.set('location', '/files/${p.substring(4)}');
      } else if (there[p.replaceFirst('files/', '')] case final b?) {
        r.response.add(b);
      } else {
        r.response.statusCode = 404;
      }
      await r.response.close();
    });
    final c = await Core.open(
      state.path,
      files.path,
      prepare: (c) => c
        ..list = (() async => [Network.system])
        ..checkOnline = ((n) async => null)
        ..warpAnswers = ((_) async => false),
    );
    addTearDown(() async {
      await c.close();
      await server.close(force: true);
      state.deleteSync(recursive: true);
      files.deleteSync(recursive: true);
    });
    c.updates
      ..source = 'http://127.0.0.1:${server.port}/rel'
      ..key = testKey;
    expect((await c.checkUpdate())['version'], '0.2.0');
    final path = await c.getUpdate('macos');
    expect(File(path).readAsBytesSync(), pack);
    expect(path, startsWith(state.path));
    await expectLater(c.getUpdate('windows'), throwsA(isA<Refused>()));
    there.remove('latest/download/latest.json');
    await expectLater(
      c.checkUpdate(),
      throwsA(isA<Refused>().having((e) => e.text, 'text', contains('could not be fetched'))),
    );
    c.updates.key = Updates.publicKey;
    there['latest/download/latest.json'] = listBytes;
    await expectLater(c.checkUpdate(), throwsA(isA<Refused>().having((e) => e.text, 'text', contains('not signed'))));
  });
}
