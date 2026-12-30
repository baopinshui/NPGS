#ifndef NPGS_PLANET_GROUND
#define NPGS_PLANET_GROUND
#include "PlanetGroundGeometry.glsl"
#include "PlanetClimate.glsl"
#include "PlanetLiquidOptics.h"

struct PlanetGroundSample
{
    vec3 Albedo;
    vec3 Normal;
    float Water;
    float Height;
    float Temperature;
    float Sediment; // 河口、近岸沉积的相对浓度先验。
    bool DetailNormal;
};

// 只有实际交点需要表皮。窄频带以局部光束在球面的角宽过滤，不进入求交循环。
vec4 PlanetSurfaceGrain(vec3 body, uint seed, float frequency, float footprint)
{
    const mat3 rotation = mat3(0.36, 0.8, -0.48, -0.8, 0.0, -0.6, -0.48, 0.6, 0.64);
    vec3 offset = vec3(seed & 255u, (seed >> 8u) & 255u, (seed >> 16u) & 255u) / 256.0;
    float width = frequency * footprint;
    vec4 grain = PlanetTerrainNoise((rotation * body) * frequency + offset, seed);
    return exp(-0.95 * width * width) * vec4(frequency * (transpose(rotation) * grain.xyz), grain.w);
}

// 用上一层的起伏偏折下一层的纹理方向。链式求导保留褶皱两侧的明暗差。
vec4 PlanetWarpedGrain(vec3 body, uint seed, float frequency, float footprint, vec4 parent, vec3 drift)
{
    float stretch = sqrt(1.0 + (1.0 / 3.0) * dot(parent.xyz, parent.xyz) * dot(drift, drift));
    vec4 grain = PlanetSurfaceGrain(body + parent.w * drift, seed, frequency, footprint * stretch);
    grain.xyz += dot(grain.xyz, drift) * parent.xyz;
    return grain;
}

// 解析高斯卷积保留细线的积分覆盖，浅谷和河口共享同一条有符号轴。
float PlanetChannelCoverage(float coordinate, float spread, float width)
{
    float inverse = inversesqrt(width * width + spread * spread);
    float x = coordinate * inverse;
    return (width * inverse) * exp(-0.5 * x * x);
}

// 近地风过山脊时增加迎风坡降水。同步行星的低层辐合指向平均星下点。
// 这是固定在地表的气候形态先验；不沿旋转的天气纹理平流地表水系。
vec3 PlanetSurfaceDrainage(uint index, vec3 body, PlanetTerrainSample terrain,
    vec4 detail, vec4 grain, float altitude, float footprint)
{
    PlanetData planet = Planets[index].Surface;
    if (!(planet.Evolution.z > 0.0)) return vec3(0.0);
    vec4 sun = Planets[index].Climate.Substellar;
    vec3 axis = planet.SpinAxis.xyz;
    float latitude = dot(body, axis);
    float jet = 2.0 * smoothstep(0.38, 0.64, abs(latitude)) - 1.0;
    vec3 wind = jet * cross(axis, body) - 0.38 * latitude * (axis - latitude * body);
    float belt = 1.0 - smoothstep(0.07, 0.41, abs(latitude));
    if (sun.w > 0.0)
    {
        float facing = dot(body, sun.xyz);
        wind = sun.xyz - facing * body;
        belt = smoothstep(-0.14, 0.8, facing);
    }
    float climb = dot(wind, terrain.Gradient) * inversesqrt(1.0 + dot(terrain.Gradient, terrain.Gradient));
    float rain = planet.Evolution.z * smoothstep(-0.36, 0.65,
        0.06 + 0.31 * belt + 0.48 * climb + 0.33 * terrain.Fold.w + 0.16 * detail.w);
    vec4 axisField = terrain.Valley + 0.026 * detail + 0.008 * grain;
    vec3 transverse = axisField.xyz - body * dot(body, axisField.xyz);
    float spread = 0.36 * footprint * length(transverse);
    float basin = PlanetChannelCoverage(axisField.w, spread, 0.074);
    float trunk = PlanetChannelCoverage(axisField.w, spread, 0.003 + 0.009 * rain);
    float tributary = PlanetChannelCoverage(detail.w + 0.22 * grain.w + 1.7 * abs(axisField.w),
        0.36 * footprint * length(detail.xyz + 0.22 * grain.xyz), 0.021);
    float river = rain * (trunk + (1.0 - trunk) * 0.64 * basin * tributary);
    float mouth = exp2(-abs(altitude) / 96.0) * (0.22 * rain + 0.65 * rain * basin + 0.13 * river);
    return vec3(rain, river, mouth);
}

