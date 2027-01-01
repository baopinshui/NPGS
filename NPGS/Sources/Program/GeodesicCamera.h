#pragma once

namespace Npgs { struct FSceneSnapshotAccess; }

#include <functional>
#include <array>
#include "GeodesicTrace.h"
#include <glm/glm.hpp>
#include <glm/gtc/quaternion.hpp>

namespace Npgs
{
// 单洞自旋轴为 Y，质量单位为 Rs/2。盘内 y=0 归上侧，穿盘时同步切换 Sheet。
struct FKerrPoint
{
    double R, Mu, Sigma;
    glm::dvec3 Null;
    glm::dvec3 Gradient;

    glm::dmat4 ChangeFactor(double FromMinusTo) const;
};
FKerrPoint KerrPoint(const glm::dvec3& X, double A, double Sheet, bool Outgoing);

// 在单洞局部 KS 系中，按光学标架的列序给出 (W,E) 和 dr/dλ。
bool BuildKerrRayFrame(const glm::dvec3& Position, double A, double Q2, double Sheet, bool Outgoing,
                       const glm::dmat4& Frame, glm::mat4& AngularEnergy, glm::vec4& Radial);

// 输入相机在本洞 KS 图中的位置、度规参数 (l, f) 和光学标架，返回六个 Walker-Penrose 分量。
glm::mat3x4 BuildKerrPolarizationFrame(const glm::dvec3& Position, double A, const glm::dvec4& Kerr,
                                        const glm::dmat4& Frame, double OpticalScale);

class FGeodesicCamera
{
    friend struct Npgs::FSceneSnapshotAccess;
public:
    struct FGeometry
    {
        bool Ready = true;
        glm::dmat4 Covariant{1.0};
        glm::dmat4 Inverse{1.0};
        std::array<glm::dmat4, 4> CovariantDerivative{};
        glm::dmat4 Field{0.0}; // F_{μν}，虚荷时存 F/i。
        double Distance = 1.0;
        double ExplicitStep = 0.0; // 非零时使用显式推进，数值为允许的最大参数步长。
    };
    // 非单洞场景仅提供度规；推进、推力、镜头和手动桥接仍走本相机。
    std::function<FGeometry(const glm::dvec4&)> Geometry;
    void SetFrame(const glm::dvec4& Event, const glm::dmat4& Frame, int Sign);
    void Teleport(double x, double y, double z, double t, double vx, double vy, double vz, double a, double Q);
    void ApplyRapidity(double Rapidity, bool AlongLook, const glm::quat& Orientation, double a, double Q);
    void Advance(double DeltaProperTime, double a, double Q);
    void AdvanceFrame(double DeltaProperTime, double RealSeconds, double a, double Q);
    void AdvanceBridge(double RealSeconds);
    // ∂t 类时时为实测速率，否则只作跨越参数。纯类空平面没有实的纵向速度，返回 NaN。
    double LocalSpeed(double a, double Q, bool* HasStaticObserver = nullptr);
    bool InBridgeBand(double Speed) const;
    bool StartCausalBridge(double a, double Q);
    glm::dvec4 Tangent() const;
    glm::dmat4 OpticalFrame() const; // 当前 U、E_x、E_y、E_z；桥接中共同乘 OpticalScale。
    glm::dmat4 OpticalFrame(const glm::dmat4& Body) const;
    glm::dmat4 CameraBaseFrame() const;
    glm::dmat4 KerrCameraBaseFrame(double A, double Q2) const;
    bool CameraRayData(double a, double Q, glm::mat4& AngularEnergy, glm::vec4& Radial);
    glm::dvec4 CameraBoostAxis() const;
    glm::dmat4 CameraView(const glm::quat& Orientation) const;
    glm::dvec4 CameraProjection() const;
    glm::dvec4 LookRay(const glm::quat& Orientation) const;
    double OpticalScale() const;
    int CurrentCausalSign() const;
    bool IsPastDirected() const { return CurrentCausalSign() == -1 && FrameTimeSign() < 0.0; }
    glm::dmat3 ViewAxes(const glm::quat& Orientation) const;
    glm::dvec3 ThrustCoefficients(const glm::vec3& Input, const glm::quat& Orientation) const;
    bool UsesSpacelikeView() const { return (BridgeActive && BridgeElapsed >= 0.5 ? -CausalSign : CausalSign) == 1; }
    void LookSpacelike(double Right, double Up);
    void RollSpacelike(double Angle);
    void ResetSpacelikeView(int Chart);
    bool SetSpacelikeMode(int Mode);

    // Optional diagnostics; only committed steps and actual chart changes are emitted.
    std::function<void(const FGeodesicTraceEvent&)> DebugTrace;

