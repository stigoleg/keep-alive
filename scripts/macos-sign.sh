#!/bin/sh
# Signs (and optionally notarizes) the macOS universal binary or the menu bar
# app: scripts/macos-sign.sh <binary or .app>. GoReleaser runs it on the binary
# as the universal_binaries post hook, and scripts/macos-app.sh on the app,
# which holds a copy of that signed binary.
#
# The Accessibility grant that --active needs is tied to the code signature,
# so the identifiers and the Developer ID must never change between releases.
#
# Environment:
#   KEEPALIVE_SIGN=0             skip signing (CI and machines without the identity)
#   KEEPALIVE_SIGN_IDENTITY      codesign identity (default: the Developer ID below)
#   KEEPALIVE_NOTARIZE=1         notarize after signing (make release sets it)
#   KEEPALIVE_NOTARY_PROFILE     notarytool keychain profile (default: keepalive-notary)
#
# A bare Mach-O binary cannot be stapled: Gatekeeper fetches the notarization
# ticket online on first launch. The app carries its ticket.
set -eu

bin=${1:?usage: macos-sign.sh <binary or .app>}
identity=${KEEPALIVE_SIGN_IDENTITY:-Developer ID Application: Stig-Ole Gundersen (49P95434EE)}
core_identifier=io.github.stigoleg.keepalive
case $bin in
*.app) app=1 identifier=$core_identifier.app ;;
*) app=0 identifier=$core_identifier ;;
esac
core="$bin/Contents/Helpers/keepalive" # inside the app
profile=${KEEPALIVE_NOTARY_PROFILE:-keepalive-notary}

log() { echo "macos-sign: $*" >&2; }

if [ "${KEEPALIVE_SIGN:-1}" = 0 ]; then
	if [ "${KEEPALIVE_NOTARIZE:-0}" = 1 ]; then
		log "KEEPALIVE_NOTARIZE=1 needs a signed binary; unset KEEPALIVE_SIGN=0"
		exit 1
	fi
	if [ "$app" = 1 ]; then # macOS opens no app without any signature
		codesign --force --sign - --identifier "$core_identifier" "$core"
		codesign --force --sign - "$bin"
	fi
	log "KEEPALIVE_SIGN=0: leaving $bin without a Developer ID signature"
	exit 0
fi

if ! security find-identity -v -p codesigning | grep -qF "\"$identity\""; then
	log "no valid codesigning identity \"$identity\" in the keychain"
	log "set KEEPALIVE_SIGN=0 for an unsigned build, or KEEPALIVE_SIGN_IDENTITY"
	exit 1
fi

if [ "$app" = 1 ] && ! codesign --verify --strict -R="identifier $core_identifier and anchor apple generic" "$core" 2>/dev/null; then
	codesign --force --options runtime --timestamp --identifier "$core_identifier" --sign "$identity" "$core"
fi
codesign --force --options runtime --timestamp --identifier "$identifier" --sign "$identity" "$bin"
codesign --verify --strict --verbose=2 "$bin"
log "signed $bin as $identifier"

if [ "${KEEPALIVE_NOTARIZE:-0}" != 1 ]; then
	log "KEEPALIVE_NOTARIZE is not 1: skipping notarization"
	exit 0
fi

work=$(mktemp -d "${TMPDIR:-/tmp}/keepalive-notary.XXXXXX")
trap 'rm -rf "$work"' EXIT
zip="$work/keepalive.zip"
ditto -c -k --keepParent "$bin" "$zip"

log "submitting to the notary service with profile $profile (waits for the result)"
xcrun notarytool submit "$zip" --keychain-profile "$profile" --wait --timeout 30m \
	--output-format plist >"$work/result.plist" || true
result() { # result <key>: a value from notarytool's plist, or nothing
	v=$(/usr/libexec/PlistBuddy -c "Print :$1" "$work/result.plist" 2>/dev/null) || v=
	printf '%s' "$v"
}
status=$(result status)
id=$(result id)
if [ "$status" != Accepted ]; then
	if [ -z "$id" ]; then
		log "the submission failed (see the notarytool error above)"
		exit 1
	fi
	log "notarization finished with status ${status:-unknown} (submission $id)"
	xcrun notarytool log "$id" --keychain-profile "$profile" >&2 || true
	exit 1
fi
log "notarized (submission $id)"

# Gatekeeper must now accept the result. "--type execute" rejects any bare CLI
# binary as "not an app"; "--type open" with the primary-signature context
# assesses the signature itself, with the online ticket. The ticket can take
# a moment to show up, so try a few times.
#
# A Mac that has seen the binary before its notarization, as when the release
# preview was run (the same source gives the same code hash), remembers for
# some minutes that there is no ticket. Then Apple's ticket service, which
# Gatekeeper on every other Mac asks, decides.
tickets=https://api.apple-cloudkit.com/database/1/com.apple.gk.ticket-delivery/production/public/records/lookup
has_ticket() { # whether Apple has a ticket for every architecture of $bin
	archs=$(lipo -archs "$bin") && [ -n "$archs" ] || return 1
	for arch in $archs; do
		hash=$(codesign --display --verbose=4 --architecture "$arch" "$bin" 2>&1 | sed -n 's/^CDHash=//p')
		[ -n "$hash" ] || return 1
		curl --silent --show-error --fail --max-time 20 --header 'Content-Type: application/json' \
			--data "{\"records\":[{\"recordName\":\"2/2/$hash\"}]}" "$tickets" |
			grep -q '"recordType" *: *"DeveloperIDTicket"' || return 1
	done
}
if [ "$app" = 1 ]; then
	xcrun stapler staple "$bin" >&2 || { sleep 15; xcrun stapler staple "$bin" >&2; }
	set -- --type execute
else
	set -- --type open --context context:primary-signature
fi
tries=3
while :; do
	assess=$(spctl --assess "$@" -v "$bin" 2>&1) && ok=1 || ok=0
	printf '%s\n' "$assess" | sed 's/^/macos-sign: spctl: /' >&2
	if [ "$ok" = 1 ] && printf '%s\n' "$assess" | grep -qF 'source=Notarized Developer ID'; then
		break
	fi
	if [ "$app" = 0 ] && printf '%s\n' "$assess" | grep -qF 'source=Unnotarized Developer ID' && has_ticket; then
		log "Apple has the ticket for $bin; only this Mac does not know it yet"
		exit 0
	fi
	tries=$((tries - 1))
	if [ "$tries" -le 0 ]; then
		log "Gatekeeper does not accept $bin as notarized (submission $id)"
		exit 1
	fi
	log "Gatekeeper does not accept it yet; retrying in 15 s"
	sleep 15
done
log "Gatekeeper accepts $bin (Notarized Developer ID)"
