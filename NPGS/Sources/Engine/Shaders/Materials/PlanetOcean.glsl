#ifndef NPGS_PLANET_OCEAN
#define NPGS_PLANET_OCEAN
#include "PlanetLighting.glsl"
#include "PlanetBrdf.h"
#include "PlanetWaves.glsl"
#include "PlanetCloudDensity.glsl"
#include "PlanetCloudFlux.glsl"
#include "PlanetCloudShadowQuery.glsl"
#include "PlanetCloudQuality.glsl"

vec3 PlanetOceanDirect(uint index,uint source, PlanetLight light, vec3 radial, float altitude, vec3 outgoing, PlanetWaveSurface surface)
{
    PlanetData planet = Planets[index].Surface;
    vec3 normal = surface.Normal;
    vec3 direction;
    vec3 energy = PlanetDirectEnergy(planet, light, radial, altitude, direction);
    float alpha = surface.Roughness;
    vec3 point = PlanetPhysicalPosition(planet, radial * (1.0 + altitude / planet.Shape.x));
    vec3 cloudTransmission=PlanetCloudCachedTransmission(index,source,radial,altitude,
        planet.Shape.x*point,direction,0.0);
    energy *= cloudTransmission;
    vec3 relative = light.PositionRadius.xyz - point;
    float distance = WorldLength(relative);
    float sineRadius = min(1.0, light.PositionRadius.w / distance);
    vec3 result = energy * (max(0.0, dot(normal, direction))
        * PlanetOceanBrdf(normal, direction, outgoing, alpha, planet.Ocean.z));
    float diskWeight = smoothstep(0.1 * alpha, 0.2 * alpha, sineRadius);
    if (diskWeight == 0.0) return result;

    // 有限光源按立体角积分；逐方向裁地平线，不再用镜面投影点裁掉宽高光。
    vec3 center = relative / distance;
    mat3 basis = PlanetFieldBasis(center);
    float cosineRadius = sqrt(max(0.0, (1.0-sineRadius)*(1.0+sineRadius)));
    float cap = sineRadius * sineRadius / (1.0 + cosineRadius);
    float ratio = WorldLength(light.PositionRadius.xyz) / distance;
    vec3 centralGas=vec3(1.0);
    bool sharedGas=false;
    vec3 mappedCenter=PlanetDensityPosition(planet,center);
    float centerMetric=length(mappedCenter);
    float centerMu=dot(radial,mappedCenter/centerMetric);
    if(sineRadius<0.01 && centerMu>0.2 && planet.Shape.y>0.9)
    {
        centralGas=PlanetTransmittanceToSpace(planet,altitude,centerMu,centerMetric);
        // Away from the limb, the secant-column angular derivative estimates
        // the spectral variation across a small stellar disk. Retain the disk
        // BRDF and ring samples; only smooth atmospheric attenuation is shared.
        vec3 variation=-log(max(centralGas,vec3(1e-30)))
            *(sineRadius*sqrt(max(0.0,1.0-centerMu*centerMu))/centerMu);
        sharedGas=all(lessThan(variation,vec3(0.002)));
    }
    vec3 disk = vec3(0.0);
    for (uint sampleIndex = 0u; sampleIndex < 32u; ++sampleIndex)
    {
        float z = 1.0 - cap * (float(sampleIndex / 8u) + 0.5) * 0.25;
        float r = sqrt(max(0.0, (1.0-z)*(1.0+z)));
        float phi = 0.785398163397 * (float(sampleIndex % 8u) + 0.5);
        vec3 incoming = basis * vec3(r*cos(phi), r*sin(phi), z);
        float cosine = dot(normal, incoming);
        if (cosine <= 0.0) continue;
        vec3 mapped = PlanetDensityPosition(planet, incoming);
        float metric = length(mapped);
        vec3 transmission = sharedGas ? centralGas
            : PlanetTransmittanceToSpace(planet, altitude, dot(radial,mapped/metric), metric);
        transmission *= PlanetRingTransmission(planet, planet.Shape.x * point, incoming);
        // A narrow star cannot resolve angular structure below the shared
        // cloud-shadow field. Keep the BRDF/air/ring disk integral, but do not
        // trace the same cloud column 32 times. Wide disks retain their rays.
        transmission *= sineRadius<0.01 || !PlanetVolumeCloudsEnabled()
            ? cloudTransmission
            : PlanetCloudTransmission(index,planet.Shape.x*point,incoming,0.0);
        disk += transmission * (cosine * PlanetOceanBrdf(normal, incoming, outgoing, alpha, planet.Ocean.z));
    }
    return mix(result, light.Energy.rgb * (ratio * ratio / 32.0) * disk, diskWeight);
}
vec3 PlanetOceanLighting(uint index, vec3 radial, float altitude, vec3 outgoing, vec3 reflectedAtmosphere, PlanetWaveSurface surface)
{
    PlanetData planet = Planets[index].Surface;
    PlanetIncidentMoments residual;
    vec3 irradiance;
    PlanetIncidentFieldInternal(index, radial, altitude, false, residual, irradiance);
    float no = max(0.0, dot(surface.Normal, outgoing));
    // 弱源保持总辐照度，以均匀半球场近似其方向分布；强源独立计算宽高光。
    float meanReflectance = 0.0;
    vec3 localView = vec3(sqrt(max(0.0,1.0-no*no)),0.0,no);
    for (uint sampleIndex=0u;sampleIndex<8u;++sampleIndex)
    {
        vec2 uv = vec2((float(sampleIndex)+0.5)/8.0, fract(float(sampleIndex)*0.61803398875));
        vec3 halfVector = PlanetOceanVisibleNormal(localView,surface.Roughness,uv);
        vec3 incoming = reflect(-localView,halfVector);
        meanReflectance += PlanetOceanSampleWeight(localView,halfVector,incoming,surface.Roughness,planet.Ocean.z)/8.0;
    }
    if (PlanetHasDiffuseField(planet))
    {
        irradiance+=PlanetCloudFluxSample(index,radial,0u,false);
        // The column flux includes gas/cloud sky scattering. Its isotropic
        // reflection replaces the separate eight-ray sky convolution here.
        if (planet.Shape.w>0.0 && planet.Ocean.w>0.0) reflectedAtmosphere=vec3(0.0);
    }
    vec3 light = reflectedAtmosphere + irradiance * (meanReflectance * 0.318309886184);
    uint base = PlanetAnalyticBase(index);
    uint count = floatBitsToUint(PlanetLightValues[base].x);
    for (uint source=0u;source<count;++source)
    {
        uint at = base + 1u + 4u * source;
        PlanetLight direct = PlanetLight(PlanetLightValues[at],PlanetLightValues[at+1u],PlanetLightValues[at+2u]);
        light += PlanetOceanDirect(index,source,direct,radial,altitude,outgoing,surface);
    }
    return light;
}
#endif
