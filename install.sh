#!/bin/sh
# Installs the latest keepalive on Linux or macOS:
#
#   curl -fsSL https://raw.githubusercontent.com/stigoleg/keep-alive/main/install.sh | sh
#
# On Linux it installs the .deb, .rpm or .apk for this computer's processor.
# On macOS, and on a Linux without apt, dnf, yum, zypper or apk, it puts the
# program in /usr/local/bin. Every download is checked against the release's
# checksums.txt.
#
# Environment (after the pipe: "| KEEPALIVE_VERSION=2.1.1 sh"):
#   KEEPALIVE_VERSION  this version instead of the latest
#   KEEPALIVE_BIN_DIR  put only the program in this folder, without a package
set -eu

repo=https://github.com/stigoleg/keep-alive
tmp=

say() { echo "keepalive: $*"; }

die() {
	echo "keepalive: $*" >&2
	exit 1
}

has() { command -v "$1" >/dev/null 2>&1; }

fetch() { curl -fsSL --proto '=https' --retry 3 "$@"; }

as_root() {
	if [ "$(id -u)" = 0 ]; then
		"$@"
	elif has sudo; then
		sudo "$@"
	elif has doas; then
		doas "$@"
	else
		die "this needs root. Run it as root, or set KEEPALIVE_BIN_DIR to a folder of yours"
	fi
}

cleanup() {
	[ -n "$tmp" ] || return 0
	rm -f "$tmp"/keepalive* "$tmp/checksums.txt"
	rmdir "$tmp"
}

# real_path resolves links to the folder of a program: /usr/sbin is /usr/bin on
# Fedora.
real_path() { echo "$(cd "${1%/*}" && pwd -P)/${1##*/}"; }

# package_kind prints which download this system installs.
package_kind() {
	if [ "$(uname -s)" = Darwin ] || [ -n "${KEEPALIVE_BIN_DIR:-}" ]; then
		echo tar.gz
	elif has apt-get && has dpkg; then
		echo deb
	elif has apk; then
		echo apk
	elif has dnf || has yum || has zypper; then
		echo rpm
	else
		echo tar.gz
	fi
}

# platform prints the system and processor as the downloads name them. The
# package manager knows best: a 32-bit system can run on a 64-bit kernel.
platform() {
	if [ "$(uname -s)" = Darwin ]; then
		echo darwin_universal
		return
	fi
	machine=$(uname -m)
	case $1 in
	deb) arch=$(dpkg --print-architecture) ;;
	apk) arch=$(apk --print-arch) ;;
	*) arch=$machine ;;
	esac
	case $machine in
	armv6*) arch=$machine ;; # Debian calls ARMv6 armhf too
	esac
	case $arch in
	amd64 | x86_64) echo linux_amd64 ;;
	arm64 | aarch64 | armv8*) echo linux_arm64 ;;
	i386 | i486 | i586 | i686 | x86) echo linux_386 ;;
	armhf | armv7*) echo linux_armv7 ;;
	*) die "there is no download for this processor ($arch). Build it with Go: $repo#go" ;;
	esac
}

# latest prints the newest version, from where GitHub's "latest" link leads.
latest() {
	url=$(fetch --head -o /dev/null -w '%{url_effective}' "$repo/releases/latest") ||
		die "cannot reach $repo"
	echo "${url##*/v}"
}

download() {
	fetch -o "$tmp/checksums.txt" "$repo/releases/download/v$version/checksums.txt" ||
		die "cannot download keepalive $version from $repo/releases"
	want=
	while read -r sum name; do
		if [ "$name" = "$1" ]; then want=$sum; fi
	done <"$tmp/checksums.txt"
	[ -n "$want" ] || die "keepalive $version has no $1"
	fetch -o "$tmp/$1" "$repo/releases/download/v$version/$1" || die "cannot download $1"
	if has sha256sum; then
		got=$(sha256sum "$tmp/$1")
	else
		got=$(shasum -a 256 "$tmp/$1")
	fi
	[ "${got%% *}" = "$want" ] || die "$1 does not match its checksum; nothing was installed"
}

install_program() {
	tar -xzf "$tmp/$1" -C "$tmp" keepalive
	dir=${KEEPALIVE_BIN_DIR:-/usr/local/bin}
	if mkdir -p "$dir" 2>/dev/null && [ -w "$dir" ]; then
		install -m 755 "$tmp/keepalive" "$dir/keepalive"
	else
		as_root mkdir -p "$dir"
		as_root install -m 755 "$tmp/keepalive" "$dir/keepalive"
	fi
	program=$dir/keepalive
}

main() {
	has curl || die "this needs curl"
	case $(uname -s) in
	Linux) ;;
	Darwin)
		if [ -z "${KEEPALIVE_BIN_DIR:-}" ] && has brew && brew list --cask keepalive >/dev/null 2>&1; then
			die "Homebrew installed keepalive here. Update it with: brew upgrade --cask stigoleg/tap/keepalive"
		fi
		;;
	*) die "this script is for Linux and macOS. On Windows, use Scoop: $repo#scoop-windows" ;;
	esac

	kind=$(package_kind)
	platform=$(platform "$kind")
	version=${KEEPALIVE_VERSION:-$(latest)}
	version=${version#v}
	case $version in
	[0-9]*.[0-9]*.[0-9]*) ;;
	*) die "\"$version\" is not a version" ;;
	esac
	file=keepalive_${version}_$platform.$kind

	tmp=$(mktemp -d "${TMPDIR:-/tmp}/keepalive-install.XXXXXX")
	trap cleanup EXIT
	trap 'exit 1' HUP INT TERM
	say "downloading $file"
	download "$file"
	# apt reads the package as a user of its own.
	chmod 755 "$tmp"
	chmod 644 "$tmp/$file"

	say "installing it"
	program=/usr/bin/keepalive
	case $kind in
	deb) as_root apt-get install -y "$tmp/$file" ;;
	apk) as_root apk add --allow-untrusted "$tmp/$file" ;;
	rpm)
		if has dnf; then
			as_root dnf install -y "$tmp/$file"
		elif has yum; then
			as_root yum install -y "$tmp/$file"
		else
			as_root zypper --non-interactive install --allow-unsigned-rpm "$tmp/$file"
		fi
		;;
	*) install_program "$file" ;;
	esac

	installed=$("$program" version) || die "$program does not start"
	say "installed $installed as $program"
	found=$(command -v keepalive || true)
	if [ -z "$found" ]; then
		say "${program%/*} is not in your PATH; add it to run keepalive by name"
	elif [ "$(real_path "$found")" != "$(real_path "$program")" ]; then
		say "note: your PATH finds another one first: $found"
	fi
	say "run \"keepalive\" to start, and \"keepalive doctor\" to see what -a needs here"
}

# Last, so that a download that breaks off runs nothing.
main "$@"
