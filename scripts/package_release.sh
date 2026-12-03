#!/bin/zsh
set -euo pipefail

project_dir=${0:A:h:h}
version=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$project_dir/Resources/Info.plist")
app_name="ai额度计.app"
dist_dir="$project_dir/dist"
app_path="$dist_dir/$app_name"
dmg_path="$dist_dir/ai-quota-bar-v${version}-macOS.dmg"
zip_path="$dist_dir/ai-quota-bar-v${version}-macOS.zip"
staging_dir="$dist_dir/dmg-staging"

"$project_dir/scripts/build_app.sh" --universal >/dev/null

rm -rf "$staging_dir" "$dmg_path" "$zip_path" "$dist_dir/ai额度计-v${version}-macOS.dmg" "$dist_dir/ai额度计-v${version}-macOS.zip"
mkdir -p "$staging_dir"
ditto "$app_path" "$staging_dir/$app_name"
ln -s /Applications "$staging_dir/Applications"

hdiutil create \
  -volname "ai额度计 v${version}" \
  -srcfolder "$staging_dir" \
  -ov \
  -format UDZO \
  "$dmg_path" >/dev/null

rm -rf "$staging_dir"
ditto -c -k --sequesterRsrc --keepParent "$app_path" "$zip_path"

echo "$dmg_path"
echo "$zip_path"
lipo -info "$app_path/Contents/MacOS/CodexQuotaBar"
