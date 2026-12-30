#ifndef NPGS_PLANET_CLOUD_DENSITY
#define NPGS_PLANET_CLOUD_DENSITY
#include "PlanetTerrain.h"
#include "PlanetRingGeometry.h"

#include "PlanetCloudWeather.glsl"
#include "PlanetCloudNoise.glsl"
layout(set=0,binding=66) uniform sampler3D PlanetCloudShapeTexture;
layout(set=0,binding=70) uniform sampler3D PlanetCloudOctaveTexture;
layout(set=0,binding=72) uniform sampler3D PlanetCloudBillowTexture;
layout(set=0,binding=75) uniform sampler3D PlanetCloudBillowOctaveTexture;
layout(std430,set=0,binding=74) readonly buffer PlanetLiquidMeanBuffer { float PlanetLiquidMeanValues[]; };
layout(std430, set=0, binding=53) readonly buffer PlanetDropletBuffer { vec4 PlanetDropletValues[]; };
#include "PlanetFiniteLookup.h"

vec3 PlanetCloudPhase(uint model, float theta, float radius)
{
    uint base = PlanetDropletStride * model;
    uint response = floatBitsToUint(PlanetDropletValues[base + 1u].w);
    if (response != 0u) return PlanetFiniteGpuPhase(response, theta, radius);
    float coordinate = float(PlanetDropletAngles - 1u) * sqrt(theta * 0.318309886184);
    uint first = min(uint(coordinate), PlanetDropletAngles - 2u);
    return exp(mix(PlanetDropletValues[base + 3u + first].rgb,
        PlanetDropletValues[base + 4u + first].rgb, coordinate - float(first)))
        * PlanetDropletValues[base + 2u].rgb;
}

// Box convolution of smoothstep in noise-value space. Compact support keeps
// genuinely empty weather empty; a Gaussian/coverage blend fills every gap.
float PlanetCloudStepPrimitive(float x)
{
    if (x <= 0.0) return 0.0;
    if (x >= 1.0) return x - 0.5;
    return x*x*x*(1.0 - 0.5*x);
}

float PlanetCloudFilteredStep(float x, float width)
{
    bool upper=x>0.5;
    x=upper ? 1.0-x : x;
    float value;
    if (x+width<=0.0) value=0.0;
    else if (width==0.0) value=x*x*(3.0-2.0*x);
    else if (x>=width)
        value=x*x*(3.0-2.0*x)+width*width*(1.0-2.0*x);
    else value=PlanetCloudStepPrimitive(x+width)/(2.0*width);
    // Complement symmetry prevents subtracting two nearly equal primitives
    // near the upper edge for subpixel-width footprints.
    return upper ? 1.0-value : value;
}

vec4 PlanetPhotosphereWeights(float convection)
{
    float storm=smoothstep(0.68,0.94,convection);
    return vec4(mix(1.2615463,1.2934399,convection),
        mix(0.43217685,0.02232537,convection),0.46798073*storm,0.78293076*storm);
}

// Positive layer profiles fitted to the resolved geometry, with exact column
// integrals. See CloudRendering20261104/profile-measurement/fit.json.
float PlanetPhotosphereDensity(float height,float convection)
{
    float rise=smoothstep(0.609,0.719,height);
    vec4 bands=vec4(smoothstep(0.0,0.04,height)-smoothstep(0.428,0.752,height),
        smoothstep(0.809,0.8595,height)-smoothstep(0.8595,0.911,height),
        rise-smoothstep(0.735,0.789,height),rise-smoothstep(0.8145,1.0,height));
    return dot(PlanetPhotosphereWeights(convection),bands);
}

// Mean of the same vertical profile across a finite optical cell. The
// symmetric primitive remains well conditioned when the chord is horizontal.
float PlanetPhotosphereRampAverage(float height,float halfSpan,float first,float last)
{
    float inverseWidth=1.0/(last-first);
    return PlanetCloudFilteredStep((height-first)*inverseWidth,halfSpan*inverseWidth);
}

float PlanetPhotosphereCellDensity(float height,float halfSpan,float convection)
{
    float rise=PlanetPhotosphereRampAverage(height,halfSpan,0.609,0.719);
    vec4 bands=vec4(
        PlanetPhotosphereRampAverage(height,halfSpan,0.0,0.04)-PlanetPhotosphereRampAverage(height,halfSpan,0.428,0.752),
        PlanetPhotosphereRampAverage(height,halfSpan,0.809,0.8595)-PlanetPhotosphereRampAverage(height,halfSpan,0.8595,0.911),
        rise-PlanetPhotosphereRampAverage(height,halfSpan,0.735,0.789),
        rise-PlanetPhotosphereRampAverage(height,halfSpan,0.8145,1.0));
    return dot(PlanetPhotosphereWeights(convection),bands);
}

float PlanetPhotosphereRampMass(float height,float first,float last)
{
    return (last-first)*PlanetCloudStepPrimitive((height-first)/(last-first));
}

float PlanetPhotosphereMass(float height,float convection)
{
    height=clamp(height,0.0,1.0);
    float rise=PlanetPhotosphereRampMass(height,0.609,0.719);
    vec4 bands=vec4(PlanetPhotosphereRampMass(height,0.0,0.04)-PlanetPhotosphereRampMass(height,0.428,0.752),
        PlanetPhotosphereRampMass(height,0.809,0.8595)-PlanetPhotosphereRampMass(height,0.8595,0.911),
        rise-PlanetPhotosphereRampMass(height,0.735,0.789),rise-PlanetPhotosphereRampMass(height,0.8145,1.0));
    return dot(PlanetPhotosphereWeights(convection),bands);
}

vec3 PlanetCloudFractal(vec3 position, float footprint)
{
    vec3 detail=vec3(0.0);
    float frequency=0.5, amplitude=0.5;
    for(uint octave=0u;octave<8u;++octave)
    {
        // The texture channels contain 4/8, 8/16 and 16 cells per period.
        // Fade their bands independently between four and two pixels per cell.
        vec3 weight=1.0-smoothstep(vec3(0.25),vec3(0.5),
            footprint*frequency*vec3(8.0,16.0,16.0));
        if(weight.x==0.0) break;
        vec3 noise=textureLod(PlanetCloudShapeTexture,frequency*position,0.0).rgb;
        // Mean of the shared, half-float 64^3 shape texture. Removing the DC
        // term prevents adding/removing whole cloud layers as octaves fade.
        detail+=amplitude*weight*(noise-vec3(0.480369,0.479244,0.478779));
        position=position.yzx+vec3(0.173,0.317,0.593)/frequency;
        frequency*=2.0;
        amplitude*=0.5;
    }
    return detail;
}

float PlanetGiantCloudShape(PlanetData planet,PlanetCloudLayer layer,vec3 body,
    vec4 weather,float height,float footprintMeters,uint seed,float convection,float groupScale)
{
    // Cartesian body coordinates remain continuous at the poles and cube
    // boundaries. The weather column supplies the same top as the far view.
    vec3 axis=normalize(planet.SpinAxis.xyz);
    vec3 position=body*(planet.Shape.x/groupScale);
    vec3 shift=vec3(uvec3(seed,seed>>8u,seed>>16u)&uvec3(255u))/256.0;
    vec3 warp=textureLod(PlanetCloudShapeTexture,0.06*position+shift,0.0).rgb-0.5;
    vec3 shear=cross(axis,body)*(height*(1.0-convection));
    vec3 column=textureLod(PlanetCloudShapeTexture,
        0.25*position+shift+0.3*warp,0.0).rgb;
    vec3 lobes=textureLod(PlanetCloudShapeTexture,
        0.25*position+0.8*height*body+shift+0.3*warp+shear,0.0).rgb;
    float localAltitude=(weather.z+height*(weather.w-weather.z))*(layer.Shape.y-layer.Shape.x);
    vec3 detail=PlanetCloudFractal(position+2.0*localAltitude/groupScale*body+shift+0.4*warp,
        2.0*footprintMeters/groupScale);
    float core=1.65*mix(column.r,lobes.r,0.65*smoothstep(0.08,0.35,height));
    float tower=PlanetCloudConvectiveProfile(height,core+0.75*detail.r,lobes.r-0.5,
        convection,-0.22*detail.g);
    float deckTop=0.47+0.12*lobes.r+0.16*detail.r;
    float deck=smoothstep(0.0,0.04,height)*(1.0-smoothstep(deckTop-0.07,deckTop,height));
    float bulk=max(deck,tower);

    // Stretch the upper layer along the zonal direction without a longitude
    // chart or a polar tangent basis. Only its resolved thickness is sampled.
    float strands=1.0-smoothstep(0.02,0.12,footprintMeters/groupScale);
    float sheetMass=0.0, sheet=0.0;
    if(strands>0.0)
    {
        vec3 stretched=0.035*position+0.28*axis*dot(axis,position)+shift+0.2*warp;
        vec3 wisps=textureLod(PlanetCloudShapeTexture,stretched,0.0).rgb;
        float coverage=smoothstep(0.3,0.65,wisps.r+0.1*(1.0-convection)
            +0.3*detail.g);
        sheetMass=0.035*(1.0-0.7*convection)*coverage*strands;
        float center=0.79+0.14*wisps.g;
        float width=0.012+0.025*wisps.b;
        float coordinate=abs(height-center)/width;
        sheet=(1.0-smoothstep(0.0,1.0,coordinate))/width;
    }
    // The lower deck stays filled; the upper cloud field has actual gaps
    // and overhangs. The normalization is a morphology closure, not an exact
    // column integral after erosion. Its unresolved response needs calibration.
    float density=1.3*(1.0-sheetMass)*bulk+0.84*sheetMass*sheet;
    return density;
}

float PlanetGiantCloudDensity(PlanetData planet, PlanetCloudLayer layer, vec3 body,
    vec4 weather, float height, float footprintMeters, uint seed)
{
    float convection=smoothstep(0.15,0.85,weather.y);
    float meanProfile=PlanetPhotosphereDensity(height,convection);
    // Scale must be constant for the layer. Dividing a planet-sized position
    // by local weather thickness winds through hundreds of cells at a wall.
    float groupScale=max(0.6*(layer.Shape.y-layer.Shape.x),0.004*layer.Shape.w);
    float resolved=1.0-smoothstep(0.125,0.75,footprintMeters/groupScale);
    if(resolved==0.0) return meanProfile;

    return mix(meanProfile,PlanetGiantCloudShape(planet,layer,body,weather,height,
        footprintMeters,seed,convection,groupScale),resolved);
}

// Shared cellular scalar and UV gradient, generated once independently
// of light/weather. The gradient maps the number-density edge to metres.
float PlanetLiquidMeanValue(uint index)
{
    return PlanetLiquidMeanValues[index];
}

float PlanetLiquidMeanHeight(uint convection,uint cover,float height)
{
    float z=clamp(64.0*height-0.5,0.0,63.0);
    uint first=min(uint(z),62u);
    uint base=(convection*8u+cover)*64u+first;
    return mix(PlanetLiquidMeanValue(base),PlanetLiquidMeanValue(base+1u),z-float(first));
}

