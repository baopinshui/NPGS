// 正侧旧盘和喷流共用 y/r=b sinχ 的包围区间。角度以 π 为单位，
// 只缓存相机状态导出的相位和速度界，之后角向步可以原地推进。
struct MediaEnvelope
{
    float Height;
    float Start;
    float MinRate;
    float MaxRate;
};
MediaEnvelope mediaEnvelope;

void StreamAngularInit()
{
    mediaEnvelope.Height = 0.0;
    float y = observation.Angular.N.y;
    float w = observation.Angular.W.y;
    float a2e2 = observation.Angular.AE2;
    float d = observation.Angular.Norm - a2e2;
    float carter = w * w + y * y * (d + a2e2 * y * y);
    if (d <= 0.0 || carter <= 0.0)
        return;

    float omega2 = 0.5 * (d + sqrt(d * d + 4.0 * a2e2 * carter));
    float b2 = carter / omega2;
    mediaEnvelope.Height = sqrt(b2);
    mediaEnvelope.Start = atan(y * sqrt(omega2 + a2e2 * y * y), w) / kPi;
    mediaEnvelope.MinRate = sqrt(omega2) / kPi;
    mediaEnvelope.MaxRate = sqrt(omega2 + a2e2 * b2) / kPi;
}

struct StreamKnot
{
    vec4 Point;      // r、γ、坐标片内绕轴角、径向坐标时
    float V;         // ds/dγ，100Rs内即dr/dγ
    float F;         // l^μ p_μ
};

// 单调支的两端都使用当前坐标片。转向点在两个片内各读一次。
StreamKnot StreamKnotAt(vec4 point, float chart, bool inward)
{
    NearRayOrbit o = radialPlan.Orbit;
    float r = point.x;
    if (radialPlan.Stationary)
        return StreamKnot(point, 0.0, radialPlan.StationaryF);
    float rr = r * r + o.a * o.a;
    float mass = (r - o.Q2) * (abs(r) <= 100.0 ? 1.0 : TransportFade(r).x);
    float p = fma(o.E, r * r, o.a * fma(o.a, o.E, -o.L));
    float delta = rr - mass;
    float potential = fma(-delta, o.K, p * p);
    if (!StreamBounded && o.HasRoot && abs(r) <= 100.0)
    {
        float x = o.Side * (r - o.Root);
        p = fma(o.E * (r - o.Root), r + o.Root, o.RootP);
        potential = x * (o.Side * o.RootDerivative + x * (6.0 * o.E * o.E * o.Root * o.Root + o.B +
                         x * (4.0 * o.Side * o.E * o.E * o.Root + o.E * o.E * x)));
    }
    if (StreamBounded && (r == radialPlan.Bounds.x || r == radialPlan.Bounds.y))
        potential = 0.0;
    float v = (inward ? 1.0 : -1.0) * sqrt(max(0.0, potential));
    float f = abs(p - chart * v) > abs(p + chart * v) ? o.K / (p - chart * v) : (p + chart * v) / delta;
    return StreamKnot(point, v, f);
}

