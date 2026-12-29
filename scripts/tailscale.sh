#!/bin/bash
# Builds Tailscale's own library on the Mac into Tailnet/Vendor, at a fixed revision. Needs Go in ~/omp-build/go.
set -euo pipefail
revision=6e39932dde8ba75d13a79281cb0792d78e74e79f
ssh omp-mac "set -e; export PATH=\$HOME/omp-build/go/bin:\$PATH GOPATH=\$HOME/omp-build/gopath GOCACHE=\$HOME/omp-build/gocache
	cd ~/omp-build; [ -d libtailscale ] || git clone -q https://github.com/tailscale/libtailscale.git
	cd libtailscale; git cat-file -e $revision 2>/dev/null || git fetch -q --unshallow origin; git checkout -q $revision
	cd swift; make ios-fat >~/omp-build/tailscale.log 2>&1 || { tail -20 ~/omp-build/tailscale.log; exit 1; }
	mkdir -p ~/omp-build/omp-ios/Tailnet/Vendor
	rsync -a --delete build/Build/Products/Release-iphonefat/TailscaleKit.xcframework ~/omp-build/omp-ios/Tailnet/Vendor/"
