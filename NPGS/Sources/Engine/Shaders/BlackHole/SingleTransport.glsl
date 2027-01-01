#include "SingleRadialFade.h"

float TransportBoundary()
{
    return SingleFadeRadius > 0.0 ? SingleFadeRadius : max(501.0, iSpin * 2.0);
}

// 输入有符号的BL半径r，返回(w, dw/dr)。
vec2 TransportFade(float r)
{
    vec2 fade = SingleRadialFade(abs(r), TransportBoundary());
    return vec2(fade.x, sign(r) * fade.y);
}

// 将坐标切线的径向分量由dr换成ds，输入位置、自旋、有符号r和dw/dr。
vec3 RadialFrameVector(vec3 v, vec3 x, float a, float r, float slope)
{
    if (slope == 0.0)
        return v;

    float planar = r / (r * r + a * a);
    vec3 n = vec3(planar * x.x, x.y / r, planar * x.z);
    return v + (0.5 * slope * dot(n, v) / dot(n, n)) * n;
}

const float EPS = 1e-16;

// Outgoing转Ingoing时，时间和绕Y轴的方位角之差。
struct ChartShift
{
    float Time;
    float Phase;
};

// 标准KN的换系原函数，输入有符号r和黑洞参数。
ChartShift KerrChartShift(float r, float M, float a, float Q2)
{
    float a2 = a * a;
    float M2 = M * M;
    precise float Delta = r * r - 2.0 * M * r + a2 + Q2;
    float delta_disc = M2 - (a2 + Q2);
    float F_r = 0.0;
    float g_r = 0.0;
    float abs_Delta_safe = max(abs(Delta), EPS);

    if (delta_disc > EPS)
    {
        // [情形 A: 非极端黑洞]
        float K = sqrt(delta_disc);
        float r_plus = M + K;
        float r_minus = (a2 + Q2) / r_plus;

        float x = r - M;
        float u = K / x;
        float integral;
        if (abs(u) < 0.1)
        {
            // K很小或|r|很大时，log里的比值趋近于1。展开atanh(K/(r-M))/K。
            float u2 = u * u;
            integral = -2.0 * (1.0 + u2 * (1.0 / 3.0 + u2 * (0.2 + u2 / 7.0))) / x;
        }
        else
        {
            float frac = abs(r - r_plus) / max(abs(r - r_minus), EPS);
            integral = log(max(frac, EPS)) / K;
        }
        F_r = 2.0 * M * log(abs_Delta_safe) + (2.0 * M2 - Q2) * integral;
        g_r = a * integral;
    }
    else if (delta_disc < -EPS)
    {
        // [情形 B: 裸奇点 (无视界)]
        float K = sqrt(NakedKerrGapSquared(M, a, Q2));
        float integral = NakedKerrPhaseIntegral(r - M, K);
        F_r = 2.0 * M * log(abs_Delta_safe) + 2.0 * (2.0 * M2 - Q2) * integral;
        g_r = 2.0 * a * integral;
    }
    else
    {
        // [情形 C: 极端黑洞]
        float rM = r - M;
        float safe_rM = sign(rM) * max(abs(rM), EPS);
        if (safe_rM == 0.0)
            safe_rM = EPS;
        float ln_rM = log(max(abs(rM), EPS));

        F_r = 4.0 * M * ln_rM - 2.0 * (2.0 * M2 - Q2) / safe_rM;
        g_r = -2.0 * a / safe_rM;
    }

    g_r += 2.0 * atan(a, r);
    return ChartShift(F_r, g_r);
}

// 近区KN原函数的积分常数，零点取在正r外边界。
ChartShift ChartOrigin(float M, float a, float Q2)
{
    ChartShift ref = KerrChartShift(100.0, M, a, Q2);
    float boundary = TransportBoundary();
    vec2 tail = SingleFarShift(100.0, boundary, 1.0, M, a, Q2, boundary);
    return ChartShift(ref.Time + tail.x, ref.Phase + tail.y);
}