// 小型撞击不重复改变大尺度首交点。各频带重新定向，在未分辨前逐渐退出。
float PlanetCraterDetail(vec3 body, uint seed, float footprint, float exposure, inout vec3 slope)
{
    if (!(exposure > 0.0)) return 0.0;
    const mat3 rotation = mat3(0.36, 0.8, -0.48, -0.8, 0.0, -0.6, -0.48, 0.6, 0.64);
    float frequency = 24.0;
    float impact = 0.0;
    mat3 transform = rotation;
    for (uint band = 0u; band < 5u; ++band)
    {
        float width = 8.0 * frequency * footprint;
        if (width > 4.0) break;
        float weight = exposure * exp(-0.5 * width * width);
        vec4 site = PlanetImpactSite(transform * body, frequency, vec3(0.317, 0.721, 0.13),
            seed + 77003u * (band + 1u), 0.0);
        impact += weight * site.w;
        slope += (0.058 * weight / frequency) * (transpose(transform) * site.xyz);
        transform = rotation * transform;
        frequency *= 2.32;
    }
    return impact;
}

// 中槽与双脊用同一个紧支撑剖面。光束将半宽展宽时同步降低峰值。
float PlanetIceFault(vec3 body, vec4 fault, uint seed, float footprint, inout vec3 slope)
{
    float cell = floor(fault.w + 0.5);
    uint key = PlanetTerrainHash(uint(int(cell)) ^ seed);
    float offset = (float(key & 255u) - 127.5) * (0.36 / 255.0);
    float width = 0.027 + (0.062 / 255.0) * float((key >> 8u) & 255u);
    vec3 gradient = fault.xyz - body * dot(body, fault.xyz);
    float variance = 0.24 * footprint * footprint * dot(gradient, gradient);
    float radius = sqrt(width * width + variance);
    float x = (fault.w - cell - offset) / radius;
    float cap = max(0.0, 1.0 - x*x);
    float response = (width / radius) * (1.0 - smoothstep(0.11, 0.31, radius));
    float pitch = (2.0 * x) * (13.0 - 40.0 * x*x) * cap * cap;
    slope += 0.023 * response * pitch * gradient * inversesqrt(1.0 + dot(gradient, gradient));
    return response * (10.0 * x*x - 1.0) * cap * cap * cap;
}

// 冰壳只用自身的应力、裂缝和碎块场。深海不需要构造被覆盖的岩面。
vec3 PlanetIceCrust(vec3 body, uint seed, vec4 evolution, float footprint, out vec3 slope)
{
    vec4 plate = PlanetSurfaceGrain(body, seed ^ 0x918cf721u, 4.2, footprint);
    vec4 shear = PlanetWarpedGrain(body, seed ^ 0xf53427c5u, 13.8, footprint,
        plate, vec3(-0.039, 0.027, 0.048));
    vec4 splinter = PlanetWarpedGrain(body, seed ^ 0xb642a8fdu, 71.0, footprint,
        shear, vec3(0.016, 0.008, -0.019));
    vec4 shard = vec4(0.0);
    if (footprint < 0.009)
        shard = PlanetWarpedGrain(body, seed ^ 0x427315a9u, 427.0, footprint,
            splinter, vec3(0.0039, -0.0021, 0.0020));
    uint hash = PlanetTerrainHash(seed ^ 0x9b3c5d71u);
    vec3 across = normalize(vec3(hash & 255u, (hash >> 8u) & 255u, (hash >> 16u) & 255u) - 127.5);
    vec3 pole = abs(across.z) < 0.85 ? vec3(0,0,1) : vec3(1,0,0);
    vec3 second = 0.28 * across + 0.96 * normalize(cross(across, pole));
    vec4 rift = vec4(across, dot(body, across)) + 0.09 * plate + 0.009 * shear;
    vec4 fault = vec4(second, dot(body, second)) + 0.06 * shear + 0.002 * splinter;
    vec3 fractured = vec3(0.0);
    float younger = smoothstep(-0.32, 0.55, plate.w - 0.38 * shear.w + 0.68 * evolution.y);
    float groove = PlanetIceFault(body, 5.6 * rift, seed, footprint, fractured);
    groove += 0.84 * PlanetIceFault(body, 9.1 * fault, seed ^ 0x58d328abu, footprint, fractured);
    vec4 splay = 14.2 * rift - 21.6 * fault + 0.15 * splinter + 0.022 * shard;
    float broken = smoothstep(-0.36, 0.28, shear.w + 0.75 * splinter.w);
    groove += 0.71 * broken * PlanetIceFault(body, splay, seed ^ 0x5337a0d3u, footprint, fractured);
    float strength = 0.28 + 0.72 * younger;
    float scars = PlanetCraterDetail(body, seed, footprint,
        PlanetImpactExposure(evolution) * (0.54 - 0.48 * younger), fractured);
    vec3 tint = mix(vec3(0.96, 0.968, 0.98), vec3(0.66, 0.80, 0.91), younger);
    tint *= (1.0 + 0.15 * shear.w + 0.18 * splinter.w + 0.14 * shard.w)
        * max(0.11, 1.0 + 0.72 * strength * groove + 0.42 * scars);
    slope = strength * fractured + 0.00076 * splinter.xyz + 0.00013 * shard.xyz;
    return tint;
}

