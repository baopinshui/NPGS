#include "WorldSurface.h"
#include "WorldVisibility.h"

#include <stdexcept>

namespace Npgs::World
{
FWorldSurfacesGpu MakeWorldSurfaces(const FWorldScene& Scene, const FWorldObserver& Observer,
                                  const FWorldSceneGpu& Camera, double FrameTimeSeconds)
{
    const auto& P = Scene.GetParameters();
    auto Snapshot = Scene.Evaluate(FrameTimeSeconds, FrameTimeSeconds);
    auto Parameters = SceneParameterCast<double>(Camera);
    FWorldSurfacesGpu Result;
    for (const auto& Object : Snapshot.Objects)
    {
        bool Cloud = Object.Material == EFlatMaterial::Nebula;
        if (Object.Kind == EObjectKind::SingleBlackHole || Object.Kind == EObjectKind::BinaryBlackHole)
        {
            continue;
        }
        if (!(Object.QueryRadiusMeters > 0.0)) continue;
        if (Cloud && !(Object.Emission.x > 0.0 || Object.ExtinctionPerMeter > 0.0)) continue;
        if (Result.Count >= int(MaximumWorldSurfaces))
        {
            throw std::length_error("World surface test packet capacity exceeded");
        }
        auto& Target = Result.Objects[Result.Count++];
        // CPU 先以 double 求世界差，再上传相机相对位置；四维分量不乘镜头旋转。
        glm::dvec3 Relative = (Object.Motion.PositionMeters - Observer.Event.PositionMeters) / P.HoleRadiusMeters;
        glm::dvec3 Center = glm::dvec3(Camera.CameraEvent) + Relative;
        glm::dvec3 Velocity = Object.Motion.VelocityMetersPerSecond / SpeedOfLight;
        Target.Position = glm::vec4(Relative, 0.0);
        Target.PositionLow = glm::vec4(Relative - glm::dvec3(Target.Position), 0.0);
        Target.Velocity = glm::vec4(Velocity, 0.0);
        Target.Emission = glm::vec4(Object.Emission, 0.0);
        Target.Radius = float(Object.LengthUnitMeters / P.HoleRadiusMeters);
        Target.Material = Object.Material;
        Target.Extinction = float(Object.ExtinctionPerMeter * P.HoleRadiusMeters);
        Target.Temperature = float(Object.Temperature);
        Target.Density = float(Object.Density);
        if (Target.Material == EFlatMaterial::Giant)
        {
            double Rate = GiantAnimationInputRate(Object.LengthUnitMeters, Object.Temperature);
            Target.MaterialTime = float((double(Camera.MaterialSecondsHigh) + Camera.MaterialSecondsLow) * Rate);
            Target.MaterialTimeRate = float(Rate * Scene.TimeUnitSeconds());
        }
        Target.Id = int(Object.Id);
        auto System = Scene.Catalog() ? Scene.Catalog()->FindSystem(Object.Id) : nullptr;
        double Delay = Scene.Catalog() && (System || Scene.Catalog()->Find(Object.Id))
            ? (Scene.Catalog()->Observation().Time - Scene.Catalog()->ResolveObservedSystem(Object.Id).Time).ToDouble() : 0.0;
        float DelayHigh = float(Delay);
        Target.ObservationClock = {DelayHigh, float(Delay - double(DelayHigh)), 0.0f, 0.0f};
        Target.ObservationSystem = System ? System->Id : Object.Id;
        FScreenRegion Region;
        if (FindWorldSphereRegion(Parameters, Center, Velocity, float(Object.QueryRadiusMeters / P.HoleRadiusMeters), Region))
        {
            Target.ScreenBounds = glm::vec4(Region.X, Region.Y, Region.X + Region.Width, Region.Y + Region.Height);
        }
    }
    return Result;
}
}
