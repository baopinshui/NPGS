// 复用单洞演示的观者和天体参数，只在上传时转换为单文件着色器约定的单位和坐标。
void FApplication::UploadDemoFrame(const FSingleCameraFrame& Single, const World::FWorldObserver& Observer,
                                   const glm::dvec3& SinglePosition, const glm::dvec4& LocalDirection)
{
    // 目录仍拥有质量、自旋、盘和喷流参数。只在上传边界转换成单文件接口。
    const auto Id = _World.Scene.ActiveBlackHole();
    auto Args = _Settings.BlackHoleArgs;
    const auto& Material = WorldMaterialArguments(Id);
    for (const auto& Control : MaterialControls)
        Args.*Control.Field = Material.*Control.Field;

    auto Policy = _World.Catalog->CompactPolicy(Id);
    if ((Policy.y & 1) == 0)
    {
        Args.Brightmut = Args.Darkmut = Args.JetBrightmut = 0.0f;
    }
    Args.BlackHoleMassSol = float(_World.Catalog->Find(Id)->MassKg / double(kSolarMass));
    Args.Spin = float(2.0 * Single.A);
    Args.Q2 = float(4.0 * Single.Q2);
    Args.Quality = _World.Quality;
    Args.DEBUG = _World.Debug;
    double Time = Single.TimeOffset + Single.Chart.ToLocalEvent(Observer.Event).w;
    Args.BlackHoleTime = float(Time);
    Args.BackgroundBrightmut *= std::exp2(_DemoSkyExposure - 46.0f);
    Args.BlendWeight = 1.0f;

    // 三维相机通常在 shader 内正交化。分离变量法遇到大分量标架时，改用下方的四维接口。
    // 世界到黑洞的差和换系在 double 中完成，三速为黑洞坐标系下的 dx/dt。
    const auto LocalToWorld = glm::mat3_cast(Single.Chart.WorldFromLocal);
    const auto WorldToCamera = glm::mat3_cast(glm::dquat(_FreeCamera->GetOrientation()));
    const auto LocalToCamera = WorldToCamera * LocalToWorld;
    Args.InverseCamRot = glm::mat4(glm::transpose(WorldToCamera));
    Args.BlackHoleRelativeDiskTangen = glm::vec4(LocalToCamera[0], 0.0);
    Args.BlackHoleRelativeDiskNormal = glm::vec4(LocalToCamera[1], 0.0);

    Args.CameraProjection = glm::vec4(0.0f);
    bool Geodesic = _bGeodesicMode && Single.Separated;
    // 单文件的四维入口接收完整 KN 标架，着色器内再换到光学度规和外边界零点。
    // 测地相机保留原始事件，避免在视界附近从世界坐标反算位置。
    glm::dvec4 Event(SinglePosition, Time);
    bool ThreeVelocity = !_bGeodesicMode && LocalDirection.w != 0.0 && _World.ObserverValid;
    glm::dmat4 Frame(0.0);
    if (!Geodesic && _World.ObserverValid && (Single.Separated || !ThreeVelocity))
    {
        Frame = World::ToLocalObserver(Single.Chart, Observer).Frame;
        auto Point = KerrPoint(SinglePosition, Single.A, _Geodesic.UniverseSign, _Geodesic.IsOutgoing);
        double Difference = Single.OpticalFactor(Point) - (Point.R - Single.Q2) / Point.Sigma;
        if (Difference != 0.0) Frame = Point.ChangeFactor(Difference) * Frame;
        if (_Geodesic.IsOutgoing) Single.ChangeOutgoingOrigin(Event, Frame, false);
    }
    if (_bGeodesicMode)
        Event = glm::dvec4(_Geodesic.State[0], _Geodesic.State[1], _Geodesic.State[2], _Geodesic.State[3]);

    // 测地相机的镜头和桥接 boost 在 shader 内合成。自由相机的标架已经包含镜头旋转。
    glm::dmat4 Body = Geodesic ? _Geodesic.KerrCameraBaseFrame(Single.A, Single.Q2) : Frame;
    if (!Geodesic && Observer.CausalSign > 0) Body[0] *= -double(_World.Gpu.CameraTopology.w);
    bool UseRayFrame = Single.Separated && (_bGeodesicMode || _World.ObserverValid)
        && BuildKerrRayFrame(glm::dvec3(Event), Single.A, Single.Q2, _Geodesic.UniverseSign,
                             _Geodesic.IsOutgoing, Body, Args.CameraRayFrame, Args.CameraRadialFrame);
    if (Geodesic || UseRayFrame)
    {
        Args.ObserverMode = -1;
        Args.BlackHoleTime = float(Event.w);
        Args.BlackHoleRelativePosRs = glm::vec4(Event);
        Args.iU_up = glm::vec4(Body[0]);
        Args.ie1_up = glm::vec4(Body[1]);
        Args.ie2_up = glm::vec4(Body[2]);
        Args.ie3_up = glm::vec4(Body[3]);
        if (Geodesic)
        {
            Args.CameraView = glm::mat4(_Geodesic.CameraView(_FreeCamera->GetOrientation()));
            Args.CameraProjection = glm::vec4(_Geodesic.CameraProjection());
            Args.CameraVelocity = glm::vec4(_Geodesic.CameraBoostAxis());
        }
        else
        {
            // 类时镜头使用后轴。类空镜头的 U 已乘分片系数 c，接收量保留 c 的符号。
            bool Space = Observer.CausalSign > 0;
            Args.CameraView = glm::mat4(1.0f);
            if (!Space) Args.CameraView[3].w = -1.0f;
            else Args.CameraView[0].x = -float(_World.Gpu.CameraTopology.w);
            Args.CameraProjection = glm::vec4(Space ? 1.0f : 0.0f, Args.CameraView[0].x,
                                              float(Observer.OpticalScale), float(Observer.CausalSign));
            Args.CameraVelocity = glm::vec4(0.0f);
        }
        if (UseRayFrame)
        {
            // 与 (W,E,dr/dλ) 使用同一个相机事件，先在 double 中减去极限视界半径。
            auto Point = KerrPoint(glm::dvec3(Event), Single.A, _Geodesic.UniverseSign, _Geodesic.IsOutgoing);
            Args.BlackHoleRelativePosRs.w = float(Point.R - 0.5);
            Args.CameraProjection.w *= 3.0f;
        }
    }
    else if (ThreeVelocity)
    {
        Args.BlackHoleRelativePosRs = glm::vec4(-(LocalToCamera * SinglePosition), 0.0);
        Args.CameraVelocity = glm::vec4(glm::dvec3(LocalDirection) / LocalDirection.w, 0.0);
        bool Static = _FreeCamera->GetCameraMode() || !_World.FollowVelocity;
        Args.ObserverMode = Static ? 0 : 2;
    }
    else
    {
        // 测地线保留输运标架。暂停中纯空间的导航切向没有有限三速，也使用四维接口。
        // 类时接口按 +ViewDir 合成入射动量，类空接口按 -ViewDir.xy、H、-ViewDir.z 合成。
        Args.ObserverMode = -1;
        if (_World.ObserverValid && Observer.OpticalScale > 0.0)
            Frame /= Observer.OpticalScale;

        // 镜头已朝向未来，实际 U 的时间定向或类空分片另传。标架除去共同尺度后，
        // 中心光线的接收量为 ±1，类光极限和零能接缝处为 0。
        float CenterEnergy = Observer.OpticalScale == 0.0 ? 0.0f : float(_World.Gpu.CameraTopology.w);
        Args.CameraVelocity = glm::vec4(0.0f, 0.0f, CenterEnergy, float(Observer.CausalSign));

        Args.BlackHoleTime = float(Event.w);
        Args.BlackHoleRelativePosRs = glm::vec4(glm::dvec3(Event), 0.0);
        double Sign = Observer.CausalSign > 0 ? 1.0 : -1.0;
        Args.ie1_up = glm::vec4(Sign * Frame[1]);
        Args.ie2_up = glm::vec4(Sign * Frame[2]);
        Args.ie3_up = glm::vec4(Sign * Frame[3]);
        Args.iU_up = glm::vec4(Frame[0]);
    }

    // 正式演示给垂直视角，单文件使用水平视角。双曲镜头在 rho 坐标中换算宽高比。
    auto Game = _Settings.GameArgs;
    double Aspect = double(Game.Resolution.x) / Game.Resolution.y;
    double Tangent = std::tan(0.5 * Game.FovRadians);
    double Horizontal = Observer.CausalSign > 0 ? std::sinh(Aspect * std::asinh(Tangent)) : Aspect * Tangent;
    Game.FovRadians = float(2.0 * std::atan(Horizontal));
    _Renderer->SelectSingleMethod(Single.Separated);
    _Renderer->UploadParameters(Game, Args);
    CapturePenroseFrame();
    if (std::getenv("NPGS_WORLD_SMOKE"))
        std::cout << "SINGLE_FILE method=" << (Single.Separated ? "separated" : "hamilton")
                  << " mode=" << Args.ObserverMode << " spin=" << Args.Spin << " mass=" << Args.BlackHoleMassSol
                  << " r=" << glm::length(SinglePosition) << " content=" << Policy.y
                  << " prepass=" << Args.Prepass << " grid=" << Args.Grid << std::endl;
}