void PlanetRockCover(uint index, vec3 body, PlanetTerrainSample terrain, float footprint,
    float altitude, out float sediment, out float vegetation, inout vec3 albedo, inout vec3 slope)
{
    PlanetData planet = Planets[index].Surface;
    vec4 detail = PlanetWarpedGrain(body, planet.State.z ^ 0xa5f0768du, 54.0, footprint,
        terrain.Fold, vec3(-0.022, 0.046, 0.063));
    vec4 grain = PlanetWarpedGrain(body, planet.State.z ^ 0x76ed2951u, 224.0, footprint,
        detail, vec3(0.0043, -0.0054, 0.0036));
    vec4 gravel = vec4(0.0);
    if (footprint < 0.004)
        gravel = PlanetWarpedGrain(body, planet.State.z ^ 0x73ce3109u, 953.0, footprint,
            grain, vec3(0.0012, 0.00094, -0.0015));
    vec3 drainage = PlanetSurfaceDrainage(index, body, terrain, detail, grain, altitude, footprint);
    sediment = drainage.z;
    float fresh = planet.Evolution.x > 0.0 ? 1.0 - terrain.AgeGyr / planet.Evolution.x : 0.0;
    vec4 strata = detail + 0.24 * grain + 0.055 * gravel;
    vec3 transverse = strata.xyz - body * dot(body, strata.xyz);
    float weight = inversesqrt(1.0 + 2.5 * footprint * footprint * dot(transverse, transverse));
    vec4 scarp = weight * PlanetTerrainFold(strata, 10.0 * weight * weight);
    float rugged = smoothstep(0.28, 1.16, terrain.Ridge + 0.45 * scarp.w + 0.23 * grain.w);
    float flow = smoothstep(0.31, 0.46, fresh - 0.18 * terrain.Valley.w
        + 0.18 * detail.w + 0.092 * grain.w + 0.064 * gravel.w) * (1.0 - 0.76 * planet.Evolution.z);
    float wetSoil = drainage.x + 0.85 * drainage.y;
    vegetation = planet.Evolution.w * smoothstep(0.07, 0.63, wetSoil)
        * (1.0 - 0.77 * rugged) * (1.0 - flow);
    vec3 mineral = mix(vec3(0.80, 0.85, 0.93), vec3(1.23, 1.08, 0.90),
        smoothstep(-0.74, 0.66, terrain.Fold.w + 0.19 * detail.w));
    mineral = mix(mineral, vec3(0.41, 0.46, 0.55), 0.26 * fresh + 0.74 * flow);
    slope += 0.048 * terrain.ImpactSlope;
    float impact = terrain.Impact + PlanetCraterDetail(body, planet.State.z, footprint,
        terrain.Exposure, slope);
    float tone = 1.0 + 0.18 * detail.w + 0.19 * grain.w + 0.16 * gravel.w
        + 0.24 * scarp.w + 0.17 * rugged;
    float patina = max(0.19, 1.0 + 0.63 * impact + 2.53 * max(impact, 0.0));
    float moisture = 1.0 - (0.24 * drainage.x + 0.53 * drainage.y);
    albedo *= mineral * (tone * patina * moisture);
    float incision = (0.30 + 0.70 * rugged) * (1.0 - 0.67 * flow);
    slope += incision * (0.00078 * scarp.xyz + 0.00029 * grain.xyz + 0.000083 * gravel.xyz);
}

