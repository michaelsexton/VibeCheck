#!/bin/sh
# Builds "build/VibeCheck.app". The first time, it also downloads and converts the models (see get-models.sh);
# --without-models skips that.
set -e
cd "$(dirname "$0")/.."
case "${1-}" in
    "") models=1 ;;
    --without-models) models= ;;
    *) echo "usage: scripts/build-app.sh [--without-models]" >&2; exit 2 ;;
esac
if [ -n "$models" ] && { [ ! -d Models/CLAP.mlmodelc ] || [ ! -d Models/MAEST.mlmodelc ]; }; then
    echo "Getting the models that hear vibes and genres: a 1.1 GB download, this once. --without-models skips it."
    scripts/get-models.sh || echo "warning: couldn't get the models; building without what is missing" >&2
fi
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
[ -d Models/CLAP.mlmodelc ] || echo "note: Models/CLAP.mlmodelc is missing, so this build can't hear vibes; see scripts/get-models.sh"
[ -d Models/MAEST.mlmodelc ] || echo "note: Models/MAEST.mlmodelc is missing, so this build can't suggest genres; see scripts/get-models.sh"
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
