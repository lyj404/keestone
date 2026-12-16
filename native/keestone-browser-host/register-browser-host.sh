#!/bin/sh
set -eu

directory=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
host_name=com.keestone.browser
host_binary=keestone-browser-host
extension_id=$(cat "$directory/extension-id.txt")
case "$extension_id" in
  *[!a-p]*) echo 'Invalid KeeStone extension ID' >&2; exit 1 ;;
esac
test "${#extension_id}" -eq 32

write_manifest() {
  # Reject control characters and escape the two JSON string metacharacters.
  clean_path=$(printf '%s' "$1" | LC_ALL=C tr -d '[:cntrl:]')
  if [ "$clean_path" = "$1" ]; then
    escaped_path=$(printf '%s' "$1" | sed 's/[\\"]/\\&/g')
  else
    echo 'The host path contains an unsupported control character.' >&2
    return 1
  fi
  printf '{\n  "name": "%s",\n  "description": "KeeStone desktop browser connection",\n  "path": "%s",\n  "type": "stdio",\n  "allowed_origins": ["chrome-extension://%s/"]\n}\n' \
    "$host_name" "$escaped_path" "$extension_id"
}

case "${1:-}:$#" in
  --linux-system-manifest:1)
    write_manifest "/opt/keestone/$host_binary"
    exit
    ;;
  --macos-system-manifest:1)
    write_manifest "/Applications/keestone.app/Contents/MacOS/$host_binary"
    exit
    ;;
esac

platform=$(uname -s)
unregister=false
portable_directory=$directory
case "$platform:${1:-}:$#" in
  Linux:--unregister:1) unregister=true ;;
  Linux:--unregister:2)
    unregister=true
    case "$2" in
      /*) portable_directory=${2%/} ;;
      *) echo 'Pass the absolute path of the original portable directory.' >&2; exit 1 ;;
    esac
    ;;
  *::0) ;;
  *)
    echo 'Usage: register-browser-host.sh [--unregister [portable-directory]] (unregister is Linux only)' >&2
    exit 1
    ;;
esac

if [ "$(id -u)" -eq 0 ]; then
  echo 'Run this script as the desktop user.' >&2
  exit 1
fi

case "$platform" in
  Darwin)
    source="$directory/../MacOS/$host_binary"
    profile_root="$HOME/Library/Application Support"
    chrome="$profile_root/Google/Chrome"
    chromium="$profile_root/Chromium"
    install -d -m 700 "$HOME/.keestone-browser"
    ;;
  Linux)
    source="$portable_directory/$host_binary"
    profile_root="${XDG_CONFIG_HOME:-$HOME/.config}"
    chrome="${CHROME_CONFIG_HOME:-$profile_root}/google-chrome"
    chromium="$profile_root/chromium"
    ;;
  *) echo 'This script supports Linux and macOS.' >&2; exit 1 ;;
esac

if "$unregister"; then
  expected=$(write_manifest "$source")
  for profile in "$chrome" "$chromium"; do
    manifest="$profile/NativeMessagingHosts/$host_name.json"
    if [ -f "$manifest" ] && [ ! -L "$manifest" ] &&
       printf '%s\n' "$expected" | cmp -s - "$manifest"; then
      rm -f "$manifest"
      printf 'Removed %s\n' "$manifest"
    fi
  done
  exit
fi

test -x "$source"
umask 077
for profile in "$chrome" "$chromium"; do
  destination="$profile/NativeMessagingHosts"
  mkdir -p "$destination"
  staging=$(mktemp -d "$destination/.keestone.XXXXXXXX")
  trap 'rm -rf "$staging"' EXIT
  trap 'exit 1' HUP INT TERM
  if [ "$platform" = Linux ]; then
    # Keep the host next to the portable app so it can launch that copy.
    write_manifest "$source" > "$staging/$host_name.json"
  else
    write_manifest "$destination/$host_binary" > "$staging/$host_name.json"
    install -m 700 "$source" "$staging/$host_binary"
    mv -f "$staging/$host_binary" "$destination/$host_binary"
  fi
  mv -f "$staging/$host_name.json" "$destination/$host_name.json"
  rm -rf "$staging"
  trap - EXIT HUP INT TERM
  printf '%s\n' "$destination/$host_name.json"
done