// Outgoing转Ingoing。在外边界令两系的时钟和方位角相同。
// 输入有符号的r。穿过r=0后，原函数仍用同一积分常数。
ChartShift RadialChartShift(float r, float M, float a, float Q2)
{
    float boundary = TransportBoundary();
    if (r >= boundary)
        return ChartShift(0.0, 0.0);

    if (r >= 100.0)
    {
        vec2 tail = SingleFarShift(r, boundary, 1.0, M, a, Q2, boundary);
        return ChartShift(-tail.x, -tail.y);
    }

    ChartShift origin = ChartOrigin(M, a, Q2);
    ChartShift shift = KerrChartShift(max(r, -100.0), M, a, Q2);
    shift.Time -= origin.Time;
    shift.Phase -= origin.Phase;
    if (r < -100.0)
    {
        vec2 extra = SingleFarShift(100.0, min(-r, boundary), -1.0, M, a, Q2, boundary);
        shift.Time += extra.x;
        shift.Phase += extra.y;
    }
    return shift;
}

// 单洞核心中，动量和标架的径向分量都按ds表示。位置仍用r。
// 输入有符号r，返回(dT/ds,dφ/ds)。
vec2 ChartSlopes(float r, float M, float a, float Q2)
{
    float rr = r * r + a * a;
    float mass = (2.0 * M * r - Q2) * TransportFade(r).x;
    float delta = rr - mass;
    float safeDelta = delta < 0.0 ? -max(abs(delta), EPS) : max(abs(delta), EPS);
    float time = 2.0 * mass / safeDelta;
    return vec2(time, time * a / rr);
}

vec3 RotateChartDirection(vec3 direction, float phase)
{
    float cs = cos(phase), sn = sin(phase);
    return vec3(cs * direction.x + sn * direction.z, direction.y, cs * direction.z - sn * direction.x);
}

// 笛卡尔Kerr-Schild坐标换系，Y轴为自旋轴。
// 输入有符号r、M、a、Q²。OutToIn为true时由Outgoing转Ingoing。
// X为事件(x,y,z,T)，P为协变四动量，二者都在原地更新。
void TransportChartAtRadius(inout vec4 X, float r, inout vec4 P, float M, float a, float Q2, bool OutToIn)
{
    float a2 = a * a;
    float r2 = r * r;
    float rr = r2 + a2;
    float inv = r / max(1e-12, r2 * r2 + a2 * X.y * X.y);
    vec3 gradient = vec3(r2 * X.x, rr * X.y, r2 * X.z) * inv;
#ifdef NPGS_SIGNED_CAMERA
    if (NPGS_SIGNED_CAMERA && a != 0.0)
    {
        float side = floatBitsToInt(r) < 0 ? -1.0 : 1.0;
        float mu = r == 0.0 ? side * sqrt(1.0 - dot(X.xz, X.xz) / a2) : X.y / r;
        gradient = vec3(r * X.x, rr * mu, r * X.z) / (r2 + a2 * mu * mu);
    }
#endif

    ChartShift shift = RadialChartShift(r, M, a, Q2);
    vec2 slope = ChartSlopes(r, M, a, Q2);
    float direction = OutToIn ? 1.0 : -1.0;

    // P_T和L_y不变，径向动量的修正沿∇r。
    float Ly = X.z * P.x - X.x * P.z;
    P.xyz -= direction * (P.w * slope.x + Ly * slope.y) * gradient;
    X.xyz = RotateChartDirection(X.xyz, direction * shift.Phase);
    X.w += direction * shift.Time;
    P.xyz = RotateChartDirection(P.xyz, direction * shift.Phase);
}

// 只有空间侧符号时，从X反求r。
void TransportChart(inout vec4 X, float Side, inout vec4 P, float M, float a, float Q2, bool OutToIn)
{
    float r = KerrSchildRadius(X.xyz, a, Side);
    TransportChartAtRadius(X, r, P, M, a, Q2, OutToIn);
}
