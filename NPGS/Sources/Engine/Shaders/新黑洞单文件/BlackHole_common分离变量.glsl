// 每条粗采样光记录最多八个网格交点；溢出标为不确定，交给全分辨率追踪。
#if defined(GRID_PHASE_WRITE) || defined(GRID_PHASE_READ)
const int GridPhaseCapacity = 8;
struct GridPhaseHit {
    float U, V, WidthU, WidthV;
    uint Tag;
};
struct GridPhaseRay {
    int Count;
    GridPhaseHit Hits[GridPhaseCapacity];
};
layout(set = 1, binding = 10, std430)
#ifdef GRID_PHASE_WRITE
writeonly
#else
readonly
#endif
buffer GridPhaseBuffer { GridPhaseRay GridPhaseRays[]; };
#endif

#ifdef GRID_PHASE_WRITE
bool GridPhaseEnabled = false;
uint GridPhasePixel;
int GridPhaseCount = 0;
void RecordGridPhase(vec2 phase, vec2 width, uint tag) {
    if (!GridPhaseEnabled || GridPhaseCount < 0) return;
    if (GridPhaseCount == GridPhaseCapacity || any(isnan(phase)) || any(isinf(phase))
        || any(isnan(width)) || any(isinf(width))) { GridPhaseCount = -1; return; }
    GridPhaseRays[GridPhasePixel].Hits[GridPhaseCount] = GridPhaseHit(phase.x, phase.y, width.x, width.y, tag);
    GridPhaseCount++;
}
#endif

#extension GL_EXT_control_flow_attributes : enable

#extension GL_EXT_samplerless_texture_functions : enable
#include "Common/CoordConverter.glsl"
#include "Common/NumericConstants.glsl"

// 几何量以 Rs 为长度单位，M=1/2，物理 a=iSpin/2，Q²=iQ2/4。
// 四维向量统一按 (x,y,z,t) 存放；P 为协变光动量，E=−P.w，逆变四速记 U。
// 分离积分使用 Mino 参数 γ，dλ=Σdγ；N 为单位球面位置，W=dN/dγ。
// r 表示有符号 BL 半径；rho/距离表示非负尺度。Q² 可为负，不是 |Q|²。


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
                                         //当 abs(iCameraProjection.w) = 3 时，另在 w 中传入用双精度算出的 r−1/2。
    vec4  iBlackHoleRelativeDiskNormal;  //黑洞在相机系下吸积盘法向兼自旋正方向。单位倍Rs
    vec4  iBlackHoleRelativeDiskTangen;  //黑洞在相机系下吸积盘切向。单位倍Rs

    vec4  iCameraVelocity;               //模式 2、3 传入黑洞 KS 系下的坐标三速 v = dx/dt，分别用 (v, 1)、(-v, 1) 构造四速。
                                         //模式 -1 使用 iCameraView 时传入桥接 boost 的单位法向轴。
                                         //基础四维接口用 zw 传入中心光线的接收量和 U²（类时 -1，类空 +1）。
                                         //w 为 0 时，第四根轴就是实际 U，由标架判断类时、类空。

    vec4  ie1_up;                        //四维模式下的第一根空间轴，使用 iCameraView 时传入机身轴。
    vec4  ie2_up;                        //四维模式下的第二根空间轴，使用 iCameraView 时传入机身轴。
    vec4  ie3_up;                        //新接口类空相机的 E_z 为类时；类时相机则为类空。
    vec4  iU_up ;                        //基础接口为镜头纵轴，使用 iCameraView 时传入机身 U。

    mat4x4 iCameraView;                  // 镜头的机身系数；类空为 -cU/缩放R/缩放V/缩放H
    vec4  iCameraProjection;             // x:类空双曲视场, y:c或时间定向, z:桥接1/gamma, sign(w):机身U²；abs(w)≥2 启用 RayFrame

    mat4x4 iCameraRayFrame;              // 类时或类空标架各轴的 (W,E)，由 CPU 以双精度消去径向大分量。
    vec4  iCameraRadialFrame;            // 各机身轴的 dr/dlambda。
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

// 三列向量的有向体积，用于求解局部标架。
// 输入 a、b、c，返回三阶行列式。
float det3(vec3 a, vec3 b, vec3 c) {
    return dot(a, cross(b, c));
}

// 生成确定性的采样抖动。
// 输入二维坐标 Input 和 Seed，返回 [0,1) 的伪随机数。
float RandomStep(vec2 Input, float Seed)
{
    return fract(sin(dot(Input + fract(11.4514 * sin(Seed)), vec2(12.9898, 78.233))) * 43758.5453);
}


// 两端一阶导数为零的三次插值。
// 输入 x∈[0,1]，返回 3x²−2x³；
// 不在此钳制输入。
float CubicInterpolate(float x)
{
    return 3.0 * pow(x, 2.0) - 2.0 * pow(x, 3.0);
}


// 平滑插值三维格点噪声。
// 输入 Position，返回相邻八个格点随机值的插值，供体积密度使用。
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


// 把非负强度柔和压到 [0,1)。
// 输入 x，返回 max(x,0)/(1+max(x,0))。
float SoftSaturate(float x)
{
    return 1.0 - 1.0 / (max(x, 0.0) + 1.0);
}


// 一维格点噪声。
// 输入 Position，返回相邻两个格点的三次插值。
float PerlinNoise1D(float Position)
{
    float PosInt   = floor(Position);
    float PosFloat = fract(Position);
    float v0 = 2.0 * fract(sin(PosInt * 12.9898) * 43758.5453) - 1.0;
    float v1 = 2.0 * fract(sin((PosInt + 1.0) * 12.9898) * 43758.5453) - 1.0;
    return v1 * CubicInterpolate(PosFloat) + v0 * CubicInterpolate(1.0 - PosFloat);
}


// 叠加吸积盘不同尺度的密度结构。
// 输入 Position、起止层级和 ContrastLevel，返回多层噪声强度。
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


// 平面内两方向的有向夹角。
// 输入非零 v1、v2，返回按点积补齐象限的弧度角。
float Vec2ToTheta(vec2 v1, vec2 v2)
{
    float VecDot   = dot(v1, v2);
    float VecCross = v1.x * v2.y - v1.y * v2.x;
    float Angle    = asin(0.999999 * VecCross / (length(v1) * length(v2)));
    float Dx = step(0.0, VecDot);
    float Cx = step(0.0, VecCross);
    return mix(mix(-kPi - Angle, kPi - Angle, Cx), Angle, Dx);
}


// 峰值归一化的 x^Alpha(1−x)^Beta 轮廓。
// 输入 x∈[0,1] 和两侧形状指数，返回剖面权重。
float Shape(float x, float Alpha, float Beta)
{
    float k = pow(Alpha + Beta, Alpha + Beta) / (pow(Alpha, Alpha) * pow(Beta, Beta));
    return k * pow(x, Alpha) * pow(1.0 - x, Beta);
}



// =============================================================================
// SECTION 3: 颜色与光谱函数     采样与后处理
// =============================================================================


// 黑体温度的 RGB 近似。
// 输入 Kelvin 温度，返回用于着色的三通道颜色。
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


// 可见光波长的 RGB 近似。
// 输入 wavelength（nm），返回含可见范围边缘衰减的颜色。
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


// 对合成辐射作显示映射。
// 输入 Result 和频移 shift，返回处理后的 RGBA；
// 显示参数取自 uniform。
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

vec4 FullAudit = vec4(-4.0);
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


// KN 赤道圆周运动的角速度。
// 输入 Radius、Rs、物理 a 与 Q²，返回选定旋向的 dφ/dt；
// 负根号部分按当前模型截为零。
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

// 求 Δ=0 的两根。
// 输入物理 a、Q²，返回 (r外,r内)；
// 调用方负责判定是否实际存在视界。
vec2 KerrHorizonRadii(float a, float Q2) {
    float SpinCharge = a * a + Q2;
    float OuterR = CONST_M + sqrt(max(0.0, CONST_M * CONST_M - SpinCharge));
    return vec2(OuterR, SpinCharge / OuterR);
}
// 计算 ZAMO (零角动量观测者) 的角速度 Omega

// 局部零角动量观者的角速度。
// 输入 BL r、自旋 a、Q² 和 KS 高度 y，返回 −g_tφ/g_φφ。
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

// 直线与定 BL 半径椭球面的交点。
// 输入 O、D、r、a，返回 O+tD 的两个 t；
// 无实交点返回负值标记。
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

