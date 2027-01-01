#include "../Materials/DenseStarSurface.glsl"
#include "MaterialTransmission.glsl"
// 两种单洞传播核心提供沿途事件和协变动量。采样相位、辐射与透射率在材质中累积。
#ifndef NPGS_BLACK_HOLE_MATERIALS
#define NPGS_BLACK_HOLE_MATERIALS
#include "MaterialConfig.h"
#include "../Common/Radiometry.h"
#include "../BlackHole_background_shift.glsl"


float SingleMaterialTime(float offset)
{
    return SingleAnimationTime + offset;
}

// 与沿途动量共用归一化；旧相机仍采用单位观测能量。
float MaterialObserverEnergy()
{
#ifdef NPGS_BH_CAUSAL_CAMERA
    return CameraObserverEnergy;
#else
    return 1.0;
#endif
}

float LegacyMaterialFrequency(float emitterEnergy)
{
#ifdef NPGS_BH_CAUSAL_CAMERA
    if (UsesSignedRayEnergy())
        return abs(CameraObserverEnergy) / max(1e-6, abs(emitterEnergy));
#endif
    return 1.0 / max(1e-6, emitterEnergy);
}


#include "DenseSurfacePath.glsl"

#if NPGS_BH_LEGACY_MATERIALS

// Front material remains fully sampled. In the obscured tail, interpolate
// extinction over longer segments while preserving nonzero transmission.
float LegacyTailStepRatio()
{
#ifdef NPGS_BH_SEPARATED_MEDIA
    if (MaterialTransmission >= 0.01)
        return 1.0;
#endif
    float depth = -log(max(MaterialTransmission, 1e-38));
    return mix(1.0, 16.0, smoothstep(4.605170186, 9.210340372, depth));
}

vec4 LegacyTailTransfer(vec4 sampleColor, float baseStep, float ratio, out float survival)
{
    vec4 base = sampleColor * baseStep;
    float opacity = max(base.a, 0.0);
    // A sparse tail sample is an extinction estimate, not an opaque surface.
    // Continue the cell optical depth with its tangent above alpha=0.5.
    float depth = opacity < 0.5 ? -log(1.0 - opacity)
        : 0.69314718056 + 2.0 * (opacity - 0.5);
    survival = exp(-depth * ratio);
    float cellAbsorption = 1.0 - exp(-depth);
    float integral = cellAbsorption > 1e-5 ? (1.0 - survival) / cellAbsorption : ratio;
    return vec4(base.rgb * integral, 1.0 - survival);
}


// 9月18日留档的完整材质，保留旧温度、密度、频移和采样规则。
#define JET_LENGTH_RS (30.0 * max(iInterRadiusRs, 0.0))
float JetEnvelopeRadius()
{
    return 1.3 * max(iInterRadiusRs, 0.0) + 0.25 * JET_LENGTH_RS;
}

bool JetIsVisible()
{
    return iAccretionRate >= 1e-2 && iJetBrightmut > 0.0;
}

#ifdef NPGS_BH_SEPARATED_MEDIA
// 按固有长度推进。|x| 在 1～12 Rs 内时基准步长恒定，外侧按原规则平滑增大。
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

// 旧盘的波臂跨一个倍频，厚度与主螺线跨两个倍频。
// 保留两端权重及乘法顺序。只有两倍频带可能存在一个完整的中间层。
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
#else
// 哈密顿版沿用原有的可变频带噪声。
#define OneOctaveNoise GenerateAccretionDiskNoise
#define TwoOctaveNoise GenerateAccretionDiskNoise
#endif

