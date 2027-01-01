// 局部读出曲线只在当前材质段内有效。沿仿射参数的 Hermite 余项除以
// (1 + u Δr/r₀)²，使大跨径区间内的 1/r 与 1/r² 项仍可准确表示。
struct StreamCurveState
{
    vec4 Left;
    vec4 Right;
    float RelativeRadius;
    float InverseStep;
    float AxialExtent;
    float PlanarExtent;
};
StreamCurveState streamCurve;

vec4 StreamMaterialPoint(vec4 linear, float u)
{
    float denominator = 1.0 + streamCurve.RelativeRadius * u;
    float weight = u * (1.0 - u) / (denominator * denominator);
    return linear + weight * mix(streamCurve.Left, streamCurve.Right, u);
}

// 输入两端之差及插值参数u，返回dX/dλ。
vec4 StreamMaterialTangent(vec4 chord, float u)
{
    float inv = 1.0 / (1.0 + u * streamCurve.RelativeRadius);
    float drift = 1.0 - u * (2.0 + streamCurve.RelativeRadius);
    vec4 c = mix(streamCurve.Left, streamCurve.Right, u);
    vec4 dc = streamCurve.Right - streamCurve.Left;
    vec4 d = chord + inv * inv * (drift * inv * c + u * (1.0 - u) * dc);

    return d * streamCurve.InverseStep;
}

// 仅在实际进入发射体后按局部曲线切向恢复协变动量，保持守恒的 −E。
// d[u(1−u) / D²]/du = [1−u(2+Δr/r₀)]/D³。
vec4 StreamMaterialCovector(vec4 X, vec4 chord, float u, float pt, float r, float a, float q2, bool outgoing)
{
    vec4 d = StreamMaterialTangent(chord, u);
    KerrGeometry geometry;
    vec2 fade = TransportFade(r);
    d.xyz = RadialFrameVector(d.xyz, X.xyz, a, r, fade.y);
    ComputeGeometryAtRadius(X.xyz, r, a, q2, fade.x, outgoing, geometry);
    return vec4(LowerIndex(d, geometry).xyz, pt);
}

void transformKerrSchild_YSpin(inout vec4 x, float side, inout vec4 p,
                              float mass, float a, float q2, bool outgoing)
{
    TransportChart(x, side, p, mass, a, q2, outgoing);
}

#include "SingleMaterialFrequency.glsl"
#include "SingleMaterials.glsl"

// 光路只交付同一 KS 图中的相邻事件及协变动量。
// 材质状态保存采样相位、发射体参数和已经积累的偏振量。
struct MediaState
{
    float DiskPhase;
    float JetPhase;
    float DiskArgument;
    float PeakTemperature;
    float ShellAngle;
    bool Disk;
    bool Jet;
    bool Image;
    vec2 PolarizationX;
    vec2 PolarizationY;
    vec2 Stokes;
};
MediaState media;

vec2 MediaBounds()
{
    vec2 bounds = media.Disk ? vec2(iInterRadiusRs, iOuterRadiusRs) : vec2(0.0);
    if (media.Jet)
    {
#if NPGS_BH_LEGACY_MATERIALS
        // 喷流满足 ρ > 0.7 r_in + 0.15 |y|，而 ρ² ≤ r² + a²。
        float a = 0.5 * iSpin;
        float rho = 0.7 * iInterRadiusRs;
        float inner = sqrt(max(0.0, rho * rho - a * a));
        bounds = vec2(media.Disk ? min(bounds.x, inner) : inner, max(bounds.y, JET_LENGTH_RS));
#else
        bounds = vec2(0.0, max(bounds.y, length(vec2(JET_LENGTH_RS, JetEnvelopeRadius()))));
#endif
    }
    // 盘和喷流都只在正半径发射。光子环的驻留角还需要盘内缘之内的弧段。
    if (media.Disk && (iPhotonRingBoost > 0.0 || iPhotonRingColorTempBoost > 0.0))
        bounds.x = 0.0;
    if (!media.Disk && !media.Jet)
        bounds = vec2(1e30, -1e30);
    if (media.Image)
    {
        // 赤道面上ρ²=r²+a²，图片四角的柱半径是对角线的一半。
        float a = 0.5 * iSpin;
        vec2 rho = vec2(max(iInterRadiusRs, 0.0), 0.5 * iOuterRadiusRs);
        vec2 r = sqrt(max(vec2(0.0), rho * rho - a * a));
        bounds = vec2(min(bounds.x, r.x), max(bounds.y, r.y));
    }
    bounds.x = max(0.0, bounds.x);
    return bounds;
}

