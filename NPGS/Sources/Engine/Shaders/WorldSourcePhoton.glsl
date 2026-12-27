#ifndef NPGS_WORLD_SOURCE_PHOTON
#define NPGS_WORLD_SOURCE_PHOTON

// Input events use scene units and world axes. The returned position is in the
// receiver rest frame, divided by its explicit length scale.
struct WorldSourcePhoton
{
    vec4 PositionRadius;
    vec4 Energy;
    vec4 Direction;
};

WorldSourcePhoton WorldPhotonFromSource(CatalogStar star, vec3 relative, float radius,
    vec3 beta, float scale, uint excludedObject)
{
    float distance = WorldLength(relative);
    vec3 direction = distance > 0.0 ? relative / distance : vec3(0.0, 1.0, 0.0);
    vec3 radiance = star.RadianceTemperature.rgb;
    int kind = int(star.Properties.x);
    if (WorldHasCompactSpacetime(kind))
        radiance = WorldCatalogDiskRadiance(star, direction, 1.0);
    if (kind == 5 && star.SurfaceIndex != 0u)
    {
        PlanetData planet = Planets[star.SurfaceIndex - 1u].Surface;
        if (planet.Shape.w > 0.0 || planet.State.w > 0u) radiance += Planets[star.SurfaceIndex - 1u].Climate.ThermalEmission.rgb;
    }
    if (star.ObjectId == excludedObject) radiance = vec3(0.0);
    float sineRadius = distance > 0.0 ? min(1.0, radius / distance) : 0.0;
    float cosineRadius = sqrt((1.0 - sineRadius) * (1.0 + sineRadius));
    float solidAngle = 6.28318530718 * sineRadius * sineRadius / (1.0 + cosineRadius);
    if (kind == 0 || kind == 5) solidAngle *= SpheroidProjectedRatio(direction, star.SpinAxis);
    vec4 momentum = WorldBoost(vec4(-direction, 1.0), beta);
    vec3 restDirection = normalize(-momentum.xyz);
    vec3 energy = radiance * (solidAngle * momentum.w * momentum.w);
    float restDistance = WorldLength(WorldBoost(vec4(relative, -distance), beta).xyz);
    return WorldSourcePhoton(vec4(restDirection * (restDistance / scale), radius / scale),
        vec4(energy, 0.0), vec4(restDirection, cosineRadius));
}
// Only event resolution differs between a shared distant field and a local
// receiver. Angular emission, finite source extent and boost are common.
WorldSourcePhoton WorldSampleSourcePhoton(uint source, vec3 origin, vec3 low,
    float time, vec3 beta, float scale, uint excludedObject, float angularTolerance)
{
    // Use the existing complete orbit envelope for an illumination-only angular
    // error budget. The catalog keeps current epochs and resolves every active
    // or nearby source. Aberration can only tighten the source-frame tolerance.
    float speed=length(beta);
    float tolerance=angularTolerance*sqrt((1.0-speed)/(1.0+speed));
    CatalogStar star = WorldSkyStarRelative(source, origin, low, time, tolerance);
    float radius = WorldHasCompactSpacetime(int(star.Properties.x))
        ? star.Properties.z * WorldCatalogCompactRadius(star) : star.PositionRadius.w;
    return WorldPhotonFromSource(star, star.PositionRadius.xyz, radius, beta, scale, excludedObject);
}
#endif
