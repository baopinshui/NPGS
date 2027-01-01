// 独立演示的相机适配；两个演示与世界调用相同的传播核心。
#include "BlackHole_background.glsl"

#ifdef NPGS_BH_SEPARATED
bool PrepareBlackHoleCameraRay(vec2 FragUv, vec2 Resolution, out BlackHoleRay ray,
                               out mat3 LocalToWorldRot, out SingleTraceResult res)
{
    InitializeSingleParameters();
    RayObservation rayObservation;
    rayObservation.Energy = 1.0;
    rayObservation.RayW = vec3(0.0);
    rayObservation.RayDr = 0.0;
    rayObservation.RayReady = false;
    res.EscapeDir = vec3(0.0);
    res.FreqShift = 0.0;
    res.Status = 0.0; // Default: Stop
    res.AccumColor = vec4(0.0);

    bool bDeferredShadowCulling = false;

    FragUv.y = 1.0 - FragUv.y;
    float Fov = tan(iFovRadians / 2.0);
    // 预计算与重算使用相同的全分辨率逐帧偏移，保持采样格规则。
    vec2 JitterSeed = iPrepass != 0 ? vec2(0.0) : FragUv;
    vec2 Jitter = 0.5 *
                  vec2(RandomStep(JitterSeed, fract(iTime * 1.0 + 0.5)), RandomStep(JitterSeed, fract(iTime * 1.0))) /
                  Resolution;
    Jitter = vec2(0.0); // 临时关闭像素起点抖动；删除此行即可恢复。
    vec3 ViewDirLocal = CameraViewDirection(FragUv + Jitter, Fov, Resolution);

    // -------------------------------------------------------------------------
    // 物理常数与黑洞参数
    // -------------------------------------------------------------------------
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
    float RaymarchingBoundary = max(max(iOuterRadiusRs + 1.0, 501.0), iSpin * 2.0);
    if (JetIsVisible())
        RaymarchingBoundary = max(RaymarchingBoundary, length(vec2(JET_LENGTH_RS, JetEnvelopeRadius())) + 1.0);
    SingleFadeRadius = RaymarchingBoundary;
    RaymarchingBoundary = length(vec2(SingleFadeRadius, PhysicalSpinA));

    float BackgroundShiftMax = 2.0;
    float CurrentUniverseSign = iUniverseSign;
    if (iBlackHoleMassSol < 0.0)
    {
        CurrentUniverseSign = -CurrentUniverseSign;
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
    LocalToWorldRot = mat3(BH_X, BH_Y, BH_Z);
    mat3 WorldToLocalRot = transpose(LocalToWorldRot);

    vec3 RayPosLocal;
    vec3 RayDirWorld_Geo;

    if (iObserverMode == -1)
    {
        // 测地线模式下，坐标已在正确的局域 KS 系，且射线仅需视锥向量
        RayPosLocal = iBlackHoleRelativePosRs.xyz;
        RayDirWorld_Geo = ViewDirLocal; // 直接使用未经 InverseCamRot 旋转的局部方向
    }
    else
    {
        RayPosLocal = WorldToLocalRot * RayPosWorld;
        RayDirWorld_Geo = WorldToLocalRot * normalize((iInverseCamRot * vec4(ViewDirLocal, 0.0)).xyz);
    }

    vec4 Result = vec4(0.0);
    bool bShouldContinueMarchRay = true;
    bool bWaitCalBack = false;
    float DistanceToBlackHole = length(RayPosLocal);

    vec4 X = vec4(0.0);
    vec4 FarCameraP = vec4(0.0, 0.0, 0.0, -1.0);
    float FarCameraTimeSlope = 1.0;
    bool FarCausalCamera = HasCausalCamera() && DistanceToBlackHole > RaymarchingBoundary;
    if (FarCausalCamera)
    {
        bool camOut = iCamDataCoordisOutgoing == 1;
        float fade = 0.0;
        FarCameraP = GetInitialMomentum(ViewDirLocal, vec4(RayPosLocal, 0.0), -1, CurrentUniverseSign, PhysicalSpinA,
                                        PhysicalQ2, fade, camOut, rayObservation);
        KerrGeometry cameraGeo;
        ComputeGeometryScalars(RayPosLocal, PhysicalSpinA, PhysicalQ2, fade, CurrentUniverseSign, camOut, cameraGeo);
        vec4 tangent = RaiseIndex(FarCameraP, cameraGeo);
        RayDirWorld_Geo = normalize(-tangent.xyz);
        FarCameraTimeSlope = tangent.w / length(tangent.xyz);
    }

    if (DistanceToBlackHole > RaymarchingBoundary)
    {
        // 球外按直线传播。在最近点附近求入射事件。
        float b = dot(RayPosLocal, RayDirWorld_Geo);
        vec3 closest = RayPosLocal - b * RayDirWorld_Geo;
        float delta = RaymarchingBoundary * RaymarchingBoundary - dot(closest, closest);
        if (delta < 0.0 || b >= 0.0)
        {
            bShouldContinueMarchRay = false;
            bWaitCalBack = true;
        }
        else
        {
            float halfChord = sqrt(delta);
            RayPosLocal = closest - halfChord * RayDirWorld_Geo;
            X.w += (b + halfChord) * FarCameraTimeSlope;
        }
    }
    X.xyz = RayPosLocal;

    vec4 P_cov = FarCausalCamera ? FarCameraP : vec4(0.0, 0.0, 0.0, -1.0);

    float E_conserved = 1.0;
    vec3 RayDir = RayDirWorld_Geo;
    vec3 LastDir = RayDir;
    vec3 LastPos = RayPosLocal;
    float GravityFade = TransportFade(KerrSchildRadius(RayPosLocal, PhysicalSpinA, CurrentUniverseSign)).x;



    bool isoutgoing = false;
    if (iObserverMode == -1)
    {
        isoutgoing = (iCamDataCoordisOutgoing == 1);
    }
    //if(iWhitehole==1) isoutgoing=true;//test
    //if (bShouldContinueMarchRay) {
    //    // --- 测试 Ingoing 系 ---
    //    vec4 P_in = GetInitialMomentum(RayDir, X, iObserverMode, iUniverseSign, PhysicalSpinA, PhysicalQ2, GravityFade, false);
    //    float score_in = 1e38; // 评分标准：|P^t|，越小越好
    //    if (P_in != vec4(114514.0)) {
    //        KerrGeometry geo_in;
    //        ComputeGeometryScalars(X.xyz, PhysicalSpinA, PhysicalQ2, GravityFade, iUniverseSign, false, geo_in);
    //        score_in = abs(RaiseIndex(P_in, geo_in).w);
    //    }
    //
    //    // --- 测试 Outgoing 系 (仅在允许最大延拓时进行，常规黑洞无需测试) ---
    //    vec4 P_out = vec4(114514.0);
    //    float score_out = 1e38;
    //    if (iWhitehole == 1) {
    //        P_out = GetInitialMomentum(RayDir, X, iObserverMode, iUniverseSign, PhysicalSpinA, PhysicalQ2, GravityFade, true);
    //        if (P_out != vec4(114514.0)) {
    //            KerrGeometry geo_out;
    //            ComputeGeometryScalars(X.xyz, PhysicalSpinA, PhysicalQ2, GravityFade, iUniverseSign, true, geo_out);
    //            score_out = abs(RaiseIndex(P_out, geo_out).w);
    //        }
    //    }
    //
    //    // --- 竞态选择最优坐标系 ---
    //    if (score_out < score_in && P_out != vec4(114514.0)) {
    //        isoutgoing = true;
    //        P_cov = P_out;
    //    } else {
    //        isoutgoing = false;
    //        P_cov = P_in;
    //    }
    //}

    //// 两边都崩溃了，或者不符合物理规范，直接黑屏
    //if (P_cov == vec4(114514.0)) {
    //    bShouldContinueMarchRay = false;
    //    bWaitCalBack = false;
    //    Result = vec4(0.0, 0.0, 0.0, 1.0);
    //}
    if (bShouldContinueMarchRay)
    {
        if (!FarCausalCamera)
            P_cov = GetInitialMomentum(RayDir, X, iObserverMode, CurrentUniverseSign, PhysicalSpinA, PhysicalQ2,
                                       GravityFade, isoutgoing, rayObservation);

        // 如果被拦截（观者在该系下变成类空），且允许最大延拓，说明这是向外运动(如出白洞)的观者
        if (P_cov == vec4(114514.0) && iWhitehole == 1)
        { //注意，此处有未定位的bug，导致角度变化
            //    // 1. 记录旧的坐标用于反解旋转矩阵
            //    vec4 X_old = X;
            //    vec4 dummyP = vec4(0.0); // 传入一个假动量，因为我们这步只需要变 X
            //
            //    // 2. 将坐标变换到 Outgoing 系 (out_to_in = false)
            //    // TransportPosition(X, iUniverseSign, CONST_M, PhysicalSpinA, PhysicalQ2, false);
            //
            //    // 3. 反解旋转矩阵的 sin 和 cos，并同步旋转 RayDir
            //    float rho2 = X_old.x * X_old.x + X_old.z * X_old.z;
            //    if (rho2 > 1e-12) {
            //        float cos_a = (X_old.x * X.x + X_old.z * X.z) / rho2;
            //        float sin_a = (X_old.z * X.x - X_old.x * X.z) / rho2;
            //
            //        vec3 oldDir = RayDir;
            //        RayDir.x = oldDir.z * sin_a + oldDir.x * cos_a;
            //        RayDir.z = oldDir.z * cos_a - oldDir.x * sin_a;
            //    }
            //
            //    // 4. 切换坐标系标识
            isoutgoing = true;
            //
            //    // 5. 在正确的 Outgoing 坐标系下，使用变换后的 X 和 RayDir 重新计算合法的初始动量
            P_cov = GetInitialMomentum(RayDir, X, iObserverMode, CurrentUniverseSign, PhysicalSpinA, PhysicalQ2,
                                       GravityFade, isoutgoing, rayObservation);
        }
    }
    if (P_cov == vec4(114514.0))
    {
        bShouldContinueMarchRay = false;
        bWaitCalBack = false;
        Result = vec4(0.0, 0.0, 0.0, 1.0);
    }

    //    if (P_cov == vec4(114514.0))
    //{
    //    bShouldContinueMarchRay = false;
    //    bWaitCalBack = false;
    //    Result = vec4(0.0,0.0,0.0,1.0);
    //}

    // ==== 新增的调试接管分支 ====
    if (iDEBUG == 2 && bShouldContinueMarchRay)
    {
        vec3 dbgColor = DebugInitialMomentum(P_cov, X, iObserverMode, CurrentUniverseSign, PhysicalSpinA, PhysicalQ2,
                                             GravityFade, isoutgoing, iCameraVelocity.xyz, rayObservation);
        res.AccumColor = vec4(dbgColor, 1.0);
        res.Status = 3.0; // 设置为不透明直接返回，绘制到屏幕
        return false;
    }
    // ========================

    E_conserved = -P_cov.w;
    //if(iGrid==0 && E_conserved<0.0){ res.FreqShift=0.0;res.AccumColor=vec4(0.0);  res.Status = 0.0; return false;}//剔除最大延拓解下II/IV区内从 平行宇宙 去往/来自 平行虫洞 的光。（视界内和观者相向而行）    开启网格时会误伤能层内部分从网格发出的光线，igrid非0时的剔除改为视界间进行
    // -------------------------------------------------------------------------
    // 初始合法性检查与终结半径
    // -------------------------------------------------------------------------
    float TerminationR = -1.0;
    bool HasTerminationR = false;
    float CameraStartR = KerrSchildRadius(RayPosLocal, PhysicalSpinA, CurrentUniverseSign);

    if (bShouldContinueMarchRay)
    {
        // 静态观者能层合法性检查
        if (iObserverMode == 0)
        {
            float CosThetaSq = (RayPosLocal.y * RayPosLocal.y) / (CameraStartR * CameraStartR + 1e-20);
            float SL_Discrim = 0.25 - PhysicalQ2 - PhysicalSpinA * PhysicalSpinA * CosThetaSq;

            if (SL_Discrim >= 0.0)
            {
                float SL_Outer = 0.5 + sqrt(SL_Discrim);
                float SL_Inner = 0.5 - sqrt(SL_Discrim);

                if (CameraStartR < SL_Outer && CameraStartR > SL_Inner)
                {
                    bShouldContinueMarchRay = false;
                    bWaitCalBack = false;
                    Result = vec4(0.0, 0.0, 0.0, 1.0);
                }
            }
        }
        else
        {
            // 落体观者能层合法性检查 todo
        }
    }


    ray.Observation = rayObservation;
    ray.Observation.SignedFrequency = HasCausalCamera();
    ray.Observation.Polarization = CameraPolarization();
    ray.Side = CurrentUniverseSign;
    ray.AccumColor = Result;
    ray.Active = bShouldContinueMarchRay;
    ray.Sky = bWaitCalBack;
    ray.Event = X;
    ray.Covector = P_cov;
    ray.FallbackDirection = RayDir;
    ray.Outgoing = isoutgoing;
    ray.PolarizationX = vec2(0.0);
    ray.PolarizationY = vec2(0.0);
    ray.TerminationRadius = TerminationR;
    ray.HasTerminationRadius = HasTerminationR;
    ray.DeferredCapture = bDeferredShadowCulling;
    ray.BoundaryRadius = RaymarchingBoundary;
    ray.FadeRadius = SingleFadeRadius;
    ray.Materials = true;
    ray.Extension = iWhitehole;
    ray.Grid = iGrid;
    ray.Debug = iDEBUG;
    ray.CorrectInitialNull = iObserverMode == -1;
    ray.DiskPhase = RandomStep(FragUv, iTime);
    ray.JetPhase = RandomStep(FragUv.yx, iTime + 0.37);
    return true;
}
#else
bool PrepareBlackHoleCameraRay(vec2 FragUv, vec2 Resolution, out BlackHoleRay ray,
                               out mat3 LocalToWorldRot, out SingleTraceResult res)
{
    InitializeSingleParameters();
    RayObservation rayObservation;
    rayObservation.Energy = 1.0;
    rayObservation.RayW = vec3(0.0);
    rayObservation.RayDr = 0.0;
    rayObservation.RayReady = false;
    res.EscapeDir = vec3(0.0);
    res.FreqShift = 0.0;
    res.Status    = 0.0; // Default: Stop
    res.AccumColor = vec4(0.0);

    bool bDeferredShadowCulling = false;

    FragUv.y = 1.0 - FragUv.y; 
    float Fov = tan(iFovRadians / 2.0);
    vec2 Jitter = 0.5*vec2(RandomStep(FragUv, fract(iTime * 1.0 + 0.5)), RandomStep(FragUv, fract(iTime * 1.0))) / Resolution;
    Jitter = vec2(0.0); // 临时关闭像素起点抖动；删除此行即可恢复。
    vec3 ViewDirLocal = CameraViewDirection(FragUv + Jitter, Fov, Resolution); 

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

    // 包围球
    float RaymarchingBoundary = max(max(iOuterRadiusRs + 1.0, 501.0),iSpin*2.0);
    if (JetIsVisible())
        RaymarchingBoundary = max(RaymarchingBoundary, length(vec2(JET_LENGTH_RS, JetEnvelopeRadius())) + 1.0);
    SingleFadeRadius = RaymarchingBoundary;
    RaymarchingBoundary = length(vec2(SingleFadeRadius, PhysicalSpinA));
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
    LocalToWorldRot = mat3(BH_X, BH_Y, BH_Z);
    mat3 WorldToLocalRot = transpose(LocalToWorldRot);
    
    vec3 RayPosLocal;
    vec3 RayDirWorld_Geo;

    if (iObserverMode == -1) {
        // 测地线模式下，坐标已在正确的局域 KS 系，且射线仅需视锥向量
        RayPosLocal = iBlackHoleRelativePosRs.xyz; 
        RayDirWorld_Geo = ViewDirLocal; // 直接使用未经 InverseCamRot 旋转的局部方向
    } else {
        RayPosLocal = WorldToLocalRot * RayPosWorld;
        RayDirWorld_Geo = WorldToLocalRot * normalize((iInverseCamRot * vec4(ViewDirLocal, 0.0)).xyz);
    }

    vec4 Result = vec4(0.0);
    bool bShouldContinueMarchRay = true;
    bool bWaitCalBack = false;
    float DistanceToBlackHole = length(RayPosLocal);
    

    vec4 X = vec4(0.0);
    vec4 FarCameraP = vec4(0.0, 0.0, 0.0, -1.0);
    float FarCameraTimeSlope = 1.0;
    bool FarCausalCamera = HasCausalCamera() && DistanceToBlackHole > RaymarchingBoundary;
    if (FarCausalCamera)
    {
        bool camOut = iCamDataCoordisOutgoing == 1;
        float fade = 0.0;
        FarCameraP = GetInitialMomentum(ViewDirLocal, vec4(RayPosLocal, 0.0), -1, CurrentUniverseSign, PhysicalSpinA,
                                        PhysicalQ2, fade, camOut, rayObservation);
        KerrGeometry cameraGeo;
        ComputeGeometryScalars(RayPosLocal, PhysicalSpinA, PhysicalQ2, fade, CurrentUniverseSign, camOut, cameraGeo);
        vec4 tangent = RaiseIndex(FarCameraP, cameraGeo);
        RayDirWorld_Geo = normalize(-tangent.xyz);
        FarCameraTimeSlope = tangent.w / length(tangent.xyz);
    }


    if (DistanceToBlackHole > RaymarchingBoundary)
    {
        // 球外按直线传播。在最近点附近求入射事件。
        float b = dot(RayPosLocal, RayDirWorld_Geo);
        vec3 closest = RayPosLocal - b * RayDirWorld_Geo;
        float delta = RaymarchingBoundary * RaymarchingBoundary - dot(closest, closest);
        if (delta < 0.0 || b >= 0.0)
        {
            bShouldContinueMarchRay = false;
            bWaitCalBack = true;
        }
        else
        {
            float halfChord = sqrt(delta);
            RayPosLocal = closest - halfChord * RayDirWorld_Geo;
            X.w += (b + halfChord) * FarCameraTimeSlope;
        }
    }
    X.xyz = RayPosLocal;

    vec4 P_cov = FarCausalCamera ? FarCameraP : vec4(0.0,0.0,0.0,-1.0);

    float E_conserved = 1.0;
    vec3 RayDir = RayDirWorld_Geo;
    vec3 LastDir = RayDir;
    vec3 LastPos = RayPosLocal;
    float GravityFade = TransportFade(KerrSchildRadius(RayPosLocal, PhysicalSpinA, CurrentUniverseSign)).x;
    
    
    
    if (iEnableHeatHaze == 1 && iInWhichUniverse == 0 && CurrentUniverseSign > 0.0)
    {
        vec3 diagnostic;
        vec3 delta = SingleHazeDeflection(X.xyz, normalize(RayDir), iBlackHoleTime, PhysicalSpinA,
                                          PhysicalQ2, HAZE_STRENGTH, iDEBUG == 1, diagnostic);
        RayDir = normalize(RayDir + delta);
        LastDir = RayDir;
        Result.rgb += diagnostic;
    }

    bool isoutgoing = false; 
    if (iObserverMode == -1) {
        isoutgoing = (iCamDataCoordisOutgoing == 1);
    }
    //if(iWhitehole==1) isoutgoing=true;//test
    //if (bShouldContinueMarchRay) {
    //    // --- 测试 Ingoing 系 ---
    //    vec4 P_in = GetInitialMomentum(RayDir, X, iObserverMode, iUniverseSign, PhysicalSpinA, PhysicalQ2, GravityFade, false);
    //    float score_in = 1e38; // 评分标准：|P^t|，越小越好
    //    if (P_in != vec4(114514.0)) {
    //        KerrGeometry geo_in;
    //        ComputeGeometryScalars(X.xyz, PhysicalSpinA, PhysicalQ2, GravityFade, iUniverseSign, false, geo_in);
    //        score_in = abs(RaiseIndex(P_in, geo_in).w); 
    //    }
    //
    //    // --- 测试 Outgoing 系 (仅在允许最大延拓时进行，常规黑洞无需测试) ---
    //    vec4 P_out = vec4(114514.0);
    //    float score_out = 1e38;
    //    if (iWhitehole == 1) {
    //        P_out = GetInitialMomentum(RayDir, X, iObserverMode, iUniverseSign, PhysicalSpinA, PhysicalQ2, GravityFade, true);
    //        if (P_out != vec4(114514.0)) {
    //            KerrGeometry geo_out;
    //            ComputeGeometryScalars(X.xyz, PhysicalSpinA, PhysicalQ2, GravityFade, iUniverseSign, true, geo_out);
    //            score_out = abs(RaiseIndex(P_out, geo_out).w);
    //        }
    //    }
    //
    //    // --- 竞态选择最优坐标系 ---
    //    if (score_out < score_in && P_out != vec4(114514.0)) {
    //        isoutgoing = true;
    //        P_cov = P_out;
    //    } else {
    //        isoutgoing = false;
    //        P_cov = P_in;
    //    }
    //}
    
    //// 两边都崩溃了，或者不符合物理规范，直接黑屏
    //if (P_cov == vec4(114514.0)) {
    //    bShouldContinueMarchRay = false;
    //    bWaitCalBack = false;
    //    Result = vec4(0.0, 0.0, 0.0, 1.0);
    //}
    if (bShouldContinueMarchRay) {
       if (!FarCausalCamera)
           P_cov = GetInitialMomentum(RayDir, X, iObserverMode, CurrentUniverseSign, PhysicalSpinA, PhysicalQ2, GravityFade, isoutgoing, rayObservation);
       
       // 如果被拦截（观者在该系下变成类空），且允许最大延拓，说明这是向外运动(如出白洞)的观者
       if (P_cov == vec4(114514.0) && iWhitehole == 1) {    //注意，此处有未定位的bug，导致角度变化
       //    // 1. 记录旧的坐标用于反解旋转矩阵
       //    vec4 X_old = X;
       //    vec4 dummyP = vec4(0.0); // 传入一个假动量，因为我们这步只需要变 X
       //    
       //    // 2. 将坐标变换到 Outgoing 系 (out_to_in = false)
       //    // transformKerrSchild_YSpin(X, iUniverseSign, dummyP, CONST_M, PhysicalSpinA, PhysicalQ2, false);
       //    
       //    // 3. 反解旋转矩阵的 sin 和 cos，并同步旋转 RayDir
       //    float rho2 = X_old.x * X_old.x + X_old.z * X_old.z;
       //    if (rho2 > 1e-12) {
       //        float cos_a = (X_old.x * X.x + X_old.z * X.z) / rho2;
       //        float sin_a = (X_old.z * X.x - X_old.x * X.z) / rho2;
       //        
       //        vec3 oldDir = RayDir;
       //        RayDir.x = oldDir.z * sin_a + oldDir.x * cos_a;
       //        RayDir.z = oldDir.z * cos_a - oldDir.x * sin_a;
       //    }
       //
       //    // 4. 切换坐标系标识
           isoutgoing = true; 
       //    
       //    // 5. 在正确的 Outgoing 坐标系下，使用变换后的 X 和 RayDir 重新计算合法的初始动量
           P_cov = GetInitialMomentum(RayDir, X, iObserverMode, CurrentUniverseSign, PhysicalSpinA, PhysicalQ2, GravityFade, isoutgoing, rayObservation);
       }
    }
    if (P_cov == vec4(114514.0))
    {
        bShouldContinueMarchRay = false;
        bWaitCalBack = false;
        Result = vec4(0.0,0.0,0.0,1.0);
    }


    CameraObserverEnergy = rayObservation.Energy;
    if (HasCausalCamera() && CameraObserverEnergy == 0.0)
        return false;

    // -------------------------------------------------------------------------
    // 初始化偏振基底 (严格绑定到相机真实的屏幕轴)
    // -------------------------------------------------------------------------
// =========================================================================
    // 初始化偏振基底 (绑定相机屏幕，并执行严格的四维广相正交化与洛伦兹变换)
    // =========================================================================
    vec2 WP_CamX = vec2(0.0);
    vec2 WP_CamY = vec2(0.0);
    vec2 StokesQU = vec2(0.0);

    if (bShouldContinueMarchRay && CameraPolarization() != 0) {
        // 1. 坐标系对齐：Walker-Penrose 常数必须在 Ingoing 系下计算
        vec4 X_wp = X;
        vec4 P_cov_wp = P_cov;
        if (isoutgoing) {
            // 如果光线被判定在白洞外流区，临时将其逆变换回 Ingoing 系
            transformKerrSchild_YSpin(X_wp, CurrentUniverseSign, P_cov_wp, CONST_M, PhysicalSpinA, PhysicalQ2, true);
        }

        KerrGeometry geo_wp;
        ComputeGeometryScalars(X_wp.xyz, PhysicalSpinA, PhysicalQ2, GravityFade, CurrentUniverseSign, false, geo_wp);
        vec4 P_up_wp = RaiseIndex(P_cov_wp, geo_wp);

        // 2. 提取观测者四维速度 U^mu (处理狭义相对论光行差与洛伦兹变换的基础)
        vec4 U_up;
        float g_tt = -1.0 + geo_wp.f;
        float time_comp = 1.0 / sqrt(max(1e-9, -g_tt));
        U_up = vec4(0.0, 0.0, 0.0, time_comp);
        
        if (iObserverMode == 1) {
            U_up = GetFreeFallVelocity(X_wp.xyz, geo_wp, false);
        }else if (iObserverMode == 2 || iObserverMode == 3) { // 自定义速度观者
            vec3 v_in = (iObserverMode == 2) ? iCameraVelocity.xyz : -iCameraVelocity.xyz;
            if (any(isnan(v_in)) || any(isinf(v_in))) v_in = vec3(0.0);
            vec4 V_up = vec4(v_in, 1.0);
            vec4 V_down = LowerIndex(V_up, geo_wp);
            float V_sq = dot(V_up, V_down);
            if (V_sq < 0.0) U_up = V_up * inversesqrt(-V_sq);
        }
        vec4 U_down = LowerIndex(U_up, geo_wp);
        float E_obs = -dot(P_up_wp, U_down); // 光子在观者局部系测量的相对论能量

        // 3. 提取相机系下纯粹的屏幕 Right(X轴) 和 Up(Y轴) 初始三维矢量

        vec4 R_up;
        vec4 Y_up;
        
        if (iObserverMode == -1) {
            // 直接读取平移输运后的水平和垂直方向四维基底
            R_up = ie1_up; 
            Y_up = ie2_up;
            
            // 确保其在正确的坐标系下 (因为 Shader 可能已经切换到了相反的系)
            bool camIsOut = (iCamDataCoordisOutgoing == 1);
            if (camIsOut != isoutgoing) {
                KerrGeometry geo_cam;
                ComputeGeometryScalars(X_wp.xyz, PhysicalSpinA, PhysicalQ2, GravityFade, CurrentUniverseSign, camIsOut, geo_cam);
                vec4 R_down = LowerIndex(R_up, geo_cam);
                vec4 Y_down = LowerIndex(Y_up, geo_cam);
                
                vec4 dummyX1 = X_wp, dummyX2 = X_wp;
                transformKerrSchild_YSpin(dummyX1, CurrentUniverseSign, R_down, CONST_M, PhysicalSpinA, PhysicalQ2, isoutgoing);
                transformKerrSchild_YSpin(dummyX2, CurrentUniverseSign, Y_down, CONST_M, PhysicalSpinA, PhysicalQ2, isoutgoing);
                
                R_up = RaiseIndex(R_down, geo_wp);
                Y_up = RaiseIndex(Y_down, geo_wp);
            }
        } else {
            vec3 rawCamRight = vec3(1.0, 0.0, 0.0);
            vec3 rawCamUp    = vec3(0.0, 1.0, 0.0);
            vec3 Right_BHLocal = WorldToLocalRot * (iInverseCamRot * vec4(rawCamRight, 0.0)).xyz;
            vec3 Up_BHLocal    = WorldToLocalRot * (iInverseCamRot * vec4(rawCamUp, 0.0)).xyz;
            R_up = vec4(Right_BHLocal, 0.0);
            Y_up = vec4(Up_BHLocal, 0.0);
            
            // 下方原有的正交化流程会对这组基底继续作用...
        }

        if (HasCausalCamera())
        {
            mat4 optical;
            mat4 body = mat4(iU_up, ie1_up, ie2_up, ie3_up);
            bool camOut = iCamDataCoordisOutgoing == 1;
            KerrGeometry physical, cameraGeo;
            ComputeGeometryScalars(X.xyz, PhysicalSpinA, PhysicalQ2, 1.0, CurrentUniverseSign, camOut, physical);
            ComputeGeometryScalars(X.xyz, PhysicalSpinA, PhysicalQ2, GravityFade, CurrentUniverseSign, camOut, cameraGeo);
            for (int j = 0; j < 4; ++j)
            {
                optical[j] = body * BoostCameraVector(iCameraView[j]) / iCameraProjection.z;
                optical[j] += 0.5 * (physical.f - cameraGeo.f) * dot(physical.l_down, optical[j]) * physical.l_up;
                if (camOut)
                {
                    vec4 origin = X;
                    vec4 covector = LowerIndex(optical[j], cameraGeo);
                    transformKerrSchild_YSpin(origin, CurrentUniverseSign, covector, CONST_M, PhysicalSpinA, PhysicalQ2, true);
                    optical[j] = RaiseIndex(covector, geo_wp);
                }
            }
            U_up = optical[0];
            R_up = optical[1];
            Y_up = optical[2];
            U_down = LowerIndex(U_up, geo_wp);
            E_obs = -dot(P_up_wp, U_down);
        }

        // ======================= [原有逻辑继续] ========================
        if (iObserverMode != -1) { 
            // 如果是模式 -1，则 ie1_up 和 ie2_up 在传入时已经被严格 GramSchmidt 正交化过，不需要再次执行
            R_up += dot(R_up, U_down) * U_up;
            Y_up += dot(Y_up, U_down) * U_up;
        }
        vec4 R_down = LowerIndex(R_up, geo_wp);
        vec4 Y_down = LowerIndex(Y_up, geo_wp);
        // ... (下方 D_up 的剔除逻辑照旧)

        // 步骤 4.2: 消除径向分量，确保基底垂直于光子运动方向 (F · P = 0)
        // 构造光子在观者局部系下的纯空间方向 D^mu = P^mu - E * U^mu
        vec4 D_up = P_up_wp - E_obs * U_up;
        vec4 D_down = LowerIndex(D_up, geo_wp);
        float invE2 = 1.0 / max(1e-12, E_obs * E_obs); // D^mu 的模长平方恒等于 E^2

        // 在 4D 度规下剔除 D^mu 方向的投影分量
        vec4 FX_up = R_up - (dot(R_up, D_down) * invE2) * D_up;
        vec4 FY_up = Y_up - (dot(Y_up, D_down) * invE2) * D_up;

        vec4 FX_down = LowerIndex(FX_up, geo_wp);
        vec4 FY_down = LowerIndex(FY_up, geo_wp);

        // 步骤 4.3: 在弯曲时空度规下归一化 (使得 F · F = 1)
        float normX = sqrt(max(1e-12, dot(FX_up, FX_down)));
        float normY = sqrt(max(1e-12, dot(FY_up, FY_down)));
        FX_down /= normX;
        FY_down /= normY;

        // 5. 此时的 FX, FY 已经是包含广相弯曲+狭相光行差修正后的完美四维横向偏振矢量
        float r_start = KerrSchildRadius(X_wp.xyz, PhysicalSpinA, CurrentUniverseSign);
        WP_CamX = GetWalkerPenrose(X_wp, P_cov_wp, FX_down, PhysicalSpinA,PhysicalQ2, r_start);
        WP_CamY = GetWalkerPenrose(X_wp, P_cov_wp, FY_down, PhysicalSpinA,PhysicalQ2, r_start);
    }


    //    if (P_cov == vec4(114514.0))
    //{
    //    bShouldContinueMarchRay = false;
    //    bWaitCalBack = false;
    //    Result = vec4(0.0,0.0,0.0,1.0);
    //}

    // ==== 新增的调试接管分支 ====
    if (iDEBUG == 2 && bShouldContinueMarchRay)
    {
        vec3 dbgColor = DebugInitialMomentum(
            P_cov, X, iObserverMode, CurrentUniverseSign, 
            PhysicalSpinA, PhysicalQ2, GravityFade, isoutgoing, iCameraVelocity.xyz
        );
        res.AccumColor = vec4(dbgColor, 1.0);
        res.Status = 3.0; // 设置为不透明直接返回，绘制到屏幕
        return false;
    }
    // ========================

    E_conserved = -P_cov.w;
    //if(iGrid==0 && E_conserved<0.0){ res.FreqShift=0.0;res.AccumColor=vec4(0.0);  res.Status = 0.0; return false;}//剔除最大延拓解下II/IV区内从 平行宇宙 去往/来自 平行虫洞 的光。（视界内和观者相向而行）    开启网格时会误伤能层内部分从网格发出的光线，igrid非0时的剔除改为视界间进行
    // -------------------------------------------------------------------------
    // 初始合法性检查与终结半径
    // -------------------------------------------------------------------------
    float TerminationR = -1.0; 
    bool HasTerminationR = false;
    float CameraStartR = KerrSchildRadius(RayPosLocal, PhysicalSpinA, CurrentUniverseSign);
    
    if (bShouldContinueMarchRay)
    {
        // 静态观者能层合法性检查
        if (iObserverMode == 0) 
        {
            float CosThetaSq = (RayPosLocal.y * RayPosLocal.y) / (CameraStartR * CameraStartR + 1e-20);
            float SL_Discrim = 0.25 - PhysicalQ2 - PhysicalSpinA * PhysicalSpinA * CosThetaSq;
            
            if (SL_Discrim >= 0.0) {
                float SL_Outer = 0.5 + sqrt(SL_Discrim);
                float SL_Inner = 0.5 - sqrt(SL_Discrim); 
                
                if (CameraStartR < SL_Outer && CameraStartR > SL_Inner) {
                    bShouldContinueMarchRay = false; 
                    bWaitCalBack = false; 
                    Result = vec4(0.0, 0.0, 0.0, 1.0); 
                } 
            }
        }
        else
        {
        // 落体观者能层合法性检查 todo
        }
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
    
    // 判定是否需要剔除：
    // 非裸奇点 (视界存在),在正宇宙 (CurrentUniverseSign > 0),当前光线还需要继续步进 (bShouldContinueMarchRay)
    if (!bIsNakedSingularity && CurrentUniverseSign > 0.0 && bShouldContinueMarchRay && iGrid==0 && iWhitehole==0 &&(iObserverMode==0 || iObserverMode==1 ) && iEnableShadowCulling==1)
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
                                Result += 0.3*vec4(1.0, 1.0, 1.0, 1.0);
                                res.Status = 3.0; return false;
                            }
                            
                            // C、D、E是蓝色
                            vec2 ptE = vec2(CenterEx, 0.0);
                            vec2 ptC = vec2(CenterEx,  AngleEC);
                            vec2 ptD = vec2(CenterEx, -AngleEC);
                            if (length(currP - ptE) < dotSize || length(currP - ptC) < dotSize || length(currP - ptD) < dotSize) {
                                Result += 0.3*vec4(0.0, 0.5, 1.0, 1.0);
                                res.Status = 3.0; return false;
                            }
                            
                            // A、B是红色
                            vec2 ptA = vec2(CenterEx - SignChirality * RadiusA_from_E, 0.0);
                            vec2 ptB = vec2(CenterEx + SignChirality * RadiusB_from_E, 0.0);
                            if (length(currP - ptA) < dotSize || length(currP - ptB) < dotSize) {
                                Result += 0.3*vec4(1.0, 0.0, 0.0, 1.0);
                                res.Status = 3.0; return false;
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
                    
                    if (!bHasDisk && !bHasJet)
                    {
                        // 纯黑洞，无盘无喷流：立即返回黑色
                        if(iDEBUG==1)
                        {
                            res.AccumColor = vec4(0.0, 0.5, 0.0, 1.0); 
                            res.Status = 3.0; 
                        }else{
                            res.AccumColor = vec4(0.0, 0.0, 0.0, 1.0); 
                            res.Status = 3.0;
                        }
                        res.CurrentSign = CurrentUniverseSign;
                        res.EscapeDir = vec3(0.0);
                        res.FreqShift = 1.0;
                        return false; 
                    }
                    else
                    {
                        // 有盘或喷流，改终结半径，延迟剔除
                        float SafeCullRadius = bHasJet ? TerminationR : max(iInterRadiusRs, 1.05 * EventHorizonR);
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



    ray.Observation = rayObservation;
    ray.Observation.SignedFrequency = HasCausalCamera();
    ray.Observation.Polarization = CameraPolarization();
    ray.Side = CurrentUniverseSign;
    ray.AccumColor = Result;
    ray.Active = bShouldContinueMarchRay;
    ray.Sky = bWaitCalBack;
    ray.Event = X;
    ray.Covector = P_cov;
    ray.FallbackDirection = RayDir;
    ray.Outgoing = isoutgoing;
    ray.PolarizationX = WP_CamX;
    ray.PolarizationY = WP_CamY;
    ray.TerminationRadius = TerminationR;
    ray.HasTerminationRadius = HasTerminationR;
    ray.DeferredCapture = bDeferredShadowCulling;
    ray.BoundaryRadius = RaymarchingBoundary;
    ray.FadeRadius = SingleFadeRadius;
    ray.Materials = true;
    ray.Extension = iWhitehole;
    ray.Grid = iGrid;
    ray.Debug = iDEBUG;
    ray.CorrectInitialNull = iObserverMode == -1;
    ray.DiskPhase = RandomStep(FragUv, iTime);
    ray.JetPhase = RandomStep(FragUv.yx, iTime + 0.37);
    return true;
}
#endif

SingleTraceResult TraceRay(vec2 FragUv, vec2 Resolution)
{
    BlackHoleRay ray;
    mat3 localToWorld;
    SingleTraceResult result;
    if (!PrepareBlackHoleCameraRay(FragUv, Resolution, ray, localToWorld, result))
    {
        return result;
    }
    result = TraceBlackHoleRay(ray);
    result.EscapeDir = localToWorld * result.EscapeDir;
    return result;
}
