#include "WorldSky_data.glsl"

// 世界调度持有颜色、参考能量与跨域信息；局部传播只更新本对象的输出。
struct WorldOpticalState
{
    vec4 Event;
    vec4 EventLow;
    vec4 Momentum;
    vec3 Radiance;
    vec3 Transmittance;
    float ObserverEnergy;
    int Status;
    int Crossings;
    int FirstObject;
    uint ObservationSystem;
    vec4 PathTurn;
    ivec4 Topology; // 宇宙偏移、空间侧、能量符号、源像素方向跨度的 float 位模式。
};

struct WorldFlatState
{
    vec4 Origin;
    vec4 OriginLow;
    vec4 Momentum;
};

// 热调度字段独立于三组四维平直光线；筛选不再跨 64 字节记录读取。
struct WorldContinuationState
{
    bool FlatValid;
    int Domain;
    int DepartedDomain;
    int Kind;
};

layout(std430, set = 1, binding = 12) buffer WorldOpticalBuffer
{
    uvec4 OpticalWords[];
};

uint WorldOpticalPlane(uint plane, uint index)
{
    return plane * (uint(OpticalWords.length()) / 8u) + index;
}

void StoreOpticalEvent(uint index, vec4 value)
{
    OpticalWords[WorldOpticalPlane(0u, index)] = floatBitsToUint(value);
}

void StoreOpticalEventLow(uint index, vec4 value)
{
    OpticalWords[WorldOpticalPlane(1u, index)] = floatBitsToUint(value);
}

void StoreOpticalMomentum(uint index, vec4 value)
{
    OpticalWords[WorldOpticalPlane(2u, index)] = floatBitsToUint(value);
}

void StoreOpticalRadiance(uint index, vec3 value)
{
    OpticalWords[WorldOpticalPlane(3u, index)].xyz = floatBitsToUint(value);
}

void StoreOpticalTransmittance(uint index, vec3 value)
{
    OpticalWords[WorldOpticalPlane(4u, index)].xyz = floatBitsToUint(value);
}

void StoreOpticalObserverEnergy(uint index, float value)
{
    OpticalWords[WorldOpticalPlane(3u, index)].w = floatBitsToUint(value);
}

void StoreOpticalStatus(uint index, int value)
{
    OpticalWords[WorldOpticalPlane(4u, index)].w = uint(value);
}

void StoreOpticalCrossings(uint index, int value)
{
    OpticalWords[WorldOpticalPlane(5u, index)].x = uint(value);
}

void StoreOpticalFirstObject(uint index, int value)
{
    OpticalWords[WorldOpticalPlane(5u, index)].y = uint(value);
}

// Plane 5.z holds the pending flat segment minimum width, then the terminal sky arc width.
// The segment is consumed before local propagation and before terminal sky filtering.
void StoreOpticalSegmentWidth(uint index, float width)
{
    OpticalWords[WorldOpticalPlane(5u, index)].z = floatBitsToUint(width);
}

float LoadOpticalSegmentWidth(uint index)
{
    return uintBitsToFloat(OpticalWords[WorldOpticalPlane(5u, index)].z);
}

void StoreOpticalSkyArcWidth(uint index, float width)
{
    OpticalWords[WorldOpticalPlane(5u, index)].z = floatBitsToUint(width);
}

float LoadOpticalSkyArcWidth(uint index)
{
    return uintBitsToFloat(OpticalWords[WorldOpticalPlane(5u, index)].z);
}

void StoreOpticalObservationSystem(uint index, uint system)
{
    OpticalWords[WorldOpticalPlane(5u, index)].w = system;
}

void StoreOpticalPathTurn(uint index, vec4 value)
{
    OpticalWords[WorldOpticalPlane(6u, index)] = floatBitsToUint(value);
}

void StoreOpticalTopology(uint index, ivec4 value)
{
    OpticalWords[WorldOpticalPlane(7u, index)] = uvec4(value);
}

