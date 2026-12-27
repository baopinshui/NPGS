#ifndef NPGS_PLANET_CLOUD_NOISE
#define NPGS_PLANET_CLOUD_NOISE
layout(set=1,binding=11) uniform sampler3D PlanetCloudNoiseTexture;
float PlanetCloudNoise(vec3 position, uint seed)
{
    vec3 cell = floor(position);
    vec3 f = position - cell;
    vec3 weight = f*f*f*(f*(6.0*f-15.0)+10.0);
    uvec3 offset = uvec3(seed, seed >> 7u, seed >> 14u) & uvec3(127u);
    vec3 uv = (cell + vec3(offset) + weight + 0.5) / 128.0;
    return 2.0 * textureLod(PlanetCloudNoiseTexture, uv, 0.0).r - 1.0;
}
#endif
