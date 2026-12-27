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

// 气候平均温区供长期冰雪分布；日夜/季节暂态需另有热储存状态，不能由相机时间步伪造。
vec4 PlanetSurfaceClimate(uint index, vec3 bodyRadial, float altitude, float footprint,
    float heightWidth, inout vec3 albedo, float wet)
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
    float lapse = Planets[index].Climate.Control.x;
    float reference = planet.Ocean.x > 0.0 ? planet.Terrain.z : 0.0;
    float correction = temperature > 0.0 ? exp(-lapse*(altitude-reference)/temperature) : 1.0;
    temperature *= correction;
    float thermalWidth = max(1e-4,abs(t1-t0)*32.0*footprint*length(climateCoordinate.xyz)*correction);
    float phaseCoordinate = 63.0*clamp((altitude-Planets[index].Climate.Control.y)*Planets[index].Climate.Control.z,0.0,1.0);
    node = min(uint(phaseCoordinate),62u);
    vec2 lower = PlanetClimatePhase(index,node), upper = PlanetClimatePhase(index,node+1u);
    vec2 phase = mix(lower,upper,phaseCoordinate-float(node));
    bool valid = phase.x > 0.0;
    float frozen = valid ? smoothstep(-thermalWidth,thermalWidth,phase.x-temperature) : 0.0;
    float liquid = valid && phase.y > phase.x
        ? (1.0-frozen)*smoothstep(-thermalWidth,thermalWidth,phase.y-temperature) : 0.0;
    albedo = mix(albedo,Planets[index].Climate.IceOptics.rgb,wet*frozen);
    // 陆地雪线还受像素内高差影响。把气温递减率和熔点随高度的变化一起传递，
    // 平坦的海面相分数只用纬向热宽度，不让水下坡度扩大浮冰带。
    float snow = frozen;
    if (wet < 1.0 && valid && heightWidth > 0.0)
    {
        float meltSlope = min(lower.x, upper.x) > 0.0
            ? (upper.x - lower.x) * 63.0 * Planets[index].Climate.Control.z : 0.0;
        float vertical = heightWidth * (lapse * correction + meltSlope);
        float width = sqrt(thermalWidth * thermalWidth + vertical * vertical);
        snow = smoothstep(-width, width, phase.x - temperature);
    }
    float column = Planets[index].Climate.Control.w*snow*(1.0-wet);
    if (column > 0.0)
    {
        float g = Planets[index].Climate.IceOptics.w;
        for (int channel=0; channel<3; ++channel)
        {
            float reflection = Planets[index].Climate.SnowOptics[channel];
            float e = (1.0-reflection)/(1.0+reflection);
            float omega = (1.0-e*e)/(1.0-g*e*e);
            vec2 layer = PlanetDiffuseLayer(column*Planets[index].Climate.SnowOptics.w,omega,g);
            albedo[channel] = layer.x+layer.y*layer.y*albedo[channel]/(1.0-layer.x*albedo[channel]);
        }
    }
    return vec4(temperature,wet*liquid,frozen,snow);
}
#endif