WorldOpticalState LoadWorldOptical(uint index)
{
    WorldOpticalState value;
    value.Event = uintBitsToFloat(OpticalWords[WorldOpticalPlane(0u, index)]);
    value.EventLow = uintBitsToFloat(OpticalWords[WorldOpticalPlane(1u, index)]);
    value.Momentum = uintBitsToFloat(OpticalWords[WorldOpticalPlane(2u, index)]);
    value.Radiance = uintBitsToFloat(OpticalWords[WorldOpticalPlane(3u, index)].xyz);
    value.Transmittance = uintBitsToFloat(OpticalWords[WorldOpticalPlane(4u, index)].xyz);
    value.ObserverEnergy = uintBitsToFloat(OpticalWords[WorldOpticalPlane(3u, index)].w);
    value.Status = int(OpticalWords[WorldOpticalPlane(4u, index)].w);
    value.Crossings = int(OpticalWords[WorldOpticalPlane(5u, index)].x);
    value.FirstObject = int(OpticalWords[WorldOpticalPlane(5u, index)].y);
    value.ObservationSystem = OpticalWords[WorldOpticalPlane(5u, index)].w;
    value.PathTurn = uintBitsToFloat(OpticalWords[WorldOpticalPlane(6u, index)]);
    value.Topology = ivec4(OpticalWords[WorldOpticalPlane(7u, index)]);
    return value;
}

void StoreWorldOptical(uint index, WorldOpticalState value)
{
    StoreOpticalEvent(index, value.Event);
    StoreOpticalEventLow(index, value.EventLow);
    StoreOpticalMomentum(index, value.Momentum);
    StoreOpticalRadiance(index, value.Radiance);
    StoreOpticalTransmittance(index, value.Transmittance);
    StoreOpticalObserverEnergy(index, value.ObserverEnergy);
    StoreOpticalStatus(index, value.Status);
    StoreOpticalCrossings(index, value.Crossings);
    StoreOpticalFirstObject(index, value.FirstObject);
    StoreOpticalObservationSystem(index, value.ObservationSystem);
    StoreOpticalPathTurn(index, value.PathTurn);
    StoreOpticalTopology(index, value.Topology);
}

void StoreOpticalWidth(uint index, int value)
{
    OpticalWords[WorldOpticalPlane(7u, index)].w = uint(value);
}

layout(std430, set = 1, binding = 13) buffer WorldContinuationBuffer
{
    WorldContinuationState Continuation[];
};
layout(std430, set = 1, binding = 18) buffer WorldFlatBuffer
{
    WorldFlatState FlatLines[];
};
struct WorldCoarseSample
{
    WorldOpticalState Optical;
    ivec4 Route; // 出口所属域、首域、跨域数、局部方法；不含平直段光源。
};
layout(std430, set = 1, binding = 14) buffer WorldCoarseBuffer
{
    WorldCoarseSample Coarse[];
};
layout(push_constant) uniform WorldTileArgs
{
    uvec2 TileOrigin;
    uint TileWidth;
    uint Sampling; // 0 完整分辨率，1 粗采样，2 复用并补算。
    uvec2 CoarseOrigin;
    uint CoarseWidth;
    uint Domain;
} Tile;

bool WorldHierarchicalGrid() { return (Tile.Domain & 0x80000000u) != 0u; }
bool WorldThreeGridLevels() { return (Tile.Domain & 0x04000000u) != 0u; }
uint WorldParentStride() { return (Tile.Domain >> 8u) & 255u; }

uint WorldGridStride()
{
    uint stride = Tile.Domain & 255u;
    return stride != 0u ? stride : WorldCoarseStride();
}

uint WorldGridArea(uint stride)
{
    uvec2 grid=(uvec2(Scene.Resolution)+stride-1u)/stride;
    return grid.x*grid.y;
}

