#ifndef NPGS_PLANET_CLOUD_NOISE
#define NPGS_PLANET_CLOUD_NOISE
layout(set=1,binding=11) uniform sampler3D PlanetCloudNoiseTexture;
vec2 PlanetCloudNoisePair(vec3 position, uint seed)
{
    vec3 cell = floor(position);
    vec3 f = position - cell;
    vec3 weight = f*f*f*(f*(6.0*f-15.0)+10.0);
    uvec3 offset = uvec3(seed, seed >> 7u, seed >> 14u) & uvec3(127u);
    vec3 uv = (cell + vec3(offset) + weight + 0.5) / 128.0;
    return 2.0 * textureLod(PlanetCloudNoiseTexture, uv, 0.0).rg - 1.0;
}

float PlanetCloudNoise(vec3 position,uint seed)
{
    return PlanetCloudNoisePair(position,seed).x;
}

// Cubic interpolation on the shared random lattice. Two independent pairs
// give a three-dimensional displacement and an independent moisture signal.
const mat3 PlanetWeatherTurn=mat3(0.0,0.8,0.6, -0.8,0.36,-0.48, -0.6,-0.48,0.64);
const vec3 PlanetWeatherOffset=vec3(41.0,79.0,29.0)/128.0;

vec3 PlanetWeatherOrigin(uint key)
{
    return vec3(uvec3(key,key>>10u,key>>20u)&1023u)*(61.0/1024.0);
}

vec3 PlanetWeatherUV(vec3 p)
{
    vec3 f=fract(p);
    return (floor(p)+f*f*(3.0-2.0*f)+0.5)/128.0;
}

vec4 PlanetWeatherWarp(vec3 p)
{
    vec3 uv=PlanetWeatherUV(p);
    return vec4(textureLod(PlanetCloudNoiseTexture,uv,0.0).rg,
        textureLod(PlanetCloudNoiseTexture,uv+PlanetWeatherOffset,0.0).rg)-0.5;
}

float PlanetWeatherValue(vec3 p)
{
    return textureLod(PlanetCloudNoiseTexture,PlanetWeatherUV(p),0.0).x-0.5;
}

float PlanetWeatherFbm(vec3 p)
{
    float density=0.53*PlanetWeatherValue(p);
    p=2.07*(PlanetWeatherTurn*p)+11.0;
    density+=0.266*PlanetWeatherValue(p);
    p=2.01*(PlanetWeatherTurn*p)+13.0;
    density+=0.135*PlanetWeatherValue(p);
    return density+0.069*PlanetWeatherValue(2.08*(PlanetWeatherTurn*p));
}

// Decompose the two 16-bit uniforms at a lattice vertex into four bytes.
// The filtered value field and the carrier phases use the same resource.
vec4 PlanetWeatherRandom(ivec3 node)
{
    vec2 pair=round(texelFetch(PlanetCloudNoiseTexture,node&127,0).rg*65535.0)/256.0;
    return vec4(floor(pair),256.0*fract(pair))*(1.0/255.0);
}
#endif
