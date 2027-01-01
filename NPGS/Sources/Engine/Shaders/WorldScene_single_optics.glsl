int WorldSinglePolarization()
{
    return Scene.CausalSign < 0 && Scene.CameraEnergyScale > 0.0
        ? iPolarization : 0;
}

// 热扰动作用在相机所在域的第一段。类时观者的偏振轴随光线进入本洞共动系。
bool SelectSingleOptics(inout BlackHoleRay ray, bool camera, out bool haze)
{
    haze = SingleHoleOptics && camera && iEnableHeatHaze == 1
        && Scene.CameraTopology.z == 0 && ray.Side > 0.0;
    ray.Observation.Polarization = SingleHoleOptics ? WorldSinglePolarization() : 0;
    return haze || ray.Observation.Polarization != 0;
}

// frame 是自旋轴朝上的 KS 标架。输入屏幕方向 view，同时更新方向和光子的协变动量。
// 返回新方向的尺度。类空镜头固定 U 分量，保持原来的分片和接收能量。
float RefractSingleCamera(inout BlackHoleRay ray, mat4 frame, float chargeSquared, inout vec3 view)
{
    float a = 0.5 * SingleSpin;
    float q2 = 0.25 * chargeSquared;
    bool space = Scene.CausalSign > 0;
    vec4 timeAxis = space ? frame[3] : frame[0];
    vec4 back = space ? frame[0] : frame[3];
    vec4 right = frame[1], up = frame[2];
    vec4 sight = view.x * right + view.y * up + view.z * back;

    SetSingleParameters(SingleSpin, chargeSquared, SingleMassSol, Scene.Quality, 0,
                        ray.Extension, ray.Grid, ray.Debug, ray.FadeRadius);
#if !NPGS_BH_LEGACY_MATERIALS
    InitializeAccretionPhysics();
#endif
    vec3 diagnostic;
    vec3 delta = SingleHazeDeflection(ray.Event.xyz, normalize((sight - timeAxis).xyz),
                                      SingleAnimationTime, a, q2, iHeatHaze, ray.Debug == 1, diagnostic);
    ray.AccumColor.rgb += WorldSingleOverlayScale() * diagnostic;
    if (all(equal(delta, vec3(0.0)))) return 1.0;

    vec3 d = view + vec3(dot(delta, right.xyz), dot(delta, up.xyz),
                         space ? 0.0 : dot(delta, back.xyz)) / Scene.CameraEnergyScale;
    float scale = space ? length(d) : 1.0;
    view = normalize(d);
    sight = view.x * right + view.y * up + view.z * back;
    ray.Covector = WorldSingleCameraCovector(scale * (timeAxis - sight));
    return scale;
}

// 把相机右轴和上轴投到扰动后的波面，求两组 Walker-Penrose 常数。
// camera 为真时标架在相机所在的 KS 图中，其余光线从平直区入射。
void SetSinglePolarization(inout BlackHoleRay ray, mat4 frame, float chargeSquared, vec3 view, bool camera)
{
    if (camera && Scene.CameraPenrose != mat3x4(0.0))
    {
        // K 为标架中的反对称形式。将 k = e0 - v 和 f_i = e_i - v_i v 代入 K(k, f_i)。
        vec4 x = Scene.CameraPenrose[0], y = Scene.CameraPenrose[1], z = Scene.CameraPenrose[2];
        vec2 kv = view.x * x.xy + view.y * y.xy + view.z * z.xy;
        ray.PolarizationX = (x.xy - view.x * kv + view.y * z.zw - view.z * y.zw) / length(view.yz);
        ray.PolarizationY = (y.xy - view.y * kv + view.z * x.zw - view.x * z.zw) / length(view.xz);
        return;
    }

    // 从域外入射时在各自的入射点缩并；未记录 CameraPenrose 的旧快照沿用相机标架。
    float a = 0.5 * SingleSpin;
    float q2 = 0.25 * chargeSquared;
    vec4 right = frame[1], up = frame[2];
    vec4 sight = view.x * right + view.y * up + view.z * frame[3];
    vec4 fx = (right - view.x * sight) / (Scene.CameraEnergyScale * length(view.yz));
    vec4 fy = (up - view.y * sight) / (Scene.CameraEnergyScale * length(view.xz));
    vec4 fxDown = camera ? WorldSingleCameraCovector(fx) : vec4(fx.xyz, -fx.w);
    vec4 fyDown = camera ? WorldSingleCameraCovector(fy) : vec4(fy.xyz, -fy.w);
    float r = KerrSchildRadius(ray.Event.xyz, a, ray.Side);
    ray.PolarizationX = GetWalkerPenrose(ray.Event, ray.Covector, fxDown, a, q2, r);
    ray.PolarizationY = GetWalkerPenrose(ray.Event, ray.Covector, fyDown, a, q2, r);
}
