#ifndef NPGS_PLANET_CLOUD_DENSITY
#define NPGS_PLANET_CLOUD_DENSITY
#include "PlanetTerrain.h"
#include "PlanetRingGeometry.h"

#include "PlanetCloudWeather.glsl"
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

bool PlanetLiquidDetailSaturated(vec4 partial,vec4 base,float scale,
    float transition,float footprint,float amplitude,uint remaining)
{
    // ShapeCell is 1-Lipschitz. The 0.7*4 + 0.3*8 base field has
    // component derivatives <=5.2; 9.1 bounds the stored gradient norm,
    // including half-float differences and grouped-cache rounding.
    vec4 field=base+1.25*vec4(partial.x,partial.yzw/scale);
    float gradient=length(field.yzw)+1.25*2.275*float(remaining)/scale;
    float tail=2.5*amplitude;
    return field.x+0.520*tail+gradient*footprint<0.0
        || field.x-0.481*tail-gradient*(transition+footprint)>0.0;
}

vec4 PlanetLiquidBillowFractal(vec3 position,float footprint,vec4 base,
    float scale,float transition)
{
    vec4 result=vec4(0.0);
    float frequency=0.5,amplitude=0.5;
    vec3 q=frequency*position;
    const vec3 shift=vec3(0.173,0.317,0.593);
    uint octave=0u;
    // Complete groups are sampled once. The partially resolved terminal
    // bands retain their individual weights; no high frequency is restored.
    for(uint group=0u;group<2u;++group)
    {
        if(PlanetLiquidDetailSaturated(result,base,scale,transition,
            footprint*scale,amplitude,8u-octave)) return result;
        float cachedWeight=1.0-smoothstep(0.125,0.25,32.0*footprint*frequency);
        if(cachedWeight==0.0) break;
        vec4 field=textureLod(PlanetCloudBillowOctaveTexture,q,0.0);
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
        result.yzw+=amplitude*frequency*field.yzw;
        q=fract(8.0*q+8.0*shift.zxy+4.0*shift.yzx+2.0*shift);
        frequency*=8.0;
        amplitude*=0.125;
        octave+=3u;
    }
    for(;octave<8u;++octave)
    {
        if(PlanetLiquidDetailSaturated(result,base,scale,transition,
            footprint*scale,amplitude,8u-octave)) return result;
        float weight=1.0-smoothstep(0.25,0.5,8.0*footprint*frequency);
        if(weight==0.0) break;
        vec4 field=PlanetLiquidBillow(q);
        vec3 gradient=field.yzw;
        if(octave%3u==1u) gradient=gradient.zxy;
        if(octave%3u==2u) gradient=gradient.yzx;
        result.x+=amplitude*weight*(field.x-0.480369);
        result.yzw+=amplitude*weight*frequency*gradient;
        q=fract(2.0*q.yzx+2.0*shift);
        frequency*=2.0;
        amplitude*=0.5;
    }
    return result;
}

