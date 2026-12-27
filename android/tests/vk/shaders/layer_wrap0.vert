#version 450
// 分层通道层号回绕用例的顶点着色器（从 0 起写层号）：32 个实例写 gl_Layer = 0..31，全在范围内，回绕不该改变任何层。
// 片元读到的层号必须是写进去的原值（第 0 层读到 0）：只按「读到 0 就当 D」补偿的做法会把第 0 层读成 32。
// 另带两个用户输出（位置 0 的 vec4、位置 1..2 的 vec2[2]），原层号要排在它们后面（位置 3）。
#extension GL_ARB_shader_viewport_layer_array : require
layout(location = 0) out vec4 tint;
layout(location = 1) out vec2 uv[2];
void main() {
    vec2 p = vec2(float((gl_VertexIndex << 1) & 2), float(gl_VertexIndex & 2)) * 2.0 - 1.0;
    gl_Position = vec4(p, 0.0, 1.0);
    tint = vec4(1.0);
    uv[0] = p; uv[1] = p;
    gl_Layer = gl_InstanceIndex;
}
