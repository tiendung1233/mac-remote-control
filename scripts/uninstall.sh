#!/bin/bash
# Gỡ sạch khỏi cả hai máy.
cd "$(dirname "$0")/.." || exit 1
if [ -f scripts/local.env ]; then . scripts/local.env; fi
BUNDLE_ID="${BUNDLE_ID:-io.github.macremote}"
SSH_HOST="${SSH_HOST:-macmini}"
LABEL="$BUNDLE_ID.agent"
ssh "$SSH_HOST" "sh -s" <<R
launchctl bootout gui/\$(id -u)/$LABEL 2>/dev/null
rm -rf ~/Applications/MacRemoteAgent.app ~/Library/LaunchAgents/$LABEL.plist ~/Library/Logs/MacRemoteAgent.log "\$HOME/Library/Application Support/MacRemote"
tccutil reset Accessibility $LABEL >/dev/null 2>&1
echo "Mac mini: đã gỡ"
R
pkill -x MacRemote 2>/dev/null
rm -rf ~/Applications/MacRemote.app "$HOME/Library/Application Support/MacRemote"
defaults delete "$BUNDLE_ID" 2>/dev/null
security delete-generic-password -s "$BUNDLE_ID.unlock" >/dev/null 2>&1 # mật khẩu Mac mini đã lưu (bản mã)
tccutil reset Accessibility "$BUNDLE_ID" >/dev/null 2>&1
echo "MacBook: đã gỡ"
