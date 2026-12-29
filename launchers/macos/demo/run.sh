#!/bin/bash
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
# 示例 App：真的启动器界面，后端换成假数据。用法见同目录 README.md
#   run.sh [--scene <编号>] [--lang <语言>] [--size <宽x高>]             编好并打开窗口
#   run.sh flows|tour|walk|all [编号…] [--lang <语言>] [--size <宽x高>]  自动走一遍，写出结果和截图
#   run.sh list                                                          列出场景和流程的编号
# 输出目录 S2A_DEMO_OUT，缺省 ~/S2Arm-demo。不放仓库的 build/：仓库在「文稿」里时，每次重编系统都会弹访问询问，窗口卡住等人点
set -euo pipefail
usage() { sed -n '5,7p' "$0" | sed 's/^# *//'; }
D=$(cd "$(dirname "$0")" && pwd); R=$(cd "$D/../../.." && pwd); SPM=$R/build/macos/demo-spm
OUT=${S2A_DEMO_OUT:-$HOME/S2Arm-demo}; NAME="S2Arm Demo.app"; EXE=Contents/MacOS/S2ArmDemo; ID=org.s2arm.dev.launcher-demo; COPIES=5
MODE=open; SCENE=; IDS=()
case ${1:-} in open | flows | tour | walk | all | list) MODE=$1; shift ;; esac
while [ $# -gt 0 ]; do
  case $1 in
    -h | --help) usage; exit 0 ;;
    --scene | --lang | --size) [ $# -ge 2 ] || { echo "$1 后面要接一个值"; exit 2; }
      case $1 in --scene) SCENE=$2 ;; --lang) export S2A_DEMO_LANG=$2 ;; --size) export S2A_DEMO_SIZE=$2 ;; esac; shift 2 ;;
    -*) echo "认不得参数 $1"; usage; exit 2 ;;
    *) IDS+=("$1"); shift ;;
  esac
done

if [ -n "${S2A_DEMO_LANG:-}" ]; then
  [ "$S2A_DEMO_LANG" != zh-Hans ] || S2A_DEMO_LANG=zh   # 界面的文字表里简体叫 zh
  [ -f "$R/launchers/macos/frontend/l10n/$S2A_DEMO_LANG.json" ] || { echo "没有这个语言：${S2A_DEMO_LANG}（有 $(cd "$R/launchers/macos/frontend/l10n" && ls *.json | sed 's/\.json//' | tr '\n' ' ')）"; exit 2; }
fi
[[ -z "${S2A_DEMO_SIZE:-}" || "$S2A_DEMO_SIZE" =~ ^[0-9]+x[0-9]+$ ]] || { echo "--size 写成 1200x720 这样"; exit 2; }