// 由端点在同一坐标片内的守恒量直接求协变动量和切向。
RayCoordinates StreamCoordinates(StreamKnot knot, float chart, out float polar)
{
    NearRayOrbit o = radialPlan.Orbit;
    float r = knot.Point.x;
    float rr = r * r + o.a * o.a;
    float rho = sqrt(rr);
    vec3 n, w;
    StreamAdvanceAngular(knot.Point.y, n, w, polar);
    float cs = cos(knot.Point.z), sn = sin(knot.Point.z);
    n = normalize(vec3(cs * n.x + sn * n.z, n.y, -sn * n.x + cs * n.z));
    w = vec3(cs * w.x + sn * w.z, w.y, -sn * w.x + cs * w.z);
    w -= dot(n, w) * n;

    float sigma = r * r + o.a * o.a * n.y * n.y;
    float p = fma(o.E, r * r, o.a * fma(o.a, o.E, -o.L));
    float pr = chart * (rr * knot.F - p);
    float radial = (r * pr - o.a * o.a * n.y * w.y) / sigma;
    vec4 P = vec4((w.x + radial * n.x) / rho, (r * w.y + pr * n.y) / sigma, (w.z + radial * n.z) / rho, -o.E);
    vec4 X = vec4(vec3(rho, r, rho) * n, knot.Point.w + o.a * o.a * o.E * polar);
    vec3 l = vec3((chart * r * n.x - o.a * n.z) / rho, chart * n.y, (chart * r * n.z + o.a * n.x) / rho);
    vec2 fade = TransportFade(r);
    float mass = (r - o.Q2) * fade.x;
    vec4 K = vec4(P.xyz, o.E) - (mass * knot.F / sigma) * vec4(l, -1.0);

    // 位置插值用坐标切线，径向速度从ds/dλ换回dr/dλ。
    vec3 radialAxis = vec3(r * n.x / rho, n.y, r * n.z / rho);
    K.xyz -= (fade.y / (2.0 + fade.y) * knot.V / sigma) * radialAxis;
    return RayCoordinates(X, P, K);
}

vec4 StreamHermite(vec4 a, vec4 b, vec4 da, vec4 db, float u)
{
    vec4 chord = b - a;
    return mix(a, b, u) + u * (1.0 - u) * mix(da - chord, chord - db, u);
}

// 转角较大的面板用 γ 读取内部点。先消去坐标时的径向线性项；
// 在两端均远离零点时插值 1/r，使远端的径向变化有界。
vec4 StreamSlope(StreamKnot knot, float chart, bool inverseR)
{
    NearRayOrbit o = radialPlan.Orbit;
    float r = knot.Point.x;
    float rr = r * r + o.a * o.a;
    vec2 fade = TransportFade(r);
    float mass = (r - o.Q2) * fade.x;
    float dr = knot.V / (1.0 + 0.5 * fade.y);
    float dphi = o.a * (mass * knot.F - o.a * o.L) / rr;
    float dt = rr * knot.F + o.a * o.L - o.a * o.a * o.E;
    return vec4(inverseR ? -dr / (r * r) : dr, 1.0, dphi, dt);
}

// 有向 KS 片 χ 下 F=(P+χv)/Δ，v=dr/dγ。
// v'=2ErP−Δ'K/2，故 F'=χF(2Er−Δ'F/2)，没有视界分母。
// 只在同一面板内需要中间位置时计算，原有径向求积完全不变。
vec4 StreamSecond(StreamKnot knot, float chart, bool inverseR)
{
    NearRayOrbit o = radialPlan.Orbit;
    if (radialPlan.Stationary)
        return vec4(0.0);
    float r = knot.Point.x;
    float rr = r * r + o.a * o.a;
    vec2 fade = abs(r) <= 100.0 ? vec2(1.0, 0.0) : TransportFade(r);
    float mass = (r - o.Q2) * fade.x;
    float massSlope = fade.x + (r - o.Q2) * fade.y;

    float deltaHalfSlope = r - 0.5 * massSlope;
    float p = fma(o.E, rr, -o.a * o.L);
    float vSlope = fma(2.0 * o.E * r, p, -deltaHalfSlope * o.K);
    float fSlope = chart * knot.F * fma(-deltaHalfSlope, knot.F, 2.0 * o.E * r);
    float dphi = o.a * (mass * knot.F - o.a * o.L) / rr;
    float d2phi = (o.a * (massSlope * knot.V * knot.F + mass * fSlope) - 2.0 * r * knot.V * dphi) / rr;
    float d2time = 2.0 * r * knot.V * knot.F + rr * fSlope;
    float g = 1.0 + 0.5 * fade.y;
    float dg = 0.5 * SingleRadialFadeSecond(abs(r), TransportBoundary());
    float dr = knot.V / g;
    float d2r = (vSlope - dg * knot.V * dr) / (g * g);
    if (inverseR)
        d2r = (2.0 * dr * dr / r - d2r) / (r * r);
    return vec4(d2r, 0.0, d2phi / g, d2time / g);
}

