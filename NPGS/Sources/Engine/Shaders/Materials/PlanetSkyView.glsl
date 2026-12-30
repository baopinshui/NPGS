#ifndef NPGS_PLANET_SKY_VIEW
#define NPGS_PLANET_SKY_VIEW
#include "PlanetTransport.glsl"
#ifdef NPGS_PLANET_SKY_WRITE
layout(std430, set = 0, binding = 27) buffer PlanetSkyViews
#else
layout(std430, set = 0, binding = 27) readonly buffer PlanetSkyViews
#endif
{
    vec4 PlanetSkyValues[];
};
#ifdef NPGS_PLANET_SKY_SLOPE_WRITE
layout(std430,set=0,binding=46) buffer PlanetSkySlopeBuffer
#else
layout(std430,set=0,binding=46) readonly buffer PlanetSkySlopeBuffer
#endif
{
    vec4 PlanetSkySlopes[];
};
vec2 PlanetSkyLimits(PlanetData planet, float altitude)
{
    float radius = planet.Shape.x, r = radius + altitude;
    float surface = planet.Shape.w>0.0 ? PlanetOpaqueHeight(planet) : 0.0;
    float height = altitude-surface;
    float ground = height >= 0.0 ? -sqrt(height * (2.0*radius + altitude + surface)) / r : 0.0;
    float top = altitude > planet.Shape.z
        ? -sqrt((altitude - planet.Shape.z) * (2.0*radius + altitude + planet.Shape.z)) / r : 1.0;
    return vec2(ground, top);
}
// Store 1 + mu directly: the disk angle can be smaller than sqrt(FP32 epsilon).
vec2 PlanetSkyAngularGaps(PlanetData planet, float altitude)
{
    vec2 limits = PlanetSkyLimits(planet, altitude);
    float radius = planet.Shape.x + altitude;
    float surface = planet.Shape.w>0.0 ? PlanetOpaqueHeight(planet) : 0.0;
    float groundRatio = (planet.Shape.x+surface) / radius;
    float topRatio = (planet.Shape.x + planet.Shape.z) / radius;
    return vec2(altitude >= surface ? groundRatio * groundRatio / (1.0 - limits.x) : 1.0,
        altitude > planet.Shape.z ? topRatio * topRatio / (1.0 - limits.y) : 2.0);
}
float PlanetSkyRayGap(PlanetLocalRay ray)
{
    vec3 transverse = cross(ray.Radial, ray.Direction);
    return ray.Mu < 0.0 ? dot(transverse, transverse) / (1.0 - ray.Mu) : 1.0 + ray.Mu;
}
mat3 PlanetSkyBasis(vec3 radial)
{
    vec3 u = normalize(cross(abs(radial.y) < 0.9 ? vec3(0,1,0) : vec3(1,0,0), radial));
    return mat3(u, cross(radial,u), radial);
}
// Resolve the emitting disk and the thin limb separately; the gas has no hard surface.
float PlanetGasSkyReference(PlanetData planet)
{
    float height=planet.Rayleigh.w;
    float beta=max(planet.Rayleigh.x,max(planet.Rayleigh.y,planet.Rayleigh.z));
    float column=2.0*height+2.50662827463*sqrt(planet.Shape.x)*sqrt(height);
    return beta>0.0 ? min(planet.Shape.z,height*(log(beta)+log(column))) : 0.0;
}
float PlanetGasSkyLatitude(PlanetData planet,PlanetLocalRay ray)
{
    float reference=PlanetGasSkyReference(planet);
    if (ray.Altitude<=reference || planet.Shape.x+reference<=0.0)
        return 63.5*(1.0+sign(ray.Mu)*sqrt(abs(ray.Mu)));
    bool outside=ray.Altitude>planet.Shape.z;
    float diskRows=outside ? 95.0 : 63.0;
    float radius=planet.Shape.x+ray.Altitude;
    float tangent=-sqrt((ray.Altitude-reference)*(2.0*planet.Shape.x+ray.Altitude+reference))/radius;
    if (!outside && ray.Mu>0.0) return 95.0+32.0*sqrt(ray.Mu);
    if (ray.Mu<=tangent)
    {
        float u=clamp((ray.Mu+1.0)/(tangent+1.0),0.0,1.0);
        return diskRows*(1.0-sqrt(1.0-u));
    }
    if (!outside)
    {
        // Sample both ends of the limb chart quadratically in mu. Closest-height
        // coordinates collapse the horizon into one cell and distort radiance.
        float ratio=clamp(ray.Mu/tangent,0.0,1.0);
        return 63.0+32.0*sqrt(1.0-sqrt(ratio));
    }
    float closest=ray.Altitude-radius*ray.Mu*ray.Mu/(1.0+sqrt(max(0.0,(1.0-ray.Mu)*(1.0+ray.Mu))));
    float gap=max(0.0,closest-reference);
    float extent=min(ray.Altitude,planet.Shape.z)-reference;
    float edge=extent/(planet.Rayleigh.w+extent);
    return diskRows+32.0*sqrt(clamp(gap/(planet.Rayleigh.w+gap)/edge,0.0,1.0));
}
float PlanetGasSkyMu(PlanetData planet,PlanetLocalRay ray,uint row)
{
    float reference=PlanetGasSkyReference(planet);
    if (ray.Altitude<=reference || planet.Shape.x+reference<=0.0)
    {
        float u=float(row)/63.5-1.0;
        return u*abs(u);
    }
    bool outside=ray.Altitude>planet.Shape.z;
    float diskRows=outside ? 95.0 : 63.0;
    float radius=planet.Shape.x+ray.Altitude;
    float tangent=-sqrt((ray.Altitude-reference)*(2.0*planet.Shape.x+ray.Altitude+reference))/radius;
    if (!outside && row>95u) { float u=float(row-95u)/32.0; return u*u; }
    if (float(row)<=diskRows)
    {
        float u=float(row)/diskRows;
        return -1.0+(1.0+tangent)*u*(2.0-u);
    }
    if (!outside)
    {
        float u=float(row-63u)/32.0;
        float complement=1.0-u*u;
        return tangent*complement*complement;
    }
    if (row==127u) return PlanetSkyLimits(planet,ray.Altitude).y;
    float extent=min(ray.Altitude,planet.Shape.z)-reference;
    float u=(float(row)-diskRows)/32.0;
    float q=u*u*extent/(planet.Rayleigh.w+extent);
    float closest=reference+planet.Rayleigh.w*q/(1.0-q);
    float gap=(ray.Altitude-closest)/radius;
    return -sqrt(max(0.0,gap*(2.0-gap)));
}

