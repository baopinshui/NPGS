#ifndef NPGS_PLANET_TERRAIN
#define NPGS_PLANET_TERRAIN

#ifdef __cplusplus
#include <glm/glm.hpp>
#include <cstdint>
namespace Npgs::PlanetTerrain
{
using uint = std::uint32_t;
using glm::vec3;
using glm::vec4;
using glm::vec2;
using glm::ivec3;
using glm::mat3;
using glm::floor;
using glm::dot;
using glm::sqrt;
using glm::abs;
using glm::max;
using glm::min;
using glm::exp;
using glm::transpose;
using glm::clamp;
#define PLANET_TERRAIN_INLINE inline
#else
#define PLANET_TERRAIN_INLINE
#endif

PLANET_TERRAIN_INLINE uint PlanetTerrainHash(uint value)
{
    value ^= value >> 16u;
    value *= 0x7feb352du;
    value ^= value >> 15u;
    value *= 0x846ca68bu;
    return value ^ (value >> 16u);
}

// C2值噪声及解析梯度；球面直接采样3D场，没有经纬接缝或极点。
PLANET_TERRAIN_INLINE vec4 PlanetTerrainNoiseCell(vec3 position, uint seed, ivec3 cellOffset)
{
    ivec3 cell = ivec3(floor(position));
    vec3 f = position - vec3(cell);
    vec3 w = f * f * f * (f * (f * 6.0f - 15.0f) + 10.0f);
    vec3 dw = 30.0f * f * f * (f * (f - 2.0f) + 1.0f);
    // Interpolate the same eight lattice values by axis. The x differences
    // also supply the analytic x derivative; no eight repeated 3D products.
    vec4 values, slopes;
    for (int corner = 0; corner < 4; ++corner)
    {
        ivec3 vertex = cell + cellOffset + ivec3(0, corner & 1, corner >> 1);
        uint yz = uint(vertex.y) * 0xd8163841u ^ uint(vertex.z) * 0xcb1ab31fu ^ seed;
        uint h0 = PlanetTerrainHash(uint(vertex.x) * 0x8da6b343u ^ yz);
        uint h1 = PlanetTerrainHash(uint(vertex.x + 1) * 0x8da6b343u ^ yz);
        float a = float(h0 >> 8u) * (2.0f / 16777215.0f) - 1.0f;
        float b = float(h1 >> 8u) * (2.0f / 16777215.0f) - 1.0f;
        slopes[corner] = b - a;
        values[corner] = a + w.x * slopes[corner];
    }
    float y0 = values.x + w.y * (values.y - values.x);
    float y1 = values.z + w.y * (values.w - values.z);
    float x0 = slopes.x + w.y * (slopes.y - slopes.x);
    float x1 = slopes.z + w.y * (slopes.w - slopes.z);
    float dy0 = values.y - values.x, dy1 = values.w - values.z;
    vec3 gradient = dw * vec3(x0 + w.z * (x1 - x0),
        dy0 + w.z * (dy1 - dy0), y1 - y0);
    return vec4(gradient, y0 + w.z * (y1 - y0));
}

PLANET_TERRAIN_INLINE vec4 PlanetTerrainNoise(vec3 position, uint seed)
{
    return PlanetTerrainNoiseCell(position, seed, ivec3(0));
}

// 陆架细节、导数界和相机判空共用频率与振幅。残余界仅适用于分异地壳。
const float PlanetResidualBound = 0.2375166f / (1.0f - 0.48f);
const float PlanetShelfFrequency = 128.0f;
const float PlanetShelfStrength = 0.49f;
const float PlanetShelfFilter = 0.95f;

struct PlanetTerrainSample
{
    float Height;
    vec3 Gradient;
    float AgeGyr;
    float Exposure;
    float Impact;
    vec3 ImpactSlope;
    float Ridge;
    vec4 Valley; // 有符号谷轴坐标及其解析梯度，供地表径流和岸线过滤复用。
    vec4 Fold;
    vec4 Shelf; // 梯度 xyz 与余量 w，两者单位与 Height 一致。
};

// 有限支撑的碗、坑缘、中央峰。x 是归一化弦长平方，外缘的值和前两阶导数均为零。
PLANET_TERRAIN_INLINE vec2 PlanetImpactSection(float x, float peak)
{
    float bowl = 1.0f - x;
    float cone = max(0.0f, 1.0f - 8.0f * x);
    float height = bowl*bowl*bowl * (5.0f*x - 1.0f) + peak * cone*cone*cone;
    float derivative = bowl*bowl * (8.0f - 20.0f*x) - 24.0f * peak * cone*cone;
    return vec2(height, derivative);
}

// 每一尺度只访问当前三维格。中心偏移每轴不超过 .09，球面投影移动 gap，
// 支撑半径 .40-gap 留在原格内，跨格不丢失相邻坑缘，也不需搜索相邻格。
PLANET_TERRAIN_INLINE vec4 PlanetImpactSite(vec3 radial, float frequency, vec3 offset, uint seed,
    float peak)
{
    vec3 position = frequency * radial;
    ivec3 cell = ivec3(floor(position + offset));
    uint key = PlanetTerrainHash(uint(cell.x) * 0x8da6b343u ^ uint(cell.y) * 0xd8163841u
        ^ uint(cell.z) * 0xcb1ab31fu ^ seed);
    vec3 shift = vec3(float(key & 255u), float((key >> 8u) & 255u), float((key >> 16u) & 255u));
    vec3 center = vec3(cell) - offset + 0.41f + (0.18f / 255.0f) * shift;
    float distance = sqrt(dot(center, center));
    float radius = 0.40f - abs(distance - frequency);
    // 坑深随半径平方消失。仅在支撑为空时退出，避免点积舍入使整座坑跳变。
    if (radius <= 0.0f) return vec4(0.0f);
    vec3 delta = position - (frequency / distance) * center;
    float length2 = dot(delta, delta);
    if (length2 >= radius * radius) return vec4(0.0f);
    vec2 section = PlanetImpactSection(length2 / (radius * radius), peak);
    // 深度正比半径平方，解析梯度中抵消除数，且窄坑不放大曲率上界。
    float strength = (0.28f + (0.72f / 255.0f) * float(key >> 24u)) * 6.25f;
    return strength * vec4((2.0f * frequency * section.y) * delta, radius * radius * section.x);
}

PLANET_TERRAIN_INLINE vec4 PlanetTerrainBand(vec3 radial, mat3 transform, vec3 offset,
    ivec3 cellOffset, uint seed)
{
    vec4 field = PlanetTerrainNoiseCell(transform * radial + offset, seed, cellOffset);
    return vec4(transpose(transform) * vec3(field), field.w);
}

PLANET_TERRAIN_INLINE vec4 PlanetTerrainFold(vec4 coordinate, float sharpness)
{
    float profile = 1.0f / (1.0f + sharpness * coordinate.w * coordinate.w);
    return vec4((-2.0f * sharpness * coordinate.w * profile * profile) * vec3(coordinate), profile - 0.5f);
}

PLANET_TERRAIN_INLINE float PlanetImpactExposure(vec4 evolution)
{
    float retention = 1.0f - evolution.z;
    return retention * retention * evolution.x / (0.54f + evolution.x);
}

// 侵蚀使高地破碎，在大陆架形成海湾。把消退的撞击振幅分给较小尺度。
// E 属于 [0,1]，.23E+.288(1-E)² <= .288，全部频带上界仍为 1.887。
PLANET_TERRAIN_INLINE vec4 PlanetTerrainAmplitudes(float erosion)
{
    return vec4(0.77f, 0.369f, 0.17f, 0.075f) + erosion * vec4(-0.38f, 0.0f, 0.18f, 0.43f);
}

// 四个连续频带同时给出区域地势、褶皱与侵蚀谷；原有高频预算留给两级撞击。
PLANET_TERRAIN_INLINE PlanetTerrainSample PlanetTerrainField(vec3 radial, uint seed, float footprint,
    vec4 evolution)
{
    const mat3 rotation = mat3(0.36f, 0.8f, -0.48f, -0.8f, 0.0f, -0.6f, -0.48f, 0.6f, 0.64f);
    vec3 offset = vec3(float(seed & 255u), float((seed >> 8u) & 255u), float((seed >> 16u) & 255u)) * 0.173f;
    ivec3 cellOffset = ivec3(floor(offset));
    offset -= vec3(cellOffset);
    mat3 transform = mat3(2.7f);
    vec4 region = PlanetTerrainBand(radial, transform, offset, cellOffset, seed);
    transform = 2.03f * rotation * transform;
    vec4 belt = PlanetTerrainBand(radial, transform, offset, cellOffset, seed + 31337u);
    transform = 2.03f * rotation * transform;
    vec4 massif = PlanetTerrainBand(radial, transform, offset, cellOffset, seed + 62674u);
    transform = 2.03f * rotation * transform;
    vec4 hill = PlanetTerrainBand(radial, transform, offset, cellOffset, seed + 94011u);
    float variance = -0.5f * footprint * footprint;
    vec4 band = PlanetTerrainAmplitudes(evolution.z)
        * exp(variance * vec4(7.29f, 30.041361f, 123.797445f, 510.15689f));
    vec4 base = band.x * region + band.y * belt + band.z * massif + band.w * hill;

    PlanetTerrainSample result;
    result.Shelf = vec4(0.0f);
    result.Fold = region + 0.25f * belt + 0.064f * massif;
    result.Valley = belt + 0.24f * massif + 0.061f * hill;
    vec4 ridge = PlanetTerrainFold(result.Fold, 14.0f);
    result.Ridge = ridge.w + 0.5f;
    vec4 valley = PlanetTerrainFold(result.Valley, 7.0f);
    vec4 filterWeight = exp(variance * vec4(196.0f, 484.0f, 1296.0f, 8100.0f));
    base += (0.10f + 0.24f * evolution.y) * filterWeight.x * ridge;
    base -= 0.09f * evolution.z * filterWeight.y * valley;

    // 低洼地带优先被新沉积覆盖，古老高地保留撞击。年龄按未过滤的物体坐标派生。
    float basin = 0.5f * (1.0f - region.w);
    float preserved = 1.0f - evolution.y * basin * basin;
    result.AgeGyr = evolution.x * preserved * preserved;
    float exposure = PlanetImpactExposure(evolution);
    result.Exposure = exposure * preserved * preserved;
    result.Impact = 0.0f;
    result.ImpactSlope = vec3(0.0f);
    if (exposure > 0.0f)
    {
        vec4 basinImpact = PlanetImpactSite(radial, 4.5f, offset, seed ^ 0x098bc93du, 0.46f);
        vec4 crater = PlanetImpactSite(rotation * radial, 11.25f, 1.0f - offset, seed ^ 0x53d7518bu, 0.14f);
        vec4 primary = filterWeight.z * basinImpact;
        vec4 secondary = filterWeight.w * vec4(transpose(rotation) * vec3(crater), crater.w);
        vec4 impact = 0.21f * primary + 0.078f * secondary;
        vec3 ageGradient = (2.0f * exposure * preserved * evolution.y * basin) * vec3(region);
        base += result.Exposure * impact + vec4(impact.w * ageGradient, 0.0f);
        result.Impact = result.Exposure * (primary.w + secondary.w);
        result.ImpactSlope = result.Exposure * (vec3(primary) / 4.5f + vec3(secondary) / 11.25f);
    }
    result.Height = base.w;
    result.Gradient = vec3(base);
    result.Gradient -= radial * dot(radial, result.Gradient);
    return result;
}

// 分异地壳的两端元形态；几何场与海水负载分别处理，地形不随相机/海岸颜色重定义。
PLANET_TERRAIN_INLINE vec4 PlanetContinentField(vec3 radial, uint seed)
{
    vec3 offset = vec3(float(seed & 255u), float((seed >> 8u) & 255u), float((seed >> 16u) & 255u)) * 0.137f;
    ivec3 cellOffset = ivec3(floor(offset));
    vec4 field = PlanetTerrainNoiseCell(1.3f * radial + (offset - vec3(cellOffset)), seed ^ 0xe7d24a39u, cellOffset);
    return vec4(1.3f * vec3(field), field.w);
}

// 区域气候坐标及其球面梯度。与大陆共用低频场，零接缝、零极点奇异；
// 有界映射使完全冻结/完全液态的温度范围不被任意噪声扩大。
PLANET_TERRAIN_INLINE vec4 PlanetRegionalClimate(vec3 radial, vec3 axis, float latitude,
    uint seed, float footprint)
{
    vec4 broad = PlanetContinentField(radial, seed);
    vec4 detail = PlanetTerrainNoise(5.4f * radial, seed ^ 0x9e3779b9u);
    detail = vec4(5.4f * vec3(detail), detail.w);
    vec4 local = PlanetTerrainNoise(14.6f * radial, seed ^ 0x85ebca6bu);
    local = vec4(14.6f * vec3(local), local.w);
    broad *= exp(-0.5f * 1.69f * footprint * footprint);
    detail *= exp(-0.5f * 29.16f * footprint * footprint);
    local *= exp(-0.5f * 213.16f * footprint * footprint);
    vec4 regional = 0.45f * broad + 0.35f * detail + 0.20f * local;
    float amplitude = 0.45f * (1.0f - latitude * latitude);
    vec3 gradient = (1.0f - 0.90f * latitude * regional.w) * axis
        + amplitude * vec3(regional);
    gradient -= radial * dot(radial, gradient);
    return vec4(gradient, latitude + amplitude * regional.w);
}

PLANET_TERRAIN_INLINE vec2 PlanetContinentPlateau(float field, vec4 geology)
{
    float u = clamp((field - geology.y) / geology.z + 0.5f, 0.0f, 1.0f);
    // S(1-u)=1-S(u)。在靠近 1 的一侧避免 FP32 多项式越过 1，保证陆架幅度非负。
    float v = min(u, 1.0f - u);
    float p = v*v*v*(v*(6.0f*v - 15.0f) + 10.0f);
    float t = u * (1.0f - u);
    return vec2(u <= 0.5f ? p : 1.0f - p, 30.0f * t * t / geology.z);
}

// 上界还保留未用的几何级数尾项，供浮点累计误差使用。
PLANET_TERRAIN_INLINE float PlanetTerrainBroadUpper(float field, vec4 geology, float band)
{
    float plateau = PlanetContinentPlateau(field, geology).x;
    float upper = plateau + PlanetShelfStrength * plateau * (1.0f - plateau);
    return PlanetResidualBound + geology.x * (geology.w + band * (upper - geology.w));
}

PLANET_TERRAIN_INLINE float PlanetTerrainSurfaceUpper(vec3 radial, uint seed, vec4 geology)
{
    if (!(geology.x > 0.0f)) return 1.0f / (1.0f - 0.48f);
    return PlanetTerrainBroadUpper(PlanetContinentField(radial, seed).w, geology, 1.0f);
}

PLANET_TERRAIN_INLINE PlanetTerrainSample PlanetTerrainEnvelope(vec3 radial, uint seed, float footprint,
    vec4 geology, vec4 evolution, vec4 broad, float band)
{
    PlanetTerrainSample result = PlanetTerrainField(radial, seed, footprint, evolution);
    if (!(geology.x > 0.0f)) return result;
    vec2 plateau = PlanetContinentPlateau(broad.w, geology);
    result.Height = 0.2375166f * result.Height + geology.x * (geology.w + band * (plateau.x - geology.w));
    vec3 plateGradient = plateau.y * (vec3(broad) - radial * dot(radial, vec3(broad)));
    result.Gradient = 0.2375166f * result.Gradient + geology.x * band * plateGradient;

    // 残余地形与分异端元分别建模，不改变组成均值。水蚀只改变本体坐标中的地形。
    float slope = PlanetShelfStrength * geology.x;
    float amplitude = slope * plateau.x * (1.0f - plateau.x);
    float width = PlanetShelfFrequency * footprint;
    float weight = evolution.z * exp(-PlanetShelfFilter * width * width);
    result.Shelf = weight * vec4(slope * (1.0f - 2.0f * plateau.x) * plateGradient, amplitude);
    return result;
}

PLANET_TERRAIN_INLINE PlanetTerrainSample PlanetResolveShelf(PlanetTerrainSample surface,
    vec3 radial, uint seed)
{
    if (surface.Shelf.w > 0.0f)
    {
        const mat3 rotation = mat3(0.36f, 0.8f, -0.48f, -0.8f, 0.0f, -0.6f, -0.48f, 0.6f, 0.64f);
        vec4 grain = PlanetTerrainBand(radial, PlanetShelfFrequency * rotation,
            vec3(0.37f, 0.18f, 0.54f), ivec3(0), seed ^ 0xa5f0768du);
        // 与地表汇流同一谷轴。谷中心下切，谷肩保留突出的海岬。
        grain = 0.78f * grain - 0.44f * PlanetTerrainFold(surface.Valley, 7.0f);
        vec3 tangent = vec3(grain) - radial * dot(radial, vec3(grain));
        surface.Height += surface.Shelf.w * grain.w;
        surface.Gradient += surface.Shelf.w * tangent + grain.w * vec3(surface.Shelf);
    }
    return surface;
}

PLANET_TERRAIN_INLINE PlanetTerrainSample PlanetTerrainSurface(vec3 radial, uint seed, float footprint,
    vec4 geology, vec4 evolution)
{
    vec4 broad = geology.x > 0.0f ? PlanetContinentField(radial, seed) : vec4(0.0f);
    float band = exp(-0.5f * (1.3f * footprint) * (1.3f * footprint));
    PlanetTerrainSample shape = PlanetTerrainEnvelope(radial, seed, footprint, geology, evolution, broad, band);
    return PlanetResolveShelf(shape, radial, seed);
}

#ifdef __cplusplus
}
#endif
#undef PLANET_TERRAIN_INLINE
#endif
