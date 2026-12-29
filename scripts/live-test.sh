#!/bin/bash
# Tests on the Mac against a real `omp remote` on this PC, reached through the ssh connection.
#   live-test.sh core      the connection and session logic
#   live-test.sh app       the whole app in the simulator; pictures of every screen land in build/shots
# Needs the test home of $RIG (an isolated omp with a scripted model), its `config.yml` and its `run.sh`.
# MAC_DIR is the folder on the Mac, as for mac.sh.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
rig=${RIG:-$HOME/.omp/agy-tmp/iphone}
fork=${OMP_FORK:-$here/../../omp-sync}
dir=${MAC_DIR:-omp-build/omp-ios}
omp="env -i HOME=$rig/home PATH=$PATH TERM=xterm-256color bun $fork/packages/coding-agent/src/cli.ts"
stop() { "$rig/run.sh" stop; pkill -u "$(id -u)" -f 'iphone/serve.ts' || true; }
trap stop EXIT
stop
rm -rf "$rig/home/.omp/remote" "$rig/home/.omp/agent/sessions"
# The test of the settings changes them, and may have been ended before it changed them back.
cp "$rig/config.yml" "$rig/home/.omp/agent/config.yml"
MAC_DIR=$dir "$here/mac.sh" sync
# Built before the pairing starts: its code is good for two minutes.
app="-project OMP.xcodeproj -scheme OMP -destination 'platform=iOS Simulator,name=${DEVICE:-iPhone 18 Pro Max}' -derivedDataPath build -only-testing:OMPUITests/FlowTests CODE_SIGN_IDENTITY=-"
[ "${1:-core}" = core ] || ssh omp-mac "set -o pipefail; cd $dir && xcodebuild build-for-testing $app 2>&1 | grep -E 'error:|BUILD'"
"$rig/run.sh" start
until ls "$rig"/home/.omp/run/sessions/*.sock >/dev/null 2>&1; do sleep 0.3; done
sleep 1
"$rig/run.sh" serve >/dev/null 2>&1 </dev/null
tmux -L ompt new-window -d -n pair -t o "$omp remote pair; sleep 60"
tmux -L ompt resize-window -t pair -x 120 -y 60
until tmux -L ompt capture-pane -p -t pair | grep -q 'Scan this'; do sleep 0.2; done
# The test service has its own port here; a real one has 47821.
# The only port mac-link.sh lets the PC open on the Mac.
port=47822
link=$(uv run -q --no-project --with zxing-cpp --with numpy python "$rig/qr.py" |
	python3 -c 'import json,sys,urllib.parse as u; q=json.load(sys.stdin); q["host"]="127.0.0.1"; q["port"]=sys.argv[1]; print("omp-remote://pair?"+u.urlencode({k:q[k] for k in ("host","port","fp","secret")}))' "$port")
(
	until tmux -L ompt capture-pane -p -t pair 2>/dev/null | grep -q 'wants to pair'; do sleep 0.2; done
	tmux -L ompt capture-pane -p -t pair | grep -oE '[0-9]{3} [0-9]{3}' | head -1 | sed 's/^/PC CODE /; s/\([0-9]\{3\}\) \([0-9]\{3\}\)$/\1\2/'
	tmux -L ompt send-keys -t pair y Enter
) &
mac() { ssh -o ExitOnForwardFailure=yes -R "$port:127.0.0.1:47831" omp-mac "cd $dir && $1"; }
if [ "${1:-core}" = core ]; then
	mac "cd Core && OMP_LINK='$link' swift test 2>&1"
else
	result=0
	mac "rm -rf build/flow.xcresult build/shots && TEST_RUNNER_OMP_LINK='$link' xcodebuild test-without-building $app -resultBundlePath build/flow.xcresult -collect-test-diagnostics never 2>&1" || result=$?
	ssh omp-mac "cd $dir && xcrun xcresulttool export attachments --path build/flow.xcresult --output-path build/shots >/dev/null && python3 scripts/name-shots.py build/shots"
	rm -rf "$here/../build/shots" && mkdir -p "$here/../build" && scp -qr "omp-mac:$dir/build/shots" "$here/../build/shots"
	exit $result
fi
