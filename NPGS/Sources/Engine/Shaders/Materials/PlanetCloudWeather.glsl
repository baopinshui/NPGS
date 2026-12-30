#ifndef NPGS_PLANET_CLOUD_WEATHER
#define NPGS_PLANET_CLOUD_WEATHER
#include "PlanetCloudLayer.glsl"
#include "PlanetCloudMorphology.glsl"
#include "PlanetLightLayout.h"
#include "PlanetTerrain.h"

layout(set=0,binding=64) uniform sampler3D PlanetWeatherTexture;

// Edge nodes coincide on adjacent faces. Bilinear interpolation therefore
// has the same boundary value from either face, even for sharp filaments.
// The outer gutter remains private to the tile.
// Supply the face extent and the two signed node coordinates in the
// same integer units. Normalizing only the final vector avoids a
// separately rounded division on one side of a common edge.
vec3 PlanetCubeDirection(uint face,vec2 p,float edge)
{
    vec3 d=face<2u ? vec3(edge,p.y,-p.x)
        : face<4u ? vec3(p.x,edge,-p.y) : vec3(p.x,p.y,edge);
    if((face&1u)!=0u) d=-d;
    return normalize(d);
}

vec3 PlanetCubeCoordinate(vec3 d)
{
    vec3 a = abs(d);
    uint axis = a.x >= a.y && a.x >= a.z ? 0u : a.y >= a.z ? 1u : 2u;
    uint face = 2u*axis + (d[axis]<0.0 ? 1u : 0u);
    d /= d[axis];
    vec2 p = axis==0u ? vec2(-d.z,d.y) : axis==1u ? vec2(d.x,-d.z) : d.xy;
    return vec3(0.5*(p+1.0),float(face));
}

uvec2 PlanetWeatherTile(uint slot, uint columns, uint face)
{
    return uvec2(3u*PlanetWeatherFaceSize*(slot%columns),PlanetWeatherRows*(slot/columns))
        +PlanetWeatherFaceSize*uvec2(face%3u,face/3u);
}

// Cartesian drift shares the weather slot. Interpolate in the body
// frame, then project onto the current tangent plane. Two rows of
// each cube face fit side by side in a single slice.
ivec3 PlanetFiberAddress(uint slot,uint columns,uint face,uvec2 node)
{
    uvec2 tile=PlanetWeatherTile(slot,columns,0u);
    uint x=(2u*face+(node.y&1u))*PlanetFiberSize+node.x;
    uint y=2u*PlanetWeatherFaceSize+(node.y>>3u);
    return ivec3(tile+uvec2(x,y),(node.y>>1u)&3u);
}

vec3 PlanetCloudBodyRadial(uint index, vec3 radial)
{
    vec3 axis = normalize(Planets[index].Surface.SpinAxis.xyz);
    vec4 rotation = PlanetFrames[index].CloudRotation;
    vec3 parallel = axis * dot(axis,radial);
    return parallel + (rotation.x+rotation.z)*(radial-parallel)
        - (rotation.y+rotation.w)*cross(axis,radial);
}

vec4 PlanetGiantWeatherLayer(PlanetCloudLayer layer,vec4 weather)
{
    if(layer.State.w==1u) return vec4(weather.xy,0.0,weather.w);
    // A uniform spread of subcolumn saturation deficits gives the occupied
    // fraction above the local humidity deficit. Dry/downwelling regions
    // can expose the deeper, independently scattering aerosol deck.
    float lifted=weather.z;
    float coverage=clamp(lifted+layer.Scattering.w-1.0,0.0,1.0);
    float convection=lifted/(1.0+max(0.0,layer.Dynamics.x-1.0));
    return vec4(coverage,convection,0.02*(1.0-lifted),mix(0.45,1.0,lifted));
}

// The zonal rhythm and vortex locations belong to the planet, in the
// same material frame as the weather texture.  Rotation uses angular units.
float PlanetGiantJets(PlanetData planet)
{
    float speed=abs(planet.SpinAxis.w)*planet.Shape.x;
    float wind=planet.OceanWaves.y;
    float inverseLength=wind>0.0 ? sqrt(1.0+2.0*speed/wind) : 1.41421356;
    return mix(3.0,clamp(0.55*inverseLength,3.0,38.0),speed/(speed+max(wind,1.0)));
}

