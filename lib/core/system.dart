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

import 'dart:async';
import 'dart:io';

/// Things the system is asked to do through its own programs: show a notification, go to
/// sleep, shut down. Tests replace [run] to see what would be started.
class System {
  static Future<void> Function(String program, List<String> args, {Map<String, String>? environment}) run = _run;

  static Future<void> _run(String program, List<String> args, {Map<String, String>? environment}) async {
    try {
      final p = await Process.start(program, args, environment: environment);
      unawaited(p.stdout.drain<void>().catchError((_) {}));
      unawaited(p.stderr.drain<void>().catchError((_) {}));
    } on ProcessException {
      // the program is not on this machine: then it does not happen
    }
  }

  /// A notification from the desktop. Android has its own way, through the app.
  static Future<void> notify(String title, String text) {
    if (Platform.isMacOS) {
      return run('osascript', [
        '-e',
        'on run argv',
        '-e',
        'display notification (item 2 of argv) with title (item 1 of argv)',
        '-e',
        'end run',
        title,
        text,
      ]);
    }
    if (Platform.isLinux) return run('notify-send', ['-a', 'OpenFetch', '-i', 'folder-download', title, text]);
    if (Platform.isWindows) {
      // the words travel in the environment, so nothing in a file name can become a command
      const script =
          r'[Windows.UI.Notifications.ToastNotificationManager,Windows.UI.Notifications,ContentType=WindowsRuntime]|Out-Null;'
          r'$x=[Windows.UI.Notifications.ToastNotificationManager]::GetTemplateContent(1);'
          r'$t=$x.GetElementsByTagName("text");'
          r'$t.Item(0).AppendChild($x.CreateTextNode($env:OF_TITLE))|Out-Null;'
          r'$t.Item(1).AppendChild($x.CreateTextNode($env:OF_TEXT))|Out-Null;'
          r'[Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier("OpenFetch").Show('
          r'[Windows.UI.Notifications.ToastNotification]::new($x))';
      return run(
        'powershell',
        ['-NoProfile', '-NonInteractive', '-WindowStyle', 'Hidden', '-Command', script],
        environment: {'OF_TITLE': title, 'OF_TEXT': text},
      );
    }
    return Future.value();
  }

  static Future<void> sleep() {
    if (Platform.isMacOS) return run('pmset', ['sleepnow']);
    if (Platform.isWindows) return run('rundll32.exe', ['powrprof.dll,SetSuspendState', '0,1,0']);
    return run('systemctl', ['suspend']);
  }

  static Future<void> shutDown() {
    if (Platform.isMacOS) return run('osascript', ['-e', 'tell application "System Events" to shut down']);
    if (Platform.isWindows) return run('shutdown', ['/s', '/t', '0']);
    return run('systemctl', ['poweroff']);
  }
}
