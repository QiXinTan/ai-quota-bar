#!/bin/zsh
set -euo pipefail

project_dir=${0:A:h:h}
app_dir="$project_dir/dist/ai额度计.app"
contents_dir="$app_dir/Contents"

cd "$project_dir"
swift build -c release

rm -rf "$app_dir"
mkdir -p "$contents_dir/MacOS"
mkdir -p "$contents_dir/Resources"
cp ".build/release/CodexQuotaBar" "$contents_dir/MacOS/CodexQuotaBar"
cp "$project_dir/Resources/Info.plist" "$contents_dir/Info.plist"
cp "$project_dir/Resources/Codenotch-LICENSE.txt" "$contents_dir/Resources/Codenotch-LICENSE.txt"
cp "$project_dir/Sources/Vendor/zstd/LICENSE" "$contents_dir/Resources/Zstandard-LICENSE.txt"

codesign --force --sign - "$app_dir"
echo "$app_dir"
