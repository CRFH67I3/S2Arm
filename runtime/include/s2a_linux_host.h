// S2A_LINUX_HOST：Linux 内核上的手机宿主（安卓，以及同样跑这套共用代码、编译器只定义 __linux__ 不定义 __ANDROID__ 的 Linux 宿主）为 1，
//   苹果与桌面单测宿主为 0。共用代码里「Linux 手机宿主一律这样做」的分支写 #if S2A_LINUX_HOST，不再写 defined(__ANDROID__)：
//   只写 __ANDROID__ 的分支在别的 Linux 宿主上会悄悄落到苹果 / 单测那一支，链接器只报得出缺符号的那几处。
//   确实只给安卓的（直接用 NDK 接口、按安卓实测定的缺省等）照写 __ANDROID__，同一行注释写「只给安卓：<理由>」。
//   tools/linux_host_lint.py 守这两条：共用代码新增裸 __ANDROID__ 未标「只给安卓」报红；用 S2A_LINUX_HOST 的文件必须直接包含本头
//   （没包含时 #if S2A_LINUX_HOST 按 0 算，不报错）。
#pragma once
#if defined(__ANDROID__) || defined(__OHOS__)
#define S2A_LINUX_HOST 1
#else
#define S2A_LINUX_HOST 0
#endif
