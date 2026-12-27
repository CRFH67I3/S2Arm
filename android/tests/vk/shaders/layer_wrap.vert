#version 450
// 分层通道层号回绕用例的顶点着色器：32 个实例写 gl_Layer = 1..32（第 32 层越界，NVN 硬件把它回绕进第 0 层）。
// 全屏三角形由 gl_VertexIndex 生成，不读顶点属性。
#extension GL_ARB_shader_viewport_layer_array : require
void main() {
    vec2 p = vec2(float((gl_VertexIndex << 1) & 2), float(gl_VertexIndex & 2)) * 2.0 - 1.0;
    gl_Position = vec4(p, 0.0, 1.0);
    gl_Layer = gl_InstanceIndex + 1;
}
