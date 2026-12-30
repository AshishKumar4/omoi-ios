#!/bin/bash
# Builds and tests on the Mac, from the sources on this PC.
#   mac.sh sync                   only copy the sources
#   mac.sh test                   core tests
#   mac.sh build                  the app, for the simulator
#   mac.sh device                 sign the app and install it on the connected iPhone
#   mac.sh run [light|dark]       build, start it in the simulator, save a screenshot to build/screen.png
# MAC_DIR is the folder on the Mac, under the home folder; the SDK goes next to it.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
fork=${OMP_FORK:-$root/../omp-sync}
device=${DEVICE:-iPhone 18 Pro}
dir=${MAC_DIR:-omp-build/omp-ios}
# The Swift types of the service this app is made for: Omoi at the commit in scripts/omoi-revision, whatever is checked
# out there now.
revision=$(cat "$root/scripts/omoi-revision")
sdk=$root/build/omoi-sdk
rm -rf "$sdk" && mkdir -p "$sdk"
git -C "$fork" archive "$revision" sdk/swift/omp-rpc | tar -x -C "$sdk"
# The core the apps share at the same revision, as omoi's Core workflow built it there: the Mac has no Rust.
core=$root/build/OmoiCore
if [ "$(cat "$core/.revision" 2>/dev/null)" != "$revision" ]; then
	commit=$(git -C "$fork" rev-parse "$revision")
	run=$(gh run list -R AshishKumar4/omoi -w Core --commit "$commit" --status success --json databaseId --jq '.[0].databaseId')
	[ -n "$run" ] || { echo "omoi's Core workflow has not built $revision: push it to a build/core-* branch"; exit 1; }
	rm -rf "$core"
	gh run download "$run" -R AshishKumar4/omoi -n OmoiCore -D "$core"
	echo "$revision" >"$core/.revision"
fi
ssh omp-mac "mkdir -p $dir $dir/../omp-sync/sdk/swift/omp-rpc $dir/../omp-sync/OmoiCore"
rsync -az --delete --exclude .git --exclude .build --exclude build --exclude Vendor --exclude xcuserdata "$root/" "omp-mac:$dir/"
rsync -az --delete --checksum --exclude .build "$sdk/sdk/swift/omp-rpc/" "omp-mac:$dir/../omp-sync/sdk/swift/omp-rpc/"
rsync -az --delete --checksum --exclude .build --exclude .revision "$core/" "omp-mac:$dir/../omp-sync/OmoiCore/"

build='xcodebuild -project OMP.xcodeproj -scheme OMP -configuration Debug -destination "platform=iOS Simulator,name='$device'" -derivedDataPath build -quiet CODE_SIGN_IDENTITY=- build'
case ${1:-build} in
sync) ;;
test) ssh omp-mac "cd $dir/Core && swift test 2>&1" ;;
build) ssh omp-mac "cd $dir && $build 2>&1" ;;
run)
	ssh omp-mac "cd $dir && $build 2>&1 && (xcrun simctl boot '$device' 2>/dev/null || true) && xcrun simctl bootstatus '$device' >/dev/null &&
		xcrun simctl ui '$device' appearance ${2:-dark} && xcrun simctl install '$device' build/Build/Products/Debug-iphonesimulator/OMP.app &&
		xcrun simctl launch --terminate-running-process '$device' dev.omp-remote.app && sleep 3 && xcrun simctl io '$device' screenshot build/screen.png 2>/dev/null"
	mkdir -p "$root/build" && scp -q omp-mac:$dir/build/screen.png "$root/build/screen.png"
	;;
device)
	# The team is the one Xcode made the development certificate for.
	team=$(ssh omp-mac 'security find-certificate -c "Apple Development" -p 2>/dev/null | openssl x509 -noout -subject' | sed -n 's/.*OU *= *\([A-Z0-9]*\).*/\1/p')
	[ -n "$team" ] || { echo "No certificate yet: Xcode > Settings > Accounts > Manage Certificates > + > Apple Development"; exit 1; }
	phone=$(ssh omp-mac 'xcrun devicectl list devices --hide-headers 2>/dev/null' | grep physical | grep -oE '[0-9A-F]{8}-[0-9A-F]{16}' | head -1)
	[ -n "$phone" ] || { echo "No iPhone: connect it to the Mac, unlock it and trust the Mac"; exit 1; }
	# Naming the phone is what registers it with the team.
	ssh omp-mac "cd $dir && xcodebuild -project OMP.xcodeproj -scheme OMP -configuration ${CONFIG:-Release} -destination 'id=$phone' -derivedDataPath ../derived-device -allowProvisioningUpdates -allowProvisioningDeviceRegistration DEVELOPMENT_TEAM=$team -quiet build 2>&1 &&
		xcrun devicectl device install app --device $phone ../derived-device/Build/Products/${CONFIG:-Release}-iphoneos/OMP.app >/dev/null &&
		xcrun devicectl device process launch --terminate-existing --device $phone dev.omp-remote.app >/dev/null && sleep 4 &&
		if xcrun devicectl device info processes --device $phone 2>/dev/null | grep -q 'OMP.app/OMP'; then echo 'Installed, and it runs.'; else echo 'It does not stay open: see its crash report.'; exit 1; fi"
	;;
esac
