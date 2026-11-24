#!/usr/bin/env bash
# Wayland shells take the window icon from a .desktop file named after the GTK application id,
# not from the window. This registers the repo's logo for `flutter run` / the local bundle.
set -euo pipefail
cd "$(dirname "$0")/.."
ID=org.nfa04.calendar
for s in 128 192 256; do
  install -Dm644 linux/icons/$s.png ~/.local/share/icons/hicolor/${s}x${s}/apps/$ID.png
done
cat > ~/.local/share/applications/$ID.desktop <<EOF
[Desktop Entry]
Type=Application
Name=Masha's Calendar (dev)
Exec=$PWD/build/linux/x64/release/bundle/calendar_masha
Icon=$ID
Terminal=false
Categories=Office;Calendar;
EOF
gtk-update-icon-cache -f -t ~/.local/share/icons/hicolor 2>/dev/null || true
update-desktop-database ~/.local/share/applications 2>/dev/null || true
echo "Installed; restart the app (log out/in if the icon still looks stale)."