vec4 PlanetLiquidModelField(PlanetData planet,PlanetCloudLayer layer,vec3 body,
    vec4 weather,float height,float footprintMeters,uint seed)
{
    float thickness=layer.Shape.y-layer.Shape.x;
    float span=(weather.w-weather.z)*thickness;
    float scale=max(0.65*thickness,0.002*layer.Shape.w);
    vec3 shift=vec3(uvec3(seed,seed>>8u,seed>>16u)&uvec3(255u))/256.0;
    vec3 projected=body*(planet.Shape.x/scale);
    float altitude=(weather.z+height*(weather.w-weather.z))*thickness;
    vec3 position=projected+body*(altitude/scale);
    vec4 column=PlanetLiquidBillow(0.25*projected+shift);
    column.yzw=0.25/scale*(column.yzw-body*dot(body,column.yzw));
    vec4 shape=PlanetLiquidBillow(0.25*position+shift);
    shape.yzw*=0.25/scale;
    float blend=smoothstep(0.03,0.18,height);
    float blendX=clamp((height-0.03)/0.15,0.0,1.0);
    float blendSlope=6.0*blendX*(1.0-blendX)/(0.15*span);
    vec4 volume=mix(column,shape,blend);
    volume.yzw+=(shape.x-column.x)*blendSlope*body;
    float convection=weather.y;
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
    capSlope/=span;
    vec4 core=volume-vec4(threshold+cap,capSlope*body);
    vec4 sheet=0.20*column+0.10*shape;
    sheet.x+=0.45*(weather.x-0.45)-0.30*0.48-0.8*max(0.0,height-0.20);
    if(height>0.20) sheet.yzw-=0.8/span*body;
    core=mix(core,sheet,stable);
    if(storm>0.0)
    {
        vec4 anvil=column;
        anvil.x+=-threshold+0.05-5.0*abs(height-0.70);
        anvil.yzw-=5.0*sign(height-0.70)/span*body;
        float summit=capHeight-0.72;
        float domeSlope=7.0*(summit*denominator+capHeight*summit*summit)
            /(denominator*denominator);
        vec4 dome=column;
        dome.x+=-threshold-0.10-3.5*summit*summit/denominator
            -(height-capHeight)*domeSlope;
        dome.yzw-=domeSlope/span*body;
        vec4 upper=anvil.x>dome.x ? anvil : dome;
        upper*=storm;
        upper.x-=1.0-storm;
        if(upper.x>core.x) core=upper;
    }
    vec4 detail=PlanetLiquidBillowFractal(position+shift,footprintMeters/scale,
        core,scale,layer.Dynamics.y);
    detail.yzw/=scale;
    core+=1.25*detail;
    return core;
}

float PlanetCloudNumberFraction(float distance,float transition,float footprint)
{
    if(transition>0.0) return PlanetCloudFilteredStep(distance/transition,footprint/transition);
    return footprint>0.0 ? clamp(0.5+0.5*distance/footprint,0.0,1.0) : float(distance>0.0);
}

float PlanetLiquidCloudDensity(PlanetData planet,PlanetCloudLayer layer,vec3 body,
    vec4 weather,float height,float footprintMeters,uint seed,out vec2 boundary)
{
    boundary=vec2(0.0);
    float thickness=layer.Shape.y-layer.Shape.x;
    float span=(weather.w-weather.z)*thickness;
    float scale=max(0.65*thickness,0.002*layer.Shape.w);
    float resolved=1.0-smoothstep(0.15,0.8,footprintMeters/scale);
    float mean=resolved<1.0 ? PlanetLiquidMeanProfile(weather.x,weather.y,height) : 0.0;
    if(resolved==0.0) return 2.0*mean/(weather.w-weather.z);
    vec4 core=PlanetLiquidModelField(planet,layer,body,weather,height,footprintMeters,seed);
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
    float density=gradient>0.0
        ? PlanetCloudNumberFraction(core.x/gradient,edgeMeters,footprintMeters)
        : float(core.x>0.0);
    density*=PlanetCloudNumberFraction(height*span,edgeMeters,footprintMeters);
    density*=min(1.0,weather.x*10.0);
    return 2.0*mix(mean,density,resolved)/(weather.w-weather.z);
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
    // Eight positive octave weights sum to at most 255/256. Even their
    // maximum possible perturbation cannot reopen either rejected support.
    if(base+0.9*0.520<=0.40+0.7*z*z || group+0.25*0.521<=threshold-0.06)
        return filteredMean;
    vec3 detail=PlanetCloudFractal(local+shift+0.45*warp,footprintMeters/scale);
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
    uint first=0u,last=7u;
    for(uint step=0u;step<3u;++step)
    {
        uint middle=(first+last)/2u;
        if(footprint<nodes[middle].x) last=middle;
        else first=middle;
    }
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
    vec4 sourceNoise=textureLod(PlanetCloudShapeTexture,0.4*source+shift+0.7*warp,0.0);
    float threshold=0.52;
    float transportWidth=footprint*(1.0+2.0*shear*fall*scale/thickness);
    float filteredWidth=max(transportWidth,0.025*fall);
    
    // The same advected detail perturbs the group edge, cloudlet height,
    // and internal density. Independent overlaid fibre fields create a weave.
    // Each octave doubles frequency and halves amplitude; unresolved bands fade.
    float localAltitude=(weather.z+height*(weather.w-weather.z))*thickness;
    vec3 detailPosition=0.35*source+0.65*axis*dot(axis,source)
        +(localAltitude/scale)*body+shift;
    float detailFootprint=footprint*(1.0+2.0*shear*fall*scale/thickness
        *length(0.35*flow+0.65*axis*dot(axis,flow)));
    float fineDetail=PlanetCirrusDetail(detailPosition,detailFootprint);
    group+=0.30*fineDetail;
    float groupMask=smoothstep(groupThreshold-0.06,groupThreshold+0.06,group);
    if(groupMask==0.0) return 0.022*(1.0-resolved)*mean;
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
    if(planet.Shape.w>0.0 && layer.State.x==0u)
        return PlanetIceCloudDensity(planet,layer,body,weather,height,footprintMeters,seed)
            /(0.022*(weather.w-weather.z));
    float scale=max(0.65*(layer.Shape.y-layer.Shape.x),0.002*layer.Shape.w);
    float resolved=1.0-smoothstep(0.15,0.8,footprintMeters/scale);
    float profile=30.0*height*height*(1.0-height)*(1.0-height);
    float mass=planet.Shape.w==0.0 ? PlanetCrystalColumnFraction(layer,weather.x) : weather.x;
    float mean=mass*profile;
    if(resolved==0.0) return mean/(weather.w-weather.z);
    return mix(mean,PlanetSolidCloudShape(planet,layer,body,weather,height,footprintMeters,seed,scale),
        resolved)/(weather.w-weather.z);
}

