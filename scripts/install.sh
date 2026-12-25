#!/bin/bash
# Cài agent lên Mac mini và app lên MacBook. Chạy lại để cập nhật. Không dùng sudo.
set -euo pipefail
cd "$(dirname "$0")/.."
if [ -f scripts/local.env ]; then . scripts/local.env; fi
BUNDLE_ID="${BUNDLE_ID:-io.github.macremote}"
SSH_HOST="${SSH_HOST:-macmini}"
: "${MINI_IP:?Đặt MINI_IP trong scripts/local.env (IP Tailscale của Mac mini)}"
: "${AIR_IP:?Đặt AIR_IP trong scripts/local.env (IP Tailscale của MacBook)}"
PORT="${PORT:-47800}"
LABEL="$BUNDLE_ID.agent"
[ -d dist/MacRemote.app ] && [ -d dist/MacRemoteAgent.app ] || scripts/build.sh

CONF="$HOME/Library/Application Support/MacRemote"
umask 077
mkdir -p "$CONF"
[ -s "$CONF/secret.key" ] || openssl rand -base64 32 > "$CONF/secret.key"
chmod 600 "$CONF/secret.key"
printf '{"host":"%s","port":%s,"peer":"%s"}\n' "$MINI_IP" "$PORT" "$AIR_IP" > "$CONF/config.json"

echo "== Mac mini"
# Khoá đi qua stdin của SSH, không nằm trên dòng lệnh.
tar -C "$CONF" -cf - secret.key config.json | ssh "$SSH_HOST" \
  'umask 077; d="$HOME/Library/Application Support/MacRemote"; mkdir -p "$d" && tar -C "$d" -xf - && chmod 600 "$d/secret.key"'
COPYFILE_DISABLE=1 tar -C dist -cf - MacRemoteAgent.app | ssh "$SSH_HOST" \
  'mkdir -p ~/Applications ~/Library/LaunchAgents ~/Library/Logs; launchctl bootout gui/$(id -u)/'$LABEL' 2>/dev/null; rm -rf ~/Applications/MacRemoteAgent.app; tar -C ~/Applications -xf -'
ssh "$SSH_HOST" "sh -s" <<R
cat > ~/Library/LaunchAgents/$LABEL.plist <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>$LABEL</string>
<key>ProgramArguments</key><array><string>\$HOME/Applications/MacRemoteAgent.app/Contents/MacOS/MacRemoteAgent</string></array>
<key>AssociatedBundleIdentifiers</key><string>$LABEL</string>
<key>RunAtLoad</key><true/>
<key>KeepAlive</key><true/>
<key>ThrottleInterval</key><integer>10</integer>
<key>ProcessType</key><string>Interactive</string>
<key>LimitLoadToSessionType</key><string>Aqua</string>
<key>StandardOutPath</key><string>\$HOME/Library/Logs/MacRemoteAgent.log</string>
<key>StandardErrorPath</key><string>\$HOME/Library/Logs/MacRemoteAgent.log</string>
</dict></plist>
P
chmod 644 ~/Library/LaunchAgents/$LABEL.plist
for i in 1 2 3 4 5; do launchctl bootstrap gui/\$(id -u) ~/Library/LaunchAgents/$LABEL.plist 2>/dev/null && break; sleep 1; done
sleep 2
launchctl print gui/\$(id -u)/$LABEL | grep -E "state =|pid ="
tail -4 ~/Library/Logs/MacRemoteAgent.log
R

echo "== MacBook"
pkill -x MacRemote 2>/dev/null || true
mkdir -p ~/Applications
rm -rf ~/Applications/MacRemote.app
cp -R dist/MacRemote.app ~/Applications/
[ "${NO_OPEN:-}" ] || open ~/Applications/MacRemote.app
echo "Đã cài. Cấp quyền Trợ năng theo README."