StreamKnot StreamInsidePanel(StreamKnot a, StreamKnot b, float chart, bool inward, float u)
{
    bool inverseR = min(a.Point.x, b.Point.x) > 0.0;
    vec4 p = a.Point, q = b.Point;
    p.w += chart * (p.x + 0.5 * (TransportFade(p.x).x - 1.0));
    q.w += chart * (q.x + 0.5 * (TransportFade(q.x).x - 1.0));
    if (inverseR)
    {
        p.x = 1.0 / p.x;
        q.x = 1.0 / q.x;
    }
    float h = q.y - p.y;
    vec4 d0 = h * StreamSlope(a, chart, inverseR);
    vec4 d1 = h * StreamSlope(b, chart, inverseR);
    vec4 a0 = 0.5 * h * h * StreamSecond(a, chart, inverseR);
    vec4 a1 = 0.5 * h * h * StreamSecond(b, chart, inverseR);

    // 在三次曲线的两端用二阶导数补齐五次项；不改任一端点及一阶导数。
    vec4 correction = 3.0 * (q - p) - d0 - d1;
    float weight = u * (1.0 - u);
    vec4 point = StreamHermite(p, q, d0, d1, u) + weight * weight * mix(a0 + d0 - correction,
                                                                       a1 - d1 + correction, u);
    if (inverseR)
        point.x = 1.0 / point.x;
    point.w -= chart * (point.x + 0.5 * (TransportFade(point.x).x - 1.0));
    return StreamKnotAt(point, chart, inward);
}

// 对 u=1/r 有 u''=−κ u。令 G 解同一方程且 G(0)=0，G'(0)=1，
// 则 (G/u)'=u₀/u²，严格有 ∫r²dγ=r₀r₁G(h)。以线性 Volterra 项的
// 权重 6t(1−t) 对 κ 求平均，匹配到端值和一阶导数后作 sinc 展开。
float AngularAffine(StreamKnot start, StreamKnot end, float polarDifference)
{
    NearRayOrbit o = radialPlan.Orbit;
    float h = end.Point.y - start.Point.y;
    vec2 u = 1.0 / vec2(start.Point.x, end.Point.x);
    vec2 kappa = -o.B - u * (1.5 * o.K + 2.0 * o.C * u);
    vec2 dk = (1.5 * o.K + 4.0 * o.C * u) * u * u * vec2(start.V, end.V);
    float x = h * h * (0.5 * (kappa.x + kappa.y) + 0.1 * h * (dk.x - dk.y));
    float g = h * (1.0 - x * (1.0 / 6.0 - x * (1.0 / 120.0 - x / 5040.0)));
    return -start.Point.x * end.Point.x * g - o.a * o.a * polarDifference;
}

// 跨零点、渐隐区和网格短段只用弦长估计拟合所需的仿射跨度。
float ChordAffine(RayCoordinates a, RayCoordinates b)
{
    vec3 delta = b.Position.xyz - a.Position.xyz;
    vec3 change = b.Tangent.xyz - a.Tangent.xyz;
    float average2 = 0.5 * (dot(a.Tangent.xyz, a.Tangent.xyz) + dot(b.Tangent.xyz, b.Tangent.xyz));
    return sqrt(dot(delta, delta) / (average2 - dot(change, change) / 12.0));
}

// R为给定的有符号半径。星面四速度的归一化因子为√(ΣΔ)/(R²+a²)，
// 故发射能量只要E、L和命中纬度。输入当前KS图中的交点，返回合成颜色。
vec4 DenseSurfaceAt(vec4 color, vec4 point, bool outgoing, NearRayOrbit o)
{
    float r = SurfaceRadius;
    float rr = r * r + o.a * o.a;
    float mu = point.y / r;
    float sigma = r * r + o.a * o.a * mu * mu;
    float delta = fma(r - 0.5, r - 0.5, o.a * o.a + o.Q2 - 0.25);
    if (abs(r) > 100.0)
        delta = rr - (r - o.Q2) * TransportFade(r).x;
    float p = fma(o.E, r * r, o.a * fma(o.a, o.E, -o.L));
    float energy = p / sqrt(sigma * delta);
    if (outgoing)
        TransportPositionAtRadius(point, r, CONST_M, o.a, o.Q2, true);
    return ShadeDenseSurface(color, point, o.a / rr, energy);
}

