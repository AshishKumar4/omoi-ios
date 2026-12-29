#!/bin/bash
# Pictures of real sessions in the design: real.sh <folder with exported entries> [working]. Nothing is kept on the Mac.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd); from=$1; device="iPhone 18 Pro Max"; names=$(cd "$from" && ls *.json | sed 's/\.json//' | tr '\n' ' ')
"$root/scripts/mac.sh" sync; rsync -a --delete "$from/" omp-mac:omp-build/real/
ssh omp-mac "cd omp-build/omp-ios && xcodebuild -project OMP.xcodeproj -scheme OMP -configuration Debug -destination 'platform=iOS Simulator,name=$device' -derivedDataPath ../derived-design -quiet CODE_SIGN_IDENTITY=- build >../design-build.log 2>&1 || { grep -E 'error:' ../design-build.log; exit 1; }
	xcrun simctl boot '$device' 2>/dev/null; xcrun simctl bootstatus '$device' >/dev/null; xcrun simctl ui '$device' appearance dark; xcrun simctl install '$device' ../derived-design/Build/Products/Debug-iphonesimulator/OMP.app; rm -rf ../design; mkdir ../design; SIMCTL_CHILD_OMP_DEMO=done xcrun simctl launch '$device' dev.omp-remote.app >/dev/null; sleep 7
	for s in $names; do for n in ${TAKE:-34}; do ${2:+SIMCTL_CHILD_OMP_WORKING=1} SIMCTL_CHILD_OMP_TAKE=\$n SIMCTL_CHILD_OMP_DEMO=\$HOME/omp-build/real/\$s.json xcrun simctl launch --terminate-running-process '$device' dev.omp-remote.app >/dev/null; sleep 2.5; xcrun simctl io '$device' screenshot ../design/\$s-\$n.png >/dev/null 2>&1; done; done; xcrun simctl terminate '$device' dev.omp-remote.app; rm -rf ../real"
rm -rf "$root/build/design"; scp -qr omp-mac:omp-build/design "$root/build/design"; ssh omp-mac 'rm -rf omp-build/design'
cd "$root/build/design" && magick montage *.png -resize 520x -geometry +12+12 -background '#3a3a40' -tile 6x ../real.png
