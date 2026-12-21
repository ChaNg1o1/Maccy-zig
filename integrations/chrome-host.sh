#!/bin/bash
set -eu
# Register only the extension ID chosen in the current user's Chrome profile.
here="$(cd "$(dirname "$0")" && pwd)"
app="${MACCYZIG_APP:-$here/../../..}"
bin="$app/Contents/MacOS/maccy-zig"
if [[ ! -x "$bin" ]]; then bin="$here/../dist/MaccyZig.app/Contents/MacOS/maccy-zig"; fi
[[ -x "$bin" ]] || { echo "Build MaccyZig or set MACCYZIG_APP to its path." >&2; exit 1; }
[[ "${1:-}" =~ ^[a-p]{32}$ ]] || { echo "Usage: chrome-host.sh EXTENSION_ID" >&2; exit 1; }
bin="$(cd "$(dirname "$bin")" && pwd)/maccy-zig"
umask 077
dir="$HOME/Library/Application Support/Google/Chrome/NativeMessagingHosts"
name=io.github.chang1o1.maccyzig.context
mkdir -p "$dir"
file="$dir/$name.json"
if [[ -e "$file" ]]; then echo "Existing host left unchanged at $file" >&2; exit 1; fi
tmp="$(mktemp "$dir/.maccyzig-XXXXXX")"
trap 'rm -f "$tmp"' EXIT
plutil -create xml1 "$tmp"
plutil -insert name -string "$name" "$tmp"
plutil -insert description -string "MaccyZig local task hints" "$tmp"
plutil -insert type -string stdio "$tmp"
plutil -insert path -string "$bin" "$tmp"
plutil -insert allowed_origins -json "[\"chrome-extension://$1/\"]" "$tmp"
plutil -convert json "$tmp"
ln "$tmp" "$file"
echo "$file"