// 输入|r|和衰减终止半径，返回d²w/dr²。用来计算段内插值的径向二阶导数。
float RadialFadeSecond(float radius, float boundary)
{
    if (radius <= 100.0 || radius >= boundary)
        return 0.0;

    float width = boundary - 100.0;
    float u = (radius - 100.0) / width;
    float v = (boundary - radius) / width;
    return -60.0 * u * v * v * (2.0 - 5.0 * u) / (width * width);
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
void TransportChart(inout vec4 X, float Side, inout vec4 P, float M, float a, float Q2, bool OutToIn)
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
    vec2  Fade;           // 光线所在处的w和dw/dr
    vec3  grad_r;         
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

// 恢复 ∂r/∂xᵢ。
// 输入位置 X 及已计算的 geo，更新 geo.grad_r，其余几何量保持不变。
void ComputeRadialGradient(vec3 X, inout KerrGeometry geo) {
    if (geo.a2 == 0.0) {
        geo.grad_r = X / geo.r;
        return;
    }
    geo.grad_r = KerrRadialGradient(X, geo.r, geo.a2, geo.mu, geo.inv_sigma);
}

//ks系的形式使得度规与矢量的乘法可以优化
//升指标和降指标。虽然变量名用的P，但是可以用于任何符合变换规则的矢量
//  P^u = g^uv P_v
// g^uv = eta^uv - f * l^u * l^v

// 用 KS 逆度规升指标。
// 输入协变四动量 P_cov 和 geo，返回逆变四动量；
// 四维分量顺序为 (x,y,z,t)。
vec4 RaiseIndex(vec4 P_cov, KerrGeometry geo) {
    // eta^uv = diag(1, 1, 1, -1)
    vec4 P_flat = vec4(P_cov.xyz, -P_cov.w); 

    float L_dot_P = dot(geo.l_up, P_cov);
    
    return P_flat - geo.f * L_dot_P * geo.l_up;
}

// P_u = g_uv P^v
// g_uv = eta_uv + f * l_u * l_v

// 用 KS 度规降指标。
// 输入逆变四向量 P_contra 和 geo，返回对应协变四向量。
vec4 LowerIndex(vec4 P_contra, KerrGeometry geo) {
    // eta_uv = diag(1, 1, 1, -1)
    vec4 P_flat = vec4(P_contra.xyz, -P_contra.w);
    
    float L_dot_P = dot(geo.l_down, P_contra);
    
    return P_flat + geo.f * L_dot_P * geo.l_down;
}

// 构造当前径向淡出度规中的落体观者。
// 输入 X、geo 和 KS 系方向，返回归一化的逆变四速。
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

// 外传标架可直接提供分离方程的初值，避免在视界附近从单精度 KS 动量反求。
struct SeparatedRaySeed {
    bool Ready;
    vec3 W;               // 单位球面上的角向速度 dN/dγ
    float Dr;             // 径向速度 dr/dλ
};

bool HasCausalCamera()
{
    return iObserverMode == -1 && iCameraProjection.w != 0.0;
}

// 外传镜头在机身标架中合成光线。分片交界处所有像素只保留同一条零方向。
vec4 CausalCameraRay(vec4 screenRay, out float CameraEnergy) {
    bool space=iCameraProjection.x != 0.0;
    vec4 coefficients=iCameraView*screenRay;
    if (space) coefficients=iCameraView*vec4(-screenRay.w,screenRay.yz,1.0);
    float scale=iCameraProjection.z, s=sign(iCameraProjection.w);
    CameraEnergy = -s * coefficients.x * scale;
    if (iCameraVelocity == vec4(0.0)) return coefficients;
    vec4 axis=iCameraVelocity, u=vec4(1,0,0,0);
    if (scale == 0.0) {
        CameraEnergy = 0.0;
        float future=s<0.0?iCameraView[0].x:sign(axis.w);
        return future*(u+axis);
    }
    float along=dot(vec4(s,1,1,-s)*coefficients,axis)/(-s);
    vec4 transverse=coefficients-coefficients.x*u-along*axis;
    float transverse2=max(0.0,dot(vec4(s,1,1,-s)*transverse,transverse));
    float plus=0.5*(coefficients.x+along), minus=0.5*(coefficients.x-along);
    // 用类光条件恢复小分量，避免桥接近 c 时两大数相减。
    if (abs(plus)>=abs(minus) && plus!=0.0) minus=-s*transverse2/(4.0*plus);
    else if (minus!=0.0) plus=-s*transverse2/(4.0*minus);
    float beta=sqrt(max(0.0,1.0-scale*scale));
    plus*=1.0+beta;
    minus*=scale*scale/(1.0+beta);
    coefficients=plus*(u+axis)+minus*(u-axis)+scale*transverse;
    float normalization=max(max(abs(coefficients.x),abs(coefficients.y)),max(abs(coefficients.z),abs(coefficients.w)));
    coefficients/=normalization;
    CameraEnergy /= normalization;
    return coefficients;
}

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

        if (HasCausalCamera()) {
            CameraSpacelike = iCameraProjection.x != 0.0;
            return true;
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
                        inout RayReceiver Receiver, out SeparatedRaySeed Seed)
{
    Seed = SeparatedRaySeed(false, vec3(0.0), 0.0);

    if (HasCausalCamera()) {
        // 外传镜头已包含分片和桥接 boost，直接在输运标架中合成。
        vec4 Coefficients = CausalCameraRay(vec4(1.0, -ViewDir.xy, ViewDir.z), Receiver.Energy);
        vec4 P_up = mat4(Frame_up[3], Frame_up[0], Frame_up[1], Frame_up[2]) * Coefficients;
        vec4 P_cov = LowerIndex(P_up, geo);
        // 用同一组镜头系数组合角向动量、能量和径向导数，避免从单精度 P 反推。
        if (abs(iCameraProjection.w) >= 2.0 && abs(geo.r) <= 100.0) {
            vec4 AngularEnergy = iCameraRayFrame * Coefficients;
            Seed.W = AngularEnergy.xyz;
            Seed.Dr = dot(iCameraRadialFrame, Coefficients);
            Seed.Ready = true;
            P_cov.w = -AngularEnergy.w;
        }
        return P_cov;
    }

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

    if (Receiver.Spacelike || HasCausalCamera()) {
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

// 计算 KN 偏振平行输运的复 Walker–Penrose 常数。
// 输入事件、协变光动量与偏振向量、a、Q²、r，返回 (实部,虚部)。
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

// 把光的偏振常数投影到相机屏幕基。
// 输入 K_photon、K_right、K_up，返回归一化的两个屏幕偏振分量。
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
// SECTION 5: 分离变量光路、沿途读出与后备积分
// =============================================================================


// 按两端位置判断是否穿过奇环内的盘面，供网格插值恢复半径侧。

// 判断一段光是否穿过奇环内部盘面。
// 输入两端事件、当前空间侧和 a，返回穿越后的 r 符号；
// 仅检查端点连线。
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



// 分离变量后单位球面轨迹的加速度 d²N/dγ²。
// 输入 N、W=dN/dγ 和 a²E²，返回保持球面约束的角向力。
vec3 InnerAngularForce(vec3 N, vec3 W, float aE2) {
    vec3 Force = -(dot(W, W) + aE2 * N.y * N.y) * N;
    Force.y += aE2 * N.y;
    return Force;
}


// 从保留的 r 和角向状态恢复度规，避免近盘面笛卡尔回算的相消。
// 由分离状态恢复 KS 几何。
// 输入单位角向 N、保留的有符号 r、a、Q²、系方向，输出 geo；
// 避免从近盘面的笛卡尔坐标重算 r。
void TransportGeometry(vec3 N, float r, float a, float Q2, bool Outgoing, out KerrGeometry geo) {
    geo.r = r; geo.r2 = r * r; geo.a2 = a * a;
    float radius = sqrt(geo.r2 + geo.a2);
    float sigma = geo.r2 + geo.a2 * N.y * N.y;
    float chart = Outgoing ? -1.0 : 1.0;
    vec3 l = vec3((chart * r * N.x - a * N.z) / radius, chart * N.y,
                  (chart * r * N.z + a * N.x) / radius);
    geo.l_up = vec4(l, -1.0); geo.l_down = vec4(l, 1.0);
    geo.inv_r2_a2 = 1.0 / (geo.r2 + geo.a2);
    geo.mu = N.y;
    geo.inv_sigma = 1.0 / sigma;
    vec2 fade = TransportFade(r);
    geo.f = (r - Q2) * fade.x * geo.inv_sigma;
    geo.grad_r = vec3(r * radius * N.x, (geo.r2 + geo.a2) * N.y, r * radius * N.z) * geo.inv_sigma;
}

// 径向状态与角向向量分开推进，单独累计时间与绕轴相位。
struct OrbitStepState {
    vec4 Radial; // 径向坐标与速度、t+Chart*r、附加方位角，dλ=Σdγ。
    vec3 N;
    vec3 W;
};




// 径向势与转向参数由整段求积和沿途步进共用。
struct NearRayOrbit {
    float a, Q2, E, L, K, B, C;
    float HalfP; // P(1/2)，P(r) = (r²+a²)E − aL。
    float Root, Side, Scale, Bottleneck, Width, RootP, RootDerivative, HorizonOffset;
    bool HasRoot;
    bool Compact;
    bool BoundedInterval;
    float EntryR, EntryDistance;
    float FarExitDistance; // 远区转向点到外边界的半径差
};

// 固定半径查询只保存交点；三个单调行程、每行程至多五个请求。
const int RadiusHitCapacity = 15;
float RadiusTargets[5];
int RadiusTargetCount = 0;
vec4 RadiusHits[RadiusHitCapacity];
int RadiusHitCount = 0;
bool RadiusQueries = false, RadiusQueriesReady = false;
vec3 RadiusPrefix;
bool RadiusOutgoing;
vec3 RadiusValues[8];
float RadiusPositions[5];

void RadiusBeginPiece(float ra, float chart, NearRayOrbit o);
void RadiusPreparePiece(float ra, float rb, float za, float h, int panels, NearRayOrbit o);
bool RadiusPanelActive(int index, int panels);
void RadiusReadPanel(float ra, float rb, float h, int index, int panels, vec3 prefix, vec3 total,
                     float s, NearRayOrbit o);
vec3 RadiusReadPoint(float ra, float r, vec3 integral, float s, float direction, bool far, bool atRoot, NearRayOrbit o);

// 同一个正则节点附带径向时间；不重新计算径向势或求积节点。
float RadiusTimeDensity(float r, float speed, float s, vec2 value, NearRayOrbit o) {
    float p = o.HasRoot ? o.RootP + o.E * (r - o.Root) * (r + o.Root)
                       : o.E * (r * r + o.a * o.a) - o.a * o.L;
    float F = o.K / (p + s * speed);
    if (o.HasRoot && o.a != 0.0 && s * o.RootP > 0.0) {
        return value.x * ((r - o.Root) * (r + o.Root) * F + o.a * o.L - o.a * o.a * o.E)
             + (o.Root * o.Root + o.a * o.a) / o.a * value.y;
    }
    return value.x * ((r * r + o.a * o.a) * F + o.a * o.L - o.a * o.a * o.E);
}


bool RefineRadialBarrier = false;
bool SharedRequest = false;
bool SharedPlanReady = false;


// 极限视界附近，先把 KS 位置转成单精度再求 r 会丢掉相机距视界的偏移。
// 初始半径和 P(1/2) 使用同一个偏移；换域后的光线仍从实际入射位置开始。
float SeparatedStartRadius(float r, float a, float q2, bool camera) {
    if (camera && abs(iCameraProjection.w) == 3.0 && a * a + q2 == 0.25 && abs(r - 0.5) <= 0.25)
        return 0.5 + iBlackHoleRelativePosRs.w;
    return r;
}

// P(r)=(r²+a²)E−aL。极限 KN 视界附近，单精度的 E、L 相减会丢掉 P(1/2)。
// 相机已独立给出 v=Σ dr/dλ。由 v²=P²−ΔK 求 |P|，用 P=Δ l^μ p_μ−s v 判定符号。
// Δ=(r−1/2)²，s 在内流图为 +1，在外流图为 −1。
float RadialHalfP(NearRayOrbit o, float r, float v, float principal, bool outgoing, bool camera) {
    float u = r - 0.5;
    if (!camera || o.a * o.a + o.Q2 != 0.25 || abs(u) > 0.25)
        return fma(o.a, fma(o.a, o.E, -o.L), 0.25 * o.E);

    if (abs(iCameraProjection.w) == 3.0)
        u = iBlackHoleRelativePosRs.w;
    float p = fma(u * u, principal, outgoing ? v : -v);
    float magnitude = sqrt(fma(u * u, max(0.0, o.K), v * v));
    return fma(-o.E * u, 1.0 + u, p < 0.0 ? -magnitude : magnitude);
}

// 近区 KN 的径向势 R。
// 输入 r 和轨道 o，返回 (dr/dγ)²；
// 近极端视界用 r−1/2 展开减少相消。
vec2 PairAdd(vec2 a, vec2 b);
vec2 PairMul(vec2 a, vec2 b);

float NearRayPotential(float r, NearRayOrbit o) {
    float u = r - 0.5;
    if (abs(u) > 0.25 || abs(o.a * o.a + o.Q2 - 0.25) > 0.005) {
        float value = fma(fma(fma(o.E * o.E, r * r, o.B), r, o.K), r, o.C);
        if (!RefineRadialBarrier) return value;
        float scale = o.E * o.E * r * r * r * r + abs(o.B) * r * r + abs(o.K * r) + abs(o.C);
        float derivative = fma(4.0 * o.E * o.E * r * r + 2.0 * o.B, r, o.K);
        if (abs(value) > 8e-6 * scale || abs(derivative) * max(abs(r),1e-3) > 0.01 * scale) return value;
        // 临界势垒的符号不能由已舍入的四次式系数决定。
        vec2 rr = PairMul(vec2(r,0),vec2(r,0));
        vec2 aa = PairMul(vec2(o.a,0),vec2(o.a,0));
        vec2 radialP = PairAdd(PairMul(vec2(o.E,0),PairAdd(rr,aa)),
                              -PairMul(vec2(o.a,0),vec2(o.L,0)));
        vec2 delta = PairAdd(PairAdd(rr,aa),PairAdd(vec2(o.Q2,0),vec2(-r,0)));
        return PairAdd(PairMul(radialP,radialP),-PairMul(delta,vec2(o.K,0))).x;
    }
    float p = fma(o.E * u, 1.0 + u, o.HalfP);
    float delta = fma(u, u, fma(o.a, o.a, o.Q2 - 0.25));
    return fma(-delta, o.K, p * p);
}


// Δ 倒数的原函数。
// 输入 r 和轨道 o，返回 ∫dr/Δ；
// 实根、重根、无实根分别使用对数、有理式、反正切。
float NearRayPrimitive(float r, NearRayOrbit o) {
    float d = 0.25 - o.a * o.a - o.Q2;
    if (d > 0.0) {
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
    if (d < 0.0) return -atan(sqrt(-d), r - 0.5) / sqrt(-d);
    return -1.0 / (r - 0.5);
}


// Δ=(r-1/2)² 时 R 分解为两个二次式；窄根对不能靠四次式驻点采样判别。
// 使用 u=r-1/2 保留视界附近小位移，q-form 避免二次公式相消。
void ExtremalFactorRoots(NearRayOrbit o, float factor, out vec2 offsets) {
    float h = o.HalfP;
    float b = o.E + factor * sqrt(max(0.0, o.K));
    float d = fma(b, b, -4.0 * o.E * h);
    offsets = vec2(1e30);
    if (d < 0.0) return;
    if (o.E == 0.0) {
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

// 取当前位置两侧最近的根，直接得到光线所在的径向区间。
void ExtremalBounds(float r, NearRayOrbit o, float boundary, out float lower, out float upper) {
    lower = -1e30;
    upper = 1e30;
    for (int factor = 0; factor < 2; factor++) {
        vec2 offsets;
        ExtremalFactorRoots(o, factor == 0 ? -1.0 : 1.0, offsets);
        for (int j = 0; j < 2; j++) {
            float root = 0.5 + offsets[j];
            if (abs(root) > boundary)
                continue;
            // 转向点和起点可能舍入到同一个半径。R′ 的符号给出允许侧，
            // 一个单根只能作为其中一个端点，不能同时截断两侧。
            float slope = 0.0;
            if (root == r) {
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
void ExtremalRootState(inout NearRayOrbit o) {
    float h = o.HalfP;
    float best = 1e30;
    for (int factor = 0; factor < 2; factor++) {
        vec2 offsets;
        ExtremalFactorRoots(o, factor == 0 ? -1.0 : 1.0, offsets);
        for (int j = 0; j < 2; j++) {
            float u = offsets[j];
            if (u == 1e30) continue;
            float r = 0.5 + u;
            float p = fma(o.E * u, 1.0 + u, h);
            float derivative = fma(4.0 * o.E * r, p, -2.0 * u * o.K);
            float distance = abs(r - o.Root);
            if (distance < best && o.Side * derivative >= 0.0) {
                best = distance;
                o.RootP = p;
                o.RootDerivative = derivative;
            }
        }
    }
}

// 找出包含当前位置的径向允许区间。
// 输入 r、Boundary 和轨道 o，更新转向信息，输出 Lower、Upper；
// 供逃逸/束缚分类使用。
void NearRayRootBounds(float r, inout NearRayOrbit o, float Boundary, out float Lower, out float Upper) {
    if (1.0 - 4.0 * (o.a * o.a + o.Q2) == 0.0) {
        o.BoundedInterval = false;
        o.Bottleneck = 0.5;
        o.Width = 1e30;
        ExtremalBounds(r, o, Boundary, Lower, Upper);
        return;
    }

    float p = o.B / (2.0 * o.E * o.E);
    float q = o.K / (4.0 * o.E * o.E);
    float disc = 0.25 * q * q + p * p * p / 27.0;
    float points[5];
    int count = 2;
    points[0] = -Boundary;
    points[1] = Boundary;
    o.BoundedInterval = false;
    if (o.B != 0.0 && abs(o.E) * Boundary < 0.01 * sqrt(abs(o.B))) {
        // 零能极限的径向势为二次式；在当前范围内直接求唯一驻点。
        float stationary = -o.K / (2.0 * o.B);
        for (int i = 0; i < 3; i++) {
            float derivative = fma(4.0 * o.E * o.E * stationary * stationary, stationary,
                                   fma(2.0 * o.B, stationary, o.K));
            stationary -= derivative / (12.0 * o.E * o.E * stationary * stationary + 2.0 * o.B);
        }
        if (abs(stationary) < Boundary) {
            points[1] = stationary;
            points[2] = Boundary;
            count = 3;
        }
    } else if (disc >= 0.0) {
        float u = -pow(0.5 * q + sqrt(disc), 1.0 / 3.0);
        float stationary = u == 0.0 ? 0.0 : u - p / (3.0 * u);
        if (abs(stationary) < Boundary) {
            points[1] = stationary;
            points[2] = Boundary;
            count = 3;
        }
    } else {
        float scale = 2.0 * sqrt(-p / 3.0);
        float angle = acos(clamp(3.0 * q / (p * scale), -1.0, 1.0)) / 3.0;
        vec3 extrema = scale * cos(vec3(angle + 2.0943951024, angle - 2.0943951024, angle));
        vec2 minima = clamp(extrema.xz, vec2(-min(Boundary, 100.0)), vec2(min(Boundary, 100.0)));
        if (r > minima.x && r < minima.y) {
            vec2 r2 = minima * minima;
            vec2 scale = o.E * o.E * r2 * r2 + abs(o.B) * r2 + o.K * abs(minima) + abs(o.C);
            vec2 values = vec2(NearRayPotential(minima.x, o), NearRayPotential(minima.y, o));
            o.BoundedInterval = all(lessThan(values, -8e-6 * scale))
                && NearRayPotential(extrema.y, o) > 0.0;
        }
        count = 1;
        for (int i = 0; i < 3; i++) if (abs(extrema[i]) < Boundary) points[count++] = extrema[i];
        points[count++] = Boundary;
    }
    Lower = -1e30;
    Upper = 1e30;
    o.Bottleneck = 0.0;
    o.Width = 1e30;
    for (int i = 1; i < count - 1; i++) {
        float v = NearRayPotential(points[i], o);
        if (v < o.Width) { o.Width = v; o.Bottleneck = points[i]; }
    }
    for (int i = count - 2; i >= 0; i--) {
        float lo = points[i], hi = points[i + 1];
        float flo = NearRayPotential(lo, o), fhi = NearRayPotential(hi, o);
        if (flo * fhi > 0.0) continue;
        for (int j = 0; j < 28; j++) {
            float mid = 0.5 * (lo + hi);
            float fm = NearRayPotential(mid, o);
            if (fm == 0.0) { lo = mid; hi = mid; break; }
            if ((fm > 0.0) == (flo > 0.0)) { lo = mid; flo = fm; }
            else hi = mid;
        }
        float root = 0.5 * (lo + hi);
        for (int j = 0; j < 2; j++) {
            float derivative = fma(4.0 * o.E * o.E * root * root + 2.0 * o.B, root, o.K);
            if (derivative != 0.0)
                root = clamp(root - NearRayPotential(root, o) / derivative, lo, hi);
        }
        if (o.C == 0.0 && points[i] <= 0.0 && points[i + 1] >= 0.0) root = 0.0;
        float slope = fma(4.0 * o.E * o.E * root * root + 2.0 * o.B, root, o.K);
        float errorBound = 8e-6 * (o.E * o.E * r * r * r * r + abs(o.B) * r * r
                                   + abs(o.K * r) + abs(o.C));
        bool atRoot = abs(NearRayPotential(r, o)) <= errorBound
            && abs(root - r) <= min(0.001 * max(abs(r), 1e-3), errorBound / max(abs(slope), 1e-30));
        // 舍入到转向点禁区一侧时，按根的斜率保留整个允许区间。
        if (atRoot && slope != 0.0) {
            if (slope < 0.0) { Upper = root; continue; }
            Lower = root; break;
        }
        if (root >= r) Upper = min(Upper, root);
        if (root <= r) { Lower = root; break; }
    }
}


// 将 BL r 映射为近区正则求积变量。
// 输入 r、o，返回转向支的 asinh 参数或无转向支的 atan 参数。
float NearRayParameter(float r, NearRayOrbit o) {
    if (!o.HasRoot) return atan(r / o.Scale);
    float u = sqrt(max(0.0, o.Side * (r - o.Root) / o.Scale));
    return log(u + sqrt(1.0 + u * u));
}

// 径向 atan 映射的逆变换；角度限定在 [-pi/2, pi/2]。

// 求径向 tan 映射所需的正弦余弦。
// 输入 angle，返回 (sin,cos) 的多项式近似，避免小角下原生运算的累计偏差。
vec2 TransportRadialSinCos(float angle) {
    float x = abs(angle);
    bool complement = x > 0.7853981633974483;
    if (complement) x = (1.5707963705062866 - x) - 4.3711390001862428e-8;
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



// 近区正则径向被积函数。
// 输入参数 t、分支符号 s 和 o，返回 (Mino 时长,径向相位) 密度；
// 可解析奇性单独扣除。
vec2 NearRayIntegrand(float t, float s, NearRayOrbit o) {
    float r, speed, weight;
    if (o.HasRoot) {
        float sh = sinh(t), ch = cosh(t);
        float x = o.Scale * sh * sh;
        r = o.Root + o.Side * x;
        float rt = o.Root;
        // 用到转向点的距离计算 R/(r-rt)，保留径向势的零因子。
        float g0 = o.RootDerivative;
        float g = o.Side * g0 + x * (6.0 * o.E * o.E * rt * rt + o.B
                + x * (4.0 * o.Side * o.E * o.E * rt + o.E * o.E * x));
        if (x > 0.001 * max(abs(rt),1e-3) && abs(g) < 8e-6 * (abs(g0) + abs(x*o.B)))
            g = NearRayPotential(r,o) / x;
        speed = sqrt(x * g);
        weight = 2.0 * sqrt(o.Scale) * ch / sqrt(g);
        float p0 = o.RootP;
        if (o.a != 0.0 && s * p0 > 0.0) {
            float gRoot = o.Side * g0;
            float dg = x * (6.0 * o.E * o.E * rt * rt + o.B
                     + x * (4.0 * o.Side * o.E * o.E * rt + o.E * o.E * x));
            float u = sqrt(x), v = 0.5 * sqrt(g), v0 = 0.5 * sqrt(gRoot);
            float dv = 0.25 * dg / (v + v0);
            float dp = o.E * x * (2.0 * o.Side * rt + x);
            float denom = p0 + dp + s * 2.0 * u * v;
            float denom0 = p0 + s * 2.0 * u * v0;
            float residue = o.K * (-dv * p0 - v * dp - s * 0.5 * u * dg) / (v * denom * v0 * denom0);
            return vec2(weight, o.a * sqrt(o.Scale) * ch * residue);
        }
    } else {
        vec2 sc = TransportRadialSinCos(t);
        float cs = sc.y;
        r = o.Scale * sc.x / sc.y;
        speed = sqrt(NearRayPotential(r, o));
        weight = o.Scale / (cs * cs * speed);
    }
    float P = o.HasRoot ? o.RootP + o.E * (r - o.Root) * (r + o.Root)
                       : o.E * (r * r + o.a * o.a) - o.a * o.L;
    return weight * vec2(1.0, o.a == 0.0 ? 0.0 : o.a * o.K / (P + s * speed));
}

struct SharedRadialPlanState {
    NearRayOrbit Orbit;
    float CameraR, NearStartR, ExitR;
    bool FarOnly, Turn, Bounded, FiniteEnd;
    bool RegionReturn;
    int StopTurns;
    float ReturnR, ReturnDirection;
    vec2 Bounds;
    float Direction;
    int Steps;
};

SharedRadialPlanState SharedRadialPlan;

//只画吸积盘和喷流时，边做径向积分边记下沿途的点
bool MediaEnabled;
vec2 MediaRange;

bool MediaUniverse(int crossings)
{
    return abs(iInWhichUniverse - crossings) % 3 == 0;
}

//非束缚光线最多一进一出，r>0的部分在P=0和100Rs处分开，最多2*(9+9+5)个点
//束缚光线还要在两转向点的中间分一次，最多3*4*4个点
const int StreamPointCount = 48;
const int StreamPieceCount = 12;
vec4 StreamPoints[StreamPointCount]; //r，Mino时间γ，绕y轴转过的角度，坐标时的径向部分
uint StreamPieces[StreamPieceCount]; //低8位为下一段的起始下标，位8和9分别为outgoing和向内，从位10起记进内视界的次数
int StreamPointIndex;
int StreamPieceIndex;

int StreamCrossings;
bool StreamBounded;
bool StreamFinished;
bool StreamHasTermination;
float StreamTermination;
bool StreamInside;
float StreamInner;

void StreamReset(float r, float a, float q2, bool hasTermination, float termination)
{
    StreamPointIndex = 0;
    StreamPieceIndex = 0;
    StreamBounded = false;
    StreamFinished = false;
    StreamHasTermination = hasTermination;
    StreamTermination = termination;
    bool extension = iWhitehole == 1 && a * a + q2 <= 0.25;
    StreamInner = extension ? KerrHorizonRadii(a, q2).y : -1e30;
    StreamInside = r < StreamInner;
    StreamCrossings = StreamInside ? 1 : 0;
}

// ρ=|r|，ρt为转向半径。令q=1-√(|ρ-ρt|/(ρ+ρt))，转向点处q=1。
// 输入ρ和轨道，返回q。ρ很大时有理化，避免两个接近1的数相减。
float FarRootParameter(float radius, NearRayOrbit o)
{
    float rt = abs(o.Root);
    if (o.Side * o.Root < 0.0)
        return 1.0 - sqrt(max(0.0, (rt - radius) / (rt + radius)));
    return 2.0 * rt / (radius + rt + sqrt(max(0.0, (radius - rt) * (radius + rt))));
}

float StreamParameter(float r, NearRayOrbit o, bool far, bool rooted)
{
    if (far)
        return rooted ? FarRootParameter(abs(r), o) : 1.0 / abs(r);
    float t = NearRayParameter(r, o);
    return o.Width > 0.0 ? asinh((t - o.Bottleneck) / o.Width) : t;
}

// 求第j个Gauss-Legendre插值基函数在[-1,x]上的积分。
// 输入节点序号j、整步权重weight和内缘所在的x，返回从-1积到内缘时这个点的权重。
float AngularPrefixWeight(int j, float weight, float x)
{
    //把积分写成(1+x)*weight/2+(x²-1)*六次多项式，8个点左右对称，算4个就行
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

// 这段光路要记录的径向步边界，First和Last都在内。
struct StreamWindow
{
    int First;
    int Last;//步数不一定是Stride的整数倍，最后一点单独记
    int Stride;
};

// 求从ra到rb这一段落在盘和喷流半径范围内的部分。
// 输入径向换元后的起点za、步长h和步数panels，返回要记录的首尾下标和间隔。
// 需要截到内缘时，cut给出内缘半径和从za起算的步数，含小数部分。
StreamWindow StreamBegin(float ra, float rb, float za, float h, int panels, bool far, bool rooted,
                         NearRayOrbit o, out vec2 cut)
{
    cut = vec2(0.0, -1.0);
    const StreamWindow empty = StreamWindow(1, 0, 1);
    if (!MediaEnabled || StreamFinished || h == 0.0)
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
    if (StreamBounded && SharedRadialPlan.RegionReturn && sign(rb - ra) == SharedRadialPlan.ReturnDirection &&
        (SharedRadialPlan.ReturnR - ra) * (SharedRadialPlan.ReturnR - rb) <= 0.0 && SharedRadialPlan.ReturnR != ra)
    {
        StreamFinished = true;//束缚光线回到原区，取点到这里为止
        if (inward)
            lo = max(lo, SharedRadialPlan.ReturnR);
        else
            hi = min(hi, SharedRadialPlan.ReturnR);
    }
    if (StreamBounded && inward && StreamHasTermination && rb <= StreamTermination)
    {
        StreamFinished = true;
        lo = max(lo, StreamTermination);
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

    //临界光线在盘内缘以内可能还要绕好几圈，插值时把这一段截到内缘
    if (!far && lo > min(ra, rb) && (StreamFinished || o.Width > 0.0 || min(ra, rb) < 1.0))
        cut = vec2(lo, (StreamParameter(lo, o, false, false) - za) / h);

    int budget = StreamBounded ? 3 : far ? 4 : 8;
    //转向点离黑洞远，光线弯得少，可以隔几步记一个点
    if (!StreamBounded && !far && o.HasRoot && o.Side > 0.0 && o.Root >= 2.25 &&
        o.Width == 0.0 && abs(o.a) + sqrt(abs(o.Q2)) < 0.33333333 * o.Root)
        budget = o.Root >= 5.0 ? 2 : 4;
    int stride = (end - begin + budget - 1) / budget;
    int count = 1 + (end - begin + stride - 1) / stride;
    uint tag = uint(StreamPointIndex + count) | (RadiusOutgoing ? 256u : 0u) |
               (inward ? 512u : 0u) | (uint(crossing) << 10);
    StreamPieces[StreamPieceIndex++] = tag;
    if (begin == 0)
        StreamPoints[StreamPointIndex++] = vec4(ra, RadiusPrefix);
    return StreamWindow(begin, end, stride);
}

// 按 window 的间隔把第 i 步末尾的半径、γ、方位角和径向坐标时记入 StreamPoints。
void StreamRecord(StreamWindow window, int i, int panels, float ra, float rb, float za, float h,
                  vec3 sum, float s, NearRayOrbit o, bool far, bool rooted)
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
            float rho = rooted ? abs(o.Root) * (1.0 + u * u) / (z * (2.0 - z)) : 1.0 / z;
            r = sign(ra + rb) * rho;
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
                                 o.HasRoot && r == o.Root, o);
    StreamPoints[StreamPointIndex++] = vec4(r, point);
}

// 查询版附带时间密度，纯光路保留原来的求积热循环。
vec2 RadiusNearIntegrand(float t, float s, NearRayOrbit o, out float timeDensity) {
    timeDensity = 0.0;
    float r, speed, weight;
    if (o.HasRoot) {
        float sh = sinh(t), ch = cosh(t);
        float x = o.Scale * sh * sh;
        r = o.Root + o.Side * x;
        float rt = o.Root;
        // 用到转向点的距离计算 R/(r-rt)，保留径向势的零因子。
        float g0 = o.RootDerivative;
        float g = o.Side * g0 + x * (6.0 * o.E * o.E * rt * rt + o.B
                + x * (4.0 * o.Side * o.E * o.E * rt + o.E * o.E * x));
        if (x > 0.001 * max(abs(rt),1e-3) && abs(g) < 8e-6 * (abs(g0) + abs(x*o.B)))
            g = NearRayPotential(r,o) / x;
        speed = sqrt(x * g);
        weight = 2.0 * sqrt(o.Scale) * ch / sqrt(g);
        float p0 = o.RootP;
        if (o.a != 0.0 && s * p0 > 0.0) {
            float gRoot = o.Side * g0;
            float dg = x * (6.0 * o.E * o.E * rt * rt + o.B
                     + x * (4.0 * o.Side * o.E * o.E * rt + o.E * o.E * x));
            float u = sqrt(x), v = 0.5 * sqrt(g), v0 = 0.5 * sqrt(gRoot);
            float dv = 0.25 * dg / (v + v0);
            float dp = o.E * x * (2.0 * o.Side * rt + x);
            float denom = p0 + dp + s * 2.0 * u * v;
            float denom0 = p0 + s * 2.0 * u * v0;
            float residue = o.K * (-dv * p0 - v * dp - s * 0.5 * u * dg) / (v * denom * v0 * denom0);
            vec2 value = vec2(weight, o.a * sqrt(o.Scale) * ch * residue);
            timeDensity = RadiusTimeDensity(r, speed, s, value, o);
            return value;
        }
    } else {
        vec2 sc = TransportRadialSinCos(t);
        float cs = sc.y;
        r = o.Scale * sc.x / sc.y;
        speed = sqrt(NearRayPotential(r, o));
        weight = o.Scale / (cs * cs * speed);
    }
    float P = o.HasRoot ? o.RootP + o.E * (r - o.Root) * (r + o.Root)
                       : o.E * (r * r + o.a * o.a) - o.a * o.L;
    vec2 value = weight * vec2(1.0, o.a == 0.0 ? 0.0 : o.a * o.K / (P + s * speed));
    if (o.a != 0.0 || MediaEnabled) timeDensity = RadiusTimeDensity(r, speed, s, value, o);
    return value;
}


// 对一段单调径向区间作 Gauss 求积。
// 输入 ra、rb、o 和分段数 Steps，返回反向追光的 Mino 时长与正则相位增量。
vec2 RadiusNearPiece(float ra, float rb, NearRayOrbit o, int Steps) {

    float ta = NearRayParameter(ra, o), tb = NearRayParameter(rb, o);
    if (o.HasRoot && o.EntryDistance >= 0.0 && ra == o.EntryR)
        ta = asinh(sqrt(o.EntryDistance / o.Scale));
    if (ta == tb) return vec2(0.0);
    float za = ta, zb = tb;
    if (o.Width > 0.0) {
        za = asinh((ta - o.Bottleneck) / o.Width);
        zb = asinh((tb - o.Bottleneck) / o.Width);
    }
    float middle = 0.5 * (ra + rb);
    float s = o.E * (middle * middle + o.a * o.a) - o.a * o.L >= 0.0 ? 1.0 : -1.0;

    // 正则变量消去端点奇性后，逐面板累计 Mino 时长与相位。
    vec2 value = vec2(0.0);
    const float nodes[8] = float[8](-0.9602898564975362, -0.7966664774136267,
        -0.5255324099163290, -0.1834346424956498, 0.1834346424956498, 0.5255324099163290,
        0.7966664774136267, 0.9602898564975362);
    const float weights[8] = float[8](0.1012285362903763, 0.2223810344533745,
        0.3137066458778873, 0.3626837833783620, 0.3626837833783620, 0.3137066458778873,
        0.2223810344533745, 0.1012285362903763);
    int panels = max(1, (Steps + 7) / 8);
    float h = (zb - za) / float(panels);
    vec2 compensation = vec2(0.0);
    float queryTime = 0.0;
    RadiusBeginPiece(ra, s * sign(rb - ra), o);
    if (RadiusQueries) RadiusPreparePiece(ra, rb, za, h, panels, o);
    vec2 angularCut;
    StreamWindow streamWindow = StreamBegin(ra, rb, za, h, panels, false, false, o, angularCut);
    int cutPanel = angularCut.y < 0.0 ? -1 : rb < ra ? streamWindow.Last - 1 : streamWindow.First;
    float cutX = 2.0 * (angularCut.y - float(cutPanel)) - 1.0;
    for (int i = 0; i < panels; i++) {
        float middle = za + (float(i) + 0.5) * h;
        vec3 prefix = vec3(value, queryTime);
        vec3 clippedSum = prefix;
        bool queryPanel = RadiusQueries && RadiusPanelActive(i, panels);
        for (int j = 0; j < 8; j++) {
            float z = middle + 0.5 * h * nodes[j];
            float t = o.Width > 0.0 ? o.Bottleneck + o.Width * sinh(z) : z;
            float jacobian = o.Width > 0.0 ? o.Width * cosh(z) : 1.0;
            float timeDensity;
            vec2 density = RadiusNearIntegrand(t, s, o, timeDensity);
            if (queryPanel) RadiusValues[j] = jacobian * vec3(density, timeDensity);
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
                                         false, false, o);
            int slot = rb < ra ? StreamPointIndex++ : StreamPointIndex - 1;
            StreamPoints[slot] = vec4(angularCut.x, point);
        }
        if (i != cutPanel || rb > ra)
            StreamRecord(streamWindow, i, panels, ra, rb, za, h, vec3(value, queryTime), s, o, false, false);
        if (queryPanel) RadiusReadPanel(ra, rb, h, i, panels, prefix, vec3(value, queryTime), s, o);
    }
    RadiusPrefix = RadiusReadPoint(ra, rb, -0.5 * abs(h) * vec3(value, queryTime),
                                   s, sign(rb - ra), false, o.HasRoot && rb == o.Root, o);
    value *= -0.5 * abs(h);
    float p0 = o.RootP;
    if (o.HasRoot && o.a != 0.0 && s * p0 > 0.0) {
        float g0 = o.Side * o.RootDerivative;
        float ua = sqrt(o.EntryDistance >= 0.0 && ra == o.EntryR ? o.EntryDistance : max(0.0, o.Side * (ra - o.Root)));
        float ub = sqrt(max(0.0, o.Side * (rb - o.Root)));
        float logarithm = abs(log((abs(p0) + ub * sqrt(g0)) / (abs(p0) + ua * sqrt(g0))));
        value.y -= 2.0 * o.a * o.K / (s * g0) * logarithm;
    }
    if (o.a != 0.0) value.y -= o.a * s * sign(rb - ra) * (NearRayPrimitive(rb, o) - NearRayPrimitive(ra, o));
    return value;
}

vec2 NearRayPiece(float ra, float rb, NearRayOrbit o, int Steps) {
    if (RadiusQueries || MediaEnabled) return RadiusNearPiece(ra, rb, o, Steps);

    float ta = NearRayParameter(ra, o), tb = NearRayParameter(rb, o);
    if (o.HasRoot && o.EntryDistance >= 0.0 && ra == o.EntryR)
        ta = asinh(sqrt(o.EntryDistance / o.Scale));
    if (ta == tb) return vec2(0.0);
    float za = ta, zb = tb;
    if (o.Width > 0.0) {
        za = asinh((ta - o.Bottleneck) / o.Width);
        zb = asinh((tb - o.Bottleneck) / o.Width);
    }
    float middle = 0.5 * (ra + rb);
    float s = o.E * (middle * middle + o.a * o.a) - o.a * o.L >= 0.0 ? 1.0 : -1.0;

    // 正则变量消去端点奇性后，逐面板累计 Mino 时长与相位。
    vec2 value = vec2(0.0);
    const float nodes[8] = float[8](-0.9602898564975362, -0.7966664774136267,
        -0.5255324099163290, -0.1834346424956498, 0.1834346424956498, 0.5255324099163290,
        0.7966664774136267, 0.9602898564975362);
    const float weights[8] = float[8](0.1012285362903763, 0.2223810344533745,
        0.3137066458778873, 0.3626837833783620, 0.3626837833783620, 0.3137066458778873,
        0.2223810344533745, 0.1012285362903763);
    int panels = max(1, (Steps + 7) / 8);
    float h = (zb - za) / float(panels);
    vec2 compensation = vec2(0.0);
    for (int i = 0; i < panels; i++) {
        float middle = za + (float(i) + 0.5) * h;
        for (int j = 0; j < 8; j++) {
            float z = middle + 0.5 * h * nodes[j];
            float t = o.Width > 0.0 ? o.Bottleneck + o.Width * sinh(z) : z;
            float jacobian = o.Width > 0.0 ? o.Width * cosh(z) : 1.0;
            vec2 term = weights[j] * jacobian * NearRayIntegrand(t, s, o) - compensation;
            precise vec2 next = value + term;
            compensation = (next - value) - term;
            value = next;
        }
    }
    value *= -0.5 * abs(h);
    float p0 = o.RootP;
    if (o.HasRoot && o.a != 0.0 && s * p0 > 0.0) {
        float g0 = o.Side * o.RootDerivative;
        float ua = sqrt(o.EntryDistance >= 0.0 && ra == o.EntryR ? o.EntryDistance : max(0.0, o.Side * (ra - o.Root)));
        float ub = sqrt(max(0.0, o.Side * (rb - o.Root)));
        float logarithm = abs(log((abs(p0) + ub * sqrt(g0)) / (abs(p0) + ua * sqrt(g0))));
        value.y -= 2.0 * o.a * o.K / (s * g0) * logarithm;
    }
    if (o.a != 0.0) value.y -= o.a * s * sign(rb - ra) * (NearRayPrimitive(rb, o) - NearRayPrimitive(ra, o));
    return value;
}


// 在 P(r) 变号处拆开径向求积。
// 输入 ra、rb、o、Steps，返回拼合后的时长/相位；
// 避免同一表达式跨过相消严重的分支。
vec2 NearRaySegment(float ra, float rb, NearRayOrbit o, int Steps) {
    if (o.E == 0.0) return NearRayPiece(ra, rb, o, Steps);
    float z2 = o.a * o.L / o.E - o.a * o.a;
    if (z2 <= 0.0 || o.a == 0.0) return NearRayPiece(ra, rb, o, Steps);
    float z = sqrt(z2);
    vec2 cuts = rb > ra ? vec2(-z, z) : vec2(z, -z);
    vec2 value = vec2(0.0);
    float start = ra;
    for (int i = 0; i < 2; i++) {
        if (cuts[i] > min(ra, rb) && cuts[i] < max(ra, rb)) {
            value += NearRayPiece(start, cuts[i], o, Steps);
            start = cuts[i];
        }
    }
    return value + NearRayPiece(start, rb, o, Steps);
}

// 转向点处R(rt)=0。先约去ρ-ρt，得到转向点处的有限极限。
// 输入ρ=|r|、轨道和外边界，返回[R(r)-R(rt)]/(ρ-ρt)。
float FarRootQuotient(float rho, NearRayOrbit o, float Boundary) {
    float rt = abs(o.Root);
    float width = Boundary - 100.0;
    float fade = RadialFade(rho, Boundary).x;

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

// 输入半角参数q、轨道和外边界，返回(ρ,√R,|dρ/dq|/√R)。
// 令u=1-q，外支ρ=ρt(1+u²)/(1-u²)，内支分子分母互换。√R和dρ/dq各有一个u。
vec3 FarRootRadius(float q, NearRayOrbit o, float boundary)
{
    float u = 1.0 - q;
    float rt = abs(o.Root);
    float side = o.Side * o.Root >= 0.0 ? 1.0 : -1.0;
    float den = side > 0.0 ? q * (2.0 - q) : 1.0 + u * u;
    float r = rt * (1.0 + side * u * u) / den;
    float g = side * FarRootQuotient(r, o, boundary);
    float speed = u * sqrt(2.0 * rt * g / den);
    float weight = sqrt(8.0 * rt / (den * den * den * g));
    return vec3(r, speed, weight);
}

// 100Rs以外的径向积分。x为1/|r|，靠近转向点时用半角参数q。
// 返回Mino时间、拖拽相位和换系角的被积函数。体积采样时另由timeDensity输出坐标时的径向部分。
vec3 SeparatedTailValue(float x, bool rooted, NearRayOrbit o, float Boundary,
                        out float timeDensity) {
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

    // 转向点处dr/dq与√R的零点已相消。
    float gamma = scale * (rooted ? radial.z : 1.0 / (inverseR * inverseR * root));
    float phase = o.a * (massTerm * quotient - o.a * o.L) / r2a2;
    float chart = rooted ? -2.0 * o.Side * o.a * massTerm * radial.y * radial.z / (delta * r2a2)
                         : -2.0 * o.Side * o.a * massTerm / (inverseR * inverseR * delta * r2a2);
    timeDensity = 0.0;
    if (MediaEnabled)
        timeDensity = gamma * (r2a2 * quotient + o.a * o.L - o.a * o.a * o.E);
    return vec3(gamma, phase * gamma, scale * chart);
}


// 计算从近区边界到外边界的尾段。
// 输入 o、Boundary，返回三项径向积分；
// 1/|r| 用于远场，近转向端点改用半角参数。
vec3 SeparatedTail(NearRayOrbit o, float Boundary) {
    const vec4 Nodes = vec4(-0.8611363115940526, -0.3399810435848563,
                            0.3399810435848563,  0.8611363115940526);
    const vec4 Weights = vec4(0.3478548451374539, 0.6521451548625461,
                             0.6521451548625461, 0.3478548451374539);
    bool rooted = o.HasRoot && o.Side * o.Root > 95.0;
    int count = int(ceil((rooted ? 4.0 : 8.0) * max(iQuality, 1.0)));
    float start = rooted ? FarRootParameter(100.0, o) : 0.01;
    float finish = rooted ? FarRootParameter(Boundary, o) : 1.0 / Boundary;
    float h = (finish - start) / float(count);
    vec3 integral = vec3(0.0);
    float queryTime = 0.0;
    float ra = o.Side * 100.0, rb = o.Side * Boundary;
    if (MediaEnabled) RadiusBeginPiece(ra, 1.0, o);
    vec2 cut;
    StreamWindow window = StreamBegin(ra, rb, start, h, count, true, rooted, o, cut);
    for (int i = 0; i < count; i++) {
        float middle = start + (float(i) + 0.5) * h;
        for (int j = 0; j < 4; j++) {
            float timeDensity;
            integral += Weights[j] * SeparatedTailValue(middle + 0.5 * h * Nodes[j], rooted, o,
                                                        Boundary, timeDensity);
            if (MediaEnabled) queryTime += Weights[j] * timeDensity;
        }
        if (MediaEnabled)
            StreamRecord(window, i, count, ra, rb, start, h, vec3(integral.xy, queryTime), 1.0, o, true, rooted);
    }
    return -0.5 * abs(h) * integral;
}

// 双 float 的高低位只用于初值，后续状态仍为单 float。

// 双 float 加法。
// 输入 a、b 的 (高位,低位)，返回补偿和；
// 只用于降低初值相消误差。
vec2 PairAdd(vec2 a, vec2 b) {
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
vec2 PairMul(vec2 a, vec2 b) {
    precise float p = a.x * b.x;
    precise float e = fma(a.x, b.x, -p) + (a.x * b.y + a.y * b.x);
    precise float s = p + e;
    precise float low = e - (s - p);
    return vec2(s, low);
}


// 双 float 除法。
// 输入分子 a、非零分母 b，返回经余数修正的商的高低位。
vec2 PairDiv(vec2 a, vec2 b) {
    float q = a.x / b.x;
    vec2 residual = PairAdd(a, -PairMul(b, vec2(q, 0.0)));
    return PairAdd(vec2(q, 0.0), vec2((residual.x + residual.y) / b.x, 0.0));
}


// 双 float 平方根。
// 输入非负数 a 的高低位，返回用平方残差修正后的根。
vec2 PairSqrt(vec2 a) {
    float q = sqrt(a.x);
    if (q == 0.0) return vec2(0.0);
    vec2 residual = PairAdd(a, -PairMul(vec2(q, 0.0), vec2(q, 0.0)));
    return PairAdd(vec2(q, 0.0), vec2((residual.x + residual.y) / (2.0 * q), 0.0));
}


// 双 float 三维点积。
// 输入每列为一个分量高低位的 a、b，返回标量点积的高低位。
vec2 PairDot(mat3x2 a, mat3x2 b) {
    return PairAdd(PairAdd(PairMul(a[0], b[0]), PairMul(a[1], b[1])), PairMul(a[2], b[2]));
}


// 双 float 向量缩放。
// 输入三维高低位矩阵 a 和标量 b，返回逐分量乘积。
mat3x2 PairScale(mat3x2 a, vec2 b) {
    return mat3x2(PairMul(a[0], b), PairMul(a[1], b), PairMul(a[2], b));
}


// 双 float 三维向量相加。
// 输入高低位矩阵 a、b，返回逐分量的补偿和。
mat3x2 PairVectorAdd(mat3x2 a, mat3x2 b) {
    return mat3x2(PairAdd(a[0], b[0]), PairAdd(a[1], b[1]), PairAdd(a[2], b[2]));
}


// 从 KS 初值求分离守恒量，局部用双 float 减少极端相机相消。
// 输入 X、P、a、Q²、空间侧和系方向。若相机已提供 W 和 Dr，则直接使用这两个初值。
// 输出 r、单位角向 N、W、(L,Carter,K) 与 Dr=ds/dλ。100Rs以内 ds=dr。
void InitializeSeparatedRay(vec3 X, vec4 P, float af, float qf, float Side, bool Outgoing,
                        SeparatedRaySeed Seed, out float r, out vec3 N, out vec3 W, out vec3 Constants, out float Dr) {
    if (Seed.Ready) {
        float mu, Sigma;
        r = KerrSchildCoordinates(X, af * af, Side, mu, Sigma);
        r = SeparatedStartRadius(r, af, qf, true);
        float radius = sqrt(r * r + af * af);
        N = normalize(vec3(X.x / radius, mu, X.z / radius));
        W = Seed.W - dot(N, Seed.W) * N;
        vec3 J = cross(N,W);
        float carter = dot(J.xz,J.xz)-af*af*P.w*P.w*N.y*N.y;
        Constants = vec3(J.y,carter,carter+(J.y+af*P.w)*(J.y+af*P.w));
        Dr = Seed.Dr;
        return;
    }
    vec2 one = vec2(1.0, 0.0), two = vec2(2.0, 0.0);
    vec2 a = vec2(af, 0.0), q = vec2(qf, 0.0), energy = vec2(-P.w, 0.0);
    mat3x2 x = mat3x2(vec2(X.x, 0.0), vec2(X.y, 0.0), vec2(X.z, 0.0));
    mat3x2 p = mat3x2(vec2(P.x, 0.0), vec2(P.y, 0.0), vec2(P.z, 0.0));
    vec2 a2 = PairMul(a, a), y2 = PairMul(x[1], x[1]);
    vec2 b = PairAdd(PairDot(x, x), -a2);
    vec2 sigma = PairSqrt(PairAdd(PairMul(b, b), PairMul(vec2(4.0, 0.0), PairMul(a2, y2))));

    // 与 KerrSchildCoordinates 同一组根，保留双 float 精度直至求完守恒量。
    vec2 r2, rd, mu;
    if (b.x < 0.0) {
        vec2 mu2 = PairDiv(PairMul(vec2(0.5, 0.0), PairAdd(sigma, -b)), a2);
        mu = PairSqrt(mu2) * (X.y < 0.0 ? -Side : Side);
        rd = PairDiv(x[1], mu);
        r2 = PairMul(rd, rd);
    } else {
        r2 = PairMul(vec2(0.5, 0.0), PairAdd(b, sigma));
        rd = PairSqrt(r2) * Side;
        mu = PairDiv(x[1], rd);
    }
    vec2 chart = vec2(Outgoing ? -1.0 : 1.0, 0.0);
    vec2 radius2 = PairAdd(r2, a2), radius = PairSqrt(radius2);
    mat3x2 n = mat3x2(PairDiv(x[0], radius), mu, PairDiv(x[2], radius));
    vec2 f = PairMul(PairDiv(PairAdd(rd, -q), sigma), vec2(TransportFade(rd.x).x, 0.0));
    vec2 cr = PairMul(chart, rd);
    mat3x2 l = mat3x2(PairDiv(PairAdd(PairMul(cr, x[0]), -PairMul(a, x[2])), radius2),
                      PairMul(chart, mu),
                      PairDiv(PairAdd(PairMul(cr, x[2]), PairMul(a, x[0])), radius2));

    // 先把初始动量投到类光约束；f<0 时先平移椭球中心，再缩放，避免选错二次根。
    if (f.x < 0.0) {
        vec2 oneF = PairAdd(one, -f);
        mat3x2 center = PairScale(l, PairDiv(PairMul(f, energy), oneF));
        mat3x2 v = PairVectorAdd(p, -center);
        vec2 lv = PairDot(l, v);
        vec2 norm = PairAdd(PairDot(v, v), -PairMul(f, PairMul(lv, lv)));
        vec2 scale = PairDiv(energy * sign(energy.x), PairSqrt(PairMul(oneF, norm)));
        p = PairVectorAdd(center, PairScale(v, scale));
    } else {
        vec2 lp = PairDot(l, p), p2 = PairDot(p, p), lpe = PairAdd(lp, energy);
        vec2 h = PairAdd(PairAdd(p2, -PairMul(energy, energy)), -PairMul(f, PairMul(lpe, lpe)));
        if (f.x > 1.0) {
            // 能层内固定 E 时，沿 p 缩放可能选到接近零动量的另一根。
            // 改沿 ∂H/∂p = k 的空间分量修正，E 穿过零时仍保留原来的光线方向。
            mat3x2 normal = PairVectorAdd(p, -PairScale(l, PairMul(f, lpe)));
            vec2 norm = PairDot(normal, normal), ln = PairDot(l, normal);
            vec2 coefficient = PairAdd(norm, -PairMul(f, PairMul(ln, ln)));
            vec2 derivative = PairMul(two, norm);
            vec2 disc = PairAdd(PairMul(derivative, derivative), -PairMul(vec2(4.0, 0.0), PairMul(coefficient, h)));
            if (disc.x >= 0.0 && derivative.x != 0.0) {
                vec2 denominator = PairAdd(derivative, PairSqrt(disc) * sign(derivative.x));
                p = PairVectorAdd(p, PairScale(normal, -PairDiv(PairMul(two, h), denominator)));
            }
        } else {
            vec2 derivative = PairMul(two, PairAdd(p2, -PairMul(f, PairMul(lp, lpe))));
            vec2 coefficient = PairAdd(p2, -PairMul(f, PairMul(lp, lp)));
            vec2 disc = PairAdd(PairMul(derivative, derivative), -PairMul(vec2(4.0, 0.0), PairMul(coefficient, h)));
            if (disc.x >= 0.0 && derivative.x != 0.0) {
                vec2 denominator = PairAdd(derivative, PairSqrt(disc) * sign(derivative.x));
                p = PairScale(p, PairAdd(one, -PairDiv(PairMul(two, h), denominator)));
            }
        }
    }

    // 扣除法向分量后，W 位于单位球面的切平面；J=N×W 给出轴向角动量。
    mat3x2 w = mat3x2(PairMul(p[0], radius), PairMul(p[1], rd), PairMul(p[2], radius));
    w = PairVectorAdd(w, -PairScale(n, PairDot(n, w)));
    mat3x2 j = mat3x2(PairAdd(PairMul(n[1], w[2]), -PairMul(n[2], w[1])),
                      PairAdd(PairMul(n[2], w[0]), -PairMul(n[0], w[2])),
                      PairAdd(PairMul(n[0], w[1]), -PairMul(n[1], w[0])));

    // Carter=Jx²+Jz²−a²E²Ny²，K=Carter+(L−aE)²。
    vec2 carter = PairAdd(PairAdd(PairMul(j[0], j[0]), PairMul(j[2], j[2])),
                         -PairMul(PairMul(a2, PairMul(energy, energy)), PairMul(n[1], n[1])));
    vec2 shiftedL = PairAdd(j[1], -PairMul(a, energy));
    vec2 k = PairAdd(carter, PairMul(shiftedL, shiftedL));
    mat3x2 up = PairVectorAdd(p, -PairScale(l, PairMul(f, PairAdd(PairDot(l, p), energy))));
    mat3x2 gradient = mat3x2(PairDiv(PairMul(rd, x[0]), radius2), mu,
                             PairDiv(PairMul(rd, x[2]), radius2));
    gradient = PairScale(gradient, PairDiv(radius2, sigma));

    // 只在初值计算保留高低位；返回后的整条光路仍使用单精度。
    r = rd.x; N = vec3(n[0].x, n[1].x, n[2].x); W = vec3(w[0].x, w[1].x, w[2].x);
    Constants = vec3(j[1].x, carter.x, k.x);
    Dr = PairDot(gradient, up).x;
}


// 衰减层的径向势。输入有符号r和轨道o，返回(R,dR/dr)。
// μ=(r-Q²)w，Δ=r²+a²-μ。把R=P²-ΔK按r展开，求导时μ′=w+(r-Q²)w′。
vec2 FarRadialPotential(float r, NearRayOrbit o) {
    vec2 fade = TransportFade(r);
    float mass = (r - o.Q2) * fade.x;
    float slope = fade.x + (r - o.Q2) * fade.y;
    return vec2(fma(fma(o.E * o.E, r * r, o.B), r * r,
                    o.C + o.Q2 * o.K + o.K * mass),
                fma(4.0 * o.E * o.E * r * r + 2.0 * o.B, r, o.K * slope));
}


// 远区的单根。ρ=|r|≥100且a²+|Q²|≤100时，
// 根上P²=ΔK，E/P≥(1-|a|/√Δ)/(ρ²+a²)，故dR/dρ>0。
// 以E²ρ²+B=0的正根为初值，对R/ρ²做Newton迭代。
// 输入轨道和r的符号，返回带符号的转向半径。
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

// 修正淡出区内的径向转向根。
// 输入相机半径 r0 和初始轨道 o，原地更新 Root、RootP、RootDerivative。
void RefineFarRoot(inout NearRayOrbit o, float r0) {
    float lo = 100.0, hi = max(abs(r0), abs(o.Root)) + 1.0;
    float rho = abs(o.Root);
    for (int i = 0; i < 6; i++) {
        vec2 p = FarRadialPotential(o.Side * rho, o);
        if (p.x < 0.0) lo = rho; else hi = rho;
        float next = rho - p.x / (o.Side * p.y);
        rho = next >= lo && next <= hi ? next : 0.5 * (lo + hi);
    }
    o.Root = o.Side * rho;
    o.RootP = fma(o.E, rho * rho, o.a * fma(o.a, o.E, -o.L));
    o.RootDerivative = FarRadialPotential(o.Root, o).y;
}

// 光行时中随s线性变化的部分直接用两端之差。ds=dr+dw/2。
// 输入一段的起止半径、追光方向和轨道，返回Ingoing坐标时中单独积出的部分。
// 若这一段用Outgoing求积，还要加上两端的换系时差。
float FarTimeOffset(float ra, float r, float direction, NearRayOrbit o)
{
    float chart = o.E < 0.0 ? -direction : direction;
    float ds = (r - ra) + 0.5 * (TransportFade(r).x - TransportFade(ra).x);
    if (chart >= 0.0)
        return -ds;

    float a = abs(ra);
    float b = abs(r);
    vec2 shift = SingleFarShift(min(a, b), max(a, b), sign(r + ra),
                                CONST_M, o.a, o.Q2, TransportBoundary());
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

// 输入单调段的两端、追光方向和轨道，返回起止点的半角参数q。
// 擦边时半径差可能比r的末位还小，沿用入射处由径向势求出的差值。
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
// 输入ra、rb、追光方向、轨道和外边界，返回反向追光的Mino时长与相位增量。
vec2 FarRaySegment(float ra, float rb, float direction, NearRayOrbit o, float Boundary) {
    if (ra == rb && o.FarExitDistance < 0.0)
        return vec2(0.0);
    const float nodes[8] = float[8](-0.9602898564975362, -0.7966664774136267,
        -0.5255324099163290, -0.1834346424956498, 0.1834346424956498, 0.5255324099163290,
        0.7966664774136267, 0.9602898564975362);
    const float weights[8] = float[8](0.1012285362903763, 0.2223810344533745,
        0.3137066458778873, 0.3626837833783620, 0.3626837833783620, 0.3137066458778873,
        0.2223810344533745, 0.1012285362903763);
    bool rooted = o.HasRoot && sign(ra + rb) == sign(o.Root) && abs(o.Root) > 0.5 * min(abs(ra), abs(rb));
    float side = sign(ra + rb);
    vec2 limits = rooted ? FarLegParameters(ra, rb, direction, o) : 1.0 / abs(vec2(ra, rb));
    float start = limits.x, finish = limits.y;
    int panels = int(ceil(2.0 * max(iQuality, 1.0)));
    float h = (finish - start) / float(panels);
    vec2 integral = vec2(0.0);
    float queryTime = 0.0;
    if (RadiusQueries || MediaEnabled) RadiusBeginPiece(ra, 1.0, o);
    vec2 cut;
    StreamWindow window = StreamBegin(ra, rb, start, h, panels, true, rooted, o, cut);
    for (int i = 0; i < panels; i++) {
        float middle = start + (float(i) + 0.5) * h;
        for (int j = 0; j < 8; j++) {
            float t = middle + 0.5 * h * nodes[j];
            vec3 node = SharedFarRadius(t, rooted, side, o, Boundary);
            float r = node.x, radial = node.y, weight = node.z;
            float velocity = -direction * radial;
            float mass = (r - o.Q2) * TransportFade(r).x;
            float radius2 = r * r + o.a * o.a;
            float p = fma(o.E, r * r, o.a * fma(o.a, o.E, -o.L));
            float f = abs(p - velocity) > abs(p + velocity)
                    ? o.K / (p - velocity) : (p + velocity) / (radius2 - mass);
            float phase = o.a * (mass * f - o.a * o.L) / radius2;
            integral += weights[j] * weight * vec2(1.0, phase);
            if ((RadiusQueries && o.a != 0.0) || MediaEnabled)
            {
                float ft = o.K / (p + (o.E < 0.0 ? -radial : radial));
                queryTime += weights[j] * weight * (radius2 * ft + o.a * o.L - o.a * o.a * o.E);
            }
        }
        if (MediaEnabled)
            StreamRecord(window, i, panels, ra, rb, start, h, vec3(integral, queryTime), 1.0, o, true, rooted);
    }
    if (RadiusQueries || MediaEnabled)
        RadiusPrefix = RadiusReadPoint(ra, rb, -0.5 * abs(h) * vec3(integral, queryTime),
                                       1.0, direction, true, false, o);
    return -0.5 * abs(h) * integral;
}

// Bernstein 系数全为正时，整个区间的径向势为正，抵达终止半径前不会转向。

// 用径向势的 Bernstein 系数证明区间内无转向。
// 输入当前位置 r、终止半径 limit、o 和动量 P，返回是否可直接抵达；
// false 不代表一定不能抵达。
bool ReachesTermination(float r, float limit, NearRayOrbit o, vec4 P) {
    float h = r - limit, e2 = o.E * o.E;
    float c0 = NearRayPotential(limit, o);
    float c1 = h * fma(4.0 * e2 * limit * limit + 2.0 * o.B, limit, o.K);
    float c2 = h * h * (6.0 * e2 * limit * limit + o.B);
    float c3 = 4.0 * e2 * limit * h * h * h;
    vec4 coefficients = vec4(c0, c0 + 0.25 * c1,
        c0 + 0.5 * c1 + c2 / 6.0, c0 + 0.75 * c1 + 0.5 * c2 + 0.25 * c3);
    float radius2 = r * r + o.a * o.a;
    float scale = dot(P.xyz, P.xyz) * radius2 * radius2 + e2 * r * r * r * r
                + abs(o.B) * r * r + abs(o.K * r) + abs(o.C);
    float error = 2e-5 * scale;
    return all(greaterThan(coefficients, vec4(error))) && NearRayPotential(r, o) > error;
}


//球面上的位置N，W=dN/dγ，NextN和NextW为下一步的值
struct SharedAngularState {
    vec3 N, W;
    vec3 NextN, NextW;
    float H, Gamma, AE2, Norm;
    float PolarIntegral;
    int Index, Count;
};


// 球面轨迹的一步四阶 RKN。
// 输入 N、W、Mino 步长 h、a²E² 与角向守恒范数，输出 NextN、NextW；
// 三次力求值。
void SharedAngularStep(vec3 N, vec3 W, float h, float aE2, float angularNorm,
                       out vec3 NextN, out vec3 NextW) {

    //由守恒量得|W|²=Carter+L²+a²E²Ny²
    vec3 k1 = aE2 * N.y * vec3(0.0, 1.0, 0.0) - (angularNorm + 2.0 * aE2 * N.y * N.y) * N;
    vec3 n2 = N + 0.5 * h * W + 0.125 * h * h * k1;
    vec3 k2 = aE2 * n2.y * vec3(0.0, 1.0, 0.0) - (angularNorm + 2.0 * aE2 * n2.y * n2.y) * n2;
    vec3 n3 = N + h * W + 0.5 * h * h * k2;
    vec3 k3 = aE2 * n3.y * vec3(0.0, 1.0, 0.0) - (angularNorm + 2.0 * aE2 * n3.y * n3.y) * n3;

    NextN = N + (h * W + (h * h / 6.0) * (k1 + 2.0 * k2));
    NextW = W + (h / 6.0) * (k1 + 4.0 * k2 + k3);
}

struct SharedAngularPolynomialState {
    vec3 C0, C1, C2, C3, C4, C5;
};


// 构造一步球面轨迹的五次连续插值。
// 输入含两端状态的 s，输出系数 c。
void SharedAngularPolynomial(SharedAngularState s, out SharedAngularPolynomialState c) {
    vec3 k0 = s.AE2 * s.N.y * vec3(0.0, 1.0, 0.0) - (s.Norm + 2.0 * s.AE2 * s.N.y * s.N.y) * s.N;
    vec3 k1 = s.AE2 * s.NextN.y * vec3(0.0, 1.0, 0.0) - (s.Norm + 2.0 * s.AE2 * s.NextN.y * s.NextN.y) * s.NextN;
    c.C0 = s.N;
    c.C1 = s.H * s.W;
    c.C2 = 0.5 * s.H * s.H * k0;

    //前三项由起点定，剩下三项代入终点解出来
    vec3 d = s.NextN - c.C0 - c.C1 - c.C2;
    vec3 v = s.H * s.NextW - c.C1 - 2.0 * c.C2;
    vec3 a = s.H * s.H * k1 - 2.0 * c.C2;
    c.C3 = 10.0 * d - 4.0 * v + 0.5 * a;
    c.C4 = -15.0 * d + 7.0 * v - a;
    c.C5 = 6.0 * d - 3.0 * v + 0.5 * a;
}


// 积分连续插值中的 N_y²。
// 输入角向系数 c、步内比例 u、步长 h，返回该子区间的极向积分，供时间/仿射长度恢复。
float SharedPolarIntegral(SharedAngularPolynomialState c, float u, float h) {

    //Ny是五次多项式，平方以后逐项积分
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
void SharedAngularSample(inout SharedAngularState s, float gamma,
                         out vec3 N, out vec3 W, out float PolarIntegral) {

    //aE=0时沿大圆转过|W|*γ
    if (s.AE2 == 0.0) {
        float speed = length(s.W), angle = speed * gamma;
        N = speed > 0.0 ? cos(angle) * s.N + sin(angle) / speed * s.W : s.N;
        W = speed > 0.0 ? -speed * sin(angle) * s.N + cos(angle) * s.W : s.W;
        PolarIntegral = 0.0;
        return;
    }
    float position = gamma == s.Gamma ? float(s.Count) : gamma / s.H;
    int target = min(s.Count - 1, max(0, int(floor(position))));

    //先走完前面的整步
    while (s.Index < target) {
        SharedAngularPolynomialState c;
        SharedAngularPolynomial(s, c);
        s.PolarIntegral += SharedPolarIntegral(c, 1.0, s.H);
        s.N = s.NextN;
        s.W = s.NextW;
        s.Index++;
        SharedAngularStep(s.N, s.W, s.H, s.AE2, s.Norm, s.NextN, s.NextW);
    }

    if (MediaEnabled && gamma != s.Gamma) {
        N = s.N;
        W = s.W;
        //大步中间的采样点都从这一步的起点展开，N取到三阶，W取到二阶
        float dt = gamma - float(s.Index) * s.H;
        float aE2 = s.AE2;
        float normal = s.Norm + 2.0 * aE2 * N.y * N.y;
        vec3 force = vec3(0.0, aE2 * N.y, 0.0) - normal * N;
        vec3 jerk = vec3(0.0, aE2 * W.y, 0.0) - normal * W - 4.0 * aE2 * N.y * W.y * N;
        PolarIntegral = s.PolarIntegral + dt * (N.y * N.y
            + dt * (N.y * W.y + (dt / 3.0) * (W.y * W.y + N.y * force.y)));
        N += dt * (W + dt * (0.5 * force + (dt / 6.0) * jerk));
        W += dt * (force + (0.5 * dt) * jerk);
        return;
    }

    float u = clamp(position - float(s.Index), 0.0, 1.0);
    SharedAngularPolynomialState c;
    SharedAngularPolynomial(s, c);
    N = c.C0 + u * (c.C1 + u * (c.C2 + u * (c.C3 + u * (c.C4 + u * c.C5))));
    W = (c.C1 + u * (2.0 * c.C2 + u * (3.0 * c.C3 + u * (4.0 * c.C4 + u * 5.0 * c.C5)))) / s.H;
    if (u == 0.0) { N = s.N; W = s.W; }
    if (u == 1.0) { N = s.NextN; W = s.NextW; }
    PolarIntegral = s.PolarIntegral + SharedPolarIntegral(c, u, s.H);
}

//把每一步的被积函数按Legendre多项式展开，后面就可以积到步内任意一点
struct SharedQuadrature {
    vec4 C[8];
    int Order;
};


// 初始化径向求积的连续读出系数。
// 输入 Gauss 阶数 order，写入 q.Order 并将 q.C 各项清零。
void SharedQuadratureBegin(out SharedQuadrature q, int order) {
    q.Order = order;
    q.C[0] = vec4(0.0);
    q.C[1] = vec4(0.0);
    q.C[2] = vec4(0.0);
    q.C[3] = vec4(0.0);
    q.C[4] = vec4(0.0);
    q.C[5] = vec4(0.0);
    q.C[6] = vec4(0.0);
    q.C[7] = vec4(0.0);
}


// 把一个已有 Gauss 节点投影到 Legendre 系数。
// 输入节点 x、weight 和四项 value，累加 q；
void SharedQuadratureNode(inout SharedQuadrature q, float x, float weight, vec4 value) {

    //步内取点时把各阶Legendre多项式积到x就行
    float previous = 0.0, current = 1.0;
    {
        q.C[0] += (0.5 * weight * current) * value;
        float next = (1.0 * x * current - 0.0 * previous) / 1.0;
        previous = current; current = next;
    }
    {
        q.C[1] += (1.5 * weight * current) * value;
        float next = (3.0 * x * current - 1.0 * previous) / 2.0;
        previous = current; current = next;
    }
    {
        q.C[2] += (2.5 * weight * current) * value;
        float next = (5.0 * x * current - 2.0 * previous) / 3.0;
        previous = current; current = next;
    }
    {
        q.C[3] += (3.5 * weight * current) * value;
        float next = (7.0 * x * current - 3.0 * previous) / 4.0;
        previous = current; current = next;
    }
    if (q.Order == 4) return;
    {
        q.C[4] += (4.5 * weight * current) * value;
        float next = (9.0 * x * current - 4.0 * previous) / 5.0;
        previous = current; current = next;
    }
    {
        q.C[5] += (5.5 * weight * current) * value;
        float next = (11.0 * x * current - 5.0 * previous) / 6.0;
        previous = current; current = next;
    }
    {
        q.C[6] += (6.5 * weight * current) * value;
        float next = (13.0 * x * current - 6.0 * previous) / 7.0;
        previous = current; current = next;
    }
    {
        q.C[7] += (7.5 * weight * current) * value;
        float next = (15.0 * x * current - 7.0 * previous) / 8.0;
        previous = current; current = next;
    }

}


// 读取径向面板从 -1 到 x 的部分积分。
// 输入 q、面板坐标 x，返回四项积分，另由 GammaDerivative 输出 dγ/dx。
vec4 SharedQuadratureRead(SharedQuadrature q, float x, out float GammaDerivative) {
    float previous = 1.0, current = x;
    vec4 value = (x + 1.0) * q.C[0];
    GammaDerivative = q.C[0].x;
    {
        float next = (3.0 * x * current - 1.0 * previous) / 2.0;
        value += ((next - previous) / 3.0) * q.C[1];
        GammaDerivative += current * q.C[1].x;
        previous = current; current = next;
    }
    {
        float next = (5.0 * x * current - 2.0 * previous) / 3.0;
        value += ((next - previous) / 5.0) * q.C[2];
        GammaDerivative += current * q.C[2].x;
        previous = current; current = next;
    }
    {
        float next = (7.0 * x * current - 3.0 * previous) / 4.0;
        value += ((next - previous) / 7.0) * q.C[3];
        GammaDerivative += current * q.C[3].x;
        previous = current; current = next;
    }
    {
        float next = (9.0 * x * current - 4.0 * previous) / 5.0;
        value += ((next - previous) / 9.0) * q.C[4];
        GammaDerivative += current * q.C[4].x;
        previous = current; current = next;
    }
    {
        float next = (11.0 * x * current - 5.0 * previous) / 6.0;
        value += ((next - previous) / 11.0) * q.C[5];
        GammaDerivative += current * q.C[5].x;
        previous = current; current = next;
    }
    {
        float next = (13.0 * x * current - 6.0 * previous) / 7.0;
        value += ((next - previous) / 13.0) * q.C[6];
        GammaDerivative += current * q.C[6].x;
        previous = current; current = next;
    }
    {
        float next = (15.0 * x * current - 7.0 * previous) / 8.0;
        value += ((next - previous) / 15.0) * q.C[7];
        GammaDerivative += current * q.C[7].x;
        previous = current; current = next;
    }
    return value;
}


// 由目标 Mino 时间反求面板坐标。
// 输入 q 和目标 gamma，返回对应的 x。
float SharedQuadratureParameter(SharedQuadrature q, float gamma) {
    //先用平均值估算x，再用dγ/dx作牛顿迭代
    float x = clamp(gamma / q.C[0].x - 1.0, -1.0, 1.0);
    for (int i = 0; i < 6; i++) {
        float derivative;
        float residual = SharedQuadratureRead(q, x, derivative).x - gamma;
        x = clamp(x - residual / derivative, -1.0, 1.0);
    }
    return x;
}

// 从近区正则参数恢复径向状态。
// 输入 z、o，返回 (r,√R,瓶颈变量替换的 Jacobian)。
vec3 SharedNearRadius(float z, NearRayOrbit o) {
    float t = o.Width > 0.0 ? o.Bottleneck + o.Width * sinh(z) : z;
    float jacobian = o.Width > 0.0 ? o.Width * cosh(z) : 1.0;
    float r, speed;
    if (o.HasRoot) {
        float sh = sinh(t), x = o.Scale * sh * sh;
        r = o.Root + o.Side * x;
        float g = o.Side * o.RootDerivative + x * (6.0 * o.E * o.E * o.Root * o.Root + o.B
                + x * (4.0 * o.Side * o.E * o.E * o.Root + o.E * o.E * x));
        speed = sqrt(max(0.0, x * g));
    } else {
        vec2 sc = TransportRadialSinCos(t);
        r = o.Scale * sc.x / sc.y;
        speed = sqrt(max(0.0, NearRayPotential(r, o)));
    }
    return vec3(r, speed, jacobian);
}


// 沿途读出的近区四项被积函数。
// 输入 z、分支 s、o，返回 Mino、正则相位、径向时间与约化仿射长度密度。
vec4 SharedNearNode(float z, float s, NearRayOrbit o) {
    float t = o.Width > 0.0 ? o.Bottleneck + o.Width * sinh(z) : z;
    vec3 radial = SharedNearRadius(z, o);
    vec2 original = radial.z * NearRayIntegrand(t, s, o);
    float r = radial.x, R2 = r * r + o.a * o.a;
    float p = o.HasRoot ? o.RootP + o.E * (r - o.Root) * (r + o.Root)
                       : o.E * R2 - o.a * o.L;
    float F = o.K / (p + s * radial.y);

    // 径向时间与球面的 a²E∫Ny²dγ 分开累计，最后恢复完整坐标时。
    float time = original.x * (R2 * F + o.a * o.L - o.a * o.a * o.E);
    if (o.HasRoot && o.a != 0.0 && s * o.RootP > 0.0) {
        float rootR2 = o.Root * o.Root + o.a * o.a;
        time = original.x * ((r - o.Root) * (r + o.Root) * F + o.a * o.L - o.a * o.a * o.E)
             + rootR2 / o.a * original.y;
    }
    return vec4(original, time, original.x * (r * r - radial.y / abs(o.E)));
}


// 补回近转向点被解析扣除的对数项。
// 输入起点 ra、到根的 distance、分支 s 和 o，返回解析积分修正。
float SharedNearResidue(float ra, float distance, float s, NearRayOrbit o) {
    if (!(o.HasRoot && o.a != 0.0 && s * o.RootP > 0.0)) return 0.0;
    float g0 = o.Side * o.RootDerivative;
    float ua = sqrt(o.EntryDistance >= 0.0 && ra == o.EntryR ? o.EntryDistance : max(0.0, o.Side * (ra - o.Root)));
    float ub = sqrt(max(0.0, distance));
    float logarithm = abs(log((abs(o.RootP) + ub * sqrt(g0)) / (abs(o.RootP) + ua * sqrt(g0))));
    return -2.0 * o.K / (s * g0) * logarithm;
}


// 合成一段近区 KS 方位相位。
// 输入端点、gamma、正则积分、分支/方向、到根距离及 o，返回含解析余项与坐标旋转的总相位。
float SharedNearPhase(float ra, float rb, float gamma, float integral, float s, float direction, float distance, NearRayOrbit o) {
    float value = integral + o.a * SharedNearResidue(ra,distance,s,o);
    float chart = s * direction;
    float angle = o.a == 0.0 ? 0.0 : atan(o.a / rb) - atan(o.a / ra);
    if (ra * rb < 0.0) angle += sign(o.a) * 3.141592653589793 * sign(ra);//r过0时atan(a/r)两边差了π
    return value - o.a * o.E * gamma + chart * angle;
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
void RadiusBeginPiece(float ra, float chart, NearRayOrbit o) {
    bool outgoing = chart < 0.0;
    if (outgoing != RadiusOutgoing && (o.a != 0.0 || MediaEnabled))
    {
        ChartShift shift = OrbitChartShift(ra, o);
        float direction = outgoing ? -1.0 : 1.0;
        RadiusPrefix.y += direction * shift.Phase;
        RadiusPrefix.z += direction * shift.Time;
    }
    RadiusOutgoing = outgoing;
}

// 目标半径到转向根的距离保留小于一个 ULP 的内视界间隙。
float RadiusRootDistance(float r, NearRayOrbit o) {
    if (o.HorizonOffset > 0.0 && r == KerrHorizonRadii(o.a, o.Q2).y) return o.HorizonOffset;
    return max(0.0, o.Side * (r - o.Root));
}

// 将部分径向积分组合成 (Mino 时刻、旋转相位、径向坐标时)。
vec3 RadiusReadPoint(float ra, float r, vec3 integral, float s, float direction, bool far, bool atRoot, NearRayOrbit o) {
    float chart = RadiusOutgoing ? -1.0 : 1.0;
    float phase = integral.y;
    float time = 0.0;
    if (o.a != 0.0 || MediaEnabled)
        time = integral.z + (far ? FarTimeOffset(ra, r, direction, o) : -chart * (r - ra));
    if (!far) {
        float distance = o.HasRoot && !atRoot ? RadiusRootDistance(r, o) : 0.0;
        phase = SharedNearPhase(ra, r, integral.x, integral.y, s, direction, distance, o);
        if (r == 0.0 && ra < 0.0 && o.a != 0.0) phase -= chart * sign(o.a) * kPi;
        if (o.HasRoot && o.a != 0.0)
            time += (o.Root * o.Root + o.a * o.a) * SharedNearResidue(ra, distance, s, o);
    }
    return RadiusPrefix + vec3(integral.x, phase, time);
}

// 每个请求只反解一次正则变量，面板边界使用唯一归属，避免漏绘或重复。
void RadiusPreparePiece(float ra, float rb, float za, float h, int panels, NearRayOrbit o) {
    for (int i = 0; i < RadiusTargetCount; i++) {
        float r = RadiusTargets[i];
        RadiusPositions[i] = -1.0;
        bool offset = o.HasRoot && o.HorizonOffset > 0.0 && r == KerrHorizonRadii(o.a, o.Q2).y;
        if (r == ra && !offset) continue;
        if (o.HasRoot && o.Side * (r - o.Root) < 0.0) continue;
        float t = o.HasRoot ? asinh(sqrt(RadiusRootDistance(r, o) / o.Scale)) : NearRayParameter(r, o);
        float z = o.Width > 0.0 ? asinh((t - o.Bottleneck) / o.Width) : t;
        float position = r == rb && !offset ? float(panels) : (z - za) / h;
        if (position > 0.0 && position <= float(panels)) RadiusPositions[i] = position;
    }
}

bool RadiusPanelActive(int index, int panels) {
    for (int i = 0; i < RadiusTargetCount; i++)
        if (RadiusPositions[i] >= 0.0 && min(panels - 1, int(floor(RadiusPositions[i]))) == index) return true;
    return false;
}

// 在原有面板中读取目标，按单调行程的方向发布交点。
void RadiusReadPanel(float ra, float rb, float h, int index, int panels, vec3 prefix, vec3 total,
                     float s, NearRayOrbit o) {
    const vec4 nodes = vec4(0.1834346424956498, 0.5255324099163290, 0.7966664774136267, 0.9602898564975362);
    const vec4 weights = vec4(0.3626837833783620, 0.3137066458778873, 0.2223810344533745, 0.1012285362903763);
    float direction = sign(rb - ra);
    for (int j = 0; j < RadiusTargetCount; j++) {
        int id = direction > 0.0 ? j : RadiusTargetCount - 1 - j;
        float r = RadiusTargets[id];
        float position = RadiusPositions[id];
        if (position < 0.0) continue;
        if (min(panels - 1, int(floor(position))) != index) continue;
        float x = clamp(2.0 * (position - float(index)) - 1.0, -1.0, 1.0);
        vec4 positive = vec4(0.5 * (x + 1.0)), negative = positive;
        vec4 pn0 = vec4(0.0), pn1 = vec4(1.0);
        float px0 = 1.0, px1 = x, parity = -1.0;
        for (int k = 1; k < 8; k++) {
            vec4 pn = ((2.0 * float(k) - 1.0) * nodes * pn1 - float(k - 1) * pn0) / float(k);
            float px2 = ((2.0 * float(k) + 1.0) * x * px1 - float(k) * px0) / float(k + 1);
            vec4 term = 0.5 * (px2 - px0) * pn;
            positive += term; negative += parity * term;
            pn0 = pn1; pn1 = pn; px0 = px1; px1 = px2; parity = -parity;
        }
        positive *= weights; negative *= weights;
        vec3 partial = vec3(0.0), sum = vec3(0.0);
        for (int k = 0; k < 4; k++) {
            partial += positive[k] * RadiusValues[4 + k] + negative[k] * RadiusValues[3 - k];
            sum += weights[k] * (RadiusValues[4 + k] + RadiusValues[3 - k]);
        }
        partial.xy += 0.5 * (x + 1.0) * (total.xy - prefix.xy - sum.xy);
        vec3 integral = -0.5 * abs(h) * (prefix + partial);
        vec3 point = RadiusReadPoint(ra, r, integral, s, direction, false, false, o);
        int tag = id + (RadiusOutgoing ? 8 : 0) + (direction > 0.0 ? 16 : 0);
        if (RadiusHitCount < RadiusHitCapacity) RadiusHits[RadiusHitCount++] = vec4(point, float(tag));
    }
}




// 沿途读出的远区四项被积函数。
// 输入 x、rooted、空间侧、径向方向、o、Boundary，返回 Mino、相位、径向时间及约化仿射长度密度。
vec4 SharedFarNode(float x, bool rooted, float side, float direction, NearRayOrbit o, float Boundary) {
    vec3 radial = SharedFarRadius(x, rooted, side, o, Boundary);
    float r = radial.x, v = -direction * radial.y;
    float mass = (r - o.Q2) * TransportFade(r).x;
    float R2 = r * r + o.a * o.a;
    float p = fma(o.E, r * r, o.a * fma(o.a, o.E, -o.L));
    float F = abs(p - v) > abs(p + v) ? o.K / (p - v) : (p + v) / (R2 - mass);
    float phase = o.a * (mass * F - o.a * o.L) / R2;
    float f = o.K / (p + (o.E < 0.0 ? -radial.y : radial.y));
    return radial.z * vec4(1.0, phase, R2 * f + o.a * o.L - o.a * o.a * o.E, r * r - radial.y / abs(o.E));
}

struct SharedRaySample {
    float R, V, Gamma, Phase, Time, Affine;
    bool Outgoing;
};

struct SharedObservation {
    SharedAngularState Angular;
    SharedRaySample Last;
    vec4 Prefix;
    vec2 OriginalPrefix;
    float StartGamma, StartPhase, StartTime, StartAffine;
    float Boundary;
    int Crossings;
    bool Inside;
};

SharedObservation Observation;


// 在一个单调径向段起点对齐坐标原点。
// 输入 ra、chart 和 o，换系后记下 Observation 的 γ、方位角、坐标时和仿射参数起点，清零本段积分。
void SharedBeginPiece(float ra, float chart, NearRayOrbit o) {
    bool outgoing = chart < 0.0;
    if (outgoing != Observation.Last.Outgoing) {
        ChartShift shift = OrbitChartShift(ra, o);
        float direction = outgoing ? -1.0 : 1.0;
        Observation.Last.Phase += direction * shift.Phase;
        Observation.Last.Time += direction * shift.Time;
        Observation.Last.Outgoing = outgoing;
    }
    Observation.StartGamma = Observation.Last.Gamma;
    Observation.StartPhase = Observation.Last.Phase;
    Observation.StartTime = Observation.Last.Time;
    Observation.StartAffine = Observation.Last.Affine;
    Observation.Prefix = vec4(0.0);
    Observation.OriginalPrefix = vec2(0.0);
}

// 将一个分离状态恢复为完整 KS 端点。
// 输入 samplePoint、o，输出 X、协变 P 和 Affine；
// 奇异 Σ=0 时返回 false。
bool SharedReadSample(SharedRaySample samplePoint, NearRayOrbit o, out vec4 X, out vec4 P, out float Affine) {
    vec3 N, W;
    float polar;
    SharedAngularSample(Observation.Angular, samplePoint.Gamma, N, W, polar);
    float cs = cos(samplePoint.Phase), sn = sin(samplePoint.Phase);
    N = normalize(vec3(cs * N.x + sn * N.z, N.y, -sn * N.x + cs * N.z));
    W = vec3(cs * W.x + sn * W.z, W.y, -sn * W.x + cs * W.z);
    W -= dot(N, W) * N;
    float r=samplePoint.R, v=samplePoint.V;
    float chart=samplePoint.Outgoing ? -1.0 : 1.0;
    float R2=r*r+o.a*o.a, radius=sqrt(R2);
    float sigma=r*r+o.a*o.a*N.y*N.y;
    if (sigma==0.0) return false;
    float p=o.HasRoot && abs(r)<=100.0 ? o.RootP+o.E*(r-o.Root)*(r+o.Root)
           : fma(o.E,r*r,o.a*(o.a*o.E-o.L));
    float mass=(r-o.Q2)*TransportFade(r).x;
    float F=abs(p-chart*v)>abs(p+chart*v) ? o.K/(p-chart*v) : (p+chart*v)/(R2-mass);
    float phaseRate=o.a*(mass*F-o.a*o.L)/R2;
    vec3 NPrime=W+phaseRate*vec3(N.z,0.0,-N.x);
    vec4 velocity=vec4(vec3(radius,r,radius)*NPrime+vec3(r/radius,1.0,r/radius)*v*N,
                       R2*F+o.a*o.L-o.a*o.a*o.E*(1.0-N.y*N.y)-chart*v)/sigma;
    X=vec4(vec3(radius,r,radius)*N,samplePoint.Time+o.a*o.a*o.E*polar);
    KerrGeometry geo;
    TransportGeometry(N,r,o.a,o.Q2,samplePoint.Outgoing,geo);
    P=LowerIndex(velocity,geo);
    P.w=-o.E;
    Affine=samplePoint.Affine+o.a*o.a*polar;
    return true;
}


// 细化近区转向根并保存视界间隙。
// 输入/更新 o，修正 RootP、根导数、HorizonOffset 等，保护近临界内视界轨道。
void RefineNearTurningPoint(inout NearRayOrbit o) {
    float a = o.a, Q2 = o.Q2, E = o.E;
    float gap2 = 1.0 - 4.0 * (a * a + Q2);
    if (o.HasRoot && gap2 == 0.0) {
        ExtremalRootState(o);
        return;
    }
    if (o.HasRoot) {
        o.RootP = fma(E * (o.Root - 0.5), 0.5 + o.Root, o.HalfP);
        o.RootDerivative = fma(4.0 * E * o.Root, o.RootP, (1.0 - 2.0 * o.Root) * o.K);
        if (gap2 > 0.0 && o.Side > 0.0) {
            float gap = sqrt(gap2), rm = (a * a + Q2) / (0.5 * (1.0 + gap));
            float hp = E * (rm * rm + a * a) - a * o.L;
            if (abs(o.Root - rm) < 0.01 * gap && hp * hp < 0.0025 * gap * gap * o.K
                && abs(4.0 * E * rm * hp) < 0.5 * gap * o.K) {
                float delta = hp * hp / (gap * o.K + 4.0 * E * rm * hp);
                for (int i = 0; i < 4; i++) {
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
}

// 选择束缚轨道的下一段转向行程。
// 输入 ra、方向和允许区间 bounds，更新 o 并输出 rb，返回该段是否可构造。
bool SharedBoundedLeg(inout NearRayOrbit o, float ra, float direction, vec2 bounds, out float rb) {
    float middle = 0.5 * (bounds.x + bounds.y);
    bool lower = ra < middle || (ra == middle && direction < 0.0);
    o.HasRoot = true;
    o.Side = lower ? 1.0 : -1.0;
    o.Root = lower ? bounds.x : bounds.y;
    o.HorizonOffset = -1.0;
    o.EntryDistance = -1.0;
    o.FarExitDistance = -1.0;
    RefineNearTurningPoint(o);
    o.Scale = o.Side * o.RootDerivative / max(abs(6.0 * o.E * o.E * o.Root * o.Root + o.B), o.E * o.E);
    o.Width = 0.0;
    rb = direction == o.Side ? middle : o.Root;
    return o.Scale > 0.0;
}

// 判断盘参数是否启用有效绘制。
// 输入内外径、厚度/坡度、亮度/吸收系数，结合图片盘开关返回布尔值。
bool IsAccretionDiskVisible(float InterR, float OuterR, float Thin, float Hopper, float Bright, float Dark)
{
    if (InterR >= OuterR || (Bright <= 0.0 && Dark <= 0.0)) return false;
    return iUseImageDisk != 0 || Thin > 0.0 || Hopper != 0.0;
}

// 判断喷流是否达到启用条件。
// 输入吸积率 AccretionRate 和 JetBright，返回是否绘制。
bool IsJetVisible(float AccretionRate, float JetBright)
{
    if (AccretionRate < 1e-2) return false;
    if (JetBright <= 0.0) return false;
    return true;
}

// 按 BL 半径包围范围粗筛视界网格。
// 输入 r0、r1、a、Q²，返回该区间是否可能包含网格面。
bool GridSegmentIntersects(float r0, float r1, float a, float Q2) {
    vec2 horizons = KerrHorizonRadii(a,Q2);
    bool hasHorizon = 1.0-4.0*(a*a+Q2)>=0.0;
    return r0*r1<=0.0 || (r0-70.0)*(r1-70.0)<=0.0 || (r0+70.0)*(r1+70.0)<=0.0
        || (hasHorizon && ((r0-horizons.x)*(r1-horizons.x)<=0.0 || (r0-horizons.y)*(r1-horizons.y)<=0.0));
}

// 粗筛径向区间与盘范围的重叠。
// 输入 r0/r1、inner/outer，返回是否可能相交。
bool DiskSegmentIntersects(float r0, float r1, float inner, float outer) {
    return max(r0,r1) >= max(inner,0.0) && min(r0,r1) <= outer;
}

// 为网格读出请求下一个有符号半径。
// 输入 previous、finish。单独画网格时返回 true，r 取下一个网格采样半径或本步终点。
bool SharedSampleRadius(float previous, float finish, out float r) {
    if (iGrid != 1 || IsAccretionDiskVisible(iInterRadiusRs,iOuterRadiusRs,iThinRs,iHopper,iBrightmut,iDarkmut)
        || IsJetVisible(iAccretionRate,iJetBrightmut) || iUseImageDisk != 0 || iDensestarsurfaceR != 0.0) return false;
    float direction = sign(finish-previous);
    r=finish;
    vec2 horizons=KerrHorizonRadii(0.5*iSpin,0.25*iQ2);
    bool hasHorizon=iSpin*iSpin+iQ2<=1.0;
    for (int i=0;i<5;i++) {
        if (i>=3 && !hasHorizon) continue;
        float target=i==0 ? -70.0 : i==1 ? 0.0 : i==2 ? 70.0 : i==3 ? horizons.x : horizons.y;
        float width=1e-4*max(abs(target),1e-3);
        if (i>=3 && horizons.x!=horizons.y) width=min(width,0.125*abs(horizons.x-horizons.y));
        for (int j=0;j<2;j++) {
            float sampleR=target+direction*(j==0 ? -width : width);
            if (direction*(sampleR-previous)>0.0 && direction*(sampleR-r)<0.0) r=sampleR;
        }
    }
    return true;
}

// 决定当前区间是否需要恢复绘制端点。
// 输入两端的 r0、r1，结合盘、喷流、网格和致密星表面的开关返回判断结果。
bool SharedSampleDetails(float r0, float r1) {
    if (MediaEnabled)
        return max(r0, r1) >= MediaRange.x && min(r0, r1) <= MediaRange.y;
    if (IsJetVisible(iAccretionRate,iJetBrightmut) || iUseImageDisk != 0 || iDensestarsurfaceR != 0.0) return true;
    if (iGrid == 1 && GridSegmentIntersects(r0,r1,0.5*iSpin,0.25*iQ2)) return true;
    return IsAccretionDiskVisible(iInterRadiusRs,iOuterRadiusRs,iThinRs,iHopper,iBrightmut,iDarkmut)
        && DiskSegmentIntersects(r0,r1,iInterRadiusRs,iOuterRadiusRs);
}

struct SharedCursorState {
    SharedQuadrature Panel;
    vec2 Sum, Compensation;
    vec4 Total;
    float LegStart, LegEnd, Ra, Rb, Za, H, S, Middle, Direction;
    float ReadR, PanelEndR;
    int Stage, Kind, Index, Panels, Sample, Samples;
    bool LegReady, PanelReady, Rooted, Done, Dense, PendingPiece;
};


SharedCursorState SharedCursor;
vec4 SharedX0, SharedP0, SharedX1, SharedP1;
float SharedAffine, SharedCachedAffine, SharedCachedGamma;
vec2 SharedRadii;
bool SharedOutgoing, SharedCacheValid, SharedCachedOutgoing;



// 开始重放已确定的径向求积计划。
// 读取 SharedRadialPlan，重置 SharedCursor 和端点缓存。
void SharedCursorBegin() {
    SharedCacheValid=false;
    SharedCursor.PendingPiece = false;
    SharedCursor.Stage = 0;
    SharedCursor.LegReady = false;
    SharedCursor.PanelReady = false;
    SharedCursor.Done = false;
    if (SharedRadialPlan.Bounded) SharedCursor.LegEnd = SharedRadialPlan.CameraR;
}


// 选择下一单调径向段。
// 更新 SharedCursor 的端点、分支和积分参数，返回是否还有下一段。
bool SharedCursorPiece() {
    NearRayOrbit o = SharedRadialPlan.Orbit;
    while (!SharedCursor.LegReady) {
        if (SharedRadialPlan.Bounded) {
            if (SharedCursor.Stage == SharedRadialPlan.StopTurns) { SharedCursor.Done = true; return false; }
            SharedCursor.LegStart = SharedCursor.LegEnd;
            if (!SharedBoundedLeg(o, SharedCursor.LegStart, SharedRadialPlan.Direction, SharedRadialPlan.Bounds, SharedCursor.LegEnd)) {
                SharedCursor.Done = true; return false;
            }
            SharedRadialPlan.Orbit = o;
            SharedCursor.Kind = 0;
        } else if (SharedCursor.Stage == 0) {
            if (abs(SharedRadialPlan.CameraR) <= 100.0 || SharedRadialPlan.FarOnly) { SharedCursor.Stage++; continue; }
            SharedCursor.LegStart = SharedRadialPlan.CameraR;
            SharedCursor.LegEnd = sign(SharedRadialPlan.CameraR) * 100.0;
            SharedCursor.Kind = 1;
        } else if (SharedCursor.Stage == 1) {
            SharedCursor.LegStart = SharedRadialPlan.NearStartR;
            SharedCursor.LegEnd = SharedRadialPlan.Turn ? o.Root : SharedRadialPlan.ExitR;
            SharedCursor.Kind = SharedRadialPlan.FarOnly ? 1 : 0;
        } else if (SharedCursor.Stage == 2) {
            if (!SharedRadialPlan.Turn) { SharedCursor.Stage++; continue; }
            SharedCursor.LegStart = o.Root;
            SharedCursor.LegEnd = SharedRadialPlan.ExitR;
            SharedCursor.Kind = SharedRadialPlan.FarOnly ? 1 : 0;
        } else if (SharedCursor.Stage == 3) {
            if (SharedRadialPlan.FarOnly || SharedRadialPlan.FiniteEnd) { SharedCursor.Stage++; continue; }
            SharedCursor.LegStart = o.Side * 100.0;
            SharedCursor.LegEnd = o.Side * Observation.Boundary;
            SharedCursor.Kind = 2;
        } else { SharedCursor.Done = true; return false; }
        bool tinyTurn = SharedCursor.Stage == 1 && o.HasRoot && o.EntryDistance > 0.0 &&
                        SharedCursor.LegStart == o.EntryR;
        if (SharedCursor.LegStart == SharedCursor.LegEnd && !tinyTurn && o.FarExitDistance < 0.0) {
            SharedCursor.Stage++; continue;
        }
        SharedCursor.LegReady = true;
    }
    float ra = SharedCursor.LegStart, rb = SharedCursor.LegEnd;
    if (SharedCursor.Stage >= 2) o.EntryDistance = -1.0;
    if (SharedCursor.Kind == 0) {
        float z2 = o.a * o.L / o.E - o.a * o.a;
        if (z2 > 0.0 && o.a != 0.0) {
            float z = sqrt(z2);
            vec2 cuts = rb > ra ? vec2(-z, z) : vec2(z, -z);
            for (int i = 0; i < 2; i++)
                if (cuts[i] > min(ra, rb) && cuts[i] < max(ra, rb)) { rb = cuts[i]; break; }
        }
        float ta = NearRayParameter(ra, o), tb = NearRayParameter(rb, o);
        if (o.HasRoot && o.EntryDistance >= 0.0 && ra == o.EntryR) ta = asinh(sqrt(o.EntryDistance / o.Scale));
        SharedCursor.Direction = sign(tb - ta) * (o.HasRoot ? o.Side : 1.0);
        float za = ta, zb = tb;
        if (o.Width > 0.0) { za = asinh((ta - o.Bottleneck) / o.Width); zb = asinh((tb - o.Bottleneck) / o.Width); }
        SharedCursor.Panels = max(1, (SharedRadialPlan.Steps + 7) / 8);
        SharedCursor.Za = za;
        SharedCursor.H = (zb - za) / float(SharedCursor.Panels);
        float middle = 0.5 * (ra + rb);
        SharedCursor.S = o.E * (middle * middle + o.a * o.a) - o.a * o.L >= 0.0 ? 1.0 : -1.0;
        SharedCursor.Rooted = false;
    } else {
        SharedCursor.Direction = ra != rb ? sign(rb - ra)
            : (SharedCursor.Stage == 1 && SharedRadialPlan.Turn ? -o.Side : o.Side);
        bool rooted = SharedCursor.Kind == 2 ? o.HasRoot && o.Side * o.Root > 95.0
                    : o.HasRoot && sign(ra + rb) == sign(o.Root) && abs(o.Root) > 0.5 * min(abs(ra), abs(rb));
        SharedCursor.Rooted = rooted;
        vec2 limits = rooted ? FarLegParameters(ra, rb, SharedCursor.Direction, o) : 1.0 / abs(vec2(ra, rb));
        SharedCursor.Za = limits.x;
        float finish = limits.y;
        SharedCursor.Panels = int(ceil((SharedCursor.Kind == 2 ? (rooted ? 4.0 : 8.0) : 2.0) * max(iQuality, 1.0)));
        SharedCursor.H = (finish - SharedCursor.Za) / float(SharedCursor.Panels);
        SharedCursor.S = 1.0;
    }
    SharedCursor.Ra = ra; SharedCursor.Rb = rb; SharedCursor.Index = 0;
    SharedCursor.Sum = vec2(0.0); SharedCursor.Compensation = vec2(0.0);
    SharedBeginPiece(ra, SharedCursor.Kind == 0 ? SharedCursor.S * SharedCursor.Direction : 1.0, o);
    return true;
}


// 重建当前径向面板的连续读出系数。
// 根据 SharedCursor 指定的区间计算 Gauss 积分，写入本步累计值和所需的插值系数。
void SharedCursorPanel() {
    NearRayOrbit o = SharedRadialPlan.Orbit;
    if (SharedCursor.Stage >= 2) o.EntryDistance = -1.0;
    int order = SharedCursor.Kind == 2 ? 4 : 8;
    const float nodes[8] = float[8](-0.9602898564975362, -0.7966664774136267,
        -0.5255324099163290, -0.1834346424956498, 0.1834346424956498, 0.5255324099163290,
        0.7966664774136267, 0.9602898564975362);
    const float weights[8] = float[8](0.1012285362903763, 0.2223810344533745,
        0.3137066458778873, 0.3626837833783620, 0.3626837833783620, 0.3137066458778873,
        0.2223810344533745, 0.1012285362903763);
    const vec4 nodes4 = vec4(-0.8611363115940526, -0.3399810435848563, 0.3399810435848563, 0.8611363115940526);
    const vec4 weights4 = vec4(0.3478548451374539, 0.6521451548625461, 0.6521451548625461, 0.3478548451374539);
    float middle = SharedCursor.Za + (float(SharedCursor.Index) + 0.5) * SharedCursor.H;
    float z0 = middle - 0.5 * SharedCursor.H, z1 = middle + 0.5 * SharedCursor.H;
    float r0 = SharedCursor.Kind == 0 ? SharedNearRadius(z0,o).x
        : SharedFarRadius(z0,SharedCursor.Rooted,sign(SharedCursor.Ra+SharedCursor.Rb),o,Observation.Boundary).x;
    float r1 = SharedCursor.Kind == 0 ? SharedNearRadius(z1,o).x
        : SharedFarRadius(z1,SharedCursor.Rooted,sign(SharedCursor.Ra+SharedCursor.Rb),o,Observation.Boundary).x;
    SharedCursor.Dense = SharedSampleDetails(r0, r1);
    SharedCursor.ReadR=r0; SharedCursor.PanelEndR=r1;
    if (SharedCursor.Dense) SharedQuadratureBegin(SharedCursor.Panel,order);
    vec2 extra = vec2(0.0);
    for (int j = 0; j < order; j++) {
        float node = order == 4 ? nodes4[j] : nodes[j];
        float weight = order == 4 ? weights4[j] : weights[j];
        float z = middle + 0.5 * SharedCursor.H * node;
        vec4 value;
        vec2 term;
        if (SharedCursor.Kind == 0) {
            value = SharedNearNode(z, SharedCursor.S, o);
            float t = o.Width > 0.0 ? o.Bottleneck + o.Width * sinh(z) : z;
            float jacobian = o.Width > 0.0 ? o.Width * cosh(z) : 1.0;
            term = weight * jacobian * NearRayIntegrand(t, SharedCursor.S, o) - SharedCursor.Compensation;
            precise vec2 next = SharedCursor.Sum + term;
            SharedCursor.Compensation = (next - SharedCursor.Sum) - term;
            SharedCursor.Sum = next;
        } else {
            value = SharedFarNode(z, SharedCursor.Rooted, sign(SharedCursor.Ra + SharedCursor.Rb), sign(SharedCursor.Rb - SharedCursor.Ra), o, Observation.Boundary);
            if (SharedCursor.Kind == 2) {
                float timeDensity;
                vec3 original = SeparatedTailValue(z, SharedCursor.Rooted, o, Observation.Boundary, timeDensity);
                term = vec2(weight * original.x, weight * value.y);
            } else term = weight * value.xy;
            SharedCursor.Sum += term;
        }
        if (SharedCursor.Dense) SharedQuadratureNode(SharedCursor.Panel,node,weight,value);
        extra += weight * value.zw;
    }
    SharedCursor.Total = vec4(SharedCursor.Sum, Observation.Prefix.zw + extra);
    if (SharedCursor.Dense) SharedCursor.Panel.C[0].xy = 0.5 * (SharedCursor.Sum - Observation.OriginalPrefix);
    SharedCursor.Middle = middle;
    SharedCursor.Sample = 0;
    SharedCursor.Samples = max(1,int(ceil(-0.5*abs(SharedCursor.H)
        *(SharedCursor.Total.x-Observation.Prefix.x)/Observation.Angular.H)));
    SharedCursor.PanelReady = true;
}


// 读出下一段供沿途绘制的端点。
// 推进 SharedCursor 和 Observation。取得光段时返回 true，并写入两端的 X、协变 P 及仿射参数差。
bool SharedCursorNext() {
    bool ready=false;
    while (!SharedCursor.Done && !ready) {
        if (SharedCursor.PendingPiece) { SharedCursorPiece(); SharedCursor.PendingPiece=false; }
        if (!SharedCursor.PanelReady) {
            if (!SharedCursor.LegReady && !SharedCursorPiece()) return false;
            SharedCursorPanel();
        }
        NearRayOrbit o = SharedRadialPlan.Orbit;
        if (SharedCursor.Stage >= 2) o.EntryDistance = -1.0;
        float factor = -0.5 * abs(SharedCursor.H);
        SharedCursor.Sample++;
        bool end = !SharedCursor.Dense || SharedCursor.Sample >= SharedCursor.Samples;
        float requestedR;
        bool requested = SharedCursor.Dense && SharedSampleRadius(SharedCursor.ReadR,SharedCursor.PanelEndR,requestedR);
        float x;
        if (requested) {
            end=requestedR==SharedCursor.PanelEndR;
            float z;
            if (SharedCursor.Kind==0) {
                float t=NearRayParameter(requestedR,o);
                z=o.Width>0.0 ? asinh((t-o.Bottleneck)/o.Width) : t;
            } else z=SharedCursor.Rooted ? FarRootParameter(abs(requestedR), o) : 1.0 / abs(requestedR);
            x=end ? 1.0 : clamp((z-SharedCursor.Middle)/(0.5*SharedCursor.H),-1.0,1.0);
            SharedCursor.ReadR=requestedR;
        } else x=end ? 1.0 : 2.0*float(SharedCursor.Sample)/float(SharedCursor.Samples)-1.0;

        //刚好走到这一步末尾时直接取整步的积分
        float derivative;
        vec4 value=end ? SharedCursor.Total : Observation.Prefix+SharedQuadratureRead(SharedCursor.Panel,x,derivative);
        float gamma=Observation.StartGamma+factor*value.x;
        float z=SharedCursor.Middle+0.5*SharedCursor.H*x;
        vec3 radial = SharedCursor.Kind == 0 ? SharedNearRadius(z, o)
                    : SharedFarRadius(z, SharedCursor.Rooted, sign(SharedCursor.Ra + SharedCursor.Rb), o, Observation.Boundary);
        float r = radial.x, v = -SharedCursor.Direction * radial.y;
        vec4 integral = factor * value;
        float chart = Observation.Last.Outgoing ? -1.0 : 1.0;
        float distance = 0.0;
        if (SharedCursor.Kind == 0 && o.HasRoot) {
            float t = o.Width > 0.0 ? o.Bottleneck + o.Width * sinh(z) : z;
            float sh = sinh(t);
            distance = o.Scale * sh * sh;
        }
        float phase = Observation.StartPhase + (SharedCursor.Kind == 0
                    ? SharedNearPhase(SharedCursor.Ra, r, integral.x, integral.y, SharedCursor.S, SharedCursor.Direction, distance, o) : integral.y);
        float dt = SharedCursor.Kind == 0 ? -chart * (r - SharedCursor.Ra)
                     : FarTimeOffset(SharedCursor.Ra, r, SharedCursor.Direction, o);
        float time = Observation.StartTime + integral.z + dt;
        if (SharedCursor.Kind == 0 && o.HasRoot && o.a != 0.0) time += (o.Root * o.Root + o.a * o.a)
            * SharedNearResidue(SharedCursor.Ra,distance,SharedCursor.S,o);
        bool finalPanel = end && SharedCursor.Index == SharedCursor.Panels - 1
                       && (abs(SharedCursor.Rb) == Observation.Boundary
                           || (SharedRadialPlan.FiniteEnd && SharedCursor.Rb==SharedRadialPlan.ExitR));

        SharedRaySample nextPoint;
        nextPoint.R=r; nextPoint.V=v;
        nextPoint.Gamma=finalPanel ? Observation.Angular.Gamma : gamma;
        nextPoint.Phase=phase; nextPoint.Time=time;
        nextPoint.Affine=Observation.StartAffine+integral.w-abs(r-SharedCursor.Ra)/abs(o.E);
        nextPoint.Outgoing=Observation.Last.Outgoing;

        if (SharedCursor.Dense) {
            float beforeAffine, afterAffine;
            bool beforeValid=true;
            if (SharedCacheValid && SharedCachedGamma==Observation.Last.Gamma && SharedCachedOutgoing==Observation.Last.Outgoing) {
                SharedX0=SharedX1; SharedP0=SharedP1; beforeAffine=SharedCachedAffine;//上一步的终点就是这一步的起点
            } else beforeValid=SharedReadSample(Observation.Last,o,SharedX0,SharedP0,beforeAffine);
            bool afterValid=SharedReadSample(nextPoint,o,SharedX1,SharedP1,afterAffine);
            ready=beforeValid && afterValid;
            SharedAffine=afterAffine-beforeAffine;
            SharedRadii=vec2(Observation.Last.R,r);
            SharedOutgoing=nextPoint.Outgoing;
            SharedCachedGamma=nextPoint.Gamma; SharedCachedOutgoing=nextPoint.Outgoing;
            SharedCachedAffine=afterAffine; SharedCacheValid=afterValid;
        }
        if (1.0-4.0*(o.a*o.a+o.Q2)>=0.0) {
            bool inside=r<KerrHorizonRadii(o.a,o.Q2).y;
            if (end && SharedCursor.Index==SharedCursor.Panels-1 && SharedCursor.Rb==o.Root
                && (o.HorizonOffset>=0.0 || (o.a==0.0 && o.Q2==0.0 && o.Root==0.0))) inside=true;
            if (inside && !Observation.Inside) Observation.Crossings++;
            Observation.Inside=inside;
        }

        Observation.Last=nextPoint;
        if (end) {
            Observation.Prefix = SharedCursor.Total;
            Observation.OriginalPrefix = SharedCursor.Sum;
            SharedCursor.Index++;
            SharedCursor.PanelReady = false;
            if (SharedCursor.Index == SharedCursor.Panels) {
                SharedCursor.LegReady = false;
                if (SharedCursor.Rb == SharedCursor.LegEnd) {
                    if (!SharedRadialPlan.Bounded) SharedCursor.Stage++;
                    else if (SharedCursor.Rb == o.Root) {
                        SharedRadialPlan.Direction = -SharedRadialPlan.Direction;
                        SharedCursor.Stage++;
                    }
                }
                else {
                    SharedCursor.LegStart = SharedCursor.Rb;
                    // 下一次仍在同一径向段，只越过 P=0 的解析分界。
                    SharedCursor.LegReady = true;
                    SharedCursor.PendingPiece = true;
                }
            }
        }
    }
    return ready;
}

float SharedExitPhase;

// 有限允许区间仅延后剔除；每半段仍使用单转向根的同一求积。




// 用最后的 Mino 时间和总拖拽角求光线的逸出端点。
// 输入空间侧 Side，更新 X.xyz，输出协变动量 P。
void SharedFinishEndpoint(inout vec4 X, out vec4 P, float Side) {
    NearRayOrbit o = SharedRadialPlan.Orbit;
    vec3 N, W;
    float polar;
    SharedAngularSample(Observation.Angular,Observation.Angular.Gamma,N,W,polar);
    float cs = cos(SharedExitPhase), sn = sin(SharedExitPhase);
    N = normalize(vec3(cs * N.x + sn * N.z, N.y, -sn * N.x + cs * N.z));
    W = vec3(cs * W.x + sn * W.z, W.y, -sn * W.x + cs * W.z);
    W -= dot(N,W)*N;
    float r = Side * Observation.Boundary;
    float p = o.E * (r*r+o.a*o.a)-o.a*o.L;
    float v = -Side * sqrt(p*p-(r*r+o.a*o.a)*o.K);
    float sigma = r*r+o.a*o.a*N.y*N.y;
    float radial = (r*v-o.a*o.a*N.y*W.y)/sigma;
    float radius = sqrt(r*r+o.a*o.a);
    X.xyz = vec3(radius,r,radius)*N;
    P = vec4((W+radial*N)/vec3(radius,r,radius),-o.E);
}

void RadiusFinishEndpoint(inout vec4 X, out vec4 P, float Side) {
    NearRayOrbit o = SharedRadialPlan.Orbit;
    vec3 N, W;
    float polar;
    if (RadiusQueriesReady && Observation.Angular.AE2 != 0.0) {
        //从最后一个采样点所在的大步走到出口
        while (Observation.Angular.Index < Observation.Angular.Count - 1) {
            Observation.Angular.N = Observation.Angular.NextN;
            Observation.Angular.W = Observation.Angular.NextW;
            Observation.Angular.Index++;
            SharedAngularStep(Observation.Angular.N, Observation.Angular.W, Observation.Angular.H,
                Observation.Angular.AE2, Observation.Angular.Norm, Observation.Angular.NextN, Observation.Angular.NextW);
        }
        N = Observation.Angular.NextN; W = Observation.Angular.NextW;
    } else SharedAngularSample(Observation.Angular,Observation.Angular.Gamma,N,W,polar);
    float cs = cos(SharedExitPhase), sn = sin(SharedExitPhase);
    N = normalize(vec3(cs * N.x + sn * N.z, N.y, -sn * N.x + cs * N.z));
    W = vec3(cs * W.x + sn * W.z, W.y, -sn * W.x + cs * W.z);
    W -= dot(N,W)*N;
    float r = Side * Observation.Boundary;
    float p = o.E * (r*r+o.a*o.a)-o.a*o.L;
    float v = -Side * sqrt(p*p-(r*r+o.a*o.a)*o.K);
    float sigma = r*r+o.a*o.a*N.y*N.y;
    float radial = (r*v-o.a*o.a*N.y*W.y)/sigma;
    float radius = sqrt(r*r+o.a*o.a);
    X.xyz = vec3(radius,r,radius)*N;
    P = vec4((W+radial*N)/vec3(radius,r,radius),-o.E);
}

// 视界连通的有限允许区间，在下一张同名区域入口结束。
// 夹层的两条径向支对应不同区域；换 KS 系不计作换区。
bool SharedRegionReturn(float r, float direction, vec2 bounds, float a, float Q2,
                        out float end, out float endDirection) {
    end = 0.0; endDirection = direction;
    if (iWhitehole != 1 || a * a + Q2 > 0.25) return false;
    vec2 horizons = KerrHorizonRadii(a, Q2);
    if (bounds.x > horizons.y || bounds.y < horizons.x) return false;
    if (r >= horizons.x) {
        end = horizons.x; endDirection = 1.0;
    } else if (r <= horizons.y) {
        end = horizons.y; endDirection = -1.0;
    } else {
        end = direction > 0.0 ? horizons.y : horizons.x;
    }
    return true;
}

int SharedRayRegion(float r, float velocity, vec2 horizons) {
    if (r >= horizons.x) return 1;
    if (r <= horizons.y) return 3;
    // velocity 沿光子四动量取正方向，与反向追迹的步进方向相反。
    // 视界间未来光线在 II 区向内，在 IV 区向外。
    return velocity < 0.0 ? 2 : 4;
}

// 为有限允许区间准备有序读出计划。
// 输入 o、r、方向、bounds、N、W、Carter，写入全局径向/球面计划及 SharedPlanReady。
void SharedBoundedBegin(NearRayOrbit o, float r, float direction, vec2 bounds, vec3 N, vec3 W, float Carter, bool hasTermination, float termination) {
    SharedRadialPlan.Orbit = o;
    if (MediaEnabled) StreamBounded = true;
    SharedRadialPlan.Bounded = true;
    SharedRadialPlan.StopTurns = 3;
    SharedRadialPlan.RegionReturn = SharedRegionReturn(r, direction, bounds, o.a, o.Q2,
        SharedRadialPlan.ReturnR, SharedRadialPlan.ReturnDirection);
    // 保持原求积节点和球面步长，消费端在回区后停止读取。
    SharedRadialPlan.FiniteEnd = false;
    SharedRadialPlan.Bounds = bounds;
    SharedRadialPlan.Direction = direction;
    SharedRadialPlan.CameraR = r;
    SharedRadialPlan.FarOnly = false;
    SharedRadialPlan.Steps = int(ceil(64.0 * max(iQuality, 1.0)));
    SharedRadialPlan.Steps += SharedRadialPlan.Steps % 2;
    float gamma = 0.0;
    int turns = 0, endHits = RadiusHitCapacity;
    for (int i = 0; i < 7 && turns < 3; i++) {
        float end;
        if (!SharedBoundedLeg(o, r, direction, bounds, end)) return;
        gamma += NearRaySegment(r, end, o, SharedRadialPlan.Steps).x;
        // r=0 等折返点未必有网格面，终止与回区仍须独立记录。
        bool terminalTurn = hasTermination && direction < 0.0 && end <= termination;
        bool returnedAtTurn = SharedRadialPlan.RegionReturn && o.a == 0.0 && o.Q2 == 0.0
            && end == SharedRadialPlan.ReturnR
            && -direction == SharedRadialPlan.ReturnDirection;
        if (end == o.Root && (terminalTurn || returnedAtTurn)) {
            SharedRadialPlan.StopTurns = min(SharedRadialPlan.StopTurns, turns + 1);
            endHits = min(endHits, RadiusHitCount);
        }
        r = end;
        if (r == o.Root) { turns++; direction = -direction; }
    }
    if (isnan(gamma) || isinf(gamma) || gamma >= 0.0) return;
    int count = max(40, int(ceil(32.0 * abs(gamma) * sqrt(dot(W, W) + o.a * o.a * o.E * o.E) * max(iQuality, 1.0))));
    if (count > 8192) return;
    Observation.Angular.N = N; Observation.Angular.W = W;
    Observation.Angular.H = gamma / float(count); Observation.Angular.Gamma = gamma;
    Observation.Angular.AE2 = o.a * o.a * o.E * o.E; Observation.Angular.Norm = Carter + o.L * o.L;
    Observation.Angular.Index = 0; Observation.Angular.Count = count; Observation.Angular.PolarIntegral = 0.0;
    SharedAngularStep(N, W, Observation.Angular.H, Observation.Angular.AE2, Observation.Angular.Norm, Observation.Angular.NextN, Observation.Angular.NextW);
    RadiusHitCount = min(RadiusHitCount, endHits);
    SharedPlanReady = true;
    RadiusQueriesReady = RadiusQueries;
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


// 全程分离求积：先径向总量，再按总 Mino 时长推进球面。
// 输入/更新 X、P、系方向和空间侧，输入度规/终止参数，输出穿越、转向次数及角向积分步数；
// 返回 1 逸出、2 终止，其余代码交给后备路径。
// SharedRequest 时同时准备沿途计划。
int SeparatedFullEndpoint(inout vec4 X, inout vec4 P, inout bool Outgoing, inout float Side,
                   float a, float Q2, float E, KerrGeometry geo, float Dr,
                   bool HasTermination, float Termination, float Boundary,
                   SeparatedRaySeed Seed, out int Crossings, out int Turns, out int AngularSteps) {
    SharedPlanReady = false;
    SharedRadialPlan.RegionReturn = false;
    RadiusQueriesReady = false;
    bool deferredTermination = false;
    Crossings = 0;
    Turns = 0;
    AngularSteps = 0;
    if (HasTermination && geo.r < Termination) return 2;
    if (geo.r == 0.0) return -1; // 盘上起步交给保留角向 N 的逐步分离积分，避开相位原函数中的 a/r。
    if (abs(geo.r) > 100.0 && Outgoing) {
        TransportChart(X, Side, P, CONST_M, a, Q2, true);
        Outgoing = false;
    }
    float r0 = SeparatedStartRadius(geo.r, a, Q2, Seed.Ready);
    float outerGap = Boundary - abs(r0);
    if (abs(outerGap) < 0.01 * Boundary)
    {
        outerGap = FarBoundaryGap(X.xyz, abs(r0), a, Boundary);
        if (outerGap <= 0.0 && CrossFlatCap(X, P, a, Boundary, outerGap))
        {
            SharedRequest = false;
            return 1;
        }
    }
    float radius = sqrt(r0 * r0 + a * a);
    vec3 N = vec3(X.x / radius, geo.mu, X.z / radius);
    // 提前终止判定和径向积分使用同一组相机初值。
    vec3 W = Seed.Ready ? Seed.W : P.xyz * vec3(radius, r0, radius);
    if (Seed.Ready) Dr = Seed.Dr;
    W -= dot(N, W) * N;
    vec3 J = cross(N, W);
    float Carter = dot(J.xz, J.xz) - a * a * E * E * N.y * N.y;
    NearRayOrbit o;
    o.a = a; o.Q2 = Q2; o.E = E; o.L = J.y;
    o.K = Carter + (J.y - a * E) * (J.y - a * E);
    o.B = 2.0 * a * E * (a * E - J.y) - o.K;
    o.C = -(a * a * Carter + Q2 * o.K);
    if (HasTermination && Termination >= 0.5 && r0 > Termination && r0 < 100.0
        && !SharedRequest && Dr > 0.0) {
        float sigma = r0 * r0 + a * a * N.y * N.y;
        o.HalfP = RadialHalfP(o, r0, sigma * Dr, dot(geo.l_up, P), Outgoing, Seed.Ready);
        if (ReachesTermination(r0, Termination, o, P)) return 2;
    }

    // 先统一高精度初始守恒量，再用同一径向势分类转向、逃逸与有限允许区间。
    vec3 accurate;
    InitializeSeparatedRay(X.xyz, P, a, Q2, Side, Outgoing, Seed, r0, N, W, accurate, Dr);
    J.y = accurate.x; Carter = accurate.y;
    if (SharedRequest) {
        Observation.Last.R=r0;
        Observation.Last.V=Dr*(r0*r0+a*a*N.y*N.y);
        Observation.Last.Gamma=0.0; Observation.Last.Phase=0.0;
        Observation.Last.Time=X.w; Observation.Last.Affine=0.0;
        Observation.Last.Outgoing=Outgoing;
        Observation.Crossings=0;
        Observation.Inside=r0<KerrHorizonRadii(a,Q2).y;
    }
    if (MediaEnabled)
        StreamReset(r0, a, Q2, HasTermination, Termination);
    if (RadiusQueries || MediaEnabled) {
        //相机在包围球外时，X.w里已经算了从相机到球面的光行时
        RadiusPrefix = vec3(0.0, 0.0, a == 0.0 && !MediaEnabled ? 0.0 : X.w);
        RadiusOutgoing = Outgoing;
    }
    o.L = accurate.x; o.K = accurate.z;
    o.B = 2.0 * a * E * (a * E - o.L) - o.K;
    o.C = -(a * a * Carter + Q2 * o.K);
    float sigma0 = r0 * r0 + a * a * N.y * N.y;
    o.HalfP = RadialHalfP(o, r0, sigma0 * Dr, dot(geo.l_up, P), Outgoing, Seed.Ready);
    float initialPotential = NearRayPotential(r0,o);
    float initialSlope = fma(4.0 * E * E * r0 * r0 + 2.0 * o.B,r0,o.K);
    float potentialScale = E * E * r0 * r0 * r0 * r0 + abs(o.B)*r0*r0 + abs(o.K*r0) + abs(o.C);
    RefineRadialBarrier = abs(initialPotential) < 8e-6 * potentialScale
        && abs(initialSlope) * max(abs(r0),1e-3) < 0.01 * potentialScale;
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
        float limit = simpleFar ? 100.0 : max(100.0, abs(r0) + 1.0);
        NearRayRootBounds(r0, o, limit, lower, upper);
    }
    o.FarExitDistance = -1.0;
    o.EntryR = r0;
    o.EntryDistance = -1.0;
    bool hasLower = lower > -1e20, hasUpper = upper < 1e20;
    if (hasLower && hasUpper) {
        // 初始标架和 quartic 的舍入可能把转向点上的相机放入禁区。
        float potential = NearRayPotential(r0, o);
        // 有限允许区间没有无穷远出口；纯光路不必绕行到转向计数上限。
        if (o.BoundedInterval || (lower < upper && NearRayPotential(0.5 * (lower + upper), o) > 0.0)) {
            if (SharedRequest && !SharedSampleDetails(lower,upper)) SharedRequest=false;
            if (SharedRequest) SharedBoundedBegin(o, r0, Dr > 0.0 ? -1.0 : 1.0, vec2(lower,upper), N, W, Carter, HasTermination, Termination);
            return 2;
        }
        float errorBound = 8.0e-6 * (E * E * r0 * r0 * r0 * r0
                         + abs(o.B) * r0 * r0 + abs(o.K * r0) + abs(o.C));
        if (abs(potential) <= errorBound) {
            float nearest = abs(r0 - lower) < abs(upper - r0) ? lower : upper;
            float derivative = (4.0 * E * E * nearest * nearest + 2.0 * o.B) * nearest + o.K;
            if (derivative > 0.0) { lower = nearest; hasUpper = false; }
            else { upper = nearest; hasLower = false; }
        } else return 0;
    }
    float direction = Dr > 0.0 ? -1.0 : 1.0;
    o.HasRoot = hasLower || hasUpper;
    o.Side = hasLower ? 1.0 : (hasUpper ? -1.0 : direction);
    o.Root = hasLower ? lower : upper;
    o.RootP = 0.0;
    o.RootDerivative = 0.0;
    o.HorizonOffset = -1.0;
    RefineNearTurningPoint(o);
    if (!simpleFar && o.HasRoot && abs(o.Root) > 100.0)
        RefineFarRoot(o, r0);
    // 擦过转向点时，由R=Σ²(ds/dλ)²还原ρ-ρt，再加上到外边界的半径差。
    if (simpleFar && o.HasRoot && abs(r0) >= 100.0 && abs(r0 - o.Root) < 0.1 * abs(r0))
    {
        float v = sigma0 * Dr;
        o.EntryDistance = v * v / FarRootQuotient(abs(r0), o, Boundary);
        o.FarExitDistance = outerGap + o.EntryDistance;
        o.Root = o.Side * (abs(r0) - o.EntryDistance);
    }
    else if (abs(r0) < 100.0 && o.HasRoot && abs(r0 - o.Root) < 0.001 * max(abs(r0), 1e-3)) {
        float velocity2 = sigma0 * sigma0 * Dr * Dr;
        float slope = o.Side * o.RootDerivative;
        float distance = velocity2 / slope;
        if (slope > 0.0 && distance < 0.002 * max(abs(r0), 1e-3)) {
            float b = 6.0 * E * E * o.Root * o.Root + o.B;
            float c = 4.0 * o.Side * E * E * o.Root;
            for (int i = 0; i < 3; i++) {
                float g = slope + distance * (b + distance * (c + E * E * distance));
                float dg = slope + distance * (2.0 * b + distance * (3.0 * c + 4.0 * E * E * distance));
                distance -= (distance * g - velocity2) / dg;
            }
            r0 = o.Root + o.Side * distance;
            o.EntryR = r0; o.EntryDistance = max(distance, 0.0);
        }
    }
    bool turn = o.HasRoot && direction != o.Side;
    bool FarOnly = abs(r0) >= 100.0 && sign(r0) == o.Side && (!turn || abs(o.Root) >= 100.0);
    if (FarOnly) RadiusQueries = false;
    vec2 entry = vec2(0.0);
    if (abs(r0) > 100.0 && !FarOnly) {
        entry = FarRaySegment(r0, sign(r0) * 100.0, -sign(r0), o, Boundary);
        r0 = sign(r0) * 100.0;
    }
    float exitR = o.Side * (FarOnly ? Boundary : 100.0);
    float minimumR = turn ? min(r0, min(o.Root, exitR)) : min(r0, exitR);
    float maximumR = turn ? max(r0, max(o.Root, exitR)) : max(r0, exitR);
    float readoutEnd = MediaEnabled && o.Side > 0.0 ? Boundary : maximumR;
    if (SharedRequest && !SharedSampleDetails(min(minimumR, o.EntryR), max(readoutEnd, o.EntryR))) {
        SharedRequest = false;
        MediaEnabled = false;
    }
    if (HasTermination && minimumR < Termination) {
        if (!SharedRequest) return 2;
        deferredTermination = true;
        turn=false; exitR=Termination;
    }
    if (o.HasRoot) {
        float derivative = o.RootDerivative;
        float curvature = abs(6.0 * E * E * o.Root * o.Root + o.B);
        o.Scale = o.Side * derivative / max(curvature, E * E);
        if (o.Scale <= 0.0) return -2;
        o.Width = 0.0;
        float discriminant = -2.0 * o.Root * o.Root - 3.0 * o.B / (E * E);
        if (discriminant > 0.0) {
            float x = (sqrt(discriminant) - 4.0 * o.Side * o.Root) / 3.0;
            if (x > 0.0) {
                float g = o.Side * derivative + x * (6.0 * E * E * o.Root * o.Root + o.B
                        + x * (4.0 * o.Side * E * E * o.Root + E * E * x));
                if (x > 0.001 * max(abs(o.Root),1e-3) && abs(g) < 8e-6 * (abs(derivative) + abs(x*o.B)))
                    g = NearRayPotential(o.Root+o.Side*x,o) / x;
                float second = 8.0 * o.Side * E * E * o.Root + 6.0 * E * E * x;
                if (g <= 0.0) return -2;
                o.Bottleneck = asinh(sqrt(x / o.Scale));
                o.Width = sqrt(2.0 * g / second) / (2.0 * sqrt(x * (x + o.Scale)));
            }
        }
    } else {
        o.Scale = sqrt(1.0 + abs(o.B / (E * E)));
        float r = o.Bottleneck;
        float second = 12.0 * E * E * r * r + 2.0 * o.B;
        o.Width = o.Width < 1e20 && o.Width > 0.0 && second > 0.0 ? sqrt(2.0 * o.Width / second) / (o.Scale + r * r / o.Scale) : 0.0;
        o.Bottleneck = atan(r / o.Scale);
    }

    // 求积细分由光路与 quality 决定；沿途物体是否开启不参与此选择。
    int Steps = int(ceil(64.0 * max(iQuality, 1.0)));
    if (o.HasRoot && abs(o.Root) > 16.0 && abs(a) < 0.05 * abs(o.Root)
        && abs(Q2) < 0.01 * o.Root * o.Root)
        Steps = int(ceil(16.0 * max(iQuality, 1.0)));
    Steps += Steps % 2;
    if (SharedRequest) {
        SharedRadialPlan.Bounded = false;
        SharedRadialPlan.FiniteEnd = deferredTermination;
        SharedRadialPlan.Orbit = o;
        SharedRadialPlan.CameraR = o.EntryR;
        SharedRadialPlan.NearStartR = r0;
        SharedRadialPlan.ExitR = exitR;
        SharedRadialPlan.FarOnly = FarOnly;
        SharedRadialPlan.Turn = turn;
        SharedRadialPlan.Steps = Steps;
    }

    // 径向总 Mino 时长决定随后球面积分的区间；拖拽相位独立在径向累计。
    vec2 integrals = FarOnly ? FarRaySegment(r0, turn ? o.Root : exitR, direction, o, Boundary)
        : NearRaySegment(r0, turn ? o.Root : exitR, o, Steps);
    o.EntryDistance = -1.0;
    if (turn) integrals += FarOnly ? FarRaySegment(o.Root, exitR, o.Side, o, Boundary) : NearRaySegment(o.Root, exitR, o, Steps);
    float gamma = integrals.x;
    float startChart = Outgoing ? -1.0 : 1.0;
    float radialP = E * (exitR * exitR + a * a) - a * J.y;
    float endChart = (radialP >= 0.0 ? 1.0 : -1.0) * o.Side;
    float phase;
    if (FarOnly) phase = integrals.y;
    else {
        phase = fma(-a * E, gamma, integrals.y);
        if (a != 0.0) {
            phase += a * (NearRayPrimitive(exitR, o) - startChart * NearRayPrimitive(r0, o))
                   + atan(a / exitR) - startChart * atan(a / r0);
            if ((exitR < 0.0) != (r0 < 0.0))
                phase += sign(a) * 3.141592653589793 * (exitR < 0.0 ? 1.0 : -startChart);
            if (startChart < 0.0)
                phase -= ChartOrigin(CONST_M, a, Q2).Phase;
        }
        vec3 tail = deferredTermination ? vec3(0.0) : SeparatedTail(o, Boundary);
        gamma += tail.x;
        phase += tail.y;
        if (endChart < 0.0) phase += tail.z;
        gamma += entry.x;
        phase += entry.y;
    }
    exitR = o.Side * Boundary;
    radialP = E * (exitR * exitR + a * a) - a * J.y;
    if (deferredTermination) phase=0.0;
    if (isnan(gamma) || isinf(gamma) || isnan(phase) || isinf(phase)) return -2;

    // 按总球面转角分配固定 RKN 步数，沿途读出重用该步序。
    int angularSteps = max(40, int(ceil(32.0 * abs(gamma) * sqrt(dot(W, W) + a * a * E * E) * max(iQuality, 1.0))));
    if (angularSteps > 8192) return -2;
    if (SharedRequest || a != 0.0) AngularSteps = angularSteps;
    if (SharedRequest) {
        SharedPlanReady = true;
        Observation.Angular.N = N; Observation.Angular.W = W;
        Observation.Angular.H = gamma / float(angularSteps); Observation.Angular.Gamma = gamma;
        Observation.Angular.AE2 = a * a * E * E; Observation.Angular.Norm = Carter + o.L * o.L;
        Observation.Angular.Index = 0; Observation.Angular.Count = angularSteps; Observation.Angular.PolarIntegral = 0.0;
        SharedAngularStep(N, W, Observation.Angular.H, Observation.Angular.AE2, Observation.Angular.Norm, Observation.Angular.NextN, Observation.Angular.NextW);
    }
    if (SharedRequest) {
        RadiusQueriesReady = RadiusQueries;
        SharedExitPhase = phase;
        Outgoing = false;
        Side = o.Side;
        if (1.0 - 4.0 * (a * a + Q2) >= 0.0) {
            float rm = KerrHorizonRadii(a, Q2).y;
            if (r0 > rm && (minimumR < rm || (turn && o.HorizonOffset >= 0.0)
                || (a == 0.0 && Q2 == 0.0 && turn && o.Root == 0.0))) Crossings = 1;
        }
        Turns = int(turn);
        return deferredTermination ? 2 : 1;
    }

    // 球对称时可解析旋转；自旋非零时才逐步积分球面运动。
    if (a == 0.0) {
        float speed = length(W);
        if (speed > 0.0) {
            float angle = speed * gamma;
            vec3 lastN = N;
            N = cos(angle) * N + sin(angle) / speed * W;
            W = -speed * sin(angle) * lastN + cos(angle) * W;
        }
    } else {
        float h = gamma / float(angularSteps);
        float aE2 = a * a * E * E;
        float angularNorm = Carter + o.L * o.L;
        for (int i = 0; i < angularSteps; i++) {
            vec3 NextN, NextW;
            SharedAngularStep(N, W, h, aE2, angularNorm, NextN, NextW);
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
    X.xyz = vec3(radius, exitR, radius) * N;
    P = vec4((W + radialPart * N) / vec3(radius, exitR, radius), -E);
    Outgoing = false;
    Side = o.Side;
    if (1.0 - 4.0 * (a * a + Q2) >= 0.0) {
        float rm = KerrHorizonRadii(a, Q2).y;
        if (r0 > rm && (minimumR < rm || (turn && o.HorizonOffset >= 0.0)
            || (a == 0.0 && Q2 == 0.0 && turn && o.Root == 0.0))) Crossings = 1;
    }
    Turns = int(turn);
    if (any(isnan(P)) || any(isinf(P))) return -2;
    return deferredTermination ? 2 : 1;
}



// 估计覆盖强场光子区域的径向尺度。
// 输入 a、Q²，返回含自旋及电荷幅度余量的正半径。
float NearRayBoundary(float a, float Q2) {
    // 取光子区域的保守外界并留余量；正负 r 共用，虚电荷也使边界向外扩展。
    return max(6.0, 3.0 + 2.0 * (abs(a) + sqrt(abs(Q2))));
}


// 分离变量逐步推进与捕获判定。
// 沿途状态保留角向向量；近区使用有符号 r 或转向坐标，远区使用 1/r。
struct NearVolumeState {
    OrbitStepState Ray;
    vec4 Constants; // E、L、K、Carter。
    NearRayOrbit Orbit;
    bool Outgoing;
    bool Singular;
    bool RegionReturn;
};


// 把后备积分状态转换成物理径向量。
// 输入 s、o，返回 (r,dr/dγ)；
// 支持 1/r、转向正则变量和直接 r 三种表示。
vec2 NearVolumeRadial(OrbitStepState s, NearRayOrbit o) {
    if (o.Compact) return vec2(1.0 / s.Radial.x, s.Radial.y / (s.Radial.x * s.Radial.x));
    if (!o.HasRoot) return s.Radial.xy;
    float u = s.Radial.x, x = u * u, rt = o.Root;
    float G = o.Side * o.RootDerivative + x * (6.0 * o.E * o.E * rt * rt + o.B
            + x * (4.0 * o.Side * o.E * o.E * rt + o.E * o.E * x));
    return vec2(rt + o.Side * x, o.Side * u * sqrt(max(G, 0.0)));
}


// 后备分离积分的径向势与加速度。
// 输入 r、c=(E,L,K,Carter)、a、Q²，返回 (R,R′/2)，含径向淡出导数。
vec2 NearVolumePotential(float r, vec4 c, float a, float Q2) {
    float aE = a * c.x;
    float B = 2.0 * aE * (aE - c.y) - c.z;
    vec2 fade = TransportFade(r);
    float mass = (r - Q2) * fade.x;
    float massDerivative = fade.x + (r - Q2) * fade.y;
    return vec2(fma(fma(c.x * c.x, r * r, B), r * r, -a * a * c.w + c.z * mass),
                (2.0 * c.x * c.x * r * r + B) * r + 0.5 * c.z * massDerivative);
}


// 后备路径的分离状态导数。
// 输入 s、守恒量 c、o、a、Q² 和 Chart，返回径向/时间/相位及 N/W 对 Mino 参数的导数。
OrbitStepState NearVolumeDerivative(OrbitStepState s, vec4 c, NearRayOrbit o, float a, float Q2, float Chart) {
    vec2 Radial = NearVolumeRadial(s, o);
    float r = Radial.x, v = Radial.y;
    float R2 = r * r + a * a;
    float x = o.Side * s.Radial.x * s.Radial.x;
    float p = o.HasRoot && !o.Compact ? o.RootP + c.x * x * (2.0 * o.Root + x) : fma(c.x, r * r, a * (a * c.x - c.y));
    float D = p - Chart * v;
    vec2 fade = TransportFade(r);
    float mass = (r - Q2) * fade.x;
    float Delta = R2 - mass;
    float F = abs(D) > abs(p + Chart * v) ? c.z / D : (p + Chart * v) / Delta;
    OrbitStepState k;
    k.Radial = vec4(v, NearVolumePotential(r, c, a, Q2).y,
        R2 * F + a * c.y - a * a * c.x * (1.0 - s.N.y * s.N.y),
        a == 0.0 ? 0.0 : a * (mass * F - a * c.y) / R2);
    if (o.Compact) {
        float q = s.Radial.x;
        float B = 2.0 * a * c.x * (a * c.x - c.y) - c.z;
        float massDerivative = fade.x + (r - Q2) * fade.y;
        k.Radial.xy = vec2(-s.Radial.y, -B * q + 2.0 * a * a * c.w * q * q * q
            + c.z * (0.5 * massDerivative * q * q - 2.0 * mass * q * q * q));
    } else if (o.HasRoot) {
        float u = s.Radial.x, x2 = u * u, rt = o.Root;
        float G = o.Side * o.RootDerivative + x2 * (6.0 * o.E * o.E * rt * rt + o.B
                + x2 * (4.0 * o.Side * o.E * o.E * rt + o.E * o.E * x2));
        k.Radial.xy = vec2(0.5 * sqrt(max(G, 0.0)), 0.0);
        if (a == 0.0 && Q2 == 0.0 && rt == 0.0 && r == 0.0) k.Radial.zw = vec2(0.0);
    }
    k.N = s.W;
    k.W = InnerAngularForce(s.N, s.W, a * a * c.x * c.x);
    return k;
}


// 把 KS 初值转为后备分离积分状态。
// 直接传入起点所在的空间侧 Side，盘上 r = 0 时不能从半径判断正反宇宙。
void BeginNearVolume(vec4 X, vec4 P, float E, float a, float Q2, float Boundary, bool Outgoing,
                     float Side, float principal, SeparatedRaySeed Seed, out NearVolumeState Stream) {
    float r, Dr;
    vec3 Constants;
    InitializeSeparatedRay(X.xyz, P, a, Q2, Side, Outgoing,
        Seed, r, Stream.Ray.N, Stream.Ray.W, Constants, Dr);
    vec3 J = vec3(0.0, Constants.x, 0.0);
    float Carter = Constants.y;
    Stream.Constants = vec4(E, Constants.x, Constants.z, Carter);
    float Sigma = r * r + a * a * Stream.Ray.N.y * Stream.Ray.N.y;
    Stream.Ray.Radial = vec4(r, Sigma * Dr, 0.0, 0.0);
    float InitialVelocity = Stream.Ray.Radial.y;
    NearRayOrbit o;
    o.Compact = false;
    o.a = a; o.Q2 = Q2; o.E = E; o.L = J.y;
    o.K = Stream.Constants.z;
    o.HalfP = RadialHalfP(o, r, InitialVelocity, principal, Outgoing, Seed.Ready);
    o.B = 2.0 * a * E * (a * E - J.y) - o.K;
    o.C = -a * a * Carter - Q2 * o.K;
    float Lower = -1e30, Upper = 1e30;
    NearRayRootBounds(r, o, Boundary, Lower, Upper);
    bool HasLower = Lower > -1e20, HasUpper = Upper < 1e20;
    if (HasLower && HasUpper && !o.BoundedInterval) {
        float potential = NearRayPotential(r, o);
        float errorBound = 8.0e-6 * (E * E * r * r * r * r
                         + abs(o.B) * r * r + abs(o.K * r) + abs(o.C));
        if (abs(potential) <= errorBound) {
            float nearest = abs(r - Lower) < abs(Upper - r) ? Lower : Upper;
            float derivative = (4.0 * E * E * nearest * nearest + 2.0 * o.B) * nearest + o.K;
            if (derivative > 0.0) { Lower = nearest; HasUpper = false; }
            else { Upper = nearest; HasLower = false; }
        }
    }
    float returnR, returnDirection;
    Stream.RegionReturn = HasLower && HasUpper && SharedRegionReturn(r, InitialVelocity > 0.0 ? -1.0 : 1.0,
        vec2(Lower, Upper), a, Q2, returnR, returnDirection);
    o.HasRoot = HasLower != HasUpper;
    o.Side = HasLower ? 1.0 : -1.0;
    o.Root = HasLower ? Lower : Upper;
    o.RootP = 0.0; o.RootDerivative = 0.0; o.HorizonOffset = -1.0;
    RefineNearTurningPoint(o);
    o.HasRoot = o.HasRoot && o.Side * o.RootDerivative > 0.0;
    Stream.Orbit = o;
    if (o.HasRoot) {
        float distance = max(0.0, o.Side * (r - o.Root));
        float slope = o.Side * o.RootDerivative;
        if (distance < 0.001 * max(abs(r), 1e-3)) {
            float velocity2 = Stream.Ray.Radial.y * Stream.Ray.Radial.y;
            distance = velocity2 / slope;
            float b = 6.0 * E * E * o.Root * o.Root + o.B;
            float c = 4.0 * o.Side * E * E * o.Root;
            for (int i = 0; i < 3; i++) {
                float g = slope + distance * (b + distance * (c + E * E * distance));
                float dg = slope + distance * (2.0 * b + distance * (3.0 * c + 4.0 * E * E * distance));
                distance -= (distance * g - velocity2) / dg;
            }
        }
        Stream.Ray.Radial.x = sign(Stream.Ray.Radial.y * o.Side) * sqrt(max(0.0, distance));
    }
    if (abs(r) > Boundary) {
        Stream.Orbit.Compact = true;
        Stream.Ray.Radial.xy = vec2(1.0 / r, InitialVelocity / (r * r));
    }
    Stream.Outgoing = Outgoing;
    Stream.Singular = false;
}


// 从后备积分坐标恢复物理 BL 半径。
// 输入径向状态 radial 和 o，按 1/r、转向变量或直接 r 的表示返回半径。
float TransportCoordinate(vec2 radial, NearRayOrbit o) {
    if (o.Compact) return 1.0 / radial.x;
    return o.HasRoot ? o.Root + o.Side * radial.x * radial.x : radial.x;
}


// 只取后备分离方程的径向四项导数。
// 输入径向状态、c、o、a、Q²、Chart，返回径向坐标/速度及时间/相位导数。
vec4 TransportRadialDerivative(vec2 radial, vec4 c, NearRayOrbit o, float a, float Q2, float Chart) {
    OrbitStepState s = OrbitStepState(vec4(radial, 0.0, 0.0), vec3(0.0), vec3(0.0));
    return NearVolumeDerivative(s, c, o, a, Q2, Chart).Radial;
}


// 后备路径的一步 Cash–Karp 5/4 分离积分。
// 输入 a/Q²、系方向、Tolerance，更新 X/P、Stream、Side、RayTangent 与下一步 NextStep，输出 AffineStep/finalGeo；
// 误差仅预测下一步，不拒步重算。
void StepNearVolume(inout vec4 X, inout vec4 P, float a, float Q2, bool Outgoing,
                    float Tolerance, inout float NextStep, inout NearVolumeState Stream,
                    inout float Side, inout vec4 RayTangent, out float AffineStep, out KerrGeometry finalGeo) {
    OrbitStepState s = Stream.Ray;
    vec4 c = Stream.Constants;
    NearRayOrbit o = Stream.Orbit;
    vec2 Radial = NearVolumeRadial(s, o);
    float r = Radial.x, Radius = sqrt(r * r + a * a);
    if (Outgoing != Stream.Outgoing) {
        float Sin2 = dot(s.N.xz, s.N.xz);
        if (Sin2 > 1e-12) {
            vec2 Rotation = normalize(vec2(dot(s.N.xz, X.xz), s.N.z * X.x - s.N.x * X.z));
            s.N = vec3(Rotation.x * s.N.x + Rotation.y * s.N.z, s.N.y, -Rotation.y * s.N.x + Rotation.x * s.N.z);
            s.W = vec3(Rotation.x * s.W.x + Rotation.y * s.W.z, s.W.y, -Rotation.y * s.W.x + Rotation.x * s.W.z);
        } else {
            s.W = P.xyz * vec3(Radius, r, Radius);
            s.W -= dot(s.N, s.W) * s.N;
        }
    }
    s.Radial.zw = vec2(0.0);
    float Chart = Outgoing ? -1.0 : 1.0;
    vec4 r1 = TransportRadialDerivative(s.Radial.xy, c, o, a, Q2, Chart);
    float Sigma = r * r + a * a * s.N.y * s.N.y;
    float h = NextStep / Sigma;
    if (o.Compact) {
        float B = 2.0 * a * c.x * (a * c.x - c.y) - c.z;
        h = min(h, 0.25 / sqrt(max(abs(B), c.x * c.x)));
        if (s.Radial.x * s.Radial.y < 0.0)
            h = min(h, 0.8 * abs(s.Radial.x / s.Radial.y));
    } else h = min(h, o.HasRoot ? 0.1 * max(abs(s.Radial.x), 0.05) / max(r1.x, 1e-20)
                        : 0.1 * sqrt(Sigma) / max(abs(Radial.y), 1e-20));
    float RadialP = fma(c.x, r * r, a * (a * c.x - c.y));
    float Denom = RadialP - Chart * Radial.y;
    float Rate = 2.0 * c.x * r * Radial.y - Chart * NearVolumePotential(r, c, a, Q2).y;
    if (!o.Compact && Denom != 0.0 && !(o.HasRoot && a == 0.0 && Q2 == 0.0 && o.Root == 0.0))
        h = min(h, 0.2 * abs(Denom) / max(abs(Rate), 1e-20));
    h = -h;
    // 径向与角向独立推进；时间和仿射长度中的极向项最后合并。
    float RadialIntegral = (37.0 / 378.0) * r * r;
    vec2 sr2 = s.Radial.xy + h * ((1.0 / 5.0) * r1.xy);
    vec4 r2 = TransportRadialDerivative(sr2, c, o, a, Q2, Chart);
    vec2 sr3 = s.Radial.xy + h * ((3.0 / 40.0) * r1.xy + (9.0 / 40.0) * r2.xy);
    vec4 r3 = TransportRadialDerivative(sr3, c, o, a, Q2, Chart);
    float coordinate3 = TransportCoordinate(sr3, o);
    RadialIntegral += (250.0 / 621.0) * coordinate3 * coordinate3;
    vec2 sr4 = s.Radial.xy + h * ((3.0 / 10.0) * r1.xy + (-9.0 / 10.0) * r2.xy + (6.0 / 5.0) * r3.xy);
    vec4 r4 = TransportRadialDerivative(sr4, c, o, a, Q2, Chart);
    float coordinate4 = TransportCoordinate(sr4, o);
    RadialIntegral += (125.0 / 594.0) * coordinate4 * coordinate4;
    vec2 sr5 = s.Radial.xy + h * ((-11.0 / 54.0) * r1.xy + (5.0 / 2.0) * r2.xy + (-70.0 / 27.0) * r3.xy + (35.0 / 27.0) * r4.xy);
    vec4 r5 = TransportRadialDerivative(sr5, c, o, a, Q2, Chart);
    vec2 sr6 = s.Radial.xy + h * ((1631.0 / 55296.0) * r1.xy + (175.0 / 512.0) * r2.xy + (575.0 / 13824.0) * r3.xy + (44275.0 / 110592.0) * r4.xy + (253.0 / 4096.0) * r5.xy);
    vec4 r6 = TransportRadialDerivative(sr6, c, o, a, Q2, Chart);
    float coordinate6 = TransportCoordinate(sr6, o);
    RadialIntegral += (512.0 / 1771.0) * coordinate6 * coordinate6;
    OrbitStepState end;
    end.Radial = s.Radial + h * ((37.0 / 378.0) * r1 + (250.0 / 621.0) * r3 + (125.0 / 594.0) * r4 + (512.0 / 1771.0) * r6);
    vec4 ErrorR = h * ((-277.0 / 64512.0) * r1 + (6925.0 / 370944.0) * r3 + (-6925.0 / 202752.0) * r4 + (-277.0 / 14336.0) * r5 + (277.0 / 7084.0) * r6);

    // 径向阶段结束后推进球面，缩短两组 Cash–Karp 中间量同时存活的范围。
    float aE2 = a * a * c.x * c.x;
    vec3 n1 = s.W, w1 = InnerAngularForce(s.N, s.W, aE2);
    float PolarIntegral = (37.0 / 378.0) * s.N.y * s.N.y;
    float PolarError = (-277.0 / 64512.0) * s.N.y * s.N.y;
    vec3 sn2 = s.N + h * ((1.0 / 5.0) * n1);
    vec3 n2 = s.W + h * ((1.0 / 5.0) * w1);
    vec3 w2 = InnerAngularForce(sn2, n2, aE2);
    vec3 sn3 = s.N + h * ((3.0 / 40.0) * n1 + (9.0 / 40.0) * n2);
    vec3 n3 = s.W + h * ((3.0 / 40.0) * w1 + (9.0 / 40.0) * w2);
    vec3 w3 = InnerAngularForce(sn3, n3, aE2);
    PolarIntegral += (250.0 / 621.0) * sn3.y * sn3.y;
    PolarError += (6925.0 / 370944.0) * sn3.y * sn3.y;
    vec3 sn4 = s.N + h * ((3.0 / 10.0) * n1 + (-9.0 / 10.0) * n2 + (6.0 / 5.0) * n3);
    vec3 n4 = s.W + h * ((3.0 / 10.0) * w1 + (-9.0 / 10.0) * w2 + (6.0 / 5.0) * w3);
    vec3 w4 = InnerAngularForce(sn4, n4, aE2);
    PolarIntegral += (125.0 / 594.0) * sn4.y * sn4.y;
    PolarError += (-6925.0 / 202752.0) * sn4.y * sn4.y;
    vec3 sn5 = s.N + h * ((-11.0 / 54.0) * n1 + (5.0 / 2.0) * n2 + (-70.0 / 27.0) * n3 + (35.0 / 27.0) * n4);
    vec3 n5 = s.W + h * ((-11.0 / 54.0) * w1 + (5.0 / 2.0) * w2 + (-70.0 / 27.0) * w3 + (35.0 / 27.0) * w4);
    vec3 w5 = InnerAngularForce(sn5, n5, aE2);
    PolarError += (-277.0 / 14336.0) * sn5.y * sn5.y;
    vec3 sn6 = s.N + h * ((1631.0 / 55296.0) * n1 + (175.0 / 512.0) * n2 + (575.0 / 13824.0) * n3 + (44275.0 / 110592.0) * n4 + (253.0 / 4096.0) * n5);
    vec3 n6 = s.W + h * ((1631.0 / 55296.0) * w1 + (175.0 / 512.0) * w2 + (575.0 / 13824.0) * w3 + (44275.0 / 110592.0) * w4 + (253.0 / 4096.0) * w5);
    vec3 w6 = InnerAngularForce(sn6, n6, aE2);
    PolarIntegral += (512.0 / 1771.0) * sn6.y * sn6.y;
    PolarError += (277.0 / 7084.0) * sn6.y * sn6.y;
    end.N = s.N + h * ((37.0 / 378.0) * n1 + (250.0 / 621.0) * n3 + (125.0 / 594.0) * n4 + (512.0 / 1771.0) * n6);
    end.W = s.W + h * ((37.0 / 378.0) * w1 + (250.0 / 621.0) * w3 + (125.0 / 594.0) * w4 + (512.0 / 1771.0) * w6);
    vec3 ErrorN = h * ((-277.0 / 64512.0) * n1 + (6925.0 / 370944.0) * n3 + (-6925.0 / 202752.0) * n4 + (-277.0 / 14336.0) * n5 + (277.0 / 7084.0) * n6);
    vec3 ErrorW = h * ((-277.0 / 64512.0) * w1 + (6925.0 / 370944.0) * w3 + (-6925.0 / 202752.0) * w4 + (-277.0 / 14336.0) * w5 + (277.0 / 7084.0) * w6);

    // dt 的极向项与 dλ=Σdγ 使用同一组极向采样累计。
    end.Radial.z += h * a * a * c.x * PolarIntegral;
    ErrorR.z += h * a * a * c.x * PolarError;
    AffineStep = h * (RadialIntegral + a * a * PolarIntegral);
    ErrorR = abs(ErrorR);
    float Scale = o.Compact ? max(abs(s.Radial.x), 1e-8) : o.HasRoot ? max(abs(s.Radial.x), sqrt(max(abs(o.Root), 1e-4))) : max(sqrt(Sigma), 1e-10);
    float MomentumScale = max(sqrt(max(c.z, 0.0)), abs(c.x));
    float Error = max(max(ErrorR.x / Scale, ErrorR.y / max(MomentumScale, 1e-20)), max(ErrorR.z / max(abs(r), 1.0), ErrorR.w));
    Error = max(Error, max(length(ErrorN), length(ErrorW) / max(MomentumScale, 1e-20)));
    // 约束法向投影保持转向连续，不增加径向方向标记。
    if (o.Compact) {
        float q = end.Radial.x, v = end.Radial.y;
        float rEnd = 1.0 / q;
        float B = 2.0 * a * c.x * (a * c.x - c.y) - c.z;
        float mass = (rEnd - Q2) * TransportFade(rEnd).x;
        float potential = c.x * c.x + q * q * (B + q * q * (-a * a * c.w + c.z * mass));
        float force = TransportRadialDerivative(end.Radial.xy, c, o, a, Q2, Chart).y, scale = max(abs(B), c.x * c.x);
        float norm = force * force + scale * v * v;
        if (norm > 0.0) end.Radial.xy -= ((v * v - potential) / (2.0 * norm)) * vec2(force, scale * v);
    } else if (!o.HasRoot) {
        vec2 potential = NearVolumePotential(end.Radial.x, c, a, Q2);
        float v = end.Radial.y;
        float norm = potential.y * potential.y + c.z * v * v;
        if (norm > 0.0) end.Radial.xy += ((v * v - potential.x) / (2.0 * norm)) * vec2(potential.y, -c.z * v);
    }

    // 合成当前步的径向拖拽旋转，并把 W 投回 N 的切平面。
    vec2 sc = abs(end.Radial.w) <= 1.5707963 ? TransportRadialSinCos(end.Radial.w)
        : vec2(sin(end.Radial.w), cos(end.Radial.w));
    float cs = sc.y, sn = sc.x;
    end.N = normalize(vec3(cs * end.N.x + sn * end.N.z, end.N.y, -sn * end.N.x + cs * end.N.z));
    end.W = vec3(cs * end.W.x + sn * end.W.z, end.W.y, -sn * end.W.x + cs * end.W.z);
    end.W -= dot(end.N, end.W) * end.N;
    Radial = NearVolumeRadial(end, o);
    r = Radial.x;
    Radius = sqrt(r * r + a * a);
    Sigma = r * r + a * a * end.N.y * end.N.y;
    Stream.Singular = Sigma == 0.0 || (a != 0.0 && s.N.y == 0.0 && end.N.y == 0.0
        && NearVolumeRadial(s, o).x * r < 0.0);
    if (Stream.Singular) return;
    OrbitStepState Tangent = NearVolumeDerivative(end, c, o, a, Q2, Chart);
    vec3 NPrime = end.W + Tangent.Radial.w * vec3(end.N.z, 0.0, -end.N.x);
    vec4 Velocity = vec4(vec3(Radius, r, Radius) * NPrime
        + vec3(r / Radius, 1.0, r / Radius) * Radial.y * end.N, (Tangent.Radial.z - Chart * Radial.y)) / Sigma;
    X = vec4(vec3(Radius, r, Radius) * end.N, X.w + end.Radial.z - Chart * (r - NearVolumeRadial(s, o).x));
    Side = r == 0.0 ? sign(end.N.y) : sign(r);
    TransportGeometry(end.N, r, a, Q2, Outgoing, finalGeo);
    Stream.Singular = a != 0.0 && end.N.y == 0.0 && finalGeo.r == 0.0;
    if (Stream.Singular) return;
    P = LowerIndex(Velocity, finalGeo);
    P.w = -c.x;
    RayTangent = Velocity;
    bool Compact = abs(r) > NearRayBoundary(a, Q2);
    if (Compact != o.Compact) {
        if (Compact) end.Radial.xy = vec2(1.0 / r, Radial.y / (r * r));
        else end.Radial.xy = o.HasRoot
            ? vec2(sign(Radial.y * o.Side) * sqrt(max(0.0, o.Side * (r - o.Root))), 0.0)
            : Radial;
        o.Compact = Compact;
    }
    Stream.Orbit = o;
    Stream.Ray = end;
    Stream.Outgoing = Outgoing;

    // 5/4 嵌入差按 h⁵ 缩放，只预测下一步；本步始终接受。
    NextStep = abs(h) * Sigma * clamp(0.9 * pow(Tolerance / max(Error, 1e-20), 0.2), 0.2, 2.0);
}

// 当前径向允许区间连到外视界，且追踪方向不能通向外部无穷远时才剔除。

// 用守恒量和径向势判断外部光的捕获充分条件。
// 输入 X/P、E、a、Q²、Horizon 和系方向，返回能否提前终止；
// 沿途内容的取消/延后剔除由调用方处理。
bool IsCapturedByHorizon(vec4 X, vec4 P, float E, float a, float Q2,
                         float Horizon, bool Outgoing, SeparatedRaySeed Seed) {
    if (abs(E) < 1e-8) return false;
    KerrGeometry Geometry;
    ComputeGeometryScalars(X.xyz, a, Q2, 1.0, 1.0, Outgoing, Geometry);
    float r = SeparatedStartRadius(Geometry.r, a, Q2, Seed.Ready);
    if (abs(r) > 100.0) return false;
    ComputeRadialGradient(X.xyz, Geometry);
    if (r <= Horizon) return false;
    float Radius = sqrt(r * r + a * a);
    vec3 N = vec3(X.x / Radius, Geometry.mu, X.z / Radius);
    vec3 W = Seed.Ready ? Seed.W : P.xyz * vec3(Radius, r, Radius);
    W -= dot(N, W) * N;
    vec3 J = cross(N, W);
    float Carter = dot(J.xz, J.xz) - a * a * E * E * N.y * N.y;
    NearRayOrbit Orbit;
    Orbit.a = a; Orbit.Q2 = Q2; Orbit.E = E; Orbit.L = J.y;
    Orbit.K = Carter + (J.y - a * E) * (J.y - a * E);
    Orbit.B = 2.0 * a * E * (a * E - J.y) - Orbit.K;
    Orbit.C = -a * a * Carter - Q2 * Orbit.K;
    float Lower, Upper;
    float sigma = r * r + a * a * N.y * N.y;
    float Dr = Seed.Ready ? Seed.Dr : dot(Geometry.grad_r, RaiseIndex(P, Geometry).xyz);
    Orbit.HalfP = RadialHalfP(Orbit, r, sigma * Dr, dot(Geometry.l_up, P), Outgoing, Seed.Ready);
    NearRayRootBounds(r, Orbit, max(r + 1.0, NearRayBoundary(a, Q2)), Lower, Upper);
    float Scale = E * E * pow(max(abs(Orbit.Bottleneck), 1.0), 4.0) + abs(Orbit.C) + Orbit.K;
    if (Orbit.Bottleneck > Horizon && abs(Orbit.Width) < 1e-6 * Scale) return false;
    return Lower < Horizon && (Dr > 0.0 || Upper < 1e20);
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

// 热扰动使用的连续噪声。
// 输入三维 p，返回映射到 [0,1] 的格点插值噪声。
float HazeNoise01(vec3 p) {
    return PerlinNoise(p) * 0.5 + 0.5;
}

// 基础 3D 噪声采样

// 热扰动的两尺度三维噪声。
// 输入 p，返回旋转坐标后两层噪声的加权和。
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

// 盘周热扰动的空间包络。
// 输入位置 pos_Rg、盘内外径、厚度和坡度，返回位置权重。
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

// 喷流热扰动的空间包络。
// 输入 pos_Rg 和内外尺度，返回位置权重。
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

// 判断热扰动采样是否可能有效。
// 输入 pos、探测距离 probeDist 与 OuterRadius，返回是否进入包围体。
bool IsInHazeBoundingVolume(vec3 pos, float probeDist, float OuterRadius) {
    float maxR = OuterRadius * 1.2;
    float maxY = maxR; 
    float r = length(pos);
    if (r > maxR + probeDist) return false;
    return true;
}

// 计算热浪偏移力

// 估计盘和喷流密度扰动的折射偏转。
// 输入位置、时间、KN 参数、盘形状和扰动强度，返回三维扰动力；
// 属于渲染模型而非真空测地线方程。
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

//盘和喷流的子采样，先连直线，再按两端的切向把它弯回来
//两头的r差得多时，三次插值很难插好1/r和1/r²，所以修正项还要除以(1+u*Δr/r0)²
struct StreamCurveState
{
    vec4 Left;
    vec4 Right;
    float RelativeRadius;
    float InverseStep;
    float AxialExtent;
    float PlanarExtent;
};
StreamCurveState streamCurve;

vec4 StreamMaterialPoint(vec4 linear, float u)
{
    if (!MediaEnabled) return linear;
    float denominator = 1.0 + streamCurve.RelativeRadius * u;
    float weight = u * (1.0 - u) / (denominator * denominator);
    return linear + weight * mix(streamCurve.Left, streamCurve.Right, u);
}

//对上面的插值曲线求导，得到光线在采样点的切向
vec4 StreamMaterialCovector(vec4 X, vec4 chord, float u, float pt, float r, float a, float q2, bool outgoing)
{
    float inv = 1.0 / (1.0 + u * streamCurve.RelativeRadius);
    float drift = 1.0 - u * (2.0 + streamCurve.RelativeRadius);//令D=1+u*Δr/r0，则(u*(1-u)/D²)′=drift/D³
    vec4 c = mix(streamCurve.Left, streamCurve.Right, u);
    vec4 dc = streamCurve.Right - streamCurve.Left;
    vec4 d = chord + inv * inv * (drift * inv * c + u * (1.0 - u) * dc);

    KerrGeometry geometry;
    vec2 fade = TransportFade(r);
    d.xyz = RadialFrameVector(d.xyz, X.xyz, a * a, r, fade.y);
    ComputeGeometryScalars(X.xyz, a, q2, fade.x, 1.0, outgoing, geometry);
    return vec4(LowerIndex(d * streamCurve.InverseStep, geometry).xyz, pt);//降指标，p_t直接用守恒量-E
}

//吸积盘和喷流的子采样步长
float MediaCellLength(vec3 x, float outer)
{
    float r2 = dot(x, x);
    if (r2 >= 1.0 && r2 <= 144.0)
        return 0.15;
    float r = sqrt(r2);
    if (r < 1.0)
        return max(0.01, 0.15 * r);
    float boundary = max(12.0, outer);
    if (r >= 2.0 * boundary)
        return r * (0.15 + 0.25 * min(0.5 * (0.5 * r / boundary - 1.0), 1.0));
    float ramp = 1.0 + 0.25 * (r - 12.0);
    if (r < boundary)
        return 0.15 * ramp;
    return 0.15 * ((ramp * (2.0 * boundary - r) + r * (r - boundary)) / boundary);
}

//前面已经挡掉99%以上，后面就可以采稀一点了
float LegacyTailStepRatio(float transmission)
{
    if (!MediaEnabled || transmission >= 0.01)
        return 1.0;
    float depth = -log(max(transmission, 1e-38));
    return mix(1.0, 16.0, smoothstep(4.605170186, 9.210340372, depth));
}

vec4 LegacyTailTransfer(vec4 sampleColor, float baseStep, float ratio, out float survival)
{
    vec4 base = sampleColor * baseStep;
    float opacity = max(base.a, 0.0);
    //alpha超过0.5以后，用-log(1-alpha)在0.5处的切线算光学深度
    float depth = opacity < 0.5 ? -log(1.0 - opacity)
        : 0.69314718056 + 2.0 * (opacity - 0.5);
    survival = exp(-depth * ratio);
    float cellAbsorption = 1.0 - exp(-depth);
    float integral = cellAbsorption > 1e-5 ? (1.0 - survival) / cellAbsorption : ratio;//把这几小步的发光量按透射率等比求和
    return vec4(base.rgb * integral, 1.0 - survival);
}

//密度波悬臂用一层噪声，厚度扰动和螺线内流云用两层
//起始层数有小数时，头尾两层各取一部分
float OneOctaveNoise(vec3 position, float start, float end, float contrast)
{
    float lo = floor(start);
    float hi = ceil(end) - 1.0;
    float a = PerlinNoise(pow(3.0, lo) * position);
    float b = PerlinNoise(pow(3.0, hi) * position);
    float first = 1.0 + 0.1 * a * (lo + 1.0 - start);
    float last = 1.0 + 0.1 * b * (hi > lo ? (end - hi) : 0.0);
    float value = 10.0 * first;
    return log(1.0 + pow(0.1 * (value * last), contrast));
}

float TwoOctaveNoise(vec3 position, float start, float end, float contrast)
{
    float lo = floor(start);
    float hi = ceil(end) - 1.0;
    float a = PerlinNoise(pow(3.0, lo) * position);
    float b = PerlinNoise(pow(3.0, hi) * position);
    float first = 1.0 + 0.1 * a * (lo + 1.0 - start);
    float last = 1.0 + 0.1 * b * (hi > lo ? (end - hi) : 0.0);
    float value = 10.0 * first;
    if (lo + 1.0 < hi)
        value *= 1.0 + 0.1 * PerlinNoise(pow(3.0, lo + 1.0) * position);
    return log(1.0 + pow(0.1 * (value * last), contrast));
}

// 沿光路段累计有噪声的吸积盘辐射与吸收。
// 输入已有辐亮度和透射率、两端 X/P、观者能量、盘形状/温度/颜色参数、a/Q²/系方向及相机偏振常数；
// 返回辐亮度和剩余透射率，并更新采样相位和 StokesQU。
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

    //用直线剔除的时候要给光线弯曲留余地
    float MaxDiskHalfHeight = Thin + max(0.0, Hopper * OuterRadius) + 2.0 + streamCurve.AxialExtent;
    if (LastRayPos.y > MaxDiskHalfHeight && RayPos.y > MaxDiskHalfHeight) return BaseColor;//从盘面上下掠过
    if (LastRayPos.y < -MaxDiskHalfHeight && RayPos.y < -MaxDiskHalfHeight) return BaseColor;

    float R_Start = KerrSchildRadius(LastRayPos.xyz, PhysicalSpinA, 1.0);
    float R_End = KerrSchildRadius(RayPos.xyz, PhysicalSpinA, 1.0);
    if (max(R_Start, R_End) < InterRadius * 0.9) return BaseColor;
    vec2 P0 = LastRayPos.xz;
    vec2 P1 = RayPos.xz;
    vec2 V  = P1 - P0;
    float LenSq = dot(V, V);
    float t_closest = (LenSq > 1e-8) ? clamp(-dot(P0, V) / LenSq, 0.0, 1.0) : 0.0;
    vec2 ClosestPoint = P0 + V * t_closest;
    float outerLimit = OuterRadius * 1.1 + streamCurve.PlanarExtent;
    if (dot(ClosestPoint, ClosestPoint) > outerLimit * outerLimit) return BaseColor;

    vec3 StartPos = LastRayPos.xyz;
    vec3 EndPos   = RayPos.xyz;
    vec3 ChordDelta = EndPos - StartPos;

    //用大步中点的度规估算固有长度
    vec3 MidPos = 0.5 * (StartPos + EndPos);
    KerrGeometry geo_mid;
    ComputeGeometryScalars(MidPos, PhysicalSpinA, PhysicalQ2, 1.0, 1.0, isoutgoing, geo_mid);
    float l_dot_dx = dot(geo_mid.l_down.xyz, ChordDelta);
    // dl = sqrt( |dx|^2 + f * (l . dx)^2 )
    float proper_dist = sqrt(max(1e-9, dot(ChordDelta, ChordDelta) + geo_mid.f * l_dot_dx * l_dot_dx));

    float StartTimeLag = LastRayPos.w;
    float EndTimeLag   = RayPos.w;

    float TotalDist = proper_dist;
    float TraveledDist = 0.0;
    vec2 occupied = vec2(0.0, TotalDist);
    //1到12Rs之间步长是定的，盘外可以一口气跳过好几步
    if (MediaEnabled && dot(ClosestPoint, ClosestPoint) >= 1.0
        && max(dot(StartPos, StartPos), dot(EndPos, EndPos)) <= 144.0)
    {
        float rho = Hopper >= 0.0 ? sqrt(max(dot(P0,P0), dot(P1,P1))) : length(ClosestPoint);
        float height = max(1e-6, Thin + max(0.0, (rho - 3.0) * Hopper))
                     + streamCurve.AxialExtent + abs(Hopper) * streamCurve.PlanarExtent;
        if (ChordDelta.y != 0.0)
        {
            vec2 cut = (vec2(-height, height) - StartPos.y) / ChordDelta.y;
            occupied = clamp(vec2(min(cut.x,cut.y),max(cut.x,cut.y)),0.0,1.0) * TotalDist;
        }
        else if (abs(StartPos.y) > height) occupied = vec2(TotalDist);
    }

    //估算盘面最高能到哪，令u=EffectiveRadius，b=min(10,width)，则r-r_in=b*u+(width-b)*u²
    //u*Shape和u²*Shape的最大值往上取到0.475和0.291，二者相差0.184
    float width = max(1e-6, OuterRadius - InterRadius);
    float baseHeight = max(0.0, Thin) + max(max(0.0, -3.0 * Hopper),
        Hopper * (InterRadius + abs(PhysicalSpinA) - 3.0));
    float rise = 0.291 * width + 0.184 * min(10.0, width);
    float maxHeight = max(1e-6, baseHeight + max(0.0, Hopper) * rise);
    float roof = (maxHeight + streamCurve.AxialExtent) * 1.0001;

    int SafetyLoopCount = 0;
    const int MaxLoops = 114514;

    while (TraveledDist < TotalDist && SafetyLoopCount < MaxLoops)
    {
        if (CurrentResult.Transmission <= 0.0) break;
        SafetyLoopCount++;

        vec3 CurrentPos = mix(StartPos, EndPos, clamp(TraveledDist / max(1e-9, TotalDist), 0.0, 1.0));
        float StepSize = MediaCellLength(CurrentPos, OuterRadius);
        float BaseStepSize = StepSize;
        float TailStepRatio = LegacyTailStepRatio(CurrentResult.Transmission);
        StepSize *= TailStepRatio;

        float DistToNextSample = RayMarchPhase * StepSize;
        float NextTarget = min(TotalDist, TraveledDist + DistToNextSample);
        float emptyEnd = TraveledDist < occupied.x ? occupied.x
            : TraveledDist >= occupied.y ? TotalDist : TraveledDist;
        if (NextTarget + StepSize < emptyEnd)
        {
            //按整步跳，进盘时子采样的位置才对得上
            float cells = ceil((emptyEnd - NextTarget) / StepSize) - 1.0;
            TraveledDist = NextTarget + cells * StepSize;
            RayMarchPhase = 1.0;
            continue;
        }

        bool shouldSample = NextTarget < TotalDist;
        vec3 SamplePos = mix(StartPos, EndPos, NextTarget / TotalDist);
        if (shouldSample)
        {
            RayMarchPhase = 1.0;
            TraveledDist = NextTarget;
        }
        else
        {
            RayMarchPhase = max(0.0, RayMarchPhase - (TotalDist - TraveledDist) / StepSize);//子步进相位通过RayMarchPhase跨大步传递
            TraveledDist = TotalDist;
        }

        if (shouldSample && (!MediaEnabled || abs(SamplePos.y) <= roof))
        {
            float TimeInterpolant = min(1.0, TraveledDist / max(1e-9, TotalDist));
            float CurrentRayTimeLag = mix(StartTimeLag, EndTimeLag, TimeInterpolant);
            //先在大步所在系插值，再换到ingoing系
            vec4 Sample_X = StreamMaterialPoint(vec4(SamplePos, CurrentRayTimeLag), TimeInterpolant);
            //换系前后r、y和柱半径都一样，先拿来剔除
            SamplePos = Sample_X.xyz;
            float PosR = KerrSchildRadius(SamplePos, PhysicalSpinA, 1.0);
            float PosY = SamplePos.y;

            float GeometricThin = Thin + max(0.0, (length(SamplePos.xz) - 3.0) * Hopper);//漏斗形状大致轮廓
            float UnionBound = max(GeometricThin * 1.5, 0.0);//1.5为厚度扰动留余地

            if (abs(PosY) < UnionBound && PosR < OuterRadius && PosR > InterRadius)//再剔除
            {

                 float NoiseLevel = max(0.0, 2.0 - 0.6 * GeometricThin);
                 float x = (PosR - InterRadius) / max(1e-6, OuterRadius - InterRadius);
                 float a_param = max(1.0, (OuterRadius - InterRadius) / 10.0);
                 float EffectiveRadius = (2.0 * a_param * x)
                     / (1.0 + sqrt(1.0 + 4.0 * a_param * (a_param - 1.0) * x));

                 //厚度扰动只会让盘变薄，内层还有一团整体自转的云
                 float DenAndThiFactor = Shape(EffectiveRadius, 0.9, 1.5);
                 float InterCloudEffectiveRadius = (PosR - InterRadius) / min(OuterRadius - InterRadius, 12.0);
                 float InnerCloudBound = max(GeometricThin, Thin * 1.0)
                     * max(0.0, 1.0 - 5.0 * pow(InterCloudEffectiveRadius, 2.0));
                 float ThicknessCap = max(1e-6, GeometricThin * DenAndThiFactor);
                 if (abs(PosY) < max(ThicknessCap, InnerCloudBound)) {
                     vec4 OriginalSampleX = Sample_X;
                     vec4 RawP = MediaEnabled
                         ? StreamMaterialCovector(Sample_X, RayPos - LastRayPos, TimeInterpolant,
                                           iP_cov.w, PosR, PhysicalSpinA, PhysicalQ2, isoutgoing)
                         : mix(lastiP_cov, iP_cov, TimeInterpolant);
                     vec4 Sample_P_cov = RawP;
                     if (isoutgoing)
                         TransportChart(Sample_X, 1.0, Sample_P_cov, CONST_M, PhysicalSpinA, PhysicalQ2, true);
                     SamplePos = Sample_X.xyz;
                     float EmissionTime = iBlackHoleTime + Sample_X.w;//盘在ingoing系下自转，时间要取光子经过这里的时候
                     float RotPosR_ForThick = PosR + 0.25 / 3.0 * EmissionTime;
                     float PosLogTheta_ForThick = Vec2ToTheta(SamplePos.zx, vec2(cos(-2.0 * log(max(1e-6, PosR))), sin(-2.0 * log(max(1e-6, PosR)))));
                     float ThickNoise = 0.0;
                     //只碰到内层云时，盘厚只影响顶视增亮
                     //GeometricThin<=1时混合权重为0.3，>=2且Density>=1e-6时为0，这两头可以省掉厚度噪声
                     bool needsThickness = abs(PosY) < ThicknessCap ||
                         (GeometricThin > 1.0 && (GeometricThin < 2.0 || DenAndThiFactor < 1e-6));
                     if (GeometricThin < 3.0 && needsThickness)
                         ThickNoise = TwoOctaveNoise(vec3(1.5 * PosLogTheta_ForThick, RotPosR_ForThick, 0.0),
                                                     -0.7 + NoiseLevel, 1.3 + NoiseLevel, 80.0);
                     float PerturbedThickness = max(1e-6, GeometricThin * DenAndThiFactor * (0.4 + 0.6 * clamp(GeometricThin - 0.5, 0.0, 2.5) / 2.5 + (1.0 - (0.4 + 0.6 * clamp(GeometricThin - 0.5, 0.0, 2.5) / 2.5)) * SoftSaturate(ThickNoise)));//扰动厚度让薄盘好看
                     
                     if ((abs(PosY) < PerturbedThickness) || (abs(PosY) < InnerCloudBound))//再剔除
                     {
                         KerrGeometry geo_emit;
                         ComputeGeometryScalars(SamplePos, PhysicalSpinA, PhysicalQ2, 1.0, 1.0, false, geo_emit);
                         vec4 Sample_P_up = RaiseIndex(Sample_P_cov, geo_emit);
                         vec3 local_Dir = normalize(Sample_P_up.xyz);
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
                         
                         // 圆周流动的四速直接写在光线当前系中，频移仍用任意四速收缩。
                         vec4 emitter = u_t * vec4(AngularVelocity * vec3(OriginalSampleX.z, 0.0, -OriginalSampleX.x), 1.0);
                         float E_emit = -dot(RawP, emitter);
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
                             
                             float level = NoiseLevel + 2.0 - Levelmut;
                             float spiralEnd = NoiseLevel + 4.0 - Levelmut;
                             float contrast = 80.0 - Conmut;
                             float scale = 0.02 * pow(OuterRadius, 0.7);

                             vec3 spiral = vec3(0.1 * RotPosR, 0.1 * PosY, scale * PosTheta);
                             SampleColor = vec4(TwoOctaveNoise(spiral, level, spiralEnd, contrast));//基本的螺线内流云
                             if (PosTheta + kPi < 0.1 * kPi) {//环向缝合
                                 float seam = (PosTheta + kPi) / (0.1 * kPi);
                                 spiral.z = scale * (PosTheta + 2.0 * kPi);
                                 SampleColor *= seam;
                                 SampleColor += (1.0 - seam)
                                     * vec4(TwoOctaveNoise(spiral, level, spiralEnd, contrast));
                             }

                             if (PosR > max(0.15379 * OuterRadius, 0.15379 * 64.0)) {//密度波悬臂，整体自转
                                 float radius = PosR * 4.65114e-6 - 0.1 / 3.0 * EmissionTime;
                                 float armEnd = NoiseLevel + 3.0 - Levelmut;
                                 float theta = PosLogarithmicTheta;
                                 vec3 arm = vec3(0.1 * (radius - 0.08 * OuterRadius * theta),
                                                  0.1 * PosY, scale * theta);
                                 float Spir = OneOctaveNoise(arm, level, armEnd, contrast);
                                 if (theta + kPi < 0.1 * kPi) {
                                     float seam = (theta + kPi) / (0.1 * kPi);
                                     theta += 2.0 * kPi;
                                     arm.x = 0.1 * (radius - 0.08 * OuterRadius * theta);
                                     arm.z = scale * theta;
                                     Spir *= seam;
                                     Spir += (1.0 - seam) * OneOctaveNoise(arm, level, armEnd, contrast);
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
                     
                         float SegmentSurvival = 1.0;
                         vec4 StepColor = TailStepRatio > 1.0
                             ? LegacyTailTransfer(SampleColor, BaseStepSize, TailStepRatio, SegmentSurvival)
                             : SampleColor * StepSize;
                     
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
                             
                             float weight = (StepColor.r + StepColor.g + StepColor.b) * CurrentResult.Transmission;
                             StokesQU.x += (ScreenAmps.x * ScreenAmps.x - ScreenAmps.y * ScreenAmps.y) * weight;
                             StokesQU.y += (2.0 * ScreenAmps.x * ScreenAmps.y) * weight;
                         }
                     
                         CurrentResult.Radiance += ReddenedEmission(StepColor.rgb, CurrentResult.Transmission,
                                                                    Reddening, Saturation);
                         CurrentResult.Transmission *= TailStepRatio > 1.0
                             ? SegmentSurvival : 1.0 - clamp(StepColor.a, 0.0, 1.0);
                     }
                 }
            }
        }
    }
    return CurrentResult;
}

// 另一套吸积盘辐射模型。
// 输入 BaseColor、两端事件/动量、观者能量、盘形状和辐射参数、KN 参数、ThetaInShell 与偏振常数；
// 返回合成辐亮度和剩余透射率，更新 RayMarchPhase 和 StokesQU。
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
                TransportChart(Sample_X, 1.0, Sample_P_cov, 0.5, PhysicalSpinA, PhysicalQ2, true);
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


// 吸积盘的红色显示分支。
// 输入已有颜色、两端事件/动量、盘与辐射参数、KN 参数及偏振信息；
// 返回合成颜色，更新采样相位与 StokesQU，沿用该分支的密度/吸收计算。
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
                TransportChart(Sample_X, 1.0, Sample_P_cov, 0.5, PhysicalSpinA, PhysicalQ2, true);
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


// 吸积盘的蓝色显示分支。
// 输入已有颜色、段长、两端事件/动量、盘与辐射参数、KN 参数及偏振信息；
// 返回合成颜色，更新采样相位与 StokesQU。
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


//把直线代入喷流的锥面方程，ρ²-R(y)²是个二次函数，极值在两端或顶点
vec2 JetConeRange(vec3 start, vec3 end, float intercept, float slope)
{
    vec3 delta = end - start;
    float radius = intercept + slope * abs(start.y);
    float radiusDelta = slope * (abs(end.y) - abs(start.y));
    float a = dot(delta.xz, delta.xz) - radiusDelta * radiusDelta;
    float b = 2.0 * (dot(start.xz, delta.xz) - radius * radiusDelta);
    float c = dot(start.xz, start.xz) - radius * radius;
    vec2 range = vec2(min(c, a + b + c), max(c, a + b + c));
    if (a != 0.0)
    {
        float t = clamp(-0.5 * b / a, 0.0, 1.0);
        float value = (a * t + b) * t + c;
        range = vec2(min(range.x, value), max(range.y, value));
    }
    return range;
}

bool JetHalfSegmentTouches(vec3 start, vec3 end, float inner)
{
    vec2 outerRange = JetConeRange(start, end,
        1.3 * inner + streamCurve.PlanarExtent + 0.25 * streamCurve.AxialExtent, 0.25);//外锥放大，内锥缩小，给光线弯曲留余地
    vec2 innerRange = JetConeRange(start, end,
        max(0.0, 0.7 * inner - streamCurve.PlanarExtent - 0.15 * streamCurve.AxialExtent), 0.15);
    float roundoff = 2e-6 * max(1.0, max(dot(start, start), dot(end, end)));
    return outerRange.x <= roundoff && innerRange.y >= -roundoff;
}

bool JetSegmentTouches(vec3 start, vec3 end, float inner, float spin)
{
    if (!(inner > 0.0)) return false;
    float limit = 30.0 * inner + streamCurve.PlanarExtent + streamCurve.AxialExtent;
    vec3 scale = vec3(inversesqrt(limit * limit + spin * spin), 1.0 / limit,
                      inversesqrt(limit * limit + spin * spin));
    vec3 origin = scale * start, delta = scale * (end - start);
    float t = dot(delta, delta) > 0.0 ? clamp(-dot(origin, delta) / dot(delta, delta), 0.0, 1.0) : 0.0;
    vec3 closest = origin + t * delta;
    if (dot(closest, closest) > 1.000002) return false;
    if (start.y * end.y < 0.0)
    {
        vec3 middle = mix(start, end, start.y / (start.y - end.y));
        return JetHalfSegmentTouches(start, middle, inner) || JetHalfSegmentTouches(middle, end, inner);
    }
    return JetHalfSegmentTouches(start, end, inner);
}

// 沿一段光路累计喷流辐射与吸收。
// 输入 BaseColor、两端事件和协变动量、观者能量、喷流形状、频移、亮度、KN 参数和系方向。
// 返回辐亮度和剩余透射率，更新 RayMarchPhase。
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
    if (MediaEnabled && !JetSegmentTouches(StartPos, EndPos, InterRadius, PhysicalSpinA)) return BaseColor;

    //和吸积盘一样，用大步中点的度规估算固有长度
    vec3 ChordDelta = EndPos - StartPos;
    vec3 MidPos = 0.5 * (StartPos + EndPos);
    KerrGeometry geo_mid;
    ComputeGeometryScalars(MidPos, PhysicalSpinA, PhysicalQ2, 1.0, 1.0, isoutgoing, geo_mid);
    
    float l_dot_dx = dot(geo_mid.l_down.xyz, ChordDelta);
    float proper_dist = sqrt(max(1e-9, dot(ChordDelta, ChordDelta) + geo_mid.f * l_dot_dx * l_dot_dx));

    float StartTimeLag = LastRayPos.w;
    float EndTimeLag   = RayPos.w;

    float TotalDist = proper_dist;
    float TraveledDist = 0.0;
    
    float R_Start = length(StartPos.xz);
    float R_End   = length(RayPos.xz); 
    float MaxR_XZ = max(R_Start, R_End);
    float MaxY    = max(abs(StartPos.y), abs(RayPos.y));
    
    if (!MediaEnabled && MaxR_XZ > OuterRadius * 1.5 && MaxY < OuterRadius) return BaseColor;

    int SafetyLoopCount = 0;
    const int MaxLoops = 114514; 
    
    while (TraveledDist < TotalDist && SafetyLoopCount < MaxLoops)
    {
        if (CurrentResult.Transmission <= 0.0) break;
        SafetyLoopCount++;

        vec3 CurrentPos = mix(StartPos, EndPos, clamp(TraveledDist / max(1e-9, TotalDist), 0.0, 1.0));
        float StepSize = MediaCellLength(CurrentPos, OuterRadius)
                       * LegacyTailStepRatio(CurrentResult.Transmission);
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
            //先插值后换系
            float TimeInterpolant = min(1.0, TraveledDist / max(1e-9, TotalDist));
            vec3 OrigSamplePos = mix(StartPos, EndPos, TimeInterpolant);
            float CurrentRayTimeLag = mix(StartTimeLag, EndTimeLag, TimeInterpolant);
            
            vec4 Sample_X = StreamMaterialPoint(vec4(OrigSamplePos, CurrentRayTimeLag), TimeInterpolant);
            float PosY = Sample_X.y;
            float RhoSq = dot(Sample_X.xz, Sample_X.xz);
            float Rho = sqrt(RhoSq);
            vec4 AccumColor = vec4(0.0);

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
            if (Rho < 1.3 * InterRadius + 0.25 * Wid && Rho > 0.7 * InterRadius + 0.15 * Wid)
            {
                float PosR = KerrSchildRadius(Sample_X.xyz, PhysicalSpinA, 1.0);
                if (!(PosR < 30.0 * InterRadius)) continue;
                vec4 Sample_P_cov = MediaEnabled
                    ? StreamMaterialCovector(Sample_X, RayPos - LastRayPos, TimeInterpolant,
                                      iP_cov.w, PosR, PhysicalSpinA, PhysicalQ2, isoutgoing)
                    : mix(lastiP_cov, iP_cov, TimeInterpolant);

                if (isoutgoing)
                    TransportChart(Sample_X, 1.0, Sample_P_cov, CONST_M, PhysicalSpinA, PhysicalQ2, true);
                vec3 SamplePos = Sample_X.xyz;
                float EmissionTime = iBlackHoleTime + Sample_X.w;
                float InnerTheta = 2.0 * GetKeplerianAngularVelocity(InterRadius, 1.0, PhysicalSpinA, PhysicalQ2) * (EmissionTime - 1.0 / 0.8 * abs(PosY));
                float ShapeVal = 1.0 / max(1e-9, (InterRadius + 0.2 * Wid));
                
                float Twist = 0.2 * (1.1 - exp(-0.1 * 0.1 * PosY * PosY)) * (PerlinNoise1D(0.35 * (EmissionTime - 1.0 / 0.8 * abs(PosY)) / (1.0 / 0.8)) - 0.5);
                vec2 TwistedPos = SamplePos.xz + Twist * vec2(cos(0.666666 * InnerTheta), -sin(0.666666 * InnerTheta));
                
                vec4 Col = vec4(1.0, 1.0, 1.0, 0.5) * max(0.0, 1.0 - 2.0 * abs(1.0 - pow(length(TwistedPos) * ShapeVal, 2.0))) * ShapeVal;
                Col *= 1.0 - exp(-PosY / max(1e-6, InterRadius) * PosY / max(1e-6, InterRadius));
                Col *= exp(-0.005 * PosY / max(1e-6, InterRadius) * PosY / max(1e-6, InterRadius));
                Col *= 0.5;
                
                AccumColor += Col * StepSize; 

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
                        ComputeRadialGradient(SamplePos, geo_sample);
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


// 求光路与赤道薄盘交点并采样图片。
// 输入 BaseColor、两端 X/P、a、Q²、系方向、终点空间侧、仿射跨度及盘/频移参数，返回合成辐亮度和剩余透射率。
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
        TransportChart(tempX, diskSign, dummyP, 0.5, PhysicalSpinA, PhysicalQ2, true);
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

// 致密星表面的多尺度纹理噪声。
// 输入纹理坐标 x，返回叠加噪声值。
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

// 求光路与致密星表面的首次交点并着色。
// 输入 BaseColor、两端 X/P、KN 参数、系方向、空间侧及仿射跨度，返回合成辐亮度和剩余透射率；
// 星表面参数取自 uniform。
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
                TransportChart(tempX, HitPointSign, dummyP, 0.5, PhysicalSpinA, PhysicalQ2, true);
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

// 直线与定 r 网格椭球求交。
// 输入 O、D、r、a，返回两个交点参数；
// 无交点返回负值标记。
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

// 辨认穿过视界网格的入流光路方向。
// 输入交点事件/动量、geo、视界半径、a 和系方向，输出 HorizonEnergy=E−Ω_H L 并返回方向分类。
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

// 为内外视界及穿越方向选择网格颜色。
// 输入 HorizonR、HorizonRadii、IngoingBranch 和 HorizonEnergy，返回 RGB。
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

// 构造视界面上的连续网格角相位。
// 输入交点、视界半径、a、当前系方向和穿越分支 IngoingBranch，返回绘制经线使用的相位。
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

// 网格模块提交有符号半径；混合材质保留原来的沿途合成顺序。
void BeginGridRadiusQueries() {
    RadiusQueries = iGrid == 1 && iUseImageDisk == 0 && iDensestarsurfaceR == 0.0 && iDEBUG == 0
        && !IsAccretionDiskVisible(iInterRadiusRs, iOuterRadiusRs, iThinRs, iHopper, iBrightmut, iDarkmut)
        && !IsJetVisible(iAccretionRate, iJetBrightmut);
    RadiusQueriesReady = false;
    RadiusHitCount = 0;
    RadiusTargetCount = 0;
    if (!RadiusQueries) return;
    float a = 0.5 * iSpin;
    vec2 horizons = KerrHorizonRadii(a, 0.25 * iQ2);
    RadiusTargets[RadiusTargetCount++] = -70.0;
    RadiusTargets[RadiusTargetCount++] = 70.0;
    if (a != 0.0) RadiusTargets[RadiusTargetCount++] = 0.0;
    if (iSpin * iSpin + iQ2 <= 1.0) {
        RadiusTargets[RadiusTargetCount++] = horizons.x;
        if (horizons.y != 0.0 && horizons.y != horizons.x) RadiusTargets[RadiusTargetCount++] = horizons.y;
    }
    // 外围特殊面及与固定面重合的视界沿用已有读出和材质次序。
    if (abs(horizons.x) == 70.0 || abs(horizons.y) == 70.0) RadiusQueries = false;
    for (int i = 0; i < RadiusTargetCount; i++) {
        if (abs(RadiusTargets[i]) >= 100.0) RadiusQueries = false;
        for (int j = i; j > 0 && RadiusTargets[j] < RadiusTargets[j - 1]; j--) {
            float r = RadiusTargets[j]; RadiusTargets[j] = RadiusTargets[j - 1]; RadiusTargets[j - 1] = r;
        }
    }
}

// 在交点处直接绘制；只读取球面位置和时间，不恢复四动量或仿射长度。
RayColor DrawGridRadiusQueries(RayColor result, NearRayOrbit o, bool hasTermination, float termination,
                           float CameraEnergy, inout float side) {
    vec2 horizons = KerrHorizonRadii(o.a, o.Q2);
    for (int i = 0; i < RadiusHitCount && result.Transmission > 0.0; i++) {
        vec4 hit = RadiusHits[i];
        int tag = int(hit.w), id = tag & 7;
        bool outgoing = (tag & 8) != 0;
        bool radialNegative = (tag & 16) != 0;
        float r = RadiusTargets[id];
        bool horizon = iSpin * iSpin + iQ2 <= 1.0 && (r == horizons.x || r == horizons.y) && r != 0.0;
        side = r == 0.0 ? (radialNegative ? 1.0 : -1.0) : sign(r);
        bool regionReturnAfter = SharedRadialPlan.RegionReturn && r == SharedRadialPlan.ReturnR
            && radialNegative == (SharedRadialPlan.ReturnDirection > 0.0);
        bool terminateAfter = hasTermination && r == termination && !radialNegative;
        if (horizon && r == horizons.y && r != horizons.x && terminateAfter) break;
        vec3 N, W;
        float polar;
        SharedAngularSample(Observation.Angular, hit.x, N, W, polar);
        float cs = cos(hit.y), sn = sin(hit.y);
        N = normalize(vec3(cs * N.x + sn * N.z, N.y, -sn * N.x + cs * N.z));
        vec4 X = vec4(vec3(sqrt(r * r + o.a * o.a), r, sqrt(r * r + o.a * o.a)) * N,
                      o.a == 0.0 ? 0.0 : hit.z + o.a * o.a * o.E * polar);
        float energy = o.E, intensity;
        vec3 color;
        if (r == 0.0) {
            if (outgoing) {
                vec4 dummy = vec4(0.0);
                TransportChart(X, radialNegative ? 1.0 : -1.0, dummy, CONST_M, o.a, o.Q2, true);
            }
            float rho = length(X.xz), width = clamp(0.002 * rho, 0.01, 0.1);
            float phi = atan(X.z, abs(X.x) + abs(X.z) > 1e-12 ? X.x : 1.0);
            float p = abs(fract(phi / (2.0 * kPi) * 24.0) - 0.5);
            float q = abs(fract(rho / max(1e-6, abs(o.a)) * 5.0) - 0.5);
#ifdef GRID_PHASE_WRITE
            RecordGridPhase(vec2(phi / (2.0 * kPi) * 24.0, rho / max(1e-6, abs(o.a)) * 5.0),
                vec2(width / max(0.1, rho / abs(o.a)), width), uint(tag));
#endif
            intensity = max(1.0 - smoothstep(0.0, width / max(0.1, rho / abs(o.a)), p),
                            1.0 - smoothstep(0.0, width, q));
            color = vec3(1.5);
        } else {
            float omega = horizon ? o.a / (r * r + o.a * o.a) : GetZamoOmega(r, o.a, o.Q2, X.y);
            energy = o.E - omega * o.L;
            bool ingoing = energy == 0.0 ? !outgoing : radialNegative != (energy < 0.0);
            float phi;
            if (horizon) phi = HorizonGridPhase(X, r, o.a, outgoing, ingoing);
            else {
                if (outgoing) {
                    vec4 dummy = vec4(0.0);
                    TransportChart(X, sign(r), dummy, CONST_M, o.a, o.Q2, true);
                }
                phi = atan(X.z, abs(X.x) + abs(X.z) > 1e-12 ? X.x : 1.0)
                    + omega * X.w + GetZamoOmega(r, o.a, o.Q2, 0.0) * iBlackHoleTime;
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
            intensity = max(1.0 - smoothstep(0.0, width / max(0.005, sine), p),
                            1.0 - smoothstep(0.0, width, q));
            color = horizon ? HorizonGridColor(r, horizons, ingoing, energy, CameraEnergy)
                            : (r > 0.0 ? vec3(0.0, 0.6, 0.6) : vec3(0.6, 0.0, 0.6));
        }
        if (intensity > 0.01) {
            float alpha = intensity * 0.8;
            if (!horizon && energy * CameraEnergy < 0.0) {
                color = OppositeHue(color);
                if (iWhitehole == 0) alpha = 0.0;
            }
            AddLayer(result, color * alpha, alpha);
        }
        if (terminateAfter || regionReturnAfter) break;
    }
    return result;
}




// 沿端点 Hermite 曲线求视界网格交点。
// 输入 BaseColor、两端 X/P、KN/系参数、终点空间侧、仿射跨度、内视界开关及单调有符号半径信息，返回叠加后的辐亮度和剩余透射率。
RayColor GridColorSimple(RayColor BaseColor, vec4 RayPos, vec4 LastRayPos,
               vec4 P_cov, vec4 LastP_cov, float CameraEnergy,
               float PhysicalSpinA, float PhysicalQ2, bool isoutgoing,
               float EndStepSign, float dlambda,bool showInnerGrid, bool MonotonicR, vec2 SignedR)
               {
    if (MonotonicR && !GridSegmentIntersects(SignedR.x,SignedR.y,PhysicalSpinA,PhysicalQ2)) return BaseColor;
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
                    TransportChart(tempX, HitPointSign, dummyP, 0.5, PhysicalSpinA, PhysicalQ2, true);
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
                
#ifdef GRID_PHASE_WRITE
                uint phaseTag = 32u + uint(TargetSignedR == 70.0 ? 1 : TargetSignedR == -70.0 ? 2
                    : TargetSignedR == RH_Outer ? 3 : 4) + (isoutgoing ? 8u : 0u)
                    + (SignedR.y > SignedR.x ? 16u : 0u);
                RecordGridPhase(vec2(Phi / (2.0 * kPi) * DensityPhi, Theta / kPi * DensityTheta),
                    vec2(LineWidth / max(0.005, SinTheta), LineWidth), phaseTag);
#endif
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
            TransportChart(tempX, diskSign, dummyP, 0.5, PhysicalSpinA, PhysicalQ2, true);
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
        
#ifdef GRID_PHASE_WRITE
        RecordGridPhase(vec2(Phi / (2.0 * kPi) * DensityPhi, NormalizedRho * DensityRho),
            vec2(LineWidth / max(0.1, HitRho / a_abs), LineWidth),
            37u + (isoutgoing ? 8u : 0u) + (SignedR.y > SignedR.x ? 16u : 0u));
#endif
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


// 史瓦西径向落体的时间原函数。
// 输入正半径 r，返回用于按坐标时间反求球心位置的 F(r)；
// 小 r 用展开式避免相消。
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


// 反求史瓦西落体半径。
// 输入 targetF，返回 F(r)=targetF 的 r；
// 消失半径附近保留边界值，存活状态另判。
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


// 读取本系中的三次光路。
// 输入曲线 c 和段内参数 s，输出四维事件 X 与 dX/ds。
void FTP_Native(FTP_Curve c, float s, out vec4 X, out vec4 dX) {
    X = c.c0 + s*(c.c1 + s*(c.c2 + s*c.c3));
    dX = c.c1 + s*(2.0*c.c2 + 3.0*s*c.c3);
}

// Compensated norm difference, used only by the Schwarzschild Out -> In
// map. Computing length(X)-1 after rounding X loses almost all useful bits
// close to the horizon; splitting the native cubic into origin + offset
// also prevents its tiny radial motion from disappearing during root finding.

// 保留两个 float 相加的舍入余量。
// 输入 a、b，返回 (和,余量)，用于近视界求交。
vec2 FTP_TwoSum(float a, float b) {
    precise float sum=a+b;
    precise float v=sum-a;
    precise float error=(a-(sum-v))+(b-v);
    return vec2(sum,error);
}


// 稳定计算 |x|²−1。
// 输入三维 x，返回带乘加补偿的结果，保留近单位视界的细小间隙。
float FTP_NormSqMinusOne(vec3 x) {
    precise vec3 sq=x*x;
    vec3 rem=fma(x,x,-sq);
    vec2 a=FTP_TwoSum(sq.x,sq.y);
    vec2 b=FTP_TwoSum(a.x,sq.z);
    vec2 c=FTP_TwoSum(b.x,-1.0);
    return c.x+(a.y+b.y+c.y+rem.x+rem.y+rem.z);
}


// 在光路事件的同一入流坐标时刻求落体球。
// 输入 c、s，返回含光事件、球心半径、相对位置和存活状态的样本。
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
            TransportChart(p.X, c.signR, cov, 0.5, c.a, c.Q2, true);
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


// 检查落体求交样本的有效数值。
// 输入 p，返回关键分量是否有限。
bool FTP_Finite(FTP_Sample p) {
    return !any(isnan(p.X)) && !any(isinf(p.X))
        && !any(isnan(p.q)) && !any(isinf(p.q))
        && !any(isnan(p.tangent)) && !any(isinf(p.tangent));
}


// 估计落体求交的位置容差。
// 输入样本 p，返回随坐标浮点尺度变化的长度容差。
float FTP_Tolerance(FTP_Sample p) {
    // Account for float32 subtraction at large coordinate radii.
    return max(5e-6, 4e-7*max(p.r, length(p.X.xyz)));
}


// 求光线相对运动球心的切向。
// 输入样本 p，返回相对位置对段参数的导数，供求交迭代。
vec3 FTP_RelativeTangent(FTP_Sample p) {
    float u = sqrt(p.r);
    float vr = p.alive ? -1.0/(u + 1.0/(u + 1.0)) : 0.0;
    return p.tangent.xyz - normalize(FTP_INITIAL_POS)*(vr*p.tangent.w);
}


// 将三次光路子区间转成 Bézier 控制点。
// 输入 c、区间 l/h，输出 b0…b3，供凸包剔除与误差估计。
void FTP_Bezier(FTP_Curve c, float l, float h,
               out vec4 b0, out vec4 b1, out vec4 b2, out vec4 b3) {
    vec4 d0, d1;
    FTP_Native(c, l, b0, d0);
    FTP_Native(c, h, b3, d1);
    b1 = b0 + ((h-l)/3.0)*d0;
    b2 = b3 - ((h-l)/3.0)*d1;
}


// 原点到线段的最短距离。
// 输入 a、b，返回距离并输出截到 [0,1] 的最近点比例 u。
float FTP_SegmentDistance(vec3 a, vec3 b, out float u) {
    vec3 d = b-a;
    float dd = dot(d, d);
    u = dd > 1e-30 ? clamp(-dot(a,d)/dd, 0.0, 1.0) : 0.0;
    return length(a + u*d);
}


// 用控制点包围盒排除与落体轴管的相交。
// 输入 b0…b3，返回是否可安全跳过该子区间。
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


// 估计球相对光路偏离端点弦的距离。
// 输入 c、l/h、两端样本和 Bézier 控制点，返回弯曲误差界/估计；
// 输出 allDead 表示整段球均已消失，旋转换系兼容分支仅为经验估计。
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


// 细化一个已括住的球面交点。
// 输入曲线、区间、端点样本和 guess，输出 hitS/hit；
// 返回是否得到有效交点。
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


// 按光路顺序搜索球世界管的首次交点。
// 输入 c，输出 hitS、hit，返回是否命中；
// 内部细分只用于求交。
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

// 保留旧接口的球相对距离查询。
// 输入 tau、两端事件及 Hermite 切向、KN/系/空间侧，返回距离平方；
// 输出入流事件 exactX_in 与球半径 out_r，无有效球时返回大值标记。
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


// 绘制径向落体彩色球。
// 输入 BaseColor、两端 X/P、KN/系/空间侧和仿射跨度，返回首次世界管交点的表面合成色。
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
        if (energySign*CameraEnergy<0.0) {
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


// 检查标量是否可用于 KN 球轨道计算。
// 输入 x，返回非 NaN 且非无穷的判定。
bool KN_IsFinite(float x) { return !isnan(x) && !isinf(x); }

// 带符号的反双曲正弦。
// 输入 x，返回 asinh(x)，供球轨道正则变量使用。
float KN_Asinh(float x) {
    float y=abs(x);
    return sign(x)*log(y+sqrt(y*y+1.0));
}

// 球轨道的视界多项式。
// 输入 o、r，返回 (r−r外)(r−r内)。
float KN_Delta(KN_Orbit o, float r) { return (r-o.rp)*(r-o.rm); }

// E=1 赤道类时球轨道的径向势。
// 输入 o、r，返回抵消四次项后的三次 R(r)，不是光子的径向势。
float KN_R(KN_Orbit o, float r) {
    // E=1 cancels the r^4 coefficient EXACTLY.
    // R=r^3-(L^2+Q^2)r^2+(L-a)^2 r-Q^2(L-a)^2.
    return fma(fma(r-o.A,r,o.k*o.k),r,-o.q2*o.k*o.k);
}

// 球轨道中的径向分离组合。
// 输入 o、r，返回 r²−a(L−a)，用于时间和方位恢复。
float KN_P(KN_Orbit o, float r) { return fma(r,r,-o.a*o.k); }


// 判断所选球轨道是否能从外部持续落入。
// 输入 o，返回径向势在外部无阻挡的判定。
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


// 以内视界向内深度计算球的径向势。
// 输入 o 和 w=r内−r，返回 R，减少近内视界相消。
float KN_InnerRAtDepth(KN_Orbit o, float w) {
    // r=rm-w. This version resolves a turning point much closer to rm than
    // subtraction of two float32 radii could resolve.
    float pm=KN_P(o,o.rm);
    float p=fma(w,w-2.0*o.rm,pm);
    float r=o.rm-w;
    return fma(p,p,-w*(o.gap+w)*(r*r+o.k*o.k));
}


// 寻找球轨道的内侧转向点。
// 输入/更新 o，保存转向深度、局部势系数和是否可用。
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


// 球转向变量 u 下除去简单根的势。
// 输入 o、u，返回 R/(r−r转) 的正则因子，并保留当前数值下限。
float KN_H(KN_Orbit o, float u) {
    float z=u*u;
    return max(fma(z+o.hb,z,o.hc),1e-30);
}

// 从球的转向参数恢复 BL 半径。
// 输入 o、u，返回 r内−转向深度+u²。
float KN_Radius(KN_Orbit o,float u) {
    return max(0.0,o.rm+fma(u,u,-o.innerDepth));
}

// 标准 KN 换系的时间和角度原函数。
// 输入 r、a、q2，返回两项半换系位移，分支按视界判别式选择。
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


// 扣除视界极点后的球轨道被积函数。
// 输入 o、u，返回正则时间与方位角密度。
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


// 稳定求 log(a/b)。
// 输入同号非零 a、b，返回对数比；
// 接近时使用相对差展开减少相消。
float KN_LogRatio(float a,float b) {
    float z=(a-b)/b;
    if (abs(z)<0.03) {
        float w=z/(2.0+z),v=w*w;
        return 2.0*w*(1.0+v*(1.0/3.0+v*(1.0/5.0+v/7.0)));
    }
    return log(a/b);
}


// 球轨道正则部分的区间求积。
// 输入 o、ua、ub，返回时间与方位增量，解析极点项在外部补回。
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


// 球轨道的解析视界/换系项。
// 输入 o、u、分支 d，返回时间和角度原函数值。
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


// 构造预设 E=1 赤道落体球轨道。
// 输入 a、q2、L、id，返回含视界、转向及可用标记的 o；
// 不支持的参数保留禁用状态。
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


// 准备预设的三条 KN 球轨道。
// 输入 a、q2，写全局轨道与缓存，并重置按需计算标记。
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

// 稳定计算两半径间的换系原函数差。
// 输入 o、r、r0，返回时间与角度差，避免近点直接相减大对数。
vec2 KN_HorizonDifference(KN_Orbit o,float r,float r0) {
    float dp=log(max(abs(r-o.rp),1e-30)/max(abs(r0-o.rp),1e-30));
    float dm=log(max(abs(r-o.rm),1e-30)/max(abs(r0-o.rm),1e-30));
    if(o.gap<2e-5) return KN_HorizonPrimitive(r,o.a,o.q2)-KN_HorizonPrimitive(r0,o.a,o.q2);
    return vec2(((o.rp*o.rp+o.a*o.a)*dp-(o.rm*o.rm+o.a*o.a)*dm)/o.gap,
                o.a*(dp-dm)/o.gap+atan(o.a*(r0-r),r*r0+o.a*o.a));
}

// 球轨道解析项的区间差。
// 输入 o、u、u0、分支 d，返回时间与角度增量。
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

// 恢复球相对初始事件的时间和方位。
// 输入 o、u、分支 d，返回包含反弹偏移的两项相位。
vec2 KN_AbsolutePhase(KN_Orbit o,float u,float d) {
    if(u>=0.0) {
        vec2 z=KN_IntegralBetween(o,o.u0,u);
        if(d==1.0)return z+KN_JDifference(o,u,o.u0,d);
        return z+KN_J(o,u,d)-o.initialJ;
    }
    return -KN_IntegralBetween(o,0.0,abs(u))-KN_IntegralBetween(o,0.0,o.u0)
           +KN_J(o,u,d)-o.initialJ;
}

// 获取球反弹两支之间的接续常数。
// 输入轨道 id，返回时间/方位偏移；
// 首次使用时写缓存。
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

// 计算球当前分段起点到 u 的正则积分。
// 输入 p、u，返回时间与方位增量。
vec2 KN_RegularDelta(KN_Piece p,float u) {
    return p.phaseSign*KN_IntegralBetween(p.o,p.anchorU,abs(u));
}

// 读取球正则积分的五次近似。
// 输入分段 p 和归一化坐标 x，返回两项多项式值。
vec2 KN_PhasePolynomial(KN_Piece p,float x) {
    return p.q0+x*(p.q1+x*(p.q2+x*(p.q3+x*(p.q4+x*p.q5))));
}

// 求球分段中的完整时间/方位。
// 输入 p、u，返回直接正则求积加解析极点项的结果。
vec2 KN_RawPiecePhase(KN_Piece p,float u) {
    float anchor=p.phaseSign*p.anchorU;
    return KN_RegularDelta(p,u)+KN_JDifference(p.o,u,anchor,p.d);
}

// 读取球分段相位。
// 输入 p、u，返回时间/方位；
// 已验证的分段使用多项式，其余使用直接求积，极点保持解析。
vec2 KN_PiecePhase(KN_Piece p,float u) {
    if(u==p.ua)return p.phaseA;
    if(u==p.ub)return p.phaseB;
    vec2 I=p.fast?KN_PhasePolynomial(p,(u-p.ua)/(p.ub-p.ua)):KN_RegularDelta(p,u);
    return I+KN_JDifference(p.o,u,p.phaseSign*p.anchorU,p.d);
}


// 恢复球心事件的空间位置与四速。
// 输入 o、u、分支 d、方位 phi，输出 centre、逆变 U 与 dTdu。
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


// 稳定计算光路到指定视界的径向间隙。
// 输入 c、s、视界 rh 和已知 r，返回补偿后的 r−rh。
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


// 在球所在 KS 系读取光路事件。
// 输入 c、s、系符号 d，输出 X 和段参数切向 tangent；
// 换系时同步变换两者。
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

// 计算球心的协变空间四速。
// 输入 o、u、分支 d、位置 pos，返回 U_i，并输出主零方向 l 和度规系数 f。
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

// 构造球局部静止空间的正交标架。
// 输入 l、f、U_i，返回 B，使 BᵀB=g_ij+U_iU_j，用于同坐标时刻的空间距离。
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


// 同步光事件与运动球心并转入球的局部空间。
// 输入曲线 c、球分段 p 和 s，返回含相对位置、导数、事件及有效标记的求交样本。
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


// KN 球求交的局部误差尺度。
// 输入样本 p，返回由坐标量级估计的长度容差。
float KN_Tol(KN_Sample p) {
    return max(5e-6,6e-7*max(length(p.centre),length(p.X.xyz)));
}


// 细化已括住的 KN 球面交点。
// 输入 c、p、区间和两端样本，输出 hitS/hit，返回是否成功。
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


// 按段内顺序寻找 KN 球世界管的首次交点。
// 输入光曲线 c 与球分段 p，输出 hitS、hit，返回是否命中。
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


// 为球的一段单调径向运动建立相位近似。
// 输入轨道 id、rlo/rhi、phaseSign，输出 p 并返回可用性；
// 检查多项式误差后才启用近似。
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

// 外区球轨道的粗求交排除。
// 输入光曲线/控制点、轨道、半径范围、分支和反弹标记，返回是否可跳过该区间。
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


// 对已有光路段有序测试 KN 球的各段世界管。
// 输入 c、BaseColor、仿射跨度，返回首次命中后的合成颜色。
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
    if(energy*CameraEnergy<0.0) {
        if(iWhitehole==0)return BaseColor;
        color = OppositeHue(color);
    }
    // Opaque surface: deliberately independent of coordinate step length.
    return RayColor(BaseColor.Radiance + color * BaseColor.Transmission, 0.0);
}


// 落体彩色球的绘制入口。
// 输入已有颜色、两端 X/P、KN/系/空间侧和仿射跨度，返回合成色；
// 按轨道适用性选择 KN 或史瓦西实现。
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






struct MediaState
{
    RayReceiver Receiver;
    float DiskPhase;
    float JetPhase;
    float DiskArgument;
    float PeakTemperature;
    float ShellAngle;
    bool Disk;
    bool Jet;
    vec2 PolarizationX;
    vec2 PolarizationY;
    vec2 Stokes;
};
MediaState media;

vec2 MediaBounds()
{
    vec2 bounds = media.Disk ? vec2(iInterRadiusRs, iOuterRadiusRs) : vec2(0.0);
    if (media.Jet)
    {
        float a = 0.5 * iSpin;
        float rho = 0.7 * iInterRadiusRs;
        float inner = sqrt(max(0.0, rho * rho - a * a));//喷流内壁的柱半径至少是0.7倍盘内径，又有ρ²<=r²+a²
        float outer = 30.0 * max(iInterRadiusRs, 0.0);
        bounds = vec2(media.Disk ? min(bounds.x, inner) : inner, max(bounds.y, outer));
    }
    //光子环增亮还要算光线在盘内缘以内绕过的角度
    if (media.Disk && (iPhotonRingBoost > 0.0 || iPhotonRingColorTempBoost > 0.0))
        bounds.x = 0.0;
    bounds.x = max(0.0, bounds.x);
    return bounds;
}

void BeginMedia()
{
    media.Disk = IsAccretionDiskVisible(iInterRadiusRs, iOuterRadiusRs, iThinRs, iHopper,
                                        iBrightmut, iDarkmut);
    media.Jet = IsJetVisible(iAccretionRate, iJetBrightmut);
    //有网格、图片盘或致密星表面时，要逐段判断谁挡住谁
    MediaEnabled = iGrid == 0 && iUseImageDisk == 0 && iDensestarsurfaceR == 0.0
                && iBlackHoleMassSol > 0.0 && (media.Disk || media.Jet);
    MediaRange = MediaBounds();
    streamCurve.AxialExtent = 0.0;
    streamCurve.PlanarExtent = 0.0;
}

void ShadeMedia(inout RayColor color, vec4 x0, vec4 p0, vec4 x1, vec4 p1,
                float r0, float r1, bool outgoing, int crossings)
{
    if (max(r0, r1) <= 0.0 || !MediaUniverse(crossings) || color.Transmission <= 0.0)
        return;
    float a = iSpin * CONST_M;
    float q2 = iQ2 * CONST_M * CONST_M;
    if (media.Disk)
    {
        if ((iPhotonRingBoost > 0.0 || iPhotonRingColorTempBoost > 0.0)
            && r1 < 1.6 + pow(abs(iSpin), 0.666666) && min(r0, r1) > 0.0)
        {
            //和吸积盘一样，在ingoing系下算转过的角度
            vec4 start = x0, end = x1;
            if (outgoing)
            {
                vec4 startP = p0, endP = p1;
                TransportChart(start, 1.0, startP, CONST_M, a, q2, true);
                TransportChart(end, 1.0, endP, CONST_M, a, q2, true);
            }
            vec3 chord = end.xyz - start.xyz;
            float distance = length(chord);
            float scale = distance * length(end.xz);
            float rotation = scale > 0.0 ? dot(-chord.xz, vec2(end.z, -end.x)) / scale : 0.0;
            float rot = clamp(1.0 + iBoostRot * rotation * clamp(iSpin, -1.0, 1.0), 0.0, 2.0);
            float slope = distance > 0.0 ? (r1 - r0) / distance : 0.0;
            media.ShellAngle += distance / (0.5 * (r0 + r1)) / (1.0 + 1000.0 * slope * slope)
                * rot * clamp(11.0 - 10.0 * (iSpin * iSpin + iQ2), 0.0, 1.0);
        }
        color = DiskColor(color, x1, x0, p1, p0, -p0.w, media.Receiver,
            iInterRadiusRs, iOuterRadiusRs, iThinRs, iHopper, iBrightmut, iDarkmut,
            iReddening, iSaturation, media.DiskArgument, iBlackbodyIntensityExponent,
            iRedShiftColorExponent, iRedShiftIntensityExponent, media.PeakTemperature, 1.0,
            a, q2, outgoing, media.ShellAngle, media.DiskPhase,
            media.PolarizationX, media.PolarizationY, media.Stokes);
    }
    if (media.Jet)
    {
        color = JetColor(color, x1, x0, p1, p0, -p0.w, media.Receiver,
            iInterRadiusRs, iOuterRadiusRs, iJetRedShiftIntensityExponent, iJetBrightmut,
            iReddening, iJetSaturation, iAccretionRate, iJetShiftMax, a, q2, outgoing, media.JetPhase);
    }
}

//令y/r=b*sinχ，下面用χ/π算，恰好为整数时光线过赤道
struct MediaEnvelope
{
    float Height;
    float Start;
    float MinRate;
    float MaxRate;
};
MediaEnvelope mediaEnvelope;

void StreamAngularInit()
{
    mediaEnvelope.Height = 0.0;
    float y = Observation.Angular.N.y;
    float w = Observation.Angular.W.y;
    float a2e2 = Observation.Angular.AE2;
    float d = Observation.Angular.Norm - a2e2;
    float carter = w * w + y * y * (d + a2e2 * y * y);
    if (d <= 0.0 || carter <= 0.0)
        return;

    float omega2 = 0.5 * (d + sqrt(d * d + 4.0 * a2e2 * carter));
    float b2 = carter / omega2;
    mediaEnvelope.Height = sqrt(b2);
    mediaEnvelope.Start = atan(y * sqrt(omega2 + a2e2 * y * y), w) / kPi;
    mediaEnvelope.MinRate = sqrt(omega2) / kPi;
    mediaEnvelope.MaxRate = sqrt(omega2 + a2e2 * b2) / kPi;
}

struct RayCoordinates
{
    vec4 Position;
    vec4 Covector;
    vec4 Tangent;
};

struct StreamKnot
{
    vec4 Point; //r，γ，绕y轴转过的角度，坐标时的径向部分
    float V; //ds/dγ
    float F; //l^μ p_μ
};

// 由径向积分的记录点 point、KS 系 chart 和径向分支 inward 求 ds/dγ 和 l^μ p_μ。
StreamKnot StreamKnotAt(vec4 point, float chart, bool inward)
{
    NearRayOrbit o = SharedRadialPlan.Orbit;
    float r = point.x;
    float rr = r * r + o.a * o.a;
    float mass = (r - o.Q2) * (abs(r) <= 100.0 ? 1.0 : TransportFade(r).x);
    float p = fma(o.E, r * r, o.a * fma(o.a, o.E, -o.L));
    float delta = rr - mass;
    float potential = fma(-delta, o.K, p * p);
    if (!StreamBounded && o.HasRoot && abs(r) <= 100.0)
    {
        float x = o.Side * (r - o.Root);
        p = fma(o.E * (r - o.Root), r + o.Root, o.RootP);
        potential = x * (o.Side * o.RootDerivative + x * (6.0 * o.E * o.E * o.Root * o.Root + o.B +
                         x * (4.0 * o.Side * o.E * o.E * o.Root + o.E * o.E * x)));
    }
    if (StreamBounded && (r == SharedRadialPlan.Bounds.x || r == SharedRadialPlan.Bounds.y))
        potential = 0.0;
    // 反向追光时γ在减小，往里走时ds/dγ为正。
    float v = (inward ? 1.0 : -1.0) * sqrt(max(0.0, potential));
    float f = abs(p - chart * v) > abs(p + chart * v) ? o.K / (p - chart * v) : (p + chart * v) / delta;
    return StreamKnot(point, v, f);
}

// 由径向和球面积分恢复 KS 系下的事件、协变动量和切向。
// 输入 knot 和 chart，返回 RayCoordinates，另由 polar 输出极向积分。
RayCoordinates StreamCoordinates(StreamKnot knot, float chart, out float polar)
{
    NearRayOrbit o = SharedRadialPlan.Orbit;
    float r = knot.Point.x;
    float rr = r * r + o.a * o.a;
    float rho = sqrt(rr);
    vec3 n, w;
    SharedAngularSample(Observation.Angular, knot.Point.y, n, w, polar);
    float cs = cos(knot.Point.z), sn = sin(knot.Point.z);//N和W还要绕y轴转过径向积分算出来的角度
    n = normalize(vec3(cs * n.x + sn * n.z, n.y, -sn * n.x + cs * n.z));
    w = vec3(cs * w.x + sn * w.z, w.y, -sn * w.x + cs * w.z);
    w -= dot(n, w) * n;

    float sigma = r * r + o.a * o.a * n.y * n.y;
    float p = fma(o.E, r * r, o.a * fma(o.a, o.E, -o.L));
    float pr = chart * (rr * knot.F - p);
    float radial = (r * pr - o.a * o.a * n.y * w.y) / sigma;
    vec4 P = vec4((w.x + radial * n.x) / rho, (r * w.y + pr * n.y) / sigma, (w.z + radial * n.z) / rho, -o.E);
    vec4 X = vec4(vec3(rho, r, rho) * n, knot.Point.w + o.a * o.a * o.E * polar);
    vec3 l = vec3((chart * r * n.x - o.a * n.z) / rho, chart * n.y, (chart * r * n.z + o.a * n.x) / rho);
    vec2 fade = TransportFade(r);
    float mass = (r - o.Q2) * fade.x;
    vec4 K = vec4(P.xyz, o.E) - (mass * knot.F / sigma) * vec4(l, -1.0);

    // 位置插值用坐标切线，径向速度从ds/dλ换回dr/dλ。
    vec3 radialAxis = vec3(r * n.x / rho, n.y, r * n.z / rho);
    K.xyz -= (fade.y / (2.0 + fade.y) * knot.V / sigma) * radialAxis;
    return RayCoordinates(X, P, K);
}

vec4 StreamHermite(vec4 a, vec4 b, vec4 da, vec4 db, float u)
{
    vec4 chord = b - a;
    return mix(a, b, u) + u * (1.0 - u) * mix(da - chord, chord - db, u);
}

// 取s=r+(w-1)/2，100Rs以内s=r。插值前先从坐标时中消掉随s线性变化的部分。
float StreamRadialLength(float r)
{
    return r + 0.5 * (TransportFade(r).x - 1.0);
}

// 径向插值的一阶导数。输入节点、KS系和是否用1/r。
// 返回(r或1/r，γ，方位角，径向坐标时+chart*s)对γ的导数。
vec4 StreamSlope(StreamKnot knot, float chart, bool inverseR)
{
    NearRayOrbit o = SharedRadialPlan.Orbit;
    float r = knot.Point.x;
    float rr = r * r + o.a * o.a;
    vec2 fade = TransportFade(r);
    float mass = (r - o.Q2) * fade.x;
    float dr = knot.V / (1.0 + 0.5 * fade.y);
    float dphi = o.a * (mass * knot.F - o.a * o.L) / rr;
    float dt = rr * knot.F + o.a * o.L - o.a * o.a * o.E;
    return vec4(inverseR ? -dr / (r * r) : dr, 1.0, dphi, dt);
}

// 同一组量对γ的二阶导数。令G=ds/dr，v=ds/dγ，F=(P+chart*v)/Δ。
// v²=R，故G·dv/dγ=2ErP-KΔ′/2。代入F得G·dF/dγ=chart*F*(2Er-Δ′F/2)。
// 下面的vSlope和fSlope都含这个G，最后再除。
vec4 StreamSecond(StreamKnot knot, float chart, bool inverseR)
{
    NearRayOrbit o = SharedRadialPlan.Orbit;
    float r = knot.Point.x;
    float rr = r * r + o.a * o.a;
    vec2 fade = abs(r) <= 100.0 ? vec2(1.0, 0.0) : TransportFade(r);
    float mass = (r - o.Q2) * fade.x;
    float massSlope = fade.x + (r - o.Q2) * fade.y;

    float deltaHalfSlope = r - 0.5 * massSlope;
    float p = fma(o.E, rr, -o.a * o.L);
    float vSlope = fma(2.0 * o.E * r, p, -deltaHalfSlope * o.K);
    float fSlope = chart * knot.F * fma(-deltaHalfSlope, knot.F, 2.0 * o.E * r);
    float dphi = o.a * (mass * knot.F - o.a * o.L) / rr;
    float d2phi = (o.a * (massSlope * knot.V * knot.F + mass * fSlope) - 2.0 * r * knot.V * dphi) / rr;
    float d2time = 2.0 * r * knot.V * knot.F + rr * fSlope;
    float g = 1.0 + 0.5 * fade.y;
    float dg = 0.5 * RadialFadeSecond(abs(r), TransportBoundary());
    float dr = knot.V / g;
    float d2r = (vSlope - dg * knot.V * dr) / (g * g);
    if (inverseR)
        d2r = (2.0 * dr * dr / r - d2r) / (r * r);
    return vec4(d2r, 0.0, d2phi / g, d2time / g);
}

// 输入两端节点a、b，KS系chart，径向分支inward和步内比例u，返回插值处的节点。
StreamKnot StreamInsidePanel(StreamKnot a, StreamKnot b, float chart, bool inward, float u)
{
    bool inverseR = min(a.Point.x, b.Point.x) > 0.0;//远处r随γ变得太快，改插1/r
    vec4 p = a.Point, q = b.Point;
    p.w += chart * StreamRadialLength(p.x);
    q.w += chart * StreamRadialLength(q.x);
    if (inverseR)
    {
        p.x = 1.0 / p.x;
        q.x = 1.0 / q.x;
    }
    float h = q.y - p.y;
    vec4 d0 = h * StreamSlope(a, chart, inverseR);
    vec4 d1 = h * StreamSlope(b, chart, inverseR);
    vec4 a0 = 0.5 * h * h * StreamSecond(a, chart, inverseR);
    vec4 a1 = 0.5 * h * h * StreamSecond(b, chart, inverseR);

    //用两端的二阶导数把三次Hermite插值补到五次
    vec4 correction = 3.0 * (q - p) - d0 - d1;
    float weight = u * (1.0 - u);
    vec4 point = StreamHermite(p, q, d0, d1, u) + weight * weight * mix(a0 + d0 - correction,
                                                                       a1 - d1 + correction, u);
    if (inverseR)
        point.x = 1.0 / point.x;
    point.w -= chart * StreamRadialLength(point.x);
    return StreamKnotAt(point, chart, inward);
}

//算两点间的仿射参数差。u=1/r满足u″=-κu，另取同一个方程的解G，G(0)=0，G′(0)=1
//这样(G/u)′=u0/u²，两边从0积到h就有∫r²dγ=r0*r1*G(h)
float AngularAffine(StreamKnot start, StreamKnot end, float polarDifference)
{
    NearRayOrbit o = SharedRadialPlan.Orbit;
    float h = end.Point.y - start.Point.y;
    vec2 u = 1.0 / vec2(start.Point.x, end.Point.x);
    vec2 kappa = -o.B - u * (1.5 * o.K + 2.0 * o.C * u);
    vec2 dk = (1.5 * o.K + 4.0 * o.C * u) * u * u * vec2(start.V, end.V);
    float x = h * h * (0.5 * (kappa.x + kappa.y) + 0.1 * h * (dk.x - dk.y));//κ按6t(1-t)加权平均再乘h²，t从0到1
    float g = h * (1.0 - x * (1.0 / 6.0 - x * (1.0 / 120.0 - x / 5040.0)));//G(h)近似为h*sinc(√x)
    return -start.Point.x * end.Point.x * g - o.a * o.a * polarDifference;
}

void StreamDraw(inout RayColor color, RayCoordinates a, RayCoordinates b, StreamKnot start, StreamKnot end,
                float polarDifference, bool outgoing, int crossings)
{
    vec4 delta = b.Position - a.Position;
    float r0 = start.Point.x;
    float r1 = end.Point.x;
    float ratio = 1.0;
    float affine;

    if (min(r0, r1) > 1.0 && max(r0, r1) <= 100.0 && SharedRadialPlan.Orbit.E != 0.0)
    {
        affine = AngularAffine(start, end, polarDifference);
        ratio = r1 / r0;
    }
    else
    {
        //用弦长和两端的切向估算仿射参数差
        vec3 change = b.Tangent.xyz - a.Tangent.xyz;
        float distance2 = dot(delta.xyz, delta.xyz);
        float average2 = 0.5 * (dot(a.Tangent.xyz, a.Tangent.xyz) + dot(b.Tangent.xyz, b.Tangent.xyz));
        affine = sqrt(distance2 / (average2 - dot(change, change) / 12.0));
    }

    vec4 left = -affine * a.Tangent - delta;
    vec4 right = delta + affine * b.Tangent;
    if (affine == 0.0)
        return;
    streamCurve.InverseStep = -1.0 / affine;
    streamCurve.Left = left;
    streamCurve.Right = right * (ratio * ratio);
    streamCurve.RelativeRadius = ratio - 1.0;

    //估算光线最多能弯出去多远。令k=u*(1-u)，R=mix(r0,r1,u)，则k*mix(r0²,r1²,u)/R²=k+(k*Δr/R)²
    float s = sqrt(ratio);
    float extra = (s - 1.0) / (s + 1.0);//|k*Δr/R|在u=1/(1+s)时最大
    vec3 extent = (0.25 + extra * extra) * max(abs(left.xyz), abs(right.xyz));
    streamCurve.AxialExtent = extent.y;
    streamCurve.PlanarExtent = length(extent.xz);
    ShadeMedia(color, a.Position, a.Covector, b.Position, b.Covector, r0, r1, outgoing, crossings);
}

//给定|y/r|，漏斗盘的半高除以r是1/r的凸函数，所以看两端就行
bool AngularDiskAt(float r, float n, float spin)
{
    float excess = r * n - iThinRs;
    if (iHopper <= 0.0)
        return excess <= -3.0 * iHopper;
    float threshold = excess + 3.0 * iHopper;
    return excess <= 0.0 ||
           threshold * threshold <= iHopper * iHopper * (r * r + spin * spin) * (1.0 - n * n);
}

bool AngularSupport(vec4 start, vec4 end)
{
    float lo = min(start.x, end.x);
    float hi = max(start.x, end.x);
    if (lo <= 0.0 || mediaEnvelope.Height == 0.0)
        return true;
    if (media.Disk && (iPhotonRingBoost > 0.0 || iPhotonRingColorTempBoost > 0.0)
        && lo < 1.6 + pow(abs(iSpin), 2.0 / 3.0))
        return true;

    //反向追光时γ为负，转得越快χ越小
    float upper = start.y * mediaEnvelope.MinRate;
    float lower = end.y * mediaEnvelope.MaxRate;
    float mid = mediaEnvelope.Start + 0.5 * (lower + upper);
    float halfSpan = 0.5 * (upper - lower);
    float distance = abs(mid - round(mid));//和最近一次过赤道相差的相位，以π为单位
    float spin = SharedRadialPlan.Orbit.a;
    float margin = 1.0 / 64.0;
    float minimum = mediaEnvelope.Height * sin(kPi * max(0.0, distance - halfSpan));
    if (media.Jet && lo <= (30.0 * max(iInterRadiusRs, 0.0)) + margin)
    {
        float maximum = mediaEnvelope.Height * sin(kPi * min(0.5, distance + halfSpan));
        //喷流在内外两个锥面之间，柱半径ρ²=(r²+a²)*(1-Ny²)
        float radialLower = lo * sqrt(max(0.0, 1.0 - maximum * maximum));
        float radialUpper = sqrt(max(0.0, (hi * hi + spin * spin) * (1.0 - minimum * minimum)));
        if (radialLower <= 1.3 * iInterRadiusRs + 0.25 * lo * maximum + 1.25 * margin &&
            radialUpper >= 0.7 * iInterRadiusRs + 0.15 * lo * minimum - 1.15 * margin)
            return true;
    }
    if (!media.Disk)
        return false;
    lo = max(lo, iInterRadiusRs);
    hi = min(hi, iOuterRadiusRs);
    if (lo > hi)
        return false;

    float n = max(0.0, minimum - margin / lo);
    return AngularDiskAt(lo, n, spin) || AngularDiskAt(hi, n, spin);
}

void ReadMedia(inout RayColor color)
{
    if (StreamPieceIndex == 0)
        return;

    StreamAngularInit();
    float speed = sqrt(max(0.0, Observation.Angular.Norm + Observation.Angular.AE2));
    int first = 0;
    for (int piece = 0; piece < StreamPieceIndex && color.Transmission > 0.0; ++piece)
    {
        uint tag = StreamPieces[piece];
        int last = int(tag & 255u);
        int crossings = int(tag >> 10);
        bool outgoing = (tag & 256u) != 0u;
        bool inward = (tag & 512u) != 0u;
        float chart = outgoing ? -1.0 : 1.0;
        bool live = false;
        StreamKnot start;
        RayCoordinates a;
        float polarStart;
        vec4 begin = StreamPoints[first];
        for (int i = first + 1; i < last && color.Transmission > 0.0; ++i)
        {
            vec4 finish = StreamPoints[i];
            if (!AngularSupport(begin, finish))
            {
                begin = finish;
                live = false;
                continue;
            }
            if (!live)
                start = StreamKnotAt(begin, chart, inward);
            StreamKnot end = StreamKnotAt(finish, chart, inward);
            float angle = abs(finish.y - begin.y) * speed + abs(finish.z - begin.z);
            float ratio = min(begin.x, finish.x) > 1.0 ? finish.x / begin.x : 1.0;
            //弯得厉害或两头的r差得多，就在中间多插几个点
            float effort = max(angle * 2.65, 0.75 * abs(log2(ratio)));
            int blocks = max(1, int(ceil(effort)));

            StreamKnot previous = start;//两段挨着时，上一段的终点就是这一段的第0个点
            for (int j = live ? 1 : 0; j <= blocks && color.Transmission > 0.0; ++j)
            {
                StreamKnot knot = end;
                if (j == 0)
                    knot = start;
                else if (j < blocks)
                {
                    float s = float(j) * sqrt(ratio);
                    float u = s / (float(blocks - j) + s);
                    knot = StreamInsidePanel(start, end, chart, inward, u);
                }
                float polar;
                RayCoordinates b = StreamCoordinates(knot, chart, polar);
                if (j != 0)
                    StreamDraw(color, a, b, previous, knot, polar - polarStart, outgoing, crossings);
                a = b;
                previous = knot;
                polarStart = polar;
            }
            live = true;
            start = end;
            begin = finish;
        }
        first = last;
    }
}

// 从像素反向追光并沿途累计辐射。
// 输入 FragUv、Resolution，场景与相机取自 uniform；
// 返回逸出方向、频移、区域状态、累计 RGBA、剩余透射率、观者类型和空间侧。
// 纯光路读取整段端点，有内容时读取同一计划的中间过程。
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
    RefineRadialBarrier = false;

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
    SeparatedRaySeed Seed;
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
    if (HasCausalCamera() && iCameraProjection.z == 0.0) Receiver.Polarization = 0;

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
        P_cov = GetInitialMomentum(ViewDirLocal, CameraToLocal, Lens, CameraGeo, CameraFrame_up,
                                   Receiver, Seed);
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
        P_cov = GetInitialMomentum(ViewDirLocal, CameraToLocal, Lens, CameraGeo, CameraFrame_up,
                                   Receiver, Seed);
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

        if (HasCausalCamera()) {
            // iCameraView 乘的是 (1,-x,-y,z)。时间定向反转时，D 也要随之反转。
            Screen = mat3(iCameraView[1].yzw, iCameraView[2].yzw, -iCameraView[3].yzw);
            TimeSign = iCameraView[0].x;
            D = -TimeSign * Screen * ViewDirLocal;
            InvGamma = iCameraProjection.z;
            V = sqrt(1.0 - InvGamma * InvGamma) * iCameraVelocity.yzw;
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
        if (Seed.Ready) Seed.W = RotateChartDirection(Seed.W, origin.Phase);
    }
    float E_conserved = -P_cov.w;

    // -------------------------------------------------------------------------
    // 初始合法性检查与终结半径
    // -------------------------------------------------------------------------
    float TerminationR = -1.0; 
    bool HasTerminationR = false;
    float CameraStartR = KerrSchildRadius(RayPosLocal, PhysicalSpinA, CurrentUniverseSign);
    CameraStartR = SeparatedStartRadius(CameraStartR, PhysicalSpinA, PhysicalQ2, Seed.Ready);
    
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
    
    // -------------------------------------------------------------------------
    // 阴影剔除逻辑
    // -------------------------------------------------------------------------

    BeginMedia();
    if (!MediaEnabled && !bIsNakedSingularity && CurrentUniverseSign > 0.0 && bShouldContinueMarchRay
        && iGrid == 0 && iWhitehole == 0 && iEnableShadowCulling == 1
        && IsCapturedByHorizon(X, P_cov, E_conserved, PhysicalSpinA, PhysicalQ2,
                               EventHorizonR, isoutgoing, Seed)) {
        bool HasDisk = media.Disk;
        bool HasJet = media.Jet;
        bool HasSurface = iDensestarsurfaceR != 0.0 || iUseImageDisk != 0;
        if (!HasDisk && !HasJet && !HasSurface) {
            // 提前剔除的光线没有执行积分，步数图取蓝色端点。
            if (iDEBUG == 3) return DebugColor(res, vec3(0.0, 0.0, 1.0));
            if (iDEBUG == 1) return DebugColor(res, vec3(0.0, 0.5, 0.0));
            res.AccumColor.a = 1.0;
            res.Status = 3.0;
            return res;
        }
        // 先绘制沿途内容；内缘以下沿用终结半径的延迟剔除流程。
        if (!HasSurface) {
            float SafeCullRadius = max(iInterRadiusRs, 1.05 * EventHorizonR);
            if (SafeCullRadius > TerminationR) {
                TerminationR = SafeCullRadius;
                HasTerminationR = true;
                bDeferredShadowCulling = true;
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
        TransportChart(X_ingoing, CurrentUniverseSign, P_cov_ingoing, CONST_M, PhysicalSpinA, PhysicalQ2, isoutgoing);
    }
    vec4 LastX_ingoing = X_ingoing;
    vec4 LastP_cov_ingoing = P_cov_ingoing;
    // ----------------------------------------
    KerrGeometry geo;
    ComputeRayGeometry(X.xyz, PhysicalSpinA, PhysicalQ2, CurrentUniverseSign, isoutgoing, geo);
    bool RestoreCameraConstants = geo.f <= 1.0 && !Seed.Ready && abs(iSpin) >= 0.5
        && iSpin * iSpin + iQ2 <= 1.0 && iSpin * iSpin + iQ2 >= 0.98
        && iEnableHeatHaze == 0 && iObserverMode == -1 && CameraStartR > 0.25 && CameraStartR < 0.9;
    if (RestoreCameraConstants) {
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
    vec4 RayTangent; RayTangent = RaiseIndex(P_cov, geo);
    float NextStep = 0.1 * length(vec2(length(X.xz) - abs(PhysicalSpinA), X.y)) / max(length(RayTangent) * iQuality, 1e-9);
    float IntegrationTolerance = max(1e-5 / pow(max(iQuality, 1.0), 4.0), 2e-8);


    //沿途有没有东西要画
    bool OrbitHasContent = iGrid == 1 || iUseImageDisk != 0 || iDensestarsurfaceR != 0.0
        || media.Disk || media.Jet;
    bool SharedActive = false;
    int SharedOutcome = 0, SharedCrossings = 0;
    float SharedEndSide = CurrentUniverseSign;
    BeginGridRadiusQueries();
    SharedRequest = OrbitHasContent;
    if (bShouldContinueMarchRay) {
        vec4 EndX = X, EndP = P_cov;
        bool EndOutgoing = isoutgoing;
        float EndSide = CurrentUniverseSign;
        int Crossings, Turns, AngularSteps;
        int Outcome = SeparatedFullEndpoint(EndX, EndP, EndOutgoing, EndSide,
            PhysicalSpinA, PhysicalQ2, E_conserved, geo, dot(geo.grad_r, RayTangent.xyz),
            HasTerminationR, TerminationR, TransportBoundary(), Seed, Crossings, Turns, AngularSteps);

        //看球面积分步数，球对称时有解析解，算0步
        if (iDEBUG == 3 && (Outcome == 1 || Outcome == 2)) {
            int Steps = SharedPlanReady ? Observation.Angular.Count : AngularSteps;
            float Heat = float(Steps) / (float(Steps) + 128.0);
            return DebugColor(res, vec3(Heat, 0.0, 1.0 - Heat));
        }
        int Offset = iWhitehole == 1 && !bIsNakedSingularity
                   ? Crossings + int(CameraStartR < InnerHorizonR) : 0;
        if (RadiusQueriesReady) {
            Observation.Boundary = TransportBoundary();
            Result = DrawGridRadiusQueries(Result, SharedRadialPlan.Orbit, HasTerminationR, TerminationR,
                                           Receiver.Energy, CurrentUniverseSign);
            bool Escaped = Outcome == 1 && Result.Transmission > 0.0;
            if (Escaped) RadiusFinishEndpoint(EndX, EndP, EndSide);
            vec3 Direction = Escaped ? LocalToWorldRot * normalize(-EndP.xyz) : vec3(0.0);
            return FinishRay(Result, Receiver, StokesQU, Escaped, Direction,
                             Escaped ? EndSide : CurrentUniverseSign, Offset, E_conserved);
        }
        RadiusQueries = false;
        if (MediaEnabled && SharedPlanReady) {
            Observation.Boundary = TransportBoundary();
            media.Receiver = Receiver;
            media.PolarizationX = WP_CamX;
            media.PolarizationY = WP_CamY;
            media.Stokes = StokesQU;
            media.DiskArgument = DiskArgument;
            media.PeakTemperature = PeakTemperature;
            media.DiskPhase = RayMarchPhase;
            media.JetPhase = RayMarchPhase;
            media.ShellAngle = 0.0;
            ReadMedia(Result);

            bool Escaped = Outcome == 1 && Result.Transmission > 0.0;
            if (Escaped) SharedFinishEndpoint(EndX, EndP, EndSide);
            if (iDEBUG == 1 && Outcome == 2)
                Result.Radiance += Result.Transmission * vec3(0.0, 0.3, 0.3);
            vec3 Direction = Escaped ? LocalToWorldRot * normalize(-EndP.xyz) : vec3(0.0);
            return FinishRay(Result, Receiver, media.Stokes, Escaped, Direction,
                             Escaped ? EndSide : CurrentUniverseSign, Offset, E_conserved);
        }

        MediaEnabled = false;
        if (OrbitHasContent && SharedPlanReady) {
            Observation.Boundary = TransportBoundary();
            SharedCursorBegin();
            SharedActive = true;
            SharedOutcome = Outcome; SharedCrossings = Crossings; SharedEndSide = EndSide;
        } else if (!SharedRequest && (Outcome == 1 || Outcome == 2)) {
            if (iDEBUG == 1 && Outcome == 2) {
                vec3 Reason = bDeferredShadowCulling ? vec3(0.0, 0.5, 0.0) : vec3(0.0, 0.3, 0.3);
                return DebugColor(res, Result.Radiance + Reason);
            }
            vec3 Direction = Outcome == 1 ? LocalToWorldRot * normalize(-EndP.xyz) : vec3(0.0);
            return FinishRay(Result, Receiver, StokesQU, Outcome == 1, Direction, EndSide, Offset, E_conserved);
        }
    }
    NearVolumeState NearStream;
    bool StopOnRegionReturn = SharedActive && SharedRadialPlan.RegionReturn;
    bool LeftStartRegion = false;
    int StartRayRegion = SharedRayRegion(geo.r, dot(geo.grad_r, RayTangent.xyz), HorizonRadii);
    float NearBoundary = NearRayBoundary(PhysicalSpinA, PhysicalQ2);
    if (bShouldContinueMarchRay && !SharedActive) {
        BeginNearVolume(X, P_cov, E_conserved, PhysicalSpinA, PhysicalQ2, NearBoundary, isoutgoing,
                        CurrentUniverseSign, dot(geo.l_up, P_cov), Seed, NearStream);
        StopOnRegionReturn = OrbitHasContent && NearStream.RegionReturn;
    }
    while (bShouldContinueMarchRay)
    {
        vec4 LastX, LastP_cov;
        KerrGeometry finalGeo;
        float AffineStep;
        //按光线经过的顺序画网格、盘、喷流和致密星表面
        if (SharedActive) {
            if (!SharedCursorNext()) {
                bShouldContinueMarchRay = false;
                bWaitCalBack = SharedOutcome == 1;
                if (iDEBUG == 1 && !bWaitCalBack && !bDeferredShadowCulling)
                    Result.Radiance += Result.Transmission * vec3(0.0, 0.3, 0.3);
                if (bWaitCalBack) {
                    SharedFinishEndpoint(X, P_cov, SharedEndSide);
                    isoutgoing = false; 
                    CurrentUniverseSign = SharedEndSide;
                    X_ingoing = X; 
                    P_cov_ingoing = P_cov;
                    DistanceToBlackHole = length(X.xyz);
                    universeoffset = SharedCrossings + int(CameraStartR < InnerHorizonR);
                }
                break;
            }
            if (StopOnRegionReturn) {
                int region = SharedRayRegion(Observation.Last.R, Observation.Last.V, HorizonRadii);
                if (LeftStartRegion && region == StartRayRegion) {
                    bShouldContinueMarchRay = false; bWaitCalBack = false;
                }
                LeftStartRegion = LeftStartRegion || region != StartRayRegion;
            }
            LastX=SharedX0; LastP_cov=SharedP0; X=SharedX1; P_cov=SharedP1;
            AffineStep=SharedAffine; isoutgoing=SharedOutgoing;
            CurrentUniverseSign = SharedRadii.y < 0.0 ? -1.0 : 1.0;
            geo.r=SharedRadii.x; geo.r2=geo.r*geo.r;
            finalGeo.r=SharedRadii.y; finalGeo.r2=finalGeo.r*finalGeo.r;
            if (Count==0) lastR=geo.r;
            universeoffset=Observation.Crossings+int(CameraStartR<InnerHorizonR);
            LastX_ingoing = LastX; LastP_cov_ingoing = LastP_cov;
            if (isoutgoing) TransportChart(LastX_ingoing,sign(geo.r),LastP_cov_ingoing,CONST_M,PhysicalSpinA,PhysicalQ2,true);
        } else {
            // 计划不可用时，继续使用分离变量后备积分。
            DistanceToBlackHole = length(X.xyz);
            bool enteringBoundary = Count == 0 && dot(X.xyz, RayTangent.xyz) > 0.0;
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


            float CurrentDr = NearVolumeRadial(NearStream.Ray, NearStream.Orbit).y
                / (geo.r2 + PhysicalSpinA * PhysicalSpinA * NearStream.Ray.N.y * NearStream.Ray.N.y);
            shiftinout = false;

            if (Count > 0 && CurrentDr * LastDr < 0.0) RadialTurningCounts++;
            if (Count==0) lastR = geo.r;

            float RadialP = E_conserved * (geo.r * geo.r + PhysicalSpinA * PhysicalSpinA)
                          - PhysicalSpinA * NearStream.Constants.y;
            bool ChangeChart = abs(geo.r) > 100.0 ? isoutgoing
                : RadialP * CurrentDr * (isoutgoing ? -1.0 : 1.0) > 0.0;
            if (ChangeChart) {
                TransportChart(X, CurrentUniverseSign, P_cov, CONST_M, PhysicalSpinA, PhysicalQ2, isoutgoing);
                isoutgoing = !isoutgoing;
                ComputeGeometryScalars(X.xyz, PhysicalSpinA, PhysicalQ2, TransportFade(geo.r).x,
                                       CurrentUniverseSign, isoutgoing, geo);
                ComputeRadialGradient(X.xyz, geo);
                RayTangent = RaiseIndex(P_cov, geo);
                shiftinout = true;
            }
            LastDr = CurrentDr;

            if(geo.r < InnerHorizonR && lastR > InnerHorizonR) bEscapeInHorizon = true;    //检测穿进(追踪方向)内视界   
            if(geo.r < EventHorizonR && lastR > EventHorizonR) bEscapeOutHorizon = true;   //检测穿进(追踪方向)外视界   

            if(iWhitehole == 1 && !bIsNakedSingularity && geo.r < InnerHorizonR && lastR > InnerHorizonR) universeoffset++;    

            // 未启用回区截止时，保留原三次折返上限。
            if (RadialTurningCounts > 2 && (!StopOnRegionReturn || !LeftStartRegion))
            {
                bShouldContinueMarchRay = false; bWaitCalBack = false;
                if (iDEBUG == 1) Result.Radiance += vec3(0.3, 0.0, 0.3) * Result.Transmission;
                break;//识别剔除束缚态光子轨道
            }

        

            LastX = X;
            LastP_cov=P_cov;
            LastX_ingoing = X_ingoing;
            LastP_cov_ingoing = P_cov_ingoing; // [新增] 缓存步进前的协变四动量
            // --------------------------------------------------

        
            StepNearVolume(X, P_cov, PhysicalSpinA, PhysicalQ2, isoutgoing, max(IntegrationTolerance * 0.01, 2e-9),
                NextStep, NearStream, CurrentUniverseSign, RayTangent, AffineStep, finalGeo);
            if (NearStream.Singular) { bShouldContinueMarchRay = false; bWaitCalBack = false; break; }
            if (StopOnRegionReturn) {
                int region = SharedRayRegion(finalGeo.r, NearVolumeRadial(NearStream.Ray, NearStream.Orbit).y, HorizonRadii);
                if (LeftStartRegion && region == StartRayRegion) {
                    bShouldContinueMarchRay = false; bWaitCalBack = false;
                }
                LeftStartRegion = LeftStartRegion || region != StartRayRegion;
            }
        }
        // 回放的完整端点与后备积分共用以下沿途绘制。
        float dLambda = -AffineStep * iQuality;


        // 大概在这里分界，上面的内容基本上对 inout 不敏感，比如半径。

        // 将步进结果转换为统一的 Ingoing 系供后续渲染

        //获取当前步在 Ingoing 系下的状态
        X_ingoing = X;
        P_cov_ingoing = P_cov;
        if (isoutgoing) {
            TransportChart(X_ingoing, CurrentUniverseSign, P_cov_ingoing, CONST_M, PhysicalSpinA, PhysicalQ2, isoutgoing);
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
                        CurrentUniverseSign,-dLambda/iQuality,ShowInnerGrid,SharedActive,vec2(lastR,geo.r));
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
        float Heat = float(Count) / (float(Count) + 128.0);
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
