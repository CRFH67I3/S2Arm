// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
// nvk_layer_wrap.h 的宿主单测 CLI（layer-wrap.sh 驱动）：
//   t_nvk_layer_wrap role  in.spv                     打印角色（0 无 / 1 写 BuiltIn Layer / 2 读 BuiltIn Layer），恒 0 退出
//   t_nvk_layer_wrap patch in.spv out.spv depth [loc] 改写（loc = 传原层号的位置号，缺省不传）；改写成功（1）退出 0，不改（0）退出 1，失败（-1）退出 2、参数错退出 64
//   t_nvk_layer_wrap nextloc in.spv in|out            打印该存储类用户接口变量已占位置号的上界（认不出打印 -1），恒 0 退出
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include "nvk_layer_wrap.h"
static uint32_t *load(const char *p, size_t *n) {
    FILE *f = fopen(p, "rb"); if (!f) { perror(p); exit(64); }
    if (fseek(f, 0, SEEK_END)) exit(64);
    long b = ftell(f);
    if (b < 20 || b % 4 || fseek(f, 0, SEEK_SET)) exit(64);
    uint32_t *w = malloc((size_t)b); if (!w || fread(w, 1, (size_t)b, f) != (size_t)b) exit(64); fclose(f);
    *n = (size_t)b / 4; return w;
}
int main(int argc, char **argv) {
    if (argc == 3 && !strcmp(argv[1], "role")) {
        size_t n; uint32_t *w = load(argv[2], &n);
        printf("%d\n", nvk_layer_wrap_role(w, n));
        free(w); return 0;
    }
    if (argc == 4 && !strcmp(argv[1], "nextloc")) {
        size_t n; uint32_t *w = load(argv[2], &n);
        printf("%ld\n", nvk_lw_next_location(w, n, !strcmp(argv[3], "out") ? SpvStorageClassOutput : SpvStorageClassInput));
        free(w); return 0;
    }
    if ((argc == 5 || argc == 6) && !strcmp(argv[1], "patch")) {
        size_t n; uint32_t *w = load(argv[2], &n);
        const unsigned long depth = strtoul(argv[4], NULL, 0);
        const uint32_t loc = argc == 6 ? (uint32_t)strtoul(argv[5], NULL, 0) : NVK_LW_NO_LOC;
        uint32_t *out = NULL; size_t on = 0;
        const int r = nvk_layer_wrap_patch(w, n, (uint32_t)depth, loc, &out, &on);
        free(w);
        if (r == 1 && out) {
            FILE *f = fopen(argv[3], "wb");
            if (!f || fwrite(out, 4, on, f) != on) { free(out); return 2; }
            fclose(f); free(out); return 0;
        }
        free(out); return r == 0 ? 1 : 2;
    }
    fprintf(stderr, "usage: %s role in.spv | patch in.spv out.spv depth [loc] | nextloc in.spv in|out\n", argv[0]);
    return 64;
}
