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

class PolicyProblem implements Exception {
  final String text;
  const PolicyProblem(this.text);
  @override
  String toString() => text;
}

/// Windows keeps as few networks as it can: with a cable in, it lets go of Wi-Fi. One value in
/// its policies says otherwise. Reading it is free, writing it needs administrator rights, which
/// Windows asks the user for.
class BothNetworks {
  static const key = r'HKLM\Software\Policies\Microsoft\Windows\WcmSvc\GroupPolicy', value = 'fMinimizeConnections';

  final Future<ProcessResult> Function(String program, List<String> args) run;
  BothNetworks({Future<ProcessResult> Function(String program, List<String> args)? run}) : run = run ?? Process.run;

  /// True when Windows is told to keep every network. Without the value it drops one.
  Future<bool> read() async {
    try {
      final r = await run('reg', ['query', key, '/v', value]);
      if (r.exitCode != 0) return false;
      final m = RegExp('$value\\s+REG_DWORD\\s+0x([0-9a-fA-F]+)').firstMatch('${r.stdout}');
      return m != null && int.parse(m[1]!, radix: 16) == 0;
    } on ProcessException {
      return false;
    }
  }

  /// What is handed to PowerShell, which starts reg with the rights of an administrator.
  static String script(bool on) {
    final args = on
        ? ['add', key, '/v', value, '/t', 'REG_DWORD', '/d', '0', '/f']
        : ['delete', key, '/v', value, '/f'];
    return "\$p = Start-Process -FilePath reg.exe -ArgumentList ${args.map((a) => "'$a'").join(',')} "
        '-Verb RunAs -Wait -PassThru -WindowStyle Hidden; exit \$p.ExitCode';
  }

  Future<void> set(bool on) async {
    if (await read() == on) return;
    try {
      await run('powershell', ['-NoProfile', '-Command', script(on)]);
    } on ProcessException catch (e) {
      throw PolicyProblem('PowerShell could not be started: ${e.message}');
    }
    if (await read() != on) {
      throw const PolicyProblem(
        'Windows did not change it. It asks for administrator rights first, and the answer has to be yes',
      );
    }
  }
}
