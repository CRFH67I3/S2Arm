#!/bin/bash
# 门禁覆盖：graphics/dsx/gal_spvx.c graphics/dsx/gal_spvx.h graphics/tools/direct/tests/dshfn.py tests/dsh_nowr_test.sh
# 门禁显卡：共享（建 Metal 设备、在本机 GPU 上真跑，同 tests/dsh_harden_test.sh）
# 屏蔽写开关（D-R6AZ，gal_spvx.c 文件头 ④）：直连链片元写设备内存的每一处在特化常量 S2A_NOWR（function_constant 107）为真时不执行，
#   跳过的原子返回该处当前值；颜色输出照常。宿主在颜色目标超像素存储上限拆开的第二遍把它设真（nvn_px_split.inc），写内存只在第一遍发生。
#   一支 GLSL 片元：old = atomicAdd(cnt, 1)；w[x] = 7；imageStore(img, (x,0), 9)；o2 = imageAtomicAdd(ima, (x,0), 1)；颜色 = (old, o2, 0, 1)
#   （写与原子分两张图：Metal 同一线程对同一纹素先写后原子不保证次序，同一张图连不加固的原样 MSL 也读不到刚写的 9）
#   布局：4×1 颜色目标 RGBA32Float 清成 -1；cnt 初值 5、w[0..3] = 0xAAAA0000 + i；img、ima 各 4×1 R32Uint 初值 3
#   期望（手算，不跑被测实现）：
#     开关缺省（不设值）：cnt = 5 + 4 = 9；w[i] = 7；img = 9；ima = 3 + 1 = 4；颜色 x 是 {5,6,7,8} 各一次、y 全 3（原子返回加之前的值）
#     开关为真：cnt 仍 5；w[i] 不变；img、ima 仍 3；颜色 x 全 5、y 全 3（原子返回当前值），颜色确实写了（不是清除值 -1）
#   另核：加固后 MSL 声明 function_constant(107)；同一支改成计算核（写同样的缓冲）不加开关（只管片元）；不写内存的片元一字节不变（不新增开关）
[ "$(uname -s)" = Darwin ] && command -v xcrun > /dev/null || { echo "dsh_nowr：要 macOS + Xcode（xcrun / Metal），本机 $(uname -s) 没跑（环境未就绪）"; exit 75; }
set -u; H=$(cd "$(dirname "$0")/.." && pwd); T=$(mktemp -d "${TMPDIR:-/tmp}/dsh_nowr.XXXXXX"); trap 'rm -rf "$T"' EXIT; bad=0
command -v glslangValidator > /dev/null || { echo "✗ dsh_nowr：没有 glslangValidator"; exit 2; }
ck() { if [ "$2" = "$3" ]; then echo "✓ $1"; else echo "✗ $1：期望 $2，实际 $3"; bad=1; fi; }
cat > "$T/f.frag" <<'EOF'
#version 450
layout(location = 0) out vec4 c0;
layout(std430, set = 0, binding = 0) buffer S { uint cnt; uint pad; uint w[4]; };
layout(set = 0, binding = 1, r32ui) uniform uimage2D img;
layout(set = 0, binding = 2, r32ui) uniform uimage2D ima;
void main() {
    int x = int(gl_FragCoord.x);
    uint old = atomicAdd(cnt, 1u);
    w[x] = 7u;
    imageStore(img, ivec2(x, 0), uvec4(9u));
    uint o2 = imageAtomicAdd(ima, ivec2(x, 0), 1u);
    c0 = vec4(float(old), float(o2), 0.0, 1.0);
}
EOF
cat > "$T/c.comp" <<'EOF'
#version 450
layout(local_size_x = 1) in;
layout(std430, set = 0, binding = 0) buffer S { uint cnt; uint pad; uint w[4]; };
void main() { atomicAdd(cnt, 1u); w[gl_GlobalInvocationID.x & 3u] = 7u; }
EOF
cat > "$T/p.frag" <<'EOF'
#version 450
layout(location = 0) in vec4 v;
layout(location = 0) out vec4 c0;
void main() { c0 = v * 2.0; }
EOF
for f in f.frag c.comp p.frag; do glslangValidator -V "$T/$f" -o "$T/$f.spv" > "$T/gv.log" 2>&1 || { echo "✗ glslangValidator $f 失败：$(tail -2 "$T/gv.log")"; exit 1; }; done
make -s -C "$H/graphics/dsx" "$H/build/dsx/libdsx.dylib" > "$T/mk.log" 2>&1 || { echo "✗ libdsx 编不过：$(tail -2 "$T/mk.log")"; exit 1; }
python3 - "$H" "$T" <<'PY' || exit 1
import os, sys
sys.path.insert(0, os.path.join(sys.argv[1], 'graphics/tools/direct/tests')); import dshfn
t = sys.argv[2]; jobs = []
for f in ('f.frag', 'c.comp', 'p.frag'):
    spv = open(os.path.join(t, f + '.spv'), 'rb').read().hex(); jobs += [('msl_raw', [spv]), ('msl_hardened', [spv])]
