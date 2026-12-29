// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
// Compute pipeline failure note: what the module asks of the driver, read from its SPIR-V when the module is made
// (the SPIR-V is not kept). The graphics side logs the pipeline state (nvn_vk_pipe_note.h); a compute pipeline that a
// driver refuses is told apart by the module's workgroup size and the storage classes it uses.
#pragma once
#include <stdint.h>
#include <stdio.h>
#include <string.h>

struct nvk_cs_note {
    uint32_t lsz[3];     // OpExecutionMode LocalSize; all 0 when absent or given by ids (lsz_id = 1)
    uint8_t lsz_id;
    uint32_t sc;         // storage classes named by OpTypePointer / OpTypeForwardPointer: bit = class 0..12, bit 13 = PhysicalStorageBuffer
};

static inline void nvk_cs_note_scan(struct nvk_cs_note *o, const uint32_t *w, size_t n) {
    memset(o, 0, sizeof *o);
    if (!w || n < 5 || w[0] != 0x07230203u) return;
    for (size_t i = 5; i < n;) {
        const uint32_t wc = w[i] >> 16, op = w[i] & 0xffff;
        if (!wc || i + wc > n) return;
        if (op == 54) return;   // first function: nothing module-level after it
        if (op == 16 && wc >= 6 && w[i + 2] == 17) { o->lsz[0] = w[i + 3]; o->lsz[1] = w[i + 4]; o->lsz[2] = w[i + 5]; }
        if (op == 331 && wc >= 3 && w[i + 2] == 38) o->lsz_id = 1;
        if ((op == 32 || op == 39) && wc >= 3) {
            const uint32_t c = w[i + 2];
            if (c <= 12) o->sc |= 1u << c;
            else if (c == 5349) o->sc |= 1u << 13;
        }
        i += wc;
    }
}

// "local=8x8x1 spec=0 sc=Uniform,Workgroup,..." into b (always terminated).
static inline int nvk_cs_note_line(char *b, size_t cap, const struct nvk_cs_note *s, uint32_t nspec) {
    static const char *const names[14] = {"UniformConstant", "Input", "Uniform", "Output", "Workgroup", "CrossWorkgroup", "Private",
                                          "Function", "Generic", "PushConstant", "AtomicCounter", "Image", "StorageBuffer",
                                          "PhysicalStorageBuffer"};
    if (!cap) return 0;
    int o = s->lsz_id ? snprintf(b, cap, "local=id spec=%u sc=", nspec)
                      : snprintf(b, cap, "local=%ux%ux%u spec=%u sc=", s->lsz[0], s->lsz[1], s->lsz[2], nspec);
    int first = 1;
    for (int k = 0; k < 14 && o > 0 && (size_t)o < cap; k++) {
        if (!(s->sc >> k & 1)) continue;
        o += snprintf(b + o, cap - (size_t)o, "%s%s", first ? "" : ",", names[k]);
        first = 0;
    }
    if (first && o > 0 && (size_t)o < cap) o += snprintf(b + o, cap - (size_t)o, "-");
    return o;
}
