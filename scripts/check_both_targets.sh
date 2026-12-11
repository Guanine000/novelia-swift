#!/bin/sh
# 依次编译 Novelia 与 NoveliaLegacy。任一 scheme 失败则本脚本以非 0 退出。
# 用于共享源码改动后的日常检查，不替代 scripts/build_local_release.py 的发布构建。
# 若调用者通过环境变量 NOVELIA_SOURCE_PACKAGES 显式指定离线缓存目录，或仓库 .build 中已有与
# Package.resolved 版本完全匹配的 SwiftPM 缓存，自动附加 -clonedSourcePackagesDirPath 与
# -disableAutomaticPackageResolution 走离线解析，避免受网络/TLS 影响。
set -eu
cd "$(dirname "$0")/.."

has_cloned_arg=0
for arg in "$@"; do
  case "$arg" in
    -clonedSourcePackagesDirPath|-clonedSourcePackagesDirPath=*)
      has_cloned_arg=1
      break
      ;;
  esac
done

source_packages=""
if [ "$has_cloned_arg" -eq 0 ]; then
  if [ -n "${NOVELIA_SOURCE_PACKAGES:-}" ]; then
    if [ ! -d "$NOVELIA_SOURCE_PACKAGES" ]; then
      echo "NOVELIA_SOURCE_PACKAGES does not exist: $NOVELIA_SOURCE_PACKAGES" >&2
      exit 1
    fi
    source_packages="$NOVELIA_SOURCE_PACKAGES"
  elif [ -f "$PWD/.build/workspace-state.json" ] && [ -d "$PWD/.build/checkouts" ]; then
    if python3 -I - "$PWD/NoveliaIOS.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved" "$PWD/.build" <<'PY'
import json
import pathlib
import sys

try:
    resolved = json.loads(pathlib.Path(sys.argv[1]).read_text())
    cache_dir = pathlib.Path(sys.argv[2])
    state = json.loads((cache_dir / "workspace-state.json").read_text())
except (OSError, ValueError):
    sys.exit(1)

by_id = {}
for dep in state.get("object", {}).get("dependencies", []):
    ref = dep.get("packageRef", {})
    if ref.get("kind") != "remoteSourceControl":
        continue
    identity = str(ref.get("identity", "")).lower()
    rev = dep.get("state", {}).get("checkoutState", {}).get("revision")
    subpath = dep.get("subpath")
    if identity and rev and subpath:
        by_id[identity] = (rev, subpath)

for pin in resolved.get("pins", []):
    if pin.get("kind") != "remoteSourceControl":
        continue
    identity = str(pin.get("identity", "")).lower()
    expected_rev = pin.get("state", {}).get("revision")
    entry = by_id.get(identity)
    if not entry or entry[0] != expected_rev:
        sys.exit(1)
    if not (cache_dir / "checkouts" / entry[1]).is_dir():
        sys.exit(1)
PY
    then
      source_packages="$PWD/.build"
    fi
  fi
fi

for scheme in Novelia NoveliaLegacy; do
  echo "Building $scheme"
  if [ -n "$source_packages" ]; then
    echo "Using offline SwiftPM cache: $source_packages"
    xcodebuild \
      -project NoveliaIOS.xcodeproj \
      -scheme "$scheme" \
      -destination 'generic/platform=iOS Simulator' \
      -clonedSourcePackagesDirPath "$source_packages" \
      -disableAutomaticPackageResolution \
      "$@" \
      CODE_SIGNING_ALLOWED=NO \
      build
  else
    xcodebuild \
      -project NoveliaIOS.xcodeproj \
      -scheme "$scheme" \
      -destination 'generic/platform=iOS Simulator' \
      "$@" \
      CODE_SIGNING_ALLOWED=NO \
      build
  fi
done