void BeginMedia(BlackHoleRay ray, bool naked, float horizon)
{
    CameraObserverEnergy = ray.Observation.Energy;
    DensePath.Active = false;
    DensePath.Hit = false;
    media.Disk = iInterRadiusRs < iOuterRadiusRs && (iThinRs > 0.0 || iHopper != 0.0)
              && (iBrightmut > 0.0 || iDarkmut > 0.0);
    media.Jet = JetIsVisible();
    media.DiskPhase = ray.DiskPhase;
    media.JetPhase = ray.JetPhase;
    media.ShellAngle = 0.0;
    media.PolarizationX = ray.PolarizationX;
    media.PolarizationY = ray.PolarizationY;
    media.Stokes = vec2(0.0);
    media.DiskArgument = ThermalDiskArgument(iBlackHoleMassSol, iSpin, iMu, iAccretionRate);
    media.PeakTemperature = pow(media.DiskArgument * 0.05665278, 0.25);
#ifdef NPGS_BH_NO_IMAGE_DISK
    media.Image = false;
#else
    media.Image = iUseImageDisk != 0 && iDarkmut > 0.0
               && 0.5 * iOuterRadiusRs > max(iInterRadiusRs, abs(0.5 * iSpin));
#endif
    SurfaceHit = false;
    SurfaceRadius = iDensestarsurfaceR;
    if (!naked && SurfaceRadius <= horizon) SurfaceRadius = 0.0;
    bool emitters = ray.Materials && iBlackHoleMassSol > 0.0 && (media.Disk || media.Jet || media.Image);
    MediaEnabled = emitters || SurfaceRadius != 0.0;
    MediaRange = emitters ? MediaBounds() : vec2(1e30, -1e30);
}

void ShadeMedia(inout vec4 color, vec4 x0, vec4 p0, vec4 x1, vec4 p1,
                float r0, float r1, bool outgoing)
{
    float a = iSpin * CONST_M;
    float q2 = iQ2 * CONST_M * CONST_M;
    if (media.Disk)
    {
        if ((iPhotonRingBoost > 0.0 || iPhotonRingColorTempBoost > 0.0)
            && r1 < 1.6 + pow(abs(iSpin), 0.666666) && min(r0, r1) > 0.0)
        {
            // 与原材质相同，仅驻留角在 ingoing KS 图中估计。
            vec4 start = x0, end = x1;
            if (outgoing)
            {
                TransportPositionAtRadius(start, r0, CONST_M, a, q2, true);
                TransportPositionAtRadius(end, r1, CONST_M, a, q2, true);
            }
            vec3 chord = end.xyz - start.xyz;
            float distance = length(chord);
            float scale = distance * length(end.xz);
            float rotation = scale > 0.0 ? dot(-chord.xz, vec2(end.z, -end.x)) / scale : 0.0;
            float rot = clamp(1.0 + iBoostRot * rotation * clamp(iSpin, -1.0, 1.0), 0.0, 2.0);
            float slope = distance > 0.0 ? (r1 - r0) / distance : 0.0;
            media.ShellAngle += distance / (0.5 * (r0 + r1)) / (1.0 + 1000.0 * slope * slope)
                * rot * clamp(11.0 - 10.0 * (iSpin * iSpin + iQ2), 0.0, 1.0);
        }
        color = DiskColor(color, x1, x0, p1, p0, -p0.w,
            iInterRadiusRs, iOuterRadiusRs, iThinRs, iHopper, iBrightmut, iDarkmut,
            iReddening, iSaturation, media.DiskArgument, iBlackbodyIntensityExponent,
            iRedShiftColorExponent, iRedShiftIntensityExponent, media.PeakTemperature, 1.0,
            abs(r0), abs(r1), a, q2, outgoing, media.ShellAngle,
#if !NPGS_BH_LEGACY_MATERIALS
            1.0 / streamCurve.InverseStep,
#endif
            media.DiskPhase, media.PolarizationX, media.PolarizationY, media.Stokes);
    }
    if (media.Jet)
    {
        color = JetColor(color, x1, x0, p1, p0, -p0.w,
            iInterRadiusRs, iOuterRadiusRs, iJetRedShiftIntensityExponent, iJetBrightmut,
            iReddening, iJetSaturation, iAccretionRate, iJetShiftMax, a, q2, outgoing, media.JetPhase);
    }
}
