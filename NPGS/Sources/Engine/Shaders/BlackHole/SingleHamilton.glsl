#define NPGS_BH_CAUSAL_CAMERA

#extension GL_EXT_samplerless_texture_functions : enable
#include "MaterialTransmission.glsl"
#include "SingleChart.h"
#include "../Common/CoordConverter.glsl"
#include "../Common/NumericConstants.glsl"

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
// 128³双通道格点值；先变换局部坐标，硬件插值保留三次/五次平滑。
layout(set = 1, binding = 11) uniform sampler3D iNoiseLut;
vec2 NoiseLut(vec3 cell, vec3 weight)
{
    return textureLod(iNoiseLut, (mod(cell, 128.0) + weight + 0.5) / 128.0, 0.0).rg;
}

// =============================================================================
// SECTION 2: 基础工具函数 (噪声、插值、随机)
// =============================================================================
float det3(vec3 a, vec3 b, vec3 c) {
    return dot(a, cross(b, c));
}
float RandomStep(vec2 Input, float Seed)
{
    return fract(sin(dot(Input + fract(11.4514 * sin(Seed)), vec2(12.9898, 78.233))) * 43758.5453);
}

float CubicInterpolate(float x)
{
    return 3.0 * pow(x, 2.0) - 2.0 * pow(x, 3.0);
}

float PerlinNoise(vec3 position)
{
    vec3 cell = floor(position), u = fract(position);
    return 2.0 * NoiseLut(cell, u * u * (3.0 - 2.0 * u)).x - 1.0;
}

float SoftSaturate(float x)
{
    return 1.0 - 1.0 / (max(x, 0.0) + 1.0);
}

float PerlinNoise1D(float position)
{
    float u = fract(position);
    return 2.0 * NoiseLut(vec3(floor(position), 19.0, 47.0), vec3(u * u * (3.0 - 2.0 * u), 0.0, 0.0)).x - 1.0;
}

float GenerateAccretionDiskNoise(vec3 Position, float NoiseStartLevel, float NoiseEndLevel, float ContrastLevel)
{
    float NoiseAccumulator = 10.0;
    float start = NoiseStartLevel;
    float end = NoiseEndLevel;
    int iStart = int(floor(start));
    int iEnd = int(ceil(end));
    
    int maxIterations = iEnd - iStart;
    for (int delta = 0; delta < maxIterations; delta++)
    {
        int i = iStart + delta;
        float iFloat = float(i);
        float w = max(0.0, min(end, iFloat + 1.0) - max(start, iFloat));
        if (w <= 0.0) continue;
        
        float NoiseFrequency = pow(3.0, iFloat);
        vec3 ScaledPosition = NoiseFrequency * Position;
        float noise = PerlinNoise(ScaledPosition);
        NoiseAccumulator *= (1.0 + 0.1 * noise * w);
    }
    return log(1.0 + pow(0.1 * NoiseAccumulator, ContrastLevel));
}

float Vec2ToTheta(vec2 v1, vec2 v2)
{
    float VecDot   = dot(v1, v2);
    float VecCross = v1.x * v2.y - v1.y * v2.x;
    float Angle    = asin(0.999999 * VecCross / (length(v1) * length(v2)));
    float Dx = step(0.0, VecDot);
    float Cx = step(0.0, VecCross);
    return mix(mix(-kPi - Angle, kPi - Angle, Cx), Angle, Dx);
}

float Shape(float x, float Alpha, float Beta)
{
    float k = pow(Alpha + Beta, Alpha + Beta) / (pow(Alpha, Alpha) * pow(Beta, Beta));
    return k * pow(x, Alpha) * pow(1.0 - x, Beta);
}

float PerlinNoiseCell(vec3 cell, vec3 u, float nextX)
{
    vec3 w = u * u * (3.0 - 2.0 * u);
    // 环向缝合可连接不相邻的格点，不能直接跨纹理边界插值。
    float left = NoiseLut(cell, vec3(0.0, w.yz)).x;
    float right = NoiseLut(vec3(nextX, cell.yz), vec3(0.0, w.yz)).x;
    return 2.0 * mix(left, right, w.x) - 1.0;
}

float InnerCloudNoise(vec2 PlanarPos, float Radius, float Height, float TimePhase)
{
    float Turns = fract((-atan(PlanarPos.y, PlanarPos.x) + (4.0 / 3.0) * TimePhase) / (2.0 * kPi));
    float NoiseAccumulator = 10.0;
    for (int i = 0; i < 6; i++)
    {
        float Frequency = pow(3.0, float(i));
        // 基频为每弧度 2.25 格；整圈格数逐层取整，细层不累积取整误差。
        float Period = floor(2.0 * kPi * 2.25 * Frequency + 0.5);
        vec3 Position = vec3(Turns * Period, Radius * Frequency, Height * Frequency);
        vec3 PosInt = floor(Position);
        if (PosInt.x >= Period)
            PosInt.x = 0.0;
        float NextX = PosInt.x + 1.0;
        if (NextX >= Period)
            NextX = 0.0;
        float Noise = PerlinNoiseCell(PosInt, fract(Position), NextX);
        NoiseAccumulator *= 1.0 + 0.1 * Noise;
    }
    return log(1.0 + pow(0.1 * NoiseAccumulator, 80.0));
}

float Vec2ToThetaUnit(float lengthV1, vec2 v1, vec2 v2)
{
    float VecDot = dot(v1, v2);
    float VecCross = v1.x * v2.y - v1.y * v2.x;
    float Angle = asin(0.999999 * VecCross / lengthV1);
    float Dx = step(0.0, VecDot);
    float Cx = step(0.0, VecCross);
    return mix(mix(-kPi - Angle, kPi - Angle, Cx), Angle, Dx);
}


// =============================================================================
// SECTION 3: 颜色与光谱函数     采样与后处理
// =============================================================================

vec3 KelvinToRgb(float Kelvin)
{
    if (Kelvin < 400.01) return vec3(0.0);
    float Teff     = (Kelvin - 6500.0) / (6500.0 * Kelvin * 2.2);
    vec3  RgbColor = vec3(0.0);
    RgbColor.r = exp(2.05539304e4 * Teff);
    RgbColor.g = exp(2.63463675e4 * Teff);
    RgbColor.b = exp(3.30145739e4 * Teff);
    float BrightnessScale = 1.0 / max(max(1.5 * RgbColor.r, RgbColor.g), RgbColor.b);
    if (Kelvin < 1000.0) BrightnessScale *= (Kelvin - 400.0) / 600.0;
    RgbColor *= BrightnessScale;
    return RgbColor;
}

vec3 WavelengthToRgb(float wavelength) {
    vec3 color = vec3(0.0);
    if (wavelength <= 380.0 ) {
        color.r = 1.0; color.g = 0.0; color.b = 1.0;
    } else if (wavelength >= 380.0 && wavelength < 440.0) {
        color.r = -(wavelength - 440.0) / (440.0 - 380.0); color.g = 0.0; color.b = 1.0;
    } else if (wavelength >= 440.0 && wavelength < 490.0) {
        color.r = 0.0; color.g = (wavelength - 440.0) / (490.0 - 440.0); color.b = 1.0;
    } else if (wavelength >= 490.0 && wavelength < 510.0) {
        color.r = 0.0; color.g = 1.0; color.b = -(wavelength - 510.0) / (510.0 - 490.0);
    } else if (wavelength >= 510.0 && wavelength < 580.0) {
        color.r = (wavelength - 510.0) / (580.0 - 510.0); color.g = 1.0; color.b = 0.0;
    } else if (wavelength >= 580.0 && wavelength < 645.0) {
        color.r = 1.0; color.g = -(wavelength - 645.0) / (645.0 - 580.0); color.b = 0.0;
    } else if (wavelength >= 645.0 && wavelength <= 750.0) {
        color.r = 1.0; color.g = 0.0; color.b = 0.0;
    } else if (wavelength >= 750.0) {
        color.r = 1.0; color.g = 0.0; color.b = 0.0;
    }
    float factor = 0.3;
    if (wavelength >= 380.0 && wavelength < 420.0) factor = 0.3 + 0.7 * (wavelength - 380.0) / (420.0 - 380.0);
    else if (wavelength >= 420.0 && wavelength < 645.0) factor = 1.0;
    else if (wavelength >= 645.0 && wavelength <= 750.0) factor = 0.3 + 0.7 * (750.0 - wavelength) / (750.0 - 645.0);
    
    return color * factor / pow(color.r * color.r + 2.25 * color.g * color.g + 0.36 * color.b * color.b, 0.5) * (0.1 * (color.r + color.g + color.b) + 0.9);
}

//                                                                    立体角比            入射立体角


// =============================================================================
// SECTION 4: 广相计算。Y为自旋方向，ins/outgoing方向笛卡尔形式kerrscild系。+++-。
// =============================================================================

const float CONST_M = 0.5; // [PHYS] Mass M = 0.5
const float EPSILON = 1e-6;

// [TENSOR] Flat Space Metric eta_uv = diag(1, 1, 1, -1)
const mat4 MINKOWSKI_METRIC = mat4(
    1, 0, 0, 0,
    0, 1, 0, 0,
    0, 0, 1, 0,
    0, 0, 0, -1
);

//PhysicalSpinA和PhysicalQ2是有量纲量（无量纲量乘M/M2，即乘0.5/0.25）。

