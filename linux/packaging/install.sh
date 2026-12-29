#!/bin/sh
#    OpenFetch
#    Copyright (C) 2026 Saurabh Kumar Yadav
#
#    This program is free software: you can redistribute it and/or modify
#    it under the terms of the GNU General Public License as published by
#    the Free Software Foundation, either version 3 of the License, or
#    (at your option) any later version.
#
#    This program is distributed in the hope that it will be useful,
#    but WITHOUT ANY WARRANTY; without even the implied warranty of
#    MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
#    GNU General Public License for more details.
#
#    You should have received a copy of the GNU General Public License
#    along with this program.  If not, see <https://www.gnu.org/licenses/>.
#
#    Adapted from the same script of OpenAir (same author, same license) on 29 Dec 2026:
#    the names are OpenFetch's.

# Installs OpenFetch for this user, no root needed: the app goes to ~/.local/opt/openfetch, with a
# launcher in the app menu and `openfetch` on the PATH. ./install.sh --uninstall takes it out again.

set -e
id=app.openfetch.openfetch
here=$(cd "$(dirname "$0")" && pwd)
data=${XDG_DATA_HOME:-$HOME/.local/share}
dest=$HOME/.local/opt/openfetch
desktop=$data/applications/$id.desktop
icon=$data/icons/hicolor/512x512/apps/$id.png
link=$HOME/.local/bin/openfetch

if pgrep -x openfetch >/dev/null; then
  echo "OpenFetch is running. Quit it first, then run this again."
  exit 1
fi

refresh() {
  if command -v update-desktop-database >/dev/null; then update-desktop-database -q "$data/applications" || true; fi
  if command -v gtk-update-icon-cache >/dev/null; then gtk-update-icon-cache -q -t "$data/icons/hicolor" 2>/dev/null || true; fi
}

if [ "$1" = --uninstall ]; then
  rm -rf "$dest"
  rm -f "$desktop" "$icon" "${XDG_CONFIG_HOME:-$HOME/.config}/autostart/OpenFetch.desktop"
  [ -L "$link" ] && rm -f "$link"
  refresh
  echo "OpenFetch is removed. Its list and settings are still in $data/$id; delete that folder too for a clean slate."
  exit 0
fi

for f in openfetch "$id.desktop" openfetch.png; do
  [ -e "$here/$f" ] || { echo "$here/$f is missing; run this from the unpacked OpenFetch folder."; exit 1; }
done

if [ "$here" != "$dest" ]; then
  rm -rf "$dest"
  mkdir -p "$dest"
  cp -a "$here/." "$dest/"
fi
mkdir -p "$(dirname "$desktop")" "$(dirname "$icon")" "$(dirname "$link")"
cp "$here/openfetch.png" "$icon"
sed "s|@EXEC@|$dest/openfetch|" "$here/$id.desktop" > "$desktop"
chmod 644 "$desktop"
ln -sf "$dest/openfetch" "$link"
refresh

echo "OpenFetch is installed in $dest."
echo "Open it from your app menu, or run: openfetch"
case ":$PATH:" in *":$HOME/.local/bin:"*) ;; *) echo "(~/.local/bin is not on your PATH, so use the app menu or $dest/openfetch)" ;; esac
