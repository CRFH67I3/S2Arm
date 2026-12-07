#!/bin/bash
# Package the bionic trampoline s2a_gldboot.c into a jniLibs layout for the app build (build.gradle gldbootJniLibs
# task calls this with OUT set):
#   $OUT/arm64-v8a/libs2a_gldboot.so
#
# Same route as the capprobe helper (native/capprobe/package.sh, #1482): AGP packages only shared libraries from
# CMake targets, so this executable borrows the lib*.so name in a jniLibs source directory and lands in the APK at
# lib/arm64-v8a/libs2a_gldboot.so, STORED and 16 KB page-aligned (useLegacyPackaging=false). The app runs it as
#   /system/bin/linker64 <sourceDir>!/lib/arm64-v8a/libs2a_gldboot.so <glibc ld.so> …
# (pack/GlibcProcess.java); nothing is extracted from the package.
set -eu
cd "$(dirname "$0")"
. ../../tools/ndk_toolchain.sh
ndk=$(s2a_ndk_resolve) || { echo '【红】gldboot package：找不到固定 NDK（ANDROID_NDK_HOME / $ANDROID_HOME/ndk/<固定版本>）' >&2; exit 1; }
api=${GLDBOOT_API:-34}   # App minSdk 34
# 产物钉值：源码或工具链一变就红在这里，改钉值前先上真机证。
# 与 vivo T9–T14 证过的那份（d5b6130c0e64b0ef4f1563d62ee46c4323ba1bc19ffa295882a3f0a0c75109ec）只差 setsid 一处：
#   S2A_GLD_SETSID=1 时跳入口前 setsid()（该变量只由 App 给顶层进程，跳板吃掉不往下传），让整棵 guest 树同一进程组、App 按组取消。
pin=c15047600ae29d10547cc9572f1e74ae1d16b9a2fb8e2b9b30ec119757dc2cee
cc=$(s2a_ndk_clang "$ndk" "$api") || { echo '【红】gldboot package：NDK clang 解析失败' >&2; exit 1; }
out=${OUT:-build/package}
mkdir -p "$out/arm64-v8a"
"$cc" -std=c11 -O2 -Wall -Wextra -Werror \
    -Wl,-z,max-page-size=16384 \
    s2a_gldboot.c -o "$out/arm64-v8a/libs2a_gldboot.so"
got=$( (sha256sum "$out/arm64-v8a/libs2a_gldboot.so" 2>/dev/null || shasum -a 256 "$out/arm64-v8a/libs2a_gldboot.so") | cut -d' ' -f1)
[ "$api" != 34 ] || [ "$got" = "$pin" ] || { echo "【红】gldboot package：libs2a_gldboot.so sha256 期望 ${pin} → 真结果 ${got}" >&2; exit 1; }
echo "packaged $out/arm64-v8a/libs2a_gldboot.so"
