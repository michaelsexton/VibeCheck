#!/bin/sh
# Runs the tests. Without Xcode, Swift Testing has to be located inside the Command Line Tools.
cd "$(dirname "$0")/.." || exit 1
dev=$(xcode-select -p)
frameworks="$dev/Library/Developer/Frameworks"
if [ -d "$frameworks/Testing.framework" ]; then
    set -- -Xswiftc -F -Xswiftc "$frameworks" -Xlinker -F -Xlinker "$frameworks" \
        -Xlinker -rpath -Xlinker "$frameworks" -Xlinker -rpath -Xlinker "$dev/Library/Developer/usr/lib" "$@"
fi
exec swift test --scratch-path .build/test "$@"
