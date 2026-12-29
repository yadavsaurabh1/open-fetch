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

// Draws the app's sign into picture files. Run with:
// flutter test test/icons_test.dart --dart-define=OUT=/some/folder
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openfetch/ui/mark.dart';

const out = String.fromEnvironment('OUT');

Future<void> draw(String path, int size, {Color? tile, Color ink = Colors.white, double fill = 1}) async {
  final rec = ui.PictureRecorder();
  MarkPaint(tile, ink, fill: fill).paint(Canvas(rec), Size.square(size.toDouble()));
  final img = await rec.endRecording().toImage(size, size);
  final png = await img.toByteData(format: ui.ImageByteFormat.png);
  File(path)
    ..createSync(recursive: true)
    ..writeAsBytesSync(png!.buffer.asUint8List());
}

void main() {
  test('pictures of the sign', () async {
    if (out.isEmpty) return;
    const ember = Color(0xFFE2512A);
    await draw('$out/preview_tile.png', 512, tile: ember);
    for (final n in [16, 32, 64, 128, 256, 512, 1024]) {
      await draw('$out/mac_$n.png', n, tile: ember, fill: 0.82);
    }
    for (final n in [16, 24, 32, 48, 64, 128, 256]) {
      await draw('$out/win_$n.png', n, tile: ember);
    }
    for (final (name, n) in [('mdpi', 48), ('hdpi', 72), ('xhdpi', 96), ('xxhdpi', 144), ('xxxhdpi', 192)]) {
      await draw('$out/android_$name.png', n, tile: ember, fill: 0.92);
    }
    await draw('$out/linux_256.png', 256, tile: ember);
    await draw('$out/tray.png', 64, tile: null, ink: const Color(0xFF16181C));
    await draw('$out/tray_light.png', 64, tile: null, ink: Colors.white);
  });
}
