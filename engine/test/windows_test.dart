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

import 'package:openfetch_engine/src/core/core.dart';
import 'package:openfetch_engine/src/net/network.dart';
import 'package:openfetch_engine/src/net/windows.dart';
import 'package:test/test.dart';

/// Stands in for Windows: the one value in its registry, reg, and PowerShell with its question.
class FakeWindows {
  int? value;
  bool yes = true, noReg = false, noShell = false;
  final ran = <List<String>>[];

  Future<ProcessResult> run(String program, List<String> args) async {
    ran.add([program, ...args]);
    if (program == 'reg') {
      if (noReg) throw const ProcessException('reg', [], 'not found', 2);
      expect(args, ['query', BothNetworks.key, '/v', 'fMinimizeConnections']);
      return value == null
          ? ProcessResult(1, 1, '', 'ERROR: The system was unable to find the specified registry key or value.\r\n')
          : ProcessResult(
              1,
              0,
              '\r\n${BothNetworks.key.replaceFirst('HKLM', 'HKEY_LOCAL_MACHINE')}\r\n'
                  '    fMinimizeConnections    REG_DWORD    0x${value!.toRadixString(16)}\r\n\r\n',
              '',
            );
    }
    expect(program, 'powershell');
    if (noShell) throw const ProcessException('powershell', [], 'not found', 2);
    expect(args.sublist(0, 2), ['-NoProfile', '-Command']);
    final script = args[2];
    expect(script, contains('-Verb RunAs'));
    expect(script, isNot(contains('"')), reason: 'it travels inside one quoted argument');
    if (!yes) return ProcessResult(1, 1, '', 'The operation was canceled by the user.');
    final list = RegExp(r"-ArgumentList (\S+)")
        .firstMatch(script)![1]!
        .split(',')
        .map((a) => a.replaceAll("'", ''))
        .toList();
    if (list.join(' ') == 'add ${BothNetworks.key} /v fMinimizeConnections /t REG_DWORD /d 0 /f') {
      value = 0;
    } else if (list.join(' ') == 'delete ${BothNetworks.key} /v fMinimizeConnections /f') {
      value = null;
    } else {
      fail('reg was asked for something else: $list');
    }
    return ProcessResult(1, 0, '', '');
  }
}

void main() {
  late FakeWindows w;
  late BothNetworks both;
  setUp(() {
    w = FakeWindows();
    both = BothNetworks(run: w.run);
  });

  test('only the value 0 means that both networks are kept', () async {
    expect(await both.read(), false, reason: 'without the value Windows drops one');
    for (final (v, kept) in [(0, true), (1, false), (2, false), (3, false)]) {
      w.value = v;
      expect(await both.read(), kept);
    }
    w.noReg = true;
    expect(await both.read(), false);
  });

  test('switching it on and off goes through the question for administrator rights', () async {
    await both.set(true);
    expect(w.value, 0);
    expect(await both.read(), true);
    final asked = w.ran.where((r) => r.first == 'powershell').length;
    expect(asked, 1);
    await both.set(true);
    expect(
      w.ran.where((r) => r.first == 'powershell').length,
      asked,
      reason: 'nothing to ask for when it is so already',
    );
    await both.set(false);
    expect(w.value, null);
    expect(await both.read(), false);
  });

  test('a value set by someone else is replaced when switched on and removed when switched off', () async {
    w.value = 3;
    await both.set(true);
    expect(w.value, 0);
    w.value = 1;
    expect(await both.read(), false);
    await both.set(false);
    expect(w.value, 1, reason: 'it drops one already, nothing to do');
  });

  test('a no to the question, and a machine without PowerShell, are said in words', () async {
    w.yes = false;
    await expectLater(
      both.set(true),
      throwsA(isA<PolicyProblem>().having((e) => e.text, 'text', contains('administrator'))),
    );
    expect(w.value, null);
    w
      ..yes = true
      ..noShell = true;
    await expectLater(
      both.set(true),
      throwsA(isA<PolicyProblem>().having((e) => e.text, 'text', contains('PowerShell'))),
    );
  });

  group('in the engine', () {
    late Directory state, files;
    Core? core;
    setUp(() {
      state = Directory.systemTemp.createTempSync('ofw');
      files = Directory.systemTemp.createTempSync('ofwf');
    });
    tearDown(() async {
      await core?.close();
      core = null;
      state.deleteSync(recursive: true);
      files.deleteSync(recursive: true);
    });
    Future<Core> open(BothNetworks? b) async => core = await Core.open(
      state.path,
      files.path,
      prepare: (c) => c
        ..list = (() async => [Network.system])
        ..checkOnline = ((n) async => null)
        ..warpAnswers = ((_) async => false)
        ..windows = b,
    );
    Future<Object?> shown(Core c) async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
      return c.state()['keepsBoth'];
    }

    test('the state says how it is, a change is read back and noted', () async {
      final c = await open(both);
      expect(await shown(c), false);
      expect(await c.keepBoth(true), true);
      expect(c.state()['keepsBoth'], true);
      expect(c.report(), contains('Windows was told to keep Wi-Fi next to a cable'));
      w.yes = false;
      await expectLater(
        c.keepBoth(false),
        throwsA(isA<Refused>().having((e) => e.text, 'text', contains('administrator'))),
      );
      expect(c.state()['keepsBoth'], true, reason: 'still what Windows really has');
      w.yes = true;
      expect(await c.keepBoth(false), false);
      expect(c.state()['keepsBoth'], false);
    });

    test('it is read when the engine starts', () async {
      w.value = 0;
      expect(await shown(await open(both)), true);
    });

    test('where there is no Windows the question does not come up', () async {
      final c = await open(null);
      expect(await shown(c), null);
      await expectLater(c.keepBoth(true), throwsA(isA<Refused>()));
    });
  });
}
