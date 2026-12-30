#ifndef NPGS_WORLD_ORBIT_DEPTH
#define NPGS_WORLD_ORBIT_DEPTH

// Only full-resolution geometry contributes. The guide is drawn after the
// scene, so unlike the foreground cutoff this depth must not include proxies.
#ifdef NPGS_ORBIT_DEPTH_READ
layout(std430, set = 0, binding = 1) readonly buffer WorldOrbitDepthBuffer
#else
layout(std430, set = 1, binding = 17) buffer WorldOrbitDepthBuffer
#endif
{
    uint OrbitDepth[];
};

#ifndef NPGS_ORBIT_DEPTH_READ
bool WorldNeedsOrbitDepth()
{
    // A one-word descriptor disables publication when there are no occluded orbits.
    return OrbitDepth.length() > 1 && !gl_HelperInvocation;
}

void WorldStoreOrbitDepth(float depth)
{
    uint pixel = uint(gl_FragCoord.y) * uint(Scene.Resolution.x) + uint(gl_FragCoord.x);
    // Positive log depth is monotone as uint. Late tests may reject a real
    // surface behind a transparent layer, so keep the nearest solid across draws.
    atomicMin(OrbitDepth[pixel], floatBitsToUint(depth));
}
#endif

#endif