// 径向积分已经到达星面。输入终点的方位角和坐标时，再加上球面运动贡献的时延。
vec4 ReadDenseSurface(vec4 color, vec3 prefix, bool outgoing)
{
    NearRayOrbit o = radialPlan.Orbit;
    vec3 n, w;
    float polar;
    StreamAdvanceAngular(observation.Angular.Gamma, n, w, polar);
    float r = SurfaceRadius;
    float rho = sqrt(r * r + o.a * o.a);
    n = RotateChartDirection(normalize(n), prefix.y);
    vec4 point = vec4(vec3(rho, r, rho) * n, prefix.z + o.a * o.a * o.E * polar);
    return DenseSurfaceAt(color, point, outgoing, o);
}

// 输入同一坐标片的两个端点、仿射跨度和半径比，准备中间点的读出曲线。
void SetStreamCurve(RayCoordinates a, RayCoordinates b, float affine, float ratio)
{
    vec4 delta = b.Position - a.Position;
    vec4 left = -affine * a.Tangent - delta;
    vec4 right = delta + affine * b.Tangent;
    streamCurve.InverseStep = -1.0 / affine;
    streamCurve.Left = left;
    streamCurve.Right = right * (ratio * ratio);
    streamCurve.RelativeRadius = ratio - 1.0;

    // k=u(1-u)，k lerp(r₀²,r₁²) / lerp(r₀,r₁)² = k + (k Δr / lerp(r₀,r₁))²。
    float s = sqrt(ratio);
    float extra = (s - 1.0) / (s + 1.0);
    vec3 extent = (0.25 + extra * extra) * max(abs(left.xyz), abs(right.xyz));
    streamCurve.AxialExtent = extent.y;
    streamCurve.PlanarExtent = length(extent.xz);
}

// 有理三次曲线与赤道面求交。用弦上的交点起算，代入两次y及其导数。
// 取(起点,终点]，恰好落在公共端点上的图片只合成一次。
float ImageCrossing(float y0, float y1)
{
    float u = y0 / (y0 - y1);
    float l = streamCurve.Left.y;
    float d = streamCurve.Right.y - l;
    float q = streamCurve.RelativeRadius;
    for (int i = 0; i < 2; ++i)
    {
        float inv = 1.0 / (1.0 + q * u);
        float w = u * (1.0 - u) * inv * inv;
        float dw = (1.0 - u * (2.0 + q)) * inv * inv * inv;
        float y = mix(y0, y1, u) + w * (l + d * u);
        float dy = y1 - y0 + dw * (l + d * u) + w * d;
        u -= y / dy;
    }
    return u;
}

// 输入交点、所在KS图、光子的E和L，返回图片的预乘颜色及不透明度。
// 赤道上ρ²=r²+a²，圆轨道发射体的共动能量正比于E−ΩL。
vec4 ImageAt(vec4 point, bool outgoing, float energy, float angularMomentum, out float r)
{
    float a = 0.5 * iSpin;
    float q2 = 0.25 * iQ2;
    float rho2 = dot(point.xz, point.xz);
    if (rho2 <= a * a || rho2 > 0.25 * iOuterRadiusRs * iOuterRadiusRs)
        return vec4(0.0);
    r = sqrt(rho2 - a * a);
    if (outgoing)
        TransportPositionAtRadius(point, r, CONST_M, a, q2, true);
    vec4 texel = ImageDiskTexel(point, iInterRadiusRs, iOuterRadiusRs);
    if (texel.a < 0.01) return vec4(0.0);

    float omega = GetKeplerianAngularVelocity(max(iInterRadiusRs, r), 1.0, a, q2);
    float projection = 1.0 - a * omega;
    float f = (r - q2) * TransportFade(r).x / (r * r);
    float norm = 1.0 - omega * omega * rho2 - f * projection * projection;
    float emitted = (energy - omega * angularMomentum) / sqrt(abs(norm));
    return ImageDiskLayer(texel, emitted, iRedShiftColorExponent, iRedShiftIntensityExponent);
}

