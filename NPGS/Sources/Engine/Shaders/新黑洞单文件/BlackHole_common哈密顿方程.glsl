
#extension GL_EXT_samplerless_texture_functions : enable
#include "Common/CoordConverter.glsl"
#include "Common/NumericConstants.glsl"

// 单遍渲染调用 RenderBlackHole(FragUv, Resolution)，返回已合成天空的颜色。
// 有预通道时保留 TraceRay 的 Transmission、Status 和 Spacelike，最后调用 CompositeRay。
// SampleBackground 已按 Status 处理反色，调用方无需再次反色。

// =============================================================================
// SECTION 1:  Uniform 定义
// =============================================================================


layout(set = 0, binding = 0) uniform GameArgs
{
    vec2  iResolution;
    float iFovRadians;
    float iTime;
    float iGameTime;
    float iTimeDelta;
    float iTimeRate;
};

layout(set = 0, binding = 1) uniform BlackHoleArgs
{
    mat4x4 iInverseCamRot;               
    vec4  iBlackHoleRelativePosRs;       //黑洞相对相机的位置，单位 Rs。三维模式（0～3）传入相机坐标系下从相机指向黑洞的向量。
                                         //着色器取反后转到黑洞自旋坐标系，作为相机的 KS 空间坐标。
                                         //四维模式（-1）直接传入相机在指定 KS 系下的空间坐标，不取反、不旋转。
    vec4  iBlackHoleRelativeDiskNormal;  //黑洞在相机系下吸积盘法向兼自旋正方向。单位倍Rs
    vec4  iBlackHoleRelativeDiskTangen;  //黑洞在相机系下吸积盘切向。单位倍Rs

    vec4  iCameraVelocity;               //模式 2、3 传入黑洞 KS 系下的坐标三速 v = dx/dt，分别用 (v, 1)、(-v, 1) 构造四速。
                                         //模式 -1 可用 zw 传入中心光线的接收量和 U²（类时 -1，类空 +1）。
                                         //w 为 0 时，第四根轴就是实际 U，由标架判断类时、类空。

    vec4  ie1_up;                        //四维模式下传入的第一根空间轴，指向相机右方。
    vec4  ie2_up;                        //四维模式下传入的第二根空间轴，指向相机上方。
    vec4  ie3_up;                        //模式 -1 的第三根轴，类时观者传空间轴，类空观者传未来类时轴 H。
    vec4  iU_up ;                        //模式 -1 的镜头纵轴，已计入时间定向或类空分片。

    int   iCamDataCoordisOutgoing;       //位置、速度及标架所用的 KS 系，0 为 Ingoing，1 为 Outgoing。静态和落体固定用 Ingoing。

    int   iDEBUG;                        //1 终止原因和热扰动，2 初始动量，3 步数，4 背景频移，5 致密星表面，6 立体角放大率
    int   iPrepass;                      //使用低分辨率插值
    int   iWhitehole;                    //最大延拓  
    int   iInWhichUniverse;              //当前最大延拓宇宙编号.分界是II区上边界，即应该在向内进入内视界切换
    int   iGrid;                         //0 关闭，1 彩色网格
    int   iEnableHeatHaze;               //热折射
    int   iEnableShadowCulling;          //剔除
    int   iObserverMode;                 //0 静态，1 自由落体，2、3 指定坐标三速，-1 直接传入四维标架。
    int   iPolarization;                 //输出偏振
    int   iUseImageDisk;                 //在赤道展示图片

    float iQuality;                      

    float iUniverseSign;                 //相机所在空间侧。+1.0 正宇宙，-1.0 反宇宙。恰在奇环内的盘面上时，取 y ≥ 0 一侧的符号。
                        
    float iBlackHoleTime;                //相机时刻，单位 c*s/Rs。三维模式直接把传入的世界时间当作所选 KS 系的 t。
                                         //四维模式传入相机事件在 iCamDataCoordisOutgoing 指定的 KS 系下的 t。
    float iBlackHoleMassSol;             //质量，单位倍太阳质量
    float iSpin;                         //无量纲自旋a*   
    float iQ2;                            //无量纲电荷Q* 

    float iMu;                           //吸积物质比荷
    float iAccretionRate;                //吸积率 单位倍爱丁顿吸积率

    float iBackShiftMax;			     //背景最大频移

    float iDensestarsurfaceR;            //致密星表面半径。非0值为启用。单位倍Rs
    float iDensestarBlackbodyIntensityExponent;   //致密星表面温度——黑体颜色指数
    float iDensestarRedShiftColorExponent;        //致密星表面频移——温度指数
    float iDensestarRedShiftIntensityExponent;    //致密星表面频移——亮度指数
    float iDensestarBrightmut;                    //致密星表面亮度乘数

    float iInterRadiusRs;                //吸积盘内半径。单位倍Rs
    float iOuterRadiusRs;                //吸积盘外半径。单位倍Rs
    float iThinRs;                       //吸积盘半厚度。单位倍Rs
    float iHopper;                       //吸积盘厚度随半径增加斜率
    float iBrightmut;                    //吸积盘亮度乘数
    float iDarkmut;                      //吸积盘不透明度乘数
    float iReddening;                    //吸积盘红化系数
    float iSaturation;                   //吸积盘饱和度
    float iBlackbodyIntensityExponent;   //吸积盘温度——黑体颜色指数
    float iRedShiftColorExponent;        //吸积盘频移——温度指数
    float iRedShiftIntensityExponent;    //吸积盘频移——亮度指数
    float iImageRotationSpeed;           //图片整体自转角速度

    float iPolarizationAngle;            //偏振片模式偏振片角度

    float iHeatHaze;				     //热气流扰动强度
    float iBackgroundBrightmut;		     //背景亮度乘数  

    float iPhotonRingBoost;              //光子环亮度增亮
    float iPhotonRingColorTempBoost;     //光子环颜色增蓝
    float iBoostRot;                     //增强在自旋非0的非对称程度
    //吸积盘的亮度限制貌似写死2.2了
    //应该添加背景的频移 亮度和颜色限制系数

    float iJetRedShiftIntensityExponent; //喷流频移——亮度指数
    float iJetBrightmut;                 //喷流亮度乘数
    float iJetSaturation;                //喷流饱和度
    float iJetShiftMax;                  //喷流蓝移限制

    float iBlendWeight;                  //TAA前后帧混合权重。
};

layout(set = 1, binding = 0) uniform texture2D iHistoryTex;
layout(set = 1, binding = 1) uniform samplerCube iBackground0;
layout(set = 1, binding = 2) uniform samplerCube iAntiground0;
layout(set = 1, binding = 3) uniform samplerCube iBackground1;
layout(set = 1, binding = 4) uniform samplerCube iAntiground1;
layout(set = 1, binding = 5) uniform samplerCube iBackground2;
layout(set = 1, binding = 6) uniform samplerCube iAntiground2;


layout(set = 1, binding = 9) uniform sampler2D iImageTexture;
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

float PerlinNoise(vec3 Position)//以后改成读lut
{
    vec3 PosInt   = floor(Position);
    vec3 PosFloat = fract(Position);
    
    float Sx = CubicInterpolate(PosFloat.x);
    float Sy = CubicInterpolate(PosFloat.y);
    float Sz = CubicInterpolate(PosFloat.z);
    
    float v000 = 2.0 * fract(sin(dot(vec3(PosInt.x,       PosInt.y,       PosInt.z),       vec3(12.9898, 78.233, 213.765))) * 43758.5453) - 1.0;
    float v100 = 2.0 * fract(sin(dot(vec3(PosInt.x + 1.0, PosInt.y,       PosInt.z),       vec3(12.9898, 78.233, 213.765))) * 43758.5453) - 1.0;
    float v010 = 2.0 * fract(sin(dot(vec3(PosInt.x,       PosInt.y + 1.0, PosInt.z),       vec3(12.9898, 78.233, 213.765))) * 43758.5453) - 1.0;
    float v110 = 2.0 * fract(sin(dot(vec3(PosInt.x + 1.0, PosInt.y + 1.0, PosInt.z),       vec3(12.9898, 78.233, 213.765))) * 43758.5453) - 1.0;
    float v001 = 2.0 * fract(sin(dot(vec3(PosInt.x,       PosInt.y,       PosInt.z + 1.0), vec3(12.9898, 78.233, 213.765))) * 43758.5453) - 1.0;
    float v101 = 2.0 * fract(sin(dot(vec3(PosInt.x + 1.0, PosInt.y,       PosInt.z + 1.0), vec3(12.9898, 78.233, 213.765))) * 43758.5453) - 1.0;
    float v011 = 2.0 * fract(sin(dot(vec3(PosInt.x,       PosInt.y + 1.0, PosInt.z + 1.0), vec3(12.9898, 78.233, 213.765))) * 43758.5453) - 1.0;
    float v111 = 2.0 * fract(sin(dot(vec3(PosInt.x + 1.0, PosInt.y + 1.0, PosInt.z + 1.0), vec3(12.9898, 78.233, 213.765))) * 43758.5453) - 1.0;
    
    return mix(mix(mix(v000, v100, Sx), mix(v010, v110, Sx), Sy),
               mix(mix(v001, v101, Sx), mix(v011, v111, Sx), Sy), Sz);
}

float SoftSaturate(float x)
{
    return 1.0 - 1.0 / (max(x, 0.0) + 1.0);
}

