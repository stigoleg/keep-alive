#!/bin/sh
# Runs install.sh, piped into sh as the README says, in clean containers of
# each package system. It installs the latest published release, so it needs
# the network and a running Docker daemon. DOCKER_DEFAULT_PLATFORM=linux/amd64
# tests another processor than this computer's.
set -eu
root=$(cd "$(dirname "$0")/../../.." && pwd)
logs=$(mktemp -d "${TMPDIR:-/tmp}/keepalive-install-test.XXXXXX")
trap 'rm -f "$logs"/*.log; rmdir "$logs"' EXIT

apt='apt-get update -qq && apt-get install -y -qq curl ca-certificates >/dev/null 2>&1'
package='cat /install.sh | sh >/out 2>&1 || { cat /out; exit 1; }
	cat /out; keepalive version &&
	test -f /usr/lib/udev/rules.d/60-keepalive-uinput.rules && ! grep "finds another one first" /out'

# The commands below are for the shell in the container.
# shellcheck disable=SC2016
own_folder='cat /install.sh | KEEPALIVE_BIN_DIR=$HOME/bin KEEPALIVE_VERSION=2.1.0 sh &&
	test "$("$HOME/bin/keepalive" version)" = "keepalive 2.1.0"'

# A curl that damages the package after the download.
# shellcheck disable=SC2016
tampered='mkdir /fake && printf "%s\n" "#!/bin/sh" "/usr/bin/curl \"\$@\" || exit" \
	"for f in /tmp/keepalive-install.*/keepalive_*; do [ ! -f \"\$f\" ] || echo x >>\"\$f\"; done" >/fake/curl &&
	chmod +x /fake/curl && if PATH=/fake:$PATH sh /install.sh; then exit 1; fi &&
	! command -v keepalive && ! ls /tmp/keepalive-install.* 2>/dev/null'

pids=
check() { # name, image, commands
	docker run --rm -v "$root/install.sh:/install.sh:ro" "$2" sh -c "$3" >"$logs/$1.log" 2>&1 &
	pids="$pids $1:$!"
}

check ubuntu ubuntu:24.04 "$apt && $package"
check debian debian:stable-slim "$apt && $package"
check fedora fedora:latest "$package"
check opensuse opensuse/tumbleweed "$package"
check alpine alpine:latest "apk add -q curl && $package"
check own-folder-not-root curlimages/curl:latest "$own_folder"
check tampered-download ubuntu:24.04 "$apt && $tampered"

failed=0
for p in $pids; do
	name=${p%%:*}
	if wait "${p##*:}"; then
		echo "ok      $name: $(grep '^keepalive: installed\|does not match' "$logs/$name.log" | tail -n 1)"
	else
		echo "FAILED  $name"
		sed 's/^/        /' "$logs/$name.log"
		failed=1
	fi
done
exit "$failed"
