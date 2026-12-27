#ifndef NPGS_SPHERICAL_GAS_FIELD
#define NPGS_SPHERICAL_GAS_FIELD
#include "PlanetTransferModel.glsl"

vec3 PlanetGasUnitFlux(uint index, float altitude, float cosine, uint component)
{
    PlanetData original=Planets[index].Surface;
    PlanetData planet=PlanetTransferModel(original);
    float height=clamp(altitude-PlanetOpaqueHeight(original),0.0,planet.Shape.z);
    float u=PlanetTransferHeightCoordinate(planet.Shape.z,planet.Rayleigh.w,height);
    float v=PlanetTransferSunCoordinate(clamp(cosine,-1.0,1.0));
    ivec3 size=textureSize(PlanetCloudFluxTexture,0);
    uint columns=uint(size.x)/65u;
    uint slot=PlanetFrames[index].State.w/(PlanetLightCellStride*PlanetLightCells);
    vec3 at=vec3(65u*(slot%columns),33u*(slot/columns),2u*PlanetCloudFluxNodes+component);
    return textureLod(PlanetCloudFluxTexture,(at+vec3(v*63.0,u*31.0,0.0)+0.5)/vec3(size),0.0).rgb;
}

vec4 PlanetGasSourceValue(uint index, uint source, uint component)
{
    ivec3 size=textureSize(PlanetCloudFluxTexture,0);
    uint columns=uint(size.x)/65u;
    uint slot=PlanetFrames[index].State.w/(PlanetLightCellStride*PlanetLightCells);
    ivec3 at=ivec3(65u*(slot%columns)+source%65u,
        33u*(slot/columns)+source/65u,2u*PlanetCloudFluxNodes+3u+component);
    return texelFetch(PlanetCloudFluxTexture,at,0);
}

// Gas orders use the full bright set, independent of the eight direct lobes.
// The weak remainder is a positive six-direction quadratic angular filter.
// Finite source discs are sampled only when their extent is optically resolved.
void PlanetSphericalGasField(uint index, vec3 radial, float altitude,
    out vec3 mean, out vec3 upward, out vec3 downward)
{
    mean=upward=downward=vec3(0.0);
    PlanetData planet=Planets[index].Surface;
    if (!PlanetHasDiffuseGas(planet)) return;
    uint count=floatBitsToUint(PlanetGasSourceValue(index,0u,3u).x);
    vec3 point=PlanetPhysicalPosition(planet,radial*(1.0+altitude/planet.Shape.x));
    for(uint source=0u;source<count+6u;++source)
    {
        vec3 direction,energy;
        float sineRadius=0.0;
        if(source<count)
        {
            vec4 position=PlanetGasSourceValue(index,source,0u);
            vec4 packed=PlanetGasSourceValue(index,source,2u);
            vec3 relative=packed.xyz-point*packed.w;
            float ratio=inversesqrt(dot(relative,relative));
            direction=relative*ratio;
            energy=PlanetGasSourceValue(index,source,1u).rgb*(ratio*ratio);
            sineRadius=min(1.0,position.w*packed.w*ratio);
            energy*=PlanetRingDiskTransmission(planet,point*planet.Shape.x,direction,sineRadius);
        }
        else
        {
            uint axis=(source-count)/2u;
            direction=vec3(0.0);
            direction[axis]=((source-count)&1u)==0u ? 1.0 : -1.0;
            energy=PlanetGasSourceValue(index,1u+source-count,3u).rgb;
        }
        if(!any(greaterThan(energy,vec3(0.0)))) continue;
        vec3 densityDirection=normalize(PlanetDensityPosition(planet,direction));
        float mu=dot(radial,densityDirection);
        // A disk's projected vertical variance is sin(alpha)^2/4. This two-node
        // positive rule resolves broad twilight kernels without a per-pixel loop.
        float width=0.5*sineRadius*sqrt(max(0.0,1.0-mu*mu));
        uint samples=width>0.002 ? 2u : 1u;
        for(uint sampleIndex=0u;sampleIndex<samples;++sampleIndex)
        {
            float cosine=mu+(samples==1u ? 0.0 : (sampleIndex==0u ? -width : width));
            vec3 weight=energy/float(samples);
            mean+=weight*PlanetGasUnitFlux(index,altitude,cosine,0u);
            upward+=weight*PlanetGasUnitFlux(index,altitude,cosine,1u);
            downward+=weight*PlanetGasUnitFlux(index,altitude,cosine,2u);
        }
    }
}
#endif