struct PlanetGiantOval
{
    vec3 Center;
    vec3 East;
    vec3 North;
    vec2 Axes;
    float Sense;
};

PlanetGiantOval PlanetGiantStorm(vec3 axis,uint seed,uint storm)
{
    uint site=PlanetTerrainHash(seed+104729u*storm);
    float phase=float(PlanetTerrainHash(seed)&65535u)*0.0000958738;
    float longitude=phase+2.39996323*float(storm)+float(site&255u)*0.002;
    vec3 zero=normalize(cross(axis,abs(axis.x)<0.8 ? vec3(1,0,0) : vec3(0,1,0)));
    vec3 tangent=cos(longitude)*zero+sin(longitude)*cross(axis,zero);
    float signSide=((seed+storm)&1u)!=0u ? -1.0 : 1.0;
    float latitude=signSide*mix(0.24,0.46,float((site>>8u)&255u)/255.0);
    float size=mix(0.074,0.105,float((site>>16u)&255u)/255.0);
    if(storm>0u)
    {
        latitude=signSide*mix(0.13,0.89,float((site>>8u)&255u)/255.0);
        size*=mix(0.32,0.77,float(site>>24u)/255.0);
    }
    PlanetGiantOval oval;
    oval.Center=sqrt(1.0-latitude*latitude)*tangent+latitude*axis;
    oval.East=cross(axis,tangent);
    oval.North=cross(oval.Center,oval.East);
    oval.Axes=vec2(size*(1.55+0.55*float(site&255u)/255.0),size);
    oval.Sense=signSide;
    return oval;
}

// Lambert equal-area chart followed by a constant elliptical scaling.
vec2 PlanetGiantOvalPoint(PlanetGiantOval oval,vec3 unitRadial)
{
    return sqrt(2.0/(1.0+dot(unitRadial,oval.Center)))
        *vec2(dot(unitRadial,oval.East),dot(unitRadial,oval.North))/oval.Axes;
}

vec3 PlanetGiantOvalDirection(PlanetGiantOval oval,vec2 coordinate)
{
    vec2 v=coordinate*oval.Axes;
    float r2=dot(v,v);
    return (1.0-0.5*r2)*oval.Center+sqrt(1.0-0.25*r2)*(v.x*oval.East+v.y*oval.North);
}

// Liquid and its frozen extension share one field. Independent condensates
// still own their planes. Never alias two independently seeded parents.
bool PlanetWeatherQuadrants(uint index)
{
    PlanetData planet=Planets[index].Surface;
    if(planet.Shape.w==0.0 || planet.State.w==1u) return true;
    if(planet.State.w!=2u) return false;
    for(uint slot=0u;slot<4u;++slot)
        if(PlanetClouds[4u*index+slot].State.w==2u) return true;
    return false;
}

// Fit of the resolved liquid columns. Both the weather atlas and the
// reconstruction of the transmitted beam use this pair of parameters.
vec2 PlanetPlumeStatistics(float coverage,float convection)
{
    float q=convection/0.22;
    float band=1.0/(1.0+q*q*q);
    float rate=4.0789+3.2427*band+coverage*(-4.7616-4.4728*band
        +coverage*(4.8528+5.9991*band));
    float spread=0.0236+0.7345*(1.0-coverage);
    return vec2(rate,spread);
}

// These affine functions commute with the atlas interpolation, leaving
// two channels for filtered plume mass and independent ice cover.
vec2 PlanetPlumeHeights(float convection)
{
    return vec2(0.06*(1.0-convection),mix(0.35,1.0,convection));
}

vec4 PlanetQuadrantWeather(uint slot,ivec3 size,vec3 body)
{
    vec3 cube=PlanetCubeCoordinate(body);
    uvec2 quadrant=min(uvec2(2.0*cube.xy),uvec2(1u));
    vec2 local=2.0*cube.xy-vec2(quadrant);
    uint columns=uint(size.x)/(3u*PlanetWeatherFaceSize);
    vec2 p=vec2(PlanetWeatherTile(slot,columns,uint(cube.z)))+1.5
        +local*float(PlanetWeatherSize-1u);
    uint plane=quadrant.x+2u*quadrant.y;
    return textureLod(PlanetWeatherTexture,vec3(p,float(plane)+0.5)/vec3(size),0.0);
}

