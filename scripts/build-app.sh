#!/bin/sh
# Builds "build/Music Library.app".
set -e
cd "$(dirname "$0")/.."
swift build -c release --product MusicLibrary
app="build/Music Library.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Resources/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
# Replace rather than overwrite: writing into a running app's file would crash it.
rm -f "$app/Contents/MacOS/MusicLibrary"
cp .build/release/MusicLibrary "$app/Contents/MacOS/MusicLibrary"
# The model that hears a song's vibe. The app works without it, minus the vibe features.
rm -rf "$app/Contents/Resources/Models"
if [ -d Models/CLAP.mlmodelc ]; then
    cp -R Models "$app/Contents/Resources/Models"
else
    echo "note: Models/CLAP.mlmodelc is missing, so this build can't hear vibes; see scripts/convert-clap.py"
fi
cat > "$app/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>MusicLibrary</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleIdentifier</key><string>local.musiclibrary.app</string>
<key>CFBundleName</key><string>Music Library</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSApplicationCategoryType</key><string>public.app-category.music</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
P
codesign --force --sign - "$app"
# So Finder notices a changed icon.
touch "$app"
echo "Built $app"
