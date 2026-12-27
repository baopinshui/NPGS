#include "GeodesicCamera.h"

#include <algorithm>
#include <cmath>

namespace Npgs
{
FKerrPoint KerrPoint(const glm::dvec3& X, double A, double Sheet, bool Outgoing)
{
    double A2 = A * A;
    double B = glm::dot(X, X) - A2;
    double Sigma = std::hypot(B, 2.0 * A * X.y);
    // Σ = 2r² - B。在盘内先解 μ²，再由 y=rμ 得到小根，避免相消和 0/0。
    double R, Mu;
    if (B < 0.0)
    {
        Mu = Sheet * (X.y < 0.0 ? -1.0 : 1.0) * std::sqrt(0.5 * (Sigma - B) / A2);
        R = X.y == 0.0 ? std::copysign(0.0, Sheet) : X.y / Mu;
    }
    else
    {
        R = Sheet * std::sqrt(0.5 * (B + Sigma));
        Mu = X.y / R;
    }
    double D = R * R + A2;
    double Dir = Outgoing ? -1.0 : 1.0;
    glm::dvec3 Null((Dir * R * X.x - A * X.z) / D, Dir * Mu, (Dir * R * X.z + A * X.x) / D);
    return {R, Mu, Sigma, Null, glm::dvec3(R * X.x, D * Mu, R * X.z) / Sigma};
}

glm::dmat4 FKerrPoint::ChangeFactor(double FromMinusTo) const
{
    // 同一 KS 主零方向下的精确等距映射，同步变换 U 和全部镜头轴。
    return glm::dmat4(1.0) + 0.5 * FromMinusTo
        * glm::outerProduct(glm::dvec4(Null, -1.0), glm::dvec4(Null, 1.0));
}

void FGeodesicCamera::SetFrame(const glm::dvec4& Event, const glm::dmat4& Frame, int Sign)
{
    for (int I = 0; I < 4; ++I)
    {
        State[I] = Event[I];
        for (int J = 0; J < 4; ++J) State[4 + 4 * J + I] = Frame[J][I];
    }
    CausalSign = Sign;
    IntegrationFailed = false;
    GeometryPending = false;
    UnadvancedTime = 0.0;
    BridgeActive = false;
    BridgeElapsed = 0.0;
    ProperTime = 0.0;
    TimeOrientation = GlobalTimeOrientation = 1.0;
    ViewCorrection = glm::dmat3(1.0);
    ResetSpacelikeView(1);
}

void FGeodesicCamera::NotifyTraceReset(double a, double Q)
{
    if (!DebugTrace) return;
    FGeodesicTraceEvent event;
    event.Kind = FGeodesicTraceEvent::EKind::Reset;
    for (int i=0;i<4;++i) event.Position[i][0]=event.End[i]=State[i];
    event.A=a; event.Q2=ChargeSquared(Q);
    event.StartSign=event.EndSign=UniverseSign;
    event.StartOutgoing=event.EndOutgoing=IsOutgoing;
    event.ParameterStart=event.ParameterEnd=ProperTime;
    event.CausalSign=CurrentCausalSign(); event.Serial=++_TraceSerial;
    DebugTrace(event);
}
namespace
{
constexpr double EPS = 1e-16;
glm::dmat4 Basis(const double* state)
{
    glm::dmat4 b(0.0);
    for (int j = 0; j < 4; ++j)
        for (int i = 0; i < 4; ++i) b[j][i] = state[4 + 4 * j + i];
    return b;
}
glm::dmat4 Metric(const double g[4][4])
{
    glm::dmat4 m(0.0);
    for (int i = 0; i < 4; ++i)
        for (int j = 0; j < 4; ++j) m[j][i] = g[i][j];
    return m;
}
glm::dvec4 ReferenceTime(const double g[4][4])
{
    // Kerr-Schild 的平直时间轴减去 f l^mu/2，任意 f 下范数均为 -1。
    return glm::dvec4(-0.5*g[0][3], -0.5*g[1][3], -0.5*g[2][3], 1.5+0.5*g[3][3]);
}
double NormalDot(glm::dvec3 a, glm::dvec3 b)
{
    return a.x*b.x+a.y*b.y-a.z*b.z;
}

glm::dmat3 CleanCompact(glm::dmat3 q)
{
    q[2]=glm::normalize(q[2]);
    q[0]=glm::normalize(q[0]-glm::dot(q[0],q[2])*q[2]);
    q[1]=glm::normalize(q[1]-glm::dot(q[1],q[2])*q[2]-glm::dot(q[1],q[0])*q[0]);
    return q;
}

bool CleanLorentz(glm::dmat3& j)
{
    // 超出有限精度可分辨的范围时保留旧姿态，反向拖动仍可返回。
    for(int k=0;k<3;++k) for(int i=0;i<3;++i)
        if(!std::isfinite(j[k][i]) || std::abs(j[k][i])>128.0) return false;
    double norm=-NormalDot(j[2],j[2]);
    if(!(norm>0.0)) return false;
    j[2]/=std::sqrt(norm);
    for(int k=0;k<2;++k)
    {
        j[k]+=NormalDot(j[k],j[2])*j[2];
        if(k==1) j[k]-=NormalDot(j[k],j[0])*j[0];
        norm=NormalDot(j[k],j[k]);
        if(!(norm>0.0)) return false;
        j[k]/=std::sqrt(norm);
    }
    return true;
}

}

glm::dvec4 FGeodesicCamera::ReferenceDirection(const double Down[4][4], const double Up[4][4]) const
{
    if (!Geometry) return ReferenceTime(Down);
    return -glm::dvec4(Up[0][3], Up[1][3], Up[2][3], Up[3][3]) / std::sqrt(-Up[3][3]);
}

double FGeodesicCamera::GetIntermediateSign(const double StartX[4], const double CurrentX[4], double CurrentSign,
                                            double a)
{
    if (Geometry) return CurrentSign;

    if ((StartX[1] < 0.0) != (CurrentX[1] < 0.0))
    {
        double t = StartX[1] / (StartX[1] - CurrentX[1]);
        double mix_x = StartX[0] + t * (CurrentX[0] - StartX[0]);
        double mix_z = StartX[2] + t * (CurrentX[2] - StartX[2]);
        double rho_cross = std::sqrt(mix_x * mix_x + mix_z * mix_z);
        if (rho_cross < std::abs(a))
        {
            return -CurrentSign;
        }
    }
    return CurrentSign;
}

int FGeodesicCamera::AdvanceNavigation(const glm::dvec4& Start, const glm::dvec4& End,
                                       double A, double Q2, bool Static)
{
    // 盘面按半开区间归属；掠过原点时只看弦与盘的交点，不看端点半径。
    double Side = UniverseSign;
    UniverseSign = GetIntermediateSign(&Start[0], &End[0], Side, A);
    if (Static) IsOutgoing = false;
    double D = 0.25 - (A * A + Q2);
    if (D < 0.0) return 0;
    double Outer = 0.5 + std::sqrt(D);
    double Inner = (A * A + Q2) / Outer;
    double R0 = KerrPoint(glm::dvec3(Start), A, Side, IsOutgoing).R;
    double R1 = KerrPoint(glm::dvec3(End), A, UniverseSign, IsOutgoing).R;
    if (Static) return int(R1 < Inner) - int(R0 < Inner);

    // 自由轨迹可一帧穿越两层视界。按弦上的有向交点排序，视界间掉头不换区。
    struct FCrossing { double T; bool Inner, Inward; };
    std::array<FCrossing, 4> Events{};
    int Count = 0;
    glm::dvec3 X(Start), V(End - Start);
    auto Intersect = [&](double R, bool IsInner) {
        if (R == 0.0)
        {
            if (Side != UniverseSign && (R0 < 0.0) != (R1 < 0.0))
                Events[Count++] = {-X.y / V.y, IsInner, R1 < 0.0};
            return;
        }
        double R2 = R * R;
        glm::dvec3 W(1.0 / (R2 + A * A), 1.0 / R2, 1.0 / (R2 + A * A));
        double U = glm::dot(V * W, V), B = glm::dot(X * W, V), C = glm::dot(X * W, X) - 1.0;
        double Det = B * B - U * C;
        if (!(Det > 0.0 && U > 0.0)) return;
        double Root = -B - std::copysign(std::sqrt(Det), B);
        for (double T : {Root / U, C / Root})
        {
            if (T < 0.0 || T > 1.0) continue;
            glm::dvec4 Hit = glm::mix(Start, End, T);
            if (GetIntermediateSign(&Start[0], &Hit[0], Side, A) * R < 0.0) continue;
            bool Inward = R * (B + U * T) < 0.0;
            if ((T == 0.0 && !Inward) || (T == 1.0 && Inward)) continue;
            Events[Count++] = {T, IsInner, Inward};
        }
    };
    if (Outer != Inner) Intersect(Outer, false);
    Intersect(Inner, true);
    std::sort(Events.begin(), Events.begin() + Count,
              [](const auto& L, const auto& R) { return L.T < R.T; });
    int Offset = 0;
    for (int I = 0; I < Count; ++I)
    {
        const auto& E = Events[I];
        // 从 I 进 II 走内流坐标片，沿反向时间进上一 IV 走外流坐标片。内侧的顺序相反。
        // 暂停移动没有时间方向，沿用当前实际坐标片。
        if ((E.Inner != E.Inward || Outer == Inner) && End.w != Start.w)
            IsOutgoing = E.Inward == (End.w < Start.w);
        if (E.Inner && !IsOutgoing) Offset += E.Inward ? 1 : -1;
    }
    return Offset;
}

// Kerr-Schild 度规计算
void FGeodesicCamera::ComputeMetric(const double X[4], double a, double Q, double fade, double signR, bool isOut,
                                    double g_down[4][4], double g_up[4][4], double& r_out)
{
    if (Geometry)
    {
        auto G = Geometry(glm::dvec4(X[0], X[1], X[2], X[3]));
        GeometryPending = GeometryPending || !G.Ready;
        for (int I = 0; I < 4; ++I)
            for (int J = 0; J < 4; ++J)
            {
                g_down[I][J] = G.Covariant[J][I];
                g_up[I][J] = G.Inverse[J][I];
            }
        r_out = G.Distance;
        return;
    }

    auto Point = KerrPoint({X[0], X[1], X[2]}, a, signR, isOut);
    r_out = Point.R;
    double f = (Point.R - ChargeSquared(Q)) / Point.Sigma * fade;
    double lx = Point.Null.x, ly = Point.Null.y, lz = Point.Null.z;
    double l[4] = {lx, ly, lz, -1.0};
    double l_down_vec[4] = {lx, ly, lz, 1.0};
    double eta_down[4] = {1.0, 1.0, 1.0, -1.0};
    double eta_up[4] = {1.0, 1.0, 1.0, -1.0};
    for (int i = 0; i < 4; ++i)
    {
        for (int j = 0; j < 4; ++j)
        {
            g_down[i][j] = (i == j ? eta_down[i] : 0.0) + f * l_down_vec[i] * l_down_vec[j];
            g_up[i][j] = (i == j ? eta_up[i] : 0.0) - f * l[i] * l[j];
        }
    }
}
// 数值差分计算 Christoffel 符号
// 解析计算 Kerr-Schild 度规的克氏符 (无数值差分，极其稳定且高效)
void FGeodesicCamera::ComputeChristoffel(const double X[4], double a, double Q, double fade, double signR, bool isOut,
                                         double Gamma[4][4][4], double (*F_down)[4], double (*g_up_out)[4],
                                         double (*dg_out)[4][4])
{
    if (Geometry)
    {
        auto G = Geometry(glm::dvec4(X[0], X[1], X[2], X[3]));
        GeometryPending = GeometryPending || !G.Ready;
        for (int I = 0; I < 4; ++I)
            for (int J = 0; J < 4; ++J)
            {
                if (F_down) F_down[I][J] = G.Field[J][I];
                if (g_up_out) g_up_out[I][J] = G.Inverse[J][I];
                for (int K = 0; K < 4; ++K)
                {
                    if (dg_out) dg_out[I][J][K] = G.CovariantDerivative[I][K][J];
                    Gamma[I][J][K] = 0.0;
                    for (int L = 0; L < 4; ++L)
                        Gamma[I][J][K] += 0.5 * G.Inverse[L][I]
                            * (G.CovariantDerivative[J][L][K] + G.CovariantDerivative[K][L][J]
                                - G.CovariantDerivative[L][K][J]);
                }
            }
        return;
    }

    double x = X[0], y = X[1], z = X[2];
    double a2 = a * a;
    double Q2 = ChargeSquared(Q);
    auto Point = KerrPoint({x, y, z}, a, signR, isOut);
    double S = Point.Sigma, r = Point.R, r2 = r * r, Y = Point.Mu;
    double dr[4] = {Point.Gradient.x, Point.Gradient.y, Point.Gradient.z, 0.0};
    double f = (r - Q2) * fade / S;
    double df[4] = {0.0}, dSigma[3];
    for (int k = 0; k < 3; ++k)
    {
        dSigma[k] = 4.0 * r * dr[k] - 2.0 * X[k];
        df[k] = (fade * dr[k] - f * dSigma[k]) / S;
    }

    // 3. 计算类光矢量 l_down 及其空间偏导数 \partial_k l_\mu
    double dir = isOut ? -1.0 : 1.0;
    double inv_r2a2 = 1.0 / (r2 + a2);

    double l_down[4];
    l_down[0] = (dir * r * x - a * z) * inv_r2a2;
    l_down[1] = dir * Y;
    l_down[2] = (dir * r * z + a * x) * inv_r2a2;
    l_down[3] = 1.0;

    double dl_down[3][4] = {0.0}; // dl_down[k][mu] 表示 \partial_k l_\mu
    for (int k = 0; k < 3; ++k)
    {
        double dinv = -inv_r2a2 * inv_r2a2 * 2.0 * r * dr[k];

        // \partial_k l_0
        double term0 = dir * x * dr[k];
        if (k == 0)
            term0 += dir * r;
        if (k == 2)
            term0 -= a;
        dl_down[k][0] = term0 * inv_r2a2 + (dir * r * x - a * z) * dinv;

        // \partial_k l_1 (高度化简：利用 Kerr-Schild 恒等式极大消去 0/0 奇点)
        if (k == 0)
            dl_down[k][1] = -dir * Y * x / S;
        else if (k == 1)
            dl_down[k][1] = dir * r * (1.0 - Y * Y) / S;
        else if (k == 2)
            dl_down[k][1] = -dir * Y * z / S;

        // \partial_k l_2
        double term2 = dir * z * dr[k];
        if (k == 2)
            term2 += dir * r;
        if (k == 0)
            term2 += a;
        dl_down[k][2] = term2 * inv_r2a2 + (dir * r * z + a * x) * dinv;

        // \partial_k l_3 (l_3 恒为 1.0)
        dl_down[k][3] = 0.0;
    }

    // 4. 重建逆度规 g_up (g^{\mu\nu})
    double eta_up[4] = {1.0, 1.0, 1.0, -1.0};
    double l_up[4] = {l_down[0], l_down[1], l_down[2], -1.0};
    double g_up[4][4];
    for (int i = 0; i < 4; ++i)
    {
        for (int j = 0; j < 4; ++j)
        {
            g_up[i][j] = (i == j ? eta_up[i] : 0.0) - f * l_up[i] * l_up[j];
            if (g_up_out)
                g_up_out[i][j] = g_up[i][j]; // [新增]：允许导出逆度规
        }
    }

    // 5. 计算度规偏导数 \partial_k g_{\mu\nu}
    // 注意：因时空平稳，\partial_t g_{\mu\nu} = dg_down[3][mu][nu] = 0.0
    double dg_down[4][4][4] = {0.0};
    for (int k = 0; k < 3; ++k)
    {
        for (int mu = 0; mu < 4; ++mu)
        {
            for (int nu = 0; nu < 4; ++nu)
            {
                // g_down = \eta + f * l_mu * l_nu
                dg_down[k][mu][nu] =
                    df[k] * l_down[mu] * l_down[nu] + f * dl_down[k][mu] * l_down[nu] + f * l_down[mu] * dl_down[k][nu];
            }
        }
    }

    if (dg_out)
        for (int k = 0; k < 4; ++k)
            for (int i = 0; i < 4; ++i)
                for (int j = 0; j < 4; ++j) dg_out[k][i][j] = dg_down[k][i][j];

    // 6. 组装 Christoffel 符号
    for (int lambda = 0; lambda < 4; ++lambda)
    {
        for (int mu = 0; mu < 4; ++mu)
        {
            for (int nu = 0; nu < 4; ++nu)
            {
                double sum = 0.0;
                for (int rho = 0; rho < 4; ++rho)
                {
                    sum +=
                        0.5 * g_up[lambda][rho] * (dg_down[mu][rho][nu] + dg_down[nu][rho][mu] - dg_down[rho][mu][nu]);
                }
                Gamma[lambda][mu][nu] = sum;
            }
        }
    }

    if (F_down)
    {
        double F_unit_down[4][4];

        // 1. 先计算出 "单位电荷 (Q=1)" 对应的矢量势 P_unit
        double P_unit = -r * fade / S;
        double dP_unit[4] = {0.0};
        for (int k = 0; k < 3; ++k)
            dP_unit[k] = (-fade * dr[k] - P_unit * dSigma[k]) / S;

        for (int mu = 0; mu < 4; ++mu)
        {
            for (int nu = 0; nu < 4; ++nu)
            {
                // \partial_\mu A_\nu
                double d_mu_A_nu = 0.0;
                if (mu < 3)
                    d_mu_A_nu = dP_unit[mu] * l_down[nu] + P_unit * dl_down[mu][nu];

                // \partial_\nu A_\mu
                double d_nu_A_mu = 0.0;
                if (nu < 3)
                    d_nu_A_mu = dP_unit[nu] * l_down[mu] + P_unit * dl_down[nu][mu];

                // 单位电场张量: F^{(unit)}_{\mu\nu}
                F_unit_down[mu][nu] = d_mu_A_nu - d_nu_A_mu;
            }
        }

        // 2. 将单位电场张量升指标得到 F_unit^{\mu\nu} (为求 Hodge 对偶做准备)
        double F_unit_up[4][4] = {0.0};
        for (int mu = 0; mu < 4; ++mu)
        {
            for (int nu = 0; nu < 4; ++nu)
            {
                double sum = 0.0;
                for (int alpha = 0; alpha < 4; ++alpha)
                {
                    for (int beta = 0; beta < 4; ++beta)
                    {
                        sum += g_up[mu][alpha] * g_up[nu][beta] * F_unit_down[alpha][beta];
                    }
                }
                F_unit_up[mu][nu] = sum;
            }
        }

        // 3. 计算 Hodge 对偶，得到 "单位磁单极子场" star_F_unit
        // \star F_{\mu\nu} = 0.5 * \epsilon_{\mu\nu\rho\sigma} F_unit^{\rho\sigma}
        double star_F_unit_down[4][4];
        star_F_unit_down[0][1] = F_unit_up[2][3];
        star_F_unit_down[0][2] = -F_unit_up[1][3];
        star_F_unit_down[0][3] = F_unit_up[1][2];
        star_F_unit_down[1][2] = F_unit_up[0][3];
        star_F_unit_down[1][3] = -F_unit_up[0][2];
        star_F_unit_down[2][3] = F_unit_up[0][1];

        // 补全反对称矩阵的下三角与对角线
        star_F_unit_down[1][0] = -star_F_unit_down[0][1];
        star_F_unit_down[2][0] = -star_F_unit_down[0][2];
        star_F_unit_down[3][0] = -star_F_unit_down[0][3];
        star_F_unit_down[2][1] = -star_F_unit_down[1][2];
        star_F_unit_down[3][1] = -star_F_unit_down[1][3];
        star_F_unit_down[3][2] = -star_F_unit_down[2][3];

        for (int i = 0; i < 4; ++i)
            star_F_unit_down[i][i] = 0.0;

        // 4. 根据全局 Q 和 P 完美线性叠加，得到真正的电磁张量
        for (int mu = 0; mu < 4; ++mu)
        {
            for (int nu = 0; nu < 4; ++nu)
            {
                // 虚荷时保存 F/i 的实系数；与相机 iq 相乘的负号在运动方程中处理。
                F_down[mu][nu] = ElectricCharge * F_unit_down[mu][nu] + MagneticCharge * star_F_unit_down[mu][nu];
            }
        }
    }
}
void FGeodesicCamera::EvaluateDerivatives(const double Input[20], double a, double Q, double fade, double signR, bool isOut,
                                          double dY[20], bool Momentum)
{
    double Y[20];
    std::copy(Input, Input + 20, Y);
    double gd[4][4], gu[4][4], radius;
    ComputeMetric(Y, a, Q, fade, signR, isOut, gd, gu, radius);
    if (Momentum) ChangeIndex(Y + 4, gu);
    double dg[4][4][4];
    double Gamma[4][4][4];
    double F_down[4][4]; // [新增]
    double g_up[4][4];   // [新增]
    // 传入指针以索取附加几何量
    ComputeChristoffel(Y, a, Q, fade, signR, isOut, Gamma, F_down, g_up, Momentum ? dg : nullptr);

    for (int i = 0; i < 4; ++i)
        dY[i] = Y[4 + i]; // dx/dtau = u

    double a_Lorentz_up[4] = {0.0};
    double a_Lorentz_down[4] = {0.0};
    if (CameraCharge != 0.0)
    {
        double charge = ImaginaryCharges ? -CameraCharge : CameraCharge; // (iq)(iF) = -qF
        for (int mu = 0; mu < 4; ++mu)
            for (int nu = 0; nu < 4; ++nu)
                a_Lorentz_down[mu] += charge * F_down[mu][nu] * Y[4 + nu];

        for (int mu = 0; mu < 4; ++mu)
            for (int nu = 0; nu < 4; ++nu)
                a_Lorentz_up[mu] += g_up[mu][nu] * a_Lorentz_down[nu];
    }

    for (int i = 0; i < 4; ++i)
    {
        double sum = 0;
        for (int mu = 0; mu < 4; ++mu)
            for (int nu = 0; nu < 4; ++nu)
                sum -= Gamma[i][mu][nu] * Y[4 + mu] * Y[4 + nu];

        sum += ProperAcceleration[0] * Y[8 + i] + ProperAcceleration[1] * Y[12 + i] +
               ProperAcceleration[2] * Y[16 + i] + a_Lorentz_up[i];
        dY[4 + i] = sum;
        if (Momentum)
        {
            dY[4 + i] = a_Lorentz_down[i];
            for (int mu = 0; mu < 4; ++mu)
            {
                for (int nu = 0; nu < 4; ++nu)
                    dY[4 + i] += 0.5 * dg[i][mu][nu] * Y[4 + mu] * Y[4 + nu];
                for (int j = 0; j < 3; ++j)
                    dY[4 + i] += gd[i][mu] * ProperAcceleration[j] * Y[8 + 4 * j + mu];
            }
        }
    }

    for (int a_idx = 0; a_idx < 3; ++a_idx)
    { // 平移输运方程
        int offset = 8 + 4 * a_idx;

        double a_dot_E = ((CausalSign == 1 && a_idx == 2) ? -1.0 : 1.0) * ProperAcceleration[a_idx]; // 推力在局部标架的天然投影
        if (CameraCharge != 0.0)
        {
            // 加上洛伦兹力的标架投影部分
            for (int mu = 0; mu < 4; ++mu)
                a_dot_E += a_Lorentz_down[mu] * Y[offset + mu];
        }

        for (int i = 0; i < 4; ++i)
        {
            double sum = 0;
            for (int mu = 0; mu < 4; ++mu)
                for (int nu = 0; nu < 4; ++nu)
                    sum -= Gamma[i][mu][nu] * Y[4 + mu] * Y[offset + nu];

            sum -= CausalSign * Y[4 + i] * a_dot_E;
            dY[offset + i] = sum;
        }
    }
}
void FGeodesicCamera::GramSchmidt(double Y[20], double a, double Q, double fade, double signR, bool isOut,
                                   bool NormalizeVelocity)
{
    double gd[4][4], gu[4][4], radius;
    ComputeMetric(Y, a, Q, fade, signR, isOut, gd, gu, radius);
    auto dot = [&](const double* u, const double* v)
    {
        double value = 0.0;
        for (int i = 0; i < 4; ++i)
            for (int j = 0; j < 4; ++j) value += gd[i][j] * u[i] * v[j];
        return value;
    };
    if (NormalizeVelocity)
    {
        double scale = 1.0 / std::sqrt(std::abs(dot(Y + 4, Y + 4)));
        for (int i = 0; i < 4; ++i) Y[4 + i] *= scale;
    }
    // 类空 U 的正交补中先处理类时轴，余下二维才是正定空间。
    const int order[3] = {CausalSign == 1 ? 2 : 0, CausalSign == 1 ? 0 : 1, CausalSign == 1 ? 1 : 2};
    for (int j = 0; j < 3; ++j)
    {
        double* e = Y + 8 + 4 * order[j];
        double projection = dot(e, Y + 4) / dot(Y + 4, Y + 4);
        for (int i = 0; i < 4; ++i) e[i] -= projection * Y[4 + i];
        for (int k = 0; k < j; ++k)
        {
            double* b = Y + 8 + 4 * order[k];
            projection = dot(e, b) / dot(b, b);
            for (int i = 0; i < 4; ++i) e[i] -= projection * b[i];
        }
        double scale = 1.0 / std::sqrt(std::abs(dot(e, e)));
        for (int i = 0; i < 4; ++i) e[i] *= scale;
    }
}
// 与 GLSL 严格一致的换系函数
void FGeodesicCamera::TransformKS(double X[4], double P[4], double signR, double M, double a, double Q, bool out_to_in)
{
    double x = X[0], y = X[1], z = X[2], t = X[3];
    double px = P[0], py = P[1], pz = P[2], pt = P[3];
    double a2 = a * a, M2 = M * M, Q2 = ChargeSquared(Q);
    auto Point = KerrPoint({x, y, z}, a, signR, out_to_in);
    double r = Point.R;
    double Delta = r * r - 2.0 * M * r + a2 + Q2;
    double safe_Delta = (Delta >= 0 ? 1 : -1) * std::fmax(std::abs(Delta), EPS);
    const auto& grad_r = Point.Gradient;
    double delta_disc = M2 - a2 - Q2;
    double F_r = 0.0, g_r = 0.0;
    double abs_Delta_safe = std::fmax(std::abs(Delta), EPS);
    if (delta_disc > EPS)
    {
        double K = std::sqrt(delta_disc);
        double frac = std::abs(r - (M + K)) / std::fmax(std::abs(r - (M - K)), EPS);
        F_r = 2.0 * M * std::log(abs_Delta_safe) + ((2.0 * M2 - Q2) / K) * std::log(std::fmax(frac, EPS));
        g_r = (a / K) * std::log(std::fmax(frac, EPS));
    }
    else if (delta_disc < -EPS)
    {
        double K = std::sqrt(-delta_disc);
        double atan_arg = std::atan((r - M) / K);
        F_r = 2.0 * M * std::log(abs_Delta_safe) + (2.0 * (2.0 * M2 - Q2) / K) * atan_arg;
        g_r = (2.0 * a / K) * atan_arg;
    }
    else
    {
        double rM = r - M;
        double safe_rM = (rM >= 0 ? 1 : -1) * std::fmax(std::abs(rM), EPS);
        F_r = 4.0 * M * std::log(std::fmax(std::abs(rM), EPS)) - 2.0 * (2.0 * M2 - Q2) / safe_rM;
        g_r = -2.0 * a / safe_rM;
    }
    g_r += 2.0 * std::atan2(a, r);
    double F_prime = 2.0 * (2.0 * M * r - Q2) / safe_Delta;
    double g_prime = 2.0 * a / safe_Delta - 2.0 * a / (r * r + a * a);
    double Ly = z * px - x * pz;
    double K_p = F_prime * pt + g_prime * Ly;
    double dir = out_to_in ? -1.0 : 1.0;

    double angle = -dir * g_r;
    double time_shift = -dir * F_r;
    double P_tilde[3] = {px + dir * grad_r[0] * K_p, py + dir * grad_r[1] * K_p, pz + dir * grad_r[2] * K_p};
    double cos_a = std::cos(angle), sin_a = std::sin(angle);
    X[0] = x * cos_a + z * sin_a;
    X[1] = y;
    X[2] = z * cos_a - x * sin_a;
    X[3] = t + time_shift;
    P[0] = P_tilde[2] * sin_a + P_tilde[0] * cos_a;
    P[1] = P_tilde[1];
    P[2] = -P_tilde[0] * sin_a + P_tilde[2] * cos_a;
    P[3] = pt;
}
// 向量指标升降
void FGeodesicCamera::ChangeIndex(double V[4], const double g[4][4])
{
    double out[4] = {0};
    for (int i = 0; i < 4; ++i)
        for (int j = 0; j < 4; ++j)
            out[i] += g[i][j] * V[j];
    for (int i = 0; i < 4; ++i)
        V[i] = out[i];
}
void FGeodesicCamera::CheckAndSwitchCoords(double Y[20], double a, double Q, double fade, double& signR, bool& isOut)
{
    if (Geometry) return;

    double g_down[4][4], g_up[4][4], dummy_r;
    ComputeMetric(Y, a, Q, fade, signR, isOut, g_down, g_up, dummy_r);

    // 计算当前系下的速度分量之和，用于发散判定
    double current_Sum = 0;
    for (int i = 0; i < 4; ++i)
        current_Sum += std::abs(Y[4 + i]);

    double Y_test[20];
    for (int i = 0; i < 20; ++i)
        Y_test[i] = Y[i];

    // 1. 将所有向量降指标 (使用原坐标系的 g_down)
    ChangeIndex(Y_test + 4, g_down);
    for (int k = 0; k < 3; ++k)
    {
        ChangeIndex(Y_test + 8 + 4 * k, g_down);
    }

    // 2. 提前保存原坐标的完美副本
    double X_orig[4] = {Y_test[0], Y_test[1], Y_test[2], Y_test[3]};

    // 3. 变换时空坐标 X 本身和四维速度 U
    // 这一步执行后，Y_test[0..3] 会被正确更新为目标系的新坐标
    TransformKS(Y_test, Y_test + 4, signR, 0.5, a, Q, isOut);

    // 4. 变换空间标架 E1, E2, E3
    // 必须每次喂入原坐标副本 dummyX，确保 Jacobian 矩阵的计算依赖的是原系坐标
    for (int k = 0; k < 3; ++k)
    {
        double dummyX[4] = {X_orig[0], X_orig[1], X_orig[2], X_orig[3]};
        TransformKS(dummyX, Y_test + 8 + 4 * k, signR, 0.5, a, Q, isOut);
    }

    // 5. 计算目标系度规并升指标
    double test_g_down[4][4], test_g_up[4][4];
    ComputeMetric(Y_test, a, Q, fade, signR, !isOut, test_g_down, test_g_up, dummy_r);

    ChangeIndex(Y_test + 4, test_g_up);
    for (int k = 0; k < 3; ++k)
    {
        ChangeIndex(Y_test + 8 + 4 * k, test_g_up);
    }

    // 6. 检验目标系是否更加平滑 (发散抑制)
    double test_Sum = 0;
    for (int i = 0; i < 4; ++i)
        test_Sum += std::abs(Y_test[4 + i]);

    if (current_Sum > 2.0 * test_Sum)
    {
        // 确实更加平滑，确认换系，将 test 状态覆盖回真实状态 Y
        for (int i = 0; i < 20; ++i)
            Y[i] = Y_test[i];
        isOut = !isOut;
        if (DebugTrace && Y == State)
        {
            FGeodesicTraceEvent event;
            event.Kind=FGeodesicTraceEvent::EKind::ChartChange;
            for(int i=0;i<4;++i) {event.Position[i][0]=X_orig[i];event.End[i]=Y[i];}
            event.A=a;event.Q2=ChargeSquared(Q);
            event.StartSign=event.EndSign=signR;
            event.StartOutgoing=!isOut;event.EndOutgoing=isOut;
            event.ParameterStart=event.ParameterEnd=ProperTime;
            event.CausalSign=CurrentCausalSign();event.Serial=++_TraceSerial;
            DebugTrace(event);
        }
    }
}
void FGeodesicCamera::RebindKerrCharge(double A, double OldQ2, double NewQ2)
{
    if (OldQ2 == NewQ2) return;
    auto Point = KerrPoint({State[0], State[1], State[2]}, A, UniverseSign, IsOutgoing);
    glm::dmat4 Mapped = Point.ChangeFactor((NewQ2 - OldQ2) / Point.Sigma) * Basis(State);
    for (int J = 0; J < 4; ++J)
        for (int I = 0; I < 4; ++I) State[4 + 4 * J + I] = Mapped[J][I];
}

void FGeodesicCamera::SetChargeMode(bool Imaginary, double a, double Q)
{
    double Old = ChargeSquared(Q);
    ImaginaryCharges = Imaginary;
    RebindKerrCharge(a, Old, ChargeSquared(Q));
}

void FGeodesicCamera::SetMassSign(double sign, double a, double Q)
{
    if(sign==MassSign)return;
    double oldMetric[4][4],newMetric[4][4],inverse[4][4],radius;
    ComputeMetric(State,a,Q,1.0,UniverseSign,IsOutgoing,oldMetric,inverse,radius);
    UniverseSign=-UniverseSign;MassSign=sign;
    ComputeMetric(State,a,Q,1.0,UniverseSign,IsOutgoing,newMetric,inverse,radius);
    // 两个 KS 标架经平直标架相接；整个机身一起映射，保持各轴内积。
    glm::dmat4 eta(1.0);eta[3][3]=-1.0;
    const auto toFlat=glm::dmat4(1.0)+0.5*eta*(Metric(oldMetric)-eta);
    const auto fromFlat=glm::dmat4(1.0)-0.5*eta*(Metric(newMetric)-eta);
    const auto mapped=fromFlat*toFlat*Basis(State);
    for(int j=0;j<4;++j)for(int i=0;i<4;++i)State[4+4*j+i]=mapped[j][i];
    const auto axis=mapped[CausalSign==-1?0:3];
    GlobalTimeOrientation=std::copysign(1.0,-glm::dot(axis,Metric(newMetric)*ReferenceTime(newMetric)));
    NotifyTraceReset(a,Q);
}

void FGeodesicCamera::InitializeGeodesicState(glm::vec3 pos, glm::vec3 vel, double a, double Q)
{
    CausalSign = -1;
    BridgeActive = false;
    ResetSpacelikeView(1);
    ViewCorrection = glm::dmat3(1.0);
    TimeOrientation = 1.0;
    GlobalTimeOrientation = 1.0;
    State[0] = pos.x;
    State[1] = pos.y;
    State[2] = pos.z;
    State[3] = 0.0;

    double g_down[4][4] = {0.0}, g_up[4][4] = {0.0}, r_out = 0.0;
    // 使用当前坐标求出度规张量
    ComputeMetric(State, a, Q, 1.0, UniverseSign, IsOutgoing, g_down, g_up, r_out);

    // 将传入的三维坐标速度(v/c)转换为满足归一化条件的四维速度 U^mu

    double v_coord[4] = {vel.x, vel.y, vel.z, 1.0};
    double V_sq = 0.0;

    // 计算模长平方： V^2 = g_ij * v^i * v^j + 2 * g_it * v^i + g_tt
    for (int i = 0; i < 4; ++i)
    {
        for (int j = 0; j < 4; ++j)
        {
            V_sq += g_down[i][j] * v_coord[i] * v_coord[j];
        }
    }

    if (V_sq > 1e-8)
    {
        CausalSign = 1;
        for (int i = 0; i < 4; ++i) State[4 + i] = v_coord[i] / std::sqrt(V_sq);
        BuildSpacelikeFrame(a, Q);
        NotifyTraceReset(a, Q);
        return;
    }

    if (V_sq < -1e-6)
    {
        // 合法的类时速度 (未超光速)
        double Ut = 1.0 / std::sqrt(-V_sq);
        State[4] = vel.x * Ut;
        State[5] = vel.y * Ut;
        State[6] = vel.z * Ut;
        State[7] = Ut;
    }
    else
    {
        // 如果相机移动超光速，或处于能层内无法保持静止，尝试回退
        if (g_down[3][3] < -1e-6)
        {
            // 回退到静态观者
            State[4] = 0;
            State[5] = 0;
            State[6] = 0;
            State[7] = 1.0 / std::sqrt(-g_down[3][3]);
        }
        else
        {
            // 如果连静态观者都做不到（例如在能层内），强制给一个向内的下落速度以防崩溃
            double inward_v[4] = {-pos.x * 0.1, -pos.y * 0.1, -pos.z * 0.1, 1.0};
            double dV_sq = 0;
            for (int i = 0; i < 4; ++i)
                for (int j = 0; j < 4; ++j)
                    dV_sq += g_down[i][j] * inward_v[i] * inward_v[j];

            if (dV_sq < 0.0)
            {
                double Ut = 1.0 / std::sqrt(-dV_sq);
                State[4] = inward_v[0] * Ut;
                State[5] = inward_v[1] * Ut;
                State[6] = inward_v[2] * Ut;
                State[7] = Ut;
            }
            else
            {
                State[4] = 0;
                State[5] = 0;
                State[6] = 0;
                State[7] = 1.0;
            }
        }
    }

    // 计算四维速度的协变形式 (用于投影计算)
    double U_down[4] = {0, 0, 0, 0};
    for (int i = 0; i < 4; ++i)
        for (int j = 0; j < 4; ++j)
            U_down[i] += g_down[i][j] * State[4 + j];

    // 构建与 GLSL 完全一致的空间标架 e1, e2, e3
    // 使用 GLSL 中相同的球面映射切线向量进行正交化

    glm::vec3 m_r = -glm::normalize(pos);
    glm::vec3 WorldUp = glm::vec3(0.0, 1.0, 0.0);
    if (std::abs(glm::dot(m_r, WorldUp)) > 0.999f)
    {
        WorldUp = glm::vec3(1.0, 0.0, 0.0);
    }
    glm::vec3 m_phi = glm::normalize(glm::cross(WorldUp, m_r));
    glm::vec3 m_theta = glm::cross(m_phi, m_r);

    // 共用的空间正交化闭包
    auto projectAndNormalize = [&](double* e, double* e_d)
    {
        // e = e + dot(e, U_down) * U_up
        double dot_e_U = 0.0;
        for (int i = 0; i < 4; ++i)
            dot_e_U += e[i] * U_down[i];
        for (int i = 0; i < 4; ++i)
            e[i] += dot_e_U * State[4 + i];

        // 降指标
        for (int i = 0; i < 4; ++i)
        {
            e_d[i] = 0.0;
            for (int j = 0; j < 4; ++j)
                e_d[i] += g_down[i][j] * e[j];
        }

        // n = sqrt(max(1e-9, dot(e, e_d)))
        double norm = 0.0;
        for (int i = 0; i < 4; ++i)
            norm += e[i] * e_d[i];
        norm = std::sqrt(std::fmax(1e-9, norm));
        for (int i = 0; i < 4; ++i)
        {
            e[i] /= norm;
            e_d[i] /= norm;
        }
    };

    double e1[4] = {m_r.x, m_r.y, m_r.z, 0.0};
    double e1_d[4];
    projectAndNormalize(e1, e1_d);

    double e2[4] = {m_theta.x, m_theta.y, m_theta.z, 0.0};
    double dot_e2_U = 0.0;
    for (int i = 0; i < 4; ++i)
        dot_e2_U += e2[i] * U_down[i];
    for (int i = 0; i < 4; ++i)
        e2[i] += dot_e2_U * State[4 + i];

    double dot_e2_e1 = 0.0;
    for (int i = 0; i < 4; ++i)
        dot_e2_e1 += e2[i] * e1_d[i];
    for (int i = 0; i < 4; ++i)
        e2[i] -= dot_e2_e1 * e1[i];

    double e2_d[4];
    projectAndNormalize(e2, e2_d);

    double e3[4] = {m_phi.x, m_phi.y, m_phi.z, 0.0};
    double dot_e3_U = 0.0;
    for (int i = 0; i < 4; ++i)
        dot_e3_U += e3[i] * U_down[i];
    for (int i = 0; i < 4; ++i)
        e3[i] += dot_e3_U * State[4 + i];

    double dot_e3_e1 = 0.0;
    for (int i = 0; i < 4; ++i)
        dot_e3_e1 += e3[i] * e1_d[i];
    for (int i = 0; i < 4; ++i)
        e3[i] -= dot_e3_e1 * e1[i];

    double dot_e3_e2 = 0.0;
    for (int i = 0; i < 4; ++i)
        dot_e3_e2 += e3[i] * e2_d[i];
    for (int i = 0; i < 4; ++i)
        e3[i] -= dot_e3_e2 * e2[i];

    double e3_d[4];
    projectAndNormalize(e3, e3_d);

    // 将 m_r, m_theta, m_phi 的物理标架逆投影回 X, Y, Z 三维笛卡尔基底
    // 在主循环中计算头偏时，C++使用了 -= 减去这组基底。
    // 这将完美等价于 GLSL 中：P_up = U_up - (k_r * e1 + k_theta * e2 + k_phi * e3)
    // 从而消灭模式切换产生的光行差与洛伦兹偏转跳变。

    for (int i = 0; i < 4; ++i)
    {
        State[8 + i] = m_r.x * e1[i] + m_theta.x * e2[i] + m_phi.x * e3[i];  // E_x
        State[12 + i] = m_r.y * e1[i] + m_theta.y * e2[i] + m_phi.y * e3[i]; // E_y
        State[16 + i] = m_r.z * e1[i] + m_theta.z * e2[i] + m_phi.z * e3[i]; // E_z
    }
    GramSchmidt(State, a, Q, 1.0, UniverseSign, IsOutgoing);
    NotifyTraceReset(a, Q);
}
bool FGeodesicCamera::InnerHorizonOffset(const double Start[20], const double End[20], double StartSign,
                                       double EndSign, double a, double Q, int& Offset)
{
    Offset = 0;
    if (Geometry) return true;
    double discriminant = 0.25-(a*a+ChargeSquared(Q));
    if (discriminant < 0.0) return true;
    // 极端重根 r=M 仍是编号边界，沿用次极端内视界的有向穿越约定。
    double inner = (a*a+ChargeSquared(Q))/(0.5+std::sqrt(discriminant));
    if (inner == 0.0 && a == 0.0) return true; // 严格 Schwarzschild 不作穿盘事件。
    double gd[4][4], gu[4][4], r0, r1;
    ComputeMetric(Start,a,Q,1.0,StartSign,IsOutgoing,gd,gu,r0);
    ComputeMetric(End,a,Q,1.0,EndSign,IsOutgoing,gd,gu,r1);
    bool wasInside = r0 < inner, isInside = r1 < inner;
    if (wasInside == isInside) return true;
    // 游戏的自动绕转在弦与内视界的实际交点接管位置，不依赖数值积分失败。
    auto StopAtEvent = [&](const double* event) {
        if (!StopAtInnerHorizon || !isInside) return false;
        std::copy(event, event + 20, State);
        ReachedInnerHorizon = true;
        return true;
    };

    if (inner == 0.0)
    {
        // Q²=-a² 时内视界是 r=0 盘；盘外及奇环不属于这次穿越。
        double dy = End[1]-Start[1];
        if (dy == 0.0) return false;
        double fraction = -Start[1]/dy;
        if (fraction < 0.0 || fraction > 1.0) return false;
        double event[20];
        for (int i=0;i<20;++i) event[i]=Start[i]+fraction*(End[i]-Start[i]);
        if (StopAtEvent(event)) return true;
        double cos2 = 1.0-(event[0]*event[0]+event[2]*event[2])/(a*a);
        if (!(cos2 > 0.0)) return false;
        // cos(theta)=y/r 沿穿盘连续，用非零端点确定方向，不能在盘上取 0/0。
        double cosTheta = std::copysign(std::sqrt(cos2), r0 != 0.0 ? Start[1]/r0 : End[1]/r1);
        glm::dvec4 future = GlobalTimeOrientation * (CausalSign == 1
            ? glm::dvec4(event[16],event[17],event[18],event[19])
            : glm::dvec4(event[4],event[5],event[6],event[7]));
        glm::dvec4 l(-event[2]/a, (IsOutgoing ? -1.0 : 1.0)*cosTheta, event[0]/a, 1.0);
        double projection = glm::dot(l,future);
        double norm = glm::dot(glm::dvec3(future),glm::dvec3(future))-future.w*future.w
            + projection*projection/cos2;
        double radial = future.y/cosTheta;
        if (!std::isfinite(radial) || !(norm < 0.0) || std::abs(radial)<=1e-12) return false;
        if (radial < 0.0) Offset=isInside ? 1 : -1;
        return true;
    }

    // 固定 r 的 KS 曲面为椭球；解析求子步弦与内视界的交点。
    double r2=inner*inner;
    glm::dvec3 weight(1.0/(r2+a*a),1.0/r2,1.0/(r2+a*a));
    glm::dvec3 start(Start[0],Start[1],Start[2]), delta(End[0]-Start[0],End[1]-Start[1],End[2]-Start[2]);
    double A=glm::dot(weight*delta,delta), B=glm::dot(weight*start,delta), C=glm::dot(weight*start,start)-1.0;
    double determinant=B*B-A*C;
    if (!(A>0.0) || determinant<0.0) return false;
    double root=-B-std::copysign(std::sqrt(determinant),B);
    double roots[2]={root/A,root!=0.0 ? C/root : -B/A}, event[20], radius;
    bool found=false;
    for (double fraction : roots)
    {
        if (fraction < -1e-10 || fraction > 1.0+1e-10) continue;
        fraction=std::clamp(fraction,0.0,1.0);
        for (int i=0;i<20;++i) event[i]=Start[i]+fraction*(End[i]-Start[i]);
        double side=GetIntermediateSign(Start,event,StartSign,a);
        double radialDirection=inner*glm::dot(weight*(start+fraction*delta),delta);
        if (side*inner<=0.0 || (radialDirection<0.0)!=isInside) continue;
        ComputeMetric(event,a,Q,1.0,side,IsOutgoing,gd,gu,radius);
        found=true;
        break;
    }
    if (!found) return false;
    if (StopAtEvent(event)) return true;
    double denominator=r2*r2+a*a*event[1]*event[1];
    glm::dvec3 gradient(inner*r2*event[0],inner*(r2+a*a)*event[1],inner*r2*event[2]);
    gradient/=denominator;
    glm::dvec4 future = GlobalTimeOrientation * (CausalSign == 1
        ? glm::dvec4(event[16],event[17],event[18],event[19])
        : glm::dvec4(event[4],event[5],event[6],event[7]));
    double norm=glm::dot(future,Metric(gd)*future);
    double radial=glm::dot(gradient,glm::dvec3(future));
    double scale=glm::dot(glm::abs(gradient),glm::abs(glm::dvec3(future)));
    // 接近切触/分岔点时缩小 C++ 积分子步，不猜测边界归属。
    if (!std::isfinite(radial) || !(norm < 0.0) || std::abs(radial)<=1e-12*std::max(1.0,scale)) return false;
    // 未来向类时轴在 II 上边界指向更小 r，在 IV 下边界指向更大 r。
    if (radial < 0.0) Offset=isInside ? 1 : -1;
    return true;
}

bool FGeodesicCamera::StepGauss(double dtau, double a, double Q)
{
    if (BridgeActive) return false;
    // 三节点六阶 Gauss；中性无推力时 (X,p) 为正则哈密顿变量。
    const double root = std::sqrt(15.0);
    const double A[3][3] = {
        {5.0/36.0, 2.0/9.0-root/15.0, 5.0/36.0-root/30.0},
        {5.0/36.0+root/24.0, 2.0/9.0, 5.0/36.0-root/24.0},
        {5.0/36.0+root/30.0, 2.0/9.0+root/15.0, 5.0/36.0}};
    const double b[3] = {5.0/18.0, 4.0/9.0, 5.0/18.0};
    double initial[20], gd[4][4], gu[4][4], radius;
    std::copy(State, State + 20, initial);
    ComputeMetric(State, a, Q, 1.0, UniverseSign, IsOutgoing, gd, gu, radius);
    ChangeIndex(initial + 4, gd);
    double k[3][20], next[3][20], stage[20];
    EvaluateDerivatives(initial, a, Q, 1.0, UniverseSign, IsOutgoing, k[0], true);
    std::copy(k[0], k[0] + 20, k[1]);
    std::copy(k[0], k[0] + 20, k[2]);
    bool converged = false;
    for (int iteration = 0; iteration < 24; ++iteration)
    {
        double error = 0.0;
        for (int j = 0; j < 3; ++j)
        {
            for (int i = 0; i < 20; ++i)
            {
                stage[i] = initial[i];
                for (int m = 0; m < 3; ++m) stage[i] += dtau * A[j][m] * k[m][i];
            }
            double side = GetIntermediateSign(initial, stage, UniverseSign, a);
            EvaluateDerivatives(stage, a, Q, 1.0, side, IsOutgoing, next[j], true);
            for (int i = 0; i < 20; ++i)
            {
                if (!std::isfinite(next[j][i])) return false;
                error = std::max(error, std::abs(dtau * (next[j][i] - k[j][i])) /
                                         (1.0 + std::abs(stage[i])));
            }
        }
        for (int j = 0; j < 3; ++j) std::copy(next[j], next[j] + 20, k[j]);
        if (error < 2e-14) { converged = true; break; }
    }
    if (!converged) return false;
    for (int i = 0; i < 20; ++i)
    {
        stage[i] = initial[i];
        for (int j = 0; j < 3; ++j) stage[i] += dtau * b[j] * k[j][i];
    }
    double side = GetIntermediateSign(initial, stage, UniverseSign, a);
    ComputeMetric(stage, a, Q, 1.0, side, IsOutgoing, gd, gu, radius);
    double initialNorm = 0.0, finalNorm = 0.0, normScale = 0.0;
    for (int i = 0; i < 4; ++i)
    {
        initialNorm += initial[4+i] * State[4+i];
        for (int j = 0; j < 4; ++j)
        {
            double term = gu[i][j] * stage[4+i] * stage[4+j];
            finalNorm += term;
            normScale += std::abs(term);
        }
    }
    // 迭代收敛不代表步长足够小；近视界还须保持四速的因果范数。
    // 世界淡出与含时场不再具有单洞的守恒结构，使用更紧的逐步范数容差限制累计漂移。
    double NormTolerance = Geometry ? 2e-12 : 2e-8;
    if (!std::isfinite(finalNorm) || std::abs(finalNorm-initialNorm) >
        NormTolerance * std::max(1.0, std::abs(initialNorm)) + 2e-14 * normScale) return false;
    ChangeIndex(stage + 4, gu);
    // 只整理标架；不再缩放四速，从而不额外改动能量和角动量。
    GramSchmidt(stage, a, Q, 1.0, side, IsOutgoing, false);
    for (double value : stage) if (!std::isfinite(value)) return false;
    int offset;
    if (!InnerHorizonOffset(State,stage,UniverseSign,side,a,Q,offset)) return false;
    if (ReachedInnerHorizon) return true;
    const double traceStartSign=UniverseSign;
    std::copy(stage, stage + 20, State);
    UniverseSign = side;
    UniverseOffset += offset;
    if (DebugTrace)
    {
        FGeodesicTraceEvent event;
        event.Kind=FGeodesicTraceEvent::EKind::AcceptedStep;
        event.A=a;event.Q2=ChargeSquared(Q);
        event.StartSign=traceStartSign;event.EndSign=side;
        event.StartOutgoing=event.EndOutgoing=IsOutgoing;
        event.ParameterStart=ProperTime;event.ParameterEnd=ProperTime+dtau;
        event.CausalSign=CurrentCausalSign();event.UniverseDelta=offset;
        event.Serial=++_TraceSerial;
        const double nodes[3]={0.5-root/10.0,0.5,0.5+root/10.0};
        // Integrate the three Lagrange basis polynomials of the *converged*
        // collocation derivatives. Position is cubic; no extra physics step.
        for(int component=0;component<4;++component)
        {
            event.Position[component][0]=initial[component];
            event.End[component]=State[component];
            for(int j=0;j<3;++j)
            {
                const double u=nodes[(j+1)%3],v=nodes[(j+2)%3];
                const double factor=dtau*k[j][component]/((nodes[j]-u)*(nodes[j]-v));
                event.Position[component][1]+=factor*u*v;
                event.Position[component][2]-=factor*(u+v)*0.5;
                event.Position[component][3]+=factor/3.0;
            }
        }
        DebugTrace(event);
    }
    return true;
}

bool FGeodesicCamera::StepMidpoint(double dtau, double a, double Q)
{
    // 双洞近似场用两次显式评价，同时输运标架；不进入 Gauss 的收敛迭代。
    double initial[20], stage[20], k1[20], k2[20];
    double gd[4][4], gu[4][4], radius;
    std::copy(State, State + 20, initial);
    ComputeMetric(initial, a, Q, 1.0, UniverseSign, IsOutgoing, gd, gu, radius);
    ChangeIndex(initial + 4, gd);
    EvaluateDerivatives(initial, a, Q, 1.0, UniverseSign, IsOutgoing, k1, true);
    for (int i = 0; i < 20; ++i) stage[i] = initial[i] + 0.5 * dtau * k1[i];
    EvaluateDerivatives(stage, a, Q, 1.0, UniverseSign, IsOutgoing, k2, true);
    for (int i = 0; i < 20; ++i) stage[i] = initial[i] + dtau * k2[i];
    ComputeMetric(stage, a, Q, 1.0, UniverseSign, IsOutgoing, gd, gu, radius);
    // 沿用原双洞相机的质量壳修复：保持空间动量，只解 p_t；不整体缩放近光速四速。
    double A = gu[3][3], B = 0.0, C = -double(CausalSign);
    for (int i = 0; i < 3; ++i)
    {
        B += gu[3][i] * stage[4+i];
        for (int j = 0; j < 3; ++j) C += gu[i][j] * stage[4+i] * stage[4+j];
    }
    double discriminant = B * B - A * C;
    if (!(discriminant >= 0.0) || A == 0.0) return false;
    double q = -B - std::copysign(std::sqrt(discriminant), B);
    double first = q / A;
    double second = q != 0.0 ? C / q : first;
    stage[7] = std::abs(first - stage[7]) <= std::abs(second - stage[7]) ? first : second;
    ChangeIndex(stage + 4, gu);
    GramSchmidt(stage, a, Q, 1.0, UniverseSign, IsOutgoing, false);
    for (double value : stage) if (!std::isfinite(value)) return false;
    std::copy(stage, stage + 20, State);
    if (DebugTrace)
    {
        FGeodesicTraceEvent event;
        event.Kind = FGeodesicTraceEvent::EKind::AcceptedStep;
        event.A = a;
        event.Q2 = ChargeSquared(Q);
        event.StartSign = event.EndSign = UniverseSign;
        event.StartOutgoing = event.EndOutgoing = IsOutgoing;
        event.ParameterStart = ProperTime;
        event.ParameterEnd = ProperTime + dtau;
        event.CausalSign = CurrentCausalSign();
        event.Serial = ++_TraceSerial;
        for (int i = 0; i < 4; ++i)
        {
            event.Position[i][0] = initial[i];
            event.Position[i][1] = dtau * k1[i];
            event.Position[i][2] = dtau * (k2[i] - k1[i]);
            event.End[i] = State[i];
        }
        DebugTrace(event);
    }
    return true;
}

void FGeodesicCamera::Teleport(double x, double y, double z, double t, double vx, double vy, double vz, double a,
                               double Q)
{
    CausalSign = -1;
    BridgeActive = false;
    ResetSpacelikeView(1);
    ViewCorrection = glm::dmat3(1.0);
    TimeOrientation = 1.0;
    GlobalTimeOrientation = 1.0;
    // 1. 设置坐标位置与时间 (X^\mu)
    State[0] = x;
    State[1] = y;
    State[2] = z;
    State[3] = t;
    // 2. 设置空间速度分量 (U^x, U^y, U^z)
    State[4] = vx;
    State[5] = vy;
    State[6] = vz;

    // 强制要求解释为 ingoing kerrschild 系
    IsOutgoing = false;
    // 3. 计算度规张量以求出 U^t
    double g_down[4][4], g_up[4][4], dummy_r;
    ComputeMetric(State, a, Q, 1.0, UniverseSign, IsOutgoing, g_down, g_up, dummy_r);
    // 解二次方程 g_{\mu\nu} U^\mu U^\nu = -1 求解时间分量 Ut (即 State[7])
    // A * Ut^2 + B * Ut + C = 0
    double A = g_down[3][3];
    double B = 2.0 * (g_down[3][0] * vx + g_down[3][1] * vy + g_down[3][2] * vz);
    double C = 1.0;
    for (int i = 0; i < 3; ++i)
    {
        for (int j = 0; j < 3; ++j)
        {
            double ui = (i == 0) ? vx : (i == 1) ? vy : vz;
            double uj = (j == 0) ? vx : (j == 1) ? vy : vz;
            C += g_down[i][j] * ui * uj;
        }
    }
    double discriminant = B * B - 4.0 * A * C;
    double Ut = 1.0;
    if (discriminant >= 0.0)
    {
        double root1 = (-B - std::sqrt(discriminant)) / (2.0 * A);
        double root2 = (-B + std::sqrt(discriminant)) / (2.0 * A);
        // 判断哪个解对应的是指向未来的类时矢量 (要求协变能量分量 E = -U_t > 0 => U_t < 0)
        auto checkEnergy = [&](double ut_val)
        { return g_down[3][0] * vx + g_down[3][1] * vy + g_down[3][2] * vz + g_down[3][3] * ut_val; };
        double E1 = checkEnergy(root1);
        double E2 = checkEnergy(root2);
        if (E1 < 0.0 && E2 >= 0.0)
            Ut = root1;
        else if (E2 < 0.0 && E1 >= 0.0)
            Ut = root2;
        else
            Ut = std::fmax(root1, root2); // Fallback
    }
    else
    {
        // 若给定速度非类时 (如超光速)，退化取极值
        if (std::abs(A) > 1e-10)
            Ut = -B / (2.0 * A);
        else
            Ut = 1.0;
    }
    State[7] = Ut;
    // 4. 重建与之完全正交的相机空间标架 e1, e2, e3
    glm::vec3 pos(x, y, z);
    if (glm::length(pos) < 1e-6)
        pos = glm::vec3(1.0, 0.0, 0.0);

    glm::vec3 m_r = -glm::normalize(pos);
    glm::vec3 WorldUp = glm::vec3(0.0, 1.0, 0.0);
    if (std::abs(glm::dot(m_r, WorldUp)) > 0.999f)
    {
        WorldUp = glm::vec3(1.0, 0.0, 0.0);
    }
    glm::vec3 m_phi = glm::normalize(glm::cross(WorldUp, m_r));
    glm::vec3 m_theta = glm::cross(m_phi, m_r);
    double U_down[4] = {0, 0, 0, 0};
    for (int i = 0; i < 4; ++i)
        for (int j = 0; j < 4; ++j)
            U_down[i] += g_down[i][j] * State[4 + j];
    auto projectAndNormalize = [&](double* e, double* e_d)
    {
        double dot_e_U = 0.0;
        for (int i = 0; i < 4; ++i)
            dot_e_U += e[i] * U_down[i];
        for (int i = 0; i < 4; ++i)
            e[i] += dot_e_U * State[4 + i];
        for (int i = 0; i < 4; ++i)
        {
            e_d[i] = 0.0;
            for (int j = 0; j < 4; ++j)
                e_d[i] += g_down[i][j] * e[j];
        }
        double norm = 0.0;
        for (int i = 0; i < 4; ++i)
            norm += e[i] * e_d[i];
        norm = std::sqrt(std::fmax(1e-9, norm));
        for (int i = 0; i < 4; ++i)
        {
            e[i] /= norm;
            e_d[i] /= norm;
        }
    };
    double e1[4] = {m_r.x, m_r.y, m_r.z, 0.0};
    double e1_d[4];
    projectAndNormalize(e1, e1_d);
    double e2[4] = {m_theta.x, m_theta.y, m_theta.z, 0.0};
    double dot_e2_U = 0.0;
    for (int i = 0; i < 4; ++i)
        dot_e2_U += e2[i] * U_down[i];
    for (int i = 0; i < 4; ++i)
        e2[i] += dot_e2_U * State[4 + i];
    double dot_e2_e1 = 0.0;
    for (int i = 0; i < 4; ++i)
        dot_e2_e1 += e2[i] * e1_d[i];
    for (int i = 0; i < 4; ++i)
        e2[i] -= dot_e2_e1 * e1[i];
    double e2_d[4];
    projectAndNormalize(e2, e2_d);
    double e3[4] = {m_phi.x, m_phi.y, m_phi.z, 0.0};
    double dot_e3_U = 0.0;
    for (int i = 0; i < 4; ++i)
        dot_e3_U += e3[i] * U_down[i];
    for (int i = 0; i < 4; ++i)
        e3[i] += dot_e3_U * State[4 + i];
    double dot_e3_e1 = 0.0;
    for (int i = 0; i < 4; ++i)
        dot_e3_e1 += e3[i] * e1_d[i];
    for (int i = 0; i < 4; ++i)
        e3[i] -= dot_e3_e1 * e1[i];
    double dot_e3_e2 = 0.0;
    for (int i = 0; i < 4; ++i)
        dot_e3_e2 += e3[i] * e2_d[i];
    for (int i = 0; i < 4; ++i)
        e3[i] -= dot_e3_e2 * e2[i];
    double e3_d[4];
    projectAndNormalize(e3, e3_d);
    for (int i = 0; i < 4; ++i)
    {
        State[8 + i] = m_r.x * e1[i] + m_theta.x * e2[i] + m_phi.x * e3[i];
        State[12 + i] = m_r.y * e1[i] + m_theta.y * e2[i] + m_phi.y * e3[i];
        State[16 + i] = m_r.z * e1[i] + m_theta.z * e2[i] + m_phi.z * e3[i];
    }

    // 5. 使用 Gram-Schmidt 过程进行最后的精细化数值稳定修正
    GramSchmidt(State, a, Q, 1.0, UniverseSign, IsOutgoing);
    NotifyTraceReset(a, Q);
}
void FGeodesicCamera::ApplyRapidity(double Rapidity, bool AlongLook, const glm::quat& Orientation, double a, double Q)
{
    if (BridgeActive) return;
    double gd[4][4], gu[4][4], radius;
    ComputeMetric(State, a, Q, 1.0, UniverseSign, IsOutgoing, gd, gu, radius);
    glm::dmat4 g = Metric(gd), b = Basis(State);
    glm::dvec4 direction(0.0);
    if (AlongLook)
    {
        glm::dvec3 coeff = ThrustCoefficients(glm::vec3(0,0,-1), Orientation);
        direction = coeff.x*b[1] + coeff.y*b[2] + coeff.z*b[3];
    }
    else
    {
        glm::dvec4 lab = ReferenceDirection(gd, gu);
        direction = lab - glm::dot(lab,g*b[0])/double(CausalSign)*b[0];
        if (CausalSign == -1) direction = -direction;
    }
    if (glm::length(direction) < 1e-12)
    {
        glm::dvec3 coeff = ThrustCoefficients(glm::vec3(0,0,-1), Orientation);
        direction = coeff.x*b[1] + coeff.y*b[2] + coeff.z*b[3];
    }
    double q = glm::dot(direction,g*direction);
    if (!AlongLook && std::abs(q) > 1e-12)
    {
        direction /= std::sqrt(std::abs(q));
        q = q > 0.0 ? 1.0 : -1.0;
    }
    double frequency2 = CausalSign*q;
    double S, C;
    if (std::abs(frequency2*Rapidity*Rapidity) < 1e-8)
    {
        double z = frequency2*Rapidity*Rapidity;
        S = Rapidity*(1.0-z/6.0+z*z/120.0);
        C = Rapidity*Rapidity*(0.5-z/24.0+z*z/720.0);
    }
    else if (frequency2 > 0.0)
    {
        double w = std::sqrt(frequency2);
        S = std::sin(w*Rapidity)/w;
        C = 2.0*std::pow(std::sin(w*Rapidity/2.0),2)/frequency2;
    }
    else
    {
        double w = std::sqrt(-frequency2);
        S = std::sinh(w*Rapidity)/w;
        C = 2.0*std::pow(std::sinh(w*Rapidity/2.0),2)/(-frequency2);
    }
    glm::dmat4 result = b;
    result[0] = (1.0-frequency2*C)*b[0] + S*direction;
    for (int j = 1; j < 4; ++j)
        result[j] -= double(CausalSign)*glm::dot(b[j],g*direction)*(S*b[0]+C*direction);
    for (int j = 0; j < 4; ++j)
        for (int i = 0; i < 4; ++i) State[4+4*j+i] = result[j][i];
    GramSchmidt(State, a, Q, 1.0, UniverseSign, IsOutgoing);
}
void FGeodesicCamera::Advance(double DeltaProperTime, double a, double Q)
{
    UniverseOffset = 0;
    ReachedInnerHorizon = false;
    IntegrationFailed = false;
    GeometryPending = false;
    UnadvancedTime = 0.0;
    if (BridgeActive) return;
    double dtau_remaining = std::abs(DeltaProperTime);
    double dtau_sign = (DeltaProperTime >= 0.0) ? 1.0 : -1.0;

    // 限制单帧最大子步数，防止极端 TimeRate 导致主线程卡死
    const int MAX_SUBSTEPS_PER_FRAME = 1500;
    int step_count = 0;

    while (dtau_remaining > 1e-9 && step_count < MAX_SUBSTEPS_PER_FRAME)
    {
        double abs_a = std::abs(a); // M = 0.5，物理自旋 a = Spin * M
        double rho = std::sqrt(State[0] * State[0] + State[2] * State[2]);
        double r_sq = (rho - abs_a) * (rho - abs_a) + State[1] * State[1];
        double R = std::sqrt(std::fmax(1e-12, r_sq));

        double explicit_step = 0.0;
        if (Geometry)
        {
            auto geometry = Geometry(glm::dvec4(State[0], State[1], State[2], State[3]));
            if (!geometry.Ready)
            {
                GeometryPending = true;
                UnadvancedTime = dtau_remaining * dtau_sign;
                return;
            }
            R = std::max(geometry.Distance, 1e-6);
            explicit_step = geometry.ExplicitStep;
        }
        double scaled_R = std::fmax(R / 2.0, 1.0);
        double max_dtau_gravity = 0.005 * scaled_R * std::sqrt(scaled_R);

        double U_spatial_mag = glm::length(glm::dvec3(Tangent()));
        double max_dtau_kinematic = (0.05 * R) / std::fmax(1e-6, U_spatial_mag);

        double safe_dtau = std::min(max_dtau_gravity, max_dtau_kinematic);
        safe_dtau = std::min(safe_dtau, 5.0);
        if (explicit_step > 0.0) safe_dtau = std::min(safe_dtau, explicit_step);

        double current_step = std::min(dtau_remaining, safe_dtau);

        // 执行单步积分
        CheckAndSwitchCoords(State, a, Q, 1.0, UniverseSign, IsOutgoing);
        while (!(explicit_step > 0.0 ? StepMidpoint(current_step * dtau_sign, a, Q)
                                    : StepGauss(current_step * dtau_sign, a, Q)))
        {
            if (GeometryPending)
            {
                UnadvancedTime = dtau_remaining * dtau_sign;
                return;
            }
            current_step *= 0.5;
            if (current_step < 1e-10)
            {
                IntegrationFailed = true;
                UnadvancedTime = dtau_remaining * dtau_sign;
                return;
            }
        }
        if (ReachedInnerHorizon) return;
        ProperTime += (current_step * dtau_sign);
        dtau_remaining -= current_step;
        step_count++;
    }
    UnadvancedTime = dtau_remaining * dtau_sign;
}

void FGeodesicCamera::BuildSpacelikeFrame(double a, double Q)
{
    double gd[4][4], gu[4][4], radius;
    ComputeMetric(State, a, Q, 1.0, UniverseSign, IsOutgoing, gd, gu, radius);
    glm::dmat4 g = Metric(gd);
    glm::dvec4 u(State[4], State[5], State[6], State[7]);
    glm::dvec4 t = ReferenceDirection(gd, gu);
    t -= glm::dot(t,g*u)*u;
    t /= std::sqrt(-glm::dot(t,g*t));
    glm::dvec4 right(0.0), up(0.0);
    double largest = -1.0;
    for (int axis = 0; axis < 3; ++axis)
    {
        glm::dvec4 e(0.0); e[axis] = 1.0;
        e += glm::dot(e,g*t)*t - glm::dot(e,g*u)*u;
        double norm = glm::dot(e,g*e);
        if (norm > largest) { largest = norm; right = e; }
    }
    right /= std::sqrt(largest);
    largest = -1.0;
    for (int axis = 0; axis < 3; ++axis)
    {
        glm::dvec4 e(0.0); e[axis] = 1.0;
        e += glm::dot(e,g*t)*t - glm::dot(e,g*u)*u - glm::dot(e,g*right)*right;
        double norm = glm::dot(e,g*e);
        if (norm > largest) { largest = norm; up = e; }
    }
    up /= std::sqrt(largest);
    for (int i = 0; i < 4; ++i)
    {
        State[8+i] = right[i]; State[12+i] = up[i]; State[16+i] = t[i];
    }
    GramSchmidt(State, a, Q, 1.0, UniverseSign, IsOutgoing);
}

double FGeodesicCamera::BridgeFraction() const
{
    double z = std::clamp(BridgeElapsed / BridgeDuration, 0.0, 1.0);
    return z*z*(3.0-2.0*z);
}

int FGeodesicCamera::CurrentCausalSign() const
{
    if (!BridgeActive) return CausalSign;
    if (BridgeElapsed == 0.5) return 0;
    return BridgeElapsed < 0.5 ? CausalSign : -CausalSign;
}

glm::dvec4 FGeodesicCamera::Tangent() const
{
    glm::dmat4 b = Basis(State);
    if (!BridgeActive) return b[0];
    double f = BridgeFraction();
    glm::dvec4 v = b*((1.0-f)*glm::dvec4(1,0,0,0)+f*BridgeEndBasis[0]);
    double norm = std::sqrt(std::abs(1.0-2.0*f));
    return norm > 0.0 ? v/norm : v; // c 处只保留零方向，不构造单位类光四速。
}

double FGeodesicCamera::OpticalScale() const
{
    if (!BridgeActive) return 1.0;
    double f = BridgeFraction();
    return std::sqrt(std::abs(1.0-2.0*f))/std::max(f,1.0-f);
}

glm::dmat4 FGeodesicCamera::OpticalFrame() const
{
    glm::dmat4 c(1.0), b=CameraBaseFrame();
    glm::dvec4 n=CameraBoostAxis();
    if (BridgeActive)
    {
        double f=BridgeFraction(), beta=std::min(f,1.0-f)/std::max(f,1.0-f), scale=OpticalScale();
        double s=UsesSpacelikeView()?1.0:-1.0;
        glm::dvec4 sig(s,1,1,-s), u=c[0];
        for (int j=1;j<4;++j)
            c[j]=scale*c[j]+glm::dot(sig*c[j],n)/(-s)*(beta*u+(1.0-scale)*n);
        c[0]=u+beta*n;
    }
    return b*c;
}

glm::dmat4 FGeodesicCamera::CameraBaseFrame() const
{
    return BridgeActive && BridgeElapsed>=0.5 ? Basis(State)*BridgeEndBasis : Basis(State);
}

bool FGeodesicCamera::CameraRayData(double a, double Q, glm::mat4& AngularEnergy, glm::vec4& Radial)
{
    AngularEnergy=glm::mat4(0.0f); Radial=glm::vec4(0.0f);
    if (!UsesSpacelikeView()) return false;
    auto body=CameraBaseFrame();
    double largest=0.0;
    for (int j=0;j<4;++j) for (int i=0;i<4;++i) largest=std::max(largest,std::abs(body[j][i]));
    if (largest<16.0) return false;
    double gd[4][4],gu[4][4],r;
    ComputeMetric(State,a,Q,1.0,UniverseSign,IsOutgoing,gd,gu,r);
    if (std::abs(r)<1e-3 || std::abs(r)>=100.0) return false;
    double radius=std::sqrt(r*r+a*a),sigma=r*r+a*a*State[1]*State[1]/(r*r);
    glm::dvec3 n(State[0]/radius,State[1]/r,State[2]/radius);
    glm::dvec3 gradient(r*State[0]/sigma,(r*r+a*a)*State[1]/(r*sigma),r*State[2]/sigma);
    // 先在 double 中消去大的径向分量，再把有限的角动量与能量交给 GPU。
    for (int j=0;j<4;++j)
    {
        glm::dvec4 p(0.0);
        for (int i=0;i<4;++i) for (int k=0;k<4;++k) p[i]+=gd[i][k]*body[j][k];
        glm::dvec3 w=glm::dvec3(p)*glm::dvec3(radius,r,radius);
        w-=glm::dot(n,w)*n;
        AngularEnergy[j]=glm::vec4(w,-p.w);
        Radial[j]=float(glm::dot(gradient,glm::dvec3(body[j])));
    }
    return true;
}

glm::dvec4 FGeodesicCamera::CameraBoostAxis() const
{
    if(!BridgeActive) return glm::dvec4(0.0);
    return BridgeElapsed<0.5 ? BridgeEndBasis[0] : glm::inverse(BridgeEndBasis)*glm::dvec4(1,0,0,0);
}

void FGeodesicCamera::ResetSpacelikeView(int chart)
{
    SpacelikeChart=chart<0?-1:1;
    CompactView=glm::dmat3(1.0); CompactView[2].z=SpacelikeChart;
    LorentzView=glm::dmat3(1.0);
    ViewLimit=false;
}

glm::dmat4 FGeodesicCamera::CameraView(const glm::quat& orientation) const
{
    glm::dmat4 view(0.0);
    if(!UsesSpacelikeView())
    {
        view[0].x=TimeOrientation;
        auto h=ViewAxes(orientation);
        for(int j=0;j<3;++j) view[j+1]=glm::dvec4(0,h[j]);
        return view;
    }
    if(SpacelikeMode==1)
    {
        double inverseGamma=1.0/LorentzView[2].z;
        view[0].x=-SpacelikeChart*inverseGamma;
        for(int j=0;j<3;++j) view[j+1]=glm::dvec4(0,inverseGamma*LorentzView[j]);
        return view;
    }
    glm::dvec3 d=CompactView[2];
    double c=std::abs(d.z)<=2e-14?0.0:d.z, sigma=c==0.0?SpacelikeChart:std::copysign(1.0,c);
    view[0].x=-c;
    view[3]=glm::dvec4(0,-d.x,-d.y,1);
    for(int j=0;j<2;++j)
    {
        auto e=CompactView[j];
        view[j+1]=glm::dvec4(0,std::abs(c)*e.x-sigma*e.z*d.x,
                             std::abs(c)*e.y-sigma*e.z*d.y,sigma*e.z);
    }
    return view;
}

glm::dvec4 FGeodesicCamera::CameraProjection() const
{
    bool space=UsesSpacelikeView();
    double c=space?-CameraView(ViewOrientation)[0].x:TimeOrientation;
    return glm::dvec4(space?1.0:0.0,c,OpticalScale(),space?1.0:-1.0);
}

bool FGeodesicCamera::SetSpacelikeMode(int mode)
{
    if(mode==SpacelikeMode) return true;
    if(BridgeActive || mode<0 || mode>1) return false;
    if(mode==1)
    {
        double c=CompactView[2].z;
        if(std::abs(c)<1.0/128.0) { ViewLimit=true; return false; }
        auto frame=CameraView(ViewOrientation);
        glm::dmat3 j;
        for(int k=0;k<3;++k) j[k]=glm::dvec3(frame[k+1].y,frame[k+1].z,frame[k+1].w)/std::abs(c);
        if(!CleanLorentz(j)) { ViewLimit=true; return false; }
        LorentzView=j; SpacelikeChart=c<0?-1:1;
    }
    else
    {
        double gamma=LorentzView[2].z;
        glm::dvec2 b=-glm::dvec2(LorentzView[2])/gamma;
        CompactView[2]=glm::dvec3(b,SpacelikeChart/gamma);
        for(int k=0;k<2;++k)
            CompactView[k]=glm::dvec3(glm::dvec2(LorentzView[k])+LorentzView[k].z*b,
                                      SpacelikeChart*LorentzView[k].z/gamma);
        CompactView=CleanCompact(CompactView);
    }
    SpacelikeMode=mode; ViewLimit=false;
    return true;
}

void FGeodesicCamera::LookSpacelike(double right, double up)
{
    if(BridgeActive) return;
    ViewLimit=false;
    int steps=std::max(1,int(std::ceil(std::hypot(right,up)/0.06)));
    if(steps>3000) { ViewLimit=true; return; }
    right/=steps; up/=steps;
    for(int i=0;i<steps;++i)
    {
        if(SpacelikeMode==0)
        {
            auto r=CompactView[0], f=CompactView[2];
            CompactView[0]=std::cos(right)*r-std::sin(right)*f;
            CompactView[2]=std::sin(right)*r+std::cos(right)*f;
            auto v=CompactView[1]; f=CompactView[2];
            CompactView[1]=std::cos(up)*v-std::sin(up)*f;
            CompactView[2]=std::sin(up)*v+std::cos(up)*f;
            CompactView=CleanCompact(CompactView);
            if(std::abs(CompactView[2].z)>2e-14) SpacelikeChart=CompactView[2].z<0?-1:1;
        }
        else
        {
            double a=std::hypot(right,up);
            if(a==0.0) return;
            auto j=LorentzView;
            auto h=j[2], d=(right*j[0]+up*j[1])/a;
            j[2]=std::cosh(a)*h-std::sinh(a)*d;
            auto change=(std::cosh(a)-1.0)*d-std::sinh(a)*h;
            j[0]+=right/a*change; j[1]+=up/a*change;
            if(!CleanLorentz(j)) { ViewLimit=true; break; }
            LorentzView=j;
        }
    }
}

void FGeodesicCamera::RollSpacelike(double angle)
{
    if(BridgeActive) return;
    auto& j=SpacelikeMode==0?CompactView:LorentzView;
    auto r=j[0], v=j[1];
    j[0]=std::cos(angle)*r+std::sin(angle)*v;
    j[1]=std::cos(angle)*v-std::sin(angle)*r;
}

glm::dvec4 FGeodesicCamera::LookRay(const glm::quat& orientation) const
{
    auto view=CameraView(orientation);
    if(BridgeActive && OpticalScale()==0.0)
    {
        auto axis=CameraBoostAxis();
        double future=UsesSpacelikeView()?std::copysign(1.0,axis.w):TimeOrientation;
        return -future*CameraBaseFrame()*(glm::dvec4(1,0,0,0)+axis);
    }
    auto p=UsesSpacelikeView()?view[0]+view[3]:view[0]-view[3];
    return -(OpticalFrame()*p);
}

glm::dmat3 FGeodesicCamera::ViewAxes(const glm::quat& orientation) const
{
    glm::dmat3 h(glm::mat3_cast(glm::conjugate(orientation)));
    h[2] = -h[2];
    return ViewCorrection * h;
}

glm::dvec3 FGeodesicCamera::ThrustCoefficients(const glm::vec3& input, const glm::quat& orientation) const
{
    if (BridgeActive) return glm::dvec3(0.0);
    if(UsesSpacelikeView())
    {
        auto view=CameraView(orientation);
        double scale=std::abs(view[0].x);
        if(scale<1e-4) return glm::dvec3(0.0);
        auto a=(double(input.x)*view[1]+double(input.y)*view[2]+double(input.z)*view[3])/scale;
        return glm::dvec3(a.y,a.z,a.w);
    }
    return ViewAxes(orientation) * glm::dvec3(input.x,input.y,-input.z);
}

double FGeodesicCamera::LocalSpeed(double a, double Q)
{
    double gd[4][4], gu[4][4], radius;
    ComputeMetric(State, a, Q, 1.0, UniverseSign, IsOutgoing, gd, gu, radius);
    glm::dvec4 u = Tangent();
    double norm = double(CausalSign);
    if (BridgeActive)
    {
        double f=BridgeFraction();
        u=Basis(State)*((1.0-f)*glm::dvec4(1,0,0,0)+f*BridgeEndBasis[0]);
        norm=CausalSign*(1.0-2.0*f);
    }
    double omega = -glm::dot(u,Metric(gd)*ReferenceDirection(gd, gu));
    double spatial2 = omega*omega + norm;
    return std::sqrt(std::max(0.0,spatial2))/std::abs(omega);
}

bool FGeodesicCamera::StartCausalBridge(double a, double Q)
{
    if (BridgeActive || std::abs(LocalSpeed(a,Q)-1.0) > BridgeBand) return false;
    if(CausalSign==1 && std::abs(CameraView(ViewOrientation)[0].x)<1e-4)
    { ViewLimit=true; return false; }
    double gd[4][4], gu[4][4], radius;
    ComputeMetric(State, a, Q, 1.0, UniverseSign, IsOutgoing, gd, gu, radius);
    glm::dmat4 g = Metric(gd), b = Basis(State);
    glm::dvec4 lab = ReferenceDirection(gd, gu), sig(CausalSign,1,1,-CausalSign);
    double omega = -glm::dot(b[0],g*lab), k = std::sqrt(omega*omega+CausalSign);
    if (!(k > 0.0) || !std::isfinite(k) || std::abs(omega) < 1e-8) return false;
    TimeOrientation = omega < 0.0 ? -1.0 : 1.0;
    glm::dvec4 u1 = (std::abs(omega)*b[0]+TimeOrientation*double(CausalSign)*lab)/k;
    auto components = [&](glm::dvec4 v)
    {
        glm::dvec4 out(0.0);
        for (int j=0;j<4;++j) out[j]=glm::dot(b[j],g*v)/sig[j];
        return out;
    };
    BridgeEndBasis[0] = components(u1);
    if (CausalSign == 1)
    {
        BridgeEndBasis[0]=glm::dvec4(0,0,0,TimeOrientation);
        BridgeEndBasis[1]=glm::dvec4(0,1,0,0);
        BridgeEndBasis[2]=glm::dvec4(0,0,1,0);
        BridgeEndBasis[3]=glm::dvec4(-1,0,0,0);
    }
    else
    {
        BridgeEndBasis[0].x=0.0;
        BridgeEndBasis[0]/=glm::length(glm::dvec3(BridgeEndBasis[0].y,BridgeEndBasis[0].z,BridgeEndBasis[0].w));
        BridgeEndBasis[3]=glm::dvec4(TimeOrientation,0,0,0);
        glm::dvec3 f=glm::normalize(glm::dvec3(BridgeEndBasis[0].y,BridgeEndBasis[0].z,BridgeEndBasis[0].w));
        glm::dvec3 r(1,0,0); r-=glm::dot(r,f)*f;
        if (glm::length(r)<1e-6) { r=glm::dvec3(0,1,0); r-=glm::dot(r,f)*f; }
        r=glm::normalize(r);
        glm::dvec3 v=glm::cross(f,r);
        BridgeEndBasis[1]=glm::dvec4(0,r.x,r.y,r.z);
        BridgeEndBasis[2]=glm::dvec4(0,v.x,v.y,v.z);
    }
    // 在目标机身中保存同一中心光线和横滚；桥接只 boost 机身，不重建镜头。
    auto view=CameraView(ViewOrientation), inverse=glm::inverse(BridgeEndBasis);
    auto p=inverse*(CausalSign==1?view[0]+view[3]:view[0]-view[3]);
    glm::dmat3 target(1.0);
    int timeIndex=CausalSign==1?0:3;
    if(std::abs(p[timeIndex])<1e-12) return false;
    for(int j=0;j<2;++j)
    {
        auto e=inverse*view[j+1];
        e-=e[timeIndex]/p[timeIndex]*p;
        target[j]=glm::normalize(CausalSign==1?glm::dvec3(e.y,e.z,e.w):glm::dvec3(e.y,e.z,e.x));
    }
    target[2]=-(CausalSign==1?glm::dvec3(p.y,p.z,p.w):glm::dvec3(p.y,p.z,p.x))/std::abs(p[timeIndex]);
    target=CleanCompact(target);
    if(CausalSign==-1)
    {
        auto candidate=*this;
        candidate.CausalSign=1; candidate.SpacelikeMode=0; candidate.CompactView=target;
        candidate.SpacelikeChart=target[2].z<0?-1:1;
        if(SpacelikeMode==1 && !candidate.SetSpacelikeMode(1)) { ViewLimit=true; return false; }
        CompactView=target; LorentzView=candidate.LorentzView; SpacelikeChart=candidate.SpacelikeChart;
    }
    else
    {
        glm::dmat3 h(glm::mat3_cast(glm::conjugate(ViewOrientation))); h[2]=-h[2];
        ViewCorrection=target*glm::transpose(h);
    }
    BridgeElapsed=0.0;
    BridgeActive=true;
    IntegrationFailed=false;
    UnadvancedTime=0.0;
    return true;
}

void FGeodesicCamera::AdvanceFrame(double DeltaProperTime, double RealSeconds, double a, double Q)
{
    UniverseOffset = 0;
    if (BridgeActive) AdvanceBridge(RealSeconds);
    else if (DeltaProperTime != 0.0)
    {
        // 历史未就绪或子步预算耗尽时，剩余参数长度属于下一帧，不能丢弃。
        Advance(DeltaProperTime + UnadvancedTime, a, Q);
    }
}

void FGeodesicCamera::AdvanceBridge(double RealSeconds)
{
    if (!BridgeActive || !(RealSeconds > 0.0)) return;
    BridgeElapsed=std::min(BridgeDuration,BridgeElapsed+RealSeconds);
    // 此帧不积累或补走固有时，连结束帧也保持同一时空事件。
    if (BridgeElapsed >= BridgeDuration) FinishCausalBridge();
}

void FGeodesicCamera::FinishCausalBridge()
{
    // 换用新的类时轴，保留同一个全局未来锥；KS 局部参考轴可能朝向全局过去。
    const int oldTimeAxis=CausalSign==-1?0:3, newTimeAxis=CausalSign==-1?3:0;
    GlobalTimeOrientation*=std::copysign(1.0,BridgeEndBasis[newTimeAxis][oldTimeAxis]);
    glm::dmat4 end=Basis(State)*BridgeEndBasis;
    for(int j=0;j<4;++j)
        for(int i=0;i<4;++i) State[4+4*j+i]=end[j][i];
    CausalSign=-CausalSign;
    BridgeActive=false;
}
} // namespace Npgs
