#ifndef NPGS_PLANET_DEEP_SHADOW
#define NPGS_PLANET_DEEP_SHADOW

// Every pair of unused, adjacent layers frees 18 planes in each
// global light slot. Use four blocks of 16+2 planes
// per high-flux light. Each page has two guards for hardware filtering.
const uint PlanetDeepLayers=64u;
const uvec2 PlanetDeepSize=uvec2(102u,68u);
const uint PlanetDeepColumns=PlanetDeepSize.x*PlanetDeepSize.y;
const uint PlanetDeepActive=1u<<16u;
const uint PlanetDeepRefresh=1u<<17u;
const uint PlanetDeepRankShift=18u;

uint PlanetDeepPage(uint flags,uint page)
{
    uint start=bitfieldExtract(flags,20,6);
    return start+37u*(4u*bitfieldExtract(flags,int(PlanetDeepRankShift),2)+page);
}

struct PlanetDeepFrame
{
    vec3 Radial;
    float Height;
    vec3 Toward;
    float InverseMetric;
    vec3 Across;
    vec3 Rise;
    vec3 HalfSize;
    float Disc;
};

// The global set has one indirect dispatch per light. Its three reserved
// layer records follow it in the same buffer. Store the frame beside its
// owner so both the prefix and all receivers use exactly the same axes.
PlanetDeepFrame PlanetReadDeepFrame(uint map)
{
    PlanetCloudShadowState a=CloudShadowStates[map+1u];
    vec4 size=CloudShadowStates[map+2u].Direction;
    return PlanetDeepFrame(a.Direction.xyz,a.Direction.w,a.Rotation.xyz,a.Rotation.w,
        uintBitsToFloat(a.Identity.xyz),uintBitsToFloat(a.Dispatch.xyz),size.xyz,size.w);
}

const uint PlanetDeepShoulder=8u;
// Concentrate the light-space grid around the sub-camera point. The
// rational warp and its inverse are defined at zero and at both edges.
const float PlanetDeepBend=0.68;
const uint PlanetDeepScaleShift=26u;

uvec2 PlanetDeepTiles(uint flags)
{
    uint scale=flags>>PlanetDeepScaleShift;
    return uvec2(scale>0u ? 2u : 1u,scale>1u ? 2u : 1u);
}

vec2 PlanetDeepLattice(uvec2 tiles)
{
    // Duplicate shared edge nodes rather than interpolating across owners.
    return vec2((PlanetDeepSize-1u)*tiles);
}

vec3 PlanetDeepPitch(PlanetDeepFrame frame,vec2 q,vec2 extent)
{
    vec2 scale=1.0-PlanetDeepBend*abs(q);
    vec2 xy=(1.0-PlanetDeepBend)*2.0*frame.HalfSize.xy/(extent*scale*scale);
    return vec3(xy,2.0*frame.HalfSize.z/float(PlanetDeepLayers-PlanetDeepShoulder));
}

#endif
