#!/bin/sh
# Builds "build/VibeCheck.app".
set -e
cd "$(dirname "$0")/.."
swift build -c release --product VibeCheck
app="build/VibeCheck.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Resources/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
# Replace rather than overwrite: writing into a running app's file would crash it.
rm -f "$app/Contents/MacOS/VibeCheck"
cp .build/release/VibeCheck "$app/Contents/MacOS/VibeCheck"
# The models that hear a song's vibe and genre. The app works without them, minus those features.
rm -rf "$app/Contents/Resources/Models"
cp -R Models "$app/Contents/Resources/Models"
[ -d Models/CLAP.mlmodelc ] || echo "note: Models/CLAP.mlmodelc is missing, so this build can't hear vibes; see scripts/convert-clap.py"
[ -d Models/MAEST.mlmodelc ] || echo "note: Models/MAEST.mlmodelc is missing, so this build can't suggest genres; see scripts/convert-maest.py"
cat > "$app/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>VibeCheck</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleIdentifier</key><string>local.vibecheck.app</string>
<key>CFBundleName</key><string>VibeCheck</string>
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