float PlanetLiquidMeanProfile(float coverage,float convection,float height)
{
    // Measured profiles are shared immutable data, not a private shader array.
    vec2 c;
    uint band;
    if(convection<0.08) { band=0u; c=vec2(0.0,0.08); }
    else if(convection<0.16) { band=1u; c=vec2(0.08,0.16); }
    else if(convection<0.25) { band=2u; c=vec2(0.16,0.25); }
    else if(convection<0.35) { band=3u; c=vec2(0.25,0.35); }
    else if(convection<0.5) { band=4u; c=vec2(0.35,0.5); }
    else if(convection<0.65) { band=5u; c=vec2(0.5,0.65); }
    else if(convection<0.8) { band=6u; c=vec2(0.65,0.8); }
    else { band=7u; c=vec2(0.8,1.0); }
    float u=coverage<0.1 ? coverage*10.0 : 1.0+(coverage-0.1)/0.15;
    uint cover=min(uint(max(0.0,u)),6u);
    float a=mix(PlanetLiquidMeanHeight(band,cover,height),
        PlanetLiquidMeanHeight(band,cover+1u,height),u-float(cover));
    float b=mix(PlanetLiquidMeanHeight(band+1u,cover,height),
        PlanetLiquidMeanHeight(band+1u,cover+1u,height),u-float(cover));
    return mix(a,b,(convection-c.x)/(c.y-c.x));
}

vec4 PlanetLiquidBillow(vec3 point)
{
    return textureLod(PlanetCloudBillowTexture,point,0.0);
}

// Rotate the cloud shell off the texture axes. Bend the *column* once
// so its base, cap and rising parcels share the same horizontal motion.
// The fine erosion frame is independent of the parent lattice.
const mat3 PlanetPlumeFrame=mat3(
     0.4773102, 0.8563539,-0.1970608,
    -0.4183020, 0.4186426, 0.8060781,
     0.7727861,-0.3023184, 0.5580369);
const mat3 PlanetErosionFrame=mat3(
    -0.1726079, 0.7879925, 0.5909944,
    -0.7879925, 0.2495310,-0.5628518,
    -0.5909944,-0.5628518, 0.5778612);

// In cell units the varying part of the deformation has norm at most
// 0.56*0.713 + 0.57*0.295 < 0.57. Thus no folds. Two independent
// oblique phase gradients keep even long lattice shifts out of phase.
const mat3 PlanetCloudLargeBend=mat3(
     0.12898132, 0.44076337, 0.48739181,
    -0.32872046,-0.27441074, 0.46627049,
     0.39119775,-0.37590876, 0.23110616);
const mat3 PlanetCloudSlowBend=mat3(
     0.10033855,-0.19653945, 0.10606751,
     0.13031590, 0.14444487, 0.15476612,
    -0.13534749,-0.00662753, 0.22764475);

vec3 PlanetBendPlume(vec3 p,vec3 shift,out mat2x3 derivative)
{
    vec3 a=PlanetCloudLargeBend*p+6.2831853*shift;
    vec3 b=PlanetCloudSlowBend*p+6.2831853*shift.zxy;
    derivative=mat2x3(0.56*cos(a),0.57*cos(b));
    return p+0.56*sin(a)+0.57*sin(b);
}

vec3 PlanetBendGradient(vec3 g,mat2x3 derivative)
{
    return transpose(PlanetCloudLargeBend)*(g*derivative[0])
        +transpose(PlanetCloudSlowBend)*(g*derivative[1]);
}

// Pull back the variation of the bend, which depends on direction but
// not height. A radial displacement moves through the same column.
vec3 PlanetPlumeGradient(vec3 g,mat2x3 derivative,vec3 up,float ratio)
{
    vec3 bend=PlanetBendGradient(g,derivative);
    return transpose(PlanetPlumeFrame)*(g+ratio*(bend-up*dot(up,bend)));
}

bool PlanetLiquidDetailSaturated(vec4 partial,vec4 base,float scale,
    float transition,float footprint,float remainder,float remaining)
{
    // Each central difference has magnitude <= L = .7*4+.3*8. For a
    // pair, cross the (+i,-j) and (+j,-i) endpoints (choosing signs):
    // |di|+|dj| <= sqrt(2)*L. Thus the vector norm is <= sqrt(1.5)*L.
    // Allow 6.5 including half-float differencing and group rounding.
    // The current and omitted detail gradients are in texture space.
    // The bend's operator norm is at most 1.57. Rotations preserve length.
    float field=base.x+1.25*partial.x;
    float gradient=length(base.yzw)+1.25*1.57*(length(partial.yzw)+1.625*remaining)/scale;
    // The finite positive series is twice (current amplitude minus the
    // amplitude of the first omitted band). The last fade is bounded by one.
    float tail=2.5*remainder;
    return field+0.520*tail+gradient*footprint<0.0
        || field-0.481*tail-gradient*(transition+footprint)>0.0;
}

vec4 PlanetLiquidBillowFractal(vec3 position,float footprint,vec4 base,
    float scale,float transition,uint octaves,float fade,vec4 first,bool prefetched)
{
    vec4 result=vec4(0.0);
    float amplitude=0.5;
    vec3 q=0.5*position;
    const vec3 shift=vec3(0.173,0.317,0.593);
    uint octave=0u;
    // Each fade covers exactly one octave. Only the last individual
    // weight can be fractional. The grouped transition is the same
    // fade as the individual band immediately following that group.
    float omitted=uintBitsToFloat((126u-octaves)<<23u)*(1.0+fade);
    // Complete groups are sampled once. The partially resolved terminal
    // bands retain their individual weights; no high frequency is restored.
    for(uint group=0u;group<2u;++group)
    {
        uint left=octaves-octave;
        if(left<4u) break;
        float cachedWeight=left==4u ? 1.0-fade : 1.0;
        if(cachedWeight==0.0) break;
        // A rejected group enters the individual bands at this same octave.
        // Test the gradient bound only once, and only for a contributing band.
        if(PlanetLiquidDetailSaturated(result,base,scale,transition,
            footprint*scale,amplitude-omitted,float(left)-fade)) return result;
        vec4 field=group==0u && prefetched ? first : textureLod(PlanetCloudBillowOctaveTexture,q,0.0);
        if(cachedWeight<1.0)
        {
            vec3 coordinate=q;
            vec4 direct=vec4(0.0);
            float gain=1.0;
            for(uint band=0u;band<3u;++band)
            {
                vec4 part=PlanetLiquidBillow(coordinate);
                vec3 gradient=part.yzw;
                if(band==1u) gradient=gradient.zxy;
                if(band==2u) gradient=gradient.yzx;
                direct.x+=gain*(part.x-0.480369);
                direct.yzw+=gradient;
                coordinate=fract(2.0*coordinate.yzx+2.0*shift);
                gain*=0.5;
            }
            // Fade the reconstruction error before individual bands fade;
            // switching representation must not create a moving contour.
            field=mix(direct,field,cachedWeight);
        }
        result.x+=amplitude*field.x;
        result.yzw+=0.25*field.yzw;
        q=fract(8.0*q+8.0*shift.zxy+4.0*shift.yzx+2.0*shift);
        amplitude*=0.125;
        octave+=3u;
    }
    // At cache rejection the fourth individual band already has zero
    // weight. Each cache group has three bands and restores axis order.
    for(uint band=0u;octave<octaves;++band,++octave)
    {
        uint left=octaves-octave;
        float weight=left==1u ? 1.0-fade : 1.0;
        if(weight==0.0) break;
        if(PlanetLiquidDetailSaturated(result,base,scale,transition,
            footprint*scale,amplitude-omitted,float(left)-fade)) return result;
        vec4 field=PlanetLiquidBillow(q);
        vec3 gradient=field.yzw;
        if(band==1u) gradient=gradient.zxy;
        if(band==2u) gradient=gradient.yzx;
        result.x+=amplitude*weight*(field.x-0.480369);
        result.yzw+=(0.25*weight)*gradient;
        q=fract(2.0*q.yzx+2.0*shift);
        amplitude*=0.5;
    }
    return result;
}