// 先画图片前面的体积，叠上图片后再处理余下的光段。
// 输入两端的事件和动量、半径、仿射跨度、曲线半径比、坐标片和宇宙偏移。
void ShadeMediaSegment(inout vec4 color, RayCoordinates a, RayCoordinates b, float r0, float r1,
                       float affine, float ratio, bool outgoing, int crossings)
{
    if (affine == 0.0 || max(r0, r1) <= 0.0 || !MediaUniverse(crossings) || MaterialIsOpaque())
        return;
    bool volume = (media.Disk || media.Jet) && !(SurfaceRadius > 0.0 && max(r0, r1) <= SurfaceRadius);
    float y0 = a.Position.y, y1 = b.Position.y;
    bool crosses = media.Image && y0 != 0.0 && (y1 == 0.0 || (y0 < 0.0) != (y1 < 0.0));
    if (!volume && !crosses) return;

    SetStreamCurve(a, b, affine, ratio);
    vec4 layer = vec4(0.0);
    RayCoordinates hit;
    float u = 1.0, radius;
    if (crosses)
    {
        u = y1 == 0.0 ? 1.0 : ImageCrossing(y0, y1);
        hit.Position = StreamMaterialPoint(mix(a.Position, b.Position, u), u);
        hit.Position.y = 0.0;
        layer = ImageAt(hit.Position, outgoing, radialPlan.Orbit.E, radialPlan.Orbit.L, radius);
        if (layer.a > 0.0 && volume && u < 1.0)
        {
            vec4 chord = b.Position - a.Position;
            hit.Tangent = StreamMaterialTangent(chord, u);
            hit.Covector = StreamMaterialCovector(hit.Position, chord, u, a.Covector.w,
                                                 radius, 0.5 * iSpin, 0.25 * iQ2, outgoing);
        }
    }

    bool split = layer.a > 0.0 && volume && u < 1.0;
    [[dont_unroll]] for (int part = 0; part <= int(split); ++part)
    {
        if (volume)
        {
            RayCoordinates first = a, last = b;
            float ra = r0, rb = r1;
            if (split)
            {
                float scale = 1.0 + u * (ratio - 1.0);
                if (part == 0)
                {
                    last = hit;
                    rb = radius;
                    SetStreamCurve(first, last, affine * u, scale);
                }
                else
                {
                    first = hit;
                    ra = radius;
                    SetStreamCurve(first, last, affine * (1.0 - u), ratio / scale);
                }
            }
            DensePath.Hit = SurfaceHit && rb == SurfaceRadius;
            ShadeMedia(color, first.Position, first.Covector, last.Position, last.Covector, ra, rb, outgoing);
        }
        if (part == 0 && layer.a > 0.0)
        {
            color.rgb += MaterialTransmission * layer.rgb;
            ApplyMaterialOpacity(color, layer.a);
            if (MaterialIsOpaque()) break;
        }
    }
}

void StreamDraw(inout vec4 color, RayCoordinates a, RayCoordinates b, StreamKnot start, StreamKnot end,
                float polarDifference, bool outgoing, int crossings)
{
    float r0 = start.Point.x;
    float r1 = end.Point.x;
    bool inverseR = min(r0, r1) > 1.0 && max(r0, r1) <= 100.0 && radialPlan.Orbit.E != 0.0;
    float affine = inverseR ? AngularAffine(start, end, polarDifference) : ChordAffine(a, b);
    ShadeMediaSegment(color, a, b, r0, r1, affine, inverseR ? r1 / r0 : 1.0, outgoing, crossings);
}