float PlanetIceCloudMean(vec4 weather,float height)
{
    float cellular=smoothstep(0.25,0.60,weather.y);
    return 0.022*weather.x*mix(PlanetCirrusMeanProfile(height,0.0),
        PlanetCellularIceMean(height,0.0),cellular);
}

float PlanetSolidCloudMean(PlanetData planet,PlanetCloudLayer layer,vec4 weather,float height)
{
    if(planet.Shape.w>0.0 && layer.State.x==0u)
        return PlanetIceCloudMean(weather,height)/(0.022*(weather.w-weather.z));
    float mass=planet.Shape.w==0.0 ? PlanetCrystalColumnFraction(layer,weather.x) : weather.x;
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
        uint parent=cloud.State.w==2u ? cloud.State.y : slot;
        if(cloud.State.w==2u)
            families=bitfieldInsert(families,slot+1u,int(4u+3u*parent),3);
        if((activeLayers&(1u<<slot))!=0u) families|=1u<<parent;
    }
    return families;
}

vec4 PlanetCloudFamilyDensities(uint index,vec3 radial,float altitude,
    float footprintMeters,uint activeLayers,uint families,bool clipGround,bool meanOnly,
    int cachedParent,vec4 cachedWeather,out mat4x2 boundaries)
{
    boundaries=mat4x2(0.0);
    if(activeLayers==0u) return vec4(0.0);
    vec3 body = PlanetCloudBodyRadial(index, radial);
    PlanetData planet = Planets[index].Surface;
    if (clipGround && planet.Shape.w > 0.0)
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
        if(!(layer.Shape.z>0.0)) continue;
        PlanetCloudLayer morphology=layer;
        uint child=bitfieldExtract(families,int(4u+3u*parent),3)-1u;
        PlanetCloudLayer ice;
        if(child<4u)
        {
            ice=PlanetClouds[4u*index+child];
            morphology.Shape.y=ice.Shape.y;
        }
        bool liquidActive=(activeLayers&(1u<<parent))!=0u;
        bool iceActive=child<4u && (activeLayers&(1u<<child))!=0u;
        if(!liquidActive && !iceActive) continue;
        vec4 weather;
        if(int(parent)==cachedParent)
            weather=planet.Shape.w==0.0 ? PlanetGiantWeatherLayer(layer,cachedWeather) : cachedWeather;
        else weather=PlanetReadWeather(index,parent,body);
        if(layer.State.w!=1u && !(weather.x>0.0)) continue;
        float vertical=(altitude-morphology.Shape.x)/(morphology.Shape.y-morphology.Shape.x);
        float height=(vertical-weather.z)/(weather.w-weather.z);
        bool inPlume=height>0.0 && height<1.0;
        uint seed=planet.State.z^(0x68bc21ebu*(parent+1u));
        if(!PlanetHasWaterCloudPair && layer.State.w==1u)
        {
            if(inPlume) result[parent]=meanOnly
                ? PlanetPhotosphereDensity(height,smoothstep(0.15,0.85,weather.y))
                : PlanetGiantCloudDensity(planet,layer,body,weather,height,footprintMeters,seed);
            continue;
        }
        if(!PlanetHasWaterCloudPair && layer.State.w==3u)
        {
            if(inPlume) result[parent]=meanOnly ? PlanetSolidCloudMean(planet,layer,weather,height)
                : PlanetSolidCloudDensity(planet,layer,body,weather,height,footprintMeters,seed);
            continue;
        }
        float phase=0.0;
        if(child<4u)
            phase=layer.Shape.y>ice.Shape.x ? smoothstep(ice.Shape.x,layer.Shape.y,altitude)
                : float(altitude>=ice.Shape.x);
        float fibrous=phase*(1.0-smoothstep(0.60,0.90,weather.y));
        bool needsPlume=(liquidActive && phase<1.0)
            || (iceActive && phase>0.0 && fibrous<1.0);
        float plume=0.0;
        if(inPlume && needsPlume)
            plume=meanOnly ? 2.0*PlanetLiquidMeanProfile(weather.x,weather.y,height)/(weather.w-weather.z)
                : PlanetLiquidCloudDensity(planet,morphology,body,weather,height,footprintMeters,seed,boundaries[parent]);
        if(liquidActive) result[parent]=(1.0-phase)*plume;
        if(iceActive && phase>0.0)
        {
            float iceHeight=(altitude-ice.Shape.x)/(ice.Shape.y-ice.Shape.x);
            float cirrus=0.0;
            if(fibrous>0.0)
                cirrus=meanOnly ? PlanetIceCloudMean(weather,iceHeight)
                    : PlanetIceCloudDensity(planet,ice,body,weather,iceHeight,footprintMeters,seed);
            // Carry the same plume through freezing. Stable upper cloud can
            // gradually become fibrous; it must not switch density at 0 C.
            result[child]=phase*mix(plume,cirrus,fibrous);
        }
    }
    return result;
}