vec4 PlanetLiquidModelField(PlanetData planet,PlanetCloudLayer layer,vec3 body,
    vec4 weather,float height,float footprintMeters,uint seed,bool shadeBoundary)
{
    float thickness=layer.Shape.y-layer.Shape.x;
    float span=(weather.w-weather.z)*thickness;
    float scale=max(0.65*thickness,0.002*layer.Shape.w);
    float convection=weather.y;
    float blend=smoothstep(0.03,0.18,height);
    float blendX=clamp((height-0.03)/0.15,0.0,1.0);
    float blendSlope=6.0*blendX*(1.0-blendX)/(0.15*span);
    float stable=1.0-smoothstep(0.08,0.30,convection);
    float storm=smoothstep(0.68,0.94,convection);
    float threshold=mix(0.70,0.25,weather.x);
    float top=mix(0.36,0.86,smoothstep(0.15,0.80,convection));
    // Continue the potential tangentially beyond the closed convective lobes.
    // A pole at h=1 makes F/|grad F| tend to zero outside the cloud, creating
    // a second, spurious shell through the finite number-density transition.
    float capHeight=min(height,0.95);
    float denominator=1.0-capHeight*capHeight;
    float capSlope=0.24*capHeight/(top*top*denominator*denominator);
    float cap=0.12*capHeight*capHeight/(top*top*denominator)
        +(height-capHeight)*capSlope;
    // Change of h²/(1-h²) over the inner half of the footprint.
    // Its tangent at the cap would converge to a false surface outside
    // the plume. Retain the point value and its existing continuation.
    float halfSpan=0.5*footprintMeters/span;
    float inside=clamp(height-halfSpan,0.0,capHeight);
    capSlope=0.12*(capHeight+inside)/(top*top*denominator*(1.0-inside*inside)*span);
    float sheetBias=0.45*(weather.x-0.45)-0.30*0.48-0.8*max(0.0,height-0.20);
    float anvilBias=0.0,domeBias=0.0,domeSlope=0.0;
    if(storm>0.0)
    {
        anvilBias=-threshold+0.05-5.0*abs(height-0.70);
        float summit=capHeight-0.72;
        domeSlope=7.0*(summit*denominator+capHeight*summit*summit)
            /(denominator*denominator);
        domeBias=-threshold-0.10-3.5*summit*summit/denominator
            -(height-capHeight)*domeSlope;
    }
    float footprint=footprintMeters/scale;
    uint octaves=uint(clamp(124-int(floatBitsToUint(footprint)>>23u),0,8));
    float fade=smoothstep(0.25,0.5,footprint*uintBitsToFloat((128u+octaves)<<23u));
    // Column and volume are convex interpolations of values in [0,1].
    // Bound the vertical terms separately, including the anvil switch.
    // F + footprint*|grad F| < 0 implies zero filtered density.
    float upper=mix(1.0-(threshold+cap),0.30+sheetBias,stable);
    float slopeBound=mix(blendSlope+capSlope,0.8/span,stable);
    if(storm>0.0)
    {
        upper=max(upper,(1.0+max(anvilBias,domeBias))*storm-(1.0-storm));
        slopeBound=max(slopeBound,max(5.0,abs(domeSlope))/span*storm);
    }
    float weight=1.0-uintBitsToFloat((127u-octaves)<<23u)*(1.0+fade);
    float margin=footprintMeters*slopeBound+footprint*(1.57*1.625)
        *(1.0+1.25*(float(octaves)-fade))+0.0001;
    bool resolved=PlanetHasWaterCloudPair && planet.Shape.w>0.0 && footprint<=0.0078125;
    if(resolved && upper+0.651*weight+margin<0.0) return vec4(0.0);

    vec3 shift=vec3(uvec3(seed,seed>>8u,seed>>16u)&uvec3(255u))/256.0;
    vec3 up=PlanetPlumeFrame*body;
    mat2x3 derivative;
    vec3 projected=PlanetBendPlume(up*(planet.Shape.x/scale),shift,derivative);
    float altitude=(weather.z+height*(weather.w-weather.z))*thickness;
    float ratio=planet.Shape.x/(planet.Shape.x+altitude);
    vec3 position=projected+up*(altitude/scale);
    vec3 erosion=PlanetErosionFrame*position+shift;
    vec4 first=vec4(0.0);
    if(resolved)
    {
        // The first grouped texture has unit weight throughout this range.
        first=textureLod(PlanetCloudBillowOctaveTexture,0.5*erosion,0.0);
        margin+=0.625*first.x+0.651*(weight-0.875);
        if(upper+margin<0.0) return vec4(0.0);
    }
    vec4 column=vec4(0.0);
    if(height<0.18 || convection<0.30 || convection>0.68)
        column=PlanetLiquidBillow(0.25*projected+shift);
    vec4 shape=PlanetLiquidBillow(0.25*position+shift);
    float volume=mix(column.x,shape.x,blend);
    float slope=(shape.x-column.x)*blendSlope;
    float sheet=0.20*column.x+0.10*shape.x;
    sheet+=sheetBias;
    float potential=mix(volume-(threshold+cap),sheet,stable);
    float ramp=halfSpan>0.0 ? clamp((height-0.20)/halfSpan,0.0,1.0) : float(height>0.20);
    slope=mix(slope-capSlope,-(0.8/span)*ramp,stable);
    vec2 weights=mix(vec2(1.0-blend,blend),vec2(0.20,0.10),stable);
    if(storm>0.0)
    {
        float anvil=column.x+anvilBias;
        float dome=column.x+domeBias;
        float peak=max(anvil,dome)*storm-(1.0-storm);
        if(peak>potential)
        {
            potential=peak;
            slope=-(anvil>dome ? 5.0*sign(height-0.70) : domeSlope)/span*storm;
            weights=vec2(storm,0.0);
        }
    }
    if(resolved && potential+margin<0.0) return vec4(0.0);
    // The bend is a linear map on gradients shared by column and
    // volume. The direct column contribution also lies in the tangent
    // plane, whereas the direct volume contribution is three-dimensional.
    vec3 gc=weights.x*column.yzw;
    vec3 gv=weights.y*shape.yzw;
    vec3 bent=gc+PlanetBendGradient(gc+gv,derivative);
    vec3 gradient=gv+ratio*(bent-up*dot(up,bent));
    vec4 core=vec4(potential,(0.25/scale)*(transpose(PlanetPlumeFrame)*gradient)+slope*body);
    // A saturated cell can still contribute a normal to the two-stream
    // lighting of its boundary. Stop only past that support, or where the
    // physical base is already the nearest face. Shadow rays need density only.
    if(footprint>=0.125) return core;
    float support=layer.Dynamics.y;
    if(shadeBoundary) support=max(support,min(height*span,0.25*scale)-footprintMeters);
    vec4 detail=PlanetLiquidBillowFractal(erosion,footprint,core,scale,support,octaves,fade,first,resolved);
    vec3 high=transpose(PlanetErosionFrame)*detail.yzw;
    detail.yzw=PlanetPlumeGradient(high,derivative,up,ratio)/scale;
    core+=1.25*detail;
    return core;
}

float PlanetCloudNumberFraction(float distance,float transition,float footprint)
{
    if(transition>0.0) return PlanetCloudFilteredStep(distance/transition,footprint/transition);
    return footprint>0.0 ? clamp(0.5+0.5*distance/footprint,0.0,1.0) : float(distance>0.0);
}

float PlanetLiquidCloudDensity(PlanetData planet,PlanetCloudLayer layer,vec3 body,
    vec4 weather,float height,float footprintMeters,uint seed,float columnScale,bool shadeBoundary,out vec2 boundary)
{
    boundary=vec2(0.0);
    float thickness=layer.Shape.y-layer.Shape.x;
    float span=(weather.w-weather.z)*thickness;
    float scale=max(0.65*thickness,0.002*layer.Shape.w);
    float resolved=1.0-smoothstep(0.15,0.8,footprintMeters/scale);
    float mean=resolved<1.0 ? columnScale*PlanetLiquidMeanProfile(weather.x,weather.y,height) : 0.0;
    if(resolved==0.0) return 2.0*mean/(weather.w-weather.z);
    vec4 core=PlanetLiquidModelField(planet,layer,body,weather,height,footprintMeters,seed,shadeBoundary);
    float gradient=length(core.yzw);
    if(gradient>0.0)
    {
        // The isovalue increases towards the interior. Its negative gradient
        // points out of the lobe. Condensation also clips it at the physical base.
        float depth=core.x/gradient;
        float base=height*span;
        boundary=depth<base ? vec2(depth,-dot(core.yzw,body)/gradient) : vec2(base,-1.0);
    }
    // Physical transition length and numerical footprint remain independent.
    float edgeMeters=layer.Dynamics.y;
    // View footprints are transverse. Project the shorter radial extent
    // onto the actual lobe normal, including the independently clipped base.
    float density=float(core.x>0.0);
    if(gradient>0.0)
    {
        float cosine=dot(core.yzw,body)/gradient;
        float width=footprintMeters*sqrt(1.0-0.75*cosine*cosine);
        density=PlanetCloudNumberFraction(core.x/gradient,edgeMeters,width);
    }
    density*=PlanetCloudNumberFraction(height*span,edgeMeters,0.5*footprintMeters);
    density*=min(1.0,weather.x*10.0);
    // Interpolate in extinction length. Blending raw extinction lets
    // even a tiny contribution of a resolved opaque core fill a whole cell.
    float detail=resolved<1.0 ? (resolved*columnScale)/(1.0-resolved+resolved*columnScale) : 1.0;
    return 2.0*mix(mean,density,detail)/(weather.w-weather.z);
}


vec2 PlanetIceCoverageThreshold(float coverage)
{
    float x=2.0*coverage-1.0;
    vec2 value=vec2(-0.31769576,-0.26277090);
    value=value*x+vec2(-0.06378247,-0.03323086);
    value=value*x+vec2(0.31493110,0.24366847);
    value=value*x+vec2(0.05615288,0.02835613);
    value=value*x+vec2(-0.13000113,-0.12743342);
    value=value*x+vec2(0.00436109,0.00296809);
    value=value*x+vec2(-0.16480560,-0.16150966);
    value=value*x+vec2(0.47550217,0.47707150);
    value=mix(vec2(1.25),value,smoothstep(0.0,0.02,coverage));
    return mix(value,vec2(-0.25),smoothstep(0.98,1.0,coverage));
}

// Measured column distribution of the three-dimensional cloudlets.
// Average its normalized quartic profile over the vertical sample footprint.
float PlanetCellularIceMean(float height,float width)
{
    const float center=0.4982025793,halfWidth=0.1578159297;
    // The enclosing cloud interval clips integration to [0,1]. Keep the
    // filtered support inside it so unresolved footprints cannot lose mass.
    width=min(width,min(center-halfWidth,1.0-center-halfWidth));
    float z=(height-center)/halfWidth;
    float w=width/halfWidth;
    if(abs(z)>=1.0+w) return 0.0;
    if(abs(z)+w<=1.0)
        return (15.0/(16.0*halfWidth))*(pow(1.0-z*z,2.0)
            +(w*w/3.0)*(-2.0+6.0*z*z)+pow(w,4.0)/5.0);
    // Symmetry keeps the primitive close to zero at either profile edge.
    float a=clamp(1.0-abs(z)+w,0.0,2.0);
    float b=clamp(1.0-abs(z)-w,0.0,2.0);
    float upper=a*a*a*(4.0/3.0+a*(-1.0+0.2*a));
    float lower=b*b*b*(4.0/3.0+b*(-1.0+0.2*b));
    return (15.0/16.0)*(upper-lower)/(2.0*width);
}

// At the last contributing octave n, r = 2^-n and t = 8*w/r - 1
// runs from 0 to 1. The omitted geometric tail r*(1+smoothstep(t))
// is at least 7*w. This also holds below the eight-octave cutoff.
float PlanetIceDetailWeightBound(float w)
{
    return max(0.0,1.0-7.0*w);
}

float PlanetCellularIceDensity(PlanetData planet, PlanetCloudLayer layer, vec3 body,
    vec4 weather, float height, float footprintMeters, uint seed)
{
    float thickness=layer.Shape.y-layer.Shape.x;
    float scale=max(0.15*thickness,0.0001*layer.Shape.w);
    float resolved=1.0-smoothstep(0.15,0.8,footprintMeters/scale);
    float width=footprintMeters/(thickness
        *(layer.State.w==3u ? weather.w-weather.z : 1.0));
    float mean=resolved<1.0 ? weather.x*PlanetCellularIceMean(height,width) : 0.0;
    float filteredMean=0.022*(1.0-resolved)*mean;
    // The visible crystal lobe has compact vertical support. The separately
    // filtered sub-pixel profile may extend across this boundary.
    if(resolved==0.0 || height<=0.22 || height>=0.78) return filteredMean;
    vec3 p=body*(planet.Shape.x/scale);
    vec3 shift=vec3(uvec3(seed,seed>>8u,seed>>16u)&uvec3(255u))/256.0;
    vec3 warp=textureLod(PlanetCloudShapeTexture,0.08*p+shift,0.0).rgb-0.5;
    vec3 local=p+(height*thickness/scale)*body;
    float base=textureLod(PlanetCloudShapeTexture,0.4*local+shift+0.45*warp,0.0).a;
    float center=0.50+0.10*warp.b;
    float z=(height-center)/0.20;
    float threshold=mix(0.68,0.28,max(weather.x,0.1));
    float group=textureLod(PlanetCloudShapeTexture,0.08*p+shift+0.45*warp,0.0).a;
    // Green starts one octave above red. Neither blurred edge can
    // reopen if the remaining weighted detail cannot reach its threshold.
    float pitch=footprintMeters/scale;
    if(base+0.469*PlanetIceDetailWeightBound(pitch)<0.399999+0.7*z*z
        || group+0.131*PlanetIceDetailWeightBound(2.0*pitch)<=threshold-0.06)
        return filteredMean;
    vec3 detail=PlanetCloudFractal(local+shift+0.45*warp,pitch);
    float mask=smoothstep(threshold-0.06,threshold+0.06,group+0.25*detail.g);
    float core=max(0.0,base+0.9*detail.r-0.40-0.7*z*z);
    float envelope=smoothstep(0.22,0.30,height)*(1.0-smoothstep(0.70,0.78,height));
    const float massScale[7]=float[7](0.6453571231,0.3771823274,0.3104469402,0.2795418361,0.2547595378,0.2361997462,0.2184066156);
    float coordinate=clamp((weather.x-0.1)/0.15,0.0,6.0);
    uint node=min(uint(coordinate),5u);
    float normalization=mix(massScale[node],massScale[node+1u],coordinate-float(node));
    float density=40.0*core*core*mask*envelope*min(1.0,10.0*weather.x)/normalization;
    return 0.022*mix(mean,density,resolved);
}

