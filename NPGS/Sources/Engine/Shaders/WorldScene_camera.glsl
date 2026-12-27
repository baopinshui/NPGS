#include "Common/Observation.glsl"
#include "WorldScene_lens.glsl"

#ifndef NPGS_WORLD_CAMERA
#define NPGS_WORLD_CAMERA

// 只从上传的光学四标架生成光线；此处不定义观者或执行物体换系。
WorldRay MakeCameraRay(vec2 pixel, vec2 resolution, float fov, vec4 event, mat4 frame, int causalSign)
{
    WorldRay ray;
    ray.Event = event;
    ray.EventLow = vec4(0.0);
    ray.Radiance = vec3(0.0);
    ray.Transmittance = vec3(1.0);
    ray.Status = 1;
    ray.Crossings = 0;
    ray.FirstObject = 0;
    ray.ObservationSystem = 0u;
    WorldObservationSystem = 0u;
    ray.UniverseOffset = -Scene.CameraTopology.z;
    ray.SpaceSide = Scene.CameraTopology.x != 0 ? Scene.CameraTopology.y : 1;
    ray.EnergySign = Scene.CameraTopology.x != 0 ? WorldObserverEnergySign() : 0;
    ray.SourceAngularWidth = 0.0;
    ray.PathTurn = vec4(0.0);
    ray.FlatLine.Origin = ray.Event;
    ray.FlatLine.OriginLow = ray.EventLow;
    ray.FlatLine.Valid = true;
    vec3 direction = WorldLensDirection(pixel, resolution, fov, causalSign);
    if (causalSign < 0)
    {
        ray.Momentum = frame[0] - direction.x * frame[1]
            - direction.y * frame[2] - direction.z * frame[3];
        ray.ObserverEnergy = 1.0;
    }
    else
    {
        // 类空 U 与后三根镜头轴在 CPU 作共形 Lorentz 混合，允许零范数窗口极限。
        ray.Momentum = frame[3] - direction.x * frame[1]
            - direction.y * frame[2] - direction.z * frame[0];
        ray.ObserverEnergy = abs(direction.z);
    }
    if (Scene.CameraRayBoost.w > 0.0)
    {
        mat3 rotation = mat3(Scene.CameraRayRotation);
        vec2 transverse;
        float plusCoefficient;
        float minusCoefficient;
        if (causalSign < 0)
        {
            vec3 local = rotation * direction;
            transverse = -local.xy;
            float square = dot(transverse, transverse);
            plusCoefficient = local.z > 0.0 ? square / (1.0 + local.z) : 1.0 - local.z;
            minusCoefficient = local.z < 0.0 ? square / (1.0 - local.z) : 1.0 + local.z;
        }
        else
        {
            vec3 back = rotation[2];
            float signZ = back.z < 0.0 ? -1.0 : 1.0;
            vec3 screen = direction.x * rotation[0] + direction.y * rotation[1];
            float timeCoefficient = 1.0 - signZ * screen.z;
            float observerCoefficient = -direction.z * back.z;
            transverse = -timeCoefficient * back.xy - abs(back.z) * screen.xy;
            float square = dot(transverse, transverse);
            plusCoefficient = observerCoefficient < 0.0
                ? square / (timeCoefficient - observerCoefficient) : timeCoefficient + observerCoefficient;
            minusCoefficient = observerCoefficient > 0.0
                ? square / (timeCoefficient + observerCoefficient) : timeCoefficient - observerCoefficient;
        }
        // 先在速度轴中消去相消：两条未来零方向的权重均非负，近 c 的小系数由 CPU 提供。
        ray.Momentum = 0.5 * Scene.CameraRayBoost.x * plusCoefficient * Scene.CameraRayBasis[0]
            + 0.5 * Scene.CameraRayBoost.y * minusCoefficient * Scene.CameraRayBasis[3]
            + Scene.CameraRayBoost.z * (transverse.x * Scene.CameraRayBasis[1]
                                     + transverse.y * Scene.CameraRayBasis[2]);
    }
    ray.FlatLine.Momentum = ray.Momentum;
    if (any(isnan(ray.Momentum)) || any(isinf(ray.Momentum))
        || (!WorldSingleCamera(Scene.CameraDomain) && !(ray.Momentum.w > 0.0)))
    {
        ray.Status = -3;
    }
    return ray;
}

WorldRay WorldCameraRay(vec2 pixel)
{
    WorldRay ray = MakeCameraRay(pixel, Scene.Resolution, Scene.FovRadians, Scene.CameraEvent,
                         Scene.CameraFrame, Scene.CausalSign);
    // CPU 同时输出有限光学标架与尺度，避免在 float 中以两个大数之差恢复范数。
    ray.ObserverEnergy *= Scene.CameraEnergyScale;
    // 精确类光没有单位接收者；轴向零动量也是同一零能极限，不作失效粉色处理。
    if (Scene.CameraEnergyScale == 0.0
        && (any(notEqual(Scene.CameraFrame[0], vec4(0.0))) || any(notEqual(Scene.CameraFrame[3], vec4(0.0)))))
    {
        ray.Status = 0;
    }
    return ray;
}

WorldRay WorldFlatCameraRay(vec2 pixel)
{
    return WorldCameraRay(pixel);
}


#ifdef NPGS_WORLD_TRANSPORT
WorldRay WorldInitialRay(vec2 pixel)
{
    return WorldCameraRay(pixel);
}

// 片元和诊断工具的相机适配入口；场景传播本身只接收光线。
#ifndef NPGS_WORLD_LOCAL_KIND
WorldRay TraceWorldCamera(vec2 pixel)
{
    return TraceWorldScene(WorldInitialRay(pixel), Scene.CameraDomain);
}
#endif
#endif

#endif
