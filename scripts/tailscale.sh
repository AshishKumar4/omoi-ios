#!/bin/bash
# Builds Tailscale's own library on the Mac into Tailnet/Vendor, at a fixed revision with tailscale.patch, which adds a
# proxy that survives the app's sleep, and mends the way to the PC when a connection gets no answer. Needs Go in
# ~/omp-build/go.
set -euo pipefail
revision=6e39932dde8ba75d13a79281cb0792d78e74e79f
scp -q "$(dirname "$0")/tailscale.patch" omp-mac:omp-build/tailscale.patch
ssh omp-mac "set -e; export PATH=\$HOME/omp-build/go/bin:\$PATH GOPATH=\$HOME/omp-build/gopath GOCACHE=\$HOME/omp-build/gocache
	cd ~/omp-build; [ -d libtailscale ] || git clone -q https://github.com/tailscale/libtailscale.git
	cd libtailscale; git cat-file -e $revision 2>/dev/null || git fetch -q --unshallow origin; git checkout -qf $revision
	# Its make does not see that Go sources changed, so nothing may be left of the last build.
	git clean -fdxq
	git apply ../tailscale.patch; go test -run 'TestProxy|TestLog|TestWay' .
	cd swift; make ios-fat >~/omp-build/tailscale.log 2>&1 || { tail -20 ~/omp-build/tailscale.log; exit 1; }
	mkdir -p ~/omp-build/omp-ios/Tailnet/Vendor
	rsync -a --delete build/Build/Products/Release-iphonefat/TailscaleKit.xcframework ~/omp-build/omp-ios/Tailnet/Vendor/"