    double State[20]{};
    bool IsOutgoing = false;
    double UniverseSign = 1.0;
    double ProperAcceleration[3]{};
    double CameraCharge = 0.0;
    double ProperTime = 0.0;
    double ElectricCharge = 0.0;
    double MagneticCharge = 0.0;
    bool ImaginaryCharges = false;
    double ChargeSquared(double Q) const { return (ImaginaryCharges ? -1.0 : 1.0) * Q * Q; }
    void RebindKerrCharge(double A, double OldQ2, double NewQ2);
    void SetChargeMode(bool Imaginary, double a, double Q);
    void SetMassSign(double Sign, double a, double Q);
    double MassSign = 1.0; // UniverseSign 始终为 Shader 翻转质量符号后的有效径向分支。
    int CausalSign = -1; // U²；类空时 E_z 为类时轴，E_x、E_y 为类空轴。
    bool IntegrationFailed = false;
    bool GeometryPending = false;
    double UnadvancedTime = 0.0;
    bool StopAtInnerHorizon = false;
    bool ReachedInnerHorizon = false;
    int UniverseOffset = 0; // 本次 Advance 中跨越 II 上边界的有符号次数。
    int SpacelikeMode = 0; // A：紧致方向；B：有限 SO+(1,2)。
    int SpacelikeChart = 1;
    bool ViewLimit = false;
    glm::dmat3 CompactView{1.0}; // 右、上、中心，分量为 (N1,N2,U)。
    glm::dmat3 LorentzView{1.0}; // 右、上、类时轴，分量为 (N1,N2,T)。
    glm::dmat3 ViewCorrection{1.0};
    glm::quat ViewOrientation{1.0f, 0.0f, 0.0f, 0.0f};
    bool BridgeActive = false;
    double BridgeElapsed = 0.0;
    static constexpr double BridgeDuration = 1.0; // 现实秒，与固有时和时间倍率无关。
    double BridgeBand = 0.01;
    double GlobalTimeOrientation = 1.0; // 全局未来相对类时轴（类时 U／类空 E_z）的符号。

    int AdvanceNavigation(const glm::dvec4& Start, const glm::dvec4& End, double A, double Q2, bool Static);
    double GetIntermediateSign(const double StartX[4], const double CurrentX[4], double CurrentSign, double a);
    void ComputeMetric(const double X[4], double a, double Q, double fade, double signR, bool isOut,
                       double g_down[4][4], double g_up[4][4], double& r_out);
    void ComputeChristoffel(const double X[4], double a, double Q, double fade, double signR, bool isOut,
                            double Gamma[4][4][4], double (*F_down)[4] = nullptr, double (*g_up_out)[4] = nullptr,
                            double (*dg_out)[4][4] = nullptr);
    void EvaluateDerivatives(const double Y[20], double a, double Q, double fade, double signR, bool isOut,
                             double dY[20], bool Momentum = false);
    void GramSchmidt(double Y[20], double a, double Q, double fade, double signR, bool isOut,
                     bool NormalizeVelocity = true);
    void TransformKS(double X[4], double P[4], double signR, double M, double a, double Q, bool out_to_in);
    void ChangeIndex(double V[4], const double g[4][4]);
    void CheckAndSwitchCoords(double Y[20], double a, double Q, double fade, double& signR, bool& isOut);
    void InitializeGeodesicState(glm::vec3 pos, glm::vec3 vel, double a, double Q);
    bool StepGauss(double dtau, double a, double Q);
    bool InnerHorizonOffset(const double Start[20], const double End[20], double StartSign,
                            double EndSign, double a, double Q, int& Offset, double Azimuth = 0.0);

private:
    // 从 State 派生。高速绕转时避免每帧从约 10⁵ 的笛卡尔分量相减恢复 E 和 L。
    struct FAxialStep
    {
        double Source[20]{}, Y[20]{};
        double Spin = 0.0, Charge2 = 0.0, Sheet = 1.0;
        bool Outgoing = false, Valid = false;

        bool Matches(const FGeodesicCamera& Camera, double A, double Q2) const;
        void Bind(const FGeodesicCamera& Camera, double A, double Q2);
        bool SwitchChart(const double* Target);
    } Axial;
    bool IntegrateGauss(double dtau, double a, double Q, bool UseAxial);
    bool StepMidpoint(double dtau, double a, double Q);
    std::uint64_t _TraceSerial = 0;
    void NotifyTraceReset(double a, double Q);
    glm::dmat4 BridgeEndBasis{1.0};
    double BridgeFraction() const;
    double FrameTimeSign() const;
    void BuildSpacelikeFrame(double a, double Q);
    void FinishCausalBridge();
};
} // namespace Npgs
