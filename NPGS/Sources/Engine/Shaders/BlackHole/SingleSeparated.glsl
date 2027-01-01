#define NPGS_BH_CAUSAL_CAMERA
#extension GL_EXT_control_flow_attributes : enable

#extension GL_EXT_samplerless_texture_functions : enable
#include "MaterialTransmission.glsl"
#include "SingleChart.h"
#include "../Common/CoordConverter.glsl"
#include "../Common/NumericConstants.glsl"

// 几何量以 Rs 为长度单位，M=1/2，物理 a=iSpin/2，Q²=iQ2/4。
// 四维向量统一按 (x,y,z,t) 存放；P 为协变光动量，E=−P.w，逆变四速记 U。
// 分离积分使用 Mino 参数 γ，dλ=Σdγ；N 为单位球面位置，W=dN/dγ。
// r 表示有符号 BL 半径；rho/距离表示非负尺度。Q² 可为负，不是 |Q|²。

// =============================================================================
// SECTION 1:  Uniform 定义
// =============================================================================

#include "../BlackHoleSingleParameters.glsl"

layout(set = 1, binding = 0) uniform texture2D iHistoryTex;
layout(set = 1, binding = 1) uniform samplerCube iBackground0;
layout(set = 1, binding = 2) uniform samplerCube iAntiground0;
layout(set = 1, binding = 3) uniform samplerCube iBackground1;
layout(set = 1, binding = 4) uniform samplerCube iAntiground1;
layout(set = 1, binding = 5) uniform samplerCube iBackground2;
layout(set = 1, binding = 6) uniform samplerCube iAntiground2;

layout(set = 1, binding = 9) uniform sampler2D iImageTexture;
// 每条粗采样光记录最多八个网格交点；溢出标为不确定，交给全分辨率追踪。
#if defined(GRID_PHASE_WRITE) || defined(GRID_PHASE_READ)
const int GridPhaseCapacity = 8;
struct GridPhaseHit
{
    float U, V, WidthU, WidthV;
    uint Tag;
};
struct GridPhaseRay
{
    int Count;
    GridPhaseHit Hits[GridPhaseCapacity];
};
layout(set = 1, binding = 10, std430)
#ifdef GRID_PHASE_WRITE
    writeonly
#else
    readonly
#endif
    buffer GridPhaseBuffer
{
    GridPhaseRay GridPhaseRays[];
};
#endif

#ifdef GRID_PHASE_WRITE
bool GridPhaseEnabled = false;
uint GridPhasePixel;
int GridPhaseCount = 0;
void RecordGridPhase(vec2 phase, vec2 width, uint tag)
{
    if (!GridPhaseEnabled || GridPhaseCount < 0)
        return;
    if (GridPhaseCount == GridPhaseCapacity || any(isnan(phase)) || any(isinf(phase)) || any(isnan(width)) ||
        any(isinf(width)))
    {
        GridPhaseCount = -1;
        return;
    }
    GridPhaseRays[GridPhasePixel].Hits[GridPhaseCount] = GridPhaseHit(phase.x, phase.y, width.x, width.y, tag);
    GridPhaseCount++;
}
#endif

#define NPGS_BH_SEPARATED_MEDIA
#include "SingleMaterialNoise.glsl"

#ifndef NPGS_BH_OVERLAY_SCALE
#define NPGS_BH_OVERLAY_SCALE 1.0
#endif

// 相机投影与接收能量。
// 类空及桥接相机的有符号接收能量；每条光线单独初始化，不按它归一化动量。
#include "Ray.glsl"

bool HasCausalCamera()
{
    return iObserverMode == -1 && iCameraProjection.w != 0.0;
}

// 类时沿用针孔 FOV；类空把同一 FOV 映射为双曲窗口半宽。
vec3 CameraViewDirection(vec2 uv, float fov, vec2 resolution)
{
    if (!HasCausalCamera() || iCameraProjection.x == 0.0)
        return FragUvToDir(uv, fov, resolution);
    vec2 q = vec2(2.0 * uv.x - 1.0, (2.0 * uv.y - 1.0) * resolution.y / resolution.x) * asinh(fov);
    float rho = length(q);
    return vec3((rho > 1e-6 ? tanh(rho) / rho : 1.0 - rho * rho / 3.0) * q, -1.0 / cosh(rho));
}

int CameraPolarization()
{
    return HasCausalCamera() && (iCameraProjection.x != 0.0 || iCameraProjection.z == 0.0) ? 0 : iPolarization;
}

float RayFrequencyRatio(float emitterEnergy, float epsilon, RayObservation rayObservation)
{
    return abs(rayObservation.Energy) / max(epsilon, abs(emitterEnergy));
}

// 桥接中的机身向量共乘 1/gamma；法向轴与 U 的符号相反。
vec4 BoostCameraVector(vec4 v)
{
    if (iCameraVelocity == vec4(0.0))
        return v;
    float s = sign(iCameraProjection.w), scale = iCameraProjection.z;
    float beta = sqrt(max(0.0, 1.0 - scale * scale));
    vec4 axis = iCameraVelocity, u = vec4(1, 0, 0, 0);
    float along = dot(vec4(s, 1, 1, -s) * v, axis) / (-s);
    return scale * v + (v.x * beta + along * (1.0 - scale)) * axis + (v.x * (1.0 - scale) + along * beta) * u;
}

// A/B 共用缩放后的严格正交镜头。c=0 时所有像素只保留同一零光线极限。
vec4 CausalCameraRay(vec4 screenRay, inout RayObservation rayObservation)
{
    bool space = iCameraProjection.x != 0.0;
    vec4 coefficients = iCameraView * screenRay;
    if (space)
        coefficients = iCameraView * vec4(-screenRay.w, screenRay.yz, 1.0);
    float scale = iCameraProjection.z, s = sign(iCameraProjection.w);
    rayObservation.Energy = -s * coefficients.x * scale;
    if (iCameraVelocity == vec4(0.0))
        return coefficients;
    vec4 axis = iCameraVelocity, u = vec4(1, 0, 0, 0);
    if (scale == 0.0)
    {
        rayObservation.Energy = 0.0;
        float future = s < 0.0 ? iCameraView[0].x : sign(axis.w);
        return future * (u + axis);
    }
    float along = dot(vec4(s, 1, 1, -s) * coefficients, axis) / (-s);
    vec4 transverse = coefficients - coefficients.x * u - along * axis;
    float transverse2 = max(0.0, dot(vec4(s, 1, 1, -s) * transverse, transverse));
    float plus = 0.5 * (coefficients.x + along), minus = 0.5 * (coefficients.x - along);
    // 用类光条件恢复小分量，避免桥接近 c 时两大数相减。
    if (abs(plus) >= abs(minus) && plus != 0.0)
        minus = -s * transverse2 / (4.0 * plus);
    else if (minus != 0.0)
        plus = -s * transverse2 / (4.0 * minus);
    float beta = sqrt(max(0.0, 1.0 - scale * scale));
    plus *= 1.0 + beta;
    minus *= scale * scale / (1.0 + beta);
    coefficients = plus * (u + axis) + minus * (u - axis) + scale * transverse;
    float normalization =
        max(max(abs(coefficients.x), abs(coefficients.y)), max(abs(coefficients.z), abs(coefficients.w)));
    coefficients /= normalization;
    rayObservation.Energy /= normalization;
    return coefficients;
}

// =============================================================================
// SECTION 3: 颜色与光谱函数     采样与后处理
// =============================================================================

// 黑体温度的 RGB 近似。
// 输入 Kelvin 温度，返回用于着色的三通道颜色。
vec3 KelvinToRgb(float Kelvin)
{
    if (Kelvin < 400.01)
        return vec3(0.0);
    float Teff = (Kelvin - 6500.0) / (6500.0 * Kelvin * 2.2);
    vec3 RgbColor = vec3(0.0);
    RgbColor.r = exp(2.05539304e4 * Teff);
    RgbColor.g = exp(2.63463675e4 * Teff);
    RgbColor.b = exp(3.30145739e4 * Teff);
    float BrightnessScale = 1.0 / max(max(1.5 * RgbColor.r, RgbColor.g), RgbColor.b);
    if (Kelvin < 1000.0)
        BrightnessScale *= (Kelvin - 400.0) / 600.0;
    RgbColor *= BrightnessScale;
    return RgbColor;
}

// 可见光波长的 RGB 近似。
// 输入 wavelength（nm），返回含可见范围边缘衰减的颜色。
vec3 WavelengthToRgb(float wavelength)
{
    vec3 color = vec3(0.0);
    if (wavelength <= 380.0)
    {
        color.r = 1.0;
        color.g = 0.0;
        color.b = 1.0;
    }
    else if (wavelength >= 380.0 && wavelength < 440.0)
    {
        color.r = -(wavelength - 440.0) / (440.0 - 380.0);
        color.g = 0.0;
        color.b = 1.0;
    }
    else if (wavelength >= 440.0 && wavelength < 490.0)
    {
        color.r = 0.0;
        color.g = (wavelength - 440.0) / (490.0 - 440.0);
        color.b = 1.0;
    }
    else if (wavelength >= 490.0 && wavelength < 510.0)
    {
        color.r = 0.0;
        color.g = 1.0;
        color.b = -(wavelength - 510.0) / (510.0 - 490.0);
    }
    else if (wavelength >= 510.0 && wavelength < 580.0)
    {
        color.r = (wavelength - 510.0) / (580.0 - 510.0);
        color.g = 1.0;
        color.b = 0.0;
    }
    else if (wavelength >= 580.0 && wavelength < 645.0)
    {
        color.r = 1.0;
        color.g = -(wavelength - 645.0) / (645.0 - 580.0);
        color.b = 0.0;
    }
    else if (wavelength >= 645.0 && wavelength <= 750.0)
    {
        color.r = 1.0;
        color.g = 0.0;
        color.b = 0.0;
    }
    else if (wavelength >= 750.0)
    {
        color.r = 1.0;
        color.g = 0.0;
        color.b = 0.0;
    }
    float factor = 0.3;
    if (wavelength >= 380.0 && wavelength < 420.0)
        factor = 0.3 + 0.7 * (wavelength - 380.0) / (420.0 - 380.0);
    else if (wavelength >= 420.0 && wavelength < 645.0)
        factor = 1.0;
    else if (wavelength >= 645.0 && wavelength <= 750.0)
        factor = 0.3 + 0.7 * (750.0 - wavelength) / (750.0 - 645.0);

    return color * factor / pow(color.r * color.r + 2.25 * color.g * color.g + 0.36 * color.b * color.b, 0.5) *
           (0.1 * (color.r + color.g + color.b) + 0.9);
}

//                                                                    立体角比            入射立体角

// 按逸出区域、频移与放大率采样天空。
// 输入世界方向 Dir、Shift、Status、Magnification 和像素立体角，返回背景 RGBA。


// 对合成辐射作显示映射。
// 输入 Result 和频移 shift，返回处理后的 RGBA；
// 显示参数取自 uniform。

// =============================================================================
// SECTION 4: 广相计算。Y为自旋方向，ins/outgoing方向笛卡尔形式kerrscild系。+++-。
// =============================================================================

const float CONST_M = 0.5; // [PHYS] Mass M = 0.5
const float EPSILON = 1e-6;

// [TENSOR] Flat Space Metric eta_uv = diag(1, 1, 1, -1)
const mat4 MINKOWSKI_METRIC = mat4(1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, -1);

//PhysicalSpinA和PhysicalQ2是有量纲量（无量纲量乘M/M2，即乘0.5/0.25）。

// KN 赤道圆周运动的角速度。
// 输入 Radius、Rs、物理 a 与 Q²，返回选定旋向的 dφ/dt；
// 负根号部分按当前模型截为零。
float GetKeplerianAngularVelocity(float Radius, float Rs, float PhysicalSpinA, float PhysicalQ2)
{
    float M = 0.5 * Rs;
    float Mr_minus_Q2 = M * Radius - PhysicalQ2;
    if (Mr_minus_Q2 < 0.0)
        return 0.0;
    float sqrt_Term = sqrt(Mr_minus_Q2);
    float denominator = Radius * Radius + PhysicalSpinA * sqrt_Term;
    return sqrt_Term / max(EPSILON, denominator);
}
//PhysicalSpinA和PhysicalQ2是有量纲量
//输入X^mu空间部分，输出bl系参数r

// 从 KS 笛卡尔位置恢复有符号 BL 半径。
// 输入 p、自旋 a 和空间侧 r_sign，返回 r；
// 用等价根式避开盘面附近的相消。
float KerrSchildRadius(vec3 p, float PhysicalSpinA, float r_sign)
{
    float r_sign_len = r_sign * length(p);
    if (PhysicalSpinA == 0.0)
        return r_sign_len;

    float a2 = PhysicalSpinA * PhysicalSpinA;
    float rho2 = dot(p.xz, p.xz); // x^2 + z^2
    float y2 = p.y * p.y;

    float b = rho2 + y2 - a2;
    float det = sqrt(b * b + 4.0 * a2 * y2);

    float r2;
    if (b >= 0.0)
    {
        r2 = 0.5 * (b + det);
    }
    else
    {
        r2 = (2.0 * a2 * y2) / max(1e-20, det - b);
    }
    return r_sign * sqrt(r2);
}
// 返回外、内视界的有符号半径；调用处另行检查视界是否存在。

// 求 Δ=0 的两根。
// 输入物理 a、Q²，返回 (r外,r内)；
// 调用方负责判定是否实际存在视界。
vec2 KerrHorizonRadii(float a, float Q2)
{
    float SpinCharge = a * a + Q2;
    float OuterR = CONST_M + sqrt(max(0.0, CONST_M * CONST_M - SpinCharge));
    return vec2(OuterR, SpinCharge / OuterR);
}
// 计算 ZAMO (零角动量观测者) 的角速度 Omega

// 局部零角动量观者的角速度。
// 输入 BL r、自旋 a、Q² 和 KS 高度 y，返回 −g_tφ/g_φφ。
float GetZamoOmega(float r, float a, float Q2, float y)
{
    float r2 = r * r;
    float a2 = a * a;
    float y2 = y * y;
    float cos2 = min(1.0, y2 / (r2 + 1e-9));
    float sin2 = 1.0 - cos2;

    // Delta = r^2 - 2Mr + a^2 + Q^2 (M=0.5)
    float Delta = r2 - r + a2 + Q2;

    // Sigma = r^2 + a^2 cos^2 theta
    float Sigma = r2 + a2 * cos2;

    // metric term A = (r^2+a^2)^2 - Delta * a^2 * sin^2 theta
    float A_metric = (r2 + a2) * (r2 + a2) - Delta * a2 * sin2;

    // Omega_ZAMO = 2Mra / A (for Q=0), with Q: a(2Mr - Q^2) / A
    // 2Mr = r (since M=0.5, 2M=1.0) -> r
    return a * (r - Q2) / max(1e-9, A_metric);
}

// 求解射线与 Kerr-Schild 常数 r 椭球面的交点
// 方程: (x^2 + z^2)/(r^2 + a^2) + y^2/r^2 = 1
// 返回 vec2(t1, t2)，如果没有交点返回 vec2(-1.0)

// 直线与定 BL 半径椭球面的交点。
// 输入 O、D、r、a，返回 O+tD 的两个 t；
// 无实交点返回负值标记。
vec2 IntersectKerrEllipsoid(vec3 O, vec3 D, float r, float a)
{
    float r2 = r * r;
    float a2 = a * a;
    float R_eq_sq = r2 + a2; // 赤道半径平方
    float R_pol_sq = r2; // 极半径平方

    // 椭球方程: B(x^2 + z^2) + A(y^2) = A*B
    // 其中 A = R_eq_sq, B = R_pol_sq
    float A = R_eq_sq;
    float B = R_pol_sq;

    // 代入射线 P = O + D*t
    // (B*Dx^2 + B*Dz^2 + A*Dy^2) t^2 + ...
    float qa = B * (D.x * D.x + D.z * D.z) + A * D.y * D.y;
    float qb = 2.0 * (B * (O.x * D.x + O.z * D.z) + A * O.y * D.y);
    float qc = B * (O.x * O.x + O.z * O.z) + A * O.y * O.y - A * B;

    if (abs(qa) < 1e-9)
        return vec2(-1.0); // 线性退化，忽略

    float disc = qb * qb - 4.0 * qa * qc;
    if (disc < 0.0)
        return vec2(-1.0);

    float sqrtDisc = sqrt(disc);
    float t1 = (-qb - sqrtDisc) / (2.0 * qa);
    float t2 = (-qb + sqrtDisc) / (2.0 * qa);

    return vec2(t1, t2);
}

#include "SingleTransport.glsl"

struct KerrGeometry
{
    float r;
    float r2;
    float a2;
    float f;
    vec3 grad_r;
    vec4 l_up; // l^u = (lx, ly, lz, -1)
    vec4 l_down; // l_u = (lx, ly, lz, 1)
    float inv_r2_a2;
    float inv_den_f;
    float num_f;
};

//fade用于在接近包围盒边界时强行过渡为平直时空。直接乘在f上。下文中gravityfade同。

// 构造 KS 度规的标量与主零方向。
// 输入位置 X、a、Q²、淡出 fade、空间侧和系方向，输出 geo；
// 不在此计算径向梯度。
// r=0 圆盘内部的解析极限；不把真实奇环当成可去奇点。
vec3 SeparatedInputDirection(vec3 X, float r, float a)
{
    float radius = sqrt(r * r + a * a);
    float cosine;
    if (r != 0.0)
        cosine = X.y / r;
    else
    {
        float side = (floatBitsToUint(r) & 0x80000000u) != 0u ? -1.0 : 1.0;
        float face = (floatBitsToUint(X.y) & 0x80000000u) != 0u ? -1.0 : 1.0;
        cosine = side * face * sqrt(max(0.0, 1.0 - dot(X.xz, X.xz) / (a * a)));
    }
    return vec3(X.x / radius, cosine, X.z / radius);
}

void ComputeGeometryAtRadius(vec3 X, float r, float PhysicalSpinA, float PhysicalQ2, float fade, bool isOutgoing, out KerrGeometry geo)
{
    geo.a2 = PhysicalSpinA * PhysicalSpinA;

    // 决定流入还是流出
    float dirSign = isOutgoing ? -1.0 : 1.0;

    if (PhysicalSpinA == 0.0)
    {
        geo.r        = r;
        geo.r2 = geo.r * geo.r;
        float inv_r = 1.0 / geo.r;
        float inv_r2 = inv_r * inv_r;

        // 乘上 dirSign
        geo.l_up = vec4(dirSign * X * inv_r, -1.0);
        geo.l_down = vec4(dirSign * X * inv_r, 1.0);

        geo.num_f = (2.0 * CONST_M * geo.r - PhysicalQ2);
        geo.f = (2.0 * CONST_M * inv_r - (PhysicalQ2)*inv_r2) * fade;

        geo.inv_r2_a2 = inv_r2;
        geo.inv_den_f = inv_r2 * inv_r2;
        return;
    }

    geo.r         = r;
    geo.r2 = geo.r * geo.r;
    float r3 = geo.r2 * geo.r;
    float z_coord = X.y;
    float z2 = z_coord * z_coord;

    geo.inv_r2_a2 = 1.0 / (geo.r2 + geo.a2);

    // 修改处：向外/向内仅反转径向成分，保留自旋成分
    float lx = (dirSign * geo.r * X.x - PhysicalSpinA * X.z) * geo.inv_r2_a2;
    float ly = dirSign * SeparatedInputDirection(X, r, PhysicalSpinA).y;
    float lz = (dirSign * geo.r * X.z + PhysicalSpinA * X.x) * geo.inv_r2_a2;

    geo.l_up = vec4(lx, ly, lz, -1.0);
    geo.l_down = vec4(lx, ly, lz, 1.0);

    geo.num_f = 2.0 * CONST_M * r3 - PhysicalQ2 * geo.r2;
    float den_f = geo.r2 * geo.r2 + geo.a2 * z2;
    geo.inv_den_f = 1.0 / max(1e-20, den_f);
    geo.f = (geo.num_f * geo.inv_den_f) * fade;
    if (r == 0.0)
    {
        float sigma = geo.a2 * ly * ly;
        geo.f = -PhysicalQ2 * fade / sigma;
    }
}

// 没有分离半径的输入仍在这里求解一次。
void ComputeGeometryScalars(vec3 X, float PhysicalSpinA, float PhysicalQ2, float fade, float r_sign, bool isOutgoing, out KerrGeometry geo)
{
    float r = PhysicalSpinA == 0.0 ? r_sign * length(X) : KerrSchildRadius(X, PhysicalSpinA, r_sign);
    ComputeGeometryAtRadius(X, r, PhysicalSpinA, PhysicalQ2, fade, isOutgoing, geo);
}

// 恢复 ∂r/∂xᵢ。
// 输入位置 X 及已计算的 geo，更新 geo.grad_r，其余几何量保持不变。
void ComputeRadialGradient(vec3 X, inout KerrGeometry geo)
{
    if (geo.a2 == 0.0)
    {
        geo.grad_r = X / geo.r;
        return;
    }
    if (geo.r == 0.0)
    {
        float cosine = SeparatedInputDirection(X, geo.r, sqrt(geo.a2)).y;
        geo.grad_r = vec3(0.0, 1.0 / cosine, 0.0);
        return;
    }
    float inv_denom_grad = geo.r * geo.inv_den_f;
    geo.grad_r = vec3(X.x * geo.r2, X.y * (geo.r2 + geo.a2), X.z * geo.r2) * inv_denom_grad;
}

//ks系的形式使得度规与矢量的乘法可以优化
//升指标和降指标。虽然变量名用的P，但是可以用于任何符合变换规则的矢量
//  P^u = g^uv P_v
// g^uv = eta^uv - f * l^u * l^v

// 用 KS 逆度规升指标。
// 输入协变四动量 P_cov 和 geo，返回逆变四动量；
// 四维分量顺序为 (x,y,z,t)。
vec4 RaiseIndex(vec4 P_cov, KerrGeometry geo)
{
    // eta^uv = diag(1, 1, 1, -1)
    vec4 P_flat = vec4(P_cov.xyz, -P_cov.w);

    float L_dot_P = dot(geo.l_up, P_cov);

    return P_flat - geo.f * L_dot_P * geo.l_up;
}

// P_u = g_uv P^v
// g_uv = eta_uv + f * l_u * l_v

// 用 KS 度规降指标。
// 输入逆变四向量 P_contra 和 geo，返回对应协变四向量。
vec4 LowerIndex(vec4 P_contra, KerrGeometry geo)
{
    // eta_uv = diag(1, 1, 1, -1)
    vec4 P_flat = vec4(P_contra.xyz, -P_contra.w);

    float L_dot_P = dot(geo.l_down, P_contra);

    return P_flat + geo.f * L_dot_P * geo.l_down;
}

//inout换系

void ApplyChartPosition(inout vec4 X, ChartShift shift, bool OutToIn)
{
    float direction = OutToIn ? -1.0 : 1.0;
    float angle     = -direction * shift.Phase;
    float cs = cos(angle), sn = sin(angle);
    X = vec4(cs * X.x + sn * X.z, X.y, cs * X.z - sn * X.x, X.w - direction * shift.Time);
}

void TransportPositionAtRadius(inout vec4 X, float r, float M, float a, float Q2, bool OutToIn)
{
    ApplyChartPosition(X, RadialChartShift(r, M, a, Q2), OutToIn);
}

// 仅在输入没有保留分离半径时反求 r。
void TransportPosition(inout vec4 X, float Side, float M, float a, float Q2, bool OutToIn)
{
    float r = KerrSchildRadius(X.xyz, a, Side);
    TransportPositionAtRadius(X, r, M, a, Q2, OutToIn);
}

// 构造当前径向淡出度规中的落体观者。
// 输入 X、geo 和 KS 系方向，返回归一化的逆变四速。
vec4 GetFreeFallVelocity(vec3 X, KerrGeometry geo, bool isOutgoing)
{
    if (geo.f <= 0.0)
    {
        return vec4(0.0, 0.0, 0.0, inversesqrt(1.0 - geo.f));
    }

    float CosTheta = SeparatedInputDirection(X, geo.r, sqrt(geo.a2)).y;
    float Sigma = geo.r2 + geo.a2 * CosTheta * CosTheta;
    float RadiusTerm = geo.r2 + geo.a2;
    float MassChargeTerm = geo.f * Sigma;
    float FallSpeed = sqrt(MassChargeTerm / RadiusTerm);
    float Denom = 1.0 + FallSpeed;

    if (isOutgoing)
    {
        Denom = (RadiusTerm - MassChargeTerm) / (RadiusTerm * Denom);
        if (Denom == 0.0)
            return vec4(114514.0);
    }

    vec3 GradR = vec3(geo.r * X.x, RadiusTerm * CosTheta, geo.r * X.z) / Sigma;

    vec4 U_down = vec4((-FallSpeed / Denom) * GradR, -1.0);

    return RaiseIndex(U_down, geo);
}
//初始化ingoing系下光子动量P_u，以向心矢量为主轴做施密特正交化

// 把相机局部视线变成类光初始协变动量。
// 输入 RayDir、事件 X、观者模式、空间侧、度规参数和 KS 系方向；
// 速度或标架取自 uniform，返回 P_cov。
vec4 GetInitialMomentum(vec3 RayDir, vec4 X, int iObserverMode, float universesign, float PhysicalSpinA,
                        float PhysicalQ2, float GravityFade, bool isOutgoing, inout RayObservation rayObservation)
{
    if (iObserverMode == -1)
    {
        // 在 C++ 中，RayDir传入的是 ViewDirLocal（屏幕视锥方向）
        vec3 v = normalize(RayDir);

        // 利用平移输运过来的标架生成光子的四维动量
        vec4 P_up_cam = iU_up + v.x * ie1_up + v.y * ie2_up + v.z * ie3_up;
        if (HasCausalCamera())
        {
            vec4 coefficients = CausalCameraRay(vec4(1.0, -v.x, -v.y, v.z), rayObservation);
            P_up_cam = mat4(iU_up, ie1_up, ie2_up, ie3_up) * coefficients;
        }

        bool camIsOutgoing = (iCamDataCoordisOutgoing == 1);

        // 获取相机所在系的度规
        KerrGeometry geo_cam;
        ComputeGeometryScalars(X.xyz, PhysicalSpinA, PhysicalQ2, GravityFade, universesign, camIsOutgoing, geo_cam);

        if (HasCausalCamera())
        {
            // C++ 使用严格 KN；将它的标架等距映射到 shader 的远区淡出度规。
            KerrGeometry physical;
            ComputeGeometryScalars(X.xyz, PhysicalSpinA, PhysicalQ2, 1.0, universesign, camIsOutgoing, physical);
            P_up_cam += 0.5 * (physical.f - geo_cam.f) * dot(physical.l_down, P_up_cam) * physical.l_up;
        }

        // 降为下指标动量
        vec4 P_cov_cam = LowerIndex(P_up_cam, geo_cam);
        if (HasCausalCamera() && abs(iCameraProjection.w) >= 2.0 && GravityFade == 1.0)
        {
            vec4 coefficients = CausalCameraRay(vec4(1.0, -v.x, -v.y, v.z), rayObservation);
            vec4 angularEnergy = iCameraRayFrame * coefficients;
            rayObservation.RayW = angularEnergy.xyz;
            rayObservation.RayDr = dot(iCameraRadialFrame, coefficients);
            rayObservation.RayReady = true;
            P_cov_cam.w = -angularEnergy.w;
        }

        // 如果 Shader 当前要求评估的系 (isOutgoing) 与相机所在系不一致，在此换系
        if (isOutgoing != camIsOutgoing)
        {
            vec4 dummyX = X;
            TransportChart(dummyX, universesign, P_cov_cam, CONST_M, PhysicalSpinA, PhysicalQ2, isOutgoing);
        }

        return P_cov_cam;
    }
    KerrGeometry geo;
    ComputeGeometryScalars(X.xyz, PhysicalSpinA, PhysicalQ2, GravityFade, universesign, isOutgoing, geo);

    //确定观者四维速度 U_up
    vec4 U_up;
    // Static Observer
    float g_tt = -1.0 + geo.f;
    float time_comp = 1.0 / sqrt(max(1e-9, -g_tt));
    U_up = vec4(0.0, 0.0, 0.0, time_comp);
    if (iObserverMode == 1)
    {
        U_up = GetFreeFallVelocity(X.xyz, geo, isOutgoing);
    }
    else if (iObserverMode == 2)
    {
        // --- 模式 2: 任意四速观测者 (基于坐标速度) ---
        vec3 v_in = iCameraVelocity.xyz;
        if (any(isnan(v_in)) || any(isinf(v_in)))
        {
            v_in = vec3(0.0);
        }
        vec4 V_up = vec4(v_in, 1.0);
        vec4 V_down = LowerIndex(V_up, geo);
        float V_sq = dot(V_up, V_down);
        if (V_sq < 0)
        {
            U_up = V_up * inversesqrt(-V_sq);
        }
        else
        {
            return vec4(114514.0);
        }
    }
    else if (iObserverMode == 3)
    {
        vec3 v_in = -iCameraVelocity.xyz;
        if (any(isnan(v_in)) || any(isinf(v_in)))
        {
            v_in = vec3(0.0);
        }
        vec4 V_up = vec4(v_in, 1.0);
        vec4 V_down = LowerIndex(V_up, geo);
        float V_sq = dot(V_up, V_down);
        if (V_sq < 0)
        {
            U_up = V_up * inversesqrt(-V_sq);
        }
        else
        {
            return vec4(114514.0);
        }
    }

    vec4 U_down = LowerIndex(U_up, geo);

    //构建平直空间参考基
    //主轴，径向
    vec3 m_r = -normalize(X.xyz);

    vec3 WorldUp = vec3(0.0, 1.0, 0.0);
    //副轴，环向或X。注意这个系只是中转，在极点强取方向不会改变视线朝向，只会改变畸变方向，而两极处在平行赤道面上正好没有畸变
    if (abs(dot(m_r, WorldUp)) > 0.999)
    {
        WorldUp = vec3(1.0, 0.0, 0.0);
    }
    vec3 m_phi = cross(WorldUp, m_r);
    m_phi = normalize(m_phi);

    vec3 m_theta = cross(m_phi, m_r);

    // 分解 RayDir 到这组基底
    float k_r = dot(RayDir, m_r);
    float k_theta = dot(RayDir, m_theta);
    float k_phi = dot(RayDir, m_phi);

    //构建弯曲时空物理基底

    vec4 e1 = vec4(m_r, 0.0);
    e1 += dot(e1, U_down) * U_up;
    vec4 e1_d = LowerIndex(e1, geo);
    float n1 = sqrt(max(1e-9, dot(e1, e1_d)));
    e1 /= n1;
    e1_d /= n1;

    vec4 e2 = vec4(m_theta, 0.0);
    e2 += dot(e2, U_down) * U_up;
    e2 -= dot(e2, e1_d) * e1;
    vec4 e2_d = LowerIndex(e2, geo);
    float n2 = sqrt(max(1e-9, dot(e2, e2_d)));
    e2 /= n2;
    e2_d /= n2;

    vec4 e3 = vec4(m_phi, 0.0);
    e3 += dot(e3, U_down) * U_up;
    e3 -= dot(e3, e1_d) * e1;
    e3 -= dot(e3, e2_d) * e2;
    vec4 e3_d = LowerIndex(e3, geo);
    float n3 = sqrt(max(1e-9, dot(e3, e3_d)));
    e3 /= n3;

    vec4 P_up = U_up - (k_r * e1 + k_theta * e2 + k_phi * e3);

    // 返回协变动量 P_mu
    return LowerIndex(P_up, geo);
}
// =============================================================================
// 调试函数：检查初始动量合法性并可视化局部动量方向
// =============================================================================

// 检查相机初始动量与标架。
// 输入 P_cov、X、观者/度规参数、系方向及 CameraVelocity，返回用于显示约束偏差的 RGB。
vec3 DebugInitialMomentum(vec4 P_cov, vec4 X, int ObserverMode, float universesign, float PhysicalSpinA,
                          float PhysicalQ2, float GravityFade, bool isOutgoing, vec3 CameraVelocity,
                          RayObservation rayObservation)
{
    if (P_cov == vec4(114514.0))
        return vec3(0.0);

    KerrGeometry geo;
    ComputeGeometryScalars(X.xyz, PhysicalSpinA, PhysicalQ2, GravityFade, universesign, isOutgoing, geo);

    // 升指标得到逆变动量，计算模长平方（测试类光条件）
    vec4 P_up = RaiseIndex(P_cov, geo);
    float norm_sq = dot(P_cov, P_up);

    // ====================================
    // 重建观者四维速度和局部平直标架
    // ====================================
    vec4 U_up;
    float g_tt = -1.0 + geo.f;
    float time_comp = 1.0 / sqrt(max(1e-9, -g_tt));
    U_up = vec4(0.0, 0.0, 0.0, time_comp);

    if (ObserverMode == 1)
    {
        U_up = GetFreeFallVelocity(X.xyz, geo, isOutgoing);
    }
    else if (ObserverMode == 2)
    {
        vec3 v_in = CameraVelocity;
        if (any(isnan(v_in)) || any(isinf(v_in)))
            v_in = vec3(0.0);
        vec4 V_up = vec4(v_in, 1.0);
        vec4 V_down = LowerIndex(V_up, geo);
        float V_sq = dot(V_up, V_down);
        if (V_sq < 0.0)
            U_up = V_up * inversesqrt(-V_sq);
    }
    vec4 U_down = LowerIndex(U_up, geo);

    if (ObserverMode == -1 && HasCausalCamera())
    {
        float scale = max(dot(P_cov, P_cov), 1e-20);
        return vec3(abs(norm_sq) / scale < 1e-4 ? 1.0 : 0.0, rayObservation.Energy < 0.0 ? 1.0 : 0.0,
                    min(1.0, abs(rayObservation.Energy)));
    }

    vec3 m_r = -normalize(X.xyz);
    vec3 WorldUp = vec3(0.0, 1.0, 0.0);
    if (abs(dot(m_r, WorldUp)) > 0.999)
        WorldUp = vec3(1.0, 0.0, 0.0);
    vec3 m_phi = normalize(cross(WorldUp, m_r));
    vec3 m_theta = cross(m_phi, m_r);

    vec4 e1 = vec4(m_r, 0.0);
    e1 += dot(e1, U_down) * U_up;
    vec4 e1_d = LowerIndex(e1, geo);
    float n1 = sqrt(max(1e-9, dot(e1, e1_d)));
    e1 /= n1;
    e1_d /= n1;
    vec4 e2 = vec4(m_theta, 0.0);
    e2 += dot(e2, U_down) * U_up;
    e2 -= dot(e2, e1_d) * e1;
    vec4 e2_d = LowerIndex(e2, geo);
    float n2 = sqrt(max(1e-9, dot(e2, e2_d)));
    e2 /= n2;
    e2_d /= n2;
    vec4 e3 = vec4(m_phi, 0.0);
    e3 += dot(e3, U_down) * U_up;
    e3 -= dot(e3, e1_d) * e1;
    e3 -= dot(e3, e2_d) * e2;
    vec4 e3_d = LowerIndex(e3, geo);
    e3 /= sqrt(max(1e-9, dot(e3, e3_d)));

    // ====================================
    // 合法性检查与局部方向投影
    // ====================================
    // 计算光在观者局部正交标架下的空间动量: P_local^i = P_mu e_i^mu
    vec3 p_local = vec3(dot(P_cov, e1), dot(P_cov, e2), dot(P_cov, e3));
    vec3 local_dir = normalize(p_local);

    // r通道：检查所有约束条件是否满足
    bool is_lightlike = abs(norm_sq) < 1e-4; // 约束1：必须严格类光
    float E_loc = -dot(P_cov, U_up);
    bool is_energy_pos = true; //E_loc > 0.0;           // 约束2：观者测量的局部能量必须为正
    bool is_forward = true; //P_up.w > 0.0;             // 约束3：坐标时间分量一般向未来流动

    float valid_r = (is_lightlike && is_energy_pos && is_forward) ? 1.0 : 0.0;

    // g,b通道：将局部光线的x、y方向投影到 [0, 1] 颜色区间
    float g_chan = local_dir.x * 0.5 + 0.5;
    float b_chan = local_dir.y * 0.5 + 0.5;

    return vec3(valid_r, g_chan, b_chan);
}

// =============================================================================
// Walker-Penrose 常数计算 (无坐标奇点优化版)
// 输入:
//   X:     光子位置 (Cartesian KS, Y轴为自旋轴)
//   P_cov: 光子下指标动量 P_mu
//   F_cov: 光子下指标偏振 f_mu
//   Physicala: 有量纲自旋参数（0.5a*）,M=0.5
//   PhysicalQ2: 有量纲电荷参数平方（0.25(Q*)^2）
//   r:     由 KerrSchildRadius 算得的有符号半径
// 返回:
//   vec2:  Walker-Penrose 常数的 (实部, 虚部)
// =============================================================================

// 计算 KN 偏振平行输运的复 Walker–Penrose 常数。
// 输入事件、协变光动量与偏振向量、a、Q²、r，返回 (实部,虚部)。
vec2 GetWalkerPenrose(vec4 X, vec4 P_cov, vec4 F_cov, float Physicala, float PhysicalQ2, float r)
{
    // 提取坐标成分
    float x = X.x;
    float y = X.y;
    float z = X.z;

    // 提取下指标动量与偏振成分
    float px = P_cov.x;
    float py = P_cov.y;
    float pz = P_cov.z;
    float pt = P_cov.w; // 时间分量 P_t

    float fx = F_cov.x;
    float fy = F_cov.y;
    float fz = F_cov.z;
    float ft = F_cov.w; // 时间分量 F_t

    // 由于 Kerr-Schild 坐标系的特殊性质，其复 Killing-Yano 张量的逆变分量 Y^uv
    // 与平直时空完全相同（H l^u l^v 项的缩并严格为0）。
    // 因此我们可以直接使用平直时空的逆变度规提升指标计算守恒量。
    // 在度规 +++- 符号下，P^i = P_i, P^t = -P_t。

    // 定义电型自旋向量 S_E^i = P^t F^i - F^t P^i = (-P_t) F_i - (-F_t) P_i = F_t P_i - P_t F_i
    float S_Ex = ft * px - pt * fx;
    float S_Ey = ft * py - pt * fy;
    float S_Ez = ft * pz - pt * fz;

    // 定义磁型自旋向量 S_B^i = (P \times F)^i (纯空间叉乘)
    float S_Bx = py * fz - pz * fy;
    float S_By = pz * fx - px * fz;
    float S_Bz = px * fy - py * fx;

    float a = Physicala;

    // 自旋方向为 Y 轴，即 a 向量为 (0, a, 0)
    // 根据平直时空 Y_uv P^u F^v 缩并推导：

    // K_1 (实部) = - [ a \cdot S_E + r \cdot S_B ]
    float K_re = a * S_Ey - (x * S_Bx + y * S_By + z * S_Bz);
    // K_2 (虚部) = - [ r \cdot S_E + a \cdot S_B ]
    float K_im = -(x * S_Ex + y * S_Ey + z * S_Ez + a * S_By);

    return vec2(K_re, K_im);
}
// 求解偏振在屏幕XY轴的投影
//vec2 SolvePolarization(vec2 W_emit, vec2 W_X, vec2 W_Y) {
//    float det = W_X.x * W_Y.y - W_X.y * W_Y.x;
//    if (abs(det) < 1e-9) return vec2(1.0, 0.0); // 奇异退化保护
//    float c1 = (W_emit.x * W_Y.y - W_emit.y * W_Y.x) / det;
//    float c2 = (W_X.x * W_emit.y - W_X.y * W_emit.x) / det;
//    return vec2(c1, c2);
//}
// =============================================================================
// 解算偏振在相机屏幕上的二维投影
// 输入:
//   K_photon: 当前光子射线携带的 Walker-Penrose 常数 (x:实部, y:虚部)
//   K_right:  相机“右”基向量 (Camera Right) 对应的 WP 常数
//   K_up:     相机“上”基向量 (Camera Up) 对应的 WP 常数
// 返回:
//   vec2:     偏振在相机屏幕上的投影系数 (alpha, beta)，即 (X屏幕分量, Y屏幕分量)
// =============================================================================
// =============================================================================
// 解算偏振在相机屏幕上的二维投影 (科学严谨版：基于守恒律的投影归一化)
// =============================================================================

// 把光的偏振常数投影到相机屏幕基。
// 输入 K_photon、K_right、K_up，返回归一化的两个屏幕偏振分量。
vec2 SolvePolarization(vec2 K_photon, vec2 K_right, vec2 K_up)
{
    float det = K_right.x * K_up.y - K_right.y * K_up.x;

    // 降低退化阈值。在 Float32 下，det 可能会小到 1e-20 量级
    if (abs(det) < 1e-25)
    {
        return vec2(1.0, 0.0);
    }

    float inv_det = 1.0 / det;

    float alpha = (K_up.y * K_photon.x - K_up.x * K_photon.y) * inv_det;
    float beta = (-K_right.y * K_photon.x + K_right.x * K_photon.y) * inv_det;

    vec2 result = vec2(alpha, beta);

    // 【核心修复】：物理守恒律约束
    // 平行移动保持极化矢量的模长不变。因为发射点和相机处的极化基底均已归一化，
    // 理论上必定有 alpha^2 + beta^2 = 1。
    // Float32 在处理趋近径向光线的 WP 常数时发生灾难性相消，导致振幅失真甚至爆炸。
    // 在此将结果重新归一化，既消除了数值发散，又保留了精确的偏振方向（相位）信息。
    float mag = length(result);
    if (mag > 1e-19)
    {
        result /= mag;
    }
    else
    {
        // 如果连方向都被噪声完全摧毁(极其罕见)，指定一个默认方向
        result = vec2(1.0, 0.0);
    }

    return result;
}

// =============================================================================
// SECTION 5: 分离变量光路与统一沿途读出
// =============================================================================

// 光路状态类型：径向计划、连续读出与曲线采样。

// 积分只持有径向与去拖拽球面状态；时间和绕轴相位在读出层合并。


// 径向势与转向参数由整段求积和沿途步进共用。
struct NearRayOrbit
{
    float a, Q2, E, L, K, B, C; // R(r) = E²r⁴ + Br² + Kr + C。
    float HalfP; // P(1/2)，P(r) = (r²+a²)E − aL。
    float Root, Side, Scale, Bottleneck, Width, RootP, RootDerivative, HorizonOffset;
    bool HasRoot;
    bool BoundedInterval;
    float EntryR, EntryDistance;
    float FarExitDistance; // 远区转向点到外边界的半径差
};

// 绘制只读取固定 RKN 步的连续插值，不改变接受的角向状态。
struct SharedAngularState
{
    vec3 N, W;
    vec3 NextN, NextW;
    float H, Gamma, AE2, Norm;
    float PolarIntegral;
    int Index, Count;
};

struct SharedAngularPolynomialState
{
    vec3 C0, C1, C2, C3, C4, C5;
};

// 同一组 Gauss 节点的 Legendre 展开；段内读取不增加求积节点。
struct SharedQuadrature
{
    vec3 C[8];
    int Order;
};

struct SeparatedOrbitPoint
{
    float R;
    float V;
    float Gamma;
};

struct CoordinateIntegralState
{
    float Phase;
    float Time;
    bool  Outgoing;
};

struct SharedRaySample
{
    SeparatedOrbitPoint     Orbit;
    CoordinateIntegralState Readout;
};

struct SharedObservation
{
    SharedAngularState Angular;
    SharedRaySample Last;
    vec3 Prefix;
    vec2 OriginalPrefix;
    float StartGamma, StartPhase, StartTime;
    float Boundary;
    int Crossings;
    bool Inside;
};
// 保留整段计划/球面累计量的原存储作用域，避免极端光线的代码生成差异。
SharedObservation observation;

struct SharedRadialPlanState
{
    NearRayOrbit Orbit;
    float CameraR, NearStartR, ExitR;
    bool FarOnly, Turn, Bounded, FiniteEnd;
    bool RegionReturn;
    bool Stationary;
    float StationaryF;
    float ZeroEnergyPhaseOrigin;
    float ZeroEnergyTimeOrigin;
    int StopTurns;
    float ReturnR, ReturnDirection;
    vec2 Bounds;
    float Direction;
    int Steps;
};
SharedRadialPlanState radialPlan;

struct SharedCursorState
{
    SharedQuadrature Panel;
    vec2 Sum, Compensation;
    vec3 Total;
    float LegStart, LegEnd, Ra, Rb, Za, H, S, Middle, Direction;
    float ReadR, PanelEndR;
    int Stage, Kind, Index, Panels;
    bool LegReady, PanelReady, Rooted, Done, Dense, PendingPiece;
};

struct RayConstants
{
    float Energy, AngularMomentum, Separation, Carter;
};

// 几何轨道量与坐标读出分开；材质接收同一种端点/光路段接口。
struct RayRadialState
{
    float R;
    float V;  // dr/dγ，符号不依赖坐标 chart。
};

struct RayCoordinates
{
    vec4 Position;
    vec4 Covector;
    vec4 Tangent;  // dX/dλ，与 Position 位于同一 chart。
};

struct RaySample
{
    RayRadialState Orbit;
    RayCoordinates Readout;
};

struct RayEndpoint
{
    vec4  Position;
    vec4  Covector;
    bool  Outgoing;
    float Side;
    bool  OnSphere;
};

struct RaySegment
{
    RaySample    Start;
    RaySample    End;
    RayConstants Constants;
    float        AffineStep;
    float        Side;  // r=0 时仍保留所处的空间侧。
    bool         Outgoing;
};

// 沿途状态保留角向向量；近区使用有符号 r 或转向坐标，远区使用 1/r。


// 固定容量属于算法；可变状态由主循环持有并显式传递。
const int RadiusHitCapacity = 15;
const int SparseNodes = 6;
const int SparseCapacity = 3 * SparseNodes;

struct RayPlanningState
{
    bool Request;
    bool PlanReady;
    float ExitPhase;
};

float SingleExitRadialTime; // 当前光线的径向坐标时；网格回放不覆盖它。

struct RadiusQueryState
{
    int TargetCount;
    int HitCount;
    bool Queries;
    bool QueriesReady;
    vec3 Prefix;
    bool Outgoing;
};

// 行程元数据使用具名标量；Kind 保留原浮点编码，避免改变分支比较。
struct SparseRadialMap
{
    float Start, End, Kind, Direction;
};

struct SparseRadialRange
{
    float StartR, EndR, Chart, Crossings;
};

struct SparseRadialNode
{
    float Gamma, Phase, Time;
};

struct SparseGridEvent
{
    float Position, Side;
};

struct SparseRecordState
{
    bool Requested;
    bool Recording;
    bool Ready;
    float Minimum;
    float Maximum;
    int LegCount;
    int CurrentLeg;
    int Crossings;
    int RecordCount;
    int CurrentCount;
    bool Inside;
    bool FarRooted;
    float TailTime;
    float Used, RecordedNodes, Overflow;
};

struct CurveSamplingState
{
    bool NativeChart;
    bool Outgoing;
    float Side;
    SparseRadialMap ActiveMap;
    float TimeOrigin;
    vec3 N0;
    vec3 W0;
    vec3 W1;
    vec3 SampleN;
    float           SampleRadius;
    float Gamma0;
    float Gamma1;
    float SampleStart;
    float SampleEnd;
};

struct SparseGridState
{
    int VisiblePhaseCount;
    int Prepared;
    int Drawn;
    bool Termination;
    float TerminationR;
};

struct SparseStreamState
{
    float Position;
    bool Started;
    bool Pending;
    SharedRaySample Endpoint;
};

// 数组缓存不整块传参，避免优化编译器展开复制时栈溢出。
struct RadiusQueryStorage
{
    float Targets[5];
    vec4 Hits[RadiusHitCapacity]; // 交点消费后复用为 RGBA，保留四分量存储。
    vec3 Values[8];
    float Positions[5];
};

RadiusQueryStorage radiusStorage;

struct SparseRecordStorage
{
    vec4 Maps[4];
    vec4 Ranges[4];
    int Offsets[4];
    int Counts[4];
    vec3 Radial[SparseCapacity];
    float Positions[SparseNodes];
};

SparseRecordStorage recordStorage;

struct SparseCurveStorage
{
    vec3 Coefficients[2 * SparseNodes]; // 两个球面坐标及时间；最大缓存 36 个标量。
};

SparseCurveStorage curveStorage;

struct PhaseCurveState
{
    bool Initialized, Supported;
    float Frequency, B, K, Omega2;
    float MeanDelta, MeanPolar, WOrigin, DeltaOrigin, PolarOrigin;
    vec2 ChiHarmonics, DeltaHarmonics;
    vec3 PolarHarmonics;
    vec4 ChiCorrection, DeltaCorrection, PolarCorrection;
};
struct BakedCurveState
{
    int Mode;
    float B, K;
    vec3 Pole;
};
BakedCurveState bakedCurve;
// 建段专用临时存储；每次建段重新定义，材质采样从不读取。
PhaseCurveState buildModel;
vec4 PhaseDiagnostics;
int DiagnosticAngularSteps;


struct SparseGridStorage
{
    int PhaseCounts[RadiusHitCapacity];
    vec2 Events[RadiusHitCapacity];
};

SparseGridStorage gridStorage;

// 含 Gauss 系数数组的回放游标与记录缓存同生命周期。
SharedCursorState radialCursor;

// 缓存保留已经验证的分量布局；读写边界转换成具名元数据。
// 直接改为结构体数组会改变当前驱动的网格输出，因此不改底层元素类型。
SparseRadialMap LoadSparseMap(int index)
{
    vec4 value = recordStorage.Maps[index];
    return SparseRadialMap(value.x, value.y, value.z, value.w);
}

void StoreSparseMap(int index, SparseRadialMap value)
{
    recordStorage.Maps[index] = vec4(value.Start, value.End, value.Kind, value.Direction);
}

SparseRadialRange LoadSparseRange(int index)
{
    vec4 value = recordStorage.Ranges[index];
    return SparseRadialRange(value.x, value.y, value.z, value.w);
}

void StoreSparseRange(int index, SparseRadialRange value)
{
    recordStorage.Ranges[index] = vec4(value.StartR, value.EndR, value.Chart, value.Crossings);
}

SparseRadialNode LoadSparseAnchor(int index)
{
    vec3 value = recordStorage.Radial[index];
    return SparseRadialNode(value.x, value.y, value.z);
}

void StoreSparseAnchor(int index, SparseRadialNode value)
{
    recordStorage.Radial[index] = vec3(value.Gamma, value.Phase, value.Time);
}

SparseGridEvent LoadSparseEvent(int index)
{
    vec2 value = gridStorage.Events[index];
    return SparseGridEvent(value.x, value.y);
}

void StoreSparseEvent(int index, SparseGridEvent value)
{
    gridStorage.Events[index] = vec2(value.Position, value.Side);
}

// 曲线构建需要提前消费网格交点；网格材质定义在沿途内容部分。
void SparsePrepareGrid(float gamma, int leg, RayObservation rayObservation, inout RadiusQueryState radiusQuery,
                       inout SparseGridState sparseGrid);

// -----------------------------------------------------------------------------
// 高低位运算与初始守恒量
// -----------------------------------------------------------------------------

// 双 float 的高低位只用于初值，后续状态仍为单 float。

// 双 float 加法。
// 输入 a、b 的 (高位,低位)，返回补偿和；
// 只用于降低初值相消误差。
vec2 PairAdd(vec2 a, vec2 b)
{
    precise float s = a.x + b.x;
    precise float v = s - a.x;
    precise float e = (a.x - (s - v)) + (b.x - v);
    e += a.y + b.y;
    precise float t = s + e;
    precise float low = e - (t - s);
    return vec2(t, low);
}

// 双 float 乘法。
// 输入 a、b 的高低位，返回乘积高低位；
// FMA 保留主乘法的舍入余量。
vec2 PairMul(vec2 a, vec2 b)
{
    precise float p = a.x * b.x;
    precise float e = fma(a.x, b.x, -p) + (a.x * b.y + a.y * b.x);
    precise float s = p + e;
    precise float low = e - (s - p);
    return vec2(s, low);
}

// 双 float 除法。
// 输入分子 a、非零分母 b，返回经余数修正的商的高低位。
vec2 PairDiv(vec2 a, vec2 b)
{
    float q = a.x / b.x;
    vec2 residual = PairAdd(a, -PairMul(b, vec2(q, 0.0)));
    return PairAdd(vec2(q, 0.0), vec2((residual.x + residual.y) / b.x, 0.0));
}

// 双 float 平方根。
// 输入非负数 a 的高低位，返回用平方残差修正后的根。
vec2 PairSqrt(vec2 a)
{
    float q = sqrt(a.x);
    if (q == 0.0)
        return vec2(0.0);
    vec2 residual = PairAdd(a, -PairMul(vec2(q, 0.0), vec2(q, 0.0)));
    return PairAdd(vec2(q, 0.0), vec2((residual.x + residual.y) / (2.0 * q), 0.0));
}

// 双 float 三维点积。
// 输入每列为一个分量高低位的 a、b，返回标量点积的高低位。
vec2 PairDot(mat3x2 a, mat3x2 b)
{
    return PairAdd(PairAdd(PairMul(a[0], b[0]), PairMul(a[1], b[1])), PairMul(a[2], b[2]));
}

// 双 float 向量缩放。
// 输入三维高低位矩阵 a 和标量 b，返回逐分量乘积。
mat3x2 PairScale(mat3x2 a, vec2 b)
{
    return mat3x2(PairMul(a[0], b), PairMul(a[1], b), PairMul(a[2], b));
}

// 双 float 三维向量相加。
// 输入高低位矩阵 a、b，返回逐分量的补偿和。
mat3x2 PairVectorAdd(mat3x2 a, mat3x2 b)
{
    return mat3x2(PairAdd(a[0], b[0]), PairAdd(a[1], b[1]), PairAdd(a[2], b[2]));
}

// 判断一段光是否穿过奇环内部盘面。
// 输入两端事件、当前空间侧和 a，返回穿越后的 r 符号；
// 仅检查端点连线。
float GetIntermediateSign(vec4 StartX, vec4 CurrentX, float CurrentSign, float PhysicalSpinA)
{
    if (StartX.y * CurrentX.y < 0.0)
    {
        float t = StartX.y / (StartX.y - CurrentX.y);
        float rho_cross = length(mix(StartX.xz, CurrentX.xz, t));
        if (rho_cross < abs(PhysicalSpinA))
        {
            return -CurrentSign;
        }
    }
    return CurrentSign;
}

// 分离变量后单位球面轨迹的加速度 d²N/dγ²。
// 输入 N、W=dN/dγ 和 a²E²，返回保持球面约束的角向力。


// 由分离状态恢复 KS 几何。
// 输入单位角向 N、保留的有符号 r、a、Q²、系方向，输出 geo；
// 避免从近盘面的笛卡尔坐标重算 r。
void TransportGeometry(vec3 N, float r, float a, float Q2, bool Outgoing, out KerrGeometry geo)
{
    geo.r = r;
    geo.r2 = r * r;
    geo.a2 = a * a;
    float radius = sqrt(geo.r2 + geo.a2);
    float sigma = geo.r2 + geo.a2 * N.y * N.y;
    float chart = Outgoing ? -1.0 : 1.0;
    vec3 l = vec3((chart * r * N.x - a * N.z) / radius, chart * N.y, (chart * r * N.z + a * N.x) / radius);
    geo.l_up = vec4(l, -1.0);
    geo.l_down = vec4(l, 1.0);
    geo.inv_r2_a2 = 1.0 / (geo.r2 + geo.a2);
    geo.inv_den_f = 1.0 / max(1e-20, geo.r2 * sigma);
    geo.num_f = (r - Q2) * geo.r2;
    vec2 fade = TransportFade(r);
    geo.f = (r - Q2) * fade.x / sigma;
    geo.grad_r = vec3(r * radius * N.x, (geo.r2 + geo.a2) * N.y, r * radius * N.z) / sigma;
}

// 极限视界附近，先把 KS 位置转成单精度再求 r 会丢掉相机距视界的偏移。
// 初始半径和 P(1/2) 使用同一个偏移；换域后的光线仍从实际入射位置开始。
float SeparatedStartRadius(float r, float a, float q2, bool camera)
{
    if (camera && abs(iCameraProjection.w) == 3.0 && a * a + q2 == 0.25 && abs(r - 0.5) <= 0.25)
        return 0.5 + iBlackHoleRelativePosRs.w;
    return r;
}

// 从 KS 初值求分离守恒量，局部用双 float 减少极端相机相消。
// 输入 X、P、a、Q²、空间侧和系方向；
// 输出 r、单位角向 N、W、(L,Carter,K) 与 Dr=dr/dλ。
void InitializeSeparatedRay(vec3 X, vec4 P, float af, float qf, float Side, bool Outgoing, out float r, out vec3 N,
                            out vec3 W, out vec3 Constants, out float Dr, RayObservation rayObservation)
{
    if (rayObservation.RayReady)
    {
        r = SeparatedStartRadius(KerrSchildRadius(X, af, Side), af, qf, true);
        N = normalize(SeparatedInputDirection(X, r, af));
        W = rayObservation.RayW - dot(N, rayObservation.RayW) * N;
        vec3 J = cross(N, W);
        float carter = dot(J.xz, J.xz) - af * af * P.w * P.w * N.y * N.y;
        Constants = vec3(J.y, carter, carter + (J.y + af * P.w) * (J.y + af * P.w));
        Dr = rayObservation.RayDr;
        return;
    }
    vec2 one = vec2(1.0, 0.0), two = vec2(2.0, 0.0);
    vec2 a = vec2(af, 0.0), q = vec2(qf, 0.0), energy = vec2(-P.w, 0.0);
    mat3x2 x = mat3x2(vec2(X.x, 0.0), vec2(X.y, 0.0), vec2(X.z, 0.0));
    mat3x2 p = mat3x2(vec2(P.x, 0.0), vec2(P.y, 0.0), vec2(P.z, 0.0));
    vec2 a2 = PairMul(a, a), y2 = PairMul(x[1], x[1]);
    vec2 b = PairAdd(PairDot(x, x), -a2);
    vec2 det = PairSqrt(PairAdd(PairMul(b, b), PairMul(vec2(4.0, 0.0), PairMul(a2, y2))));

    // 按 b 的符号选等价根式，避免近盘面时 b+sqrt(b²+4a²y²) 相消。
    vec2 r2 = b.x >= 0.0 ? PairMul(vec2(0.5, 0.0), PairAdd(b, det))
                         : PairDiv(PairMul(two, PairMul(a2, y2)), PairAdd(det, -b));
    vec2 rd = PairSqrt(r2) * Side;
    vec2 chart = vec2(Outgoing ? -1.0 : 1.0, 0.0);
    vec2 radius2 = PairAdd(r2, a2), radius = PairSqrt(radius2);
    vec2 cosine = rd.x == 0.0
                      ? vec2(SeparatedInputDirection(X, rd.x, af).y, 0.0)
                      : PairDiv(x[1], rd);
    mat3x2 n = mat3x2(PairDiv(x[0], radius), cosine, PairDiv(x[2], radius));
    vec2 sigma = PairAdd(r2, PairMul(a2, PairMul(n[1], n[1])));
    vec2 f = PairMul(PairDiv(PairAdd(rd, -q), sigma), vec2(TransportFade(rd.x).x, 0.0));
    vec2 cr = PairMul(chart, rd);
    mat3x2 l =
        mat3x2(PairDiv(PairAdd(PairMul(cr, x[0]), -PairMul(a, x[2])), radius2), PairMul(chart, cosine),
               PairDiv(PairAdd(PairMul(cr, x[2]), PairMul(a, x[0])), radius2));

    // 先把初始动量投到类光约束；f<0 时先平移椭球中心，再缩放，避免选错二次根。
    if (f.x < 0.0)
    {
        vec2 oneF = PairAdd(one, -f);
        mat3x2 center = PairScale(l, PairDiv(PairMul(f, energy), oneF));
        mat3x2 v = PairVectorAdd(p, -center);
        vec2 lv = PairDot(l, v);
        vec2 norm = PairAdd(PairDot(v, v), -PairMul(f, PairMul(lv, lv)));
        vec2 scale = PairDiv(energy * sign(energy.x), PairSqrt(PairMul(oneF, norm)));
        p = PairVectorAdd(center, PairScale(v, scale));
    }
    else
    {
        vec2 lp = PairDot(l, p), p2 = PairDot(p, p), lpe = PairAdd(lp, energy);
        vec2 h = PairAdd(PairAdd(p2, -PairMul(energy, energy)), -PairMul(f, PairMul(lpe, lpe)));
        if (f.x > 1.0)
        {
            // 能层内固定 E 时，沿 p 缩放可能选到接近零动量的另一根。
            // 改沿 ∂H/∂p = k 的空间分量修正，E 穿过零时仍保留原来的光线方向。
            mat3x2 normal = PairVectorAdd(p, -PairScale(l, PairMul(f, lpe)));
            vec2 norm = PairDot(normal, normal), ln = PairDot(l, normal);
            vec2 coefficient = PairAdd(norm, -PairMul(f, PairMul(ln, ln)));
            vec2 derivative = PairMul(two, norm);
            vec2 disc = PairAdd(PairMul(derivative, derivative), -PairMul(vec2(4.0, 0.0), PairMul(coefficient, h)));
            if (disc.x >= 0.0 && derivative.x != 0.0)
            {
                vec2 denominator = PairAdd(derivative, PairSqrt(disc) * sign(derivative.x));
                p = PairVectorAdd(p, PairScale(normal, -PairDiv(PairMul(two, h), denominator)));
            }
        }
        else
        {
            vec2 derivative = PairMul(two, PairAdd(p2, -PairMul(f, PairMul(lp, lpe))));
            vec2 coefficient = PairAdd(p2, -PairMul(f, PairMul(lp, lp)));
            vec2 disc = PairAdd(PairMul(derivative, derivative), -PairMul(vec2(4.0, 0.0), PairMul(coefficient, h)));
            if (disc.x >= 0.0 && derivative.x != 0.0)
            {
                vec2 denominator = PairAdd(derivative, PairSqrt(disc) * sign(derivative.x));
                p = PairScale(p, PairAdd(one, -PairDiv(PairMul(two, h), denominator)));
            }
        }
    }

    // 扣除法向分量后，W 位于单位球面的切平面；J=N×W 给出轴向角动量。
    mat3x2 w = mat3x2(PairMul(p[0], radius), PairMul(p[1], rd), PairMul(p[2], radius));
    w = PairVectorAdd(w, -PairScale(n, PairDot(n, w)));
    mat3x2 j =
        mat3x2(PairAdd(PairMul(n[1], w[2]), -PairMul(n[2], w[1])), PairAdd(PairMul(n[2], w[0]), -PairMul(n[0], w[2])),
               PairAdd(PairMul(n[0], w[1]), -PairMul(n[1], w[0])));

    // Carter=Jx²+Jz²−a²E²Ny²，K=Carter+(L−aE)²。
    vec2 carter = PairAdd(PairAdd(PairMul(j[0], j[0]), PairMul(j[2], j[2])),
                          -PairMul(PairMul(a2, PairMul(energy, energy)), PairMul(n[1], n[1])));
    vec2 shiftedL = PairAdd(j[1], -PairMul(a, energy));
    vec2 k = PairAdd(carter, PairMul(shiftedL, shiftedL));
    mat3x2 up = PairVectorAdd(p, -PairScale(l, PairMul(f, PairAdd(PairDot(l, p), energy))));
    mat3x2 gradient =
        mat3x2(PairDiv(PairMul(rd, x[0]), radius2), cosine, PairDiv(PairMul(rd, x[2]), radius2));
    gradient = PairScale(gradient, PairDiv(radius2, sigma));

    // 只在初值计算保留高低位；返回后的整条光路仍使用单精度。
    r = rd.x;
    N = vec3(n[0].x, n[1].x, n[2].x);
    W = vec3(w[0].x, w[1].x, w[2].x);
    Constants = vec3(j[1].x, carter.x, k.x);
    Dr = PairDot(gradient, up).x;
}

// -----------------------------------------------------------------------------
// 径向势、转向参数与节点密度
// -----------------------------------------------------------------------------

// P(r)=(r²+a²)E−aL。极限 KN 视界附近，单精度的 E、L 相减会丢掉 P(1/2)。
// 相机已独立给出 v=Σ dr/dλ。由 v²=P²−ΔK 求 |P|，用 P=Δ l^μ p_μ−s v 判定符号。
// Δ=(r−1/2)²，s 在内流图为 +1，在外流图为 −1。
float RadialHalfP(NearRayOrbit o, float r, float v, float principal, bool outgoing, bool camera)
{
    float u = r - 0.5;
    if (!camera || o.a * o.a + o.Q2 != 0.25 || abs(u) > 0.25)
        return fma(o.a, fma(o.a, o.E, -o.L), 0.25 * o.E);

    if (abs(iCameraProjection.w) == 3.0)
        u = iBlackHoleRelativePosRs.w;
    float p = fma(u * u, principal, outgoing ? v : -v);
    float magnitude = sqrt(fma(u * u, max(0.0, o.K), v * v));
    return fma(-o.E * u, 1.0 + u, p < 0.0 ? -magnitude : magnitude);
}

float NearRayPotential(float r, NearRayOrbit o, RayPlanningState planning)
{
    float u = r - 0.5;
    if (abs(u) > 0.25 || abs(o.a * o.a + o.Q2 - 0.25) > 0.005)
    {
        float value = fma(fma(fma(o.E * o.E, r * r, o.B), r, o.K), r, o.C);
        float scale = o.E * o.E * r * r * r * r + abs(o.B) * r * r + abs(o.K * r) + abs(o.C);
        float derivative = fma(4.0 * o.E * o.E * r * r + 2.0 * o.B, r, o.K);
        if (abs(value) > 8e-6 * scale || abs(derivative) * max(abs(r), 1e-3) > 0.01 * scale)
            return value;
        // 临界势垒的符号不能由已舍入的四次式系数决定。
        vec2 rr = PairMul(vec2(r, 0), vec2(r, 0));
        vec2 aa = PairMul(vec2(o.a, 0), vec2(o.a, 0));
        vec2 radialP = PairAdd(PairMul(vec2(o.E, 0), PairAdd(rr, aa)), -PairMul(vec2(o.a, 0), vec2(o.L, 0)));
        vec2 delta = PairAdd(PairAdd(rr, aa), PairAdd(vec2(o.Q2, 0), vec2(-r, 0)));
        return PairAdd(PairMul(radialP, radialP), -PairMul(delta, vec2(o.K, 0))).x;
    }
    float p = fma(o.E * u, 1.0 + u, o.HalfP);
    float delta = fma(u, u, fma(o.a, o.a, o.Q2 - 0.25));
    return fma(-delta, o.K, p * p);
}

// 径向淡出后的可分离势。
// 输入 r、o，返回 (R,dR/dr)；
// 包含 f 的导数，保证势与运动方程一致。
vec2 FarRadialPotential(float r, NearRayOrbit o)
{
    vec2 fade = TransportFade(r);

    // μ=(r−Q²)f，Δ=r²+a²−μ；R=P²−ΔK，展开后避免相减两个四次大项。
    float mass = (r - o.Q2) * fade.x;

    // μ′=f+(r−Q²)f′，不能只给未淡出的力乘 f。
    float slope = fade.x + (r - o.Q2) * fade.y;
    return vec2(fma(fma(o.E * o.E, r * r, o.B), r * r, o.C + o.Q2 * o.K + o.K * mass),
                fma(4.0 * o.E * o.E * r * r + 2.0 * o.B, r, o.K * slope));
}

// Δ 倒数的原函数。
// 输入 r 和轨道 o，返回 ∫dr/Δ；
// 实根、重根、无实根分别使用对数、有理式、反正切。
// 临界势垒处用双 float 判符号，避免约 1e8 的两项相减淹没窄禁区。
float FarBoundPotential(float r, NearRayOrbit o, float boundary)
{
    float value = FarRadialPotential(r, o).x;
    float scale = o.E * o.E * r * r * r * r + abs(o.B) * r * r + abs(o.K) * (abs(r) + abs(o.Q2));
    if (abs(value) > 8e-6 * scale)
        return value;

    vec2 width = PairAdd(vec2(boundary, 0.0), vec2(-100.0, 0.0));
    vec2 u = PairDiv(PairAdd(vec2(abs(r), 0.0), vec2(-100.0, 0.0)), width);
    vec2 v = PairDiv(PairAdd(vec2(boundary, 0.0), vec2(-abs(r), 0.0)), width);
    vec2 v2 = PairMul(v, v);
    vec2 tail = PairAdd(vec2(1.0, 0.0), PairMul(u, u));
    tail = PairAdd(vec2(1.0, 0.0), PairMul(PairMul(vec2(3.0, 0.0), u), tail));
    vec2 fade = PairMul(PairMul(v2, v), tail);
    vec2 rr = PairAdd(PairMul(vec2(r, 0.0), vec2(r, 0.0)), PairMul(vec2(o.a, 0.0), vec2(o.a, 0.0)));
    vec2 p = PairAdd(PairMul(vec2(o.E, 0.0), rr), -PairMul(vec2(o.a, 0.0), vec2(o.L, 0.0)));
    vec2 delta = PairAdd(rr, -PairMul(PairAdd(vec2(r, 0.0), vec2(-o.Q2, 0.0)), fade));
    return PairAdd(PairMul(p, p), -PairMul(delta, vec2(o.K, 0.0))).x;
}

// 淡出可能产生严格 KN 四次式中不存在的势垒；按实际淡出势补齐远区根。
// 先找驻点再括根，窄禁区不依赖采样节点恰好落入 R<0 的区域。
void ExtendFarBounds(float cameraR, NearRayOrbit o, float boundary, inout float lower, inout float upper)
{
    float angularConstant = abs(o.C + o.Q2 * o.K);
    float bound = abs(o.B) * 10000.0 + angularConstant + abs(o.K) * (100.0 + abs(o.Q2));
    if (o.E * o.E * 100000000.0 > bound)
        return; // 对所有 |r|>=100 的保守正势下界。

    for (int sideIndex = 0; sideIndex < 2; sideIndex++)
    {
        float side = sideIndex == 0 ? -1.0 : 1.0;
        float previous = 100.0;
        float lastStationary = previous;
        float previousSlope = side * FarRadialPotential(side * previous, o).y;
        for (int cell = 1; cell <= 64; cell++)
        {
            float radius = mix(100.0, boundary, float(cell) / 64.0);
            float slope = side * FarRadialPotential(side * radius, o).y;
            bool bracket = (slope < 0.0) != (previousSlope < 0.0);
            float stationary = radius;
            if (bracket)
            {
                float lo = previous, hi = radius;
                for (int j = 0; j < 26; j++)
                {
                    float mid = 0.5 * (lo + hi);
                    float value = side * FarRadialPotential(side * mid, o).y;
                    if ((value < 0.0) == (previousSlope < 0.0))
                        lo = mid;
                    else
                        hi = mid;
                }
                stationary = 0.5 * (lo + hi);
            }
            if (bracket || cell == 64)
            {
                // 最后一个格内若含驻点，还须检查驻点到边界的尾段。
                for (int piece = 0; piece < (bracket && cell == 64 ? 2 : 1); piece++)
                {
                    float end = piece == 0 ? stationary : radius;
                    float lo = lastStationary, hi = end;
                    float left = FarBoundPotential(side * lo, o, boundary);
                    float right = FarBoundPotential(side * hi, o, boundary);
                    if ((left < 0.0) != (right < 0.0))
                    {
                        for (int j = 0; j < 28; j++)
                        {
                            float mid = 0.5 * (lo + hi);
                            float value = FarBoundPotential(side * mid, o, boundary);
                            if ((value < 0.0) == (left < 0.0))
                                lo = mid;
                            else
                                hi = mid;
                        }
                        float root = side * 0.5 * (lo + hi);
                        if (root <= cameraR)
                            lower = max(lower, root);
                        if (root >= cameraR)
                            upper = min(upper, root);
                    }
                    lastStationary = end;
                }
            }
            previous = radius;
            previousSlope = slope;
        }
    }
}

// E=P(r)=0 的视界转向光：换系的发散项先解析抵消，读出只保存有限积分常数。
bool HasZeroEnergyReadout(NearRayOrbit o)
{
    vec2 horizons = KerrHorizonRadii(o.a, o.Q2);
    return o.E == 0.0 && o.a * o.L == 0.0 && o.K > 0.0 && horizons.x <= 100.0 && horizons.y >= -100.0;
}

// ∫dr/Δ 的方位角与时间原函数。裸奇环下两者的积分常数不同。
float NearRayPrimitive(float r, NearRayOrbit o)
{
    float d = 0.25 - (o.a * o.a + o.Q2);
    if (d > 0.0)
    {
        float h = sqrt(d);
        float rp = 0.5 + h;
        float rm = (o.a * o.a + o.Q2) / rp;
        if (o.HasRoot && r == o.Root && o.HorizonOffset >= 0.0)
            return log((2.0 * h + o.HorizonOffset) / o.HorizonOffset) / (2.0 * h);
        float x = r - 0.5;
        if (h < 0.1 * abs(x))
        {
            float u2 = d / (x * x);
            return -(1.0 + u2 * (1.0 / 3.0 + u2 * (0.2 + u2 / 7.0))) / x;
        }
        return log(abs((r - rp) / (r - rm))) / (2.0 * h);
    }
    if (d < 0.0)
    {
        float h = sqrt(NakedKerrGapSquared(0.5, o.a, o.Q2));
        return NakedKerrPhaseIntegral(r - 0.5, h);
    }
    float offset = r - 0.5;
    if (o.HasRoot && r == o.Root && o.K > 0.0)
        offset = (4.0 * o.E * o.Root * o.RootP - o.RootDerivative) / (2.0 * o.K);
    return -1.0 / offset;
}

// 同一坐标片中直接求反正切之差，避免接近极端时在 r < M 一侧相减两个大角。
float NearRayPhaseChange(float ra, float rb, float startChart, NearRayOrbit o)
{
    if (o.a * o.a + o.Q2 > 0.25 && startChart > 0.0)
    {
        float k2 = NakedKerrGapSquared(0.5, o.a, o.Q2);
        float k = sqrt(k2);
        return atan(k * (rb - ra), fma(ra - 0.5, rb - 0.5, k2)) / k;
    }
    return NearRayPrimitive(rb, o) - startChart * NearRayPrimitive(ra, o);
}

// 找出包含当前位置的径向允许区间。
// 输入 r、Boundary 和轨道 o，更新转向信息，输出 Lower、Upper；
// 供逃逸/束缚分类使用。
// Δ=(r-1/2)² 时 R 分解为两个二次式；窄根对不能靠四次式驻点采样判别。
// 使用 u=r-1/2 保留视界附近小位移，q-form 避免二次公式相消。
void ExtremalFactorRoots(NearRayOrbit o, float factor, out vec2 offsets)
{
    float h = o.HalfP;
    float b = o.E + factor * sqrt(max(0.0, o.K));
    float d = fma(b, b, -4.0 * o.E * h);
    offsets = vec2(1e30);
    if (d < 0.0)
        return;
    if (o.E == 0.0)
    {
        if (b != 0.0)
            offsets.x = -h / b;
        return;
    }
    float q = -0.5 * (b + (b >= 0.0 ? 1.0 : -1.0) * sqrt(d));
    if (q == 0.0)
        offsets = vec2(0.0);
    else
        offsets = vec2(q / o.E, h / q);
}

void ExtremalBounds(float r, NearRayOrbit o, float boundary, out float lower, out float upper)
{
    lower = -1e30;
    upper = 1e30;
    for (int factor = 0; factor < 2; factor++)
    {
        vec2 offsets;
        ExtremalFactorRoots(o, factor == 0 ? -1.0 : 1.0, offsets);
        for (int j = 0; j < 2; j++)
        {
            float root = 0.5 + offsets[j];
            if (abs(root) > boundary)
                continue;
            // 转向点和起点可能舍入到同一个半径。R′ 的符号给出允许侧，
            // 一个单根只能作为其中一个端点，不能同时截断两侧。
            float slope = 0.0;
            if (root == r)
            {
                float u = offsets[j];
                float p = fma(o.E * u, 1.0 + u, o.HalfP);
                slope = fma(4.0 * o.E * root, p, -2.0 * u * o.K);
            }
            if (root < r || (root == r && slope >= 0.0))
                lower = max(lower, root);
            if (root > r || (root == r && slope <= 0.0))
                upper = min(upper, root);
        }
    }
}

// 根半径可以舍入到视界；P(root) 和 R'(root) 仍从未丢失的小位移求出。
void ExtremalRootState(inout NearRayOrbit o)
{
    float h = o.HalfP;
    float best = 1e30;
    for (int factor = 0; factor < 2; factor++)
    {
        vec2 offsets;
        ExtremalFactorRoots(o, factor == 0 ? -1.0 : 1.0, offsets);
        for (int j = 0; j < 2; j++)
        {
            float u = offsets[j], r = 0.5 + u;
            float p = fma(o.E * u, 1.0 + u, h);
            float derivative = fma(4.0 * o.E * r, p, -2.0 * u * o.K);
            float distance = abs(r - o.Root);
            if (distance < best && o.Side * derivative >= 0.0)
            {
                best = distance;
                o.RootP = p;
                o.RootDerivative = derivative;
            }
        }
    }
}

void NearRayRootBounds(float r, inout NearRayOrbit o, float Boundary, out float Lower, out float Upper,
                       RayPlanningState planning)
{
    if (1.0 - 4.0 * (o.a * o.a + o.Q2) == 0.0)
    {
        o.BoundedInterval = false;
        o.Bottleneck = 0.5;
        o.Width = 1e30;
        ExtremalBounds(r, o, Boundary, Lower, Upper);
        return;
    }
    float energy2 = o.E * o.E;
    float p = energy2 > 0.0 ? o.B / (2.0 * energy2) : 0.0;
    float q = energy2 > 0.0 ? o.K / (4.0 * energy2) : 0.0;
    float disc = 0.25 * q * q + p * p * p / 27.0;
    float points[5];
    int count = 2;
    points[0] = -Boundary;
    points[1] = Boundary;
    o.BoundedInterval = false;
    if (o.B != 0.0 && abs(o.E) * Boundary < 0.01 * sqrt(abs(o.B)))
    {
        // 零能极限的径向势为二次式；在当前范围内直接求唯一驻点。
        float stationary = -o.K / (2.0 * o.B);
        for (int i = 0; i < 3; i++)
        {
            float derivative =
                fma(4.0 * o.E * o.E * stationary * stationary, stationary, fma(2.0 * o.B, stationary, o.K));
            stationary -= derivative / (12.0 * o.E * o.E * stationary * stationary + 2.0 * o.B);
        }
        if (abs(stationary) < Boundary)
        {
            points[1] = stationary;
            points[2] = Boundary;
            count = 3;
        }
    }
    else if (disc >= 0.0)
    {
        float u = -pow(0.5 * q + sqrt(disc), 1.0 / 3.0);
        float stationary = u == 0.0 ? 0.0 : u - p / (3.0 * u);
        if (abs(stationary) < Boundary)
        {
            points[1] = stationary;
            points[2] = Boundary;
            count = 3;
        }
    }
    else
    {
        float scale = 2.0 * sqrt(-p / 3.0);
        float angle = acos(clamp(3.0 * q / (p * scale), -1.0, 1.0)) / 3.0;
        vec3 extrema = scale * cos(vec3(angle + 2.0943951024, angle - 2.0943951024, angle));
        vec2 minima = clamp(extrema.xz, vec2(-min(Boundary, 100.0)), vec2(min(Boundary, 100.0)));
        if (r > minima.x && r < minima.y)
        {
            vec2 r2 = minima * minima;
            vec2 scale = o.E * o.E * r2 * r2 + abs(o.B) * r2 + o.K * abs(minima) + abs(o.C);
            vec2 values = vec2(NearRayPotential(minima.x, o, planning), NearRayPotential(minima.y, o, planning));
            o.BoundedInterval = all(lessThan(values, -8e-6 * scale)) && NearRayPotential(extrema.y, o, planning) > 0.0;
        }
        count = 1;
        for (int i = 0; i < 3; i++)
            if (abs(extrema[i]) < Boundary)
                points[count++] = extrema[i];
        points[count++] = Boundary;
    }
    Lower = -1e30;
    Upper = 1e30;
    o.Bottleneck = 0.0;
    o.Width = 1e30;
    for (int i = 1; i < count - 1; i++)
    {
        float v = NearRayPotential(points[i], o, planning);
        if (v < o.Width)
        {
            o.Width = v;
            o.Bottleneck = points[i];
        }
    }
    for (int i = count - 2; i >= 0; i--)
    {
        float lo = points[i], hi = points[i + 1];
        float flo = NearRayPotential(lo, o, planning), fhi = NearRayPotential(hi, o, planning);
        if (flo * fhi > 0.0)
            continue;
        for (int j = 0; j < 28; j++)
        {
            float mid = 0.5 * (lo + hi);
            float fm = NearRayPotential(mid, o, planning);
            if (fm == 0.0)
            {
                lo = mid;
                hi = mid;
                break;
            }
            if ((fm > 0.0) == (flo > 0.0))
            {
                lo = mid;
                flo = fm;
            }
            else
                hi = mid;
        }
        float root = 0.5 * (lo + hi);
        for (int j = 0; j < 2; j++)
        {
            float derivative = fma(4.0 * o.E * o.E * root * root + 2.0 * o.B, root, o.K);
            if (derivative != 0.0)
                root = clamp(root - NearRayPotential(root, o, planning) / derivative, lo, hi);
        }
        if (o.C == 0.0 && points[i] <= 0.0 && points[i + 1] >= 0.0)
            root = 0.0;
        float slope = fma(4.0 * o.E * o.E * root * root + 2.0 * o.B, root, o.K);
        float errorBound = 8e-6 * (o.E * o.E * r * r * r * r + abs(o.B) * r * r + abs(o.K * r) + abs(o.C));
        bool atRoot = abs(NearRayPotential(r, o, planning)) <= errorBound &&
                      abs(root - r) <= min(0.001 * max(abs(r), 1e-3), errorBound / max(abs(slope), 1e-30));
        // 舍入到转向点禁区一侧时，按根的斜率保留整个允许区间。
        if (atRoot && slope != 0.0)
        {
            if (slope < 0.0)
            {
                Upper = root;
                continue;
            }
            Lower = root;
            break;
        }
        if (root >= r)
            Upper = min(Upper, root);
        if (root <= r)
        {
            Lower = root;
            break;
        }
    }
}

// 将 BL r 映射为近区正则求积变量。
// 输入 r、o，返回转向支的 asinh 参数或无转向支的 atan 参数。
float NearRayParameter(float r, NearRayOrbit o)
{
    if (!o.HasRoot)
        return atan(r / o.Scale);
    float u = sqrt(max(0.0, o.Side * (r - o.Root) / o.Scale));
    return log(u + sqrt(1.0 + u * u));
}

// 径向 atan 映射的逆变换；角度限定在 [-pi/2, pi/2]。

// 求径向 tan 映射所需的正弦余弦。
// 输入 angle，返回 (sin,cos) 的多项式近似，避免小角下原生运算的累计偏差。
vec2 TransportRadialSinCos(float angle)
{
    float x = abs(angle);
    bool complement = x > 0.7853981633974483;
    if (complement)
        x = (1.5707963705062866 - x) - 4.3711390001862428e-8;
    float z = x * x;
    float s = fma(z, -1.0 / 39916800.0, 1.0 / 362880.0);
    s = fma(z, s, -1.0 / 5040.0);
    s = fma(z, s, 1.0 / 120.0);
    s = fma(z, s, -1.0 / 6.0);
    s = x * fma(z, s, 1.0);
    float c = fma(z, 1.0 / 479001600.0, -1.0 / 3628800.0);
    c = fma(z, c, 1.0 / 40320.0);
    c = fma(z, c, -1.0 / 720.0);
    c = fma(z, c, 1.0 / 24.0);
    c = fma(z, c, -0.5);
    c = fma(z, c, 1.0);
    return complement ? vec2(sign(angle) * c, s) : vec2(sign(angle) * s, c);
}

// 仅扣除比 sinh 径向变量尺度更窄的根部峰；已展开的峰直接求积，避免大余项相消。
bool NearRootNeedsResidue(NearRayOrbit o, float s)
{
    return o.HasRoot && o.a != 0.0 && s * o.RootP > 0.0 &&
           o.RootP * o.RootP < 0.0625 * o.Side * o.RootDerivative * o.Scale;
}

// 近区正则径向被积函数。
// 输入参数 t、分支符号 s 和 o，返回 (Mino 时长,径向相位) 密度；
// 可解析奇性单独扣除。
vec2 NearRayIntegrand(float t, float s, NearRayOrbit o, RayPlanningState planning)
{
    float r, speed, weight;
    if (o.HasRoot)
    {
        float sh = sinh(t), ch = cosh(t);
        float x = o.Scale * sh * sh;
        r = o.Root + o.Side * x;
        float rt = o.Root;
        // 用到转向点的距离计算 R/(r-rt)，保留径向势的零因子。
        float g0 = o.RootDerivative;
        float g =
            o.Side * g0 + x * (6.0 * o.E * o.E * rt * rt + o.B + x * (4.0 * o.Side * o.E * o.E * rt + o.E * o.E * x));
        if (x > 0.001 * max(abs(rt), 1e-3) && abs(g) < 8e-6 * (abs(g0) + abs(x * o.B)))
            g = NearRayPotential(r, o, planning) / x;
        speed = sqrt(x * g);
        weight = 2.0 * sqrt(o.Scale) * ch / sqrt(g);
        float p0 = o.RootP;
        if (NearRootNeedsResidue(o, s))
        {
            float gRoot = o.Side * g0;
            float dg = x * (6.0 * o.E * o.E * rt * rt + o.B + x * (4.0 * o.Side * o.E * o.E * rt + o.E * o.E * x));
            float u = sqrt(x), v = 0.5 * sqrt(g), v0 = 0.5 * sqrt(gRoot);
            float dv = 0.25 * dg / (v + v0);
            float dp = o.E * x * (2.0 * o.Side * rt + x);
            float denom = p0 + dp + s * 2.0 * u * v;
            float denom0 = p0 + s * 2.0 * u * v0;
            float residue = o.K * (-dv * p0 - v * dp - s * 0.5 * u * dg) / (v * denom * v0 * denom0);
            return vec2(weight, o.a * sqrt(o.Scale) * ch * residue);
        }
    }
    else
    {
        vec2 sc = TransportRadialSinCos(t);
        float cs = sc.y;
        r = o.Scale * sc.x / sc.y;
        speed = sqrt(NearRayPotential(r, o, planning));
        weight = o.Scale / (cs * cs * speed);
    }
    float P = o.HasRoot ? o.RootP + o.E * (r - o.Root) * (r + o.Root) : o.E * (r * r + o.a * o.a) - o.a * o.L;
    return weight * vec2(1.0, o.a == 0.0 ? 0.0 : o.a * o.K / (P + s * speed));
}

// 同一个正则节点附带径向时间；不重新计算径向势或求积节点。
float RadiusTimeDensity(float r, float speed, float s, vec2 value, NearRayOrbit o)
{
    float p = o.HasRoot ? o.RootP + o.E * (r - o.Root) * (r + o.Root) : o.E * (r * r + o.a * o.a) - o.a * o.L;
    float F = o.K / (p + s * speed);
    if (NearRootNeedsResidue(o, s))
    {
        return value.x * ((r - o.Root) * (r + o.Root) * F + o.a * o.L - o.a * o.a * o.E) +
               (o.Root * o.Root + o.a * o.a) / o.a * value.y;
    }
    return value.x * ((r * r + o.a * o.a) * F + o.a * o.L - o.a * o.a * o.E);
}

// 查询版附带时间密度，纯光路保留原来的求积热循环。
vec2 RadiusNearIntegrand(float t, float s, NearRayOrbit o, out float timeDensity, RayPlanningState planning,
                         SparseRecordState recording)
{
    timeDensity = 0.0;
    float r, speed, weight;
    if (o.HasRoot)
    {
        float sh = sinh(t), ch = cosh(t);
        float x = o.Scale * sh * sh;
        r = o.Root + o.Side * x;
        float rt = o.Root;
        // 用到转向点的距离计算 R/(r-rt)，保留径向势的零因子。
        float g0 = o.RootDerivative;
        float g =
            o.Side * g0 + x * (6.0 * o.E * o.E * rt * rt + o.B + x * (4.0 * o.Side * o.E * o.E * rt + o.E * o.E * x));
        if (x > 0.001 * max(abs(rt), 1e-3) && abs(g) < 8e-6 * (abs(g0) + abs(x * o.B)))
            g = NearRayPotential(r, o, planning) / x;
        speed = sqrt(x * g);
        weight = 2.0 * sqrt(o.Scale) * ch / sqrt(g);
        float p0 = o.RootP;
        if (NearRootNeedsResidue(o, s))
        {
            float gRoot = o.Side * g0;
            float dg = x * (6.0 * o.E * o.E * rt * rt + o.B + x * (4.0 * o.Side * o.E * o.E * rt + o.E * o.E * x));
            float u = sqrt(x), v = 0.5 * sqrt(g), v0 = 0.5 * sqrt(gRoot);
            float dv = 0.25 * dg / (v + v0);
            float dp = o.E * x * (2.0 * o.Side * rt + x);
            float denom = p0 + dp + s * 2.0 * u * v;
            float denom0 = p0 + s * 2.0 * u * v0;
            float residue = o.K * (-dv * p0 - v * dp - s * 0.5 * u * dg) / (v * denom * v0 * denom0);
            vec2 value = vec2(weight, o.a * sqrt(o.Scale) * ch * residue);
            if (o.a != 0.0 || recording.Recording || SingleFullEvent)
                timeDensity = RadiusTimeDensity(r, speed, s, value, o);
            return value;
        }
    }
    else
    {
        vec2 sc = TransportRadialSinCos(t);
        float cs = sc.y;
        r = o.Scale * sc.x / sc.y;
        speed = sqrt(NearRayPotential(r, o, planning));
        weight = o.Scale / (cs * cs * speed);
    }
    float P = o.HasRoot ? o.RootP + o.E * (r - o.Root) * (r + o.Root) : o.E * (r * r + o.a * o.a) - o.a * o.L;
    vec2 value = weight * vec2(1.0, o.a == 0.0 ? 0.0 : o.a * o.K / (P + s * speed));
    if (o.a != 0.0 || recording.Recording || SingleFullEvent)
        timeDensity = RadiusTimeDensity(r, speed, s, value, o);
    return value;
}

// 反求面板中的 Mino 时刻。
// 输入 q 和目标 gamma，返回对应面板坐标；
// 由部分积分及其导数迭代求解。

// 径向节点沿用整段求积的映射、权重和正则化；附带径向时间。

// 从近区正则参数恢复径向状态。
// 输入 z、o，返回 (r,√R,瓶颈变量替换的 Jacobian)。
vec3 SharedNearRadius(float z, NearRayOrbit o, RayPlanningState planning)
{
    float t = o.Width > 0.0 ? o.Bottleneck + o.Width * sinh(z) : z;
    float jacobian = o.Width > 0.0 ? o.Width * cosh(z) : 1.0;
    float r, speed;
    if (o.HasRoot)
    {
        float sh = sinh(t), x = o.Scale * sh * sh;
        r = o.Root + o.Side * x;
        float g = o.Side * o.RootDerivative + x * (6.0 * o.E * o.E * o.Root * o.Root + o.B +
                                                   x * (4.0 * o.Side * o.E * o.E * o.Root + o.E * o.E * x));
        if (x > 0.001 * max(abs(o.Root), 1e-3) &&
            abs(g) < 8e-6 * (abs(o.RootDerivative) + abs(x * o.B)))
            g = NearRayPotential(r, o, planning) / x;
        speed = sqrt(max(0.0, x * g));
    }
    else
    {
        vec2 sc = TransportRadialSinCos(t);
        r = o.Scale * sc.x / sc.y;
        speed = sqrt(max(0.0, NearRayPotential(r, o, planning)));
    }
    return vec3(r, speed, jacobian);
}

// 沿途读出的近区三项被积函数。
// 输入 z、分支 s、o，返回 Mino、正则相位与径向时间密度。
vec3 SharedNearNode(float z, float s, NearRayOrbit o, RayPlanningState planning)
{
    float t = o.Width > 0.0 ? o.Bottleneck + o.Width * sinh(z) : z;
    vec3 radial = SharedNearRadius(z, o, planning);
    vec2 original = radial.z * NearRayIntegrand(t, s, o, planning);
    float r = radial.x, R2 = r * r + o.a * o.a;
    float p = o.HasRoot ? o.RootP + o.E * (r - o.Root) * (r + o.Root) : o.E * R2 - o.a * o.L;
    float F = o.K / (p + s * radial.y);

    // 径向时间与球面的 a²E∫Ny²dγ 分开累计，最后恢复完整坐标时。
    float time = original.x * (R2 * F + o.a * o.L - o.a * o.a * o.E);
    if (NearRootNeedsResidue(o, s))
    {
        float rootR2 = o.Root * o.Root + o.a * o.a;
        time = original.x * ((r - o.Root) * (r + o.Root) * F + o.a * o.L - o.a * o.a * o.E) + rootR2 / o.a * original.y;
    }
    return vec3(original, time);
}

// 补回近转向点被解析扣除的对数项。
// 输入起点 ra、到根的 distance、分支 s 和 o，返回解析积分修正。
float SharedNearResidue(float ra, float distance, float s, NearRayOrbit o)
{
    if (!NearRootNeedsResidue(o, s))
        return 0.0;
    float g0 = o.Side * o.RootDerivative;
    float ua = sqrt(o.EntryDistance >= 0.0 && ra == o.EntryR ? o.EntryDistance : max(0.0, o.Side * (ra - o.Root)));
    float ub = sqrt(max(0.0, distance));
    float logarithm = abs(log((abs(o.RootP) + ub * sqrt(g0)) / (abs(o.RootP) + ua * sqrt(g0))));
    return -2.0 * o.K / (s * g0) * logarithm;
}

// 合成一段近区 KS 方位相位。
// 输入端点、gamma、正则积分、分支/方向、到根距离及 o，返回含解析余项与坐标旋转的总相位。
float SharedNearPhase(float ra, float rb, float gamma, float integral, float s, float direction, float distance,
                      NearRayOrbit o)
{
    float value = integral + o.a * SharedNearResidue(ra, distance, s, o);
    float chart = s * direction;
    float angle = o.a == 0.0 ? 0.0 : atan(o.a / rb) - atan(o.a / ra);
    if (ra * rb < 0.0)
        angle += sign(o.a) * 3.141592653589793 * sign(ra);
    return value - o.a * o.E * gamma + chart * angle;
}


// 仅径向淡出保持 Carter 分离；转向点附近用 sqrt(|r|-|rt|) 消去端点奇性。

// 解析消去转向点的 0/0。
// 输入无符号半径 rho、轨道 o、Boundary，返回 [R(r)−R(rt)]/[|r|−|rt|]，避免相减两个大径向势。
float FarRootQuotient(float rho, NearRayOrbit o, float Boundary)
{
    float rt = abs(o.Root), width = Boundary - 100.0;
    float fade = SingleRadialFade(rho, Boundary).x;

    // w(u)=(1-u)⁴(1+4u+10u²)，约掉w(u)-w(t)中的u-t。
    // 转向点在100Rs以内时，只有外侧这一截的w在变。
    float u = (rho - 100.0) / width;
    float v = (Boundary - rho) / width;
    float t = (max(rt, 100.0) - 100.0) / width;
    float q = (Boundary - max(rt, 100.0)) / width;
    float p = 1.0 + t * (4.0 + 10.0 * t);
    float dp = 4.0 + 10.0 * (u + t);
    float v2 = v * v;
    float slope = (v2 * v2 * dp - (v + q) * (v2 + q * q) * p) / width;
    if (rt < 100.0)
        slope *= (rho - 100.0) / (rho - rt);
    float divided = sign(o.Root) * fade + (o.Root - o.Q2) * slope;
    return (rho + rt) * (o.E * o.E * (rho * rho + rt * rt) + o.B) + o.K * divided;
}

// 半角参数q=1-√((ρ-ρt)/(ρ+ρt))，转向点处q=1，无穷远处q=0。
// 输入半径的绝对值和轨道，返回q。
float FarRootParameter(float radius, NearRayOrbit o)
{
    float rt = abs(o.Root);
    if (o.Side * o.Root < 0.0)
        return 1.0 - sqrt(max(0.0, (rt - radius) / (rt + radius)));
    return 2.0 * rt / (radius + rt + sqrt(max(0.0, (radius - rt) * (radius + rt))));
}

// 输入半角参数q、轨道和外边界，返回(ρ,√R,|dρ/dq|/√R)。
// 令u=1-q，ρ=ρt(1+u²)/(1-u²)。√R和dρ/dq里各有一个u。
vec3 FarRootRadius(float q, NearRayOrbit o, float boundary)
{
    float u = 1.0 - q, rt = abs(o.Root);
    float side = o.Side * o.Root >= 0.0 ? 1.0 : -1.0;
    float den = side > 0.0 ? q * (2.0 - q) : 1.0 + u * u;
    float r = rt * (1.0 + side * u * u) / den;
    float g = side * FarRootQuotient(r, o, boundary);
    float speed = u * sqrt(2.0 * rt * g / den);
    float weight = sqrt(8.0 * rt / (den * den * den * g));
    return vec3(r, speed, weight);
}

// 将光行时中随半径线性增长的部分单独积出。
// 输入这一段的两端、追光方向和轨道，返回Ingoing坐标时中未计入Gauss求积的部分。
// F=(P+v)/Δ。在Outgoing系里积时间时，换回Ingoing还需加上两端的时差。
float FarTimeOffset(float ra, float r, float direction, NearRayOrbit o)
{
    float chart = o.E < 0.0 ? -direction : direction;
    float ds = (r - ra) + 0.5 * (TransportFade(r).x - TransportFade(ra).x);
    if (chart >= 0.0)
        return -ds;

    float a = abs(ra), b = abs(r);
    vec2 shift = SingleFarShift(min(a, b), max(a, b), sign(r + ra), CONST_M, o.a, o.Q2, TransportBoundary());
    return ds + sign(b - a) * shift.x;
}

// 由远区求积参数恢复 r 与径向权重。
// 输入 x、rooted、空间侧、o、Boundary，返回 (r,√R,|ds/dx|/√R)。
vec3 SharedFarRadius(float x, bool rooted, float side, NearRayOrbit o, float Boundary)
{
    vec3 compact = rooted ? FarRootRadius(x, o, Boundary) : vec3(0.0);
    float rho = rooted ? compact.x : 1.0 / x;
    float speed = rooted ? compact.y : sqrt(FarRadialPotential(side * rho, o).x);
    float weight = rooted ? compact.z : 1.0 / (x * x * speed);
    weight *= 1.0 + 0.5 * TransportFade(side * rho).y;
    return vec3(side * rho, speed, weight);
}

// 沿途读出的远区被积函数。
// 输入 x、rooted、空间侧、径向方向、o、Boundary，返回Mino、相位、径向时间密度。
vec3 SharedFarNode(float x, bool rooted, float side, float direction, NearRayOrbit o, float Boundary)
{
    vec3 radial = SharedFarRadius(x, rooted, side, o, Boundary);
    float r = radial.x, v = -direction * radial.y;
    float mass = (r - o.Q2) * TransportFade(r).x;
    float R2 = r * r + o.a * o.a;
    float p = fma(o.E, r * r, o.a * fma(o.a, o.E, -o.L));
    float F = abs(p - v) > abs(p + v) ? o.K / (p - v) : (p + v) / (R2 - mass);
    float phase = o.a * (mass * F - o.a * o.L) / R2;
    float f = o.K / (p + (o.E < 0.0 ? -radial.y : radial.y));
    return radial.z * vec3(1.0, phase, R2 * f + o.a * o.L - o.a * o.a * o.E);
}

// 细化沿途读取所用转向参数。
// 输入/更新 o，保留根到视界的微小偏移，避免 float 相减把两者误合并。
void SharedRootParameters(inout NearRayOrbit o)
{
    float E = o.E, a = o.a, Q2 = o.Q2;
    float gap2 = 1.0 - 4.0 * (a * a + Q2);
    o.RootP = fma(E * (o.Root - 0.5), 0.5 + o.Root, o.HalfP);
    o.RootDerivative = fma(4.0 * E * o.Root, o.RootP, (1.0 - 2.0 * o.Root) * o.K);
    if (gap2 > 0.0 && o.Side > 0.0)
    {
        float gap = sqrt(gap2), rm = (a * a + Q2) / (0.5 * (1.0 + gap));
        float hp = E * (rm * rm + a * a) - a * o.L;
        if (abs(o.Root - rm) < 0.01 * gap && hp * hp < 0.0025 * gap * gap * o.K &&
            abs(4.0 * E * rm * hp) < 0.5 * gap * o.K)
        {
            float delta = hp * hp / (gap * o.K + 4.0 * E * rm * hp);
            for (int i = 0; i < 4; i++)
            {
                o.Root = rm - delta;
                o.RootP = hp - E * delta * (rm + o.Root);
                o.RootDerivative = 4.0 * E * o.Root * o.RootP + (gap + 2.0 * delta) * o.K;
                delta += (o.RootP * o.RootP - delta * (gap + delta) * o.K) / o.RootDerivative;
            }
            o.Root = rm - delta;
            o.RootP = hp - E * delta * (rm + o.Root);
            o.RootDerivative = 4.0 * E * o.Root * o.RootP + (gap + 2.0 * delta) * o.K;
            o.HorizonOffset = delta;
        }
    }
}

// 远区的单根。ρ=|r|≥100且a²+|Q²|≤100时，
// 根上P²=ΔK，E/P≥(1-|a|/√Δ)/(ρ²+a²)，故dR/dρ>0。
// 从E²ρ²+B=0出发，对R/ρ²做Newton迭代。side为r的符号。
float OuterTurningRadius(NearRayOrbit o, float side)
{
    float energy2 = o.E * o.E;
    float rho = sqrt(-o.B / energy2);
    for (int i = 0; i < 3; ++i)
    {
        float r = side * rho;
        vec2 w = TransportFade(r);
        float mu = (r - o.Q2) * w.x;
        float slope = side * (w.x + (r - o.Q2) * w.y);
        float inv = 1.0 / (rho * rho);
        float tail = (o.C + (o.Q2 + mu) * o.K) * inv;
        float value = fma(energy2, rho * rho, o.B) + tail;
        float derivative = 2.0 * (energy2 * rho - tail / rho) + o.K * slope * inv;
        rho -= value / derivative;
    }
    return side * rho;
}

// -----------------------------------------------------------------------------
// 球面步进与求积的连续读出
// -----------------------------------------------------------------------------

// 球面轨迹的一步四阶 RKN。
// 输入 N、W、Mino 步长 h、a²E² 与角向守恒范数，输出 NextN、NextW；
// 三次力求值。
void SharedAngularStep(vec3 N, vec3 W, float h, float aE2, float angularNorm, out vec3 NextN, out vec3 NextW)
{

    // |W|²=Carter+L²+a²E²Ny²，用守恒量代入球面法向力，避免额外状态漂移。
    vec3 k1 = aE2 * N.y * vec3(0.0, 1.0, 0.0) - (angularNorm + 2.0 * aE2 * N.y * N.y) * N;
    vec3 n2 = N + 0.5 * h * W + 0.125 * h * h * k1;
    vec3 k2 = aE2 * n2.y * vec3(0.0, 1.0, 0.0) - (angularNorm + 2.0 * aE2 * n2.y * n2.y) * n2;
    vec3 n3 = N + h * W + 0.5 * h * h * k2;
    vec3 k3 = aE2 * n3.y * vec3(0.0, 1.0, 0.0) - (angularNorm + 2.0 * aE2 * n3.y * n3.y) * n3;

    // RKN 同时更新位置和切向；绘制查询不会改变这些已接受端点。
    NextN = N + (h * W + (h * h / 6.0) * (k1 + 2.0 * k2));
    NextW = W + (h / 6.0) * (k1 + 4.0 * k2 + k3);
}

// 构造一个已接受角向步的五次连续插值。
// 输入含两端状态的 s，输出系数 c；
// 不改变光路积分步序。
void SharedAngularPolynomial(SharedAngularState s, out SharedAngularPolynomialState c)
{
    vec3 k0 = s.AE2 * s.N.y * vec3(0.0, 1.0, 0.0) - (s.Norm + 2.0 * s.AE2 * s.N.y * s.N.y) * s.N;
    vec3 k1 = s.AE2 * s.NextN.y * vec3(0.0, 1.0, 0.0) - (s.Norm + 2.0 * s.AE2 * s.NextN.y * s.NextN.y) * s.NextN;
    c.C0 = s.N;
    c.C1 = s.H * s.W;
    c.C2 = 0.5 * s.H * s.H * k0;

    // 先满足起点的 N、W、加速度，再由终点的三项残差决定高次系数。
    vec3 d = s.NextN - c.C0 - c.C1 - c.C2;
    vec3 v = s.H * s.NextW - c.C1 - 2.0 * c.C2;
    vec3 a = s.H * s.H * k1 - 2.0 * c.C2;
    c.C3 = 10.0 * d - 4.0 * v + 0.5 * a;
    c.C4 = -15.0 * d + 7.0 * v - a;
    c.C5 = 6.0 * d - 3.0 * v + 0.5 * a;
}

// 积分连续插值中的 N_y²。
// 输入角向系数 c、步内比例 u、步长 h，返回该子区间的极向积分，供时间/仿射长度恢复。
float SharedPolarIntegral(SharedAngularPolynomialState c, float u, float h)
{

    // 将五次 Ny 插值平方后逐项解析积分，用 Horner 形式累计，免去新的极向求积。
    float value = (c.C5.y * c.C5.y) / 11.0;
    value = (2.0 * c.C4.y * c.C5.y) / 10.0 + u * value;
    value = (2.0 * c.C3.y * c.C5.y + c.C4.y * c.C4.y) / 9.0 + u * value;
    value = (2.0 * c.C2.y * c.C5.y + 2.0 * c.C3.y * c.C4.y) / 8.0 + u * value;
    value = (2.0 * c.C1.y * c.C5.y + 2.0 * c.C2.y * c.C4.y + c.C3.y * c.C3.y) / 7.0 + u * value;
    value = (2.0 * c.C0.y * c.C5.y + 2.0 * c.C1.y * c.C4.y + 2.0 * c.C2.y * c.C3.y) / 6.0 + u * value;
    value = (2.0 * c.C0.y * c.C4.y + 2.0 * c.C1.y * c.C3.y + c.C2.y * c.C2.y) / 5.0 + u * value;
    value = (2.0 * c.C0.y * c.C3.y + 2.0 * c.C1.y * c.C2.y) / 4.0 + u * value;
    value = (2.0 * c.C0.y * c.C2.y + c.C1.y * c.C1.y) / 3.0 + u * value;
    value = (2.0 * c.C0.y * c.C1.y) / 2.0 + u * value;
    value = (c.C0.y * c.C0.y) + u * value;
    return h * u * value;
}

// 读取指定 Mino 时刻的球面轨迹。
// 输入/更新 s，输入 gamma，输出 N、W 和极向积分；
// 按原固定步推进，再在步内插值。
void SharedAngularSample(inout SharedAngularState s, float gamma, out vec3 N, out vec3 W, out float PolarIntegral)
{

    // 球对称时角向轨迹是大圆，直接用解析旋转。
    if (s.AE2 == 0.0)
    {
        float speed = length(s.W), angle = speed * gamma;
        N = speed > 0.0 ? cos(angle) * s.N + sin(angle) / speed * s.W : s.N;
        W = speed > 0.0 ? -speed * sin(angle) * s.N + cos(angle) * s.W : s.W;
        PolarIntegral = 0.0;
        return;
    }
    float position = gamma == s.Gamma ? float(s.Count) : gamma / s.H;
    int target = min(s.Count - 1, max(0, int(floor(position))));

    // 只推进到查询所在的原固定步；采样密度不参与选择 H。
    while (s.Index < target)
    {
        SharedAngularPolynomialState c;
        SharedAngularPolynomial(s, c);
        s.PolarIntegral += SharedPolarIntegral(c, 1.0, s.H);
        s.N = s.NextN;
        s.W = s.NextW;
        s.Index++;
        SharedAngularStep(s.N, s.W, s.H, s.AE2, s.Norm, s.NextN, s.NextW);
    }

    // 在已接受的两端状态之间插值，整步端点直接复用原值。
    float u = clamp(position - float(s.Index), 0.0, 1.0);
    SharedAngularPolynomialState c;
    SharedAngularPolynomial(s, c);
    N = c.C0 + u * (c.C1 + u * (c.C2 + u * (c.C3 + u * (c.C4 + u * c.C5))));
    W = (c.C1 + u * (2.0 * c.C2 + u * (3.0 * c.C3 + u * (4.0 * c.C4 + u * 5.0 * c.C5)))) / s.H;
    if (u == 0.0)
    {
        N = s.N;
        W = s.W;
    }
    if (u == 1.0)
    {
        N = s.NextN;
        W = s.NextW;
    }
    PolarIntegral = s.PolarIntegral + SharedPolarIntegral(c, u, s.H);
}

// 初始化径向求积的连续读出系数。
// 输入 Gauss 阶数 order，输出清零后的 q。
void SharedQuadratureBegin(out SharedQuadrature q, int order)
{
    q.Order = order;
    q.C[0] = vec3(0.0);
    q.C[1] = vec3(0.0);
    q.C[2] = vec3(0.0);
    q.C[3] = vec3(0.0);
    q.C[4] = vec3(0.0);
    q.C[5] = vec3(0.0);
    q.C[6] = vec3(0.0);
    q.C[7] = vec3(0.0);
}

// 把一个已有 Gauss 节点投影到 Legendre 系数。
// 输入节点 x、weight 和四项 value，累加 q；
// 供段内积分读出，不增设积分节点。
void SharedQuadratureNode(inout SharedQuadrature q, float x, float weight, vec3 value)
{

    // Gauss 节点上的函数值一次投影到 Legendre 基；读取中间点只需其原函数。
    float previous = 0.0, current = 1.0;
    {
        q.C[0] += (0.5 * weight * current) * value;
        float next = (1.0 * x * current - 0.0 * previous) / 1.0;
        previous = current;
        current = next;
    }
    {
        q.C[1] += (1.5 * weight * current) * value;
        float next = (3.0 * x * current - 1.0 * previous) / 2.0;
        previous = current;
        current = next;
    }
    {
        q.C[2] += (2.5 * weight * current) * value;
        float next = (5.0 * x * current - 2.0 * previous) / 3.0;
        previous = current;
        current = next;
    }
    {
        q.C[3] += (3.5 * weight * current) * value;
        float next = (7.0 * x * current - 3.0 * previous) / 4.0;
        previous = current;
        current = next;
    }
    if (q.Order == 4)
        return;
    {
        q.C[4] += (4.5 * weight * current) * value;
        float next = (9.0 * x * current - 4.0 * previous) / 5.0;
        previous = current;
        current = next;
    }
    {
        q.C[5] += (5.5 * weight * current) * value;
        float next = (11.0 * x * current - 5.0 * previous) / 6.0;
        previous = current;
        current = next;
    }
    {
        q.C[6] += (6.5 * weight * current) * value;
        float next = (13.0 * x * current - 6.0 * previous) / 7.0;
        previous = current;
        current = next;
    }
    {
        q.C[7] += (7.5 * weight * current) * value;
        float next = (15.0 * x * current - 7.0 * previous) / 8.0;
        previous = current;
        current = next;
    }
}

// 读取径向面板的部分积分。
// 输入 q、面板坐标 x，返回四项积分，并输出首项 Mino 积分的 GammaDerivative。
vec3 SharedQuadratureRead(SharedQuadrature q, float x, out float GammaDerivative)
{
    float previous = 1.0, current = x;
    vec3 value = (x + 1.0) * q.C[0];
    GammaDerivative = q.C[0].x;
    {
        float next = (3.0 * x * current - 1.0 * previous) / 2.0;
        value += ((next - previous) / 3.0) * q.C[1];
        GammaDerivative += current * q.C[1].x;
        previous = current;
        current = next;
    }
    {
        float next = (5.0 * x * current - 2.0 * previous) / 3.0;
        value += ((next - previous) / 5.0) * q.C[2];
        GammaDerivative += current * q.C[2].x;
        previous = current;
        current = next;
    }
    {
        float next = (7.0 * x * current - 3.0 * previous) / 4.0;
        value += ((next - previous) / 7.0) * q.C[3];
        GammaDerivative += current * q.C[3].x;
        previous = current;
        current = next;
    }
    {
        float next = (9.0 * x * current - 4.0 * previous) / 5.0;
        value += ((next - previous) / 9.0) * q.C[4];
        GammaDerivative += current * q.C[4].x;
        previous = current;
        current = next;
    }
    {
        float next = (11.0 * x * current - 5.0 * previous) / 6.0;
        value += ((next - previous) / 11.0) * q.C[5];
        GammaDerivative += current * q.C[5].x;
        previous = current;
        current = next;
    }
    {
        float next = (13.0 * x * current - 6.0 * previous) / 7.0;
        value += ((next - previous) / 13.0) * q.C[6];
        GammaDerivative += current * q.C[6].x;
        previous = current;
        current = next;
    }
    {
        float next = (15.0 * x * current - 7.0 * previous) / 8.0;
        value += ((next - previous) / 15.0) * q.C[7];
        GammaDerivative += current * q.C[7].x;
        previous = current;
        current = next;
    }
    return value;
}

// -----------------------------------------------------------------------------
// 沿途范围筛选与固定半径记录
// -----------------------------------------------------------------------------

float SparseParameter(float r, float kind, NearRayOrbit o);

// 本候选只使用共用模块的背景颜色与频移输出。


// 按 BL 半径包围范围粗筛视界网格。
// 输入 r0、r1、a、Q²，返回该区间是否可能包含网格面。
bool GridSegmentIntersects(float r0, float r1, float a, float Q2)
{
    vec2 horizons = KerrHorizonRadii(a, Q2);
    bool hasHorizon = 1.0 - 4.0 * (a * a + Q2) >= 0.0;
    return r0 * r1 <= 0.0 || (r0 - 70.0) * (r1 - 70.0) <= 0.0 || (r0 + 70.0) * (r1 + 70.0) <= 0.0 ||
           (hasHorizon &&
            ((r0 - horizons.x) * (r1 - horizons.x) <= 0.0 || (r0 - horizons.y) * (r1 - horizons.y) <= 0.0));
}

// 是否恢复材质段由支撑区间决定，不改变径向求积和球面步数。
bool MediaEnabled;
vec2 MediaRange;

bool MediaUniverse(int crossings)
{
    return abs(iInWhichUniverse - crossings) % 3 == 0;
}

bool SharedSampleDetails(float r0, float r1)
{
    if (MediaEnabled && max(r0, r1) >= MediaRange.x && min(r0, r1) <= MediaRange.y)
        return true;
    return iGrid == 1 || (iGrid == 2 && GridSegmentIntersects(r0, r1, 0.5 * iSpin, 0.25 * iQ2));
}

// 在半径r处由Outgoing换到Ingoing，返回时间和方位角增量。
// 转向点处用R=0和单独保存的视界间隙恢复log|Δ|。
ChartShift OrbitChartShift(float r, NearRayOrbit o)
{
    if (abs(r) > 100.0 || !o.HasRoot || r != o.Root || o.K == 0.0 || o.RootP == 0.0)
        return RadialChartShift(r, CONST_M, o.a, o.Q2);

    float logDelta = 2.0 * log(abs(o.RootP)) - log(o.K);
    if (o.HorizonOffset > 0.0)
    {
        float gap = sqrt(1.0 - 4.0 * (o.a * o.a + o.Q2));
        logDelta = log(o.HorizonOffset) + log(gap + o.HorizonOffset);
    }
    float primitive = NearRayPrimitive(r, o);
    float time = o.a == 0.0 && o.Q2 == 0.0 ? 2.0 * log(abs(r - 1.0))
        : logDelta + (1.0 - 2.0 * o.Q2) * primitive;
    float phase = o.a == 0.0 ? 0.0 : 2.0 * (o.a * primitive + atan(o.a, r));
    ChartShift origin = ChartOrigin(CONST_M, o.a, o.Q2);
    return ChartShift(time - origin.Time, phase - origin.Phase);
}

// 换系时把已经积出的方位角和坐标时一起换过去。
void RadiusBeginPiece(float ra, float chart, NearRayOrbit o, inout RadiusQueryState radiusQuery,
                      SparseRecordState recording)
{
    bool outgoing = chart < 0.0;
    if (outgoing != radiusQuery.Outgoing && (o.a != 0.0 || recording.Recording || SingleFullEvent))
    {
        ChartShift shift = OrbitChartShift(ra, o);
        float direction = outgoing ? -1.0 : 1.0;
        radiusQuery.Prefix.y += direction * shift.Phase;
        radiusQuery.Prefix.z += direction * shift.Time;
    }
    radiusQuery.Outgoing = outgoing;
}

// 目标半径到转向根的距离保留小于一个 ULP 的内视界间隙。
float RadiusRootDistance(float r, NearRayOrbit o)
{
    if (o.HorizonOffset > 0.0 && r == KerrHorizonRadii(o.a, o.Q2).y)
        return o.HorizonOffset;
    return max(0.0, o.Side * (r - o.Root));
}

// 将部分径向积分组合成 (Mino 时刻、旋转相位、径向坐标时)。
vec3 RadiusReadPoint(float ra, float r, vec3 integral, float s, float direction, bool far, bool atRoot, NearRayOrbit o,
                     RadiusQueryState radiusQuery, SparseRecordState recording)
{
    float chart = radiusQuery.Outgoing ? -1.0 : 1.0;
    float phase = integral.y;
    float time = 0.0;
    if (o.a != 0.0 || recording.Recording || SingleFullEvent)
        time = integral.z + (far && !recording.Recording ? FarTimeOffset(ra, r, direction, o) : -chart * (r - ra));
    if (!far)
    {
        float distance = o.HasRoot && !atRoot ? RadiusRootDistance(r, o) : 0.0;
        phase = SharedNearPhase(ra, r, integral.x, integral.y, s, direction, distance, o);
        if (r == 0.0 && ra < 0.0 && o.a != 0.0)
            phase -= chart * sign(o.a) * kPi;
        if (o.HasRoot && o.a != 0.0)
            time += (o.Root * o.Root + o.a * o.a) * SharedNearResidue(ra, distance, s, o);
    }
    return radiusQuery.Prefix + vec3(integral.x, phase, time);
}

// 沿原来的求积面板取前缀，不重复计算任何 Gauss 节点。
// 开放轨迹至多两支，各自正侧按 P=0、r=100 分三段。束缚轨迹至多三支，
// 每支在正侧另有一个区间中点。每段保留两端，面板多时只合并读出跨度。
// 开放两支至多 2×(9+9+5) 点，束缚三支至多 3×4×4 点。
const int StreamPointCount = 48;
const int StreamPieceCount = 12;
vec4 StreamPoints[StreamPointCount];   // (r, γ, KS 方位相位, 径向坐标时)
uint StreamPieces[StreamPieceCount];   // 低 8 位为尾后下标，位 8、9 标记坐标片和径向支，高位为宇宙号。
int StreamPointIndex;
int StreamPieceIndex;
int StreamCrossings;
bool StreamBounded;
bool StreamFinished;
bool StreamInside;
float StreamInner;
float StreamSpeed;

void StreamReset(float r, float a, float q2)
{
    StreamPointIndex = 0;
    StreamPieceIndex = 0;
    StreamBounded = false;
    StreamFinished = false;
    bool extension = iWhitehole == 1 && a * a + q2 <= 0.25;
    StreamInner = extension ? KerrHorizonRadii(a, q2).y : -1e30;
    StreamInside = r < StreamInner;
    StreamCrossings = StreamInside ? 1 : 0;
}

float StreamParameter(float r, NearRayOrbit o, bool far, bool rooted)
{
    if (far)
        return rooted ? FarRootParameter(r, o) : 1.0 / r;
    float t = NearRayParameter(r, o);
    return o.Width > 0.0 ? asinh((t - o.Bottleneck) / o.Width) : t;
}

// 读出记录使用原面板的整数边界。区间的有效部分由材质给出的支持域决定。
// 返回首面板、末端面板边界、面板步距；在新的坐标片重新记录同一转向点。
// 8 点 Gauss-Legendre 基函数 L_j 在 [-1,x] 的积分。先提取两端的
// (1+x)w_j/2，再除去 x²−1。余下六次多项式利用节点镜像只需四行。
// 只影响材质在某个面板内部的边界读数，不参与整段的求积。
float AngularPrefixWeight(int j, float weight, float x)
{
    const vec4 low[4] = vec4[4](
        vec4(-0.05085867293, 0.06848749998, -0.060164838, -0.1395306181),
        vec4(-0.11008373,    0.04201480624, -0.06666800153, 0.8357921759),
        vec4(-0.1607065207,  0.3321684648,  -0.3275041706, -1.560021276),
        vec4(-0.1581186048, -0.442670771,    1.542794195, 0.8637597186));
    const vec3 high[4] = vec3[4](
        vec3(0.102300263, 0.4329026441, -0.3944536236),
        vec3(-0.8139481295, -1.153158978, 1.266545203),
        vec3(2.372885528, 1.271747531, -2.117431901),
        vec3(-3.798742463, -0.5514911973, 2.630663386));

    float signX = j < 4 ? 1.0 : -1.0;
    int k = min(j, 7 - j);
    float y = x * signX;
    vec4 a = low[k];
    vec3 b = high[k];
    float tail = b.x + y * (b.y + y * b.z);
    float value = a.x + y * (a.y + y * (a.z + y * (a.w + y * tail)));
    return (1.0 + x) * (0.5 * weight + (x - 1.0) * signX * value);
}

// 面板边界的闭区间，最后一个端点无论是否落在步距上都要记录。
struct StreamWindow
{
    int First;
    int Last;
    int Stride;
};

// 只记录当前坐标片中与介质相交的边界。cut 给出需精确截取的下界及其面板坐标。
StreamWindow StreamBegin(float ra, float rb, float za, float h, int panels, bool far, bool rooted,
                         NearRayOrbit o, RadiusQueryState query, out vec2 cut)
{
    cut = vec2(0.0, -1.0);
    const StreamWindow empty = StreamWindow(1, 0, 1);
    if (iGrid != 0 || !MediaEnabled || StreamFinished || h == 0.0)
        return empty;

    bool inward = rb < ra;
    bool inner = rb < StreamInner || (rb == o.Root && StreamInner > -1e30 &&
        (o.HorizonOffset >= 0.0 || (o.a == 0.0 && o.Q2 == 0.0 && rb == 0.0)));
    int crossing = StreamCrossings;
    if (inner && !StreamInside)
        StreamCrossings++;
    StreamInside = inner;
    float lo = max(MediaRange.x, min(ra, rb));
    float hi = min(MediaRange.y, max(ra, rb));
    if (StreamBounded && radialPlan.RegionReturn && sign(rb - ra) == radialPlan.ReturnDirection &&
        (radialPlan.ReturnR - ra) * (radialPlan.ReturnR - rb) <= 0.0 && radialPlan.ReturnR != ra)
    {
        StreamFinished = true;
        if (inward)
            lo = max(lo, radialPlan.ReturnR);
        else
            hi = min(hi, radialPlan.ReturnR);
    }
    if (crossing != StreamCrossings)
    {
        if (MediaUniverse(crossing))
            lo = max(lo, StreamInner);
        else
        {
            hi = min(hi, StreamInner);
            crossing = StreamCrossings;
        }
    }
    if (hi <= lo || !MediaUniverse(crossing))
        return empty;

    float first = inward ? hi : lo;
    float last = inward ? lo : hi;
    int begin = first == ra ? 0 : int(floor((StreamParameter(first, o, far, rooted) - za) / h));
    int end = last == rb ? panels : int(ceil((StreamParameter(last, o, far, rooted) - za) / h));
    begin = clamp(begin, 0, panels - 1);
    end = clamp(end, begin + 1, panels);

    // 临界光线的统计区间可能跨过盘、喷流下界并延伸到内视界附近。
    // 只用已接受的八个节点恢复下界的前缀，避免在无材质的尖峰处拟合整段。
    if (!far && lo > min(ra, rb) && (o.Width > 0.0 || min(ra, rb) < 1.0))
        cut = vec2(lo, (StreamParameter(lo, o, false, false) - za) / h);

    int budget = StreamBounded ? 3 : far ? 4 : 8;
    // 在普通弱场正侧，用端值及 Binet 导数把相邻 Gauss 面板合并成大段。
    // 若电荷、自旋相对转向半径不可忽略，保留原记录密度。
    if (!StreamBounded && !far && o.HasRoot && o.Side > 0.0 && o.Root >= 2.25 &&
        o.Width == 0.0 && abs(o.a) + sqrt(abs(o.Q2)) < 0.33333333 * o.Root)
        budget = o.Root >= 5.0 ? 2 : 4;
    int stride = (end - begin + budget - 1) / budget;
    int count = 1 + (end - begin + stride - 1) / stride;
    uint tag = uint(StreamPointIndex + count) | (query.Outgoing ? 256u : 0u) |
               (inward ? 512u : 0u) | (uint(crossing) << 10);
    StreamPieces[StreamPieceIndex++] = tag;
    if (begin == 0)
        StreamPoints[StreamPointIndex++] = vec4(ra, query.Prefix);
    return StreamWindow(begin, end, stride);
}

void StreamRecord(StreamWindow window, int i, int panels, float ra, float rb, float za, float h,
                  vec3 sum, float s, NearRayOrbit o, bool far, bool rooted, RadiusQueryState query,
                  SparseRecordState recording)
{
    int boundary = i + 1;
    if (boundary < window.First || boundary > window.Last ||
        (boundary != window.Last && (boundary - window.First) % window.Stride != 0))
        return;
    float r = rb;
    if (boundary != panels)
    {
        float z = za + float(boundary) * h;
        if (far)
        {
            float u = 1.0 - z;
            float signRoot = o.Side * o.Root >= 0.0 ? 1.0 : -1.0;
            float d = signRoot > 0.0 ? z * (2.0 - z) : 1.0 + u * u;
            r = rooted ? abs(o.Root) * (1.0 + signRoot * u * u) / d : 1.0 / z;
        }
        else
        {
            float t = o.Width > 0.0 ? o.Bottleneck + o.Width * sinh(z) : z;
            if (o.HasRoot)
            {
                float u = sinh(t);
                r = o.Root + o.Side * o.Scale * u * u;
            }
            else
            {
                vec2 sc = TransportRadialSinCos(t);
                r = o.Scale * sc.x / sc.y;
            }
        }
    }
    vec3 point = RadiusReadPoint(ra, r, -0.5 * abs(h) * sum, s, sign(rb - ra), far,
                                 o.HasRoot && r == o.Root, o, query, recording);
    StreamPoints[StreamPointIndex++] = vec4(r, point);
}

// 每个请求只反解一次正则变量，面板边界使用唯一归属，避免漏绘或重复。
void RadiusPreparePiece(float ra, float rb, float za, float h, int panels, NearRayOrbit o, RadiusQueryState radiusQuery)
{
    for (int i = 0; i < radiusQuery.TargetCount; i++)
    {
        float r = radiusStorage.Targets[i];
        radiusStorage.Positions[i] = -1.0;
        bool offset = o.HasRoot && o.HorizonOffset > 0.0 && r == KerrHorizonRadii(o.a, o.Q2).y;
        if (r == ra && !offset)
            continue;
        if (o.HasRoot && o.Side * (r - o.Root) < 0.0)
            continue;
        float t = o.HasRoot ? asinh(sqrt(RadiusRootDistance(r, o) / o.Scale)) : NearRayParameter(r, o);
        float z = o.Width > 0.0 ? asinh((t - o.Bottleneck) / o.Width) : t;
        float position = r == rb && !offset ? float(panels) : (z - za) / h;
        if (position > 0.0 && position <= float(panels))
            radiusStorage.Positions[i] = position;
    }
}

bool RadiusPanelActive(int index, int panels, RadiusQueryState radiusQuery)
{
    for (int i = 0; i < radiusQuery.TargetCount; i++)
        if (radiusStorage.Positions[i] >= 0.0 && min(panels - 1, int(floor(radiusStorage.Positions[i]))) == index)
            return true;
    return false;
}

// 在原有面板中读取目标，按单调行程的方向发布交点。
void RadiusReadPanel(float ra, float rb, float h, int index, int panels, vec3 prefix, vec3 total, float s,
                     NearRayOrbit o, inout RadiusQueryState radiusQuery, SparseRecordState recording)
{
    const vec4 nodes = vec4(0.1834346424956498, 0.5255324099163290, 0.7966664774136267, 0.9602898564975362);
    const vec4 weights = vec4(0.3626837833783620, 0.3137066458778873, 0.2223810344533745, 0.1012285362903763);
    float direction = sign(rb - ra);
    for (int j = 0; j < radiusQuery.TargetCount; j++)
    {
        int id = direction > 0.0 ? j : radiusQuery.TargetCount - 1 - j;
        float r = radiusStorage.Targets[id];
        float position = radiusStorage.Positions[id];
        if (position < 0.0)
            continue;
        if (min(panels - 1, int(floor(position))) != index)
            continue;
        float x = clamp(2.0 * (position - float(index)) - 1.0, -1.0, 1.0);
        vec4 positive = vec4(0.5 * (x + 1.0)), negative = positive;
        vec4 pn0 = vec4(0.0), pn1 = vec4(1.0);
        float px0 = 1.0, px1 = x, parity = -1.0;
        for (int k = 1; k < 8; k++)
        {
            vec4 pn = ((2.0 * float(k) - 1.0) * nodes * pn1 - float(k - 1) * pn0) / float(k);
            float px2 = ((2.0 * float(k) + 1.0) * x * px1 - float(k) * px0) / float(k + 1);
            vec4 term = 0.5 * (px2 - px0) * pn;
            positive += term;
            negative += parity * term;
            pn0 = pn1;
            pn1 = pn;
            px0 = px1;
            px1 = px2;
            parity = -parity;
        }
        positive *= weights;
        negative *= weights;
        vec3 partial = vec3(0.0), sum = vec3(0.0);
        for (int k = 0; k < 4; k++)
        {
            partial += positive[k] * radiusStorage.Values[4 + k] + negative[k] * radiusStorage.Values[3 - k];
            sum += weights[k] * (radiusStorage.Values[4 + k] + radiusStorage.Values[3 - k]);
        }
        // 对齐原面板累计值；连续读出不另增积分节点。
        partial.xy += 0.5 * (x + 1.0) * (total.xy - prefix.xy - sum.xy);
        vec3 integral = -0.5 * abs(h) * (prefix + partial);
        vec3 point = RadiusReadPoint(ra, r, integral, s, direction, false, false, o, radiusQuery, recording);
        int tag = id + (radiusQuery.Outgoing ? 8 : 0) + (direction > 0.0 ? 16 : 0);
        if (radiusQuery.HitCount < RadiusHitCapacity)
            radiusStorage.Hits[radiusQuery.HitCount++] = vec4(point, float(tag));
    }
}

// -----------------------------------------------------------------------------
// 首次求积的少点记录
// -----------------------------------------------------------------------------

float SparseNearNode(int index)
{
    const float nodes[6] =
        float[6](-1.0, -0.8090169943749475, -0.3090169943749475, 0.3090169943749475, 0.8090169943749475, 1.0);
    return nodes[index];
}

float SparseNode(int index, SparseRecordState recording)
{
    return recording.CurrentCount == 3 ? float(index) - 1.0 : SparseNearNode(index);
}

float SparseCountedNode(int index, int nodes)
{
    return nodes == 3 ? float(index) - 1.0 : SparseNearNode(index);
}

float SparseCoordinate(SparseRadialMap map, float x)
{
    float t = 0.5 * (x + 1.0);
    precise float u = (1.0 - t) * map.Start + t * map.End;
    return u;
}

float SparseParameter(float r, float kind, NearRayOrbit o)
{
    if (kind == 4.0 || kind == 8.0)
    {
        float t = NearRayParameter(r, o);
        return o.Width > 0.0 ? asinh((t - o.Bottleneck) / o.Width) : t;
    }
    if (kind == 5.0)
        return 1.0 / abs(r);
    if (kind == 6.0)
        return FarRootParameter(abs(r), o);
    if (kind == 0.0 || kind == 2.0)
        return 1.0 / r;
    if (kind == 3.0)
        return FarRootParameter(r, o);
    float distance = max(0.0, r - o.Root);
    return asinh(sqrt(distance * o.Root / (o.Scale * r)));
}

// 参数始终按分支的追光方向排列，gamma 对归一化参数的导数为负。
void SparseRadius(SparseRadialMap map, float x, NearRayOrbit o, out float r, out float dr, out float dg,
                  RayPlanningState planning, CurveSamplingState curveState)
{
    if (map.Kind == 9.0)
    {
        r = radialPlan.CameraR;
        dr = 0.0;
        dg = 0.5 * (map.End - map.Start);
        return;
    }

    float u = SparseCoordinate(map, x);
    float du = 0.5 * (map.End - map.Start);
    if (map.Kind >= 4.0)
    {
        float boundary = TransportBoundary();
        if (map.Kind == 4.0 || map.Kind == 8.0)
        {
            vec3 radial = SharedNearRadius(u, o, planning);
            float t = o.Width > 0.0 ? o.Bottleneck + o.Width * sinh(u) : u;
            float jacobian = o.Width > 0.0 ? o.Width * cosh(u) : 1.0;
            r = radial.x;
            dr = o.HasRoot ? o.Side * 2.0 * o.Scale * sinh(t) * cosh(t) * jacobian * du
                           : (o.Scale + r * r / o.Scale) * jacobian * du;
            dg = -abs(du) * SharedNearNode(u, 1.0, o, planning).x;
        }
        else
        {
            vec3 radial = SharedFarRadius(u, map.Kind == 6.0, curveState.Side, o, boundary);
            r = radial.x;
            dg = -abs(du) * radial.z;
            dr = -map.Direction * radial.y * dg;
        }
    }
    else if (map.Kind == 0.0 || map.Kind == 2.0)
    {
        r = 1.0 / u;
        dr = -r * r * du;
        float speed = sqrt(max(0.0, map.Kind == 2.0 ? FarRadialPotential(r, o).x : NearRayPotential(r, o, planning)));
        dg = dr / (-map.Direction * max(speed, 1e-30));
    }
    else if (map.Kind == 3.0)
    {
        float boundary = TransportBoundary();
        vec3 radial = FarRootRadius(u, o, boundary);
        float den = u * (2.0 - u);
        r = radial.x;
        dr = -4.0 * o.Root * (1.0 - u) * du / (den * den);
        dg = map.Direction * radial.z * du;
    }
    else
    {
        float sh = sinh(u), ch = cosh(u);
        float den = 1.0 - (o.Scale / o.Root) * sh * sh;
        r = o.Root / den;
        float distance = o.Scale * sh * sh / den;
        float g = o.RootDerivative + distance * (6.0 * o.E * o.E * o.Root * o.Root + o.B +
                                                 distance * (4.0 * o.E * o.E * o.Root + o.E * o.E * distance));
        dr = 2.0 * o.Scale * sh * ch * du / (den * den);
        dg = -map.Direction * 2.0 * sqrt(o.Scale) * ch * du / sqrt(max(1e-30, den * den * den * g));
    }
}

// 这一项从被积函数中扣除，读出时再加回。
float SparseFarDelay(float r)
{
    return log(r);
}

// 积分与插值共用解析传播项，避免远端的大时间值淹没弯曲余量。
float SparseFarTimePrimitive(float r, float direction, bool rooted, NearRayOrbit o)
{
    float distance = rooted ? sqrt(max(0.0, (r - abs(o.Root)) * (r + abs(o.Root)))) : r;
    float correction = rooted ? -direction * log(1.0 + distance / r) : 0.0;
    return r - direction * distance + (1.0 - direction) * SparseFarDelay(r) + correction;
}

float SparseFarTimeDensity(float r, float direction, bool rooted, NearRayOrbit o)
{
    if (!rooted)
        return (1.0 - direction) * r * (r + 1.0);
    float q = FarRootParameter(r, o), u = 1.0 - q, den = q * (2.0 - q);
    float denominator = direction > 0.0 ? 2.0 - q : q;
    float propagation = 2.0 * abs(o.Root) / (denominator * denominator);
    return propagation + (1.0 - direction) * 4.0 * u / (den * (1.0 + u * u)) +
           2.0 * q / ((2.0 - q) * (1.0 + u * u));
}

// 开始重放已确定的径向求积计划。
// 在本段原有求积面板上安排记录点，不增加积分节点。
void SparseNearBegin(float ra, float rb, float za, float h, int panels, NearRayOrbit o, RayPlanningState planning,
                     RadiusQueryState radiusQuery, inout SparseRecordState recording, CurveSamplingState curveState)
{
    recording.CurrentLeg = -1;
    if (!recording.Recording)
        return;
    float lo = max(min(ra, rb), recording.Minimum);
    float hi = min(max(ra, rb), recording.Maximum);
    if (lo >= hi)
        return;
    // 整支拟合不能跨过 1/r 的零点或 KS 换系的视界极点；这些区间沿用正则分块读出。
    vec2 horizons = KerrHorizonRadii(o.a, o.Q2);
    bool hasHorizons = 1.0 - 4.0 * (o.a * o.a + o.Q2) >= 0.0;
    bool crossesHorizon = hasHorizons &&
        ((lo <= horizons.x && hi >= horizons.x) || (lo <= horizons.y && hi >= horizons.y));
    if (lo <= 0.0 || crossesHorizon)
    {
        recording.Overflow += 1.0;
        return;
    }
    if (recording.LegCount >= 4 || recording.RecordCount + SparseNodes > SparseCapacity)
    {
        recording.Overflow += 1.0;
        return;
    }
    int leg = recording.LegCount++;
    recording.CurrentLeg = leg;
    recording.CurrentCount = SparseNodes;
    recordStorage.Offsets[leg] = recording.RecordCount;
    recordStorage.Counts[leg] = recording.CurrentCount;
    recording.RecordCount += recording.CurrentCount;
    float direction = sign(rb - ra);
    float start = direction > 0.0 ? lo : hi;
    float finish = direction > 0.0 ? hi : lo;
    // 转向支沿用根坐标；其余近区直接使用原求积的正则参数，覆盖强弯曲区。
    float kind = o.HasRoot && o.Side > 0.0 && o.Root > 0.5 * lo ? 1.0 : 8.0;
    SparseRadialMap map =
        SparseRadialMap(SparseParameter(start, kind, o), SparseParameter(finish, kind, o), kind, direction);
    StoreSparseMap(leg, map);
    int crossings = recording.Crossings;
    if (hasHorizons && start < horizons.y && !recording.Inside)
        crossings++;
    StoreSparseRange(leg,
                     SparseRadialRange(start, finish, radiusQuery.Outgoing ? 1.0 : 0.0, float(crossings)));
    for (int j = 0; j < SparseNodes; j++)
    {
        float r, dr, dg;
        SparseRadius(map, SparseNode(j, recording), o, r, dr, dg, planning, curveState);
        if (j == 0)
            r = start;
        if (j == SparseNodes - 1)
            r = finish;
        float t = NearRayParameter(r, o);
        float z = o.Width > 0.0 ? asinh((t - o.Bottleneck) / o.Width) : t;
        recordStorage.Positions[j] = clamp((z - za) / h, 0.0, float(panels));
        StoreSparseAnchor(recordStorage.Offsets[leg] + j, SparseRadialNode(0.0, 0.0, 0.0));
    }
}

// 淡出区沿用原求积节点；弱弯曲支只记录三个方向节点。
void SparseFarBegin(float ra, float rb, float za, float h, int panels, bool rooted, NearRayOrbit o,
                    RayPlanningState planning, inout SparseRecordState recording, CurveSamplingState curveState)
{
    recording.CurrentLeg = -1;
    recording.FarRooted = rooted;
    if (!recording.Recording || min(ra, rb) < 0.0)
        return;
    float lo = max(min(ra, rb), recording.Minimum), hi = min(max(ra, rb), recording.Maximum);
    if (lo >= hi)
        return;
    if (recording.LegCount >= 4 || recording.RecordCount + 3 > SparseCapacity)
    {
        recording.Overflow += 1.0;
        return;
    }
    int leg = recording.LegCount++;
    recording.CurrentLeg = leg;
    recording.CurrentCount = 3;
    recordStorage.Offsets[leg] = recording.RecordCount;
    recordStorage.Counts[leg] = 3;
    recording.RecordCount += 3;
    float direction = sign(rb - ra);
    float start = direction > 0.0 ? lo : hi, finish = direction > 0.0 ? hi : lo;
    float kind = o.HasRoot && o.Root > 0.5 * lo ? 3.0 : 2.0;
    StoreSparseMap(leg,
                   SparseRadialMap(SparseParameter(start, kind, o), SparseParameter(finish, kind, o), kind, direction));
    StoreSparseRange(leg, SparseRadialRange(start, finish, 0.0, float(recording.Crossings)));
    for (int j = 0; j < 3; j++)
    {
        float r, dr, dg;
        SparseRadius(LoadSparseMap(leg), SparseNode(j, recording), o, r, dr, dg, planning, curveState);
        if (j == 0)
            r = start;
        if (j == 2)
            r = finish;
        float z = rooted ? FarRootParameter(r, o) : 1.0 / r;
        recordStorage.Positions[j] = clamp((z - za) / h, 0.0, float(panels));
        StoreSparseAnchor(recordStorage.Offsets[leg] + j, SparseRadialNode(0.0, 0.0, 0.0));
    }
}

bool SparsePanelActive(int panel, int panels, SparseRecordState recording)
{
    if (!recording.Recording || recording.CurrentLeg < 0)
        return false;
    for (int j = 0; j < recording.CurrentCount; j++)
        if (min(panels - 1, int(floor(recordStorage.Positions[j]))) == panel)
            return true;
    return false;
}

void SparseReadPanel(float ra, float rb, float h, int panel, int panels, vec3 prefix, vec3 total, float s,
                     NearRayOrbit o, bool far, int order, RayPlanningState planning, RadiusQueryState radiusQuery,
                     inout SparseRecordState recording, CurveSamplingState curveState)
{
    if (recording.CurrentLeg < 0)
        return;
    vec4 nodes = order == 8 ? vec4(0.1834346424956498, 0.5255324099163290, 0.7966664774136267, 0.9602898564975362)
                            : vec4(0.3399810435848563, 0.8611363115940526, 0.0, 0.0);
    vec4 weights = order == 8 ? vec4(0.3626837833783620, 0.3137066458778873, 0.2223810344533745, 0.1012285362903763)
                              : vec4(0.6521451548625461, 0.3478548451374539, 0.0, 0.0);
    int leg = recording.CurrentLeg;
    for (int j = 0; j < recording.CurrentCount; j++)
    {
        float position = recordStorage.Positions[j];
        if (min(panels - 1, int(floor(position))) != panel)
            continue;
        float x = clamp(2.0 * (position - float(panel)) - 1.0, -1.0, 1.0);
        vec4 positive = vec4(0.5 * (x + 1.0)), negative = positive;
        vec4 pn0 = vec4(0.0), pn1 = vec4(1.0);
        float px0 = 1.0, px1 = x, parity = -1.0;
        for (int k = 1; k < order; k++)
        {
            vec4 pn = ((2.0 * float(k) - 1.0) * nodes * pn1 - float(k - 1) * pn0) / float(k);
            float px2 = ((2.0 * float(k) + 1.0) * x * px1 - float(k) * px0) / float(k + 1);
            vec4 term = 0.5 * (px2 - px0) * pn;
            positive += term;
            negative += parity * term;
            pn0 = pn1;
            pn1 = pn;
            px0 = px1;
            px1 = px2;
            parity = -parity;
        }
        positive *= weights;
        negative *= weights;
        vec3 partial = vec3(0.0), sum = vec3(0.0);
        for (int k = 0; k < order / 2; k++)
        {
            partial += positive[k] * radiusStorage.Values[order / 2 + k] +
                       negative[k] * radiusStorage.Values[order / 2 - 1 - k];
            sum += weights[k] * (radiusStorage.Values[order / 2 + k] + radiusStorage.Values[order / 2 - 1 - k]);
        }
        // 对齐原面板累计值；连续读出不另增积分节点。
        partial.xy += 0.5 * (x + 1.0) * (total.xy - prefix.xy - sum.xy);
        float r, dr, dg;
        SparseRadius(LoadSparseMap(leg), SparseNode(j, recording), o, r, dr, dg, planning, curveState);
        if (j == 0)
            r = LoadSparseRange(leg).StartR;
        if (j == recording.CurrentCount - 1)
            r = LoadSparseRange(leg).EndR;
        vec3 integral = -0.5 * abs(h) * (prefix + partial);
        if (far)
            integral.z += SparseFarTimePrimitive(r, sign(rb - ra), recording.FarRooted, o) -
                          SparseFarTimePrimitive(ra, sign(rb - ra), recording.FarRooted, o);
        vec3 point = RadiusReadPoint(ra, r, integral, s, sign(rb - ra), far, r == o.Root, o, radiusQuery, recording);
        StoreSparseAnchor(recordStorage.Offsets[leg] + j, SparseRadialNode(point.x, point.y, point.z));
        recording.RecordedNodes += 1.0;
    }
}

void SparseNearEnd(float r, NearRayOrbit o, inout SparseRecordState recording)
{
    if (!recording.Recording || 1.0 - 4.0 * (o.a * o.a + o.Q2) < 0.0)
        return;
    bool inside = r < KerrHorizonRadii(o.a, o.Q2).y;
    if (r == o.Root && (o.HorizonOffset >= 0.0 || (o.a == 0.0 && o.Q2 == 0.0 && r == 0.0)))
        inside = true;
    if (inside && !recording.Inside)
        recording.Crossings++;
    recording.Inside = inside;
}

// -----------------------------------------------------------------------------
// 整段径向求积与规划
// -----------------------------------------------------------------------------

// 对一段单调径向区间作 Gauss 求积。
// 输入 ra、rb、o 和分段数 Steps，返回反向追光的 Mino 时长与正则相位增量。
vec2 RadiusNearPiece(float ra, float rb, NearRayOrbit o, int Steps, RayPlanningState planning,
                     inout RadiusQueryState radiusQuery, inout SparseRecordState recording,
                     CurveSamplingState curveState)
{

    float ta = NearRayParameter(ra, o), tb = NearRayParameter(rb, o);
    if (o.HasRoot && o.EntryDistance >= 0.0 && ra == o.EntryR)
        ta = asinh(sqrt(o.EntryDistance / o.Scale));
    if (ta == tb)
        return vec2(0.0);
    float za = ta, zb = tb;
    if (o.Width > 0.0)
    {
        za = asinh((ta - o.Bottleneck) / o.Width);
        zb = asinh((tb - o.Bottleneck) / o.Width);
    }
    float middle = 0.5 * (ra + rb);
    float s = o.E * (middle * middle + o.a * o.a) - o.a * o.L >= 0.0 ? 1.0 : -1.0;

    // 正则变量消去端点奇性后，逐面板累计 Mino 时长与相位。
    vec2 value = vec2(0.0);
    const float nodes[8] = float[8](-0.9602898564975362, -0.7966664774136267, -0.5255324099163290, -0.1834346424956498,
                                    0.1834346424956498, 0.5255324099163290, 0.7966664774136267, 0.9602898564975362);
    const float weights[8] = float[8](0.1012285362903763, 0.2223810344533745, 0.3137066458778873, 0.3626837833783620,
                                      0.3626837833783620, 0.3137066458778873, 0.2223810344533745, 0.1012285362903763);
    int panels = max(1, (Steps + 7) / 8);
    float h = (zb - za) / float(panels);
    vec2 compensation = vec2(0.0);
    float queryTime = 0.0;
    RadiusBeginPiece(ra, s * sign(rb - ra), o, radiusQuery, recording);
    if (radiusQuery.Queries)
        RadiusPreparePiece(ra, rb, za, h, panels, o, radiusQuery);
    SparseNearBegin(ra, rb, za, h, panels, o, planning, radiusQuery, recording, curveState);
    vec2 angularCut;
    StreamWindow streamWindow = StreamBegin(ra, rb, za, h, panels, false, false, o, radiusQuery, angularCut);
    int cutPanel = angularCut.y < 0.0 ? -1 : rb < ra ? streamWindow.Last - 1 : streamWindow.First;
    float cutX = 2.0 * (angularCut.y - float(cutPanel)) - 1.0;
    for (int i = 0; i < panels; i++)
    {
        vec3 clippedSum = vec3(value, queryTime);
        float middle = za + (float(i) + 0.5) * h;
        vec3 prefix = vec3(value, queryTime);
        bool queryPanel = radiusQuery.Queries && RadiusPanelActive(i, panels, radiusQuery);
        bool sparsePanel = SparsePanelActive(i, panels, recording);
        for (int j = 0; j < 8; j++)
        {
            float z = middle + 0.5 * h * nodes[j];
            float t = o.Width > 0.0 ? o.Bottleneck + o.Width * sinh(z) : z;
            float jacobian = o.Width > 0.0 ? o.Width * cosh(z) : 1.0;
            float timeDensity;
            vec2 density = RadiusNearIntegrand(t, s, o, timeDensity, planning, recording);
            if (queryPanel || sparsePanel)
                radiusStorage.Values[j] = jacobian * vec3(density, timeDensity);
            queryTime += weights[j] * jacobian * timeDensity;
            if (i == cutPanel)
                clippedSum += AngularPrefixWeight(j, weights[j], cutX) * jacobian * vec3(density, timeDensity);
            vec2 term = weights[j] * jacobian * density - compensation;
            precise vec2 next = value + term;
            compensation = (next - value) - term;
            value = next;
        }
        if (i == cutPanel)
        {
            vec3 point = RadiusReadPoint(ra, angularCut.x, -0.5 * abs(h) * clippedSum, s, sign(rb - ra),
                                         false, false, o, radiusQuery, recording);
            int slot = rb < ra ? StreamPointIndex++ : StreamPointIndex - 1;
            StreamPoints[slot] = vec4(angularCut.x, point);
        }
        if (i != cutPanel || rb > ra)
            StreamRecord(streamWindow, i, panels, ra, rb, za, h, vec3(value, queryTime),
                         s, o, false, false, radiusQuery, recording);
        if (sparsePanel)
            SparseReadPanel(ra, rb, h, i, panels, prefix, vec3(value, queryTime), s, o, false, 8, planning, radiusQuery,
                            recording, curveState);
        if (queryPanel)
            RadiusReadPanel(ra, rb, h, i, panels, prefix, vec3(value, queryTime), s, o, radiusQuery, recording);
    }
    radiusQuery.Prefix = RadiusReadPoint(ra, rb, -0.5 * abs(h) * vec3(value, queryTime), s, sign(rb - ra), false,
                                         o.HasRoot && rb == o.Root, o, radiusQuery, recording);
    SparseNearEnd(rb, o, recording);
    value *= -0.5 * abs(h);
    float p0 = o.RootP;
    if (NearRootNeedsResidue(o, s))
    {
        float g0 = o.Side * o.RootDerivative;
        float ua = sqrt(o.EntryDistance >= 0.0 && ra == o.EntryR ? o.EntryDistance : max(0.0, o.Side * (ra - o.Root)));
        float ub = sqrt(max(0.0, o.Side * (rb - o.Root)));
        float logarithm = abs(log((abs(p0) + ub * sqrt(g0)) / (abs(p0) + ua * sqrt(g0))));
        value.y -= 2.0 * o.a * o.K / (s * g0) * logarithm;
    }
    if (o.a != 0.0)
        value.y -= o.a * s * sign(rb - ra) * NearRayPhaseChange(ra, rb, 1.0, o);
    return value;
}

vec2 NearRayPiece(float ra, float rb, NearRayOrbit o, int Steps, RayPlanningState planning,
                  inout RadiusQueryState radiusQuery, inout SparseRecordState recording, CurveSamplingState curveState)
{
    if (radiusQuery.Queries || recording.Recording)
        return RadiusNearPiece(ra, rb, o, Steps, planning, radiusQuery, recording, curveState);

    float ta = NearRayParameter(ra, o), tb = NearRayParameter(rb, o);
    if (o.HasRoot && o.EntryDistance >= 0.0 && ra == o.EntryR)
        ta = asinh(sqrt(o.EntryDistance / o.Scale));
    if (ta == tb)
        return vec2(0.0);
    float za = ta, zb = tb;
    if (o.Width > 0.0)
    {
        za = asinh((ta - o.Bottleneck) / o.Width);
        zb = asinh((tb - o.Bottleneck) / o.Width);
    }
    float middle = 0.5 * (ra + rb);
    float s = o.E * (middle * middle + o.a * o.a) - o.a * o.L >= 0.0 ? 1.0 : -1.0;

    // 正则变量消去端点奇性后，逐面板累计 Mino 时长与相位。
    float coordinateTime = 0.0;
    if (SingleFullEvent) RadiusBeginPiece(ra, s * sign(rb - ra), o, radiusQuery, recording);
    vec2 value = vec2(0.0);
    const float nodes[8] = float[8](-0.9602898564975362, -0.7966664774136267, -0.5255324099163290, -0.1834346424956498,
                                    0.1834346424956498, 0.5255324099163290, 0.7966664774136267, 0.9602898564975362);
    const float weights[8] = float[8](0.1012285362903763, 0.2223810344533745, 0.3137066458778873, 0.3626837833783620,
                                      0.3626837833783620, 0.3137066458778873, 0.2223810344533745, 0.1012285362903763);
    int panels = max(1, (Steps + 7) / 8);
    float h = (zb - za) / float(panels);
    vec2 compensation = vec2(0.0);
    vec2 angularCut;
    StreamWindow streamWindow = StreamBegin(ra, rb, za, h, panels, false, false, o, radiusQuery, angularCut);
    int cutPanel = angularCut.y < 0.0 ? -1 : rb < ra ? streamWindow.Last - 1 : streamWindow.First;
    float cutX = 2.0 * (angularCut.y - float(cutPanel)) - 1.0;
    for (int i = 0; i < panels; i++)
    {
        vec3 clippedSum = vec3(value, coordinateTime);
        float middle = za + (float(i) + 0.5) * h;
        for (int j = 0; j < 8; j++)
        {
            float z = middle + 0.5 * h * nodes[j];
            float t = o.Width > 0.0 ? o.Bottleneck + o.Width * sinh(z) : z;
            float jacobian = o.Width > 0.0 ? o.Width * cosh(z) : 1.0;
            float timeDensity = 0.0;
            vec2 node = SingleFullEvent ? RadiusNearIntegrand(t, s, o, timeDensity, planning, recording)
                                       : NearRayIntegrand(t, s, o, planning);
            coordinateTime += weights[j] * jacobian * timeDensity;
            if (i == cutPanel)
                clippedSum += AngularPrefixWeight(j, weights[j], cutX) * jacobian * vec3(node, timeDensity);
            vec2 term = weights[j] * jacobian * node - compensation;
            precise vec2 next = value + term;
            compensation = (next - value) - term;
            value = next;
        }
        if (i == cutPanel)
        {
            vec3 point = RadiusReadPoint(ra, angularCut.x, -0.5 * abs(h) * clippedSum, s, sign(rb - ra),
                                         false, false, o, radiusQuery, recording);
            int slot = rb < ra ? StreamPointIndex++ : StreamPointIndex - 1;
            StreamPoints[slot] = vec4(angularCut.x, point);
        }
        if (i != cutPanel || rb > ra)
            StreamRecord(streamWindow, i, panels, ra, rb, za, h, vec3(value, coordinateTime),
                         s, o, false, false, radiusQuery, recording);
    }
    value *= -0.5 * abs(h);
    if (SingleFullEvent)
        radiusQuery.Prefix = RadiusReadPoint(ra, rb, vec3(value, -0.5 * abs(h) * coordinateTime),
            s, sign(rb - ra), false, o.HasRoot && rb == o.Root, o, radiusQuery, recording);
    float p0 = o.RootP;
    if (NearRootNeedsResidue(o, s))
    {
        float g0 = o.Side * o.RootDerivative;
        float ua = sqrt(o.EntryDistance >= 0.0 && ra == o.EntryR ? o.EntryDistance : max(0.0, o.Side * (ra - o.Root)));
        float ub = sqrt(max(0.0, o.Side * (rb - o.Root)));
        float logarithm = abs(log((abs(p0) + ub * sqrt(g0)) / (abs(p0) + ua * sqrt(g0))));
        value.y -= 2.0 * o.a * o.K / (s * g0) * logarithm;
    }
    if (o.a != 0.0)
        value.y -= o.a * s * sign(rb - ra) * NearRayPhaseChange(ra, rb, 1.0, o);
    return value;
}

// 在 P(r) 变号处拆开径向求积。
// 输入 ra、rb、o、Steps，返回拼合后的时长/相位；
// 避免同一表达式跨过相消严重的分支。
vec2 NearRaySegment(float ra, float rb, NearRayOrbit o, int Steps, RayPlanningState planning,
                    inout RadiusQueryState radiusQuery, inout SparseRecordState recording,
                    CurveSamplingState curveState)
{
    float z2 = o.E != 0.0 ? o.a * o.L / o.E - o.a * o.a : -1.0;
    float z = z2 > 0.0 ? sqrt(z2) : 0.0;
    vec2 cuts = rb > ra ? vec2(-z, z) : vec2(z, -z);
    vec2 value = vec2(0.0);
    float start = ra;
    int first = z2 > 0.0 && o.a != 0.0 ? 0 : 2;
    [[dont_unroll]] for (int i = first; i < 3; ++i)
    {
        float end = rb;
        if (i < 2)
        {
            end = cuts[i];
            if (end <= min(ra, rb) || end >= max(ra, rb))
                continue;
        }
        value += NearRayPiece(start, end, o, Steps, planning, radiusQuery, recording, curveState);
        start = end;
    }
    return value;
}

// 100Rs 外尾段的被积函数。
// 输入 x、是否转向正则化 rooted、o 和 Boundary，返回 Mino、拖拽相位、换系角三项密度。
vec3 SeparatedTailValue(float x, bool rooted, NearRayOrbit o, float Boundary, inout SparseRecordState recording)
{
    float inverseR = x;
    vec3 radial = rooted ? FarRootRadius(x, o, Boundary) : vec3(0.0);
    float r = rooted ? o.Side * radial.x : o.Side / inverseR;
    float r2a2 = r * r + o.a * o.a;
    vec2 fade = TransportFade(r);
    float scale = 1.0 + 0.5 * fade.y;
    float massTerm = (r - o.Q2) * fade.x;
    float delta = r2a2 - massTerm;
    float p = o.E * r2a2 - o.a * o.L;
    float root = rooted ? radial.y : sqrt(p * p - delta * o.K);
    float quotient = o.K / (p + sign(o.E) * root);

    // 变量 Jacobian 与 1/√R 合并，转向端点不再分别计算 0 和无穷。
    float gamma = scale * (rooted ? radial.z : 1.0 / (inverseR * inverseR * root));
    float phase = o.a * (massTerm * quotient - o.a * o.L) / r2a2;
    float chart = rooted ? -2.0 * o.Side * o.a * massTerm * radial.y * radial.z / (delta * r2a2)
                         : -2.0 * o.Side * o.a * massTerm / (inverseR * inverseR * delta * r2a2);
    if (recording.Recording)
        recording.TailTime =
            gamma * (r2a2 * quotient + o.a * o.L - o.a * o.a * o.E) - SparseFarTimeDensity(r, 1.0, rooted, o);
    else if (SingleFullEvent)
        recording.TailTime = gamma * (r2a2 * quotient + o.a * o.L - o.a * o.a * o.E);
    return vec3(gamma, phase * gamma, scale * chart);
}

// 计算从近区边界到外边界的尾段。
// 输入 o、Boundary，返回三项径向积分；
// 1/|r| 用于远场，近转向端点改用半角参数。
vec3 SeparatedTail(NearRayOrbit o, float Boundary, RayPlanningState planning, inout RadiusQueryState radiusQuery,
                   inout SparseRecordState recording, CurveSamplingState curveState)
{
    const vec4 Nodes = vec4(-0.8611363115940526, -0.3399810435848563, 0.3399810435848563, 0.8611363115940526);
    const vec4 Weights = vec4(0.3478548451374539, 0.6521451548625461, 0.6521451548625461, 0.3478548451374539);
    bool rooted = o.HasRoot && o.Side * o.Root > 95.0;
    int count = int(ceil((rooted ? 4.0 : 8.0) * max(iQuality, 1.0)));
    float start = rooted ? FarRootParameter(100.0, o) : 0.01;
    float finish = rooted ? FarRootParameter(Boundary, o) : 1.0 / Boundary;
    float h = (finish - start) / float(count);
    vec3 integral = vec3(0.0);
    float sparseTime = 0.0;
    if (SingleFullEvent) RadiusBeginPiece(o.Side * 100.0, 1.0, o, radiusQuery, recording);
    if (recording.Recording && o.Side > 0.0)
    {
        RadiusBeginPiece(100.0, 1.0, o, radiusQuery, recording);
        SparseFarBegin(100.0, Boundary, start, h, count, rooted, o, planning, recording, curveState);
    }
    else
        recording.CurrentLeg = -1;
    vec2 angularCut;
    StreamWindow streamWindow = StreamBegin(o.Side * 100.0, o.Side * Boundary, start, h, count,
                                            true, rooted, o, radiusQuery, angularCut);
    for (int i = 0; i < count; i++)
    {
        float middle = start + (float(i) + 0.5) * h;
        vec3 sparsePrefix = vec3(integral.xy, sparseTime);
        bool sparsePanel = SparsePanelActive(i, count, recording);
        for (int j = 0; j < 4; j++)
        {
            vec3 value = SeparatedTailValue(middle + 0.5 * h * Nodes[j], rooted, o, Boundary, recording);
            integral += Weights[j] * value;
            if (recording.Recording || SingleFullEvent)
                sparseTime += Weights[j] * recording.TailTime;
            if (sparsePanel)
                radiusStorage.Values[j] = vec3(value.xy, recording.TailTime);
        }
        StreamRecord(streamWindow, i, count, o.Side * 100.0, o.Side * Boundary, start, h,
                     vec3(integral.xy, sparseTime), 1.0, o, true, rooted, radiusQuery, recording);
        if (sparsePanel)
            SparseReadPanel(100.0, Boundary, h, i, count, sparsePrefix, vec3(integral.xy, sparseTime), 1.0, o, true, 4,
                            planning, radiusQuery, recording, curveState);
    }
    if (SingleFullEvent)
        radiusQuery.Prefix = RadiusReadPoint(o.Side * 100.0, o.Side * Boundary,
            -0.5 * abs(h) * vec3(integral.xy, sparseTime), 1.0, o.Side, true, false,
            o, radiusQuery, recording);
    return -0.5 * abs(h) * integral;
}

// 输入单调段两端及追迹方向，返回转向参数的起点和终点。
vec2 FarLegParameters(float ra, float rb, float direction, NearRayOrbit o)
{
    float root = abs(o.Root);
    vec2 radius = abs(vec2(ra, rb));
    vec2 distance = max(vec2(0.0), radius - root);
    if (o.FarExitDistance >= 0.0)
    {
        if (o.EntryDistance >= 0.0 && ra == o.EntryR)
            distance.x = o.EntryDistance;
        if (direction == o.Side)
            distance.y = o.FarExitDistance;
    }
    if (o.Side * o.Root < 0.0)
        return 1.0 - sqrt(max(vec2(0.0), (root - radius) / (root + radius)));
    return (2.0 * root) / (radius + root + sqrt(distance * (radius + root)));
}

// 淡出区单调径向段的 Gauss 求积。
// 输入 ra、rb、o、Boundary，返回反向追光的 Mino 时长与相位增量。
vec2 FarRaySegment(float ra, float rb, float direction, NearRayOrbit o, float Boundary, RayPlanningState planning,
                   inout RadiusQueryState radiusQuery, inout SparseRecordState recording, CurveSamplingState curveState)
{
    if (ra == rb && o.FarExitDistance < 0.0)
        return vec2(0.0);
    const float nodes[8] = float[8](-0.9602898564975362, -0.7966664774136267, -0.5255324099163290, -0.1834346424956498,
                                    0.1834346424956498, 0.5255324099163290, 0.7966664774136267, 0.9602898564975362);
    const float weights[8] = float[8](0.1012285362903763, 0.2223810344533745, 0.3137066458778873, 0.3626837833783620,
                                      0.3626837833783620, 0.3137066458778873, 0.2223810344533745, 0.1012285362903763);
    bool rooted = o.HasRoot && sign(ra + rb) == sign(o.Root) && abs(o.Root) > 0.5 * min(abs(ra), abs(rb));
    float side = sign(ra + rb);
    vec2 limits = rooted ? FarLegParameters(ra, rb, direction, o) : 1.0 / abs(vec2(ra, rb));
    float start = limits.x, finish = limits.y;
    int panels = int(ceil(2.0 * max(iQuality, 1.0)));
    float h = (finish - start) / float(panels);
    vec2 integral = vec2(0.0);
    float queryTime = 0.0;
    if (radiusQuery.Queries || recording.Recording || SingleFullEvent)
        RadiusBeginPiece(ra, 1.0, o, radiusQuery, recording);
    SparseFarBegin(ra, rb, start, h, panels, rooted, o, planning, recording, curveState);
    vec2 angularCut;
    StreamWindow streamWindow = StreamBegin(ra, rb, start, h, panels, true, rooted, o, radiusQuery, angularCut);
    for (int i = 0; i < panels; i++)
    {
        vec3 sparsePrefix = vec3(integral, queryTime);
        bool sparsePanel = SparsePanelActive(i, panels, recording);
        float middle = start + (float(i) + 0.5) * h;
        for (int j = 0; j < 8; j++)
        {
            float t = middle + 0.5 * h * nodes[j];
            vec3 node = SharedFarRadius(t, rooted, side, o, Boundary);
            float r = node.x, radial = node.y, weight = node.z;
            float velocity = -direction * radial;
            float mass = (r - o.Q2) * TransportFade(r).x;
            float radius2 = r * r + o.a * o.a;
            float p = fma(o.E, r * r, o.a * fma(o.a, o.E, -o.L));
            float f = abs(p - velocity) > abs(p + velocity) ? o.K / (p - velocity) : (p + velocity) / (radius2 - mass);
            float phase = o.a * (mass * f - o.a * o.L) / radius2;
            float ft = recording.Recording ? f : o.K / (p + (o.E < 0.0 ? -radial : radial));
            float timeDensity = weight * (radius2 * ft + o.a * o.L - o.a * o.a * o.E);
            if (recording.Recording)
                timeDensity -= SparseFarTimeDensity(r, direction, rooted, o);
            if (sparsePanel)
                radiusStorage.Values[j] = vec3(weight, weight * phase, timeDensity);
            integral += weights[j] * weight * vec2(1.0, phase);
            if ((radiusQuery.Queries && o.a != 0.0) || recording.Recording || SingleFullEvent)
                queryTime += weights[j] * timeDensity;
        }
        StreamRecord(streamWindow, i, panels, ra, rb, start, h, vec3(integral, queryTime),
                     1.0, o, true, rooted, radiusQuery, recording);
        if (sparsePanel)
            SparseReadPanel(ra, rb, h, i, panels, sparsePrefix, vec3(integral, queryTime), 1.0, o, true, 8, planning,
                            radiusQuery, recording, curveState);
    }
    if (radiusQuery.Queries || recording.Recording || SingleFullEvent)
        radiusQuery.Prefix = RadiusReadPoint(ra, rb, -0.5 * abs(h) * vec3(integral, queryTime), 1.0, direction,
                                             true, false, o, radiusQuery, recording);
    if (recording.Recording)
        radiusQuery.Prefix.z +=
            SparseFarTimePrimitive(rb, direction, rooted, o) - SparseFarTimePrimitive(ra, direction, rooted, o);
    return -0.5 * abs(h) * integral;
}

// Bernstein 系数全为正时，整个区间的径向势为正，抵达终止半径前不会转向。

// 用径向势的 Bernstein 系数证明区间内无转向。
// 输入当前位置 r、终止半径 limit、o 和动量 P，返回是否可直接抵达；
// false 不代表一定不能抵达。
bool ReachesTermination(float r, float limit, NearRayOrbit o, vec4 P, RayPlanningState planning)
{
    float h = r - limit, e2 = o.E * o.E;
    float c0 = NearRayPotential(limit, o, planning);
    float c1 = h * fma(4.0 * e2 * limit * limit + 2.0 * o.B, limit, o.K);
    float c2 = h * h * (6.0 * e2 * limit * limit + o.B);
    float c3 = 4.0 * e2 * limit * h * h * h;
    vec4 coefficients = vec4(c0, c0 + 0.25 * c1, c0 + 0.5 * c1 + c2 / 6.0, c0 + 0.75 * c1 + 0.5 * c2 + 0.25 * c3);
    float radius2 = r * r + o.a * o.a;
    float scale =
        dot(P.xyz, P.xyz) * radius2 * radius2 + e2 * r * r * r * r + abs(o.B) * r * r + abs(o.K * r) + abs(o.C);
    float error = 2e-5 * scale;
    return all(greaterThan(coefficients, vec4(error))) && NearRayPotential(r, o, planning) > error;
}

// 视界连通的有限允许区间，在下一张同名区域入口结束。
// 夹层的两条径向支对应不同区域；换 KS 系不计作换区。
bool SharedRegionReturn(float r, float direction, vec2 bounds, float a, float Q2, out float end, out float endDirection)
{
    end = 0.0;
    endDirection = direction;
    if (iWhitehole != 1 || a * a + Q2 > 0.25)
        return false;
    vec2 horizons = KerrHorizonRadii(a, Q2);
    if (bounds.x > horizons.y || bounds.y < horizons.x)
        return false;
    if (r >= horizons.x)
    {
        end = horizons.x;
        endDirection = 1.0;
    }
    else if (r <= horizons.y)
    {
        end = horizons.y;
        endDirection = -1.0;
    }
    else
    {
        end = direction > 0.0 ? horizons.y : horizons.x;
    }
    return true;
}


// 选择束缚轨道的下一段转向行程。
// 输入 ra、方向和允许区间 bounds，更新 o 并输出 rb，返回该段是否可构造。
bool SharedBoundedLeg(inout NearRayOrbit o, float ra, float direction, vec2 bounds, out float rb)
{
    float middle = 0.5 * (bounds.x + bounds.y);
    bool lower = ra < middle || (ra == middle && direction < 0.0);
    o.HasRoot = true;
    o.Side = lower ? 1.0 : -1.0;
    o.Root = lower ? bounds.x : bounds.y;
    o.HorizonOffset = -1.0;
    o.EntryDistance = -1.0;
    o.FarExitDistance = -1.0;
    SharedRootParameters(o);
    if (1.0 - 4.0 * (o.a * o.a + o.Q2) == 0.0)
        ExtremalRootState(o);
    o.Scale = o.Side * o.RootDerivative / max(abs(6.0 * o.E * o.E * o.Root * o.Root + o.B), o.E * o.E);
    o.Width = 0.0;
    rb = direction == o.Side ? middle : o.Root;
    // 在严格 KN / 淡出边界切段；两种读出共享同一个游标。
    if ((ra - 100.0) * (rb - 100.0) < 0.0)
        rb = 100.0;
    if ((ra + 100.0) * (rb + 100.0) < 0.0)
        rb = -100.0;
    if (abs(o.Root) > 100.0)
    {
        o.RootP = o.E * (o.Root * o.Root + o.a * o.a) - o.a * o.L;
        o.RootDerivative = FarRadialPotential(o.Root, o).y;
        o.Scale = 1.0;
        if (abs(ra) <= 100.0 && abs(rb) <= 100.0)
        {
            o.HasRoot = false;
            o.Scale = o.E != 0.0 ? sqrt(1.0 + abs(o.B / (o.E * o.E)))
                                  : sqrt(max(1.0, abs(o.C / o.B)));
        }
    }
    return o.Scale > 0.0;
}

// 为有限允许区间准备有序读出计划。
// 输入 o、r、方向、bounds、N、W、Carter，写入本条光线的径向/球面计划及就绪标记。
void SharedBoundedBegin(NearRayOrbit o, float r, float direction, vec2 bounds, vec3 N, vec3 W, float Carter,
                        bool hasTermination, float termination, inout RayPlanningState planning,
                        inout RadiusQueryState radiusQuery, inout SparseRecordState recording,
                        CurveSamplingState curveState)
{
    recording.Recording = false;
    radialPlan.Orbit = o;
    radialPlan.Bounded = true;
    StreamBounded = true;
    radialPlan.StopTurns = 3;
    radialPlan.RegionReturn =
        SharedRegionReturn(r, direction, bounds, o.a, o.Q2, radialPlan.ReturnR, radialPlan.ReturnDirection);
    // 保持原求积节点和球面步长，消费端在回区后停止读取。
    radialPlan.FiniteEnd = false;
    radialPlan.Bounds = bounds;
    radialPlan.Direction = direction;
    radialPlan.CameraR = r;
    radialPlan.FarOnly = false;
    radialPlan.Steps = int(ceil(64.0 * max(iQuality, 1.0)));
    radialPlan.Steps += radialPlan.Steps % 2;
    float gamma = 0.0;
    int turns = 0, endHits = RadiusHitCapacity;
    for (int i = 0; i < 21 && turns < 3; i++)
    {
        float end;
        if (!SharedBoundedLeg(o, r, direction, bounds, end))
            return;
        bool far = abs(r) >= 100.0 && abs(end) >= 100.0;
        float boundary = TransportBoundary();
        gamma += far ? FarRaySegment(r, end, sign(end - r), o, boundary, planning, radiusQuery, recording, curveState).x
                     : NearRaySegment(r, end, o, radialPlan.Steps, planning, radiusQuery, recording, curveState).x;
        // r=0 等折返点未必有网格面，终止与回区仍须独立记录。
        bool terminalTurn = hasTermination && direction < 0.0 && end <= termination;
        bool returnedAtTurn = radialPlan.RegionReturn && o.a == 0.0 && o.Q2 == 0.0 && end == radialPlan.ReturnR &&
                              -direction == radialPlan.ReturnDirection;
        if (end == o.Root && (terminalTurn || returnedAtTurn))
        {
            radialPlan.StopTurns = min(radialPlan.StopTurns, turns + 1);
            endHits = min(endHits, radiusQuery.HitCount);
        }
        r = end;
        if (r == o.Root)
        {
            turns++;
            direction = -direction;
            if (r == 0.0 && (o.a == 0.0 || (N.y == 0.0 && W.y == 0.0)))
            {
                radialPlan.StopTurns = turns;
                break; // 球对称中心或赤道奇环是真正终点，不能当成可反射面。
            }
        }
    }
    if (isnan(gamma) || isinf(gamma) || gamma >= 0.0)
        return;
    int count = max(40, int(ceil(32.0 * abs(gamma) * sqrt(dot(W, W) + o.a * o.a * o.E * o.E) * max(iQuality, 1.0))));
    observation.Angular.N = N;
    observation.Angular.W = W;
    observation.Angular.H = gamma / float(count);
    observation.Angular.Gamma = gamma;
    observation.Angular.AE2 = o.a * o.a * o.E * o.E;
    observation.Angular.Norm = Carter + o.L * o.L;
    StreamSpeed = length(W);
    observation.Angular.Index = 0;
    observation.Angular.Count = count;
    observation.Angular.PolarIntegral = 0.0;
    SharedAngularStep(N, W, observation.Angular.H, observation.Angular.AE2, observation.Angular.Norm,
                      observation.Angular.NextN, observation.Angular.NextW);
    radiusQuery.HitCount = min(radiusQuery.HitCount, endHits);
    planning.PlanReady = true;
    radiusQuery.QueriesReady = radiusQuery.Queries;
}

// 全程分离求积：先径向总量，再按总 Mino 时长推进球面。
// 输入/更新 X、P、系方向和空间侧，输入度规/终止参数，输出穿越与转向次数；
// 返回 1 逸出、2 终止；负值保留为实验失败诊断，不切换积分器。
// planning.Request 时同时准备沿途计划。
// R=R'=0 且 dr/dλ=0 的球轨道：径向无需积分，只有线性的径向读出项。
// F 独立保留，覆盖 E=L=K=0 的视界生成线；这些守恒量不能确定其仿射归一化。
void BeginStationaryPlan(NearRayOrbit o, float r, vec3 N, vec3 W, float carter,
                         RayEndpoint endpoint, inout RayPlanningState planning,
                         inout RadiusQueryState radiusQuery, inout SparseRecordState recording)
{
    o.HasRoot = false;
    float radius = sqrt(r * r + o.a * o.a);
    float p = o.E * radius * radius - o.a * o.L;
    float pr = dot(endpoint.Covector.xyz, vec3(r / radius, 1.0, r / radius) * N);
    radialPlan.Stationary = true;
    radialPlan.StationaryF = (endpoint.Outgoing ? -1.0 : 1.0) * pr + p / (radius * radius);
    radialPlan.Orbit = o;
    radialPlan.CameraR = r;
    radialPlan.RegionReturn = false;
    radialPlan.Bounded = true;
    recording.Recording = false;
    recording.Ready = false;
    radiusQuery.Queries = false;
    radiusQuery.QueriesReady = false;

    float speed = sqrt(max(0.0, dot(W, W) + o.a * o.a * o.E * o.E));
    // 无限束缚轨道保留显式绘制预算，等于原 8192 步对应的 256rad；不冒充逸出。
    float duration = -256.0 / max(speed, 1.0);
    int count = max(40, int(ceil(32.0 * abs(duration) * speed * max(iQuality, 1.0))));
    observation.Angular.N = N;
    observation.Angular.W = W;
    observation.Angular.AE2 = o.a * o.a * o.E * o.E;
    observation.Angular.Norm = carter + o.L * o.L;
    observation.Angular.H = duration / float(count);
    observation.Angular.Gamma = duration;
    StreamSpeed = length(W);
    observation.Angular.Index = 0;
    observation.Angular.Count = count;
    observation.Angular.PolarIntegral = 0.0;
    SharedAngularStep(N, W, observation.Angular.H, observation.Angular.AE2, observation.Angular.Norm,
                      observation.Angular.NextN, observation.Angular.NextW);
    planning.PlanReady = true;
}

// X处的BL半径为r。B²-|X|²+a²(1-Y²/B²)=(B²-r²)(1+a²Y²/(B²r²))。
// 输入KS空间坐标、|r|、a和外边界B，返回B-|r|。
float FarBoundaryGap(vec3 X, float r, float a, float B)
{
    vec2 x = vec2(X.x, 0.0);
    vec2 y = vec2(X.y, 0.0);
    vec2 z = vec2(X.z, 0.0);
    vec2 b = vec2(B, 0.0);
    vec2 d = PairAdd(PairMul(b, b), -PairMul(x, x));
    d = PairAdd(d, -PairMul(y, y));
    d = PairAdd(d, -PairMul(z, z));
    float c = X.y / B;
    float k = a * c / r;
    return (d.x + a * a * (1.0 - c * c)) / ((B + r) * (1.0 + k * k));
}

// 外包球与r=B的扁球之间是平直时空。光线错过扁球时，沿直线到球面另一端。
// 输入协变动量P、a、B和半径差gap。只走平直段时更新事件X，返回true。
bool CrossFlatCap(inout vec4 X, vec4 P, float a, float B, float gap)
{
    vec3 direction = normalize(P.xyz);
    float b = dot(X.xyz, direction);
    float dy = a * direction.y / B;
    float y = a * X.y / B;
    float along = b + dy * y;
    float height = gap * (2.0 * B - gap) * (1.0 + y * y / ((B - gap) * (B - gap)));
    if (along > 0.0 && along * along + (1.0 + dy * dy) * height > 0.0)
        return false;

    float distance = b + sqrt(max(0.0, b * b + height + y * y));
    X -= max(distance, 0.0) * vec4(direction, -sign(P.w));
    return true;
}


int SeparatedFullEndpoint(inout RayEndpoint endpoint, float a, float Q2, float E, KerrGeometry geo, float Dr,
                          bool HasTermination, float Termination, float Boundary, out int Crossings, out int Turns,
                          RayObservation rayObservation, inout RayPlanningState planning, inout RadiusQueryState radiusQuery,
                          inout SparseRecordState recording, CurveSamplingState curveState)
{
    planning.PlanReady = false;
    radialPlan.RegionReturn = false;
    radialPlan.Stationary = false;
    radiusQuery.QueriesReady = false;
    bool deferredTermination = false;
    Crossings = 0;
    Turns = 0;
    // 球对称的 ingoing 主零方向满足 l·P=0，KS 事件是一条精确直线。
    // 外行追光无需把零角动量的四重根送入通用转向点求积。
    if (!planning.Request && a == 0.0 && !endpoint.Outgoing && geo.r > 0.0
        && geo.r <= Boundary && Dr < 0.0 && dot(geo.l_up, endpoint.Covector) == 0.0)
    {
        endpoint.Position.xyz *= Boundary / geo.r;
        endpoint.Position.w -= Boundary - geo.r;
        return 1;
    }
    if (HasTermination && geo.r < Termination)
    {
        planning.Request = false;
        return 2;
    }
    if (geo.r == 0.0 && (a == 0.0 || dot(endpoint.Position.xz, endpoint.Position.xz) >= a * a))
    {
        planning.Request = false;
        return 2; // Σ=0：真正的曲率奇点。
    }
    if (abs(geo.r) > 100.0 && endpoint.Outgoing)
    {
        TransportChart(endpoint.Position, endpoint.Side, endpoint.Covector, CONST_M, a, Q2, true);
        endpoint.Outgoing = false;
    }
    float r0 = SeparatedStartRadius(geo.r, a, Q2, rayObservation.RayReady);
    float outerGap = Boundary - abs(r0);
    if (abs(outerGap) < 0.01 * Boundary)
    {
        outerGap = FarBoundaryGap(endpoint.Position.xyz, abs(r0), a, Boundary);
        if (outerGap <= 0.0 && CrossFlatCap(endpoint.Position, endpoint.Covector, a, Boundary, outerGap))
        {
            planning.Request = false;
            endpoint.OnSphere = true;
            return 1;
        }
    }
    StreamReset(r0, a, Q2);
    float radius = sqrt(r0 * r0 + a * a);
    vec3  N      = SeparatedInputDirection(endpoint.Position.xyz, r0, a);
    // 提前终止判定与后面的径向计划使用同一组相机初值。
    vec3 W = rayObservation.RayReady ? rayObservation.RayW : endpoint.Covector.xyz * vec3(radius, r0, radius);
    if (rayObservation.RayReady) Dr = rayObservation.RayDr;
    W -= dot(N, W) * N;
    vec3 J = cross(N, W);
    float Carter = dot(J.xz, J.xz) - a * a * E * E * N.y * N.y;
    NearRayOrbit o;
    o.a = a;
    o.Q2 = Q2;
    o.E = E;
    o.L = J.y;
    o.K = Carter + (J.y - a * E) * (J.y - a * E);
    o.B = 2.0 * a * E * (a * E - J.y) - o.K;
    o.C = -(a * a * Carter + Q2 * o.K);
    if (HasTermination && Termination >= 0.5 && r0 > Termination && r0 < 100.0 && !planning.Request && Dr > 0.0)
    {
        float sigma = r0 * r0 + a * a * N.y * N.y;
        o.HalfP = RadialHalfP(o, r0, sigma * Dr, dot(geo.l_up, endpoint.Covector),
                              endpoint.Outgoing, rayObservation.RayReady);
        if (ReachesTermination(r0, Termination, o, endpoint.Covector, planning))
            return 2;
    }

    // 先统一高精度初始守恒量，再用同一径向势分类转向、逃逸与有限允许区间。
    vec3 accurate;
    InitializeSeparatedRay(endpoint.Position.xyz, endpoint.Covector, a, Q2, endpoint.Side, endpoint.Outgoing, r0, N, W,
                           accurate, Dr, rayObservation);
    J.y = accurate.x;
    Carter = accurate.y;
    if (planning.Request)
    {
        observation.Last.Orbit.R          = r0;
        observation.Last.Orbit.V          = Dr * (r0 * r0 + a * a * N.y * N.y);
        observation.Last.Orbit.Gamma      = 0.0;
        observation.Last.Readout.Phase    = 0.0;
        observation.Last.Readout.Time     = endpoint.Position.w;
        observation.Last.Readout.Outgoing = endpoint.Outgoing;
        observation.Crossings = 0;
        observation.Inside = r0 < KerrHorizonRadii(a, Q2).y;
    }
    if (radiusQuery.Queries || recording.Requested || SingleFullEvent)
    {
        radiusQuery.Prefix   = vec3(0.0, 0.0, a == 0.0 && !recording.Requested && !SingleFullEvent ? 0.0 : endpoint.Position.w);
        radiusQuery.Outgoing = endpoint.Outgoing;
    }
    o.L = accurate.x;
    o.K = accurate.z;
    o.B = 2.0 * a * E * (a * E - o.L) - o.K;
    o.C = -(a * a * Carter + Q2 * o.K);
    float sigma0 = r0 * r0 + a * a * N.y * N.y;
    o.HalfP = RadialHalfP(o, r0, sigma0 * Dr, dot(geo.l_up, endpoint.Covector),
                          endpoint.Outgoing, rayObservation.RayReady);
    if (HasZeroEnergyReadout(o))
    {
        ChartShift origin = RadialChartShift(r0, CONST_M, a, Q2);
        float chart = endpoint.Outgoing ? -1.0 : 1.0;
        radialPlan.ZeroEnergyPhaseOrigin = -0.5 * chart * origin.Phase;
        radialPlan.ZeroEnergyTimeOrigin = endpoint.Position.w - 0.5 * chart * origin.Time;
        radiusQuery.Queries = false;
    }
    float initialPotential = NearRayPotential(r0, o, planning);
    float initialSlope = fma(4.0 * E * E * r0 * r0 + 2.0 * o.B, r0, o.K);
    float potentialScale = E * E * r0 * r0 * r0 * r0 + abs(o.B) * r0 * r0 + abs(o.K * r0) + abs(o.C);
    if (Dr == 0.0 && abs(initialPotential) <= 2e-7 * potentialScale &&
        abs(initialSlope) * max(abs(r0), 1e-3) <= 2e-7 * potentialScale)
    {
        if (planning.Request)
            BeginStationaryPlan(o, r0, N, W, Carter, endpoint, planning, radiusQuery, recording);
        return 2;
    }
    bool criticalApproach = 1.0 - 4.0 * (a * a + Q2) == 0.0 &&
        o.HalfP == 0.0 && E * E > o.K && (r0 - 0.5) * Dr > 0.0;
    float lower, upper;
    bool simpleFar = a * a + abs(Q2) <= 100.0;
    if (simpleFar && abs(r0) >= 100.0 && FarRadialPotential(sign(r0) * 100.0, o).x <= 0.0)
    {
        float root = OuterTurningRadius(o, sign(r0));
        lower = r0 > 0.0 ? root : -1e30;
        upper = r0 > 0.0 ? 1e30 : root;
        o.BoundedInterval = false;
        o.Bottleneck = 0.0;
        o.Width = 1e30;
    }
    else
    {
        NearRayRootBounds(r0, o, 100.0, lower, upper, planning);
        if (!simpleFar)
            ExtendFarBounds(r0, o, Boundary, lower, upper);
    }
    o.FarExitDistance = -1.0;
    o.EntryR = r0;
    o.EntryDistance = -1.0;
    if (criticalApproach)
    {
        // 渐近支到不了另一端的普通转向点，不能当作有限区间反复弹回。
        lower = r0 > 0.5 ? 0.5 : -1e30;
        upper = r0 < 0.5 ? 0.5 : 1e30;
    }
    bool hasLower = lower > -1e20, hasUpper = upper < 1e20;
    if (hasLower && hasUpper)
    {
        // 初始标架和 quartic 的舍入可能把转向点上的相机放入禁区。
        float potential = NearRayPotential(r0, o, planning);
        // 有限允许区间没有无穷远出口；纯光路不必绕行到转向计数上限。
        if (o.BoundedInterval || (lower < upper && NearRayPotential(0.5 * (lower + upper), o, planning) > 0.0))
        {
            if (planning.Request && !SharedSampleDetails(lower, upper))
                planning.Request = false;
            if (planning.Request)
                SharedBoundedBegin(o, r0, Dr > 0.0 ? -1.0 : 1.0, vec2(lower, upper), N, W, Carter, HasTermination,
                                   Termination, planning, radiusQuery, recording, curveState);
            return 2;
        }
        float errorBound = 8.0e-6 * (E * E * r0 * r0 * r0 * r0 + abs(o.B) * r0 * r0 + abs(o.K * r0) + abs(o.C));
        if (abs(potential) <= errorBound)
        {
            float nearest = abs(r0 - lower) < abs(upper - r0) ? lower : upper;
            float derivative = (4.0 * E * E * nearest * nearest + 2.0 * o.B) * nearest + o.K;
            if (derivative > 0.0)
            {
                lower = nearest;
                hasUpper = false;
            }
            else
            {
                upper = nearest;
                hasLower = false;
            }
        }
        else
            return 0;
    }
    float direction = Dr > 0.0 ? -1.0 : 1.0;
    o.HasRoot = hasLower || hasUpper;
    o.Side = hasLower ? 1.0 : (hasUpper ? -1.0 : direction);
    o.Root = hasLower ? lower : upper;
    o.RootP = 0.0;
    o.RootDerivative = 0.0;
    o.HorizonOffset = -1.0;
    float gap2 = 1.0 - 4.0 * (a * a + Q2);
    if (o.HasRoot)
    {
        o.RootP = fma(E * (o.Root - 0.5), 0.5 + o.Root, o.HalfP);
        o.RootDerivative = fma(4.0 * E * o.Root, o.RootP, (1.0 - 2.0 * o.Root) * o.K);
        if (gap2 > 0.0 && o.Side > 0.0)
        {
            float gap = sqrt(gap2), rm = (a * a + Q2) / (0.5 * (1.0 + gap));
            float hp = E * (rm * rm + a * a) - a * o.L;
            if (abs(o.Root - rm) < 0.01 * gap && hp * hp < 0.0025 * gap * gap * o.K &&
                abs(4.0 * E * rm * hp) < 0.5 * gap * o.K)
            {
                float delta = hp * hp / (gap * o.K + 4.0 * E * rm * hp);
                for (int i = 0; i < 4; i++)
                {
                    o.Root = rm - delta;
                    o.RootP = hp - E * delta * (rm + o.Root);
                    o.RootDerivative = 4.0 * E * o.Root * o.RootP + (gap + 2.0 * delta) * o.K;
                    delta += (o.RootP * o.RootP - delta * (gap + delta) * o.K) / o.RootDerivative;
                }
                o.Root = rm - delta;
                o.RootP = hp - E * delta * (rm + o.Root);
                o.RootDerivative = 4.0 * E * o.Root * o.RootP + (gap + 2.0 * delta) * o.K;
                o.HorizonOffset = delta;
            }
        }
    }
    if (o.HasRoot && gap2 == 0.0)
        ExtremalRootState(o);
    if (o.HasRoot && abs(o.Root) > 100.0)
        o.RootDerivative = FarRadialPotential(o.Root, o).y;
    // 擦过转向点时用Σ²(dr/dλ)²还原半径差，再求出到外边界的距离。
    if (simpleFar && o.HasRoot && abs(r0) >= 100.0 && abs(r0 - o.Root) < 0.1 * abs(r0))
    {
        float v = sigma0 * Dr;
        o.EntryDistance = v * v / FarRootQuotient(abs(r0), o, Boundary);
        o.FarExitDistance = outerGap + o.EntryDistance;
        o.Root = o.Side * (abs(r0) - o.EntryDistance);
    }
    else if (abs(r0) < 100.0 && o.HasRoot && abs(r0 - o.Root) < 0.001 * max(abs(r0), 1e-3))
    {
        float velocity2 = sigma0 * sigma0 * Dr * Dr;
        float slope = o.Side * o.RootDerivative;
        float distance = velocity2 / slope;
        if (slope > 0.0 && distance < 0.002 * max(abs(r0), 1e-3))
        {
            float b = 6.0 * E * E * o.Root * o.Root + o.B;
            float c = 4.0 * o.Side * E * E * o.Root;
            for (int i = 0; i < 3; i++)
            {
                float g = slope + distance * (b + distance * (c + E * E * distance));
                float dg = slope + distance * (2.0 * b + distance * (3.0 * c + 4.0 * E * E * distance));
                distance -= (distance * g - velocity2) / dg;
            }
            r0 = o.Root + o.Side * distance;
            o.EntryR = r0;
            o.EntryDistance = max(distance, 0.0);
        }
    }
    // 追光方向若朝向允许区间的根，先到根，再沿另一径向支离开。
    bool turn = o.HasRoot && direction != o.Side;
    bool FarOnly = abs(r0) >= 100.0 && sign(r0) == o.Side && (!turn || abs(o.Root) >= 100.0);
    if (FarOnly)
        radiusQuery.Queries = false;
    // 网格使用交点查询或流式读出，不记录体积材质锚点。
    recording.Recording = false;
    recording.Inside = r0 < KerrHorizonRadii(a, Q2).y;
    vec2 entry = vec2(0.0);
    if (abs(r0) > 100.0 && !FarOnly)
    {
        entry = FarRaySegment(r0, sign(r0) * 100.0, -sign(r0), o, Boundary, planning, radiusQuery, recording, curveState);
        r0 = sign(r0) * 100.0;
    }
    float exitR = o.Side * (FarOnly ? Boundary : 100.0);
    float minimumR = turn ? min(r0, min(o.Root, exitR)) : min(r0, exitR);
    float maximumR = turn ? max(r0, max(o.Root, exitR)) : max(r0, exitR);
    if (planning.Request && !SharedSampleDetails(min(minimumR, o.EntryR), max(maximumR, o.EntryR)))
        planning.Request = false;
    if (!planning.Request)
        recording.Recording = false;
    if (criticalApproach)
    {
        deferredTermination = true;
        turn = false;
        exitR = r0 > 0.5 ? uintBitsToFloat(floatBitsToUint(0.5) + 1u)
                         : uintBitsToFloat(floatBitsToUint(0.5) - 1u);
    }
    if (HasTermination && minimumR < Termination)
    {
        if (!planning.Request)
            return 2;
        deferredTermination = true;
        turn = false;
        exitR = Termination;
    }
    // 有限区间不经过重根时，根坐标的尺度为零，直接用原有的常规坐标求积。
    // 渐近临界支保留原专用的重根读出。
    if (deferredTermination && !criticalApproach && o.HasRoot && o.RootDerivative == 0.0 &&
        E != 0.0 && o.Side * (r0 - o.Root) > 0.0 && o.Side * (exitR - o.Root) > 0.0)
        o.HasRoot = false;
    o.Scale = 1.0;
    o.Width = 0.0;
    if (o.HasRoot && !FarOnly)
    {
        float derivative = o.RootDerivative;
        float curvature = abs(6.0 * E * E * o.Root * o.Root + o.B);
        o.Scale = o.Side * derivative / max(curvature, E * E);
        if (gap2 == 0.0 && o.Root == 0.5 && derivative == 0.0)
            o.Scale = 1.0; // 重根无需端点求积；只积分到可表示的单侧极限。
        if (o.Scale <= 0.0)
            return -2;
        o.Width = 0.0;
        float discriminant = -2.0 * o.Root * o.Root - 3.0 * o.B / (E * E);
        if (discriminant > 0.0)
        {
            float x = (sqrt(discriminant) - 4.0 * o.Side * o.Root) / 3.0;
            float traversedDistance = max(o.Side * (r0 - o.Root), o.Side * (exitR - o.Root));
            if (x > 0.0 && x <= traversedDistance)
            {
                float g = o.Side * derivative +
                          x * (6.0 * E * E * o.Root * o.Root + o.B + x * (4.0 * o.Side * E * E * o.Root + E * E * x));
                if (x > 0.001 * max(abs(o.Root), 1e-3) && abs(g) < 8e-6 * (abs(derivative) + abs(x * o.B)))
                    g = NearRayPotential(o.Root + o.Side * x, o, planning) / x;
                float second = 8.0 * o.Side * E * E * o.Root + 6.0 * E * E * x;
                if (g <= 0.0)
                    return -2;
                o.Bottleneck = asinh(sqrt(x / o.Scale));
                o.Width = sqrt(2.0 * g / second) / (2.0 * sqrt(x * (x + o.Scale)));
            }
        }
    }
    else if (!o.HasRoot)
    {
        o.Scale = sqrt(1.0 + abs(o.B / (E * E)));
        float r = o.Bottleneck;
        float second = 12.0 * E * E * r * r + 2.0 * o.B;
        o.Width = o.Width < 1e20 && o.Width > 0.0 && second > 0.0
                      ? sqrt(2.0 * o.Width / second) / (o.Scale + r * r / o.Scale)
                      : 0.0;
        o.Bottleneck = atan(r / o.Scale);
    }

    // 求积细分由光路与 quality 决定；沿途物体是否开启不参与此选择。
    int Steps = int(ceil(64.0 * max(iQuality, 1.0)));
    if (o.HasRoot && abs(o.Root) > 16.0 && abs(a) < 0.05 * abs(o.Root) && abs(Q2) < 0.01 * o.Root * o.Root)
        Steps = int(ceil(16.0 * max(iQuality, 1.0)));
    Steps += Steps % 2;
    if (planning.Request)
    {
        radialPlan.Bounded = false;
        radialPlan.FiniteEnd = deferredTermination;
        radialPlan.Orbit = o;
        radialPlan.CameraR = o.EntryR;
        radialPlan.NearStartR = r0;
        radialPlan.ExitR = exitR;
        radialPlan.FarOnly = FarOnly;
        radialPlan.Turn = turn;
        radialPlan.Steps = Steps;
    }

    // 径向总 Mino 时长决定随后球面积分的区间；拖拽相位独立在径向累计。
    vec2 integrals = vec2(0.0);
    [[dont_unroll]] for (int leg = 0; leg < (turn ? 2 : 1); ++leg)
    {
        float begin = leg == 0 ? r0 : o.Root;
        float finish = leg == 0 && turn ? o.Root : exitR;
        integrals += FarOnly
            ? FarRaySegment(begin, finish, leg == 0 ? direction : o.Side, o, Boundary, planning,
                            radiusQuery, recording, curveState)
            : NearRaySegment(begin, finish, o, Steps, planning, radiusQuery, recording, curveState);
        o.EntryDistance = -1.0;
    }
    float gamma = integrals.x;
    float startChart = endpoint.Outgoing ? -1.0 : 1.0;
    float radialP = E * (exitR * exitR + a * a) - a * J.y;
    float endChart = (radialP >= 0.0 ? 1.0 : -1.0) * o.Side;
    float phase;
    if (FarOnly)
        phase = integrals.y;
    else
    {
        phase = fma(-a * E, gamma, integrals.y);
        if (a != 0.0)
        {
            // atan(a,r) 在 r=0 连续；与原跨盘补偿相差至多整周。
            phase += a * NearRayPhaseChange(r0, exitR, startChart, o) +
                     atan(a, exitR) - startChart * atan(a, r0);
            if (startChart < 0.0)
                phase -= ChartOrigin(CONST_M, a, Q2).Phase;
        }
        vec3 tail =
            deferredTermination ? vec3(0.0) : SeparatedTail(o, Boundary, planning, radiusQuery, recording, curveState);
        gamma += tail.x;
        phase += tail.y;
        if (endChart < 0.0)
            phase += tail.z;
        gamma += entry.x;
        phase += entry.y;
    }
    exitR = o.Side * Boundary;
    radialP = E * (exitR * exitR + a * a) - a * J.y;
    if (deferredTermination)
        phase = 0.0;
    if (isnan(gamma) || isinf(gamma) || isnan(phase) || isinf(phase))
        return -2;

    if (SingleFullEvent) SingleExitRadialTime = radiusQuery.Prefix.z;

#ifdef NPGS_WORLD_RAY
    // 无沿途读出时不构造 observation.Angular，天空扫角直接取本次轨道的守恒量。
    float turnBound = abs(gamma) * sqrt(max(0.0, Carter + o.L * o.L + a * a * E * E));
    WorldPathTurn = vec4(0.0, 0.0, 0.0, turnBound);
#endif

    // 按总球面转角分配固定 RKN 步数，沿途读出重用该步序。
    int angularSteps = max(40, int(ceil(32.0 * abs(gamma) * sqrt(dot(W, W) + a * a * E * E) * max(iQuality, 1.0))));
    if (iDEBUG == 3 && (planning.Request || a != 0.0)) DiagnosticAngularSteps = angularSteps;
    if (planning.Request)
    {
        planning.PlanReady = true;
        observation.Angular.N = N;
        observation.Angular.W = W;
        observation.Angular.H = gamma / float(angularSteps);
        observation.Angular.Gamma = gamma;
        observation.Angular.AE2 = a * a * E * E;
        observation.Angular.Norm = Carter + o.L * o.L;
        StreamSpeed = length(W);
        observation.Angular.Index = 0;
        observation.Angular.Count = angularSteps;
        observation.Angular.PolarIntegral = 0.0;
        SharedAngularStep(N, W, observation.Angular.H, observation.Angular.AE2, observation.Angular.Norm,
                          observation.Angular.NextN, observation.Angular.NextW);
    }
    if (planning.Request)
    {
        recording.Ready = recording.Recording && recording.Overflow == 0.0 && (iGrid != 2 || radiusQuery.Queries);
        for (int leg = 0; leg < recording.LegCount; leg++)
        {
            int first = recordStorage.Offsets[leg], last = first + recordStorage.Counts[leg] - 1;
            vec2 span = abs(vec2(LoadSparseAnchor(last).Gamma, LoadSparseAnchor(last).Phase) -
                            vec2(LoadSparseAnchor(first).Gamma, LoadSparseAnchor(first).Phase));
            float angle = span.x * sqrt(max(0.0, Carter + o.L * o.L + a * a * E * E)) + span.y;
            if ((LoadSparseMap(leg).Kind < 2.0 || LoadSparseMap(leg).Kind == 8.0) && angle > 5.0)
                recording.Ready = false;
        }
        radiusQuery.QueriesReady = radiusQuery.Queries;
        planning.ExitPhase = phase;
        endpoint.Outgoing        = false;
        endpoint.Side            = o.Side;
        if (1.0 - 4.0 * (a * a + Q2) >= 0.0)
        {
            float rm = KerrHorizonRadii(a, Q2).y;
            if (r0 > rm &&
                (minimumR < rm || (turn && o.HorizonOffset >= 0.0) || (a == 0.0 && Q2 == 0.0 && turn && o.Root == 0.0)))
                Crossings = 1;
        }
        Turns = int(turn);
        return deferredTermination ? 2 : 1;
    }

    float polarIntegral = 0.0;
    // 球对称时可解析旋转；自旋非零时才逐步积分球面运动。
    if (a == 0.0)
    {
        float speed = length(W);
        if (speed > 0.0)
        {
            float angle = speed * gamma;
            vec3 lastN = N;
            N = cos(angle) * N + sin(angle) / speed * W;
            W = -speed * sin(angle) * lastN + cos(angle) * W;
        }
    }
    else
    {
        float h = gamma / float(angularSteps);
        float aE2 = a * a * E * E;
        float angularNorm = Carter + o.L * o.L;
        for (int i = 0; i < angularSteps; i++)
        {
            vec3 NextN, NextW;
            SharedAngularStep(N, W, h, aE2, angularNorm, NextN, NextW);
            if (SingleFullEvent)
            {
                SharedAngularState state;
                state.N = N;
                state.W = W;
                state.NextN = NextN;
                state.NextW = NextW;
                state.H = h;
                state.AE2 = aE2;
                state.Norm = angularNorm;
                SharedAngularPolynomialState polynomial;
                SharedAngularPolynomial(state, polynomial);
                polarIntegral += SharedPolarIntegral(polynomial, 1.0, h);
            }
            N = NextN;
            W = NextW;
        }
    }

    // 球面轨迹与径向拖拽相位在出口合成，再恢复平直边界处的协变动量。
    float cs = cos(phase), sn = sin(phase);
    N = normalize(vec3(cs * N.x + sn * N.z, N.y, -sn * N.x + cs * N.z));
    W = vec3(cs * W.x + sn * W.z, W.y, -sn * W.x + cs * W.z);
    W -= dot(N, W) * N;
    float speed2 = o.FarExitDistance >= 0.0
        ? o.FarExitDistance * FarRootQuotient(Boundary, o, Boundary)
        : radialP * radialP - (exitR * exitR + a * a) * o.K;
    float v = -o.Side * sqrt(speed2);
    float sigma = exitR * exitR + a * a * N.y * N.y;
    float radialPart = (exitR * v - a * a * N.y * W.y) / sigma;
    radius = sqrt(exitR * exitR + a * a);
    endpoint.Position.xyz = vec3(radius, exitR, radius) * N;
    if (SingleFullEvent) endpoint.Position.w = SingleExitRadialTime + a * a * E * polarIntegral;
    endpoint.Covector     = vec4((W + radialPart * N) / vec3(radius, exitR, radius), -E);
    endpoint.Outgoing     = false;
    endpoint.Side         = o.Side;
    if (1.0 - 4.0 * (a * a + Q2) >= 0.0)
    {
        float rm = KerrHorizonRadii(a, Q2).y;
        if (r0 > rm &&
            (minimumR < rm || (turn && o.HorizonOffset >= 0.0) || (a == 0.0 && Q2 == 0.0 && turn && o.Root == 0.0)))
            Crossings = 1;
    }
    Turns = int(turn);
    if (any(isnan(endpoint.Covector)) || any(isinf(endpoint.Covector))) return -2;
    return deferredTermination ? 2 : 1;
}

// -----------------------------------------------------------------------------
// 径向面板回放与事件恢复
// -----------------------------------------------------------------------------

// 在一个单调径向段起点对齐坐标原点。
// 输入 ra、chart 和 o，更新 observation 的时间、相位、仿射长度起点与穿越记录。
void SharedBeginPiece(float ra, float chart, NearRayOrbit o)
{
    bool outgoing = chart < 0.0;
    if (outgoing != observation.Last.Readout.Outgoing)
    {
        if (!HasZeroEnergyReadout(o))
        {
            ChartShift shift = OrbitChartShift(ra, o);
            float direction = outgoing ? -1.0 : 1.0;
            observation.Last.Readout.Phase += direction * shift.Phase;
            observation.Last.Readout.Time += direction * shift.Time;
        }
        observation.Last.Readout.Outgoing = outgoing;
    }
    observation.StartGamma     = observation.Last.Orbit.Gamma;
    observation.StartPhase     = observation.Last.Readout.Phase;
    observation.StartTime      = observation.Last.Readout.Time;
    observation.Prefix = vec3(0.0);
    observation.OriginalPrefix = vec2(0.0);
}

void SharedCursorBegin()
{
    radialCursor.PendingPiece = false;
    radialCursor.Stage = 0;
    radialCursor.LegReady = false;
    radialCursor.PanelReady = false;
    radialCursor.Done = false;
    if (radialPlan.Bounded)
        radialCursor.LegEnd = radialPlan.CameraR;
}

// 选择下一单调径向段。
// 输入当前光线的规划与游标；
// 更新游标的端点、分支及积分参数，返回是否仍有段可读。
bool SharedCursorPiece()
{
    NearRayOrbit o = radialPlan.Orbit;
    while (!radialCursor.LegReady)
    {
        if (radialPlan.Bounded)
        {
            if (radialCursor.Stage == radialPlan.StopTurns)
            {
                radialCursor.Done = true;
                return false;
            }
            radialCursor.LegStart = radialCursor.LegEnd;
            if (!SharedBoundedLeg(o, radialCursor.LegStart, radialPlan.Direction, radialPlan.Bounds,
                                  radialCursor.LegEnd))
            {
                radialCursor.Done = true;
                return false;
            }
            radialPlan.Orbit = o;
            radialCursor.Kind = abs(radialCursor.LegStart) >= 100.0 && abs(radialCursor.LegEnd) >= 100.0 ? 1 : 0;
        }
        else if (radialCursor.Stage == 0)
        {
            if (abs(radialPlan.CameraR) <= 100.0 || radialPlan.FarOnly)
            {
                radialCursor.Stage++;
                continue;
            }
            radialCursor.LegStart = radialPlan.CameraR;
            radialCursor.LegEnd = sign(radialPlan.CameraR) * 100.0;
            radialCursor.Kind = 1;
        }
        else if (radialCursor.Stage == 1)
        {
            radialCursor.LegStart = radialPlan.NearStartR;
            radialCursor.LegEnd = radialPlan.Turn ? o.Root : radialPlan.ExitR;
            radialCursor.Kind = radialPlan.FarOnly ? 1 : 0;
        }
        else if (radialCursor.Stage == 2)
        {
            if (!radialPlan.Turn)
            {
                radialCursor.Stage++;
                continue;
            }
            radialCursor.LegStart = o.Root;
            radialCursor.LegEnd = radialPlan.ExitR;
            radialCursor.Kind = radialPlan.FarOnly ? 1 : 0;
        }
        else if (radialCursor.Stage == 3)
        {
            if (radialPlan.FarOnly || radialPlan.FiniteEnd)
            {
                radialCursor.Stage++;
                continue;
            }
            radialCursor.LegStart = o.Side * 100.0;
            radialCursor.LegEnd = o.Side * observation.Boundary;
            radialCursor.Kind = 2;
        }
        else
        {
            radialCursor.Done = true;
            return false;
        }
        bool tinyTurn = radialCursor.Stage == 1 && o.HasRoot && o.EntryDistance > 0.0 &&
                        radialCursor.LegStart == o.EntryR;
        if (radialCursor.LegStart == radialCursor.LegEnd && !tinyTurn && o.FarExitDistance < 0.0)
        {
            radialCursor.Stage++;
            continue;
        }
        radialCursor.LegReady = true;
    }
    float ra = radialCursor.LegStart, rb = radialCursor.LegEnd;
    if (radialCursor.Stage >= 2)
        o.EntryDistance = -1.0;
    if (radialCursor.Kind == 0)
    {
        float z2 = o.E != 0.0 ? o.a * o.L / o.E - o.a * o.a : -1.0;
        if (z2 > 0.0 && o.a != 0.0)
        {
            float z = sqrt(z2);
            vec2 cuts = rb > ra ? vec2(-z, z) : vec2(z, -z);
            for (int i = 0; i < 2; i++)
                if (cuts[i] > min(ra, rb) && cuts[i] < max(ra, rb))
                {
                    rb = cuts[i];
                    break;
                }
        }
        float ta = NearRayParameter(ra, o), tb = NearRayParameter(rb, o);
        if (o.HasRoot && o.EntryDistance >= 0.0 && ra == o.EntryR)
            ta = asinh(sqrt(o.EntryDistance / o.Scale));
        radialCursor.Direction = sign(tb - ta) * (o.HasRoot ? o.Side : 1.0);
        float za = ta, zb = tb;
        if (o.Width > 0.0)
        {
            za = asinh((ta - o.Bottleneck) / o.Width);
            zb = asinh((tb - o.Bottleneck) / o.Width);
        }
        radialCursor.Panels = max(1, (radialPlan.Steps + 7) / 8);
        radialCursor.Za = za;
        radialCursor.H = (zb - za) / float(radialCursor.Panels);
        float middle = 0.5 * (ra + rb);
        radialCursor.S = o.E * (middle * middle + o.a * o.a) - o.a * o.L >= 0.0 ? 1.0 : -1.0;
        radialCursor.Rooted = false;
    }
    else
    {
        radialCursor.Direction = ra != rb ? sign(rb - ra)
            : (radialCursor.Stage == 1 && radialPlan.Turn ? -o.Side : o.Side);
        bool rooted = radialCursor.Kind == 2
                          ? o.HasRoot && o.Side * o.Root > 95.0
                          : o.HasRoot && sign(ra + rb) == sign(o.Root) && abs(o.Root) > 0.5 * min(abs(ra), abs(rb));
        radialCursor.Rooted = rooted;
        vec2 limits = rooted ? FarLegParameters(ra, rb, radialCursor.Direction, o) : 1.0 / abs(vec2(ra, rb));
        radialCursor.Za = limits.x;
        float finish = limits.y;
        radialCursor.Panels = int(ceil((radialCursor.Kind == 2 ? (rooted ? 4.0 : 8.0) : 2.0) * max(iQuality, 1.0)));
        radialCursor.H = (finish - radialCursor.Za) / float(radialCursor.Panels);
        radialCursor.S = 1.0;
    }
    radialCursor.Ra = ra;
    radialCursor.Rb = rb;
    radialCursor.Index = 0;
    radialCursor.Sum = vec2(0.0);
    radialCursor.Compensation = vec2(0.0);
    SharedBeginPiece(ra, radialCursor.Kind == 0 ? radialCursor.S * radialCursor.Direction : 1.0, o);
    return true;
}

// 重建当前径向面板的连续读出系数。
// 状态通过参数传入；
// 按计划复用原 Gauss 节点，更新游标的面板和积分前缀。
void SharedCursorPanel(RayPlanningState planning, inout SparseRecordState recording)
{
    NearRayOrbit o = radialPlan.Orbit;
    if (radialCursor.Stage >= 2)
        o.EntryDistance = -1.0;
    int order = radialCursor.Kind == 2 ? 4 : 8;
    const float nodes[8] = float[8](-0.9602898564975362, -0.7966664774136267, -0.5255324099163290, -0.1834346424956498,
                                    0.1834346424956498, 0.5255324099163290, 0.7966664774136267, 0.9602898564975362);
    const float weights[8] = float[8](0.1012285362903763, 0.2223810344533745, 0.3137066458778873, 0.3626837833783620,
                                      0.3626837833783620, 0.3137066458778873, 0.2223810344533745, 0.1012285362903763);
    const vec4 nodes4 = vec4(-0.8611363115940526, -0.3399810435848563, 0.3399810435848563, 0.8611363115940526);
    const vec4 weights4 = vec4(0.3478548451374539, 0.6521451548625461, 0.6521451548625461, 0.3478548451374539);
    float middle = radialCursor.Za + (float(radialCursor.Index) + 0.5) * radialCursor.H;
    float z0 = middle - 0.5 * radialCursor.H, z1 = middle + 0.5 * radialCursor.H;
    float r0 =
        radialCursor.Kind == 0
            ? SharedNearRadius(z0, o, planning).x
            : SharedFarRadius(z0, radialCursor.Rooted, sign(radialCursor.Ra + radialCursor.Rb), o, observation.Boundary)
                  .x;
    float r1 =
        radialCursor.Kind == 0
            ? SharedNearRadius(z1, o, planning).x
            : SharedFarRadius(z1, radialCursor.Rooted, sign(radialCursor.Ra + radialCursor.Rb), o, observation.Boundary)
                  .x;
    radialCursor.Dense = SharedSampleDetails(r0, r1);
    radialCursor.ReadR = r0;
    radialCursor.PanelEndR = r1;
    if (radialCursor.Dense)
        SharedQuadratureBegin(radialCursor.Panel, order);
    float extra = 0.0;
    for (int j = 0; j < order; j++)
    {
        float node = order == 4 ? nodes4[j] : nodes[j];
        float weight = order == 4 ? weights4[j] : weights[j];
        float z = middle + 0.5 * radialCursor.H * node;
        vec3 value;
        vec2 term;
        if (radialCursor.Kind == 0)
        {
            value = SharedNearNode(z, radialCursor.S, o, planning);
            float t = o.Width > 0.0 ? o.Bottleneck + o.Width * sinh(z) : z;
            float jacobian = o.Width > 0.0 ? o.Width * cosh(z) : 1.0;
            term = weight * jacobian * NearRayIntegrand(t, radialCursor.S, o, planning) - radialCursor.Compensation;
            precise vec2 next = radialCursor.Sum + term;
            radialCursor.Compensation = (next - radialCursor.Sum) - term;
            radialCursor.Sum = next;
        }
        else
        {
            value = SharedFarNode(z, radialCursor.Rooted, sign(radialCursor.Ra + radialCursor.Rb),
                                  sign(radialCursor.Rb - radialCursor.Ra), o, observation.Boundary);
            if (radialCursor.Kind == 2)
            {
                vec3 original = SeparatedTailValue(z, radialCursor.Rooted, o, observation.Boundary, recording);
                term = vec2(weight * original.x, weight * value.y);
            }
            else
                term = weight * value.xy;
            radialCursor.Sum += term;
        }
        if (radialCursor.Dense)
            SharedQuadratureNode(radialCursor.Panel, node, weight, value);
        extra += weight * value.z;
    }
    radialCursor.Total = vec3(radialCursor.Sum, observation.Prefix.z + extra);
    if (radialCursor.Dense)
        radialCursor.Panel.C[0].xy = 0.5 * (radialCursor.Sum - observation.OriginalPrefix);
    radialCursor.Middle = middle;
    radialCursor.PanelReady = true;
}

SharedRaySample SparseStreamPoint(float x, RayPlanningState planning)
{
    NearRayOrbit o = radialPlan.Orbit;
    float unused;
    vec3 value =
        x == 1.0 ? radialCursor.Total : observation.Prefix + SharedQuadratureRead(radialCursor.Panel, x, unused);
    vec3 integral = -0.5 * abs(radialCursor.H) * value;
    float z = radialCursor.Middle + 0.5 * radialCursor.H * x;
    vec3 radial =
        radialCursor.Kind == 0
            ? SharedNearRadius(z, o, planning)
            : SharedFarRadius(z, radialCursor.Rooted, sign(radialCursor.Ra + radialCursor.Rb), o, observation.Boundary);
    SharedRaySample point;
    point.Orbit.R          = radial.x;
    point.Orbit.V          = -radialCursor.Direction * radial.y;
    point.Orbit.Gamma      = observation.StartGamma + integral.x;
    point.Readout.Outgoing = observation.Last.Readout.Outgoing;
    float distance = 0.0;
    if (radialCursor.Kind == 0 && o.HasRoot)
    {
        float t = o.Width > 0.0 ? o.Bottleneck + o.Width * sinh(z) : z;
        distance = o.Scale * sinh(t) * sinh(t);
    }
    point.Readout.Phase =
        observation.StartPhase + (radialCursor.Kind == 0
                                      ? SharedNearPhase(radialCursor.Ra, point.Orbit.R, integral.x, integral.y,
                                                        radialCursor.S, radialCursor.Direction, distance, o)
                                      : integral.y);
    float dt = radialCursor.Kind == 0
        ? (point.Readout.Outgoing ? 1.0 : -1.0) * (point.Orbit.R - radialCursor.Ra)
        : FarTimeOffset(radialCursor.Ra, point.Orbit.R, radialCursor.Direction, o);
    point.Readout.Time = observation.StartTime + integral.z + dt;
    if (radialCursor.Kind == 0 && o.HasRoot && o.a != 0.0)
        point.Readout.Time +=
            (o.Root * o.Root + o.a * o.a) * SharedNearResidue(radialCursor.Ra, distance, radialCursor.S, o);
    if (HasZeroEnergyReadout(o))
    {
        ChartShift primitive = RadialChartShift(point.Orbit.R, CONST_M, o.a, o.Q2);
        float chart = point.Readout.Outgoing ? -1.0 : 1.0;
        point.Readout.Phase = radialPlan.ZeroEnergyPhaseOrigin + 0.5 * chart * primitive.Phase;
        point.Readout.Time = radialPlan.ZeroEnergyTimeOrigin + 0.5 * chart * primitive.Time;
    }
    return point;
}

void SparseNativeRadialState(float x, out float gamma, out float phase, out float time, RayPlanningState planning,
                             CurveSamplingState curveState)
{
    if (curveState.ActiveMap.Kind == 9.0)
    {
        NearRayOrbit o = radialPlan.Orbit;
        float r = radialPlan.CameraR;
        float rr = r * r + o.a * o.a;
        gamma = mix(curveState.ActiveMap.Start, curveState.ActiveMap.End, 0.5 * (x + 1.0));
        float phaseRate = o.a * ((r - o.Q2) * TransportFade(r).x * radialPlan.StationaryF - o.a * o.L) / rr;
        phase = gamma * phaseRate;
        time = observation.Last.Readout.Time + gamma * (rr * radialPlan.StationaryF + o.a * o.L - o.a * o.a * o.E);
        return;
    }

    float z = SparseCoordinate(curveState.ActiveMap, x);
    float panelX = (z - radialCursor.Middle) / (0.5 * radialCursor.H);
    SharedRaySample point = SparseStreamPoint(panelX, planning);
    gamma                  = point.Orbit.Gamma;
    phase                  = point.Readout.Phase;
    time                   = point.Readout.Time;
}

void SparseStreamAdvance(SharedRaySample point)
{
    NearRayOrbit o = radialPlan.Orbit;
    observation.Last = point;
    observation.Prefix = radialCursor.Total;
    observation.OriginalPrefix = radialCursor.Sum;
    radialCursor.Index++;
    radialCursor.PanelReady = false;
    if (radialCursor.Index == radialCursor.Panels)
    {
        radialCursor.LegReady = false;
        if (radialCursor.Rb == radialCursor.LegEnd)
        {
            if (!radialPlan.Bounded)
                radialCursor.Stage++;
            else if (radialCursor.Rb == o.Root)
            {
                radialPlan.Direction = -radialPlan.Direction;
                radialCursor.Stage++;
            }
        }
        else
        {
            radialCursor.LegStart = radialCursor.Rb;
            radialCursor.LegReady = true;
            radialCursor.PendingPiece = true;
        }
    }
}

// -----------------------------------------------------------------------------
// 曲线重建与按需材质采样
// -----------------------------------------------------------------------------

vec2 SparseTimePart(float x, float r, float dr, CurveSamplingState curveState)
{
    float direction = curveState.ActiveMap.Direction;
    if (curveState.NativeChart)
        return vec2(0.0);
    if (curveState.ActiveMap.Kind < 2.0 || curveState.ActiveMap.Kind == 8.0)
    {
        if (direction > 0.0)
            return vec2(-r, -dr);
        // 只扣除平缓的远场传播项，不在人为的 r=1 处引入极点。
        return vec2(r + 2.0 * log(1.0 + r), (1.0 + 2.0 / (1.0 + r)) * dr);
    }
    float derivative = (-direction + (1.0 - direction) / r) * dr;
    float value = -direction * r + (1.0 - direction) * SparseFarDelay(r);
    if (curveState.ActiveMap.Kind == 3.0)
    {
        float q = SparseCoordinate(curveState.ActiveMap, x), u = 1.0 - q;
        float du = 0.5 * (curveState.ActiveMap.Start - curveState.ActiveMap.End);
        float den = q * (2.0 - q), rt = radialPlan.Orbit.Root;
        float distance = 2.0 * rt * u / den;
        float dl = 2.0 * rt * (1.0 + u * u) / (den * den) * du;
        value = -direction * distance + (1.0 - direction) * SparseFarDelay(r) - direction * log(1.0 + distance / r);
        derivative =
            -direction * dl + (1.0 - direction) / r * dr - direction * 2.0 * q * q / (den * (1.0 + u * u)) * du;
    }
    return vec2(value, derivative);
}

// 三维方向与坐标时共用 Hermite 节点；曲线只保留当前分支。
// 非周期支使用局部立体投影，仍只占两个角坐标，不保留三维多项式缓存。
// 涡旋支位于同一半球；近极轴的普通支选初始轨道平面法向作为投影中心。
void CompactChoosePole(vec3 N, vec3 W)
{
    float carter = observation.Angular.Norm - radialPlan.Orbit.L * radialPlan.Orbit.L;
    float A = observation.Angular.AE2;
    float norm = observation.Angular.Norm;
    float discriminant = sqrt((A - norm) * (A - norm) + 4.0 * A * max(carter, 0.0));
    float amplitude = A > 0.0 ? (A - norm + discriminant) / (2.0 * A) : 1.0;

    if (carter <= 0.0 || amplitude < 0.81)
        bakedCurve.Pole = vec3(0.0, N.y < 0.0 ? -1.0 : 1.0, 0.0);
    else if (dot(W, W) > 1e-20)
        bakedCurve.Pole = normalize(cross(N, W));
    else
        bakedCurve.Pole = N;
}

void CompactBasis(out vec3 U, out vec3 V)
{
    vec3 seed = abs(bakedCurve.Pole.y) < 0.8 ? vec3(0.0, 1.0, 0.0) : vec3(1.0, 0.0, 0.0);
    U = normalize(cross(seed, bakedCurve.Pole));
    V = cross(bakedCurve.Pole, U);
}

void CompactProject(vec3 value, vec3 derivative, out vec2 coordinate, out vec2 slope)
{
    float inverseNorm = inversesqrt(dot(value, value));
    vec3 N = value * inverseNorm;
    vec3 W = (derivative - N * dot(N, derivative)) * inverseNorm;
    vec3 U, V;
    CompactBasis(U, V);
    float denominator = 1.0 + dot(N, bakedCurve.Pole);
    coordinate = vec2(dot(N, U), dot(N, V)) / denominator;
    slope = (vec2(dot(W, U), dot(W, V)) - coordinate * dot(W, bakedCurve.Pole)) / denominator;
}

void CompactUnproject(vec2 coordinate, vec2 slope, out vec3 N, out vec3 W)
{
    vec3 U, V;
    CompactBasis(U, V);
    float squared = dot(coordinate, coordinate);
    float denominator = 1.0 + squared;
    N = (2.0 * (coordinate.x * U + coordinate.y * V) + (1.0 - squared) * bakedCurve.Pole) / denominator;
    W = (2.0 * (slope.x * U + slope.y * V) -
         2.0 * dot(coordinate, slope) * (bakedCurve.Pole + N)) / denominator;
}

void SparseBuildCurveNodes(int leg, int nodes, RayObservation rayObservation, RayPlanningState planning,
                           inout RadiusQueryState radiusQuery, inout CurveSamplingState curveState,
                           inout SparseGridState sparseGrid)
{
    NearRayOrbit o = radialPlan.Orbit;
    [[dont_unroll]] for (int j = 0; j < nodes; j++)
    {
        SparseRadialNode radial = LoadSparseAnchor(recordStorage.Offsets[leg] + j);
        if (radiusQuery.QueriesReady)
            SparsePrepareGrid(radial.Gamma, leg, rayObservation, radiusQuery, sparseGrid);
        float r, dr, dg;
        SparseRadius(curveState.ActiveMap, SparseCountedNode(j, nodes), o, r, dr, dg, planning, curveState);
        if (j == 0)
            r = LoadSparseRange(leg).StartR;
        if (j == nodes - 1)
            r = LoadSparseRange(leg).EndR;
        SharedRaySample point;
        point.Orbit.R          = r;
        point.Orbit.V          = dr / dg;
        point.Orbit.Gamma      = radial.Gamma;
        if (curveState.NativeChart)
        {
            float firstGamma = LoadSparseAnchor(recordStorage.Offsets[leg]).Gamma;
            float lastGamma = LoadSparseAnchor(recordStorage.Offsets[leg] + nodes - 1).Gamma;
            point.Orbit.Gamma = mix(firstGamma, lastGamma, 0.5 * (SparseCountedNode(j, nodes) + 1.0));
            dg = 0.5 * (lastGamma - firstGamma);
        }
        point.Readout.Phase    = radial.Phase;
        point.Readout.Time     = radial.Time;
        point.Readout.Outgoing = LoadSparseRange(leg).Chart > 0.5;
        vec3 N, W;
        float polar;
        SharedAngularSample(observation.Angular, point.Orbit.Gamma, N, W, polar);
        vec3 baseN = N, baseW = W;
        if (j == 0)
        {
            CompactChoosePole(N, W);
            curveState.N0 = N;
            curveState.W0 = W;
            curveState.Gamma0 = point.Orbit.Gamma;
        }
        if (j == nodes - 1)
        {
            curveState.W1 = W;
            curveState.Gamma1 = point.Orbit.Gamma;
        }
        float cs = cos(point.Readout.Phase), sn = sin(point.Readout.Phase);
        N = normalize(vec3(cs * N.x + sn * N.z, N.y, -sn * N.x + cs * N.z));
        W = vec3(cs * W.x + sn * W.z, W.y, -sn * W.x + cs * W.z);
        W -= dot(N, W) * N;
        float chart = point.Readout.Outgoing ? -1.0 : 1.0;
        float rr = r * r + o.a * o.a;
        float p = o.HasRoot && abs(r) <= 100.0 ? o.RootP + o.E * (r - o.Root) * (r + o.Root)
                                               : fma(o.E, r * r, o.a * (o.a * o.E - o.L));
        float v = point.Orbit.V, mass = (r - o.Q2) * TransportFade(r).x;
        float f = radialPlan.Stationary ? radialPlan.StationaryF
                    : abs(p - chart * v) > abs(p + chart * v) ? o.K / (p - chart * v) : (p + chart * v) / (rr - mass);
        float phaseRate = o.a * (mass * f - o.a * o.L) / rr;
        vec3 nd = dg * (W + phaseRate * vec3(N.z, 0.0, -N.x));
        vec4  X         = vec4(vec3(sqrt(rr), r, sqrt(rr)) * N, point.Readout.Time + o.a * o.a * o.E * polar);
        vec4 derivative =
            vec4(0.0, 0.0, 0.0, dg * (rr * f + o.a * o.L - o.a * o.a * o.E * (1.0 - N.y * N.y) - chart * v));
        if (!curveState.NativeChart && point.Readout.Outgoing)
        {
            // 位置与角向切向使用同一旋转；径向读出率直接在目标系求值。
            // 不再绕经完整协变动量、动量换系和升指标。
            ChartShift shift = RadialChartShift(r, CONST_M, o.a, o.Q2);
            ApplyChartPosition(X, shift, true);
            W = RotateChartDirection(W, shift.Phase);
            N            = X.xyz / vec3(sqrt(rr), r, sqrt(rr));
            chart        = 1.0;
            f            = abs(p - v) > abs(p + v) ? o.K / (p - v) : (p + v) / (rr - mass);
            phaseRate    = o.a * (mass * f - o.a * o.L) / rr;
            nd           = dg * (W + phaseRate * vec3(N.z, 0.0, -N.x));
            derivative.w = dg * (rr * f + o.a * o.L - o.a * o.a * o.E * (1.0 - N.y * N.y) - v);
        }
        if (curveState.NativeChart)
        {
            N = baseN;
            nd = dg * baseW;
            X.w = o.a * o.a * o.E * polar;
            derivative.w = dg * o.a * o.a * o.E * baseN.y * baseN.y;
        }
        vec2 timePart = SparseTimePart(SparseCountedNode(j, nodes), r, dr, curveState);
        if (j == 0)
            curveState.TimeOrigin = X.w - timePart.x;
        float timeDerivative = derivative.w - timePart.y;
        if (!curveState.NativeChart && curveState.ActiveMap.Kind >= 2.0 && curveState.ActiveMap.Kind != 8.0)
        {
            float v = dr / dg, rr = r * r + o.a * o.a;
            float p = fma(o.E, r * r, o.a * (o.a * o.E - o.L));
            float mass = (r - o.Q2) * TransportFade(r).x;
            float f = abs(p - v) > abs(p + v) ? o.K / (p - v) : (p + v) / (rr - mass);
            timeDerivative =
                dg * (rr * f + o.a * o.L - o.a * o.a * o.E * (1.0 - N.y * N.y)) +
                0.5 * abs(curveState.ActiveMap.End - curveState.ActiveMap.Start) *
                    SparseFarTimeDensity(r, curveState.ActiveMap.Direction, curveState.ActiveMap.Kind == 3.0, o);
        }
        if (curveState.ActiveMap.Kind == 3.0)
        {
            float u = 1.0 - SparseCoordinate(curveState.ActiveMap, SparseCountedNode(j, nodes));
            float du = 0.5 * (curveState.ActiveMap.Start - curveState.ActiveMap.End);
            nd = (1.0 + u * u) * nd + 2.0 * u * du * N;
            N *= 1.0 + u * u;
        }
        vec2 coordinate, slope;
        CompactProject(N, nd, coordinate, slope);
        curveStorage.Coefficients[2 * j] = vec3(coordinate, X.w - timePart.x - curveState.TimeOrigin);
        curveStorage.Coefficients[2 * j + 1] = vec3(slope, timeDerivative);
    }
    // 重复节点的 Newton 差商原地转换，避免同时保存节点与第二份系数。
    for (int j = nodes - 1; j > 0; j--)
        curveStorage.Coefficients[2 * j] = (curveStorage.Coefficients[2 * j] - curveStorage.Coefficients[2 * j - 2]) /
                                           (SparseCountedNode(j, nodes) - SparseCountedNode(j - 1, nodes));
    [[dont_unroll]] for (int order = 2; order < 2 * nodes; order++)
    {
        for (int j = 2 * nodes - 1; j >= order; j--)
            curveStorage.Coefficients[j] =
                (curveStorage.Coefficients[j] - curveStorage.Coefficients[j - 1]) /
                (SparseCountedNode(j / 2, nodes) - SparseCountedNode((j - order) / 2, nodes));
    }
}

// 独立实验：原径向读出配合两端角向曲线，不改变权威 N/W 积分。
void PhaseBase(float w, out vec2 angles, out vec2 rates, out float polar, out float polarRate)
{
    float s = sin(2.0*w), c = cos(2.0*w);
    float s4 = 2.0*s*c, c4 = 2.0*c*c-1.0;
    float s6 = s4*c+c4*s, c6 = c4*c-s4*s;
    angles = vec2(w+buildModel.ChiHarmonics.x*s+buildModel.ChiHarmonics.y*s4,
                  buildModel.MeanDelta*w+buildModel.DeltaHarmonics.x*s+buildModel.DeltaHarmonics.y*s4);
    rates = buildModel.Frequency*vec2(1.0+2.0*buildModel.ChiHarmonics.x*c+4.0*buildModel.ChiHarmonics.y*c4,
                  buildModel.MeanDelta+2.0*buildModel.DeltaHarmonics.x*c+4.0*buildModel.DeltaHarmonics.y*c4);
    polar = buildModel.MeanPolar*w+dot(buildModel.PolarHarmonics,vec3(s,s4,s6));
    polarRate = buildModel.Frequency*(buildModel.MeanPolar+
                  dot(buildModel.PolarHarmonics,vec3(2.0*c,4.0*c4,6.0*c6)));
}

bool PhaseInitialize()
{
    if (buildModel.Initialized)
        return buildModel.Supported;
    buildModel.Initialized = true;
    buildModel.Supported = false;
    float A = observation.Angular.AE2, norm = observation.Angular.Norm;
    if (A == 0.0)
    {
        buildModel.Supported = true;
        buildModel.Frequency = sqrt(max(norm,0.0));
        return true;
    }
    float L = radialPlan.Orbit.L, Carter = norm-L*L;
    if (Carter <= 1e-7*max(norm,1.0)) return false;
    float b2 = 2.0*Carter/(sqrt((A-norm)*(A-norm)+4.0*A*Carter)+norm-A);
    float omega2 = Carter/b2, m = A*b2/omega2;
    if (m > 0.1 || b2 >= 0.999999 || b2 <= 0.0) return false;
    buildModel.B = sqrt(b2);
    buildModel.K = L/sqrt(omega2+A);
    buildModel.Omega2 = omega2;
    float series = 1.0+m*(-0.25+m*(0.140625+m*(-0.09765625+
                    m*(0.07476806640625+m*(-0.0605621337890625+m*0.050889015197753906)))));
    buildModel.Frequency = sqrt(omega2)/series;
    // 小 m 的 nome 由 Landen 小参数展开；差值使用因式分解避免小自旋相消。
    float root = sqrt(sqrt(1.0+m));
    float epsilon = m/(2.0*(root+1.0)*(root+1.0)*(root*root+1.0));
    float q = -epsilon*(1.0+2.0*epsilon*epsilon*epsilon*epsilon);
    float q2 = q*q;
    buildModel.ChiHarmonics = vec2(2.0*q/(1.0+q2),q2/(1.0+q2*q2));
    buildModel.MeanDelta = 0.0;
    buildModel.MeanPolar = 0.0;
    buildModel.DeltaHarmonics = vec2(0.0);
    buildModel.PolarHarmonics = vec3(0.0);
    for (int j=0; j<4; j++)
    {
        float w = (float(j)+0.5)*3.14159265358979323846/8.0;
        float chi = w+buildModel.ChiHarmonics.x*sin(2.0*w)+buildModel.ChiHarmonics.y*sin(4.0*w);
        float y2 = b2*sin(chi)*sin(chi);
        float chiRate = sqrt(omega2+A*y2);
        float delta = buildModel.K*A/((sqrt(omega2+A)+chiRate)*buildModel.Frequency);
        float polar = y2/buildModel.Frequency;
        buildModel.MeanDelta += 0.25*delta;
        buildModel.MeanPolar += 0.25*polar;
        buildModel.DeltaHarmonics += 0.25*delta*vec2(cos(2.0*w),0.5*cos(4.0*w));
        buildModel.PolarHarmonics += 0.25*polar*vec3(cos(2.0*w),0.5*cos(4.0*w),cos(6.0*w)/3.0);
    }
    buildModel.Supported = true;
    return true;
}

vec4 PhaseResidual(float endValue, float firstSlope, float lastSlope)
{
    return vec4(0.0,firstSlope,3.0*endValue-2.0*firstSlope-lastSlope,
                -2.0*endValue+firstSlope+lastSlope);
}

float PhaseWrap(float angle)
{
    return angle-2.0*3.14159265358979323846*round(angle/(2.0*3.14159265358979323846));
}

void PhasePrepareEndpoints(int leg, RayObservation rayObservation, inout RadiusQueryState radiusQuery,
                           inout CurveSamplingState curveState, inout SparseGridState sparseGrid)
{
    int offset = recordStorage.Offsets[leg], last = recordStorage.Counts[leg]-1;
    curveState.Gamma0 = LoadSparseAnchor(offset).Gamma;
    curveState.Gamma1 = LoadSparseAnchor(offset+last).Gamma;
    if (radiusQuery.QueriesReady)
        SparsePrepareGrid(curveState.Gamma0,leg,rayObservation,radiusQuery,sparseGrid);
    float polar0,polar1;
    SharedAngularSample(observation.Angular,curveState.Gamma0,curveState.N0,curveState.W0,polar0);
    if (radiusQuery.QueriesReady)
        SparsePrepareGrid(curveState.Gamma1,leg,rayObservation,radiusQuery,sparseGrid);
    vec3 N1;
    SharedAngularSample(observation.Angular,curveState.Gamma1,N1,curveState.W1,polar1);
    if (observation.Angular.AE2 == 0.0) return;
    float A = observation.Angular.AE2, h = curveState.Gamma1-curveState.Gamma0;
    vec2 chiRate = sqrt(buildModel.Omega2+A*vec2(curveState.N0.y*curveState.N0.y,N1.y*N1.y));
    float chi0 = atan(curveState.N0.y*chiRate.x,curveState.W0.y);
    float w0 = chi0;
    vec2 angles0,rates0;
    float integral0,integralRate0;
    for (int j=0; j<3; j++)
    {
        PhaseBase(w0,angles0,rates0,integral0,integralRate0);
        w0 -= (angles0.x-chi0)*buildModel.Frequency/rates0.x;
    }
    PhaseBase(w0,angles0,rates0,integral0,integralRate0);
    buildModel.WOrigin = w0;
    float delta0 = atan(-curveState.N0.z,curveState.N0.x)-atan(buildModel.K*sin(chi0),cos(chi0));
    buildModel.DeltaOrigin = delta0-angles0.y;
    buildModel.PolarOrigin = polar0-integral0;
    vec2 angles1,rates1;
    float integral1,integralRate1;
    PhaseBase(w0+buildModel.Frequency*h,angles1,rates1,integral1,integralRate1);
    float chi1 = atan(N1.y*chiRate.y,curveState.W1.y);
    float delta1 = atan(-N1.z,N1.x)-atan(buildModel.K*sin(chi1),cos(chi1));
    vec2 deltaRate = buildModel.K*A/(vec2(sqrt(buildModel.Omega2+A))+chiRate);
    buildModel.ChiCorrection = PhaseResidual(PhaseWrap(chi1-angles1.x),
        h*(chiRate.x-rates0.x),h*(chiRate.y-rates1.x));
    buildModel.DeltaCorrection = PhaseResidual(PhaseWrap(delta1-angles1.y-buildModel.DeltaOrigin),
        h*(deltaRate.x-rates0.y),h*(deltaRate.y-rates1.y));
    buildModel.PolarCorrection = PhaseResidual(polar1-integral1-buildModel.PolarOrigin,
        h*(curveState.N0.y*curveState.N0.y-integralRate0),h*(N1.y*N1.y-integralRate1));
}

float PhaseCubic(vec4 coefficient, float t)
{
    return coefficient.x+t*(coefficient.y+t*(coefficient.z+t*coefficient.w));
}

float PhaseCubicDerivative(vec4 coefficient, float t)
{
    return coefficient.y+t*(2.0*coefficient.z+3.0*t*coefficient.w);
}


// 周期模型仅在建段时存在；采样阶段只读取覆盖原方向缓存的相位曲线。
bool BakedBuildCurve(int leg, RayObservation rayObservation, RayPlanningState planning,
                     inout RadiusQueryState radiusQuery, inout SparseRecordState recording,
                     inout CurveSamplingState curveState, inout SparseGridState sparseGrid)
{
    bakedCurve.Mode = 0;
    if (!PhaseInitialize()) return false;

    int nodes = recordStorage.Counts[leg];
    float duration = LoadSparseAnchor(recordStorage.Offsets[leg]+nodes-1).Gamma-
                     LoadSparseAnchor(recordStorage.Offsets[leg]).Gamma;
    if (abs(duration)*buildModel.Frequency < 0.001) return false;

    curveState.ActiveMap = LoadSparseMap(leg);
    curveState.NativeChart = curveState.ActiveMap.Kind >= 4.0 && curveState.ActiveMap.Kind != 8.0;
    if (curveState.NativeChart) nodes = 3;
    curveState.Outgoing = curveState.NativeChart && LoadSparseRange(leg).Chart > 0.5;
    recording.CurrentCount = nodes;
    PhasePrepareEndpoints(leg,rayObservation,radiusQuery,curveState,sparseGrid);

    NearRayOrbit o = radialPlan.Orbit;
    bool spherical = observation.Angular.AE2 == 0.0;
    bakedCurve.Mode = spherical ? 2 : 1;
    if (spherical)
        curveState.W0 /= buildModel.Frequency;
    else
    {
        bakedCurve.B = buildModel.B;
        bakedCurve.K = buildModel.K;
    }

    for (int j = 0; j < nodes; j++)
    {
        float x = SparseCountedNode(j,nodes), r, dr, dg;
        SparseRadius(curveState.ActiveMap,x,o,r,dr,dg,planning,curveState);
        if (j == 0) r = LoadSparseRange(leg).StartR;
        if (j == nodes-1) r = LoadSparseRange(leg).EndR;
        SparseRadialNode node = LoadSparseAnchor(recordStorage.Offsets[leg]+j);
        if (curveState.NativeChart)
        {
            node.Gamma = mix(curveState.Gamma0, curveState.Gamma1, 0.5 * (x + 1.0));
            dg = 0.5 * duration;
        }

        vec2 angles, rates;
        float polar = 0.0;
        float delta = node.Gamma-curveState.Gamma0;
        if (spherical)
        {
            angles = vec2(buildModel.Frequency*delta,0.0);
            rates = vec2(buildModel.Frequency,0.0);
        }
        else
        {
            float polarRate;
            PhaseBase(buildModel.WOrigin+buildModel.Frequency*delta,angles,rates,polar,polarRate);
            float t = delta/duration;
            angles += vec2(PhaseCubic(buildModel.ChiCorrection,t),
                           buildModel.DeltaOrigin+PhaseCubic(buildModel.DeltaCorrection,t));
            rates += vec2(PhaseCubicDerivative(buildModel.ChiCorrection,t),
                          PhaseCubicDerivative(buildModel.DeltaCorrection,t))/duration;
            polar += buildModel.PolarOrigin+PhaseCubic(buildModel.PolarCorrection,t);
        }

        float time = o.a*o.a*o.E*polar;
        float y = spherical ? 0.0 : bakedCurve.B*sin(angles.x);
        float timeRate = o.a*o.a*o.E*y*y;
        if (!curveState.NativeChart)
        {
            if (LoadSparseRange(leg).Chart > 0.5)
            {
                ChartShift shift = RadialChartShift(r,CONST_M,o.a,o.Q2);
                node.Phase += shift.Phase;
                node.Time += shift.Time;
            }
            float rr = r*r+o.a*o.a, v = dr/dg;
            float p = o.HasRoot && abs(r)<=100.0 ? o.RootP+o.E*(r-o.Root)*(r+o.Root)
                                                : fma(o.E,rr,-o.a*o.L);
            float mass = (r-o.Q2)*TransportFade(r).x;
            float f = abs(p-v)>abs(p+v) ? o.K/(p-v) : (p+v)/(rr-mass);
            angles.y += node.Phase;
            rates.y += o.a*(mass*f-o.a*o.L)/rr;
            time += node.Time;
            timeRate += rr*f+o.a*o.L-o.a*o.a*o.E-v;
        }
        vec2 timePart = SparseTimePart(x,r,dr,curveState);
        if (j == 0) curveState.TimeOrigin = time-timePart.x;
        float timeDerivative = dg*timeRate-timePart.y;
        if (!curveState.NativeChart && curveState.ActiveMap.Kind >= 2.0 && curveState.ActiveMap.Kind != 8.0)
        {
            // 沿用正式远区的解析消去式，避免时间大项相减。
            float rr = r*r+o.a*o.a, v = dr/dg;
            float p = fma(o.E,r*r,o.a*(o.a*o.E-o.L));
            float mass = (r-o.Q2)*TransportFade(r).x;
            float f = abs(p-v)>abs(p+v) ? o.K/(p-v) : (p+v)/(rr-mass);
            timeDerivative = dg*(rr*f+o.a*o.L-o.a*o.a*o.E*(1.0-y*y))+
                0.5*abs(curveState.ActiveMap.End-curveState.ActiveMap.Start)*
                SparseFarTimeDensity(r,curveState.ActiveMap.Direction,curveState.ActiveMap.Kind==3.0,o);
        }

        curveStorage.Coefficients[2*j] = vec3(angles,time-timePart.x-curveState.TimeOrigin);
        curveStorage.Coefficients[2*j+1] = vec3(dg*rates,timeDerivative);
    }
    for (int j = nodes-1; j > 0; j--)
        curveStorage.Coefficients[2*j] = (curveStorage.Coefficients[2*j]-curveStorage.Coefficients[2*j-2])/
            (SparseCountedNode(j,nodes)-SparseCountedNode(j-1,nodes));
    [[dont_unroll]] for (int order = 2; order < 2*nodes; order++)
        for (int j = 2*nodes-1; j >= order; j--)
            curveStorage.Coefficients[j] = (curveStorage.Coefficients[j]-curveStorage.Coefficients[j-1])/
                (SparseCountedNode(j/2,nodes)-SparseCountedNode((j-order)/2,nodes));

    PhaseDiagnostics += vec4(1.0,float(recordStorage.Counts[leg]),2.0,curveState.NativeChart?1.0:0.0);
    return true;
}

void SparseBuildCurve(int leg, RayObservation rayObservation, RayPlanningState planning, inout RadiusQueryState radiusQuery,
                      inout SparseRecordState recording, inout CurveSamplingState curveState,
                      inout SparseGridState sparseGrid)
{
    if (BakedBuildCurve(leg,rayObservation,planning,radiusQuery,recording,curveState,sparseGrid)) return;

    curveState.ActiveMap = LoadSparseMap(leg);
    curveState.NativeChart = curveState.ActiveMap.Kind >= 4.0 && curveState.ActiveMap.Kind != 8.0;
    curveState.Outgoing = curveState.NativeChart && LoadSparseRange(leg).Chart > 0.5;
    recording.CurrentCount = recordStorage.Counts[leg];
    if (recording.CurrentCount == 3)
        SparseBuildCurveNodes(leg, 3, rayObservation, planning, radiusQuery, curveState, sparseGrid);
    else
        SparseBuildCurveNodes(leg, SparseNodes, rayObservation, planning, radiusQuery, curveState, sparseGrid);
}

void SparsePolynomial(float x, int nodes, out vec4 value, out vec4 derivative)
{
    vec3 polynomial = curveStorage.Coefficients[2 * nodes - 1];
    vec3 slope = vec3(0.0);
    for (int j = 2 * nodes - 2; j >= 0; j--)
    {
        float u = x - (nodes == 3 ? float(j / 2) - 1.0 : SparseNearNode(j / 2));
        slope = slope * u + polynomial;
        polynomial = polynomial * u + curveStorage.Coefficients[j];
    }
    if (bakedCurve.Mode == 0)
    {
        vec3 N, W;
        CompactUnproject(polynomial.xy, slope.xy, N, W);
        value = vec4(N, polynomial.z);
        derivative = vec4(W, slope.z);
    }
    else
    {
        value = vec4(polynomial, 0.0);
        derivative = vec4(slope, 0.0);
    }
}


RaySample BakedReadGridRay(float x, out vec3 dx, RayPlanningState planning,
                             SparseRecordState recording, inout CurveSamplingState curveState)
{
    NearRayOrbit o = radialPlan.Orbit;
    float r, dr, dg;
    SparseRadius(curveState.ActiveMap, x, o, r, dr, dg, planning, curveState);
    float gamma = 0.0, phase = 0.0, radialTime = 0.0;
    float coordinate = x;
    if (curveState.NativeChart)
    {
        SparseNativeRadialState(x, gamma, phase, radialTime, planning, curveState);
        coordinate = 2.0 * (gamma - curveState.Gamma0) / (curveState.Gamma1 - curveState.Gamma0) - 1.0;
    }

    vec4 value, derivative;
    if (recording.CurrentCount == 3) SparsePolynomial(coordinate, 3, value, derivative);
    else SparsePolynomial(coordinate, SparseNodes, value, derivative);
    if (curveState.NativeChart)
        derivative *= 2.0 * dg / (curveState.Gamma1 - curveState.Gamma0);

    float sn = sin(value.x), cs = cos(value.x);
    vec3 N, nd;
    if (bakedCurve.Mode == 2)
    {
        N = cs*curveState.N0+sn*curveState.W0;
        nd = derivative.x*(-sn*curveState.N0+cs*curveState.W0);
    }
    else
    {
        N = vec3(cs,bakedCurve.B*sn,-bakedCurve.K*sn);
        nd = derivative.x*vec3(-sn,bakedCurve.B*cs,-bakedCurve.K*cs)+
             derivative.y*vec3(N.z,0.0,-N.x);
        float c = cos(value.y), s = sin(value.y);
        N = vec3(c*N.x+s*N.z,N.y,-s*N.x+c*N.z);
        nd = vec3(c*nd.x+s*nd.z,nd.y,-s*nd.x+c*nd.z);
    }
    N = normalize(N);
    nd -= dot(N,nd)*N;

    float rr = r*r+o.a*o.a, rho = sqrt(rr), v = dr/dg;
    float p = o.HasRoot && abs(r)<=100.0 ? o.RootP+o.E*(r-o.Root)*(r+o.Root) : fma(o.E,rr,-o.a*o.L);
    float mass = (r-o.Q2)*TransportFade(r).x;
    float chart = curveState.Outgoing ? -1.0 : 1.0;
    float f = radialPlan.Stationary ? radialPlan.StationaryF
                : abs(p-chart*v)>abs(p+chart*v) ? o.K/(p-chart*v) : (p+chart*v)/(rr-mass);
    float phaseRate = o.a*(mass*f-o.a*o.L)/rr;
    if (curveState.NativeChart)
    {
        float c = cos(phase), s = sin(phase);
        N = vec3(c*N.x+s*N.z,N.y,-s*N.x+c*N.z);
        nd = vec3(c*nd.x+s*nd.z,nd.y,-s*nd.x+c*nd.z);
        nd += dg*phaseRate*vec3(N.z,0.0,-N.x);
    }
    vec3 W = nd/dg-phaseRate*vec3(N.z,0.0,-N.x);
    float sine2 = dot(N.xz,N.xz);
    if (sine2 > 1e-12)
        W += ((o.L-(N.z*W.x-N.x*W.z))/sine2)*vec3(N.z,0.0,-N.x);
    nd = dg*(W+phaseRate*vec3(N.z,0.0,-N.x));

    dx = vec3(rho,r,rho)*nd+vec3(r/rho,1.0,r/rho)*dr*N;
    vec4 X = vec4(vec3(rho,r,rho)*N,
                  radialTime+value.z+curveState.TimeOrigin+SparseTimePart(x,r,dr,curveState).x);
    float sigma = r*r+o.a*o.a*N.y*N.y;
    float pr = chart*(f-p/rr);
    float radial = (pr*r*rr-o.a*o.a*N.y*W.y)/sigma;
    vec4 P = vec4((W.x+N.x*radial)/rho,(r*W.y+pr*rr*N.y)/sigma,(W.z+N.z*radial)/rho,-o.E);
    float dt = rr*f+o.a*o.L-o.a*o.a*o.E*(1.0-N.y*N.y)-chart*v;
    curveState.SampleN = N;
    curveState.SampleRadius = r;
    return RaySample(RayRadialState(r,v),RayCoordinates(X,P,vec4(dx/dg,dt)/sigma));
}

RaySample ReadGridRay(float x, out vec3 dx, RayPlanningState planning, SparseRecordState recording,
                        inout CurveSamplingState curveState)
{
    if (bakedCurve.Mode != 0) return BakedReadGridRay(x,dx,planning,recording,curveState);

    vec4 X, P;
    NearRayOrbit o = radialPlan.Orbit;
    float r, dr, dg;
    SparseRadius(curveState.ActiveMap, x, o, r, dr, dg, planning, curveState);
    float gamma = 0.0, phase = 0.0, radialTime = 0.0;
    float coordinate = x;
    if (curveState.NativeChart)
    {
        SparseNativeRadialState(x, gamma, phase, radialTime, planning, curveState);
        coordinate = 2.0 * (gamma - curveState.Gamma0) / (curveState.Gamma1 - curveState.Gamma0) - 1.0;
    }
    vec4 value, derivative;
    if (recording.CurrentCount == 3)
        SparsePolynomial(coordinate, 3, value, derivative);
    else
        SparsePolynomial(coordinate, SparseNodes, value, derivative);
    if (curveState.NativeChart)
        derivative *= 2.0 * dg / (curveState.Gamma1 - curveState.Gamma0);
    float rr = r * r + o.a * o.a, rho = sqrt(rr);
    // 归一化方向，并将多项式导数投影回球面切平面。
    float inverseNorm = inversesqrt(dot(value.xyz, value.xyz));
    vec3 N = value.xyz * inverseNorm;
    vec3 nd = (derivative.xyz - N * dot(N, derivative.xyz)) * inverseNorm;
    float sigma = r * r + o.a * o.a * N.y * N.y;
    float v = dr / dg;
    // 根附近用已保存的势值展开，避免两个相近大数相减。
    float radialP = o.HasRoot && abs(r) <= 100.0 ? o.RootP + o.E * (r - o.Root) * (r + o.Root)
                                                 : fma(o.E, r * r, o.a * (o.a * o.E - o.L));
    float mass = (r - o.Q2) *
                 (curveState.ActiveMap.Kind < 2.0 || curveState.ActiveMap.Kind == 8.0 ? 1.0 : TransportFade(r).x);
    float chart = curveState.Outgoing ? -1.0 : 1.0;
    float F = radialPlan.Stationary ? radialPlan.StationaryF
                  : abs(radialP - chart * v) > abs(radialP + chart * v) ? o.K / (radialP - chart * v)
                                                                      : (radialP + chart * v) / (rr - mass);

    vec3 angularW = vec3(0.0);
    if (curveState.NativeChart)
    {
        float duration = curveState.Gamma1 - curveState.Gamma0;
        if (abs(duration) * length(curveState.W0) < 0.001)
        {
            float delta = gamma - curveState.Gamma0;
            vec3 acceleration =
                o.a * o.a * o.E * o.E * curveState.N0.y * vec3(0.0, 1.0, 0.0) -
                (dot(curveState.W0, curveState.W0) + o.a * o.a * o.E * o.E * curveState.N0.y * curveState.N0.y) *
                    curveState.N0;
            N = normalize(curveState.N0 + delta * (curveState.W0 + 0.5 * delta * acceleration));
            nd = dg * mix(curveState.W0, curveState.W1, clamp(delta / duration, 0.0, 1.0));
        }
        float cs = cos(phase), sn = sin(phase);
        N = vec3(cs * N.x + sn * N.z, N.y, -sn * N.x + cs * N.z);
        nd = vec3(cs * nd.x + sn * nd.z, nd.y, -sn * nd.x + cs * nd.z);
        angularW = nd / dg;
        angularW -= dot(N, angularW) * N;
        // 只修正绕轴切向分量，使插值后的轴向角动量仍等于 L。
        float sine2 = dot(N.xz, N.xz);
        if (sine2 > 1e-12)
            angularW += ((o.L - (N.z * angularW.x - N.x * angularW.z)) / sine2) * vec3(N.z, 0.0, -N.x);
        nd = dg * angularW;
        float phaseRate = o.a * (mass * F - o.a * o.L) / rr;
        nd += dg * phaseRate * vec3(N.z, 0.0, -N.x);
    }

    dx = vec3(rho, r, rho) * nd + vec3(r / rho, 1.0, r / rho) * dr * N;
    X = vec4(vec3(rho, r, rho) * N,
             radialTime + value.w + curveState.TimeOrigin + SparseTimePart(x, r, dr, curveState).x);

    float dt = rr * F + o.a * o.L - o.a * o.a * o.E * (1.0 - N.y * N.y) - chart * v;
    curveState.SampleN      = N;
    curveState.SampleRadius = r;
    if (curveState.NativeChart)
    {
        // 直接变换协变量，避免近视界升降指标的大数相消。
        sigma = r * r + o.a * o.a * N.y * N.y;
        float pr = chart * (F - radialP / rr);
        float radial = (pr * r * rr - o.a * o.a * N.y * angularW.y) / sigma;
        P = vec4((angularW.x + N.x * radial) / rho, (r * angularW.y + pr * rr * N.y) / sigma,
                 (angularW.z + N.z * radial) / rho, -o.E);
    }
    else
    {
        KerrGeometry geo;
        TransportGeometry(N, r, o.a, o.Q2, curveState.Outgoing, geo);
        P = LowerIndex(vec4(dx / dg, dt) / sigma, geo);
    }
    P.w = -o.E;
    KerrGeometry tangentGeometry;
    TransportGeometry(N, r, o.a, o.Q2, curveState.Outgoing, tangentGeometry);
    RayCoordinates coordinates = RayCoordinates(X, P, RaiseIndex(P, tangentGeometry));
    return RaySample(RayRadialState(r, v), coordinates);
}



// 恒定 r 使用 Mino 时间作曲线参数；直接写现有记录槽，不另设积分器或缓存。
bool StationaryStreamNext(RayObservation rayObservation, RayPlanningState planning,
                           inout RadiusQueryState radiusQuery, inout SparseRecordState recording,
                           inout CurveSamplingState curveState, inout SparseGridState sparseGrid,
                           inout SparseStreamState sparseStream)
{
    if (!sparseStream.Started)
    {
        sparseStream.Started = true;
        sparseStream.Position = 0.0;
    }
    float finish = observation.Angular.Gamma;
    float start = sparseStream.Position;
    if (start <= finish)
        return false;
    float speed = sqrt(max(0.0, observation.Angular.Norm + observation.Angular.AE2));
    float end = max(finish, start - 1.0 / max(speed, 1.0));
    curveState.ActiveMap = SparseRadialMap(start, end, 9.0, 0.0);
    StoreSparseMap(0, curveState.ActiveMap);
    float r = radialPlan.CameraR;
    StoreSparseRange(0, SparseRadialRange(r, r, observation.Last.Readout.Outgoing ? 1.0 : 0.0, 0.0));
    recordStorage.Offsets[0] = 0;
    recordStorage.Counts[0] = 3;
    recording.CurrentCount = 3;
    curveState.Side = r < 0.0 ? -1.0 : 1.0;
    for (int j = 0; j < 3; j++)
    {
        float gamma, phase, time;
        SparseNativeRadialState(float(j) - 1.0, gamma, phase, time, planning, curveState);
        StoreSparseAnchor(j, SparseRadialNode(gamma, phase, time));
    }
    SparseBuildCurve(0, rayObservation, planning, radiusQuery, recording, curveState, sparseGrid);
    sparseStream.Position = end;
    return true;
}

bool SparseStreamNext(RayObservation rayObservation, RayPlanningState planning, inout RadiusQueryState radiusQuery,
                      inout SparseRecordState recording, inout CurveSamplingState curveState,
                      inout SparseGridState sparseGrid, inout SparseStreamState sparseStream)
{
    if (radialPlan.Stationary)
        return StationaryStreamNext(rayObservation, planning, radiusQuery, recording, curveState, sparseGrid, sparseStream);

    if (!sparseStream.Started)
    {
        SharedCursorBegin();
        sparseStream.Started = true;
    }
    if (sparseStream.Pending)
    {
        SparseStreamAdvance(sparseStream.Endpoint);
        sparseStream.Pending = false;
    }
    while (!radialCursor.Done)
    {
        if (radialCursor.PendingPiece)
        {
            SharedCursorPiece();
            radialCursor.PendingPiece = false;
        }
        if (!radialCursor.PanelReady)
        {
            if (!radialCursor.LegReady && !SharedCursorPiece())
                return false;
            SharedCursorPanel(planning, recording);
            sparseStream.Position = -1.0;
        }
        NearRayOrbit o = radialPlan.Orbit;
        // 空区间只推进游标；可见区间才构造曲线。
        SharedRaySample finish = SparseStreamPoint(1.0, planning);
        if (!radialCursor.Dense)
        {
            SparseStreamAdvance(finish);
            continue;
        }
        SharedRaySample start = SparseStreamPoint(sparseStream.Position, planning);
        float speed = sqrt(max(0.0, observation.Angular.Norm + o.a * o.a * o.E * o.E));

        // 按球面转角预测块长，保持原积分节点和接受步。
        float span = abs(finish.Orbit.Gamma - start.Orbit.Gamma) * speed;
        // 先预测分块数量，不试步、拒步或回头积分。
        float next = mix(sparseStream.Position, 1.0, 1.0 / max(1.0, ceil(span / 2.0)));
        // 空间侧、宇宙和终止面在块边界更新，不能在块内部混用标签。
        vec2 horizons = KerrHorizonRadii(o.a, o.Q2);

        // 空间侧、视界和回区/终止边界必须落在曲线块端点。
        float cuts[5] = float[5](0.0, horizons.y, radialPlan.ReturnR, sparseGrid.TerminationR, recording.Minimum);
        for (int i = 0; i < 5; i++)
        {
            if (i == 1 && o.a * o.a + o.Q2 > 0.25)
                continue;
            if (i == 2 && !radialPlan.RegionReturn)
                continue;
            if (i == 3 && !sparseGrid.Termination)
                continue;
            float r = cuts[i];
            if (radialCursor.Direction * (r - start.Orbit.R) <= 0.0 ||
                radialCursor.Direction * (finish.Orbit.R - r) < 0.0)
                continue;
            float kind = radialCursor.Kind == 0 ? 4.0 : radialCursor.Rooted ? 6.0 : 5.0;
            float z = SparseParameter(r, kind, o);
            float x = (z - radialCursor.Middle) / (0.5 * radialCursor.H);
            float separation = abs(0.5 * radialCursor.H * (x - sparseStream.Position));
            float resolution = 8e-7 * max(1.0, abs(z));
            if (x > sparseStream.Position && x < next && separation > resolution)
                next = x;
        }

        float za = radialCursor.Middle + 0.5 * radialCursor.H * sparseStream.Position;
        float zb = radialCursor.Middle + 0.5 * radialCursor.H * next;
        float panelEnd = radialCursor.Middle + 0.5 * radialCursor.H;
        if (abs(panelEnd - zb) <= 8e-7 * max(1.0, abs(panelEnd)))
        {
            next = 1.0;
            zb = panelEnd;
        }
        // 小于参数表示精度的面板尾部直接并入端点，不拟合零宽曲线。
        if (za == zb && next == 1.0)
        {
            SparseStreamAdvance(finish);
            continue;
        }

        // 当前块复用同一套记录槽，材质消费完后才能覆盖。
        curveState.ActiveMap = SparseRadialMap(za, zb,
                                               radialCursor.Kind == 0 ? 4.0
                                               : radialCursor.Rooted  ? 6.0
                                                                      : 5.0,
                                               radialCursor.Direction);
        StoreSparseMap(0, curveState.ActiveMap);
        recordStorage.Offsets[0] = 0;
        recording.CurrentCount = span < 0.25 ? 3 : SparseNodes;
        recordStorage.Counts[0] = recording.CurrentCount;
        curveState.Side          = start.Orbit.R < 0.0 ? -1.0 : 1.0;
        StoreSparseRange(0, SparseRadialRange(start.Orbit.R, SparseStreamPoint(next, planning).Orbit.R,
                                              start.Readout.Outgoing ? 1.0 : 0.0, float(observation.Crossings)));
        for (int j = 0; j < recording.CurrentCount; j++)
        {
            float x = mix(sparseStream.Position, next, 0.5 * (SparseNode(j, recording) + 1.0));
            SharedRaySample point = SparseStreamPoint(x, planning);
            StoreSparseAnchor(j, SparseRadialNode(point.Orbit.Gamma, point.Readout.Phase, point.Readout.Time));
        }
        sparseStream.Position = next;
        SparseBuildCurve(0, rayObservation, planning, radiusQuery, recording, curveState, sparseGrid);
        SharedRaySample endpoint = SparseStreamPoint(next, planning);
        if (1.0 - 4.0 * (o.a * o.a + o.Q2) >= 0.0)
        {
            bool inside =
                endpoint.Orbit.R < horizons.y || (endpoint.Orbit.R == horizons.y && radialCursor.Direction < 0.0);
            if (next == 1.0 && radialCursor.Index == radialCursor.Panels - 1 && radialCursor.Rb == o.Root &&
                (o.HorizonOffset >= 0.0 || (o.a == 0.0 && o.Q2 == 0.0 && o.Root == 0.0)))
                inside = true;
            if (inside && !observation.Inside)
                observation.Crossings++;
            observation.Inside = inside;
        }
        sparseStream.Endpoint = endpoint;
        sparseStream.Pending = next == 1.0;
        if ((radialPlan.RegionReturn && endpoint.Orbit.R == radialPlan.ReturnR &&
             radialCursor.Direction == radialPlan.ReturnDirection) ||
            (sparseGrid.Termination && radialCursor.Direction < 0.0 && endpoint.Orbit.R <= sparseGrid.TerminationR))
            radialCursor.Done = true;
        return true;
    }
    return false;
}

// 有限允许区间仅延后剔除；每半段仍使用单转向根的同一求积。

// 网格只读出沿途交点；两种读出方式都在同一球面步序上恢复出口。
// 保持无内容版终点向量和极向积分的舍入顺序。只在下列运算中禁止乘加合并。
vec3 StreamLinearCombination(float c, vec3 p, float s, vec3 q)
{
    precise vec3 v = c * p + s * q;
    return v;
}

vec3 StreamRotate(float cs, float sn, vec3 n)
{
    precise vec3 v = vec3(cs * n.x + sn * n.z, n.y, -sn * n.x + cs * n.z);
    return v;
}

float StreamAccumulate(float integral, float stepIntegral)
{
    precise float sum = integral + stepIntegral;
    return sum;
}

float StreamDifference(float a, float b, float c, float d)
{
    precise float value = a * b - c * d;
    return value;
}

// 共享原固定步 RKN 端点。体积只在已完成步与下一端点之间读取局部展开。
void StreamAdvanceAngular(float gamma, out vec3 N, out vec3 W, out float polarIntegral)
{
    N = observation.Angular.N;
    W = observation.Angular.W;
    float a = radialPlan.Orbit.a;
    float E = radialPlan.Orbit.E;
    bool finalPoint = gamma == observation.Angular.Gamma;
    int angularSteps = finalPoint ? observation.Angular.Count
        : clamp(int(floor(gamma / observation.Angular.H)), observation.Angular.Index, observation.Angular.Count - 1);
    polarIntegral = observation.Angular.PolarIntegral;
    // 球对称时可解析旋转；自旋非零时才逐步积分球面运动。
    if (a == 0.0)
    {
        float speed = StreamSpeed;
        if (speed > 0.0)
        {
            float angle = speed * gamma;
            vec3 lastN = N;
            N = StreamLinearCombination(cos(angle), N, sin(angle) / speed, W);
            W = StreamLinearCombination(-speed * sin(angle), lastN, cos(angle), W);
        }
    }
    else
    {
        float h = observation.Angular.H;
        float aE2 = a * a * E * E;
        float angularNorm = observation.Angular.Norm;
        for (int i = observation.Angular.Index; i < angularSteps; i++)
        {
            vec3 NextN, NextW;
            SharedAngularStep(N, W, h, aE2, angularNorm, NextN, NextW);
            if (SingleFullEvent)
            {
                SharedAngularState state;
                state.N = N;
                state.W = W;
                state.NextN = NextN;
                state.NextW = NextW;
                state.H = h;
                state.AE2 = aE2;
                state.Norm = angularNorm;
                SharedAngularPolynomialState polynomial;
                SharedAngularPolynomial(state, polynomial);
                polarIntegral = StreamAccumulate(polarIntegral, SharedPolarIntegral(polynomial, 1.0, h));
            }
            N = NextN;
            W = NextW;
        }
    }

    if (a == 0.0)
        return;
    observation.Angular.N = N;
    observation.Angular.W = W;
    observation.Angular.PolarIntegral = polarIntegral;
    observation.Angular.Index = angularSteps;
    if (finalPoint)
        return;

    // 局部展开只改变本次采样的返回值，不能写回积分游标。
    float dt = gamma - float(angularSteps) * observation.Angular.H;
    float aE2 = observation.Angular.AE2;
    float normal = observation.Angular.Norm + 2.0 * aE2 * N.y * N.y;
    vec3 force = vec3(0.0, aE2 * N.y, 0.0) - normal * N;
    vec3 jerk = vec3(0.0, aE2 * W.y, 0.0) - normal * W - 4.0 * aE2 * N.y * W.y * N;
    polarIntegral += dt * (N.y * N.y + dt * (N.y * W.y + (dt / 3.0) * (W.y * W.y + N.y * force.y)));
    N += dt * (W + dt * (0.5 * force + (dt / 6.0) * jerk));
    W += dt * (force + (0.5 * dt) * jerk);
}

void FinishStreamEndpoint(inout RayEndpoint endpoint, RayPlanningState planning)
{
    NearRayOrbit o = radialPlan.Orbit;
    vec3 N, W;
    float polar;
    StreamAdvanceAngular(observation.Angular.Gamma, N, W, polar);
    float cs = cos(planning.ExitPhase), sn = sin(planning.ExitPhase);
    N = normalize(StreamRotate(cs, sn, N));
    W = StreamRotate(cs, sn, W);
    W = StreamLinearCombination(1.0, W, -dot(N, W), N);
    float r = endpoint.Side * observation.Boundary;
    float radius2 = StreamDifference(r, r, -o.a, o.a);
    float p = StreamDifference(o.E, radius2, o.a, o.L);
    float speed2 = o.FarExitDistance >= 0.0
        ? o.FarExitDistance * FarRootQuotient(abs(r), o, abs(r))
        : StreamDifference(p, p, radius2, o.K);
    float v = -endpoint.Side * sqrt(speed2);
    float polarRadius = o.a * o.a * N.y;
    float sigma = StreamDifference(r, r, -polarRadius, N.y);
    float radial = StreamDifference(r, v, polarRadius, W.y) / sigma;
    float radius = sqrt(radius2);
    endpoint.Position.xyz = vec3(radius, r, radius) * N;
    if (SingleFullEvent)
        endpoint.Position.w = StreamAccumulate(SingleExitRadialTime, o.a * o.a * o.E * polar);
    vec3 momentum = StreamLinearCombination(1.0, W, radial, N) / vec3(radius, r, radius);
    endpoint.Covector = vec4(momentum, -o.E);
}

void FinishGridEndpoint(inout RayEndpoint endpoint, RayPlanningState planning)
{
    NearRayOrbit o = radialPlan.Orbit;
    vec3 N, W;
    float polar;
    SharedAngularSample(observation.Angular, observation.Angular.Gamma, N, W, polar);
    float cs = cos(planning.ExitPhase), sn = sin(planning.ExitPhase);
    N = normalize(vec3(cs * N.x + sn * N.z, N.y, -sn * N.x + cs * N.z));
    W = vec3(cs * W.x + sn * W.z, W.y, -sn * W.x + cs * W.z);
    W -= dot(N, W) * N;
    float r               = endpoint.Side * observation.Boundary;
    float p = o.E * (r * r + o.a * o.a) - o.a * o.L;
    float speed2 = o.FarExitDistance >= 0.0
        ? o.FarExitDistance * FarRootQuotient(abs(r), o, abs(r))
        : p * p - (r * r + o.a * o.a) * o.K;
    float v = -endpoint.Side * sqrt(speed2);
    float sigma = r * r + o.a * o.a * N.y * N.y;
    float radial = (r * v - o.a * o.a * N.y * W.y) / sigma;
    float radius = sqrt(r * r + o.a * o.a);
    endpoint.Position.xyz = vec3(radius, r, radius) * N;
    if (SingleFullEvent) endpoint.Position.w = SingleExitRadialTime + o.a * o.a * o.E * polar;
    endpoint.Covector     = vec4((W + radial * N) / vec3(radius, r, radius), -o.E);
}

// -----------------------------------------------------------------------------
// 规划失败时的分离变量步进
// -----------------------------------------------------------------------------

// 估计覆盖强场光子区域的径向尺度。
// 输入 a、Q²，返回含自旋及电荷幅度余量的正半径。
float NearRayBoundary(float a, float Q2)
{
    // 取光子区域的保守外界并留余量；正负 r 共用，虚电荷也使边界向外扩展。
    return max(6.0, 3.0 + 2.0 * (abs(a) + sqrt(abs(Q2))));
}

// 分离变量逐步推进与捕获判定。
// 细化近区转向根并保存视界间隙。
// 输入/更新 o，修正 RootP、根导数、HorizonOffset 等，保护近临界内视界轨道。
// 当前径向允许区间连到外视界，且追踪方向不能通向外部无穷远时才剔除。

// 用守恒量和径向势判断外部光的捕获充分条件。
// 输入守恒量、径向状态与时空参数，返回能否提前终止；
// 沿途内容的取消/延后剔除由调用方处理。
// 仅在 KS 输入边界提取一次；判定层不再读取位置、动量或度规。
void ReadInputOrbit(vec4 X, vec4 P, float E, float a, float Q2, KerrGeometry Geometry, RayObservation observation,
                    out RayRadialState radial, out RayConstants constants)
{
    float r = SeparatedStartRadius(Geometry.r, a, Q2, observation.RayReady);
    ComputeRadialGradient(X.xyz, Geometry);
    float Radius = sqrt(r * r + a * a);
    vec3 N = SeparatedInputDirection(X.xyz, r, a);
    vec3 W = observation.RayReady ? observation.RayW : P.xyz * vec3(Radius, r, Radius);
    W -= dot(N, W) * N;
    vec3 J = cross(N, W);
    float Carter = dot(J.xz, J.xz) - a * a * E * E * N.y * N.y;
    float principalMomentum = dot(Geometry.l_up.xyz, P.xyz) - P.w;
    float Dr = observation.RayReady ? observation.RayDr
        : dot(Geometry.grad_r, P.xyz) - Geometry.f * principalMomentum * dot(Geometry.grad_r, Geometry.l_up.xyz);
    float sigma = r * r + a * a * N.y * N.y;
    radial      = RayRadialState(r, sigma * Dr);
    constants   = RayConstants(E, J.y, Carter + (J.y - a * E) * (J.y - a * E), Carter);
}

bool IsCapturedByHorizon(RayRadialState radial, RayConstants constants, float a, float Q2, float Horizon,
                         float principal, bool outgoing, bool camera, RayPlanningState planning)
{
    float E = constants.Energy;
    float r = radial.R;
    if (abs(E) < 1e-8 || abs(r) > 100.0 || r <= Horizon) return false;
    NearRayOrbit Orbit;
    Orbit.a = a;
    Orbit.Q2 = Q2;
    Orbit.E = E;
    Orbit.L  = constants.AngularMomentum;
    Orbit.K  = constants.Separation;
    Orbit.B  = 2.0 * a * E * (a * E - constants.AngularMomentum) - Orbit.K;
    Orbit.C  = -a * a * constants.Carter - Q2 * Orbit.K;
    float Lower, Upper;
    Orbit.HalfP = RadialHalfP(Orbit, r, radial.V, principal, outgoing, camera);
    NearRayRootBounds(r, Orbit, max(r + 1.0, NearRayBoundary(a, Q2)), Lower, Upper, planning);
    float Scale = E * E * pow(max(abs(Orbit.Bottleneck), 1.0), 4.0) + abs(Orbit.C) + Orbit.K;
    if (Orbit.Bottleneck > Horizon && abs(Orbit.Width) < 1e-6 * Scale)
        return false;
    return Lower < Horizon && (radial.V > 0.0 || Upper < 1e20);
}

// 圆周观者的 −g(U,U)，U=(Ωz,0,−Ωx,1)。
// 只用轨道半径及局部高度/柱半径；不构造四速或升降指标。
float CircularObserverNorm(float r, float height, float rho2, float a, float Q2, float omega)
{
    float r2             = r * r;
    float a2             = a * a;
    float f              = a == 0.0 ? 1.0 / r - Q2 / r2 : (r - Q2) * r2 / max(1e-20, r2 * r2 + a2 * height * height);
    float alongPrincipal = 1.0 - omega * a * rho2 / (r2 + a2);
    return 1.0 - omega * omega * rho2 - f * alongPrincipal * alongPrincipal;
}

// 保留原网格对非类时/临界观者的 abs 与下限约定。
float CircularObserverEnergy(float energy, float angularMomentum, float r, float height, float rho2, float a, float Q2,
                             float omega)
{
    float norm = CircularObserverNorm(r, height, rho2, a, Q2, omega);
    return (energy - omega * angularMomentum) / sqrt(max(1e-9, abs(norm)));
}

// =============================================================================
// SECTION 6: 网格交点与绘制
// =============================================================================

vec2 IntersectGridEllipsoid(vec3 O, vec3 D, float r, float a)
{
    float InvEquatorialR = inversesqrt(r * r + a * a);
    vec3 Scale = vec3(InvEquatorialR, 1.0 / abs(r), InvEquatorialR);
    vec3 ScaledO = O * Scale;
    vec3 ScaledD = D * Scale;
    float A = dot(ScaledD, ScaledD);
    float B = dot(ScaledO, ScaledD);
    float C = dot(ScaledO, ScaledO) - 1.0;
    if (A <= 0.0)
        return vec2(-1.0);

    float Discriminant = B * B - A * C;
    if (Discriminant < 0.0)
        return vec2(-1.0);
    float Q = -B - (B >= 0.0 ? 1.0 : -1.0) * sqrt(Discriminant);
    if (Q == 0.0)
        return vec2(-B / A);

    vec2 Roots = vec2(Q / A, C / Q);
    return vec2(min(Roots.x, Roots.y), max(Roots.x, Roots.y));
}

// k^r 与 E - Omega_H L 的相对符号区分两支

// 视界分支只依赖 dr/dγ 与 E−Ω_H L 的相对符号。
// 零能或切向临界点继续使用当前可表示的正则支。
bool IsIngoingHorizonGridRay(float radialVelocity, float energy, bool outgoing)
{
    if (radialVelocity == 0.0 || energy == 0.0) return !outgoing;
    return (radialVelocity < 0.0) != (energy < 0.0);
}

// 显示约定：Ingoing 支为未来/深色，Outgoing 支为过去/浅色；平行宇宙反色。

// 为内外视界及穿越方向选择网格颜色。
// 输入 HorizonR、HorizonRadii、IngoingBranch 和 HorizonEnergy，返回 RGB。
vec3 HorizonGridColor(float HorizonR, vec2 HorizonRadii, bool IngoingBranch, float HorizonEnergy,
                      RayObservation rayObservation)
{
    vec3 Hue = HorizonR == HorizonRadii.x ? vec3(0.0, 1.0, 0.0) : vec3(1.0, 0.0, 0.0);
    if (HorizonRadii.x == HorizonRadii.y)
        Hue = vec3(0.0, 0.6, 1.0);

    vec3 Color = IngoingBranch ? 0.6 * Hue : mix(Hue, vec3(1.0), 0.55);
    if (HorizonEnergy * rayObservation.Energy < 0.0)
    {
        float cMax = max(max(Color.r, Color.g), Color.b);
        float cMin = min(min(Color.r, Color.g), Color.b);
        Color = vec3(cMax + cMin) - Color;
        if (iWhitehole == 0)
            Color = vec3(0.0);
    }
    return Color;
}

// 将共转经线转到该分支的正则 KS 参考系；先解析消去本视界的对数项。
// phi_in = phi_out - G，T_in = T_out + F，故相位差为 Omega_H F - G。

// 构造视界面上的连续网格角相位。
// 输入交点、视界半径、a、当前系方向和穿越分支 IngoingBranch，返回绘制经线使用的相位。
float HorizonGridPhase(vec4 HitX, float HorizonR, float a, bool isoutgoing, bool IngoingBranch)
{
    float OmegaH = a / (HorizonR * HorizonR + a * a);
    float Phi = atan(HitX.z, abs(HitX.x) + abs(HitX.z) > 1e-12 ? HitX.x : 1.0);
    Phi += OmegaH * HitX.w + OmegaH * SingleAnimationTime;
    if (a == 0.0 || isoutgoing != IngoingBranch)
        return Phi;

    float OtherHorizonR = 2.0 * CONST_M - HorizonR;
    float HorizonGap = abs(HorizonR - OtherHorizonR);
    // 极端重合视界没有有限的两系相位拼接；只使用交点所在的正则系。
    if (HorizonGap == 0.0)
        return Phi;
    float PhaseShift = 4.0 * CONST_M * OmegaH * log(HorizonGap) - 2.0 * atan(a, HorizonR);
    return Phi + (IngoingBranch ? PhaseShift : -PhaseShift);
}

// 网格模块提交有符号半径；混合材质保留原来的沿途合成顺序。
void BeginGridRadiusQueries(inout RadiusQueryState radiusQuery)
{
    radiusQuery.Queries = iGrid == 2;
    radiusQuery.QueriesReady = false;
    radiusQuery.HitCount = 0;
    radiusQuery.TargetCount = 0;
    if (!radiusQuery.Queries)
        return;
    float a = 0.5 * iSpin;
    vec2 horizons = KerrHorizonRadii(a, 0.25 * iQ2);
    radiusStorage.Targets[radiusQuery.TargetCount++] = -70.0;
    radiusStorage.Targets[radiusQuery.TargetCount++] = 70.0;
    if (a != 0.0)
        radiusStorage.Targets[radiusQuery.TargetCount++] = 0.0;
    if (iSpin * iSpin + iQ2 <= 1.0)
    {
        radiusStorage.Targets[radiusQuery.TargetCount++] = horizons.x;
        if (horizons.y != 0.0 && horizons.y != horizons.x)
            radiusStorage.Targets[radiusQuery.TargetCount++] = horizons.y;
    }
    // 外围特殊面及与固定面重合的视界沿用已有读出和材质次序。
    if (abs(horizons.x) == 70.0 || abs(horizons.y) == 70.0)
        radiusQuery.Queries = false;
    for (int i = 0; i < radiusQuery.TargetCount; i++)
    {
        if (abs(radiusStorage.Targets[i]) >= 100.0)
            radiusQuery.Queries = false;
        for (int j = i; j > 0 && radiusStorage.Targets[j] < radiusStorage.Targets[j - 1]; j--)
        {
            float r = radiusStorage.Targets[j];
            radiusStorage.Targets[j] = radiusStorage.Targets[j - 1];
            radiusStorage.Targets[j - 1] = r;
        }
    }
}

// 在交点处直接绘制；只读取球面位置和时间，不恢复四动量或仿射长度。
vec4 DrawGridEvent(vec4 result, vec4 X, vec3 N, float r, int tag, NearRayOrbit o, bool hasTermination,
                   float termination, inout float side, out bool stopped, RayObservation rayObservation)
{
    stopped = false;
    vec2 horizons = KerrHorizonRadii(o.a, o.Q2);
    bool outgoing = (tag & 8) != 0;
    bool radialNegative = (tag & 16) != 0;
    bool horizon = iSpin * iSpin + iQ2 <= 1.0 && (r == horizons.x || r == horizons.y) && r != 0.0;
    side = r == 0.0 ? (radialNegative ? 1.0 : -1.0) : sign(r);
    bool regionReturnAfter =
        radialPlan.RegionReturn && r == radialPlan.ReturnR && radialNegative == (radialPlan.ReturnDirection > 0.0);
    bool terminateAfter = hasTermination && r == termination && !radialNegative;
    if (horizon && r == horizons.y && r != horizons.x && terminateAfter)
    {
        stopped = true;
        return result;
    }
    float energy = o.E, intensity;
    vec3 color;
    if (r == 0.0)
    {
        if (outgoing)
        {
            TransportPositionAtRadius(X, r, CONST_M, o.a, o.Q2, true);
        }
        float rho = length(X.xz), width = clamp(0.002 * rho, 0.01, 0.1);
        float phi = atan(X.z, abs(X.x) + abs(X.z) > 1e-12 ? X.x : 1.0);
        float p = abs(fract(phi / (2.0 * kPi) * 24.0) - 0.5);
        float q = abs(fract(rho / max(1e-6, abs(o.a)) * 5.0) - 0.5);
#ifdef GRID_PHASE_WRITE
        RecordGridPhase(vec2(phi / (2.0 * kPi) * 24.0, rho / max(1e-6, abs(o.a)) * 5.0),
                        vec2(width / max(0.1, rho / abs(o.a)), width), uint(tag));
#endif
        intensity = max(1.0 - smoothstep(0.0, width / max(0.1, rho / abs(o.a)), p), 1.0 - smoothstep(0.0, width, q));
        color = vec3(1.5);
    }
    else
    {
        float omega = horizon ? o.a / (r * r + o.a * o.a) : GetZamoOmega(r, o.a, o.Q2, X.y);
        energy = o.E - omega * o.L;
        bool  ingoing = IsIngoingHorizonGridRay(radialNegative ? -1.0 : 1.0, energy, outgoing);
        float phi;
        if (horizon)
            phi = HorizonGridPhase(X, r, o.a, outgoing, ingoing);
        else
        {
            if (outgoing)
            {
                TransportPositionAtRadius(X, r, CONST_M, o.a, o.Q2, true);
            }
            phi = atan(X.z, abs(X.x) + abs(X.z) > 1e-12 ? X.x : 1.0) + omega * X.w +
                  GetZamoOmega(r, o.a, o.Q2, 0.0) * SingleAnimationTime;
        }
        float cosine = clamp(sign(r) * N.y, -1.0, 1.0);
        float sine = sqrt(max(0.0, 1.0 - cosine * cosine));
        float width = clamp(0.002 * min(20.0, length(X.xyz)), 0.01, 0.15);
        float p = abs(fract(phi / (2.0 * kPi) * 24.0) - 0.5);
        float q = abs(fract(acos(cosine) / kPi * 13.0) - 0.5);
#ifdef GRID_PHASE_WRITE
        RecordGridPhase(vec2(phi / (2.0 * kPi) * 24.0, acos(cosine) / kPi * 13.0),
                        vec2(width / max(0.005, sine), width), uint(tag));
#endif
        intensity = max(1.0 - smoothstep(0.0, width / max(0.005, sine), p), 1.0 - smoothstep(0.0, width, q));
        color = horizon ? HorizonGridColor(r, horizons, ingoing, energy, rayObservation)
                        : (r > 0.0 ? vec3(0.0, 0.6, 0.6) : vec3(0.6, 0.0, 0.6));
    }
    if (intensity > 0.01)
    {
        float alpha = intensity * 0.8;
        if (!horizon && energy * rayObservation.Energy < 0.0)
        {
            color = vec3(max(max(color.r, color.g), color.b) + min(min(color.r, color.g), color.b)) - color;
            if (iWhitehole == 0)
                alpha = 0.0;
        }
        result.rgb += NPGS_BH_OVERLAY_SCALE * color * alpha * MaterialTransmission;
        ApplyMaterialOpacity(result, alpha);
    }
    stopped = terminateAfter || regionReturnAfter;
    return result;
}

vec4 DrawGridRadiusRange(vec4 result, NearRayOrbit o, bool hasTermination, float termination, inout float side,
                         int first, int last, out bool stopped, RayObservation rayObservation)
{
    stopped = false;
    vec2 horizons = KerrHorizonRadii(o.a, o.Q2);
    for (int i = first; i < last && !MaterialIsOpaque(); i++)
    {
        vec4 hit = radiusStorage.Hits[i];
        int tag = int(hit.w), id = tag & 7;
        bool outgoing = (tag & 8) != 0;
        bool radialNegative = (tag & 16) != 0;
        float r = radiusStorage.Targets[id];
        vec3 N, W;
        float polar;
        SharedAngularSample(observation.Angular, hit.x, N, W, polar);
        float cs = cos(hit.y), sn = sin(hit.y);
        N = normalize(vec3(cs * N.x + sn * N.z, N.y, -sn * N.x + cs * N.z));
        vec4 X = vec4(vec3(sqrt(r * r + o.a * o.a), r, sqrt(r * r + o.a * o.a)) * N,
                      o.a == 0.0 ? 0.0 : hit.z + o.a * o.a * o.E * polar);
        result = DrawGridEvent(result, X, N, r, tag, o, hasTermination, termination, side, stopped, rayObservation);
        if (stopped)
            break;
    }
    return result;
}

vec4 DrawGridRadiusQueries(vec4 result, NearRayOrbit o, bool hasTermination, float termination, inout float side,
                           RayObservation rayObservation, RadiusQueryState radiusQuery)
{
    bool stopped;
    return DrawGridRadiusRange(result, o, hasTermination, termination, side, 0, radiusQuery.HitCount, stopped,
                               rayObservation);
}

// 沿端点 Hermite 曲线求视界网格交点。
// 输入 BaseColor、两端 X/P、KN/系参数、终点空间侧、仿射跨度、内视界开关及单调有符号半径信息，返回叠加后的 RGBA。
vec4 GridColorSimple(vec4 BaseColor, RaySegment segment, float PhysicalSpinA, float PhysicalQ2, bool showInnerGrid,
                     bool MonotonicR, vec2 SignedR, RayObservation rayObservation)
{
    vec4  RayPos      = segment.End.Readout.Position;
    vec4  LastRayPos  = segment.Start.Readout.Position;
    vec4  P_cov       = segment.End.Readout.Covector;
    vec4  LastP_cov   = segment.Start.Readout.Covector;
    bool  isoutgoing  = segment.Outgoing;
    float EndStepSign = segment.Side;
    float dlambda     = segment.AffineStep;

    if (MonotonicR && !GridSegmentIntersects(SignedR.x, SignedR.y, PhysicalSpinA, PhysicalQ2))
        return BaseColor;
    vec4 CurrentResult = BaseColor;
    if (MaterialIsOpaque())
        return CurrentResult;

    const int MaxGrids = 5;

    float SignedGridRadii[MaxGrids];
    vec3 GridColors[MaxGrids];
    bool IsHorizonGrid[MaxGrids];
    int GridCount = 0;

    float StartStepSign = GetIntermediateSign(RayPos, LastRayPos, EndStepSign, PhysicalSpinA);
    bool bHasCrossed = StartStepSign != EndStepSign;
    float t_cross = -1.0;
    vec3 DiskHitPos = vec3(0.0);
    vec4 DiskHitX = vec4(0.0); // 新增：用于记录赤道盘相交时的四维坐标信息

    // --- 【修改 2：计算端点坐标速度与 Hermite 曲线切线】 ---
    // 共用轨道读出提供的端点切向，缩放到本段仿射参数。
    vec4 T0 = segment.Start.Readout.Tangent * dlambda;
    vec4 T1 = segment.End.Readout.Tangent * dlambda;

    // --- 【修改 3：赤道盘相交改为三次曲线求根】 ---
    if (LastRayPos.y * RayPos.y < 0.0)
    {
        float denom = (LastRayPos.y - RayPos.y);
        if (denom != 0.0)
        {
            t_cross = LastRayPos.y / denom; // 线性初猜

            // 牛顿迭代求三次 Hermite 曲线在 y 轴的精确零点
            for (int iter = 0; iter < 3; iter++)
            {
                float t2 = t_cross * t_cross;
                float t3 = t2 * t_cross;

                // 基函数
                float h00 = 2.0 * t3 - 3.0 * t2 + 1.0;
                float h10 = t3 - 2.0 * t2 + t_cross;
                float h01 = -2.0 * t3 + 3.0 * t2;
                float h11 = t3 - t2;
                float yt = h00 * LastRayPos.y + h10 * T0.y + h01 * RayPos.y + h11 * T1.y;

                // 导数
                float dh00 = 6.0 * t2 - 6.0 * t_cross;
                float dh10 = 3.0 * t2 - 4.0 * t_cross + 1.0;
                float dh01 = -6.0 * t2 + 6.0 * t_cross;
                float dh11 = 3.0 * t2 - 2.0 * t_cross;
                float dyt = dh00 * LastRayPos.y + dh10 * T0.y + dh01 * RayPos.y + dh11 * T1.y;

                if (abs(dyt) < 1e-30)
                    break;
                t_cross -= yt / dyt;
            }
            t_cross = clamp(t_cross, 0.0, 1.0);

            // 依据精确 t 计算交点四维坐标
            float t2 = t_cross * t_cross;
            float t3 = t2 * t_cross;
            vec4 H = vec4(2.0 * t3 - 3.0 * t2 + 1.0, t3 - 2.0 * t2 + t_cross, -2.0 * t3 + 3.0 * t2, t3 - t2);
            DiskHitX = H.x * LastRayPos + H.y * T0 + H.z * RayPos + H.w * T1;
            DiskHitPos = DiskHitX.xyz;

            // 分支符号沿用主光路的穿盘判定，插值只细化交点。
        }
    }
    // ---------------------------------------------

    bool CheckPositive = (StartStepSign > 0.0) || (EndStepSign > 0.0);
    bool CheckNegative = (StartStepSign < 0.0) || (EndStepSign < 0.0);

    float HorizonDiscrim = 0.25 - (PhysicalSpinA * PhysicalSpinA + PhysicalQ2);
    vec2 HorizonRadii = KerrHorizonRadii(PhysicalSpinA, PhysicalQ2);
    float RH_Outer = HorizonRadii.x;
    float RH_Inner = HorizonRadii.y;
    bool HasHorizon = HorizonDiscrim >= 0.0;

    if (CheckPositive)
    {
        SignedGridRadii[GridCount] = 70.0;
        GridColors[GridCount] = 0.3 * vec3(0.0, 1.0, 1.0);
        IsHorizonGrid[GridCount] = false;
        GridCount++;

        if (HasHorizon)
        {
            SignedGridRadii[GridCount] = RH_Outer;
            GridColors[GridCount] = 0.3 * vec3(0.0, 1.0, 0.0);
            IsHorizonGrid[GridCount] = true;
            GridCount++;
            if (showInnerGrid && RH_Inner > 0.0 && RH_Inner != RH_Outer)
            {
                SignedGridRadii[GridCount] = RH_Inner;
                GridColors[GridCount] = 0.3 * vec3(1.0, 0.0, 0.0);
                IsHorizonGrid[GridCount] = true;
                GridCount++;
            }
        }
    }

    if (CheckNegative)
    {
        SignedGridRadii[GridCount] = -70.0;
        GridColors[GridCount] = 0.3 * vec3(1.0, 0.0, 1.0);
        IsHorizonGrid[GridCount] = false;
        GridCount++;
        if (HasHorizon && RH_Inner < 0.0 && showInnerGrid)
        {
            SignedGridRadii[GridCount] = RH_Inner;
            GridColors[GridCount] = 0.3 * vec3(1.0, 0.0, 0.0);
            IsHorizonGrid[GridCount] = true;
            GridCount++;
        }
    }

    vec3 O = LastRayPos.xyz;
    vec3 D_vec = RayPos.xyz - LastRayPos.xyz;

    for (int i = 0; i < GridCount; i++)
    {
        if (MaterialIsOpaque())
            break;

        float TargetSignedR = SignedGridRadii[i];
        float TargetGeoR = abs(TargetSignedR);
        vec3 TargetColor = GridColors[i];

        vec2 roots = IntersectGridEllipsoid(O, D_vec, TargetGeoR, PhysicalSpinA);

        float t_hits[2];
        t_hits[0] = roots.x;
        t_hits[1] = roots.y;
        if (t_hits[0] > t_hits[1])
        {
            float temp = t_hits[0];
            t_hits[0] = t_hits[1];
            t_hits[1] = temp;
        }

        for (int j = 0; j < 2; j++)
        {
            float t = t_hits[j];

            if (t > 0.0 && t <= 1.0)
            {

                float HitPointSign = StartStepSign;
                if (bHasCrossed)
                {
                    if (t > t_cross)
                    {
                        HitPointSign = EndStepSign;
                    }
                }

                // 在原系细化交点。椭球的解析法向不需要对 r 做差分。
                float r2 = TargetGeoR * TargetGeoR;
                vec3 InvAxisSq = vec3(1.0 / (r2 + PhysicalSpinA * PhysicalSpinA), 1.0 / r2,
                                      1.0 / (r2 + PhysicalSpinA * PhysicalSpinA));
                for (int iter = 0; iter < 3; iter++)
                {
                    float t2 = t * t;
                    float t3 = t2 * t;
                    vec4 H = vec4(2.0 * t3 - 3.0 * t2 + 1.0, t3 - 2.0 * t2 + t, -2.0 * t3 + 3.0 * t2, t3 - t2);
                    vec4 dH =
                        vec4(6.0 * t2 - 6.0 * t, 3.0 * t2 - 4.0 * t + 1.0, -6.0 * t2 + 6.0 * t, 3.0 * t2 - 2.0 * t);
                    vec3 Pos = (H.x * LastRayPos + H.y * T0 + H.z * RayPos + H.w * T1).xyz;
                    vec3 Tangent = (dH.x * LastRayPos + dH.y * T0 + dH.z * RayPos + dH.w * T1).xyz;
                    vec3 Normal = Pos * InvAxisSq;
                    float Slope = 2.0 * dot(Normal, Tangent);
                    if (abs(Slope) < 1e-20)
                        break;
                    t -= (dot(Pos, Normal) - 1.0) / Slope;
                }
                if (!(t > 0.0 && t <= 1.0))
                    continue;
                if (j == 1 && abs(t - t_hits[0]) < 1e-6)
                    continue;
                t_hits[j] = t;

                // 依据精确 t 提取四维坐标
                float t2 = t * t;
                float t3 = t2 * t;
                vec4 H = vec4(2.0 * t3 - 3.0 * t2 + 1.0, t3 - 2.0 * t2 + t, -2.0 * t3 + 3.0 * t2, t3 - t2);
                vec4 HitX = H.x * LastRayPos + H.y * T0 + H.z * RayPos + H.w * T1;

                vec3 HitPos = HitX.xyz;
                float HitTime = HitX.w;
                // ----------------------------------------------------

                HitPointSign = (bHasCrossed && t > t_cross) ? EndStepSign : StartStepSign;
                if (HitPointSign * TargetSignedR < 0.0)
                    continue;
                if (abs(dot(HitPos, HitPos * InvAxisSq) - 1.0) > 1e-4)
                    continue;

                bool  IngoingBranch = !isoutgoing;
                float HorizonEnergy = 0.0;
                if (IsHorizonGrid[i])
                {
                    float omegaH  = PhysicalSpinA / (TargetSignedR * TargetSignedR + PhysicalSpinA * PhysicalSpinA);
                    HorizonEnergy = segment.Constants.Energy - omegaH * segment.Constants.AngularMomentum;
                    float radialVelocity = mix(segment.Start.Orbit.V, segment.End.Orbit.V, t);
                    IngoingBranch        = IsIngoingHorizonGridRay(radialVelocity, HorizonEnergy, isoutgoing);
                }

                // 普通网格使用 Ingoing 纹理；真实视界按分支使用正则共转相位。
                vec3 PatternPos = HitPos;
                float PatternTime = HitTime;
                if (isoutgoing && !IsHorizonGrid[i])
                {
                    vec4 tempX = vec4(HitPos, HitTime);
                    TransportPositionAtRadius(tempX, TargetSignedR, 0.5, PhysicalSpinA, PhysicalQ2, true);
                    PatternPos = tempX.xyz;
                    PatternTime = tempX.w;
                }

                float Omega = IsHorizonGrid[i]
                                  ? PhysicalSpinA / (TargetSignedR * TargetSignedR + PhysicalSpinA * PhysicalSpinA)
                                  : GetZamoOmega(TargetSignedR, PhysicalSpinA, PhysicalQ2, PatternPos.y);

                float Phi_raw = atan(PatternPos.z, abs(PatternPos.x) + abs(PatternPos.z) > 1e-12 ? PatternPos.x : 1.0);
                float BaseOmega =
                    IsHorizonGrid[i] ? Omega : GetZamoOmega(TargetSignedR, PhysicalSpinA, PhysicalQ2, 0.0);
                float Phi = Phi_raw + Omega * PatternTime + BaseOmega * SingleAnimationTime;
                if (IsHorizonGrid[i])
                {
                    Phi = HorizonGridPhase(HitX, TargetSignedR, PhysicalSpinA, isoutgoing, IngoingBranch);
                }

                float CosTheta = clamp(PatternPos.y / TargetGeoR, -1.0, 1.0);
                float Theta = acos(CosTheta);
                float SinTheta = sqrt(max(0.0, 1.0 - CosTheta * CosTheta));

                float DensityPhi = 24.0;
                float DensityTheta = 13.0;
                float DistFactor = min(20.0, length(PatternPos));
                float LineWidth = 0.002 * DistFactor;
                LineWidth = clamp(LineWidth, 0.01, 0.15);

                float PatternPhi = abs(fract(Phi / (2.0 * kPi) * DensityPhi) - 0.5);
                float GridPhi = (1.0 - smoothstep(0.0, LineWidth / max(0.005, SinTheta), PatternPhi));

                float PatternTheta = abs(fract(Theta / kPi * DensityTheta) - 0.5);
                float GridTheta = (1.0 - smoothstep(0.0, LineWidth, PatternTheta));

#ifdef GRID_PHASE_WRITE
                uint phaseTag = 32u +
                                uint(TargetSignedR == 70.0       ? 1
                                     : TargetSignedR == -70.0    ? 2
                                     : TargetSignedR == RH_Outer ? 3
                                                                 : 4) +
                                (isoutgoing ? 8u : 0u) + (SignedR.y > SignedR.x ? 16u : 0u);
                RecordGridPhase(vec2(Phi / (2.0 * kPi) * DensityPhi, Theta / kPi * DensityTheta),
                                vec2(LineWidth / max(0.005, SinTheta), LineWidth), phaseTag);
#endif
                float GridIntensity = max(GridPhi, GridTheta);

                float E_emit = 1.0;
                if (!IsHorizonGrid[i])
                {
                    float Omega_zamo = GetZamoOmega(TargetSignedR, PhysicalSpinA, PhysicalQ2, HitPos.y);
                    E_emit = CircularObserverEnergy(segment.Constants.Energy, segment.Constants.AngularMomentum,
                                                    TargetSignedR, HitPos.y, dot(HitPos.xz, HitPos.xz), PhysicalSpinA,
                                                    PhysicalQ2, Omega_zamo);
                }

                if (GridIntensity > 0.01)
                {
                    vec4 GridCol = vec4(TargetColor * 2.0, 1.0);
                    if (IsHorizonGrid[i])
                    {
                        GridCol.rgb = HorizonGridColor(TargetSignedR, HorizonRadii, IngoingBranch, HorizonEnergy,
                                                       rayObservation); //视界面的负能剔除在这个函数内部
                    }
                    else if (E_emit * rayObservation.Energy < 0.0)
                    {
                        float cMax = max(max(GridCol.r, GridCol.g), GridCol.b);
                        float cMin = min(min(GridCol.r, GridCol.g), GridCol.b);
                        GridCol.rgb = vec3(cMax + cMin) - GridCol.rgb;
                        if (iWhitehole == 0)
                            GridCol.rgba = vec4(0.0);
                    }
                    // -----------------------------------------

                    float Alpha = GridIntensity * 0.8 * GridCol.a;
                    CurrentResult.rgb += NPGS_BH_OVERLAY_SCALE * GridCol.rgb * Alpha * MaterialTransmission;
                    ApplyMaterialOpacity(CurrentResult, Alpha);
                }
            }
        }
    }

    if (bHasCrossed && !MaterialIsOpaque())
    {

        float HitRho = length(DiskHitPos.xz);
        float a_abs = abs(PhysicalSpinA);
        float HitTime_disk = DiskHitX.w;
        // --- 提取统一网格相位的偏移 ---
        vec3 PatternPosDisk = DiskHitPos;
        if (isoutgoing)
        {
            vec4 tempX = vec4(DiskHitPos, HitTime_disk);
            float diskSign = (length(DiskHitPos.xz) < abs(PhysicalSpinA)) ? -StartStepSign : StartStepSign;
            TransportPosition(tempX, diskSign, 0.5, PhysicalSpinA, PhysicalQ2, true);
            PatternPosDisk = tempX.xyz;
        }

        float Phi_raw =
            atan(PatternPosDisk.z, abs(PatternPosDisk.x) + abs(PatternPosDisk.z) > 1e-12 ? PatternPosDisk.x : 1.0);
        float Phi = Phi_raw;

        float DensityPhi = 24.0;
        float DistFactor = length(DiskHitPos);
        float LineWidth = 0.002 * DistFactor;
        LineWidth = clamp(LineWidth, 0.01, 0.1);

        float PatternPhi = abs(fract(Phi / (2.0 * kPi) * DensityPhi) - 0.5);
        float GridPhi = (1.0 - smoothstep(0.0, LineWidth / max(0.1, HitRho / a_abs), PatternPhi));

        float NormalizedRho = HitRho / max(1e-6, a_abs);
        float DensityRho = 5.0;
        float PatternRho = abs(fract(NormalizedRho * DensityRho) - 0.5);
        float GridRho = (1.0 - smoothstep(0.0, LineWidth, PatternRho));

#ifdef GRID_PHASE_WRITE
        RecordGridPhase(vec2(Phi / (2.0 * kPi) * DensityPhi, NormalizedRho * DensityRho),
                        vec2(LineWidth / max(0.1, HitRho / a_abs), LineWidth),
                        37u + (isoutgoing ? 8u : 0u) + (SignedR.y > SignedR.x ? 16u : 0u));
#endif
        float GridIntensity = max(GridPhi, GridRho);

        // --- 【修改：新增计算静态能量投影】 ---

        float E_emit_disk = segment.Constants.Energy;
        // ---------------------------------

        if (GridIntensity > 0.01)
        {
            vec3 RingColor = 0.3 * vec3(1.0, 1.0, 1.0);
            vec4 GridCol = vec4(RingColor * 5.0, 1.0);

            // --- 【修改：新增负能量判断与反色/剔除逻辑】 ---
            if (E_emit_disk * rayObservation.Energy < 0.0)
            {
                float cMax = max(max(GridCol.r, GridCol.g), GridCol.b);
                float cMin = min(min(GridCol.r, GridCol.g), GridCol.b);
                GridCol.rgb = vec3(cMax + cMin) - GridCol.rgb;
                if (iWhitehole == 0)
                    GridCol.rgba = vec4(0.0);
            }
            // -----------------------------------------

            float Alpha = GridIntensity * 0.8 * GridCol.a;
            CurrentResult.rgb += NPGS_BH_OVERLAY_SCALE * GridCol.rgb * Alpha * MaterialTransmission;
            ApplyMaterialOpacity(CurrentResult, Alpha);
        }
    }

    return CurrentResult;
}

// 沿光路段绘制空间网格。
// 输入已有颜色、两端事件、当前协变动量、观者能量、KN 参数、系方向和终点空间侧，返回合成 RGBA。
vec4 GridColor(vec4 BaseColor, RaySegment segment, float PhysicalSpinA, float PhysicalQ2, RayObservation rayObservation)
{
    vec4  RayPos      = segment.End.Readout.Position;
    vec4  LastRayPos  = segment.Start.Readout.Position;
    vec4  iP_cov      = segment.End.Readout.Covector;
    float iE_obs      = segment.Constants.Energy;
    bool  isoutgoing  = segment.Outgoing;
    float EndStepSign = segment.Side;

    vec4 CurrentResult = BaseColor;
    if (MaterialIsOpaque())
        return CurrentResult;

    const int MaxGrids = 12;
    float SignedGridRadii[MaxGrids];
    bool IsHorizonGrid[MaxGrids];
    int GridCount = 0;

    float StartStepSign = EndStepSign;
    bool bHasCrossed = false;
    float t_cross = -1.0;
    vec3 DiskHitPos = vec3(0.0);

    if (LastRayPos.y * RayPos.y < 0.0)
    {
        float denom = (LastRayPos.y - RayPos.y);
        if (abs(denom) > 1e-9)
        {
            t_cross = LastRayPos.y / denom;
            DiskHitPos = mix(LastRayPos.xyz, RayPos.xyz, t_cross);

            if (length(DiskHitPos.xz) < abs(PhysicalSpinA))
            {
                StartStepSign = -EndStepSign;
                bHasCrossed = true;
            }
        }
    }

    bool CheckPositive = (StartStepSign > 0.0) || (EndStepSign > 0.0);
    bool CheckNegative = (StartStepSign < 0.0) || (EndStepSign < 0.0);

    float HorizonDiscrim = 0.25 - (PhysicalSpinA * PhysicalSpinA + PhysicalQ2);
    vec2 HorizonRadii = KerrHorizonRadii(PhysicalSpinA, PhysicalQ2);
    float RH_Outer = HorizonRadii.x;
    float RH_Inner = HorizonRadii.y;

    if (CheckPositive)
    {
        if (HorizonDiscrim >= 0.0)
        {
            IsHorizonGrid[GridCount] = true;
            SignedGridRadii[GridCount++] = RH_Outer;
        }
        IsHorizonGrid[GridCount] = false;
        SignedGridRadii[GridCount++] = 20.0;

        if (HorizonDiscrim >= 0.0 && RH_Inner > 0.0 && RH_Inner != RH_Outer)
        {
            IsHorizonGrid[GridCount] = true;
            SignedGridRadii[GridCount++] = RH_Inner;
        }
    }

    if (CheckNegative)
    {
        IsHorizonGrid[GridCount] = false;
        SignedGridRadii[GridCount++] = -3.0;
        IsHorizonGrid[GridCount] = false;
        SignedGridRadii[GridCount++] = -10.0;
        if (HorizonDiscrim >= 0.0 && RH_Inner < 0.0)
        {
            IsHorizonGrid[GridCount] = true;
            SignedGridRadii[GridCount++] = RH_Inner;
        }
    }

    vec3 O = LastRayPos.xyz;
    vec3 D_vec = RayPos.xyz - LastRayPos.xyz;

    for (int i = 0; i < GridCount; i++)
    {
        if (MaterialIsOpaque())
            break;

        float TargetSignedR = SignedGridRadii[i];
        float TargetGeoR = abs(TargetSignedR);

        vec2 roots = IntersectGridEllipsoid(O, D_vec, TargetGeoR, PhysicalSpinA);

        float t_hits[2];
        t_hits[0] = roots.x;
        t_hits[1] = roots.y;

        if (t_hits[0] > t_hits[1])
        {
            float temp = t_hits[0];
            t_hits[0] = t_hits[1];
            t_hits[1] = temp;
        }

        for (int j = 0; j < 2; j++)
        {
            float t = t_hits[j];

            if (t > 0.0 && t <= 1.0)
            {

                float HitPointSign = StartStepSign;
                if (bHasCrossed)
                {
                    if (t > t_cross)
                    {
                        HitPointSign = EndStepSign;
                    }
                }

                if (HitPointSign * TargetSignedR < 0.0)
                    continue;

                vec3 HitPos = O + D_vec * t;
                float CheckR = KerrSchildRadius(HitPos, PhysicalSpinA, HitPointSign);
                if (abs(CheckR - TargetSignedR) > 0.1 * TargetGeoR + 0.1)
                    continue;

                float HitTime = mix(LastRayPos.w, RayPos.w, t);
                vec4 HitX = vec4(HitPos, HitTime);

                bool  IngoingBranch = !isoutgoing;
                float HorizonEnergy = 0.0;
                float Omega;
                float Shift = 1.0;
                bool NegativeEnergy = false;
                if (IsHorizonGrid[i])
                {
                    Omega = PhysicalSpinA / (TargetSignedR * TargetSignedR + PhysicalSpinA * PhysicalSpinA);
                    HorizonEnergy        = segment.Constants.Energy - Omega * segment.Constants.AngularMomentum;
                    float radialVelocity = mix(segment.Start.Orbit.V, segment.End.Orbit.V, t);
                    IngoingBranch        = IsIngoingHorizonGridRay(radialVelocity, HorizonEnergy, isoutgoing);
                }
                else
                {
                    Omega = GetZamoOmega(TargetSignedR, PhysicalSpinA, PhysicalQ2, HitPos.y);
                    float E_emit   = CircularObserverEnergy(segment.Constants.Energy, segment.Constants.AngularMomentum,
                                                            TargetSignedR, HitPos.y, dot(HitPos.xz, HitPos.xz),
                                                            PhysicalSpinA, PhysicalQ2, Omega);
                    NegativeEnergy = E_emit * rayObservation.Energy < 0.0;
                    Shift = RayFrequencyRatio(E_emit, 1e-6, rayObservation);
                }

                // 普通网格使用 Ingoing 纹理；视界忽略频移，直接显示几何分支。
                vec3 PatternPos = HitPos;
                float PatternTime = HitTime;
                if (isoutgoing && !IsHorizonGrid[i])
                {
                    vec4 tempX = vec4(HitPos, HitTime);
                    // out_to_in = true 转换为 Ingoing
                    TransportPositionAtRadius(tempX, TargetSignedR, 0.5, PhysicalSpinA, PhysicalQ2, true);
                    PatternPos = tempX.xyz;
                    PatternTime = tempX.w;
                }

                float Phi_raw = atan(PatternPos.z, abs(PatternPos.x) + abs(PatternPos.z) > 1e-12 ? PatternPos.x : 1.0);
                float BaseOmega =
                    IsHorizonGrid[i] ? Omega : GetZamoOmega(TargetSignedR, PhysicalSpinA, PhysicalQ2, 1.0);
                float Phi = Phi_raw + Omega * PatternTime + BaseOmega * SingleAnimationTime;
                if (IsHorizonGrid[i])
                {
                    Phi = HorizonGridPhase(HitX, TargetSignedR, PhysicalSpinA, isoutgoing, IngoingBranch);
                }

                float CosTheta = clamp(PatternPos.y / TargetGeoR, -1.0, 1.0);
                float Theta = acos(CosTheta);
                float SinTheta = sqrt(max(0.0, 1.0 - CosTheta * CosTheta));

                float DensityPhi = 24.0;
                float DensityTheta = 12.0;
                float DistFactor = length(PatternPos);
                float LineWidth = 0.001 * DistFactor;
                LineWidth = clamp(LineWidth, 0.01, 0.1);

                float PatternPhi = abs(fract(Phi / (2.0 * kPi) * DensityPhi) - 0.5);
                float GridPhi = (1.0 - smoothstep(0.0, LineWidth / max(0.005, SinTheta), PatternPhi));

                float PatternTheta = abs(fract(Theta / kPi * DensityTheta) - 0.5);
                float GridTheta = (1.0 - smoothstep(0.0, LineWidth, PatternTheta));

                float GridIntensity = max(GridPhi, GridTheta);

                if (GridIntensity > 0.01)
                {
                    vec4 GridCol;
                    if (IsHorizonGrid[i])
                    {
                        GridCol = vec4(
                            HorizonGridColor(TargetSignedR, HorizonRadii, IngoingBranch, HorizonEnergy, rayObservation),
                            1.0);
                    }
                    else
                    {
                        float BaseTemp = 6500.0;
                        vec3 BlackbodyColor = KelvinToRgb(BaseTemp * Shift);
                        float Intensity = min(1.5 * pow(Shift, 4.0), 20.0);
                        GridCol = vec4(BlackbodyColor * Intensity, 1.0);
                        if (NegativeEnergy)
                        {
                            float hi = max(max(GridCol.r, GridCol.g), GridCol.b);
                            float lo = min(min(GridCol.r, GridCol.g), GridCol.b);
                            GridCol.rgb = vec3(hi + lo) - GridCol.rgb;
                            if (iWhitehole == 0)
                                GridCol = vec4(0.0);
                        }
                    }
                    float Alpha = GridIntensity * 0.5 * GridCol.a;
                    CurrentResult.rgb += NPGS_BH_OVERLAY_SCALE * GridCol.rgb * Alpha * MaterialTransmission;
                    ApplyMaterialOpacity(CurrentResult, Alpha);
                }
            }
        }
    }

    // --- 赤道面的网格处理同样映射为统一相空间 ---
    if (bHasCrossed && !MaterialIsOpaque())
    {

        float HitRho = length(DiskHitPos.xz);
        float a_abs = abs(PhysicalSpinA);
        float HitTime_disk = mix(LastRayPos.w, RayPos.w, t_cross);

        vec3 PatternPosDisk = DiskHitPos;
        if (isoutgoing)
        {
            vec4 tempX = vec4(DiskHitPos, HitTime_disk);
            float diskSign = (length(DiskHitPos.xz) < abs(PhysicalSpinA)) ? -StartStepSign : StartStepSign;
            TransportPosition(tempX, diskSign, 0.5, PhysicalSpinA, PhysicalQ2, true);
            PatternPosDisk = tempX.xyz;
        }

        float Phi_raw =
            atan(PatternPosDisk.z, abs(PatternPosDisk.x) + abs(PatternPosDisk.z) > 1e-12 ? PatternPosDisk.x : 1.0);
        float Phi = Phi_raw;

        float DensityPhi = 24.0;
        float DistFactor = length(DiskHitPos);
        float LineWidth = 0.001 * DistFactor;
        LineWidth = clamp(LineWidth, 0.01, 0.1);

        float PatternPhi = abs(fract(Phi / (2.0 * kPi) * DensityPhi) - 0.5);
        float GridPhi = (1.0 - smoothstep(0.0, LineWidth / max(0.1, HitRho / a_abs), PatternPhi));

        float NormalizedRho = HitRho / max(1e-6, a_abs);
        float DensityRho = 5.0;
        float PatternRho = abs(fract(NormalizedRho * DensityRho) - 0.5);
        float GridRho = (1.0 - smoothstep(0.0, LineWidth, PatternRho));

        float GridIntensity = max(GridPhi, GridRho);

        if (GridIntensity > 0.01)
        {
            // (频移由于和空间无关依然使用原始数据)

            float E_emit = segment.Constants.Energy;
            float Shift = RayFrequencyRatio(E_emit, 1e-6, rayObservation);

            float BaseTemp = 6500.0;
            vec3 BlackbodyColor = KelvinToRgb(BaseTemp * Shift);
            float Intensity = min(2.0 * pow(Shift, 4.0), 30.0);

            vec4 GridCol = vec4(BlackbodyColor * Intensity, 1.0);
            if (E_emit * rayObservation.Energy < 0.0)
            {
                float hi = max(max(GridCol.r, GridCol.g), GridCol.b);
                float lo = min(min(GridCol.r, GridCol.g), GridCol.b);
                GridCol.rgb = vec3(hi + lo) - GridCol.rgb;
                if (iWhitehole == 0)
                    GridCol = vec4(0.0);
            }

            float Alpha = GridIntensity * 0.5 * GridCol.a;
            CurrentResult.rgb += NPGS_BH_OVERLAY_SCALE * GridCol.rgb * Alpha * MaterialTransmission;
            ApplyMaterialOpacity(CurrentResult, Alpha);
        }
    }

    return CurrentResult;
}

// =============================================================================
// SECTION 7: 阴影边界、网格合成与主循环
// =============================================================================

#include "SingleDisplayResult.glsl"

float SolveCubicMaxReal(float P, float K)
{
    if (P >= 0.0)
        return 0.0; // 理论上黑洞情形P均为负
    float sqrt_term = sqrt(-P / 3.0);
    // 限制 acos 输入在 [-1, 1] 防止 NaN
    float val = (3.0 * K) / (2.0 * P) * sqrt(-3.0 / P);
    float acos_term = acos(clamp(val, -1.0, 1.0));
    return 2.0 * sqrt_term * cos(acos_term / 3.0);
}

float SolveQuarticU(float M, float Q2, float a, float sign_term, bool is_max_root)
{
    float M2 = M * M;

    // 系数
    float c2 = 2.0 * Q2 - 3.0 * M2;
    float c1 = sign_term * (-2.0 * a * M2);
    float c0 = Q2 * Q2 - M2 * Q2;

    // 初始猜测：
    // 顺行(A, 小根)，u 较小 (r 接近 M 或 2M)
    // 逆行(B, 大根)，u 较大 (r 接近 3M 或 4M)
    float u = is_max_root ? 2.2 * M : 0.8 * M;

    // 牛顿迭代求解
    for (int i = 0; i < 8; i++)
    {
        float u2 = u * u;
        float u3 = u2 * u;

        float f = u2 * u2 + c2 * u2 + c1 * u + c0;
        float df = 4.0 * u3 + 2.0 * c2 * u + c1;

        if (abs(df) < 1e-6)
            break;
        u = u - f / df;
    }
    return abs(u);
}

float GetDropFrameAngle(float SinThetaStat, float CosThetaStat, float r, float M, float Q2, float a, int ObserverMode)
{
    // 静态观者 (ObserverMode == 0)
    if (ObserverMode == 0)
    {
        return atan(SinThetaStat, CosThetaStat);
    }

    // 落体观者 (ObserverMode == 1)
    float a2 = a * a;
    float r2 = r * r;
    float MassChargeTerm = 2.0 * M * r - Q2;

    float numerator_v = MassChargeTerm * (r2 + a2);
    float denominator_v = r2 * (r2 + a2) + a2 * MassChargeTerm;

    float v_sq = numerator_v / max(1e-9, denominator_v);
    v_sq = (1.0 + 0.05 * a) * min(0.9999, max(0.0, v_sq)); //略微加速、增强收缩，作为冗余
    float v = sqrt(v_sq);

    // 应用相对论光行差
    // sin(θ') = sin(θ) * sqrt(1-v^2) / (1 + v*cos(θ))
    // cos(θ') = (cos(θ) + v) / (1 + v*cos(θ))

    float denom = 1.0 + v * CosThetaStat;
    float sin_fall = SinThetaStat * sqrt(max(0.0, 1.0 - v_sq));
    float cos_fall = CosThetaStat + v;

    return atan(sin_fall, cos_fall);
}

float GetShadowHalfAngleRN(float r, float M, float Q2, int ObserverMode)
{
    float M2 = M * M;
    float r2 = r * r;

    // 光子球半径 r_ps
    float term_root = sqrt(max(0.0, 9.0 * M2 - 8.0 * Q2));
    float r_ps = 0.5 * (3.0 * M + term_root);

    // 临界碰撞参数 b_c
    float metric_factor_ps = 1.0 - 2.0 * M / r_ps + Q2 / (r_ps * r_ps);
    float b_c = r_ps / sqrt(max(1e-6, metric_factor_ps));

    // 计算静态观者的 Sin 和 Cos
    // f(r) = 1 - 2M/r + Q^2/r^2
    float f_r = 1.0 - 2.0 * M / r + Q2 / r2;
    float sqrt_f = sqrt(max(0.0, f_r));

    // Sin = (b_c / r) * sqrt(f)
    float sin_theta_stat = (b_c / r) * sqrt_f;

    // 判断光子球内外来决定 Cos 的符号
    // r < r_ps 时，阴影遮挡超过半个天空，为钝角 (Cos < 0)
    // 增加一个微小的 epsilon 防止 r == r_ps 时闪烁
    float cos_sign = (r >= r_ps - 1e-4) ? 1.0 : -1.0;

    // 计算 Cos
    float cos_theta_stat = cos_sign * sqrt(max(0.0, 1.0 - sin_theta_stat * sin_theta_stat));

    // 换坐标系
    return GetDropFrameAngle(sin_theta_stat, cos_theta_stat, r, M, Q2, 0.0, ObserverMode);
}

#include "SeparatedMedia.glsl"
#undef NPGS_BH_SEPARATED_MEDIA
#include "SeparatedReadout.glsl"

// 网格事件共用球面推进；读完后原交点槽改存预乘颜色与剩余透射率。
void SparsePrepareGrid(float gamma, int leg, RayObservation rayObservation, inout RadiusQueryState radiusQuery,
                       inout SparseGridState sparseGrid)
{
    NearRayOrbit o = radialPlan.Orbit;
    while (sparseGrid.Prepared < radiusQuery.HitCount && radiusStorage.Hits[sparseGrid.Prepared].x >= gamma)
    {
        int index = sparseGrid.Prepared++;
        vec4 hit = radiusStorage.Hits[index];
        float position = -1.0, side = 1.0;
        if (leg >= 0 && hit.x < LoadSparseAnchor(recordStorage.Offsets[leg]).Gamma)
        {
            SparseRadialMap map = LoadSparseMap(leg);
            float r = radiusStorage.Targets[int(hit.w) & 7];
            float parameter = SparseParameter(r, map.Kind, o);
            position = clamp(2.0 * ((parameter - map.Start) / (map.End - map.Start)) - 1.0, -1.0, 1.0);
        }
        bool stop;
        float savedTransmission = MaterialTransmission;
        MaterialTransmission = 1.0;
        radiusStorage.Hits[index] = DrawGridRadiusRange(vec4(0.0), o, sparseGrid.Termination, sparseGrid.TerminationR,
                                                        side, index, index + 1, stop, rayObservation);
        radiusStorage.Hits[index].a = MaterialTransmission;
        MaterialTransmission = savedTransmission;
        StoreSparseEvent(index, SparseGridEvent(position, side));
#ifdef GRID_PHASE_WRITE
        gridStorage.PhaseCounts[index] = GridPhaseCount;
#endif
        if (stop)
            radiusQuery.HitCount = sparseGrid.Prepared;
    }
}

vec4 SparseCompositeGrid(vec4 result, float position, inout float side, inout SparseGridState sparseGrid)
{
    while (sparseGrid.Drawn < sparseGrid.Prepared && LoadSparseEvent(sparseGrid.Drawn).Position <= position &&
           !MaterialIsOpaque())
    {
        side = LoadSparseEvent(sparseGrid.Drawn).Side;
#ifdef GRID_PHASE_WRITE
        sparseGrid.VisiblePhaseCount = gridStorage.PhaseCounts[sparseGrid.Drawn];
#endif
        vec4 hit = radiusStorage.Hits[sparseGrid.Drawn++];
        result.rgb += hit.rgb * MaterialTransmission;
        MaterialTransmission *= hit.a;
        result.a = 1.0 - MaterialTransmission;
    }
    return result;
}

vec4 DrawSparseGrid(vec4 result, inout float side, RayObservation rayObservation, RayPlanningState planning,
                    inout RadiusQueryState radiusQuery, inout SparseRecordState recording,
                    inout CurveSamplingState curveState, inout SparseGridState sparseGrid,
                    inout SparseStreamState sparseStream)
{
    NearRayOrbit o = radialPlan.Orbit;

    int recordedLeg = 0;
    while (!MaterialIsOpaque())
    {
        int leg;
        if (recording.Ready)
        {
            if (recordedLeg >= recording.LegCount)
                break;
            leg = recordedLeg++;
            SparseBuildCurve(leg, rayObservation, planning, radiusQuery, recording, curveState, sparseGrid);
        }
        else
        {
            if (!SparseStreamNext(rayObservation, planning, radiusQuery, recording, curveState, sparseGrid, sparseStream))
                break;
            leg = 0;
        }
        if (radiusQuery.QueriesReady)
            result = SparseCompositeGrid(result, -1.0, side, sparseGrid);
        float x = -1.0, r0;
        vec4 X0, P0;
        vec3 derivative;
        RaySample startSample = ReadGridRay(x, derivative, planning, recording, curveState);
        X0                    = startSample.Readout.Position;
        P0                    = startSample.Readout.Covector;
        r0                    = startSample.Orbit.R;

        for (int chunk = 0; chunk < 2048 && x < 1.0 && !MaterialIsOpaque(); chunk++)
        {
            float step = min(0.125, 0.06 * max(abs(r0), 0.01) / max(length(derivative), 1e-8));
            float next = min(1.0, x + max(step, 1e-5));
            if (radiusQuery.QueriesReady && sparseGrid.Drawn < sparseGrid.Prepared)
                next = min(next, LoadSparseEvent(sparseGrid.Drawn).Position);
            int gridId = -1;
            if (iGrid == 2 && !radiusQuery.QueriesReady)
            {
                for (int id = 0; id < radiusQuery.TargetCount; id++)
                {
                    float target = radiusStorage.Targets[id];
                    if (curveState.ActiveMap.Direction * (target - r0) <= 0.0)
                        continue;
                    float parameter = SparseParameter(target, curveState.ActiveMap.Kind, radialPlan.Orbit);
                    float at = 2.0 * ((parameter - curveState.ActiveMap.Start) /
                                      (curveState.ActiveMap.End - curveState.ActiveMap.Start)) -
                               1.0;
                    if (at > x && at <= next)
                    {
                        next = at;
                        gridId = id;
                    }
                }
            }
            vec4 X1, P1;
            vec3 nextDerivative;
            float r1;
            RaySample endSample = ReadGridRay(next, nextDerivative, planning, recording, curveState);
            X1                  = endSample.Readout.Position;
            P1                  = endSample.Readout.Covector;
            r1                  = endSample.Orbit.R;

            curveState.SampleStart = x;
            curveState.SampleEnd = next;
            RaySegment segment;
            segment.Start      = startSample;
            segment.End        = endSample;
            segment.Constants  = RayConstants(o.E, o.L, o.K, o.K - (o.L - o.a * o.E) * (o.L - o.a * o.E));
            segment.AffineStep = 0.0;
            segment.Side       = sign(r1);
            segment.Outgoing   = curveState.Outgoing;
            // 与网格共用单调读出。球壳交点已把段截短，先着色交点之前的介质。
            if (MediaEnabled && max(r0, r1) >= MediaRange.x && min(r0, r1) <= MediaRange.y)
            {
                int crossings = int(LoadSparseRange(leg).Crossings) + StreamCrossings;
                float affine = ChordAffine(startSample.Readout, endSample.Readout);
                ShadeMediaSegment(result, startSample.Readout, endSample.Readout, r0, r1, affine, 1.0,
                                  curveState.Outgoing, crossings);
            }
            if (iGrid == 1)
                result = GridColor(result, segment, o.a, o.Q2, rayObservation);
            else if (gridId >= 0)
            {
                vec4 gridX, gridP;
                vec3 gridDx;
                float gridR;
                RaySample gridSample = ReadGridRay(next, gridDx, planning, recording, curveState);
                gridX                = gridSample.Readout.Position;
                gridP                = gridSample.Readout.Covector;
                gridR                = gridSample.Orbit.R;

                gridR = radiusStorage.Targets[gridId];
                gridX.xyz =
                    vec3(sqrt(gridR * gridR + o.a * o.a), gridR, sqrt(gridR * gridR + o.a * o.a)) * curveState.SampleN;
                int tag = gridId + (curveState.Outgoing ? 8 : 0) + (curveState.ActiveMap.Direction > 0.0 ? 16 : 0);
                bool stopped;
                result = DrawGridEvent(result, gridX, curveState.SampleN, gridR, tag, o, sparseGrid.Termination,
                                       sparseGrid.TerminationR, side, stopped, rayObservation);
            }

            x = next;
            startSample = endSample;
            X0 = X1;
            P0 = P1;
            derivative = nextDerivative;
            r0 = r1;
            if (radiusQuery.QueriesReady)
                result = SparseCompositeGrid(result, x, side, sparseGrid);
        }
        if (x < 1.0 && !MaterialIsOpaque())
            recording.Overflow += 1.0;
        if (MaterialIsOpaque())
            break;
    }
    if (radiusQuery.QueriesReady && !MaterialIsOpaque())
    {
        SparsePrepareGrid(observation.Angular.Gamma, -1, rayObservation, radiusQuery, sparseGrid);
        result = SparseCompositeGrid(result, 1.0, side, sparseGrid);
    }
#ifdef GRID_PHASE_WRITE
    if (radiusQuery.QueriesReady)
        GridPhaseCount = sparseGrid.VisiblePhaseCount;
#endif

    return result;
}

// 输入为物体 KS 图内的事件和协变四动量，保留动量尺度与接收能量。
// 偏振常数、采样相位及延拓分支属于光线；此处不读取像素、镜头或相机模式。
SingleTraceResult TraceBlackHoleRay(BlackHoleRay ray)
{
    BeginMedia(ray);
    MaterialTransmission = 1.0 - clamp(ray.AccumColor.a, 0.0, 1.0);
    RayObservation rayObservation = ray.Observation;
    TransportObservation = ray.Observation;

    buildModel.Initialized = false;
    bakedCurve.Mode = 0;
    PhaseDiagnostics = vec4(0.0);
    DiagnosticAngularSteps = 0;


    RayPlanningState planning;
    planning.Request = false;
    planning.PlanReady = false;

    RadiusQueryState radiusQuery;
    radiusQuery.TargetCount = 0;
    radiusQuery.HitCount = 0;
    radiusQuery.Queries = false;
    radiusQuery.QueriesReady = false;

    SparseRecordState recording;
    recording.Requested = false;
    recording.Recording = false;
    recording.Ready = false;
    recording.LegCount = 0;
    recording.CurrentLeg = -1;
    recording.Crossings = 0;
    recording.RecordCount = 0;
    recording.CurrentCount = SparseNodes;
    recording.Inside = false;
    recording.FarRooted = false;
    recording.Used = 0.0;
    recording.RecordedNodes = 0.0;
    recording.Overflow = 0.0;

    CurveSamplingState curveState;

    curveState.NativeChart = false;
    curveState.Outgoing = false;
    curveState.Side = 1.0;

    SparseGridState sparseGrid;
    sparseGrid.VisiblePhaseCount = 0;
    sparseGrid.Prepared = 0;
    sparseGrid.Drawn = 0;
    sparseGrid.Termination = false;
    sparseGrid.TerminationR = 0.0;

    SparseStreamState sparseStream;
    sparseStream.Position = -1.0;
    sparseStream.Started = false;
    sparseStream.Pending = false;

    // 主循环输出与初始光线。
    // 自旋/电荷 量纲化
    float PhysicalSpinA = iSpin * CONST_M;
    float PhysicalQ2 = iQ2 * CONST_M * CONST_M;

    // 视界位置
    float HorizonDiscrim = 0.25 - (PhysicalSpinA * PhysicalSpinA + PhysicalQ2);
    vec2 HorizonRadii = KerrHorizonRadii(PhysicalSpinA, PhysicalQ2);
    float EventHorizonR = HorizonRadii.x;
    float InnerHorizonR = HorizonRadii.y;
    bool bIsNakedSingularity = HorizonDiscrim < 0.0;

    // 包围球
    // 分离变量在r=B处读出状态，余下到包围球的一小段沿直线走。
    SingleFadeRadius = ray.FadeRadius > 0.0 ? ray.FadeRadius : ray.BoundaryRadius;
    float RaymarchingBoundary = TransportBoundary();

    float BackgroundShiftMax = 2.0;
    SingleTraceResult res = MakeSingleTraceResult(ray);
    float CurrentUniverseSign = ray.Side;
    vec4 Result = ray.AccumColor;
    bool bShouldContinueMarchRay = ray.Active;
    bool bWaitCalBack = ray.Sky;
    vec4 X = ray.Event;
    vec4 P_cov = ray.Covector;
    vec3 RayDir = ray.FallbackDirection;
    bool isoutgoing = ray.Outgoing;
    float TerminationR = ray.TerminationRadius;
    bool HasTerminationR = ray.HasTerminationRadius;
    bool bDeferredShadowCulling = ray.DeferredCapture;
    float DistanceToBlackHole = length(X.xyz);
    float CameraStartR = KerrSchildRadius(X.xyz, PhysicalSpinA, CurrentUniverseSign);
    CameraStartR = SeparatedStartRadius(CameraStartR, PhysicalSpinA, PhysicalQ2, rayObservation.RayReady);
    float E_conserved = -P_cov.w;
    float GravityFade = TransportFade(CameraStartR).x;
    // 关闭延拓时在本区下一视界终止；直接光线入口同样需要此规则。
    if (!HasTerminationR && !bIsNakedSingularity && iWhitehole == 0)
    {
        if (CameraStartR > EventHorizonR)
            TerminationR = EventHorizonR;
        else if (CameraStartR > InnerHorizonR)
            TerminationR = InnerHorizonR;
        HasTerminationR = CameraStartR > InnerHorizonR;
    }
    // -------------------------------------------------------------------------
    // 阴影剔除逻辑
    // -------------------------------------------------------------------------

    bool captured = false;
    if (!bIsNakedSingularity && CurrentUniverseSign > 0.0 && bShouldContinueMarchRay && iGrid == 0 && iWhitehole == 0 &&
        !MediaEnabled && iEnableShadowCulling == 1 && abs(E_conserved) >= 1e-8)
    {
        KerrGeometry captureGeometry;
        ComputeGeometryScalars(X.xyz, PhysicalSpinA, PhysicalQ2, 1.0, 1.0, isoutgoing, captureGeometry);
        if (captureGeometry.r > EventHorizonR && abs(captureGeometry.r) <= 100.0)
        {
            RayRadialState radial;
            RayConstants   constants;
            ReadInputOrbit(X, P_cov, E_conserved, PhysicalSpinA, PhysicalQ2, captureGeometry, rayObservation, radial, constants);
            captured = IsCapturedByHorizon(radial, constants, PhysicalSpinA, PhysicalQ2, EventHorizonR,
                                           dot(captureGeometry.l_up, P_cov), isoutgoing, rayObservation.RayReady, planning);
        }
    }
    if (captured)
    {
        res.AccumColor = iDEBUG == 1 ? vec4(0.0, 0.5 * NPGS_BH_OVERLAY_SCALE, 0.0, 1.0) : vec4(0.0, 0.0, 0.0, 1.0);
        res.Status = 3.0;
        res.CurrentSign = CurrentUniverseSign;
        res.EscapeDir = vec3(0.0);
        res.FreqShift = 1.0;
        return res;
    }

    // 网格与终点输出所需的相机状态。
    int universeoffset = 0;
    if (iWhitehole == 1 && !bIsNakedSingularity && CameraStartR < InnerHorizonR)
        universeoffset++;
    vec4 X_ingoing = X;
    vec4 P_cov_ingoing = P_cov;
    if (P_cov == vec4(0.0, 0.0, 0.0, -1.0))
    {
        P_cov_ingoing.xyz = -RayDir;
    }
    else
    {
        if (isoutgoing)
        {
            TransportChart(X_ingoing, CurrentUniverseSign, P_cov_ingoing, CONST_M, PhysicalSpinA, PhysicalQ2,
                           isoutgoing);
        }
    }
    // ----------------------------------------
    KerrGeometry geo;
    ComputeGeometryScalars(X.xyz, PhysicalSpinA, PhysicalQ2, GravityFade, CurrentUniverseSign, isoutgoing, geo);
    if (ray.Debug == 2)
    {
        res.CurrentSign = CurrentUniverseSign;
        res.Status = 3.0;
        vec3 diagnostic = SingleMomentumDiagnostic(P_cov, RaiseIndex(P_cov, geo), rayObservation.Energy);
        res.AccumColor = vec4(diagnostic, 1.0);
        return res;
    }
    bool RestoreCameraConstants = geo.f <= 1.0 && abs(iSpin) >= 0.5 && iSpin * iSpin + iQ2 <= 1.0 && iSpin * iSpin + iQ2 >= 0.98 &&
                                  ray.CorrectInitialNull && !rayObservation.RayReady && CameraStartR > 0.25 &&
                                  CameraStartR < 0.9;
    if (RestoreCameraConstants)
    {
        // 先消去标架舍入留下的类光残差，再记录守恒量；直接求接近 1 的缩放修正。
        float LdotP = dot(geo.l_up.xyz, P_cov.xyz);
        float P2 = dot(P_cov.xyz, P_cov.xyz);
        float H = fma(-geo.f * (LdotP - P_cov.w), LdotP - P_cov.w, fma(-P_cov.w, P_cov.w, P2));
        float D = 2.0 * fma(-geo.f * LdotP, LdotP - P_cov.w, P2);
        float A = fma(-geo.f * LdotP, LdotP, P2);
        float Disc = fma(-4.0 * A, H, D * D);
        if (Disc >= 0.0 && D != 0.0)
            P_cov.xyz *= 1.0 - 2.0 * H / (D + sign(D) * sqrt(Disc));
    }
    ComputeRadialGradient(X.xyz, geo);
    vec4 RayTangent;
    RayTangent = RaiseIndex(P_cov, geo);

    // 有体积内容时只记录已接受的积分前缀，真空光线沿用直接出口。
    bool OrbitHasContent = iGrid != 0 || MediaEnabled;
    planning.Request = OrbitHasContent;
    recording.Minimum = 0.0;
    recording.Maximum = RaymarchingBoundary;
    recording.Requested = false;
    BeginGridRadiusQueries(radiusQuery);
    sparseGrid.Termination = HasTerminationR;
    sparseGrid.TerminationR = TerminationR;
    if (bShouldContinueMarchRay)
    {
        RayEndpoint endpoint = RayEndpoint(X, P_cov, isoutgoing, CurrentUniverseSign, false);
        int Crossings, Turns;
        int         Outcome =
            SeparatedFullEndpoint(endpoint, PhysicalSpinA, PhysicalQ2, E_conserved, geo,
                                  dot(geo.grad_r, RayTangent.xyz), HasTerminationR, TerminationR, RaymarchingBoundary,
                                  Crossings, Turns, rayObservation, planning, radiusQuery, recording, curveState);

        recording.Recording = false;
        if (ray.Debug == 3)
        {
            // 解析球面旋转无需角向步进；其余轨道显示本次分配的角向积分步数。
            float heat = float(DiagnosticAngularSteps) / (float(DiagnosticAngularSteps) + 128.0);
            res.AccumColor = vec4(heat, 0.0, 1.0 - heat, 1.0);
            res.Status = 3.0;
            res.CurrentSign = CurrentUniverseSign;
            return res;
        }
        // 转向区间和提前终止面由径向计划确定。材质只写辐亮度和透射率。
        if (planning.PlanReady)
        {
            observation.Boundary = RaymarchingBoundary;
            if (iGrid == 0)
            {
                ReadMedia(Result);
            }
            else if (radiusQuery.QueriesReady && !MediaEnabled)
            {
                Result = DrawGridRadiusQueries(Result, radialPlan.Orbit, HasTerminationR, TerminationR,
                                               CurrentUniverseSign, rayObservation, radiusQuery);
            }
            else
            {
                recording.Used = 1.0;
                Result = DrawSparseGrid(Result, CurrentUniverseSign, rayObservation, planning, radiusQuery,
                                        recording, curveState, sparseGrid, sparseStream);
            }
            res.AccumColor = SinglePolarizedColor(Result, media.Stokes);
            if (MaterialIsOpaque())
            {
                res.Status = 3.0;
                res.CurrentSign = CurrentUniverseSign;
                return res;
            }
            if (!radialPlan.Bounded && !radialPlan.FiniteEnd)
            {
                if (iGrid == 0)
                    FinishStreamEndpoint(endpoint, planning);
                else
                    FinishGridEndpoint(endpoint, planning);
            }
            else
                endpoint.Side = CurrentUniverseSign;
        }
        if (planning.PlanReady || (!planning.Request && (Outcome == 1 || Outcome == 2)))
        {
            bool escaped = planning.PlanReady ? !radialPlan.Bounded && !radialPlan.FiniteEnd : Outcome == 1;
            if (escaped)
            {
                res.EscapeDir = normalize(-endpoint.Covector.xyz);
                if (SingleFullEvent && ray.BoundaryRadius > 0.0 && !endpoint.OnSphere && PhysicalSpinA != 0.0)
                {
                    // r=B时到外包球的半径平方差为(aY/B)²，掠过球面时也能直接求出。
                    float y = PhysicalSpinA * endpoint.Position.y / RaymarchingBoundary;
                    float b = dot(endpoint.Position.xyz, res.EscapeDir);
                    float d = sqrt(b * b + y * y);
                    float distance = b > 0.0 ? y * y / (d + b) : d - b;
                    endpoint.Position += distance * vec4(res.EscapeDir, sign(endpoint.Covector.w));
                }
                res.FreqShift = clamp(RayFrequencyRatio(E_conserved, 1e-14, rayObservation),
                                      1.0 / iBackShiftMax, iBackShiftMax);
                res.Status = endpoint.Side > 0.0 ? 1.0 : 2.0;
                if (iWhitehole == 1 && !bIsNakedSingularity)
                    res.Status += 3.0 * float(Crossings + int(CameraStartR < InnerHorizonR));
            }
            res.Status += E_conserved * rayObservation.Energy >= 0.0 ? 0.0 : 0.2;
            res.CurrentSign = endpoint.Side;
            res.ExitEvent = endpoint.Position;
            res.ExitCovector = endpoint.Covector;
            res.ExitOutgoing = endpoint.Outgoing;
            return res;
        }
    }
    // 积分失败单独上报，保留与视界吸收不同的状态。
    if (bShouldContinueMarchRay)
    {
        res.Status = -1.0;
        res.CurrentSign = CurrentUniverseSign;
        res.AccumColor = vec4(0.0, 0.0, 0.0, 1.0);
        PhaseDiagnostics.w = -1000.0;
        return res;
    }
    // 结果打包
    res.CurrentSign = CurrentUniverseSign;
    res.AccumColor = SinglePolarizedColor(Result, media.Stokes);

    //阴影剔除的 Debug 颜色
    if (bDeferredShadowCulling && !bIsNakedSingularity)
    { // 检查是否是因为撞到了我们设定的 TerminationR 而退出的
        float FinalR = length(X.xyz);
        // 在截断半径内，或不再继续步进）容差 +0.1防闪烁
        if (FinalR <= TerminationR + 0.1 || !bShouldContinueMarchRay)
        {
            if (iDEBUG == 1)
            {
                float RemainingAlpha = max(0.0, 1.0 - res.AccumColor.a);
                res.AccumColor.rgb += NPGS_BH_OVERLAY_SCALE * vec3(0.0, 0.5, 0.0) * RemainingAlpha;
                res.AccumColor.a = 1.0;
                res.Status = 3.0;
            }
            else
            {
                res.AccumColor.a = 1.0;
                res.Status = 3.0;
            }
            return res;
        }
    }
    // 状态位定义:
    // 0.0 = Absorbed/Lost (视界/超时，且未被体积光完全遮挡)
    // 1.0 = Sky (Universe +1)
    // 2.0 = Antiverse (Universe -1)
    // 3.0 = Opaque (MaterialIsOpaque()，体积光完全遮挡，其边界与前三者交界不做检查)
    // 4.0 = last universe
    // 5.0 = last anti-universe

    //小数位.0 .2区分能量正负，用于上色平行宇宙
    if (MaterialIsOpaque())
    {
        res.Status = 3.0;
        res.EscapeDir = vec3(0.0);
        res.FreqShift = 0.0;
    }
    else if (bWaitCalBack)
    {
        KerrGeometry geo_sky;
        float skyRadius = KerrSchildRadius(X_ingoing.xyz, PhysicalSpinA, CurrentUniverseSign);
        ComputeGeometryAtRadius(X_ingoing.xyz, skyRadius, PhysicalSpinA, PhysicalQ2, TransportFade(skyRadius).x,
                                false, geo_sky);
        vec4 P_up_sky = RaiseIndex(P_cov_ingoing, geo_sky);

        // 天空盒方向使用Ingoing系局部动量方向
        res.EscapeDir = normalize(-P_up_sky.xyz);

        // 检测是否为 NaN 或 Inf
        bool isInvalid = any(isnan(res.EscapeDir)) || any(isinf(res.EscapeDir));

        if (DistanceToBlackHole > RaymarchingBoundary)
        {
            res.EscapeDir = normalize(-P_cov_ingoing.xyz);
        }
        if (isInvalid)
        {
            res.EscapeDir = normalize(RayDir);
        }
        res.FreqShift =
            clamp(RayFrequencyRatio(E_conserved, 1e-14, rayObservation), 1.0 / iBackShiftMax, iBackShiftMax);
        if (iDEBUG == 4)
        {

            res.AccumColor =
                vec4(mix(vec3(0.0, 0.0, 1.0), vec3(1.0, 0.0, 0.0),
                         0.5 * (log(iBackShiftMax) + log(max(res.FreqShift, 1e-14))) / (log(iBackShiftMax))),
                     1.0);

            res.Status = 3.0; // 强制标记为不透明，直接输出颜色
            return res;
        }
        if (CurrentUniverseSign > 0.0)
            res.Status = 1.0;
        else
            res.Status = 2.0;

        if (iWhitehole == 1 && !bIsNakedSingularity && universeoffset > 0)
        {
            if (res.Status == 1.0)
                res.Status = 1.0 + 3.0 * float(universeoffset);
            else if (res.Status == 2.0)
                res.Status = 2.0 + 3.0 * float(universeoffset);
        }
    }
    else
    {
        res.Status = 0.0;
        res.EscapeDir = vec3(0.0);
        res.FreqShift = 0.0;
    }
    float energyFlag = (E_conserved * rayObservation.Energy >= 0.0) ? 0.0 : 0.2;
    res.Status += energyFlag;

    return res;
}

// 物体入口：事件和协变四动量保留尺度，参数仍逐项传入。
#ifndef NPGS_BH_DISPLAY_ONLY
BlackHoleResult TraceSingleBlackHole(BlackHoleRay ray, float spin, float chargeSquared,
                                    float massSol, float quality, int universe)
{
    SetSingleParameters(spin, chargeSquared, massSol, quality, universe,
                        ray.Extension, ray.Grid, ray.Debug, ray.FadeRadius);
    SingleTraceResult traced = TraceBlackHoleRay(ray);
    BlackHoleResult result;
    result.Event = traced.ExitEvent;
    result.Covector = traced.ExitCovector;
    result.AccumColor = traced.AccumColor;
    result.Side = traced.CurrentSign;
    result.Outgoing = traced.ExitOutgoing;
    int code = int(round(traced.Status));
    result.UniverseOffset = code > 3 ? (code - 1) / 3 : 0;
    result.EnergySign = fract(traced.Status) > 0.1 ? -1 : 1;
    result.End = code < 0 ? BH_FAILED : code == 0 ? BH_CAPTURED
        : code == 3 ? BH_OPAQUE : BH_EXITED;
    if (result.End == BH_EXITED && (any(isnan(result.Event)) || any(isinf(result.Event))
        || any(isnan(result.Covector)) || any(isinf(result.Covector)))) result.End = BH_FAILED;
    return result;
}
#endif