vec4 DiskColor(vec4 BaseColor, vec4 RayPos, vec4 LastRayPos,
               vec4 iP_cov, vec4 lastiP_cov, float iE_obs,
               float InterRadius, float OuterRadius, float Thin, float Hopper, float Brightmut, float Darkmut, float Reddening, float Saturation, float DiskTemperatureArgument,
               float BlackbodyIntensityExponent, float RedShiftColorExponent, float RedShiftIntensityExponent,
               float PeakTemperature, float ShiftMax,
               float R_Start, float R_End, float PhysicalSpinA, 
               float PhysicalQ2, bool isoutgoing,
               float ThetaInShell,
               inout float RayMarchPhase,
               vec2 WP_CamX, vec2 WP_CamY, inout vec2 StokesQU
               ) 
{
    vec4 CurrentResult = BaseColor;
    if (DensePath.Active && (!DensePath.Outside || DensePath.Limit <= 0.0)) return BaseColor;
    //第一次剔除
#ifdef NPGS_BH_SEPARATED_MEDIA
    // 以弦段剔除时，包络需计入有理曲线偏离弦段的上界。
    float MaxDiskHalfHeight = Thin + max(0.0, Hopper * OuterRadius) + 2.0 + streamCurve.AxialExtent;
#else
    float MaxDiskHalfHeight = Thin + max(0.0, Hopper * OuterRadius) + 2.0; 
#endif
    if (LastRayPos.y > MaxDiskHalfHeight && RayPos.y > MaxDiskHalfHeight) return BaseColor;//从盘面上下掠过
    if (LastRayPos.y < -MaxDiskHalfHeight && RayPos.y < -MaxDiskHalfHeight) return BaseColor;

    if (max(R_Start, R_End) < InterRadius * 0.9) return BaseColor;
    vec2 P0 = LastRayPos.xz;
    vec2 P1 = RayPos.xz;
    vec2 V  = P1 - P0;
    float LenSq = dot(V, V);
    float t_closest = (LenSq > 1e-8) ? clamp(-dot(P0, V) / LenSq, 0.0, 1.0) : 0.0;
    vec2 ClosestPoint = P0 + V * t_closest;
#ifdef NPGS_BH_SEPARATED_MEDIA
    if (dot(ClosestPoint, ClosestPoint) > (OuterRadius * 1.1 + streamCurve.PlanarExtent)
                                        * (OuterRadius * 1.1 + streamCurve.PlanarExtent))
        return BaseColor;
#else
    if (dot(ClosestPoint, ClosestPoint) > (OuterRadius * 1.1) * (OuterRadius * 1.1)) return BaseColor;//与赤道交点过远
#endif

    vec3 StartPos = LastRayPos.xyz; 
    vec3 EndPos   = RayPos.xyz;
    vec3 ChordDelta = EndPos - StartPos;
    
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



    // 将原本的 StepLength 依赖彻底替换为计算出的物理固有距离
    float TotalDist = proper_dist; 
    float TraveledDist = 0.0;
    vec2 occupied = vec2(0.0, TotalDist);
    // In the inner 12 Rs the legacy sampler has constant proper spacing for
    // |x| >= 1. Its phase can cross any number of empty slab cells analytically.
    if (!DensePath.Hit && dot(ClosestPoint, ClosestPoint) >= 1.0
        && max(dot(StartPos, StartPos), dot(EndPos, EndPos)) <= 144.0)
    {
        float rho = Hopper >= 0.0 ? sqrt(max(dot(P0,P0), dot(P1,P1))) : length(ClosestPoint);
#ifdef NPGS_BH_SEPARATED_MEDIA
        float height = max(1e-6, Thin + max(0.0, (rho - 3.0) * Hopper))
                     + streamCurve.AxialExtent + abs(Hopper) * streamCurve.PlanarExtent;
#else
        float height = max(1e-6, Thin + max(0.0, (rho - 3.0) * Hopper));
#endif
        if (ChordDelta.y != 0.0)
        {
            vec2 cut = (vec2(-height, height) - StartPos.y) / ChordDelta.y;
            occupied = clamp(vec2(min(cut.x,cut.y),max(cut.x,cut.y)),0.0,1.0) * TotalDist;
        }
        else if (abs(StartPos.y) > height) occupied = vec2(TotalDist);
    }

#ifdef NPGS_BH_SEPARATED_MEDIA
    // 盘形 F(u) 的径向参数满足 r-r_in = b*u + (w-b)*u²，其中 w 是盘宽，b = min(10, w)。
    // u*F 和 u²*F 分别不超过 0.474562、0.290705，内云的相应上界为 2/(3*sqrt(15))。
    // ρ <= r+|a|。只筛掉弦高界之外的取样，不改变任何一格的推进或剩余相位。
    float width = max(1e-6, OuterRadius - InterRadius);
    float baseHeight = max(0.0, Thin) + max(max(0.0, -3.0 * Hopper),
        Hopper * (InterRadius + abs(PhysicalSpinA) - 3.0));
    float rise = 0.291 * width + 0.184 * min(10.0, width);
    float maxHeight = max(1e-6, baseHeight + max(0.0, Hopper) * rise);
    float roof = (maxHeight + streamCurve.AxialExtent) * 1.0001;
#endif

    int SafetyLoopCount = 0;
    const int MaxLoops = 114514; 
    
    while (TraveledDist < TotalDist && SafetyLoopCount < MaxLoops)
    {
        if (MaterialIsOpaque()) break;
        SafetyLoopCount++;

        vec3 CurrentPos = mix(StartPos, EndPos, clamp(TraveledDist / max(1e-9, TotalDist), 0.0, 1.0));
#ifdef NPGS_BH_SEPARATED_MEDIA
        float StepSize = MediaCellLength(CurrentPos, OuterRadius);
#else
        float DistanceToBlackHole = length(CurrentPos); 
        
        float SmallStepBoundary = max(OuterRadius, 12.0);
        float StepSize = 1.0; 
        //吸积盘的噪声频率越中心越高，这需要子采样步长越中心越小
        StepSize *= 0.15 + 0.25 * min(max(0.0, 0.5 * (0.5 * DistanceToBlackHole / max(10.0 , SmallStepBoundary) - 1.0)), 1.0);
        if ((DistanceToBlackHole) >= 2.0 * SmallStepBoundary) StepSize *= DistanceToBlackHole;
        else if ((DistanceToBlackHole) >= 1.0 * SmallStepBoundary) StepSize *= ((1.0 + 0.25 * max(DistanceToBlackHole - 12.0, 0.0)) * (2.0 * SmallStepBoundary - DistanceToBlackHole) + DistanceToBlackHole * (DistanceToBlackHole - SmallStepBoundary)) / SmallStepBoundary;
        else StepSize *= min(1.0 + 0.25 * max(DistanceToBlackHole - 12.0, 0.0), DistanceToBlackHole);
        
        StepSize = max(0.01, StepSize);
#endif
        float BaseStepSize = StepSize;
        float TailStepRatio = LegacyTailStepRatio();
        StepSize *= TailStepRatio;

        float DistToNextSample = RayMarchPhase * StepSize;
        float NextTarget = min(TotalDist, TraveledDist + DistToNextSample);
        float emptyEnd = TraveledDist < occupied.x ? occupied.x
            : TraveledDist >= occupied.y ? TotalDist : TraveledDist;
        if (NextTarget + StepSize < emptyEnd)
        {
            // Leave the boundary cell to the ordinary sampler, including a
            // possibly zero remaining phase at the following geodesic step.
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
            RayMarchPhase = max(0.0, RayMarchPhase - (TotalDist - TraveledDist) / StepSize);
            TraveledDist = TotalDist;
            if (DensePath.Hit)
            {
                StepSize *= 1.0 - RayMarchPhase;
                TailStepRatio = StepSize / BaseStepSize;
                SamplePos = EndPos;
                shouldSample = StepSize > 0.0;
            }
        }

#ifdef NPGS_BH_SEPARATED_MEDIA
        if (shouldSample && (DensePath.Hit || abs(SamplePos.y) <= roof))
#else
        if (shouldSample)
#endif
        {
            float TimeInterpolant = min(1.0, TraveledDist / max(1e-9, TotalDist));
            float CurrentRayTimeLag = mix(StartTimeLag, EndTimeLag, TimeInterpolant);
#ifdef NPGS_BH_SEPARATED_MEDIA
            // 固有长度决定采样相位，用同一坐标片内的有理三次曲线恢复四维事件。
            vec4 Sample_X = StreamMaterialPoint(vec4(SamplePos, CurrentRayTimeLag), TimeInterpolant);
#else
            //子采样的插值是线性的
            vec4 Sample_X = vec4(SamplePos, CurrentRayTimeLag);
#endif
            if (DensePath.Hit)
                Sample_X = DensePathPoint(TimeInterpolant * DensePath.Limit);
            // The two Kerr-Schild charts differ by an azimuthal rotation and a
            // time shift. Radius, axial height and cylindrical radius are invariant.
            SamplePos = Sample_X.xyz;
            float PosR = KerrSchildRadius(SamplePos, PhysicalSpinA, 1.0);
            float PosY = SamplePos.y;
            
            float GeometricThin = Thin + max(0.0, (length(SamplePos.xz) - 3.0) * Hopper);//漏斗形状大致轮廓
#ifdef NPGS_BH_SEPARATED_MEDIA
            // GeometricThin >= Thin，内云的半厚度不会超过非负的几何半厚度。
            float UnionBound = max(GeometricThin * 1.5, 0.0);//1.5为厚度扰动留余地
#else
            float InterCloudEffectiveRadius = (PosR - InterRadius) / min(OuterRadius - InterRadius, 12.0);//内层整体自转云轮廓
            float InnerCloudBound = max(GeometricThin, Thin * 1.0) * max(0.0, 1.0 - 5.0 * pow(InterCloudEffectiveRadius, 2.0));
            float UnionBound = max(GeometricThin * 1.5, max(0.0, InnerCloudBound));//1.5为厚度扰动留余地
#endif

            if (abs(PosY) < UnionBound && PosR < OuterRadius && PosR > InterRadius)//再剔除
            {
                 

                 float NoiseLevel = max(0.0, 2.0 - 0.6 * GeometricThin);
                 float x = (PosR - InterRadius) / max(1e-6, OuterRadius - InterRadius);
                 float a_param = max(1.0, (OuterRadius - InterRadius) / 10.0);
                 float EffectiveRadius = (2.0 * a_param * x)
                     / (1.0 + sqrt(1.0 + 4.0 * a_param * (a_param - 1.0) * x));
                 
                 float DenAndThiFactor = Shape(EffectiveRadius, 0.9, 1.5);//这个曲线在漏斗基础上控制形状曲线
#ifdef NPGS_BH_SEPARATED_MEDIA
                 float InterCloudEffectiveRadius = (PosR - InterRadius) / min(OuterRadius - InterRadius, 12.0);//内层整体自转云轮廓
                 float InnerCloudBound = max(GeometricThin, Thin * 1.0) * max(0.0, 1.0 - 5.0 * pow(InterCloudEffectiveRadius, 2.0));
#endif
                 float ThicknessCap = max(1e-6, GeometricThin * DenAndThiFactor);
                 if (abs(PosY) < max(ThicknessCap, InnerCloudBound)) {
#ifdef NPGS_BH_SEPARATED_MEDIA
                     vec4 Sample_P_cov = StreamMaterialCovector(Sample_X, RayPos - LastRayPos, TimeInterpolant,
                         iP_cov.w, PosR, PhysicalSpinA, PhysicalQ2, isoutgoing);
                     if (isoutgoing)
                         TransportChartAtRadius(Sample_X, PosR, Sample_P_cov, 0.5, PhysicalSpinA, PhysicalQ2, true);
#else
                     vec4 Sample_P_cov = mix(lastiP_cov, iP_cov, TimeInterpolant);
                     if (isoutgoing)
                         transformKerrSchild_YSpin(Sample_X, 1.0, Sample_P_cov, 0.5, PhysicalSpinA, PhysicalQ2, true);
#endif
                     SamplePos = Sample_X.xyz;
                     float EmissionTime = SingleMaterialTime(Sample_X.w);
                     float RotPosR_ForThick = PosR + 0.25 / 3.0 * EmissionTime;
                     float PosLogTheta_ForThick = Vec2ToTheta(SamplePos.zx, vec2(cos(-2.0 * log(max(1e-6, PosR))), sin(-2.0 * log(max(1e-6, PosR)))));
#ifdef NPGS_BH_SEPARATED_MEDIA
                     float ThickNoise = 0.0;
                     // 仅内云可见时，扰动厚度只影响顶视修正的混合权重。
                     // g<=1 时厚度/密度<=1；g>=2 且密度不触底时该比值>=2*0.76。
                     // 两端分别钳为常数 0.3 和 0，省去未被使用的厚度噪声。
                     bool needsThickness = abs(PosY) < ThicknessCap ||
                         (GeometricThin > 1.0 && (GeometricThin < 2.0 || DenAndThiFactor < 1e-6));
                     if (GeometricThin < 3.0 && needsThickness)
                         ThickNoise = TwoOctaveNoise(vec3(1.5 * PosLogTheta_ForThick, RotPosR_ForThick, 0.0),
                             -0.7 + NoiseLevel, 1.3 + NoiseLevel, 80.0);
#else
                     float ThickNoise = GenerateAccretionDiskNoise(vec3(1.5 * PosLogTheta_ForThick, RotPosR_ForThick, 0.0), -0.7 + NoiseLevel, 1.3 + NoiseLevel, 80.0);//噪声层级是对数增长的
#endif
                     float PerturbedThickness = max(1e-6, GeometricThin * DenAndThiFactor * (0.4 + 0.6 * clamp(GeometricThin - 0.5, 0.0, 2.5) / 2.5 + (1.0 - (0.4 + 0.6 * clamp(GeometricThin - 0.5, 0.0, 2.5) / 2.5)) * SoftSaturate(ThickNoise)));//扰动厚度让薄盘好看
                     
                     if ((abs(PosY) < PerturbedThickness) || (abs(PosY) < InnerCloudBound))//再剔除
                     {
                         KerrGeometry directionGeometry;
#ifdef NPGS_BH_SEPARATED_MEDIA
                         ComputeGeometryAtRadius(SamplePos, PosR, PhysicalSpinA, PhysicalQ2, 1.0, false, directionGeometry);
#else
                         ComputeGeometryScalars(SamplePos, PhysicalSpinA, PhysicalQ2, 1.0, 1.0, false, directionGeometry);
#endif
                         vec3 local_Dir = normalize(RaiseIndex(Sample_P_cov, directionGeometry).xyz);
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
                         
                         float RotPosR = PosR + 0.25 / 3.0 * EmissionTime;
                         float Density = DenAndThiFactor;
                         vec4 SampleColor = vec4(0.0);
                     
                         if (abs(PosY) < PerturbedThickness)
                         {
                             float Levelmut = 0.91 * log(1.0 + (0.06 / 0.91 * max(0.0, min(1000.0, PosR) - 10.0)));
                             float Conmut = 80.0 * log(1.0 + (0.1 * 0.06 * max(0.0, min(1000000.0, PosR) - 10.0)));
                             
                             SampleColor = vec4(TwoOctaveNoise(
                                 vec3(0.1 * RotPosR, 0.1 * PosY, 0.02 * pow(OuterRadius, 0.7) * PosTheta),
                                 NoiseLevel + 2.0 - Levelmut, NoiseLevel + 4.0 - Levelmut, 80.0 - Conmut)); //基本的螺线内流云
                             
                             if(PosTheta + kPi < 0.1 * kPi) {//环向缝合
                                 SampleColor *= (PosTheta + kPi) / (0.1 * kPi);
                                 SampleColor += (1.0 - ((PosTheta + kPi) / (0.1 * kPi))) * vec4(TwoOctaveNoise(
                                     vec3(0.1 * RotPosR, 0.1 * PosY, 0.02 * pow(OuterRadius, 0.7) * (PosTheta + 2.0 * kPi)),
                                     NoiseLevel + 2.0 - Levelmut, NoiseLevel + 4.0 - Levelmut, 80.0 - Conmut));
                             }
                             
                             if(PosR > max(0.15379 * OuterRadius, 0.15379 * 64.0)) {//密度波悬臂，整体自转
                                 float TimeShiftedRadiusTerm = PosR * (4.65114e-6) - 0.1 / 3.0 * EmissionTime;
                                 float Spir = (OneOctaveNoise(
                                     vec3(0.1 * (TimeShiftedRadiusTerm - 0.08 * OuterRadius * PosLogarithmicTheta), 0.1 * PosY,
                                         0.02 * pow(OuterRadius, 0.7) * PosLogarithmicTheta),
                                     NoiseLevel + 2.0 - Levelmut, NoiseLevel + 3.0 - Levelmut, 80.0 - Conmut));
                                 if(PosLogarithmicTheta + kPi < 0.1 * kPi) {
                                     Spir *= (PosLogarithmicTheta + kPi) / (0.1 * kPi);
                                     Spir += (1.0 - ((PosLogarithmicTheta + kPi) / (0.1 * kPi))) * (OneOctaveNoise(
                                         vec3(0.1 * (TimeShiftedRadiusTerm - 0.08 * OuterRadius * (PosLogarithmicTheta + 2.0 * kPi)), 0.1 * PosY,
                                             0.02 * pow(OuterRadius, 0.7) * (PosLogarithmicTheta + 2.0 * kPi)),
                                         NoiseLevel + 2.0 - Levelmut, NoiseLevel + 3.0 - Levelmut, 80.0 - Conmut));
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
                     
                         float AngularVelocity = GetKeplerianAngularVelocity(max(InterRadius, PosR), 1.0, PhysicalSpinA, PhysicalQ2);//切向始终按照圆轨道角速度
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
                         float FreqRatio = LegacyMaterialFrequency(E_emit);//对于圆轨道可以解析计算频移
                     
                         float DiskTemperature = pow(DiskTemperatureArgument * pow(1.0 / max(1e-6, PosR), 3.0) * max(1.0 - sqrt(InterRadius / max(1e-6, PosR)), 0.000001), 0.25);//标准薄盘温度
                         float VisionTemperature = DiskTemperature * pow(FreqRatio, RedShiftColorExponent); //黑体谱蓝移还是黑体谱
                         float BrightWithoutRedshift = 0.05 * min(OuterRadius / (1000.0), 1000.0 / OuterRadius) + 0.55 / exp(5.0 * EffectiveRadius) * mix(0.2 + 0.8 * abs(local_Dir.y), 1.0, clamp(GeometricThin - 0.8, 0.2, 1.0)); //对中等厚度盘亮度的修正，额外的温度衰减，减弱薄盘侧视亮度
                         BrightWithoutRedshift *= pow(pow(1.0 / max(1e-6, PosR), 3.0)
                             * max(1.0 - sqrt(InterRadius / max(1e-6, PosR)), 0.000001) / 0.05665278,
                             0.25 * BlackbodyIntensityExponent); 
                         
                         VisionTemperature *= 1.0 + clamp(iPhotonRingColorTempBoost, 0.0, 10.0) * clamp(0.3 * ThetaInShell - 0.1, 0.0, 1.0);
                         // 绝对 Planck 辐亮度；旧径向明暗仍作为独立修饰保留。
                         SampleColor.xyz *= BrightWithoutRedshift * ThermalRadiance(VisionTemperature) / kThermalRadianceScale; 
                         // B(gT) 已含黑体频移的强度变化，不能再次完整乘 g^4。
                         SampleColor.xyz *= min(pow(FreqRatio, RedShiftIntensityExponent), ShiftMax)
                             / pow(FreqRatio, 4.0 * RedShiftColorExponent); 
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
                         
                         if (E_emit * MaterialObserverEnergy() < 0.0) //使用负能判断平行宇宙光子，因此要求盘和喷流在本宇宙严格类时，不然会被误判为平行宇宙，在黑洞模式不显示，最大延拓上反色
                         {
                             float cMax = max(max(SampleColor.r, SampleColor.g), SampleColor.b);
                             float cMin = min(min(SampleColor.r, SampleColor.g), SampleColor.b);
                             SampleColor.rgb = vec3(cMax + cMin) - SampleColor.rgb;
                             if(iWhitehole==0) SampleColor.rgba=vec4(0.0);
                         }
                     
                         float SegmentSurvival = 1.0;
                         vec4 StepColor = TailStepRatio > 1.0
                             ? LegacyTailTransfer(SampleColor, BaseStepSize, TailStepRatio, SegmentSurvival)
                             : SampleColor * StepSize;
                     
                         if (VolumePolarizationMode() != 0) {//计算偏振
                             // 重建只供偏振使用的几何，避免跨噪声循环保留整组张量。
                             KerrGeometry geo_emit;
#ifdef NPGS_BH_SEPARATED_MEDIA
                             ComputeGeometryAtRadius(SamplePos, PosR, PhysicalSpinA, PhysicalQ2, 1.0, false, geo_emit);
#else
                             ComputeGeometryScalars(SamplePos, PhysicalSpinA, PhysicalQ2, 1.0, 1.0, false, geo_emit);
#endif
                             vec4 Sample_P_up = RaiseIndex(Sample_P_cov, geo_emit);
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
                             
                             float weight = (StepColor.r + StepColor.g + StepColor.b) * MaterialTransmission;
                             StokesQU.x += kThermalRadianceScale * (ScreenAmps.x * ScreenAmps.x - ScreenAmps.y * ScreenAmps.y) * weight;
                             StokesQU.y += kThermalRadianceScale * (2.0 * ScreenAmps.x * ScreenAmps.y) * weight;
                         }
                     
                         CurrentResult.rgb += kThermalRadianceScale * MaterialReddenedEmission(
                             StepColor.rgb, MaterialTransmission, Reddening, Saturation);
                         if (TailStepRatio > 1.0)
                         {
                             MaterialTransmission *= SegmentSurvival;
                             CurrentResult.a = 1.0 - MaterialTransmission;
                         }
                         else ApplyMaterialOpacity(CurrentResult, StepColor.a);
                     }
                 }
            }
        }
    }
    return CurrentResult;
}

#ifndef NPGS_BH_SEPARATED_MEDIA
#undef OneOctaveNoise
#undef TwoOctaveNoise
#endif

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
#ifdef NPGS_BH_SEPARATED_MEDIA
    vec2 outerRange = JetConeRange(start, end,
        1.3 * inner + streamCurve.PlanarExtent + 0.25 * streamCurve.AxialExtent, 0.25);
    vec2 innerRange = JetConeRange(start, end,
        max(0.0, 0.7 * inner - streamCurve.PlanarExtent - 0.15 * streamCurve.AxialExtent), 0.15);
#else
    vec2 outerRange = JetConeRange(start, end, 1.3 * inner, 0.25);
    vec2 innerRange = JetConeRange(start, end, 0.7 * inner, 0.15);
#endif
    float roundoff = 2e-6 * max(1.0, max(dot(start, start), dot(end, end)));
    return outerRange.x <= roundoff && innerRange.y >= -roundoff;
}

bool JetSegmentTouches(vec3 start, vec3 end, float inner, float spin)
{
    if (!(inner > 0.0)) return false;
#ifdef NPGS_BH_SEPARATED_MEDIA
    float limit = 30.0 * inner + streamCurve.PlanarExtent + streamCurve.AxialExtent;
#else
    float limit = 30.0 * inner;
#endif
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

vec4 JetColor(vec4 BaseColor, vec4 RayPos, vec4 LastRayPos,
              vec4 iP_cov, vec4 lastiP_cov, float iE_obs,
              float InterRadius, float OuterRadius, float JetRedShiftIntensityExponent, float JetBrightmut, float JetReddening, float JetSaturation, float AccretionRate, float JetShiftMax, 
              float PhysicalSpinA, 
              float PhysicalQ2, bool isoutgoing,
              inout float RayMarchPhase 
              ) 
{
    vec4 CurrentResult = BaseColor;
    if (DensePath.Active && (!DensePath.Outside || DensePath.Limit <= 0.0)) return BaseColor;
    vec3 StartPos = LastRayPos.xyz; 
    vec3 EndPos   = RayPos.xyz;
    
    if (any(isnan(StartPos)) || any(isinf(StartPos))) return BaseColor;
    if (!JetSegmentTouches(StartPos, EndPos, InterRadius, PhysicalSpinA)) return BaseColor;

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
    
#ifndef NPGS_BH_SEPARATED_MEDIA
    float R_Start = length(StartPos.xz);
    float R_End   = length(RayPos.xz); 
    float MaxR_XZ = max(R_Start, R_End);
    float MaxY    = max(abs(StartPos.y), abs(RayPos.y));
    
    if (MaxR_XZ > OuterRadius * 1.5 && MaxY < OuterRadius) return BaseColor;
#endif

    int SafetyLoopCount = 0;
    const int MaxLoops = 114514; 
    
    while (TraveledDist < TotalDist && SafetyLoopCount < MaxLoops)
    {
        if (MaterialIsOpaque()) break;
        SafetyLoopCount++;

        // 利用插值比例计算当前检查点位置
        vec3 CurrentPos = mix(StartPos, EndPos, clamp(TraveledDist / max(1e-9, TotalDist), 0.0, 1.0));
#ifdef NPGS_BH_SEPARATED_MEDIA
        float StepSize = MediaCellLength(CurrentPos, OuterRadius);
#else
        float DistanceToBlackHole = length(CurrentPos); 
        
        float SmallStepBoundary = max(OuterRadius, 12.0);
        float StepSize = 1.0; 
        
        StepSize *= 0.15 + 0.25 * min(max(0.0, 0.5 * (0.5 * DistanceToBlackHole / max(10.0 , SmallStepBoundary) - 1.0)), 1.0);
        if ((DistanceToBlackHole) >= 2.0 * SmallStepBoundary) StepSize *= DistanceToBlackHole;
        else if ((DistanceToBlackHole) >= 1.0 * SmallStepBoundary) StepSize *= ((1.0 + 0.25 * max(DistanceToBlackHole - 12.0, 0.0)) * (2.0 * SmallStepBoundary - DistanceToBlackHole) + DistanceToBlackHole * (DistanceToBlackHole - SmallStepBoundary)) / SmallStepBoundary;
        else StepSize *= min(1.0 + 0.25 * max(DistanceToBlackHole - 12.0, 0.0), DistanceToBlackHole);
        
        StepSize = max(0.01, StepSize);
#endif
        float BaseStepSize = StepSize;
        float TailStepRatio = LegacyTailStepRatio();
        StepSize *= TailStepRatio;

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
            if (DensePath.Hit)
            {
                StepSize *= 1.0 - RayMarchPhase;
                TailStepRatio = StepSize / BaseStepSize;
                shouldSample = StepSize > 0.0;
            }
        }

        if (shouldSample)
        {
            // --- 2. 在原始坐标系下进行物理量插值 ---
            float TimeInterpolant = min(1.0, TraveledDist / max(1e-9, TotalDist));
            vec3 OrigSamplePos = mix(StartPos, EndPos, TimeInterpolant);
            float CurrentRayTimeLag = mix(StartTimeLag, EndTimeLag, TimeInterpolant);
            
#ifdef NPGS_BH_SEPARATED_MEDIA
            // 两个 Kerr–Schild 坐标片的轴高和柱半径相同，先判定喷流壳，
            // 再为壳内的事件恢复协变动量并换到入射图。
            vec4 Sample_X = StreamMaterialPoint(vec4(OrigSamplePos, CurrentRayTimeLag), TimeInterpolant);
            if (DensePath.Hit)
                Sample_X = DensePathPoint(TimeInterpolant * DensePath.Limit);
            float PosY = Sample_X.y;
            float RhoSq = dot(Sample_X.xz, Sample_X.xz);
            float Rho = sqrt(RhoSq);
            vec4 AccumColor = vec4(0.0);
#else
            vec4 Sample_X = vec4(OrigSamplePos, CurrentRayTimeLag);
            if (DensePath.Hit)
                Sample_X = DensePathPoint(TimeInterpolant * DensePath.Limit);
            vec4 Sample_P_cov = mix(lastiP_cov, iP_cov, TimeInterpolant);

            // --- 3. 统一转换到 Ingoing 坐标系 ---
            if (isoutgoing) {
                transformKerrSchild_YSpin(Sample_X, 1.0, Sample_P_cov, 0.5, PhysicalSpinA, PhysicalQ2, true);
            }
            
            vec3 SamplePos = Sample_X.xyz;
            float EmissionTime = SingleMaterialTime(Sample_X.w);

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
#endif
            // 外围扭转喷流壳
            float Wid = abs(PosY);
#ifdef NPGS_BH_SEPARATED_MEDIA
            if (Rho < 1.3 * InterRadius + 0.25 * Wid && Rho > 0.7 * InterRadius + 0.15 * Wid)
            {
                float PosR = KerrSchildRadius(Sample_X.xyz, PhysicalSpinA, 1.0);
                if (!(PosR < 30.0 * InterRadius))
                    continue;
                vec4 Sample_P_cov = StreamMaterialCovector(Sample_X, RayPos - LastRayPos, TimeInterpolant,
                    iP_cov.w, PosR, PhysicalSpinA, PhysicalQ2, isoutgoing);

                if (isoutgoing)
                    TransportChartAtRadius(Sample_X, PosR, Sample_P_cov, 0.5, PhysicalSpinA, PhysicalQ2, true);
                vec3 SamplePos = Sample_X.xyz;
                float EmissionTime = SingleMaterialTime(Sample_X.w);

#else
            if (Rho < 1.3 * InterRadius + 0.25 * Wid && Rho > 0.7 * InterRadius + 0.15 * Wid && PosR < 30.0 * InterRadius)
            {
                InJet = true;
#endif
                float InnerTheta = 2.0 * GetKeplerianAngularVelocity(InterRadius, 1.0, PhysicalSpinA, PhysicalQ2) * (EmissionTime - 1.0 / 0.8 * abs(PosY));
                float ShapeVal = 1.0 / max(1e-9, (InterRadius + 0.2 * Wid));
                
                float Twist = 0.2 * (1.1 - exp(-0.1 * 0.1 * PosY * PosY)) * (PerlinNoise1D(0.35 * (EmissionTime - 1.0 / 0.8 * abs(PosY)) / (1.0 / 0.8)) - 0.5);
                vec2 TwistedPos = SamplePos.xz + Twist * vec2(cos(0.666666 * InnerTheta), -sin(0.666666 * InnerTheta));
                
                vec4 Col = vec4(1.0, 1.0, 1.0, 0.5) * max(0.0, 1.0 - 2.0 * abs(1.0 - pow(length(TwistedPos) * ShapeVal, 2.0))) * ShapeVal;
                Col *= 1.0 - exp(-PosY / max(1e-6, InterRadius) * PosY / max(1e-6, InterRadius));
                Col *= exp(-0.005 * PosY / max(1e-6, InterRadius) * PosY / max(1e-6, InterRadius));
                Col *= 0.5;
                
                AccumColor += Col * StepSize; 
#ifndef NPGS_BH_SEPARATED_MEDIA
            }

            if (InJet)
            {
#endif
                // --- 4. 使用转换到 Ingoing 系后的物理计算 ---
                KerrGeometry geo_sample;
                // 注意：isoutgoing 必须填 false，因为我们已经在上文将其统一转换为了 Ingoing 坐标
#ifdef NPGS_BH_SEPARATED_MEDIA
                ComputeGeometryAtRadius(SamplePos, PosR, PhysicalSpinA, PhysicalQ2, 1.0, false, geo_sample);
                ComputeRadialGradient(SamplePos, geo_sample);
#else
                ComputeGeometryScalars(SamplePos, PhysicalSpinA, PhysicalQ2, 1.0, 1.0, false, geo_sample);
#endif
                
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
                float FreqRatio = LegacyMaterialFrequency(E_emit);

                AccumColor.xyz *= ThermalJetRadiance(FreqRatio, JetRedShiftIntensityExponent, JetShiftMax)
                    / kThermalRadianceScale;
                AccumColor *= JetBrightmut * (0.5 + 0.5 * tanh(log(max(1e-6, AccretionRate)) + 1.0));
                AccumColor.a *= 0.0; 
                
                bool IsPositiveEnergy = E_emit * MaterialObserverEnergy() > 0.0;
                if (!IsPositiveEnergy) 
                {
#ifdef NPGS_BH_CAUSAL_CAMERA
                    if (UsesSignedRayEnergy() && iWhitehole == 0) continue;
#endif
                    float cMax = max(max(AccumColor.r, AccumColor.g), AccumColor.b);
                    float cMin = min(min(AccumColor.r, AccumColor.g), AccumColor.b);
                    AccumColor.rgb = vec3(cMax + cMin) - AccumColor.rgb;
                }

                // ... (颜色累加不变)
                CurrentResult.rgb += kThermalRadianceScale * MaterialReddenedEmission(
                    AccumColor.rgb, MaterialTransmission, JetReddening, JetSaturation);
                ApplyMaterialOpacity(CurrentResult, AccumColor.a);
            }
        }
    }
    return CurrentResult;
}

#else

// 来自 shadertoy20260928；现有 i* 参数仍由 C++ uniform 提供。
#define DISK_FLOW_MODEL 2               // 0薄盘，1 slim，2 ADAF
#define DISK_SHAPE_MODE 0               // 0艺术曲线，1物理高度
#define DISK_PHYSICAL_COLOR_TEMPERATURE 1 // 0艺术温度，1物理温度
#define DISK_ART_TEMPERATURE 0.0        // 艺术最高温度(K)，0由吸积率给定
#define USE_DISK_RADIAL_KINEMATICS 0    // 径向流入与ISCO内暴跌
#define DISK_VISCOSITY_ALPHA 0.1        // 输运粘度α
#define THERMAL_ISCO_STRESS 0.02        // ISCO内缘力矩比例
#define ADAF_ADIABATIC_INDEX 1.5        // 有效绝热指数
#define ADAF_ADVECTION_FRACTION 1.0     // 平流能量比例
#define ADAF_MAGNETIC_BETA 10.0         // 气压/磁压
#define ADAF_R_LOW 1.0                  // 低β时Ti/Te
#define ADAF_R_HIGH 20.0                // 高β时Ti/Te
#define ADAF_COMPTON_HARDENING 1        // 有界Compton硬化近似
#define DISK_SPECTRUM_MODE 2            // 0黑体，1自由自由，2光深热化
#define JET_SPECTRUM_MODE 2             // 0黑体，1自由自由，2光深热化
#define USER_DISK_GAS_OPACITY 1         // 氢氦散射及吸收消光
#define DISK_GAS_EQUILIBRIUM 0          // 0 LTE，1低密度CIE
#define USER_DISK_HYDROGEN_SPECTRUM 0   // 氢Balmer发射线
#define HYDROGEN_LINE_GAIN 1.0          // 氢线/连续谱艺术倍率
#define DISK_EMISSION_GAIN 1.0          // 热模型发光倍率
#define DISK_EXTINCTION_GAIN 1.0        // 热模型消光倍率
#define DISK_OPACITY_NOISE_MEAN 1.2863  // 消光纹理的统计均值
#define DISK_INNER_FADE_WIDTH 0.46770808 // 内缘消光淡入宽度倍率
#define DISK_INNER_FADE_LIFT 1.0 // 内缘密度回升强度(0~1)
#define DISK_OPACITY_EMISSION_CORRECTION 1 // 按逸出光深修正显示发光
#define DISK_BRIGHTNESS_REFERENCE_RATE 0.03 // 显示亮度的参考吸积率
#define DISK_BRIGHTNESS_REFERENCE_OPACITY 0.5 // 亮度参考预设的消光倍率
#define DISK_SELF_ILLUMINATION 1        // 局部消光驱动的盘自辐照
#define DISK_ILLUMINATION_GAIN 0.0003   // 自辐照强度
#define DISK_ILLUM_TEMP_FACTOR 0.7      // 光源参考温度倍率
#define DISK_ILLUM_SHIFT_MAX 1.25       // 自辐照强度的蓝移上限
#define DISK_ILLUM_RADIAL_DECAY 0.0     // 外缘额外衰减
#define DISK_ILLUM_VERTICAL_STRENGTH 0.0 // 垂直强度变化
#define DISK_ILLUM_SHADOW_CONTRAST 1.0  // 噪声梯度阴影对比
#define DISK_ILLUM_SHADOW_LENGTH 1.0    // 径向梯度采样间距(Rs)
#define DISK_ART_FREEFREE_TEMP_FACTOR 1.0 // 艺术自由自由色温倍率
#define DISK_2D_MODE 1                  // 极薄盘赤道穿越
#define DISK_2D_MAX_HEIGHT 0.01         // 2D近似的最大半厚度(Rs)
#define DISK_2D_GRAZING_COS 0.03        // 体积步长的入射余弦下限
#define DISK_2D_VOLUME_STEP_FRACTION 0.125 // 掠射体积步长/半厚度
#define BHSO_DISK_MIXED (DISK_SPECTRUM_MODE == 2)
#define BHSO_HYDROGEN_LINE_GAIN HYDROGEN_LINE_GAIN
#define iInnerCloudFadeRs       0.5     // 内侧云的淡入宽度(Rs)
#define JET_ADAPTIVE 1                  // 按BZ功率调整喷流
#define JET_ENABLED 1                   // 自定义模式开关
#define JET_MAGNETIC_FLUX 50.0          // 磁通标度；50采用热MAD的自旋相关饱和值
#define JET_POWER_DISPLAY_GAIN 0.1    // P_jet/L_Edd到发光和消光的增益
#define JET_DISPLAY_STRENGTH_LIMIT 1.0 // 自适应显示强度上限，0线性
#define JET_START_RADIUS_RS iInterRadiusRs // 根部半径
#define JET_LENGTH_RS max(iOuterRadiusRs, 0.0) // 单侧轴向上界；密度另按盘外径截断
#define JET_END_RADIUS_RS (JET_START_RADIUS_RS+0.2*JET_LENGTH_RS) // 末端半径
#define JET_SHELL_THICKNESS 0.2         // 壳层半宽/半径
#define JET_DISTORTION 0.25             // 壳层噪声畸变
#define JET_SPEED 0.8                   // 局部轴向速度/c
#define JET_ROTATION_LOAD 0.5           // 近轴旋转装载
#define JET_OPACITY 0.02                // 消光系数倍率
#define JET_SOURCE_REFERENCE 63508.60   // 固定显示标定：a=0.7、流率1、内/外径2/10000，12Rs侧向柱的标量辐亮度为1
#define JET_PHYSICAL_TEMPERATURE 1      // 0艺术温度，1电子加热与膨胀冷却
#define JET_ART_TEMPERATURE 100000.0    // 艺术温度(K)
#define JET_ELECTRON_HEATING_FRACTION 0.001 // 根部动能转电子热能的比例
#define JET_COLOR_SHIFT_EXPONENT 1.0    // 色温频移指数
#define JET_SELF_ILLUMINATION 1         // 盘光照亮喷流，使用当前盘光源颜色
#define JET_ILLUMINATION_LOG_GAIN 1.8   // SE喷流辐照增益，以现有盘光照归一

// SE MOD 20261002：长度统一为Rs，时间暂直接使用现有Rs/c。
#ifndef ENABLE_GIANT_JETS
#define ENABLE_GIANT_JETS 1 // 0普通空心喷流，1准直段及巨大湍流喷流
#endif
#define JET_NOISE_SEED vec3(0.0) // SE天体纹理种子缺省为零
#define GIANT_JET_ANIMATION 1 // 0冻结动画，1仅准直段有动画，2任何段均有动画
#define GIANT_JET_ANIMATION_CYCLES 1 // 每次diskTime循环内的生命周期数，必须为正整数以闭合周期
#define GIANT_JET_LIFETIME 1.0 // 单个结节可见生命占周期的比例，其余时段是消散的
#define GIANT_JET_DENSITY_VARIATION 0.65 // 局部压缩波动幅度，同步控制体积填充、拖尾壳和中央亮流；越大相邻结节发展差异越明显
#define GIANT_JET_PRECURSOR_WARP 1.5 // 成形弓头之前的准直段失稳幅度，相对于湍流形变尺度
#define GIANT_JET_COLLIMATED_EDGE 0.65 // 准直束和初生拖尾的径向柔和度；准直束淡出宽度相对于两倍名义壳厚
#define GIANT_JET_TURBULENCE_RS 300.0 // 湍流明显破碎的最早位置，单位为SE的Rg
#define GIANT_JET_PARABOLIC_RS 8.0 // 准直尺度h，单位Rg：弯曲轴向尺度8h，渐近额外半径为3h乘原锥与准直斜率差
#define GIANT_JET_TURBULENT_FRACTION 0.9 // 湍流占自然完整长度的比例f；起点S=max(阈值,L*(1-f))，自然终点S/(1-f)；范围[0,0.99]
#define GIANT_JET_NOISE_SCALE 1.0 // 以局部泡宽归一化后的噪声频率倍数，2使细节尺寸减半
#define GIANT_JET_LARGE_WARP 1.0 // 相对于局部泡宽/弓头深度的大尺度坐标位移倍数，控制卷曲和边界起伏
#define GIANT_JET_FILAMENT_CONTRAST 2.0 // 卷曲发射遮罩的幂指数；增大使亮薄层更窄、暗区更多；建议1-3
#define GIANT_JET_EDGE_SOFTNESS 1.0 // 泡壳径向密度宽度的倍数；增大使边缘弥散，也会增大积分发光量
#define GIANT_JET_KNOT_DENSITY 1.25 // 湍流段弓形数量密度倍数；1为基础间距，增大使弓形更多、更紧凑，不改变介质密度
#define GIANT_JET_BOW_MIN_ASPECT 0.85 // 窄喷流弓头深度/半径的最小标称比，随整体开角增大逐渐放松
#define GIANT_JET_BOW_STRETCH_SLOPE 0.6 // 包围锥斜率(EndRadius-StartRadius)/Length达到本值时，宽深约束降至一半；减小使横向拉伸更早出现
#define GIANT_JET_BOW_CURVATURE 1.0 // 弓形高度坐标中横向距离平方的权重：0为轴向平面，1为以黑洞为中心的球面
#define GIANT_JET_KNOT_JITTER 1.0 // 弓形在对数轴向坐标中的随机位移幅度；0等比排列
#define GIANT_JET_TAIL_BULGE 0.25 // 拖尾侧面多处中尺度卷曲的幅度，占局部泡半径的比例；两侧相位不同
#define GIANT_JET_TAIL_RIPPLE_SCALE 5.0 // 单个拖尾长度内的噪声单元数，越大侧面起伏越密
#define GIANT_JET_TAIL_FADE_CURVE(x) pow((x),0.6) // (x)线性；pow((x),0.6)提前；pow((x),2.0)延后；输出越大拖尾越弱
#define GIANT_JET_DISTANCE_FADE 0.30 // 横穿亮度包络系数约为(局部泡宽/起始泡宽)^(-本值)，越大远端越暗
#define GIANT_JET_STEP_SCALE 2.5 // 体积积分步长倍数，越大越快

// 径向热结构：半径以 GM/c² 为单位，温度、密度、柱密度和高度采用 SI。
#define THERMAL_REFERENCE_CONSTANT 12.93699847
#define THERMAL_RAD_CONSTANT -45.41288195
#define THERMAL_ARAD 2.521911083e-16
#define THERMAL_GAS 13313.54799
#define THERMAL_GAUSSIAN 2.499860889
#define THERMAL_RATE_CONSTANT 1.108030334e+11
#define THERMAL_KB_MP 8254.399757

vec4 bhsoNTCoefficients0, bhsoNTCoefficients1;
vec2 bhsoNTCoefficients2;
void BHSOInitializeNTFit(float ri)
{
    float y = 2.0 * (log(ri) - 0.2126653706) / 1.983933951 - 1.0;
    float c0 =
        ((((((((((-0.05437029307 * y + 0.04119092724) * y + 0.1089241749) * y + -0.08093729061) * y + -0.06273650707) *
                  y +
              0.03106335088) *
                 y +
             0.04081811735) *
                y +
            -0.04336947349) *
               y +
           0.05167966416) *
              y +
          -0.07785133164) *
             y +
         0.2569188389);
    float c1 =
        ((((((((((0.2327251702 * y + -0.2182554367) * y + -0.379050816) * y + 0.3048652999) * y + 0.2834847791) * y +
              -0.2178408897) *
                 y +
             -0.01917719012) *
                y +
            -0.03772716541) *
               y +
           0.132194387) *
              y +
          -0.2025664846) *
             y +
         0.2378281208);
    float c2 =
        ((((((((((-0.09424925409 * y + 0.07011297574) * y + 0.1912815191) * y + -0.1407139158) * y + -0.1102625491) *
                  y +
              0.05559921176) *
                 y +
             0.06495303722) *
                y +
            -0.05590688369) *
               y +
           0.04102909145) *
              y +
          -0.04674654819) *
             y +
         0.04626314804);
    float c3 =
        ((((((((((0.1973240373 * y + -0.184143963) * y + -0.3240785716) * y + 0.2622963039) * y + 0.2344203918) * y +
              -0.1727371275) *
                 y +
             -0.03944447257) *
                y +
            0.01181403901) *
               y +
           0.02908928008) *
              y +
          -0.02555178316) *
             y +
         0.01614156881);
    float c4 =
        ((((((((((-0.06892508754 * y + 0.05335705326) * y + 0.1347908844) * y + -0.09826708711) * y + -0.08555133817) *
                  y +
              0.05065385795) *
                 y +
             0.03149845334) *
                y +
            -0.01992488409) *
               y +
           0.005296996958) *
              y +
          -0.006231931368) *
             y +
         0.004334060461);
    float c5 =
        ((((((((((0.1292125515 * y + -0.1181743313) * y + -0.2175653273) * y + 0.1751410998) * y + 0.1515733192) * y +
              -0.107768122) *
                 y +
             -0.03408611172) *
                y +
            0.01710178394) *
               y +
           0.008166069537) *
              y +
          -0.004694568626) *
             y +
         0.001502893936);
    float c6 =
        ((((((((((-0.04089837027 * y + 0.033675061) * y + 0.07582805766) * y + -0.05655054333) * y + -0.05070953846) *
                  y +
              0.03235688542) *
                 y +
             0.01484757189) *
                y +
            -0.008229692603) *
               y +
           -0.0003858588615) *
              y +
          -0.000307409591) *
             y +
         0.0003872127844);
    float c7 =
        ((((((((((0.06096494857 * y + -0.05482080769) * y + -0.1045208403) * y + 0.08325387928) * y + 0.07183136071) *
                  y +
              -0.05010803312) *
                 y +
             -0.0174714403) *
                y +
            0.009274170255) *
               y +
           0.002730162824) *
              y +
          -0.00122228884) *
             y +
         0.0001733761281);
    float c8 =
        ((((((((((-0.01426336656 * y + 0.01215038124) * y + 0.02566922273) * y + -0.0195547519) * y + -0.01743034124) *
                  y +
              0.0115022398) *
                 y +
             0.004702259845) *
                y +
            -0.002516659361) *
               y +
           -0.0004224619928) *
              y +
          0.0001276471255) *
             y +
         2.224007616e-05);
    float c9 =
        ((((((((((0.01629332215 * y + -0.01452458336) * y + -0.02817303462) * y + 0.02229368537) * y + 0.01928734471) *
                  y +
              -0.0133325284) *
                 y +
             -0.00480844016) *
                y +
            0.002576915813) *
               y +
           0.0006544383512) *
              y +
          -0.0002691575528) *
             y +
         2.148135589e-05);
    bhsoNTCoefficients0 = vec4(c0, c1, c2, c3);
    bhsoNTCoefficients1 = vec4(c4, c5, c6, c7);
    bhsoNTCoefficients2 = vec2(c8, c9);
}
float BHSOThermalNTFlux(float r, float ri)
{
    float x = sqrt(clamp(ri / r, 0.0, 1.0));
    float c0 = bhsoNTCoefficients0.x;
    float c1 = bhsoNTCoefficients0.y;
    float c2 = bhsoNTCoefficients0.z;
    float c3 = bhsoNTCoefficients0.w;
    float c4 = bhsoNTCoefficients1.x;
    float c5 = bhsoNTCoefficients1.y;
    float c6 = bhsoNTCoefficients1.z;
    float c7 = bhsoNTCoefficients1.w;
    float c8 = bhsoNTCoefficients2.x;
    float c9 = bhsoNTCoefficients2.y;
    float t = 2.0 * x - 1.0;
    float b1 = c9, b2 = 0.0, b;
    b = 2.0 * t * b1 - b2 + c8;
    b2 = b1;
    b1 = b;
    b = 2.0 * t * b1 - b2 + c7;
    b2 = b1;
    b1 = b;
    b = 2.0 * t * b1 - b2 + c6;
    b2 = b1;
    b1 = b;
    b = 2.0 * t * b1 - b2 + c5;
    b2 = b1;
    b1 = b;
    b = 2.0 * t * b1 - b2 + c4;
    b2 = b1;
    b1 = b;
    b = 2.0 * t * b1 - b2 + c3;
    b2 = b1;
    b1 = b;
    b = 2.0 * t * b1 - b2 + c2;
    b2 = b1;
    b1 = b;
    b = 2.0 * t * b1 - b2 + c1;
    b2 = b1;
    b1 = b;
    float p = 1.0 + x * (t * b1 - b2 + c0);
    // x^6/ri^3=1/r^3 直接算通量，省去温度因子中的两次平方根
    float p2 = max(p, 0.0) * max(p, 0.0), edge = max(0.0, 1.0 - x);
    return 1.5 / (r * r * r) * edge * edge * p2 * p2;
}
float BHSOThermalWataraiF(float r, float mdot)
{
    float z = 1.088662108 * r / max(mdot, 1e-30);
    if (z > 1e4)
    {
        float invZ = 1.0 / z;
        return invZ * invZ;
    }
    return 2.0 / (z * z + 2.0 + z * sqrt(z * z + 4.0));
}

#if DISK_FLOW_MODEL == 0
float BHSOOuterLogPressure(float logB, float logbeff)
{
    logB = max(logB, -8.0); // 散射渐近区
    if (logB < -2.0)
    {
        float x = (logB - (-5.0)) * 0.3333333333;
        if (logbeff < -2.0)
        {
            float y = (logbeff - (-6.0)) * 0.25;
            float p0 =
                (((((0.04184192225 * y + 0.05803962665) * y + 0.01502414294) * y + 0.00651539095) * y + 0.01144122055) *
                     y +
                 0.003270183587);
            float p1 = (((((-0.0001476757125 * y + -0.0001306704053) * y + 8.401472445e-05) * y + 6.058024715e-05) * y +
                         -1.316409888e-05) *
                            y +
                        -4.091286284e-06);
            float p2 = (((((-0.00023050131 * y + -0.0002039350281) * y + 0.0001311666227) * y + 9.456142175e-05) * y +
                         -2.055203682e-05) *
                            y +
                        -6.386359608e-06);
            float p3 = (((((-0.0002225463172 * y + -0.0001968713687) * y + 0.0001266737961) * y + 9.130204884e-05) * y +
                         -1.984799737e-05) *
                            y +
                        -6.166421324e-06);
            float p4 = (((((-9.845120975e-05 * y + -8.710284004e-05) * y + 5.602499338e-05) * y + 4.038833268e-05) * y +
                         -8.778686633e-06) *
                            y +
                        -2.727747456e-06);
            float p5 = (((((-6.008692594e-06 * y + -5.330842401e-06) * y + 3.399269602e-06) * y + 2.462014674e-06) * y +
                         -5.329426933e-07) *
                            y +
                        -1.662056135e-07);
            return max((((((p5 * x + p4) * x + p3) * x + p2) * x + p1) * x + p0), 0.0);
        }
        else if (logbeff < 2.0)
        {
            float y = (logbeff - (0.0)) * 0.5;
            float p0 =
                (((((-0.2314169482 * y + -0.4225078033) * y + 0.4846223576) * y + 1.924695368) * y + 2.177477036) * y +
                 1.063910559);
            float p1 = (((((9.573319585e-05 * y + 0.01386760551) * y + 0.007766346446) * y + -0.02536923429) * y +
                         -0.02756550511) *
                            y +
                        -0.008128665231);
            float p2 = (((((-0.001481922777 * y + 0.02129375081) * y + 0.01532337087) * y + -0.03749100835) * y +
                         -0.04293501077) *
                            y +
                        -0.01274953882);
            float p3 = (((((9.302535382e-06 * y + 0.02175108902) * y + 0.01269659005) * y + -0.03880474577) * y +
                         -0.04226407043) *
                            y +
                        -0.0123733875);
            float p4 = (((((0.006988013275 * y + 0.01281891922) * y + -0.006705100667) * y + -0.027646759) * y +
                         -0.0205034782) *
                            y +
                        -0.00543929159);
            float p5 = (((((0.005511081468 * y + 0.002959818798) * y + -0.009505710219) * y + -0.009194167386) * y +
                         -0.002444828024) *
                            y +
                        -0.0002871671674);
            return max((((((p5 * x + p4) * x + p3) * x + p2) * x + p1) * x + p0), 0.0);
        }
        else if (logbeff < 6.0)
        {
            float y = (logbeff - (4.0)) * 0.5;
            float p0 = (((((-0.007845047673 * y + 0.009533764944) * y + 2.006197592e-05) * y + -0.0009868116651) * y +
                         4.99878535) *
                            y +
                        9.985301024);
            float p1 = (((((-0.0005696504587 * y + 0.001022748063) * y + -0.0008489478916) * y + 0.000929840451) * y +
                         -0.000853349236) *
                            y +
                        -0.04392364932);
            float p2 = (((((-0.0008186865107 * y + 0.001327312636) * y + -0.0008528771715) * y + 0.0009038654662) * y +
                         -0.000896413494) *
                            y +
                        -0.06342406086);
            float p3 = (((((-0.0008788817714 * y + 0.001439299751) * y + -0.0009492653112) * y + 0.001005415077) * y +
                         -0.0009872850488) *
                            y +
                        -0.06484096485);
            float p4 = (((((-0.0007386126915 * y + 0.001638886439) * y + -0.001899101421) * y + 0.002135996138) * y +
                         -0.001812444418) *
                            y +
                        -0.04899898745);
            float p5 = (((((-0.0002949751491 * y + 0.0008436467208) * y + -0.001244532307) * y + 0.001424068511) * y +
                         -0.001158964335) *
                            y +
                        -0.01795372392);
            return max((((((p5 * x + p4) * x + p3) * x + p2) * x + p1) * x + p0), 0.0);
        }
    }
    else if (logB < 4.0)
    {
        float x = (logB - (1.0)) * 0.3333333333;
        if (logbeff < -2.0)
        {
            float y = (logbeff - (-6.0)) * 0.25;
            float p0 = (((((0.03916045602 * y + 0.05566439586) * y + 0.01654625713) * y + 0.007614951748) * y +
                         0.01120270125) *
                            y +
                        0.003195941567);
            float p1 = (((((-0.001516046442 * y + -0.001346973912) * y + 0.0008551340585) * y + 0.0006209772153) * y +
                         -0.0001340302348) *
                            y +
                        -4.190034219e-05);
            float p2 = (((((0.0008539306792 * y + 0.0007545853175) * y + -0.0004871638775) * y + -0.000350471376) * y +
                         7.632761585e-05) *
                            y +
                        2.367627397e-05);
            float p3 = (((((-1.79671376e-06 * y + 1.395909869e-06) * y + 5.013015703e-06) * y + 1.242409631e-06) * y +
                         -7.65840516e-07) *
                            y +
                        -1.045168793e-07);
            float p4 = (((((-0.0002834912709 * y + -0.0002507448094) * y + 0.0001614165815) * y + 0.0001163105402) * y +
                         -2.529215288e-05) *
                            y +
                        -7.855835477e-06);
            float p5 = (((((0.0001131960603 * y + 9.916164226e-05) * y + -6.573393847e-05) * y + -4.660372359e-05) * y +
                         1.029370639e-05) *
                            y +
                        3.154358279e-06);
            return max((((((p5 * x + p4) * x + p3) * x + p2) * x + p1) * x + p0), 0.0);
        }
        else if (logbeff < 2.0)
        {
            float y = (logbeff - (0.0)) * 0.5;
            float p0 =
                (((((-0.08761104223 * y + -0.1736175473) * y + 0.2843815046) * y + 1.246406003) * y + 1.664033629) * y +
                 0.9216369302);
            float p1 =
                (((((0.08924891394 * y + 0.0471184721) * y + -0.2680112119) * y + -0.4195608452) * y + -0.2653573664) *
                     y +
                 -0.0740549736);
            float p2 =
                (((((-0.1023712004 * y + -0.1228409894) * y + 0.1291501502) * y + 0.2831908258) * y + 0.1786494646) *
                     y +
                 0.04642879134);
            float p3 =
                (((((0.02181364612 * y + 0.1033824534) * y + 0.1035629226) * y + 0.003251748632) * y + -0.02432892534) *
                     y +
                 -0.00479302517);
            float p4 = (((((0.05268835015 * y + 0.03919489942) * y + -0.08634444179) * y + -0.1177644706) * y +
                         -0.05849870231) *
                            y +
                        -0.01451008217);
            float p5 = (((((-0.02935466265 * y + -0.05825531741) * y + -0.01009931379) * y + 0.04366002149) * y +
                         0.03232786965) *
                            y +
                        0.007490839813);
            return max((((((p5 * x + p4) * x + p3) * x + p2) * x + p1) * x + p0), 0.0);
        }
        else if (logbeff < 6.0)
        {
            float y = (logbeff - (4.0)) * 0.5;
            float p0 =
                (((((0.001504099468 * y + 0.01299688994) * y + -0.1056511915) * y + 0.2284434733) * y + 4.78143636) *
                     y +
                 8.292609626);
            float p1 = (((((0.01825188441 * y + -0.1174206873) * y + -0.006664558289) * y + 0.5279276139) * y +
                         -0.7484965346) *
                            y +
                        -2.038772648);
            float p2 = (((((-0.07646126167 * y + -0.02185090948) * y + 0.3920963109) * y + -0.07188023979) * y +
                         -0.828970942) *
                            y +
                        -0.006268466303);
            float p3 =
                (((((-0.07858010313 * y + 0.270800214) * y + 0.192517441) * y + -0.7695063563) * y + -0.02405288998) *
                     y +
                 0.7913017898);
            float p4 =
                (((((0.06503978108 * y + 0.0315512474) * y + -0.2694015402) * y + -0.0466362177) * y + 0.3766831452) *
                     y +
                 0.002436258745);
            float p5 =
                (((((0.06071460148 * y + -0.1505264522) * y + -0.1594962486) * y + 0.3532065559) * y + 0.1046894946) *
                     y +
                 -0.2114884852);
            return max((((((p5 * x + p4) * x + p3) * x + p2) * x + p1) * x + p0), 0.0);
        }
    }
    else if (logB < 12.0)
    {
        float x = (logB - (8.0)) * 0.25;
        if (logbeff < -2.0)
        {
            float y = (logbeff - (-6.0)) * 0.25;
            float p0 =
                (((((0.03811201163 * y + 0.05473062922) * y + 0.0171346321) * y + 0.008044013862) * y + 0.01111046523) *
                     y +
                 0.003167005974);
            float p1 = (((((-6.725293977e-05 * y + -6.00561564e-05) * y + 3.752839554e-05) * y + 2.749498931e-05) * y +
                         -5.884358517e-06) *
                            y +
                        -1.853164512e-06);
            float p2 = (((((6.534633491e-05 * y + 5.835696293e-05) * y + -3.64599503e-05) * y + -2.671493921e-05) * y +
                         5.716852135e-06) *
                            y +
                        1.800565693e-06);
            float p3 = (((((-4.413440751e-05 * y + -3.940022612e-05) * y + 2.464300283e-05) * y + 1.804542424e-05) * y +
                         -3.863859901e-06) *
                            y +
                        -1.216337983e-06);
            float p4 = (((((2.734006433e-05 * y + 2.435495888e-05) * y + -1.533583642e-05) * y + -1.118769073e-05) * y +
                         2.404129962e-06) *
                            y +
                        7.544499888e-07);
            float p5 = (((((-1.050337933e-05 * y + -9.336175916e-06) * y + 5.918959721e-06) * y + 4.301551036e-06) * y +
                         -9.277244248e-07) *
                            y +
                        -2.902154164e-07);
            return max((((((p5 * x + p4) * x + p3) * x + p2) * x + p1) * x + p0), 0.0);
        }
        else if (logbeff < 2.0)
        {
            float y = (logbeff - (0.0)) * 0.5;
            float p0 =
                (((((-0.05004603436 * y + -0.1621722512) * y + 0.1279883238) * y + 0.9941826811) * y + 1.494331467) *
                     y +
                 0.872508813);
            float p1 = (((((0.001772955868 * y + 0.0008610516458) * y + -0.007664338887) * y + -0.0138011662) * y +
                         -0.009967916694) *
                            y +
                        -0.002997366272);
            float p2 = (((((-0.001707903907 * y + -0.0008389237878) * y + 0.007391910682) * y + 0.01335301608) * y +
                         0.00966306769) *
                            y +
                        0.002908736855);
            float p3 = (((((0.001154996723 * y + 0.0004977345081) * y + -0.005172449733) * y + -0.009188708036) * y +
                         -0.006600032396) *
                            y +
                        -0.001977860001);
            float p4 = (((((-0.0007795168534 * y + -0.0001046829881) * y + 0.003935343362) * y + 0.006402735684) * y +
                         0.004386762241) *
                            y +
                        0.00127771675);
            float p5 = (((((0.000328719277 * y + -3.440506877e-05) * y + -0.001799068666) * y + -0.00274027252) * y +
                         -0.001802373415) *
                            y +
                        -0.0005113756561);
            return max((((((p5 * x + p4) * x + p3) * x + p2) * x + p1) * x + p0), 0.0);
        }
        else if (logbeff < 6.0)
        {
            float y = (logbeff - (4.0)) * 0.5;
            float p0 = (((((-0.009401692603 * y + 0.01833541451) * y + -0.006886985727) * y + 0.0332897461) * y +
                         3.245749463) *
                            y +
                        6.456011084);
            float p1 = (((((-0.000132441202 * y + -0.00250060933) * y + -0.01322975903) * y + -0.04611346899) * y +
                         -0.1112800962) *
                            y +
                        -0.1078419585);
            float p2 =
                (((((0.004309179477 * y + 0.01055965759) * y + 0.01910213421) * y + 0.04870504503) * y + 0.1099249745) *
                     y +
                 0.1048246615);
            float p3 = (((((-0.005143411127 * y + -0.01308178897) * y + -0.02109639649) * y + -0.0426419899) * y +
                         -0.08344283724) *
                            y +
                        -0.07522474615);
            float p4 = (((((-0.00625670614 * y + -0.007480345085) * y + 0.009007704749) * y + 0.03650799983) * y +
                         0.06992707229) *
                            y +
                        0.05884174511);
            float p5 = (((((0.007339100459 * y + 0.01175807477) * y + 0.000887006616) * y + -0.01580644074) * y +
                         -0.03265092471) *
                            y +
                        -0.02700398527);
            return max((((((p5 * x + p4) * x + p3) * x + p2) * x + p1) * x + p0), 0.0);
        }
    }
    else if (logB < 40.0)
    {
        float x = (logB - (26.0)) * 0.07142857143;
        if (logbeff < -2.0)
        {
            float y = (logbeff - (-6.0)) * 0.25;
            float p0 = (((((0.03807844067 * y + 0.05470064787) * y + 0.01715336151) * y + 0.008057738167) * y +
                         0.01110752848) *
                            y +
                        0.003166080973);
            float p1 = (((((-2.997266631e-07 * y + -2.677017331e-07) * y + 1.671874161e-07) * y + 1.225286341e-07) * y +
                         -2.621498035e-08) *
                            y +
                        -8.258112025e-09);
            float p2 = (((((-1.377669817e-06 * y + -1.230482308e-06) * y + 7.684468932e-07) * y + 5.631909671e-07) * y +
                         -1.204925495e-07) *
                            y +
                        -3.795752572e-08);
            float p3 = (((((1.686868733e-06 * y + 1.506625303e-06) * y + -9.409432532e-07) * y + -6.895951471e-07) * y +
                         1.475398113e-07) *
                            y +
                        4.647696604e-08);
            float p4 = (((((3.448850004e-06 * y + 3.080411575e-06) * y + -1.923685153e-06) * y + -1.409883572e-06) * y +
                         3.016342781e-07) *
                            y +
                        9.502208458e-08);
            float p5 = (((((-3.617395706e-06 * y + -3.230931022e-06) * y + 2.017723496e-06) * y + 1.478788321e-06) * y +
                         -3.163793368e-07) *
                            y +
                        -9.966620379e-08);
            return max((((((p5 * x + p4) * x + p3) * x + p2) * x + p1) * x + p0), 0.0);
        }
        else if (logbeff < 2.0)
        {
            float y = (logbeff - (0.0)) * 0.5;
            float p0 =
                (((((-0.04916306945 * y + -0.161730062) * y + 0.1242007586) * y + 0.9873302705) * y + 1.489371401) * y +
                 0.871015401);
            float p1 = (((((7.863071698e-06 * y + 4.047904503e-06) * y + -3.349463136e-05) * y + -6.086966406e-05) * y +
                         -4.415286271e-05) *
                            y +
                        -1.331005461e-05);
            float p2 = (((((3.61349142e-05 * y + 1.86623931e-05) * y + -0.0001537882109) * y + -0.0002796225324) * y +
                         -0.0002028766506) *
                            y +
                        -6.116633284e-05);
            float p3 = (((((-4.425712649e-05 * y + -2.275299343e-05) * y + 0.0001885934424) * y + 0.0003426571363) * y +
                         0.0002485281132) *
                            y +
                        7.491553413e-05);
            float p4 = (((((-9.044311913e-05 * y + -4.68539239e-05) * y + 0.0003845943832) * y + 0.0006996242825) * y +
                         0.0005077171053) *
                            y +
                        0.0001530941846);
            float p5 = (((((9.48746962e-05 * y + 4.905070772e-05) * y + -0.0004036645263) * y + -0.0007340782005) * y +
                         -0.0005326419169) *
                            y +
                        -0.0001605961062);
            return max((((((p5 * x + p4) * x + p3) * x + p2) * x + p1) * x + p0), 0.0);
        }
        else if (logbeff < 6.0)
        {
            float y = (logbeff - (4.0)) * 0.5;
            float p0 =
                (((((-0.009432098746 * y + 0.01719548623) * y + -0.01309198993) * y + 0.01127014605) * y + 3.19152885) *
                     y +
                 6.402937101);
            float p1 =
                (((((-1.523222167e-06 * y + -1.168592852e-05) * y + -5.321707094e-05) * y + -0.0001890575894) * y +
                  -0.0004737707507) *
                     y +
                 -0.0004677543974);
            float p2 =
                (((((-6.563071371e-06 * y + -5.232534386e-05) * y + -0.0002416286122) * y + -0.0008636103525) * y +
                  -0.002171272039) *
                     y +
                 -0.002146511714);
            float p3 = (((((8.794524409e-06 * y + 6.647191065e-05) * y + 0.0003010181454) * y + 0.001066749804) * y +
                         0.002669630363) *
                            y +
                        0.002634301644);
            float p4 = (((((1.53879826e-05 * y + 0.0001276892219) * y + 0.0005978007324) * y + 0.002149154537) * y +
                         0.005420364882) *
                            y +
                        0.005365268211);
            float p5 =
                (((((-1.686006039e-05 * y + -0.0001362107403) * y + -0.0006319139457) * y + -0.002263027574) * y +
                  -0.005695747269) *
                     y +
                 -0.005633199837);
            return max((((((p5 * x + p4) * x + p3) * x + p2) * x + p1) * x + p0), 0.0);
        }
    }
    return 0.0;
}
float BHSOOuterLogU(float b)
{
    if (b > 0.0)
    {
        float e = exp(-0.5 * b);
        return 0.5 * b + log(0.5 * e + sqrt(1.0 + 0.25 * e * e));
    }
    return log(0.5 + sqrt(0.25 + exp(b)));
}
vec2 BHSOOuterThermalLogs(float logFlux, float logS0, float logRho0, out float valid)
{
    float logTg = 0.2 * (41.86386612 + logFlux + logS0);
    float logs0 = -29.54066453 + logTg;
    float logB = 46.68422442 + logRho0 - 1.5 * logs0 - 3.5 * logTg;
    float logbeff = -45.41288195 + 3.0 * logTg + 1.5 * logs0 - logRho0 + 0.9 * BHSOOuterLogU(logB);
    valid = logbeff <= 6.0 ? 1.0 : 0.0;
    float pressure = logbeff < -10.0 ? 0.0 : BHSOOuterLogPressure(clamp(logB, -20.0, 39.999), min(logbeff, 5.9999));
    float t = 0.2 * (BHSOOuterLogU(logB - 0.5 * pressure) - pressure);
    return vec2(logTg + t, logs0 + t + pressure);
}
#endif
#if DISK_FLOW_MODEL != 2
float BHSOEntropyPressureInverse(float y)
{
    if (y < -8.0)
    {
        float e = exp(y);
        return e / (1.0 + 7.375 * e);
    }
    if (y < 0.0)
    {
        float x = (y - (-4.0)) * 0.25;
        return ((((((((((-0.004551179219 * x + -0.004122886722) * x + 0.01623911303) * x + 0.01838167519) * x +
                      -0.02284204426) *
                         x +
                     -0.04143613182) *
                        x +
                    0.008108381331) *
                       x +
                   0.07474957559) *
                      x +
                  0.09276064769) *
                     x +
                 0.05805419961) *
                    x +
                0.0162459434);
    }
    else if (y < 8.0)
    {
        float x = (y - (4.0)) * 0.25;
        return ((((((((((-2.202187147e-05 * x + 3.790661333e-05) * x + 1.229404738e-05) * x + -0.0001051647484) * x +
                      0.0003560652886) *
                         x +
                     -0.00121088445) *
                        x +
                    0.003675148165) *
                       x +
                   -0.01064129668) *
                      x +
                  0.03207355469) *
                     x +
                 0.4515805526) *
                    x +
                0.6151560644);
    }
    else if (y < 32.0)
    {
        float x = (y - (20.0)) * 0.08333333333;
        return ((((((((((5.128871961e-05 * x + -0.000108814455) * x + 0.000102666642) * x + -0.0002478507216) * x +
                      0.0007136796585) *
                         x +
                     -0.001661653132) *
                        x +
                    0.003974580924) *
                       x +
                   -0.0102411135) *
                      x +
                  0.0293658628) *
                     x +
                 1.604207442) *
                    x +
                2.648652128);
    }
    else if (y < 96.0)
    {
        float x = (y - (64.0)) * 0.03125;
        return ((((((((((2.502898354e-05 * x + -5.49044372e-05) * x + 5.918897479e-05) * x + -0.0001504878805) * x +
                      0.0004396599562) *
                         x +
                     -0.001092266001) *
                        x +
                    0.002806063983) *
                       x +
                   -0.007756940718) *
                      x +
                  0.02399079562) *
                     x +
                 4.473397688) *
                    x +
                8.711830536);
    }
    else if (y < 256.0)
    {
        float x = (y - (176.0)) * 0.0125;
        return ((((((((((1.185850504e-05 * x + -2.783331845e-05) * x + 3.64329859e-05) * x + -9.666135087e-05) * x +
                      0.000285362445) *
                         x +
                     -0.000757215053) *
                        x +
                    0.002084121783) *
                       x +
                   -0.00615693636) *
                      x +
                  0.02041284249) *
                     x +
                 11.33868054) *
                    x +
                24.51230563);
    }
    return max(y, 0.0) / 7.0;
}
vec2 BHSOAdiabaticLogRatios(float logA, float beta)
{
    if (beta <= 0.0)
        return vec2(0.75, 0.5) * logA;
    float delta;
    if (beta >= 32.0)
    {
        // 大辐射压支对压力比的变化量作二阶展开，避免大数相减
        float ib = 1.0 / beta, ip = 1.0 / (1.0 + beta);
        float linear = 7.0 + ib + 0.375 * ip;
        float quadratic = -0.5 * ib * ib - 0.1875 * ip * ip;
        float t = 0.75 * logA;
        delta = 2.0 * t / (linear + sqrt(linear * linear + 4.0 * quadratic * t));
    }
    else
    {
        float y = 7.0 * beta + log(beta) + 0.375 * log(1.0 + beta) + 0.75 * logA;
        delta = BHSOEntropyPressureInverse(y) - beta;
    }
    float ratio = log(1.0 + delta / (1.0 + beta));
    float logT = 0.5 * logA - 2.0 * delta - 0.25 * ratio;
    return vec2(logA - 0.5 * logT - 0.5 * ratio, logT);
}
#endif
struct BHSOThermalState
{
    float rho, H, column, ur, mid, eff, Ti, Te, beta, valid;
};
struct BHSOThermalBoundary
{
    float a, ri, rg, rref, rhoRef, alpha, mdot, c3, orbitScale, temperatureRatio, valid;
    BHSOThermalState edge;
};

void BHSOThermalOrbit(float r, float a, float ri, out float ut, out float perp, out float w, out float J,
                      out float flux)
{
    float root = sqrt(r), omega = 1.0 / (r * root + a);
    float D = sqrt(max(1e-12, 1.0 - 3.0 / r + 2.0 * a / (r * root))) / (1.0 + a / (r * root));
    ut = 1.0 / D;
    float shear = 1.5 * root * omega * omega;
    perp = ut * omega * sqrt(max(1e-12, 1.0 - 4.0 * a / (r * root) + 3.0 * a * a / (r * r)));
    w = r * r * shear / perp;
    float oi = 1.0 / (ri * sqrt(ri) + a);
    // L_i D_i=(r_i²-2a sqrt(r_i)+a²)/(r_i sqrt(r_i)+a)
    float boundary = THERMAL_ISCO_STRESS * (ri * ri - 2.0 * a * sqrt(ri) + a * a) * oi;
    // Omega 和 D 的公共分母约去，仅请求通量时不必构造圆轨道四速
    float K = 1.5 / (r * r * r * root * max(1e-12, 1.0 - 3.0 / r + 2.0 * a / (r * root)));
    flux = BHSOThermalNTFlux(r, ri) + K * boundary;
    J = flux / K;
}
BHSOThermalState BHSOThermalEmpty(float rho)
{
    return BHSOThermalState(rho, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0);
}
#if DISK_FLOW_MODEL == 0
vec2 BHSOThinOuterLogs(float r, BHSOThermalBoundary p, out float logFlux, out float logS0, out float perp,
                       out float transport, out float valid)
{
    float ut, w, J, flux;
    BHSOThermalOrbit(r, p.a, p.ri, ut, perp, w, J, flux);
    float rate = p.mdot * THERMAL_RATE_CONSTANT * p.rg;
    logFlux = log(rate) + 2.0 * log(299792458.0) - log(12.56637061436) - 2.0 * log(p.rg) + log(flux);
    logS0 = log(rate / (6.28318530718 * 299792458.0 * p.rg)) + log(J * ut / (r * p.alpha * w));
    float logRho0 = logS0 + log(perp / (THERMAL_GAUSSIAN * p.rg));
    transport = p.alpha * w / (J * ut);
    return BHSOOuterThermalLogs(logFlux, logS0, logRho0, valid);
}
#endif
#if DISK_FLOW_MODEL == 1
float BHSOSlimLowRateLogUr(float r, BHSOThermalBoundary p)
{
    return log(p.alpha) + 2.0 * (log(p.mdot) - log(1.088662108 * r)) - 0.5 * log(r) +
           0.5 * log(1.0 - 2.0 / r + p.a * p.a / (r * r));
}
#endif
BHSOThermalState BHSOThermalOuter(float r, BHSOThermalBoundary p)
{
    BHSOThermalState s = BHSOThermalEmpty(p.rhoRef);
    s.valid = p.valid;
    if (p.alpha <= 0.0)
        return s;
#if DISK_FLOW_MODEL == 0
    float logFlux, logS0, perp, transport, valid;
    vec2 logs = BHSOThinOuterLogs(r, p, logFlux, logS0, perp, transport, valid);
    s.mid = exp(logs.x);
    s.H = p.rg * exp(0.5 * logs.y) / perp;
    s.column = exp(logS0 - logs.y);
    s.rho = s.column / (THERMAL_GAUSSIAN * s.H);
    s.ur = transport * exp(logs.y);
    s.eff = exp(0.25 * (logFlux - log(5.670374419e-8)));
    s.beta = exp(THERMAL_RAD_CONSTANT + 3.0 * logs.x - log(s.rho));
    s.Ti = s.mid;
    s.Te = s.mid;
    s.valid *= valid;
#elif DISK_FLOW_MODEL == 1
    // 极小流量时在对数域构造同一渐近解，避免 f 和径向速度下溢后出现除零。
    if (p.mdot / r < 1e-10)
    {
        float logF = 2.0 * (log(p.mdot) - log(1.088662108 * r));
        float logUr = BHSOSlimLowRateLogUr(r, p);
        float logH = log(3.0 * r * p.rg) + 0.5 * logF;
        float logColumn = log(2.0 / 0.034) + log(p.mdot) - log(r) - logUr;
        float logRho = logColumn - log(32.0 / 35.0) - logH;
        float logMid =
            0.25 * (logColumn + logF + 2.0 * log(299792458.0) - log(r) - log((256.0 / 315.0) * THERMAL_ARAD) - logH);
        s.ur = exp(logUr);
        s.H = exp(logH);
        s.column = exp(logColumn);
        s.rho = exp(logRho);
        s.mid = exp(logMid);
        s.eff = exp(logMid + 0.25 * (log(32.0 / (3.0 * 0.034)) - logColumn));
        s.beta = exp(THERMAL_RAD_CONSTANT + 3.0 * logMid - logRho);
        s.Ti = s.mid;
        s.Te = s.mid;
        return s;
    }
    float f = BHSOThermalWataraiF(r, p.mdot), v = p.alpha * f / sqrt(r);
    s.ur = v * sqrt((r * r - 2.0 * r + p.a * p.a) / (1.0 - v * v)) / r;
    s.H = 3.0 * sqrt(f) * r * p.rg;
    s.column = 2.0 * p.mdot / (0.034 * r * s.ur);
    s.rho = s.column / ((32.0 / 35.0) * s.H);
    s.mid = pow(s.column * f * 299792458.0 * 299792458.0 / (r * (256.0 / 315.0) * THERMAL_ARAD * s.H), 0.25);
    // 表面温度沿用 Watarai 的散射扩散归一化，不误用 Gaussian 薄盘因子
    s.eff = s.mid * pow(32.0 / (3.0 * 0.034 * s.column), 0.25);
    s.beta = exp(THERMAL_RAD_CONSTANT + 3.0 * log(s.mid) - log(s.rho));
    s.Ti = s.mid;
    s.Te = s.mid;
#else
    float v = 1.5 * p.alpha * p.c3 / sqrt(r);
    s.ur = v * sqrt((r * r - 2.0 * r + p.a * p.a) / (1.0 - v * v)) / r;
    s.H = sqrt(p.c3) * r * p.rg;
    s.column = 2.0 * p.mdot / (0.034 * r * s.ur);
    s.rho = s.column / (THERMAL_GAUSSIAN * s.H);
    float gasSound = p.c3 * 299792458.0 * 299792458.0 / r * ADAF_MAGNETIC_BETA / (1.0 + ADAF_MAGNETIC_BETA);
    s.Te = gasSound / (THERMAL_KB_MP * (p.temperatureRatio / 1.30 + 1.0 / 1.18));
    s.Ti = p.temperatureRatio * s.Te;
    // ADAF 不存在这里可直接使用的黑体 T_eff，故留零，显示层需要使用单独的谱
#endif
    return s;
}
float BHSOThermalPlungeUr(float r, BHSOThermalBoundary p, out float valid)
{
    float a = p.a, ri = p.ri, ui = p.edge.ur, delta = r * r - 2.0 * r + a * a;
    float ei = ui * ui * ri * ri / (ri * ri - 2.0 * ri + a * a), d = ri - r;
#if DISK_FLOW_MODEL != 2
    float pot = (1.0 + ei) * (2.0 / (3.0 * ri)) * r * d * d * d + ei * delta * r * r;
#else
    float gtt = -1.0 + 2.0 / ri, gtp = -2.0 * a / ri, gpp = ri * ri + a * a + 2.0 * a * a / ri;
    float drag = -gtp / gpp, omega = drag + p.orbitScale * (1.0 / (ri * sqrt(ri) + a) - drag);
    float ut = inversesqrt(-(gtt + 2.0 * gtp * omega + gpp * omega * omega));
    float E = -(gtt + gtp * omega) * ut * sqrt(1.0 + ei), L = (gtp + gpp * omega) * ut * sqrt(1.0 + ei);
    float K = L - a * E, A = E * E - 1.0, B = a * a * A - L * L;
    float p0 = ui * ui * ri * ri * ri * ri, p1 = 4.0 * A * ri * ri * ri + 6.0 * ri * ri + 2.0 * B * ri + 2.0 * K * K;
    float p2 = 6.0 * A * ri * ri + 6.0 * ri + B;
    d = -d;
    float pot = ((((A * d + 4.0 * A * ri + 2.0) * d + p2) * d + p1) * d + p0);
#endif
    valid = pot >= -1e-5 * max(1.0, r * r * r * r) ? 1.0 : 0.0;
    if (valid < 0.5)
        return ui;
    return sqrt(max(pot, 0.0)) / (r * r);
}
vec2 BHSOInnerThermalLogs(float r, BHSOThermalBoundary p, out float ur, out float logColumn, out float valid)
{
    ur = max(BHSOThermalPlungeUr(r, p, valid), 1e-30);
    float logR = log(p.ri / r);
    logColumn = logR + log(p.edge.ur / ur);
#if DISK_FLOW_MODEL == 1
    if (p.mdot / p.ri < 1e-10)
        logColumn = logR + BHSOSlimLowRateLogUr(p.ri, p) - log(ur);
#endif
    float logA = 2.0 * logR + logColumn;
    if (logA < -40.0 || logA > 20.0)
        valid = 0.0;
    logA = clamp(logA, -40.0, 20.0);
#if DISK_FLOW_MODEL == 2
    float gamma = clamp(ADAF_ADIABATIC_INDEX, 1.334, 1.6666667);
    float logd = 2.0 / (gamma + 1.0) * logA;
    return vec2(logd, (gamma - 1.0) * logd);
#else
    return BHSOAdiabaticLogRatios(logA, p.edge.beta);
#endif
}
BHSOThermalState BHSOEvaluateThermal(float r, BHSOThermalBoundary p)
{
    if (p.edge.valid < 0.5)
        return p.edge;
    if (r >= p.ri)
        return BHSOThermalOuter(r, p);
    float horizon = 1.0 + sqrt(max(0.0, 1.0 - p.a * p.a));
    BHSOThermalState s = p.edge;
    s.valid *= r >= horizon ? 1.0 : 0.0;
    r = max(r, horizon);
    float allowed, logColumn;
    vec2 logs = BHSOInnerThermalLogs(r, p, s.ur, logColumn, allowed);
    if (allowed < 0.5)
    {
        s.valid = 0.0;
    }
#if DISK_FLOW_MODEL == 2
    s.rho *= exp(logs.x);
    s.Ti *= exp(logs.y);
    s.Te *= exp(logs.y);
#else
    s.rho *= exp(logs.x);
    s.mid *= exp(logs.y);
    s.Ti = s.mid;
    s.Te = s.mid;
    s.beta = exp(THERMAL_RAD_CONSTANT + 3.0 * log(s.mid) - log(s.rho));
#endif
    s.H = p.edge.H * exp(logColumn - logs.x);
#if DISK_FLOW_MODEL == 1
    s.column = (32.0 / 35.0) * s.rho * s.H;
    s.eff = p.edge.eff * (s.mid / p.edge.mid) * pow(p.edge.column / s.column, 0.25);
#else
    s.column = THERMAL_GAUSSIAN * s.rho * s.H;
#if DISK_FLOW_MODEL == 0
    float kappa = 0.034 + 6.4e18 * s.rho * pow(s.mid, -3.5);
    float kappaEdge = 0.034 + 6.4e18 * p.edge.rho * pow(p.edge.mid, -3.5);
    // 边界通量保持同一有限值，免得拟合产生的小扩散残差变成 ISCO 处的温度台阶
    s.eff = p.edge.eff * exp(logs.y) * pow(kappaEdge * p.edge.column / (kappa * s.column), 0.25);
#endif
#endif
    return s;
}

// 吸积率直接给定，不通过参考密度求解流量。
BHSOThermalBoundary BuildAccretionBoundary(float a, float ri, float rg, float mdot, float alpha)
{
    BHSOThermalBoundary p;
    p.a = a;
    p.ri = ri;
    p.rg = rg;
    p.rref = 2.0 * ri;
    p.rhoRef = 0.0;
    p.alpha = alpha;
    p.mdot = mdot;
    p.c3 = 0.0;
    p.orbitScale = 1.0;
    p.temperatureRatio = 1.0;
    p.valid = alpha > 0.0 && mdot > 0.0 && rg > 0.0 ? 1.0 : 0.0;
    p.edge = BHSOThermalEmpty(0.0);
    if (p.valid < 0.5)
        return p;
#if DISK_FLOW_MODEL == 0
    BHSOInitializeNTFit(ri);
#elif DISK_FLOW_MODEL == 2
    float gamma = clamp(ADAF_ADIABATIC_INDEX, 1.334, 1.6666667);
    float ep = max(0.0, (1.666666667 - gamma) / (gamma - 1.0)) / clamp(ADAF_ADVECTION_FRACTION, 0.01, 1.0);
    float A = 5.0 + 2.0 * ep, den = A * (sqrt(1.0 + 18.0 * alpha * alpha / (A * A)) + 1.0);
    p.c3 = 4.0 / den;
    p.orbitScale = sqrt(4.0 * ep / den);
    p.temperatureRatio = (ADAF_R_LOW + ADAF_R_HIGH * ADAF_MAGNETIC_BETA * ADAF_MAGNETIC_BETA) /
                         (1.0 + ADAF_MAGNETIC_BETA * ADAF_MAGNETIC_BETA);
#endif
    p.edge = BHSOThermalOuter(ri, p);
    p.rhoRef = BHSOThermalOuter(p.rref, p).rho;
    return p;
}

// 氢氦成分：质量分数 X=0.7、Y=0.3。温度和密度采用 SI。
// 550 nm 灰消光：电子散射和自由自由吸收；不含金属、分子和光致电离。
struct BHSOGasComposition
{
    vec3 ion;
    vec2 neutral;
};
float BHSOGasIonRoot(float s, float background, float nuclei)
{
    float b = background + s;
    return 2.0 * s / (b + sqrt(b * b + 4.0 * nuclei * s));
}
BHSOGasComposition BHSOGasFractions(vec3 s, float e)
{
    BHSOGasComposition q;
    vec3 he = vec3(e * e, s.y * e, s.y * s.z);
    he /= he.x + he.y + he.z;
    q.ion = vec3(s.x / (e + s.x), he.yz);
    q.neutral = vec2(e / (e + s.x), he.x);
    return q;
}
BHSOGasComposition BHSOGasLTE(float T, float rho)
{
    float logS = -12.41955011 + 1.5 * log(max(T, 1.0)) - log(max(rho, 1e-35));
    vec3 s =
        exp(clamp(vec3(logS) + vec3(0.0, 1.386294361, 0.0) - vec3(157803.2622, 285324.778, 631491.8821) / max(T, 1.0),
                  vec3(-80.0), vec3(30.0)));
    // 分离电离阶段的解析估计，加一次电荷残差校正
    float h = BHSOGasIonRoot(s.x, 0.0, 0.7);
    float he1 = BHSOGasIonRoot(s.y, 0.7 * h, 0.075);
    float he2 = BHSOGasIonRoot(s.z, 0.7 * h + 0.075, 0.075);
    float e = max(0.7 * h + 0.075 * (he1 + he2), 1e-18);
    BHSOGasComposition q = BHSOGasFractions(s, e);
    float heCharge = q.ion.y + 2.0 * q.ion.z;
    float charge = 0.7 * q.ion.x + 0.075 * heCharge;
    float response = 0.7 * q.ion.x * q.neutral.x + 0.075 * max(0.0, q.ion.y + 4.0 * q.ion.z - heCharge * heCharge);
    e += (charge - e) / (1.0 + response / e);
    return BHSOGasFractions(s, max(e, 1e-18));
}
vec3 BHSOGasCIERatios(float logT)
{
    if (logT < 9.210340372)
    {
        float x = (logT - 8.60835397) * 1.66116709;
        return (((((((vec3(0.0001656200771, 0.0002996166368, 0.0006625864323) * x +
                      vec3(-0.001929809242, -0.003490014136, -0.007717516057)) *
                         x +
                     vec3(0.01897667416, 0.03433209571, 0.07592388345)) *
                        x +
                    vec3(-0.1576655226, -0.2851644014, -0.6305794509)) *
                       x +
                   vec3(1.047826658, 1.895110889, 4.191025167)) *
                      x +
                  vec3(-5.21618784, -9.441711194, -20.87687217)) *
                     x +
                 vec3(18.12573403, 32.1464443, 69.95218509)) *
                    x +
                vec3(-20.14865189, -44.58180724, -109.9121482));
    }
    if (logT < 10.81977828)
    {
        float x = (logT - 10.01505933) * 1.242669869;
        return (((((((vec3(0.0003129339089, -0.03799066763, 0.00124884554) * x +
                      vec3(-0.002727154768, -0.06471638354, -0.01090051472)) *
                         x +
                     vec3(0.01978453049, 0.0331147139, 0.07934665148)) *
                        x +
                    vec3(-0.1236638643, -0.2010441644, -0.4931752134)) *
                       x +
                   vec3(0.6121631783, 1.107613854, 2.453355779)) *
                      x +
                  vec3(-2.276845519, -4.134080586, -9.122172516)) *
                     x +
                 vec3(6.753909548, 11.31893466, 23.534158)) *
                    x +
                vec3(3.457674803, -3.414359893, -21.51316243));
    }
    if (logT < 12.20607265)
    {
        float x = (logT - 11.51292546) * 1.442695041;
        return (((((((vec3(2.588641326e-05, -0.1619302779, 9.821368657e-05) * x +
                      vec3(-0.0002330540984, 0.2363917537, -0.0009896954202)) *
                         x +
                     vec3(0.002132772778, 0.2216368397, 0.008381297291)) *
                        x +
                    vec3(-0.0155702731, -0.7052686958, -0.06099092986)) *
                       x +
                   vec3(0.08406610708, 0.6845530292, 0.3501172054)) *
                      x +
                  vec3(-0.3850129116, -0.1934377843, -1.49931168)) *
                     x +
                 vec3(2.027195467, 0.4963409003, 5.14821761)) *
                    x +
                vec3(10.95484471, 6.511113095, 1.996804364));
    }
    if (logT < 14.50865774)
    {
        float x = (logT - 13.35736519) * 0.8685889638;
        return (((((((vec3(0.0001079808623, 0.000785498892, 0.000498561546) * x +
                      vec3(-0.001486107884, -0.0008835554099, -0.003083561138)) *
                         x +
                     vec3(0.004488133627, -0.001686319816, 0.01830188373)) *
                        x +
                    vec3(-0.01021657531, 0.0238684182, -0.07410251277)) *
                       x +
                   vec3(0.06150854054, -0.09865293883, 0.23366975)) *
                      x +
                  vec3(-0.2583850392, 0.07108097578, -0.6663195154)) *
                     x +
                 vec3(1.644990567, 1.777439848, 2.527038644)) *
                    x +
                vec3(14.64863135, 8.673426801, 9.465341677));
    }
    if (logT < 19.11382792)
    {
        float x = (logT - 16.81124283) * 0.4342944819;
        return (((((((vec3(-0.001126526614, -0.004918664891, -0.0007465772399) * x +
                      vec3(-0.001751431848, 0.011298598, 0.004639951462)) *
                         x +
                     vec3(0.01616831917, -0.001241801314, 0.01235146481)) *
                        x +
                    vec3(-0.03695943962, -0.0366394507, -0.08481373244)) *
                       x +
                   vec3(0.03594550162, 0.1000231042, 0.1543847556)) *
                      x +
                  vec3(0.04908602489, -0.1526827048, -0.02169442911)) *
                     x +
                 vec3(2.331826202, 2.777624259, 2.474551239)) *
                    x +
                vec3(18.46207084, 13.49488588, 14.24377984));
    }
    return vec3(30.0);
}
BHSOGasComposition BHSOGasCIE(float T)
{
    BHSOGasComposition q;
    if (T <= 3000.0)
    {
        q.ion = vec3(0.0);
        q.neutral = vec2(1.0);
        return q;
    }
    if (T >= 2e8)
    {
        q.ion = vec3(1.0, 0.0, 1.0);
        q.neutral = vec2(0.0);
        return q;
    }
    vec3 v = BHSOGasCIERatios(log(T));
    float h = exp(-abs(v.x));
    vec2 hydrogen = (v.x >= 0.0 ? vec2(h, 1.0) : vec2(1.0, h)) / (1.0 + h);
    vec3 he = vec3(0.0, v.y, v.y + v.z);
    he = exp(he - max(he.x, max(he.y, he.z)));
    he /= he.x + he.y + he.z;
    q.ion = vec3(hydrogen.y, he.yz);
    q.neutral = vec2(hydrogen.x, he.x);
    return q;
}
vec2 BHSOGasChargeFactors(BHSOGasComposition q)
{
    // 每rho/mp的电子数、离子Z²。避免直接相乘两个~1e25的数密度
    return vec2(0.7 * q.ion.x + 0.075 * (q.ion.y + 2.0 * q.ion.z), 0.7 * q.ion.x + 0.075 * (q.ion.y + 4.0 * q.ion.z));
}
vec2 BHSOGasKappa(float T, float rho)
{
    vec2 factors;
    if (T >= 1e6 && rho <= 0.01)
        factors = vec2(0.85, 1.0);
    else
    {
#if DISK_GAS_EQUILIBRIUM == 1
        BHSOGasComposition q = BHSOGasCIE(T);
#else
        BHSOGasComposition q = BHSOGasLTE(T, rho);
#endif
        factors = BHSOGasChargeFactors(q);
    }
    float x = 26159.57959 / max(T, 1.0);
    float stimulated = x < 0.03 ? x * (1.0 + x * (-0.5 + x / 6.0)) : 1.0 - exp(-x);
    return vec2(0.039772638621 * factors.x,
                81487704.164 * (rho * factors.x) * (factors.y * inversesqrt(max(T, 1.0)) * stimulated));
}
vec2 BHSOGasLocal(float T, float rho, float z, float pathLength)
{
    float profile;
#if DISK_FLOW_MODEL == 1
    float shape = max(1.0 - z * z, 1e-6);
    profile = shape * shape * shape;
    T *= shape;
#else
    profile = exp(-4.5 * z * z);
#endif
    rho *= profile;
    vec2 kappa = BHSOGasKappa(T, rho);
    return (rho * pathLength) * kappa;
}
float BHSOThermalWeight(vec2 depths)
{
    depths = clamp(depths, vec2(0.0), vec2(1e15)); // x散射，y吸收
    float tau2 = 3.0 * depths.y * (depths.x + depths.y);
    // 去掉不足1%的两端尾巴，只在过渡区同时求两种连续谱
    return smoothstep(0.01, 0.99, tau2 / (1.0 + tau2));
}
float BHSOFreeFreeFactor(float theta)
{
    // Narayan-Yi 1995 (3.4)-(3.8)，合并电子-离子与电子-电子的总发射率
    if (theta < 1.0)
    {
        float root = sqrt(theta);
        float ei = 1.015898175 * root * (1.0 + 1.781 * pow(theta, 1.34));
        float ee = (2.56 / 1.48) * theta * root * (1.0 + 1.1 * theta + theta * theta - 1.25 * theta * theta * root);
        return ei + ee;
    }
    return theta *
           ((9.0 / (2.0 * kPi)) * (log(1.123 * theta + 0.48) + 1.5) + (3.40 / 1.48) * (log(1.123 * theta) + 1.28));
}
float BHSOFreeFreeAbsorptionRatio(float rho, float theta, float factor)
{
    // 用同一种子谱的 j_nu/B_nu 在550nm取得单标量光学吸收
    // 热端用小量式免去相减误差和额外exp，冷端使用完整受激修正，避免外推多项式产生负吸收
    float x = 4.411471982e-6 / theta;
    float stimulated = x < 0.03 ? 1.0 + x * (-0.5 + x * (1.0 / 6.0 - x / 24.0)) : (1.0 - exp(-x)) / x;
    return 0.1341158104 * rho * factor * stimulated / (theta * theta);
}
float BHSOADAFHardening(float theta, float tau)
{
#if ADAF_COMPTON_HARDENING == 1
    float t = min(tau, 1e8), y = (4.0 * theta + 16.0 * theta * theta) * t * (1.0 + t);
    // 固定总能量的指数谱频率拉伸。1..3饱和，以Wien均能3kTe作轻量代理，不乘exp(y)
    return 1.0 + 2.0 * y / (1.0 + y);
#else
    return 1.0;
#endif
}

// 常数 Gaunt 因子的自由自由连续谱，在 CIE 1931 可见带内积分。
vec3 BHSOFreeFreeXYZ(float T)
{
    if (T < 300.0)
        return vec3(0.0);
    if (T >= 1e5)
    {
        float x = 1e5 / T;
        return x * ((((vec3(1.13520746e-05, 1.003902303e-05, 3.314486133e-05) * x +
                       vec3(-0.000161166043, -0.0001508977731, -0.0004118354008)) *
                          x +
                      vec3(0.001754384562, 0.00171168064, 0.003847610984)) *
                         x +
                     vec3(-0.01300791124, -0.01302285585, -0.02402607043)) *
                        x +
                    vec3(0.04920747627, 0.04983633562, 0.07521041977));
    }
    float logT = log(T);
    if (logT < 6.907755279)
    {
        float x = (logT - 6.305768877) * 1.66116709;
        return exp((((((((vec3(0.03828929839, 0.03693795728, 0.08370812217) * x +
                          vec3(-0.08793084885, -0.0892366347, 0.02716795746)) *
                             x +
                         vec3(0.0008135086008, 0.007890935244, -0.2645911771)) *
                            x +
                        vec3(0.1329170017, 0.123599321, -0.4276023284)) *
                           x +
                       vec3(0.6235722864, 0.6120334944, 1.838649772)) *
                          x +
                      vec3(-5.995205886, -5.9008329, -6.534116389)) *
                         x +
                     vec3(22.9185095, 23.07953346, 26.30083294)) *
                        x +
                    vec3(-39.83814683, -40.78417807, -49.36034349)));
    }
    if (logT < 8.29404964)
    {
        float x = (logT - 7.60090246) * 1.442695041;
        return exp((((((((vec3(-0.0001532890818, -0.00017768861, -0.003886742494) * x +
                          vec3(0.0002229450299, -0.0003008996645, 0.01174432477)) *
                             x +
                         vec3(0.007361389489, 0.008102214157, -0.01209235709)) *
                            x +
                        vec3(-0.09028835582, -0.08144951722, -0.06919959727)) *
                           x +
                       vec3(0.5947762681, 0.5724758558, 0.6862570862)) *
                          x +
                      vec3(-2.706087719, -2.76629675, -3.453321274)) *
                         x +
                     vec3(7.462679955, 7.779522334, 9.863322086)) *
                        x +
                    vec3(-11.34635847, -11.70626339, -14.29200853)));
    }
    if (logT < 9.680344001)
    {
        float x = (logT - 8.987196821) * 1.442695041;
        return exp((((((((vec3(5.239791389e-05, 1.351016527e-05, 2.730119335e-07) * x +
                          vec3(-0.0005281841987, -0.0002862957573, -0.0003508223372)) *
                             x +
                         vec3(0.003686421957, 0.003305395605, 0.004323261969)) *
                            x +
                        vec3(-0.025581188, -0.02731121844, -0.03495475309)) *
                           x +
                       vec3(0.1564874482, 0.1687688571, 0.2119273337)) *
                          x +
                      vec3(-0.720542657, -0.7564924035, -0.9386145174)) *
                         x +
                     vec3(1.475961977, 1.529195456, 2.045231975)) *
                        x +
                    vec3(-3.695006301, -3.709013867, -4.033777106)));
    }
    if (logT < 11.51292546)
    {
        float x = (logT - 10.59663473) * 1.091356668;
        return exp((((((((vec3(4.29203027e-05, 5.533461424e-05, 7.478799589e-05) * x +
                          vec3(-0.0003967891527, -0.000485000523, -0.0006253006785)) *
                             x +
                         vec3(0.002957763627, 0.003309015331, 0.004151720551)) *
                            x +
                        vec3(-0.01761848753, -0.01860606852, -0.02305145999)) *
                           x +
                       vec3(0.08061214934, 0.08248928043, 0.1015367634)) *
                          x +
                      vec3(-0.2704345622, -0.2721423861, -0.3338543824)) *
                         x +
                     vec3(-0.3185544437, -0.3200034078, -0.1860478029)) *
                        x +
                    vec3(-2.751961772, -2.734736848, -2.468967636)));
    }
    return vec3(0.0);
}
vec3 BHSOFreeFreeColor(float T)
{
    if (T < 300.0)
        return vec3(0.0);
    vec2 q;
    if (T >= 1e5)
    {
        float x = 1e5 / T;
        q = (((((vec2(7.167193205e-06, 6.377151246e-05) * x + vec2(-2.499816468e-06, -1.893353604e-05)) * x +
                vec2(1.291771273e-05, -0.0002553538827)) *
                   x +
               vec2(0.0006072944383, 0.008166990041)) *
                  x +
              vec2(-0.04114726377, -0.1615379461)) *
                 x +
             vec2(1.078698871, 1.589358901));
    }
    else
    {
        float logT = log(T);
        if (logT < 6.90775527898)
        {
            float x = (logT - 6.30576887682) * 1.66116709017;
            q = (((((vec2(0.0009304566333, 8.363701578e-05) * x + vec2(-0.0009895063782, 0.0004346231454)) * x +
                    vec2(0.003367303352, -0.0002634872179)) *
                       x +
                   vec2(0.02903068658, -0.003527218288)) *
                      x +
                  vec2(0.04103120084, -0.005044656982)) *
                     x +
                 vec2(-0.09111564773, -0.008885659152));
        }
        else if (logT < 8.2940496401)
        {
            float x = (logT - 7.60090245954) * 1.44269504089;
            q = (((((vec2(0.0004138020148, -0.003756868759) * x + vec2(-0.003226944182, -0.0004885232473)) * x +
                    vec2(-0.01048303854, 0.03053187124)) *
                       x +
                   vec2(0.04183257159, 0.06320476407)) *
                      x +
                  vec2(0.2261137314, 0.03853688343)) *
                     x +
                 vec2(0.1596388618, -0.0145491265));
        }
        else if (logT < 9.68034400122)
        {
            float x = (logT - 8.98719682066) * 1.44269504089;
            q = (((((vec2(-0.0002063691152, 0.002743622765) * x + vec2(0.002972949175, 0.0005822655753)) * x +
                    vec2(-0.0050800264, -0.03574342708)) *
                       x +
                   vec2(-0.03708475899, 0.03310686618)) *
                      x +
                  vec2(0.2215620486, 0.397083774)) *
                     x +
                 vec2(0.6647040262, 0.4438860762));
        }
        else if (logT < 11.512925465)
        {
            float x = (logT - 10.5966347331) * 1.09135666794;
            q = (((((vec2(-0.0002137830271, -0.002273432696) * x + vec2(-0.0008826887267, 0.004395156338)) * x +
                    vec2(0.008962067181, 0.01215810163)) *
                       x +
                   vec2(-0.03639580114, -0.09837370688)) *
                      x +
                  vec2(0.08690841181, 0.2871685983)) *
                     x +
                 vec2(0.97978379, 1.232622007));
        }
        else
            q = vec2(0.0);
    }
    vec3 rgb = max(vec3(1.0, q), vec3(0.0));
    return rgb / max(rgb.r, max(rgb.g, rgb.b));
}

#if USER_DISK_HYDROGEN_SPECTRUM == 1
vec3 BHSOHydrogenCMF(float wavelength)
{
    if (wavelength < 360.0 || wavelength > 830.0)
        return vec3(0.0);
    if (wavelength <= 400.0)
    {
        float x = (wavelength - 380.0) * 0.05;
        return max((((((((vec3(-0.0005241284843, -1.216444294e-05, -0.002527243295) * x +
                          vec3(-0.0001903757118, -1.46865924e-05, -0.000916514177)) *
                             x +
                         vec3(0.002011574068, 3.893960009e-05, 0.009668041088)) *
                            x +
                        vec3(0.003107413561, 9.182683644e-05, 0.0148316651)) *
                           x +
                       vec3(0.002748194438, 9.013617842e-05, 0.0129895786)) *
                          x +
                      vec3(0.003057263297, 8.646465224e-05, 0.01444348415)) *
                         x +
                     vec3(0.002933093848, 8.091414606e-05, 0.0138642967)) *
                        x +
                    vec3(0.001328946104, 3.817140255e-05, 0.006263696948)),
                   vec3(0.0));
    }
    if (wavelength <= 440.0)
    {
        float x = (wavelength - 420.0) * 0.05;
        return max((((((((vec3(-0.05309936798, -0.0007820627945, -0.2501205542) * x +
                          vec3(0.09365342436, 0.002503797046, 0.4501011857)) *
                             x +
                         vec3(0.1458280244, 0.001261326159, 0.681435729)) *
                            x +
                        vec3(-0.2016191837, -0.005382090393, -0.9736666362)) *
                           x +
                       vec3(-0.2119093846, 0.0006375435489, -0.9821395895)) *
                          x +
                      vec3(0.1548601816, 0.01057624824, 0.7851327188)) *
                         x +
                     vec3(0.2855862339, 0.01017780184, 1.387600151)) *
                        x +
                    vec3(0.1361935967, 0.004063739517, 0.6544544051)),
                   vec3(0.0));
    }
    if (wavelength <= 480.0)
    {
        float x = (wavelength - 460.0) * 0.05;
        return max((((((((vec3(-0.04310979059, -0.002038951804, -0.2528619783) * x +
                          vec3(-0.03710967944, -0.004869683996, -0.194776859)) *
                             x +
                         vec3(0.09943224133, 0.002827458255, 0.5968378674)) *
                            x +
                        vec3(0.08797417779, 0.009922924408, 0.4668714597)) *
                           x +
                       vec3(-0.0496028407, 0.005811641981, -0.3982792413)) *
                          x +
                      vec3(-0.1205184798, 0.01597931391, -0.6655933291)) *
                         x +
                     vec3(-0.1334350484, 0.05140690915, -0.4151571047)) *
                        x +
                    vec3(0.2914286776, 0.05995442267, 1.672432017)),
                   vec3(0.0));
    }
    if (wavelength <= 520.0)
    {
        float x = (wavelength - 500.0) * 0.05;
        return max((((((((vec3(-0.001868155604, -0.01174303562, -0.02932046548) * x +
                          vec3(-0.007287749103, 0.008910577644, 0.005780342924)) *
                             x +
                         vec3(-0.0012272619, 0.01130510277, 0.08660194845)) *
                            x +
                        vec3(0.02474130308, -0.04662140796, 0.01629811523)) *
                           x +
                       vec3(0.01235184576, -0.01198797375, -0.1512286444)) *
                          x +
                      vec3(0.0572141783, 0.1387581864, 0.1515724814)) *
                         x +
                     vec3(-0.02553541945, 0.2977180805, -0.2737992294)) *
                        x +
                    vec3(0.004913952932, 0.3238816628, 0.2728035492)),
                   vec3(0.0));
    }
    if (wavelength <= 560.0)
    {
        float x = (wavelength - 540.0) * 0.05;
        return max((((((((vec3(-0.003749149975, -0.004671891062, -0.003490867029) * x +
                          vec3(0.004956192738, -0.0005054773802, 0.005503878841)) *
                             x +
                         vec3(-0.001666526666, 0.00349718632, 0.00170484476)) *
                            x +
                        vec3(-0.002580275975, 0.002092856822, -0.006608555021)) *
                           x +
                       vec3(0.003443369488, 0.01381523904, -0.002644442522)) *
                          x +
                      vec3(0.03623370048, -0.1029004024, 0.021899735)) *
                         x +
                     vec3(0.2674475747, 0.129646153, -0.0327710784)) *
                        x +
                    vec3(0.2904659863, 0.9539699433, 0.02029854204)),
                   vec3(0.0));
    }
    if (wavelength <= 600.0)
    {
        float x = (wavelength - 580.0) * 0.05;
        return max((((((((vec3(-0.0002714638301, -0.00237836547, -0.0005885781962) * x +
                          vec3(-0.00825723177, -0.005410441394, -0.001386450036)) *
                             x +
                         vec3(-0.002018027147, 0.001696510698, 0.000757932255)) *
                            x +
                        vec3(0.009503188951, 0.01294987131, 0.002806732128)) *
                           x +
                       vec3(-0.03827399338, 0.01807602984, -0.0009614469386)) *
                          x +
                      vec3(-0.08940191385, -0.06451733821, -0.0007377334834)) *
                         x +
                     vec3(0.2741624642, -0.1994581099, -0.0007753760055)) *
                        x +
                    vec3(0.9161300574, 0.8698749174, 0.001639112485)),
                   vec3(0.0));
    }
    if (wavelength <= 640.0)
    {
        float x = (wavelength - 620.0) * 0.05;
        return max((((((((vec3(-0.01533755673, -0.004661001121, 0.0002567479804) * x +
                          vec3(-0.05015455932, -0.02048384717, -0.0007152473058)) *
                             x +
                         vec3(0.01243427747, 0.0045814026, -0.0002027071659)) *
                            x +
                        vec3(0.09575254891, 0.03710685626, 0.001077423483)) *
                           x +
                       vec3(0.07462696005, 0.01341683127, -0.0001847304426)) *
                          x +
                      vec3(-0.1454889178, 0.00522773071, -0.0001515123578)) *
                         x +
                     vec3(-0.3790184372, -0.2414186972, -0.0002494635598)) *
                        x +
                    vec3(0.8538492734, 0.3807655802, 0.0001803781363)),
                   vec3(0.0));
    }
    if (wavelength <= 700.0)
    {
        float x = (wavelength - 670.0) * 0.03333333333;
        return max((((((((vec3(-0.002408201071, -0.001143784039, 3.736431347e-05) * x +
                          vec3(0.01504057272, 0.005794564574, -5.838189589e-06)) *
                             x +
                         vec3(0.01924360866, 0.005754194775, -7.292215137e-05)) *
                            x +
                        vec3(-0.03091690271, -0.008131348355, 2.44866531e-05)) *
                           x +
                       vec3(-0.06450238723, -0.02684584564, 2.772770136e-05)) *
                          x +
                      vec3(0.1581563545, 0.05990936878, -8.205731828e-06)) *
                         x +
                     vec3(-0.1706453654, -0.06324022952, -2.226898488e-06)) *
                        x +
                    vec3(0.08805863763, 0.03223869718, 3.059264553e-07)),
                   vec3(0.0));
    }
    if (wavelength <= 760.0)
    {
        float x = (wavelength - 730.0) * 0.03333333333;
        return max(
            (((((((vec3(-0.0001655991276, -5.979865074e-05, 0.0) * x + vec3(8.441299527e-05, 3.048247624e-05, 0.0)) *
                      x +
                  vec3(-0.0001940052364, -7.006257179e-05, 0.0)) *
                     x +
                 vec3(0.001097202214, 0.0003962206899, 0.0)) *
                    x +
                vec3(-0.002165070681, -0.000781844742, 0.0)) *
                   x +
               vec3(0.003145640681, 0.001135947971, 0.0)) *
                  x +
              vec3(-0.003077813619, -0.001111455067, 0.0)) *
                 x +
             vec3(0.00143659205, 0.0005187797251, 0.0)),
            vec3(0.0));
    }
    if (wavelength <= 830.0)
    {
        float x = (wavelength - 795.0) * 0.02857142857;
        return max(
            (((((((vec3(-1.686217519e-06, -6.089618561e-07, 0.0) * x + vec3(5.564702791e-06, 2.009552653e-06, 0.0)) *
                      x +
                  vec3(-1.040145428e-05, -3.756115604e-06, 0.0)) *
                     x +
                 vec3(1.983801909e-05, 7.163830554e-06, 0.0)) *
                    x +
                vec3(-3.457599765e-05, -1.248603283e-05, 0.0)) *
                   x +
               vec3(4.375205798e-05, 1.579967894e-05, 0.0)) *
                  x +
              vec3(-3.581188517e-05, -1.293232736e-05, 0.0)) *
                 x +
             vec3(1.457240854e-05, 5.262363009e-06, 0.0)),
            vec3(0.0));
    }
    return vec3(0.0);
}
vec4 BHSOHydrogenRecombination(float T, float ne)
{
    float lt = log(clamp(T, 3000.0, 30000.0));
    float ld = clamp(log(max(ne, 100.0)) * 0.4342944819, 2.0, 14.0);
    if (lt <= 9.210340372)
    {
        if (ld <= 11.0)
        {
            if (ld <= 8.0)
            {
                float x = (lt - (8.60835397)) * 1.66116709;
                float y = (ld - (5.0)) * 0.3333333333;
                return exp((((((vec4(0.003525849168, 0.002673007566, 0.003328462531, 0.002438101486) * y +
                                vec4(0.00575747554, 0.006227643001, 0.006364456079, 0.006980540261)) *
                                   y +
                               vec4(0.003146861617, 0.007226901971, 0.004864968827, 0.008928074863)) *
                                  y +
                              vec4(-0.01320864599, -0.01556070126, -0.009416050233, -0.01208991304)) *
                                 x +
                             (((vec4(-0.008622766727, -0.0109150287, -0.0125183127, -0.01397767863) * y +
                                vec4(-0.005997862613, -0.01692796336, -0.01884764423, -0.02799051126)) *
                                   y +
                               vec4(0.0108047669, -0.01518252333, -0.008344155128, -0.03002918744)) *
                                  y +
                              vec4(-0.5836514941, -0.5272540464, -0.5442212887, -0.5008933322))) *
                                x +
                            (((vec4(-0.01170441609, -0.01867776222, 0.01654010694, 0.02853137032) * y +
                               vec4(-0.03952419525, -0.02300562709, 0.01880026831, 0.04503629471)) *
                                  y +
                              vec4(-0.06307598476, -0.002286241831, -0.0005003661104, 0.03674619499)) *
                                 y +
                             vec4(1.41528835, 0.3479864375, 1.813255989, 0.7318124988))));
            }
            else
            {
                float x = (lt - (8.60835397)) * 1.66116709;
                float y = (ld - (9.5)) * 0.6666666667;
                return exp((((((vec4(-0.00949619896, -0.009569582702, -0.0002784287334, 0.0003456986484) * y +
                                vec4(-0.006648098035, -0.006492718067, 0.007237067386, 0.00500222892)) *
                                   y +
                               vec4(0.02493913694, 0.02483992646, 0.03134427191, 0.02735276952)) *
                                  y +
                              vec4(0.02165409043, 0.02283305019, 0.02922302924, 0.02900723475)) *
                                 x +
                             (((vec4(0.03930987983, 0.04585597797, -0.006099377733, -0.003907912671) * y +
                                vec4(0.01684621098, 0.02894104353, -0.05296921888, -0.05254845844)) *
                                   y +
                               vec4(-0.08816528773, -0.1159636316, -0.1396978757, -0.1660082099)) *
                                  y +
                              vec4(-0.6555181472, -0.6718191814, -0.6782967436, -0.6917993314))) *
                                x +
                            (((vec4(0.003092950702, -0.07573241832, 0.01155207622, 0.03269736203) * y +
                               vec4(0.04788493018, 0.007451669507, 0.1085530075, 0.1086723618)) *
                                  y +
                              vec4(-0.07267783293, 0.1135073845, 0.2421340654, 0.2790876913)) *
                                 y +
                             vec4(1.185574448, 0.3399094839, 1.996718606, 1.047394146))));
            }
        }
        else
        {
            if (ld <= 12.5)
            {
                float x = (lt - (8.60835397)) * 1.66116709;
                float y = (ld - (11.75)) * 1.333333333;
                return exp((((((vec4(1.248247914e-15, 5.345163969e-16, -0.0004283874483, 0.002482993517) * y +
                                vec4(3.760533495e-16, -3.302395781e-16, -0.0006475779458, 0.003753452271)) *
                                   y +
                               vec4(-6.953607986e-16, -4.100162001e-16, 0.02270341852, 0.01727834672)) *
                                  y +
                              vec4(0.03140602353, 0.03256718097, 0.0901961982, 0.07745897397)) *
                                 x +
                             (((vec4(5.096536932e-16, 3.100311558e-17, -0.01772595761, -0.02289206932) * y +
                                vec4(2.290102881e-16, 1.268356018e-16, -0.02679569455, -0.0346051204)) *
                                   y +
                               vec4(-3.023355655e-16, -3.377733962e-16, -0.1778721029, -0.1994858074)) *
                                  y +
                              vec4(-0.6910770782, -0.717485378, -1.043097675, -1.099367199))) *
                                x +
                            (((vec4(-4.448715235e-16, -5.5592275e-16, 0.05844651792, 0.04306595112) * y +
                               vec4(-7.484291077e-16, -1.591440717e-16, 0.08835150553, 0.06510125418)) *
                                  y +
                              vec4(5.03069808e-16, 5.238864897e-16, 0.3811203901, 0.4948040368)) *
                                 y +
                             vec4(1.161797222, 0.3904337867, 2.704230495, 1.933350012))));
            }
            else
            {
                float x = (lt - (8.60835397)) * 1.66116709;
                float y = (ld - (13.25)) * 1.333333333;
                return exp((((((vec4(1.248247914e-15, 5.345163969e-16, 0.003517238403, -0.006009168684) * y +
                                vec4(3.760533495e-16, -3.302395781e-16, -0.005316883182, 0.009083844841)) *
                                   y +
                               vec4(-6.953607986e-16, -4.100162001e-16, 0.007819880688, 0.04931215383)) *
                                  y +
                              vec4(0.03140602353, 0.03256718097, 0.1280695306, 0.1356588124)) *
                                 x +
                             (((vec4(5.096536932e-16, 3.100311558e-17, 0.02402261242, -0.0186351743) * y +
                                vec4(2.290102881e-16, 1.268356018e-16, -0.03631412186, 0.02817012483)) *
                                   y +
                               vec4(-3.023355655e-16, -3.377733962e-16, -0.3353544504, -0.2155435028)) *
                                  y +
                              vec4(-0.6910770782, -0.717485378, -1.541341109, -1.613212096))) *
                                x +
                            (((vec4(-4.448715235e-16, -5.5592275e-16, -0.05327942371, 0.08152344785) * y +
                               vec4(-7.484291077e-16, -1.591440717e-16, 0.08054059449, -0.1232360731)) *
                                  y +
                              vec4(5.03069808e-16, 5.238864897e-16, 0.8025686831, 0.3497361492)) *
                                 y +
                             vec4(1.161797222, 0.3904337867, 3.900214857, 3.074355205))));
            }
        }
    }
    else
    {
        if (ld <= 11.0)
        {
            if (ld <= 8.0)
            {
                float x = (lt - (9.759646516)) * 1.820478453;
                float y = (ld - (5.0)) * 0.3333333333;
                return exp((((((vec4(0.0008133245699, 0.001071921079, 0.001435752732, 0.001029609734) * y +
                                vec4(0.0007204717841, 0.001641354181, 0.00124449609, 0.002332748029)) *
                                   y +
                               vec4(-0.0008380162251, 0.001288821539, 0.000339847642, 0.002417340603)) *
                                  y +
                              vec4(-0.0104920391, -0.01575421627, -0.0108824968, -0.0152068907)) *
                                 x +
                             (((vec4(8.891496135e-05, -0.002556705784, -0.002998847046, -0.004503753317) * y +
                                vec4(0.006056953253, -0.00106730062, -0.002864151782, -0.008192335677)) *
                                   y +
                               vec4(0.01294331146, 0.001429070921, 0.001351542952, -0.007390879049)) *
                                  y +
                              vec4(-0.5824410927, -0.5478816025, -0.5396399676, -0.5154409399))) *
                                x +
                            (((vec4(-0.01769699982, -0.03054617551, 0.002792454328, 0.01119134583) * y +
                               vec4(-0.03467734964, -0.03657553081, 0.001927577569, 0.01316219353)) *
                                  y +
                              vec4(-0.03565441812, -0.01046396792, -0.003195127039, 0.005711572514)) *
                                 y +
                             vec4(0.2465213448, -0.7271063218, 0.7306644229, -0.2817754594))));
            }
            else
            {
                float x = (lt - (9.759646516)) * 1.820478453;
                float y = (ld - (9.5)) * 0.6666666667;
                return exp((((((vec4(-0.002095664655, -0.004809110158, 0.0005691282244, 0.0002139759564) * y +
                                vec4(-0.00135712241, -0.001652244, 0.00455590118, 0.00294158304)) *
                                   y +
                               vec4(0.005348350876, 0.01020893681, 0.01128078541, 0.01244875816)) *
                                  y +
                              vec4(-0.005061766805, -0.004429631235, -0.0003952978247, 0.0003707249668)) *
                                 x +
                             (((vec4(0.01284606038, 0.01386787708, -0.005041282545, -0.00209235407) * y +
                                vec4(0.0007840345803, 0.01026398661, -0.02383242739, -0.03119321963)) *
                                   y +
                               vec4(-0.02214536952, -0.03720430104, -0.04344295457, -0.07251317987)) *
                                  y +
                              vec4(-0.5746107028, -0.5845720868, -0.5694122989, -0.5800094043))) *
                                x +
                            (((vec4(0.04832537793, -0.0205627058, -0.0004246863353, 0.02671234797) * y +
                               vec4(0.06045812648, 0.04213065819, 0.03429324144, 0.02695559469)) *
                                  y +
                              vec4(-0.1645092331, -0.02581144226, 0.07812354678, 0.05497658645)) *
                                 y +
                             vec4(-0.01939135889, -0.8907950176, 0.7770473449, -0.1974336014))));
            }
        }
        else
        {
            float x = (lt - (9.759646516)) * 1.820478453;
            float y = (ld - (12.5)) * 0.6666666667;
            return exp((((((vec4(5.206303108e-16, 2.228331319e-16, 0.008813874745, -0.00770132878) * y +
                            vec4(1.383796083e-16, -1.952440036e-17, 0.01413083229, 0.0006123642456)) *
                               y +
                           vec4(-4.008428765e-16, -2.237081035e-16, 0.0310926715, 0.03778601061)) *
                              y +
                          vec4(-0.00295923554, -0.0002635621052, 0.04146396779, 0.0459096209)) *
                             x +
                         (((vec4(2.491812292e-16, -4.789483112e-17, 0.00836030851, 0.06084064101) * y +
                            vec4(5.181179495e-17, -1.018692167e-16, -0.09530971694, 0.03650319906)) *
                               y +
                           vec4(-3.343027268e-16, -5.697359572e-17, -0.311770664, -0.2762801355)) *
                              y +
                          vec4(-0.5841036785, -0.5990636719, -0.8528346118, -0.9394694429))) *
                            x +
                        (((vec4(-7.215712524e-16, -1.665268884e-16, -0.02894974007, -0.09134434241) * y +
                           vec4(-9.902525642e-17, 5.525596672e-16, 0.09129789303, -0.06859315417)) *
                              y +
                          vec4(5.69422981e-16, 2.679605669e-16, 0.3982068561, 0.4026969619)) *
                             y +
                         vec4(-0.08101588667, -0.8951489157, 1.171366434, 0.2922336608))));
        }
    }
}
float BHSOHydrogenFreeBoundY(float logT)
{
    float lt = clamp(logT, log(3000.0), log(1e5));
    if (lt <= 9.61580548)
    {
        float x = (lt - (8.811086524)) * 1.242669869;
        return exp((((0.058593302532 * x + (-0.34574550708)) * x + (-0.016372739124)) * x + (-0.65782988382)));
    }
    float x = (lt - (10.56436547)) * 1.054229577;
    return exp((((0.039263448376 * x + (-0.15262006496)) * x + (-1.0872128061)) * x + (-1.8574662446)));
}
float BHSOHydrogenFreeFreeY(float T, float logT)
{
    if (T < 300.0)
        return (0.0);
    if (T >= 1e5)
    {
        float x = 1e5 / T;
        return x * (((((1.003902303e-05) * x + (-0.0001508977731)) * x + (0.00171168064)) * x + (-0.01302285585)) * x +
                    (0.04983633562));
    }
    if (logT < 6.907755279)
    {
        float x = (logT - 6.305768877) * 1.66116709;
        return exp(((((((((0.03693795728) * x + (-0.0892366347)) * x + (0.007890935244)) * x + (0.123599321)) * x +
                       (0.6120334944)) *
                          x +
                      (-5.9008329)) *
                         x +
                     (23.07953346)) *
                        x +
                    (-40.78417807)));
    }
    if (logT < 8.29404964)
    {
        float x = (logT - 7.60090246) * 1.442695041;
        return exp(
            ((((((((-0.00017768861) * x + (-0.0003008996645)) * x + (0.008102214157)) * x + (-0.08144951722)) * x +
                (0.5724758558)) *
                   x +
               (-2.76629675)) *
                  x +
              (7.779522334)) *
                 x +
             (-11.70626339)));
    }
    if (logT < 9.680344001)
    {
        float x = (logT - 8.987196821) * 1.442695041;
        return exp(
            ((((((((1.351016527e-05) * x + (-0.0002862957573)) * x + (0.003305395605)) * x + (-0.02731121844)) * x +
                (0.1687688571)) *
                   x +
               (-0.7564924035)) *
                  x +
              (1.529195456)) *
                 x +
             (-3.709013867)));
    }
    if (logT < 11.51292546)
    {
        float x = (logT - 10.59663473) * 1.091356668;
        return exp(
            ((((((((5.533461424e-05) * x + (-0.000485000523)) * x + (0.003309015331)) * x + (-0.01860606852)) * x +
                (0.08248928043)) *
                   x +
               (-0.2721423861)) *
                  x +
              (-0.3200034078)) *
                 x +
             (-2.734736848)));
    }
    return (0.0);
}
struct BHSOHydrogenKernel
{
    vec4 thermal;
    vec4 collision;
    vec2 continuum;
};
BHSOHydrogenKernel BHSOHydrogenPrepare(float T)
{
    BHSOHydrogenKernel k;
    float logT = log(T), rootInv = inversesqrt(T);
    float x = 26159.57959 / T;
    float stimulated = x < 0.03 ? x * (1.0 + x * (-0.5 + x / 6.0)) : 1.0 - exp(-x);
    k.thermal = vec4(smoothstep(log(3000.0), log(6000.0), logT), 1.0 - smoothstep(log(1e5), log(1e6), logT),
                     81487704.164 * rootInv * stimulated, pow(min(1.0, 30000.0 / T), 0.85));
    // 指数激发因子对两种逃逸极限相同，只计算一次
    x = log(clamp(T, 11605.0, 174068.0) / 1e6);
    vec3 excitation = exp(-vec3(140269.5664, 147940.5583, 151491.1317) / T);
    k.collision =
        vec4((0.01032039946 * x + 0.1064302757) * x + 0.4185024528, 0.0, (0.044 * x + 0.4166) * x + 1.2433, 0.0) *
        excitation.x;
    k.collision += ((vec4(0.0006875196179, 0.002081849638, 0.003248535112, 0.009151464888) * x +
                     vec4(0.00643664552, 0.02896085192, 0.03563522227, 0.09866477773)) *
                        x +
                    vec4(0.0299996842, 0.1315201599, 0.1360461597, 0.3314538403)) *
                   excitation.y;
    k.collision += ((vec4(0.0003490855002, 7.376346007e-05, 0.00169981332, 0.0004040362207) * x +
                     vec4(0.002221518546, 0.0008261948909, 0.01561457001, 0.004216050653)) *
                        x +
                    vec4(0.01638629181, 0.00596243082, 0.06848956133, 0.02037729287)) *
                   excitation.z;
    k.collision *= vec4(130554721.3, 176248873.8, 130554721.3, 176248873.8) * rootInv;
    k.continuum = vec2(BHSOHydrogenFreeBoundY(logT) * pow(min(1.0, 1e5 / T), 1.5),
                       BHSOHydrogenFreeFreeY(T, logT) * 0.0141795 * sqrt(T));
    return k;
}
BHSOGasComposition BHSOHydrogenComposition(float T, float rho)
{
#if DISK_GAS_EQUILIBRIUM == 1
    return BHSOGasCIE(T);
#else
    return BHSOGasLTE(T, rho);
#endif
}
vec3 BHSOHydrogenLocalLines(vec4 s, float z, BHSOHydrogenKernel k)
{
    float halfH = s.z;
#if DISK_FLOW_MODEL == 1
    float f = max(1.0 - z * z, 1e-6);
    s.x *= f;
    s.y *= f * f * f;
    if (s.x < 3000.0 || s.x >= 1e6 || s.y <= 0.0)
        return vec3(0.0);
    k = BHSOHydrogenPrepare(s.x);
#else
    s.y *= exp(-4.5 * z * z);
    halfH *= 3.0;
#endif
    BHSOGasComposition q = BHSOHydrogenComposition(s.x, s.y);
    vec2 charge = BHSOGasChargeFactors(q);
    float absorb = s.y * charge.x * charge.y * k.thermal.z;
    float scatter = 0.039772638621 * charge.x;
    float column = s.y * halfH * max(1.0 - z, 0.0);
    float tauEff2 = 3.0 * column * column * absorb * (absorb + scatter);
#if BHSO_DISK_MIXED
    float weight = k.thermal.x; // 谱合成统一按实际消光的热化权重衰减氢线
#else
    float weight = k.thermal.x / (1.0 + tauEff2);
#endif
    float ne = s.y * 5.9786374e20 * charge.x;
    if (weight <= 0.0 || ne >= 1e15)
        return vec3(0.0, 0.0, weight);
    float denseWeight = 1.0 - smoothstep(log(1e14), log(1e15), log(max(ne, 1.0)));
    float tauLy = column * 0.7 * q.neutral.x * 5.66e8 * sqrt(1e4 / s.x);
    float caseB = tauLy / (1.0 + tauLy);
    vec4 rec = BHSOHydrogenRecombination(s.x, ne);
    vec2 lines = mix(rec.xy, rec.zw, caseB) * k.thermal.w * q.ion.x;
    lines += max(mix(k.collision.xy, k.collision.zw, caseB), vec2(0.0)) * q.neutral.x;
    lines *= charge.x * 0.7 * k.thermal.y * denseWeight;
    float continuum = k.continuum.x * (charge.x * 0.7 * q.ion.x) + k.continuum.y * (charge.x * charge.y);
    return vec3(lines * (weight * BHSO_HYDROGEN_LINE_GAIN / max(continuum, 1e-30)), weight);
}
vec4 BHSODiskHydrogen(vec4 state, float z, float g, bool thinCross)
{
    if (state.w < 0.5 || g <= 0.0)
        return vec4(0.0);
    float wavelengthAlpha = 656.4696062 / g, wavelengthBeta = 486.2737824 / g;
    BHSOHydrogenKernel k;
#if DISK_FLOW_MODEL != 1
    if (state.x < 3000.0 || state.x >= 1e6 || state.y <= 0.0)
        return vec4(0.0);
    k = BHSOHydrogenPrepare(state.x);
#else
    // slim每个高度的温度不同，由局部核分别准备
    k.thermal = vec4(0.0);
    k.collision = vec4(0.0);
    k.continuum = vec2(0.0);
#endif
    vec3 v = vec3(0.0);
    // 穿越/体积共用一份局部核，避免在光线步进中内联四套原子计算
    int count = thinCross ? 4 : 1;
    for (int i = 0; i < count; i++)
    {
        float height = clamp(abs(z), 0.0, 1.0), quadrature = 1.0;
        if (thinCross)
        {
            height = i == 0 ? 0.06943184420 : (i == 1 ? 0.3300094782 : (i == 2 ? 0.6699905218 : 0.9305681558));
            quadrature = (i == 0 || i == 3) ? 0.17392742255 : 0.32607257745;
        }
        v += quadrature * BHSOHydrogenLocalLines(state, height, k);
    }
    // 先积分两条线的强度，再各取一次原颜色响应
    vec3 xyz = v.x * BHSOHydrogenCMF(wavelengthAlpha) + v.y * BHSOHydrogenCMF(wavelengthBeta);
    return vec4(xyz, v.z);
}
#endif

// 热模型使用 rg，光线与显示形状使用 Rs=2rg。
BHSOThermalBoundary diskThermal;
bool diskThermalActive;
float diskReferenceTemperature;
float diskPeakTemperature;

float DiskISCO(float a)
{
    float z1 = 1.0 + pow(max(0.0, 1.0 - a * a), 1.0 / 3.0) * (pow(1.0 + a, 1.0 / 3.0) + pow(1.0 - a, 1.0 / 3.0));
    float z2 = sqrt(3.0 * a * a + z1 * z1);
    return 3.0 + z2 - sign(a) * sqrt(max(0.0, (3.0 - z1) * (3.0 + z1 + 2.0 * z2)));
}

// 沿用9月18日入口：输入是黑洞质量增长率，盘流率除以E_ISCO，而非辐射效率1-E_ISCO。
// 0.8593198542将留档温度系数1.52491e30换算到热模型的THERMAL_RATE_CONSTANT；保留iMu和原0.99钳位。
float AccretionRestMassRate(float blackHoleRate)
{
    float ri = DiskISCO(clamp(iSpin, -0.99, 0.99));
    float retainedEnergy = sqrt(max(0.001, 1.0 - 2.0 / (3.0 * ri)));
    return 0.8593198542 * max(iMu, 0.0) * max(blackHoleRate, 0.0) / retainedEnergy;
}

float DiskStateTemperature(BHSOThermalState s)
{
#if DISK_FLOW_MODEL == 2
    return s.Te;
#else
    return s.eff;
#endif
}

void InitializeAccretionPhysics()
{
    diskThermalActive = iBlackHoleMassSol > 0.0 && iQ2 == 0.0 && abs(iSpin) <= 1.0 && iAccretionRate > 0.0;
    float a = clamp(iSpin, -0.998, 0.998), ri = DiskISCO(a);
    diskThermal =
        BuildAccretionBoundary(a, ri, 1476.669691 * abs(iBlackHoleMassSol), AccretionRestMassRate(iAccretionRate),
                               clamp(DISK_VISCOSITY_ALPHA, 0.0, 0.3));
    diskThermalActive = diskThermalActive && diskThermal.edge.valid > 0.5;
    diskReferenceTemperature = 1.0;
    if (diskThermalActive)
    {
        BHSOThermalState reference = BHSOEvaluateThermal(max(1.44 * ri, 2.88 * iInterRadiusRs), diskThermal);
        diskReferenceTemperature = max(DiskStateTemperature(reference), 1.0);
    }
    diskPeakTemperature = diskReferenceTemperature;
#if DISK_PHYSICAL_COLOR_TEMPERATURE == 0
    if (DISK_ART_TEMPERATURE > 0.0 && diskThermalActive && iOuterRadiusRs > iInterRadiusRs)
    {
        float lo = log(max(iInterRadiusRs, 1e-4)), hi = log(max(iOuterRadiusRs, 1e-4));
        diskPeakTemperature = 1.0;
        for (int node = 0; node < 24; node++)
        {
            float r = 2.0 * exp(mix(lo, hi, float(node) / 23.0));
            BHSOThermalState sampleState = BHSOEvaluateThermal(r, diskThermal);
            if (sampleState.valid > 0.5)
                diskPeakTemperature = max(diskPeakTemperature, DiskStateTemperature(sampleState));
        }
    }
#endif
}

BHSOThermalState DiskThermalAt(float radiusRs)
{
    if (!diskThermalActive)
        return BHSOThermalEmpty(0.0);
    return BHSOEvaluateThermal(2.0 * radiusRs, diskThermal);
}

float DiskPhysicalHalfHeight(BHSOThermalState s)
{
#if DISK_FLOW_MODEL == 1
    return s.H / (2.0 * diskThermal.rg);
#else
    return 3.0 * s.H / (2.0 * diskThermal.rg);
#endif
}

float DiskHalfHeight(float r, float planar, float thin, float hopper)
{
    float art = thin + max(0.0, (planar - 3.0) * hopper);
#if DISK_SHAPE_MODE == 1
    BHSOThermalState s = DiskThermalAt(r);
    if (s.valid > 0.5)
        return DiskPhysicalHalfHeight(s);
#endif
    return art;
}

vec4 DiskGasState(BHSOThermalState s)
{
#if DISK_FLOW_MODEL == 2
    return vec4(s.Te, s.rho, s.H, s.valid);
#else
    return vec4(s.mid, s.rho, s.H, s.valid);
#endif
}

float DiskDisplayTemperature(float artistic, BHSOThermalState s)
{
    if (s.valid < 0.5)
        return artistic;
#if DISK_PHYSICAL_COLOR_TEMPERATURE == 1
    return DiskStateTemperature(s);
#else
    if (DISK_ART_TEMPERATURE <= 0.0)
        return DiskStateTemperature(s);
    return DISK_ART_TEMPERATURE * clamp(DiskStateTemperature(s) / diskPeakTemperature, 0.0, 1.0);
#endif
}

float DiskBrightnessReference()
{
#if DISK_PHYSICAL_COLOR_TEMPERATURE == 0
    if (DISK_ART_TEMPERATURE > 0.0)
        return DISK_ART_TEMPERATURE;
#endif
    return diskReferenceTemperature;
}

vec3 DiskContinuum(float temperature, float thermalWeight, float hardening)
{
#if DISK_SPECTRUM_MODE == 0
    return KelvinToRgb(temperature);
#else
#if DISK_PHYSICAL_COLOR_TEMPERATURE == 0
    hardening = DISK_ART_FREEFREE_TEMP_FACTOR;
#endif
    vec3 ff = BHSOFreeFreeColor(temperature * hardening);
#if DISK_SPECTRUM_MODE == 1
    return ff;
#else
    return mix(ff, KelvinToRgb(temperature), thermalWeight);
#endif
#endif
}

vec3 SpectrumXYZtoRGB(vec3 xyz)
{
    vec3 rgb =
        max(vec3(dot(vec3(3.2404542, -1.5371385, -0.4985314), xyz), dot(vec3(-0.9692660, 1.8760108, 0.0415560), xyz),
                 dot(vec3(0.0556434, -0.2040259, 1.0572252), xyz)),
            vec3(0.0));
    return rgb * (xyz.y / max(dot(rgb, vec3(0.2126, 0.7152, 0.0722)), 1e-30));
}

// 返回渲染长度上的散射/吸收系数，以及到最近表面的相应光深。
vec4 DiskGasOptics(vec4 state, float z, float artHalfHeight, bool column)
{
    if (state.w < 0.5 || state.x <= 0.0 || state.y <= 0.0)
        return vec4(0.0);
    float h = state.z;
#if DISK_FLOW_MODEL != 1
    h *= 3.0;
#endif
    vec2 extinction = vec2(0.0);
    int count = column ? 4 : 1;
    for (int i = 0; i < count; i++)
    {
        float height = clamp(abs(z), 0.0, 1.0), weight = 1.0;
        if (column)
        {
            height = i == 0 ? 0.06943184420 : (i == 1 ? 0.3300094782 : (i == 2 ? 0.6699905218 : 0.9305681558));
            weight = (i == 0 || i == 3) ? 0.17392742255 : 0.32607257745;
        }
#if DISK_FLOW_MODEL == 2
        float rho = state.y * exp(-4.5 * height * height);
        float theta = max(state.x, 300.0) / 5.9299e9;
        float absorption = BHSOFreeFreeAbsorptionRatio(rho, theta, BHSOFreeFreeFactor(theta));
        extinction += weight * (0.03370562595 * rho) * vec2(1.0, absorption);
#else
        extinction += weight * BHSOGasLocal(state.x, state.y, height, h);
#endif
    }
    vec2 depth = extinction;
#if DISK_FLOW_MODEL == 2
    depth *= h;
#endif
    return vec4(depth / max(artHalfHeight, 1e-20), depth * (column ? 1.0 : max(1.0 - abs(z), 0.0)));
}

float DiskInnerEdgeFade(float effectiveRadius)
{
    // 只取密度曲线的内侧升段；越过峰值后不衰减外围气体柱。
    effectiveRadius /= max(DISK_INNER_FADE_WIDTH, 1e-6);
    if (effectiveRadius >= 0.375)
        return 1.0;
    float density = Shape(max(effectiveRadius, 0.0), 0.9, 1.5);
    float tail = max(1.0 - density, 0.0);
    return mix(density, 1.0 - tail * tail * tail, clamp(DISK_INNER_FADE_LIFT, 0.0, 1.0));
}

vec4 DiskReferenceADAFOuter(float r, float c3, float ratio, float mdot, out float ur)
{
    float v = 1.5 * diskThermal.alpha * c3 / sqrt(r);
    ur = v * sqrt((r * r - 2.0 * r + diskThermal.a * diskThermal.a) / (1.0 - v * v)) / r;
    float H = sqrt(c3) * r * diskThermal.rg;
    float rho = 2.0 * mdot / (0.034 * r * ur * THERMAL_GAUSSIAN * H);
    float sound = c3 * 299792458.0 * 299792458.0 / r * ADAF_MAGNETIC_BETA / (1.0 + ADAF_MAGNETIC_BETA);
    float T = sound / (THERMAL_KB_MP * (ratio / 1.30 + 1.0 / 1.18));
    return vec4(T, rho, H, 1.0);
}

// 用固定参考吸积率的热流建立显示标尺，不替换当前盘的物理状态。
vec4 DiskReferenceADAF(float radiusRs)
{
    float gamma = clamp(ADAF_ADIABATIC_INDEX, 1.334, 1.6666667);
    float ep = max(0.0, (1.666666667 - gamma) / (gamma - 1.0)) / clamp(ADAF_ADVECTION_FRACTION, 0.01, 1.0);
    float alpha = diskThermal.alpha, A = 5.0 + 2.0 * ep;
    float den = A * (sqrt(1.0 + 18.0 * alpha * alpha / (A * A)) + 1.0), c3 = 4.0 / den;
    float ratio = (ADAF_R_LOW + ADAF_R_HIGH * ADAF_MAGNETIC_BETA * ADAF_MAGNETIC_BETA) /
                  (1.0 + ADAF_MAGNETIC_BETA * ADAF_MAGNETIC_BETA);
    float mdot = AccretionRestMassRate(DISK_BRIGHTNESS_REFERENCE_RATE);
    float r = 2.0 * radiusRs, ri = diskThermal.ri, a = diskThermal.a, ur;
    if (r >= ri)
        return DiskReferenceADAFOuter(r, c3, ratio, mdot, ur);
    vec4 edge = DiskReferenceADAFOuter(ri, c3, ratio, mdot, ur);
    float ui = ur, horizon = 1.0 + sqrt(max(0.0, 1.0 - a * a));
    if (r < horizon)
        return vec4(0.0);
    float delta = r * r - 2.0 * r + a * a, ei = ui * ui * ri * ri / (ri * ri - 2.0 * ri + a * a);
    float gtt = -1.0 + 2.0 / ri, gtp = -2.0 * a / ri, gpp = ri * ri + a * a + 2.0 * a * a / ri;
    float drag = -gtp / gpp, omega = drag + sqrt(4.0 * ep / den) * (1.0 / (ri * sqrt(ri) + a) - drag);
    float ut = inversesqrt(-(gtt + 2.0 * gtp * omega + gpp * omega * omega));
    float E = -(gtt + gtp * omega) * ut * sqrt(1.0 + ei), L = (gtp + gpp * omega) * ut * sqrt(1.0 + ei);
    float K = L - a * E, P = E * E - 1.0, B = a * a * P - L * L, d = r - ri;
    float p0 = ui * ui * ri * ri * ri * ri, p1 = 4.0 * P * ri * ri * ri + 6.0 * ri * ri + 2.0 * B * ri + 2.0 * K * K;
    float p2 = 6.0 * P * ri * ri + 6.0 * ri + B;
    float pot = ((((P * d + 4.0 * P * ri + 2.0) * d + p2) * d + p1) * d + p0);
    if (pot < -1e-5 * max(1.0, r * r * r * r))
        return vec4(0.0);
    ur = max(sqrt(max(pot, 0.0)) / (r * r), 1e-30);
    float logA = clamp(3.0 * log(ri / r) + log(ui / ur), -40.0, 20.0);
    float densityRatio = exp(2.0 / (gamma + 1.0) * logA);
    return vec4(edge.x * pow(densityRatio, gamma - 1.0), edge.y * densityRatio,
                edge.z * ri * ui / (r * ur * densityRatio), 1.0);
}

vec4 DiskReferenceADAFOptics(vec4 gas, float z, float halfHeight, bool column)
{
    vec2 extinction = vec2(0.0);
    int count = column ? 4 : 1;
    for (int i = 0; i < count; i++)
    {
        float height = clamp(abs(z), 0.0, 1.0), weight = 1.0;
        if (column)
        {
            height = i == 0 ? 0.06943184420 : (i == 1 ? 0.3300094782 : (i == 2 ? 0.6699905218 : 0.9305681558));
            weight = (i == 0 || i == 3) ? 0.17392742255 : 0.32607257745;
        }
        float rho = gas.y * exp(-4.5 * height * height), theta = max(gas.x, 300.0) / 5.9299e9;
        float absorption = BHSOFreeFreeAbsorptionRatio(rho, theta, BHSOFreeFreeFactor(theta));
        extinction += weight * (0.03370562595 * rho) * vec2(1.0, absorption);
    }
    vec2 depth = 3.0 * gas.z * extinction;
    return vec4(depth / max(halfHeight, 1e-20), depth * (column ? 1.0 : max(1.0 - abs(z), 0.0)));
}

float DiskAbsorbedFraction(float tau)
{
    tau = max(tau, 0.0);
    if (tau < 0.01)
        return tau * (1.0 - tau * (0.5 - tau / 6.0));
    return 1.0 - exp(-min(tau, 80.0));
}

float DiskEscapeFraction(float tau)
{
    tau = max(tau, 0.0);
    if (tau < 0.01)
        return 1.0 - tau * (0.5 - tau / 6.0);
    return (1.0 - exp(-min(tau, 80.0))) / tau;
}

float DiskEmissionReferenceDepth(vec4 gas, float radiusRs, float height, float halfHeight, bool column,
                                 float opacityMask)
{
#if USER_DISK_GAS_OPACITY == 1 && DISK_OPACITY_EMISSION_CORRECTION == 1
    if (DISK_BRIGHTNESS_REFERENCE_RATE <= 0.0)
        return 0.0;
    vec4 referenceGas = DiskReferenceADAF(radiusRs);
    if (referenceGas.w < 0.5)
        return 0.0;
    vec4 optics = DiskReferenceADAFOptics(referenceGas, height, halfHeight, column);
    return (optics.x + optics.y) * max(DISK_BRIGHTNESS_REFERENCE_OPACITY, 0.0) * opacityMask * halfHeight;
#else
    return 0.0;
#endif
}

vec3 diskIlluminationHue;

vec3 DiskIlluminationSourceHue()
{
    float sourceTemperature = DiskBrightnessReference() * DISK_ILLUM_TEMP_FACTOR;
    vec3 fallback = KelvinToRgb(min(100000.0, sourceTemperature));
    if (!diskThermalActive || iOuterRadiusRs <= iInterRadiusRs)
        return fallback;
    float radius = clamp(1.44 * iInterRadiusRs, 1.0005 * iInterRadiusRs, 0.975 * iOuterRadiusRs);
    BHSOThermalState state = DiskThermalAt(radius);
    if (state.valid < 0.5)
        return fallback;
    vec4 gas = DiskGasState(state);
    float halfHeight = max(DiskHalfHeight(radius, radius, iThinRs, iHopper), 1e-6);
    float x = (radius - iInterRadiusRs) / max(iOuterRadiusRs - iInterRadiusRs, 1e-6);
    float a = max(1.0, (iOuterRadiusRs - iInterRadiusRs) / 10.0);
    float effective = a == 1.0 ? x : (sqrt(max(0.0, 1.0 + 4.0 * a * a * x - 4.0 * x * a)) - 1.0) / (2.0 * a - 2.0);
    float mask = DiskInnerEdgeFade(effective) * max(iDarkmut * DISK_EXTINCTION_GAIN, 0.0);
    vec3 hue = vec3(0.0);
    // 三个代表性逸出光深，在高度上反求光源颜色；透明时落在中面。
    for (int i = 0; i < 3; i++)
    {
        float target = i == 0 ? 0.2 : (i == 1 ? 0.8 : 1.8);
        float low = 0.0, high = 1.0;
        for (int j = 0; j < 9; j++)
        {
            float z = 0.5 * (low + high);
            vec4 optics = DiskGasOptics(gas, z, halfHeight, false);
            if ((optics.z + optics.w) * mask > target)
                low = z;
            else
                high = z;
        }
        float z = 0.5 * (low + high);
        vec4 optics = DiskGasOptics(gas, z, halfHeight, false);
        vec2 depths = optics.zw * mask;
        float hardening = 1.0;
#if DISK_FLOW_MODEL == 2
        hardening = BHSOADAFHardening(gas.x / 5.9299e9, depths.x);
#endif
        vec3 color = DiskContinuum(sourceTemperature, BHSOThermalWeight(depths), hardening);
#if USER_DISK_HYDROGEN_SPECTRUM == 1
        vec4 hydrogen = BHSODiskHydrogen(gas, z, 1.0, false);
        color += SpectrumXYZtoRGB(hydrogen.xyz) * dot(color, vec3(0.2126, 0.7152, 0.0722)) *
                 (1.0 - BHSOThermalWeight(depths));
#endif
        color /= max(dot(color, vec3(0.2126, 0.7152, 0.0722)), 1e-30);
        hue += (i == 0 ? 0.4 : (i == 1 ? 0.45 : 0.15)) * color;
    }
    return hue * dot(fallback, vec3(0.2126, 0.7152, 0.0722)) / max(dot(hue, vec3(0.2126, 0.7152, 0.0722)), 1e-30);
}

vec3 DiskSelfIllumination(float radius, float height, float halfHeight, float opticalDepth, float frequency,
                          float gradient)
{
#if DISK_SELF_ILLUMINATION == 1
    if (opticalDepth <= 0.0 || abs(height) >= 1.0)
        return vec3(0.0);
    float scale = iOuterRadiusRs / 50.0;
    scale = max(36.0 * scale * scale, 1e-6);
    float inner = clamp((radius - 1.0) / min(7.5, scale), 0.0, 1.0) * clamp((radius - 1.0) / min(4.0, scale), 0.0, 1.0);
    float radial = max(0.0, (radius - iInterRadiusRs - (iOuterRadiusRs - iInterRadiusRs) / 3.0) /
                                max((iOuterRadiusRs - iInterRadiusRs) * (2.0 / 3.0), 1e-6));
    float strength = max(DISK_ILLUMINATION_GAIN, 0.0) * exp(-DISK_ILLUM_RADIAL_DECAY * radial);
    float thickWeight = clamp(12.5 * (halfHeight / max(radius, 1e-6) - 0.08), 0.0, 1.0);
    strength *= mix(1.0, exp(DISK_ILLUM_VERTICAL_STRENGTH * abs(height)), thickWeight);
    float temperature = min(100000.0, DiskBrightnessReference() * DISK_ILLUM_TEMP_FACTOR);
    float calibration = pow(temperature / 6500.0, 3.0) * clamp((temperature - 473.0) / 1527.0, 0.0, 1.0);
    float shift = pow(min(max(frequency, 0.0), DISK_ILLUM_SHIFT_MAX), iRedShiftIntensityExponent);
    float absorbed = DiskAbsorbedFraction(opticalDepth);
    float light = 4.0 * max(iBrightmut, 0.0) * strength * inner * shift * absorbed * calibration *
                  (1.0 + clamp(DISK_ILLUM_SHADOW_CONTRAST * gradient, -1.0, 1.0)) / (100.0 + radius * radius);
    // 入射光被吸收的比例有界；路径积分再乘局部消光，薄极限仍为密度平方。
    return diskIlluminationHue * light;
#else
    return vec3(0.0);
#endif
}

vec3 DiskLocalSpectrum(vec4 gas, vec4 optics, float temperature, float shift, bool column, float height,
                       float opacityScale)
{
    vec2 depths = optics.zw * opacityScale;
    float weight = BHSOThermalWeight(depths), hardening = 1.0;
#if DISK_FLOW_MODEL == 2
    hardening = BHSOADAFHardening(gas.x / 5.9299e9, depths.x);
#endif
    vec3 hue = DiskContinuum(temperature, weight, hardening);
#if USER_DISK_HYDROGEN_SPECTRUM == 1
    vec4 hydrogen = BHSODiskHydrogen(gas, height, shift, column);
    hue += SpectrumXYZtoRGB(hydrogen.xyz) * dot(hue, vec3(0.2126, 0.7152, 0.0722)) * (1.0 - weight);
#endif
    return hue;
}

void ApplyDiskSpectrum(inout vec4 sampleColor, BHSOThermalState state, float height, float halfHeight,
                       float temperature, float shift, bool column, float cloudSigma, float cloudPath,
                       float innerEdgeFade, float opacityNoise, float radiusRs, float cloudEmissionShare,
                       float frequency, float illuminationGradient, float stepLength)
{
    if (state.valid < 0.5)
    {
        sampleColor.rgb *= KelvinToRgb(temperature);
        sampleColor *= stepLength;
        return;
    }
    vec4 gas = DiskGasState(state);
    vec4 optics = DiskGasOptics(gas, height, halfHeight, column);
    float total = optics.x + optics.y;
    float mainSigma = max(sampleColor.a - cloudSigma, 0.0);
#if USER_DISK_GAS_OPACITY == 1
    mainSigma = abs(height) < 1.0 ? total * max(iDarkmut, 0.0) * innerEdgeFade * opacityNoise : 0.0;
#endif
    // 内侧云使用独立的艺术消光与淡入；主体之外没有被压缩到薄层内的气体柱。
    float gain = max(DISK_EXTINCTION_GAIN, 0.0);
    float sigma = (mainSigma + cloudSigma) * gain;
    float opacityScale = mainSigma * gain / max(total, 1e-30);
    vec3 hue = DiskLocalSpectrum(gas, optics, temperature, shift, column, height, opacityScale);
    // 云与同半径盘体中面共用谱；云的密度只参与消光和遮挡。
    vec3 cloudHue = hue;
    if (cloudEmissionShare > 0.0)
    {
        vec4 diskOptics = DiskGasOptics(gas, 0.0, halfHeight, column);
        float diskScale = max(iDarkmut, 0.0) * innerEdgeFade * gain;
        cloudHue = DiskLocalSpectrum(gas, diskOptics, temperature, shift, column, 0.0, diskScale);
    }
    float integral = stepLength, absorbed = sigma * stepLength;
#if USER_DISK_GAS_OPACITY == 1
    float stepDepth = sigma * stepLength;
    float escape = DiskEscapeFraction(stepDepth);
    integral = stepLength * escape;
    absorbed = DiskAbsorbedFraction(stepDepth);
#endif
    float mainIntegral = integral;
#if USER_DISK_GAS_OPACITY == 1 && DISK_OPACITY_EMISSION_CORRECTION == 1
    if (abs(height) < 1.0)
    {
        float referenceDepth =
            DiskEmissionReferenceDepth(gas, radiusRs, height, halfHeight, column, innerEdgeFade * opacityNoise);
        // 光深不超过1时不增亮；厚区把补偿和积分合并，避免巨大源项相乘溢出。
        float mainFraction = mainSigma / max(mainSigma + cloudSigma, 1e-30);
        mainIntegral = max(integral, mainFraction * halfHeight * absorbed) / max(1.0, referenceDepth);
    }
#endif
    float share = clamp(cloudEmissionShare, 0.0, 1.0);
    sampleColor.rgb *=
        max(DISK_EMISSION_GAIN, 0.0) * (hue * ((1.0 - share) * mainIntegral) + cloudHue * (share * integral));
    vec3 illumination = DiskSelfIllumination(radiusRs, height, halfHeight, mainSigma * gain * halfHeight, frequency,
                                             illuminationGradient);
    sampleColor.rgb += illumination * (mainSigma / max(mainSigma + cloudSigma, 1e-30)) * absorbed;
    sampleColor.a = absorbed;
}

vec4 BHSOFromLocalVelocity(vec3 v, KerrGeometry geo)
{
    float speed2 = dot(v, v);
    if (speed2 > 0.998001)
        v *= sqrt(0.998001 / speed2);
    float gamma = inversesqrt(1.0 - dot(v, v));
    float lv = dot(geo.l_down.xyz, v);
    if (geo.f > -0.99)
    {
        float root = sqrt(1.0 + geo.f);
        vec3 spatial = v + ((1.0 / root - 1.0) * lv - geo.f / root) * geo.l_down.xyz;
        return gamma * vec4(spatial, root);
    }
    float shear = 0.5 * geo.f * (1.0 + lv);
    return gamma * vec4(v - shear * geo.l_down.xyz, 1.0 + shear);
}
#if USE_DISK_RADIAL_KINEMATICS == 1
float bhsoA, bhsoDirection, bhsoISCO, bhsoE0, bhsoL0, bhsoEpsilon0, bhsoOrbitScale;
float BHSORadialSpeed(float r)
{
    if (diskThermal.edge.valid < 0.5)
        return 0.0;
#if DISK_FLOW_MODEL == 0
    float ur = BHSOThermalOuter(r, diskThermal).ur;
    float q = ur * r * inversesqrt(max(r * r - 2.0 * r + bhsoA * bhsoA, 1e-12));
    return q * inversesqrt(1.0 + q * q);
#elif DISK_FLOW_MODEL == 1
    return diskThermal.alpha * BHSOThermalWataraiF(r, diskThermal.mdot) / sqrt(r);
#else
    return 1.5 * diskThermal.alpha * diskThermal.c3 / sqrt(r);
#endif
}
void BHSOCircularState(float r, out float ut, out float up, out float E, out float L)
{
    float a = bhsoA;
    float gtt = -1.0 + 2.0 / r, gtp = -2.0 * a / r;
    float gpp = r * r + a * a + 2.0 * a * a / r;
    float omega = bhsoDirection / (r * sqrt(r) + bhsoDirection * a);
    float drag = -gtp / gpp;
    omega = drag + bhsoOrbitScale * (omega - drag);
    float lapse2 = (r * r - 2.0 * r + a * a) / gpp;
    ut = inversesqrt(max(1e-8, lapse2 - gpp * (omega - drag) * (omega - drag)));
    up = omega * ut;
    E = -(gtt + gtp * omega) * ut;
    L = (gtp + gpp * omega) * ut;
}
void InitializeDiskDynamics()
{
    bhsoA = iSpin;
    bhsoDirection = 1.0;
    bhsoISCO = diskThermal.ri;
    bhsoOrbitScale = diskThermal.orbitScale;
    bhsoEpsilon0 =
        diskThermal.edge.ur * bhsoISCO * inversesqrt(max(bhsoISCO * bhsoISCO - 2.0 * bhsoISCO + bhsoA * bhsoA, 1e-12));
    float ut, up;
    BHSOCircularState(bhsoISCO, ut, up, bhsoE0, bhsoL0);
    float boost = sqrt(1.0 + bhsoEpsilon0 * bhsoEpsilon0);
    bhsoE0 *= boost;
    bhsoL0 *= boost;
}
vec4 BHSODiskVelocity(vec3 X, KerrGeometry actualGeo, bool outgoing)
{
    float a = bhsoA;
    float rActual = abs(actualGeo.r);
    // 深内区超出当前稳定 KS 图时只用有界局部兼容速度
    float r = max(rActual, 1e-4);
    float radialSign = outgoing ? 1.0 : -1.0;
    float safeR = max(r, 1.0 + 0.25 * sqrt(1.0 - a * a));
    bool circularOnly = DISK_VISCOSITY_ALPHA <= 0.0;
    circularOnly = circularOnly || diskThermal.edge.valid < 0.5;
    if (circularOnly)
        safeR = max(safeR, bhsoISCO);
    vec2 xz = X.xz;
    float cylindrical = length(xz);
    vec2 direction = cylindrical > 1e-9 ? xz / cylindrical : vec2(1.0, 0.0);
    float ur, ut, up;
    if (r >= bhsoISCO || circularOnly)
    {
        float E, L;
        BHSOCircularState(safeR, ut, up, E, L);
        float v = BHSORadialSpeed(safeR);
        float delta = safeR * safeR - 2.0 * safeR + a * a;
        float invDeltaRoot = inversesqrt(delta);
        // 后续只需 u^r/u^t、u^phi/u^t，径向 boost 是公共因子，直接约去
        float drift = v * invDeltaRoot;
        ur = radialSign * drift * delta / safeR;
        ut -= 2.0 * drift;
        up -= a * drift / safeR;
    }
    else
    {
        float ri = bhsoISCO, e2 = bhsoEpsilon0 * bhsoEpsilon0;
        float delta = safeR * safeR - 2.0 * safeR + a * a;
        float K = bhsoL0 - a * bhsoE0;
        float pot;
        // 亚开普勒边界：以实际 u^r 保留常数项，Horner 求完整四次势
        float A = bhsoE0 * bhsoE0 - 1.0, B = a * a * A - bhsoL0 * bhsoL0;
        float d = safeR - ri;
        float p0 = e2 * (ri * ri - 2.0 * ri + a * a) * ri * ri;
        float p1 = 4.0 * A * ri * ri * ri + 6.0 * ri * ri + 2.0 * B * ri + 2.0 * K * K;
        float p2 = 6.0 * A * ri * ri + 6.0 * ri + B;
        pot = ((((A * d + 4.0 * A * ri + 2.0) * d + p2) * d + p1) * d + p0);
        if (pot < -1e-5 * max(1.0, safeR * safeR * safeR * safeR))
            return BHSOFromLocalVelocity(vec3(0.0), actualGeo);
        float W = sqrt(max(pot, 0.0));
        float P = bhsoE0 * (safeR * safeR + a * a) - a * bhsoL0;
        float rational = (safeR * safeR + K * K) / max(P + W, 1e-9);
        // 内区同样只保留比值，共同的 1/r² 不必计算
        ut = (safeR * safeR + a * a) * rational + W + a * K;
        up = a * rational + K;
        ur = radialSign * W;
    }
    // 赤道模型的主零矢满足 radial²=1、radial·phi=radialSign*a
    // 直接展开到径向/周向基底，盘内外区共用
    float invUt = 1.0 / ut;
    float qr = ur * invUt, qp = up * invUt;
    float f = 2.0 / safeR, root = sqrt(1.0 + f);
    float invRadius = inversesqrt(safeR * safeR + a * a);
    float radialLocal = (1.0 + f) * qr + radialSign * (root * (root - 1.0) * a * qp - f);
    float vr = radialLocal * safeR * invRadius;
    float vp = radialLocal * radialSign * a * invRadius + root * qp / invRadius;
    vec3 local = vec3(vr * direction.x + vp * direction.y, 0.0, vr * direction.y - vp * direction.x);
    return BHSOFromLocalVelocity(local, actualGeo);
}
vec4 DiskEmitterVelocity(vec3 position, KerrGeometry geo)
{
    KerrGeometry scaled = geo;
    scaled.r *= 2.0;
    scaled.r2 *= 4.0;
    scaled.a2 *= 4.0;
    scaled.inv_r2_a2 *= 0.25;
    return BHSODiskVelocity(position * 2.0, scaled, false);
}
#endif

float JetLinearStep(float lo, float hi, float x)
{
    return clamp((x - lo) / (hi - lo), 0.0, 1.0);
}
mat2 JetRotate(float angle)
{
    vec2 v = vec2(cos(angle), sin(angle));
    return mat2(v.x, v.y, -v.y, v.x);
}
float JetCappedCylinder(vec3 p, float radius, float height)
{
    vec2 d = abs(vec2(length(p.xz), p.y)) - vec2(radius, height);
    return min(max(d.x, d.y), 0.0) + length(max(d, 0.0));
}
// SE的NoiseIqMap未随源码提供；用相同[0,1]范围的程序噪声替代两通道。
vec2 JetNoiseCorner(vec3 p)
{
    return NoiseLut(p, vec3(0.0));
}

vec2 JetNoise(vec3 p)
{
    vec3 u = fract(p);
    return NoiseLut(floor(p), u * u * (3.0 - 2.0 * u));
}
float JetFbm(vec3 x)
{
    vec2 sum = vec2(0.0);
    float amplitude = 1.0;
    for (int i = 0; i < 3; ++i)
    {
        sum += amplitude * JetNoise(x);
        x += 1.4 * sum.xyx * vec3(0.7, 0.6, 1.3);
        amplitude *= 0.74;
        x *= 4.0;
    }
    return sum.x;
}
#if ENABLE_GIANT_JETS
float BHSOGiantHash(vec3 p)
{
    p = fract(p * vec3(0.1031, 0.1030, 0.0973));
    p += dot(p, p.yxz + 33.33);
    return fract((p.x + p.y) * p.z);
}
float BHSOGiantLayoutHash(float id, float side)
{
    return BHSOGiantHash(vec3(id, side * 13.1, 8.7) + (JET_NOISE_SEED.x) * vec3(17.17, 3.71, 9.13));
}
float BHSOGiantCycle(float time)
{
    float phase = fract((JET_NOISE_SEED.z) * 0.17320508);
#if GIANT_JET_ANIMATION >= 2
    phase = fract(phase + fract(time * float(GIANT_JET_ANIMATION_CYCLES)));
#endif
    return phase;
}
// 准直段和弓形分用时钟，两者可以一个冻结而一个播放
float BHSOGiantColumnCycle(float time)
{
#if GIANT_JET_ANIMATION == 1
    return fract(BHSOGiantCycle(0.0) + fract(time * float(GIANT_JET_ANIMATION_CYCLES)));
#else
    return BHSOGiantCycle(time);
#endif
}
float BHSOGiantRootBlend(float y)
{
    return smoothstep(4.0, 4.0 + 4.0 * max(GIANT_JET_PARABOLIC_RS, 1.0), y);
}
// 壳层填满后仍保留根部纹理，随后在较长的区间交给准直段噪声
float BHSOGiantRootNoise(float y)
{
    float h = max(GIANT_JET_PARABOLIC_RS, 1.0);
    return 1.0 - smoothstep(4.0 + 4.0 * h, 4.0 + 12.0 * h, y);
}
float BHSOGiantShiftUnit()
{
    float endR = max(JET_END_RADIUS_RS, 0.0);
    return endR / (1.0 + 4.0 * endR / max(JET_LENGTH_RS, 1e-5));
}
float BHSOGiantJetBlend()
{
    float threshold = max(GIANT_JET_TURBULENCE_RS, 1.0);
    return smoothstep(0.25 * threshold, 2.0 * threshold, JET_LENGTH_RS);
}
// 湍流喷流末端不会超过球面，所以包围盒末端也沿球面淡出，只在根部过渡区还是轴向的包围球
float BHSOGiantJetTerminal(vec3 pRg)
{
    float y = abs(pRg.y), jetLen = max(JET_LENGTH_RS, 1e-5);
    float terminal = 1.0 - smoothstep(0.94, 1.0, y / jetLen);
    if (BHSOGiantJetBlend() >= 1.0)
    {
        float h = max(GIANT_JET_PARABOLIC_RS, 1.0);
        float rootKeep = 1.0 - smoothstep(4.0 + 4.0 * h, 4.0 + 12.0 * h, y);
        float radialFade = 1.0 - smoothstep(0.94, 1.0, length(pRg) / jetLen);
        terminal = min(terminal, max(rootKeep, radialFade));
    }
    return terminal;
}
// 非可见光波段的巨大喷流远景（所有距离使用 Rg）
float BHSOGiantJetStart()
{
    return max(max(GIANT_JET_TURBULENCE_RS, 1.0),
               JET_LENGTH_RS * (1.0 - clamp(GIANT_JET_TURBULENT_FRACTION, 0.0, 0.99)));
}
float BHSOGiantJetMix(float y)
{
    float start = BHSOGiantJetStart();
    float finish = start / max(1.0 - clamp(GIANT_JET_TURBULENT_FRACTION, 0.0, 0.99), 0.01);
    return smoothstep(start, max(start + 1.0, finish), y);
}
float BHSOGiantJetCone(float y)
{
    return max(1e-5,
               mix(JET_START_RADIUS_RS, JET_END_RADIUS_RS, max(y, 0.0) / max(JET_LENGTH_RS, 1e-5)));
}
float BHSOGiantJetBeam(float y)
{
    float slope = max((JET_END_RADIUS_RS - JET_START_RADIUS_RS) / max(JET_LENGTH_RS, 1e-20), 0.0);
    float narrow = min(0.22 * slope, 0.0174551 * max(1.0 - abs(JET_SPEED), 0.0));
    // 根部到准直段的渐近弧形
    float h = max(GIANT_JET_PARABOLIC_RS, 1.0), u = max(y, 0.0);
    float bend = 8.0 * h;
    float expansion = 3.0 * h * u * inversesqrt(bend * bend + u * u);
    return max(JET_START_RADIUS_RS, 1e-5) + narrow * u + (slope - narrow) * expansion;
}
float BHSOGiantJetWidth(float y)
{
    float d = clamp(JET_DISTORTION, 0.0, 2.0);
    float growth = pow(BHSOGiantJetMix(y), 0.65);
    return mix(BHSOGiantJetBeam(y), 0.72 * BHSOGiantJetCone(y), growth * clamp(0.22 + 0.78 * d, 0.0, 1.0));
}
vec4 BHSOGiantJetPhase(float side)
{
    float onset = BHSOGiantJetStart(), d = clamp(JET_DISTORTION, 0.0, 2.0);
    float growth = (0.08 + 0.85 * d * d) / max(GIANT_JET_KNOT_DENSITY, 0.25),
          base = 0.18 * onset / max(GIANT_JET_KNOT_DENSITY, 0.25);
    float naturalEnd = onset / max(1.0 - clamp(GIANT_JET_TURBULENT_FRACTION, 0.0, 0.99), 0.01);
    float lastId = floor(log(1.0 + growth * (naturalEnd - onset) / base) / growth);
    float jitter = clamp(GIANT_JET_KNOT_JITTER, 0.0, 1.5);
    float lastPhase = log(1.0 + growth * (max(onset, 0.90 * naturalEnd) - onset) / base) / growth;
    float offset = lastId + 0.38 + 0.60 * mix(0.5, BHSOGiantLayoutHash(lastId, side), jitter) - lastPhase;
    float firstId = floor(offset);
    if (firstId + 0.38 + 0.60 * mix(0.5, BHSOGiantLayoutHash(firstId, side), jitter) < offset)
        firstId += 1.0;
    return vec4(offset, min(firstId, lastId), lastId, growth);
}
#endif
float BHSOJetEnvelopeFactor(float yRg)
{
#if ENABLE_GIANT_JETS
    float original =
        1.0 + max(JET_SHELL_THICKNESS, 0.0) + 1.1438 * max(JET_DISTORTION, 0.0) * JetLinearStep(1.7, 5.0, yRg);
    if (BHSOGiantJetBlend() <= 0.0)
        return original;
    float noiseFade = BHSOGiantRootNoise(yRg), beam = BHSOGiantJetBeam(yRg);
    float shell = (1.0 + max(JET_SHELL_THICKNESS, 0.0)) * beam;
    float noiseMargin = min(0.5719 * max(JET_DISTORTION, 0.0), 0.45) * noiseFade * beam;
    float bound = max(BHSOGiantJetCone(yRg), shell) + noiseMargin;
    return mix(original, bound / BHSOGiantJetCone(yRg), BHSOGiantJetBlend());
#else
    return 1.0 + max(JET_SHELL_THICKNESS, 0.0) + 1.1438 * max(JET_DISTORTION, 0.0) * JetLinearStep(1.7, 5.0, yRg);
#endif
}
float BHSOJetMaxEnvelopeFactor()
{
    return 1.0 + max(JET_SHELL_THICKNESS, 0.0) + 1.1438 * max(JET_DISTORTION, 0.0);
}

#if ENABLE_GIANT_JETS
// 间距不均匀的弓形激波、往回卷的壳层和破碎感的细丝，噪声坐标随局部结构一起扩张
vec2 BHSOGiantNoise2(vec3 p)
{
    vec3 u = fract(p);
    return NoiseLut(floor(p), u * u * u * (u * (u * 6.0 - 15.0) + 10.0));
}
float BHSOGiantNoise(vec3 p)
{
    return BHSOGiantNoise2(p).x;
}
// 共用的低频轴向场，用于中心线的弯曲、湍流产生的结界
vec3 BHSOGiantColumnShape(vec3 p, float time, out float columnOuterRadius)
{

    float y = abs(p.y), onset = BHSOGiantJetStart();
    float beam = BHSOGiantJetBeam(y), cone = BHSOGiantJetCone(y);
    // 同一空间波形只向外平移：相位为 y/波长-time，圆周嵌入使周期首尾闭合
    float phase = 6.2831853 * (y / max(0.65 * onset, 1.0) - BHSOGiantColumnCycle(time));
    vec2 n =
        BHSOGiantNoise2(vec3(0.65 * cos(phase), 0.65 * sin(phase) + (JET_NOISE_SEED.y) * 7.13, sign(p.y) * 11.7));
    float unstable =
        smoothstep(max(32.0, 0.12 * onset), 0.85 * onset, y) * (1.0 - smoothstep(0.9 * onset, 1.4 * onset, y));
    vec2 bend = (n - 0.5) * 1.3 * max(GIANT_JET_PRECURSOR_WARP, 0.0) * unstable * beam;
    float knot = 1.0 + 0.35 * unstable * smoothstep(0.35, 0.8, n.x + n.y - 0.2);
    float baseOuter = (1.0 + max(JET_SHELL_THICKNESS, 0.0)) * beam;
    columnOuterRadius = min(max(baseOuter, 0.84 * cone), baseOuter * knot);
    bend *= min(1.0, max(0.88 * cone - columnOuterRadius, 0.0) / max(length(bend), 1e-5));
    p.xz -= bend;
    return p;
}
float BHSOGiantColumnCore(float radius)
{
    float edge = 2.0 * clamp(GIANT_JET_COLLIMATED_EDGE, 0.1, 0.8) * max(JET_SHELL_THICKNESS, 0.06) /
                 (1.0 + max(JET_SHELL_THICKNESS, 0.06));
    return radius * max(0.0, 1.0 - edge);
}
float BHSOGiantColumnDensity(vec3 p, float radius, float normalization)
{
    float core = BHSOGiantColumnCore(radius);
    float shape = 1.0 - smoothstep(core, radius, length(p.xz));
    return 1.7 * normalization * shape / max(radius + core, 1e-5);
}
float BHSOGiantJetField(vec3 p, float time, out float materialRadius, out float shellDistance)
{

    float y = abs(p.y), side = sign(p.y);
    float cone = BHSOGiantJetCone(y);
    float onset = BHSOGiantJetStart();
    float columnRadius = 0.0;
    vec3 columnPos = p;
    vec2 photometry = vec2(BHSOGiantJetCone(12.0) * pow(12.0, -0.75) / 12.1, BHSOGiantJetWidth(onset));

    float terminal = BHSOGiantJetTerminal(p);
    float knotMix = smoothstep(0.70 * onset, 1.25 * onset, y);
    float column = 0.0;
    if (y < 2.0 * onset)
    {
        columnPos = BHSOGiantColumnShape(p, time, columnRadius);
        if (knotMix < 1.0)
            column = BHSOGiantColumnDensity(columnPos, columnRadius, photometry.x) * terminal;
    }
    if (knotMix <= 0.0)
    {
        materialRadius = columnRadius;
        shellDistance = 0.0;
        return column;
    }
    // 仅准直段有动画的模式下，弓形的形状和纹理坐标都保持静止
#if GIANT_JET_ANIMATION != 1
    p.xz = mix(columnPos.xz, p.xz, smoothstep(onset, 2.0 * onset, y));
#endif
    // 用包围锥压缩前的横向距离弯曲前沿。排布索引共用此高度，使两翼仍能找到所属弓形
    float bowHeight = sqrt(y * y + max(GIANT_JET_BOW_CURVATURE, 0.0) * dot(p.xz, p.xz));
    float width = BHSOGiantJetWidth(y);
    materialRadius = width;
    shellDistance = 0.0;
    float edge = 1.0 - smoothstep(0.90, 1.0, length(p.xz) / cone);
    if (edge <= 0.0)
        return 0.0;
    // 将太宽的轮廓平滑压入包围锥里，中心区域近似恒等映射
    float envelope = 0.88 * cone;
    float ratio = length(p.xz) / envelope;
    if (ratio >= 1.0)
        return 0.0;
    float ratio2 = ratio * ratio, ratio4 = ratio2 * ratio2;
    p.xz *= pow(max(1.0 - ratio4 * ratio4, 1e-8), -0.125);

    float d = clamp(JET_DISTORTION, 0.0, 2.0);
    float unstable = mix(clamp(0.5 * GIANT_JET_PRECURSOR_WARP, 0.0, 0.85), 1.0, smoothstep(onset, 1.8 * onset, y));
    vec4 phase = BHSOGiantJetPhase(side);
    float z =
        log(1.0 + phase.w * max(bowHeight - onset, 0.0) / ((0.18 * onset / max(GIANT_JET_KNOT_DENSITY, 0.25)))) /
            phase.w +
        phase.x;
    float cycle = BHSOGiantCycle(time);
    // 用JetThickness控制湍流拖尾的强度，增大后拖尾变明显
    float tailFadeRate =
        1.25 - 0.25 * smoothstep(0.0, 0.3, JET_SHELL_THICKNESS) - 0.45 * smoothstep(0.3, 1.0, JET_SHELL_THICKNESS);
    float maturity =
        clamp(GIANT_JET_TAIL_FADE_CURVE(clamp(
                  (y - onset) /
                      max(onset / max(1.0 - clamp(GIANT_JET_TURBULENT_FRACTION, 0.0, 0.99), 0.01) - onset, 1.0),
                  0.0, 1.0)) *
                  tailFadeRate,
              0.0, 1.0);
    vec4 flow;
    {
        float noiseSlope = max(0.72 * max(JET_END_RADIUS_RS - JET_START_RADIUS_RS, 0.0) /
                                   max(JET_LENGTH_RS, 1e-5) * clamp(0.22 + 0.78 * d, 0.0, 1.0),
                               0.02);
        vec3 np = vec3(p.xz / max(width, 1e-5) * 1.05, 0.65 * log(1.0 + y / max(0.5 * onset, 1.0)) / noiseSlope) *
                  max(GIANT_JET_NOISE_SCALE, 0.05);
        np += vec3(7.1, 19.3, side * 31.7) + (JET_NOISE_SEED.y) * vec3(13.7, 7.1, 23.3);
#if GIANT_JET_ANIMATION >= 2
        np += 0.10 * vec3(sin(6.2831853 * cycle), cos(6.2831853 * cycle) - 1.0, sin(12.5663706 * cycle) * 0.35);
#endif
        vec2 n = BHSOGiantNoise2(np);
        vec2 curl = BHSOGiantNoise2(np + 1.8 * vec3(n - 0.5, n.x - n.y) + 7.3);
        vec3 rim = vec3(p.xz / max(length(p.xz), 1e-5) * 1.2, z * max(GIANT_JET_TAIL_RIPPLE_SCALE, 1.0));
        rim += vec3(7.1, 19.3, side * 31.7) + (JET_NOISE_SEED.y) * vec3(13.7, 7.1, 23.3);
        vec2 detail = BHSOGiantNoise2(rim);
        flow = vec4(detail - 0.5, 0.35 * n.x + 0.65 * curl.y, curl.x);
    }
    // 对于窄的喷流，避免弓形被拉伸得太扁，宽的则允许扁一些
    float stretch = max(JET_END_RADIUS_RS - JET_START_RADIUS_RS, 0.0) /
                    max(JET_LENGTH_RS * max(GIANT_JET_BOW_STRETCH_SLOPE, 0.001), 1e-20);
    stretch *= stretch;
    float aspectWeight = 1.0 / (1.0 + stretch * stretch);
    float bubbles = 0.0, coverage = 0.0;
    for (int j = -1; j <= 2; ++j)
    {
        float id = floor(z) + float(j);
        if (id > phase.z || id < phase.y)
            continue;
        bool first = id == phase.y;
        float support =
            (first ? 1.0 : smoothstep(id - 2.0, id - 1.10, z)) * (1.0 - smoothstep(id + 1.2, id + 1.8, z));
        if (!first)
            support *= pow(smoothstep(max(32.0, 0.35 * onset), 1.8 * onset, y), 2.0);
        if (support <= 0.0)
            continue;
        float h = BHSOGiantLayoutHash(id, side);
        float head =
            onset + (0.18 * onset / max(GIANT_JET_KNOT_DENSITY, 0.25)) *
                        (exp(phase.w *
                             (id + 0.38 + 0.60 * mix(0.5, h, clamp(GIANT_JET_KNOT_JITTER, 0.0, 1.5)) - phase.x)) -
                         1.0) /
                        phase.w;
        float previous = onset + (0.18 * onset / max(GIANT_JET_KNOT_DENSITY, 0.25)) *
                                     (exp(phase.w * (id - 0.62 +
                                                     0.60 * mix(0.5, BHSOGiantLayoutHash(id - 1.0, side),
                                                                clamp(GIANT_JET_KNOT_JITTER, 0.0, 1.5)) -
                                                     phase.x)) -
                                      1.0) /
                                     phase.w;
        float span = max(head - previous, 1.0);

        float development = smoothstep(onset, 2.5 * onset, min(head, y + 0.25 * onset));
        float w = min(BHSOGiantJetWidth(max(head, 0.0)), 0.60 * BHSOGiantJetCone(max(head, 0.0)));
        w = mix(width, w, development * development);
        if (first)
            w = mix(BHSOGiantJetBeam(y), w, pow(smoothstep(12.0, max(head, 24.0), y), 2.0));
        float duration = clamp(GIANT_JET_LIFETIME, 0.2, 0.9);
#if GIANT_JET_ANIMATION >= 2
        float age = fract(cycle + 0.5 * id + 0.23 * side + 0.06 * (h - 0.5));
#else
        float age = duration * (0.12 + 0.72 * fract(cycle + 0.381966 * id + 0.17 * h + 0.23 * side));
#endif
        float life = smoothstep(0.0, 0.16 * duration, age) * (1.0 - smoothstep(0.48 * duration, duration, age));
#if GIANT_JET_ANIMATION >= 2
        head += 0.70 * span * (age / duration - 0.45);
        support *= smoothstep(0.0, 0.5, life);
        if (first)
            development = max(development, smoothstep(head - 0.60 * span, head - 0.15 * span, y));
#endif
        float capAspect = clamp(GIANT_JET_BOW_MIN_ASPECT, 0.1, 2.0);
        w = mix(w, min(w, 0.60 * span / capAspect), development * aspectWeight);
        vec2 transverse = p.xz / max(w, 1e-5);
        float rho = length(transverse);
        if (rho > 2.8)
            continue;
        float capLength = min(0.34 * span, w * (1.05 + 0.30 * h));
        capLength = mix(capLength, max(capLength, capAspect * w), aspectWeight);
        float capY = (head - bowHeight) / max(capLength, 1e-5) +
                     0.22 * dot(transverse, vec2(h, fract(h * 4.73)) - 0.5) -
                     0.30 * flow.y * unstable * clamp(GIANT_JET_LARGE_WARP, 0.0, 2.0);
        float tailAge = max(capY, 0.0) * capLength / max(first ? head : span, 1.0);
        float profile = pow(max(capY, 0.0), 1.0 / mix(2.0, 4.0, h));
        profile = mix(profile, mix(1.0, clamp(previous / max(head, 1.0), 0.25, 0.95), clamp(tailAge, 0.0, 1.0)),
                      smoothstep(0.75, 1.45, capY));
        profile = mix(first ? 0.70 : 0.82, profile, development);
        profile += clamp(GIANT_JET_TAIL_BULGE, 0.0, 0.4) * unstable * flow.y *
                   mix(1.0, smoothstep(0.0, 0.8, capY), development);
        float load = max(
            mix(1.0,
                life * (1.0 - 0.72 * maturity) *
                    max(0.05, 1.0 + GIANT_JET_DENSITY_VARIATION * (1.3 * (flow.w - 0.5) + 0.7 * (flow.z - 0.5))),
                development),
            0.85 * (1.0 - smoothstep(2.5 * onset, 3.5 * onset, y)));
        float tailShell = smoothstep(0.22, 0.78, load);
        float skinWidth =
            mix(clamp(JET_SHELL_THICKNESS, 0.06, 0.65), 0.09, smoothstep(0.8 * onset, 2.0 * onset, y)) *
            clamp(GIANT_JET_EDGE_SOFTNESS, 0.2, 3.0);
        float skin = rho - profile +
                     unstable * clamp(GIANT_JET_LARGE_WARP, 0.0, 2.0) * (0.45 * flow.x) *
                         mix(1.0, smoothstep(0.0, 0.8, capY), development);
        // 拖尾的外鞘随密度起伏减弱，逐渐只保留弓头与内部的细流
        float diffuse = 1.0 + 1.5 * development * smoothstep(0.25, 0.85, tailAge);
        float signal = mix(1.0, smoothstep(0.18, 0.72, flow.w), (diffuse - 1.0) * (2.0 / 3.0)) / diffuse;
        signal *= 1.0 - smoothstep(0.25 * skinWidth, 1.7 * skinWidth, abs(skin) * diffuse);
        signal *= mix(0.85,
                      (0.12 + 2.8 * pow(max(0.0, 1.0 - abs(sin(7.0 * flow.z + 0.65 * mix(z, capY, development)))),
                                        clamp(GIANT_JET_FILAMENT_CONTRAST, 0.25, 6.0))) *
                          smoothstep(mix(0.42, 0.12, tailShell), 0.66, 0.55 * flow.z + 0.45 * flow.w) *
                          mix(0.85, 0.65 * tailShell + 1.2 * exp(-1.8 * max(capY, 0.0)), development),
                      unstable);
        float bodyR = length(transverse - 0.40 * unstable * flow.xy) / max(profile, 0.1);
        float columnEdge = clamp(GIANT_JET_COLLIMATED_EDGE, 0.1, 0.8);
        signal += 0.22 * (0.35 + flow.z) * smoothstep(0.48, 0.92, load) * (1.0 - smoothstep(0.45, 0.95, bodyR));
        signal =
            mix(0.85 * exp(-1.7 * bodyR * bodyR) * (1.0 - smoothstep(1.0 - columnEdge, 1.0 + columnEdge, bodyR)),
                signal, smoothstep(0.8 * onset, 1.8 * onset, y));
        float wakeR = length(transverse - 0.25 * flow.xy);
        // 最远的那些正在消散的稀薄弓形只保留一点点短的拖尾
        float wakeEnd = mix(0.22, 1.2, tailShell);
        signal += 1.6 * (0.3 + 1.4 * flow.z) * exp(-wakeR * wakeR / 0.025) * smoothstep(0.1, 0.52, load) *
                  smoothstep(0.02, min(0.18, 0.35 * wakeEnd), tailAge) *
                  (1.0 - smoothstep(0.42 * wakeEnd, wakeEnd, tailAge)) * development;
        float tailFade =
            first ? 1.0
                  : mix(1.0 - smoothstep(0.12, 0.65, tailAge), 1.0 - smoothstep(0.75, 1.65, tailAge), tailShell);
        signal *= mix(1.0, tailFade * smoothstep(-0.12, 0.04, capY), development);
        if (!first)
            support *= mix(1.0, smoothstep(id - 1.65 + 0.3 * (flow.w - 0.5), id - 0.45, z), development);
        coverage += support * mix(1.0, tailFade, development);
        bubbles += signal * support / max(w, 1e-5) *
                   mix(1.0, smoothstep(0.015, 0.18, load) * sqrt(max(load, 0.0)), development) * 3.5;
    }
    bubbles /= mix(max(coverage, 1.0), 1.0, smoothstep(onset, 2.5 * onset, y));
    // 远低于典型横穿亮度就跳过计算
    float field = bubbles * smoothstep(0.002, 0.006, bubbles * width);
    float fading = pow(max(width / max(photometry.y, 1e-5), 1.0), -max(GIANT_JET_DISTANCE_FADE, 0.0));
    return mix(column, field * photometry.x * edge * terminal * fading, knotMix);
}
#endif

float BHSOJetContraction(vec3 X, vec4 P, float axialSpeed, KerrGeometry geo)
{
    float a = 0.5 * iSpin;
    float cyl2 = dot(X.xz, X.xz);
    float aOverRa = a * geo.inv_r2_a2;
    float ly = geo.l_down.y;
    float dy = sign(X.y);
    float J = X.z * P.x - X.x * P.z;
    float angularMetric = 1.0 + geo.f * aOverRa * aOverRa * cyl2;
    float lapse2 = 1.0 - geo.f / angularMetric;
    float p0, kY, hPhi;
    if (angularMetric > 1e-10 && lapse2 > 1e-5)
    {
        // ZAMO: g(U0,phi)=0，局部三速度含拖曳
        float invLapse = inversesqrt(lapse2);
        float fOverAngular = geo.f / angularMetric;
        p0 = invLapse * (P.w + fOverAngular * aOverRa * J);
        kY = dy * invLapse * fOverAngular * ly;
        hPhi = 0.0;
    }
    else if (geo.f > -0.99)
    {
        // 无类时静止标架时，使用 KS 切片法向落体标架
        float invRoot = inversesqrt(1.0 + geo.f);
        p0 = ((1.0 + geo.f) * P.w - geo.f * dot(geo.l_down.xyz, P.xyz)) * invRoot;
        kY = 0.0;
        hPhi = 0.0;
    }
    else
    {
        // 负质量/扩展区域使用有限零矢剪切标架
        p0 = P.w + 0.5 * geo.f * (P.w - dot(geo.l_down.xyz, P.xyz));
        kY = 0.5 * geo.f * ly * dy;
        hPhi = -0.5 * geo.f * aOverRa;
    }
    float invY = inversesqrt(max(1e-12, 1.0 + geo.f * ly * ly + kY * kY));
    float pY = (dy * P.y + kY * p0) * invY;
    float cPhi = (-dy * geo.f * ly * aOverRa + kY * hPhi) * invY;
    float invPhi = inversesqrt(max(1e-12, angularMetric + cyl2 * (hPhi * hPhi - cPhi * cPhi)));

    float modelA = clamp(iSpin, -1.0, 1.0);
    float horizon = 1.0 + sqrt(1.0 - modelA * modelA);
    float R0 = max(JET_START_RADIUS_RS, 1e-4);
    // load*Omega_H 是相对局部标架的近轴角速度
    float v0 = clamp(0.5 * JET_ROTATION_LOAD * modelA * R0 / horizon, -0.5, 0.5);
    float phiPerRadius = 2.0 * v0 * R0 / (R0 * R0 + cyl2);
#if ENABLE_GIANT_JETS
    float onset = BHSOGiantJetStart();
    phiPerRadius *= 1.0 - BHSOGiantJetBlend() * smoothstep(0.65 * onset, 1.8 * onset, abs(X.y));
#endif
    float vy = clamp(axialSpeed, -0.999, 0.999);
    float speed2 = vy * vy + phiPerRadius * phiPerRadius * cyl2;
    if (speed2 > 0.998001)
    {
        float scale = sqrt(0.998001 / speed2);
        vy *= scale;
        phiPerRadius *= scale;
        speed2 = 0.998001;
    }
    return inversesqrt(1.0 - speed2) * (p0 + vy * pY + phiPerRadius * invPhi * (J + cyl2 * (hPhi * p0 - cPhi * pY)));
}

// BZ功率以L_Edd归一；系数0.044对应抛物面磁场，含高自旋修正。
// φ_BH=Φ_BH/sqrt(Ṁ rg² c)。显示增益不参与物理功率计算。
// 磁通采用Narayan等2022式9的热MAD拟合；a相对盘旋转方向有符号，|a|>0.9为外推。
float JetPowerEddington()
{
    if (iBlackHoleMassSol <= 0.0 || iQ2 != 0.0 || abs(iSpin) > 1.0 || iAccretionRate <= 0.0)
        return 0.0;
    float a = iSpin, w = a / (2.0 * (1.0 + sqrt(max(0.0, 1.0 - a * a))));
    float w2 = w * w;
    float flux = ((-20.2 * a - 14.9) * a + 34.0) * a + 52.6;
    flux *= max(JET_MAGNETIC_FLUX, 0.0) / 50.0;
    float efficiency =
        0.044 / (4.0 * kPi) * flux * flux * w2 * (1.0 + 1.38 * w2 - 9.2 * w2 * w2);
    return efficiency * AccretionRestMassRate(iAccretionRate);
}

float JetDisplayStrength()
{
#if JET_ADAPTIVE == 1
    if (iBlackHoleMassSol <= 0.0 || iQ2 != 0.0 || abs(iSpin) > 1.0)
        return float(JET_ENABLED);
    float strength = max(JetPowerEddington() * JET_POWER_DISPLAY_GAIN, 0.0);
    return JET_DISPLAY_STRENGTH_LIMIT > 0.0 ? strength / (1.0 + strength / JET_DISPLAY_STRENGTH_LIMIT) : strength;
#else
    return float(JET_ENABLED);
#endif
}

float JetRadius(float height)
{
    return max(1e-5, mix(JET_START_RADIUS_RS, JET_END_RADIUS_RS,
                        clamp(height / max(JET_LENGTH_RS, 1e-5), 0.0, 1.0)));
}

float JetEnvelopeRadius()
{
    return max(JET_START_RADIUS_RS, JET_END_RADIUS_RS) * BHSOJetMaxEnvelopeFactor();
}

bool JetIsVisible()
{
    float strength = JetDisplayStrength();
    if (strength <= 0.0 || JET_LENGTH_RS <= 0.0 || JET_SHELL_THICKNESS <= 0.0)
        return false;
    if (iJetBrightmut <= 0.0 && JET_OPACITY <= 0.0)
        return false;

    // 新密度场尚未标定弱源阈值，保留所有非零发光或消光喷流。
    return true;
}

float VolumeSamplingStep(float distance, float outer)
{
    float boundary = max(outer, 12.0);
    float step = 0.15 + 0.25 * clamp(0.5 * (0.5 * distance / max(10.0, boundary) - 1.0), 0.0, 1.0);
    if (distance >= 2.0 * boundary)
        step *= distance;
    else if (distance >= boundary)
        step *= ((1.0 + 0.25 * max(distance - 12.0, 0.0)) * (2.0 * boundary - distance) +
                 distance * (distance - boundary)) /
                boundary;
    else
        step *= min(1.0 + 0.25 * max(distance - 12.0, 0.0), distance);
    return max(0.01, step);
}

vec3 JetSpectrum(float temperature, float weight)
{
#if JET_SPECTRUM_MODE == 0
    return KelvinToRgb(temperature);
#elif JET_SPECTRUM_MODE == 1
    return BHSOFreeFreeColor(temperature);
#else
    return mix(BHSOFreeFreeColor(temperature), KelvinToRgb(temperature), weight);
#endif
}

// 盘体穿越积分的边界包含曲线厚度和纹理起伏。
float DiskSurfaceHalfHeight(vec4 X, float a, float q2, bool outgoing, float thin, float hopper, float inner,
                            float outer)
{
    if (outgoing)
    {
        vec4 p = vec4(0.0);
        AccretionToIngoing(X, p, a, q2);
    }
    float r = KerrSchildRadius(X.xyz, a, 1.0), planar = length(X.xz);
    float geometric = DiskHalfHeight(r, planar, thin, hopper);
    float x = (r - inner) / max(outer - inner, 1e-6), ap = max(1.0, (outer - inner) / 10.0);
    float effective =
        ap == 1.0 ? x : (-1.0 + sqrt(max(0.0, 1.0 + 4.0 * ap * ap * x - 4.0 * x * ap))) / (2.0 * ap - 2.0);
    float factor = DISK_SHAPE_MODE == 1 && diskThermalActive ? 1.0 : Shape(effective, 0.9, 1.5);
    float noiseLevel = max(0.0, 2.0 - 0.6 * geometric);
    float time = SingleMaterialTime(X.w), rotR = r + time / 12.0;
    float theta = Vec2ToThetaUnit(planar, X.zx, vec2(cos(-2.0 * log(max(r, 1e-6))), sin(-2.0 * log(max(r, 1e-6)))));
    float noise = GenerateAccretionDiskNoise(vec3(1.5 * theta, rotR, 0.0), -0.7 + noiseLevel, 1.3 + noiseLevel, 80.0);
    float floorHeight = 0.4 + 0.6 * clamp(geometric - 0.5, 0.0, 2.5) / 2.5;
    float perturbed = max(1e-6, geometric * factor * (floorHeight + (1.0 - floorHeight) * SoftSaturate(noise)));
    return perturbed;
}

// Hermite段的赤道交点；单调区间分别求根，避免一次RK段内两个交点互相抵消。
vec4 DiskHermite(vec4 x0, vec4 x1, vec4 d0, vec4 d1, float t)
{
    float u = 1.0 - t;
    return (1.0 + 2.0 * t) * u * u * x0 + t * u * u * d0 + t * t * (3.0 - 2.0 * t) * x1 - t * t * u * d1;
}
vec4 DiskHermiteDerivative(vec4 x0, vec4 x1, vec4 d0, vec4 d1, float t)
{
    return 6.0 * t * (t - 1.0) * x0 + (1.0 - 4.0 * t + 3.0 * t * t) * d0 + 6.0 * t * (1.0 - t) * x1 +
           t * (3.0 * t - 2.0) * d1;
}
int DiskPlaneRoots(vec4 x0, vec4 x1, vec4 d0, vec4 d1, out vec3 roots)
{
    roots = vec3(0.0);
    vec4 controls = vec4(x0.y, x0.y + d0.y / 3.0, x1.y - d1.y / 3.0, x1.y);
    if (all(greaterThan(controls, vec4(0.0))) || all(lessThan(controls, vec4(0.0))))
        return 0;
    float A = 6.0 * x0.y + 3.0 * d0.y - 6.0 * x1.y + 3.0 * d1.y;
    float B = -6.0 * x0.y - 4.0 * d0.y + 6.0 * x1.y - 2.0 * d1.y;
    float C = d0.y;
    vec2 extrema = vec2(1.0);
    if (abs(A) > 1e-12)
    {
        float discriminant = B * B - 4.0 * A * C;
        if (discriminant > 0.0)
            extrema = clamp((-B + vec2(-1.0, 1.0) * sqrt(discriminant)) / (2.0 * A), 0.0, 1.0);
    }
    else if (abs(B) > 1e-12)
        extrema.x = clamp(-C / B, 0.0, 1.0);
    if (extrema.x > extrema.y)
        extrema = extrema.yx;
    vec4 breaks = vec4(0.0, extrema, 1.0);
    int count = 0;
    for (int interval = 0; interval < 3; interval++)
    {
        float lo = breaks[interval], hi = breaks[interval + 1];
        float flo = DiskHermite(x0, x1, d0, d1, lo).y, fhi = DiskHermite(x0, x1, d0, d1, hi).y;
        if (hi - lo < 1e-7 || flo * fhi > 0.0 || (abs(flo) + abs(fhi) < 1e-20))
            continue;
        for (int iteration = 0; iteration < 20; iteration++)
        {
            float mid = 0.5 * (lo + hi), value = DiskHermite(x0, x1, d0, d1, mid).y;
            if ((value > 0.0) == (flo > 0.0))
            {
                lo = mid;
                flo = value;
            }
            else
                hi = mid;
        }
        float root = 0.5 * (lo + hi);
        if (root > 1e-6 && (count == 0 || root - roots[count - 1] > 1e-5))
            roots[count++] = root;
    }
    return count;
}

vec2 DiskSlabInterval(vec4 x0, vec4 x1, vec4 d0, vec4 d1, float h)
{
    vec2 interval = vec2(1.0, 0.0);
    if (abs(x0.y) <= h)
        interval = vec2(0.0);
    if (abs(x1.y) <= h)
        interval.y = 1.0;
    for (int side = 0; side < 2; side++)
    {
        vec4 a = x0, b = x1;
        float offset = side == 0 ? h : -h;
        a.y -= offset;
        b.y -= offset;
        vec3 roots;
        int count = DiskPlaneRoots(a, b, d0, d1, roots);
        for (int i = 0; i < count; i++)
            interval = vec2(min(interval.x, roots[i]), max(interval.y, roots[i]));
    }
    return interval;
}

vec4 DiskColor(vec4 BaseColor, vec4 RayPos, vec4 LastRayPos, vec4 iP_cov, vec4 lastiP_cov, float iE_obs,
               float InterRadius, float OuterRadius, float Thin, float Hopper, float Brightmut, float Darkmut,
               float Reddening, float Saturation, float DiskTemperatureArgument, float BlackbodyIntensityExponent,
               float RedShiftColorExponent, float RedShiftIntensityExponent, float PeakTemperature, float ShiftMax,
               float R_Start, float R_End, float PhysicalSpinA, float PhysicalQ2, bool isoutgoing, float ThetaInShell,
               float SegmentLambda, inout float RayMarchPhase, vec2 WP_CamX, vec2 WP_CamY, inout vec2 StokesQU)
{
    float observerEnergy = MaterialObserverEnergy();
    vec4 CurrentResult = BaseColor;
    float probeR = KerrSchildRadius(0.5 * (LastRayPos.xyz + RayPos.xyz), PhysicalSpinA, 1.0);
    float probeH = DiskHalfHeight(probeR, length(0.5 * (LastRayPos.xz + RayPos.xz)), Thin, Hopper);
    float chordCos = abs(RayPos.y - LastRayPos.y) / max(length(RayPos.xyz - LastRayPos.xyz), 1e-20);
    bool thinCandidate = probeH > 0.0 && probeH <= DISK_2D_MAX_HEIGHT;
    bool surfaceMode = false;
    vec4 surfaceD0 = vec4(0.0), surfaceD1 = vec4(0.0);
    vec3 surfaceRoots = vec3(0.0);
    int surfaceCount = 0, surfaceIndex = 0;
    if (thinCandidate)
    {
        KerrGeometry g0, g1;
        ComputeGeometryScalars(LastRayPos.xyz, PhysicalSpinA, PhysicalQ2, 1.0, 1.0, isoutgoing, g0);
        ComputeGeometryScalars(RayPos.xyz, PhysicalSpinA, PhysicalQ2, 1.0, 1.0, isoutgoing, g1);
        surfaceD0 = SegmentLambda * RaiseIndex(lastiP_cov, g0);
        surfaceD1 = SegmentLambda * RaiseIndex(iP_cov, g1);
        surfaceCount = DiskPlaneRoots(LastRayPos, RayPos, surfaceD0, surfaceD1, surfaceRoots);

        float slab = 1.5 * max(probeH, Thin);
        vec4 hull = vec4(LastRayPos.y, LastRayPos.y + surfaceD0.y / 3.0, RayPos.y - surfaceD1.y / 3.0, RayPos.y);
        if (surfaceCount == 0 && (all(greaterThan(hull, vec4(slab))) || all(lessThan(hull, vec4(-slab)))))
            return BaseColor;
        surfaceMode = DISK_2D_MODE == 1;
    }
    // 体积段包围剔除
    float MaxDiskHalfHeight = Thin + max(0.0, Hopper * OuterRadius) + 2.0;
    if (DISK_SHAPE_MODE == 1 && diskThermalActive)
        MaxDiskHalfHeight = 1e20;
    if (!surfaceMode && LastRayPos.y > MaxDiskHalfHeight && RayPos.y > MaxDiskHalfHeight)
        return BaseColor; // 从盘面上下掠过
    if (!surfaceMode && LastRayPos.y < -MaxDiskHalfHeight && RayPos.y < -MaxDiskHalfHeight)
        return BaseColor;

    vec2 P0 = LastRayPos.xz;
    vec2 P1 = RayPos.xz;
    vec2 V = P1 - P0;
    float LenSq = dot(V, V);
    float t_closest = (LenSq > 1e-8) ? clamp(-dot(P0, V) / LenSq, 0.0, 1.0) : 0.0;
    vec2 ClosestPoint = P0 + V * t_closest;
    if (!surfaceMode && dot(ClosestPoint, ClosestPoint) > (OuterRadius * 1.1) * (OuterRadius * 1.1))
        return BaseColor; // 与赤道交点过远

    vec3 StartPos = LastRayPos.xyz;
    vec3 EndPos = RayPos.xyz;
    vec3 ChordDelta = EndPos - StartPos;
    vec3 ChordDir = length(ChordDelta) > 1e-8 ? normalize(ChordDelta) : vec3(0.0, 1.0, 0.0);

    if (!surfaceMode && max(R_Start, R_End) < InterRadius * 0.9)
        return BaseColor;

    // --- 利用局域度规计算空间固有距离（Proper Distance） ---
    vec3 MidPos = 0.5 * (StartPos + EndPos);
    KerrGeometry geo_mid;
    // 使用原始输入系下的 Geometry 评估中点度规项
    ComputeGeometryScalars(MidPos, PhysicalSpinA, PhysicalQ2, 1.0, 1.0, isoutgoing, geo_mid);
    float l_dot_dx = dot(geo_mid.l_down.xyz, ChordDelta);
    // dl = sqrt( |dx|^2 + f * (l . dx)^2 )
    float proper_dist = sqrt(max(1e-9, dot(ChordDelta, ChordDelta) + geo_mid.f * l_dot_dx * l_dot_dx));

    float StartTimeLag = LastRayPos.w;
    float EndTimeLag = RayPos.w;

    // 按线段的空间固有长度采样体积
    float TotalDist = proper_dist;
    float TraveledDist = 0.0, VolumeEnd = TotalDist;
    if (thinCandidate)
    {
        vec2 interval = DiskSlabInterval(LastRayPos, RayPos, surfaceD0, surfaceD1, 1.5 * max(probeH, Thin));
        if (interval.x >= interval.y)
        {
            if (!surfaceMode)
                return BaseColor;
            TraveledDist = TotalDist;
            VolumeEnd = TotalDist;
        }
        else
        {
            TraveledDist = interval.x * TotalDist;
            VolumeEnd = interval.y * TotalDist;
        }
    }

    if (surfaceMode)
    {
        float cloudOuter = InterRadius + min(OuterRadius - InterRadius, 12.0) * 0.4472135955;
        float cloudEnvelope = 1.1 * sqrt(cloudOuter * cloudOuter + PhysicalSpinA * PhysicalSpinA);
        if (dot(ClosestPoint, ClosestPoint) > cloudEnvelope * cloudEnvelope)
            TraveledDist = VolumeEnd;
    }
    int SafetyLoopCount = 0;
    const int MaxLoops = 114514;

    while ((TraveledDist < VolumeEnd || (surfaceMode && surfaceIndex < 4 * surfaceCount)) && SafetyLoopCount < MaxLoops)
    {
        if (MaterialIsOpaque())
            break;
        SafetyLoopCount++;

        vec3 SamplePos = vec3(0.0);
        vec4 surfaceX = vec4(0.0);
        float StepSize = 0.0, TimeInterpolant = 0.0;
        bool shouldSample = false, sampleSurface = false;
        if (surfaceMode && surfaceIndex < 4 * surfaceCount &&
            (TraveledDist >= VolumeEnd || surfaceRoots[surfaceIndex / 4] * TotalDist <= TraveledDist))
        {
            sampleSurface = true;
            if (surfaceIndex >= 4 * surfaceCount)
                break;
            TimeInterpolant = surfaceRoots[surfaceIndex / 4];
            int node = surfaceIndex % 4;
            surfaceX = DiskHermite(LastRayPos, RayPos, surfaceD0, surfaceD1, TimeInterpolant);
            vec4 tangent = DiskHermiteDerivative(LastRayPos, RayPos, surfaceD0, surfaceD1, TimeInterpolant);
            surfaceX.y = 0.0;
            float r = KerrSchildRadius(surfaceX.xyz, PhysicalSpinA, 1.0);
            float h = DiskSurfaceHalfHeight(surfaceX, PhysicalSpinA, PhysicalQ2, isoutgoing, Thin, Hopper, InterRadius,
                                            OuterRadius);
            float z =
                node == 0 ? -0.8611363116 : (node == 1 ? -0.3399810436 : (node == 2 ? 0.3399810436 : 0.8611363116));
            float weight = (node == 0 || node == 3) ? 0.3478548451 : 0.6521451549;
            KerrGeometry crossingGeo;
            ComputeGeometryScalars(surfaceX.xyz, PhysicalSpinA, PhysicalQ2, 1.0, 1.0, isoutgoing, crossingGeo);
            float ldot = dot(crossingGeo.l_down.xyz, tangent.xyz);
            float pathPerHeight = sqrt(max(dot(tangent.xyz, tangent.xyz) + crossingGeo.f * ldot * ldot, 1e-20)) /
                                  max(abs(tangent.y), 1e-12);
            surfaceX.y = z * h * sign(tangent.y);
            SamplePos = surfaceX.xyz;
            StepSize = h * weight * pathPerHeight;
            shouldSample = true;
            surfaceIndex++;
        }
        else if (surfaceMode)
        {
            // 云按自身尺度步进，并在赤道交点处分段，保证与盘面遮挡顺序一致。
            float cloudOuter = InterRadius + min(OuterRadius - InterRadius, 12.0) * 0.4472135955;
            vec3 current = mix(StartPos, EndPos, TraveledDist / max(TotalDist, 1e-20));
            StepSize = min(VolumeSamplingStep(length(current), cloudOuter), max(0.02, 0.25 * Thin));
            float cellEnd = min(VolumeEnd, TraveledDist + StepSize);
            if (surfaceIndex < 4 * surfaceCount)
                cellEnd = min(cellEnd, surfaceRoots[surfaceIndex / 4] * TotalDist);
            StepSize = cellEnd - TraveledDist;
            if (StepSize <= 0.0)
                break;
            TimeInterpolant = (TraveledDist + 0.5 * StepSize) / max(TotalDist, 1e-20);
            TraveledDist = cellEnd;
            shouldSample = true;
            surfaceX = DiskHermite(LastRayPos, RayPos, surfaceD0, surfaceD1, TimeInterpolant);
            vec3 tangent = DiskHermiteDerivative(LastRayPos, RayPos, surfaceD0, surfaceD1, TimeInterpolant).xyz;
            KerrGeometry sampleGeo;
            ComputeGeometryScalars(surfaceX.xyz, PhysicalSpinA, PhysicalQ2, 1.0, 1.0, isoutgoing, sampleGeo);
            float ld = dot(tangent, sampleGeo.l_down.xyz);
            StepSize *= sqrt(max(dot(tangent, tangent) + sampleGeo.f * ld * ld, 1e-20)) / TotalDist;
            SamplePos = surfaceX.xyz;
        }
        else
        {
            vec3 CurrentPos = mix(StartPos, EndPos, TraveledDist / max(TotalDist, 1e-20));
            StepSize = VolumeSamplingStep(length(CurrentPos), OuterRadius);
            if (thinCandidate)
                StepSize = min(StepSize,
                               max(1e-6, DISK_2D_VOLUME_STEP_FRACTION * probeH / max(chordCos, DISK_2D_GRAZING_COS)));
            float next = TraveledDist + RayMarchPhase * StepSize;
            if (next < VolumeEnd)
            {
                TraveledDist = next;
                RayMarchPhase = 1.0;
                shouldSample = true;
                TimeInterpolant = TraveledDist / max(TotalDist, 1e-20);
                SamplePos = mix(StartPos, EndPos, TimeInterpolant);
                if (thinCandidate)
                {
                    surfaceX = DiskHermite(LastRayPos, RayPos, surfaceD0, surfaceD1, TimeInterpolant);
                    vec3 tangent = DiskHermiteDerivative(LastRayPos, RayPos, surfaceD0, surfaceD1, TimeInterpolant).xyz;
                    KerrGeometry sampleGeo;
                    ComputeGeometryScalars(surfaceX.xyz, PhysicalSpinA, PhysicalQ2, 1.0, 1.0, isoutgoing, sampleGeo);
                    float ld = dot(sampleGeo.l_down.xyz, tangent);
                    StepSize *= sqrt(max(dot(tangent, tangent) + sampleGeo.f * ld * ld, 1e-20)) / TotalDist;
                }
            }
            else
            {
                RayMarchPhase = max(0.0, RayMarchPhase - (VolumeEnd - TraveledDist) / StepSize);
                TraveledDist = VolumeEnd;
            }
        }

        if (shouldSample)
        {

            float CurrentRayTimeLag = mix(StartTimeLag, EndTimeLag, TimeInterpolant);
            // 四动量在RK段端点间插值，极薄层位置使用Hermite曲线
            vec4 Sample_X = thinCandidate ? surfaceX : vec4(SamplePos, CurrentRayTimeLag);
            vec4 Sample_P_cov = mix(lastiP_cov, iP_cov, TimeInterpolant);

            if (isoutgoing)
            { // 吸积盘位置定义在ingoing系，插值坐标需要换到ingoing系
                transformKerrSchild_YSpin(Sample_X, 1.0, Sample_P_cov, 0.5, PhysicalSpinA, PhysicalQ2, true);
            }

            SamplePos = Sample_X.xyz;
            float EmissionTime = SingleMaterialTime(Sample_X.w);

            float PosR = KerrSchildRadius(SamplePos, PhysicalSpinA, 1.0);
            float PosY = SamplePos.y;

            float SamplePlanarRadius = length(SamplePos.xz);
            BHSOThermalState thermalState = BHSOThermalEmpty(0.0);
            float GeometricThin = Thin + max(0.0, (SamplePlanarRadius - 3.0) * Hopper); // 漏斗形状大致轮廓
#if DISK_SHAPE_MODE == 1
            thermalState = DiskThermalAt(PosR);
            if (thermalState.valid > 0.5)
                GeometricThin = DiskPhysicalHalfHeight(thermalState);
#endif
            float InterCloudEffectiveRadius =
                (PosR - InterRadius) / min(OuterRadius - InterRadius, 12.0); // 内层整体自转云轮廓
            float InnerCloudBound =
                max(GeometricThin, Thin * 1.0) * max(0.0, 1.0 - 5.0 * pow(InterCloudEffectiveRadius, 2.0));
            float UnionBound = max(GeometricThin * 1.5, max(0.0, InnerCloudBound)); // 1.5为厚度扰动留余地

            if (abs(PosY) < UnionBound && PosR < OuterRadius && PosR > InterRadius) // 再剔除
            {

                float NoiseLevel = max(0.0, 2.0 - 0.6 * GeometricThin);
                float x = (PosR - InterRadius) / max(1e-6, OuterRadius - InterRadius);
                float a_param = max(1.0, (OuterRadius - InterRadius) / 10.0);
                float EffectiveRadius = (-1.0 + sqrt(max(0.0, 1.0 + 4.0 * a_param * a_param * x - 4.0 * x * a_param))) /
                                        (2.0 * a_param - 2.0);
                if (a_param == 1.0)
                    EffectiveRadius = x;

                float DenAndThiFactor = DISK_SHAPE_MODE == 1 && diskThermalActive
                                            ? 1.0
                                            : Shape(EffectiveRadius, 0.9, 1.5); // 这个曲线在漏斗基础上控制形状曲线
                float ThicknessCap = max(1e-6, GeometricThin * DenAndThiFactor);
                if (abs(PosY) < max(ThicknessCap, InnerCloudBound))
                {
                    KerrGeometry geo_emit;
                    ComputeGeometryScalars(SamplePos, PhysicalSpinA, PhysicalQ2, 1.0, 1.0, false, geo_emit);
                    vec4 Sample_P_up = RaiseIndex(Sample_P_cov, geo_emit);
                    vec3 local_Dir = normalize(Sample_P_up.xyz);
                    float RotPosR_ForThick = PosR + 0.25 / 3.0 * EmissionTime;
                    float PosLogTheta_ForThick =
                        Vec2ToThetaUnit(SamplePlanarRadius, SamplePos.zx,
                                        vec2(cos(-2.0 * log(max(1e-6, PosR))), sin(-2.0 * log(max(1e-6, PosR)))));
                    float ThickNoise =
                        GenerateAccretionDiskNoise(vec3(1.5 * PosLogTheta_ForThick, RotPosR_ForThick, 0.0),
                                                   -0.7 + NoiseLevel, 1.3 + NoiseLevel, 80.0); // 噪声层级是对数增长的
                    float PerturbedThickness =
                        max(1e-6, GeometricThin * DenAndThiFactor *
                                      (0.4 + 0.6 * clamp(GeometricThin - 0.5, 0.0, 2.5) / 2.5 +
                                       (1.0 - (0.4 + 0.6 * clamp(GeometricThin - 0.5, 0.0, 2.5) / 2.5)) *
                                           SoftSaturate(ThickNoise))); // 扰动厚度让薄盘好看

                    if ((abs(PosY) < PerturbedThickness) || (abs(PosY) < InnerCloudBound)) // 再剔除
                    {
                        float AngularVelocity = GetKeplerianAngularVelocity(max(InterRadius, PosR), 1.0, PhysicalSpinA,
                                                                            PhysicalQ2); // 切向始终按照圆轨道角速度
                        // 为防止拧紧，这里的处理方式是沿特定螺线下落，但是这在远处退化为径向下落，所以后文在远处叠加了整体自转密度波悬臂，后续可能学se在远处换成分层自转过渡。下面的螺线使得恒定径向速度下切向始终是当地圆轨道速度

                        float inv_r = 1.0 / max(1e-6, PosR);
                        float inv_r2 = inv_r * inv_r;
                        float V_pot = inv_r - (PhysicalQ2)*inv_r2;

                        float g_tt = -(1.0 - V_pot);
                        float g_tphi = -PhysicalSpinA * V_pot;
                        float g_phiphi =
                            PosR * PosR + PhysicalSpinA * PhysicalSpinA + PhysicalSpinA * PhysicalSpinA * V_pot;
                        float norm_metric =
                            g_tt + 2.0 * AngularVelocity * g_tphi + AngularVelocity * AngularVelocity * g_phiphi;

                        float min_norm = -0.01;
                        float u_t = inversesqrt(max(abs(min_norm), -norm_metric));

                        float P_phi = -SamplePos.x * Sample_P_cov.z + SamplePos.z * Sample_P_cov.x;
                        float E_emit = RestoreDiskEmissionEnergy(SamplePos, Sample_P_cov, iE_obs, AngularVelocity, u_t);
                        vec4 emitterVelocity =
                            vec4(AngularVelocity * (-SamplePos.z), 0.0, AngularVelocity * SamplePos.x, 1.0) * u_t;
#if USE_DISK_RADIAL_KINEMATICS == 1
                        if (diskThermalActive)
                        {
                            emitterVelocity = DiskEmitterVelocity(SamplePos, geo_emit);
                            E_emit = -dot(Sample_P_cov, emitterVelocity);
                        }
#endif
                        VolumeFrequency frequency = RestoreVolumeFrequency(E_emit, observerEnergy);
                        float FreqRatio = frequency.Ratio;

                        float DiskTemperature = pow(DiskTemperatureArgument * pow(1.0 / max(1e-6, PosR), 3.0) *
                                                        max(1.0 - sqrt(InterRadius / max(1e-6, PosR)), 0.000001),
                                                    0.25); // 标准薄盘温度
#if DISK_SHAPE_MODE != 1
                        thermalState = DiskThermalAt(PosR);
#endif
                        DiskTemperature = DiskDisplayTemperature(DiskTemperature, thermalState);
                        float VisionTemperature =
                            DiskTemperature * pow(FreqRatio, RedShiftColorExponent); // 黑体谱蓝移还是黑体谱
                        float BrightWithoutRedshift =
                            0.05 * min(OuterRadius / (1000.0), 1000.0 / OuterRadius) +
                            0.55 / exp(5.0 * EffectiveRadius) *
                                mix(0.2 + 0.8 * abs(local_Dir.y), 1.0,
                                    clamp(GeometricThin - 0.8, 0.2,
                                          1.0)); // 对中等厚度盘亮度的修正，额外的温度衰减，减弱薄盘侧视亮度
                        BrightWithoutRedshift *= pow(
                            DiskTemperature / (thermalState.valid > 0.5 ? DiskBrightnessReference() : PeakTemperature),
                            BlackbodyIntensityExponent);

                        float RotPosR = RotPosR_ForThick;
                        float Density = DenAndThiFactor;
                        vec4 SampleColor = vec4(0.0);
                        float cloudAlpha = 0.0, cloudRadiance = 0.0, opacityNoise = 0.0, illuminationGradient = 0.0;

                        if ((!surfaceMode || sampleSurface) && abs(PosY) < PerturbedThickness)
                        {
                            float illuminationNoise = 0.0;
                            int illuminationSamples = 1;
#if DISK_SELF_ILLUMINATION == 1
                            if (PosR > 12.0 && DISK_ILLUMINATION_GAIN > 0.0 && DISK_ILLUM_SHADOW_CONTRAST != 0.0)
                                illuminationSamples = 2;
#endif
                            for (int illuminationSample = 0; illuminationSample < illuminationSamples;
                                 illuminationSample++)
                            {
                                float noiseOffset = float(illuminationSample) * max(DISK_ILLUM_SHADOW_LENGTH, 1e-5);
                                float noiseRadius = PosR + noiseOffset;
                                float noiseRotRadius = RotPosR + noiseOffset;
                                float noiseLogTheta =
                                    illuminationSample == 0
                                        ? PosLogTheta_ForThick
                                        : Vec2ToThetaUnit(SamplePlanarRadius, SamplePos.zx,
                                                          vec2(cos(-2.0 * log(max(noiseRadius, 1e-6))),
                                                               sin(-2.0 * log(max(noiseRadius, 1e-6)))));
                                float u = sqrt(max(1e-6, noiseRadius));
                                float k_cubed = PhysicalSpinA * 0.70710678;
                                float SpiralTheta;
                                if (abs(k_cubed) < 0.001 * u * u * u)
                                {
                                    float inv_u = 1.0 / u;
                                    float eps3 = k_cubed * pow(inv_u, 3.0);
                                    SpiralTheta = -16.9705627 * inv_u * (1.0 - 0.25 * eps3 + 0.142857 * eps3 * eps3);
                                }
                                else
                                {
                                    float k = sign(k_cubed) * pow(abs(k_cubed), 0.33333333);
                                    float logTerm = (noiseRadius - k * u + k * k) / max(1e-9, pow(u + k, 2.0));
                                    SpiralTheta =
                                        (5.6568542 / k) * (0.5 * log(max(1e-9, logTerm)) +
                                                           1.7320508 * (atan(2.0 * u - k, 1.7320508 * k) - 1.5707963));
                                }
                                float PosTheta = Vec2ToThetaUnit(SamplePlanarRadius, SamplePos.zx,
                                                                 vec2(cos(-SpiralTheta), sin(-SpiralTheta)));
                                float PosLogarithmicTheta = noiseLogTheta;
                                float Levelmut =
                                    0.91 * log(1.0 + (0.06 / 0.91 * max(0.0, min(1000.0, noiseRadius) - 10.0)));
                                float Conmut =
                                    80.0 * log(1.0 + (0.1 * 0.06 * max(0.0, min(1000000.0, noiseRadius) - 10.0)));

                                SampleColor = vec4(GenerateAccretionDiskNoise(
                                    vec3(0.1 * noiseRotRadius, 0.1 * PosY, 0.02 * pow(OuterRadius, 0.7) * PosTheta),
                                    NoiseLevel + 2.0 - Levelmut, NoiseLevel + 4.0 - Levelmut,
                                    80.0 - Conmut)); // 基本的螺线内流云

                                if (PosTheta + kPi < 0.1 * kPi)
                                { // 环向缝合
                                    SampleColor *= (PosTheta + kPi) / (0.1 * kPi);
                                    SampleColor +=
                                        (1.0 - ((PosTheta + kPi) / (0.1 * kPi))) *
                                        vec4(GenerateAccretionDiskNoise(
                                            vec3(0.1 * noiseRotRadius, 0.1 * PosY,
                                                 0.02 * pow(OuterRadius, 0.7) * (PosTheta + 2.0 * kPi)),
                                            NoiseLevel + 2.0 - Levelmut, NoiseLevel + 4.0 - Levelmut, 80.0 - Conmut));
                                }

                                if (noiseRadius > max(0.15379 * OuterRadius, 0.15379 * 64.0))
                                { // 密度波悬臂，整体自转
                                    float TimeShiftedRadiusTerm = noiseRadius * (4.65114e-6) - 0.1 / 3.0 * EmissionTime;
                                    float Spir = (GenerateAccretionDiskNoise(
                                        vec3(0.1 * (TimeShiftedRadiusTerm - 0.08 * OuterRadius * PosLogarithmicTheta),
                                             0.1 * PosY, 0.02 * pow(OuterRadius, 0.7) * PosLogarithmicTheta),
                                        NoiseLevel + 2.0 - Levelmut, NoiseLevel + 3.0 - Levelmut, 80.0 - Conmut));
                                    if (PosLogarithmicTheta + kPi < 0.1 * kPi)
                                    {
                                        Spir *= (PosLogarithmicTheta + kPi) / (0.1 * kPi);
                                        Spir +=
                                            (1.0 - ((PosLogarithmicTheta + kPi) / (0.1 * kPi))) *
                                            (GenerateAccretionDiskNoise(
                                                vec3(0.1 * (TimeShiftedRadiusTerm -
                                                            0.08 * OuterRadius * (PosLogarithmicTheta + 2.0 * kPi)),
                                                     0.1 * PosY,
                                                     0.02 * pow(OuterRadius, 0.7) * (PosLogarithmicTheta + 2.0 * kPi)),
                                                NoiseLevel + 2.0 - Levelmut, NoiseLevel + 3.0 - Levelmut,
                                                80.0 - Conmut));
                                    }
                                    SampleColor *= (mix(
                                        1.0, clamp(0.7 * Spir * 1.5 - 0.5, 0.0, 3.0),
                                        0.5 + 0.5 * max(-1.0, 1.0 - exp(-1.5 * 0.1 *
                                                                        (100.0 * noiseRadius / max(OuterRadius, 64.0) -
                                                                         20.0)))));
                                }

                                if (illuminationSample == 0)
                                    illuminationNoise = SampleColor.a;
                                else
                                    illuminationGradient =
                                        smoothstep(12.0, 30.0, PosR) * (SampleColor.a - illuminationNoise) /
                                        (illuminationNoise * max(DISK_ILLUM_SHADOW_LENGTH, 1e-5) + 1e-4);
                            }
                            SampleColor = vec4(illuminationNoise);
                            opacityNoise = max(SampleColor.a, 0.0) / max(DISK_OPACITY_NOISE_MEAN, 1e-6);
                            float VerticalMixFactor = max(0.0, (1.0 - abs(PosY) / PerturbedThickness)); // 密度向两侧递减
                            Density *= 0.7 * VerticalMixFactor * Density;
                            SampleColor.xyz *= Density * 1.4;
                            SampleColor.a *= (Density) * (Density) / 0.3;

                            float RelHeight = clamp(abs(PosY) / PerturbedThickness, 0.0, 1.0);
                            SampleColor.xyz *= max(
                                0.0, (0.2 + 2.0 * sqrt(max(0.0, RelHeight * RelHeight + 0.001)))); // 中心加深，表面增亮
                        }
                        // 光子环增亮增蓝
                        SampleColor.xyz *=
                            1.0 + clamp(iPhotonRingBoost, 0.0, 10.0) * clamp(0.3 * ThetaInShell - 0.1, 0.0, 1.0);
                        VisionTemperature *= 1.0 + clamp(iPhotonRingColorTempBoost, 0.0, 10.0) *
                                                       clamp(0.3 * ThetaInShell - 0.1, 0.0, 1.0);
                        if ((!surfaceMode || !sampleSurface) && abs(PosY) < InnerCloudBound)
                        {
                            // 内层整体自转云
                            float InnerAngVel =
                                GetKeplerianAngularVelocity(max(3.0, InterRadius), 1.0, PhysicalSpinA, PhysicalQ2);
                            float InnerCloudTimePhase = max(1e-6, InnerAngVel) * EmissionTime;
                            float DustIntensity =
                                max(1.0 - pow(PosY / (max(GeometricThin, Thin) *
                                                      max(1.0 - 5.0 * pow(InterCloudEffectiveRadius, 2.0), 0.0001)),
                                              2.0),
                                    0.0);
                            if (iInnerCloudFadeRs > 0.0)
                                DustIntensity *= smoothstep(0.0, max(iInnerCloudFadeRs, 1e-6), PosR - InterRadius);
                            if (DustIntensity > 0.0)
                            {
                                float DustNoise = InnerCloudNoise(SamplePos.zx, PosR, PosY, InnerCloudTimePhase);
                                float DustVal = DustIntensity * DustNoise;
                                vec4 cloudColor = 0.02 * vec4(vec3(DustVal), 0.2 * DustVal) *
                                                  sqrt(max(0.0, 1.0001 - local_Dir.y * local_Dir.y));
                                SampleColor += cloudColor;
                                cloudAlpha = cloudColor.a;
                                cloudRadiance = cloudColor.r;
                            }
                        }

                        float cloudEmissionShare = cloudRadiance / max(SampleColor.r, 1e-30);
                        float cloudOpacityShare = cloudAlpha / max(SampleColor.a, 1e-30);
                        SampleColor.xyz *= BrightWithoutRedshift;
                        SampleColor.xyz *= min(pow(FreqRatio, RedShiftIntensityExponent), ShiftMax);
                        SampleColor.xyz *=
                            min(1.0, 1.3 * (OuterRadius - PosR) / (OuterRadius - InterRadius)); // 内侧增亮
                        SampleColor.a *= 0.125;

                        // 1. 用局部等效外径计算亮度修正
                        float DilutionOuterRadius =
                            mix(min(OuterRadius, 25.0), OuterRadius,
                                smoothstep(6.0, max(0.05 * OuterRadius, 12.0), PosR)); // posr较小时等效外径为25
                        vec4 BoostFactor = max( // 很薄的盘增亮      漏斗盘减暗
                            mix(vec4(5.0 / (max(Thin, 0.2) + (0.0 + Hopper * 0.5) * DilutionOuterRadius)),
                                vec4(vec3(0.3 + 0.7 * 5.0 / (Thin + (0.0 + Hopper * 0.5) * DilutionOuterRadius)), 1.0),
                                0.0),
                            // 厚盘增亮
                            mix(vec4(100.0 / DilutionOuterRadius),
                                vec4(vec3(0.3 + 0.7 * 100.0 / DilutionOuterRadius), 1.0),
                                exp(-pow(20.0 * PosR / DilutionOuterRadius, 2.0))));
                        SampleColor *= BoostFactor;

                        // 2. 计算内圈增亮参数
                        float InnerBrightenFac = mix(thermalState.valid > 0.5 ? 10.0 : 3.0, 2.0,
                                                     clamp((OuterRadius - 50.0) / 50.0, 0.0, 1.0));
                        float InnerBrightenRatio =
                            1.0 - clamp(6.0 * (PosR - InterRadius) / (OuterRadius - InterRadius), 0.0, 1.0);
                        InnerBrightenRatio *= InnerBrightenRatio;

                        // 3. 分层应用颜色与透明度的微调
                        //                                     顶视增亮                 当 密度低
                        SampleColor.xyz *=
                            mix(1.0, max(1.0, abs(local_Dir.y) / 0.2),
                                clamp(0.3 - 0.6 * (PerturbedThickness / max(1e-6, Density) - 1.0), 0.0, 0.3));
                        // 非常薄盘的亮度补偿
                        SampleColor.xyz *=
                            1.0 + 1.2 * max(0.0, max(0.0, min(1.0, 3.0 - 2.0 * Thin)) * min(0.5, 1.0 - 5.0 * Hopper));

                        SampleColor.xyz *= Brightmut * (1.0 + InnerBrightenFac * InnerBrightenRatio);
                        SampleColor.a *= Darkmut * (1.0 + (1.0 + InnerBrightenFac) * InnerBrightenRatio);

                        ApplyDiskSpectrum(SampleColor, thermalState,
                                          (surfaceMode && !sampleSurface) ? 2.0 : PosY / PerturbedThickness,
                                          PerturbedThickness, VisionTemperature, pow(FreqRatio, RedShiftColorExponent),
                                          false, max(SampleColor.a, 0.0) * cloudOpacityShare,
                                          max(InnerCloudBound - abs(PosY), 0.0), DiskInnerEdgeFade(EffectiveRadius),
                                          opacityNoise, PosR, cloudEmissionShare, FreqRatio, illuminationGradient,
                                          StepSize);

                        if (frequency.OppositeEnergy) // 使用负能判断平行宇宙光子，因此要求盘和喷流在本宇宙严格类时，不然会被误判为平行宇宙，在黑洞模式不显示，最大延拓上反色
                        {
                            float cMax = max(max(SampleColor.r, SampleColor.g), SampleColor.b);
                            float cMin = min(min(SampleColor.r, SampleColor.g), SampleColor.b);
                            SampleColor.rgb = vec3(cMax + cMin) - SampleColor.rgb;
                            if (iWhitehole == 0)
                                SampleColor.rgba = vec4(0.0);
                        }

                        float integratedLength = 1.0;
                        vec4 StepColor = SampleColor * integratedLength;

                        if (VolumePolarizationMode() != 0)
                        { // 计算偏振
                            float chi = -0.7;
                            float cosChi = cos(chi);
                            float sinChi = sin(chi);

                            vec4 B_tor = vec4(-SamplePos.z, 0.0, SamplePos.x, 0.0);
                            vec4 B_rad = vec4(SamplePos.x, SamplePos.y, SamplePos.z, 0.0);
                            vec4 B_up = normalize(B_tor) * cosChi + normalize(B_rad) * sinChi;
                            B_up.w = 0.0;

                            vec4 u_up_fluid = emitterVelocity;

                            vec4 p_up = Sample_P_up;

                            vec4 f_down;
                            f_down.x = det3(u_up_fluid.yzw, p_up.yzw, B_up.yzw);
                            f_down.y = -det3(u_up_fluid.xzw, p_up.xzw, B_up.xzw);
                            f_down.z = det3(u_up_fluid.xyw, p_up.xyw, B_up.xyw);
                            f_down.w = -det3(u_up_fluid.xyz, p_up.xyz, B_up.xyz);

                            float f_norm = sqrt(max(1e-12, abs(dot(RaiseIndex(f_down, geo_emit), f_down))));
                            f_down /= f_norm;

                            vec4 Emit_X = vec4(SamplePos, EmissionTime);
                            vec2 WP_emit =
                                GetWalkerPenrose(Emit_X, Sample_P_cov, f_down, PhysicalSpinA, PhysicalQ2, PosR);

                            vec2 ScreenAmps = SolvePolarization(WP_emit, WP_CamX, WP_CamY);

                            float weight = (SampleColor.r + SampleColor.g + SampleColor.b) * integratedLength *
                                           pow(MaterialTransmission, 1.0);
                            StokesQU.x += kThermalRadianceScale * (ScreenAmps.x * ScreenAmps.x - ScreenAmps.y * ScreenAmps.y) * weight;
                            StokesQU.y += kThermalRadianceScale * (2.0 * ScreenAmps.x * ScreenAmps.y) * weight;
                        }

                        CurrentResult.rgb += kThermalRadianceScale * MaterialReddenedEmission(
                            StepColor.rgb, MaterialTransmission, Reddening, Saturation);
                        ApplyMaterialOpacity(CurrentResult, StepColor.a);
                    }
                }
            }
        }
    }
    return CurrentResult;
}

float JetMaterialStep(vec3 p, float viewFactor, float adaptiveMinStep, float stepMultiplier)
{
    float y = abs(p.y);
    float jetLen = max(1e-5, JET_LENGTH_RS);
    float tJet = clamp(y / jetLen, 0.0, 1.0);
    float localJetRad = mix(JET_START_RADIUS_RS, JET_END_RADIUS_RS, tJet);

    float yRg = y;
#if ENABLE_GIANT_JETS
    float mode = BHSOGiantJetBlend(), beam = 0.0;
    if (mode > 0.0)
    {
        beam = BHSOGiantJetBeam(yRg);
        localJetRad = mix(localJetRad, beam, mode);
    }
#endif
    float distortionEnvelope = max(0.0, JET_DISTORTION) * localJetRad * JetLinearStep(1.7, 5.0, yRg) * 0.5;
    float shellThickness = max(1e-5, JET_SHELL_THICKNESS * localJetRad + distortionEnvelope);

    float sideResolvedStep = max(0.05, 0.75 * shellThickness);

    // 越远离盘面，越允许增大步长
    float depthFactor = 1.0 + 3.0 * tJet;

    // 越接近沿喷流轴向观察，允许越大步长
    float axialFactor = mix(1.0, 4.0, smoothstep(0.0, 1.0, viewFactor));

    float sideStep = sideResolvedStep;
    float axialStep = max(adaptiveMinStep, sideResolvedStep) * depthFactor * axialFactor;

    float localJetStep = mix(sideStep, axialStep, smoothstep(0.0, 1.0, viewFactor));

    float maxJetStep = mix(0.75, 2.0, smoothstep(0.0, 1.0, viewFactor));

#if ENABLE_GIANT_JETS
    // 在巨大喷流模式下，由当前发光壳层的横向尺度来限步
    if (mode <= 0.0)
        return stepMultiplier * min(maxJetStep, localJetStep);
    float oldStep = min(maxJetStep, localJetStep);
    if (yRg <= 4.0)
        return stepMultiplier * oldStep;
    float width = yRg < BHSOGiantJetStart() ? beam : BHSOGiantJetWidth(yRg);
    float detail = 0.12 * width * clamp(GIANT_JET_EDGE_SOFTNESS, 0.5, 1.5) * max(GIANT_JET_STEP_SCALE, 0.1);
    float columnStep = max(oldStep, 0.18 * beam * max(GIANT_JET_STEP_SCALE, 0.1));
    float target =
        mix(columnStep, max(0.05, detail), smoothstep(0.65 * BHSOGiantJetStart(), 1.3 * BHSOGiantJetStart(), yRg));
    return stepMultiplier * mix(oldStep, target, mode * BHSOGiantRootBlend(yRg));
#else
    return stepMultiplier * min(maxJetStep, localJetStep);
#endif
}

// SE喷流照明：局部密度乘盘光源，距离衰减为1/(100+r²)。
// 引擎温度和密度补偿由当前盘的亮度归一接口替代。
vec3 JetIllumination(float radius, float sigma, float frequency)
{
#if JET_SELF_ILLUMINATION == 1
    if (iInterRadiusRs >= iOuterRadiusRs || iBrightmut <= 0.0 || (iThinRs <= 0.0 && iHopper <= 0.0))
        return vec3(0.0);
    float scale = max(36.0 * pow(iOuterRadiusRs / 50.0, 2.0), 1e-6);
    float inner =
        clamp((radius - 1.0) / min(7.5, scale), 0.0, 1.0) * clamp((radius - 1.0) / min(4.0, scale), 0.0, 1.0);
    float temperature = min(100000.0, DiskBrightnessReference() * DISK_ILLUM_TEMP_FACTOR);
    float calibration = pow(temperature / 6500.0, 3.0) * clamp((temperature - 473.0) / 1527.0, 0.0, 1.0);
    float shift = pow(min(max(frequency, 0.0), DISK_ILLUM_SHIFT_MAX), iRedShiftIntensityExponent);
    float light = 4.0 * iBrightmut * max(DISK_ILLUMINATION_GAIN, 0.0) * pow(10.0, JET_ILLUMINATION_LOG_GAIN) *
                  inner * shift * sigma * calibration / (100.0 + radius * radius);
    return diskIlluminationHue * light;
#else
    return vec3(0.0);
#endif
}

// 返回密度形状；颜色和消光使用各自的SE轴向衰减。坐标为Rs。
float JetDensityProfile(vec3 pos, float time, float r, out float jetRad, out float sdJetResult,
                        out float rootBlend)
{
    vec3 pos_jet = -sign(pos.y) * pos;
    float jetHeight = JET_LENGTH_RS;
    jetRad = JetRadius(abs(pos.y));
    rootBlend = 0.0;
    sdJetResult = 0.0;
    if (r >= JET_LENGTH_RS)
        return 0.0;
    if (length(pos.xz) > BHSOJetEnvelopeFactor(abs(pos.y)) * jetRad)
        return 0.0;
#if ENABLE_GIANT_JETS
    rootBlend = BHSOGiantJetBlend() * BHSOGiantRootBlend(abs(pos_jet.y));
    float rootNoise = BHSOGiantJetBlend() > 0.0 ? BHSOGiantRootNoise(abs(pos_jet.y)) : 0.0;
    float sdJet = 0.0, commonDensity = 0.0;
    if (rootBlend < 1.0 || (JET_DISTORTION > 0.0 && rootNoise > 0.0))
    {
        float speed_distribution = log(r * 0.85) * 0.075;
        vec3 noiseJet = pos_jet;
        float mappedRadius = jetRad;
        if (BHSOGiantJetBlend() > 0.0)
        {
            mappedRadius = mix(jetRad, BHSOGiantJetBeam(abs(pos_jet.y)), BHSOGiantJetBlend());
            // 将收拢后的截面映回噪声坐标，保持原三层Fbm在截面上的细节数量。
            noiseJet.xz *= jetRad / max(mappedRadius, 1e-5);
        }
        noiseJet.xz = noiseJet.xz * JetRotate(0.15 * kPi / speed_distribution + time * 2480.0);
        float invY = 1.0 / (abs(pos_jet.y) + 0.1);
        vec3 noise_pos = 0.1 * noiseJet * vec3(10.0 * invY, 2.0, 10.0 * invY) + vec3(0.0, time * 1024.0, 0.0);
        float noiseEnvelope = clamp(exp(pos_jet.y * 0.025), 0.0, 0.5);
        float distort = JetFbm(noise_pos) * noiseEnvelope;
        float displacement = JET_DISTORTION * jetRad * JetLinearStep(1.7, 5.0, abs(pos_jet.y)) * abs(distort);
        sdJet = JetCappedCylinder(noiseJet, jetRad, jetHeight) - displacement;
        float jets = (1.0 - smoothstep(0.0, JET_SHELL_THICKNESS * jetRad, abs(sdJet))) * invY;
        jets *= JetLinearStep(JET_LENGTH_RS, 0.0, abs(pos.y));
        commonDensity = pow(r, -0.75) * jets;
        if (BHSOGiantJetBlend() > 0.0)
        {
            float columnRadius;
            vec3 columnPos = BHSOGiantColumnShape(pos, time, columnRadius);
            float rho = mix(length(pos_jet.xz), length(columnPos.xz), rootBlend);
            // 以三层Fbm的幅度中点为零位；去掉平均外推量，保留起伏，避免整体半径随噪声淡出而回缩。
            float fluctuation = (abs(distort) - 1.1438 * noiseEnvelope) * max(JET_DISTORTION, 0.0) *
                                JetLinearStep(1.7, 5.0, abs(pos_jet.y));
            fluctuation /= 1.0 + abs(fluctuation) / 0.45;
            float mappedDisplacement = mix(displacement * mappedRadius / max(jetRad, 1e-5) * (1.0 - rootBlend),
                                           mappedRadius * fluctuation * rootNoise, BHSOGiantJetBlend());
            float outer = mix((1.0 + max(JET_SHELL_THICKNESS, 0.0)) * jetRad, columnRadius, BHSOGiantJetBlend());
            outer += mappedDisplacement;
            float core = mix(jetRad, BHSOGiantColumnCore(columnRadius), BHSOGiantJetBlend());
            core += mappedDisplacement;
            float halfWidth = max(outer - core, 1e-5);
            sdJet = (rho - core) * (1.0 - rootBlend);
            float shape = (1.0 - smoothstep(core, outer, rho)) *
                          mix(smoothstep(core - halfWidth, core, rho), 1.0, rootBlend);
            float normalization = mix(pow(r, -0.75) * invY * JetLinearStep(JET_LENGTH_RS, 0.0, abs(pos.y)),
                                      1.7 * (BHSOGiantJetCone(12.0) * pow(12.0, -0.75) / 12.1) /
                                          max(columnRadius + BHSOGiantColumnCore(columnRadius), 1e-5),
                                      rootBlend);
            float rootTexture = max(0.1, 1.0 + 1.5 * fluctuation * BHSOGiantJetBlend() * rootNoise * rootBlend);
            commonDensity = shape * normalization * rootTexture;
            jetRad = mix(mappedRadius, columnRadius, rootBlend);
        }
        if (BHSOGiantJetBlend() >= 1.0)
            commonDensity *= BHSOGiantJetTerminal(pos_jet);
    }
    else
    {
        commonDensity = BHSOGiantJetField(pos, time, jetRad, sdJet);
    }
    commonDensity *= JetLinearStep(0.5, 1.0, abs(pos_jet.y)) * JetLinearStep(1.2, 1.5, r);
#else
    // [Common] 形状计算
    float speed_distribution = log(r * 0.85) * 0.075;
    pos_jet.xz = pos_jet.xz * JetRotate(0.15 * kPi * (1.0 / speed_distribution) + time * 2480.0);

    float invY = 1.0 / (abs(pos_jet.y) + 0.1);
    vec3 noise_pos = 0.1 * pos_jet * vec3(10.0 * invY, 2.0, 10.0 * invY) + vec3(0.0, time * 1024.0, 0.0);

    float distort = JetFbm(noise_pos) * clamp(exp(pos_jet.y * 0.025), 0.0, 0.5);

    float sdJet = JetCappedCylinder(pos_jet, jetRad, jetHeight) -
                  JET_DISTORTION * jetRad * JetLinearStep(1.7, 5.0, abs(pos_jet.y)) * abs(distort);

    float jets = (1.0 - smoothstep(0.0, JET_SHELL_THICKNESS * jetRad, abs(sdJet))) * invY;
    jets *= JetLinearStep(JET_LENGTH_RS, 0.0, abs(pos.y));

    float commonDensity =
        JetLinearStep(0.5, 1.0, abs(pos_jet.y)) * JetLinearStep(1.2, 1.5, r) * pow(r, -0.75) * jets;
#endif

    sdJetResult = sdJet;
    return max(commonDensity, 0.0);
}

vec4 JetColor(vec4 BaseColor, vec4 RayPos, vec4 LastRayPos, vec4 P, vec4 LastP, float E, float inner, float outer,
              float intensityExponent, float brightness, float reddening, float saturation, float rate,
              float shiftMax, float a, float q2, bool outgoing, inout float phase)
{
    float observerEnergy = MaterialObserverEnergy();
    vec4 result = BaseColor;
    vec3 delta = RayPos.xyz - LastRayPos.xyz;
    float closest = clamp(-dot(LastRayPos.xz, delta.xz) / max(dot(delta.xz, delta.xz), 1e-20), 0.0, 1.0);
    float envelope = JetEnvelopeRadius();
    if (length(LastRayPos.xz + closest * delta.xz) > envelope)
        return result;
    if (min(LastRayPos.y, RayPos.y) > JET_LENGTH_RS || max(LastRayPos.y, RayPos.y) < -JET_LENGTH_RS)
        return result;
    KerrGeometry mid;
    ComputeGeometryScalars(0.5 * (RayPos.xyz + LastRayPos.xyz), a, q2, 1.0, 1.0, outgoing, mid);
    float ld = dot(mid.l_down.xyz, delta);
    float lengthProper = sqrt(max(1e-20, dot(delta, delta) + mid.f * ld * ld));
    float traveled = 0.0;
    for (int sampleIndex = 0; sampleIndex < 4096 && traveled < lengthProper && !MaterialIsOpaque(); sampleIndex++)
    {
        vec3 position = mix(LastRayPos.xyz, RayPos.xyz, traveled / lengthProper);
        float viewFactor = abs(delta.y) / max(length(delta), 1e-20);
        float ds =
            min(VolumeSamplingStep(length(position), outer), JetMaterialStep(position, viewFactor, 0.05, 1.0));
        float next = traveled + phase * ds;
        if (next >= lengthProper)
        {
            phase = max(0.0, phase - (lengthProper - traveled) / ds);
            break;
        }
        traveled = next;
        phase = 1.0;
        float u = traveled / lengthProper;
        vec4 X = mix(LastRayPos, RayPos, u), momentum = mix(LastP, P, u);
        if (outgoing)
            transformKerrSchild_YSpin(X, 1.0, momentum, 0.5, a, q2, true);
        float height = abs(X.y);
        if (height >= JET_LENGTH_RS)
            continue;
        float r = KerrSchildRadius(X.xyz, a, 1.0);
        float launch = max(1.5, 0.5 + sqrt(max(0.0, 0.25 - a * a - q2)));
        if (r <= launch || height <= 0.5)
            continue;
        // 暂按用户约定直接使用Rs/c，保留沿光路的迟滞时间。
        float time = SingleMaterialTime(X.w);
        float radius, shell, rootBlend;
        float profile = JetDensityProfile(X.xyz, time, r, radius, shell, rootBlend);
        if (profile <= 0.0)
            continue;
        float overlap = 1.0;
        if (iInterRadiusRs < iOuterRadiusRs && (iThinRs > 0.0 || iHopper > 0.0) &&
            (iBrightmut > 0.0 || iDarkmut > 0.0) && r >= iInterRadiusRs && r <= iOuterRadiusRs)
        {
            float diskHeight =
                DiskSurfaceHalfHeight(X, a, q2, false, iThinRs, iHopper, iInterRadiusRs, iOuterRadiusRs);
            overlap = smoothstep(0.0, max(0.02, 0.35 * diskHeight), height - diskHeight);
            if (overlap <= 0.0)
                continue;
        }
        float radialRatio = (r - launch) / (2.0 * launch);
        float radialRamp = clamp(radialRatio, 0.0, 1.0);
        float axialFraction = height / JET_LENGTH_RS;
        profile *= overlap * radialRamp * radialRamp * mix(exp(-4.0 * axialFraction), 1.0, rootBlend);
        float width = max(JET_SHELL_THICKNESS * radius, 1e-6);
        KerrGeometry geo;
        ComputeGeometryScalars(X.xyz, a, q2, 1.0, 1.0, false, geo);
        float emitted = -BHSOJetContraction(X.xyz, momentum, JET_SPEED, geo);
        VolumeFrequency frequency = RestoreVolumeFrequency(emitted, observerEnergy);
        float shift = frequency.Ratio;
        float speed = clamp(abs(JET_SPEED), 0.0, 0.999), gamma = inversesqrt(1.0 - speed * speed);
        float gasTemperature = max(300.0, JET_ELECTRON_HEATING_FRACTION * (gamma - 1.0) * 3.6294e12 *
                                              pow(min(1.0, JET_START_RADIUS_RS / radius), 2.0 / 3.0));
        float temperature = JET_PHYSICAL_TEMPERATURE == 1 ? gasTemperature : JET_ART_TEMPERATURE;
        float sigma = max(JET_OPACITY, 0.0) * profile * JetDisplayStrength();
        float x = 26159.57959 / gasTemperature;
        float rsMetres = max(2953.339382 * abs(iBlackHoleMassSol), 1e-20);
        float c = min(1e15, (81487704.164 * 0.85 / (0.03370562595 * 0.03370562595)) * sigma / rsMetres *
                                inversesqrt(gasTemperature) * (x / (1.0 + x)));
        float absorptionFraction = 2.0 * c / (1.0 + 2.0 * c + sqrt(1.0 + 4.0 * c));
        float depth = sigma * max(width - abs(shell), 0.0);
        float weight = BHSOThermalWeight(depth * vec2(1.0 - absorptionFraction, absorptionFraction));
        vec3 hue = JetSpectrum(temperature * pow(shift, JET_COLOR_SHIFT_EXPONENT), weight);
        // SE给出源函数S；当前积分器接收j=σS。BZ已进入σ，不在S中重复施加。
        float source =
            JET_SOURCE_REFERENCE * max(brightness, 0.0) *
            min(pow(shift, max(1.0, min(intensityExponent, 1.0 + (intensityExponent - 1.0) * radialRatio))),
                shiftMax) *
            overlap * radialRamp * mix(exp(-3.0 * axialFraction), 1.0, rootBlend);
        source *= clamp((temperature * pow(shift, JET_COLOR_SHIFT_EXPONENT) - 473.0) / 1527.0, 0.0, 1.0);
        vec3 color = hue * (sigma * source) + JetIllumination(r, sigma, shift);
        if (frequency.OppositeEnergy)
        {
            if (iWhitehole == 0)
                continue;
            float hi = max(color.r, max(color.g, color.b)), lo = min(color.r, min(color.g, color.b));
            color = vec3(hi + lo) - color;
        }
        float sum = color.r + color.g + color.b;
        if (sum > 1e-20)
            color *= pow(max(3.0 * color / sum, vec3(0.0)), vec3(saturation));
        float trans = max(MaterialTransmission, 0.0);
        vec3 attenuation = pow(vec3(trans), vec3(1.0, 1.0 + 2.0 * reddening, 1.0 + 5.0 * reddening));
        float tau = sigma * ds;
        float integral = tau < 1e-3 ? ds * (1.0 - 0.5 * tau + tau * tau / 6.0)
                                    : (1.0 - exp(-min(tau, 80.0))) / max(sigma, 1e-30);
        result.rgb += kThermalRadianceScale * color * integral * attenuation;
        MaterialTransmission *= exp(-min(tau, 80.0));
        result.a = 1.0 - MaterialTransmission;
    }
    return result;
}



#endif

#define HAZE_STRENGTH 0.2 // 折射强度
#define HAZE_SCALE 5.2 // 噪声频率
#define HAZE_DENSITY_THRESHOLD 0.1 // 密度阈值
#define HAZE_LAYER_THICKNESS 0.8 // 厚度范围倍数
#define HAZE_RADIAL_EXPAND 0.8 // 径向范围倍数
#define HAZE_ROT_SPEED 0.2 // 盘热气旋转速度系数 (相对于开普勒速度)
#define HAZE_FLOW_SPEED 0.15 // 喷流速度系数
#define HAZE_PROBE_STEPS 10 // 试探步数
#define HAZE_STEP_SIZE 0.05 // 每步长度 (Rg)
#define HAZE_DEBUG_MASK 0 // 1 = 显示热气遮罩 Debug
#define HAZE_DEBUG_VECTOR 0 // 1 = 显示力场向量 Debug
#define HAZE_DISK_DENSITY_REF (iBrightmut * 30.0)
#define HAZE_JET_DENSITY_REF (iJetBrightmut * 1.0)

#if NPGS_BH_LEGACY_MATERIALS

float HazeNoise01(vec3 p) {
    return PerlinNoise(p) * 0.5 + 0.5;
}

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

bool IsInHazeBoundingVolume(vec3 pos, float probeDist, float OuterRadius) {
    float maxR = OuterRadius * 1.2;
    float maxY = maxR; 
    float r = length(pos);
    if (r > maxR + probeDist) return false;
    return true;
}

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

#else

float HazeNoise01(vec3 p)
{
    return PerlinNoise(p) * 0.5 + 0.5;
}

float GetBaseNoise(vec3 p)
{
    float baseScale = HAZE_SCALE * 0.4;
    vec3 pos = p * baseScale;
    const mat3 rotNoise = mat3(0.80, 0.60, 0.00, -0.48, 0.64, 0.60, -0.36, 0.48, -0.80);
    pos = rotNoise * pos;

    float n1 = HazeNoise01(pos);
    float n2 = HazeNoise01(pos * 3.0 + vec3(13.5, -2.4, 4.1));

    return n1 * 0.6 + n2 * 0.4;
}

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

float GetJetHazeMask(vec3 position, float inner, float outer)
{
    if (KerrSchildRadius(position, 0.5 * iSpin, 1.0) >= max(outer, 0.0))
        return 0.0;
    float y = abs(position.y),
          radius = JetRadius(y) * BHSOJetEnvelopeFactor(y);
    return (1.0 - smoothstep(0.8 * radius, 1.2 * radius, length(position.xz))) *
           (1.0 - smoothstep(0.75 * JET_LENGTH_RS, JET_LENGTH_RS, y)) *
           smoothstep(0.0, max(JET_START_RADIUS_RS, 0.1), y);
}

bool IsInHazeBoundingVolume(vec3 pos, float probeDist, float OuterRadius)
{
    float maxR = max(OuterRadius * 1.2, JetIsVisible() ? length(vec2(JET_LENGTH_RS, JetEnvelopeRadius())) : 0.0);
    float maxY = maxR;
    float r = length(pos);
    if (r > maxR + probeDist)
        return false;
    return true;
}

vec3 GetHazeForce(vec3 pos_Rg, float time, float PhysicalSpinA, float PhysicalQ2, float InterRadius, float OuterRadius,
                  float Thin, float Hopper, float AccretionRate)
{
    // 吸积盘热浪强度计算
    float dDens = HAZE_DISK_DENSITY_REF;
    float dLimitAbs = 20.0;
    float dFactorAbs = clamp((log(dDens / dLimitAbs)) / 2.302585, 0.0, 1.0);
    // 喷流密度仅作参考
    float jDensRef = HAZE_JET_DENSITY_REF;
    float dFactorRel = 1.0;
    if (jDensRef > 1e-20)
        dFactorRel = clamp((log(dDens / jDensRef)) / 2.302585, 0.0, 1.0);
    float diskHazeStrength = dFactorAbs * dFactorRel;

    // 喷流热浪强度计算
    float jetHazeStrength = JetIsVisible() ? clamp(JetDisplayStrength() * iJetBrightmut, 0.0, 1.0) : 0.0;

    if (diskHazeStrength <= 0.001 && jetHazeStrength <= 0.001)
        return vec3(0.0);

    vec3 totalForce = vec3(0.0);
    float eps = 0.1;

    // 循环周期计算
    float rotSpeedBase = 100.0 * HAZE_ROT_SPEED;
    float jetSpeedBase = 50.0 * HAZE_FLOW_SPEED;

    // 计算内边缘角速度
    float ReferenceOmega = GetKeplerianAngularVelocity(6.0, 1.0, PhysicalSpinA, PhysicalQ2);

    // 内圈每旋转一定圈数，噪声完成一次淡入淡出循环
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

    // 吸积盘热浪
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
                float c1 = cos(angle1);
                float s1 = sin(angle1);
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
                float c2 = cos(angle2);
                float s2 = sin(angle2);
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

    // 喷流热浪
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

            float cloud =
                max(0.0, valCombined - 0.3 -
                             0.7 * HAZE_DENSITY_THRESHOLD); // 喷流的heat haze相比吸积盘需要更多空隙，不然看着怪
            cloud /= clamp((1.0 - 0.3 - 0.7 * HAZE_DENSITY_THRESHOLD), 0.0, 1.0);
            cloud = pow(cloud, 1.5);

            totalForce += gradCombined * maskJet * cloud * jetHazeStrength;
        }
    }

    return totalForce;
}

#endif

// 热扰动沿相机前方的短线段取样。调试密度使用旧版的 100 Rs 视线。
float HazeColumn(vec3 position, vec3 direction, float time, float a, float q2)
{
    float speed = 100.0 * HAZE_ROT_SPEED;
    float omega = GetKeplerianAngularVelocity(6.0, 1.0, a, q2);
    float flow = time * max(abs(omega * speed) / (2.0 * kPi * 5.14), 0.1);
    vec2 phase = fract(flow + vec2(0.0, 0.5)) - 0.5;
    vec2 weights = 1.0 - 2.0 * abs(phase);
    weights *= step(vec2(0.05), weights);
    weights /= weights.x + weights.y;
    float column = 0.0;
    for (int i = 0; i < 100; ++i)
    {
        float disk = GetDiskHazeMask(position, iInterRadiusRs, iOuterRadiusRs, iThinRs, iHopper);
        float jet = GetJetHazeMask(position, iInterRadiusRs, iOuterRadiusRs);
        vec2 noise = vec2(0.0);
        for (int j = 0; j < 2; ++j)
        {
            if (weights[j] == 0.0) continue;
            if (disk > 0.001)
            {
                float angle = GetKeplerianAngularVelocity(length(position.xz), 1.0, a, q2) * speed * phase[j];
                vec3 p = position;
                p.xz = mat2(cos(angle), sin(angle), -sin(angle), cos(angle)) * p.xz;
                p.y += phase[j];
                noise.x += weights[j] * GetBaseNoise(p);
            }
            if (jet > 0.001)
            {
                vec3 p = position;
                p.y -= sign(p.y) * 45.0 * HAZE_FLOW_SPEED * phase[j];
                noise.y += weights[j] * GetBaseNoise(p);
            }
        }
        column += dot(vec2(disk, jet), max(noise - HAZE_DENSITY_THRESHOLD, vec2(0.0)));
        position += direction;
    }
    return min(1.0, 0.1 * column);
}

vec3 SingleHazeDeflection(vec3 position, vec3 direction, float time, float a, float q2,
                          float strength, bool debug, out vec3 diagnostic)
{
    time = mod(time, 1000.0);
    diagnostic = debug ? vec3(0.1 * HazeColumn(position, direction, time, a, q2)) : vec3(0.0);
    if (!IsInHazeBoundingVolume(position, float(HAZE_PROBE_STEPS) * HAZE_STEP_SIZE, iOuterRadiusRs))
        return vec3(0.0);

    vec3 force = vec3(0.0);
    float total = 0.0;
    for (int i = 1; i <= HAZE_PROBE_STEPS; ++i)
    {
        float t = float(i) / float(HAZE_PROBE_STEPS);
        float weight = min(min(3.0 * t, 1.0), 3.05 - 3.0 * t);
        vec3 p = position + direction * (float(i) * HAZE_STEP_SIZE);
        force += weight * GetHazeForce(p, time, a, q2, iInterRadiusRs, iOuterRadiusRs, iThinRs,
                                      iHopper, iAccretionRate);
        total += weight;
    }
    force /= total;
    if (debug && length(force) > 1e-4)
        diagnostic += 0.05 * (normalize(force) + 1.0) * (0.5 + 10.0 * length(force));
    if (dot(force, force) <= 1e-10) return vec3(0.0);
    return (force - dot(force, direction) * direction) * (2.5 * strength);
}

vec4 ImageDiskColor(vec4 BaseColor, vec4 RayPos, vec4 LastRayPos, vec4 P_cov, vec4 LastP_cov, float PhysicalSpinA,
                    float PhysicalQ2, bool isoutgoing, float EndStepSign, float dlambda, float InterRadius,
                    float OuterRadius, float RedShiftColorExponent, float RedShiftIntensityExponent)
{
    vec4 CurrentResult = BaseColor;
    // 如果不透明度已满，直接返回
    if (MaterialIsOpaque())
        return CurrentResult;

    // 仅当光线穿过赤道面 (y=0) 时触发运算
    if (LastRayPos.y * RayPos.y >= 0.0)
        return CurrentResult;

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
    if (abs(denom) > 1e-9)
    {
        t_cross = LastRayPos.y / denom; // 线性初猜

        // 牛顿迭代求精确零点
        for (int iter = 0; iter < 3; iter++)
        {
            float t2 = t_cross * t_cross;
            float t3 = t2 * t_cross;

            float h00 = 2.0 * t3 - 3.0 * t2 + 1.0;
            float h10 = t3 - 2.0 * t2 + t_cross;
            float h01 = -2.0 * t3 + 3.0 * t2;
            float h11 = t3 - t2;
            float yt = h00 * LastRayPos.y + h10 * T0.y + h01 * RayPos.y + h11 * T1.y;

            float dh00 = 6.0 * t2 - 6.0 * t_cross;
            float dh10 = 3.0 * t2 - 4.0 * t_cross + 1.0;
            float dh01 = -6.0 * t2 + 6.0 * t_cross;
            float dh11 = 3.0 * t2 - 2.0 * t_cross;
            float dyt = dh00 * LastRayPos.y + dh10 * T0.y + dh01 * RayPos.y + dh11 * T1.y;

            t_cross -= yt / (dyt + 1e-12);
        }
        t_cross = clamp(t_cross, 0.0, 1.0);

        // 依据精确 t 计算交点四维坐标
        float t2 = t_cross * t_cross;
        float t3 = t2 * t_cross;
        vec4 H = vec4(2.0 * t3 - 3.0 * t2 + 1.0, t3 - 2.0 * t2 + t_cross, -2.0 * t3 + 3.0 * t2, t3 - t2);
        DiskHitX = H.x * LastRayPos + H.y * T0 + H.z * RayPos + H.w * T1;
        DiskHitPos = DiskHitX.xyz;

        if (length(DiskHitPos.xz) < abs(PhysicalSpinA))
        {
            StartStepSign = -EndStepSign;
        }
    }
    else
    {
        return CurrentResult;
    }

    // --- 将坐标映射回统一的 Ingoing 参考系 ---
    // --- 将坐标映射回统一的 Ingoing 参考系 ---
    float HitTime_disk = DiskHitX.w;
    vec3 PatternPosDisk = DiskHitPos;
    if (isoutgoing)
    {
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
    if (r_xz < InterRadius)
        return CurrentResult;

    // 【新增：计算旋转角并对坐标进行矩阵旋转】
    float EmissionTime = SingleMaterialTime(HitTime_disk);  // 提取光线命中该位置时的物理世界时间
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
    if (abs(RotatedXZ.x) > HalfWidth || abs(RotatedXZ.y) > HalfWidth)
        return CurrentResult;

    // 映射到 [0, 1] 的 UV 坐标 (改用旋转后的 RotatedXZ)
    float U = (RotatedXZ.x + HalfWidth) / ImageWidth;
    float V = (RotatedXZ.y + HalfWidth) / ImageWidth;

    // 使用 textureLod 避免由于控制流分支导致计算 mipmap 梯度报错
    vec4 TexColor = textureLod(iImageTexture, vec2(U, V), 0.0);
    TexColor.xyz *= iBrightmut;
    TexColor.a *= iDarkmut;
    if (TexColor.a < 0.01)
        return CurrentResult; // 纯透明部分跳过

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
    float Shift = abs(MaterialObserverEnergy()) / max(1e-6, abs(E_emit));

    // --- 非黑体天空盒风格频移逻辑 ---
    float EffectiveColorShift = pow(Shift, RedShiftColorExponent);

    vec3 Scolor = BackgroundShift(TexColor.rgb, EffectiveColorShift);

    // 亮度频移乘数
    Scolor *= pow(Shift, RedShiftIntensityExponent);

    if (E_emit * MaterialObserverEnergy() < 0.0)
    {
        float cMax = max(max(Scolor.r, Scolor.g), Scolor.b);
        float cMin = min(min(Scolor.r, Scolor.g), Scolor.b);
        Scolor.rgb = vec3(cMax + cMin) - Scolor.rgb;
        if (iWhitehole == 0)
        {
            Scolor.rgb = vec3(0.0);
            TexColor.a = 0.0;
        }
    }

    // 混合到当前累计颜色
    CurrentResult.rgb += kThermalRadianceScale * Scolor * TexColor.a * (MaterialTransmission);
    ApplyMaterialOpacity(CurrentResult, TexColor.a);

    return CurrentResult;
}

float Fbm_Standalone(vec3 x)
{
    vec2 sum = vec2(0.0);
    float ampl = 1.0;
    for (int i = 0; i < 3; ++i)
    {
        sum += ampl * PerlinNoise(x);
        // 原版的域扭曲(Domain Warping)逻辑，增加流体感
        x += 1.4 * sum.xyx * vec3(0.7, 0.6, 1.3);
        ampl *= 0.74;
        x *= vec3(4.0, 4.0, 4.0);
    }
    return sum.x;
}

vec4 DensestarColor(vec4 BaseColor, vec4 HitX, vec4 HitP_cov, float PhysicalSpinA,
    float PhysicalQ2, bool isoutgoing, float HitPointSign)
{
    vec4 CurrentResult = BaseColor;
    vec3 HitPos = HitX.xyz;
    float HitTime = HitX.w;
    float TargetSignedR = iDensestarsurfaceR;
    // 映射参考系以提取局部坐标
    vec3 PatternPos = HitPos;
    float PatternTime = HitTime;
    if (isoutgoing)
    {
        vec4 tempX = vec4(HitPos, HitTime);
        vec4 dummyP = vec4(0.0);
        transformKerrSchild_YSpin(tempX, HitPointSign, dummyP, 0.5, PhysicalSpinA, PhysicalQ2, true);
        PatternPos = tempX.xyz;
        PatternTime = tempX.w;
    }

    // --- 【核心修改：刚体角速度与四维速度】 ---
    float R2 = TargetSignedR * TargetSignedR;
    float a2 = PhysicalSpinA * PhysicalSpinA;
    float Omega_star = PhysicalSpinA / (R2 + a2);

    float EmissionTime = SingleMaterialTime(PatternTime);

    float tempMod = DenseStarTemperatureFactor(PatternPos, EmissionTime,
        Omega_star * EmissionTime, iNoiseLut);
    vec3 pos_tex = DenseStarTexturePosition(PatternPos, Omega_star * EmissionTime);

    // 7. 映射到发光体的物理静止系温度 (基准温度乘以调制系数)
    // 你可以把 6000.0 替换为你的恒星基础温度变量（如果外部有传如 iDensestarTemp 等）
#ifdef NPGS_DENSE_SURFACE_TEMPERATURE
    float BaseTemp_Kelvin = NPGS_DENSE_SURFACE_TEMPERATURE * tempMod;
#else
    float BaseTemp_Kelvin = 6000.0 * tempMod;
#endif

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
    float g = abs(MaterialObserverEnergy()) / max(1e-9, abs(E_emit_raw));

    vec3 SurfaceRadiance = ThermalSurfaceRadiance(BaseTemp_Kelvin, g,
        iDensestarBlackbodyIntensityExponent, iDensestarRedShiftColorExponent,
        iDensestarRedShiftIntensityExponent, iDensestarBrightmut);
    // =================================================================
    // ↓↓↓ 测试/调试功能：八卦限颜色与经纬网棋盘格 (取消外部块注释即可生效) ↓↓↓
    if (iDEBUG == 5)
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
        float checkerIntensity = clamp(checker * 0.7 + 0.3, 0.0, 1.0);

        // 5. 覆写原物理计算结果 (保留了相对论红蓝移造成的 RedshiftIntensity，方便观察引力透镜和多普勒效应)
        SurfaceRadiance = kThermalRadianceScale * iDensestarBrightmut * octantColor
            * checkerIntensity * pow(g, iDensestarRedShiftIntensityExponent);
    }

    // ↑↑↑ 测试/调试功能结束 ↑↑↑
    // =================================================================
    vec4 StarCol = vec4(SurfaceRadiance, 1.0);

    // 处理负能量光线 / 反宇宙反色
    if (E_emit_raw * MaterialObserverEnergy() < 0.0)
    {
        float cMax = max(max(StarCol.r, StarCol.g), StarCol.b);
        float cMin = min(min(StarCol.r, StarCol.g), StarCol.b);
        StarCol.rgb = vec3(cMax + cMin) - StarCol.rgb;
        if (iWhitehole == 0)
            StarCol.rgba = vec4(0.0);
    }

    CurrentResult.rgb += StarCol.rgb * StarCol.a * MaterialTransmission;
    ApplyMaterialOpacity(CurrentResult, StarCol.a);
    return CurrentResult;
}


#endif
