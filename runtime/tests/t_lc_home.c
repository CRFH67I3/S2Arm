// 本 App 的「文稿」在 LiveContainer 的哪里（ios/lc_home.h，#3514）。期望按 LiveContainer 源码 LCBootstrap.m 的拼法手写：
//   私有 App 家目录 = <LC_HOME_PATH>/Documents/Data/Application/<数据文件夹>；共享 App = <App Group>/…/Data/Application/<数据文件夹>；SideStore 特例 = <LC_HOME_PATH>/Documents/SideStore
//   ① 私有（LC_HOME_PATH 自己也含 /Data/Application/，取最后一段）→ 1   ② 两边末尾带「/」→ 1   ③ 共享（App Group）→ 2
//   ④ SideStore 特例 → 3   ⑤ 没设 LC_HOME_PATH / 空串 → 0   ⑥ 数据文件夹名为空 → 3   ⑦ 数据文件夹下面还有一层 → 3
//   ⑧ 普通安装（不在 LiveContainer，LC_HOME_PATH 没设）→ 0   ⑨ 前缀只差一个字（/a/b 与 /a/bc/…）→ 不是 1（是 2）
#include "../../ios/lc_home.h"
#include <stdio.h>
static int bad;
#define CHECK(c, ...) do { if (c) printf("✓ "); else { printf("✗ "); bad++; } printf(__VA_ARGS__); putchar('\n'); } while (0)
int main(void) {
    const char *lc = "/private/var/mobile/Containers/Data/Application/7C1E0D52-AAAA";
    int k;
    k = s2a_lc_home_kind("/private/var/mobile/Containers/Data/Application/7C1E0D52-AAAA/Documents/Data/Application/1B2C-DDDD", lc);
    CHECK(k == S2A_LC_PRIVATE, "① 私有 App → 1（实得 %d）", k);
    k = s2a_lc_home_kind("/private/var/mobile/Containers/Data/Application/7C1E0D52-AAAA/Documents/Data/Application/1B2C-DDDD/", "/private/var/mobile/Containers/Data/Application/7C1E0D52-AAAA/");
    CHECK(k == S2A_LC_PRIVATE, "② 末尾带 / → 1（实得 %d）", k);
    k = s2a_lc_home_kind("/private/var/mobile/Containers/Shared/AppGroup/E5F6-BBBB/LiveContainer/Data/Application/1B2C-DDDD", lc);
    CHECK(k == S2A_LC_SHARED, "③ 共享 App（App Group）→ 2（实得 %d）", k);
    k = s2a_lc_home_kind("/private/var/mobile/Containers/Data/Application/7C1E0D52-AAAA/Documents/SideStore", lc);
    CHECK(k == S2A_LC_OTHER, "④ SideStore 特例 → 3（实得 %d）", k);
    CHECK(s2a_lc_home_kind("/x/Documents/Data/Application/y", NULL) == S2A_LC_NONE && s2a_lc_home_kind("/x/Documents/Data/Application/y", "") == S2A_LC_NONE,
          "⑤ 没设 LC_HOME_PATH / 空串 → 0");
    k = s2a_lc_home_kind("/private/var/mobile/Containers/Data/Application/7C1E0D52-AAAA/Documents/Data/Application/", lc);
    CHECK(k == S2A_LC_OTHER, "⑥ 数据文件夹名为空 → 3（实得 %d）", k);
    k = s2a_lc_home_kind("/private/var/mobile/Containers/Data/Application/7C1E0D52-AAAA/Documents/Data/Application/1B2C-DDDD/sub", lc);
    CHECK(k == S2A_LC_OTHER, "⑦ 数据文件夹下还有一层 → 3（实得 %d）", k);
    k = s2a_lc_home_kind("/private/var/mobile/Containers/Data/Application/9F00-CCCC", NULL);
    CHECK(k == S2A_LC_NONE, "⑧ 普通安装 → 0（实得 %d）", k);
    k = s2a_lc_home_kind("/a/bc/Documents/Data/Application/x", "/a/b");
    CHECK(k == S2A_LC_SHARED, "⑨ 前缀只差一个字 → 不当私有、是 2（实得 %d）", k);
    printf("%s t_lc_home：%d 处不符\n", bad ? "✗" : "✓", bad); return bad ? 1 : 0;
}
