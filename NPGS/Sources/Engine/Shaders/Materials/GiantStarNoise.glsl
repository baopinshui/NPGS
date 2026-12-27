#ifndef NPGS_GIANT_STAR_NOISE
#define NPGS_GIANT_STAR_NOISE

// 原作称 PerlinNoise，实际为四维格点值噪声；保留 hash、插值顺序与三次权重。
float GiantStarLatticeValue(vec4 lattice)
{
    // sin/fract 会放大末位差；直视与透镜模块必须按同一顺序计算格点相位。
    precise float phase = lattice.x * 12.9898;
    phase += lattice.y * 78.233;
    phase += lattice.z * 213.765;
    phase += lattice.w * 144.789;
    return 2.0 * fract(sin(phase) * 43758.5453) - 1.0;
}

float GiantStarCubicWeight(float t)
{
    return 3.0 * t * t - 2.0 * t * t * t;
}

float GiantStarNoise(vec4 xyzw)
{

    vec4 p0000 = floor(xyzw);

    float v0000 = GiantStarLatticeValue(vec4(p0000.x,       p0000.y,       p0000.z,       p0000.w      ));
    float v1000 = GiantStarLatticeValue(vec4(p0000.x + 1.0, p0000.y,       p0000.z,       p0000.w      ));
    float v0100 = GiantStarLatticeValue(vec4(p0000.x,       p0000.y + 1.0, p0000.z,       p0000.w      ));
    float v1100 = GiantStarLatticeValue(vec4(p0000.x + 1.0, p0000.y + 1.0, p0000.z,       p0000.w      ));
    float v0010 = GiantStarLatticeValue(vec4(p0000.x,       p0000.y,       p0000.z + 1.0, p0000.w      ));
    float v1010 = GiantStarLatticeValue(vec4(p0000.x + 1.0, p0000.y,       p0000.z + 1.0, p0000.w      ));
    float v0110 = GiantStarLatticeValue(vec4(p0000.x,       p0000.y + 1.0, p0000.z + 1.0, p0000.w      ));
    float v1110 = GiantStarLatticeValue(vec4(p0000.x + 1.0, p0000.y + 1.0, p0000.z + 1.0, p0000.w      ));

    float v0001 = GiantStarLatticeValue(vec4(p0000.x,       p0000.y,       p0000.z,       p0000.w + 1.0));
    float v1001 = GiantStarLatticeValue(vec4(p0000.x + 1.0, p0000.y,       p0000.z,       p0000.w + 1.0));
    float v0101 = GiantStarLatticeValue(vec4(p0000.x,       p0000.y + 1.0, p0000.z,       p0000.w + 1.0));
    float v1101 = GiantStarLatticeValue(vec4(p0000.x + 1.0, p0000.y + 1.0, p0000.z,       p0000.w + 1.0));
    float v0011 = GiantStarLatticeValue(vec4(p0000.x,       p0000.y,       p0000.z + 1.0, p0000.w + 1.0));
    float v1011 = GiantStarLatticeValue(vec4(p0000.x + 1.0, p0000.y,       p0000.z + 1.0, p0000.w + 1.0));
    float v0111 = GiantStarLatticeValue(vec4(p0000.x,       p0000.y + 1.0, p0000.z + 1.0, p0000.w + 1.0));
    float v1111 = GiantStarLatticeValue(vec4(p0000.x + 1.0, p0000.y + 1.0, p0000.z + 1.0, p0000.w + 1.0));

    vec4 pf = fract(xyzw);

    float v000 = v0001 * GiantStarCubicWeight(pf.w) + v0000 * GiantStarCubicWeight(1.0 - pf.w);
    float v100 = v1001 * GiantStarCubicWeight(pf.w) + v1000 * GiantStarCubicWeight(1.0 - pf.w);
    float v010 = v0101 * GiantStarCubicWeight(pf.w) + v0100 * GiantStarCubicWeight(1.0 - pf.w);
    float v110 = v1101 * GiantStarCubicWeight(pf.w) + v1100 * GiantStarCubicWeight(1.0 - pf.w);
    float v001 = v0011 * GiantStarCubicWeight(pf.w) + v0010 * GiantStarCubicWeight(1.0 - pf.w);
    float v101 = v1011 * GiantStarCubicWeight(pf.w) + v1010 * GiantStarCubicWeight(1.0 - pf.w);
    float v011 = v0111 * GiantStarCubicWeight(pf.w) + v0110 * GiantStarCubicWeight(1.0 - pf.w);
    float v111 = v1111 * GiantStarCubicWeight(pf.w) + v1110 * GiantStarCubicWeight(1.0 - pf.w);

    float v00 = v001 * GiantStarCubicWeight(pf.z) + v000 * GiantStarCubicWeight(1.0 - pf.z);
    float v10 = v101 * GiantStarCubicWeight(pf.z) + v100 * GiantStarCubicWeight(1.0 - pf.z);
    float v01 = v011 * GiantStarCubicWeight(pf.z) + v010 * GiantStarCubicWeight(1.0 - pf.z);
    float v11 = v111 * GiantStarCubicWeight(pf.z) + v110 * GiantStarCubicWeight(1.0 - pf.z);

    float v0 = v01 * GiantStarCubicWeight(pf.y) + v00 * GiantStarCubicWeight(1.0 - pf.y);
    float v1 = v11 * GiantStarCubicWeight(pf.y) + v10 * GiantStarCubicWeight(1.0 - pf.y);

    return v1 * GiantStarCubicWeight(pf.x) + v0 * GiantStarCubicWeight(1.0 - pf.x);
}

#endif