build() {   # build <放 App 的目录>
  local app="$1/$NAME" bin b n x icon=$SPM/AppIcon.iconset res
  if pgrep -f "$app/$EXE" > /dev/null; then echo "示例 App 开着，请先结束它再编：$app"; exit 1; fi
  export S2A_TC_QUIET=1; source "$R/tools/toolchain.sh" 2> >(grep -v "【黄】" >&2)   # 示例 App 不编着色器，Metal 版本和锁不同不用管
  python3 "$R/launchers/macos/sparkle_vendor.py" > /dev/null   # 前端包要的 Sparkle，本机没有才下一次
  mkdir -p "$SPM"
  echo "编示例 App（第一次要几分钟）…"
  swift build --package-path "$D" --scratch-path "$SPM" > "$SPM/build.log" 2>&1 || { grep -E "error:" "$SPM/build.log" || tail -20 "$SPM/build.log"; echo "没编过，完整记录：$SPM/build.log"; exit 1; }
  bin=$(swift build --package-path "$D" --scratch-path "$SPM" --show-bin-path)
  res="$app/Contents/Resources"; mkdir -p "$app/Contents/MacOS" "$app/Contents/Frameworks" "$res/l10n" "$1/data.noindex"
  cp "$bin/S2ArmDemo" "$app/Contents/MacOS/"
  rsync -a --delete "$bin/Sparkle.framework" "$app/Contents/Frameworks/"
  for b in "$bin"/*.bundle; do rsync -a --delete "$b" "$res/"; done
  cp "$R"/launchers/macos/Branding/{*.png,contributors.json} "$res/"
  cp "$R"/launchers/macos/frontend/l10n/*.json "$res/l10n/"
  python3 "$D/errors.py" "$R" "$res/errors.json"
  if [ ! -f "$res/AppIcon.icns" ]; then
    mkdir -p "$icon"
    for n in 16 32 128 256 512; do for x in 1 2; do
      sips -z $((n * x)) $((n * x)) "$R/launchers/macos/Branding/AppIcon-macOS-1024.png" --out "$icon/icon_${n}x${n}$([ $x = 1 ] || echo @2x).png" > /dev/null
    done; done
    iconutil -c icns "$icon" -o "$res/AppIcon.icns"
  fi
  cat > "$app/Contents/Info.plist" << P
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$ID</string><key>CFBundleName</key><string>S2Arm Demo</string><key>CFBundleDisplayName</key><string>S2Arm Demo</string>
<key>CFBundleIconFile</key><string>AppIcon</string><key>CFBundleExecutable</key><string>S2ArmDemo</string><key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.8.6</string><key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>15.0</string><key>NSHighResolutionCapable</key><true/>
<key>NSBluetoothAlwaysUsageDescription</key><string>示例 App 不需要蓝牙，可以选不允许</string>
<key>S2ADemoRoot</key><string>$1/data.noindex</string>
</dict></plist>
P
  codesign --force --deep -s - "$app" 2> /dev/null
}
copy() {   # 再复制一份（数据目录和标识分开），才能同时跑：copy <来源目录> <新目录> <后缀>
  local app="$2/$NAME" plist="$2/$NAME/Contents/Info.plist"
  mkdir -p "$2/data.noindex"; rsync -a --delete "$1/$NAME/" "$app/"
  /usr/libexec/PlistBuddy -c "Set :S2ADemoRoot $2/data.noindex" -c "Set :CFBundleIdentifier $ID.$3" "$plist"
  codesign --force --deep -s - "$app" 2> /dev/null
}
kind() { [ "$1" = flows ] && echo flows || echo scenes; }
known() {   # known <scenes|flows> <编号…>：有认不得的就列出来停下
  local kind=$1 all i bad=0; shift; all=$("$BASE/$NAME/$EXE" --list "$kind" | cut -f1)
  for i in "$@"; do grep -qxF -- "$i" <<< "$all" || { echo "没有这个编号：$i"; bad=1; }; done
  [ $bad = 0 ] || { echo "全部编号：bash launchers/macos/demo/run.sh list"; exit 2; }
}

if [ "$MODE" = open ]; then
  BASE=$OUT; build "$BASE"; [ -z "$SCENE" ] || known scenes "$SCENE"
  args=(); for v in S2A_DEMO_LANG S2A_DEMO_SIZE; do [ -z "${!v:-}" ] || args+=(--env "$v=${!v}"); done
  open -n ${args[@]+"${args[@]}"} "$BASE/$NAME" --args --scene "${SCENE:-home}"
  echo "开好了：$BASE/$NAME"; exit 0
fi

# 自动跑的用另外几份，不动正开着的那一份
BASE=$OUT/test.noindex/0; build "$BASE"
if [ "$MODE" = list ]; then
  echo "场景："; "$BASE/$NAME/$EXE" --list scenes; echo; echo "流程："; "$BASE/$NAME/$EXE" --list flows; exit 0
fi
if [ ${#IDS[@]} -gt 0 ]; then
  [ "$MODE" != all ] || { echo "all 不接编号，请用 flows / tour / walk"; exit 2; }
  known "$(kind "$MODE")" "${IDS[@]}"
fi
for ((i = 1; i < COPIES; i++)); do copy "$BASE" "$OUT/test.noindex/$i" "t$i"; done
RESULT=$OUT/test.noindex/$(date +%m%d-%H%M%S); BAD=0
[ "$MODE" = all ] && MODES=(flows tour walk) || MODES=("$MODE")
for m in "${MODES[@]}"; do
  mkdir -p "$RESULT/$m"
  if [ ${#IDS[@]} -gt 0 ]; then want=$(printf '%s\n' "${IDS[@]}" | sort -u | grep -c .); else want=$("$BASE/$NAME/$EXE" --list "$(kind "$m")" | grep -c .); fi
  echo "跑 ${m}（$want 个）…会跳出很多窗口，别点它们"
  for ((i = 0; i < COPIES; i++)); do
    S2A_DEMO_PART=$i/$COPIES "$OUT/test.noindex/$i/$NAME/$EXE" "--$m" "$RESULT/$m" ${IDS[@]+"${IDS[@]}"} > "$RESULT/$m/part$i.log" 2>&1 &
  done
  wait
  cat "$RESULT/$m"/part*.txt > "$RESULT/$m.txt" 2> /dev/null || true
  ok=$(grep -c '^OK' "$RESULT/$m.txt" || true); no=$(grep -c '^!!' "$RESULT/$m.txt" || true)
  echo "${m}：过 ${ok}，没过 ${no}"; if grep '^!!' "$RESULT/$m.txt"; then BAD=1; fi
  if [ $((ok + no)) -lt "$want" ]; then echo "${m}：有 $((want - ok - no)) 个没跑到（App 中途退出了，看 $RESULT/$m/part*.log）"; BAD=1; fi
done
echo "结果和截图：$RESULT"
exit $BAD
