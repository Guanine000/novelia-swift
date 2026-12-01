#!/bin/sh
# 通过本机回环假书源验证 Go 下载引擎，无需真实站点或登录。
set -eu
root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
cd "$root/Vendor/NoveliaECH/ech"
exec go test -race -count=1 -run '^(TestDownloadEngine|TestStrongETag)' ./... "$@"
