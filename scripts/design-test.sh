#!/bin/bash
# Taps through the design with made-up sessions in the simulator; needs no PC.
# The simulator runs with Reduce Transparency and Reduce Motion: with them a system
# bar over the conversation once hid all of it, and no other test saw that.
set -euo pipefail
"$(dirname "$0")/mac.sh" sync
settings() { ssh omp-mac "for key in EnhancedBackgroundContrastEnabled ReduceMotionEnabled; do xcrun simctl spawn 'iPhone 18 Pro Max' defaults $1 com.apple.Accessibility \$key ${2:-}; done"; }
trap 'settings delete || true' EXIT
settings write '-bool true'
ssh omp-mac "cd omp-build/omp-ios && xcodebuild test -project OMP.xcodeproj -scheme OMP -destination 'platform=iOS Simulator,name=iPhone 18 Pro Max' -derivedDataPath build -only-testing:OMPUITests/DesignTests${1:+/$1} -collect-test-diagnostics never CODE_SIGN_IDENTITY=- 2>&1" | grep -E "error:|Test Case.*(passed|failed)|t = .*(Tap|Close|Usage)" | sed 's#/Users/[^/]*/omp-build/omp-ios/##g' | cut -c1-190