// Unit-mass beta(3,2) trail, analytically averaged over the finite footprint.
float PlanetIceTrail(float z,float width)
{
    if(z+width<=0.0 || z-width>=1.0) return 0.0;
    if(z>=width && z+width<=1.0)
        return 12.0*(z*z*(1.0-z)+(width*width/3.0)*(1.0-3.0*z));
    float lo=clamp(z-width,0.0,1.0),hi=clamp(z+width,0.0,1.0);
    if(z>0.5)
    {
        float a=1.0-lo,b=1.0-hi;
        return (a*a*(6.0+a*(-8.0+3.0*a))-b*b*(6.0+b*(-8.0+3.0*b)))/(2.0*width);
    }
    return (hi*hi*hi*(4.0-3.0*hi)-lo*lo*lo*(4.0-3.0*lo))/(2.0*width);
}


// Three consecutive octaves share one periodic RGB fetch. Per-band
// footprint weights preserve the original eight-level fade and amplitude.
float PlanetCirrusDetail(vec3 position,float footprint)
{
    vec3 q=fract(0.5*position);
    const vec3 shift=vec3(0.173,0.317,0.593);
    const vec3 blockShift=8.0*shift.zxy+4.0*shift.yzx+2.0*shift;
    float frequency=0.5,amplitude=0.5,value=0.0;
    for(uint block=0u;block<3u;++block)
    {
        vec3 weights=1.0-smoothstep(vec3(0.25),vec3(0.5),
            8.0*footprint*frequency*vec3(1.0,2.0,4.0));
        if(block==2u) weights.z=0.0;
        if(weights.x==0.0) break;
        vec3 octaves=textureLod(PlanetCloudOctaveTexture,q,0.0).rgb;
        value+=amplitude*dot(octaves,weights*vec3(1.0,0.5,0.25));
        q=fract(8.0*q+blockShift);
        frequency*=8.0;
        amplitude*=0.125;
    }
    return value;
}

// The density threshold and square change its mean as noise bands fade.
// These shared filter moments preserve the column statistics of the resolved
// cloud; they are shape calibration, independent of current stars and camera.
// The density threshold and square change its mean as noise bands fade.
// These shared filter moments preserve the column statistics of the resolved
// cloud; they are shape calibration, independent of current stars and camera.
vec2 PlanetCirrusFilterResponse(float coverage,float footprint)
{
    const vec4 nodes[8]=vec4[8](
        vec4(0.0,0.9290941381,0.0,0.0),
        vec4(0.01333333333,0.9212833596,0.0,0.0),
        vec4(0.02,0.9113942181,0.0,0.0),
        vec4(0.02666666667,0.8988912216,0.0,0.0),
        vec4(0.03333333333,0.882247194,0.0,0.0),
        vec4(0.06666666667,0.7478463575,0.0,0.0),
        vec4(0.1,0.6902707172,0.0,0.0),
        vec4(0.1333333333,0.6879093613,0.0,0.0));
    const vec4 lower[8]=vec4[8](
        vec4(0.5327977738,-0.2450933634,-0.006279169012,-0.1543674423),
        vec4(0.5314839984,-0.244425805,-0.005310281769,-0.1557657496),
        vec4(0.5301657343,-0.2443010118,-0.006061567672,-0.1532937972),
        vec4(0.5287546435,-0.2441724363,-0.005923526307,-0.1529328688),
        vec4(0.5275193741,-0.2438866126,-0.007497624705,-0.1521752205),
        vec4(0.5127437464,-0.2424103762,-0.004457354781,-0.1442019742),
        vec4(0.5059813496,-0.2429141259,-0.001408946397,-0.1427881697),
        vec4(0.5058339758,-0.243177586,-0.001953188353,-0.1413100568));
    const vec4 upper[8]=vec4[8](
        vec4(-0.05809747028,0.20868954,0.06067469842,-0.266330634),
        vec4(-0.0621196523,0.2105158972,0.06404280768,-0.2672860431),
        vec4(-0.05958969951,0.204653174,0.06219858718,-0.2640943065),
        vec4(-0.0589086158,0.2050349612,0.06122859199,-0.2652513733),
        vec4(-0.05371737781,0.2021588651,0.0564245855,-0.2632555097),
        vec4(-0.06589073783,0.1799190441,0.06567695042,-0.2469056076),
        vec4(-0.07989630566,0.1788980905,0.07857324559,-0.245178697),
        vec4(-0.07946742428,0.1751059929,0.07875691816,-0.24232015));
    // These six fixed comparisons replace three dependent table loads.
    uint first=uint(footprint>=nodes[1].x)+uint(footprint>=nodes[2].x)
        +uint(footprint>=nodes[3].x)+uint(footprint>=nodes[4].x)
        +uint(footprint>=nodes[5].x)+uint(footprint>=nodes[6].x);
    uint last=first+1u;
    float weight=clamp((footprint-nodes[first].x)/(nodes[last].x-nodes[first].x),0.0,1.0);
    vec4 a=mix(lower[first],lower[last],weight);
    vec4 b=mix(upper[first],upper[last],weight);
    float x=2.0*coverage-1.0;
    float threshold=((((((b.w*x+b.z)*x+b.y)*x+b.x)*x+a.w)*x+a.z)*x+a.y)*x+a.x;
    threshold=mix(1.25,threshold,smoothstep(0.0,0.02,coverage));
    threshold=mix(threshold,-0.25,smoothstep(0.98,1.0,coverage));
    return vec2(threshold,mix(nodes[first].y,nodes[last].y,weight));
}

float PlanetCirrusMeanProfile(float height,float width)
{
    float headWidth=min(width,0.1534090964);
    float head=(PlanetCloudFilteredStep((height-0.7592972671)/0.04364681824,headWidth/0.04364681824)
        -PlanetCloudFilteredStep((height-0.8029440853)/0.04364681824,headWidth/0.04364681824))/0.04364681824;
    float tailWidth=min(width,0.1962470518);
    float tail=PlanetIceTrail((height-0.6032869147)/0.2004660335,tailWidth/0.2004660335)/0.2004660335;
    return 0.02989530401*head+0.970104696*tail;
}

float PlanetCirrusField(PlanetData planet,PlanetCloudLayer layer,vec3 body,
    vec4 weather,float height,float footprintMeters,uint seed)
{
    float thickness=layer.Shape.y-layer.Shape.x;
    float scale=max(0.15*thickness,0.0001*layer.Shape.w);
    float footprint=footprintMeters/scale;
    float resolved=1.0-smoothstep(0.15,0.8,footprint);
    float verticalWidth=footprintMeters/(thickness
        *(layer.State.w==3u ? weather.w-weather.z : 1.0));
    float mean=resolved<1.0 ? weather.x*PlanetCirrusMeanProfile(height,verticalWidth) : 0.0;
    if(resolved==0.0) return 0.022*mean;

    // Regional R is in [-.481,.520]. Head support in localHeight is
    // [.62,.98]. The longest trail is .20*(1+.5*.520), jittered by
    // .035*.502 and filtered by no more than .10 in height.
    float tailHalfWidth=min(verticalWidth,0.10);
    float tailLo=0.80-0.20*(1.0+0.5*0.520)-0.035*0.502-tailHalfWidth;
    float tailHi=0.80+0.035*0.502+tailHalfWidth;
    if(height<min(0.62,tailLo)-0.04*0.481 || height>max(0.98,tailHi)+0.04*0.520)
        return 0.022*(1.0-resolved)*mean;
    vec3 axis=normalize(planet.SpinAxis.xyz);

    vec3 p=body*(planet.Shape.x/scale);
    vec3 shift=vec3(uvec3(seed,seed>>8u,seed>>16u)&uvec3(255u))/256.0;
    // One continuous regional field varies whole groups, not individual
    // march samples. The common drift remains dominant within each group.
    vec3 regional=textureLod(PlanetCloudShapeTexture,0.003*p+shift+vec3(0.19,0.53,0.71),0.0).rgb
        -vec3(0.480369,0.479244,0.478779);
    vec3 flow=cross(axis,body)+0.55*regional.g*(axis-body*dot(axis,body));
    float localHeight=height-0.04*regional.r;
    float trailDepth=0.20*(1.0+0.5*regional.r);
    float shear=100.0*(1.0+0.8*regional.b);
    // The bounded octave series also bounds the cloudlet's vertical support.
    // Reject empty heights before reading transported and fine shape fields.
    const float maximumDetail=(255.0/256.0)*(1.0-0.498255047);
    const float maximumCloudlet=1.0+1.75*maximumDetail;
    float headExtent=0.2*scale/thickness*sqrt((maximumCloudlet-0.52)/0.24);
    float heightExcursion=0.035*maximumDetail;
    float tailWidth=min(verticalWidth,0.10);
    bool outsideTail=localHeight+heightExcursion+tailWidth<=0.80-trailDepth
        || localHeight-heightExcursion-tailWidth>=0.80;
    if(outsideTail && abs(localHeight-0.80)>=headExtent+heightExcursion)
        return 0.022*(1.0-resolved)*mean;
    float fall=max(0.0,0.80-localHeight);
    vec3 source=p-shear*fall*fall*flow;
    vec3 warp=textureLod(PlanetCloudShapeTexture,0.10*source+shift,0.0).rgb-0.5;
    float group=textureLod(PlanetCloudShapeTexture,0.10*source+shift+0.4*warp,0.0).a;
    vec2 response=PlanetCirrusFilterResponse(weather.x,footprint);
    float groupThreshold=response.x;
    // The same advected detail perturbs the group edge, cloudlet height,
    // and internal density. Independent overlaid fibre fields create a weave.
    // Each octave doubles frequency and halves amplitude; unresolved bands fade.
    float localAltitude=(weather.z+height*(weather.w-weather.z))*thickness;
    vec3 detailPosition=0.35*source+0.65*axis*dot(axis,source)
        +(localAltitude/scale)*body+shift;
    float detailFootprint=footprint*(1.0+2.0*shear*fall*scale/thickness
        *length(0.35*flow+0.65*axis*dot(axis,flow)));
    // Every octave's stored alpha residual is below .503. Reject
    // groups before addressing the transported 128^3 detail field.
    if(group+0.151*PlanetIceDetailWeightBound(detailFootprint)<=groupThreshold-0.06)
        return 0.022*(1.0-resolved)*mean;
    float fineDetail=PlanetCirrusDetail(detailPosition,detailFootprint);
    group+=0.30*fineDetail;
    float groupMask=smoothstep(groupThreshold-0.06,groupThreshold+0.06,group);
    if(groupMask==0.0) return 0.022*(1.0-resolved)*mean;
    float threshold=0.52;
    float transportWidth=footprint*(1.0+2.0*shear*fall*scale/thickness);
    float filteredWidth=max(transportWidth,0.025*fall);
    vec4 sourceNoise=textureLod(PlanetCloudShapeTexture,0.4*source+shift+0.7*warp,0.0);
    // The tail requires threshold-.08, the head requires threshold
    // plus its nonnegative height penalty. The mean is unaffected.
    float upper=sourceNoise.a+0.328*PlanetIceDetailWeightBound(filteredWidth)+1.10*fineDetail;
    if(upper<threshold-0.08001) return 0.022*(1.0-resolved)*mean;
    float turbulentHeight=localHeight-0.035*fineDetail;
    float localTail=PlanetIceTrail((turbulentHeight-0.80+trailDepth)/trailDepth,
        tailWidth/trailDepth)/trailDepth;
    float cloudlet=sourceNoise.a+0.65*PlanetCirrusDetail(source+shift+0.7*warp,filteredWidth)
        +1.10*fineDetail;
    float headHeight=(turbulentHeight-0.80)/(0.2*scale/thickness);
    float head=max(0.0,cloudlet-threshold-0.24*headHeight*headHeight);
    head=12.0*head*head*groupMask;
    head*=smoothstep(0.62,0.68,localHeight)*(1.0-smoothstep(0.92,0.98,localHeight));

    // Positive, stretched density patches form fibres. An absolute distance
    // to a noise isovalue instead produces closed tubular ribbons.
    if(localTail==0.0) return 0.022*mix(mean,2.5*head/response.y,resolved);
    float fiber=1.28*max(0.0,1.0+4.5*fineDetail);
    float sourceMask=groupMask*smoothstep(threshold-0.08,threshold+0.20,cloudlet);
    float density=2.5*head+1.5*sourceMask*fiber*localTail;
    return 0.022*mix(mean,density/response.y,resolved);
}