// r 固定时，φ 和径向坐标时是 γ 的一次函数。
void StreamStationary()
{
    NearRayOrbit o = radialPlan.Orbit;
    float r = radialPlan.CameraR;
    if (r < MediaRange.x || r > MediaRange.y || !MediaUniverse(StreamCrossings))
        return;
    float c = observation.Last.Readout.Outgoing ? -1.0 : 1.0;
    vec4 start = vec4(r, 0.0, 0.0, observation.Last.Readout.Time);
    vec4 slope = StreamSlope(StreamKnot(start, 0.0, radialPlan.StationaryF), c, false);
    StreamPoints[0] = start;
    StreamPoints[1] = start + slope * observation.Angular.Gamma;
    StreamPieces[0] = 2u | (c < 0.0 ? 256u : 0u) | (uint(StreamCrossings) << 10);
    StreamPieceIndex = 1;
}

// 只判断正侧盘和喷流是否可能与区间相交。N_y 与 BL r 不受 KS 坐标片旋转影响。
// 对固定 |N_y|，斜盘高度/r 在 1/r 上凸，两个端点给出最大值。
bool AngularDiskAt(float r, float n, float spin)
{
    float excess = r * n - iThinRs;
    if (iHopper <= 0.0)
        return excess <= -3.0 * iHopper;
    float threshold = excess + 3.0 * iHopper;
    return excess <= 0.0 ||
           threshold * threshold <= iHopper * iHopper * (r * r + spin * spin) * (1.0 - n * n);
}

bool AngularSupport(vec4 start, vec4 end)
{
    float lo = min(start.x, end.x);
    float hi = max(start.x, end.x);
    if (lo <= 0.0 || mediaEnvelope.Height == 0.0)
        return true;
    if (media.Disk && (iPhotonRingBoost > 0.0 || iPhotonRingColorTempBoost > 0.0)
        && lo < 1.6 + pow(abs(iSpin), 2.0 / 3.0))
        return true;

    // γ 沿反向射线递减。χ 的真值在两个速率界之间，用到最近赤道的
    // 距离及区间半宽直接得出整段最小、最大 |N_y|。跨周期无需逐圈处理。
    float upper = start.y * mediaEnvelope.MinRate;
    float lower = end.y * mediaEnvelope.MaxRate;
    float mid = mediaEnvelope.Start + 0.5 * (lower + upper);
    float halfSpan = 0.5 * (upper - lower);
    float distance = abs(mid - round(mid));
    float spin = radialPlan.Orbit.a;
    float margin = 1.0 / 64.0;
    float minimum = mediaEnvelope.Height * sin(kPi * max(0.0, distance - halfSpan));
#if NPGS_BH_LEGACY_MATERIALS
    if (media.Jet && lo <= JET_LENGTH_RS + margin)
    {
        float maximum = mediaEnvelope.Height * sin(kPi * min(0.5, distance + halfSpan));
        // ρ²=(r²+a²)(1−N_y²)。外锥至少要触及包围区，内锥不能完全包围它。
        float radialLower = lo * sqrt(max(0.0, 1.0 - maximum * maximum));
        float radialUpper = sqrt(max(0.0, (hi * hi + spin * spin) * (1.0 - minimum * minimum)));
        if (radialLower <= 1.3 * iInterRadiusRs + 0.25 * lo * maximum + 1.25 * margin &&
            radialUpper >= 0.7 * iInterRadiusRs + 0.15 * lo * minimum - 1.15 * margin)
            return true;
    }
#else
    // 物理喷流的包络与旧锥壳不同，不用旧内孔裁剪。
    if (media.Jet)
        return true;
#endif
    if (media.Image && distance <= halfSpan + 1e-5)
        return true;
    if (!media.Disk)
        return false;
    lo = max(lo, iInterRadiusRs);
    hi = min(hi, iOuterRadiusRs);
    if (lo > hi)
        return false;

    float n = max(0.0, minimum - margin / lo);
    return AngularDiskAt(lo, n, spin) || AngularDiskAt(hi, n, spin);
}