vec3 PlanetLandAlbedo(uint index, PlanetGroundClimate climate, vec3 bed, float vegetation)
{
    vec3 albedo = bed;
    if (vegetation > 0.0)
    {
        float growth = vegetation * smoothstep(260.0, 283.0, climate.Temperature)
            * (1.0 - smoothstep(312.0, 339.0, climate.Temperature));
        albedo *= mix(vec3(1.0), vec3(0.22, 0.63, 0.31), growth);
    }
    if (climate.Snow > 0.0)
        albedo = mix(albedo, PlanetSnowAlbedo(index, bed), climate.Snow);
    return albedo;
}

PlanetGroundSample PlanetReadGround(uint index, vec3 radial, float geometryFootprint, float footprint)
{
    PlanetData planet = Planets[index].Surface;
    PlanetFrame frame = PlanetFrames[index];
    PlanetFrame inverseFrame = frame;
    inverseFrame.SurfaceRotation.yw = -inverseFrame.SurfaceRotation.yw;
    vec3 bodyRadial, bodyLow;
    PlanetWorldWaveVector(planet, inverseFrame, radial, bodyRadial, bodyLow);
    bodyRadial += bodyLow;
    PlanetGroundSample result;
    result.Height = 0.0;
    result.Sediment = 0.0;
    bool hasTerrain = planet.Terrain.x > 0.0;
    bool hasOcean = planet.Ocean.x > 0.0;
    float wet = hasOcean ? planet.Terrain.w : 0.0;
    float waterDepth = planet.Ocean.x;
    float edgeWidth = 0.0;
    float heightWidth = 0.0;
    float thermalWidth;
    PlanetGroundClimate climate = PlanetSeaLevelClimate(index, bodyRadial, footprint, thermalWidth);
    PlanetTerrainSample terrain;
#ifdef NPGS_PLANET_SURFACE_PREPARE
    bool plate = hasTerrain && planet.Geology.x > 0.0;
    vec4 broad = plate ? PlanetContinentField(bodyRadial, planet.State.z) : vec4(0.0);
    float band = exp(-0.5 * (1.3 * geometryFootprint) * (1.3 * geometryFootprint));
    bool deep = false;
    if (plate && hasOcean && climate.Condensed == 1.0)
    {
        // 首交和投影保持原精度。岸线足迹半宽不超过地形梯度上界乘角宽。
        float upper = PlanetTerrainBroadUpper(broad.w, planet.Geology, band);
        float depth = planet.Terrain.z - (planet.Terrain.x * upper - planet.Terrain.y);
        float slope = planet.Terrain.x * PlanetTerrainDerivativeBounds(planet.Geology, planet.Evolution).x;
        float width = max(0.25, slope * footprint);
        // 只省去没有裸底、且整段已进入深水光学常量分支的海床求值。
        float margin = 0.00004 * (abs(planet.Terrain.z) + abs(planet.Terrain.y)
            + abs(planet.Terrain.x * upper) + width);
        deep = planet.TerrainBounds.z * (depth - width - margin) > 1400.0;
    }
    if (deep)
    {
        // 直接表面层只对海面着色，首交深度取自独立的 PlanetTraceTerrain。
        result.Height = planet.Terrain.z;
        waterDepth = 1400.0;
        wet = 1.0;
    }
    else
#endif
    if (hasTerrain)
    {
        // 高度和首交使用同一频带。斜视时只扩大覆盖和材质滤波的足迹。
#ifdef NPGS_PLANET_SURFACE_PREPARE
        terrain = PlanetTerrainEnvelope(bodyRadial, planet.State.z, geometryFootprint,
            planet.Geology, planet.Evolution, broad, band);
        terrain = PlanetResolveShelf(terrain, bodyRadial, planet.State.z);
#else
        terrain = PlanetTerrainSurface(bodyRadial, planet.State.z, geometryFootprint, planet.Geology, planet.Evolution);
#endif
        result.Height = planet.Terrain.x * terrain.Height - planet.Terrain.y;
        heightWidth = max(0.25, length(terrain.Gradient) * planet.Terrain.x * footprint);
        if (hasOcean)
        {
            // 岸线和水柱取同一段足迹。水负载只作用于湿区，干侧中心延长至水侧再截取。
            float depth = planet.Terrain.z - result.Height;
            wet = smoothstep(-heightWidth, heightWidth, depth);
            waterDepth = planet.TerrainBounds.z * depth;
            edgeWidth = planet.TerrainBounds.z * heightWidth;
            if (depth > 0.0) result.Height = planet.Terrain.z - waterDepth;
        }
    }

    float surfaceHeight = hasOcean ? max(result.Height, planet.Terrain.z) : result.Height;
    climate = PlanetSurfaceClimate(index, climate, thermalWidth, surfaceHeight, heightWidth, wet);
    result.Temperature = climate.Temperature;
    // 互斥面积依次为露陆、海冰、液体、余下的裸底。各自的光学计算不再乘面积。
    float dry = 1.0 - wet;
    float frozen = wet * climate.Frozen;
    result.Water = wet * (climate.Condensed - climate.Frozen);
    float exposed = wet * (1.0 - climate.Condensed);
    bool reflect = PlanetHasWaterReflection(planet);
    bool diffuseWater = result.Water > 0.0 && !reflect;
    vec3 bed = planet.Ground.rgb;
    vec3 rockSlope = vec3(0.0);
    float vegetation = 0.0;
    if (hasTerrain && (dry > 0.0 || exposed > 0.0 || (diffuseWater && waterDepth - edgeWidth < 1400.0)))
    {
        rockSlope = (planet.Terrain.x / planet.Shape.x) * terrain.Gradient;
        PlanetRockCover(index, bodyRadial, terrain, footprint, result.Height - planet.Terrain.z,
            result.Sediment, vegetation, bed, rockSlope);
        bed = clamp(bed, vec3(0.0), vec3(1.0));
    }

    vec3 land = dry > 0.0 ? PlanetLandAlbedo(index, climate, bed, vegetation) : vec3(0.0);
    bool icy = planet.State.x == 2u || planet.State.x == 12u;
    float crust = icy ? 1.0 - smoothstep(246.0, 275.0, climate.Temperature) : 0.0;
    float ice = dry * crust + frozen;
    vec3 iceAlbedo = vec3(0.0);
    vec3 iceSlope = vec3(0.0);
    if (ice > 0.0)
    {
        vec3 tint = PlanetIceCrust(bodyRadial, planet.State.z, planet.Evolution, footprint, iceSlope);
        iceAlbedo = clamp(Planets[index].Climate.IceOptics.rgb * tint, vec3(0.0), vec3(1.0));
        land = mix(land, clamp(land * tint, vec3(0.0), vec3(1.0)), crust);
    }
    result.Albedo = dry * land + frozen * iceAlbedo + exposed * bed;
    vec3 bodySlope = dry * rockSlope + ice * iceSlope;
    if (diffuseWater)
    {
        vec3 liquid = PlanetLiquidAlbedo(uint(planet.Chemistry.w), planet.Ocean.z,
            waterDepth, edgeWidth, bed, result.Sediment, planet.Evolution.w);
        result.Albedo += result.Water * liquid;
    }
    else if (reflect && result.Water > 0.0 && result.Water < 1.0)
    {
        // 镜面路径由光照和云通量消费者在外层乘一次非液体面积。
        float matte = dry + frozen + exposed;
        result.Albedo /= matte;
        bodySlope /= matte;
    }
    result.DetailNormal = hasTerrain || ice > 0.0;
    if (result.DetailNormal)
    {
        vec3 gradient, gradientLow;
        bodySlope -= bodyRadial * dot(bodySlope, bodyRadial);
        PlanetWorldWaveVector(planet, frame, bodySlope, gradient, gradientLow);
        result.Normal = PlanetSurfaceNormal(planet, radial - (gradient + gradientLow));
    }
    else result.Normal = PlanetSurfaceNormal(planet, radial);
    return result;
}

float PlanetWaterCoverage(uint index, vec3 radial)
{
    return PlanetReadGround(index, radial, 0.0, 0.0).Water;
}
#endif
