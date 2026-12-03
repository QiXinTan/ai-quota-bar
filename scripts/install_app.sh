#!/bin/zsh
set -euo pipefail

project_dir=${0:A:h:h}
source_app="$project_dir/dist/ai额度计.app"
install_dir="$HOME/Applications"
installed_app="$install_dir/ai额度计.app"
launch_agent_dir="$HOME/Library/LaunchAgents"
launch_agent_label="com.aiquotabar.app"
launch_agent="$launch_agent_dir/$launch_agent_label.plist"
launch_domain="gui/$(id -u)"

"$project_dir/scripts/build_app.sh" >/dev/null
mkdir -p "$install_dir"
pkill -f "^$installed_app/Contents/MacOS/CodexQuotaBar$" 2>/dev/null || true
ditto "$source_app" "$installed_app"
rm -rf "$source_app"
rmdir "$project_dir/dist" 2>/dev/null || true
mkdir -p "$launch_agent_dir"

cat > "$launch_agent" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$launch_agent_label</string>
    <key>RunAtLoad</key>
    <true/>
    <key>ProgramArguments</key>
    <array>
        <string>$installed_app/Contents/MacOS/CodexQuotaBar</string>
    </array>
    <key>LimitLoadToSessionType</key>
    <string>Aqua</string>
    <key>ProcessType</key>
    <string>Interactive</string>
    <key>EnvironmentVariables</key>
    <dict>
        <key>PATH</key>
        <string>/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin</string>
    </dict>
</dict>
</plist>
PLIST

launchctl bootout "$launch_domain/$launch_agent_label" 2>/dev/null || true
launchctl bootstrap "$launch_domain" "$launch_agent"
launchctl kickstart -k "$launch_domain/$launch_agent_label" 2>/dev/null || true
echo "$installed_app"