r = dshfn.batch(jobs, dsx=os.path.join(sys.argv[1], 'build/dsx/libdsx.dylib'))
for nm, x in zip(('f_raw', 'f_hard', 'c_raw', 'c_hard', 'p_raw', 'p_hard'), r):
    if 'ok' not in x: sys.exit(f'✗ {nm} 出 MSL 失败：{x}')
    open(os.path.join(t, nm + '.metal'), 'w').write(x['ok'])
PY
ck "片元写内存：加固后声明 function_constant(107)" 1 "$(grep -c 'function_constant(107)' "$T/f_hard.metal" | awk '{print ($1 > 0)}')"
ck "计算核写内存：不加开关（只管片元）" 0 "$(grep -c 'function_constant(107)' "$T/c_hard.metal")"
ck "不写内存的片元：加固前后 MSL 一字节不变" 1 "$(cmp -s "$T/p_raw.metal" "$T/p_hard.metal" && echo 1 || echo 0)"
cat > "$T/run.m" <<'EOF'
#import <Metal/Metal.h>
#include <stdio.h>
#include <stdlib.h>
// argv: metal S / img / ima 的 [[id]]、开关（-1 不设 / 0 / 1）→ 打印 cnt、w 全等 7 / 全不变、img 4 个值、ima 4 个值、颜色 x 4 个、颜色 y 4 个
int main(int argc, char **argv) { @autoreleasepool {
    id<MTLDevice> d = MTLCreateSystemDefaultDevice(); NSError *e = nil; int is = atoi(argv[2]), ii = atoi(argv[3]), ia = atoi(argv[4]), sw = atoi(argv[5]);
    NSString *src = [NSString stringWithContentsOfFile:@(argv[1]) encoding:NSUTF8StringEncoding error:nil];
    id<MTLLibrary> lib = [d newLibraryWithSource:src options:nil error:&e]; if (!lib) { printf("编不过：%s\n", e.description.UTF8String); return 2; }
    MTLFunctionConstantValues *cv = [MTLFunctionConstantValues new]; if (sw >= 0) { bool b = sw; [cv setConstantValue:&b type:MTLDataTypeBool atIndex:107]; }
    id<MTLFunction> f = [lib newFunctionWithName:@"main0" constantValues:cv error:&e]; if (!f) { printf("特化：%s\n", e.description.UTF8String); return 2; }
    id<MTLLibrary> vl = [d newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal;\nstruct VO { float4 p [[position]]; };\n"
                          "vertex VO vmain(uint v [[vertex_id]]) { float2 q = float2((v << 1) & 2, v & 2); VO o; o.p = float4(q * 2.0 - 1.0, 0.0, 1.0); return o; }" options:nil error:&e];
    MTLRenderPipelineDescriptor *pd = [MTLRenderPipelineDescriptor new]; pd.vertexFunction = [vl newFunctionWithName:@"vmain"]; pd.fragmentFunction = f;
    pd.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA32Float;
    id<MTLRenderPipelineState> ps = [d newRenderPipelineStateWithDescriptor:pd error:&e]; if (!ps) { printf("管线：%s\n", e.description.UTF8String); return 2; }
    id<MTLBuffer> sb = [d newBufferWithLength:64 options:MTLResourceStorageModeShared]; uint32_t *S = sb.contents; memset(S, 0, 64); S[0] = 5; for (int i = 0; i < 4; i++) S[2 + i] = 0xAAAA0000u + i;
    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR32Uint width:4 height:1 mipmapped:NO];
    td.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite | MTLTextureUsageShaderAtomic; td.storageMode = MTLStorageModeShared;
    id<MTLTexture> im = [d newTextureWithDescriptor:td], ma = [d newTextureWithDescriptor:td]; uint32_t three[4] = {3, 3, 3, 3};
    [im replaceRegion:MTLRegionMake2D(0, 0, 4, 1) mipmapLevel:0 withBytes:three bytesPerRow:16]; [ma replaceRegion:MTLRegionMake2D(0, 0, 4, 1) mipmapLevel:0 withBytes:three bytesPerRow:16];
    MTLTextureDescriptor *cd = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA32Float width:4 height:1 mipmapped:NO];
    cd.usage = MTLTextureUsageRenderTarget; cd.storageMode = MTLStorageModeShared; id<MTLTexture> ct = [d newTextureWithDescriptor:cd];
    id<MTLArgumentEncoder> ae = [f newArgumentEncoderWithBufferIndex:0]; id<MTLBuffer> ab = [d newBufferWithLength:ae.encodedLength options:MTLResourceStorageModeShared];
    [ae setArgumentBuffer:ab offset:0]; [ae setBuffer:sb offset:0 atIndex:is]; [ae setTexture:im atIndex:ii]; [ae setTexture:ma atIndex:ia];
    MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor]; rp.colorAttachments[0].texture = ct;
    rp.colorAttachments[0].loadAction = MTLLoadActionClear; rp.colorAttachments[0].clearColor = MTLClearColorMake(-1, -1, -1, -1); rp.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLCommandQueue> q = [d newCommandQueue]; id<MTLCommandBuffer> cb = [q commandBuffer]; id<MTLRenderCommandEncoder> re = [cb renderCommandEncoderWithDescriptor:rp];
    [re setRenderPipelineState:ps]; [re setFragmentBuffer:ab offset:0 atIndex:0];
    [re useResource:sb usage:MTLResourceUsageRead | MTLResourceUsageWrite stages:MTLRenderStageFragment]; [re useResource:im usage:MTLResourceUsageRead | MTLResourceUsageWrite stages:MTLRenderStageFragment]; [re useResource:ma usage:MTLResourceUsageRead | MTLResourceUsageWrite stages:MTLRenderStageFragment];
    [re drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3]; [re endEncoding]; [cb commit]; [cb waitUntilCompleted];
    if (cb.error) { printf("GPU 错误：%s\n", cb.error.description.UTF8String); return 3; }
    uint32_t I[4], A[4]; [im getBytes:I bytesPerRow:16 fromRegion:MTLRegionMake2D(0, 0, 4, 1) mipmapLevel:0]; [ma getBytes:A bytesPerRow:16 fromRegion:MTLRegionMake2D(0, 0, 4, 1) mipmapLevel:0]; float C[16]; [ct getBytes:C bytesPerRow:64 fromRegion:MTLRegionMake2D(0, 0, 4, 1) mipmapLevel:0];
    int w7 = 1, wk = 1; for (int i = 0; i < 4; i++) { w7 &= S[2 + i] == 7; wk &= S[2 + i] == 0xAAAA0000u + i; }
    int xs[4]; for (int i = 0; i < 4; i++) xs[i] = (int)C[4 * i]; for (int i = 0; i < 4; i++) for (int j = i + 1; j < 4; j++) if (xs[j] < xs[i]) { int t = xs[i]; xs[i] = xs[j]; xs[j] = t; }
    printf("%u %d %d %u,%u,%u,%u %u,%u,%u,%u %d,%d,%d,%d %g,%g,%g,%g\n", S[0], w7, wk, I[0], I[1], I[2], I[3], A[0], A[1], A[2], A[3], xs[0], xs[1], xs[2], xs[3], C[1], C[5], C[9], C[13]);
    return 0;
} }
EOF
xcrun clang -fobjc-arc -framework Metal -framework Foundation "$T/run.m" -o "$T/run" 2> "$T/cc.log" || { echo "✗ 执行器编不过：$(head -3 "$T/cc.log")"; exit 1; }
FH=$T/f_hard.metal
SI=$(sed -n 's/.*device S\* [A-Za-z0-9_]* \[\[id(\([0-9]*\))\]\];.*/\1/p' "$FH" | head -1); II=$(sed -n 's/.*texture2d<uint, access::[a-z_]*write> img \[\[id(\([0-9]*\))\]\];.*/\1/p' "$FH" | head -1)
IA=$(sed -n 's/.*texture2d<uint, access::read_write> ima \[\[id(\([0-9]*\))\]\];.*/\1/p' "$FH" | head -1)
[ -n "$SI" ] && [ -n "$II" ] && [ -n "$IA" ] || { echo "✗ 认不出参数块成员 S / img 的 [[id]]（MSL 形态变了？）"; grep -n '\[\[id(' "$FH" | head -5; exit 1; }
read -r d0 dw7 dwk dimg dima dxs dys <<< "$("$T/run" "$FH" "$SI" "$II" "$IA" -1)"; read -r n0 nw7 nwk nimg nima nxs nys <<< "$("$T/run" "$FH" "$SI" "$II" "$IA" 1)"
ck "开关缺省：原子计数 5 + 4 个片元 = 9" 9 "$d0"
ck "开关缺省：w[0..3] 全写成 7" 1 "$dw7"
ck "开关缺省：图像写成 9" "9,9,9,9" "$dimg"
ck "开关缺省：图像原子 3 + 1 = 4" "4,4,4,4" "$dima"
ck "开关缺省：4 个片元的原子返回值是 5..8 各一次" "5,6,7,8" "$dxs"
ck "开关缺省：图像原子返回加之前的 3" "3,3,3,3" "$dys"
ck "开关为真：原子计数不变 5" 5 "$n0"
ck "开关为真：w[0..3] 不变" 1 "$nwk"
ck "开关为真：写的图像不变 3" "3,3,3,3" "$nimg"
ck "开关为真：原子的图像不变 3" "3,3,3,3" "$nima"
ck "开关为真：缓冲原子返回当前值 5（颜色照写，不是清除值 -1）" "5,5,5,5" "$nxs"
ck "开关为真：图像原子返回当前值 3" "3,3,3,3" "$nys"
[ "$bad" = 0 ] && echo "✓ dsh_nowr：屏蔽写开关 15 项全过" || { echo "✗ dsh_nowr 有不符"; exit 1; }