float PlanetSkyMu(PlanetData planet, PlanetLocalRay ray, vec2 limits, uvec2 pixel)
{
    bool ground = pixel.y < PlanetSkyHeight / 2u;
    float v = ground ? float(pixel.y) / float(PlanetSkyHeight / 2u - 1u)
        : float(pixel.y - PlanetSkyHeight / 2u) / float(PlanetSkyHeight / 2u - 1u);
    float chord = v * (2.0-v);
    float mu = ground ? -1.0 + (1.0 + limits.x) * chord * chord
        : limits.x + (limits.y-limits.x)*v*v;
    if (planet.Shape.w==0.0 && planet.Rayleigh.w>0.0) mu=PlanetGasSkyMu(planet,ray,pixel.y);
    return mu;
}
vec3 PlanetSkyDirection(PlanetData planet, PlanetLocalRay ray, vec2 limits, uvec2 pixel)
{
    float mu = PlanetSkyMu(planet,ray,limits,pixel);
    uint width = planet.Shape.w==0.0 && planet.Rayleigh.w>0.0 ? 256u : PlanetSkyWidth;
    float azimuth = 6.28318530718 * float(pixel.x) / float(width);
    float transverse = sqrt(max(0.0, (1.0-mu)*(1.0+mu)));
    if (planet.Shape.w > 0.0 || !(planet.Rayleigh.w > 0.0))
    {
        vec2 gaps = PlanetSkyAngularGaps(planet, ray.Altitude);
        bool ground = pixel.y < PlanetSkyHeight / 2u;
        float v = float(ground ? pixel.y : pixel.y - PlanetSkyHeight / 2u) / 63.0;
        float chord = v * (2.0-v);
        float gap = ground ? gaps.x * chord * chord : mix(gaps.x, gaps.y, v*v);
        float endpoint = float(63u - (ground ? pixel.y : pixel.y - 64u)) / 63.0;
        float complement = endpoint*endpoint*(1.0+chord);
        mu = ground ? -complement + limits.x*chord*chord
            : mix(limits.x, limits.y, v*v);
        transverse = sqrt(max(0.0, gap * (2.0-gap)));
    }
    return PlanetSkyBasis(ray.Radial) * vec3(transverse*cos(azimuth), transverse*sin(azimuth), mu);
}
vec3 PlanetSkyGroundGeometry(PlanetData planet, PlanetLocalRay ray, uint row)
{
    float groundCosine = -PlanetSkyLimits(planet, ray.Altitude).x;
    float v = float(row) / 63.0;
    float chord = v * (2.0-v);
    float endpoint = float(63u-row) / 63.0;
    float complement = endpoint*endpoint*(1.0+chord);
    float cosine = complement + groundCosine*chord*chord;
    float impact = chord * sqrt((1.0+cosine)/(1.0+groundCosine));
    float root = sqrt(complement * (complement + groundCosine*(1.0+chord*chord))
        / (1.0+groundCosine));
    return vec3(cosine, impact, root);
}
float PlanetSkyGroundDistance(PlanetData planet, PlanetLocalRay ray, uint row)
{
    float surface=PlanetOpaqueHeight(planet),height=ray.Altitude-surface;
    if (height == 0.0) return 0.0;
    float radius = planet.Shape.x + ray.Altitude;
    vec3 geometry = PlanetSkyGroundGeometry(planet, ray, row);
    return height * ((2.0*planet.Shape.x+ray.Altitude+surface) / radius)
        / (geometry.x + ((planet.Shape.x+surface)/radius)*geometry.z);
}
vec3 PlanetSkyGroundRadial(PlanetData planet, PlanetLocalRay ray, uvec2 pixel, float distance)
{
    if (ray.Altitude < PlanetOpaqueHeight(planet))
        return normalize(ray.Radial + distance / (planet.Shape.x + ray.Altitude) * ray.Direction);
    vec3 geometry = PlanetSkyGroundGeometry(planet, ray, pixel.y);
    float cosine = geometry.x, impact = geometry.y, root = geometry.z;
    float sine = ((planet.Shape.x+PlanetOpaqueHeight(planet)) / (planet.Shape.x + ray.Altitude))*impact;
    // Rotate the surface intersection without subtracting camera-scale positions.
    float polarSine = cosine * impact - sine * root;
    float polarCosine = sine * impact + cosine * root;
    float azimuth = 6.28318530718 * float(pixel.x) / float(PlanetSkyWidth);
    return PlanetSkyBasis(ray.Radial)
        * vec3(polarSine*cos(azimuth), polarSine*sin(azimuth), polarCosine);
}
vec4 PlanetEncodeSkyLight(vec3 value)
{
    uint positive=0u;
    for (uint channel=0u;channel<3u;++channel)
        if (value[channel]>0.0)
        {
            positive|=1u<<channel;
            value[channel]=log(value[channel]);
        }
    return vec4(value,uintBitsToFloat(positive));
}
vec3 PlanetDecodeSkyLight(vec4 value)
{
    uint positive=floatBitsToUint(value.w);
    for (uint channel=0u;channel<3u;++channel)
        if ((positive&(1u<<channel))!=0u) value[channel]=exp(value[channel]);
    return value.rgb;
}
vec3 PlanetSkyLogCubic(vec3 a,vec3 b,vec3 c,vec3 d,float t)
{
    vec3 left=b-a,middle=c-b,right=d-c;
    vec3 m0=vec3(0.0),m1=vec3(0.0);
    for (int channel=0;channel<3;++channel)
    {
        if (left[channel]*middle[channel]>0.0)
            m0[channel]=2.0*left[channel]*middle[channel]/(left[channel]+middle[channel]);
        if (middle[channel]*right[channel]>0.0)
            m1[channel]=2.0*middle[channel]*right[channel]/(middle[channel]+right[channel]);
    }
    return mix(b,c,t)+t*(1.0-t)*mix(m0-middle,middle-m1,t);
}
float PlanetSkySlope(float a,float b)
{
    return a*b>0.0 ? 2.0*a*b/(a+b) : 0.0;
}
vec3 PlanetSkyPositive(vec3 a,vec3 b,vec3 c,vec3 d,float t)
{
    vec3 result;
    for (int channel=0; channel<3; ++channel)
    {
        float first=b[channel],last=c[channel];
        bool logarithmic=first>0.0 && last>0.0;
        float left=first-a[channel],right=d[channel]-last;
        if (logarithmic)
        {
            first=log(first);last=log(last);
            left=a[channel]>0.0 ? first-log(a[channel]) : 0.0;
            right=d[channel]>0.0 ? log(d[channel])-last : 0.0;
        }
        float delta=last-first;
        float m0=logarithmic && !(a[channel]>0.0) ? max(0.0,2.0*delta) : PlanetSkySlope(left,delta);
        float m1=logarithmic && !(d[channel]>0.0) ? min(0.0,2.0*delta) : PlanetSkySlope(delta,right);
        float value=mix(first,last,t)+t*(1.0-t)*mix(m0-delta,delta-m1,t);
        result[channel]=logarithmic ? exp(value) : value;
    }
    return result;
}
vec3 PlanetSkySmoothMixed(uint base,uvec2 first,vec2 weight,bool ground,bool gas)
{
    int lower=gas || ground ? 0 : int(PlanetSkyHeight/2u);
    int upper=gas ? 127 : lower+int(PlanetSkyHeight/2u)-1;
    uint width=gas ? 256u : PlanetSkyWidth;
    vec3 rows[4];
    for (int y=0; y<4; ++y)
    {
        vec3 samples[4];
        uint row=uint(clamp(int(first.y)+y-1,lower,upper));
        for (int x=0; x<4; ++x)
        {
            uint column=uint(int(first.x)+x-1+int(width))%width;
            samples[x]=PlanetDecodeSkyLight(PlanetSkyValues[base+3u*(row*PlanetSkyWidth+column)]);
        }
        rows[y]=PlanetSkyPositive(samples[0],samples[1],samples[2],samples[3],weight.x);
    }
    return PlanetSkyPositive(rows[0],rows[1],rows[2],rows[3],weight.y);
}
vec3 PlanetSkySmoothLight(uint base,uvec2 first,vec2 weight,bool ground,bool gas)
{
    int lower=gas || ground ? 0 : int(PlanetSkyHeight/2u);
    int upper=gas ? 127 : lower+int(PlanetSkyHeight/2u)-1;
    uint width=gas ? 256u : PlanetSkyWidth;
    vec3 rows[4];
    uint positive=7u;
    uint slot=base/(3u*PlanetSkyPixels), channel=base%3u;
    for (int y=0;y<4;++y)
    {
        uint row=uint(clamp(int(first.y)+y-1,lower,upper));
        uint left=first.x, right=(left+1u)%width;
        uint a=row*PlanetSkyWidth+left, b=row*PlanetSkyWidth+right;
        vec3 firstValue=PlanetSkyValues[base+3u*a].rgb;
        vec3 lastValue=PlanetSkyValues[base+3u*b].rgb;
        vec4 firstSlope=PlanetSkySlopes[2u*(slot*PlanetSkyPixels+a)+channel];
        vec4 lastSlope=PlanetSkySlopes[2u*(slot*PlanetSkyPixels+b)+channel];
        positive&=floatBitsToUint(firstSlope.w)&floatBitsToUint(lastSlope.w);
        vec3 delta=lastValue-firstValue;
        rows[y]=mix(firstValue,lastValue,weight.x)+weight.x*(1.0-weight.x)
            *mix(firstSlope.rgb-delta,delta-lastSlope.rgb,weight.x);
    }
    if (positive==7u) return exp(PlanetSkyLogCubic(rows[0],rows[1],rows[2],rows[3],weight.y));
    return PlanetSkySmoothMixed(base,first,weight,ground,gas);
}
void PlanetReadSkyView(uint index, PlanetLocalRay ray, out vec3 light, out vec3 reflection, out vec3 groundLight, out bvec3 groundSmooth)
{
    groundLight=vec3(0.0);
    groundSmooth=bvec3(false);
    PlanetData planet = Planets[index].Surface;
    vec2 limits = PlanetSkyLimits(planet, ray.Altitude);
    if (ray.Mu > limits.y) { light = vec3(0.0); reflection = vec3(0.0); return; }
    vec3 local = transpose(PlanetSkyBasis(ray.Radial)) * ray.Direction;
    bool gas=planet.Shape.w==0.0 && planet.Rayleigh.w>0.0;
    uint width=gas ? 256u : PlanetSkyWidth;
    float longitude = mod(atan(local.y,local.x) / 6.28318530718, 1.0) * float(width);
    vec2 gaps = PlanetSkyAngularGaps(planet, ray.Altitude);
    float gap = PlanetSkyRayGap(ray);
    bool ground = gap < gaps.x;
    float v = ground ? 1.0 - sqrt(1.0-sqrt(clamp(gap/gaps.x,0.0,1.0)))
        : sqrt(clamp((gap-gaps.x)/max(1e-30,gaps.y-gaps.x),0.0,1.0));
    float latitude = v * float(PlanetSkyHeight/2u-1u);
    if (gas) latitude=PlanetGasSkyLatitude(planet,ray);
    uvec2 first = uvec2(floor(vec2(longitude,latitude)));
    first.y = min(first.y,gas ? 126u : PlanetSkyHeight/2u-2u);
    vec2 weight = vec2(longitude,latitude)-vec2(first);
    first.x %= width; // A rounded full turn belongs to column zero.
    if (!gas && !ground) first.y += PlanetSkyHeight/2u;
    uint slot = PlanetFrames[index].State.w / (PlanetLightCellStride * PlanetLightCells);
    uint base = slot * PlanetSkyPixels * 3u;
    light = vec3(0.0); reflection = vec3(0.0);
    if (gas)
    {
        light=PlanetSkySmoothLight(base,first,weight,false,true);
        return;
    }
    vec3 minimumGround=vec3(3.402823466e38),maximumGround=vec3(0.0);
    for (uint corner=0u;corner<4u;++corner)
    {
        uvec2 step=uvec2(corner&1u,corner>>1u);
        uvec2 cell=first+step;
        cell.x%=width;
        vec2 w=mix(vec2(1.0)-weight,weight,vec2(step));
        uint at=base+3u*(cell.y*PlanetSkyWidth+cell.x);
        vec3 incident=PlanetDecodeSkyLight(PlanetSkyValues[at+1u]);
        groundLight+=(w.x*w.y)*incident;
        minimumGround=min(minimumGround,incident);
        maximumGround=max(maximumGround,incident);
        reflection+=(w.x*w.y)*PlanetSkyValues[at+2u].rgb;
    }
    if (ground && !gas) groundSmooth=lessThanEqual(maximumGround-minimumGround,0.05*maximumGround);
    if (any(groundSmooth)) groundLight=mix(groundLight,PlanetSkySmoothLight(base+1u,first,weight,true,false),groundSmooth);
    light=PlanetSkySmoothLight(base,first,weight,ground,false);
}
#include "PlanetViewSource.glsl"
#endif
