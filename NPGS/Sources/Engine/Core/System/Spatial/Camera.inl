#include "Camera.h"

#include <glm/gtc/matrix_transform.hpp>

_NPGS_BEGIN
_SYSTEM_BEGIN
_SPATIAL_BEGIN

NPGS_INLINE void FCamera::ProcessMouseScroll(double OffsetY)
{
    if (!_bIsOrbiting)
    {
        _Speed *= pow(1.2, OffsetY);

    }
    else
    {
        if (_OrbitSurfaceRadius > 0.0)
            _ObjectivetTargetDistanceToOrbitalCenter -= std::log(1.2) * OffsetY;
        else
            _ObjectivetTargetDistanceToOrbitalCenter *= std::pow(1.2, -OffsetY);
       
    }
}

NPGS_INLINE void FCamera::SetOrientation(const glm::quat& Orientation)
{
    _Orientation = Orientation;
    UpdateVectors();
}
NPGS_INLINE void FCamera::SetOrbitView(double Distance, float LookYaw, float LookPitch)
{
    SetOrbitDistance(Distance);
    _DistanceToOrbitalCenter = _ObjectivetTargetDistanceToOrbitalCenter;
    _CurrentSwayYaw = _ObjectiveSwayYaw = LookYaw;
    _CurrentSwayPitch = _ObjectiveSwayPitch = LookPitch;
    ProcessOrbital(0.0, 0.0);
}
NPGS_INLINE void FCamera::SetCameraMode(bool bIsOrbiting) {
    _bIsOrbiting = bIsOrbiting;
}
NPGS_INLINE void FCamera::SetTargetOrbitCenter(glm::dvec3 Center)
{
    _ObjectivetOrbitalCenter = Center;
    if (_OrbitSurfaceRadius > 0.0) _OrbitalCenter = Center;
}
NPGS_INLINE void FCamera::SetTargetOrbitAxis(glm::vec3 Axis)
{
    _ObjectivetAxisDir = glm::normalize(Axis);
}
NPGS_INLINE void FCamera::SetOrbitDistance(double Distance)
{
    _ObjectivetTargetDistanceToOrbitalCenter = _OrbitSurfaceRadius > 0.0
        ? std::log(std::max(Distance - OrbitSurfaceDistance(), std::numeric_limits<double>::min())) : Distance;
}
NPGS_INLINE void FCamera::SetMovementSpeed(float Speed)
{
    _Speed = Speed;
}
NPGS_INLINE void FCamera::TranslateFrame(const glm::dvec3& Displacement)
{
    // 平移参考原点时同时移动当前和目标中心，不改变原有平滑状态。
    _Position += Displacement;
    _OrbitalCenter += Displacement;
    _ObjectivetOrbitalCenter += Displacement;
}
NPGS_INLINE void FCamera::SetFov(float Fov)
{
    _Zoom = Fov;
}
NPGS_INLINE void FCamera::SetRotationSmoothCoefficient(float RotationSmoothCoefficient)
{
    _RotationSmoothCoefficient = RotationSmoothCoefficient;
}
NPGS_INLINE float FCamera::getRotationSmoothCoefficient()
{
    return _RotationSmoothCoefficient;
}
NPGS_INLINE double FCamera::GetTargetOrbitDistance() const
{
    return DecodeOrbitDistance(_ObjectivetTargetDistanceToOrbitalCenter);
}
NPGS_INLINE float FCamera::GetFov() const
{
    return _Zoom;
}
NPGS_INLINE const glm::quat& FCamera::GetOrientation() const
{
    return _Orientation;
}

NPGS_INLINE const glm::quat& FCamera::GetOrbitOrientation() const
{
    return _OrbitCameraToWorld;
}

NPGS_INLINE glm::mat4x4 FCamera::GetViewMatrix() const
{
   // return glm::lookAt(_Position, _Position + _Front, _Up);
    return glm::mat4_cast(_Orientation)* glm::translate(glm::mat4x4(1.0f), -glm::vec3(_Position));
}

NPGS_INLINE glm::mat4x4 FCamera::GetProjectionMatrix(float WindowAspect, float Near) const
{
    glm::mat4x4 Matrix = glm::infinitePerspective(glm::radians(_Zoom), WindowAspect, Near);
    return Matrix;
}

NPGS_INLINE float FCamera::GetCameraZoom() const
{
    return _Zoom;
}

NPGS_INLINE bool FCamera::GetCameraMode() const
{
    return _bIsOrbiting;
}

_SPATIAL_END
_SYSTEM_END
_NPGS_END
