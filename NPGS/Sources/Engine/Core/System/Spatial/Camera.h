#pragma once

namespace Npgs { struct FSceneSnapshotAccess; }

#define GLM_FORCE_DEPTH_ZERO_TO_ONE
#include <algorithm>
#include <cmath>
#include <functional>
#include <limits>
#include <glm/glm.hpp>
#include <glm/gtc/quaternion.hpp>

#include "Engine/Core/Base/Base.h"

_NPGS_BEGIN
_SYSTEM_BEGIN
_SPATIAL_BEGIN

constexpr glm::vec3 kPosition    = glm::vec3(0.0f);
constexpr float     kSensitivity = 0.05f;
constexpr float     kSpeed       = 0.00000025f;
constexpr float     kZoom        = 60.0f;

class FCamera
{
    friend struct Npgs::FSceneSnapshotAccess;
public:
    enum class EMovement
    {
        kForward,
        kBack,
        kLeft,
        kRight,
        kUp,
        kDown,
        kRollLeft,
        kRollRight
    };

    enum class EVectorType
    {
        kPosition,
        kFront,
        kUp,
        kRight
    };

public:
    FCamera() = delete;
    FCamera(const glm::vec3& Position = kPosition, float Sensitivity = kSensitivity, float Speed = kSpeed, float Zoom = kZoom);

    ~FCamera() = default;

    void ProcessKeyboard(EMovement Direction);
    void ProcessMouseMovement(double OffsetX, double OffsetY);
    void ProcessMouseScroll(double OffsetY);
    void ProcessOrbital(double OffsetX, double OffsetY);
    void ProcessTimeEvolution(double DeltaTime, float MovementMultiplier = 1.0f);
    void ProcessModeChange();
    void EnterOrbitMode();
    void ProcessSwayMovement(double OffsetX, double OffsetY);
    void ResetSway();
    void TeleportOrbit(float Yaw, float Pitch);
    void SetOrbitView(double Distance, float LookYaw, float LookPitch);
    void SetOrientation(const glm::quat& Orientation);
    void SetCameraVector(EVectorType Type, const glm::vec3& NewVector);
    void SetCameraMode(bool bIsOrbiting);
    void SetOrbitMode(bool bAllowCrossRotZenith);
    void SetTargetOrbitCenter(glm::dvec3 Center);
    using FSurfaceHeight = std::function<double(const glm::dvec3&)>;
    void SetOrbitSurface(double Radius, double PolarRatio, const glm::dvec3& Axis, double Clearance,
        FSurfaceHeight RelativeHeight = {});
    void SetTargetOrbitAxis(glm::vec3 Axis);
    void SetOrbitDistance(double Distance);
    void SetMovementSpeed(float Speed);
    void TranslateFrame(const glm::dvec3& Displacement);
    void ScaleFrame(double Scale);
    void SetFov(float Fov);
    void SetRotationSmoothCoefficient(float RotationSmoothCoefficient);
    float getRotationSmoothCoefficient();
    float GetFov() const;
    double GetTargetOrbitDistance() const;
    const glm::dvec3& GetPrecisePosition() const { return _Position; }
    const glm::quat& GetOrientation() const;
    const glm::quat& GetOrbitOrientation() const;
    glm::vec3 GetCameraVector(EVectorType Type) const;
    glm::mat4x4 GetViewMatrix() const;
    glm::mat4x4 GetProjectionMatrix(float WindowAspect, float Near) const;
    float GetCameraZoom() const;
    bool GetCameraMode() const;

private:
    void ProcessRotation(float Yaw, float Pitch, float Roll);
    void UpdateVectors();
    glm::quat CalculateToAxisRotate();
    double OrbitSurfaceDistance() const;
    double DecodeOrbitDistance(double Coordinate) const;

private:
    glm::quat _Orientation;
    glm::quat _OrbitCameraToWorld{1.0f, 0.0f, 0.0f, 0.0f}; // 不含摆头的绕转姿态，极点保留经向。
    glm::dvec3 _Position;
    glm::vec3 _Front;
    glm::vec3 _Up;
    glm::vec3 _Right;
    glm::vec3 _WorldUp;
    glm::vec3 _InputTranslationVector{ 0.0f };
    float     _InputRollValue{ 0.0f };
    glm::vec2 _InputOrbitAxis{ 0.0f, 0.0f };

    float     _ObjectiveSwayYaw{ 0.0f };
    float     _ObjectiveSwayPitch{ 0.0f };
    float     _CurrentSwayYaw{ 0.0f };
    float     _CurrentSwayPitch{ 0.0f };

    glm::vec3 _AxisDir;
    glm::vec3 _ObjectivetAxisDir;
    glm::dvec3 _OrbitalCenter;
    glm::dvec3 _ObjectivetOrbitalCenter;
    double    _Theta;
    float     _Phi;
    double    _DistanceToOrbitalCenter;
    double    _ObjectivetTargetDistanceToOrbitalCenter;
    double    _OrbitSurfaceRadius = 0.0;
    double    _OrbitSurfacePolarRatio = 1.0;
    double    _OrbitSurfaceClearance = 0.0;
    glm::dvec3 _OrbitSurfaceAxis{0.0, 1.0, 0.0};
    FSurfaceHeight _OrbitSurfaceHeight; // 导航派生数据；输入局部轴方向，输出相对赤道半径的密度坐标高度。

    float     _RotationSmoothCoefficient;
    float     _OrbitDistanceRotationSmoothCoefficient;
    float     _OrbitCenterChangeSmoothCoefficient;
    float     _OrbitAxisChangeSmoothCoefficient;
    float     _RollSmoothCoefficient; // 到位特征时间3秒
    float     _Sensitivity;
    float     _Speed;
    float     _Zoom;
    float     _ObjectivetOffsetX;
    float     _ObjectivetOffsetY;
    float     _ObjectiveRoll{ 0.0f };

    float     _OffsetX;
    float     _OffsetY;
    float     _TimeSinceModeChange;
    bool      _bIsOrbiting;
};

_SPATIAL_END
_SYSTEM_END
_NPGS_END

#include "Camera.inl"