// 从相机出发，γ逐渐减小。按γ把球壳交点插到盘和喷流的采样点之间。
void ReadMedia(inout vec4 color, inout float side, bool hasTermination, float termination,
               RayObservation rayObservation, RadiusQueryState query)
{
    if (radialPlan.Stationary)
        StreamStationary();
    int nextGrid = 0;
    if (StreamPieceIndex != 0)
        StreamAngularInit();
    float speed = sqrt(max(0.0, observation.Angular.Norm + observation.Angular.AE2));
    int first = 0;
    for (int piece = 0; piece < StreamPieceIndex && !MaterialIsOpaque(); ++piece)
    {
        uint tag = StreamPieces[piece];
        int last = int(tag & 255u);
        int crossings = int(tag >> 10);
        bool outgoing = (tag & 256u) != 0u;
        bool inward = (tag & 512u) != 0u;
        float chart = outgoing ? -1.0 : 1.0;
        bool live = false;
        StreamKnot start;
        RayCoordinates a;
        float polarStart;
        vec4 begin = StreamPoints[first];
        for (int i = first + 1; i < last && !MaterialIsOpaque(); )
        {
            vec4 finish = StreamPoints[i];
            if (iGrid == 2 && nextGrid < query.HitCount)
            {
                vec4 hit = radiusStorage.Hits[nextGrid];
                if (hit.x >= begin.y)
                {
                    bool stopped;
                    color = DrawGridRadiusRange(color, radialPlan.Orbit, hasTermination, termination,
                                                side, nextGrid, nextGrid + 1, stopped, rayObservation);
                    ++nextGrid;
                    if (stopped) return;
                    continue;
                }

                // 交点在这段中间，先画到交点。下一次接着用原来的末端。
                int flags = int(hit.w);
                float r = radiusStorage.Targets[flags & 7];
                bool sameBranch = ((flags & 8) != 0) == outgoing && ((flags & 16) == 0) == inward;
                if (sameBranch && hit.x > finish.y && r > min(begin.x, finish.x) && r < max(begin.x, finish.x))
                    finish = vec4(r, hit.xyz);
                else
                    ++i;
            }
            else
                ++i;

            if (!AngularSupport(begin, finish))
            {
                begin = finish;
                live = false;
                continue;
            }
            if (!live)
                start = StreamKnotAt(begin, chart, inward);
            StreamKnot end = StreamKnotAt(finish, chart, inward);
            float angle = abs(finish.y - begin.y) * speed + abs(finish.z - begin.z);
            float ratio = min(begin.x, finish.x) > 1.0 ? finish.x / begin.x : 1.0;
            // 仅决定读出曲线的分点，不参与真实径向面板和角向步数的分配。
            float effort = max(angle * 2.65, 0.75 * abs(log2(ratio)));
            int blocks = max(1, int(ceil(effort)));

            // 每个连续区间只恢复一次首端，所有读出共用真光路的角向游标。
            StreamKnot previous = start;
            for (int j = live ? 1 : 0; j <= blocks && !MaterialIsOpaque(); ++j)
            {
                StreamKnot knot = end;
                if (j == 0)
                    knot = start;
                else if (j < blocks)
                {
                    float s = float(j) * sqrt(ratio);
                    float u = s / (float(blocks - j) + s);
                    knot = StreamInsidePanel(start, end, chart, inward, u);
                }
                float polar;
                RayCoordinates b = StreamCoordinates(knot, chart, polar);
                if (j != 0)
                    StreamDraw(color, a, b, previous, knot, polar - polarStart, outgoing, crossings);
                a = b;
                previous = knot;
                polarStart = polar;
            }
            live = true;
            start = end;
            begin = finish;
        }
        first = last;
    }

    // 盘外的网格也要画。光线完全没碰到盘时，所有交点都在这里处理。
    if (iGrid == 2 && nextGrid < query.HitCount && !MaterialIsOpaque())
    {
        bool stopped;
        color = DrawGridRadiusRange(color, radialPlan.Orbit, hasTermination, termination,
                                    side, nextGrid, query.HitCount, stopped, rayObservation);
    }
}
