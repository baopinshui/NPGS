#include "Application.h"
#include "BlackHoleRenderer.h"
#include <algorithm>
#include <cmath>
#include <limits>
#include "Engine/Core/Math/NumericConstants.h"

namespace Npgs
{
void FApplication::RecoverGeodesicOrbit()
{
    if (!_Settings.AutoOrbitOnGeodesicFailure || !_bGeodesicMode
        || (!_Geodesic.IntegrationFailed && !_Geodesic.ReachedInnerHorizon)) return;

    using Camera = System::Spatial::FCamera;
    // 标架中的镜头方向先还原到空间坐标；入轨只保留朝向，不继承失效的四速。
    auto Orientation = _FreeCamera->GetOrientation();
    glm::dvec3 Front(_Geodesic.LookRay(Orientation));
    glm::dvec3 Up((_Geodesic.OpticalFrame() * _Geodesic.CameraView(Orientation))[2]);
    double FrontLength = glm::length(Front);
    if (std::isfinite(FrontLength) && FrontLength > 1e-12)
    {
        Front /= FrontLength;
        glm::dvec3 Right = glm::cross(Front, Up);
        double RightLength = glm::length(Right);
        if (std::isfinite(RightLength) && RightLength > 1e-12)
        {
            Right /= RightLength;
            Up = glm::cross(Right, Front);
            _FreeCamera->SetOrientation(glm::quat(glm::conjugate(glm::quat_cast(glm::dmat3(Right, Up, -Front)))));
        }
    }
    _Geodesic.BridgeActive = false;
    std::fill(std::begin(_Geodesic.ProperAcceleration), std::end(_Geodesic.ProperAcceleration), 0.0);
    if (_World.Enabled)
    {
        auto Position = WorldCameraPosition();
        auto Nodes = _World.Scene.SelectionNodes(_World.TimeSeconds, _World.TimeSeconds);
        auto Target = World::PairId;
        double Nearest = std::numeric_limits<double>::infinity();
        double Radius = 0.0;
        for (const auto& Node : Nodes)
        {
            if (!Node.Selectable || Node.IsSystem || Node.Kind != World::EObjectKind::SingleBlackHole) continue;
            double Distance = glm::distance(Position, Node.Motion.PositionMeters);
            if (Distance < Nearest)
            {
                Target = Node.Id;
                Nearest = Distance;
                Radius = Node.RadiusMeters;
            }
        }
        if (!_BlackHoleDemo && _World.SingleCameraId != World::NoObject)
        {
            Target = _World.SingleCameraId;
            ResetSingleBranch();
        }
        FocusWorldTarget(Target);
        // 围绕终止位置最近的现存黑洞；仅抬高目标距离，当前位置仍由相机平滑移出。
        double MinimumDistance = 4.0 * Radius / _World.Scene.GetParameters().HoleRadiusMeters;
        _FreeCamera->SetOrbitDistance(std::max(_FreeCamera->GetTargetOrbitDistance(), MinimumDistance));
    }
    else
    {
        double Rs = 2.0 * std::abs(_Settings.BlackHoleArgs.BlackHoleMassSol) * kGravityConstant
            * kSolarMass / (kSpeedOfLight * kSpeedOfLight * kLightYearToMeter);
        glm::vec3 Position(Rs * glm::dvec3(_Geodesic.State[0], _Geodesic.State[1], _Geodesic.State[2]));
        _FreeCamera->SetCameraVector(Camera::EVectorType::kPosition, Position);
        _LastCameraWorldPos = Position;
        _Settings.BlackHoleArgs.UniverseSign = _Settings.MassSign() * _Geodesic.UniverseSign;
        if (_Settings.BlackHoleArgs.Whitehole == 1)
            _Settings.BlackHoleArgs.InWhichUniverse =
                ((_Settings.BlackHoleArgs.InWhichUniverse + _Geodesic.UniverseOffset) % 3 + 3) % 3;
        _HasLastRadius = false;
        _GameTime = _Geodesic.State[3] * Rs * kLightYearToMeter / kSpeedOfLight;
        _Settings.BlackHoleArgs.CameraVelocity = glm::vec4(0.0f);
        _Settings.BlackHoleArgs.CameraProjection = glm::vec4(0.0f);
        _Settings.BlackHoleArgs.ObserverMode = 0;
        _bGeodesicMode = false;
        _FreeCamera->EnterOrbitMode();
        _FreeCamera->ResetSway();
    }
    _Geodesic.ReachedInnerHorizon = false;
    _Geodesic.UnadvancedTime = 0.0;
    _Geodesic.IntegrationFailed = false;
    _Settings.BlackHoleArgs.BlendWeight = 1.0f;
}

void FApplication::UpdateShaderParameters()
{
    if (_World.Enabled)
    {
        UpdateWorldParameters();
        return;
    }
    bool chargeChanged = _Settings.BlackHoleArgs.Q2 != float(_Settings.ChargeSquared());
    SyncGeodesicParameters();
    _FreeCamera->SetFov(_Settings.Fov);

    float Rs = 2.0 * abs(_Settings.BlackHoleArgs.BlackHoleMassSol) * kGravityConstant / pow(kSpeedOfLight, 2) *
               kSolarMass / kLightYearToMeter;

    if (_bGeodesicMode)
    {
        double total_dtau = _DeltaTime * _TimeRate * kSpeedOfLight / Rs / kLightYearToMeter;
        _Geodesic.ViewOrientation = _FreeCamera->GetOrientation();
        _Geodesic.AdvanceFrame(total_dtau, _DeltaTime, _Settings.BlackHoleArgs.Spin * 0.5,
            std::sqrt(std::pow(_Settings.ElectricCharge, 2.0) + std::pow(_Settings.MagneticCharge, 2.0)) * 0.5);
        RecoverGeodesicOrbit();
    }

    _Settings.GameArgs.Resolution = glm::vec2(_WindowSize.width, _WindowSize.height);
    _Settings.GameArgs.FovRadians = glm::radians(_FreeCamera->GetCameraZoom());
    _Settings.GameArgs.Time = _RealityTime;
    _Settings.GameArgs.GameTime = _GameTime;
    _Settings.GameArgs.TimeDelta = static_cast<float>(_DeltaTime);
    _Settings.GameArgs.TimeRate = _TimeRate;
    _LastBlackHoleRelativePos = _Settings.BlackHoleArgs.BlackHoleRelativePosRs;
    _LastCameraRotation = _Settings.BlackHoleArgs.InverseCamRot;
    if (_FrameCount <= 10)
    {
        InitializeBlackHoleParameters(Rs);
    }
    else
    {
        _Settings.BlackHoleArgs.BlackHoleTime = _GameTime * kSpeedOfLight / Rs / kLightYearToMeter;
        _Settings.BlackHoleArgs.InverseCamRot = glm::mat4_cast(glm::conjugate(_FreeCamera->GetOrientation()));
        _Settings.BlackHoleArgs.BlackHoleRelativePosRs =
            glm::vec4(glm::vec3(_FreeCamera->GetViewMatrix() * glm::vec4(0.0f, 0.0f, -0.000f, 1.0f)) / Rs, 1.0);
        _Settings.BlackHoleArgs.BlackHoleRelativeDiskNormal =
            (glm::mat4_cast(_FreeCamera->GetOrientation()) * glm::vec4(0.0f, 1.0f, 0.0f, 0.0f));
        _Settings.BlackHoleArgs.BlackHoleRelativeDiskTangen =
            (glm::mat4_cast(_FreeCamera->GetOrientation()) * glm::vec4(1.0f, 0.0f, 0.0f, 0.0f));
        _Settings.BlackHoleArgs.Q2 = static_cast<float>(_Settings.ChargeSquared());

        // 修正后的代码
        glm::vec3 posDiff =
            _FreeCamera->GetCameraVector(System::Spatial::FCamera::EVectorType::kPosition) - _LastCameraWorldPos;

        // 计算真实的无量纲物理速度 (v / c)
        // posDiff 的单位是光年，转成米后除以 (时间 * 光速)
        glm::vec3 currentDimVelocity =
            posDiff * (kLightYearToMeter / float(_LastDeltaTime * _TimeRate * kSpeedOfLight));

        // 平滑过渡
        _Settings.BlackHoleArgs.CameraVelocity +=
            float(1.0 - exp(-_DeltaTime / 0.1)) *
            (glm::vec4(currentDimVelocity, 0.0f) - _Settings.BlackHoleArgs.CameraVelocity);
        if (glm::any(glm::isnan(_Settings.BlackHoleArgs.CameraVelocity)) ||
            glm::any(glm::isinf(_Settings.BlackHoleArgs.CameraVelocity)))
        {
            _Settings.BlackHoleArgs.CameraVelocity = glm::vec4(0.0f);
        }
    }

    Rs = 2.0 * abs(_Settings.BlackHoleArgs.BlackHoleMassSol) * kGravityConstant / pow(kSpeedOfLight, 2) * kSolarMass /
         kLightYearToMeter;
    _Settings.BlackHoleArgs.BlendWeight =
        (1.0 - pow(0.5, (_DeltaTime) /
                            std::fmax(std::min((0.131 * 36.0 / (_Settings.GameArgs.TimeRate) * (Rs / 0.00000465)), 0.5),
                                      0.06)));
    if (!(abs(glm::quat((_LastCameraRotation - _Settings.BlackHoleArgs.InverseCamRot)).w - 0.5) < 0.001 * _DeltaTime ||
          abs(glm::quat((_LastCameraRotation - _Settings.BlackHoleArgs.InverseCamRot)).w - 0.0) < 0.001 * _DeltaTime) ||
        glm::length(glm::vec3(_LastBlackHoleRelativePos - _Settings.BlackHoleArgs.BlackHoleRelativePosRs)) >
            (glm::length(glm::vec3(_LastBlackHoleRelativePos)) - 1.0) * 0.006 * _DeltaTime ||
        chargeChanged || (!_bGeodesicMode && glm::length(_Settings.BlackHoleArgs.CameraVelocity) > 0.0001))
    {
        _Settings.BlackHoleArgs.BlendWeight = 1.0f;
    }
    if (!_World.Enabled && int(glfwGetTime()) < 1)
    {
        _FreeCamera->SetTargetOrbitAxis(glm::vec3(0., 1., 0.));
        _FreeCamera->SetTargetOrbitCenter(glm::vec3(0, 0, 0));
    } //else{ _FreeCamera->SetTargetOrbitAxis(glm::vec3(0., -1., -0.)); _FreeCamera->SetTargetOrbitCenter(glm::vec3(0.,0.0*5.586e-5f, 0));
    // }
    // _FreeCamera->ProcessMouseMovement(10, 0);

    if (_bGeodesicMode)
    {
        // 覆盖坐标与时间
        _Settings.BlackHoleArgs.BlackHoleRelativePosRs =
            glm::vec4(_Geodesic.State[0], _Geodesic.State[1], _Geodesic.State[2], _Geodesic.State[3]);
        _Settings.BlackHoleArgs.BlackHoleTime = _Geodesic.State[3];
        // 【修复点】：把积分器内部精确处理好的 _Geodesic.UniverseSign 赋给 _Settings.BlackHoleArgs，而不是反过来
        _Settings.BlackHoleArgs.UniverseSign = _Settings.MassSign()*_Geodesic.UniverseSign;

        // 设置 Shader 的读取标志
        _Settings.BlackHoleArgs.ObserverMode = -1;
        _Settings.BlackHoleArgs.iCamDataCoordisOutgoing = _Geodesic.IsOutgoing ? 1 : 0;
        // 机身、镜头与桥接 boost 分开传入；类空镜头的三轴始终在 U 正交补中。
        glm::dmat4 body = _Geodesic.KerrCameraBaseFrame(_Settings.BlackHoleArgs.Spin * 0.5,
                                                         _Settings.ChargeSquared() * 0.25);
        _Settings.BlackHoleArgs.iU_up = glm::vec4(body[0]);
        _Settings.BlackHoleArgs.ie1_up = glm::vec4(body[1]);
        _Settings.BlackHoleArgs.ie2_up = glm::vec4(body[2]);
        _Settings.BlackHoleArgs.ie3_up = glm::vec4(body[3]);
        glm::mat4 cameraView(_Geodesic.CameraView(_FreeCamera->GetOrientation()));
        glm::vec4 cameraProjection(_Geodesic.CameraProjection());
        if (_Geodesic.CameraRayData(_Settings.BlackHoleArgs.Spin*0.5,
            std::sqrt(std::pow(_Settings.ElectricCharge,2.0)+std::pow(_Settings.MagneticCharge,2.0))*0.5,
            _Settings.BlackHoleArgs.CameraRayFrame, _Settings.BlackHoleArgs.CameraRadialFrame))
            cameraProjection.w*=2.0f;
        glm::vec4 cameraTangent(_Geodesic.CameraBoostAxis());
        // 类空转头和桥接不一定改变头部四元数，仍需使旧画面失效。
        if (cameraView != _Settings.BlackHoleArgs.CameraView ||
            cameraProjection != _Settings.BlackHoleArgs.CameraProjection ||
            cameraTangent != _Settings.BlackHoleArgs.CameraVelocity)
            _Settings.BlackHoleArgs.BlendWeight = 1.0f;
        _Settings.BlackHoleArgs.CameraView = cameraView;
        _Settings.BlackHoleArgs.CameraProjection = cameraProjection;
        _Settings.BlackHoleArgs.CameraVelocity = cameraTangent;
        glm::mat4 headRot = glm::mat4_cast(glm::conjugate(_FreeCamera->GetOrientation()));

        // 保持 InverseCamRot 依然生效以兼容光线计算
        _Settings.BlackHoleArgs.InverseCamRot = headRot;
    }
    else
    {
        _Settings.BlackHoleArgs.CameraProjection = glm::vec4(0.0f);
        if (_Settings.BlackHoleArgs.ObserverMode == -1)
            _Settings.BlackHoleArgs.ObserverMode = 0;
    }

    glm::vec3 pos;
    Rs = 2.0 * abs(_Settings.BlackHoleArgs.BlackHoleMassSol) * kGravityConstant / pow(kSpeedOfLight, 2) * kSolarMass /
         kLightYearToMeter;

    if (_bGeodesicMode)
    {
        // 测地线状态是 Rs 单位，需转回世界单位
        pos = glm::vec3(_Geodesic.State[0], _Geodesic.State[1], _Geodesic.State[2]) * Rs;
    }
    else
    {
        pos = _FreeCamera->GetCameraVector(System::Spatial::FCamera::EVectorType::kPosition);
    }

    // 2. 物理参数准备
    float M = 0.5f * Rs;
    float a = _Settings.BlackHoleArgs.Spin * M; // 物理自旋 a
    float a2 = a * a;
    float Q2 = static_cast<float>(_Settings.ChargeSquared() * M * M);

    // 获取当前帧相机世界坐标及 UniverseSign 更新逻辑
    glm::vec3 currentPos = pos;
    if ((_LastCameraWorldPos.y < 0.0f) != (currentPos.y < 0.0f) && _FrameCount > 1)
    {
        float denom = _LastCameraWorldPos.y - currentPos.y;
        if (std::abs(denom) > 0)
        {
            float t = _LastCameraWorldPos.y / denom;
            float intersectX = _LastCameraWorldPos.x + t * (currentPos.x - _LastCameraWorldPos.x);
            float intersectZ = _LastCameraWorldPos.z + t * (currentPos.z - _LastCameraWorldPos.z);
            float rho2 = intersectX * intersectX + intersectZ * intersectZ;
            if (rho2 < a2)
            {
                // 【修复点】：仅当漫游模式时才在这里粗略判断穿环，测地模式已经由积分器自行完成了精准翻转
                if (!_bGeodesicMode)
                {
                    _Settings.BlackHoleArgs.UniverseSign *= -1.0f;
                }
            }
        }
    }
    _LastCameraWorldPos = currentPos;

    // 3. 从 KS 坐标求解 BL 半径 r
    float x2 = pos.x * pos.x;
    float y2 = pos.y * pos.y;
    float z2 = pos.z * pos.z;
    float R2 = x2 + y2 + z2;

    float b = R2 - a2;
    float c = a2 * y2;
    float radialDiscriminant = std::sqrt(b * b + 4.0f * c);
    float r2 = b >= 0.0f ? 0.5f * (b + radialDiscriminant) : 2.0f * c / (radialDiscriminant - b);
    float r = std::sqrt(r2) * _Settings.PhysicalSheet();

    // 4. 计算 Kerr-Newman 度规函数 f
    float sigma_times_r2 = r2 * r2 + a2 * y2;
    float f = ((2.0f * M * r - Q2) * r2) / sigma_times_r2;

    // 5. 计算视界半径
    float delta_discriminant = M * M - a2 - Q2;
    float horizon_outer = 0.0f;
    float horizon_inner = 0.0f;
    bool isNakedSingularity = delta_discriminant < 0.0f;

    if (!isNakedSingularity)
    {
        float sqrt_delta = std::sqrt(delta_discriminant);
        horizon_outer = M + sqrt_delta;
        horizon_inner = (a2 + Q2) / horizon_outer;
    }
    if (!_HasLastRadius)
    {
        _LastRadius = r;
        _HasLastRadius = true;
    } // 记录上一帧的 BL 半径 r
    // 测地线相机按积分子步的有向边界事件计数；漫游模式保留原径向约定。
    if (_bGeodesicMode && _Settings.BlackHoleArgs.Whitehole == 1)
    {
        int offset = _Geodesic.UniverseOffset;
        _Settings.BlackHoleArgs.InWhichUniverse =
            ((_Settings.BlackHoleArgs.InWhichUniverse + offset) % 3 + 3) % 3;
        if (offset != 0) _Settings.BlackHoleArgs.BlendWeight = 1.0f;
    }
    else if (!_bGeodesicMode && !isNakedSingularity && _Settings.BlackHoleArgs.Whitehole == 1)
    {
        // 漫游沿用径向约定；负半径同样计数，返回时撤销，边界本身归外侧。
        int offset = int(r < horizon_inner) - int(_LastRadius < horizon_inner);
        if (offset != 0)
        {
            _Settings.BlackHoleArgs.InWhichUniverse =
                ((_Settings.BlackHoleArgs.InWhichUniverse + offset) % 3 + 3) % 3;
            _Settings.BlackHoleArgs.BlendWeight = 1.0f;
        }
    }

    _LastRadius = r; // 逻辑判断完后更新 _LastRadius 供下一帧使用

    // 紧接着就是：
    // _Renderer->UploadParameters(_Settings.GameArgs, _Settings.BlackHoleArgs);

    // Capture regardless of UI visibility, AFTER the frame's scene index commit.
    CapturePenroseFrame();
    _Renderer->UploadParameters(_Settings.GameArgs, _Settings.BlackHoleArgs);
}

void FApplication::Update()
{
    if (_World.Enabled)
    {
        UpdateWorldClock();
        return;
    }
    _FreeCamera->SetRotationSmoothCoefficient(_Settings.CameraSmoothing);
    _FreeCamera->ProcessTimeEvolution(_DeltaTime);
    SyncGeodesicParameters();
    _CurrentTime = glfwGetTime();
    _LastDeltaTime = _DeltaTime;
    _DeltaTime = _CurrentTime - _LastFrameTime;
    _RealityTime += _DeltaTime;
    _GameTime += _TimeRate * _DeltaTime;
    _LastFrameTime = _CurrentTime;
    // Also capture free-camera motion / mode changes made by ProcessInput().
    CapturePenroseFrame();
    ++_FramesPerSecond;
    _FrameCount++;
    if (_CurrentTime - _PreviousTime >= 1.0)
    {
        glfwSetWindowTitle(_Window, (std::string(_WindowTitle) + " " + std::to_string(_FramesPerSecond)).c_str());
        _FramesPerSecond = 0;
        _PreviousTime = _CurrentTime;
    }
}
void FApplication::SyncGeodesicParameters()
{
    bool imaginary = _Settings.ImaginaryCharges == 1;
    if (_World.Enabled)
    {
        if (!_BlackHoleDemo || _DemoBinary) return;
        // 单洞演示的场源使用 Q/M、P/M，相机使用自身 q/m。单洞测地线使用局部 Rs 图。
        _World.Scene.SetCompactCharges(_World.Scene.ActiveBlackHole(), _Settings.ElectricCharge,
            _Settings.MagneticCharge, imaginary);
        _Settings.BlackHoleArgs.Q2 = float(_Settings.ChargeSquared());
        if (_bGeodesicMode && (_Geodesic.ImaginaryCharges != imaginary
            || _Geodesic.ElectricCharge != _Settings.ElectricCharge
            || _Geodesic.MagneticCharge != _Settings.MagneticCharge))
        {
            auto OldQ = 0.5 * std::hypot(_Geodesic.ElectricCharge, _Geodesic.MagneticCharge);
            if (auto Single = SingleCameraFrame())
                _Geodesic.RebindKerrCharge(Single->A, _Geodesic.ChargeSquared(OldQ), Single->Q2);
        }
        _Geodesic.ImaginaryCharges = imaginary;
    }
    else if (_bGeodesicMode)
    {
        _Geodesic.SetMassSign(_Settings.MassSign(), _Settings.BlackHoleArgs.Spin * 0.5,
                             std::hypot(_Settings.ElectricCharge, _Settings.MagneticCharge) * 0.5);
        _Geodesic.SetChargeMode(imaginary, _Settings.BlackHoleArgs.Spin * 0.5,
                                std::hypot(_Settings.ElectricCharge, _Settings.MagneticCharge) * 0.5);
    }
    else
        _Geodesic.ImaginaryCharges = imaginary;
    _Geodesic.ElectricCharge = _Settings.ElectricCharge;
    _Geodesic.MagneticCharge = _Settings.MagneticCharge;
    _Geodesic.CameraCharge = _Settings.CameraCharge;
}
void FApplication::InitializeBlackHoleParameters(float Rs)
{
    _Settings.BlackHoleArgs.InverseCamRot = glm::mat4_cast(glm::conjugate(_FreeCamera->GetOrientation()));
    _Settings.BlackHoleArgs.BlackHoleRelativePosRs =
        glm::vec4(glm::vec3(_FreeCamera->GetViewMatrix() *
                            glm::vec4(0.0 * _Settings.BlackHoleArgs.BlackHoleMassSol * kGravityConstant /
                                          pow(kSpeedOfLight, 2) * kSolarMass / kLightYearToMeter,
                                      0.0f, -0.000f, 1.0f)) /
                      Rs,
                  1.0);
    _Settings.BlackHoleArgs.BlackHoleRelativeDiskNormal =
        (glm::mat4_cast(_FreeCamera->GetOrientation()) * glm::vec4(0.0f, 1.0f, 0.0f, 0.0f));
    _Settings.BlackHoleArgs.BlackHoleRelativeDiskTangen =
        (glm::mat4_cast(_FreeCamera->GetOrientation()) * glm::vec4(1.0f, 0.0f, 0.0f, 0.0f));
    _Settings.BlackHoleArgs.CameraVelocity = glm::vec4(0.0f, 0.0f, 0.0f, 0.0f);

    _Settings.BlackHoleArgs.DEBUG = 0;

    _Settings.BlackHoleArgs.Prepass = 1;
    _Settings.BlackHoleArgs.Whitehole = 0;

    _Settings.BlackHoleArgs.InWhichUniverse = 0;
    _Settings.BlackHoleArgs.Grid = 0;
    _Settings.BlackHoleArgs.EnableHeatHaze = 0;
    _Settings.BlackHoleArgs.EnableShadowCulling = 0;
    _Settings.BlackHoleArgs.ObserverMode = 0;
    _Settings.BlackHoleArgs.Polarization = 0;
    _Settings.BlackHoleArgs.UseImageDisk = 0;

    _Settings.BlackHoleArgs.Quality = 1.0;
    _Settings.BlackHoleArgs.UniverseSign = 1.0;

    _Settings.BlackHoleArgs.BlackHoleTime = _GameTime * kSpeedOfLight / Rs / kLightYearToMeter;
    _Settings.BlackHoleArgs.BlackHoleMassSol = 1.49e7f;
    _Settings.BlackHoleArgs.Spin = 0.0f;
    _Settings.BlackHoleArgs.Q2 = static_cast<float>(_Settings.ChargeSquared());
    _Settings.BlackHoleArgs.Mu = 1.0f;
    _Settings.BlackHoleArgs.AccretionRate = (1e-12);
    _Settings.BlackHoleArgs.BackShiftMax = 1.5f;

    _Settings.BlackHoleArgs.DensestarsurfaceR = 0.0;
    InitializeDenseSurfaceParameters(_Settings.BlackHoleArgs);

    _Settings.BlackHoleArgs.InterRadiusRs = 0.0 * 200.0;
    _Settings.BlackHoleArgs.OuterRadiusRs = 0.0 * 25.0;
    _Settings.BlackHoleArgs.ThinRs = 0.75;
    _Settings.BlackHoleArgs.Hopper = 0.4;
    _Settings.BlackHoleArgs.Brightmut = 1.0;
    _Settings.BlackHoleArgs.Darkmut = 0.5;
    _Settings.BlackHoleArgs.Reddening = 0.3;
    _Settings.BlackHoleArgs.Saturation = 0.5;

    _Settings.BlackHoleArgs.BlackbodyIntensityExponent = 1.0;

    _Settings.BlackHoleArgs.RedShiftColorExponent = 1.0;
    _Settings.BlackHoleArgs.RedShiftIntensityExponent = 4.0;
    _Settings.BlackHoleArgs.ImageRotationSpeed = 0.00765619656 * (3.06 / 3.0);
    _Settings.BlackHoleArgs.PolarizationAngle = 0.0;
    _Settings.BlackHoleArgs.HeatHaze = 0.0;
    _Settings.BlackHoleArgs.BackgroundBrightmut = 2.0;

    _Settings.BlackHoleArgs.PhotonRingBoost = 0.0;
    _Settings.BlackHoleArgs.PhotonRingColorTempBoost = 0.0;
    _Settings.BlackHoleArgs.BoostRot = 0.0;
    _Settings.BlackHoleArgs.JetRedShiftIntensityExponent = 4.0;
    _Settings.BlackHoleArgs.JetBrightmut = 1.0;
    _Settings.BlackHoleArgs.JetSaturation = 0.0;
    _Settings.BlackHoleArgs.JetShiftMax = 3.0;
}
} // namespace Npgs
