#ifndef NPGS_DENSE_STAR_SURFACE
#define NPGS_DENSE_STAR_SURFACE

// 原单洞 DensestarColor 的表面温度纹理，共用于目录中子星和强场表面。
vec3 DenseStarTexturePosition(vec3 position, float rotation)
{
    vec3 p = normalize(position);
    float c = cos(rotation), s = sin(rotation);
    p.xz = mat2(c, s, -s, c) * p.xz;
    return p * 4.0;
}

float DenseStarTemperatureFactor(vec3 position, float time, float rotation, sampler3D noiseTexture)
{
    vec3 p = DenseStarTexturePosition(position, rotation);
    p += vec3(sin(time * 0.01) * 2.0, cos(time * 0.01) * 2.0, 0.0);
    float sum = 0.0, amplitude = 1.0;
    for (int i = 0; i < 3; ++i)
    {
        vec3 cell = floor(p), u = fract(p);
        float noise = 2.0 * textureLod(noiseTexture,
            (mod(cell, 128.0) + u * u * (3.0 - 2.0 * u) + 0.5) / 128.0, 0.0).r - 1.0;
        sum += amplitude * noise;
        p += 1.4 * sum * vec3(0.7, 0.6, 1.3);
        amplitude *= 0.74;
        p *= 4.0;
    }
    return clamp(sum * 0.2 + 0.8, 0.5, 1.5);
}
#endif
