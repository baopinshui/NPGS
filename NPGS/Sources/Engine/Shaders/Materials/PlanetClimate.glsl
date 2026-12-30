#ifndef NPGS_PLANET_CLIMATE
#define NPGS_PLANET_CLIMATE
#include "PlanetData.glsl"
#include "PlanetTerrain.h"
#include "PlanetTwoStream.h"

float PlanetClimateTemperature(uint index, uint node)
{
    return Planets[index].Climate.Temperature[node/4u][node%4u];
}

vec2 PlanetClimatePhase(uint index, uint node)
{
    vec4 value = Planets[index].Climate.Phase[node/2u];
    return (node&1u) == 0u ? value.xy : value.zw;
}

struct PlanetGroundClimate
{
    float Temperature;
    float Frozen;
    float Condensed; // 湿区中冰与液体的合计比例。
    float Snow;
};

// 气候平均温区供长期冰雪分布；日夜/季节暂态需另有热储存状态，不能由相机时间步伪造。
PlanetGroundClimate PlanetSeaLevelClimate(uint index, vec3 bodyRadial, float footprint,
    out float thermalWidth)
{
    PlanetData planet = Planets[index].Surface;
    vec4 meanSun = Planets[index].Climate.Substellar;
    vec3 axis = meanSun.w > 0.0 ? meanSun.xyz : planet.SpinAxis.xyz;
    float latitude = dot(axis,axis) > 0.0 ? dot(bodyRadial,normalize(axis)) : 0.0;
    // 固定在地表的区域输热先验：大陆尺度与较小天气尺度共同扰动等温线。
    // 只重映射纬向剖面，保持原温区范围；不把它当作已求解的海洋环流。
    vec4 climateCoordinate = meanSun.w > 0.0
        ? vec4(axis - latitude * bodyRadial, latitude)
        : PlanetRegionalClimate(bodyRadial, axis, latitude, planet.State.z, footprint);
    latitude = climateCoordinate.w;
    float coordinate = clamp(32.0*(latitude+1.0)-0.5,0.0,63.0);
    uint node = min(uint(coordinate),62u);
    float t0 = PlanetClimateTemperature(index,node), t1 = PlanetClimateTemperature(index,node+1u);
    float temperature = mix(t0,t1,coordinate-float(node));
    thermalWidth = max(1e-4, abs(t1 - t0) * 32.0 * footprint * length(climateCoordinate.xyz));
    PlanetGroundClimate result = PlanetGroundClimate(temperature, 0.0, 0.0, 0.0);
    // 湿区相表首节点就是海面。混合像素的陆地高度不改变海面温压。
    if (planet.Ocean.x > 0.0)
    {
        vec2 sea = Planets[index].Climate.Phase[0].xy;
        if (sea.x > 0.0)
        {
            result.Frozen = smoothstep(-thermalWidth, thermalWidth, sea.x - temperature);
            // 熔、沸相界可落在同一足迹内。两个累计比例相减，避免重复分配重叠温区。
            result.Condensed = sea.y > sea.x
                ? smoothstep(-thermalWidth, thermalWidth, sea.y - temperature) : result.Frozen;
        }
    }
    return result;
}

// 已知海面相态后，只有含陆地区域需要温度递减和雪线。
PlanetGroundClimate PlanetSurfaceClimate(uint index, PlanetGroundClimate result, float thermalWidth,
    float altitude, float heightWidth, float wet)
{
    if (wet >= 1.0) return result;
    if (wet <= 0.0)
    {
        result.Frozen = 0.0;
        result.Condensed = 0.0;
    }
    PlanetData planet = Planets[index].Surface;
    float temperature = result.Temperature;
    vec4 control = Planets[index].Climate.Control;
    float lapse = control.x;
    float reference = planet.Ocean.x > 0.0 ? planet.Terrain.z : 0.0;
    float correction = temperature > 0.0 ? exp(-lapse*(altitude-reference)/temperature) : 1.0;
    result.Temperature = temperature * correction;
    if (!(control.w > 0.0 || planet.Evolution.w > 0.0)) return result;

    float phaseCoordinate = 63.0 * clamp((altitude - control.y) * control.z, 0.0, 1.0);
    uint node = min(uint(phaseCoordinate),62u);
    float lower = PlanetClimatePhase(index, node).x;
    float upper = PlanetClimatePhase(index, node + 1u).x;
    float melting = mix(lower, upper, phaseCoordinate - float(node));
    if (melting > 0.0)
    {
        // 陆地雪线同时考虑像素内的热宽度、气温递减率与熔点变化。
        float slope = min(lower, upper) > 0.0 ? (upper - lower) * 63.0 * control.z : 0.0;
        float vertical = heightWidth * (lapse * correction + slope);
        float horizontal = thermalWidth * correction;
        float width = max(1e-4, sqrt(horizontal * horizontal + vertical * vertical));
        result.Snow = smoothstep(-width, width, melting - result.Temperature);
    }
    return result;
}

// 雪区的实际雪柱先与下垫面合成。覆盖率只在各区合并时参与一次。
vec3 PlanetSnowAlbedo(uint index, vec3 bed)
{
    float column = Planets[index].Climate.Control.w;
    if (!(column > 0.0)) return bed;
    float g = Planets[index].Climate.IceOptics.w;
    vec4 snow = Planets[index].Climate.SnowOptics;
    for (int channel = 0; channel < 3; ++channel)
    {
        float e = (1.0 - snow[channel]) / (1.0 + snow[channel]);
        float omega = (1.0 - e * e) / (1.0 - g * e * e);
        vec2 layer = PlanetDiffuseLayer(column * snow.w, omega, g);
        bed[channel] = layer.x + layer.y * layer.y * bed[channel] / (1.0 - layer.x * bed[channel]);
    }
    return bed;
}
#endif
