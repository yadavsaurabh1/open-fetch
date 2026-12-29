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
//    Putting an update in place is done the way OpenAir does it (lib/core/updates.dart there, same
//    author, same license). Changed for OpenFetch on 29 Dec 2026: its names, a first step that can
//    fail apart from a second that cannot, and a refusal to update a copy that runs from a disk image.

import 'dart:io';

/// Set by the release build (--dart-define=OPENFETCH_VERSION=1.2.3). Empty in a build made by hand,
/// which never updates itself.
const appVersion = String.fromEnvironment('OPENFETCH_VERSION');

/// Another place to look for updates, for a test build. The list there still has to be signed.
const updateSource = String.fromEnvironment('OPENFETCH_UPDATES');

const updatesItself = appVersion != '';

/// 1.2.3 to 1.2.4 only changes the last number: a small fix that may install by itself. Anything
/// bigger asks first.
bool isSmallUpdate(String to, String from) {
  final a = to.split('.'), b = from.split('.');
  return a.length == 3 && b.length == 3 && a[0] == b[0] && a[1] == b[1];
}

/// Which package of a release this copy of OpenFetch installs from.
String updateKind() {
  if (Platform.isMacOS) return 'macos';
  if (Platform.isWindows) return 'windows';
  if (Platform.isLinux) return Platform.environment['APPIMAGE'] != null ? 'linux-appimage' : 'linux-tar';
  if (Platform.version.contains('android_arm64')) return 'android-arm64-v8a';
  if (Platform.version.contains('android_x64')) return 'android-x86_64';
  return 'android-universal';
}

String _q(String s) => "'${s.replaceAll("'", r"'\''")}'";

Future<void> _run(String exe, List<String> args) async {
  final r = await Process.run(exe, args);
  if (r.exitCode != 0) throw FormatException('${exe.split('/').last}: ${'${r.stderr}'.trim()}');
}

/// Once this app has gone, run [then] in a shell.
Future<void> _afterExit(String then) => Process.start('/bin/sh', [
  '-c',
  'while kill -0 $pid 2>/dev/null; do sleep 0.2; done; $then',
], mode: ProcessStartMode.detached);

/// Gets the downloaded [package] ready to take the place of this copy of OpenFetch. Throws a
/// [FormatException] with words for the user when that cannot be done, and nothing has changed then.
/// What comes back does the swap and starts the new copy, by the clock only if [hidden]: call it
/// when everything is saved, and leave right after.
Future<Future<void> Function()> stageUpdate(String kind, File package, {bool hidden = false}) async {
  final args = hidden ? ' --hidden' : '';
  switch (kind) {
    case 'windows':
      // the installer waits for OpenFetch to go, puts the new files in and starts it again (see openfetch.iss)
      return () => Process.start(package.path, [
        '/VERYSILENT',
        '/SUPPRESSMSGBOXES',
        '/NORESTART',
        '/relaunch=${hidden ? 2 : 1}',
      ], mode: ProcessStartMode.detached);

    case 'macos':
      final app = File(Platform.resolvedExecutable).parent.parent.parent.path;
      if (!app.endsWith('.app')) {
        throw const FormatException('This copy of OpenFetch is not an app that can be replaced');
      }
      if (app.startsWith('/Volumes/') || app.contains('/AppTranslocation/')) {
        throw const FormatException('Move OpenFetch to the Applications folder first, then it can update itself');
      }
      final staged = '${Directory(app).parent.path}/.OpenFetch-update.app';
      final mount = (await Directory.systemTemp.createTemp('openfetch-dmg')).path;
      try {
        await _run('hdiutil', ['attach', '-nobrowse', '-readonly', '-noautoopen', '-mountpoint', mount, package.path]);
        try {
          if (Directory(staged).existsSync()) Directory(staged).deleteSync(recursive: true);
          await _run('ditto', ['$mount/OpenFetch.app', staged]);
        } finally {
          await Process.run('hdiutil', ['detach', mount, '-quiet']);
        }
      } on FileSystemException {
        throw FormatException('OpenFetch may not write to ${Directory(app).parent.path}');
      } finally {
        try {
          Directory(mount).deleteSync();
        } on FileSystemException {
          // still in use: the system clears it
        }
      }
      if (!File('$staged/Contents/MacOS/OpenFetch').existsSync()) {
        Directory(staged).deleteSync(recursive: true);
        throw const FormatException('The package has no OpenFetch in it');
      }
      return () => _afterExit('rm -rf ${_q(app)} && mv ${_q(staged)} ${_q(app)}; open ${_q(app)} --args$args');

    case 'linux-appimage':
      final target = Platform.environment['APPIMAGE']!;
      final staged = '$target.new';
      try {
        package.copySync(staged);
      } on FileSystemException {
        throw FormatException('OpenFetch may not write to ${File(target).parent.path}');
      }
      await _run('chmod', ['755', staged]);
      return () => _afterExit('mv -f ${_q(staged)} ${_q(target)}; exec ${_q(target)}$args');

    case 'linux-tar':
      final dir = File(Platform.resolvedExecutable).parent.path;
      final staged = '${Directory(dir).parent.path}/.openfetch-update';
      try {
        if (Directory(staged).existsSync()) Directory(staged).deleteSync(recursive: true);
        Directory(staged).createSync(recursive: true);
      } on FileSystemException {
        throw FormatException('OpenFetch may not write to ${Directory(dir).parent.path}');
      }
      await _run('tar', ['-xzf', package.path, '-C', staged]);
      if (!File('$staged/OpenFetch/openfetch').existsSync()) {
        Directory(staged).deleteSync(recursive: true);
        throw const FormatException('The package has no OpenFetch in it');
      }
      final d = _q(dir), old = _q('$dir.old');
      return () => _afterExit(
        'rm -rf $old && mv $d $old && mv ${_q('$staged/OpenFetch')} $d && rm -rf $old ${_q(staged)}; '
        'exec $d/openfetch$args',
      );

    default:
      throw FormatException('There is no way to install a $kind package from here');
  }
}
