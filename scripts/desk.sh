#!/bin/bash
# Builds the Mac app on the Mac, from the sources on this PC, in ~/omp-build/omoi-mac there.
#   desk.sh build                 Omoi.app, in ~/omp-build/omoi-mac/derived/Build/Products/Release
#   desk.sh shots [state ...]     pictures of its windows, drawn offscreen, into build/desk
#   desk.sh test                  the core tests
#   desk.sh live                  the core tests against a real `omp remote stdio` of $RIG on this PC, through the ssh link
# Nothing opens on the Mac's screen: the pictures come from a tool that can never become active.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/.." && pwd)
base=omp-build/omoi-mac
export MAC_DIR=$base/omoi
"$here/mac.sh" sync
# Its own home, so that what the tools keep stays in the build folder.
home="CFFIXED_USER_HOME=\$HOME/$base/home"
build() { ssh omp-mac "set -o pipefail; mkdir -p $base/home; cd $MAC_DIR && xcodebuild -project OMP.xcodeproj -scheme $1 -configuration $2 -destination platform=macOS,arch=arm64 -derivedDataPath ../derived -quiet build 2>&1 | { grep -vE '^\s*$|appintentsmetadataprocessor|Metadata extraction skipped' || true; }"; }
case ${1:-build} in
build) build Omoi "${CONFIG:-Release}" ;;
shots)
	shift
	build OmoiShots Debug
	ssh omp-mac "rm -rf $base/shots && cd $base && $home derived/Build/Products/Debug/OmoiShots.app/Contents/MacOS/OmoiShots shots $*"
	rm -rf "$root/build/desk" && mkdir -p "$root/build" && scp -qr "omp-mac:$base/shots" "$root/build/desk"
	;;
test) ssh omp-mac "cd $MAC_DIR/Core && $home swift test 2>&1" ;;
live)
	# The test home, its scripted model and a session; each connection to 47833 gets its own `omp remote stdio`.
	rig=${RIG:-$HOME/.omp/agy-tmp/mac/rig}
	"$rig/run.sh" stop
	trap '"$rig/run.sh" stop' EXIT
	"$rig/run.sh" start
	"$rig/run.sh" bridge
	until ls "$rig"/home/.omp/run/sessions/*.sock >/dev/null 2>&1; do sleep 0.3; done
	# 47822 is the one port the link lets this PC open on the Mac; the iPhone's tests use it too.
	flock "$HOME/.omp/agy-tmp/iphone/rig.lock" ssh -o ExitOnForwardFailure=yes -R 47822:127.0.0.1:47833 omp-mac \
		"cd $MAC_DIR/Core && $home OMP_STDIO='[\"/usr/bin/nc\",\"127.0.0.1\",\"47822\"]' swift test --filter 'Stdio|aPipe|stepsDraw' 2>&1"
	;;
esac