float PlanetIceCloudDensity(PlanetData planet,PlanetCloudLayer layer,vec3 body,
    vec4 weather,float height,float footprintMeters,uint seed)
{
    float cellular=smoothstep(0.25,0.60,weather.y);
    float cirrus=cellular<1.0 ? PlanetCirrusField(planet,layer,body,weather,height,footprintMeters,seed) : 0.0;
    float cells=cellular>0.0 ? PlanetCellularIceDensity(planet,layer,body,weather,height,footprintMeters,seed) : 0.0;
    return mix(cirrus,cells,cellular);
}

float PlanetSolidCoverageThreshold(float coverage,float convection)
{
    float x=2.0*coverage-1.0;
    vec3 value=vec3(-0.27548638,-0.19545426,-0.26495434);
    value=value*x+vec3(-0.03355016,-0.00176961,-0.03552598);
    value=value*x+vec3(0.26591933,0.18054479,0.25240591);
    value=value*x+vec3(0.02398060,0.00216443,0.03564278);
    value=value*x+vec3(-0.13319618,-0.08959785,-0.13163622);
    value=value*x+vec3(0.00594068,-0.00014588,-0.00198873);
    value=value*x+vec3(-0.15625934,-0.11397411,-0.16121325);
    value=value*x+vec3(0.47746936,0.47979001,0.47932813);
    float c=convection;
    float threshold=dot(value,vec3(2.0*(c-0.5)*(c-1.0),4.0*c*(1.0-c),2.0*c*(c-0.5)));
    threshold=mix(1.25,threshold,smoothstep(0.0,0.02,coverage));
    return mix(threshold,-0.25,smoothstep(0.98,1.0,coverage));
}

// Mean of the normalized beta(3,3) vertical profile on a finite cell.
// Expand about its midpoint so a thin interval never subtracts two CDFs.
float PlanetSolidProfileAverage(float height,float halfSpan)
{
    float middle=height, radius=halfSpan, fraction=1.0;
    if (height-halfSpan<0.0 || height+halfSpan>1.0)
    {
        float lo=max(0.0,height-halfSpan), hi=min(1.0,height+halfSpan);
        if (hi<=lo) return 0.0;
        radius=0.5*(hi-lo);
        middle=lo+radius;
        fraction=radius/halfSpan;
    }
    float p=middle*(1.0-middle), d=1.0-2.0*middle;
    float variance=radius*radius;
    return 30.0*fraction*(p*p+variance*((d*d-2.0*p)/3.0+0.2*variance));
}

float PlanetSolidCloudShape(PlanetData planet,PlanetCloudLayer layer,vec3 body,vec4 weather,
    float height,float footprintMeters,uint seed,float scale)
{
    vec3 axis=normalize(planet.SpinAxis.xyz);
    vec3 p=body*(planet.Shape.x/scale);
    vec3 shift=vec3(uvec3(seed,seed>>8u,seed>>16u)&uvec3(255u))/256.0;
    vec3 warp=textureLod(PlanetCloudShapeTexture,0.04*p+shift,0.0).rgb-0.5;
    // Long zonal sheets and short cross-jet scales, continuous at both poles.
    // Methane in a hydrogen envelope favours stratified companion cloud;
    // ammonia decks retain more cellular overturning. These are morphology priors.
    float overturn=weather.y;
    vec3 stretched=0.08*p+0.42*axis*dot(axis,p)+0.5*warp+shift;
    vec3 sheet=textureLod(PlanetCloudShapeTexture,stretched,0.0).rgb;
    float altitude=(weather.z+height*(weather.w-weather.z))*(layer.Shape.y-layer.Shape.x);
    vec3 local=p+(altitude/scale)*body+shift+0.5*warp;
    vec3 detail=PlanetCloudFractal(local,footprintMeters/scale);
    vec3 cells=textureLod(PlanetCloudShapeTexture,0.3*local,0.0).rgb;
    float coverage=mix(sheet.r,cells.r,overturn)+0.25*detail.r;
    float threshold=PlanetSolidCoverageThreshold(weather.x,overturn);
    float occupied=weather.x<=0.0 ? 0.0 : weather.x>=1.0 ? 1.0
        : smoothstep(threshold-0.03,threshold+0.03,coverage);
    float displacement=0.18*(sheet.g-0.5)+0.20*overturn*(cells.g-0.5)+0.18*detail.g;
    // Smooth deformation vanishes at both envelope endpoints. Independent
    // crystal decks remain separate; no spherical common cloud-top clipping.
    float h=clamp(height+4.0*height*(1.0-height)*displacement,0.0,1.0);
    float density=30.0*h*h*(1.0-h)*(1.0-h)*occupied;
    return density;
}

// An unresolved crystal layer consists of clear and occupied subcolumns.
// Match its *normal* mean transmission, (1-f)+f exp(-tau).  Using f*tau
// would make even a sparse layer of opaque methane look completely solid.
// The resolved plume continues to use geometric coverage directly.
float PlanetCrystalColumnFraction(PlanetCloudLayer layer,float occupied)
{
    if(occupied<=0.0 || occupied>=1.0) return occupied;
    float tau=layer.Extinction.x*(layer.Shape.y-layer.Shape.x);
    if(tau<0.015625)
    {
        float clear=1.0-occupied;
        return occupied*(1.0-tau*clear*(0.5-tau*(1.0-2.0*occupied)/6.0));
    }
    float direct=exp(-tau);
    float blocked=occupied*(1.0-direct);
    if(blocked<0.03125)
        return blocked*(1.0+blocked*(0.5+blocked*(1.0/3.0+0.25*blocked)))/tau;
    return -log((1.0-occupied)+occupied*direct)/tau;
}

float PlanetSolidCloudDensity(PlanetData planet,PlanetCloudLayer layer,vec3 body,
    vec4 weather,float height,float footprintMeters,uint seed)
{
    // Terrestrial deposition ice is fibrous or a thin veil. Convective ice
    // connected to a liquid root keeps the separate shared-plume branch below.
    if(!PlanetIndependentGiant && planet.Shape.w>0.0 && layer.State.x==0u)
        return PlanetIceCloudDensity(planet,layer,body,weather,height,footprintMeters,seed)
            /(0.022*(weather.w-weather.z));
    float scale=max(0.65*(layer.Shape.y-layer.Shape.x),0.002*layer.Shape.w);
    float resolved=1.0-smoothstep(0.15,0.8,footprintMeters/scale);
    float profile=30.0*height*height*(1.0-height)*(1.0-height);
    float mass=PlanetMayHaveGiantClouds && planet.Shape.w==0.0
        ? PlanetCrystalColumnFraction(layer,weather.x) : weather.x;
    float mean=mass*profile;
    if(resolved==0.0) return mean/(weather.w-weather.z);
    return mix(mean,PlanetSolidCloudShape(planet,layer,body,weather,height,footprintMeters,seed,scale),
        resolved)/(weather.w-weather.z);
}

float PlanetIceCloudMean(vec4 weather,float height,float width)
{
    float cellular=smoothstep(0.25,0.60,weather.y);
    return 0.022*weather.x*mix(PlanetCirrusMeanProfile(height,width),
        PlanetCellularIceMean(height,width),cellular);
}

float PlanetSolidCloudMean(PlanetData planet,PlanetCloudLayer layer,vec4 weather,float height)
{
    if(!PlanetIndependentGiant && planet.Shape.w>0.0 && layer.State.x==0u)
        return PlanetIceCloudMean(weather,height,0.0)/(0.022*(weather.w-weather.z));
    float mass=PlanetMayHaveGiantClouds && planet.Shape.w==0.0
        ? PlanetCrystalColumnFraction(layer,weather.x) : weather.x;
    return mass*30.0*height*height*(1.0-height)*(1.0-height)/(weather.w-weather.z);
}

// The radial cuts fix both active phases and their parent plume for the whole chord.
// Store active parent bits in [0,4) and the one-based ice slot in three bits per parent.
uint PlanetCloudFamilies(uint index,uint activeLayers)
{
    uint families=0u;
    for(uint slot=0u;slot<4u;++slot)
    {
        PlanetCloudLayer cloud=PlanetClouds[4u*index+slot];
        if(!(cloud.Shape.z>0.0)) continue;
        uint parent=!PlanetIndependentGiant && cloud.State.w==2u ? cloud.State.y : slot;
        if(!PlanetIndependentGiant && cloud.State.w==2u)
            families=bitfieldInsert(families,slot+1u,int(4u+3u*parent),3);
        if((activeLayers&(1u<<slot))!=0u) families|=1u<<parent;
    }
    return families;
}

