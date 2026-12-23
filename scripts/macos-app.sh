#!/bin/sh
# Builds the menu bar app around a keepalive binary:
#
#   scripts/macos-app.sh <keepalive binary> <version> <output folder>
#
# The output folder gets KeepAlive.app and, with KEEPALIVE_APP_ZIP=1,
# KeepAlive_<version>_darwin_universal.zip. It never replaces an earlier
# build: it stops when one is there. GoReleaser runs it after signing the
# universal binary, in the dist folder it has just emptied; `make app` runs it
# for a local build.
#
# Environment: KEEPALIVE_APP_ARCHS (default "arm64 x86_64"), and what
# scripts/macos-sign.sh reads.
set -eu

core=${1:?usage: macos-app.sh <keepalive binary> <version> <output folder>}
version=${2:?usage: macos-app.sh <keepalive binary> <version> <output folder>}
out=${3:?usage: macos-app.sh <keepalive binary> <version> <output folder>}
here=$(cd "$(dirname "$0")" && pwd)
package="$here/../macos"
app="$out/KeepAlive.app"
zip="$out/KeepAlive_${version}_darwin_universal.zip"

log() { echo "macos-app: $*" >&2; }

for old in "$app" "$zip"; do
	if [ -e "$old" ]; then
		log "$old is already there; move it away first"
		exit 1
	fi
done

set --
for arch in ${KEEPALIVE_APP_ARCHS:-arm64 x86_64}; do
	set -- "$@" --arch "$arch"
done
log "building the app ($*)"
swift build --package-path "$package" -c release --product KeepAlive "$@" >&2
bin=$(swift build --package-path "$package" -c release --product KeepAlive "$@" --show-bin-path)

mkdir -p "$app/Contents/MacOS" "$app/Contents/Helpers" "$app/Contents/Resources"
strip -x -o "$app/Contents/MacOS/KeepAlive" "$bin/KeepAlive" 2>/dev/null
# Not next to KeepAlive: on most disks the two names are the same file.
cp "$core" "$app/Contents/Helpers/keepalive"
cp "$package/App/AppIcon.icns" "$app/Contents/Resources/"
cp "$here/../LICENSE" "$app/Contents/Resources/LICENSE"
cp "$package/App/Info.plist" "$app/Contents/Info.plist"
numbers=$(printf '%s' "$version" | sed -n 's/^v\{0,1\}\([0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*\).*/\1/p')
for key in CFBundleShortVersionString CFBundleVersion; do
	/usr/libexec/PlistBuddy -c "Set :$key ${numbers:-0.0.0}" "$app/Contents/Info.plist"
done

"$here/macos-sign.sh" "$app"

if [ "${KEEPALIVE_APP_ZIP:-0}" = 1 ]; then
	ditto -c -k --keepParent "$app" "$zip"
	log "wrote $zip"
fi
log "built $app"
