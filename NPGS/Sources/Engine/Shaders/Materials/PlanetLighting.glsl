#ifndef NPGS_PLANET_LIGHTING
#define NPGS_PLANET_LIGHTING
#include "PlanetAtmosphere.glsl"
#include "PlanetFrame.glsl"
#include "PlanetPhaseFilter.h"
#include "PlanetLightLayout.h"
#include "PlanetRingOptics.glsl"
#include "PlanetIncidentTexture.glsl"

#ifdef NPGS_PLANET_LIGHT_WRITE
layout(std430, set = 0, binding = 26) buffer PlanetLightField
#else
layout(std430, set = 0, binding = 26) readonly buffer PlanetLightField
#endif
{
    vec4 PlanetLightValues[];
};
#if defined(NPGS_PLANET_PHOTON_WRITE) || defined(NPGS_PLANET_LIGHT_WRITE)
layout(std430, set = 0, binding = 25) buffer PlanetPhotonScratch
#else
layout(std430, set = 0, binding = 25) readonly buffer PlanetPhotonScratch
#endif
{
    uint PlanetAnalyticCount;
    uint PlanetPeakEnergyBits;
    uint PlanetSourceCount;
    uint PlanetReceiverCount;
    uint PlanetResidualChanged;
    uint PlanetReserved0;
    uint PlanetReserved1;
    uint PlanetReserved2;
    vec4 PlanetPhotonValues[];
};
uint PlanetAnalyticBase(uint index)
{
    uint stride = PlanetLightCellStride * PlanetLightCells;
    uint slot = PlanetFrames[index].State.w / stride;
    return PlanetReceiverCount * stride + slot * (1u + 4u * PlanetAnalyticCapacity);
}
struct PlanetLight
{
    vec4 PositionRadius; // 接收行星赤道半径为单位，接收者静止系。
    vec4 Energy;         // 星心参考处的角积分辐亮度；w 为构建阶段的解析能量占比。
    vec4 Direction;      // 接收者静止系的源方向、角半径余弦。
};
vec3 PlanetPhysicalPosition(PlanetData planet, vec3 densityPosition)
{
    vec3 axis = normalize(planet.SpinAxis.xyz);
    return densityPosition - (1.0 - planet.Shape.y) * dot(densityPosition, axis) * axis;
}
mat3 PlanetFieldBasis(vec3 radial)
{
    vec3 u=normalize(cross(abs(radial.y)<0.9 ? vec3(0,1,0) : vec3(1,0,0),radial));
    return mat3(u,cross(radial,u),radial);
}
vec4 PlanetFieldRegion(uint index)
{
    PlanetData planet=Planets[index].Surface;
    PlanetLocalRay ray=PlanetCameraRay(index,vec3(1,0,0));
    float radius=planet.Shape.x;
    // 覆盖可见实体、其反射光程及大气外缘，额外角裕量供区域内移动复用。
    float surface=acos(radius/max(radius,radius+ray.Altitude));
    float shell=acos(radius/(radius+planet.Shape.z));
    float extent=planet.Shape.w>0.0 && PlanetHasIncidentVolume(planet)
        ? min(3.14159265359,surface+2.0*shell+0.02) : 3.14159265359;
    return vec4(ray.Radial,extent);
}
vec4 PlanetStoredFieldRegion(uint base)
{
    return vec4(PlanetLightValues[base+4u].w,PlanetLightValues[base+5u].w,
        PlanetLightValues[base+6u].w,PlanetLightValues[base+7u].w);
}
vec3 PlanetFieldNormal(vec4 region,uint longitude,uint latitude)
{
    float azimuth=6.28318530718*float(longitude)/float(PlanetLightLongitude);
    float v=float(latitude)/float(PlanetLightLatitude-1u);
    float elevation=region.w*v*v;
    return PlanetFieldBasis(region.xyz)*vec3(cos(azimuth)*sin(elevation),sin(azimuth)*sin(elevation),cos(elevation));
}
vec3 PlanetGlobalFieldNormal(uint longitude,uint latitude)
{
    float azimuth=6.28318530718*float(longitude)/float(PlanetLightLongitude);
    float z=1.0-2.0*float(latitude)/float(PlanetLightLatitude-1u);
    float transverse=sqrt(max(0.0,(1.0-z)*(1.0+z)));
    return vec3(transverse*cos(azimuth),transverse*sin(azimuth),z);
}
vec2 PlanetFieldCoordinate(vec4 region,vec3 radial)
{
    vec3 local=transpose(PlanetFieldBasis(region.xyz))*radial;
    float longitude=any(notEqual(local.xy,vec2(0))) ? atan(local.y,local.x) : 0.0;
    float angle=atan(length(local.xy),local.z);
    return vec2(mod(longitude/6.28318530718,1.0)*float(PlanetLightLongitude),
        sqrt(clamp(angle/region.w,0.0,1.0))*float(PlanetLightLatitude-1u));
}
vec2 PlanetGlobalFieldCoordinate(vec3 radial)
{
    float longitude=any(notEqual(radial.xy,vec2(0))) ? atan(radial.y,radial.x) : 0.0;
    return vec2(mod(longitude/6.28318530718,1.0)*float(PlanetLightLongitude),
        (0.5-0.5*radial.z)*float(PlanetLightLatitude-1u));
}
float PlanetGasColumnRange(PlanetData planet)
{
    float beta = 1e30;
    for (int channel = 0; channel < 3; ++channel)
        if (planet.Rayleigh[channel] > 0.0) beta = min(beta, planet.Rayleigh[channel]);
    return 24.0 / (beta * planet.Rayleigh.w);
}
float PlanetFieldAltitude(PlanetData planet, uint index)
{
    float t = float(index) / float(PlanetLightAltitude - 1u);
    if (planet.Shape.w == 0.0 && planet.Rayleigh.w > 0.0 && PlanetHasIncidentVolume(planet))
    {
        if (index == 0u) return planet.Shape.z;
        if (index == PlanetLightAltitude-1u) return -planet.Rayleigh.w*log(PlanetGasColumnRange(planet));
        float logTop = -planet.Shape.z / planet.Rayleigh.w + log(1.0-t*t*t*t);
        float logBottom = log(PlanetGasColumnRange(planet)) + 4.0*log(t);
        float high = max(logTop, logBottom);
        return -planet.Rayleigh.w * (high + log(1.0 + exp(-abs(logTop-logBottom))));
    }
    float bottom=PlanetOpaqueHeight(planet);
    return bottom+(planet.Shape.z-bottom)*t*t;
}
float PlanetDiskVisibleFraction(float lower)
{
    if (lower <= -1.0) return 1.0;
    if (lower >= 1.0) return 0.0;
    return (acos(lower) - lower * sqrt((1.0-lower)*(1.0+lower))) * 0.318309886184;
}
#ifndef NPGS_PLANET_INCIDENT_COLUMN
vec3 PlanetIlluminationTransmittance(PlanetData planet, float altitude, float mu, float metric)
{
    return PlanetTransmittanceToSpace(planet, altitude, mu, metric);
}
#endif
// 圆盘可见域面积及重心连续通过地平线；介质透射在该域重心求值。
vec3 PlanetDirectEnergyGeometry(PlanetData planet,PlanetLight light,vec3 radial,float altitude,
    float ratio,float sineRadius,inout vec3 direction)
{
    vec3 densityDirection = PlanetDensityPosition(planet, direction);
    float metric = length(densityDirection);
    float mu = dot(radial, densityDirection / metric);
    float surface = PlanetOpaqueHeight(planet);
    float height = max(0.0, altitude - surface);
    float horizon = planet.Shape.w > 0.0 ? -sqrt(height * (2.0*(planet.Shape.x + surface) + height))
        / (planet.Shape.x + altitude) : -1.0;
    float visible = 1.0;
    if (planet.Shape.w > 0.0)
    {
        // |S t| <= ||S|| 对任何单位切向成立；完整可见/遮挡时无需构造圆盘裁剪标架。
        float widthBound = sineRadius * max(1.0,1.0/planet.Shape.y) / metric;
        if (mu < horizon-widthBound) return vec3(0.0);
        if (mu < horizon+widthBound)
        {
            vec3 up = PlanetSurfaceNormal(planet, radial);
            vec3 vertical = up - dot(up, direction) * direction;
            float verticalLength = length(vertical);
            vec3 tangent = verticalLength > 0.0 ? vertical / verticalLength : vec3(0.0);
            float width = sineRadius * length(PlanetDensityPosition(planet, tangent)) / metric;
            if (width > 0.0)
            {
                float lower = (horizon - mu) / width;
                visible = PlanetDiskVisibleFraction(lower);
                if (!(visible > 0.0)) return vec3(0.0);
                if (visible < 1.0)
                {
                    float middle = 0.212206590789 * pow(max(0.0, 1.0-lower*lower), 1.5) / visible;
                    direction = normalize(direction + sineRadius * middle * tangent);
                    densityDirection = PlanetDensityPosition(planet, direction);
                    metric = length(densityDirection);
                    mu = dot(radial, densityDirection / metric);
                }
            }
            else if (mu < horizon) return vec3(0.0);
        }
    }
    vec3 point = planet.Shape.x * PlanetPhysicalPosition(planet, radial * (1.0 + altitude / planet.Shape.x));
    float ringTransmission = PlanetRingDiskTransmission(planet, point, direction, sineRadius);
    return light.Energy.rgb * (visible * ratio * ratio * ringTransmission)
        * PlanetIlluminationTransmittance(planet, altitude, mu, metric);
}
vec3 PlanetDirectEnergy(PlanetData planet, PlanetLight light, vec3 radial, float altitude,
    out vec3 direction)
{
    vec3 point = PlanetPhysicalPosition(planet, radial * (1.0 + altitude / planet.Shape.x));
    vec3 relative = light.PositionRadius.xyz - point;
    float distance = WorldLength(relative);
    direction = relative / distance;
    float sineRadius = min(1.0, light.PositionRadius.w / distance);
    float ratio = WorldLength(light.PositionRadius.xyz) / distance;
    return PlanetDirectEnergyGeometry(planet,light,radial,altitude,ratio,sineRadius,direction);
}
vec3 PlanetAnalyticEnergyData(PlanetData planet, PlanetLight light, vec2 geometry, vec3 radial,
    float altitude, out vec3 direction)
{
    if (geometry.x * (1.0 + planet.Shape.z / planet.Shape.x) >= 0.5)
        return PlanetDirectEnergy(planet, light, radial, altitude, direction);
    vec3 point = PlanetPhysicalPosition(planet, radial * (1.0 + altitude / planet.Shape.x));
    vec3 relative = light.Direction.xyz - point * geometry.x;
    float ratio = inversesqrt(dot(relative, relative));
    direction = relative * ratio;
    float sineRadius = min(1.0, geometry.y * ratio);
    return PlanetDirectEnergyGeometry(planet, light, radial, altitude, ratio, sineRadius, direction);
}
vec3 PlanetAnalyticEnergy(PlanetData planet, PlanetLight light, uint at, vec3 radial,
    float altitude, out vec3 direction)
{
    return PlanetAnalyticEnergyData(planet,light,PlanetLightValues[at+3u].xy,radial,altitude,direction);
}
void PlanetAnalyticIncident(uint planetIndex, vec3 radial, float altitude,
    inout PlanetIncidentMoments moments, inout vec3 irradiance)
{
    PlanetData planet = Planets[planetIndex].Surface;
    uint analyticBase = PlanetAnalyticBase(planetIndex);
    uint count = floatBitsToUint(PlanetLightValues[analyticBase].x);
    vec3 normal = PlanetSurfaceNormal(planet,radial);
    for (uint source = 0u; source < count; ++source)
    {
        uint at = analyticBase + 1u + 4u * source;
        PlanetLight light = PlanetLight(PlanetLightValues[at],PlanetLightValues[at+1u],PlanetLightValues[at+2u]);
        vec3 direction;
        vec3 energy = PlanetAnalyticEnergy(planet,light,at,radial,altitude,direction);
        PlanetAddUniformDisk(direction,light.Direction.w,energy,moments);
        irradiance += energy * max(0.0,dot(normal,direction));
    }
}
vec3 PlanetBlendedIncident(uint slot,vec3 localCoordinate,vec3 globalCoordinate,
    float globalWeight,uint field)
{
    vec3 local = vec3(0.0), global = vec3(0.0);
    [[dont_unroll]] for (uint region = 0u; region < 2u; ++region)
    {
        if ((region == 0u && globalWeight == 1.0) || (region == 1u && globalWeight == 0.0)) continue;
        vec3 value = PlanetSampleIncident(slot, region,
            region == 0u ? localCoordinate : globalCoordinate, field);
        if (region == 0u) local = value;
        else global = value;
    }
    if (globalWeight == 0.0) return local;
    if (globalWeight == 1.0) return global;
    return mix(local, global, globalWeight);
}
#include "PlanetGasFieldCharts.glsl"
bool PlanetReadIncidentFieldMoments(uint planetIndex, vec3 radial, float altitude, bool direct, bool readFirst,
    bool onlyIrradiance,
    out PlanetIncidentMoments moments, out vec3 irradiance, out PlanetFirstMoment firstMoment)
{
    PlanetData planet = Planets[planetIndex].Surface;
    uint base = PlanetFrames[planetIndex].State.w;
    firstMoment = PlanetFirstMoment(vec3(0.0),vec3(0.0),vec3(0.0));
    uint fields = readFirst ? PlanetIncidentFields : 7u;
    vec4 region=PlanetStoredFieldRegion(base);
    vec2 horizontal=PlanetFieldCoordinate(region,radial);
    float longitude=horizontal.x,latitude=horizontal.y;
    float bottom=PlanetOpaqueHeight(planet);
    float height=PlanetHasIncidentVolume(planet) && planet.Shape.z>bottom ? sqrt(clamp((altitude-bottom)/(planet.Shape.z-bottom),0.0,1.0))
        * float(PlanetLightAltitude-1u) : 0.0;
    // Cloud-light preparation also runs inside gas giants and reads the
    // same pressure-coordinate, dual-paraboloid field as their visible rays.
    bool gas = planet.Shape.w == 0.0 && planet.Rayleigh.w > 0.0 && PlanetHasIncidentVolume(planet);
    float column = gas ? exp(-altitude / planet.Rayleigh.w) : 0.0;
    float topColumn = gas ? exp(-planet.Shape.z / planet.Rayleigh.w) : 0.0;
    float bottomColumn = gas ? PlanetGasColumnRange(planet) : 0.0;
    if (gas)
    {
        // 最弱散射通道的径向光深已达24，外部直达照明低于相对FP32精度。
        if (column >= bottomColumn)
        {
            moments = PlanetZeroIncident();
            irradiance = vec3(0.0);
            return false;
        }
        height = pow(clamp((column-topColumn)/(bottomColumn-topColumn),0.0,1.0),0.25)
            * float(PlanetLightAltitude-1u);
    }
    uvec3 first = uvec3(floor(vec3(longitude, latitude, height)));
    first.yz = min(first.yz, uvec2(PlanetLightLatitude - 2u, PlanetLightAltitude - 2u));
    vec3 fraction = vec3(longitude, latitude, height) - vec3(first);
    if (gas)
    {
        float a = float(first.z)/float(PlanetLightAltitude-1u);
        float b = float(first.z+1u)/float(PlanetLightAltitude-1u);
        float lower = mix(topColumn,bottomColumn,a*a*a*a);
        float upper = mix(topColumn,bottomColumn,b*b*b*b);
        fraction.z = (column-lower)/(upper-lower);
        PlanetReadGasCharts(base,radial,first.z,fraction.z,fields,moments,irradiance,firstMoment);
        return true;
    }
    if (PlanetHasIncidentVolume(planet))
    {
        uint slot=base/(PlanetLightCellStride*PlanetLightCells);
        vec3 coordinate=vec3(longitude,latitude,height);
        vec3 globalCoordinate=vec3(PlanetGlobalFieldCoordinate(radial),height);
        float angle=atan(length(cross(region.xyz,radial)),dot(region.xyz,radial));
        float globalWeight=region.w<3.14159265359
            ? smoothstep(0.85*region.w,region.w,angle) : 0.0;
        // Ground shading needs only the hemispherical irradiance. The
        // other six fields contract the Rayleigh tensor of a viewing ray.
        if(onlyIrradiance)
        {
            irradiance=PlanetBlendedIncident(slot,coordinate,globalCoordinate,globalWeight,6u);
            return true;
        }
        [[dont_unroll]] for (uint field = 0u; field < fields; ++field)
        {
            vec3 value = PlanetBlendedIncident(slot,coordinate,globalCoordinate,globalWeight,field);
            if (field == 0u) moments.XX = value;
            else if (field == 1u) moments.YY = value;
            else if (field == 2u) moments.ZZ = value;
            else if (field == 3u) moments.XY = value;
            else if (field == 4u) moments.XZ = value;
            else if (field == 5u) moments.YZ = value;
            else if (field == 6u) irradiance = value;
            else if (field == 7u) firstMoment.X = value;
            else if (field == 8u) firstMoment.Y = value;
            else firstMoment.Z = value;
        }
        return true;
    }
    vec3 values[10];
    vec3 groundEnvelope = vec3(0.0);
    vec3 normal = PlanetSurfaceNormal(planet, radial);
    for (uint k = 0u; k < fields; ++k) values[k] = vec3(0.0);
    for (uint corner = 0u; corner < 4u; ++corner)
    {
        uvec3 step = uvec3(corner & 1u, (corner >> 1u) & 1u, (corner >> 2u) & 1u);
        uvec3 cell = first + step;
        cell.x %= PlanetLightLongitude;
        vec3 weight = mix(vec3(1.0) - fraction, fraction, vec3(step));
        float w = weight.x * weight.y * weight.z;
        uint at = base + PlanetLightCellStride *  ((cell.z * PlanetLightLatitude + cell.y) * PlanetLightLongitude + cell.x);
        vec3 supportingLight = vec3(0.0);
        for (uint k = 0u; k < fields; ++k)
        {
            vec3 value = PlanetLightValues[at + k].rgb + PlanetLightValues[at + PlanetIncidentFields + k].rgb;
            values[k] += w * value;
            if (!PlanetHasIncidentVolume(planet) && k >= 3u && k < 6u)
                supportingLight += normal[k-3u] * value;
        }
        // Airless irradiance is the convex support sum of clamped cosines.
        // Neighboring lit-source moments are supporting planes, not brightness samples.
        if (!PlanetHasIncidentVolume(planet)) groundEnvelope = max(groundEnvelope, supportingLight);
    }
    moments = PlanetIncidentMoments(values[0], values[1], values[2], values[3], values[4], values[5]);
    irradiance = values[6];
    if (readFirst) firstMoment=PlanetFirstMoment(values[7],values[8],values[9]);
    if (!PlanetHasIncidentVolume(planet)) irradiance = groundEnvelope;
    return true;
}
bool PlanetReadIncidentFieldMoments(uint planetIndex, vec3 radial, float altitude, bool direct, bool readFirst,
    out PlanetIncidentMoments moments, out vec3 irradiance, out PlanetFirstMoment firstMoment)
{
    return PlanetReadIncidentFieldMoments(planetIndex,radial,altitude,direct,readFirst,false,
        moments,irradiance,firstMoment);
}