uint WorldCoarseBase(uint stride)
{
    if (WorldThreeGridLevels())
        return stride==2u ? 0u : WorldGridArea(2u)+(stride==8u ? WorldGridArea(4u) : 0u);
    return WorldHierarchicalGrid() && stride==WorldParentStride() ? WorldGridArea(2u) : 0u;
}

uint WorldResidualQueue(uint stride)
{
    return WorldThreeGridLevels() ? WorldCoarseBase(8u)+WorldGridArea(8u) : WorldGridArea(stride);
}

#ifndef NPGS_SKY_COMPUTE
layout(location = 0) out vec4 FragColor;

uint WorldRayIndex()
{
    uvec2 pixel = uvec2(gl_FragCoord.xy) - Tile.TileOrigin;
    return pixel.y * Tile.TileWidth + pixel.x;
}
#endif

WorldRay ReadWorldRay(uint index)
{
    WorldOpticalState optical = LoadWorldOptical(index);
    WorldContinuationState continuation = Continuation[index];
    WorldFlatState flatLine = WorldFlatState(vec4(0.0), vec4(0.0), vec4(0.0));
    if (continuation.FlatValid) flatLine = FlatLines[index];
    WorldRay ray;
    ray.Event = optical.Event;
    ray.EventLow = optical.EventLow;
    ray.Momentum = optical.Momentum;
    ray.Radiance = optical.Radiance;
    ray.Transmittance = optical.Transmittance;
    ray.ObserverEnergy = optical.ObserverEnergy;
    ray.Status = optical.Status;
    ray.Crossings = optical.Crossings;
    ray.FirstObject = optical.FirstObject;
    ray.ObservationSystem = WorldObservationSystem = optical.ObservationSystem;
    ray.UniverseOffset = optical.Topology.x;
    ray.SpaceSide = optical.Topology.y;
    ray.EnergySign = optical.Topology.z;
    ray.SourceAngularWidth = intBitsToFloat(optical.Topology.w);
    ray.PathTurn = optical.PathTurn;
    WorldSourceAngularWidth = ray.SourceAngularWidth;
    ray.FlatLine.Origin = flatLine.Origin;
    ray.FlatLine.OriginLow = flatLine.OriginLow;
    ray.FlatLine.Momentum = flatLine.Momentum;
    ray.FlatLine.Valid = continuation.FlatValid;
    return ray;
}

WorldRay ReadWorldSkyRay(uint index)
{
    WorldRay ray = ReadWorldRay(index);
    if (CatalogHeader.z == 2u || ray.UniverseOffset != 0)
    {
        // 仅天空消费的临时视图移到固定锚点；保存的传播出口仍是真实物理事件。
        ray.Event = Scene.CameraEvent;
        ray.Event.w = Scene.FrameTime;
        ray.EventLow = vec4(0.0);
        ray.FlatLine.Valid = false;
    }
    return ray;
}

void WriteWorldRay(uint index, WorldRay ray, int domain, int departedDomain)
{
    StoreWorldOptical(index, WorldOpticalState(ray.Event, ray.EventLow, ray.Momentum, ray.Radiance, ray.Transmittance,
        ray.ObserverEnergy, ray.Status, ray.Crossings, ray.FirstObject, ray.ObservationSystem, ray.PathTurn,
        ivec4(ray.UniverseOffset, ray.SpaceSide, ray.EnergySign, floatBitsToInt(ray.SourceAngularWidth))));
    if (ray.FlatLine.Valid)
        FlatLines[index] = WorldFlatState(ray.FlatLine.Origin, ray.FlatLine.OriginLow, ray.FlatLine.Momentum);
    int kind = WorldDomainKind(domain);
    Continuation[index] = WorldContinuationState(ray.FlatLine.Valid, domain, departedDomain, kind);
#ifdef NPGS_WORLD_QUEUE_WRITE
    WorldQueueLocal(kind);
#endif
}