float PerlinNoise1D(float Position)
{
    float PosInt   = floor(Position);
    float PosFloat = fract(Position);
    float v0 = 2.0 * fract(sin(PosInt * 12.9898) * 43758.5453) - 1.0;
    float v1 = 2.0 * fract(sin((PosInt + 1.0) * 12.9898) * 43758.5453) - 1.0;
    return v1 * CubicInterpolate(PosFloat) + v0 * CubicInterpolate(1.0 - PosFloat);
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

// 色相转 180°，保留 HSV 的明度和饱和度。HDR 颜色也不以 1 为上限。
vec3 OppositeHue(vec3 Color) {
    float High = max(Color.r, max(Color.g, Color.b));
    float Low = min(Color.r, min(Color.g, Color.b));
    return vec3(High + Low) - Color;
}

// 输入世界方向 Dir、Shift、Status、放大率和像素立体角，返回频移及反色后的背景。
vec4 SampleBackground(vec3 Dir, float Shift, float Status, float Magnification, float ScreenSolidAngle)
{
    if (Shift == 0.0 || mod(round(Status), 3.0) == 0.0) return vec4(0.0);
    vec4 Backcolor;

    // 整数部分每跨一个宇宙加 3，小数部分 0.2 表示发射与接收投影异号。
    float rStatus = round(Status);
    bool Opposite = Status - rStatus > 0.1;
    if (Opposite && iWhitehole == 0) return vec4(0.0);

    int offset = int((rStatus - 1.0) / 3.0);
    int Universe = int(mod(float(iInWhichUniverse - offset), 3.0));

    // 正反宇宙各有三张天空盒。
    bool isNegativeMass = (iBlackHoleMassSol < 0.0);
    bool isAntiverse    = (mod(rStatus, 3.0) == 2.0); 

    if (isNegativeMass != isAntiverse) 
    {
        if      (Universe == 0) Backcolor = textureLod(iAntiground0, Dir, min(1.0, textureQueryLod(iAntiground0, Dir).x));
        else if (Universe == 1) Backcolor = textureLod(iAntiground1, Dir, min(1.0, textureQueryLod(iAntiground1, Dir).x));
        else if (Universe == 2) Backcolor = textureLod(iAntiground2, Dir, min(1.0, textureQueryLod(iAntiground2, Dir).x));
    } 
    else 
    {
        if      (Universe == 0) Backcolor = textureLod(iBackground0, Dir, min(1.0, textureQueryLod(iBackground0, Dir).x));
        else if (Universe == 1) Backcolor = textureLod(iBackground1, Dir, min(1.0, textureQueryLod(iBackground1, Dir).x));
        else if (Universe == 2) Backcolor = textureLod(iBackground2, Dir, min(1.0, textureQueryLod(iBackground2, Dir).x));
    }

    // DEBUG 6 保留半屏对照。普通背景按面亮度采样。
    if (iDEBUG == 6 && gl_FragCoord.y > 0.5 * iResolution.y) Backcolor.rgb *= Magnification;

    // 谱色和四次方亮度共用限幅后的频移，也适用于预通道插值后的 Shift。
    float BackgroundShift = clamp(Shift, 1.0 / iBackShiftMax, iBackShiftMax);
    vec3 Rcolor = Backcolor.r * 1.0 * WavelengthToRgb(max(453.0, 645.0 / BackgroundShift));
    vec3 Gcolor = Backcolor.g * 1.5 * WavelengthToRgb(max(416.0, 510.0 / BackgroundShift));
    vec3 Bcolor = Backcolor.b * 0.6 * WavelengthToRgb(max(380.0, 440.0 / BackgroundShift));
    vec3 Scolor = Rcolor + Gcolor + Bcolor;
    float OStrength = 0.3 * Backcolor.r + 0.6 * Backcolor.g + 0.1 * Backcolor.b;
    float RStrength = 0.3 * Scolor.r + 0.6 * Scolor.g + 0.1 * Scolor.b;
    Scolor *= OStrength / max(RStrength, 0.001);
    
    if (Opposite) Scolor = OppositeHue(Scolor);
    return iBackgroundBrightmut * vec4(Scolor, Backcolor.a) * pow(BackgroundShift, 4.0);
}

vec4 ApplyToneMapping(vec4 Result,float shift)
{
    float RedFactor   = 3.0 * Result.r / (Result.r + Result.b + Result.g );
    float BlueFactor  = 3.0 * Result.b / (Result.r + Result.b + Result.g );
    float GreenFactor = 3.0 * Result.g / (Result.r + Result.b + Result.g );
    float BloomMax    = max(8.0,shift)+log(max(shift-8.0+1.0,1.0));
    vec4 Mapped;
    Mapped.r = min(-4.0 * log( 1.0 - pow(Result.r, 2.2)), BloomMax * RedFactor);
    Mapped.g = min(-4.0 * log( 1.0 - pow(Result.g, 2.2)), BloomMax * GreenFactor);
    Mapped.b = min(-4.0 * log( 1.0 - pow(Result.b, 2.2)), BloomMax * BlueFactor);
    Mapped.a = min(-4.0 * log( 1.0 - pow(Result.a, 2.2)), 4.0);
    //return Mapped;
    return Result;
}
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
// 从 KS 空间坐标求有符号 BL 半径 r、μ = cosθ 和 Σ = r² + a²μ²。自旋轴为 Y 轴。
// 由 y = rμ，b = r² - a²μ²，先求不发生相消的那个根，再用 y 恢复另一个量。
// 奇环内穿盘时 y 和 r 同时变号，μ 连续。恰在盘上按 y ≥ 0 侧取值，盘心 μ = r_sign。
float KerrSchildCoordinates(vec3 X, float a2, float r_sign, out float mu, out float Sigma) {
    float b = dot(X, X) - a2;
    Sigma = sqrt(b * b + 4.0 * a2 * X.y * X.y);

    if (b < 0.0) {
        mu = (X.y < 0.0 ? -r_sign : r_sign) * sqrt(0.5 * (Sigma - b) / a2);
        return X.y / mu;
    }

    float r = r_sign * sqrt(0.5 * (Sigma + b));
    mu = X.y / r;
    return r;
}

// 只需半径时使用，a = 0 退化为球坐标。
float KerrSchildRadius(vec3 p, float PhysicalSpinA, float r_sign) {
    if (PhysicalSpinA == 0.0) return r_sign * length(p);

    float mu, Sigma;
    return KerrSchildCoordinates(p, PhysicalSpinA * PhysicalSpinA, r_sign, mu, Sigma);
}

// ∂r/∂xᵢ。盘面上仅 Y 分量非零，Σ = 0 的奇点除外。
vec3 KerrRadialGradient(vec3 X, float r, float a2, float mu, float inv_sigma) {
    return vec3(r * X.x, (r * r + a2) * mu, r * X.z) * inv_sigma;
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

// 从100Rs开始衰减，μ=(2Mr-Q²)w。径向用ds=dr+dw/2，抵消弱场偏折中质量梯度的一阶项。
// 输入|r|和衰减终止半径，返回(w, dw/d|r|)。两端的一、二阶导数均为0。
vec2 RadialFade(float radius, float boundary)
{
    if (radius <= 100.0)
        return vec2(1.0, 0.0);
    if (radius >= boundary)
        return vec2(0.0);

    float width = boundary - 100.0;
    float u = (radius - 100.0) / width;
    float v = (boundary - radius) / width;
    float v2 = v * v;
    float weight = v2 * v2 * (1.0 + u * (4.0 + 10.0 * u));
    float slope = -60.0 * u * u * v2 * v / width;
    return vec2(weight, slope);
}

// 返回衰减终止处的BL半径，单位Rs。大盘时取到盘外缘以外1Rs。
float TransportBoundary()
{
    return max(max(iOuterRadiusRs + 1.0, 501.0), iSpin * 2.0);
}

// 输入有符号的BL半径r，返回(w, dw/dr)。
vec2 TransportFade(float r)
{
    vec2 fade = RadialFade(abs(r), TransportBoundary());
    return vec2(fade.x, sign(r) * fade.y);
}

// 把坐标切向量v的径向分量由dr换成ds。n=∂X/∂r，∇r=n/(n·n)。
// 输入KS位置x、自旋平方、有符号r及dw/dr，返回变换后的空间分量。
vec3 RadialFrameVector(vec3 v, vec3 x, float a2, float r, float slope)
{
    if (slope == 0.0)
        return v;

    float planar = r / (r * r + a2);
    vec3 n = vec3(planar * x.x, x.y / r, planar * x.z);
    return v + (0.5 * slope * dot(n, v) / dot(n, n)) * n;
}

const float EPS = 1e-16;

// Outgoing转Ingoing时，时间和绕Y轴的方位角之差。
struct ChartShift
{
    float Time;
    float Phase;
};

// 标准KN的换系原函数。输入有符号r、M、a和Q²，返回时间和方位角两项。
ChartShift KerrChartShift(float r, float M, float a, float Q2)
{
    float a2 = a * a;
    float M2 = M * M;
    precise float Delta = r * r - 2.0 * M * r + a2 + Q2;
    float delta_disc = M2 - (a2 + Q2);
    float F_r = 0.0;
    float g_r = 0.0;
    float abs_Delta_safe = max(abs(Delta), EPS);

    if (delta_disc > EPS)
    {
        // [情形 A: 非极端黑洞]
        float K = sqrt(delta_disc);
        float r_plus = M + K;
        float r_minus = (a2 + Q2) / r_plus;

        float x = r - M;
        float integral;
        if (abs(x) > 10.0 * K)
        {
            // K很小或|r|很大时，log里的比值趋近于1。展开atanh(K/(r-M))/K。
            float u = K / x;
            float u2 = u * u;
            integral = -2.0 * (1.0 + u2 * (1.0 / 3.0 + u2 * (0.2 + u2 / 7.0))) / x;
        }
        else
        {
            float frac = abs(r - r_plus) / max(abs(r - r_minus), EPS);
            integral = log(max(frac, EPS)) / K;
        }
        F_r = 2.0 * M * log(abs_Delta_safe) + (2.0 * M2 - Q2) * integral;
        g_r = a * integral;
    }
    else if (delta_disc < -EPS)
    {
        // [情形 B: 裸奇点 (无视界)]
        float K = sqrt(-delta_disc);
        float integral = -atan(K, r - M) / K;
        F_r = 2.0 * M * log(abs_Delta_safe) + 2.0 * (2.0 * M2 - Q2) * integral;
        g_r = 2.0 * a * integral;
    }
    else
    {
        // [情形 C: 极端黑洞]
        float rM = r - M;
        float safe_rM = sign(rM) * max(abs(rM), EPS);
        if (safe_rM == 0.0)
            safe_rM = EPS;
        float ln_rM = log(max(abs(rM), EPS));

        F_r = 4.0 * M * ln_rM - 2.0 * (2.0 * M2 - Q2) / safe_rM;
        g_r = -2.0 * a / safe_rM;
    }

    g_r += r == 0.0 ? sign(a) * kPi : 2.0 * atan(a, r);
    return ChartShift(F_r, g_r);
}

// 沿|r|从first积到end。side为r的符号，boundary为衰减终止半径。
// dT/ds=2μ/Δ，dφ/ds=a(dT/ds)/(r²+a²)，返回时间差和绕Y轴的转角。
vec2 SingleFarShift(float first, float end, float side,
                    float M, float a, float Q2, float boundary)
{
    // 令x=√|r|，dr=2·side·x dx。每段用6点Gauss求积，100到501Rs只需一段。
    vec2 shift = vec2(0.0);
    do
    {
        float last = min(6.0 * first, end);
        float left = sqrt(first);
        float h = 0.5 * (sqrt(last) - left);
        vec2 integral = vec2(0.0);
        for (int i = 0; i < 6; ++i)
        {
            float node = i < 2 ? 0.238619186083197 : i < 4 ? 0.661209386466265 : 0.932469514203152;
            float weight = i < 2 ? 0.467913934572691 : i < 4 ? 0.360761573048139 : 0.171324492379170;
            float x = left + h + ((i & 1) == 0 ? -h : h) * node;
            float r = side * x * x;
            vec2 fade = RadialFade(x * x, boundary);
            float mass = (2.0 * M * r - Q2) * fade.x;
            float rr = r * r + a * a;
            float time = weight * x * (1.0 + 0.5 * side * fade.y) * mass / (rr - mass);
            integral += vec2(time, time / rr);
        }
        shift += 4.0 * side * h * vec2(integral.x, a * integral.y);
        first = last;
    } while (first < end);
    return shift;
}

// 把100Rs处的KN原函数接到衰减层，返回正r外边界处的积分常数。
ChartShift ChartOrigin(float M, float a, float Q2)
{
    ChartShift ref = KerrChartShift(100.0, M, a, Q2);
    float boundary = TransportBoundary();
    vec2 tail = SingleFarShift(100.0, boundary, 1.0, M, a, Q2, boundary);
    return ChartShift(ref.Time + tail.x, ref.Phase + tail.y);
}

// 测地相机按完整KN给出Outgoing坐标。返回它与光线所用Outgoing坐标的时差和转角。
ChartShift CameraChartOrigin(float a, float Q2)
{
    ChartShift origin = ChartOrigin(CONST_M, a, Q2);
    float d = CONST_M * CONST_M - (a * a + Q2);
    // 裸奇点的时间原函数，相机用atan((r-M)/√(-d))，与上式相差π/2。
    if (d < 0.0)
        origin.Time += (2.0 * CONST_M * CONST_M - Q2) * kPi / sqrt(-d);
    return origin;
}

// Outgoing转Ingoing。在正r外边界令两系的时钟和方位角相同。
// 输入有符号的r。穿过r=0后，原函数仍用同一积分常数。
ChartShift RadialChartShift(float r, float M, float a, float Q2)
{
    float boundary = TransportBoundary();
    if (r >= boundary)
        return ChartShift(0.0, 0.0);

    if (r >= 100.0)
    {
        vec2 tail = SingleFarShift(r, boundary, 1.0, M, a, Q2, boundary);
        return ChartShift(-tail.x, -tail.y);
    }

    ChartShift origin = ChartOrigin(M, a, Q2);
    ChartShift shift = KerrChartShift(max(r, -100.0), M, a, Q2);
    shift.Time -= origin.Time;
    shift.Phase -= origin.Phase;
    if (r < -100.0)
    {
        vec2 extra = SingleFarShift(100.0, min(-r, boundary), -1.0, M, a, Q2, boundary);
        shift.Time += extra.x;
        shift.Phase += extra.y;
    }
    return shift;
}

// 单洞核心中，动量和标架的径向分量都按ds表示。位置仍用r。
// 输入有符号r，返回(dT/ds,dφ/ds)。
vec2 ChartSlopes(float r, float M, float a, float Q2)
{
    float rr = r * r + a * a;
    float mass = (2.0 * M * r - Q2) * TransportFade(r).x;
    float delta = rr - mass;
    float safeDelta = delta < 0.0 ? -max(abs(delta), EPS) : max(abs(delta), EPS);
    float time = 2.0 * mass / safeDelta;
    return vec2(time, time * a / rr);
}

// 绕自旋轴(+Y)旋转phase弧度。
vec3 RotateChartDirection(vec3 direction, float phase)
{
    float cs = cos(phase);
    float sn = sin(phase);
    return vec3(cs * direction.x + sn * direction.z, direction.y, cs * direction.z - sn * direction.x);
}

// 笛卡尔Kerr-Schild坐标换系，Y轴为自旋轴。
// 输入空间侧符号Side、M、a、Q²。OutToIn为true时由Outgoing转Ingoing。
// X为事件(x,y,z,T)，P为协变四动量，二者都在原地更新。
void transformKerrSchild_YSpin(inout vec4 X, float Side, inout vec4 P, float M, float a, float Q2, bool OutToIn)
{
    float mu, sigma;
    float r = KerrSchildCoordinates(X.xyz, a * a, Side, mu, sigma);
    vec3 gradient = KerrRadialGradient(X.xyz, r, a * a, mu, 1.0 / sigma);

    ChartShift shift = RadialChartShift(r, M, a, Q2);
    vec2 slope = ChartSlopes(r, M, a, Q2);
    float direction = OutToIn ? 1.0 : -1.0;

    // P_T和L_y不变，径向动量的修正沿∇r。
    float Ly = X.z * P.x - X.x * P.z;
    P.xyz -= direction * (P.w * slope.x + Ly * slope.y) * gradient;
    X.xyz = RotateChartDirection(X.xyz, direction * shift.Phase);
    X.w += direction * shift.Time;
    P.xyz = RotateChartDirection(P.xyz, direction * shift.Phase);
}

struct KerrGeometry {
    float r;
    float r2;
    float a2;
    float f;
    vec2  Fade;           // w和dw/dr，各RK节点按自己的r计算
    vec3  grad_r;         
    vec3  grad_f;         
    vec4  l_up;           // l^u = (lx, ly, lz, -1)
    vec4  l_down;         // l_u = (lx, ly, lz, 1)
    float inv_r2_a2;
    float mu;             // cosθ，盘面上不能用 y/r 回算
    float inv_sigma;      // 1 / (r² + a²μ²)
};

// 计算Kerr-Schild度规。输入位置X、a、Q²、质量项的权重fade、r的符号和坐标系。
// 输出geo中的半径、度规系数和主零方向，梯度另算。
void ComputeGeometryScalars(vec3 X, float PhysicalSpinA, float PhysicalQ2, float fade,
                            float r_sign, bool isOutgoing, out KerrGeometry geo) {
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
        
        geo.mu = X.y * inv_r;
        geo.inv_sigma = inv_r2;
        geo.inv_r2_a2 = inv_r2;
        geo.f = (2.0 * CONST_M * inv_r - PhysicalQ2 * inv_r2) * fade;
        return;
    }

    float Sigma;
    geo.r = KerrSchildCoordinates(X, geo.a2, r_sign, geo.mu, Sigma);
    geo.r2 = geo.r * geo.r;
    geo.inv_sigma = 1.0 / Sigma;
    geo.inv_r2_a2 = 1.0 / (geo.r2 + geo.a2);
    
    // Outgoing与Ingoing的径向分量反号，自旋项同号。
    float lx = (dirSign * geo.r * X.x - PhysicalSpinA * X.z) * geo.inv_r2_a2;
    float ly = dirSign * geo.mu;
    float lz = (dirSign * geo.r * X.z + PhysicalSpinA * X.x) * geo.inv_r2_a2;
    
    geo.l_up = vec4(lx, ly, lz, -1.0);
    geo.l_down = vec4(lx, ly, lz, 1.0); 
    
    // 先约去分子分母中的 r²，盘面上 f = -Q² / Σ。
    geo.f = (2.0 * CONST_M * geo.r - PhysicalQ2) * geo.inv_sigma * fade;
}

// 计算光线所在处的度规，同时记录淡出函数及其导数。
// 输入KS空间坐标、黑洞参数、空间侧和坐标系，输出geo。
void ComputeRayGeometry(vec3 X, float a, float Q2, float side, bool outgoing, out KerrGeometry geo)
{
    ComputeGeometryScalars(X, a, Q2, 1.0, side, outgoing, geo);
    geo.Fade = TransportFade(geo.r);
    geo.f *= geo.Fade.x;
}

// 对y=rμ和Σ=r²+a²μ²求导，f=(2Mr-Q²)w/Σ。
// 输入KS位置X、Q²和该点的geo，填入grad_r、grad_f，输出grad_mu。
void ComputeGeometryGradients(vec3 X, float PhysicalQ2, inout KerrGeometry geo, out vec3 grad_mu) {
    float fade = geo.Fade.x;
    float slope = (2.0 * CONST_M * geo.r - PhysicalQ2) * geo.Fade.y;
    grad_mu = vec3(-geo.mu * X.x, geo.r * (1.0 - geo.mu * geo.mu), -geo.mu * X.z) * geo.inv_sigma;

    if (geo.a2 == 0.0) {
        float inv_r = 1.0 / geo.r;
        geo.grad_r = X * inv_r;
        float df_dr = ((-2.0 * CONST_M + 2.0 * PhysicalQ2 * inv_r) * fade + slope) * geo.inv_sigma;
        geo.grad_f = df_dr * geo.grad_r;
        return;
    }

    geo.grad_r = KerrRadialGradient(X, geo.r, geo.a2, geo.mu, geo.inv_sigma);
    vec3 grad_sigma = 2.0 * (geo.r * geo.grad_r + geo.a2 * geo.mu * grad_mu);
    geo.grad_f = ((2.0 * CONST_M * fade + slope) * geo.grad_r - geo.f * grad_sigma) * geo.inv_sigma;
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

// E=1、L_y=0、Carter Q=0 的中性自由落体观者四速
vec4 GetFreeFallVelocity(vec3 X, KerrGeometry geo, bool isOutgoing)
{
    if (geo.f <= 0.0) {
        return vec4(0.0, 0.0, 0.0, inversesqrt(1.0 - geo.f));
    }

    float RadiusTerm = geo.r2 + geo.a2;
    float MassChargeTerm = geo.f / geo.inv_sigma;
    float FallSpeed = sqrt(MassChargeTerm / RadiusTerm);
    float Denom = 1.0 + FallSpeed;

    if (isOutgoing) {
        Denom = (RadiusTerm - MassChargeTerm) / (RadiusTerm * Denom);
        if (Denom == 0.0) return vec4(114514.0);
    }

    vec3 GradR = KerrRadialGradient(X, geo.r, geo.a2, geo.mu, geo.inv_sigma);
    vec4 U_down = vec4((-FallSpeed / Denom) * GradR, -1.0);

    return RaiseIndex(U_down, geo);
}

// =============================================================================
// 观者标架和光线初值
// =============================================================================

// 每条光线在相机处确定接收量，沿途计算频移时与发射端的 -P_mu U_emit^mu 比较。
struct RayReceiver {
    bool Spacelike;       // 观者四速 U 的模方是否大于零
    float Energy;         // -P_mu U^mu，类空时为有符号的纵向动量投影
    int Polarization;     // 本条光线使用的偏振模式
};

float CameraFrequencyRatio(float CameraEnergy, float E_emit, float Epsilon)
{
    // 动量和接收量带有同一个尺度，频移上限也按比值处理。
    float Energy = abs(CameraEnergy);
    return Energy / max(Epsilon * Energy, abs(E_emit));
}

// 频移取绝对值，反色只看发射端与接收端的相对符号。类空时接收量为纵向动量。
void ApplyEmissionSign(inout vec4 Color, float E_emit, float CameraEnergy) {
    if (E_emit * CameraEnergy < 0.0) {
        if (iWhitehole == 0) Color = vec4(0.0);
        else Color.rgb = OppositeHue(Color.rgb);
    }
}

// 指定的三速为零时也可用静态解析式。只简化标架，不改输入事件所在的 KS 坐标片。
bool UsesStaticFrame(int ObserverMode)
{
    return ObserverMode == 0 || ((ObserverMode == 2 || ObserverMode == 3) && iCameraVelocity.xyz == vec3(0.0));
}

// 求 v² - 1 时保留平方和的低位。例如 v = (1, 0.0001, 0)，直接求 v² 会舍入为 1。
// 两个非负数相加后，先减去较大项，再与较小项比较，得到被舍掉的部分。
float ObserverNormSq(vec3 v, float f, float Projection)
{
    precise vec3 Square = v * v;
    vec3 Error = fma(v, v, -Square);

    precise float XY = Square.x + Square.y;
    float Z = Square.z;
    precise float Sum = XY + Z;
    precise float ErrorXY = min(Square.x, Square.y) - (XY - max(Square.x, Square.y));
    precise float ErrorXYZ = min(XY, Z) - (Sum - max(XY, Z));

    precise float Low = Error.x + Error.y + Error.z + ErrorXY + ErrorXYZ;
    // 静界附近 f 可与 -1 抵消，低位须等到加完 KS 项才合入。
    precise float Flat = Sum - 1.0;
    precise float ErrorFlat = Sum < 1.0 ? Sum - (Flat + 1.0) : (Sum - Flat) - 1.0;
    precise float Norm = fma(f, Projection * Projection, Flat);
    return Norm + (Low + ErrorFlat);
}

// 在 KS 辅助正交标架中，把尚未归一化的观者方向写成 V = (s N, t)。
// 取 M = max(s, |t|)，把四根单位基矢同乘 sqrt(|V²|) / M，观者轴就等于 V / M。
// 趋近类光时，纵轴与时间轴趋于同一条零方向，两个横轴的长度趋于零。
struct ObserverLens {
    vec3 Axis;            // 纵轴 N，类空时由它确定视野分片
    float Scale;          // 三维接口为光学尺度，基础四维接口为中心光线的有符号接收量
    float Plus;           // 两条零方向 (±N, 1) 的权重，乘积为 Scale²
    float Minus;
};

// =============================================================================
// KS 零矢量正交化
// 三维模式的前三列对应局部 X、Y、Z 轴，最后一列是类时轴。
// 类时观者沿最后一列，类空观者沿前三列的 N 方向，最后一列为与观者正交的 H。
// 四维模式把传入的KN标架换到光线所用的度规，列序和尺度不变。
// =============================================================================
bool GetKSObserverFrame(vec3 X, KerrGeometry geo, int ObserverMode, bool isOutgoing,
                        out mat4 Frame_up, out ObserverLens Lens, out bool CameraSpacelike)
{
    CameraSpacelike = false;
    Lens = ObserverLens(vec3(0.0), 1.0, 1.0, 1.0);

    // 四维模式沿用外传标架。类空镜头前两列为横向空间轴，后两列为 H 和纵轴。
    if (ObserverMode == -1) {
        Frame_up = mat4(ie1_up, ie2_up, ie3_up, iU_up);
        // l是两套度规共用的零矢量。沿l修正四根轴，保持各轴之间的内积。
        if (geo.Fade.x != 1.0) {
            float PhysicalF = (geo.r - iQ2 * CONST_M * CONST_M) * geo.inv_sigma;
            for (int i = 0; i < 4; ++i)
                Frame_up[i] += 0.5 * (PhysicalF - geo.f) * dot(geo.l_down, Frame_up[i]) * geo.l_up;
        }

        // 镜头决定入射动量，接收量取相对实际 U 的投影 -P·U。
        if (iCameraVelocity.w != 0.0) {
            CameraSpacelike = iCameraVelocity.w > 0.0;
            Lens.Scale = iCameraVelocity.z;
        }
        else {
            CameraSpacelike = dot(Frame_up[3], LowerIndex(Frame_up[3], geo)) > 0.0;
            Lens.Scale = CameraSpacelike ? -1.0 : 1.0;
        }
        return true;
    }

    // 1. 静态方向 V = (0, 0, 0, 1)，伴轴 B = ((1-f)n, f)，两者正交且模方相反。
    //    在辅助标架中 V = (f n / 2, 1 - f / 2)，故 M = (1 + |1-f|) / 2。
    if (UsesStaticFrame(ObserverMode)) {
        vec4 N = vec4(geo.l_down.xyz, 0.0);
        vec4 V_up = vec4(0.0, 0.0, 0.0, 1.0);
        vec4 B_up = vec4((1.0 - geo.f) * N.xyz, geo.f);

        float NormSq = abs(1.0 - geo.f);
        float InvM = 2.0 / (1.0 + NormSq);
        CameraSpacelike = geo.f > 1.0;
        Lens.Axis = N.xyz;
        Lens.Scale = sqrt(NormSq) * InvM;
        Lens.Plus = InvM;
        Lens.Minus = NormSq * InvM;

        // 静界内由 B 担任类时轴 H。静界面上 V 和 B 重合，公式仍然有限。
        vec4 Longitudinal = (CameraSpacelike ? V_up : B_up) * InvM;
        Frame_up = Lens.Scale * mat4(1.0) + outerProduct(Longitudinal - Lens.Scale * N, N);
        Frame_up[3] = (CameraSpacelike ? B_up : V_up) * InvM;
        return true;
    }

    // 2. 由 l 的零模性质，E = I - f/2 l^mu l_nu 把平直正交基映到 KS 正交基。
    //    逆变换只需把减号换成加号。落体四速已经归一化，可直接做纯 boost。
    Frame_up = mat4(1.0) - 0.5 * geo.f * outerProduct(geo.l_up, geo.l_down);
    if (ObserverMode == 1) {
        vec4 U_up = GetFreeFallVelocity(X, geo, isOutgoing);
        if (U_up == vec4(114514.0)) return false;

        vec4 LocalU = U_up + 0.5 * geo.f * dot(geo.l_down, U_up) * geo.l_up;
        vec4 Correction = (Frame_up[3] + U_up) / (1.0 + LocalU.w);
        Frame_up += outerProduct(Correction, vec4(LocalU.xyz, 0.0));
        Frame_up[3] = U_up;
        return true;
    }

    // 3. 输入KS坐标三速dX/dt。把径向分量换成ds/dt，再求四速的模方。
    vec3 Velocity = (ObserverMode == 3) ? -iCameraVelocity.xyz : iCameraVelocity.xyz;
    Velocity = RadialFrameVector(Velocity, X, geo.a2, geo.r, geo.Fade.y);
    vec4 V_up = vec4(Velocity, 1.0);
    float Projection = dot(geo.l_down, V_up);
    float V_sq = ObserverNormSq(Velocity, geo.f, Projection);
    if (isnan(V_sq) || isinf(V_sq)) return false;

    vec4 LocalV = V_up + 0.5 * geo.f * Projection * geo.l_up;
    CameraSpacelike = V_sq > 0.0;
    if (!CameraSpacelike && LocalV.w < 0.0) {
        V_up = -V_up;
        LocalV = -LocalV;
    }

    float s = length(LocalV.xyz);
    float M = max(s, abs(LocalV.w));
    if (s > 0.0) {
        // 单精度除法的舍入会混入纵向光线的小分量，用单位长度约束修正一次。
        vec3 N = LocalV.xyz / s;
        Lens.Axis = N + (0.5 - 0.5 * dot(N, N)) * N;
    }
    Lens.Scale = sqrt(abs(V_sq)) / M;

    // 4. 较小的权重用乘积关系求出，避免在类光附近直接相减。
    //    只有类空方向保留负的 t，此时 H + U 对应较小的权重。
    float Large = (s + abs(LocalV.w)) / M;
    float Small = Lens.Scale * Lens.Scale / Large;
    Lens.Plus  = LocalV.w < 0.0 ? Small : Large;
    Lens.Minus = LocalV.w < 0.0 ? Large : Small;

    vec4 Observer = V_up / M;
    if (CameraSpacelike) {
        // 类空时 H = (t N, s) / M。只替换纵轴和时间轴，保留 U 的实际方向。
        vec4 N = vec4(Lens.Axis, 0.0);
        vec4 H_up = Frame_up * (vec4(LocalV.w * Lens.Axis, s) / M);
        Frame_up *= Lens.Scale;
        Frame_up += outerProduct(Observer - Frame_up * N, N);
        Frame_up[3] = H_up;
    } else {
        // 类时纯 boost 的三个空间轴也乘同一尺度，分母由 1 + gamma 变为 Scale + 1。
        Frame_up *= Lens.Scale;
        vec4 Correction = (Frame_up[3] + Observer) / (1.0 + Lens.Scale);
        Frame_up += outerProduct(Correction, vec4(LocalV.xyz / M, 0.0));
        Frame_up[3] = Observer;
    }
    return true;
}

// =============================================================================
// 相机视场。Fov 已经是水平半视角的正切。
// 类空观者用双曲距离 rho 代替针孔平面上的距离，三个分量共除以 cosh(rho)。
// =============================================================================
vec3 CameraViewDirection(vec2 FragUv, float Fov, vec2 Resolution, bool CameraSpacelike)
{
    if (!CameraSpacelike) return FragUvToDir(FragUv, Fov, Resolution);

    vec2 Screen = 2.0 * FragUv - 1.0;
    Screen.y *= Resolution.y / Resolution.x;
    Screen *= asinh(Fov);

    float rho = length(Screen);
    float Scale = rho > 0.0 ? tanh(rho) / rho : 1.0;
    return vec3(Scale * Screen, -1.0 / cosh(rho));
}

// 在相机标架中写成 P = (P_perp + u N, h)，沿两条未来零方向分别做 boost。
// 类光条件 h² - u² = |P_perp|²，正对纵轴时用它恢复较小的系数。
vec4 BoostPhotonMomentum(vec3 Transverse, float u, float h, ObserverLens Lens, KerrGeometry geo)
{
    float PerpSq = dot(Transverse, Transverse);
    float Plus  = u < 0.0 ? PerpSq / (h - u) : h + u;
    float Minus = u > 0.0 ? PerpSq / (h + u) : h - u;

    Plus  *= Lens.Plus;
    Minus *= Lens.Minus;
    vec3 Space = Lens.Scale * Transverse + 0.5 * (Plus - Minus) * Lens.Axis;
    vec4 P = vec4(Space, 0.5 * (Plus + Minus));

    // 从辅助正交标架转回 KS 系，同时降为协变动量。
    return vec4(P.xyz, -P.w) + 0.5 * geo.f * dot(geo.l_down, P) * geo.l_down;
}

// 类空镜头在 U 的正交补内转动。D 为相机后轴，c 的符号决定当前分片。
vec4 GetSpacelikeMomentum(vec3 ViewDir, mat3 CameraToLocal, ObserverLens Lens,
                          KerrGeometry geo, out float CameraEnergy)
{
    vec3 N = Lens.Axis;
    vec3 D = CameraToLocal[2];
    vec3 Screen = ViewDir.x * CameraToLocal[0] + ViewDir.y * CameraToLocal[1];
    float c = dot(D, N);
    float Along = dot(Screen, N);

    // 整个窗口共乘 |c|，不在分片交界处除以 c。c = 0 时只剩同一条零方向。
    float h = 1.0 - (c < 0.0 ? -Along : Along);
    float u = -ViewDir.z * c;
    CameraEnergy = -u * Lens.Scale;

    // 用双叉积取横向分量，镜头正对纵轴时不会留下 1 - |N|² 的舍入残差。
    vec3 Transverse = cross(N, cross(-h * D - abs(c) * Screen, N));
    if (UsesStaticFrame(iObserverMode)) {
        // 静态时 H_mu = (n, 0) / M，U_mu = (f n, f-1) / M，直接保留小的 P_t。
        float Sum = u < 0.0 ? dot(Transverse, Transverse) / (h - u) : h + u;
        float Pt = u * Lens.Minus;
        return vec4(Lens.Scale * Transverse + (Sum * Lens.Plus + Pt) * N, Pt);
    }
    return BoostPhotonMomentum(Transverse, u, h, Lens, geo);
}

// 将镜头方向转为相机事件处的协变四动量，同时记录接收量 -P_mu U^mu。
vec4 GetInitialMomentum(vec3 ViewDir, mat3 CameraToLocal, ObserverLens Lens,
                        KerrGeometry geo, mat4 Frame_up,
                        inout RayReceiver Receiver)
{
    if (iObserverMode == -1) {
        // 类空镜头的纵向分量从中心向外按 1/cosh(ρ) 减小。
        if (Receiver.Spacelike) {
            Receiver.Energy = -ViewDir.z * Lens.Scale;
            return LowerIndex(Frame_up * vec4(-ViewDir.xy, 1.0, -ViewDir.z), geo);
        }
        return LowerIndex(Frame_up * vec4(ViewDir, 1.0), geo);
    }

    if (Receiver.Spacelike) {
        return GetSpacelikeMomentum(ViewDir, CameraToLocal, Lens, geo, Receiver.Energy);
    }

    vec3 RayDir = CameraToLocal * ViewDir;
    vec3 N = Lens.Axis;
    if (UsesStaticFrame(iObserverMode)) {
        // 类时静态观者。仍用 1 - cos(theta) = |RayDir - n|² / 2 避免静界附近相消。
        vec3 Delta = RayDir - N;
        vec3 Transverse = Delta - dot(Delta, N) * N;
        float Parallel = 0.5 * dot(Delta, Delta) * Lens.Plus - Lens.Minus;
        return vec4(Parallel * N - Lens.Scale * Transverse, -Lens.Minus);
    }

    // 指定三速的类时观者。视线从相机指向景物，光子的空间动量与它反向。
    if (N != vec3(0.0)) {
        vec3 Transverse = cross(N, cross(-RayDir, N));
        return BoostPhotonMomentum(Transverse, -dot(RayDir, N), 1.0, Lens, geo);
    }

    // 自由落体或相对辅助标架静止时，直接使用已有的正交基。
    return LowerIndex(Frame_up * vec4(-RayDir, 1.0), geo);
}

// =============================================================================
// 调试初始动量。R 检查类光约束，G、B 显示局部方向或接收量的符号和大小。
// =============================================================================
vec3 DebugInitialMomentum(vec4 P_cov, KerrGeometry geo, mat4 Frame_up, RayReceiver Receiver)
{
    vec4 P_up = RaiseIndex(P_cov, geo);
    float norm_sq = dot(P_cov, P_up);
    float scale = dot(P_cov, P_cov);
    float valid = abs(norm_sq) < 1e-4 * scale ? 1.0 : 0.0;

    if (Receiver.Spacelike) {
        return vec3(valid, Receiver.Energy < 0.0 ? 1.0 : 0.0, min(1.0, abs(Receiver.Energy)));
    }

    // P_i = P_mu e_i^mu，直接投影到生成光线时使用的三根空间轴。
    vec3 P_local = vec3(transpose(Frame_up) * P_cov);

    vec3 Direction = P_local == vec3(0.0) ? vec3(0.0) : normalize(P_local);
    return vec3(valid, 0.5 + 0.5 * Direction.xy);
}

// 偏振轴加上任意倍光子动量，不改变 Walker-Penrose 常数。
// boost 后沿光子方向消去偏振轴的时间分量，波面上的作用就化为把光线转到新方向的旋转。
// 旋转四元数正比于 (D × V, 1 + 1/γ + D·V)，D 是 boost 前的光子空间方向除以时间分量。
vec4 PolarizationRotation(vec3 D, vec3 V, float InvGamma) {
    // 1 + D·V = (|D + V|² + 1/γ²) / 2，逆向接近光速时也不相消。
    vec3 Sum = D + V;
    float Real = InvGamma + 0.5 * (dot(Sum, Sum) + InvGamma * InvGamma);
    return normalize(vec4(cross(D, V), Real));
}

vec3 RotatePolarization(vec4 Q, vec3 Axis) {
    return Axis + 2.0 * cross(Q.xyz, cross(Q.xyz, Axis) + Q.w * Axis);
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

// 哈密顿方程。输入事件和协变动量S、a、Q²、坐标系和该点的geo。
// 返回dX/dλ、dP/dλ，同时补齐geo中的梯度。
State GetDerivativesAnalytic(State S, float PhysicalSpinA, float PhysicalQ2,
                             bool isOutgoing, inout KerrGeometry geo) {
    State deriv;
    
    vec3 grad_mu;
    ComputeGeometryGradients(S.X.xyz, PhysicalQ2, geo, grad_mu);
    
    float l_dot_P = dot(geo.l_up.xyz, S.P.xyz) + geo.l_up.w * S.P.w;
    
    vec4 P_flat = vec4(S.P.xyz, -S.P.w); 
    deriv.X = P_flat - geo.f * l_dot_P * geo.l_up;
    
    vec3 grad_A = (-2.0 * geo.r * geo.inv_r2_a2) * geo.inv_r2_a2 * geo.grad_r;
    
    float dirSign = isOutgoing ? -1.0 : 1.0;
    
    // 引入 dirSign 进行导数修正
    float rx_az = dirSign * geo.r * S.X.x - PhysicalSpinA * S.X.z;
    float rz_ax = dirSign * geo.r * S.X.z + PhysicalSpinA * S.X.x;
    
    vec3 d_num_lx = dirSign * S.X.x * geo.grad_r; 
    d_num_lx.x += dirSign * geo.r; 
    d_num_lx.z -= PhysicalSpinA;
    vec3 grad_lx = geo.inv_r2_a2 * d_num_lx + rx_az * grad_A;
    
    vec3 grad_ly = dirSign * grad_mu;
    
    vec3 d_num_lz = dirSign * S.X.z * geo.grad_r;
    d_num_lz.z += dirSign * geo.r;
    d_num_lz.x += PhysicalSpinA;
    vec3 grad_lz = geo.inv_r2_a2 * d_num_lz + rz_ax * grad_A;
    
    vec3 P_dot_grad_l = S.P.x * grad_lx + S.P.y * grad_ly + S.P.z * grad_lz;
    
    vec3 Force = 0.5 * ( (l_dot_P * l_dot_P) * geo.grad_f + (2.0 * geo.f * l_dot_P) * P_dot_grad_l );
    
    // 设n=∂X/∂r，q=∇r，q·n=1。Kerr-Schild动量p对应的坐标动量为p+(w'/2)(n·p)q。
    // 将哈密顿方程写回p，w''项抵消。对n求导时，平行于q的项在反对称积里也抵消。
    if (geo.Fade.y != 0.0)
    {
        float h = -geo.Fade.y / (2.0 + geo.Fade.y);
        float planar = geo.r * geo.inv_r2_a2;
        vec3 scale = vec3(planar, 1.0 / geo.r, planar);
        vec3 n = scale * S.X.xyz;
        vec3 d = scale * S.P.xyz;
        float radialSpeed = dot(geo.grad_r, deriv.X.xyz);
        float work = dot(n, Force) + dot(d, deriv.X.xyz);
        Force += h * (geo.grad_r * work - radialSpeed * d);
        deriv.X.xyz += (h * radialSpeed) * n;
    }

    deriv.P = vec4(Force, 0.0); 
    
    return deriv;
}

//检测试探步是否穿过奇环面。Rk4里小步的符号需要实时更新不然会被弹飞
float GetIntermediateSign(vec4 StartX, vec4 CurrentX, float CurrentSign, float PhysicalSpinA) {
    // y = 0 归入正半轴，起点或终点落在盘上时也只换侧一次。
    if ((StartX.y < 0.0) != (CurrentX.y < 0.0)) {
        float t = StartX.y / (StartX.y - CurrentX.y);
        float rho_cross = length(mix(StartX.xz, CurrentX.xz, t));
        if (rho_cross < abs(PhysicalSpinA)) {
            return -CurrentSign;
        }
    }
    return CurrentSign;
}

// RK4复用本步的k1。各节点按自己的r计算w和dw/dr，过盘时一并更新r的符号。
// 原地更新X、P、r_sign，输出终点的finalGeo，返回k4。
State StepGeodesicRK4_Optimized(
    inout vec4 X, inout vec4 P, 
    float E, float dt, 
    float PhysicalSpinA, float PhysicalQ2, inout float r_sign,
    bool isOutgoing,     
    out KerrGeometry finalGeo, 
    State k1
) {
    State s0 = State(X, P);
    // k2 Step
    State s1; 
    s1.X = s0.X + 0.5 * dt * k1.X; 
    s1.P = s0.P + 0.5 * dt * k1.P;
    float sign1 = GetIntermediateSign(s0.X, s1.X, r_sign, PhysicalSpinA);
    KerrGeometry geo1;
    ComputeRayGeometry(s1.X.xyz, PhysicalSpinA, PhysicalQ2, sign1, isOutgoing, geo1);
    State k2 = GetDerivativesAnalytic(s1, PhysicalSpinA, PhysicalQ2, isOutgoing, geo1);
    // k3 Step
    State s2; 
    s2.X = s0.X + 0.5 * dt * k2.X; 
    s2.P = s0.P + 0.5 * dt * k2.P;
    float sign2 = GetIntermediateSign(s0.X, s2.X, r_sign, PhysicalSpinA);
    KerrGeometry geo2;
    ComputeRayGeometry(s2.X.xyz, PhysicalSpinA, PhysicalQ2, sign2, isOutgoing, geo2);
    State k3 = GetDerivativesAnalytic(s2, PhysicalSpinA, PhysicalQ2, isOutgoing, geo2);
    // k4 Step
    State s3; 
    s3.X = s0.X + dt * k3.X; 
    s3.P = s0.P + dt * k3.P;
    float sign3 = GetIntermediateSign(s0.X, s3.X, r_sign, PhysicalSpinA);
    KerrGeometry geo3;
    ComputeRayGeometry(s3.X.xyz, PhysicalSpinA, PhysicalQ2, sign3, isOutgoing, geo3);
    State k4 = GetDerivativesAnalytic(s3, PhysicalSpinA, PhysicalQ2, isOutgoing, geo3);
    vec4 finalX = s0.X + (dt / 6.0) * (k1.X + 2.0 * k2.X + 2.0 * k3.X + k4.X);
    vec4 finalP = s0.P + (dt / 6.0) * (k1.P + 2.0 * k2.P + 2.0 * k3.P + k4.P);
    
    r_sign = GetIntermediateSign(s0.X, finalX, r_sign, PhysicalSpinA);
    ComputeRayGeometry(finalX.xyz, PhysicalSpinA, PhysicalQ2, r_sign, isOutgoing, finalGeo);
    ApplyHamiltonianCorrection(finalP, E, finalGeo);
    X = finalX;
    P = finalP;
    return k4;
}

// RK4 的端点导数同时用于三阶嵌入误差和下一步 k1，不增加每步求导次数。
void StepGeodesicAdaptive(
    inout vec4 X, inout vec4 P, float E, float dt, inout float NextStep,
    float a, float Q2, inout float r_sign, bool isOutgoing,
    float DistRing, float Tolerance, inout State k1, out KerrGeometry finalGeo
) {
    float PositionScaleSq = max(DistRing * DistRing, 1e-20);
    float MomentumScaleSq = max(dot(P, P), 1e-20);
    State k4 = StepGeodesicRK4_Optimized(X, P, E, dt, a, Q2, r_sign, isOutgoing, finalGeo, k1);
    State Endpoint = State(X, P);
    State k5 = GetDerivativesAnalytic(Endpoint, a, Q2, isOutgoing, finalGeo);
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

#define HAZE_STRENGTH           0.2    // 折射强度
#define HAZE_SCALE              5.2     // 噪声频率
#define HAZE_DENSITY_THRESHOLD  0.1     // 密度阈值
#define HAZE_LAYER_THICKNESS    0.8     // 厚度范围倍数
#define HAZE_RADIAL_EXPAND      0.8     // 径向范围倍数
#define HAZE_ROT_SPEED          0.2     // 盘热气旋转速度系数 (相对于开普勒速度)
#define HAZE_FLOW_SPEED         0.15     // 喷流速度系数
#define HAZE_PROBE_STEPS        10      // 试探步数
#define HAZE_STEP_SIZE          0.05    // 每步长度 (Rg)
#define HAZE_DEBUG_MASK         0       // 1 = 显示热气遮罩 Debug
#define HAZE_DEBUG_VECTOR       0       // 1 = 显示力场向量 Debug

#define HAZE_DISK_DENSITY_REF   (iBrightmut * 30.0) 
#define HAZE_JET_DENSITY_REF    (iJetBrightmut * 1.0)


//heat haze基本函数
// heat haze热浪折射，噪声准备
float HazeNoise01(vec3 p) {
    return PerlinNoise(p) * 0.5 + 0.5;
}

// 基础 3D 噪声采样
float GetBaseNoise(vec3 p)
{
    float baseScale = HAZE_SCALE * 0.4; 
    vec3 pos = p * baseScale;
    const mat3 rotNoise = mat3(
         0.80,  0.60,  0.00,
        -0.48,  0.64,  0.60,
        -0.36,  0.48, -0.80
    );
    pos = rotNoise * pos;

    float n1 = HazeNoise01(pos); 
    float n2 = HazeNoise01(pos * 3.0 + vec3(13.5, -2.4, 4.1));

    return n1 * 0.6 + n2 * 0.4; 
}

// 计算吸积盘热浪遮罩
float GetDiskHazeMask(vec3 pos_Rg, float InterRadius, float OuterRadius, float Thin, float Hopper)
{
    float r = length(pos_Rg.xz);
    float y = abs(pos_Rg.y);
    
    float GeometricThin = Thin + max(0.0, (r - 3.0) * Hopper);
    float diskThickRef = GeometricThin; 
    
    float boundaryY = max(0.2, diskThickRef * HAZE_LAYER_THICKNESS);
    
    float vMaskDisk = 1.0 - smoothstep(boundaryY * 0.5, boundaryY * 1.5, y);
    float rMaskDisk = smoothstep(InterRadius * 0.3, InterRadius * 0.8, r) * 
                      (1.0 - smoothstep(OuterRadius * HAZE_RADIAL_EXPAND * 0.75, OuterRadius * HAZE_RADIAL_EXPAND, r));
    
    return vMaskDisk * rMaskDisk;
}

// 计算喷流热浪遮罩
float GetJetHazeMask(vec3 pos_Rg, float InterRadius, float OuterRadius)
{
    float r = length(pos_Rg.xz);
    float y = abs(pos_Rg.y);
    float RhoSq = r * r;

    //核心半径估计 (Jet Core)
    float coreRadiusLimit = sqrt(2.0 * InterRadius * InterRadius + 0.03 * 0.03 * y * y);
    
    //外壳半径估计 (Jet Shell)
    // 对应 JetColor: Rho < 1.3 * InterRadius + 0.25 * Wid
    float shellRadiusLimit = 1.3 * InterRadius + 0.25 * y;
    
    // 取两者较大的作为热浪边界，并稍微膨胀以覆盖辉光
    float maxJetRadius = max(coreRadiusLimit, shellRadiusLimit) * 1.2;
    
    //垂直长度限制
    // 喷流在 OuterRadius 附近开始衰减
    float jLen = OuterRadius * 0.8;
    
    float rMaskJet = 1.0 - smoothstep(maxJetRadius * 0.8, maxJetRadius * 1.1, r);
    float hMaskJet = 1.0 - smoothstep(jLen * 0.75, jLen * 1.0, y);
    
    float startYMask = smoothstep(InterRadius * 0.5, InterRadius * 1.5, y);
    
    return rMaskJet * hMaskJet * startYMask;
}

// 包围盒检测优化
bool IsInHazeBoundingVolume(vec3 pos, float probeDist, float OuterRadius) {
    float maxR = OuterRadius * 1.2;
    float maxY = maxR; 
    float r = length(pos);
    if (r > maxR + probeDist) return false;
    return true;
}

// 计算热浪偏移力
vec3 GetHazeForce(vec3 pos_Rg, float time, float PhysicalSpinA, float PhysicalQ2, 
                  float InterRadius, float OuterRadius, float Thin, float Hopper,
                  float AccretionRate)
{
    //吸积盘热浪强度计算
    float dDens = HAZE_DISK_DENSITY_REF;
    float dLimitAbs = 20.0;
    float dFactorAbs = clamp((log(dDens/dLimitAbs)) / 2.302585, 0.0, 1.0);
    //喷流密度仅作参考
    float jDensRef = HAZE_JET_DENSITY_REF; 
    float dFactorRel = 1.0;
    if (jDensRef > 1e-20) dFactorRel = clamp((log(dDens/jDensRef)) / 2.302585, 0.0, 1.0);
    float diskHazeStrength = dFactorAbs * dFactorRel;

    //喷流热浪强度计算
    float jetHazeStrength = 0.0;
    float JetThreshold = 1e-2;
    
    if (AccretionRate >= JetThreshold)
    {
        float logRate = log(AccretionRate);
        float logMin  = log(JetThreshold);
        float logMax  = log(1.0);
        
        float intensity = clamp((logRate - logMin) / (logMax - logMin), 0.0, 1.0);
        jetHazeStrength = intensity;
    }

    //退出优化
    if (diskHazeStrength <= 0.001 && jetHazeStrength <= 0.001) return vec3(0.0);

    vec3 totalForce = vec3(0.0);
    float eps = 0.1;

    //循环周期计算
    float rotSpeedBase = 100.0 * HAZE_ROT_SPEED; 
    float jetSpeedBase = 50.0 * HAZE_FLOW_SPEED;
    
    // 计算内边缘角速度
    float ReferenceOmega = GetKeplerianAngularVelocity(6.0, 1.0, PhysicalSpinA, PhysicalQ2);
    
    //内圈每旋转一定圈数，噪声完成一次淡入淡出循环
    float AdaptiveFrequency = abs(ReferenceOmega * rotSpeedBase) / (2.0 * kPi * 5.14);
    
    AdaptiveFrequency = max(AdaptiveFrequency, 0.1);

    float flowTime = time * AdaptiveFrequency;
    
    float phase1 = fract(flowTime);
    float phase2 = fract(flowTime + 0.5);
    
    float weight1 = 1.0 - abs(2.0 * phase1 - 1.0);
    float weight2 = 1.0 - abs(2.0 * phase2 - 1.0);
    
    bool doLayer1 = weight1 > 0.05;
    bool doLayer2 = weight2 > 0.05;
    
    float wTotal = (doLayer1 ? weight1 : 0.0) + (doLayer2 ? weight2 : 0.0);
    float w1_norm = (doLayer1 && wTotal > 0.0) ? (weight1 / wTotal) : 0.0;
    float w2_norm = (doLayer2 && wTotal > 0.0) ? (weight2 / wTotal) : 0.0;

    // 时间偏移
    float t_offset1 = phase1 - 0.5;
    float t_offset2 = phase2 - 0.5;

    // 垂直漂移
    float VerticalDrift1 = t_offset1 * 1.0; 
    float VerticalDrift2 = t_offset2 * 1.0;
    
    //吸积盘热浪
    if (diskHazeStrength > 0.001)
    {
        float maskDisk = GetDiskHazeMask(pos_Rg, InterRadius, OuterRadius, Thin, Hopper);
        
        if (maskDisk > 0.001)
        {
            float r_local = length(pos_Rg.xz);
            float omega = GetKeplerianAngularVelocity(r_local, 1.0, PhysicalSpinA, PhysicalQ2);
            
            vec3 gradWorldCombined = vec3(0.0);
            float valCombined = 0.0;

            if (doLayer1)
            {
                float angle1 = omega * rotSpeedBase * t_offset1;
                float c1 = cos(angle1); float s1 = sin(angle1);
                vec3 pos1 = pos_Rg;
                pos1.x = pos_Rg.x * c1 - pos_Rg.z * s1;
                pos1.z = pos_Rg.x * s1 + pos_Rg.z * c1;
                
                float val1 = GetBaseNoise(pos1);
                float nx1 = GetBaseNoise(pos1 + vec3(eps, 0.0, 0.0));
                float ny1 = GetBaseNoise(pos1 + vec3(0.0, eps, 0.0));
                float nz1 = GetBaseNoise(pos1 + vec3(0.0, 0.0, eps));
                vec3 grad1 = vec3(nx1 - val1, ny1 - val1, nz1 - val1);
                
                vec3 gradWorld1;
                gradWorld1.x = grad1.x * c1 + grad1.z * s1;
                gradWorld1.y = grad1.y;
                gradWorld1.z = -grad1.x * s1 + grad1.z * c1;
                
                gradWorldCombined += gradWorld1 * w1_norm;
                valCombined += val1 * w1_norm;
            }
            
            if (doLayer2)
            {
                float angle2 = omega * rotSpeedBase * t_offset2;
                float c2 = cos(angle2); float s2 = sin(angle2);
                vec3 pos2 = pos_Rg;
                pos2.x = pos_Rg.x * c2 - pos_Rg.z * s2;
                pos2.z = pos_Rg.x * s2 + pos_Rg.z * c2;
                
                float val2 = GetBaseNoise(pos2);
                float nx2 = GetBaseNoise(pos2 + vec3(eps, 0.0, 0.0));
                float ny2 = GetBaseNoise(pos2 + vec3(0.0, eps, 0.0));
                float nz2 = GetBaseNoise(pos2 + vec3(0.0, 0.0, eps));
                vec3 grad2 = vec3(nx2 - val2, ny2 - val2, nz2 - val2);
                
                vec3 gradWorld2;
                gradWorld2.x = grad2.x * c2 + grad2.z * s2;
                gradWorld2.y = grad2.y;
                gradWorld2.z = -grad2.x * s2 + grad2.z * c2;
                
                gradWorldCombined += gradWorld2 * w2_norm;
                valCombined += val2 * w2_norm;
            }
            
            float cloud = max(0.0, valCombined - HAZE_DENSITY_THRESHOLD);
            cloud /= (1.0 - HAZE_DENSITY_THRESHOLD);
            cloud = pow(cloud, 1.5);
            
            totalForce += gradWorldCombined * maskDisk * cloud * diskHazeStrength;
        }
    }

    //喷流热浪
    if (jetHazeStrength > 0.001)
    {
        float maskJet = GetJetHazeMask(pos_Rg, InterRadius, OuterRadius);
        
        if (maskJet > 0.001)
        {
            float v_jet_mag = 0.9; 
            
            float dist1 = v_jet_mag * jetSpeedBase * t_offset1;
            float dist2 = v_jet_mag * jetSpeedBase * t_offset2;
            
            vec3 gradCombined = vec3(0.0);
            float valCombined = 0.0;
            
            if (doLayer1)
            {
                vec3 pos1 = pos_Rg;
                pos1.y -= sign(pos_Rg.y) * dist1;
                float val1 = GetBaseNoise(pos1);
                float nx1 = GetBaseNoise(pos1 + vec3(eps, 0.0, 0.0));
                float ny1 = GetBaseNoise(pos1 + vec3(0.0, eps, 0.0));
                float nz1 = GetBaseNoise(pos1 + vec3(0.0, 0.0, eps));
                vec3 grad1 = vec3(nx1 - val1, ny1 - val1, nz1 - val1);
                gradCombined += grad1 * w1_norm;
                valCombined += val1 * w1_norm;
            }
            
            if (doLayer2)
            {
                vec3 pos2 = pos_Rg;
                pos2.y -= sign(pos_Rg.y) * dist2;
                float val2 = GetBaseNoise(pos2);
                float nx2 = GetBaseNoise(pos2 + vec3(eps, 0.0, 0.0));
                float ny2 = GetBaseNoise(pos2 + vec3(0.0, eps, 0.0));
                float nz2 = GetBaseNoise(pos2 + vec3(0.0, 0.0, eps));
                vec3 grad2 = vec3(nx2 - val2, ny2 - val2, nz2 - val2);
                gradCombined += grad2 * w2_norm;
                valCombined += val2 * w2_norm;
            }
            
            float cloud = max(0.0, valCombined - 0.3-0.7*HAZE_DENSITY_THRESHOLD); // 喷流的heat haze相比吸积盘需要更多空隙，不然看着怪
            cloud /= clamp((1.0 - 0.3-0.7*HAZE_DENSITY_THRESHOLD),0.0,1.0);
            cloud = pow(cloud, 1.5);
            
            totalForce += gradCombined * maskJet * cloud * jetHazeStrength;
        }
    }

    return totalForce;
}



// 沿途按从近到远的次序合成。即使 1 - T 已舍入为 1，后方的亮星仍可能可见。
struct RayColor {
    vec3 Radiance;
    float Transmission;   // 剩余透射率 T，初值为 1，严格为 0 才能停止追光
};

// Emission 已包含本段的发射权重。盘和喷流的发射与消光可以独立调节。
void AddLayer(inout RayColor Result, vec3 Emission, float Opacity) {
    Result.Radiance += Result.Transmission * Emission;
    Result.Transmission *= 1.0 - clamp(Opacity, 0.0, 1.0);
}

// 红化只改变各通道的比例，总亮度按绿色通道衰减。
// 先约去三个通道共有的 T 次幂，避免拿接近零的累计亮度作除数。
vec3 ReddenedEmission(vec3 Emission, float T, float Reddening, float Saturation) {
    float Peak = max(Emission.r, max(Emission.g, Emission.b));
    if (Peak <= 0.0 || T <= 0.0) return vec3(0.0);

    vec3 Exponent = vec3(1.0, 1.0 + 2.0 * Reddening, 1.0 + 5.0 * Reddening);
    float Common = min(Exponent.r, min(Exponent.g, Exponent.b));
    vec3 Weight = (Emission / Peak) * pow(vec3(T), Exponent - Common);
    float Sum = dot(Weight, vec3(1.0));
    if (Sum == 0.0) return vec3(0.0);

    vec3 Color = Weight / Sum;
    if (Saturation != 0.0) {
        // 保持原有的 R、G、B 逐通道更新顺序。
        Color.r *= pow(3.0 * Color.r, Saturation);
        Color.g *= pow(3.0 * Color.g / dot(Color, vec3(1.0)), Saturation);
        Color.b *= pow(3.0 * Color.b / dot(Color, vec3(1.0)), Saturation);
    }
    return Color * (dot(Emission, vec3(1.0)) * pow(T, Exponent.g));
}

RayColor DiskColor(RayColor BaseColor, vec4 RayPos, vec4 LastRayPos,
               vec4 iP_cov, vec4 lastiP_cov, float iE_obs, RayReceiver Receiver,
               float InterRadius, float OuterRadius, float Thin, float Hopper, float Brightmut, float Darkmut, float Reddening, float Saturation, float DiskTemperatureArgument,
               float BlackbodyIntensityExponent, float RedShiftColorExponent, float RedShiftIntensityExponent,
               float PeakTemperature, float ShiftMax, 
               float PhysicalSpinA, 
               float PhysicalQ2, bool isoutgoing,
               float ThetaInShell,
               inout float RayMarchPhase,
               vec2 WP_CamX, vec2 WP_CamY, inout vec2 StokesQU
               ) 
{
    RayColor CurrentResult = BaseColor;
    //第一次剔除
    float MaxDiskHalfHeight = Thin + max(0.0, Hopper * OuterRadius) + 2.0; 
    if (LastRayPos.y > MaxDiskHalfHeight && RayPos.y > MaxDiskHalfHeight) return BaseColor;//从盘面上下掠过
    if (LastRayPos.y < -MaxDiskHalfHeight && RayPos.y < -MaxDiskHalfHeight) return BaseColor;

    vec2 P0 = LastRayPos.xz;
    vec2 P1 = RayPos.xz;
    vec2 V  = P1 - P0;
    float LenSq = dot(V, V);
    float t_closest = (LenSq > 1e-8) ? clamp(-dot(P0, V) / LenSq, 0.0, 1.0) : 0.0;
    vec2 ClosestPoint = P0 + V * t_closest;
    if (dot(ClosestPoint, ClosestPoint) > (OuterRadius * 1.1) * (OuterRadius * 1.1)) return BaseColor;//与赤道交点过远

    vec3 StartPos = LastRayPos.xyz; 
    vec3 EndPos   = RayPos.xyz;
    vec3 ChordDelta = EndPos - StartPos;
    vec3 ChordDir = length(ChordDelta) > 1e-8 ? normalize(ChordDelta) : vec3(0.0, 1.0, 0.0);
    
    // --- 【新增：利用局域度规计算空间固有距离（Proper Distance）】 ---
    vec3 MidPos = 0.5 * (StartPos + EndPos);
    KerrGeometry geo_mid;
    // 使用原始输入系下的 Geometry 评估中点度规项
    ComputeGeometryScalars(MidPos, PhysicalSpinA, PhysicalQ2, 1.0, 1.0, isoutgoing, geo_mid);
    float l_dot_dx = dot(geo_mid.l_down.xyz, ChordDelta);
    // dl = sqrt( |dx|^2 + f * (l . dx)^2 )
    float proper_dist = sqrt(max(1e-9, dot(ChordDelta, ChordDelta) + geo_mid.f * l_dot_dx * l_dot_dx));

    float StartTimeLag = LastRayPos.w;
    float EndTimeLag   = RayPos.w;

    float R_Start = KerrSchildRadius(StartPos, PhysicalSpinA, 1.0);
    float R_End   = KerrSchildRadius(RayPos.xyz, PhysicalSpinA, 1.0);
    if (max(R_Start, R_End) < InterRadius * 0.9) return BaseColor;

    // 将原本的 StepLength 依赖彻底替换为计算出的物理固有距离
    float TotalDist = proper_dist; 
    float TraveledDist = 0.0;
    
    int SafetyLoopCount = 0;
    const int MaxLoops = 114514; 
    
    while (TraveledDist < TotalDist && SafetyLoopCount < MaxLoops)
    {
        if (CurrentResult.Transmission <= 0.0) break;
        SafetyLoopCount++;

        vec3 CurrentPos = mix(StartPos, EndPos, clamp(TraveledDist / max(1e-9, TotalDist), 0.0, 1.0));
        float DistanceToBlackHole = length(CurrentPos); 
        
        float SmallStepBoundary = max(OuterRadius, 12.0);
        float StepSize = 1.0; 
        //吸积盘的噪声频率越中心越高，这需要子采样步长越中心越小
        StepSize *= 0.15 + 0.25 * min(max(0.0, 0.5 * (0.5 * DistanceToBlackHole / max(10.0 , SmallStepBoundary) - 1.0)), 1.0);
        if ((DistanceToBlackHole) >= 2.0 * SmallStepBoundary) StepSize *= DistanceToBlackHole;
        else if ((DistanceToBlackHole) >= 1.0 * SmallStepBoundary) StepSize *= ((1.0 + 0.25 * max(DistanceToBlackHole - 12.0, 0.0)) * (2.0 * SmallStepBoundary - DistanceToBlackHole) + DistanceToBlackHole * (DistanceToBlackHole - SmallStepBoundary)) / SmallStepBoundary;
        else StepSize *= min(1.0 + 0.25 * max(DistanceToBlackHole - 12.0, 0.0), DistanceToBlackHole);
        
        StepSize = max(0.01, StepSize); 

        float DistToNextSample = RayMarchPhase * StepSize;
        float NextTarget = min(TotalDist, TraveledDist + DistToNextSample);

        vec3 PosPrev = mix(StartPos, EndPos, clamp(TraveledDist / max(1e-9, TotalDist), 0.0, 1.0));//关于系和插值，一定要先插值后换到ingoing系，因为原始大步所在系的自适应，传入大步曲线一定在原系更接近直线
        vec3 PosNext = mix(StartPos, EndPos, clamp(NextTarget / max(1e-9, TotalDist), 0.0, 1.0));

        bool crossed = (PosPrev.y * PosNext.y < 0.0);
        bool shouldSample = false;
        vec3 SamplePos = PosNext;
        crossed = false;
        //子步进相位通过RayMarchPhase跨大步传递
        //这里是薄盘优化
        if (crossed)
        {
            float t_cross = abs(PosPrev.y) / max(1e-9, abs(PosPrev.y) + abs(PosNext.y));
            vec3 CPoint = mix(PosPrev, PosNext, t_cross);
            
            SamplePos = CPoint + min(Thin, length(CPoint - PosPrev)) * ChordDir * (-1.0 + 2.0 * RandomStep(10000.0 * (CPoint.zx / OuterRadius), fract(iTime * 1.0 + 0.5)));
            shouldSample = true;
            
            RayMarchPhase = 1.0;
            TraveledDist = NextTarget; 
        }
        else
        {
            if (NextTarget < TotalDist)
            {
                SamplePos = PosNext;
                shouldSample = true;
                RayMarchPhase = 1.0;
                TraveledDist = NextTarget;
            }
            else
            {
                float DistanceTraveled = TotalDist - TraveledDist;
                RayMarchPhase -= DistanceTraveled / StepSize;
                if (RayMarchPhase < 0.0) RayMarchPhase = 0.0;
                TraveledDist = TotalDist;
            }
        }

        if (shouldSample)
        {
            float TimeInterpolant = min(1.0, TraveledDist / max(1e-9, TotalDist));
            float CurrentRayTimeLag = mix(StartTimeLag, EndTimeLag, TimeInterpolant);
            //子采样的插值是线性的
            vec4 Sample_X = vec4(SamplePos, CurrentRayTimeLag);
            vec4 Sample_P_cov = mix(lastiP_cov, iP_cov, TimeInterpolant);
            
            if (isoutgoing) {//吸积盘位置定义在ingoing系，插值坐标需要换到ingoing系
                transformKerrSchild_YSpin(Sample_X, 1.0, Sample_P_cov, 0.5, PhysicalSpinA, PhysicalQ2, true);
            }
            
            SamplePos = Sample_X.xyz;
            float EmissionTime = iBlackHoleTime + Sample_X.w;

            float PosR = KerrSchildRadius(SamplePos, PhysicalSpinA, 1.0);
            float PosY = SamplePos.y;
            
            float GeometricThin = Thin + max(0.0, (length(SamplePos.xz) - 3.0) * Hopper);//漏斗形状大致轮廓
            float InterCloudEffectiveRadius = (PosR - InterRadius) / min(OuterRadius - InterRadius, 12.0);//内层整体自转云轮廓
            float InnerCloudBound = max(GeometricThin, Thin * 1.0) * max(0.0, 1.0 - 5.0 * pow(InterCloudEffectiveRadius, 2.0));
            float UnionBound = max(GeometricThin * 1.5, max(0.0, InnerCloudBound));//1.5为厚度扰动留余地

            if (abs(PosY) < UnionBound && PosR < OuterRadius && PosR > InterRadius)//再剔除
            {
                 

                 float NoiseLevel = max(0.0, 2.0 - 0.6 * GeometricThin);
                 float x = (PosR - InterRadius) / max(1e-6, OuterRadius - InterRadius);
                 float a_param = max(1.0, (OuterRadius - InterRadius) / 10.0);
                 float EffectiveRadius = (-1.0 + sqrt(max(0.0, 1.0 + 4.0 * a_param * a_param * x - 4.0 * x * a_param))) / (2.0 * a_param - 2.0);
                 if(a_param == 1.0) EffectiveRadius = x;
                 
                 float DenAndThiFactor = Shape(EffectiveRadius, 0.9, 1.5);//这个曲线在漏斗基础上控制形状曲线
                 float ThicknessCap = max(1e-6, GeometricThin * DenAndThiFactor);
                 if (abs(PosY) < max(ThicknessCap, InnerCloudBound)) {
                     KerrGeometry geo_emit;
                     ComputeGeometryScalars(SamplePos, PhysicalSpinA, PhysicalQ2, 1.0, 1.0, false, geo_emit);
                     vec4 Sample_P_up = RaiseIndex(Sample_P_cov, geo_emit);
                     vec3 local_Dir = normalize(Sample_P_up.xyz);
                     float RotPosR_ForThick = PosR + 0.25 / 3.0 * EmissionTime;
                     float PosLogTheta_ForThick = Vec2ToTheta(SamplePos.zx, vec2(cos(-2.0 * log(max(1e-6, PosR))), sin(-2.0 * log(max(1e-6, PosR)))));
                     float ThickNoise = GenerateAccretionDiskNoise(vec3(1.5 * PosLogTheta_ForThick, RotPosR_ForThick, 0.0), -0.7 + NoiseLevel, 1.3 + NoiseLevel, 80.0);//噪声层级是对数增长的
                     float PerturbedThickness = max(1e-6, GeometricThin * DenAndThiFactor * (0.4 + 0.6 * clamp(GeometricThin - 0.5, 0.0, 2.5) / 2.5 + (1.0 - (0.4 + 0.6 * clamp(GeometricThin - 0.5, 0.0, 2.5) / 2.5)) * SoftSaturate(ThickNoise)));//扰动厚度让薄盘好看
                     
                     if ((abs(PosY) < PerturbedThickness) || (abs(PosY) < InnerCloudBound))//再剔除
                     {
                         float AngularVelocity = GetKeplerianAngularVelocity(max(InterRadius, PosR), 1.0, PhysicalSpinA, PhysicalQ2);//切向始终按照圆轨道角速度
                         //为防止拧紧，这里的处理方式是沿特定螺线下落，但是这在远处退化为径向下落，所以后文在远处叠加了整体自转密度波悬臂，后续可能学se在远处换成分层自转过渡。下面的螺线使得恒定径向速度下切向始终是当地圆轨道速度
                         float u = sqrt(max(1e-6, PosR));
                         float k_cubed = PhysicalSpinA * 0.70710678;
                         float SpiralTheta;
                         if (abs(k_cubed) < 0.001 * u * u * u) {
                             float inv_u = 1.0 / u; float eps3 = k_cubed * pow(inv_u, 3.0);
                             SpiralTheta = -16.9705627 * inv_u * (1.0 - 0.25 * eps3 + 0.142857 * eps3 * eps3);
                         } else {
                             float k = sign(k_cubed) * pow(abs(k_cubed), 0.33333333);
                             float logTerm = (PosR - k*u + k*k) / max(1e-9, pow(u+k, 2.0));
                             SpiralTheta = (5.6568542 / k) * (0.5 * log(max(1e-9, logTerm)) + 1.7320508 * (atan(2.0*u - k, 1.7320508 * k) - 1.5707963));
                         }
                         float PosTheta = Vec2ToTheta(SamplePos.zx, vec2(cos(-SpiralTheta), sin(-SpiralTheta)));
                         float PosLogarithmicTheta = Vec2ToTheta(SamplePos.zx, vec2(cos(-2.0 * log(max(1e-6, PosR))), sin(-2.0 * log(max(1e-6, PosR)))));
                         
                         float inv_r = 1.0 / max(1e-6, PosR);
                         float inv_r2 = inv_r * inv_r;
                         float V_pot = inv_r - (PhysicalQ2) * inv_r2;
                         
                         float g_tt = -(1.0 - V_pot);
                         float g_tphi = -PhysicalSpinA * V_pot; 
                         float g_phiphi = PosR * PosR + PhysicalSpinA * PhysicalSpinA + PhysicalSpinA * PhysicalSpinA * V_pot;
                         float norm_metric = g_tt + 2.0 * AngularVelocity * g_tphi + AngularVelocity * AngularVelocity * g_phiphi;
                         
                         float min_norm = -0.01; 
                         float u_t = inversesqrt(max(abs(min_norm), -norm_metric));
                         
                         float P_phi = - SamplePos.x * Sample_P_cov.z + SamplePos.z * Sample_P_cov.x;
                         float E_emit = u_t * (iE_obs - AngularVelocity * P_phi);
                         float FreqRatio = CameraFrequencyRatio(Receiver.Energy, E_emit, 1e-6); // 对于圆轨道可以解析计算频移
                     
                         float DiskTemperature = pow(DiskTemperatureArgument * pow(1.0 / max(1e-6, PosR), 3.0) * max(1.0 - sqrt(InterRadius / max(1e-6, PosR)), 0.000001), 0.25);//标准薄盘温度
                         float VisionTemperature = DiskTemperature * pow(FreqRatio, RedShiftColorExponent); //黑体谱蓝移还是黑体谱
                         float BrightWithoutRedshift = 0.05 * min(OuterRadius / (1000.0), 1000.0 / OuterRadius) + 0.55 / exp(5.0 * EffectiveRadius) * mix(0.2 + 0.8 * abs(local_Dir.y), 1.0, clamp(GeometricThin - 0.8, 0.2, 1.0)); //对中等厚度盘亮度的修正，额外的温度衰减，减弱薄盘侧视亮度
                         BrightWithoutRedshift *= pow(DiskTemperature / PeakTemperature, BlackbodyIntensityExponent); 
                         
                         float RotPosR = PosR + 0.25 / 3.0 * EmissionTime;
                         float Density = DenAndThiFactor;
                         vec4 SampleColor = vec4(0.0);
                     
                         if (abs(PosY) < PerturbedThickness)
                         {
                             float Levelmut = 0.91 * log(1.0 + (0.06 / 0.91 * max(0.0, min(1000.0, PosR) - 10.0)));
                             float Conmut = 80.0 * log(1.0 + (0.1 * 0.06 * max(0.0, min(1000000.0, PosR) - 10.0)));
                             
                             SampleColor = vec4(GenerateAccretionDiskNoise(vec3(0.1 * RotPosR, 0.1 * PosY, 0.02 * pow(OuterRadius, 0.7) * PosTheta), NoiseLevel + 2.0 - Levelmut, NoiseLevel + 4.0 - Levelmut, 80.0 - Conmut)); //基本的螺线内流云
                             
                             if(PosTheta + kPi < 0.1 * kPi) {//环向缝合
                                 SampleColor *= (PosTheta + kPi) / (0.1 * kPi);
                                 SampleColor += (1.0 - ((PosTheta + kPi) / (0.1 * kPi))) * vec4(GenerateAccretionDiskNoise(vec3(0.1 * RotPosR, 0.1 * PosY, 0.02 * pow(OuterRadius, 0.7) * (PosTheta + 2.0 * kPi)), NoiseLevel + 2.0 - Levelmut, NoiseLevel + 4.0 - Levelmut, 80.0 - Conmut));
                             }
                             
                             if(PosR > max(0.15379 * OuterRadius, 0.15379 * 64.0)) {//密度波悬臂，整体自转
                                 float TimeShiftedRadiusTerm = PosR * (4.65114e-6) - 0.1 / 3.0 * EmissionTime;
                                 float Spir = (GenerateAccretionDiskNoise(vec3(0.1 * (TimeShiftedRadiusTerm - 0.08 * OuterRadius * PosLogarithmicTheta), 0.1 * PosY, 0.02 * pow(OuterRadius, 0.7) * PosLogarithmicTheta), NoiseLevel + 2.0 - Levelmut, NoiseLevel + 3.0 - Levelmut, 80.0 - Conmut)); 
                                 if(PosLogarithmicTheta + kPi < 0.1 * kPi) {
                                     Spir *= (PosLogarithmicTheta + kPi) / (0.1 * kPi);
                                     Spir += (1.0 - ((PosLogarithmicTheta + kPi) / (0.1 * kPi))) * (GenerateAccretionDiskNoise(vec3(0.1 * (TimeShiftedRadiusTerm - 0.08 * OuterRadius * (PosLogarithmicTheta + 2.0 * kPi)), 0.1 * PosY, 0.02 * pow(OuterRadius, 0.7) * (PosLogarithmicTheta + 2.0 * kPi)), NoiseLevel + 2.0 - Levelmut, NoiseLevel + 3.0 - Levelmut, 80.0 - Conmut));
                                 }
                                 SampleColor *= (mix(1.0, clamp(0.7 * Spir * 1.5 - 0.5, 0.0, 3.0), 0.5 + 0.5 * max(-1.0, 1.0 - exp(-1.5 * 0.1 * (100.0 * PosR / max(OuterRadius, 64.0) - 20.0)))));
                             }
                     
                             float VerticalMixFactor = max(0.0, (1.0 - abs(PosY) / PerturbedThickness)); //密度向两侧递减
                             Density *= 0.7 * VerticalMixFactor * Density;
                             SampleColor.xyz *= Density * 1.4;
                             SampleColor.a *= (Density) * (Density) / 0.3;
                             
                             float RelHeight = clamp(abs(PosY) / PerturbedThickness, 0.0, 1.0);
                             SampleColor.xyz *= max(0.0, (0.2 + 2.0 * sqrt(max(0.0, RelHeight * RelHeight + 0.001))));//中心加深，表面增亮
                         }
                         //光子环增亮增蓝
                         SampleColor.xyz *= 1.0 + clamp(iPhotonRingBoost, 0.0, 10.0) * clamp(0.3 * ThetaInShell - 0.1, 0.0, 1.0);
                         VisionTemperature *= 1.0 + clamp(iPhotonRingColorTempBoost, 0.0, 10.0) * clamp(0.3 * ThetaInShell - 0.1, 0.0, 1.0);
                         //内层整体自转云
                         float InnerAngVel = GetKeplerianAngularVelocity(max(3.0, InterRadius), 1.0, PhysicalSpinA, PhysicalQ2);
                         float InnerCloudTimePhase = kPi / (kPi / max(1e-6, InnerAngVel)) * EmissionTime; 
                         float InnerRotArg = 0.666666 * InnerCloudTimePhase;
                         float PosThetaForInnerCloud = Vec2ToTheta(SamplePos.zx, vec2(cos(InnerRotArg), sin(InnerRotArg)));
                     
                         if (abs(PosY) < InnerCloudBound) 
                         {
                             float DustIntensity = max(1.0 - pow(PosY / (GeometricThin * max(1.0 - 5.0 * pow(InterCloudEffectiveRadius, 2.0), 0.0001)), 2.0), 0.0);
                             if (DustIntensity > 0.0) {
                                 float DustNoise = GenerateAccretionDiskNoise(vec3(1.5 * fract((1.5 * PosThetaForInnerCloud + InnerCloudTimePhase) / 2.0 / kPi) * 2.0 * kPi, PosR, PosY), 0.0, 6.0, 80.0);
                                 
                                 float BlendWidth = 0.1 * kPi; 
                                 if (PosThetaForInnerCloud + kPi < BlendWidth) {
                                     float BlendFactor = (PosThetaForInnerCloud + kPi) / BlendWidth;
                                     
                                     float WrappedTheta = PosThetaForInnerCloud + 2.0 * kPi;
                                     float DustNoiseWrapped = GenerateAccretionDiskNoise(vec3(1.5 * fract((1.5 * WrappedTheta + InnerCloudTimePhase) / 2.0 / kPi) * 2.0 * kPi, PosR, PosY), 0.0, 6.0, 80.0);
                                     
                                     DustNoise = mix(DustNoiseWrapped, DustNoise, BlendFactor);
                                 }
                                 
                                 float DustVal = DustIntensity * DustNoise;
                                 SampleColor += 0.02 * vec4(vec3(DustVal), 0.2 * DustVal) * sqrt(max(0.0, 1.0001 - local_Dir.y * local_Dir.y));
                             }
                         }
                     
                         SampleColor.xyz *= BrightWithoutRedshift * KelvinToRgb(VisionTemperature); 
                         SampleColor.xyz *= min(pow(FreqRatio, RedShiftIntensityExponent), ShiftMax); 
                         SampleColor.xyz *= min(1.0, 1.3 * (OuterRadius - PosR) / (OuterRadius - InterRadius)); //内侧增亮
                         SampleColor.a   *= 0.125;
                         
                         // 1. 计算 DilutionOuterRadius 并替换 BoostFactor 中的 OuterRadius
                         float DilutionOuterRadius = mix(min(OuterRadius, 25.0), OuterRadius, smoothstep(6.0, max(0.05 * OuterRadius, 12.0), PosR));//posr较小时等效外径为25
                         vec4 BoostFactor = max(//很薄的盘增亮      漏斗盘减暗
                            mix(vec4(5.0 / (max(Thin, 0.2) + (0.0 + Hopper * 0.5) * DilutionOuterRadius)), vec4(vec3(0.3 + 0.7 * 5.0 / (Thin + (0.0 + Hopper * 0.5) * DilutionOuterRadius)), 1.0), 0.0),
                                       //厚盘增亮
                            mix(vec4(100.0 / DilutionOuterRadius), vec4(vec3(0.3 + 0.7 * 100.0 / DilutionOuterRadius), 1.0), exp(-pow(20.0 * PosR / DilutionOuterRadius, 2.0)))
                         );
                         SampleColor *= BoostFactor;
                         
                         // 2. 计算内圈增亮参数
                         float InnerBrightenFac = mix(3.0, 2.0, clamp((OuterRadius - 50.0) / 50.0, 0.0, 1.0));
                         float InnerBrightenRatio = 1.0 - clamp(6.0 * (PosR - InterRadius) / (OuterRadius - InterRadius), 0.0, 1.0);
                         InnerBrightenRatio *= InnerBrightenRatio;
                         
                         // 3. 分层应用颜色与透明度的微调 
                         //                                     顶视增亮                 当                             密度低
                         SampleColor.xyz *= mix(1.0, max(1.0, abs(local_Dir.y) / 0.2), clamp(0.3 - 0.6 * (PerturbedThickness / max(1e-6, Density) - 1.0), 0.0, 0.3));
                         //非常薄盘的亮度补偿
                         SampleColor.xyz *= 1.0 + 1.2 * max(0.0, max(0.0, min(1.0, 3.0 - 2.0 * Thin)) * min(0.5, 1.0 - 5.0 * Hopper));
                     
                         SampleColor.xyz *= Brightmut * (1.0 + InnerBrightenFac * InnerBrightenRatio);
                         SampleColor.a   *= Darkmut * (1.0 + (1.0 + InnerBrightenFac) * InnerBrightenRatio);
                         
                         ApplyEmissionSign(SampleColor, E_emit, Receiver.Energy);
                     
                         vec4 StepColor = SampleColor * StepSize;
                     
                         if (Receiver.Polarization != 0) {//计算偏振
                             float chi = -0.7; 
                             float cosChi = cos(chi);
                             float sinChi = sin(chi);
                             
                             vec4 B_tor = vec4(-SamplePos.z, 0.0, SamplePos.x, 0.0);
                             vec4 B_rad = vec4(SamplePos.x, SamplePos.y, SamplePos.z, 0.0);
                             vec4 B_up = normalize(B_tor) * cosChi + normalize(B_rad) * sinChi;
                             B_up.w = 0.0;
                         
                             vec4 u_up_fluid = vec4(AngularVelocity * (-SamplePos.z), 0.0, AngularVelocity * SamplePos.x, 1.0) * u_t;
                         
                             vec4 p_up = Sample_P_up;
                         
                             vec4 f_down;
                             f_down.x =  det3(u_up_fluid.yzw, p_up.yzw, B_up.yzw);
                             f_down.y = -det3(u_up_fluid.xzw, p_up.xzw, B_up.xzw);
                             f_down.z =  det3(u_up_fluid.xyw, p_up.xyw, B_up.xyw);
                             f_down.w = -det3(u_up_fluid.xyz, p_up.xyz, B_up.xyz);
                         
                             float f_norm = sqrt(max(1e-12, abs(dot(RaiseIndex(f_down, geo_emit), f_down))));
                             f_down /= f_norm;
                         
                             vec4 Emit_X = vec4(SamplePos, EmissionTime);
                             vec2 WP_emit = GetWalkerPenrose(Emit_X, Sample_P_cov, f_down, PhysicalSpinA, PhysicalQ2, PosR);
                             
                             vec2 ScreenAmps = SolvePolarization(WP_emit, WP_CamX, WP_CamY);
                             
                             float weight = (SampleColor.r + SampleColor.g + SampleColor.b) * StepSize * CurrentResult.Transmission;
                             StokesQU.x += (ScreenAmps.x * ScreenAmps.x - ScreenAmps.y * ScreenAmps.y) * weight;
                             StokesQU.y += (2.0 * ScreenAmps.x * ScreenAmps.y) * weight;
                         }
                     
                         CurrentResult.Radiance += ReddenedEmission(StepColor.rgb, CurrentResult.Transmission,
                                                                    Reddening, Saturation);
                         CurrentResult.Transmission *= 1.0 - clamp(StepColor.a, 0.0, 1.0);
                     }
                 }
            }
        }
    }
    return CurrentResult;
}
RayColor DiskColorPhy(RayColor BaseColor, vec4 RayPos, vec4 LastRayPos,
               vec4 iP_cov, vec4 lastiP_cov, float iE_obs, RayReceiver Receiver,
               float InterRadius, float OuterRadius, float Thin, float Hopper, float Brightmut, float Darkmut, float Reddening, float Saturation, float DiskTemperatureArgument,
               float BlackbodyIntensityExponent, float RedShiftColorExponent, float RedShiftIntensityExponent,
               float PeakTemperature, float ShiftMax, 
               float PhysicalSpinA, 
               float PhysicalQ2, bool isoutgoing,
               float ThetaInShell,
               inout float RayMarchPhase,
               vec2 WP_CamX, vec2 WP_CamY, inout vec2 StokesQU
               ) 
{
    RayColor CurrentResult = BaseColor;

    float MaxDiskHalfHeight = Thin + max(0.0, Hopper * OuterRadius) + 2.0; 
    if (LastRayPos.y > MaxDiskHalfHeight && RayPos.y > MaxDiskHalfHeight) return BaseColor;
    if (LastRayPos.y < -MaxDiskHalfHeight && RayPos.y < -MaxDiskHalfHeight) return BaseColor;

    vec2 P0 = LastRayPos.xz;
    vec2 P1 = RayPos.xz;
    vec2 V  = P1 - P0;
    float LenSq = dot(V, V);
    float t_closest = (LenSq > 1e-8) ? clamp(-dot(P0, V) / LenSq, 0.0, 1.0) : 0.0;
    vec2 ClosestPoint = P0 + V * t_closest;
    if (dot(ClosestPoint, ClosestPoint) > (OuterRadius * 1.1) * (OuterRadius * 1.1)) return BaseColor;

    vec3 StartPos = LastRayPos.xyz; 
    vec3 EndPos   = RayPos.xyz;
    vec3 ChordDelta = EndPos - StartPos;
    vec3 ChordDir = length(ChordDelta) > 1e-8 ? normalize(ChordDelta) : vec3(0.0, 1.0, 0.0);

    // --- 【同步：利用局域度规计算空间固有距离（Proper Distance）】 ---
    vec3 MidPos = 0.5 * (StartPos + EndPos);
    KerrGeometry geo_mid;
    ComputeGeometryScalars(MidPos, PhysicalSpinA, PhysicalQ2, 1.0, 1.0, isoutgoing, geo_mid);
    float l_dot_dx = dot(geo_mid.l_down.xyz, ChordDelta);
    float proper_dist = sqrt(max(1e-9, dot(ChordDelta, ChordDelta) + geo_mid.f * l_dot_dx * l_dot_dx));

    float StartTimeLag = LastRayPos.w;
    float EndTimeLag   = RayPos.w;

    float R_Start = KerrSchildRadius(StartPos, PhysicalSpinA, 1.0);
    float R_End   = KerrSchildRadius(RayPos.xyz, PhysicalSpinA, 1.0);
    if (max(R_Start, R_End) < InterRadius * 0.9) return BaseColor;

    // 替换 StepLength
    float TotalDist = proper_dist; 
    float TraveledDist = 0.0;
    
    int SafetyLoopCount = 0;
    const int MaxLoops = 114514; 

    while (TraveledDist < TotalDist && SafetyLoopCount < MaxLoops)
    {
        if (CurrentResult.Transmission <= 0.0) break;
        SafetyLoopCount++;

        vec3 CurrentPos = mix(StartPos, EndPos, clamp(TraveledDist / max(1e-9, TotalDist), 0.0, 1.0));
        float DistanceToBlackHole = length(CurrentPos); 
        
        float SmallStepBoundary = max(OuterRadius, 12.0);
        float StepSize = 1.0; 
        
        StepSize *= 0.15 + 0.25 * min(max(0.0, 0.5 * (0.5 * DistanceToBlackHole / max(10.0 , SmallStepBoundary) - 1.0)), 1.0);
        if ((DistanceToBlackHole) >= 2.0 * SmallStepBoundary) StepSize *= DistanceToBlackHole;
        else if ((DistanceToBlackHole) >= 1.0 * SmallStepBoundary) StepSize *= ((1.0 + 0.25 * max(DistanceToBlackHole - 12.0, 0.0)) * (2.0 * SmallStepBoundary - DistanceToBlackHole) + DistanceToBlackHole * (DistanceToBlackHole - SmallStepBoundary)) / SmallStepBoundary;
        else StepSize *= min(1.0 + 0.25 * max(DistanceToBlackHole - 12.0, 0.0), DistanceToBlackHole);
        
        StepSize = max(0.01, StepSize); 

        // 同步相位的步进逻辑
        float DistToNextSample = RayMarchPhase * StepSize;
        float NextTarget = min(TotalDist, TraveledDist + DistToNextSample);

        vec3 PosPrev = mix(StartPos, EndPos, clamp(TraveledDist / max(1e-9, TotalDist), 0.0, 1.0));
        vec3 PosNext = mix(StartPos, EndPos, clamp(NextTarget / max(1e-9, TotalDist), 0.0, 1.0));

        bool crossed = (PosPrev.y * PosNext.y < 0.0);
        bool shouldSample = false;
        vec3 SamplePos = PosNext;
        crossed = false;

        if (crossed)
        {
            float t_cross = abs(PosPrev.y) / max(1e-9, abs(PosPrev.y) + abs(PosNext.y));
            vec3 CPoint = mix(PosPrev, PosNext, t_cross);
            
            SamplePos = CPoint + min(Thin, length(CPoint - PosPrev)) * ChordDir * (-1.0 + 2.0 * RandomStep(10000.0 * (CPoint.zx / OuterRadius), fract(iTime * 1.0 + 0.5)));
            shouldSample = true;
            
            RayMarchPhase = 1.0;
            TraveledDist = NextTarget; 
        }
        else
        {
            if (NextTarget < TotalDist)
            {
                SamplePos = PosNext;
                shouldSample = true;
                RayMarchPhase = 1.0;
                TraveledDist = NextTarget;
            }
            else
            {
                float DistanceTraveled = TotalDist - TraveledDist;
                RayMarchPhase -= DistanceTraveled / StepSize;
                if (RayMarchPhase < 0.0) RayMarchPhase = 0.0;
                TraveledDist = TotalDist;
            }
        }

        if (shouldSample)
        {
            float TimeInterpolant = min(1.0, TraveledDist / max(1e-9, TotalDist));
            float CurrentRayTimeLag = mix(StartTimeLag, EndTimeLag, TimeInterpolant);
            
            // --- 【同步：动量插值与坐标变换】 ---
            vec4 Sample_X = vec4(SamplePos, CurrentRayTimeLag);
            vec4 Sample_P_cov = mix(lastiP_cov, iP_cov, TimeInterpolant);
            
            if (isoutgoing) {
                transformKerrSchild_YSpin(Sample_X, 1.0, Sample_P_cov, 0.5, PhysicalSpinA, PhysicalQ2, true);
            }
            
            SamplePos = Sample_X.xyz;
            float EmissionTime = iBlackHoleTime + Sample_X.w;

            float PosR = KerrSchildRadius(SamplePos, PhysicalSpinA, 1.0);
            float PosY = SamplePos.y;
            
            float GeometricThin = length(SamplePos.xz) * Hopper + Thin;
            float UnionBound = (GeometricThin * 1.0);

            if (abs(PosY) < UnionBound && PosR < OuterRadius && PosR > InterRadius)
            {
                 // --- 【同步：局域度规与逆变动量提升】 ---
                 KerrGeometry geo_emit;
                 ComputeGeometryScalars(SamplePos, PhysicalSpinA, PhysicalQ2, 1.0, 1.0, false, geo_emit);
                 vec4 Sample_P_up = RaiseIndex(Sample_P_cov, geo_emit);

                 float AngularVelocity = GetKeplerianAngularVelocity(max(InterRadius, PosR), 1.0, PhysicalSpinA, PhysicalQ2);
                 
                 float inv_r = 1.0 / max(1e-6, PosR);
                 float inv_r2 = inv_r * inv_r;
                 
                 float V_pot = inv_r - (PhysicalQ2) * inv_r2;
                 
                 float g_tt = -(1.0 - V_pot);
                 float g_tphi = -PhysicalSpinA * V_pot; 
                 float g_phiphi = PosR * PosR + PhysicalSpinA * PhysicalSpinA + PhysicalSpinA * PhysicalSpinA * V_pot;
                 
                 float norm_metric = g_tt + 2.0 * AngularVelocity * g_tphi + AngularVelocity * AngularVelocity * g_phiphi;
                 
                 float min_norm = -0.01; 
                 float u_t = inversesqrt(max(abs(min_norm), -norm_metric));
                 
                 // --- 【同步：角动量计算使用插值后的 Sample_P_cov】 ---
                 float P_phi = - SamplePos.x * Sample_P_cov.z + SamplePos.z * Sample_P_cov.x;
                 
                 float E_emit = u_t * (iE_obs - AngularVelocity * P_phi);
                 float FreqRatio = CameraFrequencyRatio(Receiver.Energy, E_emit, 1e-6);

                 float DiskTemperature = pow(DiskTemperatureArgument * pow(1.0 / max(1e-6, PosR), 3.0) * max(1.0 - sqrt(InterRadius / max(1e-6, PosR)), 0.000001), 0.25);
                 float VisionTemperature = DiskTemperature * pow(FreqRatio, RedShiftColorExponent); 
                 float BrightWithoutRedshift = 1.0;
                 BrightWithoutRedshift *= pow(DiskTemperature / PeakTemperature, BlackbodyIntensityExponent); 
                 
                 float Density = 1.0;
                 vec4 SampleColor = vec4(0.0);

                 SampleColor.xyz = vec3(BrightWithoutRedshift);
                 SampleColor.a = Density;

                 SampleColor.xyz *= KelvinToRgb(VisionTemperature); 
                 SampleColor.xyz *= pow(FreqRatio, RedShiftIntensityExponent); 

                 SampleColor.xyz *= Brightmut;
                 SampleColor.a   *= Darkmut;

                 SampleColor.xyz *= pow(InterRadius / 1.0, 4.0);

                 ApplyEmissionSign(SampleColor, E_emit, Receiver.Energy);

                 vec4 StepColor = SampleColor * StepSize;

                 // =========================================================
                 // [更新] 偏振计算
                 // =========================================================
                 if (Receiver.Polarization != 0) {
                     float chi = -0.7; 
                     float cosChi = cos(chi);
                     float sinChi = sin(chi);
                     
                     vec4 B_tor = vec4(-SamplePos.z, 0.0, SamplePos.x, 0.0);
                     vec4 B_rad = vec4(SamplePos.x, SamplePos.y, SamplePos.z, 0.0);
                     vec4 B_up = normalize(B_tor) * cosChi + normalize(B_rad) * sinChi;
                     B_up.w = 0.0;
                 
                     vec4 u_up_fluid = vec4(AngularVelocity * (-SamplePos.z), 0.0, AngularVelocity * SamplePos.x, 1.0) * u_t;
                 
                     // --- 【同步：使用插值并计算出的 Sample_P_up】 ---
                     vec4 p_up = Sample_P_up;
                 
                     vec4 f_down;
                     f_down.x =  det3(u_up_fluid.yzw, p_up.yzw, B_up.yzw);
                     f_down.y = -det3(u_up_fluid.xzw, p_up.xzw, B_up.xzw);
                     f_down.z =  det3(u_up_fluid.xyw, p_up.xyw, B_up.xyw);
                     f_down.w = -det3(u_up_fluid.xyz, p_up.xyz, B_up.xyz);
                 
                     float f_norm = sqrt(max(1e-12, abs(dot(RaiseIndex(f_down, geo_emit), f_down))));
                     f_down /= f_norm;
                 
                     // --- 【同步：传入插值后的 Sample_P_cov】 ---
                     vec4 Emit_X = vec4(SamplePos, EmissionTime);
                     vec2 WP_emit = GetWalkerPenrose(Emit_X, Sample_P_cov, f_down, PhysicalSpinA, PhysicalQ2, PosR);
                     
                     vec2 ScreenAmps = SolvePolarization(WP_emit, WP_CamX, WP_CamY);
                     
                     float weight = (SampleColor.r + SampleColor.g + SampleColor.b) * StepSize * CurrentResult.Transmission;
                     StokesQU.x += (ScreenAmps.x * ScreenAmps.x - ScreenAmps.y * ScreenAmps.y) * weight;
                     StokesQU.y += (2.0 * ScreenAmps.x * ScreenAmps.y) * weight;
                 }
                 // =========================================================

                 // 简化的颜色叠加逻辑
                 AddLayer(CurrentResult, StepColor.rgb, StepColor.a);
            }
        }
    }
    
    return CurrentResult;
}

RayColor DiskColortoRed(RayColor BaseColor, vec4 RayPos, vec4 LastRayPos,
               vec4 iP_cov, vec4 lastiP_cov, float iE_obs, RayReceiver Receiver,
               float InterRadius, float OuterRadius, float Thin, float Hopper, float Brightmut, float Darkmut, float Reddening, float Saturation, float DiskTemperatureArgument,
               float BlackbodyIntensityExponent, float RedShiftColorExponent, float RedShiftIntensityExponent,
               float PeakTemperature, float ShiftMax, 
               float PhysicalSpinA, 
               float PhysicalQ2, bool isoutgoing,
               float ThetaInShell,
               inout float RayMarchPhase,
               vec2 WP_CamX, vec2 WP_CamY, inout vec2 StokesQU
               ) 
{
    RayColor CurrentResult = BaseColor;

    float MaxDiskHalfHeight = Thin + max(0.0, Hopper * OuterRadius) + 2.0; 
    if (LastRayPos.y > MaxDiskHalfHeight && RayPos.y > MaxDiskHalfHeight) return BaseColor;
    if (LastRayPos.y < -MaxDiskHalfHeight && RayPos.y < -MaxDiskHalfHeight) return BaseColor;

    vec2 P0 = LastRayPos.xz;
    vec2 P1 = RayPos.xz;
    vec2 V  = P1 - P0;
    float LenSq = dot(V, V);
    float t_closest = (LenSq > 1e-8) ? clamp(-dot(P0, V) / LenSq, 0.0, 1.0) : 0.0;
    vec2 ClosestPoint = P0 + V * t_closest;
    if (dot(ClosestPoint, ClosestPoint) > (OuterRadius * 1.1) * (OuterRadius * 1.1)) return BaseColor;

    vec3 StartPos = LastRayPos.xyz; 
    vec3 EndPos   = RayPos.xyz;
    vec3 ChordDelta = EndPos - StartPos;
    vec3 ChordDir = length(ChordDelta) > 1e-8 ? normalize(ChordDelta) : vec3(0.0, 1.0, 0.0);

    // --- 【同步：利用局域度规计算空间固有距离（Proper Distance）】 ---
    vec3 MidPos = 0.5 * (StartPos + EndPos);
    KerrGeometry geo_mid;
    ComputeGeometryScalars(MidPos, PhysicalSpinA, PhysicalQ2, 1.0, 1.0, isoutgoing, geo_mid);
    float l_dot_dx = dot(geo_mid.l_down.xyz, ChordDelta);
    float proper_dist = sqrt(max(1e-9, dot(ChordDelta, ChordDelta) + geo_mid.f * l_dot_dx * l_dot_dx));

    float StartTimeLag = LastRayPos.w;
    float EndTimeLag   = RayPos.w;

    float R_Start = KerrSchildRadius(StartPos, PhysicalSpinA, 1.0);
    float R_End   = KerrSchildRadius(RayPos.xyz, PhysicalSpinA, 1.0);
    if (max(R_Start, R_End) < InterRadius * 0.9) return BaseColor;

    // 替换 StepLength
    float TotalDist = proper_dist; 
    float TraveledDist = 0.0;
    
    int SafetyLoopCount = 0;
    const int MaxLoops = 114514; 

    while (TraveledDist < TotalDist && SafetyLoopCount < MaxLoops)
    {
        if (CurrentResult.Transmission <= 0.0) break;
        SafetyLoopCount++;

        vec3 CurrentPos = mix(StartPos, EndPos, clamp(TraveledDist / max(1e-9, TotalDist), 0.0, 1.0));
        float DistanceToBlackHole = length(CurrentPos); 
        
        float SmallStepBoundary = max(OuterRadius, 12.0);
        float StepSize = 1.0; 
        
        StepSize *= 0.15 + 0.25 * min(max(0.0, 0.5 * (0.5 * DistanceToBlackHole / max(10.0 , SmallStepBoundary) - 1.0)), 1.0);
        if ((DistanceToBlackHole) >= 2.0 * SmallStepBoundary) StepSize *= DistanceToBlackHole;
        else if ((DistanceToBlackHole) >= 1.0 * SmallStepBoundary) StepSize *= ((1.0 + 0.25 * max(DistanceToBlackHole - 12.0, 0.0)) * (2.0 * SmallStepBoundary - DistanceToBlackHole) + DistanceToBlackHole * (DistanceToBlackHole - SmallStepBoundary)) / SmallStepBoundary;
        else StepSize *= min(1.0 + 0.25 * max(DistanceToBlackHole - 12.0, 0.0), DistanceToBlackHole);
        
        StepSize = max(0.01, StepSize); 

        // 同步相位的步进逻辑
        float DistToNextSample = RayMarchPhase * StepSize;
        float NextTarget = min(TotalDist, TraveledDist + DistToNextSample);

        vec3 PosPrev = mix(StartPos, EndPos, clamp(TraveledDist / max(1e-9, TotalDist), 0.0, 1.0));
        vec3 PosNext = mix(StartPos, EndPos, clamp(NextTarget / max(1e-9, TotalDist), 0.0, 1.0));

        bool crossed = (PosPrev.y * PosNext.y < 0.0);
        bool shouldSample = false;
        vec3 SamplePos = PosNext;
        crossed = false;

        if (crossed)
        {
            float t_cross = abs(PosPrev.y) / max(1e-9, abs(PosPrev.y) + abs(PosNext.y));
            vec3 CPoint = mix(PosPrev, PosNext, t_cross);
            
            SamplePos = CPoint + min(Thin, length(CPoint - PosPrev)) * ChordDir * (-1.0 + 2.0 * RandomStep(10000.0 * (CPoint.zx / OuterRadius), fract(iTime * 1.0 + 0.5)));
            shouldSample = true;
            
            RayMarchPhase = 1.0;
            TraveledDist = NextTarget; 
        }
        else
        {
            if (NextTarget < TotalDist)
            {
                SamplePos = PosNext;
                shouldSample = true;
                RayMarchPhase = 1.0;
                TraveledDist = NextTarget;
            }
            else
            {
                float DistanceTraveled = TotalDist - TraveledDist;
                RayMarchPhase -= DistanceTraveled / StepSize;
                if (RayMarchPhase < 0.0) RayMarchPhase = 0.0;
                TraveledDist = TotalDist;
            }
        }

        if (shouldSample)
        {
            float TimeInterpolant = min(1.0, TraveledDist / max(1e-9, TotalDist));
            float CurrentRayTimeLag = mix(StartTimeLag, EndTimeLag, TimeInterpolant);
            
            // --- 【同步：动量插值与坐标变换】 ---
            vec4 Sample_X = vec4(SamplePos, CurrentRayTimeLag);
            vec4 Sample_P_cov = mix(lastiP_cov, iP_cov, TimeInterpolant);
            
            if (isoutgoing) {
                transformKerrSchild_YSpin(Sample_X, 1.0, Sample_P_cov, 0.5, PhysicalSpinA, PhysicalQ2, true);
            }
            
            SamplePos = Sample_X.xyz;
            float EmissionTime = iBlackHoleTime + Sample_X.w;

            float PosR = KerrSchildRadius(SamplePos, PhysicalSpinA, 1.0);
            float PosY = SamplePos.y;
            
            float GeometricThin = length(SamplePos.xz) * Hopper + Thin;
            float UnionBound = (GeometricThin * 1.0);

            if (abs(PosY) < UnionBound && PosR < OuterRadius && PosR > InterRadius)
            {
                 // --- 【同步：局域度规与逆变动量提升】 ---
                 KerrGeometry geo_emit;
                 ComputeGeometryScalars(SamplePos, PhysicalSpinA, PhysicalQ2, 1.0, 1.0, false, geo_emit);
                 vec4 Sample_P_up = RaiseIndex(Sample_P_cov, geo_emit);

                 float AngularVelocity = GetKeplerianAngularVelocity(max(InterRadius, PosR), 1.0, PhysicalSpinA, PhysicalQ2);
                 
                 float inv_r = 1.0 / max(1e-6, PosR);
                 float inv_r2 = inv_r * inv_r;
                 
                 float V_pot = inv_r - (PhysicalQ2) * inv_r2;
                 
                 float g_tt = -(1.0 - V_pot);
                 float g_tphi = -PhysicalSpinA * V_pot; 
                 float g_phiphi = PosR * PosR + PhysicalSpinA * PhysicalSpinA + PhysicalSpinA * PhysicalSpinA * V_pot;
                 
                 float norm_metric = g_tt + 2.0 * AngularVelocity * g_tphi + AngularVelocity * AngularVelocity * g_phiphi;
                 
                 float min_norm = -0.01; 
                 float u_t = inversesqrt(max(abs(min_norm), -norm_metric));
                 
                 // --- 【同步：角动量计算使用插值后的 Sample_P_cov】 ---
                 float P_phi = - SamplePos.x * Sample_P_cov.z + SamplePos.z * Sample_P_cov.x;
                 
                 float E_emit = u_t * (iE_obs - AngularVelocity * P_phi);
                 float FreqRatio = CameraFrequencyRatio(Receiver.Energy, E_emit, 1e-6);

                 float DiskTemperature = pow(DiskTemperatureArgument * pow(1.0 / max(1e-6, PosR), 3.0) * max(1.0 - sqrt(InterRadius / max(1e-6, PosR)), 0.000001), 0.25);
                 float VisionTemperature = DiskTemperature * pow(FreqRatio, RedShiftColorExponent); 
                 float BrightWithoutRedshift = 1.0;
                 BrightWithoutRedshift *= pow(DiskTemperature / PeakTemperature, BlackbodyIntensityExponent); 
                 
                 float Density = 1.0;
                 vec4 SampleColor = vec4(0.0);

                 SampleColor.xyz = vec3(BrightWithoutRedshift);
                 SampleColor.a = Density;

                 // 纯红盘特征
                 SampleColor.xyz *= vec3(1.0, 0.0, 0.0); 
                 SampleColor.xyz *= pow(FreqRatio, RedShiftIntensityExponent); 

                 SampleColor.xyz *= Brightmut;
                 SampleColor.a   *= Darkmut;

                 SampleColor.xyz *= pow(InterRadius / 1.0, 4.0);

                 ApplyEmissionSign(SampleColor, E_emit, Receiver.Energy);

                 vec4 StepColor = SampleColor * StepSize;

                 // =========================================================
                 // [更新] 偏振计算
                 // =========================================================
                 if (Receiver.Polarization != 0) {
                     float chi = -0.7; 
                     float cosChi = cos(chi);
                     float sinChi = sin(chi);
                     
                     vec4 B_tor = vec4(-SamplePos.z, 0.0, SamplePos.x, 0.0);
                     vec4 B_rad = vec4(SamplePos.x, SamplePos.y, SamplePos.z, 0.0);
                     vec4 B_up = normalize(B_tor) * cosChi + normalize(B_rad) * sinChi;
                     B_up.w = 0.0;
                 
                     vec4 u_up_fluid = vec4(AngularVelocity * (-SamplePos.z), 0.0, AngularVelocity * SamplePos.x, 1.0) * u_t;
                 
                     // --- 【同步：使用插值并计算出的 Sample_P_up】 ---
                     vec4 p_up = Sample_P_up;
                 
                     vec4 f_down;
                     f_down.x =  det3(u_up_fluid.yzw, p_up.yzw, B_up.yzw);
                     f_down.y = -det3(u_up_fluid.xzw, p_up.xzw, B_up.xzw);
                     f_down.z =  det3(u_up_fluid.xyw, p_up.xyw, B_up.xyw);
                     f_down.w = -det3(u_up_fluid.xyz, p_up.xyz, B_up.xyz);
                 
                     float f_norm = sqrt(max(1e-12, abs(dot(RaiseIndex(f_down, geo_emit), f_down))));
                     f_down /= f_norm;
                 
                     // --- 【同步：传入插值后的 Sample_P_cov】 ---
                     vec4 Emit_X = vec4(SamplePos, EmissionTime);
                     vec2 WP_emit = GetWalkerPenrose(Emit_X, Sample_P_cov, f_down, PhysicalSpinA, PhysicalQ2, PosR);
                     
                     vec2 ScreenAmps = SolvePolarization(WP_emit, WP_CamX, WP_CamY);
                     
                     float weight = (SampleColor.r + SampleColor.g + SampleColor.b) * StepSize * CurrentResult.Transmission;
                     StokesQU.x += (ScreenAmps.x * ScreenAmps.x - ScreenAmps.y * ScreenAmps.y) * weight;
                     StokesQU.y += (2.0 * ScreenAmps.x * ScreenAmps.y) * weight;
                 }
                 // =========================================================

                 // 简化的颜色叠加逻辑
                 AddLayer(CurrentResult, StepColor.rgb, StepColor.a);
            }
        }
    }
    
    return CurrentResult;
}

RayColor DiskColortoBlue(RayColor BaseColor, float StepLength, vec4 RayPos, vec4 LastRayPos,
               vec3 RayDir, vec3 LastRayDir,vec4 iP_cov, float iE_obs, RayReceiver Receiver,
               float InterRadius, float OuterRadius, float Thin, float Hopper, float Brightmut, float Darkmut, float Reddening, float Saturation, float DiskTemperatureArgument,
               float BlackbodyIntensityExponent, float RedShiftColorExponent, float RedShiftIntensityExponent,
               float PeakTemperature, float ShiftMax, 
               float PhysicalSpinA, 
               float PhysicalQ2, bool isoutgoing,
               float ThetaInShell,
               inout float RayMarchPhase 
               ) 
{
    RayColor CurrentResult = BaseColor;
    

    float MaxDiskHalfHeight = Thin + max(0.0, Hopper * OuterRadius) + 2.0; 
    if (LastRayPos.y > MaxDiskHalfHeight && RayPos.y > MaxDiskHalfHeight) return BaseColor;
    if (LastRayPos.y < -MaxDiskHalfHeight && RayPos.y < -MaxDiskHalfHeight) return BaseColor;

    vec2 P0 = LastRayPos.xz;
    vec2 P1 = RayPos.xz;
    vec2 V  = P1 - P0;
    float LenSq = dot(V, V);
    float t_closest = (LenSq > 1e-8) ? clamp(-dot(P0, V) / LenSq, 0.0, 1.0) : 0.0;
    vec2 ClosestPoint = P0 + V * t_closest;
    if (dot(ClosestPoint, ClosestPoint) > (OuterRadius * 1.1) * (OuterRadius * 1.1)) return BaseColor;

    vec3 StartPos = LastRayPos.xyz; 
    vec3 DirVec   = RayDir; 
    float StartTimeLag = LastRayPos.w;
    float EndTimeLag   = RayPos.w;

    float R_Start = KerrSchildRadius(StartPos, PhysicalSpinA, 1.0);
    float R_End   = KerrSchildRadius(RayPos.xyz, PhysicalSpinA, 1.0);
    if (max(R_Start, R_End) < InterRadius * 0.9) return BaseColor;

    
    float TotalDist = StepLength;
    float TraveledDist = 0.0;
    
    int SafetyLoopCount = 0;
    const int MaxLoops = 114514; 

    while (TraveledDist < TotalDist && SafetyLoopCount < MaxLoops)
    {
        if (CurrentResult.Transmission <= 0.0) break;
        SafetyLoopCount++;

        vec3 CurrentPos = StartPos + DirVec * TraveledDist;
        float DistanceToBlackHole = length(CurrentPos); 
        
        // 计算局部密度
        float SmallStepBoundary = max(OuterRadius, 12.0);
        float StepSize = 1.0; 
        
        StepSize *= 0.15 + 0.25 * min(max(0.0, 0.5 * (0.5 * DistanceToBlackHole / max(10.0 , SmallStepBoundary) - 1.0)), 1.0);
        if ((DistanceToBlackHole) >= 2.0 * SmallStepBoundary) StepSize *= DistanceToBlackHole;
        else if ((DistanceToBlackHole) >= 1.0 * SmallStepBoundary) StepSize *= ((1.0 + 0.25 * max(DistanceToBlackHole - 12.0, 0.0)) * (2.0 * SmallStepBoundary - DistanceToBlackHole) + DistanceToBlackHole * (DistanceToBlackHole - SmallStepBoundary)) / SmallStepBoundary;
        else StepSize *= min(1.0 + 0.25 * max(DistanceToBlackHole - 12.0, 0.0), DistanceToBlackHole);
        
        StepSize = max(0.01, StepSize); 

        //  相位与距离计算
        float DistToNextSample = RayMarchPhase * StepSize;
        float DistRemainingInRK4 = TotalDist - TraveledDist;

        if (DistToNextSample > DistRemainingInRK4)
        {
            // 情况 A：下一个采样点超出了当前的 RK4 步长范围
            // 我们走完这段剩余距离，但不进行采样
            // 并更新相位，表示我们已经走了一部分路程
            
            float PhaseProgress = DistRemainingInRK4 / StepSize;
            RayMarchPhase -= PhaseProgress; // 消耗相位
            
            // 确保相位数值稳定
            if(RayMarchPhase < 0.0) RayMarchPhase = 0.0; // 理论不应发生，除非精度误差
            
            TraveledDist = TotalDist; // 结束本段积分
            break;
        }

        float dt = DistToNextSample;
        
        // 移动到采样点
        TraveledDist += dt;
        vec3 SamplePos = StartPos + DirVec * TraveledDist;
        
        float TimeInterpolant = min(1.0, TraveledDist / max(1e-9, TotalDist));
        float CurrentRayTimeLag = mix(StartTimeLag, EndTimeLag, TimeInterpolant);
        float EmissionTime = iBlackHoleTime + CurrentRayTimeLag;

        // 薄盘优化
        vec3 PreviousPos = CurrentPos; // 这一步的起点
        //if(PreviousPos.y * SamplePos.y < 0.0)
        //{
        //
        //    vec3 CPoint=(-SamplePos*PreviousPos.y+PreviousPos*SamplePos.y)/(SamplePos.y-PreviousPos.y);
        //    SamplePos=CPoint+min(Thin,length(CPoint-PreviousPos))*DirVec*(-1.0+2.0*RandomStep(10000.0*(SamplePos.zx/OuterRadius), fract(iTime * 1.0 + 0.5)));
        //    
        //
        //}
        float PosR = KerrSchildRadius(SamplePos, PhysicalSpinA, 1.0);
        float PosY = SamplePos.y;
        
        float GeometricThin = length(SamplePos.xz) * Hopper+Thin;
        
        // 计算内侧云参数与包围盒
        float InterCloudEffectiveRadius = (PosR - InterRadius) / min(OuterRadius - InterRadius, 12.0);
        float InnerCloudBound = max(GeometricThin, Thin * 1.0) * max(0.0,1.0 - 5.0 * pow(InterCloudEffectiveRadius, 2.0));
        
        // 外层包围盒取主盘与内侧云的并集
        // GeometricThin * 1.5 是主盘噪声的包围盒，InnerCloudBound 是内侧云的包围盒
        float UnionBound = (GeometricThin * 1.0);

        if (abs(PosY) < UnionBound && PosR < OuterRadius && PosR > InterRadius)
        {


             {
                 float AngularVelocity = GetKeplerianAngularVelocity(max(InterRadius, PosR), 1.0, PhysicalSpinA, PhysicalQ2);
                 
                 float u = sqrt(max(1e-6, PosR));
                 float k_cubed = PhysicalSpinA * 0.70710678;
                 float SpiralTheta;
                 if (abs(k_cubed) < 0.001 * u * u * u) {
                     float inv_u = 1.0 / u; float eps3 = k_cubed * pow(inv_u, 3.0);
                     SpiralTheta = -16.9705627 * inv_u * (1.0 - 0.25 * eps3 + 0.142857 * eps3 * eps3);
                 } else {
                     float k = sign(k_cubed) * pow(abs(k_cubed), 0.33333333);
                     float logTerm = (PosR - k*u + k*k) / max(1e-9, pow(u+k, 2.0));
                     SpiralTheta = (5.6568542 / k) * (0.5 * log(max(1e-9, logTerm)) + 1.7320508 * (atan(2.0*u - k, 1.7320508 * k) - 1.5707963));
                 }
                 float PosTheta = Vec2ToTheta(SamplePos.zx, vec2(cos(-SpiralTheta), sin(-SpiralTheta)));
                 float PosLogarithmicTheta = Vec2ToTheta(SamplePos.zx, vec2(cos(-2.0 * log(max(1e-6, PosR))), sin(-2.0 * log(max(1e-6, PosR)))));
                 
                 
                 //vec3 FluidVel = AngularVelocity * vec3(SamplePos.z, 0.0, -SamplePos.x);
                 //vec4 U_fluid_unnorm = vec4(FluidVel, 1.0); 
                 //KerrGeometry geo_sample;
                 //ComputeGeometryScalars(SamplePos, PhysicalSpinA, PhysicalQ2, 1.0, 1.0, geo_sample);
                 //vec4 U_fluid_lower = LowerIndex(U_fluid_unnorm, geo_sample);
                 //float norm_sq = dot(U_fluid_unnorm, U_fluid_lower);
                 //vec4 U_fluid = U_fluid_unnorm * inversesqrt(max(1e-6, abs(norm_sq)));
                 //float E_emit = -dot(iP_cov, U_fluid);
                 //float FreqRatio =  1.0/ max(1e-6, E_emit);
                 

                 // [修改]解析法计算红移
                 float inv_r = 1.0 / max(1e-6, PosR);
                 float inv_r2 = inv_r * inv_r;
                 
                 // 无量纲势能项 (M=0.5 -> 2M=1.0)
                 float V_pot = inv_r - (PhysicalQ2) * inv_r2;
                 
                 // 赤道面度规分量 g_uv
                 float g_tt = -(1.0 - V_pot);
                 float g_tphi = -PhysicalSpinA * V_pot; 
                 float g_phiphi = PosR * PosR + PhysicalSpinA * PhysicalSpinA + PhysicalSpinA * PhysicalSpinA * V_pot;
                 
                 // 归一化条件 U.U = -1 => norm * (u^t)^2 = -1
                 float norm_metric = g_tt + 2.0 * AngularVelocity * g_tphi + AngularVelocity * AngularVelocity * g_phiphi;
                 
                 // 防止超光速区域 (norm >= 0) 导致崩溃
                 float min_norm = -0.01; 
                 float u_t = inversesqrt(max(abs(min_norm), -norm_metric));
                 
                 // 计算角动量 P_phi = x*P_z - z*P_x (这里符号要反一下)
                 float P_phi = - SamplePos.x * iP_cov.z + SamplePos.z * iP_cov.x;
                 
                 // 计算发射能量 E_emit = -u^mu P_mu = u^t * (iE_obs - Omega * P_phi)
                 // 注：iE_obs 即为传入的守恒能量 E_conserved
                 float E_emit = u_t * (iE_obs - AngularVelocity * P_phi);
                 float FreqRatio = CameraFrequencyRatio(Receiver.Energy, E_emit, 1e-6);
                 // [修改]解析法计算红移结束




                 float DiskTemperature = pow(DiskTemperatureArgument * pow(1.0 / max(1e-6, PosR), 3.0) * max(1.0 - sqrt(InterRadius / max(1e-6, PosR)), 0.000001), 0.25);
                 float VisionTemperature = DiskTemperature * pow(FreqRatio, RedShiftColorExponent); 
                 float BrightWithoutRedshift = 1.0;
                 BrightWithoutRedshift *= pow(DiskTemperature / PeakTemperature, BlackbodyIntensityExponent); 
                 
                 float RotPosR = PosR + 0.25 / 3.0 * EmissionTime;
                 float Density = 1.0;
                 
                 vec4 SampleColor = vec4(0.0);

                 

                     SampleColor.xyz =vec3(BrightWithoutRedshift) ;
                     SampleColor.a=Density;
    
                 SampleColor.xyz *= vec3(0.0,0.0,1.0); 
                 SampleColor.xyz *= pow(FreqRatio, RedShiftIntensityExponent); 
                 

                 

                  SampleColor.xyz *= Brightmut;
                  SampleColor.a   *= Darkmut;

                  SampleColor.xyz*=pow(InterRadius/1.0,4.0);

                 ApplyEmissionSign(SampleColor, E_emit, Receiver.Energy);





                 vec4 StepColor = SampleColor * StepSize;
                 

                 AddLayer(CurrentResult, StepColor.rgb, StepColor.a);

            }
        }
        RayMarchPhase = 1.0;
    }
    
    return CurrentResult;
}

RayColor JetColor(RayColor BaseColor, vec4 RayPos, vec4 LastRayPos,
              vec4 iP_cov, vec4 lastiP_cov, float iE_obs, RayReceiver Receiver,
              float InterRadius, float OuterRadius, float JetRedShiftIntensityExponent, float JetBrightmut, float JetReddening, float JetSaturation, float AccretionRate, float JetShiftMax, 
              float PhysicalSpinA, 
              float PhysicalQ2, bool isoutgoing,
              inout float RayMarchPhase 
              ) 
{
    RayColor CurrentResult = BaseColor;
    vec3 StartPos = LastRayPos.xyz; 
    vec3 EndPos   = RayPos.xyz;
    
    if (any(isnan(StartPos)) || any(isinf(StartPos))) return BaseColor;

    // --- 1. 计算局域度规并提取固有空间距离 ---
    vec3 ChordDelta = EndPos - StartPos;
    vec3 MidPos = 0.5 * (StartPos + EndPos);
    KerrGeometry geo_mid;
    ComputeGeometryScalars(MidPos, PhysicalSpinA, PhysicalQ2, 1.0, 1.0, isoutgoing, geo_mid);
    
    float l_dot_dx = dot(geo_mid.l_down.xyz, ChordDelta);
    float proper_dist = sqrt(max(1e-9, dot(ChordDelta, ChordDelta) + geo_mid.f * l_dot_dx * l_dot_dx));

    float StartTimeLag = LastRayPos.w;
    float EndTimeLag   = RayPos.w;

    float TotalDist = proper_dist; // 彻底替换旧的 StepLength
    float TraveledDist = 0.0;
    
    float R_Start = length(StartPos.xz);
    float R_End   = length(RayPos.xz); 
    float MaxR_XZ = max(R_Start, R_End);
    float MaxY    = max(abs(StartPos.y), abs(RayPos.y));
    
    if (MaxR_XZ > OuterRadius * 1.5 && MaxY < OuterRadius) return BaseColor;

    int SafetyLoopCount = 0;
    const int MaxLoops = 114514; 
    
    while (TraveledDist < TotalDist && SafetyLoopCount < MaxLoops)
    {
        if (CurrentResult.Transmission <= 0.0) break;
        SafetyLoopCount++;

        // 利用插值比例计算当前检查点位置
        vec3 CurrentPos = mix(StartPos, EndPos, clamp(TraveledDist / max(1e-9, TotalDist), 0.0, 1.0));
        float DistanceToBlackHole = length(CurrentPos); 
        
        float SmallStepBoundary = max(OuterRadius, 12.0);
        float StepSize = 1.0; 
        
        StepSize *= 0.15 + 0.25 * min(max(0.0, 0.5 * (0.5 * DistanceToBlackHole / max(10.0 , SmallStepBoundary) - 1.0)), 1.0);
        if ((DistanceToBlackHole) >= 2.0 * SmallStepBoundary) StepSize *= DistanceToBlackHole;
        else if ((DistanceToBlackHole) >= 1.0 * SmallStepBoundary) StepSize *= ((1.0 + 0.25 * max(DistanceToBlackHole - 12.0, 0.0)) * (2.0 * SmallStepBoundary - DistanceToBlackHole) + DistanceToBlackHole * (DistanceToBlackHole - SmallStepBoundary)) / SmallStepBoundary;
        else StepSize *= min(1.0 + 0.25 * max(DistanceToBlackHole - 12.0, 0.0), DistanceToBlackHole);
        
        StepSize = max(0.01, StepSize); 

        float DistToNextSample = RayMarchPhase * StepSize;
        float NextTarget = min(TotalDist, TraveledDist + DistToNextSample);

        bool shouldSample = false;
        if (NextTarget < TotalDist)
        {
            shouldSample = true;
            RayMarchPhase = 1.0;
            TraveledDist = NextTarget;
        }
        else
        {
            float DistanceTraveled = TotalDist - TraveledDist;
            RayMarchPhase -= DistanceTraveled / StepSize;
            if(RayMarchPhase < 0.0) RayMarchPhase = 0.0;
            TraveledDist = TotalDist;
        }

        if (shouldSample)
        {
            // --- 2. 在原始坐标系下进行物理量插值 ---
            float TimeInterpolant = min(1.0, TraveledDist / max(1e-9, TotalDist));
            vec3 OrigSamplePos = mix(StartPos, EndPos, TimeInterpolant);
            float CurrentRayTimeLag = mix(StartTimeLag, EndTimeLag, TimeInterpolant);
            
            vec4 Sample_X = vec4(OrigSamplePos, CurrentRayTimeLag);
            vec4 Sample_P_cov = mix(lastiP_cov, iP_cov, TimeInterpolant);

            // --- 3. 统一转换到 Ingoing 坐标系 ---
            if (isoutgoing) {
                transformKerrSchild_YSpin(Sample_X, 1.0, Sample_P_cov, 0.5, PhysicalSpinA, PhysicalQ2, true);
            }
            
            vec3 SamplePos = Sample_X.xyz;
            float EmissionTime = iBlackHoleTime + Sample_X.w;

            float PosR = KerrSchildRadius(SamplePos, PhysicalSpinA, 1.0);
            float PosY = SamplePos.y;
            float RhoSq = dot(SamplePos.xz, SamplePos.xz);
            float Rho = sqrt(RhoSq);
            
            vec4 AccumColor = vec4(0.0);
            bool InJet = false;

            //// 内部喷流核心
            //if (RhoSq < 2.0 * InterRadius * InterRadius + 0.03 * 0.03 * PosY * PosY && PosR < sqrt(2.0) * OuterRadius)
            //{
            //    InJet = true;
            //    float ShapeVal = 1.0 / sqrt(max(1e-9, InterRadius * InterRadius + 0.02 * 0.02 * PosY * PosY));
            //    float noiseInput = 0.3 * (EmissionTime - 1.0 / 0.8 * abs(abs(PosY) + 100.0 * (RhoSq / max(0.1, PosR)))) / max(1e-6, (OuterRadius / 100.0)) / (1.0 / 0.8);
            //    float a = mix(0.7 + 0.3 * PerlinNoise1D(noiseInput), 1.0, exp(-0.01 * 0.01 * PosY * PosY));
            //    
            //    vec4 Col = vec4(1.0, 1.0, 1.0, 0.5) * max(0.0, 1.0 - 5.0 * ShapeVal * abs(1.0 - pow(Rho * ShapeVal, 2.0))) * ShapeVal;
            //    Col *= a;
            //    Col *= max(0.0, 1.0 - 1.0 * exp(-0.0001 * PosY / max(1e-6, InterRadius) * PosY / max(1e-6, InterRadius)));
            //    Col *= exp(-4.0 / (2.0) * PosR / max(1e-6, OuterRadius) * PosR / max(1e-6, OuterRadius));
            //    Col *= 0.5;
            //    
            //    AccumColor += Col * StepSize; 
            //}
            //
            // 外围扭转喷流壳
            float Wid = abs(PosY);
            if (Rho < 1.3 * InterRadius + 0.25 * Wid && Rho > 0.7 * InterRadius + 0.15 * Wid && PosR < 30.0 * InterRadius)
            {
                InJet = true;
                float InnerTheta = 2.0 * GetKeplerianAngularVelocity(InterRadius, 1.0, PhysicalSpinA, PhysicalQ2) * (EmissionTime - 1.0 / 0.8 * abs(PosY));
                float ShapeVal = 1.0 / max(1e-9, (InterRadius + 0.2 * Wid));
                
                float Twist = 0.2 * (1.1 - exp(-0.1 * 0.1 * PosY * PosY)) * (PerlinNoise1D(0.35 * (EmissionTime - 1.0 / 0.8 * abs(PosY)) / (1.0 / 0.8)) - 0.5);
                vec2 TwistedPos = SamplePos.xz + Twist * vec2(cos(0.666666 * InnerTheta), -sin(0.666666 * InnerTheta));
                
                vec4 Col = vec4(1.0, 1.0, 1.0, 0.5) * max(0.0, 1.0 - 2.0 * abs(1.0 - pow(length(TwistedPos) * ShapeVal, 2.0))) * ShapeVal;
                Col *= 1.0 - exp(-PosY / max(1e-6, InterRadius) * PosY / max(1e-6, InterRadius));
                Col *= exp(-0.005 * PosY / max(1e-6, InterRadius) * PosY / max(1e-6, InterRadius));
                Col *= 0.5;
                
                AccumColor += Col * StepSize; 
            }

            if (InJet)
            {
                // --- 4. 使用转换到 Ingoing 系后的物理计算 ---
                KerrGeometry geo_sample;
                // 注意：isoutgoing 必须填 false，因为我们已经在上文将其统一转换为了 Ingoing 坐标
                ComputeGeometryScalars(SamplePos, PhysicalSpinA, PhysicalQ2, 1.0, 1.0, false, geo_sample);
                
                // 物理喷流速度 0.8c, 洛伦兹因子 Gamma = 1/sqrt(1 - 0.8^2) = 1.6666667
                float v_jet = 0.8;
                float Gamma = 1.6666667; 
                vec3 U_spatial = vec3(0.0, sign(PosY) * Gamma * v_jet, 0.0);
                
                // 根据归一化条件 g_uv U^u U^v = -1 求解时间分量 U^t
                float l_dot_u_sp = dot(geo_sample.l_down.xyz, U_spatial);
                float U_sp_sq = dot(U_spatial, U_spatial);
                
                float A = -1.0 + geo_sample.f;
                float B = 2.0 * geo_sample.f * l_dot_u_sp;
                float C = U_sp_sq + geo_sample.f * l_dot_u_sp * l_dot_u_sp + 1.0; 
                
                float Det = B * B - 4.0 * A * C;
                
                // 光锥约束保护
                if (Det < 0.0) {
                    if (A < 0.0) {
                        U_spatial *= 0.5; 
                    } else {
                        U_spatial = -1.5 * geo_sample.grad_r; 
                    }
                    l_dot_u_sp = dot(geo_sample.l_down.xyz, U_spatial);
                    U_sp_sq = dot(U_spatial, U_spatial);
                    C = U_sp_sq + geo_sample.f * l_dot_u_sp * l_dot_u_sp + 1.0;
                    B = 2.0 * geo_sample.f * l_dot_u_sp;
                    Det = max(0.0, B * B - 4.0 * A * C);
                }
                
                float sqrtDet = sqrt(Det);
                float Ut;
                if (abs(A) < 1e-7) {
                    Ut = -C / max(1e-19, B); 
                } else {
                    if (B < 0.0) {
                         Ut = 2.0 * C / (-B + sqrtDet);
                    } else {
                         Ut = (-B - sqrtDet) / (2.0 * A);
                    }
                }
                
                vec4 U_jet = vec4(U_spatial, Ut);
                
                // 严谨计算红移/蓝移 E = - p_u U^u
                // 使用刚刚插值并经过了换系处理的局域四动量 Sample_P_cov
                float E_emit = -dot(Sample_P_cov, U_jet);
                float FreqRatio = CameraFrequencyRatio(Receiver.Energy, E_emit, 1e-6);

                float JetTemperature = min(100000.0 * FreqRatio,100000.0); 
                AccumColor.xyz *= KelvinToRgb(JetTemperature);
                AccumColor.xyz *= min(pow(FreqRatio, JetRedShiftIntensityExponent), JetShiftMax);
                AccumColor *= JetBrightmut * (0.5 + 0.5 * tanh(log(max(1e-6, AccretionRate)) + 1.0));

                
                ApplyEmissionSign(AccumColor, E_emit, Receiver.Energy);

                CurrentResult.Radiance += ReddenedEmission(AccumColor.rgb, CurrentResult.Transmission,
                                                           JetReddening, JetSaturation);
            }
        }
    }
    return CurrentResult;
}

RayColor ImageDiskColor(RayColor BaseColor, vec4 RayPos, vec4 LastRayPos,
                    vec4 P_cov, vec4 LastP_cov, float CameraEnergy,
                    float PhysicalSpinA, float PhysicalQ2, bool isoutgoing,
                    float EndStepSign, float dlambda,
                    float InterRadius, float OuterRadius,
                    float RedShiftColorExponent, float RedShiftIntensityExponent)
{
    RayColor CurrentResult = BaseColor;
    // 如果不透明度已满，直接返回
    if (CurrentResult.Transmission <= 0.0) return CurrentResult;

    // 仅当光线穿过赤道面 (y=0) 时触发运算
    if (LastRayPos.y * RayPos.y >= 0.0) return CurrentResult;

    float StartStepSign = EndStepSign;
    float t_cross = -1.0;
    vec4 DiskHitX = vec4(0.0);
    vec3 DiskHitPos = vec3(0.0);

    // 获取起点和终点的几何信息并升指标，求出坐标对仿射参量的导数 dX/dlambda
    KerrGeometry geo_last;
    ComputeGeometryScalars(LastRayPos.xyz, PhysicalSpinA, PhysicalQ2, 1.0, StartStepSign, isoutgoing, geo_last);
    vec4 V0 = RaiseIndex(LastP_cov, geo_last); 
    vec4 T0 = V0 * dlambda; 

    KerrGeometry geo_curr;
    ComputeGeometryScalars(RayPos.xyz, PhysicalSpinA, PhysicalQ2, 1.0, EndStepSign, isoutgoing, geo_curr);
    vec4 V1 = RaiseIndex(P_cov, geo_curr);     
    vec4 T1 = V1 * dlambda; 

    // --- 赤道盘相交：三次 Hermite 曲线求根 ---
    float denom = (LastRayPos.y - RayPos.y);
    if(abs(denom) > 1e-9) {
        t_cross = LastRayPos.y / denom; // 线性初猜
        
        // 牛顿迭代求精确零点
        for(int iter = 0; iter < 3; iter++) {
            float t2 = t_cross * t_cross;
            float t3 = t2 * t_cross;
            
            float h00 = 2.0*t3 - 3.0*t2 + 1.0;
            float h10 = t3 - 2.0*t2 + t_cross;
            float h01 = -2.0*t3 + 3.0*t2;
            float h11 = t3 - t2;
            float yt = h00*LastRayPos.y + h10*T0.y + h01*RayPos.y + h11*T1.y;
            
            float dh00 = 6.0*t2 - 6.0*t_cross;
            float dh10 = 3.0*t2 - 4.0*t_cross + 1.0;
            float dh01 = -6.0*t2 + 6.0*t_cross;
            float dh11 = 3.0*t2 - 2.0*t_cross;
            float dyt = dh00*LastRayPos.y + dh10*T0.y + dh01*RayPos.y + dh11*T1.y;
            
            t_cross -= yt / (dyt + 1e-12);
        }
        t_cross = clamp(t_cross, 0.0, 1.0);
        
        // 依据精确 t 计算交点四维坐标
        float t2 = t_cross * t_cross;
        float t3 = t2 * t_cross;
        vec4 H = vec4(2.0*t3 - 3.0*t2 + 1.0, t3 - 2.0*t2 + t_cross, -2.0*t3 + 3.0*t2, t3 - t2);
        DiskHitX = H.x*LastRayPos + H.y*T0 + H.z*RayPos + H.w*T1;
        DiskHitPos = DiskHitX.xyz;
        
        if (length(DiskHitPos.xz) < abs(PhysicalSpinA)) {
            StartStepSign = -EndStepSign;
        }
    } else {
        return CurrentResult;
    }

    // --- 将坐标映射回统一的 Ingoing 参考系 ---
       // --- 将坐标映射回统一的 Ingoing 参考系 ---
    float HitTime_disk = DiskHitX.w;
    vec3 PatternPosDisk = DiskHitPos;
    if (isoutgoing) {
        vec4 tempX = vec4(DiskHitPos, HitTime_disk);
        vec4 dummyP = vec4(0.0);
        float diskSign = (length(DiskHitPos.xz) < abs(PhysicalSpinA)) ? -StartStepSign : StartStepSign;
        transformKerrSchild_YSpin(tempX, diskSign, dummyP, 0.5, PhysicalSpinA, PhysicalQ2, true);
        PatternPosDisk = tempX.xyz;
        HitTime_disk = tempX.w; // 顺手补上时间的更新，保证光线时间滞后计算精确
    }

    // --- 几何与纹理映射逻辑 ---
    float r_xz = length(PatternPosDisk.xz);
    // 挖去内部孔洞
    if (r_xz < InterRadius) return CurrentResult;

    // 【新增：计算旋转角并对坐标进行矩阵旋转】
    float EmissionTime = iBlackHoleTime + HitTime_disk; // 提取光线命中该位置时的物理世界时间
    float rotAngle = iImageRotationSpeed * EmissionTime; // <- 注意：请确保名字与你传入的 uniform 变量名一致
    float cosA = cos(rotAngle);
    float sinA = sin(rotAngle);
    
    // 对坐标进行反向矩阵旋转（等效于图片本身正向旋转）
    vec2 RotatedXZ = mat2(cosA, sinA, -sinA, cosA) * PatternPosDisk.xz;

    // 根据对角线为 OuterRadius 计算正方形边长
    // 对角线 D = OuterRadius，正方形边长 S = D / sqrt(2)
    float ImageWidth = OuterRadius * 0.70710678; 
    float HalfWidth = ImageWidth * 0.5;

    // 剔除正方形边界之外的区域 (改用旋转后的 RotatedXZ)
    if (abs(RotatedXZ.x) > HalfWidth || abs(RotatedXZ.y) > HalfWidth) return CurrentResult;

    // 映射到 [0, 1] 的 UV 坐标 (改用旋转后的 RotatedXZ)
    float U = (RotatedXZ.x + HalfWidth) / ImageWidth;
    float V = (RotatedXZ.y + HalfWidth) / ImageWidth;

    // 使用 textureLod 避免由于控制流分支导致计算 mipmap 梯度报错
    vec4 TexColor = textureLod(iImageTexture, vec2(U, V), 0.0);
    TexColor.xyz*=iBrightmut; 
    TexColor.a*=iDarkmut;   
    if (TexColor.a <= 0.0) return CurrentResult; // 纯透明部分跳过

    // --- 提取四维动量用于频移计算 ---
    vec4 HitP_cov = mix(LastP_cov, P_cov, t_cross);

    // 计算静止物体 (U_spatial = 0) 局部能量 E_emit
    // 计算带有圆轨道速度（开普勒运动）的局部能量 E_emit
    KerrGeometry geo_hit;
    float hitSign = (length(DiskHitPos.xz) < abs(PhysicalSpinA)) ? -StartStepSign : StartStepSign;
    ComputeGeometryScalars(DiskHitPos, PhysicalSpinA, PhysicalQ2, 1.0, hitSign, isoutgoing, geo_hit);

    // 获取当前交点的等效半径，并算出对应的开普勒角速度（内部有限制防止在半径极小处崩溃）
    float PosR = KerrSchildRadius(DiskHitPos, PhysicalSpinA, hitSign);
    float AngularVelocity = GetKeplerianAngularVelocity(max(InterRadius, PosR), 1.0, PhysicalSpinA, PhysicalQ2);
    
    // 构造带圆轨道旋转的未归一化四维速度，自旋方向为Y轴 (v_x = -Omega * z, v_z = Omega * x)
    vec4 U_unnorm = vec4(AngularVelocity * DiskHitPos.z, 0.0, -AngularVelocity * DiskHitPos.x, 1.0);

    vec4 U_lower = LowerIndex(U_unnorm, geo_hit);
    float norm_sq = dot(U_unnorm, U_lower);
    float norm = sqrt(max(1e-9, abs(norm_sq))); // 取绝对值并加上容差避免极端超光速情况下的崩溃
    vec4 U_orbit = U_unnorm / norm;

    // 发射能量 = - P_mu * U^mu
    float E_emit = -dot(HitP_cov, U_orbit); 
    float Shift = CameraFrequencyRatio(CameraEnergy, E_emit, 1e-6);

    // --- 非黑体天空盒风格频移逻辑 ---
    float EffectiveColorShift = pow(Shift, RedShiftColorExponent);

    vec3 Rcolor = TexColor.r * 1.0 * WavelengthToRgb(max(453.0, 645.0 / EffectiveColorShift));
    vec3 Gcolor = TexColor.g * 1.5 * WavelengthToRgb(max(416.0, 510.0 / EffectiveColorShift));
    vec3 Bcolor = TexColor.b * 0.6 * WavelengthToRgb(max(380.0, 440.0 / EffectiveColorShift));
    vec3 Scolor = Rcolor + Gcolor + Bcolor;

    float OStrength = 0.3 * TexColor.r + 0.6 * TexColor.g + 0.1 * TexColor.b;
    float RStrength = 0.3 * Scolor.r + 0.6 * Scolor.g + 0.1 * Scolor.b;
    Scolor *= OStrength / max(RStrength, 0.001);

    // 亮度频移乘数
    Scolor *= pow(Shift, RedShiftIntensityExponent);

    vec4 Layer = vec4(Scolor, TexColor.a);
    ApplyEmissionSign(Layer, E_emit, CameraEnergy);
    AddLayer(CurrentResult, Layer.rgb * Layer.a, Layer.a);

    return CurrentResult;
}
// 完美复刻原版逻辑的 3阶分形布朗运动 (3 Octaves FBM + Domain Warping)
float Fbm_Standalone(vec3 x) {
    vec2 sum = vec2(0.0);
    float ampl = 1.0;
    for (int i = 0; i < 3; ++i) {
        sum += ampl * PerlinNoise(x);
        // 原版的域扭曲(Domain Warping)逻辑，增加流体感
        x += 1.4 * sum.xyx * vec3(0.7, 0.6, 1.3);
        ampl *= 0.74;
        x *= vec3(4.0, 4.0, 4.0);
    }
    return sum.x;
}
RayColor DensestarColor(RayColor BaseColor, vec4 RayPos, vec4 LastRayPos,
                    vec4 P_cov, vec4 LastP_cov, float CameraEnergy,
                    float PhysicalSpinA, float PhysicalQ2, bool isoutgoing,
                    float EndStepSign, float dlambda)
{
    RayColor CurrentResult = BaseColor;
    // 如果不透明度已满，或者未启用致密星渲染，则直接返回
    if (iDensestarsurfaceR == 0.0) return CurrentResult;

    // 获取起点和终点的几何信息并升指标，求出坐标对仿射参量的导数 dX/dlambda
    KerrGeometry geo_last;
    ComputeGeometryScalars(LastRayPos.xyz, PhysicalSpinA, PhysicalQ2, 1.0, EndStepSign, isoutgoing, geo_last);
    vec4 V0 = RaiseIndex(LastP_cov, geo_last); 
    vec4 T0 = V0 * dlambda; 

    KerrGeometry geo_curr;
    ComputeGeometryScalars(RayPos.xyz, PhysicalSpinA, PhysicalQ2, 1.0, EndStepSign, isoutgoing, geo_curr);
    vec4 V1 = RaiseIndex(P_cov, geo_curr);     
    vec4 T1 = V1 * dlambda; 

    float TargetSignedR = iDensestarsurfaceR; 
    float TargetGeoR = abs(TargetSignedR); 
    
    vec3 O = LastRayPos.xyz;
    vec3 D_vec = RayPos.xyz - LastRayPos.xyz;

    // 椭球面求交
    vec2 roots = IntersectKerrEllipsoid(O, D_vec, TargetGeoR, PhysicalSpinA);
    
    float t_hits[2];
    t_hits[0] = roots.x;
    t_hits[1] = roots.y;
    // 确保按射线前进方向排序
    if (t_hits[0] > t_hits[1]) {
        float temp = t_hits[0]; t_hits[0] = t_hits[1]; t_hits[1] = temp;
    }
    
    for (int j = 0; j < 2; j++) {
        float t = t_hits[j];
        
        if (t >= 0.0 && t <= 1.0) {
            float HitPointSign = EndStepSign;
            if (HitPointSign * TargetSignedR < 0.0) continue;

            // 曲线与椭球面相交的牛顿迭代修整
            for(int iter = 0; iter < 2; iter++) {
                float t2 = t*t; float t3 = t2*t;
                vec4 H = vec4(2.0*t3 - 3.0*t2 + 1.0, t3 - 2.0*t2 + t, -2.0*t3 + 3.0*t2, t3 - t2);
                vec3 pos = (H.x*LastRayPos + H.y*T0 + H.z*RayPos + H.w*T1).xyz;
                float curR = KerrSchildRadius(pos, PhysicalSpinA, HitPointSign);
                
                float dt = 0.001;
                float nt = t + dt;
                float nt2 = nt*nt; float nt3 = nt2*nt;
                vec4 nH = vec4(2.0*nt3 - 3.0*nt2 + 1.0, nt3 - 2.0*nt2 + nt, -2.0*nt3 + 3.0*nt2, nt3 - nt2);
                vec3 npos = (nH.x*LastRayPos + nH.y*T0 + nH.z*RayPos + nH.w*T1).xyz;
                float nextR = KerrSchildRadius(npos, PhysicalSpinA, HitPointSign);
                
                float dr_dt = (nextR - curR) / dt;
                t -= (curR - TargetSignedR) / (dr_dt + 1e-12);
            }
            
            if (t < 0.0 || t > 1.0) continue; 
            
            // 提取高精度四维坐标与动量
            float t2 = t*t; float t3 = t2*t;
            vec4 H = vec4(2.0*t3 - 3.0*t2 + 1.0, t3 - 2.0*t2 + t, -2.0*t3 + 3.0*t2, t3 - t2);
            vec4 HitX = H.x*LastRayPos + H.y*T0 + H.z*RayPos + H.w*T1;
            
            vec3 HitPos = HitX.xyz;
            float HitTime = HitX.w;
            
            float CheckR = KerrSchildRadius(HitPos, PhysicalSpinA, HitPointSign);
            if (abs(CheckR - TargetSignedR) > 0.1 * TargetGeoR + 0.1) continue; 

            vec4 HitP_cov = mix(LastP_cov, P_cov, t);

            // 映射参考系以提取局部坐标
            vec3 PatternPos = HitPos;
            float PatternTime = HitTime;
            if (isoutgoing) {
                vec4 tempX = vec4(HitPos, HitTime);
                vec4 dummyP = vec4(0.0);
                transformKerrSchild_YSpin(tempX, HitPointSign, dummyP, 0.5, PhysicalSpinA, PhysicalQ2, true);
                PatternPos = tempX.xyz;
                PatternTime = tempX.w;
            }

            // --- 【核心修改：刚体角速度与四维速度】 ---
            float R2 = TargetSignedR * TargetSignedR;
            float a2 = PhysicalSpinA * PhysicalSpinA;
            float Omega_star = PhysicalSpinA / (R2 + a2); // 星体指定等角速度刚体旋转

            float EmissionTime = iBlackHoleTime + PatternTime;
            
            
            // 1. 获取归一化的表面坐标
            vec3 pos_tex = normalize(PatternPos);
            
            // 2. 将 3D 坐标随刚体自旋绕 Y 轴旋转
            float rotAngle = Omega_star * EmissionTime;
            float c_rot = cos(rotAngle);
            float s_rot = sin(rotAngle);
            pos_tex.xz = mat2(c_rot, s_rot, -s_rot, c_rot) * pos_tex.xz;
            
            // 3. 应用中子星的纹理缩放倍数
            pos_tex *= 4.0;
            
            // 4. 表面等离子体沸腾/流动动画 (利用 EmissionTime 替代原版的 starTime)
            // 原版: sin(starTime / 128.0 * 3.14) * 50.0
            // 这里我们调整一下时间缩放比例，保证视觉流动速度适当
            float animSpeed = EmissionTime * 0.01; 
            
            vec3 noisePos = vec3(
                pos_tex.x + sin(animSpeed) * 2.0,
                pos_tex.y + cos(animSpeed) * 2.0, 
                pos_tex.z
            );
            
            // 5. 采样独立实现的 3D FBM 噪声
            float noiseVal = Fbm_Standalone(noisePos);
            
            // 6. 将噪声映射为温度调制系数 (0.8 ~ 1.0 波动区间，完美复刻 MOD)
            float tempMod = clamp(noiseVal * 0.2 + 0.8,0.5,1.5);
            
            // 7. 映射到发光体的物理静止系温度 (基准温度乘以调制系数)
            // 你可以把 6000.0 替换为你的恒星基础温度变量（如果外部有传如 iDensestarTemp 等）
            float BaseTemp_Kelvin = 6000.0 * tempMod; 
            
            // =================================================================

            // --- 【核心修改：频移系数 g 计算】 ---
            // 星体刚体旋转的局部四维速度 U_star
            vec3 VelSpatial = Omega_star * vec3(HitPos.z, 0.0, -HitPos.x);
            vec4 U_star_unnorm = vec4(VelSpatial, 1.0); 
            
            KerrGeometry geo_hit;
            ComputeGeometryScalars(HitPos, PhysicalSpinA, PhysicalQ2, 1.0, HitPointSign, isoutgoing, geo_hit);
            vec4 U_star_lower = LowerIndex(U_star_unnorm, geo_hit);
            float norm_sq = dot(U_star_unnorm, U_star_lower);
            vec4 U_star = U_star_unnorm / sqrt(max(1e-9, abs(norm_sq)));

            // 发射能量与无穷远观测能量 (P_cov 的 w 分量为 -E_obs 守恒量)
            float E_emit_raw = -dot(HitP_cov, U_star);
            float g = CameraFrequencyRatio(CameraEnergy, E_emit_raw, 1e-9);


            // --- 【核心修改：计算频移后的温度与亮度】 ---
            // 观测温度 = 静止温度 * (g ^ 频移温度指数)
            float ObsTemp_Kelvin = BaseTemp_Kelvin * pow(g, iDensestarRedShiftColorExponent);
            
            // 获取对应色温的黑体颜色
            vec3 BlackBodyColor = KelvinToRgb(ObsTemp_Kelvin);

            // 观测亮度 = (自身静止温度导致的热辐射亮度基数) * (g ^ 频移亮度指数)
            float BaseIntensity = pow(BaseTemp_Kelvin / 6000.0, iDensestarBlackbodyIntensityExponent); 
            float RedshiftIntensity = pow(g, iDensestarRedShiftIntensityExponent);
            float FinalIntensity = BaseIntensity * RedshiftIntensity;
            // =================================================================
            // ↓↓↓ 测试/调试功能：八卦限颜色与经纬网棋盘格 (取消外部块注释即可生效) ↓↓↓
            if(iDEBUG==5)
            {
                // 获取归一化的随动局部坐标（因为上文 pos_tex 被 *= 4.0 放大过，需还原方向）
                vec3 unit_pos = normalize(pos_tex);
                
                // 1. 八卦限颜色：利用 step 判断 x, y, z 的正负号映射到 RGB
                vec3 octantColor = step(0.0, unit_pos); 
                // 为了避免纯黑(0,0,0)卦限看不见，将其映射到 0.2 ~ 1.0 范围
                octantColor = octantColor * 0.8 + 0.2;  

                // 2. 获取球坐标经纬度
// 2. 获取球坐标经纬度（包含针对 atan(0,0) 和 asin(>1) 的防 NaN 保护）
            float phi = atan(unit_pos.z, abs(unit_pos.x) < 1e-9 && abs(unit_pos.z) < 1e-9 ? 1e-9 : unit_pos.x); 
            float theta = asin(clamp(unit_pos.y, -1.0, 1.0));
                
                // 3. 计算棋盘格网格 (调节 6.0 这个系数可改变网格密度)
                float u = phi * 6.0;   
                float v = theta * 6.0; 
                float checker = mod(floor(u) + floor(v), 2.0); // 结果为 0.0 或 1.0
                
                // 4. 将棋盘格映射为亮度调节系数（例如暗格亮度 0.3，亮格亮度 1.0）
                float checkerIntensity = clamp(checker * 0.7 + 0.3,0.0,1.0);
                
                // 5. 覆写原物理计算结果 (保留了相对论红蓝移造成的 RedshiftIntensity，方便观察引力透镜和多普勒效应)
                BlackBodyColor = octantColor;
                FinalIntensity = checkerIntensity * RedshiftIntensity;
            }
            
            // ↑↑↑ 测试/调试功能结束 ↑↑↑
            // =================================================================
            vec4 StarCol = vec4(iDensestarBrightmut * BlackBodyColor * FinalIntensity, 1.0);
            
            ApplyEmissionSign(StarCol, E_emit_raw, CameraEnergy);
            AddLayer(CurrentResult, StarCol.rgb * StarCol.a, StarCol.a);
            if (CurrentResult.Transmission <= 0.0) break;
        }
    }

    return CurrentResult;
}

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
    vec3 grad_r = KerrRadialGradient(HitX.xyz, geo.r, geo.a2, geo.mu, geo.inv_sigma);
    float RadialMomentum = dot(grad_r, P_up.xyz);
    // 零能量或切向的临界点没有严格的符号分类，沿用当前可表示的正则支。
    if (RadialMomentum == 0.0 || HorizonEnergy == 0.0) return !isoutgoing;
    return (RadialMomentum < 0.0) != (HorizonEnergy < 0.0);
}

// 显示约定：Ingoing 支为未来/深色，Outgoing 支为过去/浅色；平行宇宙反色。
vec3 HorizonGridColor(float HorizonR, vec2 HorizonRadii,
                      bool IngoingBranch, float HorizonEnergy, float CameraEnergy)
{
    vec3 Hue = HorizonR == HorizonRadii.x ? vec3(0.0, 1.0, 0.0)
                                         : vec3(1.0, 0.0, 0.0);
    if (HorizonRadii.x == HorizonRadii.y) Hue = vec3(0.0, 0.6, 1.0);

    vec3 Color = IngoingBranch ? 0.6 * Hue : mix(Hue, vec3(1.0), 0.55);
    if (HorizonEnergy * CameraEnergy < 0.0) {
        Color = OppositeHue(Color);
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
    Phi += OmegaH * HitX.w + OmegaH * iBlackHoleTime;
    if (a == 0.0 || isoutgoing != IngoingBranch) return Phi;

    float OtherHorizonR = 2.0 * CONST_M - HorizonR;
    float HorizonGap = abs(HorizonR - OtherHorizonR);
    // 极端重合视界没有有限的两系相位拼接；只使用交点所在的正则系。
    if (HorizonGap == 0.0) return Phi;
    float PhaseShift = 4.0 * CONST_M * OmegaH * log(HorizonGap) - 2.0 * atan(a, HorizonR);
    return Phi + (IngoingBranch ? PhaseShift : -PhaseShift);
}

RayColor GridColorSimple(RayColor BaseColor, vec4 RayPos, vec4 LastRayPos,
               vec4 P_cov, vec4 LastP_cov, float CameraEnergy,
               float PhysicalSpinA, float PhysicalQ2, bool isoutgoing,
               float EndStepSign, float dlambda,bool showInnerGrid)
               {
    RayColor CurrentResult = BaseColor;
    if (CurrentResult.Transmission <= 0.0) return CurrentResult;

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
    if (bHasCrossed && (LastRayPos.y == 0.0 || RayPos.y == 0.0)) {
        // 交点就是端点，不必再解三次方程。
        t_cross = LastRayPos.y == 0.0 ? 0.0 : 1.0;
        DiskHitX = t_cross == 0.0 ? LastRayPos : RayPos;
        DiskHitPos = DiskHitX.xyz;
    } else if (bHasCrossed) {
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
        if (CurrentResult.Transmission <= 0.0) break;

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
                float Phi = Phi_raw + Omega * PatternTime + BaseOmega * iBlackHoleTime;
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
                        // 视界面的负能剔除由 HorizonGridColor 处理。
                        GridCol.rgb = HorizonGridColor(TargetSignedR, HorizonRadii, IngoingBranch,
                                                       HorizonEnergy, CameraEnergy);
                    }
                    else {
                        ApplyEmissionSign(GridCol, E_emit, CameraEnergy);
                    }

                    float Alpha = GridIntensity * 0.8 * GridCol.a; 
                    AddLayer(CurrentResult, GridCol.rgb * Alpha, Alpha);
                }
            }
        }
    }

    // 从盘面出发时仍要换侧，但不把起点的网格画在镜头上。
    if (bHasCrossed && t_cross > 0.0 && CurrentResult.Transmission > 0.0) {
        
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
            
            ApplyEmissionSign(GridCol, E_emit_disk, CameraEnergy);
            float Alpha = GridIntensity * 0.8 * GridCol.a;
            AddLayer(CurrentResult, GridCol.rgb * Alpha, Alpha);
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

RayColor FTP_DrawSchwarzschild(RayColor BaseColor, vec4 RayPos, vec4 LastRayPos,
                             vec4 P_cov, vec4 LastP_cov, float CameraEnergy,
                             float PhysicalSpinA, float PhysicalQ2, bool isoutgoing,
                             float EndStepSign, float dlambda) {
    if (BaseColor.Transmission <= 0.0 || abs(dlambda)<1e-30) return BaseColor;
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

    // Shift remains 1, as in the supplied shader. Retain its spectral palette.
    vec3 Scolor=baseAlbedo.r*WavelengthToRgb(645.0)
              +baseAlbedo.g*WavelengthToRgb(510.0)
              +baseAlbedo.b*WavelengthToRgb(440.0);
    Scolor/=max(dot(Scolor,vec3(0.3,0.6,0.1)),0.001);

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
        if (energySign * CameraEnergy < 0.0) {
            if (iWhitehole==0) return BaseColor;
            float cMax=max(max(Scolor.r,Scolor.g),Scolor.b);
            float cMin=min(min(Scolor.r,Scolor.g),Scolor.b);
            Scolor=vec3(cMax+cMin)-Scolor;
        }
    }
    // A coordinate sphere need not have a timelike surface everywhere near
    // the singularity. Do not use abs(normSq) to manufacture a four-velocity
    // or infer a negative-energy rejection there; retain the debug geometry.
    return RayColor(BaseColor.Radiance + Scolor * BaseColor.Transmission, 0.0);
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
        float h=sqrt(-disc);
        float angle=atan((r-0.5)/h);
        dt=0.5*log(max(abs(r*r-r+a*a+q2),1e-30))+(0.5-q2)*angle/h;
        dp=a*angle/h;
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

RayColor KN_Draw(FTP_Curve c, RayColor BaseColor, float dlambda, float CameraEnergy) {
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
                    if(iWhitehole==0 && hit.tangent.w*sign(dlambda)*sign(hit.U.w)*CameraEnergy<0.0)continue;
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
    if (energy * CameraEnergy < 0.0) {
        if(iWhitehole==0)return BaseColor;
        color = OppositeHue(color);
    }
    // Opaque surface: deliberately independent of coordinate step length.
    return RayColor(BaseColor.Radiance + color * BaseColor.Transmission, 0.0);
}

RayColor DrawFallingTestParticle(RayColor BaseColor,vec4 RayPos,vec4 LastRayPos,
                             vec4 P_cov, vec4 LastP_cov, float CameraEnergy, float PhysicalSpinA,
                             float PhysicalQ2,bool isoutgoing,float EndStepSign,float dlambda) {
    if(PhysicalSpinA==0.0&&PhysicalQ2==0.0)
        return FTP_DrawSchwarzschild(BaseColor, RayPos, LastRayPos, P_cov, LastP_cov, CameraEnergy,
                                    PhysicalSpinA,PhysicalQ2,isoutgoing,EndStepSign,dlambda);
    if(BaseColor.Transmission <= 0.0||abs(dlambda)<1e-30||EndStepSign<=0.0)return BaseColor;
    KerrGeometry g0,g1;
    ComputeGeometryScalars(LastRayPos.xyz,PhysicalSpinA,PhysicalQ2,1.0,EndStepSign,isoutgoing,g0);
    ComputeGeometryScalars(RayPos.xyz,PhysicalSpinA,PhysicalQ2,1.0,EndStepSign,isoutgoing,g1);
    vec4 T0=dlambda*RaiseIndex(LastP_cov,g0),T1=dlambda*RaiseIndex(P_cov,g1);
    vec4 delta=RayPos-LastRayPos;
    FTP_Curve c;
    c.c0=LastRayPos;c.c1=T0;c.c2=3.0*delta-2.0*T0-T1;c.c3=T0+T1-2.0*delta;
    c.a=PhysicalSpinA;c.Q2=PhysicalQ2;c.signR=EndStepSign;c.outgoing=isoutgoing;
    return KN_Draw(c, BaseColor, dlambda, CameraEnergy);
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
    if (AccretionRate < 1e-2) return false;
    if (JetBright <= 0.0) return false;
    return true;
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

struct TraceResult {
    vec3  EscapeDir;      // 最终逸出方向 (World Space)
    float FreqShift;      // 频移绝对值 |E_obs / E_emit|，符号编码在 Status 小数位。
    float Status;         // 0=Stop, 1=Sky, 2=Antiverse,3=不透明体积,4=光来自上个宇宙（出白洞）,5=光来自上个宇宙的antiverse
    vec4  AccumColor;     // 沿途辐亮度和不透明度，保留原 RGBA 读法
    float Transmission;   // 合成背景时直接使用 T，不从 AccumColor.a 反推
    bool  Spacelike;      // 合成全部光源后再作类空观者的色相旋转
    float CurrentSign;    // 最终宇宙符号
};

// 调试图覆盖整个像素，不再采样背景。
TraceResult DebugColor(TraceResult res, vec3 Color) {
    res.AccumColor = vec4(Color, 1.0);
    res.Status = 3.0;
    res.Transmission = 0.0;
    res.FreqShift = 0.0;
    res.EscapeDir = vec3(0.0);
    return res;
}

vec3 PolarizedColor(vec3 Color, vec2 StokesQU, int Mode) {
    if (Mode == 0) return Color;
    float Intensity = length(StokesQU);
    if (Mode == 1) {
        if (Intensity == 0.0) return vec3(0.0);
        float EVPA = 0.5 * atan(StokesQU.y, StokesQU.x);
        float Hue = (EVPA + kPi / 2.0) / kPi;
        vec3 Wave = abs(fract(Hue + vec3(3.0, 2.0, 1.0) / 3.0) * 6.0 - 3.0);
        return Intensity * clamp(Wave - 1.0, 0.0, 1.0);
    }

    // 马吕斯定律。没有偏振分量时透过一半。
    vec2 Axis = vec2(cos(2.0 * iPolarizationAngle), sin(2.0 * iPolarizationAngle));
    float Projection = Intensity == 0.0 ? 0.0 : dot(StokesQU, Axis) / Intensity;
    return Color * clamp(0.5 + 0.5 * Projection, 0.0, 1.0);
}

// 沿途颜色与天空分别保留。Status 每加 3 表示再跨一个宇宙，0.2 表示需要反色。
TraceResult FinishRay(RayColor Result, RayReceiver Receiver, vec2 StokesQU, bool Escaped,
                      vec3 Direction, float Side, int Crossings, float E_conserved) {
    TraceResult res;
    res.CurrentSign = Side;
    res.Spacelike = Receiver.Spacelike;
    res.Transmission = Result.Transmission;
    res.AccumColor = vec4(PolarizedColor(Result.Radiance, StokesQU, Receiver.Polarization),
                          1.0 - Result.Transmission);
    res.Status = Result.Transmission == 0.0 ? 3.0 : 0.0;
    res.EscapeDir = vec3(0.0);
    res.FreqShift = 0.0;
    if (!Escaped || Result.Transmission == 0.0) return res;

    res.EscapeDir = Direction;
    res.Status = (Side > 0.0 ? 1.0 : 2.0) + 3.0 * float(Crossings);
    if (E_conserved * Receiver.Energy < 0.0) res.Status += 0.2;

    // 无穷远发射能量为 -P_t。只限制显示频移，不改写动量或接收量。
    float Shift = CameraFrequencyRatio(Receiver.Energy, E_conserved, 1e-14);
    res.FreqShift = clamp(Shift, 1.0 / iBackShiftMax, iBackShiftMax);
    if (iDEBUG == 4) {
        float Heat = iBackShiftMax == 1.0 ? 0.5 : 0.5 + 0.5 * log(res.FreqShift) / log(iBackShiftMax);
        return DebugColor(res, vec3(Heat, 0.0, 1.0 - Heat));
    }
    return res;
}


TraceResult TraceRay(vec2 FragUv, vec2 Resolution)
{
    TraceResult res;
    res.EscapeDir = vec3(0.0);
    res.FreqShift = 0.0;
    res.Status    = 0.0; // Default: Stop
    res.AccumColor = vec4(0.0);
    res.Transmission = 0.0;
    res.Spacelike = false;

    bool bDeferredShadowCulling = false;

    // 两遍都用完整分辨率的像素坐标和时间生成抖动。
    // 禁止把 Y 翻转与前面的归一化合并，避免舍入差异改变同一像素的随机数。
    precise float PixelY = 1.0 - FragUv.y;
    FragUv.y = PixelY;
    float Fov = tan(iFovRadians / 2.0);
    vec2 Jitter = 0.5 * vec2(RandomStep(FragUv, fract(iTime + 0.5)),
                             RandomStep(FragUv, fract(iTime))) / Resolution;

    // -------------------------------------------------------------------------
    // 物理常数与黑洞参数
    // -------------------------------------------------------------------------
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
    float DiskArgument = kPhysicsFactor / iBlackHoleMassSol * (iMu / AccretionEffective) * (iAccretionRate);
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

    // BL半径等值面是扁球面，取赤道半径作包围球半径。
    float RaymarchingBoundary = length(vec2(TransportBoundary(), PhysicalSpinA));
    float BackgroundShiftMax = 2.0;
    float ShiftMax = 1.0; //吸积盘亮度最大值
    float CurrentUniverseSign = iUniverseSign;
    if (iBlackHoleMassSol<0.0)
    {
        CurrentUniverseSign=-CurrentUniverseSign;
    }

    // -------------------------------------------------------------------------
    // 相机系统与坐标变换
    // -------------------------------------------------------------------------
    // World Space
    vec3 CamToBHVecVisual = (iInverseCamRot * vec4(iBlackHoleRelativePosRs.xyz, 0.0)).xyz;
    vec3 RayPosWorld = -CamToBHVecVisual; 
    vec3 DiskNormalWorld = normalize((iInverseCamRot * vec4(iBlackHoleRelativeDiskNormal.xyz, 0.0)).xyz);
    vec3 DiskTangentWorld = normalize((iInverseCamRot * vec4(iBlackHoleRelativeDiskTangen.xyz, 0.0)).xyz);
    
    vec3 BH_Y = normalize(DiskNormalWorld);             
    vec3 BH_X = normalize(DiskTangentWorld);            
    BH_X = normalize(BH_X - dot(BH_X, BH_Y) * BH_Y);
    vec3 BH_Z = normalize(cross(BH_X, BH_Y));           
    mat3 LocalToWorldRot = mat3(BH_X, BH_Y, BH_Z);
    mat3 WorldToLocalRot = transpose(LocalToWorldRot);
    
    // 静态相机固定使用 Ingoing KS，内外视界之间即 II 区。
    // 三速和外传标架按输入的坐标片解释，U 的模方只决定观者的因果类型。
    bool isoutgoing = (iObserverMode == -1 || iObserverMode == 2 || iObserverMode == 3)
                     && iCamDataCoordisOutgoing == 1;
    vec3 RayPosLocal = (iObserverMode == -1) ? iBlackHoleRelativePosRs.xyz : WorldToLocalRot * RayPosWorld;
    mat3 CameraToLocal = (iObserverMode == -1) ? mat3(1.0) : WorldToLocalRot * mat3(iInverseCamRot);

    res.CurrentSign = CurrentUniverseSign;
    // Σ = 0 才是奇点。a 非零时只排除奇环，盘心及其余盘内点可以放置相机。
    if (RayPosLocal.y == 0.0 && dot(RayPosLocal.xz, RayPosLocal.xz) == PhysicalSpinA * PhysicalSpinA) {
        res.CurrentSign = CurrentUniverseSign;
        res.AccumColor.a = 1.0;
        return res;
    }

    float DistanceToBlackHole = length(RayPosLocal);

    // 先在相机事件处判定 U 的因果类型，再选取针孔或双曲视场。
    KerrGeometry CameraGeo;
    ComputeRayGeometry(RayPosLocal, PhysicalSpinA, PhysicalQ2, CurrentUniverseSign, isoutgoing, CameraGeo);

    // 在相机处构造标架。沿途计算频移和偏振只需传递接收端的量。
    mat4 CameraFrame_up;
    ObserverLens Lens;
    RayReceiver Receiver;
    if (!GetKSObserverFrame(RayPosLocal, CameraGeo, iObserverMode, isoutgoing,
                            CameraFrame_up, Lens, Receiver.Spacelike)) {
        res.CurrentSign = CurrentUniverseSign;
        res.AccumColor.a = 1.0;
        return res;
    }

    res.Spacelike = Receiver.Spacelike;
    // 精确类光时标架退化，没有单位接收者。直接结束，避免用零动量求包围球交点。
    Receiver.Energy = Lens.Scale;
    if (Lens.Scale == 0.0) {
        res.CurrentSign = CurrentUniverseSign;
        res.AccumColor.a = 1.0;
        return res;
    }

    // 偏振基底的构造需要类时观者的静止系。
    Receiver.Polarization = Receiver.Spacelike ? 0 : iPolarization;

    vec3 ViewDirLocal = CameraViewDirection(FragUv + Jitter, Fov, Resolution, Receiver.Spacelike);
    vec3 RayDir = CameraToLocal * ViewDirLocal;
    vec4 X = vec4(RayPosLocal, 0.0);
    vec4 P_cov;
    RayColor Result = RayColor(vec3(0.0), 1.0);
    bool bShouldContinueMarchRay = true;
    bool bWaitCalBack = false;

    // 包围球外按实际光子切向量直线传播。运动观者的屏幕方向一般不等于 KS 光线方向。
    bool HazeDeflected = false;
    bool FarCamera = DistanceToBlackHole > RaymarchingBoundary;
    if (FarCamera) {
        P_cov = GetInitialMomentum(ViewDirLocal, CameraToLocal, Lens, CameraGeo, CameraFrame_up, Receiver);
        vec4 Tangent = RaiseIndex(P_cov, CameraGeo);
        float Speed = length(Tangent.xyz);
        RayDir = -Tangent.xyz / Speed;

        float b = dot(RayPosLocal, RayDir);
        vec3 Closest = RayPosLocal - b * RayDir;
        float Delta = RaymarchingBoundary * RaymarchingBoundary - dot(Closest, Closest);
        if (Delta < 0.0 || b >= 0.0) {
            bShouldContinueMarchRay = false;
            bWaitCalBack = true;
        } else {
            float HalfChord = sqrt(Delta);
            RayPosLocal = Closest - HalfChord * RayDir;
            X = vec4(RayPosLocal, (b + HalfChord) * Tangent.w / Speed);
        }
    }

    if (iEnableHeatHaze == 1 &&  iInWhichUniverse==0 && CurrentUniverseSign>0.0)//热折射
    {
        // 1. 坐标与参数准备 (Rg 空间)
        vec3 pos_Rg_Start = X.xyz; 
        vec3 rayDirNorm = normalize(RayDir);

        float totalProbeDist = float(HAZE_PROBE_STEPS) * HAZE_STEP_SIZE;
        
        // [适配] 使用 iTime，取模防止噪声溢出
        float hazeTime = mod(iBlackHoleTime, 1000.0); 

        if(iDEBUG==1)
        {
            float debugAccum = 0.0;
            float debugStep = 1.0; 
            vec3 debugPos = pos_Rg_Start;
            
            float rotSpeedBase = 100.0 * HAZE_ROT_SPEED;
            float jetSpeedBase = 50.0 * HAZE_FLOW_SPEED;
            
            float ReferenceOmega = GetKeplerianAngularVelocity(6.0, 1.0, PhysicalSpinA, PhysicalQ2);
            float AdaptiveFrequency = abs(ReferenceOmega * rotSpeedBase) / (2.0 * kPi * 5.14);
            AdaptiveFrequency = max(AdaptiveFrequency, 0.1);
            float flowTime = hazeTime * AdaptiveFrequency;

            float phase1 = fract(flowTime); float phase2 = fract(flowTime + 0.5);
            float weight1 = 1.0 - abs(2.0 * phase1 - 1.0); float weight2 = 1.0 - abs(2.0 * phase2 - 1.0);
            float t_offset1 = phase1 - 0.5; float t_offset2 = phase2 - 0.5;
            
            float VerticalDrift1 = t_offset1 * 1.0; 
            float VerticalDrift2 = t_offset2 * 1.0;

            bool doLayer1 = weight1 > 0.05;
            bool doLayer2 = weight2 > 0.05;
            
            float wTotal = (doLayer1 ? weight1 : 0.0) + (doLayer2 ? weight2 : 0.0);
            float w1_norm = (doLayer1 && wTotal > 0.0) ? (weight1 / wTotal) : 0.0;
            float w2_norm = (doLayer2 && wTotal > 0.0) ? (weight2 / wTotal) : 0.0;

            for(int k=0; k<100; k++)
            {
                float valCombined = 0.0;

                float maskDisk = GetDiskHazeMask(debugPos, iInterRadiusRs, iOuterRadiusRs, iThinRs, iHopper);
                if (maskDisk > 0.001) {
                    float r_local = length(debugPos.xz);
                    float omega = GetKeplerianAngularVelocity(r_local, 1.0, PhysicalSpinA, PhysicalQ2);
                    
                    float vDisk = 0.0;
                    if (doLayer1) {
                        float angle1 = omega * rotSpeedBase * t_offset1;
                        float c1 = cos(angle1); float s1 = sin(angle1);
                        vec3 pos1 = debugPos;
                        pos1.x = debugPos.x * c1 - debugPos.z * s1;
                        pos1.z = debugPos.x * s1 + debugPos.z * c1;
                        pos1.y += VerticalDrift1; 
                        vDisk += GetBaseNoise(pos1) * w1_norm;
                    }
                    if (doLayer2) {
                        float angle2 = omega * rotSpeedBase * t_offset2;
                        float c2 = cos(angle2); float s2 = sin(angle2);
                        vec3 pos2 = debugPos;
                        pos2.x = debugPos.x * c2 - debugPos.z * s2;
                        pos2.z = debugPos.x * s2 + debugPos.z * c2;
                        pos2.y += VerticalDrift2;
                        vDisk += GetBaseNoise(pos2) * w2_norm;
                    }
                    valCombined += maskDisk * max(0.0, vDisk - HAZE_DENSITY_THRESHOLD);
                }

                float maskJet = GetJetHazeMask(debugPos, iInterRadiusRs, iOuterRadiusRs);
                if (maskJet > 0.001) {
                    float v_jet_mag = 0.9;
                    float vJet = 0.0;
                    
                    if (doLayer1) {
                        float dist1 = v_jet_mag * jetSpeedBase * t_offset1;
                        vec3 pos1 = debugPos; pos1.y -= sign(debugPos.y) * dist1;
                        vJet += GetBaseNoise(pos1) * w1_norm;
                    }
                    if (doLayer2) {
                        float dist2 = v_jet_mag * jetSpeedBase * t_offset2;
                        vec3 pos2 = debugPos; pos2.y -= sign(debugPos.y) * dist2;
                        vJet += GetBaseNoise(pos2) * w2_norm;
                    }
                    valCombined += maskJet * max(0.0, vJet - HAZE_DENSITY_THRESHOLD);
                }
                
                debugAccum += valCombined * 0.1; 
                debugPos += rayDirNorm * debugStep;
            }
            
           Result.Radiance += 0.1 * vec3(min(1.0, debugAccum));
        }
        

        //几何剔除优化
        if (IsInHazeBoundingVolume(pos_Rg_Start, totalProbeDist, iOuterRadiusRs)) 
        {
            vec3 accumulatedForce = vec3(0.0);
            float totalWeight = 0.0;

            // 累积探测
            for (int i = 0; i < HAZE_PROBE_STEPS; i++)
            {
                float marchDist = float(i + 1) * HAZE_STEP_SIZE; 
                vec3 probePos_Rg = pos_Rg_Start + rayDirNorm * marchDist;

                float t = float(i+1) / float(HAZE_PROBE_STEPS);
                float weight = min(min(3.0*t, 1.0), 3.05 - 3.0*t);
                
                vec3 forceSample = GetHazeForce(probePos_Rg, hazeTime, PhysicalSpinA, PhysicalQ2,
                                              iInterRadiusRs, iOuterRadiusRs, iThinRs, iHopper,
                                              iAccretionRate);
                
                accumulatedForce += forceSample * weight;
                totalWeight += weight;
            }

            vec3 avgHazeForce = accumulatedForce / max(0.001, totalWeight);

            // 偏转应用
            float forceMagSq = dot(avgHazeForce, avgHazeForce);
            if (forceMagSq > 1e-10)
            {
                vec3 forcePerp = avgHazeForce - dot(avgHazeForce, rayDirNorm) * rayDirNorm;
                // 计算总偏转量
                vec3 deflection = forcePerp * HAZE_STRENGTH * 25.0; 
                RayDir = normalize(RayDir + deflection * 0.1);
                if (FarCamera) {
                    P_cov.xyz = -abs(P_cov.w) * RayDir;
                    HazeDeflected = true;
                } else {
                    ViewDirLocal = transpose(CameraToLocal) * RayDir;
                    // 热扰动只改变片内方向，不改变由 U 和镜头后轴选定的分片。
                    if (Receiver.Spacelike) ViewDirLocal.z = -abs(ViewDirLocal.z);
                }
            }
            if(iDEBUG==1)
            {
                if (length(avgHazeForce) > 1e-4) {
                    vec3 debugVec = normalize(avgHazeForce) * 0.5 + 0.5;
                    debugVec *= (0.5 + 10.0 * length(avgHazeForce)); 
                    Result.Radiance += 0.1 * debugVec;
                }
            }
        }

    }
    
    if (!FarCamera) {
        P_cov = GetInitialMomentum(ViewDirLocal, CameraToLocal, Lens, CameraGeo, CameraFrame_up, Receiver);
    }

    // -------------------------------------------------------------------------
    // 初始化偏振基底
    // -------------------------------------------------------------------------
    vec2 WP_CamX = vec2(0.0);
    vec2 WP_CamY = vec2(0.0);
    vec2 StokesQU = vec2(0.0);

    if (bShouldContinueMarchRay && Receiver.Polarization != 0) {
        // Body 把 boost 前的正交空间轴映到 KS 系，Screen 给出镜头相对这些轴的朝向。
        // 直接传入的四维标架已与镜头对齐，光子在标架中的空间分量就是 ViewDirLocal。
        mat3x4 Body = mat3x4(CameraFrame_up);
        mat3 Screen = CameraToLocal;
        float InvGamma = 1.0;
        float TimeSign = 1.0;
        vec3 V = vec3(0.0);
        vec3 D = ViewDirLocal;
        if (iObserverMode != -1) {
            // 三维镜头的视线与光子空间动量反向。把有共同尺度的 U 还原到辅助正交标架。
            vec4 U = CameraFrame_up[3];
            U += 0.5 * CameraGeo.f * dot(CameraGeo.l_down, U) * CameraGeo.l_up;
            V = U.xyz / U.w;
            InvGamma = Lens.Scale / U.w;
            Body = mat3x4(mat4(1.0) - 0.5 * CameraGeo.f * outerProduct(CameraGeo.l_up, CameraGeo.l_down));
            D = -Screen * ViewDirLocal;
        }

        vec4 Rotation;
        if (HazeDeflected) {
            // 包围球外的热扰动直接改变了 KS 动量，用逆 boost 取得偏转后的镜头方向。
            vec3 Deflected = TimeSign * normalize(transpose(Body) * P_cov);
            Rotation = PolarizationRotation(Deflected, -V, InvGamma);
            D = RotatePolarization(Rotation, Deflected);
            Rotation.xyz = -Rotation.xyz;
        } else {
            Rotation = PolarizationRotation(D, V, InvGamma);
        }

        // 先把右轴和上轴投到波面。两次叉乘避免视线贴近某一根轴时相减损失精度。
        vec3 R = normalize(cross(D, cross(Screen[0], D)));
        vec3 Y = normalize(cross(D, cross(Screen[1], D)));
        vec4 Right = Body * RotatePolarization(Rotation, R);
        vec4 Up = Body * RotatePolarization(Rotation, Y);

        // Walker-Penrose 缩并中两张 KS 图的径向换系项相消，直接在相机所在图计算。
        vec4 FX_down = LowerIndex(Right, CameraGeo);
        vec4 FY_down = LowerIndex(Up, CameraGeo);
        WP_CamX = GetWalkerPenrose(X, P_cov, FX_down, PhysicalSpinA, PhysicalQ2, CameraGeo.r);
        WP_CamY = GetWalkerPenrose(X, P_cov, FY_down, PhysicalSpinA, PhysicalQ2, CameraGeo.r);
    }

    if (iDEBUG == 2) {
        return DebugColor(res, DebugInitialMomentum(P_cov, CameraGeo, CameraFrame_up, Receiver));
    }

    // 分片交界处的接收量为零，不让后续的频移下限把它重新照亮。
    if (Receiver.Energy == 0.0) {
        res.CurrentSign = CurrentUniverseSign;
        res.AccumColor.a = 1.0;
        return res;
    }
    if (isoutgoing && iObserverMode == -1)
    {
        // 以正r外边界为零点。时间平移，方位角连同动量一起旋转。
        ChartShift origin = CameraChartOrigin(PhysicalSpinA, PhysicalQ2);
        X.w += origin.Time;
        X.xyz = RotateChartDirection(X.xyz, origin.Phase);
        P_cov.xyz = RotateChartDirection(P_cov.xyz, origin.Phase);
    }
    float E_conserved = -P_cov.w;

    // -------------------------------------------------------------------------
    // 初始合法性检查与终结半径
    // -------------------------------------------------------------------------
    float TerminationR = -1.0; 
    bool HasTerminationR = false;
    float CameraStartR = KerrSchildRadius(RayPosLocal, PhysicalSpinA, CurrentUniverseSign);
    
    if (bShouldContinueMarchRay)
    {
        // 确定光线追踪终止半径 (非裸奇点)
        if (!bIsNakedSingularity && iWhitehole==0)
        {
            if (CameraStartR > EventHorizonR) TerminationR = EventHorizonR; 
            else if (CameraStartR > InnerHorizonR) TerminationR = InnerHorizonR;
            HasTerminationR = CameraStartR > InnerHorizonR;
        }
    }
    
    //计算光子壳最窄处作为回落剔除判断
    float ProgradePhotonRadius = bIsNakedSingularity ? 0.0 :
        EquatorialPhotonRadius(CONST_M, PhysicalQ2, abs(PhysicalSpinA), false);


#define SHADOW_SIZE_MULTIPLIER    0.995     // 阴影半径微调系数 (Multiplier for shadow radius)


    // -------------------------------------------------------------------------
    // 阴影剔除逻辑
    // -------------------------------------------------------------------------

    //非裸奇点、在universe侧、距离足够远(>RN视界或KN逆行光子轨道)、当前还需要继续步进
    float AbsSpinA = abs(CONST_M * iSpin);
    bool bIsRot = AbsSpinA > 1e-5;
    
    // 用相机视线与黑洞中心的夹角估算阴影，只适用于下方给出张角公式的静态和落体观者。
    if (!bIsNakedSingularity && CurrentUniverseSign > 0.0 && bShouldContinueMarchRay
        && iGrid == 0 && iWhitehole == 0 && (iObserverMode == 0 || iObserverMode == 1) && iEnableShadowCulling == 1)
    {
        // 预计算剔除启动的阈值半径
        float CullingStartRadius;
        
        if (!bIsRot) {
            // 纯RN/史瓦西黑洞：允许进入光子球内部，直到非常接近视界
            CullingStartRadius = 1.005 * EventHorizonR;
        } else {
            // 计算逆行光子轨道半径 r_B (凸出侧)
            // 使用 SolveQuarticU 计算 r_B (对应参数 +1.0)
            float u_B_calc = SolveQuarticU(CONST_M, PhysicalQ2, AbsSpinA, 1.0, true);
            float r_B_calc = (u_B_calc * u_B_calc + PhysicalQ2) / CONST_M;

            CullingStartRadius = r_B_calc + 0.05;
        }
        if (CameraStartR > CullingStartRadius)
        {
 // 计算视线与黑洞中心的夹角
            vec3 ToCenterDir = -normalize(RayPosLocal); // 局部系下黑洞在原点
            float CosAlpha = dot(normalize(RayDir), ToCenterDir);
            float RayAngle = acos(clamp(CosAlpha, -1.0, 1.0)); // 当前像素视线与黑洞中心的夹角

            // 估算阴影的大致可能张角，仅在这个区域内进一步计算
            float SafetyFactor = 2.5 + 1.1 * abs(iSpin) - 0.5*sqrt(abs(iQ2));
            float MaxShadowAngleEstimate = SafetyFactor * (2.0 * CONST_M) / max(1e-6, CameraStartR);
            if (RayAngle < MaxShadowAngleEstimate || CameraStartR < 3.0*EventHorizonR) // 大致朝向黑洞或在光子球内
            {
                float RayAngle = acos(CosAlpha); // 当前像素视线与黑洞中心的夹角
                bool bHitShadow = false; 
                
                if (!bIsRot)
                {
                    //球对称
                    float ShadowHalfAngle = GetShadowHalfAngleRN(CameraStartR, CONST_M, PhysicalQ2, iObserverMode);
                    ShadowHalfAngle *= SHADOW_SIZE_MULTIPLIER;
                    
                    if (RayAngle < ShadowHalfAngle) bHitShadow = true;
                }
                else
                {
                    float M = CONST_M;
                    float Q2 = PhysicalQ2;
                    float a = PhysicalSpinA; 
                    float a_abs = AbsSpinA; 
                    float a2 = a_abs*a_abs;
                    float r = CameraStartR;
                    
                    //极轴视角
                    float P = a2 + 2.0*Q2 - 3.0*M*M;
                    float K = 2.0*Q2*M + 2.0*M*a2 - 2.0*M*M*M;
                    float x_pole = SolveCubicMaxReal(P, K);
                    float r_p = M + x_pole;
                    float b_pole = sqrt(max(0.0, (2.0*r_p*(r_p*r_p + a2))/(r_p - M))); // 碰撞参数
                    
                    float Delta_r = r*r - 2.0*M*r + a2 + Q2;
                    
                    float SinOF_Stat = b_pole * sqrt(max(0.0, Delta_r)) / (r*r + a2);
                    // 极轴视角在剔除区(r > r_B > r_ps) 总是锐角
                    float CosOF_Stat = sqrt(max(0.0, 1.0 - SinOF_Stat * SinOF_Stat));
                    
                    float AngleOF = GetDropFrameAngle(SinOF_Stat, CosOF_Stat, r, M, Q2, a_abs, iObserverMode);
                    float LatFactor = abs(X.y) / length(X.xyz);

                    if (LatFactor > 0.99999)
                    {
                        float effectiveMult = SHADOW_SIZE_MULTIPLIER ;
                        if (RayAngle < AngleOF * effectiveMult) bHitShadow = true;
                    }
                    else
                    {
                        
                        // 赤道视角
                        // A点 (缺口/顺行): 对应方程减号项(-2a...), 且取较小根
                        float u_A = SolveQuarticU(M, Q2, a_abs, -1.0, true); 
                        float r_A_rad = (u_A * u_A + Q2) / M;
                        
                        float u_B = SolveQuarticU(M, Q2, a_abs, 1.0, true); 
                        float r_B_rad = (u_B * u_B + Q2) / M;
                        
                        float safe_a = max(1e-5, a_abs);
                        // Xi_A (缺口侧)
                        // Formula: xi = (r^2(3M-r) - a^2(M+r) - 2Q^2r) / (a(r-M))
                        float num_A = r_A_rad * r_A_rad * (3.0 * M - r_A_rad) - a2 * (M + r_A_rad) - 2.0 * Q2 * r_A_rad;
                        float xi_A = num_A / max(1e-9, safe_a * (r_A_rad - M));
                        // 负 Q2 的极端顺行轨道在 r=M，使用碰撞参数的解析极限。
                        if (HorizonDiscrim == 0.0 && Q2 < 0.0) xi_A = (M * M + a2) / safe_a;
                        // Xi_B (凸起侧)
                        float num_B = r_B_rad * r_B_rad * (3.0 * M - r_B_rad) - a2 * (M + r_B_rad) - 2.0 * Q2 * r_B_rad;
                        float xi_B = num_B / max(1e-9, safe_a * (r_B_rad - M));
                        
                        float Mr_Q2_Shadow = 2.0 * M * r - Q2;
                        float Sigma_Shadow = r * r; 
                        // 计算 BL 度规分量 (用于静态投影公式)
                        float g_tt_stat = -(1.0 - Mr_Q2_Shadow / Sigma_Shadow);
                        float gtphi_stat = -a_abs * Mr_Q2_Shadow / Sigma_Shadow; 
                        float D_cyl = gtphi_stat * gtphi_stat - g_tt_stat * (Sigma_Shadow + a2 + Mr_Q2_Shadow * a2 / Sigma_Shadow);
                        float InvSqrtD = 1.0 / sqrt(max(1e-9, D_cyl));
                        // 计算坐标系扭曲近似修正，Kerr-Schild 坐标系的径向与 Boyer-Lindquist 不同，存在 phi 方向的偏移。近似修正 a * r / Delta
                        float TwistCorrection = safe_a * r / max(1e-5, Delta_r);
                        
                        float SinOA_Stat = abs((xi_A + TwistCorrection) * g_tt_stat + gtphi_stat) * InvSqrtD;
                        float SinOB_Stat = abs((xi_B + TwistCorrection) * g_tt_stat + gtphi_stat) * InvSqrtD;
                        
                        // 计算 Cos (锐角)
                        float CosOA_Stat = sqrt(max(0.0, 1.0 - SinOA_Stat * SinOA_Stat));
                        float CosOB_Stat = sqrt(max(0.0, 1.0 - SinOB_Stat * SinOB_Stat));
                        
                        // 中心偏移 E
                        // 经测试，若使用近似公式 a*(rE+M)/(rE-M) ，则结果偏大 (偏向B点)，且a*越大、相机r越小，偏差越明显。此外，使用2.0*a将偏B，使用1.0*a将偏A。故取中间值 a(近时)到a*5/3(远时) 作为基准。
                        // 同时也叠加 TwistCorrection (因为坐标系扭曲是全局的)。
                        float xi_E_Corrected = (1.6666-2.0/r) * safe_a + TwistCorrection;
                        float SinOE_Stat = abs(xi_E_Corrected * g_tt_stat + gtphi_stat) * InvSqrtD;
                        float CosOE_Stat = sqrt(max(0.0, 1.0 - SinOE_Stat * SinOE_Stat));
                        
                        // 转换为落体视角角度
                        float AngleOA0 = GetDropFrameAngle(SinOA_Stat, CosOA_Stat, r, M, Q2, a_abs, iObserverMode);
                        float AngleOB0 = GetDropFrameAngle(SinOB_Stat, CosOB_Stat, r, M, Q2, a_abs, iObserverMode);
                        float AngleOE0 = GetDropFrameAngle(SinOE_Stat, CosOE_Stat, r, M, Q2, a_abs, iObserverMode);
                        // 垂直半轴 EC 在数学上可证明和相同Q的RN黑洞完全一致
                        float AngleEC0 = GetShadowHalfAngleRN(r, M, Q2, iObserverMode);
                        
                        // 混合
                        // 调试：如何选择混合函数。需要是一些凹函数。
                        float MixWA = clamp(tan(LatFactor*1.48)/10.98338,0.0,1.0);//指数函数在这里会前期太小、后期太大，所以用tan
                        float MixWB = pow(LatFactor, 2.5);//基本确定2.5
                        float MixWE = pow(LatFactor, 6.0);//基本确定6.0
                        float MixWCD = pow(LatFactor, 0.75);//基本确定0.75
                        
                        float AngleOA = mix(AngleOA0, AngleOF, MixWA);
                        float AngleOB = mix(AngleOB0, AngleOF, MixWB);
                        float AngleEC = mix(AngleEC0, AngleOF, MixWCD);
                        float AngleOE = mix(AngleOE0, 0.0,     MixWE);

                        float AberrationShift = 0.0;
                        if (iObserverMode == 1) {
                            // gtphi_stat是在赤道面上算出的，实际上切向速度随纬度变化(在两极处为0)
                            float SinTheta = sqrt(max(0.0, 1.0 - LatFactor * LatFactor));
                            float SinAberration = abs(gtphi_stat) * InvSqrtD * SinTheta; 
                            float CosAberration = sqrt(max(0.0, 1.0 - SinAberration * SinAberration));
                            // 算出横向光行差导致的视角偏移量
                            AberrationShift = 2.0*0.6666*a_abs*GetDropFrameAngle(SinAberration, CosAberration, r, M, Q2, a_abs, iObserverMode); 
                        }
                        // 视平面判定
                        // 局部系，Y是自旋轴。ToCenterDir是视线反向
                        vec3 SpinAxis = vec3(0.0, 1.0, 0.0);
                        vec3 ScreenUp = normalize(SpinAxis - dot(SpinAxis, ToCenterDir) * ToCenterDir);
                        vec3 ScreenRight = cross(ToCenterDir, ScreenUp);
                        vec3 VecToPixel = normalize(RayDir - dot(RayDir, ToCenterDir) * ToCenterDir);
                        float ProjU = dot(VecToPixel, ScreenRight);
                        float ProjV = dot(VecToPixel, ScreenUp);
                        float x_ang = ProjU * RayAngle;
                        float y_ang = ProjV * RayAngle;
                        
                        // 手性：a>0 时，凸起(B)在U轴正向(Right)，缺口(A)在U轴负向(Left)，E 点向 B 侧偏移
                        float SignChirality = sign(a); 
                        if (abs(a) < 1e-9) SignChirality = 1.0;
                        // E 的位置 (在 U 轴上的坐标)
                        float CenterEx = SignChirality * (AngleOE + AberrationShift);
                        float dx = x_ang - CenterEx;
                        float dy = y_ang;
                        
                        float RadiusA_from_E = 0.99*(AngleOA + AngleOE);
                        float RadiusB_from_E = max(1e-5, AngleOB - AngleOE);
                        
                        float CurrentHRadius;
                        float CurrentVRadius = AngleEC;
                        
                        if (iDEBUG == 1)
                        {
                            vec2 currP = vec2(x_ang, y_ang);
                            float dotSize = 0.002; // 调试点大小（弧度）
                            
                            // O是白色
                            vec2 ptO = vec2(0.0, 0.0);
                            if (length(currP - ptO) < dotSize) {
                                return DebugColor(res, Result.Radiance + 0.3 * vec3(1.0, 1.0, 1.0));
                            }
                            
                            // C、D、E是蓝色
                            vec2 ptE = vec2(CenterEx, 0.0);
                            vec2 ptC = vec2(CenterEx,  AngleEC);
                            vec2 ptD = vec2(CenterEx, -AngleEC);
                            if (length(currP - ptE) < dotSize || length(currP - ptC) < dotSize || length(currP - ptD) < dotSize) {
                                return DebugColor(res, Result.Radiance + 0.3 * vec3(0.0, 0.5, 1.0));
                            }
                            
                            // A、B是红色
                            vec2 ptA = vec2(CenterEx - SignChirality * RadiusA_from_E, 0.0);
                            vec2 ptB = vec2(CenterEx + SignChirality * RadiusB_from_E, 0.0);
                            if (length(currP - ptA) < dotSize || length(currP - ptB) < dotSize) {
                                return DebugColor(res, Result.Radiance + 0.3 * vec3(1.0, 0.0, 0.0));
                            }
                        }
                        
                        // 判断是在 E 的 "A侧" 还是 "B侧"
                        if (dx * SignChirality > 0.0) {
                            CurrentHRadius = RadiusB_from_E; // B侧 (凸起)
                        } else {
                            CurrentHRadius = RadiusA_from_E; // A侧 (缺口)
                            // A侧修正系数
                            float a_star = a_abs / CONST_M; 
                            float f4 = clamp(1.0-((r-30.0)/(80.0-30.0)),0.0,1.0); // 相机距离较远时，避免拉伸
                            float f3 = clamp((a_star - 0.9) / 0.1, 0.0, 1.0); // a*不高时，D形不明显，边缘还是接近椭圆的。所以，修正仅在 a* > 0.9 时生效，1.0时达到最大
                            float f2 = pow(1.0 - LatFactor, 1.0); // 随相机纬度变化。在到达极轴时，应完全没有修正，变回圆形
                            float u = clamp(abs(dx) / RadiusA_from_E, 0.0, 1.0); // u=1表示在A点(边缘)，u=0表示在E点。
                            float f1 = 0.36 * pow(u, 3.5); // 使用 pow 确保靠近中心时修正迅速消失
                            // 缩放使得原本在椭圆外的点被包含进阴影，形成比半椭圆更丰满的"D"形
                            CurrentVRadius *= (1.0 + f1 * f2 * f3 * f4);
                            float f5 = (1.0-2.0*LatFactor)*(1.0-pow(sqrt(abs(iQ2)),0.1));
                            CurrentHRadius *= 1.0+25.0*f4*f5*clamp(a_star - 0.98,0.0,0.02)*clamp(a_star - 0.98,0.0,0.02);
                        }
                        
                        float dist_sq = (dx*dx) / (CurrentHRadius*CurrentHRadius) + (dy*dy) / (CurrentVRadius*CurrentVRadius);
                        if (dist_sq < SHADOW_SIZE_MULTIPLIER * SHADOW_SIZE_MULTIPLIER) bHitShadow = true;
                    }
                }
                
                //执行剔除

                if (bHitShadow)
                {
                    bool bHasDisk = IsAccretionDiskVisible(iInterRadiusRs, iOuterRadiusRs, iThinRs, iHopper, iBrightmut, iDarkmut);
                    bool bHasJet  = IsJetVisible(iAccretionRate, iJetBrightmut);
                    
                    if (!bHasDisk && !bHasJet && iUseImageDisk == 0 && iDensestarsurfaceR == 0.0)
                    {
                        // 提前剔除的光线没有执行积分，步数图取蓝色端点。
                        if (iDEBUG == 3) return DebugColor(res, vec3(0.0, 0.0, 1.0));
                        if (iDEBUG == 1) return DebugColor(res, vec3(0.0, 0.5, 0.0));
                        res.AccumColor.a = 1.0;
                        res.Status = 3.0;
                        return res;
                    }
                    else if (iUseImageDisk == 0 && iDensestarsurfaceR == 0.0)
                    {
                        // 有盘或喷流，改终结半径，延迟剔除
                        float SafeCullRadius = max(iInterRadiusRs, 1.05 * EventHorizonR);
                        if (SafeCullRadius > TerminationR)
                        {
                            TerminationR = SafeCullRadius;
                            HasTerminationR = true;
                            bDeferredShadowCulling = true; // 标记：这是因为剔除而提升的终结半径
                        }
                    }
                }
            }
        }
    }



    float Extremality = 4.0 * HorizonDiscrim;
    float MaxStep=150.0+300.0/(1.0+1000.0*Extremality*Extremality);
    if(iWhitehole==1) MaxStep=1145;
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
    if(iWhitehole == 1 && !bIsNakedSingularity && CameraStartR <InnerHorizonR) universeoffset++;
    float LastDr = 0.0;           
    int RadialTurningCounts = 0;  
    float RayMarchPhase = RandomStep(FragUv, iTime); 
    float ThetaInShell=0;
    bool shiftinout=false;
    bool fromwhitehole=false;
    vec4 X_ingoing = X;
    vec4 P_cov_ingoing = P_cov;
    if (isoutgoing) {
        transformKerrSchild_YSpin(X_ingoing, CurrentUniverseSign, P_cov_ingoing,
                                  CONST_M, PhysicalSpinA, PhysicalQ2, isoutgoing);
    }
    vec4 LastX_ingoing = X_ingoing;
    vec4 LastP_cov_ingoing = P_cov_ingoing;
    // ----------------------------------------
    KerrGeometry geo;
    ComputeRayGeometry(X.xyz, PhysicalSpinA, PhysicalQ2, CurrentUniverseSign, isoutgoing, geo);
    State InitialState; InitialState.X = X; InitialState.P = P_cov;
    State k1 = GetDerivativesAnalytic(InitialState, PhysicalSpinA, PhysicalQ2, isoutgoing, geo);
    float NextStep = 0.1 * length(vec2(length(X.xz) - abs(PhysicalSpinA), X.y)) / max(length(k1.X) * iQuality, 1e-9);
    float IntegrationTolerance = max(1e-5 / pow(max(iQuality, 1.0), 4.0), 2e-8);//这里我有疑问rk4单步误差不是步长五次方而不是四次方吗？解释一下怎么回事
    while (bShouldContinueMarchRay)
    {
        DistanceToBlackHole = length(X.xyz);
        bool enteringBoundary = Count == 0 && dot(X.xyz, k1.X.xyz) > 0.0;
        if (DistanceToBlackHole > RaymarchingBoundary && !enteringBoundary)
        { 
            bShouldContinueMarchRay = false; 
            bWaitCalBack = true; 
            break;  //离开足够远
        }
        
        if (HasTerminationR && geo.r < TerminationR && !bIsNakedSingularity && iWhitehole==0)
        { 
            bShouldContinueMarchRay = false;
            bWaitCalBack = false;
            if (iDEBUG == 1) Result.Radiance += vec3(0.0, 0.3, 0.3) * Result.Transmission;
            break;  //视界判定情况1，直接进入视界判定区
        }

        if (Count >int(float( MaxStep)*iQuality*(1.0+0.3*iQuality))) 
        { 
            bShouldContinueMarchRay = false; 
            bWaitCalBack = false;
            if(bIsNakedSingularity&&RadialTurningCounts <= 2) bWaitCalBack = true;
            if (iDEBUG == 1) Result.Radiance += vec3(0.0, 0.3, 0.0) * Result.Transmission;
            break; //耗尽步数
        }

        State s0; s0.X = X; s0.P = P_cov;

        float CurrentDr = dot(geo.grad_r, k1.X.xyz);
        shiftinout = false;

        if (Count > 0 && CurrentDr * LastDr < 0.0) RadialTurningCounts++;
        if (Count==0) lastR = geo.r;

        // 两系间四矢量的1范数之比至多为√2+2(1+√2)|f|/(1-|f|)。
        // |f|≤0.1时达不到下面的两倍换系条件。
        if (abs(geo.f) > 0.1)
        {
            vec4 P_contra = RaiseIndex(P_cov, geo);
            float current_Sum = dot(abs(P_contra), vec4(1.0));
            // 试探换系
            vec4 test_X = X;
            vec4 test_P = P_cov;
            transformKerrSchild_YSpin(test_X, CurrentUniverseSign, test_P, CONST_M, PhysicalSpinA, PhysicalQ2, isoutgoing);
            
            KerrGeometry test_geo;
            ComputeRayGeometry(test_X.xyz, PhysicalSpinA, PhysicalQ2, CurrentUniverseSign, !isoutgoing, test_geo);
            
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
                k1 = GetDerivativesAnalytic(s0, PhysicalSpinA, PhysicalQ2, isoutgoing, geo);
                CurrentDr = dot(geo.grad_r, k1.X.xyz);
                shiftinout = true;

            }
        }
        LastDr = CurrentDr;

        if(geo.r < InnerHorizonR && lastR > InnerHorizonR) bEscapeInHorizon = true;    //检测穿进(追踪方向)内视界   
        if(geo.r < EventHorizonR && lastR > EventHorizonR) bEscapeOutHorizon = true;   //检测穿进(追踪方向)外视界   

        if(iWhitehole == 1 && !bIsNakedSingularity && geo.r < InnerHorizonR && lastR > InnerHorizonR) universeoffset++;    

        if (RadialTurningCounts > 2 )//靠近最大延拓黑洞时，能从月牙形阴影看到上上及更上宇宙的内容，但是这里暂时拦下
        {
            bShouldContinueMarchRay = false; bWaitCalBack = false;
            if (iDEBUG == 1) Result.Radiance += vec3(0.3, 0.0, 0.3) * Result.Transmission;
            break;//识别剔除束缚态光子轨道
        }

        

        if(iGrid==0 && iWhitehole==0)
        {
            if(geo.r > InnerHorizonR && lastR < InnerHorizonR) bIntoInHorizon = true;   //检测穿出(追踪方向)内视界    
            if(geo.r > EventHorizonR && lastR < EventHorizonR) bIntoOutHorizon = true;  //检测穿出(追踪方向)外视界    

            if ((CurrentUniverseSign > 0.0 || InnerHorizonR < 0.0) && !bIsNakedSingularity && iWhitehole==0)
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
                    if (DrDlambda > 1e-4) 
                    {
                        bShouldContinueMarchRay = false;
                        bWaitCalBack = false;
                        if (iDEBUG == 1) Result.Radiance += vec3(0.0, 0.0, 0.3) * Result.Transmission;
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
        LastX_ingoing = X_ingoing;
        LastP_cov_ingoing = P_cov_ingoing; // [新增] 缓存步进前的协变四动量
        // --------------------------------------------------

        
        vec4 P_contra_step = RaiseIndex(P_cov, geo);
        float Pdangerous=10000.0*max(1.0,pow(0.5/max(abs(iSpin),1e-6),3.0));
        if (P_contra_step.w > Pdangerous*iQuality && !bIsNakedSingularity && (CurrentUniverseSign > 0.0 || InnerHorizonR < 0.0))
        { 
            bShouldContinueMarchRay = false; 
            bWaitCalBack = false;
            if (iDEBUG == 1) Result.Radiance += vec3(0.3, 0.3, 0.2) * Result.Transmission;
            break; //视界判定情况3，凝结在视界
        }

        KerrGeometry finalGeo;
        StepGeodesicAdaptive(X, P_cov, E_conserved, -dLambda / iQuality, NextStep,
                             PhysicalSpinA, PhysicalQ2, CurrentUniverseSign, isoutgoing,
                             DistRing, IntegrationTolerance, k1, finalGeo);


        // 大概在这里分界，上面的内容基本上对 inout 不敏感，比如半径。

        // 将步进结果转换为统一的 Ingoing 系供后续渲染

        //获取当前步在 Ingoing 系下的状态
        X_ingoing = X;
        P_cov_ingoing = P_cov;
        if (isoutgoing) {
            transformKerrSchild_YSpin(X_ingoing, CurrentUniverseSign, P_cov_ingoing, CONST_M, PhysicalSpinA, PhysicalQ2, isoutgoing);
        }

        
        vec3 StepVec_ingoing = X_ingoing.xyz - LastX_ingoing.xyz; // [修改] 直接用 LastX_ingoing
        float ActualStepLength_ingoing = length(StepVec_ingoing);


        // 本段的起终点是 geo 和 finalGeo，第一步的 lastR 仍是相机半径。
        // 穿盘段的有符号半径会相消，不能用来估计环绕角。轴上也没有方位角。
        float EndRho = length(X_ingoing.xz);
        if (geo.r < 1.6 + pow(abs(iSpin), 0.666666) && geo.r * finalGeo.r > 0.0
            && ActualStepLength_ingoing > 0.0 && EndRho > 0.0) {
            float drdl = (finalGeo.r - geo.r) / ActualStepLength_ingoing;
            float azimuth = dot(-StepVec_ingoing, vec3(X_ingoing.z, 0.0, -X_ingoing.x)) / ActualStepLength_ingoing / EndRho;
            float rotfact = clamp(1.0 + iBoostRot * azimuth * clamp(iSpin, -1.0, 1.0), 0.0, 2.0);
            ThetaInShell += ActualStepLength_ingoing / (0.5 * (geo.r + finalGeo.r)) / (1.0 + 1000.0 * drdl * drdl)
                          * rotfact * clamp(11.0 - 10.0 * (iSpin * iSpin + iQ2), 0.0, 1.0);
        }

        lastR = geo.r;
        
        geo = finalGeo;
        bool ShowInnerGrid=true;
        if (iWhitehole == 0 && !bIsNakedSingularity && //类似于视界判定情况1，直接进入视界判定区，这个在有网格也生效.这个判定和上面的直接进入判定以及更下面的不可逃逸剔除有重叠，但这个必须在最前面（），为了InnerGrid不漏光，因为ks系步长可以一次从外视界外进到内视界内，导致在外面看到内视界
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
        if (CurrentUniverseSign > 0.0 && iBlackHoleMassSol > 0.0 &&   int(33+iInWhichUniverse-universeoffset)%3==0       )
        {
           if(IsAccretionDiskVisible(iInterRadiusRs, iOuterRadiusRs, iThinRs, iHopper, iBrightmut, iDarkmut))
           {
               Result = DiskColor(Result, X, LastX, P_cov, LastP_cov, E_conserved, Receiver,
                             iInterRadiusRs, iOuterRadiusRs, iThinRs, iHopper, iBrightmut, iDarkmut, iReddening, iSaturation, DiskArgument, 
                             iBlackbodyIntensityExponent, iRedShiftColorExponent, iRedShiftIntensityExponent, PeakTemperature, ShiftMax, 
                             PhysicalSpinA, 
                             PhysicalQ2, isoutgoing, 
                             ThetaInShell,
                             RayMarchPhase,WP_CamX, WP_CamY, StokesQU 
                             ); 


           }
           if(IsJetVisible(iAccretionRate, iJetBrightmut)){
               Result = JetColor(Result, X, LastX, P_cov, LastP_cov, E_conserved, Receiver,
                             iInterRadiusRs, iOuterRadiusRs, iJetRedShiftIntensityExponent, iJetBrightmut, iReddening, iJetSaturation, iAccretionRate, iJetShiftMax, 
                             PhysicalSpinA, 
                             PhysicalQ2, isoutgoing,               // 传入当前的 isoutgoing 标志
                             RayMarchPhase 
                             ); 
           }
           if (iUseImageDisk != 0) {
               Result = ImageDiskColor(Result, X, LastX, P_cov, LastP_cov, Receiver.Energy,
                                       PhysicalSpinA, PhysicalQ2, isoutgoing,
                                       CurrentUniverseSign, -dLambda/iQuality,
                                       iInterRadiusRs, iOuterRadiusRs,
                                       iRedShiftColorExponent, iRedShiftIntensityExponent);
           }
        }
        // if (CurrentUniverseSign > 0.0 && iBlackHoleMassSol > 0.0 &&   int(33+iInWhichUniverse-universeoffset)%3==1       )
        //{
        //   if(IsAccretionDiskVisible(iInterRadiusRs, iOuterRadiusRs, iThinRs, iHopper, iBrightmut, iDarkmut))
        //   {
        //       Result = DiskColortoBlue(Result, ActualStepLength_ingoing, X_ingoing, LastX_ingoing,
        //                     RayDir_ingoing, LastDir_ingoing, P_cov_ingoing, E_conserved, Receiver,
        //                     iInterRadiusRs, iOuterRadiusRs, iThinRs, iHopper, iBrightmut, iDarkmut, iReddening, iSaturation, DiskArgument, 
        //                     iBlackbodyIntensityExponent, iRedShiftColorExponent, iRedShiftIntensityExponent, PeakTemperature, ShiftMax, 
        //                     clamp(PhysicalSpinA, -0.49, 0.49), 
        //                     PhysicalQ2, false, 
        //                     ThetaInShell,
        //                     RayMarchPhase 
        //                     ); 
        //   }
        //   if(IsJetVisible(iAccretionRate, iJetBrightmut)){
        //       Result = JetColor(Result, ActualStepLength_ingoing, X_ingoing, LastX_ingoing,
        //                     RayDir_ingoing, LastDir_ingoing, P_cov_ingoing, E_conserved, Receiver,
        //                     iInterRadiusRs, iOuterRadiusRs, iJetRedShiftIntensityExponent, iJetBrightmut, iReddening, iJetSaturation, iAccretionRate, iJetShiftMax, 
        //                     clamp(PhysicalSpinA, -0.049, 0.049), 
        //                     PhysicalQ2 , false,
        //                     RayMarchPhase // <----- 补上被漏掉的这一项
        //                     ); 
        //   }
        //}
        if(iDensestarsurfaceR!=0.0&&(bIsNakedSingularity||iDensestarsurfaceR>EventHorizonR)&&   int(33+iInWhichUniverse-universeoffset)%3==0       )
        {
            Result = DensestarColor(Result, X, LastX, P_cov, LastP_cov, Receiver.Energy,
                        PhysicalSpinA, 
                        PhysicalQ2, isoutgoing,
                        CurrentUniverseSign,-dLambda/iQuality);
        }
        if (iGrid == 1)
        {
            Result = GridColorSimple(Result, X, LastX, P_cov, LastP_cov, Receiver.Energy,
                        PhysicalSpinA, 
                        PhysicalQ2, isoutgoing, // 新增 isoutgoing 传参
                        CurrentUniverseSign,-dLambda/iQuality,ShowInnerGrid);
        }
        //Result = DrawFallingWhiteDot(Result, X, LastX, P_cov,LastP_cov,
        //                PhysicalSpinA, 
        //                PhysicalQ2, isoutgoing,
        //                CurrentUniverseSign,-dLambda/iQuality);
        //        if (CurrentUniverseSign > 0.0) {
        //    Result = DrawFallingTestParticle(Result, X, LastX, P_cov, LastP_cov, Receiver.Energy,
        //                                     PhysicalSpinA, PhysicalQ2, isoutgoing,
        //                                     CurrentUniverseSign, -dLambda/iQuality);
        //}
        if (Result.Transmission <= 0.0) { bShouldContinueMarchRay = false; bWaitCalBack = false; break; }
        

        Count++;
    }

    res.CurrentSign = CurrentUniverseSign;
    if (iDEBUG == 3) {
        float Heat = clamp(float(Count) / MaxStep, 0.0, 1.0);
        return DebugColor(res, vec3(Heat, 0.0, 1.0 - Heat));
    }

    if (bDeferredShadowCulling && !bIsNakedSingularity && !bWaitCalBack) {
        if (iDEBUG == 1) Result.Radiance += vec3(0.0, 0.5, 0.0) * Result.Transmission;
        Result.Transmission = 0.0;
    }

    vec3 Direction = vec3(0.0);
    if (bWaitCalBack && Result.Transmission > 0.0) {
        KerrGeometry geo_sky;
        ComputeRayGeometry(X_ingoing.xyz, PhysicalSpinA, PhysicalQ2, CurrentUniverseSign, false, geo_sky);
        vec4 P_up_sky = RaiseIndex(P_cov_ingoing, geo_sky);
        
        // 天空盒方向使用Ingoing系局部动量方向
        Direction = LocalToWorldRot * normalize(-P_up_sky.xyz);
        
        // 检测是否为 NaN 或 Inf
        bool isInvalid = any(isnan(Direction)) || any(isinf(Direction));
        
        if (DistanceToBlackHole > RaymarchingBoundary ) 
        {
            Direction = LocalToWorldRot * normalize(-P_cov_ingoing.xyz);
        }
        if(isInvalid) 
        {
            Direction = LocalToWorldRot * normalize(RayDir);
        }
    }

    int Offset = iWhitehole == 1 && !bIsNakedSingularity ? universeoffset : 0;
    return FinishRay(Result, Receiver, StokesQU, bWaitCalBack, Direction,
                     CurrentUniverseSign, Offset, E_conserved);
}

// =============================================================================
// SECTION 9: 天空合成和类空观者的显示色
// =============================================================================

// HSV 色相逆时针旋转 90°。以 60° 为一格，灰色没有色相，直接保留。
vec3 SpacelikeDisplayColor(vec3 Color) {
    float High = max(Color.r, max(Color.g, Color.b));
    float Low = min(Color.r, min(Color.g, Color.b));
    float Chroma = High - Low;
    if (Chroma == 0.0) return Color;

    float Hue = High == Color.r ? (Color.g - Color.b) / Chroma
              : High == Color.g ? 2.0 + (Color.b - Color.r) / Chroma
                                : 4.0 + (Color.r - Color.g) / Chroma;
    vec3 Wave = abs(mod(Hue + 1.5 + vec3(0.0, 4.0, 2.0), 6.0) - 3.0);
    return Low + Chroma * clamp(Wave - 1.0, 0.0, 1.0);
}

// 盘、喷流、网格和天空各自在发射处判定反色。透射只作用于后方的光，最后统一转色相。
vec4 CompositeRay(TraceResult Ray, float Magnification, float ScreenSolidAngle) {
    vec3 Color = Ray.AccumColor.rgb;
    if (Ray.Transmission > 0.0 && Ray.FreqShift > 0.0) {
        vec3 Sky = SampleBackground(Ray.EscapeDir, Ray.FreqShift, Ray.Status,
                                    Magnification, ScreenSolidAngle).rgb;
        float T = Ray.Transmission;
        vec3 Transmission = vec3(T, pow(T, 1.6), T * T * sqrt(T));
        Color += Sky * Transmission;
    }
    if (Ray.Spacelike) Color = SpacelikeDisplayColor(Color);
    return vec4(Color, 1.0);
}

// 单次绘制直接调用 RenderBlackHole。分两遍绘制时可先 TraceRay，再用 CompositeRay 合成。
vec4 RenderBlackHole(vec2 FragUv, vec2 Resolution) {
    TraceResult Ray = TraceRay(FragUv, Resolution);
    float ScreenSolidAngle = 0.0;
    float Magnification = 1.0;
    if (iDEBUG == 6) {
        vec2 Uv = vec2(FragUv.x, 1.0 - FragUv.y);
        vec3 View = CameraViewDirection(Uv, tan(0.5 * iFovRadians), Resolution, Ray.Spacelike);
        ScreenSolidAngle = length(cross(dFdx(View), dFdy(View)));
        float SkySolidAngle = length(cross(dFdx(Ray.EscapeDir), dFdy(Ray.EscapeDir)));
        Magnification = ScreenSolidAngle / max(SkySolidAngle, 1e-12);
    }
    return CompositeRay(Ray, Magnification, ScreenSolidAngle);
}
