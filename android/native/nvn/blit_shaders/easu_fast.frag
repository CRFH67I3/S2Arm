// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
//
// 5-tap Catmull-Rom bicubic + [min, max] anti-ringing + zero-extra-tap inline CAS micro-sharpen.
// Uses hardware bilinear filtering (5 RGBA texture() fetches instead of 12 textureGather())
// while staying inside the Graphics RenderPass so hardware UBWC/AFBC compression remains intact.
#version 450
precision mediump float;
precision highp int;

layout(set = 0, binding = 0) uniform sampler2D uSrc;
layout(location = 0) out vec4 fragColor;

layout(constant_id = 0) const uint k_swap_rb = 2u;
layout(constant_id = 1) const uint k_encode_srgb = 2u;
layout(constant_id = 2) const uint k_full_cover = 0u;

layout(push_constant) uniform Push {
    highp vec4 con0;
    highp vec4 con1;
    highp vec4 con2;
    highp vec4 con3;
    highp vec2 dstOrigin;
    highp vec2 dstSize;
    uint swapRb;
    uint encodeSrgb;
    highp vec2 uprightSize;
    uint transform;
    uint _pad;
} pc;

mediump vec3 srgbEncode(mediump vec3 c) {
    c = clamp(c, vec3(0.0), vec3(1.0));
    mediump vec3 lo = c * 12.92;
    mediump vec3 hi = 1.055 * pow(max(c, vec3(0.0031308)), vec3(1.0 / 2.4)) - 0.055;
    return mix(lo, hi, greaterThan(c, vec3(0.0031308)));
}

void main() {
    highp vec2 frag = gl_FragCoord.xy;
    if (pc.transform == 2u) frag = vec2(frag.y, pc.uprightSize.y - frag.x);
    else if (pc.transform == 4u) frag = pc.uprightSize - frag;
    else if (pc.transform == 8u) frag = vec2(pc.uprightSize.x - frag.y, frag.x);
    highp vec2 pos = floor(frag - pc.dstOrigin);
    if (k_full_cover == 0u) {
        if (pos.x < 0.0 || pos.y < 0.0 || pos.x >= pc.dstSize.x || pos.y >= pc.dstSize.y) {
            fragColor = vec4(0.0, 0.0, 0.0, 1.0);
            return;
        }
    }

    // Continuous source texel-center coordinate (matches easu.frag affine mapping including crop & flip_y).
    highp vec2 tc = pos * pc.con0.xy + pc.con0.zw;
    highp vec2 tc0 = floor(tc);
    highp vec2 f = tc - tc0;
    highp vec2 f2 = f * f;
    highp vec2 f3 = f2 * f;

    // 1D Catmull-Rom weights at tc0-1, tc0, tc0+1, tc0+2
    highp vec2 w0 = f2 - 0.5 * (f3 + f);
    highp vec2 w1 = 1.5 * f3 - 2.5 * f2 + 1.0;
    highp vec2 w3 = 0.5 * (f3 - f2);
    highp vec2 w2 = 1.0 - w0 - w1 - w3;

    // Merge the two positive inner taps into 1 hardware bilinear tap
    highp vec2 w12 = w1 + w2;
    highp vec2 off12 = w2 / w12;

    highp vec2 invSize = pc.con1.xy;
    highp vec2 uv0  = (tc0 - 0.5) * invSize;
    highp vec2 uv3  = (tc0 + 2.5) * invSize;
    highp vec2 uv12 = (tc0 + 0.5 + off12) * invSize;

    // 5 hardware-bilinear RGBA fetches (reconstructs 16-texel bicubic footprint minus tiny outer corners)
    mediump vec3 cN = texture(uSrc, vec2(uv12.x, uv0.y)).rgb;
    mediump vec3 cW = texture(uSrc, vec2(uv0.x,  uv12.y)).rgb;
    mediump vec3 cC = texture(uSrc, vec2(uv12.x, uv12.y)).rgb;
    mediump vec3 cE = texture(uSrc, vec2(uv3.x,  uv12.y)).rgb;
    mediump vec3 cS = texture(uSrc, vec2(uv12.x, uv3.y)).rgb;

    mediump float cwN = float(w12.x * w0.y);
    mediump float cwW = float(w0.x  * w12.y);
    mediump float cwC = float(w12.x * w12.y);
    mediump float cwE = float(w3.x  * w12.y);
    mediump float cwS = float(w12.x * w3.y);
    mediump float invW = 1.0 / (cwN + cwW + cwC + cwE + cwS);

    mediump vec3 col = (cN * cwN + cW * cwW + cC * cwC + cE * cwE + cS * cwS) * invW;

    // Neighborhood [min, max] anti-ringing envelope from the 5 fetched taps
    mediump vec3 cMin = min(cC, min(min(cN, cS), min(cW, cE)));
    mediump vec3 cMax = max(cC, max(max(cN, cS), max(cW, cE)));
    col = clamp(col, cMin, cMax);

    // Zero-extra-tap inline CAS micro-sharpen (strength 0.20, contrast-attenuated, clamped to [cMin, cMax])
    mediump vec3 avg4 = 0.25 * (cN + cS + cW + cE);
    mediump vec3 amp = sqrt(clamp(min(cMin, vec3(1.0) - cMax) / max(cMax, vec3(1e-4)), vec3(0.0), vec3(1.0)));
    col = clamp(col + (col - avg4) * (0.20 * amp), cMin, cMax);

    bool doEncode = (k_encode_srgb == 2u) ? (pc.encodeSrgb != 0u) : (k_encode_srgb != 0u);
    if (doEncode) col = srgbEncode(col);
    bool doSwap = (k_swap_rb == 2u) ? (pc.swapRb != 0u) : (k_swap_rb != 0u);
    if (doSwap) col = col.bgr;
    fragColor = vec4(col, 1.0);
}
