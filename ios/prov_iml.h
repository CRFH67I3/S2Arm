// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
// 描述文件对「提高内存上限」的态度（ios/prov_expiry.m s2a_prov_iml_info；首启 IML 复核 ios/iml_probe.m 写进诊断）
#pragma once
typedef struct {
    int allows_iml, allows_eva;   // 描述文件 Entitlements 里这项为 true：1，否则 0
    int valid_days;               // (ExpirationDate − CreationDate) 按天四舍五入；缺日期 -1。免费团队 7、付费一年
    int all_devices, wildcard;    // ProvisionsAllDevices（企业）；application-identifier 以 * 结尾
    char team[64], team_name[128], app_id[256];
} s2a_prov_iml_t;
// 0 = 读到并填好；-1 = 读不到描述文件 / 输出指针为空
int s2a_prov_iml_info(const char *prov_path, s2a_prov_iml_t *out);
// 「丢了提高内存上限」提示要不要出（游戏库顶上的提示条 s2a_shell_iml_notice、游戏里的提示条、自检页 / 诊断询问取号 s2a_iml_claim 共用这一个判定）：
//   sig_ent = 这次安装的进程自己签名里有没有这项（1 带、0 不带、-1 读不到）；told = 这次打开别处已经说过。
//   确定丢了（0）且还没说过才出；读不到（-1）不判，防误报。只提示，不拦进游戏
static inline int s2a_iml_notice_show(int sig_ent, int told) { return sig_ent == 0 && !told; }
