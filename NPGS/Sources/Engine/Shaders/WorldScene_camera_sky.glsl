// 相机在唯一的匀速单洞域内，出口只接天空盒。
// 粗采样保留整个出口供重建，完整分辨率只需动量、辐射、接收能量和拓扑。
bool WorldSingleSky()
{
    return (Tile.Domain & 0x02000000u) != 0u;
}

void StoreWorldBackground(uint index, WorldOpticalState value)
{
    StoreOpticalMomentum(index, value.Momentum);
    OpticalWords[WorldOpticalPlane(3u, index)] = floatBitsToUint(vec4(value.Radiance, value.ObserverEnergy));
    OpticalWords[WorldOpticalPlane(4u, index)] = uvec4(floatBitsToUint(value.Transmittance), uint(value.Status));
    StoreOpticalTopology(index, value.Topology);
}

WorldRay ReadWorldBackground(uint index)
{
    WorldRay ray;
    vec4 radiance = uintBitsToFloat(OpticalWords[WorldOpticalPlane(3u, index)]);
    uvec4 transmission = OpticalWords[WorldOpticalPlane(4u, index)];
    ivec4 topology = ivec4(OpticalWords[WorldOpticalPlane(7u, index)]);
    ray.Momentum = uintBitsToFloat(OpticalWords[WorldOpticalPlane(2u, index)]);
    ray.Radiance = radiance.rgb;
    ray.ObserverEnergy = radiance.w;
    ray.Transmittance = uintBitsToFloat(transmission.xyz);
    ray.Status = int(transmission.w);
    ray.UniverseOffset = topology.x;
    ray.SpaceSide = topology.y;
    ray.EnergySign = topology.z;
    ray.Crossings = 1;
    return ray;
}
