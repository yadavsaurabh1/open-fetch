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
//
import 'dart:io';

import 'package:openfetch_engine/src/core/core.dart';
import 'package:openfetch_engine/src/core/journal.dart';
import 'package:openfetch_engine/src/net/network.dart';
import 'package:test/test.dart';

import 'fake_web.dart';
import 'partner.dart';

void main() {
  late Directory state, files;
  var now = DateTime(2027, 1, 4, 12);
  var nets = [Network.system];
  final servers = <FakeWeb>[];
  Core? core;

  setUp(() {
    state = Directory.systemTemp.createTempSync('ofj');
    files = Directory.systemTemp.createTempSync('ofjf');
    now = DateTime(2027, 1, 4, 12);
    nets = [Network.system];
  });
  tearDown(() async {
    await core?.close();
    core = null;
    for (final s in servers) {
      await s.stop();
    }
    servers.clear();
    state.deleteSync(recursive: true);
    files.deleteSync(recursive: true);
  });

  Future<Core> open() async => core = await Core.open(
    state.path,
    files.path,
    prepare: (c) => c
      ..list = (() async => nets)
      ..checkOnline = ((n) async => null)
      ..warpAnswers = ((_) async => false)
      ..clock = (() => now),
  );
  Future<FakeWeb> web(int size) async {
    final s = await FakeWeb.start(size);
    servers.add(s);
    return s;
  }

  Future<void> steps([int n = 2]) => Future<void>.delayed(Duration(milliseconds: 550 * n));

  test('lines are kept in a file, one each, and the oldest go first', () {
    final j = Journal(state.path)..clock = (() => DateTime(2027, 1, 4, 9, 5, 7));
    j
      ..note('one')
      ..note('two\nlines\r\nof it');
    expect(File('${state.path}/journal.log').existsSync(), false, reason: 'it writes a moment later, in one go');
    expect(j.read(), '2027-01-04 09:05:07  one\n2027-01-04 09:05:07  two | lines | of it\n');
    final line = 'x' * 1000;
    for (var i = 0; i < 1100; i++) {
      j.note('first $i $line');
    }
    j
      ..flush()
      ..note('second round')
      ..flush();
    expect(File('${state.path}/journal.old.log').lengthSync(), greaterThan(Journal.most));
    expect(File('${state.path}/journal.log').readAsStringSync(), '2027-01-04 09:05:07  second round\n');
    for (var i = 0; i < 1100; i++) {
      j.note('third $i $line');
    }
    j
      ..flush()
      ..note('the end')
      ..flush();
    final all = j.read();
    expect(all.contains('first 5 '), false, reason: 'what is older than two files is gone');
    expect(all.contains('second round') && all.contains('third 1099') && all.endsWith('the end\n'), true);
    expect(all.length, lessThan(3 * Journal.most));
  });

  test('a disk that takes nothing does not stop anything', () {
    final j = Journal('${state.path}/not/there');
    for (var i = 0; i < 3; i++) {
      j
        ..note('line $i')
        ..flush();
    }
    expect(j.read(), '');
  });

  test('what a download goes through can be read afterwards', () async {
    final good = await web(300000),
        gone = await web(1000)
          ..status = 404;
    final stuck = await web(4 << 20)
      ..hang = 99;
    var c = await open();
    final a = await c.add(AddRequest(url: good.url, name: 'good.bin'));
    await until('the first one', () => c.item(a).status == 'done');
    final b = await c.add(AddRequest(url: gone.url, name: 'gone.bin'));
    await until('the dead one', () => c.item(b).status == 'failed');
    final s = await c.add(AddRequest(url: stuck.url, name: 'stuck.bin', conns: 1));
    await until('the stuck one', () => (c.row(c.item(s))['got'] as int) > 0);
    await steps();
    for (var i = 0; i < 5; i++) {
      now = now.add(const Duration(seconds: 15));
      await steps(1);
    }
    nets = [Network.system, const Network('second', 'Second line', NetKind.other)];
    await c.networksChanged();
    now = now.add(const Duration(minutes: 7));
    await steps();
    await c.remove(a);
    await c.close();

    c = await open();
    final r = c.report(app: 'OpenFetch 9.9.9');
    String line(String part) =>
        r.split('\n').firstWhere((l) => l.contains(part), orElse: () => 'no line with "$part" in:\n$r');
    expect(r.startsWith('OpenFetch report, '), true);
    expect(r.contains('OpenFetch 9.9.9\n${Platform.operatingSystem} '), true);
    expect(line('with 0 in the list'), startsWith('2027-01-04 12:00:00  Started on ${Platform.operatingSystem}'));
    expect(line('good.bin is now running'), contains('[${a.substring(0, 6)}]'));
    expect(line('good.bin is now done'), contains('300000 of 300000 bytes'));
    expect(line('gone.bin is now failed'), contains('failed, '));
    expect(line('gone.bin: error'), isNot(startsWith('no line')));
    expect(line('stuck.bin got nothing for a minute'), contains('with 1 connections'));
    expect(line('The networks changed'), contains('In use: System default, Second line'));
    expect(line('Nothing ran for 420 s'), startsWith('2027-01-04 12:08:15'));
    expect(line('good.bin was removed'), isNot(startsWith('no line')));
    expect(r.indexOf('  Closed\n'), lessThan(r.indexOf('with 2 in the list')), reason: 'the second start comes after');
    expect('Started on'.allMatches(r).length, 2);
    expect(
      r.contains('[${s.substring(0, 6)}] stuck.bin: running, wanted\n'),
      true,
      reason: 'the list as it stands is in front',
    );
    expect('The server answered 404'.allMatches(r).length, 4, reason: 'old lines are not written a second time: $r');
  }, timeout: const Timeout(Duration(seconds: 60)));
}
