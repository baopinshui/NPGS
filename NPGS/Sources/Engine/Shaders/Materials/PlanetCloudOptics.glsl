#ifndef NPGS_PLANET_CLOUD_OPTICS
#define NPGS_PLANET_CLOUD_OPTICS
#include "PlanetCloudWeather.glsl"
#include "../Common/Radiometry.h"

PlanetCloudLayer PlanetAerosolOptics(PlanetCloudLayer cloud,float temperature,vec4 weather)
{
    if(cloud.State.w!=1u) return cloud;
    // Dimensionless absorption per unit reference aerosol extinction. These
    // RGB coefficients are phenomenological, not retrieved molecular spectra.
    // Weather.x is relative chromophore abundance; fresh lifted condensate
    // dilutes it. Actual m^-1 coefficients also carry the generated mass scale.
    float pigment=(0.12+0.88*weather.x)*pow(1.0-0.85*weather.y,2.0);
    float cold=1.0-smoothstep(75.0,115.0,temperature);
    float water=smoothstep(170.0,240.0,temperature)*(1.0-smoothstep(300.0,400.0,temperature));
    float clear=smoothstep(320.0,500.0,temperature)*(1.0-smoothstep(1300.0,1750.0,temperature));
    float refractory=smoothstep(1200.0,1650.0,temperature);
    float vapor=smoothstep(2050.0,2600.0,temperature);
    vec3 chromophore=pigment*mix(vec3(0.055,0.12,0.32),vec3(0.18,0.20,0.24),refractory);
    vec3 absorption=vec3(0.0015)+(1.0-cold)*(1.0-0.95*water)*chromophore
        +clear*vec3(0.45,0.65,0.75)+vapor*vec3(0.28,0.30,0.33);
    vec3 reference=cloud.Extinction.rgb;
    cloud.Scattering.rgb=reference*((1.0-0.97*clear)*(1.0-0.98*vapor));
    cloud.Extinction.rgb=cloud.Scattering.rgb+reference*absorption;
    return cloud;
}

PlanetCloudLayer PlanetLocalCloudOptics(uint index,uint layer,vec3 radial)
{
    PlanetCloudLayer cloud=PlanetClouds[4u*index+layer];
    if(!PlanetMayHaveGiantClouds || PlanetHasWaterCloudPair || cloud.State.w!=1u) return cloud;
    vec4 weather=PlanetReadWeather(index,layer,PlanetCloudBodyRadial(index,radial));
    return PlanetAerosolOptics(cloud,Planets[index].Surface.Thermal.x,weather);
}

vec3 PlanetCloudFirstMoment(PlanetCloudLayer cloud)
{
    return cloud.State.w!=0u ? vec3(cloud.Extinction.w)
        : PlanetDropletValues[PlanetDropletStride*cloud.State.y+516u].rgb;
}

vec3 PlanetCloudThermalSource(uint index,PlanetCloudLayer cloud,float altitude)
{
    if(!PlanetMayHaveGiantClouds || PlanetHasWaterCloudPair || cloud.State.w!=1u) return vec3(0.0);
    PlanetData planet=Planets[index].Surface;
    float temperature=planet.Thermal.x;
    // Temperature is attached to the reference pressure, not the apparent
    // cloud surface. Raised bands sample cooler gas on this same profile.
    float lapse=Planets[index].Climate.Control.x;
    temperature*=exp(-lapse*altitude/temperature);
    return max(vec3(0.0),cloud.Extinction.rgb-cloud.Scattering.rgb)
        *ThermalRadiance(temperature);
}

vec3 PlanetCloudLayerPhase(PlanetCloudLayer cloud,float theta,float radius)
{
    if(cloud.State.w==0u) return PlanetCloudPhase(cloud.State.y,theta,radius);
    float g=cloud.Extinction.w;
    // The broad aerosol lobe is disk-filtered by its first moment. Droplet
    // rainbows and narrow forward peaks continue to use the shared Mie table.
    g*=0.5*(1.0+cos(radius));
    float denominator=1.0+g*g-2.0*g*cos(theta);
    return vec3(0.07957747154594767*(1.0-g*g)/(denominator*sqrt(denominator)));
}
#endif
