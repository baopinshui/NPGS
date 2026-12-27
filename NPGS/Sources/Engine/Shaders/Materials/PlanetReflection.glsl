#ifndef NPGS_PLANET_REFLECTION
#define NPGS_PLANET_REFLECTION

// 海面几何交点与解析波法线分别微分；波纹改变反射足迹，而非只转动中心光线。
vec3 PlanetOceanMacroDifferential(PlanetData planet, vec3 radial, vec3 normal, vec3 positionDelta, float altitude)
{
    vec3 gradientDelta = PlanetDensityPosition(planet, PlanetDensityPosition(planet, positionDelta));
    float gradientLength = length(PlanetDensityPosition(planet, radial)) * (planet.Shape.x + altitude);
    return (gradientDelta - normal * dot(normal, gradientDelta)) / gradientLength;
}
vec3 PlanetPrepareReflection(uint index, PlanetLocalRay surfaceRay, vec3 direction,
    vec3 radial, float groundDistance, float footprintMeters, vec3 directionDx, vec3 directionDy,
    out vec3 normal, out vec3 origin, out vec3 originLow, out float time, out float shift, out WorldSkyBeam beam)
{
    PlanetData planet=Planets[index].Surface;
    vec3 macro = PlanetSurfaceNormal(planet, radial);
    vec2 distanceDerivative = -groundDistance * vec2(dot(macro, directionDx), dot(macro, directionDy)) / dot(macro, direction);
    vec3 positionDx = groundDistance * directionDx + direction * distanceDerivative.x;
    vec3 positionDy = groundDistance * directionDy + direction * distanceDerivative.y;
    vec3 macroDx = PlanetOceanMacroDifferential(planet, radial, macro, positionDx, surfaceRay.Altitude);
    vec3 macroDy = PlanetOceanMacroDifferential(planet, radial, macro, positionDy, surfaceRay.Altitude);
    vec3 normalDx, normalDy;
    PlanetWaveSurface waves = PlanetReadWaveGeometry(index, surfaceRay, radial, footprintMeters,
        positionDx, positionDy, macroDx, macroDy, distanceDerivative, true, normalDx, normalDy);
    normal = waves.Normal;
    vec3 reflected = reflect(direction, normal);
    vec3 neighbors[2];
    neighbors[0] = directionDx - 2.0 * ((dot(directionDx, normal) + dot(direction, normalDx)) * normal
        + dot(direction, normal) * normalDx);
    neighbors[1] = directionDy - 2.0 * ((dot(directionDy, normal) + dot(direction, normalDy)) * normal
        + dot(direction, normal) * normalDy);
    vec3 mapped=PlanetDensityPosition(planet,reflected);
    float metric=length(mapped);

    PlanetFrame frame=PlanetFrames[index];
    vec4 eventHigh=vec4(surfaceRay.OriginHigh,surfaceRay.EventCt.x);
    vec4 eventLow=vec4(surfaceRay.OriginLow,surfaceRay.EventCt.y);
    eventHigh=PlanetBoost(eventHigh,-frame.Velocity.xyz);
    eventLow=PlanetBoost(eventLow,-frame.Velocity.xyz);
    vec4 high,low;
    WorldSplitAdd(vec4(frame.PositionHigh.xyz,0.0),eventHigh,high,low);
    WorldAddOffset(high,low,vec4(frame.PositionLow.xyz,0.0)+eventLow);
    origin=high.xyz/frame.PositionHigh.w;
    originLow=(low.xyz-origin*frame.PositionLow.w)/frame.PositionHigh.w;
    // 用空光线的世界距离读出时间，避免远处参考 ct 与局部 ct 相减。
    vec4 incoming=PlanetBoost(vec4(direction,-1.0),-frame.Velocity.xyz);
    time=-groundDistance*abs(incoming.w)/frame.PositionHigh.w;
    vec4 photon=PlanetBoost(vec4(reflected,-1.0),-frame.Velocity.xyz);
    shift=1.0/abs(photon.w);
    vec3 worldDirection=photon.xyz*shift;
    for (uint axis=0u;axis<2u;++axis)
    {
        vec4 differential=PlanetBoost(vec4(neighbors[axis],0.0),-frame.Velocity.xyz);
        neighbors[axis]=(differential.xyz-worldDirection*sign(photon.w)*differential.w)*shift;
    }
    beam=WorldMakeSkyGeometricBeam(worldDirection,neighbors[0],neighbors[1],true,true);
    vec3 transmission=PlanetTransmittanceToSpace(planet,surfaceRay.Altitude,dot(radial,mapped/metric),metric);
    vec3 point=surfaceRay.OriginHigh+surfaceRay.OriginLow;
    transmission*=PlanetCloudTransmission(index,point,reflected,0.0)
        *PlanetRingTransmission(planet,point,reflected);
    return transmission*pow(shift,4.0);
}
#endif