vec4 PlanetCloudFamilyDensities(uint index,vec3 radial,float altitude,
    float footprintMeters,uint activeLayers,uint families,bool clipGround,bool meanOnly,
    int cachedParent,vec4 cachedWeather)
{
    mat4x2 unused;
    return PlanetCloudFamilyDensities(index,radial,altitude,footprintMeters,activeLayers,
        families,clipGround,meanOnly,cachedParent,cachedWeather,unused);
}

vec4 PlanetCloudDensities(uint index,vec3 radial,float altitude,
    float footprintMeters,uint requested,bool clipGround,bool meanOnly)
{
    uint activeLayers=0u;
    for(uint layer=0u;layer<4u;++layer)
    {
        PlanetCloudLayer cloud=PlanetClouds[4u*index+layer];
        if((requested&(1u<<layer))!=0u && cloud.Shape.z>0.0
            && altitude>cloud.Shape.x && altitude<cloud.Shape.y) activeLayers|=1u<<layer;
    }
    if(activeLayers==0u) return vec4(0.0);
    return PlanetCloudFamilyDensities(index,radial,altitude,footprintMeters,activeLayers,
        PlanetCloudFamilies(index,activeLayers),clipGround,meanOnly,-1,vec4(0.0));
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
    if(cloud.State.w==3u && Planets[index].Surface.Shape.w>0.0 && cloud.State.x==0u)
        // Cirrus uses smaller cloudlets and a 3.8x fibre coordinate stretch.
        // Alpha has half the base cell frequency of the RGB cellular field.
        return max(0.15*(cloud.Shape.y-cloud.Shape.x),0.0001*cloud.Shape.w)/1.9;
    if(cloud.State.w==2u)
    {
        morphology=PlanetClouds[4u*index+cloud.State.y];
        morphology.Shape.y=cloud.Shape.y;
    }
    else
        for(uint other=0u;other<4u;++other)
        {
            PlanetCloudLayer ice=PlanetClouds[4u*index+other];
            if(ice.State.w==2u && ice.State.y==layerIndex && ice.Shape.z>0.0)
                morphology.Shape.y=ice.Shape.y;
        }
    float scale=max(0.65*(morphology.Shape.y-morphology.Shape.x),0.002*morphology.Shape.w);
    if(cloud.State.w==2u)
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
