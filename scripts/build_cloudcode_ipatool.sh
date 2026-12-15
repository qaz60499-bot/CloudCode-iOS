#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 1 || -z "$1" ]]; then
  echo "usage: $0 <app-bundle>/CloudCodeIPATool" >&2
  exit 2
fi

readonly upstream_tag="v2.8.1"
readonly upstream_commit="3e84853e2e5d60540a5022b64895d496910144eb"
readonly protocol_marker="cloudcode-ipatool-protocol=1"
readonly destination_arg="$1"
readonly repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly work_root="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/cloudcode-ipatool.XXXXXX")"
readonly source_root="$work_root/source"

git clone --quiet --depth 1 --branch "$upstream_tag" https://github.com/majd/ipatool.git "$source_root"
resolved_commit="$(git -C "$source_root" rev-parse HEAD)"
if [[ "$resolved_commit" != "$upstream_commit" ]]; then
  echo "FAIL: ipatool tag resolved to unexpected commit $resolved_commit" >&2
  exit 10
fi

git -C "$source_root" apply --check "$repository_root/Vendor/CloudCodeIPATool/cloudcode-stdin.patch"
git -C "$source_root" apply "$repository_root/Vendor/CloudCodeIPATool/cloudcode-stdin.patch"
(cd "$source_root" && go test ./cmd -run '^TestCloudCodeLoginCredential' -count=1)

mkdir -p "$(dirname "$destination_arg")"
readonly destination_dir="$(cd "$(dirname "$destination_arg")" && pwd)"
readonly destination="$destination_dir/$(basename "$destination_arg")"
VERSION="2.8.1-cloudcode.1" "$source_root/tools/build-ios.sh" "$destination"
chmod 755 "$destination"

if [[ ! -s "$destination" ]] || ! grep -aFq "$protocol_marker" "$destination"; then
  echo "FAIL: built iOS ipatool is missing or has the wrong Cloud Code protocol marker" >&2
  exit 11
fi
lipo_tool="$(xcrun --find lipo)"
readonly lipo_tool
if ! "$lipo_tool" -verify_arch arm64 "$destination" >/dev/null 2>&1; then
  echo "FAIL: built CloudCodeIPATool is not an iOS arm64 executable" >&2
  file "$destination" >&2 || true
  "$lipo_tool" -info "$destination" >&2 || true
  exit 12
fi
if ! ldid -e "$destination" | plutil -lint - >/dev/null; then
  echo "FAIL: built CloudCodeIPATool is missing valid iOS entitlements" >&2
  exit 13
fi

echo "PASS: built and embedded pinned iOS ipatool; credentials use the stdin protocol"
