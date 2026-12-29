#!/bin/bash
# Lets one PC open a shell on this Mac, over Tailscale only, to build the OMP iPhone app.
# Fill in @PC_KEY@ (the public SSH key of the PC) and @PC_IP@ (its Tailscale address) first.
#   bash mac-link.sh          set up, or repair
#   bash mac-link.sh remove   undo everything
set -euo pipefail
PC_KEY="@PC_KEY@"
PC_IP="@PC_IP@"
PORT=2222
DIR="$HOME/.omp-mac-link"
NAME=sh.omp.mac-link
PLIST="$HOME/Library/LaunchAgents/$NAME.plist"
SELF="$(id -un)"

launchctl bootout "gui/$(id -u)/$NAME" 2>/dev/null || true
if [ "${1:-}" = remove ]; then
	rm -rf "$DIR" "$PLIST"
	echo "Removed. The PC can no longer reach this Mac."
	exit
fi

TS=/Applications/Tailscale.app/Contents/MacOS/Tailscale
[ -x "$TS" ] || TS="$(command -v tailscale || true)"
IP="$([ -n "$TS" ] && "$TS" ip -4 2>/dev/null | head -1 || true)"
if [ -z "$IP" ]; then
	echo "Install Tailscale from https://tailscale.com/download, sign in with the account the PC uses, then run this again."
	exit 1
fi

umask 077
mkdir -p "$DIR" "$HOME/Library/LaunchAgents"
[ -f "$DIR/host_key" ] || ssh-keygen -q -t ed25519 -N '' -C omp-mac-link -f "$DIR/host_key"
# "restrict" turns off port, agent and X11 forwarding; "from" refuses every computer but the PC. The one exception is
# port 47822 on this Mac's loopback, through which the app under test reaches the PC (live-test.sh). The PC cannot
# reach through this Mac: port 1 stands for nothing.
echo "restrict,port-forwarding,permitlisten=\"localhost:47822\",permitopen=\"localhost:1\",from=\"$PC_IP\" $PC_KEY omp-pc" > "$DIR/authorized_keys"
cat > "$DIR/sshd_config" <<CONF
ListenAddress $IP
Port $PORT
HostKey "$DIR/host_key"
AuthorizedKeysFile "$DIR/authorized_keys"
PidFile "$DIR/sshd.pid"
AllowUsers $SELF
AuthenticationMethods publickey
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin no
UsePAM no
Subsystem sftp internal-sftp
CONF
/usr/sbin/sshd -t -f "$DIR/sshd_config"
cat > "$PLIST" <<XML
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>$NAME</string>
<key>ProgramArguments</key><array><string>/usr/sbin/sshd</string><string>-D</string><string>-e</string><string>-f</string><string>$DIR/sshd_config</string></array>
<key>RunAtLoad</key><true/>
<key>KeepAlive</key><true/>
<key>ThrottleInterval</key><integer>15</integer>
<key>StandardErrorPath</key><string>$DIR/log</string>
</dict></plist>
XML
launchctl bootstrap "gui/$(id -u)" "$PLIST"

xcodebuild -version 2>/dev/null || echo "Xcode is missing: install it from the App Store and open it once."
echo
echo "Done. The PC reaches this Mac on port $PORT with these: user, address, host key. None of it is secret."
echo "$SELF $IP $(cut -d' ' -f1,2 "$DIR/host_key.pub")"
