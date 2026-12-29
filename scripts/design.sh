#!/bin/bash
# Pictures of the design with made-up sessions, at the size of an iPhone 18 Pro Max: design.sh [state...]
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd); states=${*:-home done chat think write open}; device="iPhone 18 Pro Max"
"$root/scripts/mac.sh" sync
ssh omp-mac "cd omp-build/omp-ios && xcodebuild -project OMP.xcodeproj -scheme OMP -configuration Debug -destination 'platform=iOS Simulator,name=$device' -derivedDataPath ../derived-design -quiet CODE_SIGN_IDENTITY=- build >../design-build.log 2>&1 || { grep -E 'error:' ../design-build.log; exit 1; }
	xcrun simctl boot '$device' 2>/dev/null; xcrun simctl bootstatus '$device' >/dev/null; xcrun simctl install '$device' ../derived-design/Build/Products/Debug-iphonesimulator/OMP.app; mkdir -p ../design; rm -rf ../design; mkdir ../design
	SIMCTL_CHILD_OMP_DEMO=home xcrun simctl launch --terminate-running-process '$device' dev.omp-remote.app >/dev/null; sleep 6
	for look in dark light; do xcrun simctl ui '$device' appearance \$look; for s in $states; do SIMCTL_CHILD_OMP_DEMO=\$s xcrun simctl launch --terminate-running-process '$device' dev.omp-remote.app >/dev/null; sleep 3; xcrun simctl io '$device' screenshot --mask=black ../design/\$s-\$look.png >/dev/null 2>&1; done; done; xcrun simctl terminate '$device' dev.omp-remote.app"
rm -rf "$root/build/design"; scp -qr omp-mac:omp-build/design "$root/build/design"
cd "$root/build/design"; for look in dark light; do magick montage $(for s in $states; do echo $s-$look.png; done) -resize 440x -geometry +14+14 -background '#3a3a40' -tile 6x ../design-$look.png; done
