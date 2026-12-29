// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
//
// Metal pixel-format view compatibility for the direct backend.
// -[MTLTexture newTextureViewWithPixelFormat:] does NOT return nil for an incompatible pair: Metal's
// validation calls MTLReportFailure → abort() (signal 6), taking down the whole app. Measured on Apple M4
// (macOS 27): a view is accepted iff both formats are uncompressed colour formats with the SAME BYTES PER
// PIXEL (channel count / signedness do not matter — R32Float → RGBA8Unorm is accepted); compressed and depth
// formats only allow an identity view. 4 B/px → 16 B/px aborts, and so does 4 B/px → 8 B/px.
//
// 11-09 a racing title (title id 0100152000022000) on iPhone 14 Pro Max (A16, no BC support): a BC3 texture is stored decoded as
// RGBA8Unorm, and the game attaches it through an RGBA32Uint "one texel = one 16-byte BC block" view.
// rt_view_fmt used to accept that pair (the decoded texture has the format-view usage flag, so the old
// usage check let it through) and attach() handed it to Metal, which aborted at pass 3426 / frame 1677.
// Gate every format-changing view on mtl_pfv_compatible before calling Metal: an unsupported view degrades
// to the base format with a red line instead of killing the process.
#ifndef S2A_NVN_PFVIEW_H
#define S2A_NVN_PFVIEW_H
#import <Metal/Metal.h>
#include <stddef.h>

// Bytes per pixel of the uncompressed colour formats; 0 for depth / stencil / block-compressed / unknown.
// (Moved out of nvn_mtl.m so the compatibility rule can be unit-tested on its own.)
static inline size_t mtl_pf_bytes(MTLPixelFormat pf) {
    switch ((int)pf) {
        case 10: case 11: case 12: case 13: case 14: return 1;                                   // R8
        case 20: case 22: case 23: case 24: case 25: case 30: case 31: case 32: case 33: case 34: return 2;   // R16 / RG8
        case 40: case 41: case 42: case 43: return 2;                                            // packed 16-bit colour
        case 53: case 54: case 55: case 60: case 62: case 63: case 64: case 65:
        case 70: case 71: case 72: case 73: case 74: case 80: case 81:
        case 90: case 91: case 92: case 93: case 94: return 4;                                   // R32 / RG16 / RGBA8 / BGRA8 / 10-10-10-2 / 11-11-10 / 9-9-9-5
        case 103: case 104: case 105: case 110: case 112: case 113: case 114: case 115: return 8;   // RG32 / RGBA16
        case 123: case 124: case 125: return 16;                                                 // RGBA32
    }
    return 0;
}

// 1 = Metal accepts a view of `view` over a texture of `base` (or no view is needed at all).
static inline int mtl_pfv_compatible(MTLPixelFormat base, MTLPixelFormat view) {
    if ((uint32_t)base == (uint32_t)view) return 1;
    size_t a = mtl_pf_bytes(base), b = mtl_pf_bytes(view);
    return a && b && a == b;
}
// Compressed formats: BC, then PVRTC / EAC / ETC2 / ASTC (the Metal numbering keeps each run together).
static inline int mtl_pf_block(MTLPixelFormat f) {
    return (f >= MTLPixelFormatBC1_RGBA && f <= MTLPixelFormatBC7_RGBAUnorm_sRGB) || ((int)f >= 160 /* PVRTC_RGB_2BPP, a deprecated name */ && f < MTLPixelFormatGBGR422);
}
// Depth / stencil formats (Metal numbering: 250 Depth16Unorm … 262 X24_Stencil8).
static inline int mtl_pf_ds(MTLPixelFormat f) {
    switch ((int)f) { case 250: case 252: case 253: case 255: case 260: case 261: case 262: return 1; }
    return 0;
}
// The stencil-only view of a depth-stencil texture: the one view Metal allows that changes a depth / stencil format.
static inline int mtl_pfv_stencil_view(MTLPixelFormat base, MTLPixelFormat view) {
    return ((int)base == 260 && (int)view == 261) || ((int)base == 255 && (int)view == 262);   // Depth32Float_Stencil8 → X32_Stencil8, Depth24Unorm_Stencil8 → X24_Stencil8
}
// 1 = a pair Metal is known to abort on: compressed over uncompressed (either way), two uncompressed colour formats of different sizes, or a depth / stencil format
// on either side of a format change other than the stencil-only view (D-9EX6, iPhone17,2: a Depth32Float texture through an R32Float view, "not castable", abort at frame 2).
// Pairs of two compressed formats are not judged here: their callers pick valid ones (sRGB twins).
static inline int mtl_pfv_aborts(MTLPixelFormat base, MTLPixelFormat view) {
    if (base == view) return 0;
    if (mtl_pf_ds(base) || mtl_pf_ds(view)) return !mtl_pfv_stencil_view(base, view);
    if (mtl_pf_block(base) != mtl_pf_block(view)) return 1;
    size_t a = mtl_pf_bytes(base), b = mtl_pf_bytes(view);
    return a && b && a != b;
}
// The format to sample a depth texture in when the game reads it through a colour view: the depth format itself where sampling the depth gives the very values the
// colour view would (Depth32Float / Depth32Float_Stencil8 hold an IEEE float per texel, as R32Float does; Depth16Unorm samples as the normalized value R16Unorm gives).
// Any other pair is returned as asked, and mtl_pfv_aborts turns it into an empty slot instead of a Metal abort (an integer view of depth bits has no sampled equivalent).
static inline MTLPixelFormat mtl_pfv_depth_read(MTLPixelFormat base, MTLPixelFormat view) {
    if (((int)base == 252 || (int)base == 260) && view == MTLPixelFormatR32Float) return base;
    if ((int)base == 250 && view == MTLPixelFormatR16Unorm) return base;
    return view;
}
#endif