float GetKeplerianAngularVelocity(float Radius, float Rs, float PhysicalSpinA, float PhysicalQ2) 
{
    float M = 0.5 * Rs; 
    float Mr_minus_Q2 = M * Radius - PhysicalQ2;
    if (Mr_minus_Q2 < 0.0) return 0.0;
    float sqrt_Term = sqrt(Mr_minus_Q2);
    float denominator = Radius * Radius + PhysicalSpinA * sqrt_Term;
    return sqrt_Term / max(EPSILON, denominator);
}
//PhysicalSpinA和PhysicalQ2是有量纲量
//输入X^mu空间部分，输出bl系参数r
float KerrSchildRadius(vec3 p, float PhysicalSpinA, float r_sign) {
    float r_sign_len = r_sign * length(p);
    if (PhysicalSpinA == 0.0) return r_sign_len; 

    float a2 = PhysicalSpinA * PhysicalSpinA;
    float rho2 = dot(p.xz, p.xz); // x^2 + z^2
    float y2 = p.y * p.y;
    
    float b = rho2 + y2 - a2;
    float det = sqrt(b * b + 4.0 * a2 * y2);
    
    float r2;
    if (b >= 0.0) {
        r2 = 0.5 * (b + det);
    } else {
        r2 = (2.0 * a2 * y2) / max(1e-20, det - b);
    }
    return r_sign * sqrt(r2);
}
// 返回外、内视界的有符号半径；调用处另行检查视界是否存在。
vec2 KerrHorizonRadii(float a, float Q2) {
    float SpinCharge = a * a + Q2;
    float OuterR = CONST_M + sqrt(max(0.0, CONST_M * CONST_M - SpinCharge));
    return vec2(OuterR, SpinCharge / OuterR);
}
// 计算 ZAMO (零角动量观测者) 的角速度 Omega
float GetZamoOmega(float r, float a, float Q2, float y) {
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
vec2 IntersectKerrEllipsoid(vec3 O, vec3 D, float r, float a) {
    float r2 = r * r;
    float a2 = a * a;
    float R_eq_sq = r2 + a2; // 赤道半径平方
    float R_pol_sq = r2;     // 极半径平方
    
    // 椭球方程: B(x^2 + z^2) + A(y^2) = A*B
    // 其中 A = R_eq_sq, B = R_pol_sq
    float A = R_eq_sq;
    float B = R_pol_sq;
    
    // 代入射线 P = O + D*t
    // (B*Dx^2 + B*Dz^2 + A*Dy^2) t^2 + ...
    float qa = B * (D.x * D.x + D.z * D.z) + A * D.y * D.y;
    float qb = 2.0 * (B * (O.x * D.x + O.z * D.z) + A * O.y * D.y);
    float qc = B * (O.x * O.x + O.z * O.z) + A * O.y * O.y - A * B;
    
    if (abs(qa) < 1e-9) return vec2(-1.0); // 线性退化，忽略
    
    float disc = qb * qb - 4.0 * qa * qc;
    if (disc < 0.0) return vec2(-1.0);
    
    float sqrtDisc = sqrt(disc);
    float t1 = (-qb - sqrtDisc) / (2.0 * qa);
    float t2 = (-qb + sqrtDisc) / (2.0 * qa);
    
    return vec2(t1, t2);
}

struct KerrGeometry {
    float r;
    float r2;
    float a2;
    float f;              
    vec3  grad_r;         
    vec3  grad_f;         
    vec4  l_up;           // l^u = (lx, ly, lz, -1)
    vec4  l_down;         // l_u = (lx, ly, lz, 1)
    float inv_r2_a2;
    float inv_den_f;      
    float num_f;          
#ifdef NPGS_SIGNED_CAMERA
    float cosine;
    float invSigma;
#endif
};

//fade用于在接近包围盒边界时强行过渡为平直时空。直接乘在f上。下文中gravityfade同。

void ComputeGeometryScalars(vec3 X, float PhysicalSpinA, float PhysicalQ2, float fade, float r_sign, bool isOutgoing, out KerrGeometry geo) {
    geo.a2 = PhysicalSpinA * PhysicalSpinA;
    
    // 决定流入还是流出
    float dirSign = isOutgoing ? -1.0 : 1.0;
    
    if (PhysicalSpinA == 0.0) {
        geo.r = r_sign * length(X);
        geo.r2 = geo.r * geo.r;
        float inv_r = 1.0 / geo.r;
        float inv_r2 = inv_r * inv_r;
        
        // 乘上 dirSign
        geo.l_up = vec4(dirSign * X * inv_r, -1.0);
        geo.l_down = vec4(dirSign * X * inv_r, 1.0);
        
        geo.num_f = (2.0 * CONST_M * geo.r - PhysicalQ2);
        geo.f = (2.0 * CONST_M * inv_r - (PhysicalQ2) * inv_r2) * fade;
        
        geo.inv_r2_a2 = inv_r2; 
        geo.inv_den_f = inv_r2 * inv_r2; 
        return;
    }

    geo.r = KerrSchildRadius(X, PhysicalSpinA, r_sign);
    geo.r2 = geo.r * geo.r;
    float r3 = geo.r2 * geo.r;
    float z_coord = X.y; 
    float z2 = z_coord * z_coord;
    
    geo.inv_r2_a2 = 1.0 / (geo.r2 + geo.a2);
    
    // 修改处：向外/向内仅反转径向成分，保留自旋成分
    float lx = (dirSign * geo.r * X.x - PhysicalSpinA * X.z) * geo.inv_r2_a2;
    float ly = (dirSign * X.y) / geo.r;
#ifdef NPGS_SIGNED_CAMERA
    if (NPGS_SIGNED_CAMERA)
    {
        // Half-open disk: y=0 belongs to the upper face, with the corresponding signed sheet.
        geo.cosine = geo.r == 0.0 ? r_sign * sqrt(1.0 - dot(X.xz, X.xz) / geo.a2) : X.y / geo.r;
        ly = dirSign * geo.cosine;
        geo.invSigma = 1.0 / (geo.r2 + geo.a2 * geo.cosine * geo.cosine);
    }
#endif
    float lz = (dirSign * geo.r * X.z + PhysicalSpinA * X.x) * geo.inv_r2_a2;
    
    geo.l_up = vec4(lx, ly, lz, -1.0);
    geo.l_down = vec4(lx, ly, lz, 1.0); 
    
    geo.num_f = 2.0 * CONST_M * r3 - PhysicalQ2 * geo.r2;
    float den_f = geo.r2 * geo.r2 + geo.a2 * z2;
    geo.inv_den_f = 1.0 / max(1e-20, den_f);
    geo.f = (geo.num_f * geo.inv_den_f) * fade;
#ifdef NPGS_SIGNED_CAMERA
    if (NPGS_SIGNED_CAMERA)
        geo.f = (2.0 * CONST_M * geo.r - PhysicalQ2) * geo.invSigma * fade;
#endif
}


void ComputeGeometryGradients(vec3 X, float PhysicalSpinA, float PhysicalQ2, float fade, inout KerrGeometry geo) {
    float inv_r = 1.0 / geo.r;
    
    if (PhysicalSpinA == 0.0) {

        float inv_r2 = inv_r * inv_r;
        geo.grad_r = X * inv_r;
        float df_dr = (-2.0 * CONST_M + 2.0 * PhysicalQ2 * inv_r) * inv_r2 * fade;
        geo.grad_f = df_dr * geo.grad_r;
        return;
    }

#ifdef NPGS_SIGNED_CAMERA
    if (NPGS_SIGNED_CAMERA)
    {
        geo.grad_r = vec3(geo.r * X.x, (geo.r2 + geo.a2) * geo.cosine, geo.r * X.z) * geo.invSigma;
        vec3 gradSigma = 4.0 * geo.r * geo.grad_r - 2.0 * X;
        geo.grad_f = (2.0 * CONST_M * fade * geo.grad_r - geo.f * gradSigma) * geo.invSigma;
        return;
    }
#endif
    float inv_denom_grad = geo.r * geo.inv_den_f;
    
    geo.grad_r = vec3(
        X.x * geo.r2,
        X.y * (geo.r2 + geo.a2),
        X.z * geo.r2
    ) * inv_denom_grad;
    
    float z_coord = X.y;
    float z2 = z_coord * z_coord;
    
    float term_M  = -2.0 * CONST_M * geo.r2 * geo.r2 * geo.r;
    float term_Q  = 2.0 * PhysicalQ2 * geo.r2 * geo.r2;
    float term_Ma = 6.0 * CONST_M * geo.a2 * geo.r * z2;
    float term_Qa = -2.0 * PhysicalQ2 * geo.a2 * z2;
    
    float df_dr_num_reduced = term_M + term_Q + term_Ma + term_Qa;
    float df_dr = (geo.r * df_dr_num_reduced) * (geo.inv_den_f * geo.inv_den_f);
    
    float df_dy = -(geo.num_f * 2.0 * geo.a2 * z_coord) * (geo.inv_den_f * geo.inv_den_f);
    
    geo.grad_f = df_dr * geo.grad_r;
    geo.grad_f.y += df_dy;
    geo.grad_f *= fade;
}

//ks系的形式使得度规与矢量的乘法可以优化
//升指标和降指标。虽然变量名用的P，但是可以用于任何符合变换规则的矢量
//  P^u = g^uv P_v
// g^uv = eta^uv - f * l^u * l^v
vec4 RaiseIndex(vec4 P_cov, KerrGeometry geo) {
    // eta^uv = diag(1, 1, 1, -1)
    vec4 P_flat = vec4(P_cov.xyz, -P_cov.w); 

    float L_dot_P = dot(geo.l_up, P_cov);
    
    return P_flat - geo.f * L_dot_P * geo.l_up;
}

// P_u = g_uv P^v
// g_uv = eta_uv + f * l_u * l_v
vec4 LowerIndex(vec4 P_contra, KerrGeometry geo) {
    // eta_uv = diag(1, 1, 1, -1)
    vec4 P_flat = vec4(P_contra.xyz, -P_contra.w);
    
    float L_dot_P = dot(geo.l_down, P_contra);
    
    return P_flat + geo.f * L_dot_P * geo.l_down;
}

//inout换系

// 物理常量与数值容差定义
const float EPS = 1e-16; // 防止除0和对数域爆炸的安全容差

//
// 笛卡尔 Kerr-Schild 坐标系 Ingoing/Outgoing 相互变换 (Y轴自旋版)
// 
// @param X          inout: 四坐标 (x, y, z, T)  (注：y为自旋轴)
// @param r_sign     in:    径向符号 (+1.0 或 -1.0)
// @param P          inout: 协变四动量 (p_x, p_y, p_z, p_T)
// @param M, a, Q    in:    黑洞三毛参数
// @param out_to_in  in:    false: In->Out;  true: Out->In
//
void transformKerrSchild_YSpin(inout vec4 X, in float r_sign, inout vec4 P, 
                               in float M, in float a, in float Q2, in bool out_to_in) 
{
    // 1. 提取变量
    float x = X.x, y = X.y, z = X.z, t = X.w;
    float px = P.x, py = P.y, pz = P.z, pt = P.w;
    
    float a2 = a * a;
    float M2 = M * M;

    // 2. 解径向方程求 r (Y 为自旋轴)
    float R2 = x*x + y*y + z*z;
    float u = R2 - a2;
    float v = 4.0 * a2 * y * y; 
    
    float r2;
    if (u >= 0.0) {
        r2 = 0.5 * (u + sqrt(u*u + v));
    } else {
        r2 = 0.5 * v / max(1e-20, sqrt(u*u + v) - u);
    }
    
    float r = r_sign * sqrt(max(r2, 0.0));

    // 3. 计算视界函数 Delta 与空间底度规项 D
    float Delta = r*r - 2.0*M*r + a2 + Q2;
    float safe_Delta = sign(Delta) * max(abs(Delta), EPS);
    if (safe_Delta == 0.0) safe_Delta = EPS;

    float r3 = r * r * r;
    float D = r3 * r + a2 * y * y; // r^4 + a^2 y^2
    float safe_D = max(D, 1e-12);

    // 4. 计算径向坐标的梯度 r_i (经过 x->z, y->x, z->y 置换)
    vec3 grad_r = vec3(
        r3 * x / safe_D,                 // 对应原 y 的梯度形式
        r * (r*r + a2) * y / safe_D,     // 对应原 z 的梯度形式 (极轴方向)
        r3 * z / safe_D                  // 对应原 x 的梯度形式
    );

#ifdef NPGS_SIGNED_CAMERA
    if (NPGS_SIGNED_CAMERA && a != 0.0)
    {
        float mu = r == 0.0 ? r_sign * sqrt(1.0 - (x*x+z*z)/a2) : y/r;
        grad_r = vec3(r*x, (r2+a2)*mu, r*z) / (r2+a2*mu*mu);
    }
#endif
    // 5. 分析黑洞类型并计算积分函数 F(r) 和 g(r)
    float delta_disc = M2 - (a2 + Q2); 
    float F_r = 0.0;
    float g_r = 0.0;
    float abs_Delta_safe = max(abs(Delta), EPS);

    if (delta_disc > EPS) {
        // [情形 A: 非极端黑洞]
        float K = sqrt(delta_disc);
        float r_plus = M + K;
        float r_minus = (a2 + Q2) / r_plus;
        
        float frac = abs(r - r_plus) / max(abs(r - r_minus), EPS);
        float ln_arg = log(max(frac, EPS));
        float ln_Delta = log(abs_Delta_safe);

        F_r = 2.0 * M * ln_Delta + ((2.0 * M2 - Q2) / K) * ln_arg;
        g_r = (a / K) * ln_arg;
        
    } else if (delta_disc < -EPS) {
        // [情形 B: 裸奇点 (无视界)]
        float K = sqrt(NakedKerrGapSquared(M, a, Q2));
        float ln_Delta = log(abs_Delta_safe);
        float atan_arg = atan((r - M) / K);

        F_r = 2.0 * M * ln_Delta + (2.0 * (2.0 * M2 - Q2) / K) * atan_arg;
        g_r = 2.0 * a * NakedKerrPhaseIntegral(r - M, K);
        
    } else {
        // [情形 C: 极端黑洞]
        float rM = r - M;
        float safe_rM = sign(rM) * max(abs(rM), EPS);
        if (safe_rM == 0.0) safe_rM = EPS;
        float ln_rM = log(max(abs(rM), EPS));

        F_r = 4.0 * M * ln_rM - 2.0 * (2.0 * M2 - Q2) / safe_rM;
        g_r = -2.0 * a / safe_rM;
    }

    g_r += 2.0 * atan(a, r); 
    // 6. 计算导数与动量标量 K_p
    float F_prime = 2.0 * (2.0 * M * r - Q2) / safe_Delta;
    
    float g_prime = 2.0 * a / safe_Delta - 2.0 * a / (r * r + a * a);

    // 角动量 Ly (自旋轴为 y，对应的轨道角动量守恒量)
    float Ly = z * px - x * pz; 
    float K_p = F_prime * pt + g_prime * Ly;

    // 7. 处理换系方向逻辑
    float dir = out_to_in ? -1.0 : 1.0; 
    
    // 旋转角与时间延迟
    float angle      = -dir * g_r;
    float time_shift = -dir * F_r;
    
    // 8. 修正空间动量 (利用新的径向梯度)
    vec3 P_tilde = vec3(px, py, pz) + dir * grad_r * K_p;

    // 9. 旋转矩阵 (作用于 Z-X 平面，绕 Y 轴)
    float cos_a = cos(angle);
    float sin_a = sin(angle);

    // 10. 赋值回原变量 (应用 Z-X 平面的旋转和时间偏移)
    X.x = x * cos_a + z * sin_a; // 原公式的 y'
    X.y = y;                     // Y 坐标(自旋轴)不变
    X.z = z * cos_a - x * sin_a; // 原公式的 x'
    X.w = t + time_shift;

    P.x =   P_tilde.z * sin_a + P_tilde.x * cos_a;
    P.y =   P_tilde.y;             // P_y(自旋方向动量)不变
    P.z = - P_tilde.x * sin_a + P_tilde.z * cos_a;
    P.w = pt;                    // 能量 Pt 不变
}
// E=1、L_y=0、Carter Q=0 的中性自由落体观者四速
vec4 GetFreeFallVelocity(vec3 X, KerrGeometry geo, bool isOutgoing)
{
    if (geo.f <= 0.0) {
        return vec4(0.0, 0.0, 0.0, inversesqrt(1.0 - geo.f));
    }

    float CosTheta = X.y / geo.r;
    float Sigma = geo.r2 + geo.a2 * CosTheta * CosTheta;
    float RadiusTerm = geo.r2 + geo.a2;
    float MassChargeTerm = geo.f * Sigma;
    float FallSpeed = sqrt(MassChargeTerm / RadiusTerm);
    float Denom = 1.0 + FallSpeed;

    if (isOutgoing) {
        Denom = (RadiusTerm - MassChargeTerm) / (RadiusTerm * Denom);
        if (Denom == 0.0) return vec4(114514.0);
    }

    vec3 GradR = vec3(
        geo.r * X.x,
        RadiusTerm * CosTheta,
        geo.r * X.z
    ) / Sigma;

    vec4 U_down = vec4((-FallSpeed / Denom) * GradR, -1.0);

    return RaiseIndex(U_down, geo);
}
//初始化ingoing系下光子动量P_u，以向心矢量为主轴做施密特正交化
#include "Ray.glsl"

bool HasCausalCamera()
{
#if defined(NPGS_BH_MATERIAL_ONLY) || defined(NPGS_BH_WORLD_RAY)
    return true;
#else
    return iObserverMode == -1 && iCameraProjection.w != 0.0;
#endif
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
#if defined(NPGS_BH_MATERIAL_ONLY) || defined(NPGS_BH_WORLD_RAY)
    return 0;
#else
    return HasCausalCamera() && (iCameraProjection.x != 0.0 || iCameraProjection.z == 0.0) ? 0 : iPolarization;
#endif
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

// 每条 TraceRay 重置；沿途材质使用与该光线相同归一化的观测能量。
float CameraObserverEnergy = 1.0;

vec4 GetInitialMomentum(
    vec3 RayDir,          
    vec4 X,               
    int  iObserverMode,   
    float universesign,
    float PhysicalSpinA,  
    float PhysicalQ2,      
    float GravityFade,
    bool isOutgoing,
    inout RayObservation rayObservation
)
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
        if (HasCausalCamera() && abs(iCameraProjection.w) == 2.0 && GravityFade == 1.0)
        {
            vec4 coefficients = CausalCameraRay(vec4(1.0, -v.x, -v.y, v.z), rayObservation);
            vec4 angularEnergy = iCameraRayFrame * coefficients;
            rayObservation.RayW = angularEnergy.xyz;
            rayObservation.RayDr = dot(iCameraRadialFrame, coefficients);
            rayObservation.RayReady = true;
            P_cov_cam.w = -angularEnergy.w;
        }

        if (HasCausalCamera())
        {
            // 标架的 float 相消会留下类光残差；固定守恒能量，沿空间法向解析投回 H=0。
            float lp = dot(geo_cam.l_up.xyz, P_cov_cam.xyz) - P_cov_cam.w;
            float residual = fma(-geo_cam.f, lp * lp,
                                 fma(-P_cov_cam.w, P_cov_cam.w, dot(P_cov_cam.xyz, P_cov_cam.xyz)));
            vec3 normal = P_cov_cam.xyz - geo_cam.f * lp * geo_cam.l_up.xyz;
            float normal2 = dot(normal, normal);
            float ln = dot(geo_cam.l_up.xyz, normal);
            float quadratic = normal2 - geo_cam.f * ln * ln;
            float derivative = 2.0 * normal2;
            float discriminant = fma(-4.0 * quadratic, residual, derivative * derivative);
            if (derivative > 0.0 && discriminant >= 0.0)
                P_cov_cam.xyz -= (2.0 * residual / (derivative + sqrt(discriminant))) * normal;
        }

        // 如果 Shader 当前要求评估的系 (isOutgoing) 与相机所在系不一致，在此换系
        if (isOutgoing != camIsOutgoing)
        {
            vec4 dummyX = X;
            transformKerrSchild_YSpin(dummyX, universesign, P_cov_cam, CONST_M, PhysicalSpinA, PhysicalQ2, isOutgoing);
        }

        return P_cov_cam;
    }
    KerrGeometry geo;
    ComputeGeometryScalars(X.xyz, PhysicalSpinA, PhysicalQ2, GravityFade, universesign,isOutgoing, geo);

    //确定观者四维速度 U_up 
    vec4 U_up;
    // Static Observer
    float g_tt = -1.0 + geo.f;
    float time_comp = 1.0 / sqrt(max(1e-9, -g_tt));
    U_up = vec4(0.0, 0.0, 0.0, time_comp);
    if (iObserverMode == 1) {
        U_up = GetFreeFallVelocity(X.xyz, geo, isOutgoing);
    }else if (iObserverMode == 2) {
        // --- 模式 2: 任意四速观测者 (基于坐标速度) ---
        vec3 v_in = iCameraVelocity.xyz;
        if (any(isnan(v_in)) || any(isinf(v_in))) {v_in=vec3(0.0);}
        vec4 V_up = vec4(v_in, 1.0);
        vec4 V_down = LowerIndex(V_up, geo);
        float V_sq = dot(V_up, V_down);
        if (V_sq < 0) {
            U_up = V_up * inversesqrt(-V_sq);
        } else {
            return vec4(114514.0);
        }
    }else if (iObserverMode == 3) {
        vec3 v_in = -iCameraVelocity.xyz;
        if (any(isnan(v_in)) || any(isinf(v_in))) {v_in=vec3(0.0);}
        vec4 V_up = vec4(v_in, 1.0);
        vec4 V_down = LowerIndex(V_up, geo);
        float V_sq = dot(V_up, V_down);
        if (V_sq < 0) {
            U_up = V_up * inversesqrt(-V_sq);
        } else {
            return vec4(114514.0);
        }
    }
       
    vec4 U_down = LowerIndex(U_up, geo);

    //构建平直空间参考基
    //主轴，径向
    vec3 m_r = -normalize(X.xyz);

    vec3 WorldUp = vec3(0.0, 1.0, 0.0);
    //副轴，环向或X。注意这个系只是中转，在极点强取方向不会改变视线朝向，只会改变畸变方向，而两极处在平行赤道面上正好没有畸变
    if (abs(dot(m_r, WorldUp)) > 0.999) {
        WorldUp = vec3(1.0, 0.0, 0.0);
    }
    vec3 m_phi = cross(WorldUp, m_r); 
    m_phi = normalize(m_phi);

    vec3 m_theta = cross(m_phi, m_r); 

    // 分解 RayDir 到这组基底
    float k_r     = dot(RayDir, m_r);
    float k_theta = dot(RayDir, m_theta);
    float k_phi   = dot(RayDir, m_phi);

    //构建弯曲时空物理基底

    vec4 e1 = vec4(m_r, 0.0);
    e1 += dot(e1, U_down) * U_up; 
    vec4 e1_d = LowerIndex(e1, geo);
    float n1 = sqrt(max(1e-9, dot(e1, e1_d)));
    e1 /= n1; e1_d /= n1;

    vec4 e2 = vec4(m_theta, 0.0);
    e2 += dot(e2, U_down) * U_up;
    e2 -= dot(e2, e1_d) * e1;
    vec4 e2_d = LowerIndex(e2, geo);
    float n2 = sqrt(max(1e-9, dot(e2, e2_d)));
    e2 /= n2; e2_d /= n2;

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
vec3 DebugInitialMomentum(
    vec4 P_cov, 
    vec4 X, 
    int ObserverMode, 
    float universesign, 
    float PhysicalSpinA, 
    float PhysicalQ2, 
    float GravityFade, 
    bool isOutgoing, 
    vec3 CameraVelocity
) {
    if (P_cov == vec4(114514.0)) return vec3(0.0);

    KerrGeometry geo;
    ComputeGeometryScalars(X.xyz, PhysicalSpinA, PhysicalQ2, GravityFade, universesign, isOutgoing, geo);

    // 升指标得到逆变动量，计算模长平方（测试类光条件）
    vec4 P_up = RaiseIndex(P_cov, geo);
    float norm_sq = dot(P_cov, P_up);
    if (ObserverMode == -1 && HasCausalCamera())
        return vec3(abs(norm_sq) / max(dot(P_cov, P_cov), 1e-20) < 1e-4 ? 1.0 : 0.0,
                    CameraObserverEnergy < 0.0 ? 1.0 : 0.0, min(1.0, abs(CameraObserverEnergy)));

    // ====================================
    // 重建观者四维速度和局部平直标架
    // ====================================
    vec4 U_up;
    float g_tt = -1.0 + geo.f;
    float time_comp = 1.0 / sqrt(max(1e-9, -g_tt));
    U_up = vec4(0.0, 0.0, 0.0, time_comp);
    
    if (ObserverMode == 1) {
        U_up = GetFreeFallVelocity(X.xyz, geo, isOutgoing);
    } else if (ObserverMode == 2) {
        vec3 v_in = CameraVelocity;
        if (any(isnan(v_in)) || any(isinf(v_in))) v_in = vec3(0.0);
        vec4 V_up = vec4(v_in, 1.0);
        vec4 V_down = LowerIndex(V_up, geo);
        float V_sq = dot(V_up, V_down);
        if (V_sq < 0.0) U_up = V_up * inversesqrt(-V_sq);
    }
    vec4 U_down = LowerIndex(U_up, geo);

    vec3 m_r = -normalize(X.xyz);
    vec3 WorldUp = vec3(0.0, 1.0, 0.0);
    if (abs(dot(m_r, WorldUp)) > 0.999) WorldUp = vec3(1.0, 0.0, 0.0);
    vec3 m_phi = normalize(cross(WorldUp, m_r)); 
    vec3 m_theta = cross(m_phi, m_r); 

    vec4 e1 = vec4(m_r, 0.0); e1 += dot(e1, U_down) * U_up; vec4 e1_d = LowerIndex(e1, geo); float n1 = sqrt(max(1e-9, dot(e1, e1_d))); e1 /= n1; e1_d /= n1;
    vec4 e2 = vec4(m_theta, 0.0); e2 += dot(e2, U_down) * U_up; e2 -= dot(e2, e1_d) * e1; vec4 e2_d = LowerIndex(e2, geo); float n2 = sqrt(max(1e-9, dot(e2, e2_d))); e2 /= n2; e2_d /= n2;
    vec4 e3 = vec4(m_phi, 0.0); e3 += dot(e3, U_down) * U_up; e3 -= dot(e3, e1_d) * e1; e3 -= dot(e3, e2_d) * e2; vec4 e3_d = LowerIndex(e3, geo); e3 /= sqrt(max(1e-9, dot(e3, e3_d)));

    // ====================================
    // 合法性检查与局部方向投影
    // ====================================
    // 计算光在观者局部正交标架下的空间动量: P_local^i = P_mu e_i^mu
    vec3 p_local = vec3(dot(P_cov, e1), dot(P_cov, e2), dot(P_cov, e3));
    vec3 local_dir = normalize(p_local); 

    // r通道：检查所有约束条件是否满足
    bool is_lightlike = abs(norm_sq) < 1e-4;    // 约束1：必须严格类光
    float E_loc = -dot(P_cov, U_up);
    bool is_energy_pos = true;//E_loc > 0.0;           // 约束2：观者测量的局部能量必须为正
    bool is_forward = true;//P_up.w > 0.0;             // 约束3：坐标时间分量一般向未来流动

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
vec2 GetWalkerPenrose(vec4 X, vec4 P_cov, vec4 F_cov, float Physicala, float PhysicalQ2, float r) {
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
vec2 SolvePolarization(vec2 K_photon, vec2 K_right, vec2 K_up) {
    float det = K_right.x * K_up.y - K_right.y * K_up.x;
    
    // 降低退化阈值。在 Float32 下，det 可能会小到 1e-20 量级
    if (abs(det) < 1e-25) {
        return vec2(1.0, 0.0); 
    }
    
    float inv_det = 1.0 / det;
    
    float alpha = ( K_up.y * K_photon.x - K_up.x * K_photon.y) * inv_det;
    float beta  = (-K_right.y * K_photon.x + K_right.x * K_photon.y) * inv_det;
    
    vec2 result = vec2(alpha, beta);
    
    // 【核心修复】：物理守恒律约束
    // 平行移动保持极化矢量的模长不变。因为发射点和相机处的极化基底均已归一化，
    // 理论上必定有 alpha^2 + beta^2 = 1。
    // Float32 在处理趋近径向光线的 WP 常数时发生灾难性相消，导致振幅失真甚至爆炸。
    // 在此将结果重新归一化，既消除了数值发散，又保留了精确的偏振方向（相位）信息。
    float mag = length(result);
    if (mag > 1e-19) {
        result /= mag;
    } else {
        // 如果连方向都被噪声完全摧毁(极其罕见)，指定一个默认方向
        result = vec2(1.0, 0.0);
    }
    
    return result;
}


// =============================================================================
// 5.积分器
// =============================================================================
struct State {
    vec4 X; // x^u
    vec4 P; // p_u
};

//固定守恒能量，修正动量的类光约束
void ApplyHamiltonianCorrection(inout vec4 P, float E, KerrGeometry geo) {
    P.w = -E; 
    vec3 p = P.xyz;    

    if (geo.f < 0.0) {
        // f<-1 时，绕原点缩放 p 的二次方程可能无实根（P^t=0 附近退化）。
        // 改为绕静态观者的动量中心缩放，保留其测得的光线方向和 P_t。
        float OneMinusF = 1.0 - geo.f;
        vec3 Center = (geo.f * E / OneMinusF) * geo.l_up.xyz;
        vec3 SpatialP = p - Center;
        float L_dot_spatial = dot(geo.l_up.xyz, SpatialP);
        float SpatialNormSq = dot(SpatialP, SpatialP) - geo.f * L_dot_spatial * L_dot_spatial;
        if (SpatialNormSq > 0.0) {
            P.xyz = Center + SpatialP * (abs(E) * inversesqrt(OneMinusF * SpatialNormSq));
        }
        return;
    }
    
    float L_dot_p_s = dot(geo.l_up.xyz, p);
    float Pt = P.w; 
    
    float p2 = dot(p, p);
    float Coeff_A = p2 - geo.f * L_dot_p_s * L_dot_p_s;
    float Coeff_B = 2.0 * geo.f * L_dot_p_s * Pt;
    float Coeff_C = -Pt * Pt * (1.0 + geo.f);
    
    float disc = Coeff_B * Coeff_B - 4.0 * Coeff_A * Coeff_C;
    
    if (disc >= 0.0) {
        float sqrtDisc = sqrt(disc);
        float denom = 2.0 * Coeff_A;
        if (abs(denom) > 1e-9) {
            float k1 = (-Coeff_B + sqrtDisc) / denom;
            float k2 = (-Coeff_B - sqrtDisc) / denom;
            float dist1 = abs(k1 - 1.0);
            float dist2 = abs(k2 - 1.0);
            float k = (dist1 < dist2) ? k1 : k2;
            P.xyz *= mix(k, 1.0, clamp(abs(k - 1.0) / 0.1 - 1.0, 0.0, 1.0));
        }
    }
}
//哈密顿量时空导数
State GetDerivativesAnalytic(State S, float PhysicalSpinA, float PhysicalQ2, float fade, bool isOutgoing, inout KerrGeometry geo) {
    State deriv;
    
    ComputeGeometryGradients(S.X.xyz, PhysicalSpinA, PhysicalQ2, fade, geo);
    
    float l_dot_P = dot(geo.l_up.xyz, S.P.xyz) + geo.l_up.w * S.P.w;
    
    vec4 P_flat = vec4(S.P.xyz, -S.P.w); 
    deriv.X = P_flat - geo.f * l_dot_P * geo.l_up;
    
    float dirSign = isOutgoing ? -1.0 : 1.0;
    float radial = S.P.x * S.X.x + S.P.z * S.X.z;
    float axial = PhysicalSpinA * (S.P.z * S.X.x - S.P.x * S.X.z);
    float numerator = dirSign * geo.r * radial + axial;
    float radialCoefficient = (dirSign * radial - 2.0 * geo.r * geo.inv_r2_a2 * numerator)
        * geo.inv_r2_a2;
    // Contract x/z derivatives first; retain the signed-r polar derivative and its original denominator.
    vec3 P_dot_grad_l = radialCoefficient * geo.grad_r
        + geo.inv_r2_a2 * vec3(dirSign * geo.r * S.P.x + PhysicalSpinA * S.P.z,
            0.0, dirSign * geo.r * S.P.z - PhysicalSpinA * S.P.x);
#ifdef NPGS_SIGNED_CAMERA
    if (NPGS_SIGNED_CAMERA && PhysicalSpinA != 0.0)
    {
        float mu = geo.cosine;
        P_dot_grad_l += (S.P.y * dirSign * geo.invSigma)
            * vec3(-S.X.x * mu, geo.r * (1.0 - mu * mu), -S.X.z * mu);
    }
    else
#endif
        P_dot_grad_l += (S.P.y * dirSign * geo.r * geo.inv_den_f)
            * vec3(-S.X.x * S.X.y, geo.r2 - S.X.y * S.X.y, -S.X.z * S.X.y);

    vec3 Force = 0.5 * ( (l_dot_P * l_dot_P) * geo.grad_f + (2.0 * geo.f * l_dot_P) * P_dot_grad_l );
    
    deriv.P = vec4(Force, 0.0); 
    
    return deriv;
}

//检测试探步是否穿过奇环面。Rk4里小步的符号需要实时更新不然会被弹飞
float GetIntermediateSign(vec4 StartX, vec4 CurrentX, float CurrentSign, float PhysicalSpinA) {
    bool crosses = StartX.y * CurrentX.y < 0.0;
#ifdef NPGS_SIGNED_CAMERA
    if (NPGS_SIGNED_CAMERA) crosses = (StartX.y < 0.0) != (CurrentX.y < 0.0);
#endif
    if (crosses) {
        float t = StartX.y / (StartX.y - CurrentX.y);
        float rho_cross = length(mix(StartX.xz, CurrentX.xz, t));
        if (rho_cross < abs(PhysicalSpinA)) {
            return -CurrentSign;
        }
    }
    return CurrentSign;
}

//Rk4，第一步复用外部结果
State StepGeodesicRK4_Optimized(
    inout vec4 X, inout vec4 P, 
    float E, float dt, 
    float PhysicalSpinA, float PhysicalQ2, float fade, float r_sign, 
    bool isOutgoing,     
    out KerrGeometry finalGeo, 
    State k1
) {
    State s0; s0.X = X; s0.P = P;
    // k2 Step
    State s1; 
    s1.X = s0.X + 0.5 * dt * k1.X; 
    s1.P = s0.P + 0.5 * dt * k1.P;
    float sign1 = GetIntermediateSign(s0.X, s1.X, r_sign, PhysicalSpinA);
    KerrGeometry geo1;
    ComputeGeometryScalars(s1.X.xyz, PhysicalSpinA, PhysicalQ2, fade, sign1, isOutgoing, geo1);
    State k2 = GetDerivativesAnalytic(s1, PhysicalSpinA, PhysicalQ2, fade, isOutgoing, geo1);
    // k3 Step
    State s2; 
    s2.X = s0.X + 0.5 * dt * k2.X; 
    s2.P = s0.P + 0.5 * dt * k2.P;
    float sign2 = GetIntermediateSign(s0.X, s2.X, r_sign, PhysicalSpinA);
    KerrGeometry geo2;
    ComputeGeometryScalars(s2.X.xyz, PhysicalSpinA, PhysicalQ2, fade, sign2, isOutgoing, geo2);
    State k3 = GetDerivativesAnalytic(s2, PhysicalSpinA, PhysicalQ2, fade, isOutgoing, geo2);
    // k4 Step
    State s3; 
    s3.X = s0.X + dt * k3.X; 
    s3.P = s0.P + dt * k3.P;
    float sign3 = GetIntermediateSign(s0.X, s3.X, r_sign, PhysicalSpinA);
    KerrGeometry geo3;
    ComputeGeometryScalars(s3.X.xyz, PhysicalSpinA, PhysicalQ2, fade, sign3, isOutgoing, geo3);
    State k4 = GetDerivativesAnalytic(s3, PhysicalSpinA, PhysicalQ2, fade, isOutgoing, geo3);
    vec4 finalX = s0.X + (dt / 6.0) * (k1.X + 2.0 * k2.X + 2.0 * k3.X + k4.X);
    vec4 finalP = s0.P + (dt / 6.0) * (k1.P + 2.0 * k2.P + 2.0 * k3.P + k4.P);
    
    float finalSign = GetIntermediateSign(s0.X, finalX, r_sign, PhysicalSpinA);
    ComputeGeometryScalars(finalX.xyz, PhysicalSpinA, PhysicalQ2, fade, finalSign, isOutgoing, finalGeo);
    ApplyHamiltonianCorrection(finalP, E, finalGeo);
    X = finalX;
    P = finalP;
    return k4;
}

// RK4 的端点导数同时用于三阶嵌入误差和下一步 k1，不增加每步求导次数。
void StepGeodesicAdaptive(
    inout vec4 X, inout vec4 P, float E, float dt, inout float NextStep,
    float a, float Q2, float fade, float r_sign, bool isOutgoing,
    float DistRing, float Tolerance, inout State k1, out KerrGeometry finalGeo
) {
    float PositionScaleSq = max(DistRing * DistRing, 1e-20);
    float MomentumScaleSq = max(dot(P, P), 1e-20);
    State k4 = StepGeodesicRK4_Optimized(X, P, E, dt, a, Q2, fade, r_sign, isOutgoing, finalGeo, k1);
    State Endpoint; Endpoint.X = X; Endpoint.P = P;
    State k5 = GetDerivativesAnalytic(Endpoint, a, Q2, fade, isOutgoing, finalGeo);
    vec4 ErrorX = (dt / 6.0) * (k4.X - k5.X);
    vec4 ErrorP = (dt / 6.0) * (k4.P - k5.P);
    float Error = sqrt(max(dot(ErrorX, ErrorX) / PositionScaleSq, dot(ErrorP, ErrorP) / MomentumScaleSq));
    float Factor = clamp(0.9 * sqrt(sqrt(Tolerance / max(Error, 1e-20))), 0.2, 2.0);
    float EndDistRing = length(vec2(length(X.xz) - abs(a), X.y));
    NextStep = abs(dt) * Factor * clamp(EndDistRing / max(DistRing, 1e-10), 0.25, 1.0);
    k1 = k5;
}
// =============================================================================
// SECTION 6: 热折射，吸积盘与喷流,经纬网
// =============================================================================


//heat haze基本函数
// heat haze热浪折射，噪声准备


// 基础 3D 噪声采样


// 计算吸积盘热浪遮罩


// 计算喷流热浪遮罩
void AccretionToIngoing(inout vec4 X, inout vec4 P, float a, float q2)
{
    transformKerrSchild_YSpin(X, 1.0, P, 0.5, a, q2, true);
}
// 本候选的能量归一化在这里恢复，采样模块不假定积分器约定。
struct VolumeFrequency
{
    float Ratio;
    bool OppositeEnergy;
};

float RestoreDiskEmissionEnergy(vec3 position, vec4 momentum, float conservedEnergy, float angularVelocity,
                                float timeComponent)
{
    float angularMomentum = position.z * momentum.x - position.x * momentum.z;
#if defined(NPGS_BH_MATERIAL_ONLY) || defined(NPGS_BH_WORLD_RAY)
    return timeComponent * (-momentum.w - angularVelocity * angularMomentum);
#else
    return timeComponent * (conservedEnergy - angularVelocity * angularMomentum);
#endif
}

VolumeFrequency RestoreVolumeFrequency(float emitterEnergy, float observerEnergy)
{
    return VolumeFrequency(abs(observerEnergy) / max(abs(emitterEnergy), 1e-6),
                           emitterEnergy * observerEnergy < 0.0);
}

int VolumePolarizationMode()
{
    return RayPolarization();
}

#include "SingleMaterials.glsl"


#ifndef NPGS_BH_MATERIAL_ONLY
#ifndef NPGS_BH_OVERLAY_SCALE
#define NPGS_BH_OVERLAY_SCALE 1.0
#endif


// 包围盒检测优化


// 计算热浪偏移力


// 完美复刻原版逻辑的 3阶分形布朗运动 (3 Octaves FBM + Domain Warping)


// 网格使用归一化椭球求交，避免小步长或小内视界被绝对阈值跳过。
vec2 IntersectGridEllipsoid(vec3 O, vec3 D, float r, float a)
{
    float InvEquatorialR = inversesqrt(r * r + a * a);
    vec3 Scale = vec3(InvEquatorialR, 1.0 / abs(r), InvEquatorialR);
    vec3 ScaledO = O * Scale;
    vec3 ScaledD = D * Scale;
    float A = dot(ScaledD, ScaledD);
    float B = dot(ScaledO, ScaledD);
    float C = dot(ScaledO, ScaledO) - 1.0;
    if (A <= 0.0) return vec2(-1.0);

    float Discriminant = B * B - A * C;
    if (Discriminant < 0.0) return vec2(-1.0);
    float Q = -B - (B >= 0.0 ? 1.0 : -1.0) * sqrt(Discriminant);
    if (Q == 0.0) return vec2(-B / A);

    vec2 Roots = vec2(Q / A, C / Q);
    return vec2(min(Roots.x, Roots.y), max(Roots.x, Roots.y));
}

// k^r 与 E - Omega_H L 的相对符号区分两支
bool IsIngoingHorizonGridRay(vec4 HitX, vec4 HitP_cov, KerrGeometry geo,
                            float HorizonR, float a, bool isoutgoing,
                            out float HorizonEnergy)
{
    vec4 P_up = RaiseIndex(HitP_cov, geo);
    float OmegaH = a / (HorizonR * HorizonR + a * a);
    float Ly = HitX.z * HitP_cov.x - HitX.x * HitP_cov.z;
    HorizonEnergy = -HitP_cov.w - OmegaH * Ly;
    vec3 Normal = vec3(HitX.x / (geo.r2 + a * a), HitX.y / geo.r2,
                       HitX.z / (geo.r2 + a * a));
    float RadialMomentum = geo.r * dot(Normal, P_up.xyz);
    // 零能量或切向的临界点没有严格的符号分类，沿用当前可表示的正则支。
    if (RadialMomentum == 0.0 || HorizonEnergy == 0.0) return !isoutgoing;
    return (RadialMomentum < 0.0) != (HorizonEnergy < 0.0);
}

// 显示约定：Ingoing 支为未来/深色，Outgoing 支为过去/浅色；平行宇宙反色。
vec3 HorizonGridColor(float HorizonR, vec2 HorizonRadii,
                      bool IngoingBranch, float HorizonEnergy)
{
    vec3 Hue = HorizonR == HorizonRadii.x ? vec3(0.0, 1.0, 0.0)
                                         : vec3(1.0, 0.0, 0.0);
    if (HorizonRadii.x == HorizonRadii.y) Hue = vec3(0.0, 0.6, 1.0);

    vec3 Color = IngoingBranch ? 0.6 * Hue : mix(Hue, vec3(1.0), 0.55);
    if (HorizonEnergy * CameraObserverEnergy < 0.0) {
        float cMax = max(max(Color.r, Color.g), Color.b);
        float cMin = min(min(Color.r, Color.g), Color.b);
        Color = vec3(cMax + cMin) - Color;
        if (iWhitehole == 0) Color = vec3(0.0);
    }
    return Color;
}

// 将共转经线转到该分支的正则 KS 参考系；先解析消去本视界的对数项。
// phi_in = phi_out - G，T_in = T_out + F，故相位差为 Omega_H F - G。
float HorizonGridPhase(vec4 HitX, float HorizonR, float a,
                       bool isoutgoing, bool IngoingBranch)
{
    float OmegaH = a / (HorizonR * HorizonR + a * a);
    float Phi = atan(HitX.z, abs(HitX.x) + abs(HitX.z) > 1e-12 ? HitX.x : 1.0);
    Phi += OmegaH * HitX.w + OmegaH * SingleAnimationTime;
    if (a == 0.0 || isoutgoing != IngoingBranch) return Phi;

    float OtherHorizonR = 2.0 * CONST_M - HorizonR;
    float HorizonGap = abs(HorizonR - OtherHorizonR);
    // 极端重合视界没有有限的两系相位拼接；只使用交点所在的正则系。
    if (HorizonGap == 0.0) return Phi;
    float PhaseShift = 4.0 * CONST_M * OmegaH * log(HorizonGap) - 2.0 * atan(a, HorizonR);
    return Phi + (IngoingBranch ? PhaseShift : -PhaseShift);
}

vec4 GridColorSimple(vec4 BaseColor, vec4 RayPos, vec4 LastRayPos,
               vec4 P_cov, vec4 LastP_cov, 
               float PhysicalSpinA, float PhysicalQ2, bool isoutgoing,
               float EndStepSign, float dlambda,bool showInnerGrid)
               {
    vec4 CurrentResult = BaseColor;
    if (MaterialIsOpaque()) return CurrentResult;

    const int MaxGrids = 5; 
    
    float SignedGridRadii[MaxGrids]; 
    vec3  GridColors[MaxGrids];
    bool  IsHorizonGrid[MaxGrids];
    int   GridCount = 0;
    
    float StartStepSign = GetIntermediateSign(RayPos, LastRayPos, EndStepSign, PhysicalSpinA);
    bool bHasCrossed = StartStepSign != EndStepSign;
    float t_cross = -1.0;
    vec3 DiskHitPos = vec3(0.0);
    vec4 DiskHitX = vec4(0.0); // 新增：用于记录赤道盘相交时的四维坐标信息

    // --- 【修改 2：计算端点坐标速度与 Hermite 曲线切线】 ---
    // 获取起点和终点的几何信息并升指标，求出坐标对仿射参量的导数 dX/dlambda
    KerrGeometry geo_last;
    ComputeGeometryScalars(LastRayPos.xyz, PhysicalSpinA, PhysicalQ2, 1.0, StartStepSign, isoutgoing, geo_last);
    vec4 V0 = RaiseIndex(LastP_cov, geo_last); 
    vec4 T0 = V0 * dlambda; // 转换为对插值参数 t(0~1) 的导数

    KerrGeometry geo_curr;
    ComputeGeometryScalars(RayPos.xyz, PhysicalSpinA, PhysicalQ2, 1.0, EndStepSign, isoutgoing, geo_curr);
    vec4 V1 = RaiseIndex(P_cov, geo_curr);     
    vec4 T1 = V1 * dlambda; 

// --- 【修改 3：赤道盘相交改为三次曲线求根】 ---
    if (LastRayPos.y * RayPos.y < 0.0) {
        float denom = (LastRayPos.y - RayPos.y);
        if (denom != 0.0) {
            t_cross = LastRayPos.y / denom; // 线性初猜
            
            // 牛顿迭代求三次 Hermite 曲线在 y 轴的精确零点
            for(int iter = 0; iter < 3; iter++) {
                float t2 = t_cross * t_cross;
                float t3 = t2 * t_cross;
                
                // 基函数
                float h00 = 2.0*t3 - 3.0*t2 + 1.0;
                float h10 = t3 - 2.0*t2 + t_cross;
                float h01 = -2.0*t3 + 3.0*t2;
                float h11 = t3 - t2;
                float yt = h00*LastRayPos.y + h10*T0.y + h01*RayPos.y + h11*T1.y;
                
                // 导数
                float dh00 = 6.0*t2 - 6.0*t_cross;
                float dh10 = 3.0*t2 - 4.0*t_cross + 1.0;
                float dh01 = -6.0*t2 + 6.0*t_cross;
                float dh11 = 3.0*t2 - 2.0*t_cross;
                float dyt = dh00*LastRayPos.y + dh10*T0.y + dh01*RayPos.y + dh11*T1.y;
                
                if (abs(dyt) < 1e-30) break;
                t_cross -= yt / dyt;
            }
            t_cross = clamp(t_cross, 0.0, 1.0);
            
            // 依据精确 t 计算交点四维坐标
            float t2 = t_cross * t_cross;
            float t3 = t2 * t_cross;
            vec4 H = vec4(2.0*t3 - 3.0*t2 + 1.0, t3 - 2.0*t2 + t_cross, -2.0*t3 + 3.0*t2, t3 - t2);
            DiskHitX = H.x*LastRayPos + H.y*T0 + H.z*RayPos + H.w*T1;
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

    if (CheckPositive) {
        SignedGridRadii[GridCount] = 70.0;
        GridColors[GridCount] = 0.3*vec3(0.0, 1.0, 1.0);
        IsHorizonGrid[GridCount] = false; 
        GridCount++;

        if (HasHorizon) {
            SignedGridRadii[GridCount] = RH_Outer; 
            GridColors[GridCount] = 0.3*vec3(0.0, 1.0, 0.0);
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
    
    if (CheckNegative) {
        SignedGridRadii[GridCount] = -70.0;  
        GridColors[GridCount] = 0.3*vec3(1.0, 0.0, 1.0);
        IsHorizonGrid[GridCount] = false; 
        GridCount++;
        if (HasHorizon && RH_Inner < 0.0 && showInnerGrid) {
            SignedGridRadii[GridCount] = RH_Inner;
            GridColors[GridCount] = 0.3 * vec3(1.0, 0.0, 0.0);
            IsHorizonGrid[GridCount] = true;
            GridCount++;
        }
    }

    vec3 O = LastRayPos.xyz;
    vec3 D_vec = RayPos.xyz - LastRayPos.xyz;

    for (int i = 0; i < GridCount; i++) {
        if (MaterialIsOpaque()) break;

        float TargetSignedR = SignedGridRadii[i];
        float TargetGeoR = abs(TargetSignedR); 
        vec3  TargetColor = GridColors[i];

        vec2 roots = IntersectGridEllipsoid(O, D_vec, TargetGeoR, PhysicalSpinA);
        
        float t_hits[2];
        t_hits[0] = roots.x;
        t_hits[1] = roots.y;
        if (t_hits[0] > t_hits[1]) {
            float temp = t_hits[0]; t_hits[0] = t_hits[1]; t_hits[1] = temp;
        }
        
        for (int j = 0; j < 2; j++) {
            float t = t_hits[j];
            
            if (t > 0.0 && t <= 1.0) {
                
                float HitPointSign = StartStepSign;
                if (bHasCrossed) {
                    if (t > t_cross) {
                        HitPointSign = EndStepSign;
                    }
                }

                // 在原系细化交点。椭球的解析法向不需要对 r 做差分。
                float r2 = TargetGeoR * TargetGeoR;
                vec3 InvAxisSq = vec3(1.0 / (r2 + PhysicalSpinA * PhysicalSpinA),
                                     1.0 / r2,
                                     1.0 / (r2 + PhysicalSpinA * PhysicalSpinA));
                for (int iter = 0; iter < 3; iter++) {
                    float t2 = t * t;
                    float t3 = t2 * t;
                    vec4 H = vec4(2.0*t3 - 3.0*t2 + 1.0, t3 - 2.0*t2 + t, -2.0*t3 + 3.0*t2, t3 - t2);
                    vec4 dH = vec4(6.0*t2 - 6.0*t, 3.0*t2 - 4.0*t + 1.0, -6.0*t2 + 6.0*t, 3.0*t2 - 2.0*t);
                    vec3 Pos = (H.x*LastRayPos + H.y*T0 + H.z*RayPos + H.w*T1).xyz;
                    vec3 Tangent = (dH.x*LastRayPos + dH.y*T0 + dH.z*RayPos + dH.w*T1).xyz;
                    vec3 Normal = Pos * InvAxisSq;
                    float Slope = 2.0 * dot(Normal, Tangent);
                    if (abs(Slope) < 1e-20) break;
                    t -= (dot(Pos, Normal) - 1.0) / Slope;
                }
                if (!(t > 0.0 && t <= 1.0)) continue;
                if (j == 1 && abs(t - t_hits[0]) < 1e-6) continue;
                t_hits[j] = t;

                // 依据精确 t 提取四维坐标
                float t2 = t*t; float t3 = t2*t;
                vec4 H = vec4(2.0*t3 - 3.0*t2 + 1.0, t3 - 2.0*t2 + t, -2.0*t3 + 3.0*t2, t3 - t2);
                vec4 HitX = H.x*LastRayPos + H.y*T0 + H.z*RayPos + H.w*T1;
                
                vec3 HitPos = HitX.xyz;
                float HitTime = HitX.w;
                // ----------------------------------------------------
                
                HitPointSign = (bHasCrossed && t > t_cross) ? EndStepSign : StartStepSign;
                if (HitPointSign * TargetSignedR < 0.0) continue;
                if (abs(dot(HitPos, HitPos * InvAxisSq) - 1.0) > 1e-4) continue; 

                // 动量在此保持线性插值即可（已足够准确用于后续投影运算）
                vec4 HitP_cov = mix(LastP_cov, P_cov, t);
                bool IngoingBranch = !isoutgoing;
                float HorizonEnergy = 0.0;
                if (IsHorizonGrid[i]) {
                    KerrGeometry geo_hit;
                    ComputeGeometryScalars(HitPos, PhysicalSpinA, PhysicalQ2, 1.0, HitPointSign, isoutgoing, geo_hit);
                    IngoingBranch = IsIngoingHorizonGridRay(HitX, HitP_cov, geo_hit,
                                                          TargetSignedR, PhysicalSpinA, isoutgoing, HorizonEnergy);
                }

                // 普通网格使用 Ingoing 纹理；真实视界按分支使用正则共转相位。
                vec3 PatternPos = HitPos;
                float PatternTime = HitTime;
                if (isoutgoing && !IsHorizonGrid[i]) {
                    vec4 tempX = vec4(HitPos, HitTime);
                    vec4 dummyP = vec4(0.0);
                    transformKerrSchild_YSpin(tempX, HitPointSign, dummyP, 0.5, PhysicalSpinA, PhysicalQ2, true);
                    PatternPos = tempX.xyz;
                    PatternTime = tempX.w;
                }

                float Omega = IsHorizonGrid[i]
                    ? PhysicalSpinA / (TargetSignedR * TargetSignedR + PhysicalSpinA * PhysicalSpinA)
                    : GetZamoOmega(TargetSignedR, PhysicalSpinA, PhysicalQ2, PatternPos.y);

                float Phi_raw = atan(PatternPos.z, abs(PatternPos.x) + abs(PatternPos.z) > 1e-12 ? PatternPos.x : 1.0);
                float BaseOmega = IsHorizonGrid[i] ? Omega : GetZamoOmega(TargetSignedR, PhysicalSpinA, PhysicalQ2, 0.0);
                float Phi = Phi_raw + Omega * PatternTime + BaseOmega * SingleAnimationTime;
                if (IsHorizonGrid[i]) {
                    Phi = HorizonGridPhase(HitX, TargetSignedR, PhysicalSpinA, isoutgoing, IngoingBranch);
                }
                
                float CosTheta = clamp(PatternPos.y / TargetGeoR, -1.0, 1.0);
                float Theta = acos(CosTheta);
                float SinTheta = sqrt(max(0.0, 1.0 - CosTheta * CosTheta));

                float DensityPhi = 24.0;
                float DensityTheta = 13.0;
                float DistFactor = min(20.0,length(PatternPos));
                float LineWidth = 0.002 * DistFactor; 
                LineWidth = clamp(LineWidth, 0.01, 0.15); 

                float PatternPhi = abs(fract(Phi / (2.0 * kPi) * DensityPhi) - 0.5);
                float GridPhi = (1.0 - smoothstep(0.0, LineWidth / max(0.005, SinTheta), PatternPhi));

                float PatternTheta = abs(fract(Theta / kPi * DensityTheta) - 0.5);
                float GridTheta = (1.0 - smoothstep(0.0, LineWidth, PatternTheta));
                
                float GridIntensity = max(GridPhi, GridTheta);

                float E_emit = 1.0;
                if (!IsHorizonGrid[i]) {
                    float Omega_zamo = GetZamoOmega(TargetSignedR, PhysicalSpinA, PhysicalQ2, HitPos.y);
                    vec3 VelSpatial = Omega_zamo * vec3(HitPos.z, 0.0, -HitPos.x);
                    vec4 U_zamo_unnorm = vec4(VelSpatial, 1.0);
                    KerrGeometry geo_hit;
                    ComputeGeometryScalars(HitPos, PhysicalSpinA, PhysicalQ2, 1.0, HitPointSign, isoutgoing, geo_hit);
                    vec4 U_zamo_lower = LowerIndex(U_zamo_unnorm, geo_hit);
                    float norm_sq = dot(U_zamo_unnorm, U_zamo_lower);
                    vec4 U_zamo = U_zamo_unnorm / sqrt(max(1e-9, abs(norm_sq)));
                    E_emit = -dot(HitP_cov, U_zamo);
                }

                if (GridIntensity > 0.01) {
                    vec4 GridCol = vec4(TargetColor * 2.0, 1.0);
                    if (IsHorizonGrid[i]) {
                        GridCol.rgb = HorizonGridColor(TargetSignedR, HorizonRadii, IngoingBranch, HorizonEnergy);//视界面的负能剔除在这个函数内部
                    }
                    else if (E_emit * CameraObserverEnergy < 0.0) {
                        float cMax = max(max(GridCol.r, GridCol.g), GridCol.b);
                        float cMin = min(min(GridCol.r, GridCol.g), GridCol.b);
                        GridCol.rgb = vec3(cMax + cMin) - GridCol.rgb;
                        if (iWhitehole == 0) GridCol.rgba = vec4(0.0);
                    }
                    // -----------------------------------------
                    
                    float Alpha = GridIntensity * 0.8 * GridCol.a; 
                    CurrentResult.rgb += NPGS_BH_OVERLAY_SCALE * GridCol.rgb * Alpha * (MaterialTransmission);
                    ApplyMaterialOpacity(CurrentResult, Alpha);
                }
            }
        }
    }

    if (bHasCrossed && !MaterialIsOpaque()) {
        
        float HitRho = length(DiskHitPos.xz);
        float a_abs = abs(PhysicalSpinA);
        float HitTime_disk = DiskHitX.w;
        vec4 HitP_cov = mix(LastP_cov, P_cov, t_cross);
        // --- 提取统一网格相位的偏移 ---
        vec3 PatternPosDisk = DiskHitPos;
        if (isoutgoing) {
            vec4 tempX = vec4(DiskHitPos, HitTime_disk);
            vec4 dummyP = vec4(0.0);
            float diskSign = (length(DiskHitPos.xz) < abs(PhysicalSpinA)) ? -StartStepSign : StartStepSign;
            transformKerrSchild_YSpin(tempX, diskSign, dummyP, 0.5, PhysicalSpinA, PhysicalQ2, true);
            PatternPosDisk = tempX.xyz;
        }

        float Phi_raw = atan(PatternPosDisk.z, abs(PatternPosDisk.x) + abs(PatternPosDisk.z) > 1e-12 ? PatternPosDisk.x : 1.0);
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
        
        float GridIntensity = max(GridPhi, GridRho);

        // --- 【修改：新增计算静态能量投影】 ---
        vec4 U_zero = vec4(0.0, 0.0, 0.0, 1.0); 
        float E_emit_disk = -dot(HitP_cov, U_zero); 
        // ---------------------------------

        if (GridIntensity > 0.01) {
            vec3 RingColor = 0.3*vec3(1.0, 1.0, 1.0);
            vec4 GridCol = vec4(RingColor * 5.0, 1.0);
            
            // --- 【修改：新增负能量判断与反色/剔除逻辑】 ---
            if (E_emit_disk * CameraObserverEnergy < 0.0) {
                float cMax = max(max(GridCol.r, GridCol.g), GridCol.b);
                float cMin = min(min(GridCol.r, GridCol.g), GridCol.b);
                GridCol.rgb = vec3(cMax + cMin) - GridCol.rgb;
                if (iWhitehole == 0) GridCol.rgba = vec4(0.0);
            }
            // -----------------------------------------
            
            float Alpha = GridIntensity * 0.8 * GridCol.a;
            CurrentResult.rgb += NPGS_BH_OVERLAY_SCALE * GridCol.rgb * Alpha * (MaterialTransmission);
            ApplyMaterialOpacity(CurrentResult, Alpha);
        }
    }

    return CurrentResult;
}

vec4 GridColor(vec4 BaseColor, vec4 RayPos, vec4 LastRayPos,
               vec4 iP_cov, float iE_obs,
               float PhysicalSpinA, float PhysicalQ2, bool isoutgoing,
               float EndStepSign)
{
    vec4 CurrentResult = BaseColor;
    if (MaterialIsOpaque()) return CurrentResult;

    const int MaxGrids = 12; 
    float SignedGridRadii[MaxGrids];
    bool IsHorizonGrid[MaxGrids]; 
    int GridCount = 0;
    
    float StartStepSign = EndStepSign;
    bool bHasCrossed = false;
    float t_cross = -1.0;
    vec3 DiskHitPos = vec3(0.0);
    
    if (LastRayPos.y * RayPos.y < 0.0) {
        float denom = (LastRayPos.y - RayPos.y);
        if(abs(denom) > 1e-9) {
            t_cross = LastRayPos.y / denom;
            DiskHitPos = mix(LastRayPos.xyz, RayPos.xyz, t_cross);
            
            if (length(DiskHitPos.xz) < abs(PhysicalSpinA)) {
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

    if (CheckPositive) {
        if (HorizonDiscrim >= 0.0) {
            IsHorizonGrid[GridCount] = true;
            SignedGridRadii[GridCount++] = RH_Outer;
        }
        IsHorizonGrid[GridCount] = false;
        SignedGridRadii[GridCount++] = 20.0;

        if (HorizonDiscrim >= 0.0 && RH_Inner > 0.0 && RH_Inner != RH_Outer) {
            IsHorizonGrid[GridCount] = true;
            SignedGridRadii[GridCount++] = RH_Inner;
        }
    }

    if (CheckNegative) {
        IsHorizonGrid[GridCount] = false;
        SignedGridRadii[GridCount++] = -3.0;
        IsHorizonGrid[GridCount] = false;
        SignedGridRadii[GridCount++] = -10.0;
        if (HorizonDiscrim >= 0.0 && RH_Inner < 0.0) {
            IsHorizonGrid[GridCount] = true;
            SignedGridRadii[GridCount++] = RH_Inner;
        }
    }

    vec3 O = LastRayPos.xyz;
    vec3 D_vec = RayPos.xyz - LastRayPos.xyz;

    for (int i = 0; i < GridCount; i++) {
        if (MaterialIsOpaque()) break;

        float TargetSignedR = SignedGridRadii[i];
        float TargetGeoR = abs(TargetSignedR); 

        vec2 roots = IntersectGridEllipsoid(O, D_vec, TargetGeoR, PhysicalSpinA);
        
        float t_hits[2];
        t_hits[0] = roots.x;
        t_hits[1] = roots.y;
        
        if (t_hits[0] > t_hits[1]) {
            float temp = t_hits[0]; t_hits[0] = t_hits[1]; t_hits[1] = temp;
        }
        
        for (int j = 0; j < 2; j++) {
            float t = t_hits[j];
            
            if (t > 0.0 && t <= 1.0) {
                
                float HitPointSign = StartStepSign;
                if (bHasCrossed) {
                    if (t > t_cross) {
                        HitPointSign = EndStepSign;
                    }
                }

                if (HitPointSign * TargetSignedR < 0.0) continue;

                vec3 HitPos = O + D_vec * t;
                float CheckR = KerrSchildRadius(HitPos, PhysicalSpinA, HitPointSign);
                if (abs(CheckR - TargetSignedR) > 0.1 * TargetGeoR + 0.1) continue; 

                float HitTime = mix(LastRayPos.w, RayPos.w, t);
                vec4 HitX = vec4(HitPos, HitTime);

                KerrGeometry geo_hit;
                ComputeGeometryScalars(HitPos, PhysicalSpinA, PhysicalQ2, 1.0, HitPointSign, isoutgoing, geo_hit);
                bool IngoingBranch = !isoutgoing;
                float HorizonEnergy = 0.0;
                float Omega;
                float Shift = 1.0;
                bool OppositeEnergy = false;
                if (IsHorizonGrid[i]) {
                    Omega = PhysicalSpinA / (TargetSignedR * TargetSignedR + PhysicalSpinA * PhysicalSpinA);
                    IngoingBranch = IsIngoingHorizonGridRay(HitX, iP_cov, geo_hit,
                                                          TargetSignedR, PhysicalSpinA, isoutgoing, HorizonEnergy);
                } else {
                    Omega = GetZamoOmega(TargetSignedR, PhysicalSpinA, PhysicalQ2, HitPos.y);
                    vec3 VelSpatial = Omega * vec3(HitPos.z, 0.0, -HitPos.x);
                    vec4 U_zamo_unnorm = vec4(VelSpatial, 1.0);
                    vec4 U_zamo_lower = LowerIndex(U_zamo_unnorm, geo_hit);
                    float norm_sq = dot(U_zamo_unnorm, U_zamo_lower);
                    vec4 U_zamo = U_zamo_unnorm / sqrt(max(1e-9, abs(norm_sq)));
                    float E_emit = -dot(iP_cov, U_zamo);
                    Shift = abs(CameraObserverEnergy) / max(1e-6, abs(E_emit));
                    OppositeEnergy = UsesSignedRayEnergy() && E_emit * CameraObserverEnergy < 0.0;
                }

                // 普通网格使用 Ingoing 纹理；视界忽略频移，直接显示几何分支。
                vec3 PatternPos = HitPos;
                float PatternTime = HitTime;
                if (isoutgoing && !IsHorizonGrid[i]) {
                    vec4 tempX = vec4(HitPos, HitTime);
                    vec4 dummyP = vec4(0.0);
                    // out_to_in = true 转换为 Ingoing
                    transformKerrSchild_YSpin(tempX, HitPointSign, dummyP, 0.5, PhysicalSpinA, PhysicalQ2, true);
                    PatternPos = tempX.xyz;
                    PatternTime = tempX.w;
                }

                float Phi_raw = atan(PatternPos.z, abs(PatternPos.x) + abs(PatternPos.z) > 1e-12 ? PatternPos.x : 1.0);
                float BaseOmega = IsHorizonGrid[i] ? Omega : GetZamoOmega(TargetSignedR, PhysicalSpinA, PhysicalQ2, 1.0);
                float Phi = Phi_raw + Omega * PatternTime + BaseOmega * SingleAnimationTime;
                if (IsHorizonGrid[i]) {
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

                if (GridIntensity > 0.01) {
                    vec4 GridCol;
                    if (IsHorizonGrid[i]) {
                        GridCol = vec4(HorizonGridColor(TargetSignedR, HorizonRadii, IngoingBranch, HorizonEnergy), 1.0);
                    } else {
                        float BaseTemp = 6500.0;
                        vec3 BlackbodyColor = KelvinToRgb(BaseTemp * Shift);
                        float Intensity = min(1.5 * pow(Shift, 4.0), 20.0);
                        GridCol = vec4(BlackbodyColor * Intensity, 1.0);
                        if (OppositeEnergy) {
                            if (iWhitehole == 0) continue;
                            GridCol.rgb = vec3(max(max(GridCol.r, GridCol.g), GridCol.b)
                                             + min(min(GridCol.r, GridCol.g), GridCol.b)) - GridCol.rgb;
                        }
                    }
                    float Alpha = GridIntensity * 0.5; 
                    CurrentResult.rgb += GridCol.rgb * Alpha * (MaterialTransmission);
                    ApplyMaterialOpacity(CurrentResult, Alpha);
                }
            }
        }
    }

    // --- 赤道面的网格处理同样映射为统一相空间 ---
    if (bHasCrossed && !MaterialIsOpaque()) {
        
        float HitRho = length(DiskHitPos.xz);
        float a_abs = abs(PhysicalSpinA);
        float HitTime_disk = mix(LastRayPos.w, RayPos.w, t_cross);
        
        vec3 PatternPosDisk = DiskHitPos;
        if (isoutgoing) {
            vec4 tempX = vec4(DiskHitPos, HitTime_disk);
            vec4 dummyP = vec4(0.0);
            float diskSign = (length(DiskHitPos.xz) < abs(PhysicalSpinA)) ? -StartStepSign : StartStepSign;
            transformKerrSchild_YSpin(tempX, diskSign, dummyP, 0.5, PhysicalSpinA, PhysicalQ2, true);
            PatternPosDisk = tempX.xyz;
        }

        float Phi_raw = atan(PatternPosDisk.z, abs(PatternPosDisk.x) + abs(PatternPosDisk.z) > 1e-12 ? PatternPosDisk.x : 1.0);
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

        if (GridIntensity > 0.01) {
            // (频移由于和空间无关依然使用原始数据)
            vec4 U_zero = vec4(0.0, 0.0, 0.0, 1.0); 
            float E_emit = -dot(iP_cov, U_zero); 
            float Shift = abs(CameraObserverEnergy) / max(1e-6, abs(E_emit));
            
            float BaseTemp = 6500.0; 
            vec3 BlackbodyColor = KelvinToRgb(BaseTemp * Shift);
            float Intensity = min(2.0 * pow(Shift, 4.0), 30.0);
            
            vec4 GridCol = vec4(BlackbodyColor * Intensity, 1.0);
            if (UsesSignedRayEnergy() && E_emit * CameraObserverEnergy < 0.0) {
                if (iWhitehole == 0) return CurrentResult;
                GridCol.rgb = vec3(max(max(GridCol.r, GridCol.g), GridCol.b)
                                 + min(min(GridCol.r, GridCol.g), GridCol.b)) - GridCol.rgb;
            }
            
            float Alpha = GridIntensity * 0.5;
            CurrentResult.rgb += GridCol.rgb * Alpha * (MaterialTransmission);
            ApplyMaterialOpacity(CurrentResult, Alpha);
        }
    }

    return CurrentResult;
}

// =====================================================================
// Falling test sphere, stage 1: local continuous surface intersection.
// Replaces only GetTestParticleDistSq / DrawFallingTestParticle and their
// private helpers. No extra geodesic integration and no caller changes.
// The original Schwarzschild coordinate-sphere model is retained.
// =====================================================================
const vec3  FTP_INITIAL_POS = vec3(100.0, 0.0, 0.1);
const float FTP_RADIUS = 0.05;
const float FTP_END_RADIUS = 0.02;
const int   FTP_MAX_INTERVALS = 32;
const int   FTP_ROOT_ITERS = 12;
const float FTP_MIN_SPAN = 1.0 / 4096.0;

struct FTP_Curve {
    vec4 c0, c1, c2, c3;   // native-chart cubic; parameter s runs from 0 to 1
    float a, Q2, signR;
    bool outgoing;
};

struct FTP_Sample {
    vec4 X;                // Ingoing coordinates, including the time lag
    vec4 tangent;          // dX_in / ds, NOT a normalized spatial direction
    vec3 q;                // photon minus simultaneous sphere centre
    float r;
    float targetF;
    bool alive;
};

float FTP_F(float r) {
    float u = sqrt(max(r, 0.0));
    // Equivalent to the original F(r); the small-r series avoids subtracting
    // nearly equal linear terms. It is only used near the existing cutoff.
    if (u < 0.15) {
        return -r + r*r * (-0.5 + u * (0.4 + u * (-1.0/3.0
             + u * (2.0/7.0 + u * (-0.25 + u * (2.0/9.0
             + u * (-0.2 + u * (2.0/11.0))))))));
    }
    return -(2.0/3.0)*r*u - 2.0*u + 2.0*log(1.0 + u);
}

float FTP_RadiusAtF(float targetF) {
    // Hold the *bounding* trajectory at END_RADIUS after disappearance.
    // FTP_Sample.alive independently prevents drawing this continuation.
    float cutF = FTP_F(FTP_END_RADIUS);
    if (targetF >= cutF) return FTP_END_RADIUS;
    float lo = FTP_END_RADIUS;
    float hi = max(lo, pow(-1.5*targetF, 2.0/3.0));
    float r = hi;
    for (int i = 0; i < 7; ++i) {
        float u = sqrt(r);
        float f = FTP_F(r) - targetF;
        if (abs(f) <= 1e-7 * max(1.0, abs(targetF))) break;
        if (f < 0.0) hi = r; else lo = r;
        float trial = r + f / (u + 1.0/(u + 1.0));
        r = (trial > lo && trial < hi) ? trial : 0.5*(lo + hi);
    }
    return max(r, FTP_END_RADIUS);
}

void FTP_Native(FTP_Curve c, float s, out vec4 X, out vec4 dX) {
    X = c.c0 + s*(c.c1 + s*(c.c2 + s*c.c3));
    dX = c.c1 + s*(2.0*c.c2 + 3.0*s*c.c3);
}

// Compensated norm difference, used only by the Schwarzschild Out -> In
// map. Computing length(X)-1 after rounding X loses almost all useful bits
// close to the horizon; splitting the native cubic into origin + offset
// also prevents its tiny radial motion from disappearing during root finding.
vec2 FTP_TwoSum(float a, float b) {
    precise float sum=a+b;
    precise float v=sum-a;
    precise float error=(a-(sum-v))+(b-v);
    return vec2(sum,error);
}

float FTP_NormSqMinusOne(vec3 x) {
    precise vec3 sq=x*x;
    vec3 rem=fma(x,x,-sq);
    vec2 a=FTP_TwoSum(sq.x,sq.y);
    vec2 b=FTP_TwoSum(a.x,sq.z);
    vec2 c=FTP_TwoSum(b.x,-1.0);
    return c.x+(a.y+b.y+c.y+rem.x+rem.y+rem.z);
}

FTP_Sample FTP_Evaluate(FTP_Curve c, float s) {
    FTP_Sample p;
    FTP_Native(c, s, p.X, p.tangent);
    if (c.outgoing) {
        if (c.a == 0.0 && c.Q2 == 0.0 && c.signR > 0.0) {
            // Exact Schwarzschild Out -> In map, without transforming a
            // dummy covector and subtracting its large near-horizon terms.
            vec4 offset=s*(c.c1+s*(c.c2+s*c.c3));
            float originNorm=FTP_NormSqMinusOne(c.c0.xyz);
            float normDelta=originNorm+2.0*dot(c.c0.xyz,offset.xyz)
                                     +dot(offset.xyz,offset.xyz);
            float r=sqrt(max(0.0,1.0+normDelta));
            float gap=normDelta/(r+1.0);
            float gap0=originNorm/(length(c.c0.xyz)+1.0);
            float absGap=max(abs(gap),1e-16), absGap0=max(abs(gap0),1e-16);
            float safeGap=(gap<0.0 ? -1.0 : 1.0)*absGap;
            float drds=dot(p.X.xyz,p.tangent.xyz)/max(r,1e-20);
            p.X.w=(c.c0.w+2.0*log(absGap0))
                  +(offset.w+2.0*log(absGap/absGap0));
            p.tangent.w+=2.0*drds/safeGap;
        } else {
            // Compatibility with the old visual test at other parameters.
            // This does NOT turn the retained trajectory into a KN fall.
            KerrGeometry g0, g1;
            ComputeGeometryScalars(p.X.xyz, c.a, c.Q2, 1.0, c.signR, true, g0);
            vec4 cov = LowerIndex(p.tangent, g0);
            transformKerrSchild_YSpin(p.X, c.signR, cov, 0.5, c.a, c.Q2, true);
            ComputeGeometryScalars(p.X.xyz, c.a, c.Q2, 1.0, c.signR, false, g1);
            p.tangent = RaiseIndex(cov, g1);
        }
    }
    // Cancel the large common time offset BEFORE adding the small ray lag.
    p.targetF = (iBlackHoleTime + FTP_F(length(FTP_INITIAL_POS))) + p.X.w;
    p.alive = p.targetF <= FTP_F(FTP_END_RADIUS);
    p.r = FTP_RadiusAtF(p.targetF);
    p.q = p.X.xyz - normalize(FTP_INITIAL_POS)*p.r;
    return p;
}

bool FTP_Finite(FTP_Sample p) {
    return !any(isnan(p.X)) && !any(isinf(p.X))
        && !any(isnan(p.q)) && !any(isinf(p.q))
        && !any(isnan(p.tangent)) && !any(isinf(p.tangent));
}

float FTP_Tolerance(FTP_Sample p) {
    // Account for float32 subtraction at large coordinate radii.
    return max(5e-6, 4e-7*max(p.r, length(p.X.xyz)));
}

vec3 FTP_RelativeTangent(FTP_Sample p) {
    float u = sqrt(p.r);
    float vr = p.alive ? -1.0/(u + 1.0/(u + 1.0)) : 0.0;
    return p.tangent.xyz - normalize(FTP_INITIAL_POS)*(vr*p.tangent.w);
}

void FTP_Bezier(FTP_Curve c, float l, float h,
               out vec4 b0, out vec4 b1, out vec4 b2, out vec4 b3) {
    vec4 d0, d1;
    FTP_Native(c, l, b0, d0);
    FTP_Native(c, h, b3, d1);
    b1 = b0 + ((h-l)/3.0)*d0;
    b2 = b3 - ((h-l)/3.0)*d1;
}

float FTP_SegmentDistance(vec3 a, vec3 b, out float u) {
    vec3 d = b-a;
    float dd = dot(d, d);
    u = dd > 1e-30 ? clamp(-dot(a,d)/dd, 0.0, 1.0) : 0.0;
    return length(a + u*d);
}

bool FTP_CylinderMiss(vec4 b0, vec4 b1, vec4 b2, vec4 b3) {
    // All sphere centres lie on INITIAL_POS's radial axis. A cubic lies in
    // its control hull, so this transverse AABB rejects entire intervals,
    // not just sampled points. Only used when the spatial chart is unchanged.
    vec3 n = normalize(FTP_INITIAL_POS);
    vec3 side = normalize(vec3(-n.z, 0.0, n.x));
    vec2 p0 = vec2(b0.y, dot(b0.xyz, side));
    vec2 p1 = vec2(b1.y, dot(b1.xyz, side));
    vec2 p2 = vec2(b2.y, dot(b2.xyz, side));
    vec2 p3 = vec2(b3.y, dot(b3.xyz, side));
    vec2 lower = min(min(p0,p1),min(p2,p3));
    vec2 upper = max(max(p0,p1),max(p2,p3));
    vec2 nearest = max(max(lower,-upper),vec2(0.0));
    float pad = 4e-7*max(1.0, max(length(b0.xyz),length(b3.xyz)));
    return dot(nearest,nearest) > (FTP_RADIUS+pad)*(FTP_RADIUS+pad);
}

float FTP_ChordError(FTP_Curve c, float l, float h,
                     FTP_Sample p0, FTP_Sample p1,
                     vec4 b0, vec4 b1, vec4 b2, vec4 b3,
                     out bool allDead) {
    allDead = false;
    // Differentiate the coefficients, rather than subtracting almost equal
    // absolute control points at very small near-horizon subintervals.
    float ds=h-l;
    vec4 d0=ds*(c.c1+l*(2.0*c.c2+3.0*l*c.c3));
    vec4 d2=ds*(c.c1+h*(2.0*c.c2+3.0*h*c.c3));
    vec4 a0=ds*ds*(2.0*c.c2+6.0*l*c.c3);
    vec4 a1=ds*ds*(2.0*c.c2+6.0*h*c.c3);
    vec4 d1=d0+0.5*a0;
    float spaceA = max(length(a0.xyz),length(a1.xyz));
    float timeV = max(abs(d0.w),max(abs(d1.w),abs(d2.w)));
    float timeA = max(abs(a0.w),abs(a1.w));

    if (c.outgoing && c.a == 0.0 && c.signR > 0.0) {
        // Bound derivatives of T_in = T_out + F_KS(r), over the whole native
        // cubic. A horizon-straddling chart interval must be subdivided.
        float unused;
        float bend = 0.75*max(length(b1.xyz-(2.0*b0.xyz+b3.xyz)/3.0),
                              length(b2.xyz-(b0.xyz+2.0*b3.xyz)/3.0));
        float rlo = max(0.0,FTP_SegmentDistance(b0.xyz,b3.xyz,unused)-bend);
        float rhi = max(max(length(b0.xyz),length(b1.xyz)),
                        max(length(b2.xyz),length(b3.xyz)));
        float f0 = rlo*rlo-rlo+c.Q2;
        float f1 = rhi*rhi-rhi+c.Q2;
        float lowerDelta = min(f0,f1), upperDelta = max(f0,f1);
        if (rlo <= 0.5 && rhi >= 0.5) lowerDelta = min(lowerDelta,c.Q2-0.25);
        if (rlo <= 1e-8 || (lowerDelta <= 0.0 && upperDelta >= 0.0)) return 1e30;
        float deltaMin = min(abs(lowerDelta),abs(upperDelta));
        float numMax = max(abs(rlo-c.Q2),abs(rhi-c.Q2));
        float deltaPrime = max(abs(2.0*rlo-1.0),abs(2.0*rhi-1.0));
        float fPrime = 2.0*numMax/deltaMin;
        float fSecond = 2.0/deltaMin + 2.0*numMax*deltaPrime/(deltaMin*deltaMin);
        float spaceV = max(length(d0.xyz),max(length(d1.xyz),length(d2.xyz)));
        timeV += fPrime*spaceV;
        timeA += fPrime*(spaceA+spaceV*spaceV/rlo) + fSecond*spaceV*spaceV;
    } else if (c.outgoing) {
        // Rotating-chart compatibility path: empirical interpolation error,
        // not a certified interval bound. Stage 1 still targets Schwarzschild.
        FTP_Sample pm = FTP_Evaluate(c,0.5*(l+h));
        if (!FTP_Finite(pm)) return 1e30;
        vec3 q1 = p0.q + ((h-l)/3.0)*FTP_RelativeTangent(p0);
        vec3 q2 = p1.q - ((h-l)/3.0)*FTP_RelativeTangent(p1);
        vec3 middle = 0.125*(p0.q+3.0*q1+3.0*q2+p1.q);
        float bend = 0.75*max(length(q1-(2.0*p0.q+p1.q)/3.0),
                              length(q2-(p0.q+2.0*p1.q)/3.0));
        return 2.0*bend + 8.0*length(pm.q-middle);
    }

    float timeBend = timeA/8.0;
    float cutF = FTP_F(FTP_END_RADIUS);
    allDead = min(p0.targetF,p1.targetF)-timeBend > cutF;
    if (max(p0.targetF,p1.targetF)+timeBend >= cutF) {
        // Clamping the bounding trajectory at disappearance introduces a
        // derivative kink. Use its global |dr/dT| <= 1 Lipschitz bound instead.
        return spaceA/8.0 + timeBend + 0.5*abs(p1.targetF-p0.targetF);
    }
    float rlo = max(0.0,min(p0.r,p1.r)-timeBend);
    float u = sqrt(rlo), den = u*u+u+1.0;
    float speed = (u+1.0)/den;
    float accel = (u+2.0)*(u+1.0)/(2.0*den*den*den);
    // Linear-interpolation error <= max |q''(u)| / 8.
    return (spaceA + speed*timeA + accel*timeV*timeV)/8.0;
}

bool FTP_Refine(FTP_Curve c, float l, float h, FTP_Sample pl,
                FTP_Sample ph, float guess, out float hitS, out FTP_Sample hit) {
    float fl = dot(pl.q,pl.q)-FTP_RADIUS*FTP_RADIUS;
    float fh = dot(ph.q,ph.q)-FTP_RADIUS*FTP_RADIUS;
    if ((fl > 0.0) == (fh > 0.0)) return false;
    float s = clamp(guess,l,h);
    hit = abs(fl) < abs(fh) ? pl : ph;
    hitS = abs(fl) < abs(fh) ? l : h;
    float best = min(abs(fl),abs(fh));
    for (int i=0; i<FTP_ROOT_ITERS; ++i) {
        FTP_Sample p = FTP_Evaluate(c,s);
        if (!FTP_Finite(p)) return false;
        float f = dot(p.q,p.q)-FTP_RADIUS*FTP_RADIUS;
        if (abs(f) < best) { best=abs(f); hit=p; hitS=s; }
        float tol = FTP_Tolerance(p);
        if (abs(length(p.q)-FTP_RADIUS) <= tol) { hit=p; hitS=s; return p.alive; }
        if ((f > 0.0) == (fl > 0.0)) { l=s; fl=f; } else { h=s; fh=f; }
        float df = 2.0*dot(p.q,FTP_RelativeTangent(p));
        float nextS = abs(df)>1e-20 ? s-f/df : 0.5*(l+h);
        // Safeguard against leaving the bracket or stagnating at one endpoint.
        float guard = 0.02*(h-l);
        s = (nextS>l+guard && nextS<h-guard) ? nextS : 0.5*(l+h);
    }
    return hit.alive && abs(length(hit.q)-FTP_RADIUS) <= FTP_Tolerance(hit);
}

bool FTP_FirstHit(FTP_Curve c, out float hitS, out FTP_Sample hit) {
    vec4 b0,b1,b2,b3;
    FTP_Bezier(c,0.0,1.0,b0,b1,b2,b3);
    bool fixedSpace = !c.outgoing || c.a == 0.0;
    if (fixedSpace && FTP_CylinderMiss(b0,b1,b2,b3)) return false;

    float l=0.0, span=1.0;
    FTP_Sample pl=FTP_Evaluate(c,l);
    if (!FTP_Finite(pl)) return false;
    for (int trial=0; trial<FTP_MAX_INTERVALS; ++trial) {
        float h=min(1.0,l+span);
        if (h <= l) break;
        FTP_Bezier(c,l,h,b0,b1,b2,b3);
        FTP_Sample ph=FTP_Evaluate(c,h);
        if (!FTP_Finite(ph)) {
            span*=0.5;
            if (span<FTP_MIN_SPAN) break;
            continue;
        }
        float tol=max(FTP_Tolerance(pl),FTP_Tolerance(ph));
        float leftDistance=length(pl.q)-FTP_RADIUS;
        // Starting slightly inside and moving further inward is NOT the
        // first surface event: keep looking for the later exit.
        if (pl.alive && abs(leftDistance)<=tol
            && (leftDistance>=0.0 || dot(pl.q,FTP_RelativeTangent(pl))>=0.0)) {
            hitS=l;hit=pl;return true;
        }
        bool dead;
        float error=FTP_ChordError(c,l,h,pl,ph,b0,b1,b2,b3,dead);
        float closest;
        float d=FTP_SegmentDistance(pl.q,ph.q,closest);
        bool outside = d > FTP_RADIUS+error+tol;
        bool inside = max(length(pl.q),length(ph.q))+error < FTP_RADIUS-tol;
        bool skip = dead || outside || inside
                 || (fixedSpace && FTP_CylinderMiss(b0,b1,b2,b3));
        if (!skip) {
            // Only flatten candidate intervals. Most rays take the cheap hull
            // rejection; no point-count proportional to speed is imposed.
            if (error > 2.0*tol && span > FTP_MIN_SPAN) {span*=0.5;continue;}

            float middleS=mix(l,h,closest);
            FTP_Sample pm=FTP_Evaluate(c,middleS);
            if (!FTP_Finite(pm)) {span*=0.5;continue;}
            float fl=length(pl.q)-FTP_RADIUS;
            float fm=length(pm.q)-FTP_RADIUS;
            float fh=length(ph.q)-FTP_RADIUS;
            float chordLen=length(ph.q-pl.q);
            float halfChord=sqrt(max(0.0,FTP_RADIUS*FTP_RADIUS-d*d));
            float entry=mix(l,h,clamp(closest-halfChord/max(chordLen,1e-20),0.0,1.0));
            float exitS=mix(l,h,clamp(closest+halfChord/max(chordLen,1e-20),0.0,1.0));
            bool found=false;
            if (fl>0.0 && fm<=0.0)
                found=FTP_Refine(c,l,middleS,pl,pm,entry,hitS,hit);
            else if (fl>0.0 && fh<=0.0)
                found=FTP_Refine(c,l,h,pl,ph,entry,hitS,hit);
            else if (fl<0.0 && fm>=0.0)
                found=FTP_Refine(c,l,middleS,pl,pm,exitS,hitS,hit);
            else if (fl<0.0 && fh>=0.0)
                found=FTP_Refine(c,l,h,pl,ph,exitS,hitS,hit);
            if (found) return true;
            // A tangent has no sign change; accept only an actually evaluated
            // point within the same small spatial tolerance as a refined root.
            if (pm.alive && abs(fm)<=FTP_Tolerance(pm)) {hitS=middleS;hit=pm;return true;}
            if (ph.alive && abs(fh)<=FTP_Tolerance(ph)) {hitS=h;hit=ph;return true;}
            if (span>FTP_MIN_SPAN && error>0.25*tol) {span*=0.5;continue;}
        }
        l=h; pl=ph;
        if (l>=1.0) break;
        span=min(2.0*span,1.0-l);
    }
    // A fixed work budget is intentional. An unresolved pathological interval
    // is not a proof of no intersection; it is a bounded-cost rendering miss.
    return false;
}

// Keep the old helper signature for source compatibility; drawing below uses
// the richer evaluator so distances, positions and times cannot get mismatched.
float GetTestParticleDistSq(float tau, vec4 LastRayPos, vec4 RayPos, vec4 T0, vec4 T1,
                            float signR, float a, float Q2, bool isoutgoing,
                            out vec4 exactX_in, out float out_r) {
    FTP_Curve c;
    vec4 delta=RayPos-LastRayPos;
    c.c0=LastRayPos; c.c1=T0;
    c.c2=3.0*delta-2.0*T0-T1; c.c3=T0+T1-2.0*delta;
    c.a=a; c.Q2=Q2; c.signR=signR; c.outgoing=isoutgoing;
    FTP_Sample p=FTP_Evaluate(c,tau);
    exactX_in=p.X;
    out_r=p.alive ? p.r : -1.0;
    return p.alive && FTP_Finite(p) ? dot(p.q,p.q) : 1e30;
}

vec4 FTP_DrawSchwarzschild(vec4 BaseColor, vec4 RayPos, vec4 LastRayPos,
                             vec4 P_cov, vec4 LastP_cov,
                             float PhysicalSpinA, float PhysicalQ2, bool isoutgoing,
                             float EndStepSign, float dlambda) {
    if (MaterialIsOpaque() || abs(dlambda)<1e-30) return BaseColor;
    KerrGeometry g0,g1;
    ComputeGeometryScalars(LastRayPos.xyz,PhysicalSpinA,PhysicalQ2,1.0,EndStepSign,isoutgoing,g0);
    ComputeGeometryScalars(RayPos.xyz,PhysicalSpinA,PhysicalQ2,1.0,EndStepSign,isoutgoing,g1);
    vec4 T0=dlambda*RaiseIndex(LastP_cov,g0);
    vec4 T1=dlambda*RaiseIndex(P_cov,g1);
    vec4 delta=RayPos-LastRayPos;
    FTP_Curve c;
    c.c0=LastRayPos; c.c1=T0;
    c.c2=3.0*delta-2.0*T0-T1; c.c3=T0+T1-2.0*delta;
    c.a=PhysicalSpinA; c.Q2=PhysicalQ2; c.signR=EndStepSign; c.outgoing=isoutgoing;
    float hitS;
    FTP_Sample hit;
    if (!FTP_FirstHit(c,hitS,hit)) return BaseColor;

    vec3 localPos=normalize(hit.q); // the actual surface event, never a back-projected chord
    vec3 octantColor=step(0.0,localPos)*0.8+0.2;
    float safeX=(abs(localPos.x)+abs(localPos.y)<1e-12) ? 1e-12 : localPos.x;
    float phi=atan(localPos.y,safeX);
    float theta=asin(clamp(localPos.z,-1.0,1.0));
    float checker=mod(floor(phi*8.0)+floor(theta*8.0),2.0);
    vec3 baseAlbedo=octantColor*(checker>0.5 ? 1.0 : 0.0);

    // 此表面保留原有单位亮度，频移为 1 时直接保持输入色度。
    vec3 Scolor = BackgroundShift(baseAlbedo, 1.0);
    Scolor /= max(dot(Scolor, vec3(0.3, 0.6, 0.1)), 0.001);

    // The tangent and metric belong to the very same surface event.
    // No second Hermite formula and no mismatched interpolated momentum.
    KerrGeometry gh;
    ComputeGeometryScalars(hit.X.xyz,PhysicalSpinA,PhysicalQ2,1.0,EndStepSign,false,gh);
    float u=sqrt(hit.r);
    float vr=-1.0/(u+1.0/(u+1.0));
    vec4 V=vec4(normalize(FTP_INITIAL_POS)*vr,1.0);
    float normSq=dot(V,LowerIndex(V,gh));
    if (normSq < -1e-8) {
        // Only the sign is needed while Shift == 1. Positive normalizations
        // of V and |dlambda| cancel; avoid dividing by tiny affine steps.
        float energySign=-dot(LowerIndex(hit.tangent,gh),V)*sign(dlambda);
        if (energySign * CameraObserverEnergy < 0.0) {
            if (iWhitehole==0) return BaseColor;
            float cMax=max(max(Scolor.r,Scolor.g),Scolor.b);
            float cMin=min(min(Scolor.r,Scolor.g),Scolor.b);
            Scolor=vec3(cMax+cMin)-Scolor;
        }
    }
    // A coordinate sphere need not have a timelike surface everywhere near
    // the singularity. Do not use abs(normSq) to manufacture a four-velocity
    // or infer a negative-energy rejection there; retain the debug geometry.
    vec3 composed = BaseColor.rgb + Scolor * MaterialTransmission;
    MaterialTransmission = 0.0;
    return vec4(composed, 1.0);
}


// ============================================================================
// Neutral equatorial Kerr--Newman test balls. M=1/2, E=1, Carter Q=0.
// Visibility/performance repair: local clocks, launch-relative primitives,
// exact return reflection, exterior envelopes and checked local phase fits.
// Semi-analytic radial quadrature; NO LUT, descriptor, extra pass or ray RK call.
// All mutable globals below are PRIVATE TO ONE shader invocation (one ray).
// ============================================================================
const float KN_BALL_RADIUS = 0.05;
const float KN_L_OFFSET = 0.02;       // Lcrit +/- 2% of |Lcrit| (numeric Ly order)
const float KN_START_SPREAD = 0.12;   // distinct initial azimuths, radians
const int KN_TIME_ITERS = 10;
const int KN_HIT_INTERVALS = 24;
const int KN_HIT_ROOT_ITERS = 18;
const int KN_QUAD_MAX_PANELS = 32;
const float KN_QUAD_V_SPAN = 0.65;   // 8 Gauss nodes per transformed interval
const float KN_MIN_SPAN = 1.0/4096.0;
const bool KN_REST_SPHERE = true;    // first-order local-rest sphere, not full Fermi Exp
const bool KN_SHOW_RETURN = true;   // continue a genuine positive-r radial bounce

struct KN_Orbit {
    float a, q2, L, k, A;
    float rp, rm, gap, rt, innerDepth;
    float hb, hc, u0, mapCentre, mapScale;
    vec2 uh, sig, hroot;
    vec2 poleP, poleM, resP, resM;
    vec2 initialI, initialJ;
    float phi0;
    bool enabled, simple;
};
KN_Orbit KN_orbits[3];
bool KN_ready = false;
// One exact incoming phase value and a return-reflection constant per orbit.
// No accumulated integration along the ray and no sampled worldline/LUT.
vec2 KN_cachedI[3];
float KN_cachedU[3];
bool KN_cacheValid[3];
vec2 KN_returnConstant[3];
bool KN_returnReady[3];

bool KN_IsFinite(float x) { return !isnan(x) && !isinf(x); }
float KN_Asinh(float x) {
    float y=abs(x);
    return sign(x)*log(y+sqrt(y*y+1.0));
}
float KN_Delta(KN_Orbit o, float r) { return (r-o.rp)*(r-o.rm); }
float KN_R(KN_Orbit o, float r) {
    // E=1 cancels the r^4 coefficient EXACTLY.
    // R=r^3-(L^2+Q^2)r^2+(L-a)^2 r-Q^2(L-a)^2.
    return fma(fma(r-o.A,r,o.k*o.k),r,-o.q2*o.k*o.k);
}
float KN_P(KN_Orbit o, float r) { return fma(r,r,-o.a*o.k); }

bool KN_Captured(KN_Orbit o) {
    // Check the whole interval [r+,infinity), not just R at the launch point.
    // The only interior minimum of this monic cubic is the larger R' root.
    float pp=KN_P(o,o.rp);
    if (!(pp>2e-7*max(o.rp*o.rp+abs(o.a*o.k),1e-15))) return false;
    float d=fma(o.A,o.A,-3.0*o.k*o.k);
    if (d>0.0) {
        float rmin=(o.A+sqrt(d))/3.0;
        if (rmin>o.rp) {
            float val=KN_R(o,rmin);
            float scale=rmin*rmin*rmin+o.A*rmin*rmin
                       +o.k*o.k*(rmin+o.q2);
            // Do not classify a float32-unresolved separatrix as a plunge.
            if (val<=8e-7*max(scale,1e-25)) return false;
        }
    }
    return true;
}

float KN_InnerRAtDepth(KN_Orbit o, float w) {
    // r=rm-w. This version resolves a turning point much closer to rm than
    // subtraction of two float32 radii could resolve.
    float pm=KN_P(o,o.rm);
    float p=fma(w,w-2.0*o.rm,pm);
    float r=o.rm-w;
    return fma(p,p,-w*(o.gap+w)*(r*r+o.k*o.k));
}

void KN_FindTurn(inout KN_Orbit o) {
    if (o.L==0.0) {
        // Exact E=1,L=0 identity: R=(r-Q^2)(r^2+a^2).
        o.rt=o.q2;
        o.innerDepth=o.rm-o.rt;
    } else {
        float lowR=0.0;
        float d=fma(o.A,o.A,-3.0*o.k*o.k);
        if (d>0.0) {
            float rmin=(o.A+sqrt(d))/3.0;
            if (rmin>0.0 && rmin<o.rm && KN_R(o,rmin)<=0.0) lowR=rmin;
        }
        float lo=0.0, hi=o.rm-lowR;
        for (int it=0;it<38;++it) {
            float w=0.5*(lo+hi);
            if (w==lo || w==hi) break;
            if (KN_InnerRAtDepth(o,w)>0.0) lo=w; else hi=w;
        }
        o.innerDepth=0.5*(lo+hi);
        o.rt=o.rm-o.innerDepth;
        if (o.rt<0.0 && o.rt>-2e-7) o.rt=0.0;
    }
    o.hb=3.0*o.rt-o.A;
    o.hc=fma(3.0*o.rt-2.0*o.A,o.rt,o.k*o.k);
    o.u0=sqrt(max(length(FTP_INITIAL_POS)-o.rt,0.0));
    o.mapCentre=0.0;
    o.mapScale=pow(max(o.hc,1e-30),0.25);
    if (o.hb<0.0) {
        float hmin=fma(-0.25*o.hb,o.hb,o.hc);
        if (hmin>0.0) {
            // Remove the sharp whirl peak near a nearly double exterior root.
            o.mapCentre=sqrt(-0.5*o.hb);
            o.mapScale=max(sqrt(hmin)/(2.0*o.mapCentre),1e-10);
        }
    }
}

float KN_H(KN_Orbit o, float u) {
    float z=u*u;
    return max(fma(z+o.hb,z,o.hc),1e-30);
}
float KN_Radius(KN_Orbit o,float u) {
    return max(0.0,o.rm+fma(u,u,-o.innerDepth));
}
vec2 KN_HorizonPrimitive(float r,float a,float q2) {
    // Half of the existing Out->In shift: (F/2,G/2).
    float disc=0.25-(a*a+q2);
    float dt,dp;
    float D=r*r+a*a;
    if (disc>1e-12) {
        float h=sqrt(disc),rp=0.5+h,rm=(a*a+q2)/rp;
        float lp=log(max(abs(r-rp),1e-30));
        float lm=log(max(abs(r-rm),1e-30));
        dt=((rp*rp+a*a)*lp-(rm*rm+a*a)*lm)/(2.0*h);
        dp=a*(lp-lm)/(2.0*h);
    } else if (disc < -1e-12) {
        float h=sqrt(NakedKerrGapSquared(0.5,a,q2));
        float angle=atan((r-0.5)/h);
        dt=0.5*log(max(abs(r*r-r+a*a+q2),1e-30))+(0.5-q2)*angle/h;
        dp=a*NakedKerrPhaseIntegral(r-0.5,h);
    } else {
        float z=r-0.5;
        z=(z<0.0?-1.0:1.0)*max(abs(z),1e-30);
        dt=log(abs(z))-(0.5-q2)/z;
        dp=-a/z;
    }
    return vec2(dt,dp+atan(a,max(r,1e-30)));
}

vec2 KN_Reg(KN_Orbit o, float u) {
    float r=KN_Radius(o,u),h=sqrt(KN_H(o,u));
    if (o.simple) {
        // L=0 fallback: directly integrate the regular ingoing branch.
        // Also covers exact extremality and RN without near-coincident poles.
        float P=r*r+o.a*o.a;
        float S=u*h;
        float j=(r*r+o.a*o.a)/(P+S);
        return -2.0/h*vec2((r*r+o.a*o.a)*j-o.a*o.a,o.a*j-o.a)
               -2.0*u*vec2(1.0,o.a/(r*r+o.a*o.a));
    }
    vec2 z=-2.0/h*vec2(r*r+r+1.0-o.q2,o.L);
    z+=2.0*o.resP*(r+o.rp+o.rt-o.A)/(h*o.hroot.x*(h+o.hroot.x));
    z+=2.0*o.resM*(r+o.rm+o.rt-o.A)/(h*o.hroot.y*(h+o.hroot.y));
    return z;
}

float KN_LogRatio(float a,float b) {
    float z=(a-b)/b;
    if (abs(z)<0.03) {
        float w=z/(2.0+z),v=w*w;
        return 2.0*w*(1.0+v*(1.0/3.0+v*(1.0/5.0+v/7.0)));
    }
    return log(a/b);
}

vec2 KN_IntegralBetween(KN_Orbit o,float ua,float ub) {
    if (ua==ub) return vec2(0.0);
    // Short, smooth intervals: integrate directly in u. Avoid reconstructing
    // two almost equal u's via exp(asinh(u)), which spoiled the old local clock.
    float ulo=min(ua,ub),uhi=max(ua,ub);
    float hmid=0.5*(ua+ub), hhalf=0.5*(ub-ua);
    if (uhi-ulo <= 0.12*max(ulo,max(o.mapScale,1e-12))
        && (o.mapCentre==0.0 || abs(hmid-o.mapCentre)>2.0*abs(hhalf))) {
        const vec4 ns=vec4(0.18343464249565,0.52553240991633,0.79666647741363,0.96028985649754);
        const vec4 ws=vec4(0.36268378337836,0.31370664587789,0.22238103445337,0.10122853629038);
        vec2 sum=vec2(0.0);
        for(int j=0;j<4;++j)
            sum+=ws[j]*(KN_Reg(o,hmid-hhalf*ns[j])+KN_Reg(o,hmid+hhalf*ns[j]));
        return hhalf*sum;
    }
    // The regular remainder is even. ua/ub here are NONNEGATIVE.
    float va=KN_Asinh((ua-o.mapCentre)/o.mapScale);
    float vb=KN_Asinh((ub-o.mapCentre)/o.mapScale);
    int panels=int(clamp(ceil(abs(vb-va)/KN_QUAD_V_SPAN),1.0,float(KN_QUAD_MAX_PANELS)));
    const vec4 nodes=vec4(0.18343464249565,0.52553240991633,0.79666647741363,0.96028985649754);
    const vec4 weights=vec4(0.36268378337836,0.31370664587789,0.22238103445337,0.10122853629038);
    vec2 sum=vec2(0.0),comp=vec2(0.0);
    float width=(vb-va)/float(panels);
    for (int j=0;j<KN_QUAD_MAX_PANELS;++j) {
        if (j>=panels) break;
        float mid=va+(float(j)+0.5)*width, halfw=0.5*width;
        for (int n=0;n<4;++n) {
            float v1=mid-halfw*nodes[n],v2=mid+halfw*nodes[n];
            float e1=exp(v1),e2=exp(v2);
            float u1=o.mapCentre+0.5*o.mapScale*(e1-1.0/e1);
            float u2=o.mapCentre+0.5*o.mapScale*(e2-1.0/e2);
            float j1=0.5*o.mapScale*(e1+1.0/e1);
            float j2=0.5*o.mapScale*(e2+1.0/e2);
            vec2 value=halfw*weights[n]*(KN_Reg(o,max(u1,0.0))*j1+KN_Reg(o,max(u2,0.0))*j2);
            vec2 y=value-comp,t=sum+y;comp=(t-sum)-y;sum=t;
        }
    }
    return sum;
}

vec2 KN_J(KN_Orbit o,float u,float d) {
    if (o.simple) {
        if (u>=0.0) return (d-1.0)*KN_HorizonPrimitive(KN_Radius(o,u),o.a,o.q2);
        return -2.0*KN_HorizonPrimitive(o.rt,o.a,o.q2)
             +(d+1.0)*KN_HorizonPrimitive(KN_Radius(o,u),o.a,o.q2);
    }
    vec2 z=vec2(0.0,d*atan(o.a,max(KN_Radius(o,u),1e-30)));
    vec2 pp=o.poleP,pm=o.poleM;
    if (d!=o.sig.x) z+=pp*(d-o.sig.x)*log(max(abs(u-o.uh.x),1e-30));
    if (d!=-o.sig.x)z+=pp*(d+o.sig.x)*log(max(abs(u+o.uh.x),1e-30));
    if (d!=o.sig.y) z+=pm*(d-o.sig.y)*log(max(abs(u-o.uh.y),1e-30));
    if (d!=-o.sig.y)z+=pm*(d+o.sig.y)*log(max(abs(u+o.uh.y),1e-30));
    return z;
}

KN_Orbit KN_MakeOrbit(float a,float q2,float L,int id) {
    KN_Orbit o;
    o.a=a;o.q2=q2;o.L=L;o.k=L-a;o.A=L*L+q2;
    o.gap=sqrt(max(0.0,1.0-4.0*(a*a+q2)));
    o.rp=0.5*(1.0+o.gap);o.rm=(a*a+q2)/o.rp;
    o.enabled=q2>=0.0 && a*a+q2<=0.25 && o.rp<length(FTP_INITIAL_POS);
    o.simple=(L==0.0); // cheaper regular L=0 branch, avoids any pole cancellation
    o.phi0=atan(FTP_INITIAL_POS.x,FTP_INITIAL_POS.z)
           +(id==1?-KN_START_SPREAD:(id==2?KN_START_SPREAD:0.0));
    o.initialI=vec2(0.0);o.initialJ=vec2(0.0);
    o.uh=vec2(0.0);o.sig=vec2(1.0);o.hroot=vec2(1.0);
    o.poleP=vec2(0.0);o.poleM=vec2(0.0);o.resP=vec2(0.0);o.resM=vec2(0.0);
    o.rt=0.0;o.innerDepth=0.0;o.hb=0.0;o.hc=1.0;o.u0=10.0;o.mapCentre=0.0;o.mapScale=1.0;
    if (!o.enabled || (!o.simple && o.gap<2e-5)) {o.enabled=false;return o;}
    if (!KN_Captured(o)) {o.enabled=false;return o;}
    KN_FindTurn(o);
    if (!(o.hc>0.0) || o.rt>=o.rp || o.innerDepth<=0.0) {o.enabled=false;return o;}
    if (!o.simple) {
        o.uh=vec2(sqrt(o.gap+o.innerDepth),sqrt(o.innerDepth));
        vec2 ph=vec2(KN_P(o,o.rp),KN_P(o,o.rm));
        o.sig=sign(ph);
        o.hroot=abs(ph)/o.uh;
        o.poleP=vec2(o.rp*o.rp+a*a,a)/o.gap;
        o.poleM=-vec2(o.rm*o.rm+a*a,a)/o.gap;
        o.resP=o.poleP*ph.x;o.resM=o.poleM*ph.y;
        if (min(o.hroot.x,o.hroot.y)<=1e-15) {o.enabled=false;return o;}
    }
    // Do not integrate 0..u0 just to throw it away in I(u)-I(u0).
    // Incoming queries integrate directly FROM the launch event.
    o.initialI=vec2(0.0);
    o.initialJ=KN_J(o,o.u0,1.0);
    return o;
}

void KN_Init(float a,float q2) {
    if (KN_ready) return;
    KN_ready=true;
    KN_orbits[0]=KN_MakeOrbit(a,q2,0.0,0);
    float disc=0.25-(a*a+q2);
    float rm=KN_orbits[0].rm;
    bool pair=abs(a)>1e-7 && disc>1e-10 && rm>0.0 && q2>=0.0;
    float lc=pair?(rm*rm+a*a)/a:0.0;
    float offset=KN_L_OFFSET*abs(lc);
    for (int id=1;id<3;++id) {
        KN_orbits[id]=KN_MakeOrbit(a,q2,lc+(id==1?-offset:offset),id);
        KN_orbits[id].enabled=KN_orbits[id].enabled && pair;
    }
    for (int id=0;id<3;++id) {
        KN_cacheValid[id]=false;KN_cachedU[id]=0.0;KN_cachedI[id]=vec2(0.0);
        KN_returnReady[id]=false;KN_returnConstant[id]=vec2(0.0);
    }
}

// Stable differences of horizon terms; never subtract nearby large logs.
vec2 KN_HorizonDifference(KN_Orbit o,float r,float r0) {
    float dp=log(max(abs(r-o.rp),1e-30)/max(abs(r0-o.rp),1e-30));
    float dm=log(max(abs(r-o.rm),1e-30)/max(abs(r0-o.rm),1e-30));
    if(o.gap<2e-5) return KN_HorizonPrimitive(r,o.a,o.q2)-KN_HorizonPrimitive(r0,o.a,o.q2);
    return vec2(((o.rp*o.rp+o.a*o.a)*dp-(o.rm*o.rm+o.a*o.a)*dm)/o.gap,
                o.a*(dp-dm)/o.gap+atan(o.a*(r0-r),r*r0+o.a*o.a));
}
vec2 KN_JDifference(KN_Orbit o,float u,float u0,float d) {
    float r=KN_Radius(o,u),r0=KN_Radius(o,u0);
    if(o.simple) {
        float mult=u0>=0.0?d-1.0:d+1.0;
        if(mult==0.0)return vec2(0.0);
        return mult*KN_HorizonDifference(o,r,r0);
    }
    vec2 z=vec2(0.0,d*atan(o.a*(r0-r),r*r0+o.a*o.a));
    if(d!=o.sig.x)z+=o.poleP*(d-o.sig.x)*KN_LogRatio(max(abs(u-o.uh.x),1e-30),max(abs(u0-o.uh.x),1e-30));
    if(d!=-o.sig.x)z+=o.poleP*(d+o.sig.x)*KN_LogRatio(max(abs(u+o.uh.x),1e-30),max(abs(u0+o.uh.x),1e-30));
    if(d!=o.sig.y)z+=o.poleM*(d-o.sig.y)*KN_LogRatio(max(abs(u-o.uh.y),1e-30),max(abs(u0-o.uh.y),1e-30));
    if(d!=-o.sig.y)z+=o.poleM*(d+o.sig.y)*KN_LogRatio(max(abs(u+o.uh.y),1e-30),max(abs(u0+o.uh.y),1e-30));
    return z;
}
vec2 KN_AbsolutePhase(KN_Orbit o,float u,float d) {
    if(u>=0.0) {
        vec2 z=KN_IntegralBetween(o,o.u0,u);
        if(d==1.0)return z+KN_JDifference(o,u,o.u0,d);
        return z+KN_J(o,u,d)-o.initialJ;
    }
    return -KN_IntegralBetween(o,0.0,abs(u))-KN_IntegralBetween(o,0.0,o.u0)
           +KN_J(o,u,d)-o.initialJ;
}
vec2 KN_ReturnConstant(int id) {
    if(!KN_returnReady[id]) {
        KN_Orbit o=KN_orbits[id];
        vec2 I0=KN_IntegralBetween(o,0.0,o.u0);
        vec2 J0=o.simple?KN_HorizonPrimitive(o.rt,o.a,o.q2):o.initialJ;
        KN_returnConstant[id]=-2.0*(I0+J0);
        KN_returnReady[id]=true;
    }
    return KN_returnConstant[id];
}
struct KN_Piece {
    KN_Orbit o;
    float ua,ub,d,anchorU,phaseSign;
    vec2 anchorI;  // PHYSICAL T/azimuth relative to launch at the signed anchor
    float ta,tb;
    vec2 phaseA,phaseB;
    vec2 q0,q1,q2,q3,q4,q5;
    bool fast;
};
vec2 KN_RegularDelta(KN_Piece p,float u) {
    return p.phaseSign*KN_IntegralBetween(p.o,p.anchorU,abs(u));
}
vec2 KN_PhasePolynomial(KN_Piece p,float x) {
    return p.q0+x*(p.q1+x*(p.q2+x*(p.q3+x*(p.q4+x*p.q5))));
}
vec2 KN_RawPiecePhase(KN_Piece p,float u) {
    float anchor=p.phaseSign*p.anchorU;
    return KN_RegularDelta(p,u)+KN_JDifference(p.o,u,anchor,p.d);
}
vec2 KN_PiecePhase(KN_Piece p,float u) {
    if(u==p.ua)return p.phaseA;
    if(u==p.ub)return p.phaseB;
    vec2 I=p.fast?KN_PhasePolynomial(p,(u-p.ua)/(p.ub-p.ua)):KN_RegularDelta(p,u);
    return I+KN_JDifference(p.o,u,p.phaseSign*p.anchorU,p.d);
}

void KN_Velocity(KN_Orbit o,float u,float d,float phi,
                 out vec3 centre,out vec4 U,out float dTdu) {
    float r=KN_Radius(o,u),r2=max(r*r,1e-24),D=r2+o.a*o.a;
    float h=sqrt(KN_H(o,u)),S=u*h;
    float P=KN_P(o,r),delta=KN_Delta(o,r);
    float den=P+d*S;
    float j;
    if (abs(den)>=abs(P-d*S)) j=(r2+o.k*o.k)/den;
    else j=(P-d*S)/((delta<0.0?-1.0:1.0)*max(abs(delta),1e-30));
    float ur=-S/r2;
    float ut=(D*j+d*S+o.a*o.k)/r2;
    float uphi=(o.a*j+o.k+d*o.a*S/D)/r2;
    float rho=sqrt(D),sn=sin(phi),cs=cos(phi);
    centre=vec3(rho*sn,0.0,rho*cs);
    vec3 radial=vec3(sn,0.0,cs)*(r/rho)*ur;
    U=vec4(radial+vec3(centre.z,0.0,-centre.x)*uphi,ut);
    dTdu=-2.0*(D*j+d*S+o.a*o.k)/h;
}

float KN_CompensatedGap(FTP_Curve c,float s,float rh,float r) {
    if (rh<1e-12) return r-rh;
    vec3 v=c.c0.xyz;
    vec3 off=(s*(c.c1+s*(c.c2+s*c.c3))).xyz;
    vec3 w=vec3(1.0,1.0+c.a*c.a/(rh*rh),1.0);
    precise vec3 sq=v*v;
    vec3 rem=fma(v,v,-sq);
    vec2 p=FTP_TwoSum(sq.x,w.y*sq.y);
    vec2 q=FTP_TwoSum(p.x,sq.z);
    vec2 z=FTP_TwoSum(q.x,-(rh*rh+c.a*c.a));
    float residual=rem.x+w.y*rem.y+rem.z+fma(w.y,sq.y,-w.y*sq.y)
                   +p.y+q.y+z.y;
    float value=z.x+(residual+2.0*dot(w*v,off)+dot(w*off,off));
    vec3 X=v+off;
    float factor=1.0+c.a*c.a*X.y*X.y/max(rh*rh*r*r,1e-30);
    return value/((r+rh)*factor);
}

void KN_RayInChart(FTP_Curve c,float s,float d,out vec4 X,out vec4 tangent) {
    FTP_Native(c,s,X,tangent);
    float nativeD=c.outgoing?-1.0:1.0;
    if (nativeD==d) return;
    float dir=0.5*(d-nativeD);
    float r=KerrSchildRadius(X.xyz,c.a,1.0),D=r*r+c.a*c.a;
    float disc=0.25-(c.a*c.a+c.Q2);
    vec2 f;
    float delta;
    if (disc>1e-12) {
        float gap=2.0*sqrt(disc),rp=0.5*(1.0+gap),rm=(c.a*c.a+c.Q2)/rp;
        float gp=KN_CompensatedGap(c,s,rp,r),gm=KN_CompensatedGap(c,s,rm,r);
        float lp=log(max(abs(gp),1e-30)),lm=log(max(abs(gm),1e-30));
        f=2.0*vec2(((rp*rp+c.a*c.a)*lp-(rm*rm+c.a*c.a)*lm)/gap,
                    c.a*(lp-lm)/gap+atan(c.a,max(r,1e-30)));
        delta=gp*gm;
    } else {
        f=2.0*KN_HorizonPrimitive(r,c.a,c.Q2);
        delta=r*r-r+c.a*c.a+c.Q2;
    }
    float rho4=r*r*r*r+c.a*c.a*X.y*X.y;
    vec3 gradR=vec3(X.x*r*r*r,X.y*r*D,X.z*r*r*r)/max(rho4,1e-30);
    float dr=dot(gradR,tangent.xyz);
    float safeDelta=(delta<0.0?-1.0:1.0)*max(abs(delta),1e-30);
    float fp=2.0*(r-c.Q2)/safeDelta;
    float gp=2.0*c.a*(r-c.Q2)/(safeDelta*D);
    float angle=dir*f.y,cs=cos(angle),sn=sin(angle);
    vec3 pos=vec3(cs*X.x+sn*X.z,X.y,cs*X.z-sn*X.x);
    vec3 vel=vec3(cs*tangent.x+sn*tangent.z,tangent.y,cs*tangent.z-sn*tangent.x);
    vel+=dir*gp*dr*vec3(pos.z,0.0,-pos.x);
    X=vec4(pos,X.w+dir*f.x);
    tangent=vec4(vel,fma(dir*fp,dr,tangent.w));
}

struct KN_Sample {
    vec4 X,tangent,U;
    vec3 q,dq,centre;
    float radius,u;
    bool alive,valid;
};

// The centre radius is already known from the orbit. Recovering it again
// from x^2+z^2-a^2 is badly conditioned near the Kerr ring.
vec3 KN_CentreCov(KN_Orbit o,float u,float d,vec3 pos,out vec3 l,out float f) {
    float r=max(KN_Radius(o,u),1e-12),D=r*r+o.a*o.a;
    float rho=sqrt(D),h=sqrt(KN_H(o,u)),S=u*h,P=KN_P(o,r);
    l=vec3((d*r*pos.x-o.a*pos.z)/D,0.0,(d*r*pos.z+o.a*pos.x)/D);
    f=max((r-o.q2)/(r*r),0.0);
    float den=D*(P+d*S);
    float pr=(d*r*r*o.L*o.L-P*S)/den;
    return (pos/rho)*(pr*rho/r)+vec3(pos.z,0.0,-pos.x)*(o.L/D);
}

// Coframe B with B^T B=g_ij+U_i U_j, for Delta T=0.
// Positive sum-of-squares evaluation remains stable at large Lorentz factors.
mat3 KN_Coframe(vec3 l,float f,vec3 ucov) {
    // Two positive rank-one square-root updates, avoiding catastrophic
    // subtractions in a Cholesky factorization at high Lorentz factors.
    float ll=dot(l,l);
    float beta=f/(sqrt(1.0+f*ll)+1.0);
    mat3 B1=mat3(1.0)+beta*outerProduct(l,l);
    vec3 w=ucov-(beta/(1.0+beta*ll))*l*dot(l,ucov);
    mat3 B2=mat3(1.0)+outerProduct(w,w)/(sqrt(1.0+dot(w,w))+1.0);
    return B2*B1;
}

KN_Sample KN_Evaluate(FTP_Curve c,KN_Piece p,float s) {
    KN_Sample outp;
    KN_RayInChart(c,s,p.d,outp.X,outp.tangent);
    // Solve a LOCAL time difference. Do not recover a small displacement from
    // absolute primitives of order r0^(3/2), then reject their rounding error.
    vec2 time0=FTP_TwoSum(iBlackHoleTime,-p.anchorI.x);
    float target=time0.x+(time0.y+outp.X.w);
    float tmin=min(p.ta,p.tb),tmax=max(p.ta,p.tb);
    outp.alive=target>=tmin && target<=tmax;
    float a=p.ua,b=p.ub;
    bool increasing=p.tb>p.ta;
    // Geometric initial guess: a true hit's centre has nearly this cylindrical
    // radius. This avoids slow time-inversion convergence near the inner horizon.
    float rc2=fma(outp.X.x,outp.X.x,fma(outp.X.z,outp.X.z,-p.o.a*p.o.a));
    float rc=sqrt(max(rc2,0.0));
    float uc=sqrt(max((rc-p.o.rm)+p.o.innerDepth,0.0));
    float u=clamp(p.ua<0.0?-uc:uc,a,b);
    if (!outp.alive) u=abs(target-p.ta)<abs(target-p.tb)?a:b;
    vec2 phase=KN_PiecePhase(p,u);
    float dTdu;
    float phi=p.o.phi0+p.anchorI.y+phase.y;
    KN_Velocity(p.o,u,p.d,phi,outp.centre,outp.U,dTdu);
    float err=phase.x-target;
    float bestU=u,bestError=abs(err);
    float clockTol=max(5e-8,1e-7*max(abs(target),abs(phase.x)));
    if (outp.alive) {
        for (int it=0;it<KN_TIME_ITERS;++it) {
            // Local time error translated to a conservative coordinate displacement.
            if (abs(err)<=clockTol) break;
            if ((err<0.0)==increasing) a=u;else b=u;
            float trial=u-err/dTdu;
            float nextU=(trial>a && trial<b)?trial:0.5*(a+b);
            if(nextU==u)break;
            u=nextU;
            phase=KN_PiecePhase(p,u);
            phi=p.o.phi0+p.anchorI.y+phase.y;
            KN_Velocity(p.o,u,p.d,phi,outp.centre,outp.U,dTdu);
            err=phase.x-target;
            if(abs(err)<bestError){bestError=abs(err);bestU=u;}
        }
        if(u!=bestU){
            u=bestU;phase=KN_PiecePhase(p,u);
            phi=p.o.phi0+p.anchorI.y+phase.y;
            KN_Velocity(p.o,u,p.d,phi,outp.centre,outp.U,dTdu);
            err=phase.x-target;
        }
    }
    outp.u=u;outp.radius=KN_Radius(p.o,u);
    vec3 delta=outp.X.xyz-outp.centre;
    vec3 velocity=outp.alive?outp.U.xyz/outp.U.w:vec3(0.0);
    vec3 relative=outp.tangent.xyz-velocity*outp.tangent.w;
    if (KN_REST_SPHERE) {
        vec3 l;float f;
        vec3 ucov=KN_CentreCov(p.o,u,p.d,outp.centre,l,f);
        mat3 B=KN_Coframe(l,f,ucov);
        outp.q=B*delta;
        // Frame derivative is omitted only in the Newton predictor. Bracketing
        // and all residual evaluations use the full, position-dependent frame.
        outp.dq=B*relative;
    } else {outp.q=delta;outp.dq=relative;}
    outp.valid=!any(isnan(outp.q))&&!any(isinf(outp.q))
             &&!any(isnan(outp.dq))&&!any(isinf(outp.dq))
             &&KN_IsFinite(outp.U.w);
    // A failed time solve must not manufacture an opaque hit.
    // Use the SAME spatial accuracy criterion as the surface solver. The old
    // code stopped on a relative absolute-time tolerance, then invalidated that
    // same solution with a smaller fixed TIME cutoff (not a spatial cutoff).
    // At r~100 it could reject every endpoint although the centre was accurate.
    float speed=length(outp.U.xyz)/max(abs(outp.U.w),1e-20);
    float spatialError=abs(err)*speed;
    float spatialTol=max(5e-6,8e-7*max(length(outp.centre),length(outp.X.xyz)));
    if(outp.alive && spatialError>spatialTol)outp.valid=false;
    return outp;
}

float KN_Tol(KN_Sample p) {
    return max(5e-6,6e-7*max(length(p.centre),length(p.X.xyz)));
}

bool KN_Refine(FTP_Curve c,KN_Piece p,float l,float h,KN_Sample pl,KN_Sample ph,
               float guess,out float hitS,out KN_Sample hit) {
    float fl=dot(pl.q,pl.q)-KN_BALL_RADIUS*KN_BALL_RADIUS;
    float fh=dot(ph.q,ph.q)-KN_BALL_RADIUS*KN_BALL_RADIUS;
    if ((fl>0.0)==(fh>0.0)) return false;
    float s=clamp(guess,l,h);
    hit=pl;hitS=l;
    for (int i=0;i<KN_HIT_ROOT_ITERS;++i) {
        KN_Sample q=KN_Evaluate(c,p,s);
        if (!q.valid) return false;
        float f=dot(q.q,q.q)-KN_BALL_RADIUS*KN_BALL_RADIUS;
        if (abs(length(q.q)-KN_BALL_RADIUS)<=KN_Tol(q)) {hit=q;hitS=s;return q.alive;}
        if ((f>0.0)==(fl>0.0)) {l=s;fl=f;} else {h=s;fh=f;}
        float df=2.0*dot(q.q,q.dq);
        float trial=s-f/df,guard=0.02*(h-l);
        s=(trial>l+guard&&trial<h-guard)?trial:0.5*(l+h);
    }
    return false;
}

bool KN_FirstHit(FTP_Curve c,KN_Piece p,out float hitS,out KN_Sample hit) {
    if ((c.outgoing?-1.0:1.0)==p.d) {
        vec4 b0,b1,b2,b3;FTP_Bezier(c,0.0,1.0,b0,b1,b2,b3);
        float offset=iBlackHoleTime-p.anchorI.x;
        float lo=offset+min(min(b0.w,b1.w),min(b2.w,b3.w));
        float hi=offset+max(max(b0.w,b1.w),max(b2.w,b3.w));
        float pad=2e-6*max(1.0,max(abs(lo),abs(hi)));
        if(hi+pad<min(p.ta,p.tb)||lo-pad>max(p.ta,p.tb))return false;
    }
    float l=0.0,span=1.0;
    KN_Sample pl=KN_Evaluate(c,p,l);
    if (!pl.valid) return false;
    for (int it=0;it<KN_HIT_INTERVALS;++it) {
        float h=min(1.0,l+span);
        if (h<=l) break;
        KN_Sample ph=KN_Evaluate(c,p,h);
        KN_Sample pm=KN_Evaluate(c,p,0.5*(l+h));
        if (!ph.valid||!pm.valid) {span*=0.5;if(span<KN_MIN_SPAN)break;continue;}
        float tol=max(KN_Tol(pl),max(KN_Tol(pm),KN_Tol(ph)));
        float fl=length(pl.q)-KN_BALL_RADIUS;
        if (pl.alive&&abs(fl)<=tol) {hitS=l;hit=pl;return true;}
        // An actually sampled interior witness already brackets a surface.
        // Do not flatten the entire relative curve to micron tolerance first:
        // that wastes the budget at a near-horizon, rapidly changing frame.
        float fm0=length(pm.q)-KN_BALL_RADIUS;
        float fh0=length(ph.q)-KN_BALL_RADIUS;
        if ((fl>0.0)!=(fm0>0.0)) {
            float guess=mix(l,0.5*(l+h),clamp(fl/(fl-fm0),0.0,1.0));
            if(KN_Refine(c,p,l,0.5*(l+h),pl,pm,guess,hitS,hit))return true;
        }
        if ((fm0>0.0)!=(fh0>0.0)) {
            float guess=mix(0.5*(l+h),h,clamp(fm0/(fm0-fh0),0.0,1.0));
            if(KN_Refine(c,p,0.5*(l+h),h,pm,ph,guess,hitS,hit))return true;
        }
        vec3 b1=pl.q+(h-l)*pl.dq/3.0,b2=ph.q-(h-l)*ph.dq/3.0;
        float bend=0.75*max(length(b1-(2.0*pl.q+ph.q)/3.0),length(b2-(pl.q+2.0*ph.q)/3.0));
        vec3 predicted=(pl.q+3.0*b1+3.0*b2+ph.q)*0.125;
        float error=2.0*bend+8.0*length(pm.q-predicted);
        float closest;
        float distance=FTP_SegmentDistance(pl.q,ph.q,closest);
        bool outside=distance>KN_BALL_RADIUS+error+tol;
        bool inside=max(length(pl.q),length(ph.q))+error<KN_BALL_RADIUS-tol;
        if (!outside&&!inside) {
            if (error>2.0*tol&&span>KN_MIN_SPAN) {span*=0.5;continue;}
            float middle=mix(l,h,closest);
            KN_Sample pc=KN_Evaluate(c,p,middle);
            if (!pc.valid) {span*=0.5;continue;}
            float fm=length(pc.q)-KN_BALL_RADIUS,fh=length(ph.q)-KN_BALL_RADIUS;
            float halfChord=sqrt(max(0.0,KN_BALL_RADIUS*KN_BALL_RADIUS-distance*distance));
            float clen=max(length(ph.q-pl.q),1e-20);
            float entry=mix(l,h,clamp(closest-halfChord/clen,0.0,1.0));
            float exitS=mix(l,h,clamp(closest+halfChord/clen,0.0,1.0));
            bool found=false;
            if (fl>0.0&&fm<=0.0)found=KN_Refine(c,p,l,middle,pl,pc,entry,hitS,hit);
            else if(fl>0.0&&fh<=0.0)found=KN_Refine(c,p,l,h,pl,ph,entry,hitS,hit);
            else if(fl<0.0&&fm>=0.0)found=KN_Refine(c,p,l,middle,pl,pc,exitS,hitS,hit);
            else if(fl<0.0&&fh>=0.0)found=KN_Refine(c,p,l,h,pl,ph,exitS,hitS,hit);
            if(found)return true;
            if(pc.alive&&abs(fm)<=tol){hitS=middle;hit=pc;return true;}
            if(ph.alive&&abs(fh)<=tol){hitS=h;hit=ph;return true;}
            if(span>KN_MIN_SPAN&&error>0.25*tol){span*=0.5;continue;}
        }
        l=h;pl=ph;
        if(l>=1.0)break;
        span=min(2.0*span,1.0-l);
    }
    // Empirical curve / phase-fit checks and a bounded budget:
    // NOT a certified interval solver.
    return false;
}

bool KN_MakePiece(int id,float rlo,float rhi,float phaseSign,out KN_Piece p) {
    p.o=KN_orbits[id];
    float rFloor=p.o.rt>0.0?p.o.rt:min(FTP_END_RADIUS,max(1e-6,0.05*p.o.rm));
    rlo=max(rlo,rFloor);rhi=max(rhi,rlo);
    if (rhi<=rlo) return false;
    float ua=sqrt(max((rlo-p.o.rm)+p.o.innerDepth,0.0));
    float ub=sqrt(max((rhi-p.o.rm)+p.o.innerDepth,0.0));
    p.ua=phaseSign>0.0?ua:-ub;p.ub=phaseSign>0.0?ub:-ua;
    float mid=0.5*(p.ua+p.ub);
    p.d=phaseSign*(KN_P(p.o,KN_Radius(p.o,mid))>=0.0?1.0:-1.0);
    p.anchorU=abs(mid);p.phaseSign=phaseSign;
    // An exact query cache, not accumulated integration along a ray.
    float key=abs(mid);
    vec2 incoming;
    if(KN_cacheValid[id]&&KN_cachedU[id]==key)incoming=KN_cachedI[id];
    else incoming=KN_AbsolutePhase(p.o,key,phaseSign*p.d);
    KN_cacheValid[id]=true;KN_cachedU[id]=key;KN_cachedI[id]=incoming;
    p.anchorI=phaseSign>0.0?incoming:KN_ReturnConstant(id)-incoming;
    vec2 y0=KN_RegularDelta(p,p.ua),y1=KN_RegularDelta(p,p.ub);
    float du=p.ub-p.ua;
    vec2 d0=du*KN_Reg(p.o,abs(p.ua));
    vec2 dm=du*KN_Reg(p.o,p.anchorU);
    vec2 d1=du*KN_Reg(p.o,abs(p.ub));
    // Quintic Hermite primitive: endpoint/midpoint values and derivatives.
    // Poles are NEVER fitted; their exact log differences remain outside it.
    vec2 slope=y1-y0;
    vec2 a0=d0-slope,am=dm-slope,a1=d1-slope,ym=-0.5*(y0+y1);
    p.q0=y0;p.q1=d0;
    p.q2=-6.0*a0-a1-8.0*am+16.0*ym;
    p.q3=13.0*a0+5.0*a1+32.0*am-32.0*ym;
    p.q4=-12.0*a0-8.0*a1-40.0*am+16.0*ym;
    p.q5=4.0*a0+4.0*a1+16.0*am;
    vec2 err=max(abs(KN_PhasePolynomial(p,0.25)-KN_RegularDelta(p,mix(p.ua,p.ub,0.25))),
                 abs(KN_PhasePolynomial(p,0.75)-KN_RegularDelta(p,mix(p.ua,p.ub,0.75))));
    float rho=sqrt(rhi*rhi+p.o.a*p.o.a);
    p.fast=max(err.x,rho*err.y)<max(1e-6,1e-7*rho);
    p.phaseA=y0+KN_JDifference(p.o,p.ua,mid,p.d);
    p.phaseB=y1+KN_JDifference(p.o,p.ub,mid,p.d);
    p.ta=p.phaseA.x;p.tb=p.phaseB.x;
    return KN_IsFinite(p.ta)&&KN_IsFinite(p.tb)&&abs(p.tb-p.ta)>1e-12;
}

// In the weak exterior use analytic ENVELOPES before any orbit quadrature.
// This is a local object broad phase, NOT a change to horizon/shadow culling.
// For r >= 2A, R >= r^3(1-A/rmin) and R <= r^3(1+k^2/rmin^2).
// These inequalities bound the absolute azimuth derivative and dt/dr.
bool KN_OuterBroadMiss(FTP_Curve c,vec4 b0,vec4 b1,vec4 b2,vec4 b3,
                       KN_Orbit o,float rlo,float rhi,float phaseSign,vec2 reflection) {
    float launch=length(FTP_INITIAL_POS),rr=min(rlo,launch);
    float limit=max(4.0,max(2.0*o.A,max(abs(o.k),sqrt(2.0*abs(o.a*o.k)))));
    if(rr<limit)return false;
    float inv=1.0/rr,ab=abs(o.a*o.k)*inv*inv;
    float smin=sqrt(max(1.0-o.A*inv,0.01));
    float smax=sqrt(1.0+o.k*o.k*inv*inv);
    float jmax=(1.0+o.k*o.k*inv*inv)/(1.0-ab);
    float jmin=1.0/(1.0+ab+smax*sqrt(inv));
    float coefficient=(abs(o.a)*jmax+abs(o.k))/smin;
    float angle=2.0*coefficient*max(abs(inversesqrt(rlo)-inversesqrt(launch)),
                                  abs(inversesqrt(rhi)-inversesqrt(launch)))
               +abs(o.a)*max(abs(1.0/rlo-1.0/launch),abs(1.0/rhi-1.0/launch));
    // Native Outgoing angle differs by G(r), with G(infinity)=0 and
    // |G(r)| <= |a|/(r-r+)^2 in this exterior region.
    bool otherChart=c.outgoing!=(phaseSign<0.0);
    if(otherChart)angle+=abs(o.a)/((rlo-o.rp)*(rlo-o.rp));
    angle+=2e-5;
    if(angle<1.40) {
        vec2 axis=vec2(sin(o.phi0+reflection.y),cos(o.phi0+reflection.y));
        vec2 side=vec2(axis.y,-axis.x);
        float slope=tan(angle),pad=KN_BALL_RADIUS*(1.0+slope)+2e-5*rhi;
        vec2 n=side-slope*axis;
        float low=min(min(dot(n,b0.xz),dot(n,b1.xz)),min(dot(n,b2.xz),dot(n,b3.xz)));
        if(low>pad)return true;
        n=-side-slope*axis;
        low=min(min(dot(n,b0.xz),dot(n,b1.xz)),min(dot(n,b2.xz),dot(n,b3.xz)));
        if(low>pad)return true;
        float hi=max(max(dot(axis,b0.xz),dot(axis,b1.xz)),max(dot(axis,b2.xz),dot(axis,b3.xz)));
        if(hi< -KN_BALL_RADIUS)return true;
    }
    float cmn=max(0.0,jmin-ab)/smax;
    float cmx=((1.0+o.a*o.a*inv*inv)*jmax+ab)/smin;
    vec2 radii=vec2(rlo,rhi);
    vec2 dr=vec2(launch)-radii;
    vec2 integ=(2.0/3.0)*(vec2(launch*sqrt(launch))-radii*sqrt(radii));
    vec2 lower=min(dr+cmn*integ,dr+cmx*integ);
    vec2 upper=max(dr+cmn*integ,dr+cmx*integ);
    float tlo=min(lower.x,lower.y),thi=max(upper.x,upper.y);
    if(phaseSign<0.0){float oldlo=tlo;tlo=reflection.x-thi;thi=reflection.x-oldlo;}
    float qlo=min(min(b0.w,b1.w),min(b2.w,b3.w));
    float qhi=max(max(b0.w,b1.w),max(b2.w,b3.w));
    if(otherChart){
        // For a hit, |y|<=R, and r<=sqrt(rho^2+y^2).
        float rupper=sqrt(rhi*rhi+o.a*o.a+KN_BALL_RADIUS*KN_BALL_RADIUS);
        float flo=2.0*KN_HorizonPrimitive(rlo,o.a,o.q2).x;
        float fhi=2.0*KN_HorizonPrimitive(rupper,o.a,o.q2).x;
        qlo+=phaseSign>0.0?flo:-fhi;
        qhi+=phaseSign>0.0?fhi:-flo;
    }
    qlo+=iBlackHoleTime;qhi+=iBlackHoleTime;
    float pad=8e-6*max(1.0,max(max(abs(qlo),abs(qhi)),max(abs(tlo),abs(thi))));
    return qhi+pad<tlo || qlo-pad>thi;
}

vec4 KN_Draw(FTP_Curve c,vec4 BaseColor,float dlambda) {
    vec4 b0,b1,b2,b3;
    FTP_Bezier(c,0.0,1.0,b0,b1,b2,b3);
    float ymin=min(min(b0.y,b1.y),min(b2.y,b3.y));
    float ymax=max(max(b0.y,b1.y),max(b2.y,b3.y));
    if(ymin>KN_BALL_RADIUS||ymax< -KN_BALL_RADIUS)return BaseColor;
    // This bound is invariant under the In/Out azimuthal coordinate rotation.
    float unused;
    vec3 q0=vec3(b0.x,0.0,b0.z),q1=vec3(b1.x,0.0,b1.z);
    vec3 q2=vec3(b2.x,0.0,b2.z),q3=vec3(b3.x,0.0,b3.z);
    float bend=0.75*max(length(q1-(2.0*q0+q3)/3.0),length(q2-(q0+2.0*q3)/3.0));
    float boundPad=KN_BALL_RADIUS+max(2e-5,8e-7*max(length(q0),length(q3)));
    float rholo=max(0.0,FTP_SegmentDistance(q0,q3,unused)-bend-boundPad);
    float rhohi=max(max(length(q0),length(q1)),max(length(q2),length(q3)))+boundPad;
    if(rhohi<abs(c.a))return BaseColor;
    float rlo=sqrt(max(0.0,rholo*rholo-c.a*c.a));
    float rhi=sqrt(max(0.0,rhohi*rhohi-c.a*c.a));
    KN_Init(c.a,c.Q2);
    float best=2.0;int bestID=-1;KN_Sample bestHit;float bestD=1.0;
    for(int id=0;id<3;++id) {
        KN_Orbit o=KN_orbits[id];
        if(!o.enabled||rhi<o.rt)continue;
        float turnSplit=sqrt(max(0.0,o.a*o.k));
        bool split=turnSplit>max(rlo,o.rt)&&turnSplit<rhi;
        for(int branch=0;branch<2;++branch) {
            if(branch==1&&(!KN_SHOW_RETURN||o.rt<=0.0))continue; // ring is not a bounce
            float sg=branch==0?1.0:-1.0;
            vec2 reflection=branch==0?vec2(0.0):KN_ReturnConstant(id);
            if(KN_OuterBroadMiss(c,b0,b1,b2,b3,o,rlo,rhi,sg,reflection))continue;
            for(int part=0;part<2;++part) {
                if(part==1&&!split)break;
                float a=part==0?rlo:turnSplit;
                float b=(part==0&&split)?turnSplit:rhi;
                KN_Piece p;
                if(!KN_MakePiece(id,a,b,sg,p))continue;
                float s;KN_Sample hit;
                if(KN_FirstHit(c,p,s,hit)&&s<best) {
                    if(iWhitehole==0 && hit.tangent.w*sign(dlambda)*sign(hit.U.w)<0.0)continue;
                    best=s;bestID=id;bestHit=hit;bestD=p.d;
                }
            }
        }
    }
    if(bestID<0)return BaseColor;
    vec3 n=normalize(bestHit.q);
    float px=(abs(n.x)+abs(n.y)<1e-12)?1e-12:n.x;
    float checker=mod(floor(atan(n.y,px)*8.0)+floor(asin(clamp(n.z,-1.0,1.0))*8.0),2.0);
    // Different base hues identify L=0 / numeric-L-below / numeric-L-above.
    vec3 tint=bestID==0?vec3(0.90,0.90,0.95):(bestID==1?vec3(0.12,0.80,1.0):vec3(1.0,0.35,0.08));
    vec3 color=tint*(0.40+0.60*(step(0.0,n)*0.8+0.2))*(checker>0.5?1.0:0.12);
    KerrGeometry gh;
    ComputeGeometryScalars(bestHit.X.xyz,c.a,c.Q2,1.0,1.0,bestD<0.0,gh);
    // While Shift=1 only the energy SIGN is required. In a temporal KS chart,
    // future/past orientation gives that sign without subtracting boosted terms.
    float energy=(1.0+gh.f>0.0)
        ?bestHit.tangent.w*sign(dlambda)*sign(bestHit.U.w)
        :-dot(LowerIndex(bestHit.tangent,gh),bestHit.U)*sign(dlambda);
    if(energy * CameraObserverEnergy < 0.0) {
        if(iWhitehole==0)return BaseColor;
        color=vec3(max(max(color.r,color.g),color.b)+min(min(color.r,color.g),color.b))-color;
    }
    // Opaque surface: deliberately independent of coordinate step length.
    vec3 composed = BaseColor.rgb + color * MaterialTransmission;
    MaterialTransmission = 0.0;
    return vec4(composed, 1.0);
}

vec4 DrawFallingTestParticle(vec4 BaseColor,vec4 RayPos,vec4 LastRayPos,
                             vec4 P_cov,vec4 LastP_cov,float PhysicalSpinA,
                             float PhysicalQ2,bool isoutgoing,float EndStepSign,float dlambda) {
    if(PhysicalSpinA==0.0&&PhysicalQ2==0.0)
        return FTP_DrawSchwarzschild(BaseColor,RayPos,LastRayPos,P_cov,LastP_cov,
                                    PhysicalSpinA,PhysicalQ2,isoutgoing,EndStepSign,dlambda);
    if(MaterialIsOpaque()||abs(dlambda)<1e-30||EndStepSign<=0.0)return BaseColor;
    KerrGeometry g0,g1;
    ComputeGeometryScalars(LastRayPos.xyz,PhysicalSpinA,PhysicalQ2,1.0,EndStepSign,isoutgoing,g0);
    ComputeGeometryScalars(RayPos.xyz,PhysicalSpinA,PhysicalQ2,1.0,EndStepSign,isoutgoing,g1);
    vec4 T0=dlambda*RaiseIndex(LastP_cov,g0),T1=dlambda*RaiseIndex(P_cov,g1);
    vec4 delta=RayPos-LastRayPos;
    FTP_Curve c;
    c.c0=LastRayPos;c.c1=T0;c.c2=3.0*delta-2.0*T0-T1;c.c3=T0+T1-2.0*delta;
    c.a=PhysicalSpinA;c.Q2=PhysicalQ2;c.signR=EndStepSign;c.outgoing=isoutgoing;
    return KN_Draw(c,BaseColor,dlambda);
}

// =============================================================================
// SECTION7: KN阴影计算
// =============================================================================

bool IsAccretionDiskVisible(float InterR, float OuterR, float Thin, float Hopper, float Bright, float Dark)
{
    if(iUseImageDisk==0){
    if (InterR >= OuterR) return false;
    if (Thin <= 0.0 && Hopper == 0.0) return false;
    if (Bright <= 0.0 && Dark < 0.0) return false;
    }else{
    if (InterR >= OuterR) return false;
    if (Bright <= 0.0 && Dark < 0.0) return false;
    }
    return true;
}

bool IsJetVisible(float AccretionRate, float JetBright)
{
    return JetIsVisible();
}

// 求解极轴视角的临界半径 (三次方程最大实根)
// x^3 + Px + K = 0, x = r - M
float SolveCubicMaxReal(float P, float K) {
    if (P >= 0.0) return 0.0; // 理论上黑洞情形P均为负
    float sqrt_term = sqrt(-P / 3.0);
    // 限制 acos 输入在 [-1, 1] 防止 NaN
    float val = (3.0 * K) / (2.0 * P) * sqrt(-3.0 / P);
    float acos_term = acos(clamp(val, -1.0, 1.0));
    return 2.0 * sqrt_term * cos(acos_term / 3.0);
}

// 有视界时，赤道顺行/逆行临界光子轨道。
float EquatorialPhotonRadius(float M, float Q2, float a, bool Retrograde) {
    float Discriminant = M * M - (a * a + Q2);
    if (Discriminant == 0.0) return Retrograde ? 2.0 * (M + a) : max(M, 2.0 * (M - a));
    float LowerR = M + sqrt(max(0.0, Discriminant));
    float UpperR = 0.5 * (3.0 * M + sqrt(max(0.0, 9.0 * M * M - 8.0 * Q2)));
    if (a == 0.0) return UpperR;
    if (Retrograde) UpperR += 2.0 * a;
    float SpinTerm = Retrograde ? -a : a;
    float r = UpperR;
    // 将牛顿迭代限制在外视界之外，负 Q2 时也不会落到另一支根。
    for (int i = 0; i < 12; ++i) {
        float u = sqrt(max(M * r - Q2, 1e-20));
        float f = r * r - 3.0 * M * r + 2.0 * Q2 + 2.0 * SpinTerm * u;
        if (f > 0.0) UpperR = r; else LowerR = r;
        float df = 2.0 * r - 3.0 * M + SpinTerm * M / u;
        if (abs(f) < 1e-7 * (r * r + M * M + abs(Q2))) break;
        float TrialR = r - f / df;
        r = (TrialR > LowerR && TrialR < UpperR) ? TrialR : 0.5 * (LowerR + UpperR);
    }
    return r;
}

// 求解赤道视角光子球参数 u (四次方程)
float SolveQuarticU(float M, float Q2, float a, float sign_term, bool is_max_root) {
    if (Q2 < 0.0 && is_max_root) {
        float r = EquatorialPhotonRadius(M, Q2, a, sign_term > 0.0);
        return sqrt(max(0.0, M * r - Q2));
    }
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
    for(int i=0; i<8; i++) {
        float u2 = u * u;
        float u3 = u2 * u;
        
        float f  = u2 * u2 + c2 * u2 + c1 * u + c0;
        float df = 4.0 * u3 + 2.0 * c2 * u + c1;
        
        if (abs(df) < 1e-6) break;
        u = u - f / df;
    }
    return abs(u); 
}

// 将静态观测者的正弦值转换为落体观测者
float GetDropFrameAngle(float SinThetaStat, float CosThetaStat, float r, float M, float Q2, float a, int ObserverMode) {
    // 静态观者 (ObserverMode == 0)
    if (ObserverMode == 0) {
        return atan(SinThetaStat, CosThetaStat);
    }
    
    // 落体观者 (ObserverMode == 1)
    float a2 = a * a;
    float r2 = r * r;
    float MassChargeTerm = 2.0 * M * r - Q2;
    
    float numerator_v = MassChargeTerm * (r2 + a2);
    float denominator_v = r2 * (r2 + a2) + a2 * MassChargeTerm;
    
    float v_sq = numerator_v / max(1e-9, denominator_v);
    v_sq = (1.0+0.05*a)*min(0.9999, max(0.0, v_sq)); //略微加速、增强收缩，作为冗余
    float v = sqrt(v_sq);
    
    // 应用相对论光行差
    // sin(θ') = sin(θ) * sqrt(1-v^2) / (1 + v*cos(θ))
    // cos(θ') = (cos(θ) + v) / (1 + v*cos(θ))
    
    float denom = 1.0 + v * CosThetaStat;
    float sin_fall = SinThetaStat * sqrt(max(0.0, 1.0 - v_sq));
    float cos_fall = CosThetaStat + v;
    
    return atan(sin_fall, cos_fall);
}

// 计算 R-N (a=0) 黑洞的阴影半张角 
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


// =============================================================================
// SECTION8: main
// =============================================================================

#include "SingleDisplayResult.glsl"



// 旧演示的相机、屏幕偏振及初态检查；不在传播入口解释相机模式。


// 输入为物体 KS 图内的事件和协变四动量，保留动量尺度与接收能量。
// 偏振常数、采样相位及延拓分支属于光线；此处不读取像素、镜头或相机模式。
SingleTraceResult TraceBlackHoleRay(BlackHoleRay ray)
{
    MaterialTransmission = 1.0 - clamp(ray.AccumColor.a, 0.0, 1.0);
    RayObservation rayObservation = ray.Observation;
    TransportObservation = ray.Observation;
    CameraObserverEnergy = ray.Observation.Energy;


#if !NPGS_BH_LEGACY_MATERIALS
    InitializeAccretionPhysics();
#if DISK_SELF_ILLUMINATION == 1
    diskIlluminationHue = DiskIlluminationSourceHue();
#endif
#if USE_DISK_RADIAL_KINEMATICS == 1
    InitializeDiskDynamics();
#endif

#endif

    // 吸积盘相关参量
    float iSpinclamp = clamp(iSpin, -0.99, 0.99);
    float a2 = iSpinclamp * iSpinclamp;
    float abs_a = abs(iSpinclamp);
    float common_term = pow(1.0 - a2, 1.0/3.0);
    float Z1 = 1.0 + common_term * (pow(1.0 + abs_a, 1.0/3.0) + pow(1.0 - abs_a, 1.0/3.0));
    float Z2 = sqrt(3.0 * a2 + Z1 * Z1);
    float root_term = sqrt(max(0.0, (3.0 - Z1) * (3.0 + Z1 + 2.0 * Z2))); 
    float Rms_M = 3.0 + Z2 - (sign(iSpinclamp) * root_term); 
    float RmsRatio = Rms_M / 2.0; 
    float AccretionEffective = sqrt(max(0.001, 1.0 - (2.0 / 3.0) / Rms_M));

    const float kPhysicsFactor = 1.52491e30; 
    float DiskArgument = ThermalDiskArgument(iBlackHoleMassSol, iSpin, iMu, iAccretionRate);
    float PeakTemperature = pow(DiskArgument * 0.05665278, 0.25);

    // 自旋/电荷 量纲化
    float PhysicalSpinA = iSpin * CONST_M;  
    float PhysicalQ2     = iQ2 * CONST_M * CONST_M; 
    
    // 视界位置
    float HorizonDiscrim = 0.25 - (PhysicalSpinA * PhysicalSpinA + PhysicalQ2);
    vec2 HorizonRadii = KerrHorizonRadii(PhysicalSpinA, PhysicalQ2);
    float EventHorizonR = HorizonRadii.x;
    float InnerHorizonR = HorizonRadii.y;
    bool  bIsNakedSingularity = HorizonDiscrim < 0.0;

    // 包围球
    float RaymarchingBoundary = max(max(iOuterRadiusRs + 1.0, 501.0),iSpin*2.0);
    if (JetIsVisible())
        RaymarchingBoundary = max(RaymarchingBoundary, length(vec2(JET_LENGTH_RS, JetEnvelopeRadius())) + 1.0);
    if (ray.BoundaryRadius > 0.0) RaymarchingBoundary = ray.BoundaryRadius;
    float FadeBoundary = ray.FadeRadius > 0.0 ? ray.FadeRadius : RaymarchingBoundary;
    float BackgroundShiftMax = 2.0;
    float ShiftMax = 1.0; //吸积盘亮度最大值
    SingleTraceResult res = MakeSingleTraceResult(ray);
    res.EscapeDir = vec3(0.0);
    res.FreqShift = 0.0;
    res.Status = 0.0;
    res.AccumColor = vec4(0.0);
    float CurrentUniverseSign = ray.Side;
    vec4 Result = ray.AccumColor;
    bool bShouldContinueMarchRay = ray.Active;
    bool bWaitCalBack = ray.Sky;
    vec4 X = ray.Event;
    vec4 P_cov = ray.Covector;
    vec3 RayDir = ray.FallbackDirection;
    bool isoutgoing = ray.Outgoing;
    vec2 WP_CamX = ray.PolarizationX;
    vec2 WP_CamY = ray.PolarizationY;
    float TerminationR = ray.TerminationRadius;
    bool HasTerminationR = ray.HasTerminationRadius;
    bool bDeferredShadowCulling = ray.DeferredCapture;
    float DistanceToBlackHole = length(X.xyz);
    float CameraStartR = KerrSchildRadius(X.xyz, PhysicalSpinA, CurrentUniverseSign);
    // 纯光线入口也从入射事件选择视界；遮罩提升的半径仍由调用者显式传入。
    if (!HasTerminationR && HorizonDiscrim >= 0.0 && ray.Extension == 0)
    {
        if (CameraStartR > EventHorizonR) TerminationR = EventHorizonR;
        else if (CameraStartR > InnerHorizonR) TerminationR = InnerHorizonR;
        HasTerminationR = CameraStartR > InnerHorizonR;
    }
    float E_conserved = -P_cov.w;
    float GravityFade = CubicInterpolate(max(min(1.0 - (length(X.xyz) - 100.0) / (FadeBoundary - 100.0), 1.0), 0.0));
    vec2 StokesQU = vec2(0.0);
    float ProgradePhotonRadius = bIsNakedSingularity ? 0.0 :
        EquatorialPhotonRadius(CONST_M, PhysicalQ2, abs(PhysicalSpinA), false);
    float Extremality = 4.0 * HorizonDiscrim;
    float MaxStep=150.0+300.0/(1.0+1000.0*Extremality*Extremality);
    if(ray.Extension==1) MaxStep=1145;
    if(bIsNakedSingularity) MaxStep=450;//150.0+300.0/(1.0+10.0*(1.0-iSpin*iSpin-iQ*iQ)*(1.0-iSpin*iSpin-iQ*iQ));
    else if (CameraStartR < InnerHorizonR) MaxStep = max(MaxStep, 450.0); // 内部观者的光可绕过奇环后再逃逸。

    // -------------------------------------------------------------------------
    // 主循环
    // -------------------------------------------------------------------------
    int Count = 0;
    float lastR = 0.0;
    bool bIntoOutHorizon = false;
    bool bIntoInHorizon = false;
    bool bEscapeOutHorizon = false;
    bool bEscapeInHorizon = false;
    int universeoffset=0;
    if(ray.Extension == 1 && !bIsNakedSingularity && CameraStartR <InnerHorizonR) universeoffset++;
    float LastDr = 0.0;           
    int RadialTurningCounts = 0;  
    float RayMarchPhase = ray.DiskPhase;
    float JetMarchPhase = ray.JetPhase; 
    float ThetaInShell=0;
    bool shiftinout=false;
    bool fromwhitehole=false;
    vec4 ExitStart = X;
    vec4 ExitStartCovector = P_cov;
    bool ExitStartOutgoing = isoutgoing;
#ifdef NPGS_BH_WORLD_RAY
    vec4 ExitStartTurn = WorldPathTurn;
#endif
    vec4 LastX_ingoing;
    vec4 X_ingoing = X;
    vec4 P_cov_ingoing = P_cov;
    vec4 LastP_cov_ingoing = P_cov_ingoing; // [新增] 用于保存上一步的局域四动量
    if(P_cov== vec4(0.0,0.0,0.0,-1.0))	{
        P_cov_ingoing.xyz = -RayDir;
    }
    else{
        if (isoutgoing) {
            transformKerrSchild_YSpin(X_ingoing, CurrentUniverseSign, P_cov_ingoing, CONST_M, PhysicalSpinA, PhysicalQ2, isoutgoing);
        }
        LastX_ingoing = X_ingoing;
        LastP_cov_ingoing = P_cov_ingoing; // [新增] 初始化 LastP_cov
    }
    // ----------------------------------------
    KerrGeometry geo;
    ComputeGeometryScalars(X.xyz, PhysicalSpinA, PhysicalQ2, GravityFade, CurrentUniverseSign, isoutgoing, geo);
    if (ray.Debug == 2)
    {
        res.CurrentSign = CurrentUniverseSign;
        res.Status = 3.0;
        vec3 diagnostic = SingleMomentumDiagnostic(P_cov, RaiseIndex(P_cov, geo), rayObservation.Energy);
        res.AccumColor = vec4(NPGS_BH_OVERLAY_SCALE * diagnostic, 1.0);
        return res;
    }
    State InitialState; InitialState.X = X; InitialState.P = P_cov;
    State k1 = GetDerivativesAnalytic(InitialState, PhysicalSpinA, PhysicalQ2, GravityFade, isoutgoing, geo);
#ifdef NPGS_BH_WORLD_RAY
    float EntryRayAngle = atan(length(cross(X.xyz, k1.X.xyz)), -dot(X.xyz, k1.X.xyz));
#endif
    float NextStep = 0.1 * length(vec2(length(X.xz) - abs(PhysicalSpinA), X.y)) / max(length(k1.X) * iQuality, 1e-9);
    float IntegrationTolerance = max(6.4e-4 / pow(max(iQuality, 1.0), 4.0), 1.28e-6);//这里我有疑问rk4单步误差不是步长五次方而不是四次方吗？解释一下怎么回事
    while (bShouldContinueMarchRay)
    {
        DistanceToBlackHole = length(X.xyz);
        // 运动域的入射根落在边界上，换系舍入不能把向内的首步误判成逸出。
        bool enteringBoundary = Count == 0 && dot(X.xyz, k1.X.xyz) > 0.0;
        if (DistanceToBlackHole > RaymarchingBoundary && !enteringBoundary)
        { 
            bShouldContinueMarchRay = false; 
            bWaitCalBack = true; 
            break;  //离开足够远
        }
        
        if (HasTerminationR && geo.r < TerminationR && !bIsNakedSingularity && ray.Extension==0)
        { 
            bShouldContinueMarchRay = false;
            bWaitCalBack = false;
            if(ray.Debug==1) Result += vec4(NPGS_BH_OVERLAY_SCALE * vec3(0.0, 0.3, 0.3), 0.0);
            break;  //视界判定情况1，直接进入视界判定区
        }

        if (Count >int(float( MaxStep)*iQuality*(1.0+0.3*iQuality))) 
        { 
            res.Failure = BH_EXHAUSTED;
            bShouldContinueMarchRay = false; 
            bWaitCalBack = false;
            if(bIsNakedSingularity&&RadialTurningCounts <= 2) bWaitCalBack = true;
            if(ray.Debug==1) Result += vec4(NPGS_BH_OVERLAY_SCALE * vec3(0.0, 0.3, 0.0), 0.0);
            break; //耗尽步数
        }

        State s0; s0.X = X; s0.P = P_cov;

        float CurrentDr = dot(geo.grad_r, k1.X.xyz);
        shiftinout = false;

        if (Count > 0 && CurrentDr * LastDr < 0.0) RadialTurningCounts++;
        if (Count==0) lastR = geo.r;

        //if ((ray.Extension == 1|| (CameraStartR>(EventHorizonR+0.1)&& ray.Grid==0)|| bIsNakedSingularity||iMu>2.0)&&(geo.r>0.3*InnerHorizonR || bIsNakedSingularity))
        {
            vec4 P_contra = RaiseIndex(P_cov, geo);
            float current_Sum = dot(abs(P_contra), vec4(1.0));
            // 试探换系
            vec4 test_X = X;
            vec4 test_P = P_cov;
            transformKerrSchild_YSpin(test_X, CurrentUniverseSign, test_P, CONST_M, PhysicalSpinA, PhysicalQ2, isoutgoing);
            
            KerrGeometry test_geo;
            ComputeGeometryScalars(test_X.xyz, PhysicalSpinA, PhysicalQ2, GravityFade, CurrentUniverseSign, !isoutgoing, test_geo);
            
            vec4 test_P_contra = RaiseIndex(test_P, test_geo);
            float test_Sum = dot(abs(test_P_contra), vec4(1.0));
            
            if (current_Sum > 2.0 * test_Sum) 
            {
                X = test_X;
                P_cov = test_P;
                isoutgoing = !isoutgoing;
                geo = test_geo;
                s0.X = X; 
                s0.P = P_cov;
                k1 = GetDerivativesAnalytic(s0, PhysicalSpinA, PhysicalQ2, GravityFade, isoutgoing, geo);
                CurrentDr = dot(geo.grad_r, k1.X.xyz);
                shiftinout = true;
            
            
                //Result+=vec4(0.0,0.2,0.0,0.5)*(MaterialTransmission);
            }
        }
        LastDr = CurrentDr;

        if(geo.r < InnerHorizonR && lastR > InnerHorizonR) bEscapeInHorizon = true;    //检测穿进(追踪方向)内视界   
        if(geo.r < EventHorizonR && lastR > EventHorizonR) bEscapeOutHorizon = true;   //检测穿进(追踪方向)外视界   

        if(ray.Extension == 1 && !bIsNakedSingularity && geo.r < InnerHorizonR && lastR > InnerHorizonR) universeoffset++;    

        if (RadialTurningCounts > 2 )//靠近最大延拓黑洞时，能从月牙形阴影看到上上及更上宇宙的内容，但是这里暂时拦下
        {
            bShouldContinueMarchRay = false; bWaitCalBack = false;
            if(ray.Debug==1) Result += vec4(NPGS_BH_OVERLAY_SCALE * vec3(0.3, 0.0, 0.3), 1.0);
            break;//识别剔除束缚态光子轨道
        }

        

        if(ray.Grid==0 && ray.Extension==0)
        {
            if(geo.r > InnerHorizonR && lastR < InnerHorizonR) bIntoInHorizon = true;   //检测穿出(追踪方向)内视界    
            if(geo.r > EventHorizonR && lastR < EventHorizonR) bIntoOutHorizon = true;  //检测穿出(追踪方向)外视界    

            if ((CurrentUniverseSign > 0.0 || InnerHorizonR < 0.0) && !bIsNakedSingularity && ray.Extension==0)
            {
                float SafetyGap = 0.001;
                float ToHorizonGap = 0.2;
                float PhotonShellLimit = ProgradePhotonRadius - SafetyGap; 
                float preCeiling = min(CameraStartR - SafetyGap, TerminationR + ToHorizonGap);
                if(bIntoInHorizon)  { preCeiling = InnerHorizonR + ToHorizonGap; } //处理 射线从相机出发 -> 向外运动 -> 调头 -> 向内运动 -> 撞击内视界 的光
                if(bIntoOutHorizon) { preCeiling = EventHorizonR + ToHorizonGap; } //处理 射线从相机出发 -> 向外运动 -> 调头 -> 向内运动 -> 撞击外视界 的光
                
                float PruningCeiling = min(iInterRadiusRs, preCeiling);
                PruningCeiling = min(PruningCeiling, PhotonShellLimit); 
                if(iDensestarsurfaceR!=0.0) PruningCeiling = min(PruningCeiling, iDensestarsurfaceR); 
                
            
                if (geo.r < PruningCeiling)
                {
                    float DrDlambda = dot(geo.grad_r, k1.X.xyz);
                    if (DrDlambda > 1e-4 * abs(rayObservation.Energy)) 
                    {
                        bShouldContinueMarchRay = false;
                        bWaitCalBack = false;
                        if(ray.Debug==1) Result += vec4(NPGS_BH_OVERLAY_SCALE * vec3(0.0, 0., 0.3), 0.0);
                        break;  //视界判定情况2，对凝结在视界前的光提前剔除
                    }
                }
            }
        }

        // 几何与力给出试探步上限，局部误差处理正负电荷及小内视界。
        float rho = length(X.xz);
        float DistRing = sqrt(X.y * X.y + pow(rho - abs(PhysicalSpinA), 2.0));
        float Vel_Mag = length(k1.X); 
        float Force_Mag = length(k1.P);
        float Mom_Mag = length(P_cov);
        
        float StepGeo =  DistRing / (Vel_Mag + 1e-9);
        float StepForce = Mom_Mag / (Force_Mag + 1e-15);
        
        float dLambda = min(0.5 * min(StepGeo, StepForce), NextStep * iQuality);
        dLambda = max(dLambda, 1e-7); 

        vec4 LastX = X;
        vec4 LastP_cov=P_cov;
        if (ray.BoundaryRadius > 0.0)
        {
            ExitStart = X;
            ExitStartCovector = P_cov;
            ExitStartOutgoing = isoutgoing;
#ifdef NPGS_BH_WORLD_RAY
            ExitStartTurn = WorldPathTurn;
#endif
        }
        LastX_ingoing = X_ingoing;
        LastP_cov_ingoing = P_cov_ingoing; // [新增] 缓存步进前的协变四动量
        // --------------------------------------------------

        GravityFade = CubicInterpolate(max(min(1.0 - ( DistanceToBlackHole - 100.0) / (FadeBoundary - 100.0), 1.0), 0.0));
        
        vec4 P_contra_step = RaiseIndex(P_cov, geo);
        float Pdangerous=10000.0*max(1.0,pow(0.5/max(abs(iSpin),1e-6),3.0));
        if (ray.Extension == 0 && !bIsNakedSingularity && (CurrentUniverseSign > 0.0 || InnerHorizonR < 0.0)
            && P_contra_step.w > Pdangerous * iQuality * abs(rayObservation.Energy))
        { 
            bShouldContinueMarchRay = false; 
            bWaitCalBack = false;
            if(ray.Debug==1) Result += vec4(NPGS_BH_OVERLAY_SCALE * vec3(0.3, 0.3, 0.2), 0.0);
            break; //视界判定情况3，凝结在视界
        }

        KerrGeometry finalGeo;
        StepGeodesicAdaptive(X, P_cov, E_conserved, -dLambda / iQuality, NextStep, PhysicalSpinA, PhysicalQ2, GravityFade, CurrentUniverseSign, isoutgoing, DistRing, IntegrationTolerance, k1, finalGeo);
        DensePath.Active = iDensestarsurfaceR != 0.0
            && (bIsNakedSingularity || iDensestarsurfaceR > EventHorizonR)
            && int(33 + iInWhichUniverse - universeoffset) % 3 == 0;
        bool surfaceHit = false;
        DensePath.Hit = false;
        if (DensePath.Active)
        {
            surfaceHit = PrepareDenseSurfacePath(LastX, X, LastP_cov, P_cov,
                -dLambda / iQuality, PhysicalSpinA, PhysicalQ2, CurrentUniverseSign, isoutgoing);
            DensePath.Hit = surfaceHit;
            if (surfaceHit)
            {
                X = DensePathPoint(DensePath.Limit);
                P_cov = mix(LastP_cov, P_cov, DensePath.Limit);
                dLambda *= DensePath.Limit;
                ComputeGeometryScalars(X.xyz, PhysicalSpinA, PhysicalQ2, GravityFade,
                    CurrentUniverseSign, isoutgoing, finalGeo);
            }
        }
        float deltar = geo.r - lastR;


        // 大概在这里分界，上面的内容基本上对 inout 不敏感，比如半径。

        // 将步进结果转换为统一的 Ingoing 系供后续渲染

        //获取当前步在 Ingoing 系下的状态
        X_ingoing = X;
        P_cov_ingoing = P_cov;
        if (isoutgoing) {
            transformKerrSchild_YSpin(X_ingoing, CurrentUniverseSign, P_cov_ingoing, CONST_M, PhysicalSpinA, PhysicalQ2, isoutgoing);
        }

        
#ifdef NPGS_BH_WORLD_RAY
        WorldAccumulateTurn(LastX_ingoing.xyz, X_ingoing.xyz);
#endif
        vec3 StepVec_ingoing = X_ingoing.xyz - LastX_ingoing.xyz; // [修改] 直接用 LastX_ingoing
        float ActualStepLength_ingoing = length(StepVec_ingoing);


        float drdl = deltar / max(ActualStepLength_ingoing, 1e-9);

        float rotationScale = ActualStepLength_ingoing * length(X_ingoing.xz);
        float rotation = rotationScale > 0.0
            ? dot(-StepVec_ingoing, vec3(X_ingoing.z, 0.0, -X_ingoing.x)) / rotationScale : 0.0;
        float rotfact = clamp(1.0 + iBoostRot * rotation * clamp(iSpin, -1.0, 1.0), 0.0, 2.0);
        if( geo.r < 1.6 + pow(abs(iSpin), 0.666666)){
            ThetaInShell += ActualStepLength_ingoing / (0.5*lastR + 0.5*geo.r) / (1.0 + 1000.0*drdl*drdl) * rotfact * clamp(11.0 - 10.0*(iSpin*iSpin + iQ2), 0.0, 1.0);
        }

        lastR = geo.r;
        
        CurrentUniverseSign = GetIntermediateSign(LastX, X, CurrentUniverseSign, PhysicalSpinA);
        geo = finalGeo;
        bool ShowInnerGrid=true;
        if (ray.Extension == 0 && !bIsNakedSingularity && //类似于视界判定情况1，直接进入视界判定区，这个在有网格也生效.这个判定和上面的直接进入判定以及更下面的不可逃逸剔除有重叠，但这个必须在最前面（），为了InnerGrid不漏光，因为ks系步长可以一次从外视界外进到内视界内，导致在外面看到内视界
            ( 
                (lastR > EventHorizonR && geo.r < EventHorizonR) ||                                                                   // 1. 上一步外视界外，这一步外视界内
                (lastR > InnerHorizonR && geo.r < InnerHorizonR) ||                                                                   // 2. 上一步内视界外，这一步内视界内
                (lastR > EventHorizonR && geo.r < InnerHorizonR) ||                                                                   // 3. 上一步外视界外，这一步内视界内
                (lastR < EventHorizonR && lastR > InnerHorizonR && geo.r < EventHorizonR && geo.r > InnerHorizonR && geo.r < lastR)   // 4. 两步都在视界间但是向内了
            )
        ){ 
            bShouldContinueMarchRay = false; 
            bWaitCalBack = false; 
            ShowInnerGrid=false;
        }
        if (ray.Materials && CurrentUniverseSign > 0.0 && iBlackHoleMassSol > 0.0 &&   int(33+iInWhichUniverse-universeoffset)%3==0       )
        {
           if(IsAccretionDiskVisible(iInterRadiusRs, iOuterRadiusRs, iThinRs, iHopper, iBrightmut, iDarkmut))
           {
               Result = DiskColor(Result, X, LastX,  P_cov,LastP_cov, E_conserved,
                             iInterRadiusRs, iOuterRadiusRs, iThinRs, iHopper, iBrightmut, iDarkmut, iReddening, iSaturation, DiskArgument, 
                             iBlackbodyIntensityExponent, iRedShiftColorExponent, iRedShiftIntensityExponent, PeakTemperature, ShiftMax, 
                             abs(lastR), abs(geo.r),
                             PhysicalSpinA,
                             PhysicalQ2, isoutgoing,
                             ThetaInShell,
#if !NPGS_BH_LEGACY_MATERIALS
                             -dLambda / iQuality,
#endif
                             RayMarchPhase,WP_CamX, WP_CamY, StokesQU 
                             ); 


           }
           if(IsJetVisible(iAccretionRate, iJetBrightmut)){
               Result = JetColor(Result, X, LastX, P_cov, LastP_cov, E_conserved,
                             iInterRadiusRs, iOuterRadiusRs, iJetRedShiftIntensityExponent, iJetBrightmut, iReddening, iJetSaturation, iAccretionRate, iJetShiftMax, 
                             PhysicalSpinA, 
                             PhysicalQ2, isoutgoing,               // 传入当前的 isoutgoing 标志
                             JetMarchPhase 
                             ); 
           }
                          if(iUseImageDisk!=0){Result = ImageDiskColor(Result, X, LastX, P_cov, LastP_cov,
                                       PhysicalSpinA, PhysicalQ2, isoutgoing,
                                       CurrentUniverseSign, -dLambda/iQuality,
                                       iInterRadiusRs, iOuterRadiusRs,
                                       iRedShiftColorExponent, iRedShiftIntensityExponent);
                                       }
        }
        // if (ray.Materials && CurrentUniverseSign > 0.0 && iBlackHoleMassSol > 0.0 &&   int(33+iInWhichUniverse-universeoffset)%3==1       )
        //{
        //   if(IsAccretionDiskVisible(iInterRadiusRs, iOuterRadiusRs, iThinRs, iHopper, iBrightmut, iDarkmut))
        //   {
        //       Result = DiskColortoBlue(Result, ActualStepLength_ingoing, X_ingoing, LastX_ingoing, RayDir_ingoing, LastDir_ingoing, P_cov_ingoing, E_conserved,
        //                     iInterRadiusRs, iOuterRadiusRs, iThinRs, iHopper, iBrightmut, iDarkmut, iReddening, iSaturation, DiskArgument, 
        //                     iBlackbodyIntensityExponent, iRedShiftColorExponent, iRedShiftIntensityExponent, PeakTemperature, ShiftMax, 
        //                     clamp(PhysicalSpinA, -0.49, 0.49), 
        //                     PhysicalQ2, false, 
        //                     ThetaInShell,
        //                     RayMarchPhase 
        //                     ); 
        //   }
        //   if(IsJetVisible(iAccretionRate, iJetBrightmut)){
        //       Result = JetColor(Result, ActualStepLength_ingoing, X_ingoing, LastX_ingoing, RayDir_ingoing, LastDir_ingoing, P_cov_ingoing, E_conserved,
        //                     iInterRadiusRs, iOuterRadiusRs, iJetRedShiftIntensityExponent, iJetBrightmut, iReddening, iJetSaturation, iAccretionRate, iJetShiftMax, 
        //                     clamp(PhysicalSpinA, -0.049, 0.049), 
        //                     PhysicalQ2 , false,
        //                     RayMarchPhase // <----- 补上被漏掉的这一项
        //                     ); 
        //   }
        //}
        if (surfaceHit)
        {
            Result = DensestarColor(Result, X, P_cov, PhysicalSpinA,
                PhysicalQ2, isoutgoing, CurrentUniverseSign);
        }
        if(ray.Grid==1)
        {
            // 传入真实的当前步坐标 X, LastX 以及当前的 isoutgoing 状态
            Result = GridColor(Result, X, LastX, 
                        P_cov, E_conserved,
                        PhysicalSpinA, 
                        PhysicalQ2, isoutgoing,
                        CurrentUniverseSign);
        }
        else if(ray.Grid==2)
        {
            Result = GridColorSimple(Result, X, LastX, P_cov,LastP_cov,
                        PhysicalSpinA, 
                        PhysicalQ2, isoutgoing, // 新增 isoutgoing 传参
                        CurrentUniverseSign,-dLambda/iQuality,ShowInnerGrid);
        }
        //Result = DrawFallingWhiteDot(Result, X, LastX, P_cov,LastP_cov,
        //                PhysicalSpinA, 
        //                PhysicalQ2, isoutgoing,
        //                CurrentUniverseSign,-dLambda/iQuality);
        //        if (CurrentUniverseSign > 0.0) {
        //    Result = DrawFallingTestParticle(Result, X, LastX, P_cov, LastP_cov,
        //                                     PhysicalSpinA, PhysicalQ2, isoutgoing,
        //                                     CurrentUniverseSign, -dLambda/iQuality);
        //}
        if (MaterialIsOpaque()) { bShouldContinueMarchRay = false; bWaitCalBack = false; break; }
        

        // 在材质之后重建端点，缩短跨材质循环存活的导数和几何状态。
        ComputeGeometryScalars(X.xyz, PhysicalSpinA, PhysicalQ2, GravityFade,
            CurrentUniverseSign, isoutgoing, geo);
        State continuingState;
        continuingState.X = X;
        continuingState.P = P_cov;
        k1 = GetDerivativesAnalytic(continuingState, PhysicalSpinA, PhysicalQ2,
            GravityFade, isoutgoing, geo);
    
        Count++;
    }

    // 完整出口读出在循环后完成，不只返回天空方向。
    res.ExitEvent = X;
    res.ExitCovector = P_cov;
    res.ExitOutgoing = isoutgoing;
    if (ray.BoundaryRadius > 0.0 && bWaitCalBack
        && DistanceToBlackHole > RaymarchingBoundary)
    {
        if (!ExitStartOutgoing)
            transformKerrSchild_YSpin(ExitStart, CurrentUniverseSign, ExitStartCovector,
                                    CONST_M, PhysicalSpinA, PhysicalQ2, false);
        if (!res.ExitOutgoing)
            transformKerrSchild_YSpin(res.ExitEvent, CurrentUniverseSign, res.ExitCovector,
                                    CONST_M, PhysicalSpinA, PhysicalQ2, false);
        vec3 delta = res.ExitEvent.xyz - ExitStart.xyz;
        float a = dot(delta, delta);
        float b = dot(ExitStart.xyz, delta);
        float c = dot(ExitStart.xyz, ExitStart.xyz) - RaymarchingBoundary * RaymarchingBoundary;
        float fraction = a > 0.0 ? clamp((-b + sqrt(max(0.0, b * b - a * c))) / a, 0.0, 1.0) : 1.0;
        res.ExitEvent = mix(ExitStart, res.ExitEvent, fraction);
        res.ExitCovector = mix(ExitStartCovector, res.ExitCovector, fraction);
        res.ExitCovector.xyz *= abs(res.ExitCovector.w) / max(length(res.ExitCovector.xyz), 1e-30);
        res.ExitOutgoing = true;
#ifdef NPGS_BH_WORLD_RAY
        // 转角与出口截到同一点，不能把球外的整步余量当成像素内绕行。
        WorldPathTurn = ExitStartTurn;
        if (Count > 0)
        {
            vec4 turnEvent = res.ExitEvent;
            vec4 turnCovector = res.ExitCovector;
            transformKerrSchild_YSpin(turnEvent, CurrentUniverseSign, turnCovector,
                                    CONST_M, PhysicalSpinA, PhysicalQ2, true);
            WorldAccumulateTurn(LastX_ingoing.xyz, turnEvent.xyz);
        }
        // 位置扫角包含直线穿球的几何项；加上两端径向夹角之差，读出未取模的偏折角。
        float exitRayAngle = atan(length(cross(res.ExitEvent.xyz, res.ExitCovector.xyz)),
                                  -dot(res.ExitEvent.xyz, res.ExitCovector.xyz));
        float deflection = WorldPathTurn.w + exitRayAngle - EntryRayAngle;
        if (WorldPathTurn.w > 0.0) WorldPathTurn.xyz *= deflection / WorldPathTurn.w;
        WorldPathTurn.w = abs(deflection);
#endif
    }

    if (ray.Debug == 3)
    {
        res.CurrentSign = CurrentUniverseSign;
        // 将步数归一化（0.0 到 1.0），MaxStep 是循环的最大限制
        float stepHeat = float(Count) / MaxStep;
        
        // 也可以使用简单的热力图颜色：蓝色(少) -> 红色(多)
        res.AccumColor = vec4(NPGS_BH_OVERLAY_SCALE * vec3(stepHeat, 0.0, 1.0 - stepHeat), 1.0);
        
        // 或者简单的灰度显示：
        // res.AccumColor = vec4(vec3(stepHeat), 1.0);
        
        res.Status = 3.0; // 强制标记为不透明，直接输出颜色
        return res;
    }
    // 结果打包
    res.CurrentSign = CurrentUniverseSign;
    res.AccumColor  = Result;
    


    float EVPA = 0.5 * atan(StokesQU.y, StokesQU.x); 
    float PolIntensity = length(StokesQU);

    if (RayPolarization()==1) {
        float hue = (EVPA + kPi/2.0) / kPi;
        // 色相映射显示偏振参数
        vec3 polColor = clamp(abs(fract(hue + vec3(3.0, 2.0, 1.0)/3.0) * 6.0 - 3.0) - 1.0, 0.0, 1.0);
        res.AccumColor = vec4(polColor * PolIntensity, Result.a);

    } 
    else if (RayPolarization()==2) {
        // 马吕斯定律 (滤光片): I_out = 0.5 * (I_in + Q*cos(2θ) + U*sin(2θ))
        // 实际上这等价于计算光的主偏振方向和滤光片的偏振夹角 Δθ, 其透过率为 cos^2(Δθ)
        // 1. 获取像素内极化部分的光对应的占比（如果所有光都是完全偏振的，这里的除法则抵消）
        float Q = StokesQU.x;
        float U = StokesQU.y;
        
        float maxPolIntensity = max(PolIntensity, 1e-12);
        
        // 对于完全偏振光，滤光片将其强度在 [0, 1] 间变动
        float filterTransmission = clamp(0.5 + 0.5 *
            (Q * cos(2.0 * iPolarizationAngle) + U * sin(2.0 * iPolarizationAngle)) / maxPolIntensity, 0.0, 1.0);
        
        // 保留原吸积盘上色，将偏振透射衰减系数相乘
        // 当光经过完美的偏振片时，如果相位正对则为亮度最高点，正交则变暗甚至接近黑。
        // 你可以通过降低 0.5 增加对暗部的限制或者乘某增亮系数平衡总体视觉亮度
        res.AccumColor.rgb *= filterTransmission;
    }


    //阴影剔除的 Debug 颜色
    if (bDeferredShadowCulling && !bIsNakedSingularity)
    {// 检查是否是因为撞到了我们设定的 TerminationR 而退出的
        float FinalR = length(X.xyz);
        // 在截断半径内，或不再继续步进）容差 +0.1防闪烁
        if (FinalR <= TerminationR + 0.1 || !bShouldContinueMarchRay)
        {
            if(ray.Debug==1) 
            {
                float RemainingAlpha = max(0.0, 1.0 - res.AccumColor.a);
                res.AccumColor.rgb += vec3(0.0, 0.5, 0.0) * RemainingAlpha;
                res.AccumColor.a = 1.0;
                res.Status = 3.0; 
            } else {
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
    if (MaterialIsOpaque()) {
        res.Status = 3.0; 
        res.EscapeDir = vec3(0.0); 
        res.FreqShift = 0.0;
    } 
    else if (bWaitCalBack) {
        KerrGeometry geo_sky;
        ComputeGeometryScalars(X_ingoing.xyz, PhysicalSpinA, PhysicalQ2, GravityFade, CurrentUniverseSign, false, geo_sky); // 假定已经足够远，GravityFade取1即可，f会自然趋于0
        vec4 P_up_sky = RaiseIndex(P_cov_ingoing, geo_sky);
        
        // 天空盒方向使用Ingoing系局部动量方向
        res.EscapeDir = normalize(-P_up_sky.xyz);
        
        // 检测是否为 NaN 或 Inf
        bool isInvalid = any(isnan(res.EscapeDir)) || any(isinf(res.EscapeDir));
        
        if (DistanceToBlackHole > RaymarchingBoundary ) 
        {
            res.EscapeDir = normalize(-P_cov_ingoing.xyz);
        }
        if(isInvalid) 
        {
            res.EscapeDir = normalize(RayDir);
        }
        res.FreqShift = clamp(RayFrequencyRatio(E_conserved, 1e-14, rayObservation), 1.0/iBackShiftMax, iBackShiftMax);
        if (ray.Debug == 4)
        {

            res.AccumColor = vec4(mix(vec3(0.0, 0.0, 1.0), vec3(1.0, 0.0, 0.0), 0.5*(log(iBackShiftMax)+log(res.FreqShift))/(log(iBackShiftMax))), 1.0);

        
            res.Status = 3.0; // 强制标记为不透明，直接输出颜色
            return res;
        }
        if (CurrentUniverseSign  > 0.0) res.Status = 1.0; 
        else res.Status = 2.0; 
        
    if (ray.Extension == 1 && !bIsNakedSingularity && universeoffset>0)
    {
        if (res.Status == 1.0)
            res.Status = 1.0+3.0*float(universeoffset);
        else if (res.Status == 2.0)
            res.Status = 2.0+3.0*float(universeoffset);
    }
    } 
    else {
        res.Status = 0.0; 
        res.EscapeDir = vec3(0.0);
        res.FreqShift = 0.0;
    }
    float energyFlag = (E_conserved * rayObservation.Energy >= 0.0) ? 0.0 : 0.2; 
    res.Status       +=  energyFlag;    

    return res;
}

// 阶段兼容入口；背景方向的物体到世界旋转留在场景适配层。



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
    if (traced.Failure == BH_EXHAUSTED && result.End == BH_EXITED)
    {
        // 9.18 的裸奇点少转向耗尽例外：只显示其最后天空读出，不能冒充真实域出口。
        if (!result.Outgoing)
            transformKerrSchild_YSpin(result.Event, result.Side, result.Covector,
                0.5, 0.5 * spin, 0.25 * chargeSquared, false);
        float displayEnergy = abs(ray.Observation.Energy) / traced.FreqShift;
        result.Covector = vec4(-traced.EscapeDir * displayEnergy, -displayEnergy);
        result.Outgoing = true;
        result.End = BH_BACKGROUND;
    }
    else if (traced.Failure != 0) result.End = traced.Failure;
    if ((result.End == BH_EXITED || result.End == BH_BACKGROUND) && (any(isnan(result.Event)) || any(isinf(result.Event))
        || any(isnan(result.Covector)) || any(isinf(result.Covector)))) result.End = BH_FAILED;
    return result;
}
#endif

#endif // !NPGS_BH_MATERIAL_ONLY
