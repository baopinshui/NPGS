#ifndef NPGS_BLACK_HOLE_SINGLE_PARAMETERS
#define NPGS_BLACK_HOLE_SINGLE_PARAMETERS

layout(set = 0, binding = 0) uniform GameArgs
{
    vec2 iResolution;
    float iFovRadians;
    float iTime;
    float iGameTime;
    float iTimeDelta;
    float iTimeRate;
};

layout(set = 0, binding = 1) uniform BlackHoleArgs
{
    mat4x4 iInverseCamRot;
    vec4
        iBlackHoleRelativePosRs; //黑洞在相机系下位置。单位倍Rs。三维观者模式下直接传入相机三维坐标，着色器会自动将传入的三维信息解析为in/out的空间部分；四维情况下需要传入iCamDataCoordisOutgoing对应的系下的空间坐标。
    vec4 iBlackHoleRelativeDiskNormal; //黑洞在相机系下吸积盘法向兼自旋正方向。单位倍Rs
    vec4 iBlackHoleRelativeDiskTangen; //黑洞在相机系下吸积盘切向。单位倍Rs

    vec4 iCameraVelocity; // 普通模式为坐标三速；新接口为桥接 boost 的单位法向轴。

    vec4 ie1_up; //mode=-1 的原始 E_x；新接口保持标架因果类型，由 CameraView 处理镜头。
    vec4 ie2_up; //四维相机数据（在mode=-1被使用
    vec4 ie3_up; //新接口类空相机的 E_z 为类时；类时相机则为类空。
    vec4 iU_up; // 机身单位四速；桥接 boost 另行应用。

    mat4x4 iCameraView; // 镜头的机身系数；类空为 -cU/缩放R/缩放V/缩放H
    vec4 iCameraProjection; // x:类空双曲视场, y:c或时间定向, z:桥接1/gamma, sign(w):机身U²；abs(w)≥2 启用 RayFrame，3 时 iBlackHoleRelativePosRs.w 传 r−1/2

    mat4x4 iCameraRayFrame; // 每列为一根标架轴的 (W,E)，CPU 用 double 消去径向大分量。
    vec4 iCameraRadialFrame; // 与 iCameraRayFrame 同列序的 dr/dlambda。
    int iCamDataCoordisOutgoing; //1代表上述相机和标架信息在outgoing系，0代表ingoing

    int iDEBUG;
    int iPrepass; //使用低分辨率插值
    int iWhitehole; //最大延拓
    int iInWhichUniverse; //当前最大延拓宇宙编号.分界是II区上边界，即应该在向内进入内视界切换
    int iGrid; //绘制网格
    int iEnableHeatHaze; //热折射
    int iEnableShadowCulling; //剔除
    int iObserverMode; //观者模式，0静态，1落体，2/3正向/反向使用外传相机三维平直坐标速度，自动解析为ingoing分量或outgoing分量；-1使用外部传入的四维相机数据而非三维的。
    int iPolarization; //输出偏振
    int iUseImageDisk; //在赤道展示图片

    float iQuality;

    float iUniverseSign; //相机所在空间侧。 +1.0正宇宙  -1.0反宇宙

    float
        iBlackHoleTime; //时间。单位 c*s/Rs。三维观者模式下直接传入世界时间，着色器会自动将传入的值解析为in/out ks系的t；四维情况下需要传入iCamDataCoordisOutgoing对应的系下的无穷远坐标时。
    float iBlackHoleMassSol; //质量，单位倍太阳质量
    float iSpin; //无量纲自旋a*
    float iQ2; //无量纲电荷Q*

    float iMu; //吸积物质比荷
    float iAccretionRate; //吸积率 单位倍爱丁顿吸积率

    float iBackShiftMax; //背景最大频移

    float iDensestarsurfaceR; //致密星表面半径。非0值为启用。单位倍Rs
    float iDensestarBlackbodyIntensityExponent; //致密星表面温度——黑体颜色指数
    float iDensestarRedShiftColorExponent; //致密星表面频移——温度指数
    float iDensestarRedShiftIntensityExponent; //致密星表面频移——亮度指数
    float iDensestarBrightmut; //致密星表面亮度乘数

    float iInterRadiusRs; //吸积盘内半径。单位倍Rs
    float iOuterRadiusRs; //吸积盘外半径。单位倍Rs
    float iThinRs; //吸积盘半厚度。单位倍Rs
    float iHopper; //吸积盘厚度随半径增加斜率
    float iBrightmut; //吸积盘亮度乘数
    float iDarkmut; //吸积盘不透明度乘数
    float iReddening; //吸积盘红化系数
    float iSaturation; //吸积盘饱和度
    float iBlackbodyIntensityExponent; //吸积盘温度——黑体颜色指数
    float iRedShiftColorExponent; //吸积盘频移——温度指数
    float iRedShiftIntensityExponent; //吸积盘频移——亮度指数
    float iImageRotationSpeed; //图片整体自转角速度

    float iPolarizationAngle; //偏振片模式偏振片角度

    float iHeatHaze; //热气流扰动强度
    float iBackgroundBrightmut; //背景亮度乘数

    float iPhotonRingBoost; //光子环亮度增亮
    float iPhotonRingColorTempBoost; //光子环颜色增蓝
    float iBoostRot; //增强在自旋非0的非对称程度
    //吸积盘的亮度限制貌似写死2.2了
    //应该添加背景的频移 亮度和颜色限制系数

    float iJetRedShiftIntensityExponent; //喷流频移——亮度指数
    float iJetBrightmut; //喷流亮度乘数
    float iJetSaturation; //喷流饱和度
    float iJetShiftMax; //喷流蓝移限制

    float iBlendWeight; //TAA前后帧混合权重。
};


// 每次调用设置具名物体参数；材质 uniform 的字段及布局保持原样。
float SingleSpin;
float SingleChargeSquared;
float SingleMassSol;
float SingleQuality;
float SingleFadeRadius;
float SingleAnimationTime; // 材质和网格共用的时间原点，光线事件仍记录相对时间。
int SingleExtension;
int SingleUniverse;
int SingleGrid;
int SingleDebug;
// 分离变量的沿途材质与出口共用坐标时积分，独立显示也需要它。
#if defined(NPGS_BH_DISPLAY_ONLY) && !defined(NPGS_BH_SEPARATED)
const bool SingleFullEvent = false;
#else
const bool SingleFullEvent = true;
#endif

void SetSingleParameters(float spin, float chargeSquared, float massSol, float quality,
                         int universe, int extension, int grid, int debug, float fadeRadius)
{
    SingleSpin = spin;
    SingleChargeSquared = chargeSquared;
    SingleMassSol = massSol;
    SingleQuality = quality;
    SingleUniverse = universe;
    SingleExtension = extension;
    SingleGrid = grid;
    SingleDebug = debug;
    SingleFadeRadius = fadeRadius;
}

void InitializeSingleParameters()
{
    SingleAnimationTime = iBlackHoleTime;
    SetSingleParameters(iSpin, iQ2, iBlackHoleMassSol, iQuality, iInWhichUniverse,
                        iWhitehole, iGrid, iDEBUG, 0.0);
}

#define iSpin SingleSpin
#define iQ2 SingleChargeSquared
#define iBlackHoleMassSol SingleMassSol
#define iQuality SingleQuality
#define iWhitehole SingleExtension
#define iInWhichUniverse SingleUniverse
#ifdef NPGS_BH_GRID_MODE
#define iGrid NPGS_BH_GRID_MODE
#else
#define iGrid SingleGrid
#endif
#define iDEBUG SingleDebug

#endif
