#ifndef NPGS_PLANET_RING_MATERIAL
#define NPGS_PLANET_RING_MATERIAL

PlanetRingSegments PlanetMaterialRingIntervals(PlanetData planet, PlanetLocalRay ray, vec3 direction, float maximumMeters)
{
    if (planet.RingShape.w > 0.0)
        return PlanetRingIntervals(planet, ray.OriginHigh, ray.OriginLow, direction, 0.0, maximumMeters);
    return PlanetRingSegments(vec2(0.0),vec2(0.0),vec2(0.0),vec2(0.0),0);
}

float PlanetFirstOnSegments(vec4 gas, float metricLength, PlanetRingSegments ring)
{
    float first = gas.w != 0.0 ? gas.x / metricLength : -1.0;
    if (ring.Count > 0)
    {
        float ringFirst = ring.Near.x + ring.NearLow.x;
        first = first >= 0.0 ? min(first, ringFirst) : ringFirst;
    }
    return first;
}

float PlanetMaterialFirst(PlanetData planet, PlanetLocalRay ray, vec3 direction, float maximumMeters)
{
    vec2 advance;
    ray = PlanetReanchorMaterialRay(planet, ray, direction, maximumMeters, advance);
    vec4 gas = PlanetAtmosphereBoundSegment(planet, ray, maximumMeters * ray.MetricLength);
    PlanetRingSegments ring = PlanetMaterialRingIntervals(planet, ray, direction, maximumMeters);
    float first = PlanetFirstOnSegments(gas, ray.MetricLength, ring);
    return first >= 0.0 ? advance.x + (advance.y + first) : -1.0;
}

WorldVolumeResult PlanetAtmosphereInterval(uint index, PlanetLocalRay ray, vec3 direction, vec2 interval, bool cachedCamera)
{
    if (!(interval.y > interval.x)) return WorldVolume(vec3(0.0), 1.0);
#if defined(NPGS_PLANET_VIEW_CAPABILITY) && defined(NPGS_PLANET_PRIMARY_MEDIUM)
    if(PlanetCachedGasOnly)
    {
        WorldVolumeResult value=WorldVolume(vec3(0.0),1.0);
        PlanetLocalRay local=PlanetAdvanceLocalRay(Planets[index].Surface,ray,direction,vec2(interval.x,0.0));
        PlanetViewGasInterval(index,local,direction,interval.y-interval.x,value.Radiance,value.Transmission);
        return value;
    }
#endif
#if defined(NPGS_PLANET_VIEW_CAPABILITY) && !defined(NPGS_PLANET_PRIMARY_MEDIUM)
    WorldVolumeResult value=WorldVolume(vec3(0.0),1.0);
    PlanetLocalRay local=PlanetAdvanceLocalRay(Planets[index].Surface,ray,direction,vec2(interval.x,0.0));
    PlanetViewGasInterval(index,local,direction,interval.y-interval.x,value.Radiance,value.Transmission);
    return value;
#else
    if (cachedCamera)
    {
        WorldVolumeResult cached;
        PlanetLocalRay local=PlanetAdvanceLocalRay(Planets[index].Surface,ray,direction,vec2(interval.x,0.0));
        if (PlanetViewGasInterval(index,local,direction,interval.y-interval.x,cached.Radiance,cached.Transmission))
            return cached;
    }
    vec2 mapped = interval * ray.MetricLength;
    return WorldVolumeResult(PlanetIntegrateAtmosphere(index, ray, direction, vec4(mapped, -1.0, 1.0)),
        PlanetSegmentTransmittance(Planets[index].Surface, ray, mapped.x, mapped.y));
#endif
}

vec2 PlanetPathMinimum(vec2 a, vec2 b)
{
    return PlanetSplitDifference(a, b) < 0.0 ? a : b;
}
vec2 PlanetPathMaximum(vec2 a, vec2 b)
{
    return PlanetSplitDifference(a, b) > 0.0 ? a : b;
}
WorldVolumeResult PlanetAtmospherePath(uint index, PlanetLocalRay ray, vec3 direction, PlanetPathInterval interval, bool cachedCamera)
{
    float distance = PlanetSplitDifference(interval.Last, interval.First);
    if (!(distance > 0.0)) return WorldVolume(vec3(0.0), 1.0);
    PlanetLocalRay local = PlanetAdvanceLocalRay(Planets[index].Surface, ray, direction, interval.First);
    return PlanetAtmosphereInterval(index, local, direction, vec2(0.0, distance), cachedCamera);
}

vec3 PlanetRingSource(uint index, vec3 radial, float altitude)
{
    if (Planets[index].Surface.State.w > 0u)
    {
        return PlanetCloudEmission(index,radial,altitude,vec3(0.0),vec3(0.0),vec4(0.0),
            Planets[index].Surface.RingOptics.rgb);
    }
    PlanetIncidentMoments field;
    vec3 irradiance;
    PlanetIncidentField(index, radial, altitude, field, irradiance);
    // 当前输入的宏观环粒子采用各向同性单散射；反照率不包含多次散射。
    return Planets[index].Surface.RingOptics.rgb * (0.07957747154595 * (field.XX + field.YY + field.ZZ));
}

WorldVolumeResult PlanetRingInterval(uint index, PlanetLocalRay ray, vec3 direction, PlanetPathInterval path)
{
    PlanetData planet = Planets[index].Surface;
    vec2 interval = vec2(0.0, PlanetSplitDifference(path.Last, path.First));
    ray = PlanetAdvanceLocalRay(planet, ray, direction, path.First);
    float extinction = planet.RingShape.w / (2.0 * planet.RingShape.z);
    float depth = extinction * (interval.y - interval.x);
    float opacity = depth < 0.001 ? depth * (1.0 - depth * (0.5 - depth / 6.0)) : 1.0 - exp(-depth);
    const vec4 nodes = vec4(0.069431844203, 0.330009478208, 0.669990521792, 0.930568155797);
    const vec4 weights = vec4(0.173927422569, 0.326072577431, 0.326072577431, 0.173927422569);
    vec3 light = vec3(0.0);
    // 按观察方向消光概率积分，厚环不在整条弦上浪费均匀步进。
    for (int sampleIndex = 0; sampleIndex < 4; ++sampleIndex)
    {
        float u = opacity * nodes[sampleIndex];
        float optical = u < 0.001 ? u * (1.0 + u * (0.5 + u / 3.0)) : -log(1.0-u);
        float distance = interval.x + optical / extinction;
        float mapped = distance * ray.MetricLength;
        float altitude = PlanetAltitude(planet.Shape.x, ray.Altitude, ray.Mu, mapped);
        vec3 radial = normalize(ray.Radial + mapped / (planet.Shape.x + ray.Altitude) * ray.Direction);
        vec3 source = PlanetRingSource(index, radial, altitude);
        // 环与气体重叠时同时积分两种源项，不能把它们当成排序贴片。
        if (altitude <= planet.Shape.z && planet.Rayleigh.w > 0.0)
            source += PlanetIncidentScattering(index, radial, altitude, -direction) / extinction;
        vec3 atmosphere = PlanetSegmentTransmittance(planet, ray, interval.x * ray.MetricLength, mapped);
        light += (opacity * weights[sampleIndex]) * atmosphere * source;
    }
    vec3 transmission = exp(-depth) * PlanetSegmentTransmittance(planet, ray,
        interval.x * ray.MetricLength, interval.y * ray.MetricLength);
    return WorldVolumeResult(light, transmission);
}

#endif