void PlanetIncidentFieldMoments(uint planetIndex, vec3 radial, float altitude, bool direct, bool readFirst,
    out PlanetIncidentMoments moments, out vec3 irradiance, out PlanetFirstMoment firstMoment)
{
    bool illuminated = PlanetReadIncidentFieldMoments(planetIndex,radial,altitude,direct,readFirst,
        moments,irradiance,firstMoment);
    if (illuminated && direct) PlanetAnalyticIncident(planetIndex,radial,altitude,moments,irradiance);
}
void PlanetIncidentFieldInternal(uint planetIndex, vec3 radial, float altitude, bool direct,
    out PlanetIncidentMoments moments, out vec3 irradiance)
{
    PlanetFirstMoment unused;
    PlanetIncidentFieldMoments(planetIndex,radial,altitude,direct,false,moments,irradiance,unused);
}
void PlanetIncidentField(uint planetIndex, vec3 radial, float altitude,
    out PlanetIncidentMoments moments, out vec3 irradiance)
{
    PlanetIncidentFieldInternal(planetIndex, radial, altitude, true, moments, irradiance);
}
vec3 PlanetGroundIncidentAt(uint index, vec3 radial, float altitude, vec3 normal, bvec3 channels)
{
    PlanetIncidentMoments unused;
    vec3 irradiance;
    PlanetIncidentFieldInternal(index, radial, altitude, false, unused, irradiance);
    PlanetData planet = Planets[index].Surface;
    uint base = PlanetAnalyticBase(index);
    uint count = floatBitsToUint(PlanetLightValues[base].x);
    for (uint source = 0u; source < count; ++source)
    {
        uint at = base + 1u + 4u * source;
        vec4 energy = PlanetLightValues[at+1u];
        energy.rgb = mix(vec3(0.0), energy.rgb, channels);
        if (!any(notEqual(energy.rgb, vec3(0.0)))) continue;
        PlanetLight light = PlanetLight(PlanetLightValues[at], energy, PlanetLightValues[at+2u]);
        vec3 direction;
        vec3 direct = PlanetAnalyticEnergy(planet, light, at, radial, altitude, direction);
        irradiance += direct * max(0.0, dot(normal, direction));
    }
    return irradiance;
}
vec3 PlanetGroundIncidentChannels(uint index, vec3 radial, bvec3 channels)
{
    return PlanetGroundIncidentAt(index, radial, 0.0, PlanetSurfaceNormal(Planets[index].Surface, radial), channels);
}
vec3 PlanetScatteredField(uint index, vec3 radial, float altitude, vec3 view)
{
    PlanetData planet = Planets[index].Surface;
    if (planet.Shape.w == 0.0 && planet.Rayleigh.w > 0.0 && PlanetHasIncidentVolume(planet)
        && exp(-altitude / planet.Rayleigh.w) >= PlanetGasColumnRange(planet)) return vec3(0.0);
    PlanetIncidentMoments residual;
    vec3 irradiance;
    PlanetIncidentFieldInternal(index, radial, altitude, false, residual, irradiance);
    vec3 scattered = PlanetRayleighIncident(residual, view, planet.Chemistry.y);
    uint base = PlanetAnalyticBase(index);
    uint count = floatBitsToUint(PlanetLightValues[base].x);
    for (uint source = 0u; source < count; ++source)
    {
        uint at = base + 1u + 4u * source;
        PlanetLight light = PlanetLight(PlanetLightValues[at], PlanetLightValues[at+1u], PlanetLightValues[at+2u]);
        vec3 direction;
        vec3 energy = PlanetDirectEnergy(planet, light, radial, altitude, direction);
        scattered += energy * PlanetRayleighDisk(direction, light.Direction.w, view, planet.Chemistry.y);
    }
    return scattered;
}
#endif
