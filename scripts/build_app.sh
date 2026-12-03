#!/bin/zsh
set -euo pipefail

project_dir=${0:A:h:h}
app_dir="$project_dir/dist/ai额度计.app"
contents_dir="$app_dir/Contents"
universal=false

if [[ "${1:-}" == "--universal" || "${UNIVERSAL:-0}" == "1" ]]; then
  universal=true
fi

cd "$project_dir"

rm -rf "$app_dir"
mkdir -p "$contents_dir/MacOS"
mkdir -p "$contents_dir/Resources"

if [[ "$universal" == true ]]; then
  swift build -c release --triple arm64-apple-macosx13.0 --product CodexQuotaBar
  swift build -c release --triple x86_64-apple-macosx13.0 --product CodexQuotaBar
  arm_bin=$(swift build -c release --triple arm64-apple-macosx13.0 --show-bin-path)/CodexQuotaBar
  x86_bin=$(swift build -c release --triple x86_64-apple-macosx13.0 --show-bin-path)/CodexQuotaBar
  lipo -create "$arm_bin" "$x86_bin" -output "$contents_dir/MacOS/CodexQuotaBar"
else
  swift build -c release --product CodexQuotaBar
  cp ".build/release/CodexQuotaBar" "$contents_dir/MacOS/CodexQuotaBar"
fi

chmod +x "$contents_dir/MacOS/CodexQuotaBar"
cp "$project_dir/Resources/Info.plist" "$contents_dir/Info.plist"
cp "$project_dir/Resources/Codenotch-LICENSE.txt" "$contents_dir/Resources/Codenotch-LICENSE.txt"
cp "$project_dir/Sources/Vendor/zstd/LICENSE" "$contents_dir/Resources/Zstandard-LICENSE.txt"

codesign --force --deep --sign - "$app_dir"
echo "$app_dir"
lipo -info "$contents_dir/MacOS/CodexQuotaBar"
