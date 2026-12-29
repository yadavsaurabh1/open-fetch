#!/bin/sh
# Draws the app's sign from lib/ui/mark.dart and puts it where each platform looks for its icon.
set -e
cd "$(dirname "$0")/.."
out=$(mktemp -d)
flutter test test/icons_test.dart --dart-define=OUT="$out" >/dev/null
for n in 16 32 64 128 256 512 1024; do
  cp "$out/mac_$n.png" "macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_$n.png"
done
for d in mdpi hdpi xhdpi xxhdpi xxxhdpi; do
  cp "$out/android_$d.png" "android/app/src/main/res/mipmap-$d/ic_launcher.png"
done
cp "$out/linux_256.png" assets/icon.png
cp "$out/tray.png" "$out/tray_light.png" assets/
python3 - "$out" <<'PY'
import struct, sys
sizes = [16, 24, 32, 48, 64, 128, 256]
data = [open(f'{sys.argv[1]}/win_{n}.png', 'rb').read() for n in sizes]
at = 6 + 16 * len(sizes)
head = struct.pack('<HHH', 0, 1, len(sizes))
for n, d in zip(sizes, data):
    head += struct.pack('<BBBBHHII', n % 256, n % 256, 0, 0, 1, 32, len(d), at)
    at += len(d)
open('windows/runner/resources/app_icon.ico', 'wb').write(head + b''.join(data))
PY
rm -r "$out"
