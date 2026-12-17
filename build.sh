#!/bin/bash
# 编译插件；传入原版 IPA 路径时同时生成注入后的 IPA
set -e
cd "$(dirname "$0")"

export THEOS="${THEOS:-$HOME/theos}"
make
mkdir -p dist/TrollFools
cp .theos/obj/NPlayerDanmaku.dylib dist/TrollFools/
cp NPlayerDanmaku.plist dist/TrollFools/

if [ -n "$1" ]; then
    python3 inject_ipa.py "$1" dist/TrollFools/NPlayerDanmaku.dylib dist/nPlayer_3.13.0_Danmaku.ipa
fi