// The wind varies on the scale of a front. Neighbours along x are
// contiguous; adjacent y rows can reside on different atlas slices.
// Project the interpolated Cartesian velocity onto the local tangent.
vec3 PlanetCloudDrift(uint slot,ivec3 size,vec3 body)
{
    vec3 cube=PlanetCubeCoordinate(body);
    vec2 p=cube.xy*float(PlanetFiberSize-1u);
    uvec2 node=min(uvec2(p),uvec2(PlanetFiberSize-2u));
    vec2 f=p-vec2(node);
    uint columns=uint(size.x)/(3u*PlanetWeatherFaceSize);
    ivec3 lower=PlanetFiberAddress(slot,columns,uint(cube.z),node);
    ivec3 upper=PlanetFiberAddress(slot,columns,uint(cube.z),node+uvec2(0u,1u));
    vec3 center=vec3(f.x+0.5,0.5,0.5);
    vec3 a=textureLod(PlanetWeatherTexture,(vec3(lower)+center)/vec3(size),0.0).xyz;
    vec3 b=textureLod(PlanetWeatherTexture,(vec3(upper)+center)/vec3(size),0.0).xyz;
    vec3 drift=mix(a,b,f.y);
    return drift-body*dot(body,drift);
}

// Localized wave packets on a tetrahedral lattice. Frequency runs
// across the flow; a small independent tilt limits the strand length.
// The second harmonic fades out first as its period approaches a pixel.
float PlanetCloudFibers(vec3 p,vec3 across,float harmonic)
{
    vec3 cell=floor(p+dot(p,vec3(1.0/3.0)));
    vec3 f=p-cell+dot(cell,vec3(1.0/6.0));
    vec3 rank=step(f.yzx,f);
    vec3 first=min(rank,1.0-rank.zxy),second=max(rank,1.0-rank.zxy);
    float packet=0.0;
    for(int i=0;i<4;++i)
    {
        vec3 corner=i==0 ? vec3(0.0) : i==1 ? first : i==2 ? second : vec3(1.0);
        vec3 offset=f-corner+float(i)*(1.0/6.0);
        vec4 random=PlanetWeatherRandom(ivec3(cell+corner));
        float support=max(0.0,0.537-dot(offset,offset));
        float u=dot(offset,across+0.27*(random.xyz-0.5));
        float phase=6.2831853*random.x+u*(14.0+19.0*random.w);
        float wave=sin(phase);
        if(harmonic>0.0) wave+=0.55*harmonic*sin(2.71*phase+6.0*random.y);
        packet+=support*support*support*wave;
    }
    return 5.95*packet;
}

// Project the 3-D liquid potential onto the cloud deck. Each lobe
// contributes to both condensate and its derivative. The stored gradient
// is d(value)/d(texture coordinate), before projection to the tangent.
vec4 PlanetBankLobe(vec3 body,vec3 shift,float radius,float depth,float scale,float footprint)
{
    float visible=1.0-smoothstep(0.077,0.305,footprint/scale);
    if(visible<=0.0) return vec4(0.0);
    vec3 up=PlanetPlumeFrame*body;
    mat2x3 derivative;
    vec3 p=PlanetBendPlume(up*(radius/scale),shift,derivative);
    vec4 shape=PlanetLiquidBillow(0.25*p+shift);
    vec3 g=transpose(PlanetPlumeFrame)*(shape.yzw+PlanetBendGradient(shape.yzw,derivative));
    return visible*vec4(shape.x-0.480369,g*(0.25*depth/scale));
}

vec2 PlanetCloudBanks(uint index,PlanetData planet,vec3 body,uint seed,float footprint,vec2 cover,
    float convection,float depth,bool liquid,out vec3 bankSlope)
{
    bankSlope=vec3(0.0);
    float pitch=footprint/depth;
    if(footprint*226.0>=planet.Shape.x || pitch<=0.016 || max(cover.x,cover.y)<=0.0) return cover;
    cover=clamp(cover,vec2(0.0),vec2(1.0));
    float radius=planet.Shape.x/footprint;
    float column=smoothstep(0.016,0.153,pitch);
    float fine=column*smoothstep(226.0,1130.0,radius);
    float spread=column*smoothstep(2640.0,11400.0,radius);

    vec3 origin=PlanetWeatherOrigin(seed);

    // Residual humidity is carried by the sheared parcel too. Moving
    // only the resolved deck leaves circular knots inside every front.
    vec3 axis=normalize(planet.SpinAxis.xyz);
    float z=dot(axis,body);
    bool sharedWind=PlanetWeatherQuadrants(index);
    uint address=PlanetFrames[index].State.w/(PlanetLightCellStride*PlanetLightCells);
    ivec3 size=textureSize(PlanetWeatherTexture,0);
    vec3 air=sharedWind ? PlanetCloudDrift(address,size,body) : vec3(0.0);
    float speed=planet.Shape.x*planet.SpinAxis.w;
    float spin=speed/(abs(speed)+max(planet.OceanWaves.y,1.0));
    float lat=sqrt(z*z+0.006);
    float motion=PlanetWeatherValue(13.0*body+origin);
    float delta=0.49*spin*(0.086*sin(7.2*lat)-2.27*lat+0.036*motion);
    vec3 p=body+(cos(delta)-1.0)*(body-z*axis)+sin(delta)*cross(axis,body);
    vec3 co=p+0.036*air;

    vec3 lift=vec3(0.0,1.0,1.0);
    vec3 gust=vec3(1.0,0.0,1.0);
    vec4 parcel=PlanetWeatherWarp(57.0*body+origin+0.64*lift);
    vec3 grain=PlanetWeatherWarp(649.1*co+origin+0.77*gust+0.63*parcel.xyz).xyz;
    vec3 tuft=PlanetWeatherWarp(1024.23*body+origin+1.12*grain+0.72*lift).xyz;
    vec3 top=PlanetWeatherWarp(188.54*co+origin+0.28*grain+0.42*gust).xyz;
    float puffs=PlanetWeatherFbm(396.73*co+origin+0.65*tuft+0.53*gust);
    float lifted=textureLod(PlanetCloudNoiseTexture,PlanetWeatherUV(
        197.3*co+origin+0.38*top+0.17*tuft+0.45*parcel.xyz)+PlanetWeatherOffset,0.0).y-0.5;

    // Transverse shear displaces condensate within the footprint of a
    // filtered bank. Preserve the empty support used by chord clipping.
    if(radius>650.0 && sharedWind)
    {
        vec3 deviation=top+0.24*tuft+0.29*grain;
        vec3 samplePoint=body+0.0054*deviation;
        vec2 parcelCover=PlanetQuadrantWeather(address,size,samplePoint).xw;
        vec2 filled=smoothstep(vec2(0.0),vec2(0.11),cover);
        float gain=0.78*column*smoothstep(650.0,2020.0,radius);
        cover=mix(cover,parcelCover,gain*filled*(1.0-smoothstep(vec2(0.9),vec2(1.0),cover)));
    }

    float draft=top.y+0.33*parcel.w+0.18*top.z;
    float particle=0.45*puffs+0.23*grain.x+0.136*tuft.y+0.26*draft+0.18*top.z+0.56*lifted;
    vec2 cap=smoothstep(vec2(0.28),vec2(0.847),cover+0.62*parcel.w);
    vec2 cirrus=vec2(0.54*cap.x,0.53+0.301*smoothstep(-0.26,0.19,parcel.z));
    vec2 mist=vec2(particle);
    if(radius>572.0)
    {
        float mid=smoothstep(0.361,0.674,abs(z))*(1.0-0.824*smoothstep(0.79,0.963,abs(z)));
        vec3 upper=0.375*sign(z)*cross(air,body)+air*(0.626*dot(air,air)-0.374);
        vec3 shear=upper+(0.32*mid-0.136)*sign(planet.SpinAxis.w)*cross(axis,body)+0.16*parcel.xyz;
        vec3 across=cross(body,shear);
        across*=inversesqrt(dot(across,across)+0.00003);
        vec3 bend=0.112*top+0.058*grain+0.158*lift;
        float veil=PlanetCloudFibers(106.0*body+origin+bend,across,smoothstep(1810.0,3560.0,radius));
        if(radius>3640.0)
        {
            vec3 trail=634.0*body+origin+0.32*top+0.139*tuft+0.33*gust;
            float wisp=PlanetCloudFibers(trail,across,smoothstep(10600.0,17700.0,radius));
            veil+=0.49*wisp*smoothstep(3640.0,8110.0,radius);
        }
        cirrus*=smoothstep(572.0,1350.0,radius);
        float ice=0.187*top.x+0.083*veil+0.095*puffs;
        mist=mix(mist,vec2(ice),cirrus);
        mist+=0.09*veil*vec2(1.0,0.72)*smoothstep(572.0,1580.0,radius);
    }
    vec2 liftLog=fine*((8.15-1.25*spread)*mist-0.09);
    // Lobes modify liquid odds only. A pure ice sample still needs
    // the common shear, wind and fibre terms above.
    if(liquid)
    {
        vec3 shift=vec3(uvec3(seed,seed>>8u,seed>>16u)&uvec3(255u))/256.0;
        float outerRadius=planet.Shape.x;
        vec4 broad=PlanetBankLobe(body,shift,outerRadius,depth,12.37*depth,footprint);
        vec4 middle=PlanetBankLobe(body,shift.yzx,outerRadius,depth,5.23*depth,footprint);
        vec4 head=PlanetBankLobe(body,shift,outerRadius,depth,2.21*depth,footprint);
        vec4 small=PlanetBankLobe(body,shift.zxy,outerRadius,depth,depth,footprint);
        float tower=smoothstep(0.07,0.74,convection);
        float billow=column*(0.61+0.39*tower)*(1.0-0.72*cirrus.x);
        vec4 shape=1.19*broad+0.845*middle+0.49*head+0.23*small;
        float puff=2.25*shape.x+1.17*small.x;
        liftLog.x+=billow*puff;
        vec3 relief=0.305*billow*shape.yzw;
        bankSlope=relief-body*dot(body,relief);
    }

    // Perturb the occupancy odds, before extinction, using the same
    // footprint for both phases. A clear or full column stays exact.
    // A coherent cell occupies only a fraction of a filtered fringe.
    // Restore its sub-cell area without lifting the clear side.
    liftLog+=fine*(smoothstep(vec2(0.012),vec2(0.09),cover)-1.0);
    vec2 odds=exp2(liftLog);
    return cover*odds/(1.0-cover+cover*odds);
}

vec2 PlanetCloudBanks(uint index,PlanetData planet,vec3 body,uint seed,float footprint,vec2 cover,
    float convection,float depth,out vec3 bankSlope)
{
    return PlanetCloudBanks(index,planet,body,seed,footprint,cover,convection,depth,true,bankSlope);
}

vec2 PlanetCloudBanks(uint index,PlanetData planet,vec3 body,uint seed,float footprint,vec2 cover,float convection,
    float depth)
{
    vec3 unused;
    return PlanetCloudBanks(index,planet,body,seed,footprint,cover,convection,depth,true,unused);
}

