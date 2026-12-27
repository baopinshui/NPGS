#version 450
#pragma shader_stage(compute)
#define NPGS_VERTEX_SOURCE
#include "WorldScene_parameters.glsl"
#include "WorldScene_ray.glsl"
#include "BlackHoleSingleParameters.glsl"
// 缓存没有进入单洞光路，必须读取 UBO 基准质量，而非尚未赋值的 SingleMassSol。
#undef iBlackHoleMassSol
#include "WorldScene_volume.glsl"
#include "WorldScene_surface.glsl"

layout(local_size_x = 64) in;
shared vec4 CloudSamples[64];
shared vec3 CloudOpacitySamples[64];
layout(push_constant) uniform FarUpdate { uint StarMask; };

void main()
{
    uint index = gl_LocalInvocationID.x;
    uint group = gl_WorkGroupID.x;
    if (group >= 8u)
    {
        bool catalog = group >= 16u;
        uint objectIndex = group - (catalog ? 16u : 8u);
        float temperature, density;
        if (catalog)
        {
            if ((StarMask & 0x80000000u) == 0u || objectIndex >= 32u) return;
            temperature = 700.0 * pow(15000.0 / 700.0, float(objectIndex) / 31.0);
            density = 1e-4;
        }
        else
        {
            if (objectIndex >= uint(WorldSurfaceCount()) || (StarMask & (1u << objectIndex)) == 0u) return;
            WorldSurface surface = WorldGetSurface(int(objectIndex));
            temperature = surface.Temperature;
            density = surface.Density;
        }
        if (temperature <= 0.0)
        {
            if (index == 0u) FarSource.StarMean[objectIndex] = vec4(1.0);
            return;
        }
        float bound = GiantStarBoundRadius(1.0);
        GiantStarParameters parameters = GiantStarParameters(1.0, temperature, density, 0.0, 0.5);
        vec4 average = vec4(0.0);
        // 固定六向求积仅在温度/密度变化时执行；视角和动画不会使远景模板闪动。
        for (uint axis = 0u; axis < 6u; ++axis)
        {
            vec3 view = axis < 2u ? vec3(axis == 0u ? 1 : -1, 0, 0)
                : axis < 4u ? vec3(0, axis == 2u ? 1 : -1, 0) : vec3(0, 0, axis == 4u ? 1 : -1);
            mat3 basis = WorldSourceFrame(view);
            for (uint sampleIndex = index; sampleIndex < 256u; sampleIndex += 64u)
            {
                vec2 position = ((vec2(sampleIndex % 16u, sampleIndex / 16u) + 0.5) / 8.0 - 1.0) * bound;
                GiantStarResult material = TraceGiantStarSegment(basis * vec3(position, -bound), view, 2.0 * bound, parameters, 1.0);
                average += vec4(material.Color, material.Opacity);
            }
        }
        CloudSamples[index] = average;
        barrier();
        for (uint stride = 32u; stride > 0u; stride >>= 1u)
        {
            if (index < stride)
            {
                CloudSamples[index] += CloudSamples[index + stride];
            }
            barrier();
        }
        if (index == 0u)
        {
            vec4 mean = CloudSamples[0] / (384.0 * 3.14159265359);
            if (catalog) FarSource.CatalogGiantMean[objectIndex] = mean * (bound * bound);
            else FarSource.StarMean[objectIndex] = mean;
        }
        return;
    }
    if (group == 7u)
    {
        if (index < 36u)
        {
            uint object = index / 9u;
            WorldSingleMaterial material = Scene.Domains[object].Material;
            if (material.Enabled == 0.0)
            {
                material.InnerRadius = iInterRadiusRs;
                material.OuterRadius = iOuterRadiusRs;
                material.Thickness = iThinRs;
                material.Flare = iHopper;
                material.MaterialCharge = iMu;
                material.AccretionRate = iAccretionRate;
                material.DiskBrightness = iBrightmut;
                material.DiskOpacity = iDarkmut;
                material.Reddening = iReddening;
                material.DiskSaturation = iSaturation;
                material.JetBrightness = iJetBrightmut;
                material.JetSaturation = iJetSaturation;
            }
            WorldDomain source = Scene.Domains[object];
            float mass = source.Mass;
            float spin = length(source.Spin.xyz) / max(mass, 1e-20);
            ThermalDiskParameters disk = ThermalDiskParameters(max(material.InnerRadius, 0.001), material.OuterRadius,
                material.Thickness, material.Flare,
                ThermalDiskArgument(iBlackHoleMassSol * 2.0 * mass, spin, material.MaterialCharge, material.AccretionRate),
                iBlackbodyIntensityExponent, material.DiskBrightness, material.DiskOpacity, material.Reddening, material.DiskSaturation);
            float cosine = float(index % 9u) / 8.0;
            vec4 integral = ThermalDiskIntegral(disk, cosine);
            integral.rgb += ThermalJetIntegral(material.InnerRadius, material.AccretionRate,
                material.JetBrightness, material.JetSaturation, cosine);
            float radius = WorldCompactRadius(material);
            FarSource.DiskMean[index] = radius > 0.0 ? integral / (3.14159265359 * radius * radius) : vec4(0.0);
        }
        if (index < uint(WorldSurfaceCount()))
        {
            WorldSurface surface = WorldGetSurface(int(index));
            float area = 3.14159265359 * surface.Radius * surface.Radius;
            FarSource.SurfaceIntegral[index] = vec4(surface.Emission.rgb * area, area);
        }
        return;
    }
    for (int objectIndex = 0; objectIndex < WorldSurfaceCount(); ++objectIndex)
    {
        WorldSurface surface = WorldGetSurface(objectIndex);
        if (surface.Material != WorldNebulaMaterial || !WorldSurfaceActive(surface)) continue;
        vec3 center = WorldSurfaceCameraOffset(surface, Scene.CameraEvent.w);
        vec3 view = group == 6u ? normalize(center)
            : group < 2u ? vec3(group == 0u ? 1.0 : -1.0, 0, 0)
            : group < 4u ? vec3(0, group == 2u ? 1.0 : -1.0, 0)
            : vec3(0, 0, group == 4u ? 1.0 : -1.0);
        mat3 basis = WorldSourceFrame(view);
        vec2 position = (vec2(index % 8u, index / 8u) + 0.5) / 4.0 - 1.0;
        WorldVolumeChord chord = WorldClipVolume(basis * vec3(position, -1.01), view, 2.02, 1.0);
        float cameraRadius = length(surface.Position.xyz) / surface.Radius;
        WorldVolumeResult material = WorldSampleNebulaSegment(surface, chord, cameraRadius, 1.0);
        CloudSamples[index] = vec4(material.Radiance, 0.0);
        CloudOpacitySamples[index] = 1.0 - material.Transmission;
        barrier();
        for (uint stride = 32u; stride > 0u; stride >>= 1u)
        {
            if (index < stride)
            {
                CloudSamples[index] += CloudSamples[index + stride];
                CloudOpacitySamples[index] += CloudOpacitySamples[index + stride];
            }
            barrier();
        }
        // 方形求积域面积除以盘投影面积，将结果写成圆盘平均值。
        if (index == 0u)
        {
            int target = 7 * objectIndex + int(group);
            FarSource.CloudMean[target] = CloudSamples[0] / (16.0 * 3.14159265359);
            FarSource.CloudOpacity[target] = vec4(CloudOpacitySamples[0] / (16.0 * 3.14159265359), 0.0);
        }
        barrier();
    }
}
