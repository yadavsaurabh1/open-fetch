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
import 'package:material_ui/material_ui.dart';
import 'package:openfetch_engine/openfetch_engine.dart';

import '../core/app.dart';
import 'format.dart';
import 'parts.dart';

const brewFfmpeg = 'brew install ffmpeg';

/// Whether ffmpeg can be fetched by the app on this system.
bool canFetchFfmpeg(App app) => (app.state['fetchable'] as List? ?? const []).contains('ffmpeg');

/// How much comes over the line when ffmpeg is fetched.
String get ffmpegSize => Platform.isLinux ? 'about 65 MB' : 'about 95 MB';

/// How far the fetching of ffmpeg is, in words. Null when none is on its way.
String? ffmpegProgress(App app) {
  final t = app.state['tool'] as Map?;
  if (t == null) return null;
  final got = t['got'] as int? ?? 0, all = t['size'] as int? ?? -1;
  if (t['step'] != 'Fetching' || all <= 0) return '${t['step']}';
  return '${size(got)} of ${size(all)}, ${size(t['speed'] as num?)}/s';
}

/// Fetches ffmpeg and says how it went. True when it is in place.
Future<bool> fetchFfmpeg(BuildContext context, App app) async {
  try {
    await app.ask<String>('getTool', {'name': 'ffmpeg'});
    if (context.mounted) say(context, 'ffmpeg is in place');
    return true;
  } on EngineError catch (e) {
    if (context.mounted && e.text != 'Stopped') say(context, e.text);
    return false;
  }
}

/// The button that goes with ffmpeg: fetch it, stop the fetching, or copy the line for Homebrew.
/// Null where there is nothing to offer.
Widget? ffmpegButton(BuildContext context, App app, {required bool found, void Function()? then}) {
  if (Platform.isAndroid) return null;
  if (app.state['tool'] != null) {
    return OutlinedButton(onPressed: () => app.ask<Object?>('stopTool'), child: const Text('Stop'));
  }
  if (canFetchFfmpeg(app)) {
    return OutlinedButton(
      onPressed: () async {
        if (await fetchFfmpeg(context, app)) then?.call();
      },
      child: Text(found ? 'Get the newest' : 'Get ffmpeg'),
    );
  }
  if (found) return null;
  return OutlinedButton(
    onPressed: () async {
      await Clipboard.setData(const ClipboardData(text: brewFfmpeg));
      if (context.mounted) say(context, 'Copied. Paste it into Terminal');
    },
    child: const Text('Copy the command'),
  );
}