vec2 PlanetGiantDoubleTurn(vec2 phase)
{
    return vec2(phase.x*phase.x-phase.y*phase.y,2.0*phase.x*phase.y);
}

vec4 PlanetGiantWeather(uint index,vec3 body)
{
    PlanetData planet=Planets[index].Surface;
    ivec3 size=textureSize(PlanetWeatherTexture,0);
    uint slot=PlanetFrames[index].State.w/(PlanetLightCellStride*PlanetLightCells);
    if(!(planet.OceanWaves.y>0.0)) return PlanetQuadrantWeather(slot,size,body);

    // Remove the solid's rotation from the mean drift.  Integer harmonics
    // never unwrap the fixed-time phase, even when the simulation runs back.
    vec4 spin=PlanetFrames[index].SurfaceRotation;
    vec4 drift=PlanetFrames[index].CloudRotation;
    vec2 a=spin.xy+spin.zw,b=drift.xy+drift.zw;
    vec2 wind=vec2(dot(a,b),a.x*b.y-a.y*b.x);
    vec2 wave=PlanetGiantDoubleTurn(PlanetGiantDoubleTurn(PlanetGiantDoubleTurn(wind)));
    vec3 axis=normalize(planet.SpinAxis.xyz);
    float latitude=dot(body,axis);
    float modes=3.2+0.62*PlanetGiantJets(planet);
    float band=modes*latitude;
    float offset=0.73*((1.0-wave.x)*sin(band)-wave.y*cos(band))/modes;
    vec3 parallel=axis*latitude;
    vec3 advected=parallel+cos(offset)*(body-parallel)+sin(offset)*cross(axis,body);
    vec4 weather=PlanetQuadrantWeather(slot,size,advected);

    // The core turns faster than the outskirts.  Blend two carried tracers,
    // not the two coordinates, so an opposing turn cannot collapse the eye.
    PlanetGiantOval oval=PlanetGiantStorm(axis,planet.State.z^0x68bc21ebu,0u);
    if(dot(advected,oval.Center)>0.975)
    {
        vec2 q=PlanetGiantOvalPoint(oval,advected);
        float square=dot(q,q);
        if(square<1.0)
        {
            vec2 turn=PlanetGiantDoubleTurn(wave);
            turn.y*=-oval.Sense;
            vec2 point=mat2(turn.x,turn.y,-turn.y,turn.x)*q;
            vec3 core=PlanetGiantOvalDirection(oval,point);
            float weight=1.0-smoothstep(0.28,1.0,square);
            weather=mix(weather,PlanetQuadrantWeather(slot,size,core),weight);
        }
    }
    return weather;
}

#if defined(NPGS_PLANET_MEDIUM_PREPARE) || defined(NPGS_PLANET_MEDIUM_RECONSTRUCT)
// A guide is not extra radiance.  The same condensate and pigment fields
// used in optical transport define which neighboring solved rays are alike.
float PlanetGiantGuide(uint index,vec3 radial)
{
    vec4 field=PlanetGiantWeather(index,PlanetCloudBodyRadial(index,radial));
    float clear=1.0-0.85*field.y;
    float pigment=(0.12+0.88*field.x)*clear*clear;
    float cold=1.0-smoothstep(75.0,115.0,Planets[index].Surface.Thermal.x);
    return mix(1.0-pigment,field.z,0.42+0.49*cold);
}
#endif

vec4 PlanetReadWeather(uint index, uint layer, vec3 body)
{
    // Frozen plume and liquid root share weather, advection and storm sites.
    if(!PlanetIndependentGiant && PlanetClouds[4u*index+layer].State.w==2u)
        layer=PlanetClouds[4u*index+layer].State.y;
    if(PlanetIndependentGiant || (PlanetMayHaveGiantClouds && Planets[index].Surface.Shape.w==0.0))
        return PlanetGiantWeatherLayer(PlanetClouds[4u*index+layer],PlanetGiantWeather(index,body));
    ivec3 size = textureSize(PlanetWeatherTexture,0);
    uint columns = uint(size.x)/(3u*PlanetWeatherFaceSize);
    uint slot = PlanetFrames[index].State.w/(PlanetLightCellStride*PlanetLightCells);
    if(PlanetWeatherQuadrants(index)) return PlanetQuadrantWeather(slot,size,body);
    vec3 cube = PlanetCubeCoordinate(body);
    vec2 p = vec2(PlanetWeatherTile(slot,columns,uint(cube.z))) + 1.5 + cube.xy*float(PlanetWeatherSize-1u);
    return textureLod(PlanetWeatherTexture,vec3(p,float(layer)+0.5)/vec3(size),0.0);
}

