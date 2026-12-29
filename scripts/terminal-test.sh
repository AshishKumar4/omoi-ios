#!/bin/bash
# The iPhone app's terminals in the simulator on the Mac, against a real `omp remote serve` on this PC with a home and a
# tmux server of its own (the service's test/remote/fixtures/paired-service.ts), reached through the ssh connection.
# The test cuts the connection on its way and lets it come back; the window the PC had keeps its size throughout.
# Pictures land in build/terminal-shots.
#   DEVICE='iPhone 18 Pro Max' terminal-test.sh
# OMP_FORK is the omp checkout with the service; MAC_DIR the folder on the Mac, as for mac.sh.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/.." && pwd)
fork=${OMP_FORK:-$root/../omp-sync}
# The service this app is made for, as published.
revision=$(cat "$root/scripts/omoi-revision")
[ "$(git -C "$fork" rev-parse HEAD)" = "$(git -C "$fork" rev-parse "$revision")" ] || { echo "Check out $revision in $fork: the test runs that service."; exit 1; }
dir=${MAC_DIR:-omp-build/omp-ios}
device=${DEVICE:-iPhone 18 Pro Max}
# The one port the link lets this PC open on the Mac; the service has its own here.
port=47822
service=47831
out=$root/build/terminal-test
rm -rf "$out" && mkdir -p "$out"
app="-project OMP.xcodeproj -scheme OMP -destination 'platform=iOS Simulator,name=$device' -derivedDataPath build -only-testing:OMPUITests/TerminalTests CODE_SIGN_IDENTITY=-"
MAC_DIR=$dir "$here/mac.sh" sync
ssh omp-mac "set -o pipefail; cd $dir && xcodebuild build-for-testing $app 2>&1 | grep -E 'error:|BUILD'"

# The service prints its home first, then the link to pair with.
coproc SERVICE { cd "$fork/packages/coding-agent" && HOST=127.0.0.1 PORT=$service LINK_PORT=$port exec bun test/remote/fixtures/paired-service.ts 2>"$out/service.log"; }
read -r first <&"${SERVICE[0]}"
home=$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["home"])' "$first")
read -r offer <&"${SERVICE[0]}"
link=$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["link"])' "$offer")
tunnel() { ssh -N -o ExitOnForwardFailure=yes -R "$port:127.0.0.1:$service" omp-mac & }
cleanup() {
	pkill -f "ssh -N -o ExitOnForwardFailure=yes -R $port:127.0.0.1:$service" || true
	[ -n "${watching:-}" ] && kill "$watching" 2>/dev/null || true
	# A stop ends it with nothing left: not the service, its tmux server, nor its home.
	kill "$SERVICE_PID" 2>/dev/null || true
	wait "$SERVICE_PID" 2>/dev/null || true
}
trap cleanup EXIT
tunnel
# The size of the PC's window, twice a second, while the phone looks at it and after.
(while sleep 0.5; do TMUX_TMPDIR="$home" tmux display -p -t work '#{window_width}x#{window_height}' 2>/dev/null || true; done) >"$out/sizes.txt" &
watching=$!

result=0
ssh omp-mac "cd $dir && rm -rf build/terminal.xcresult && TEST_RUNNER_OMP_LINK='$link' xcodebuild test-without-building $app -resultBundlePath build/terminal.xcresult -collect-test-diagnostics never 2>&1" |
	while IFS= read -r line; do
		printf '%s\n' "$line"
		case $line in
		*"OMOI CUT"*) pkill -f "ssh -N -o ExitOnForwardFailure=yes -R $port:127.0.0.1:$service" || true ;;
		*"OMOI HEAL"*) tunnel ;;
		esac
	done || result=$?
sizes=$(sort -u "$out/sizes.txt" | tr '\n' ' ')
echo "The PC's window was: $sizes"
[ "$sizes" = "100x30 " ] || { echo "It changed its size while the phone looked."; result=1; }
ssh omp-mac "cd $dir && xcrun xcresulttool export attachments --path build/terminal.xcresult --output-path build/terminal-shots >/dev/null && python3 scripts/name-shots.py build/terminal-shots"
rm -rf "$root/build/terminal-shots" && scp -qr "omp-mac:$dir/build/terminal-shots" "$root/build/terminal-shots"
exit $result
