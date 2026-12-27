#ifndef NPGS_PLANET_EMISSION_DATA
#define NPGS_PLANET_EMISSION_DATA
struct PlanetAuroraModel
{
    vec4 Axis;
    vec4 Profile;
    vec4 DepositionA;
    vec4 DepositionB;
    vec4 Green;
    vec4 Red;
    vec4 Blue;
    vec4 Control;
};
struct PlanetAirglowLine
{
    vec4 Spectrum;
    vec4 Profile;
};
struct PlanetEmissionModel
{
    PlanetAuroraModel Aurora;
    PlanetAirglowLine Airglow[3];
};
layout(std430,set=0,binding=54) readonly buffer PlanetEmissionBuffer { PlanetEmissionModel PlanetEmissions[]; };

// Unresolved thin-shell estimate, normalized to pi R^2. The far-side cap
// occulted by the opaque radius is removed; the resolved path integrates it.
vec3 PlanetAirglowFarMean(uint index,float radius)
{
    vec3 result=vec3(0.0);
    for(uint i=0u;i<3u;++i)
    {
        PlanetAirglowLine line=PlanetEmissions[index].Airglow[i];
        if(!(line.Profile.y>0.0)) continue;
        float ratio=1.0+line.Profile.x/radius;
        result+=2.0*ratio*ratio*(1.0+sqrt(max(0.0,1.0-1.0/(ratio*ratio))))*line.Spectrum.rgb;
    }
    return result;
}
#endif
