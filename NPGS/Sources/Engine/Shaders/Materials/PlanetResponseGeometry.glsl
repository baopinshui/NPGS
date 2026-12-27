#ifndef NPGS_PLANET_RESPONSE_GEOMETRY
#define NPGS_PLANET_RESPONSE_GEOMETRY
#include "PlanetSkyView.glsl"
#include "PlanetRadiativeMeasure.glsl"

PlanetLocalRay PlanetResponseRay(uint index, uvec2 pixel, out vec3 physical, out vec4 segment)
{
    PlanetData planet = Planets[index].Surface;
    PlanetLocalRay ray = PlanetCameraRay(index, vec3(1,0,0));
    vec2 limits = PlanetSkyLimits(planet, ray.Altitude);
    ray.Direction = PlanetSkyDirection(planet, ray, limits, pixel);
    physical = normalize(PlanetPhysicalPosition(planet, ray.Direction));
    ray.MetricLength = length(PlanetDensityPosition(planet, physical));
    ray.Mu = dot(ray.Radial, ray.Direction);
    segment = PlanetClipSegment(planet.Shape.x, planet.Shape.z, ray.Altitude, ray.Mu, 1e30,
        pixel.y < PlanetSkyHeight / 2u);
    if (planet.Shape.w > 0.0 && ray.Altitude >= PlanetOpaqueHeight(planet) && pixel.y < PlanetSkyHeight/2u)
    {
        float ground = PlanetSkyGroundDistance(planet, ray, pixel.y);
        segment.y = ground;
        segment.z = ground;
        segment.w = 1.0;
        if (planet.Shape.z == 0.0) segment.x = ground;
    }
    return ray;
}
#endif
