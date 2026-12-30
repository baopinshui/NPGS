#ifndef NPGS_SPHERICAL_GAS_FIELD
#define NPGS_SPHERICAL_GAS_FIELD
#include "PlanetTransferModel.glsl"

#include "PlanetGasDiffuse.glsl"

// The lookup's black sphere bounds every terrain column. Transport each
// measured hemisphere to this column's actual black floor with the ratio
// of two positive solutions. Only the lower slab changes. An empty source
// hemisphere remains empty when its optical path is shortened further.
struct PlanetGasFloor
{
    vec3 Above;
    vec3 Below;
    vec3 FullBelow;
    vec3 DenominatorRatio;
    float LowerFraction;
};

PlanetGasFloor PlanetGasLocalFloor(PlanetData model,float height,float floorHeight)
{
    float scale=model.Rayleigh.w;
    vec3 total=model.Rayleigh.rgb*scale;
    float floorDepth=floorHeight/scale;
    float clearDepth=(height-floorHeight)/scale;
    float fraction=exp(-floorDepth);
    float visible=fraction*GasEscapeRemoved(vec3(clearDepth)).x;
    float full=visible+GasEscapeRemoved(vec3(floorDepth)).x;
    vec3 actual=total*fraction;
    PlanetGasFloor result;
    result.Above=actual*exp(-clearDepth);
    result.Below=total*visible;
    result.FullBelow=total*full;
    result.LowerFraction=visible/full;
    result.DenominatorRatio=(1.0+0.75*total)/(1.0+0.75*actual);
    return result;
}

void PlanetGasClipFloor(PlanetGasFloor column,float cosine,inout vec3 upward,inout vec3 downward)
{
    vec3 upRatio=column.DenominatorRatio*column.LowerFraction;
    vec3 downRatio=column.DenominatorRatio;
    if(cosine>0.0)
    {
        vec3 beam,down;
        GasDiffuseUpper(column.Above,cosine,beam,down);
        vec3 oldUp,oldDown,newUp,newDown;
        GasDiffuseJoin(column.Above,column.FullBelow,cosine,beam,down,oldUp,oldDown);
        GasDiffuseJoin(column.Above,column.Below,cosine,beam,down,newUp,newDown);
        upRatio*=newUp/oldUp;
        downRatio*=newDown/oldDown;
    }
    else
    {
        // The normalized zero-incidence limit of the angular correction.
        // Retain the spherical twilight solution on the night side.
        downRatio*=(1.0+0.75*column.Below)/(1.0+0.75*column.FullBelow);
    }
    upward*=upRatio;
    downward*=downRatio;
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
void PlanetSphericalGasField(uint index, vec3 radial, float altitude, float ground,
    out vec3 upward, out vec3 downward)
{
    upward=downward=vec3(0.0);
    PlanetData planet=Planets[index].Surface;
    if (!PlanetHasDiffuseGas(planet)) return;
    PlanetData model=PlanetTransferModel(planet);
    float lower=PlanetOpaqueHeight(planet);
    float height=clamp(altitude-lower,0.0,model.Shape.z);
    float floorHeight=clamp(ground-lower,0.0,height);
    PlanetGasFloor column;
    if(floorHeight>0.0) column=PlanetGasLocalFloor(model,height,floorHeight);
    float u=GasDiffuseCoordinate(GasDiffuseAxis(model),height);
    ivec3 size=textureSize(PlanetCloudFluxTexture,0);
    uint columns=uint(size.x)/65u;
    uint slot=PlanetFrames[index].State.w/(PlanetLightCellStride*PlanetLightCells);
    vec3 at=vec3(65u*(slot%columns),33u*(slot/columns),2u*PlanetCloudFluxNodes+1u);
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
            cosine=clamp(cosine,-1.0,1.0);
            float v=PlanetTransferSunCoordinate(cosine);
            vec3 coordinate=at+vec3(v*63.0,u*31.0,0.0)+0.5;
            vec3 up=textureLod(PlanetCloudFluxTexture,coordinate/vec3(size),0.0).rgb;
            vec3 down=textureLod(PlanetCloudFluxTexture,(coordinate+vec3(0,0,1))/vec3(size),0.0).rgb;
            if(floorHeight>0.0) PlanetGasClipFloor(column,cosine,up,down);
            vec3 weight=energy/float(samples);
            upward+=weight*up;
            downward+=weight*down;
        }
    }
}
#endif