// Recover optical depth times the covered-area scale. Solving for their
// product keeps the opaque limit finite without dividing by the scale.
float PlanetPlumeColumnDepth(vec4 field,float coverage)
{
    if(!(field.x>0.0)) return 0.0;
    float scale=field.z/field.x;
    float q=field.y;
    vec2 fit=PlanetPlumeStatistics(field.x,q);
    float a=1.0-scale*(1.0+fit.y);
    float b=scale*(1.0-scale);
    float root=sqrt(a*a+4.0*b);
    float depth=fit.x*(a<0.0 ? (2.0*b)/(root-a) : 0.5*(root+a));
    // Bilinear fit to the integrals of the shared 64-point plume profiles.
    float mass=coverage*(0.17106+1.23503*q+coverage*(0.79183-0.71634*q));
    return mass*depth;
}

// A straight beam is dominated by holes, whereas a diffuse photon can
// change columns. Fit the latter to the transport optical depth of the
// same subcolumns. The weak sources and shadow rays use the beam path.
float PlanetPlumeTransportScale(PlanetCloudLayer layer,float cover,float convection)
{
    vec2 q=convection/vec2(0.22,0.5);
    vec2 band=1.0/(1.0+q*q*q);
    float cover2=cover*cover;
    float thick=1.0+cover2*cover2*(6.82856+9.75589*band.x-8.24120*band.y);
    float holes=(0.20842-0.05980*band.x)/(thick*thick);
    float variance=(0.11617+0.11026*convection)*(1.0-0.78498*cover2);
    float asymptote=0.16633+0.04061*cover;
    float g=PlanetDropletValues[PlanetDropletStride*layer.State.y+516u].y;
    float transport=(1.0-g)*layer.Extinction.y*(layer.Shape.y-layer.Shape.x);
    return 1.0/(1.0+transport*(holes+variance/(1.0+asymptote*transport)));
}

vec4 PlanetCloudFamilyDensities(uint index,vec3 radial,float altitude,
    float footprintMeters,uint activeLayers,uint families,bool clipGround,bool meanOnly,
    int cachedParent,vec4 cachedWeather,out mat4x2 boundaries,
    bool transportColumn,out vec4 beam,bool filteredBank,bool shadeBoundary)
{
    beam=vec4(0.0);
    boundaries=mat4x2(0.0);
    if(activeLayers==0u) return vec4(0.0);
    vec3 body = PlanetCloudBodyRadial(index, radial);
    PlanetData planet = Planets[index].Surface;
    if (!PlanetIndependentGiant && clipGround && planet.Shape.w > 0.0)
    {
        float floorHeight = planet.Ocean.x > 0.0 ? planet.Terrain.z : 0.0;
        if (planet.Ocean.x > 0.0 && altitude <= floorHeight) return vec4(0.0);
        if (planet.Terrain.x > 0.0 && altitude <= planet.TerrainBounds.y)
        {
            // Only possible terrain overlap needs the shared full geometry.
            // Mountains can emerge through a cloud deck; solid interiors cannot contain cloud.
            vec3 axis=normalize(planet.SpinAxis.xyz);
            vec4 rotation=PlanetFrames[index].SurfaceRotation;
            vec3 parallel=axis*dot(axis,radial);
            vec3 rock=parallel+(rotation.x+rotation.z)*(radial-parallel)
                -(rotation.y+rotation.w)*cross(axis,radial);
            bool possible=true;
            if(planet.Geology.x>0.0 && planet.TerrainBounds.z>=0.0)
            {
                // The shared upper bound includes the fold and impact amplitudes.
                float upper=planet.Terrain.x*PlanetTerrainSurfaceUpper(rock,planet.State.z,planet.Geology)
                    -planet.Terrain.y;
                float load=upper<planet.Terrain.z ? planet.TerrainBounds.z : 1.0;
                upper=planet.Terrain.z+load*(upper-planet.Terrain.z);
                if(planet.Ocean.x>0.0) upper=max(upper,floorHeight);
                possible=altitude<=upper;
            }
            if(possible)
            {
                PlanetTerrainSample terrain = PlanetTerrainSurface(rock, planet.State.z, 0.0,
                    planet.Geology, planet.Evolution);
                float height = planet.Terrain.x * terrain.Height - planet.Terrain.y;
                float load = height < planet.Terrain.z ? planet.TerrainBounds.z : 1.0;
                height = planet.Terrain.z + load * (height - planet.Terrain.z);
                floorHeight = planet.Ocean.x > 0.0 ? max(height, floorHeight) : height;
                if (altitude <= floorHeight) return vec4(0.0);
            }
        }
        else if (!(planet.Terrain.x > 0.0) && altitude <= floorHeight) return vec4(0.0);
    }
    vec4 result=vec4(0.0);
    uint parents=families&15u;
    while(parents!=0u)
    {
        uint parent=uint(findLSB(parents));
        parents&=parents-1u;
        PlanetCloudLayer layer=PlanetClouds[4u*index+parent];
        // Water pairs admit only enabled liquid parents and their linked ice.
        // A parent bit can also be set by a segment crossing only the ice.
        if(!PlanetHasWaterCloudPair && !(layer.Shape.z>0.0)) continue;
        PlanetCloudLayer morphology=layer;
        uint child=PlanetIndependentGiant ? 4u : bitfieldExtract(families,int(4u+3u*parent),3)-1u;
        PlanetCloudLayer ice;
        if(child<4u)
        {
            ice=PlanetClouds[4u*index+child];
            morphology.Shape.y=ice.Shape.y;
        }
        bool liquidActive=(activeLayers&(1u<<parent))!=0u;
        bool iceActive=child<4u && (activeLayers&(1u<<child))!=0u;
        if(!PlanetHasWaterCloudPair && !liquidActive && !iceActive) continue;
        vec4 weather;
        if(int(parent)==cachedParent)
            weather=PlanetMayHaveGiantClouds && planet.Shape.w==0.0
                ? PlanetGiantWeatherLayer(layer,cachedWeather) : cachedWeather;
        else weather=PlanetReadWeather(index,parent,body);
        float columnScale=1.0;
        float iceCover=weather.x;
        float straight=1.0;
        bool water=!PlanetIndependentGiant && planet.Shape.w>0.0 && layer.State.w==0u;
        if(water)
        {
            // The third channel carries the covered-area weighted mass ratio.
            // Filtering it before division keeps clear texels from filling holes.
            columnScale=filteredBank ? cachedWeather.z : (weather.x>0.0 ? weather.z/weather.x : 0.0);
            if(transportColumn)
            {
                float diffuseScale=PlanetPlumeTransportScale(layer,weather.x,weather.y);
                straight=columnScale/diffuseScale;
                columnScale=diffuseScale;
            }
            iceCover=weather.w;
            weather.zw=PlanetPlumeHeights(weather.y);
        }
        if((PlanetHasWaterCloudPair || layer.State.w!=1u) && !(max(weather.x,iceCover)>0.0)) continue;
        float vertical=(altitude-morphology.Shape.x)/(morphology.Shape.y-morphology.Shape.x);
        float height=(vertical-weather.z)/(weather.w-weather.z);
        bool inPlume=height>0.0 && height<1.0;
        uint seed=planet.State.z^(0x68bc21ebu*(parent+1u));
        if(PlanetMayHaveGiantClouds && !PlanetHasWaterCloudPair && layer.State.w==1u)
        {
            if(inPlume) result[parent]=meanOnly
                ? PlanetPhotosphereDensity(height,smoothstep(0.15,0.85,weather.y))
                : PlanetGiantCloudDensity(planet,layer,body,weather,height,footprintMeters,seed);
            beam[parent]=result[parent];
            continue;
        }
        if(!PlanetHasWaterCloudPair && layer.State.w==3u)
        {
            if(inPlume) result[parent]=meanOnly ? PlanetSolidCloudMean(planet,layer,weather,height)
                : PlanetSolidCloudDensity(planet,layer,body,weather,height,footprintMeters,seed);
            beam[parent]=result[parent];
            continue;
        }
        float phase=0.0;
        if(child<4u)
            phase=layer.Shape.y>ice.Shape.x ? smoothstep(ice.Shape.x,layer.Shape.y,altitude)
                : float(altitude>=ice.Shape.x);
        float fibrous=phase*(1.0-smoothstep(0.60,0.90,weather.y));
        bool needsPlume=(liquidActive && phase<1.0)
            || (iceActive && phase>0.0 && fibrous<1.0);
        bool samplePlume=inPlume && needsPlume && weather.x>0.0;
        bool sampleIce=iceActive && phase>0.0 && fibrous>0.0 && iceCover>0.0;
        // Empty independent-ice support also occurs inside a rising plume.
        // Suppress that branch without suppressing ice carried by the plume.
        if(water && !filteredBank && !meanOnly && !transportColumn && (samplePlume || sampleIce))
        {
            if(sampleIce)
            {
                // Reject only outside *both* resolved and filtered ice support.
                // Cellular mean centre +/- half width is [.34038,.65602].
                // The cirrus trail starts above .511 before filtering and
                // above .406 for its widest permitted mean or detailed tail.
                float thickness=ice.Shape.y-ice.Shape.x;
                float h=(altitude-ice.Shape.x)/thickness;
                float w=footprintMeters/thickness;
                bool trail=weather.y<0.60 && h>=max(0.406,0.511-w);
                bool cells=weather.y>0.25 && h>=min(0.22,0.340-w) && h<=max(0.78,0.657+w);
                sampleIce=trail || cells;
            }
            if(!samplePlume && !sampleIce) continue;
            // At exactly full coverage both the parcel gain and the
            // derivative of lifted odds vanish. The slope is unused here.
            bool liquidBank=samplePlume && weather.x!=1.0;
            if(liquidBank || (sampleIce && iceCover!=1.0))
            {
                vec3 unused;
                vec2 cover=PlanetCloudBanks(index,planet,body,seed,footprintMeters,
                    vec2(weather.x,iceCover),weather.y,layer.Shape.y-layer.Shape.x,liquidBank,unused);
                weather.x=cover.x;
                iceCover=cover.y;
            }
        }
        float plume=0.0;
        if(samplePlume)
            plume=meanOnly || filteredBank ? 2.0*columnScale*PlanetLiquidMeanProfile(weather.x,weather.y,height)/(weather.w-weather.z)
                : PlanetLiquidCloudDensity(planet,morphology,body,weather,height,footprintMeters,
                    seed,columnScale,shadeBoundary && liquidActive && phase<1.0,boundaries[parent]);
        if(liquidActive)
        {
            result[parent]=(1.0-phase)*plume;
            beam[parent]=result[parent]*straight;
        }
        if(!PlanetIndependentGiant && iceActive && phase>0.0)
        {
            float iceHeight=(altitude-ice.Shape.x)/(ice.Shape.y-ice.Shape.x);
            float cirrus=0.0;
            weather.x=iceCover;
            if(sampleIce)
            {
                float width=filteredBank ? footprintMeters/(ice.Shape.y-ice.Shape.x) : 0.0;
                cirrus=meanOnly || filteredBank ? PlanetIceCloudMean(weather,iceHeight,width)
                    : PlanetIceCloudDensity(planet,ice,body,weather,iceHeight,footprintMeters,seed);
            }
            // Carry the same plume through freezing. Stable upper cloud can
            // gradually become fibrous; it must not switch density at 0 C.
            result[child]=phase*mix(plume,cirrus,fibrous);
            beam[child]=phase*mix(plume*straight,cirrus,fibrous);
        }
    }
    return result;
}