struct PlanetWeatherChord
{
    int Parent;
    vec2 Denominator;
    vec4 Start;
    vec4 Change;
    vec4 Quadratic;
};

// Cube coordinates on a straight chord are linear in the projective parameter
// t = s*d1/mix(d0,d1,s). One bilinear weather cell is therefore a quadratic in t.
PlanetWeatherChord PlanetMakeWeatherChord(uint index,uint parent,vec3 first,vec3 last,
    out vec4 lower,out vec4 upper)
{
    PlanetWeatherChord chord;
    chord.Parent=-1;
    // Differential flow bends a projective chord.  Its four endpoint
    // corners no longer bound the lifted sheet, so use the live lookup.
    if(PlanetMayHaveGiantClouds && Planets[index].Surface.Shape.w==0.0
        && Planets[index].Surface.OceanWaves.y>0.0) return chord;
    vec3 a=PlanetCubeCoordinate(first),b=PlanetCubeCoordinate(last);
    if(a.z!=b.z) return chord;
    uint face=uint(a.z),plane=parent;
    if(PlanetWeatherQuadrants(index))
    {
        uvec2 qa=min(uvec2(2.0*a.xy),uvec2(1)),qb=min(uvec2(2.0*b.xy),uvec2(1));
        if(any(notEqual(qa,qb))) return chord;
        a.xy=2.0*a.xy-vec2(qa);
        b.xy=2.0*b.xy-vec2(qb);
        plane=qa.x+2u*qa.y;
    }
    vec2 p0=a.xy*float(PlanetWeatherSize-1u),p1=b.xy*float(PlanetWeatherSize-1u);
    ivec2 cell=min(ivec2(floor(p0)),ivec2(PlanetWeatherSize-2u));
    if(any(notEqual(cell,min(ivec2(floor(p1)),ivec2(PlanetWeatherSize-2u))))) return chord;
    uint columns=uint(textureSize(PlanetWeatherTexture,0).x)/(3u*PlanetWeatherFaceSize);
    uint slot=PlanetFrames[index].State.w/(PlanetLightCellStride*PlanetLightCells);
    ivec3 at=ivec3(ivec2(PlanetWeatherTile(slot,columns,face))+cell+1,int(plane));
    vec4 w00=texelFetch(PlanetWeatherTexture,at,0);
    vec4 w10=texelFetch(PlanetWeatherTexture,at+ivec3(1,0,0),0);
    vec4 w01=texelFetch(PlanetWeatherTexture,at+ivec3(0,1,0),0);
    vec4 w11=texelFetch(PlanetWeatherTexture,at+ivec3(1,1,0),0);
    lower=min(min(w00,w10),min(w01,w11));
    upper=max(max(w00,w10),max(w01,w11));
    if(!PlanetIndependentGiant && Planets[index].Surface.Shape.w>0.0
        && PlanetClouds[4u*index+parent].State.w==0u)
    {
        vec2 bounds=PlanetPlumeHeights(upper.y);
        lower.z=bounds.x;
        upper.w=bounds.y;
        upper.x=max(upper.x,max(max(w00.w,w10.w),max(w01.w,w11.w)));
    }
    vec2 f0=p0-vec2(cell),f1=p1-vec2(cell),delta=f1-f0;
    chord.Start=mix(mix(w00,w10,f0.x),mix(w01,w11,f0.x),f0.y);
    chord.Change=mix(mix(w00,w10,f1.x),mix(w01,w11,f1.x),f1.y)-chord.Start;
    chord.Quadratic=(w00-w10+w11-w01)*(delta.x*delta.y);
    chord.Denominator=abs(vec2(first[face/2u],last[face/2u]));
    chord.Parent=int(parent);
    return chord;
}

vec4 PlanetChordWeather(PlanetWeatherChord chord,float s)
{
    float t=s*chord.Denominator.y/mix(chord.Denominator.x,chord.Denominator.y,s);
    return chord.Start+t*(chord.Change+(t-1.0)*chord.Quadratic);
}
#endif