vec4 PlanetCloudFamilyDensities(uint index,vec3 radial,float altitude,
    float footprintMeters,uint activeLayers,uint families,bool clipGround,bool meanOnly,
    int cachedParent,vec4 cachedWeather,out mat4x2 boundaries)
{
    vec4 unused;
    return PlanetCloudFamilyDensities(index,radial,altitude,footprintMeters,activeLayers,
        families,clipGround,meanOnly,cachedParent,cachedWeather,boundaries,false,unused,false,true);
}

vec4 PlanetCloudFamilyDensities(uint index,vec3 radial,float altitude,
    float footprintMeters,uint activeLayers,uint families,bool clipGround,bool meanOnly,
    int cachedParent,vec4 cachedWeather)
{
    mat4x2 unused;
    vec4 beam;
    return PlanetCloudFamilyDensities(index,radial,altitude,footprintMeters,activeLayers,
        families,clipGround,meanOnly,cachedParent,cachedWeather,unused,false,beam,false,false);
}

vec4 PlanetCloudDensities(uint index,vec3 radial,float altitude,
    float footprintMeters,uint requested,bool clipGround,bool meanOnly,bool transportColumn,out vec4 beam)
{
    beam=vec4(0.0);
    uint activeLayers=0u;
    for(uint layer=0u;layer<4u;++layer)
    {
        PlanetCloudLayer cloud=PlanetClouds[4u*index+layer];
        if((requested&(1u<<layer))!=0u && cloud.Shape.z>0.0
            && altitude>cloud.Shape.x && altitude<cloud.Shape.y) activeLayers|=1u<<layer;
    }
    if(activeLayers==0u) return vec4(0.0);
    mat4x2 boundaries;
    return PlanetCloudFamilyDensities(index,radial,altitude,footprintMeters,activeLayers,
        PlanetCloudFamilies(index,activeLayers),clipGround,meanOnly,-1,vec4(0.0),
        boundaries,transportColumn,beam,false,false);
}

vec4 PlanetCloudDensities(uint index,vec3 radial,float altitude,
    float footprintMeters,uint requested,bool clipGround,bool meanOnly)
{
    vec4 unused;
    return PlanetCloudDensities(index,radial,altitude,footprintMeters,requested,clipGround,
        meanOnly,false,unused);
}

vec4 PlanetCloudDensities(uint index,vec3 radial,float altitude,
    float footprintMeters,uint requested,bool clipGround)
{
    return PlanetCloudDensities(index,radial,altitude,footprintMeters,requested,clipGround,false);
}

float PlanetCloudDensity(uint index,uint layerIndex,vec3 radial,float altitude,float footprintMeters)
{
    return PlanetCloudDensities(index,radial,altitude,footprintMeters,1u<<layerIndex,true)[layerIndex];
}

float PlanetCloudViewDensity(uint index,uint layerIndex,vec3 radial,float altitude,float footprintMeters)
{
    // PlanetGroundSegment has already ended this view chord at the first
    // terrain/ocean hit. Shadow and flux queries still use the clipped density.
    return PlanetCloudDensities(index,radial,altitude,footprintMeters,1u<<layerIndex,false)[layerIndex];
}

float PlanetCloudFractalScale(uint index,uint layerIndex)
{
    PlanetCloudLayer cloud=PlanetClouds[4u*index+layerIndex];
    if(cloud.State.w==1u)
        return 0.5*max(0.6*(cloud.Shape.y-cloud.Shape.x),0.004*cloud.Shape.w);
    PlanetCloudLayer morphology=cloud;
    if(!PlanetIndependentGiant && cloud.State.w==3u && Planets[index].Surface.Shape.w>0.0 && cloud.State.x==0u)
        // Cirrus uses smaller cloudlets and a 3.8x fibre coordinate stretch.
        // Alpha has half the base cell frequency of the RGB cellular field.
        return max(0.15*(cloud.Shape.y-cloud.Shape.x),0.0001*cloud.Shape.w)/1.9;
    if(!PlanetIndependentGiant && cloud.State.w==2u)
    {
        morphology=PlanetClouds[4u*index+cloud.State.y];
        morphology.Shape.y=cloud.Shape.y;
    }
    else if(!PlanetIndependentGiant)
        for(uint other=0u;other<4u;++other)
        {
            PlanetCloudLayer ice=PlanetClouds[4u*index+other];
            if(ice.State.w==2u && ice.State.y==layerIndex && ice.Shape.z>0.0)
                morphology.Shape.y=ice.Shape.y;
        }
    float scale=max(0.65*(morphology.Shape.y-morphology.Shape.x),0.002*morphology.Shape.w);
    if(!PlanetIndependentGiant && cloud.State.w==2u)
        scale=min(scale,max(0.15*(cloud.Shape.y-cloud.Shape.x),0.0001*cloud.Shape.w)/1.9);
    return scale;
}

PlanetRingSegments PlanetCloudIntervalsWithHeights(PlanetData planet, PlanetLocalRay ray, vec2 heights,
    float maximumMeters, out vec2 nearHeights)
{
    vec4 outer = PlanetClipSegment(planet.Shape.x, heights.y, ray.Altitude, ray.Mu,
        maximumMeters * ray.MetricLength, false);
    vec4 inner = PlanetClipSegment(planet.Shape.x, heights.x, ray.Altitude, ray.Mu,
        maximumMeters * ray.MetricLength, false);
    PlanetRingSegments result = PlanetRingSegments(vec2(0.0), vec2(0.0), vec2(0.0), vec2(0.0), 0);
    nearHeights=vec2(0.0);
    if (outer.w == 0.0) return result;
    // Preserve the shell that produced each endpoint. Re-evaluating a known
    // intersection's altitude loses metres on a giant planet and can make a
    // complete column appear randomly truncated. Actual foreground cuts keep
    // their evaluated altitude, including views starting inside the shell.
    nearHeights.x=outer.x>0.0 ? heights.y : ray.Altitude;
    nearHeights.y=outer.y<maximumMeters*ray.MetricLength ? heights.y
        : PlanetAltitude(planet.Shape.x,ray.Altitude,ray.Mu,outer.y);
    vec2 interval = outer.xy / ray.MetricLength;
    if (inner.w == 0.0)
    {
        result.Near = interval;
        result.Count = 1;
        return result;
    }
    vec2 empty = inner.xy / ray.MetricLength;
    if (empty.x > interval.x)
    {
        result.Near = vec2(interval.x, min(interval.y, empty.x));
        if(empty.x<=interval.y) nearHeights.y=heights.x;
        result.Count = 1;
    }
    if (empty.y < interval.y)
    {
        vec2 remaining = vec2(max(interval.x, empty.y), interval.y);
        if (result.Count == 0)
        {
            result.Near = remaining;
            if(empty.y>=interval.x) nearHeights.x=heights.x;
        }
        else result.Far = remaining;
        ++result.Count;
    }
    return result;
}

PlanetRingSegments PlanetCloudIntervals(PlanetData planet, PlanetLocalRay ray, vec2 heights, float maximumMeters)
{
    vec2 nearHeights;
    return PlanetCloudIntervalsWithHeights(planet,ray,heights,maximumMeters,nearHeights);
}

#include "PlanetCloudOptics.glsl"

vec3 PlanetCloudSegmentTransmission(uint index, PlanetLocalRay ray, float startMeters,
    float maximumMeters, float footprintMeters)
{
    PlanetData planet = Planets[index].Surface;
    if (planet.State.w == 0u) return vec3(1.0);
    vec3 depth = vec3(0.0);
    for (uint layerIndex = 0u; layerIndex < 4u; ++layerIndex)
    {
        PlanetCloudLayer layer = PlanetClouds[4u * index + layerIndex];
        if (!(layer.Shape.z > 0.0)) continue;
        PlanetRingSegments intervals = PlanetCloudIntervals(planet, ray, layer.Shape.xy, maximumMeters);
        for (int side = 0; side < intervals.Count; ++side)
        {
            vec2 segment = side == 0 ? intervals.Near : intervals.Far;
            segment.x = max(segment.x, startMeters);
            if (!(segment.y > segment.x)) continue;
            float span = segment.y - segment.x;
            float middle = 0.5 * (segment.x + segment.y) * ray.MetricLength;
            vec3 middleRadial = normalize(ray.Radial + middle / (planet.Shape.x + ray.Altitude) * ray.Direction);
            float cosine = dot(middleRadial,ray.Direction);
            float transverse = span * sqrt(max(0.0,1.0-cosine*cosine));
            float feature = max(layer.Shape.w / 8.0,footprintMeters);
            // Two Gaussian nodes integrate the smooth vertical parabola
            // exactly in a locally plane layer. Add work for curved/tangential
            // paths and for resolved horizontal weather variation.
            float curvature = span*span*ray.MetricLength*ray.MetricLength
                / (8.0*planet.Shape.x*(layer.Shape.y-layer.Shape.x));
            uint samples = transverse < 0.5*feature && curvature < 0.05 ? 2u
                : transverse < 2.0*feature && curvature < 0.5 ? 4u : 8u;
            const float nodes[8]=float[8](0.0198550717512,0.1016667612932,0.2372337950418,0.4082826787522,
                0.5917173212478,0.7627662049582,0.8983332387068,0.9801449282488);
            const float weights[8]=float[8](0.0506142681452,0.1111905172267,0.1568533229389,0.1813418916892,
                0.1813418916892,0.1568533229389,0.1111905172267,0.0506142681452);
            const vec4 nodes4=vec4(0.069431844203,0.330009478208,0.669990521792,0.930568155797);
            const vec4 weights4=vec4(0.173927422569,0.326072577431,0.326072577431,0.173927422569);
            vec3 extinction=vec3(0.0);
            for (uint sampleIndex = 0u; sampleIndex < samples; ++sampleIndex)
            {
                float node = samples==2u ? (sampleIndex==0u ? 0.211324865405 : 0.788675134595)
                    : samples==4u ? nodes4[sampleIndex] : nodes[sampleIndex];
                float weight = samples==2u ? 0.5 : samples==4u ? weights4[sampleIndex] : weights[sampleIndex];
                float distance = mix(segment.x,segment.y,node) * ray.MetricLength;
                float altitude = PlanetAltitude(planet.Shape.x, ray.Altitude, ray.Mu, distance);
                vec3 radial = normalize(ray.Radial + distance / (planet.Shape.x + ray.Altitude) * ray.Direction);
                float density=PlanetCloudDensity(index,layerIndex,radial,altitude,footprintMeters);
                if(density>0.0)
                    extinction+=weight*density*PlanetLocalCloudOptics(index,layerIndex,radial).Extinction.rgb;
            }
            depth+=span*extinction;
        }
    }
    return exp(-depth);
}

vec3 PlanetCloudTransmission(uint index, vec3 position, vec3 direction, float footprintMeters)
{
    PlanetLocalRay ray = PlanetMakeLocalRay(Planets[index].Surface, position, vec3(0.0), direction);
    return PlanetCloudSegmentTransmission(index, ray, 0.0, 1e30, footprintMeters);
}
#endif
