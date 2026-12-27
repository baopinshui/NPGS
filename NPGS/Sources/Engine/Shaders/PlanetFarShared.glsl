#include "Materials/PlanetFarBound.h"
#include "Materials/PlanetEmissionData.glsl"
#include "WorldSystemPhotometry.glsl"
// Included by the existing photon builder. Scratch follows the near-field history.
shared vec3 PlanetFarSum[256];
shared vec3 PlanetFarRemainder[256];

void PlanetFarAdd(inout vec3 high, inout vec3 low, vec3 value)
{
    precise vec3 sum = high + value;
    low += mix((value-sum)+high, (high-sum)+value, greaterThanEqual(abs(high), abs(value)));
    high = sum;
}

// Positive photometry sums and compensated commit sums share this reduction.
// Only subgroup leaders exchange values through workgroup memory.
vec3 PlanetFarSubgroupReduce(vec3 high,vec3 low)
{
    for(uint step=gl_SubgroupSize/2u;step>0u;step>>=1u)
    {
        vec3 otherHigh=subgroupShuffleXor(high,step);
        vec3 otherLow=subgroupShuffleXor(low,step);
        if(gl_SubgroupInvocationID<step)
        {
            PlanetFarAdd(high,low,otherHigh);
            PlanetFarAdd(high,low,otherLow);
        }
    }
    return subgroupShuffle(high+low,0u);
}
vec3 PlanetFarReduce(vec3 high,vec3 low)
{
    vec3 sum=PlanetFarSubgroupReduce(high,low);
    if(gl_SubgroupInvocationID==0u) PlanetFarSum[gl_SubgroupID]=sum;
    barrier();
    if(gl_SubgroupID==0u)
    {
        high=vec3(0.0);low=vec3(0.0);
        for(uint i=gl_SubgroupInvocationID;i<gl_NumSubgroups;i+=gl_SubgroupSize)
            PlanetFarAdd(high,low,PlanetFarSum[i]);
        sum=PlanetFarSubgroupReduce(high,low);
    }
    // Every subgroup must finish reading its partial before element zero changes.
    barrier();
    if(gl_LocalInvocationID.x==0u) PlanetFarSum[0]=sum;
    barrier();
    return PlanetFarSum[0];
}

void PlanetFarOrigin(uint index, out vec3 high, out vec3 low, out float scale)
{
    PlanetFrame frame = PlanetFrames[index];
    float unit = frame.PositionHigh.w;
    high = frame.PositionHigh.xyz / unit;
    low = (fma(-high, vec3(unit), frame.PositionHigh.xyz) + frame.PositionLow.xyz
        - high * frame.PositionLow.w) / unit;
    scale = Planets[index].Surface.Shape.x / unit;
}

void PlanetFarGroupOrigin(out vec3 high, out vec3 low, out float scale)
{
    if (Lighting.Incremental != 0u)
    {
        uint system = Lighting.Incremental - 1u;
        high = SystemPhotometries[system].CenterHighRadius.xyz;
        low = SystemPhotometries[system].CenterLow.xyz;
        scale = SystemPhotometries[system].CenterHighRadius.w;
    }
    else PlanetFarOrigin(Lighting.PlanetIndex, high, low, scale);
}

uint PlanetFarPartialBase()
{
    return (4u + 4u * PlanetReceiverCount) * PlanetSourceCount
        + 4u * 24576u * PlanetReceiverCount;
}

// Componentwise source envelope over the complete receiver system. For Kepler
// chains, two complete orbit bounds cover the difference between any events.
// Joint motion keeps full evaluation. Compact emission is piecewise linear in
// angle, so its table maximum also bounds directions between the knots.
vec4 PlanetFarSourceBound(uint source, vec4 position)
{
    CatalogStar star = SkySources[source].Star;
    float motionBound = 0.0;
    float speedBound = 0.0;
    if (star.Motion != 0u)
    {
        for (uint link = star.Motion; link != 0u; link = CatalogMotions[link].Parent)
        {
            CatalogMotion motion = CatalogMotions[link];
            if (motion.Kind != 0u) return vec4(0.0, 0.0, 0.0, -1.0);
            float q = motion.Major.w;
            if (!(q > 0.0)) return vec4(0.0, 0.0, 0.0, -1.0);
            speedBound += abs(motion.Minor.w) * length(motion.Major.xyz) * sqrt((2.0-q)/q);
        }
        // Timing.z includes every parent orbit, in scene units. A few ulps
        // cover its FP32 conversion when converting the geometric envelope.
        motionBound = (2.0 * (1.0 + 4e-7)) * CatalogMotions[star.Motion].Timing.z;
        vec3 high, low;
        float scale;
        PlanetFarGroupOrigin(high, low, scale);
        motionBound /= scale;
    }
    vec3 radiance = star.RadianceTemperature.rgb;
    int kind = int(star.Properties.x);
    if (WorldHasCompactSpacetime(kind))
    {
        radiance = vec3(0.0);
        for (uint i = 0u; i <= 8u; ++i)
            radiance = max(radiance, abs(WorldCatalogDiskMean(star, float(i) * 0.125).rgb));
    }
    else if (kind == 0 || kind == 5)
    {
        if (kind == 5 && star.SurfaceIndex != 0u)
        {
            PlanetData planet = Planets[star.SurfaceIndex - 1u].Surface;
            if (planet.Shape.w > 0.0 || planet.State.w > 0u) radiance += vec3(Planets[star.SurfaceIndex - 1u].Climate.ThermalEmission.w);
        }
        float polar = 1.0 / (1.0 + star.SpinAxis.w * dot(star.SpinAxis.xyz, star.SpinAxis.xyz));
        radiance *= max(1.0, polar);
    }
    float nearest = max(0.0, WorldLength(position.xyz) - motionBound
        - (Lighting.Incremental != 0u ? 1.0 : 0.0));
    float sine = nearest > 0.0 ? min(1.0, position.w / nearest) : float(position.w > 0.0);
    float cosine = sqrt((1.0-sine)*(1.0+sine));
    // Receiver events differ by <= R/c, and the source light-flight distance
    // changes by <= R + |dx|. A subluminal speed envelope gives
    // |dx| <= 2 R beta/(1-beta), even across arbitrarily many orbit periods.
    // The complete orbit envelope remains valid if this contraction is absent.
    float eventDisplacement = motionBound;
    if (speedBound < 1.0)
    {
        float receiverRadius = Lighting.Incremental != 0u ? 1.0 : 0.0;
        eventDisplacement = min(eventDisplacement, 2.0 * receiverRadius * speedBound / (1.0-speedBound));
    }
    float cone = eventDisplacement > 0.0
        ? (nearest > 0.0 ? eventDisplacement / nearest : 3.14159265359) : 0.0;
    return vec4(abs(radiance) * (6.28318530718 * sine * sine / (1.0+cosine)), cone);
}

// Bounds the actual far estimate: Lambert <= 1, single scattering <= 1,
// attenuation <= 1, and dielectric Fresnel <= 1. This is an error budget,
// not a brightness cutoff: all skipped sources together cost at most 1e-4
// of the CPU intrinsic-system estimate, per channel, before division by area.
vec3 PlanetFarMaterialBound(PlanetData planet)
{
    return PlanetFarMaterialEnvelope(planet.Shape,planet.Geometry,planet.MeanSurface,planet.Chemistry);
}

uint PlanetFarSourceBlock()
{
    return PlanetReserved1 == 0xffffffffu ? gl_WorkGroupID.x
        : floatBitsToUint(PlanetPhotonValues[PlanetReserved2 + gl_WorkGroupID.x].x);
}

bool ProjectSystemPhoton(uint source)
{
    if (source >= Lighting.SourceCount) return false;
    vec3 high, low;
    float scale;
    PlanetFarGroupOrigin(high, low, scale);
    // Test a complete orbit/radiance envelope before evaluating a retarded
    // source. The host takes the minimum budget across every receiver sharing
    // this packet. Near or unsupported motion envelopes always retain evaluation.
    CatalogStar root=SkySources[source].Star;
    float rootRadius=(WorldHasCompactSpacetime(int(root.Properties.x))
        ? root.Properties.z*WorldCatalogCompactRadius(root) : root.PositionRadius.w)*SkyAnchorHigh.w;
    vec3 rootHigh,rootLow;
    WorldSkyRootPosition(source,rootHigh,rootLow);
    vec3 relative=WorldDifference(vec4(rootHigh,0.0),vec4(rootLow,0.0),vec4(high,0.0),vec4(low,0.0)).xyz;
    vec4 envelope=PlanetFarSourceBound(source,vec4(relative/scale,rootRadius/scale));
    vec3 budget=uintBitsToFloat(uvec3(PlanetAnalyticCount,PlanetPeakEnergyBits,PlanetResidualChanged));
    if(envelope.w>=0.0 && all(lessThanEqual(envelope.rgb,budget)))
    {
        for(uint k=0u;k<4u;++k) PlanetPhotonValues[4u*source+k]=vec4(0.0);
        return false;
    }
    WorldSourcePhoton light = WorldSampleSourcePhoton(source, high, low,
        -WorldLength(high + low), vec3(0.0), scale, 0u, 2e-6);
    PlanetPhotonValues[4u*source] = light.PositionRadius;
    PlanetPhotonValues[4u*source+1u] = light.Energy;
    PlanetPhotonValues[4u*source+2u] = light.Direction;
    vec4 bound=PlanetFarSourceBound(source,light.PositionRadius);
    PlanetPhotonValues[4u*source+3u]=bound;
    return any(notEqual(bound.rgb,vec3(0.0)));
}

shared uint PlanetFarBlockActive;
void ProjectSystemPhotons()
{
    uint first=256u*PlanetFarSourceBlock();
    if(gl_LocalInvocationID.x==0u) PlanetFarBlockActive=0u;
    barrier();
    if(ProjectSystemPhoton(first+gl_LocalInvocationID.x)) atomicOr(PlanetFarBlockActive,1u);
    barrier();
    // The far consumer rebuilds energy from geometry and source data. Its packet
    // energy alpha is free after near histories have been committed.
    if(gl_LocalInvocationID.x==0u)
        PlanetPhotonValues[4u*first+1u].w=uintBitsToFloat(PlanetFarBlockActive);
}

void IntegratePlanetFarSources()
{
    uint source = 256u * PlanetFarSourceBlock() + gl_LocalInvocationID.x;
    uint index = Lighting.PlanetIndex + gl_WorkGroupID.y;
    uint block=PlanetFarSourceBlock();
    if(floatBitsToUint(PlanetPhotonValues[4u*256u*block+1u].w)==0u)
    {
        if(gl_LocalInvocationID.x==0u)
        {
            uint groups=(Lighting.SourceCount+255u)/256u;
            PlanetPhotonValues[PlanetFarPartialBase()+(PlanetReserved0+gl_WorkGroupID.y)*groups+block]=vec4(0.0);
        }
        return;
    }
    vec3 value = vec3(0.0);
    if (source < Lighting.SourceCount && any(notEqual(PlanetPhotonValues[4u*source+3u].rgb,vec3(0.0))))
    {
        PlanetData planet = Planets[index].Surface;
        PlanetFrame frame = PlanetFrames[index];
        vec4 bound = PlanetPhotonValues[4u*source+3u];
        float speed = length(frame.Velocity.xyz);
        float boostBound = (1.0 + speed) / (1.0 - speed);
        vec3 tolerance = max(frame.FarRadiance.rgb, vec3(0.0))
            * (3.14159265359 * frame.FarRadiance.w * 1e-4 / float(Lighting.SourceCount));
        bool negligible = speed < 1.0 && bound.w >= 0.0 && all(lessThanEqual(
            bound.rgb * PlanetFarMaterialBound(planet) * boostBound, tolerance));
        if (!negligible)
        {
            vec3 high, low, center, centerLow;
            float radius, scale;
            PlanetFarOrigin(index, high, low, radius);
            PlanetFarGroupOrigin(center, centerLow, scale);
            vec4 position = PlanetPhotonValues[4u*source];
            vec3 energy;
            vec3 direction;
            // Nearby and compact emitters retain the receiver's own event.
            // A distant Kepler source can share the system event only when its
            // retarded-event displacement cone is below 1e-4 radians. Resolved source images
            // and near lighting keep their original trajectory evaluation.
            CatalogStar sourceStar = SkySources[source].Star;
            if (Lighting.Incremental != 0u && (WorldLength(position.xyz) < 100.0
                || bound.w < 0.0 || bound.w > 1e-4
                || position.w > 0.01 * WorldLength(position.xyz)))
            {
                WorldSourcePhoton light = WorldSampleSourcePhoton(source, high, low,
                    -WorldLength(high + low), frame.Velocity.xyz, radius, frame.State.z, 2e-6);
                direction = light.Direction.xyz;
                energy = light.Energy.rgb;
            }
            else
            {
                vec3 offset = WorldDifference(vec4(high, 0.0), vec4(low, 0.0),
                    vec4(center, 0.0), vec4(centerLow, 0.0)).xyz / scale;
                vec3 relative = position.xyz - offset;
                WorldSourcePhoton light = WorldPhotonFromSource(sourceStar, relative, position.w,
                    frame.Velocity.xyz, 1.0, frame.State.z);
                direction = light.Direction.xyz;
                energy = light.Energy.rgb;
            }
            vec3 outgoing = normalize(WorldBoost(vec4(-normalize(high + low), 1.0), frame.Velocity.xyz).xyz);
            value = PlanetFarLight(planet, outgoing, direction, energy);
        }
    }
    vec3 total = PlanetFarReduce(value, vec3(0.0));
    if (gl_LocalInvocationID.x == 0u)
    {
        uint groups = (Lighting.SourceCount + 255u) / 256u;
        PlanetPhotonValues[PlanetFarPartialBase() + (PlanetReserved0 + gl_WorkGroupID.y) * groups + PlanetFarSourceBlock()] = vec4(total, 0.0);
    }
}

void CommitPlanetFarSources()
{
    uint groups = (Lighting.SourceCount + 255u) / 256u;
    uint index = Lighting.PlanetIndex + gl_WorkGroupID.x;
    uint first = PlanetFarPartialBase() + (PlanetReserved0 + gl_WorkGroupID.x) * groups;
    vec3 high = vec3(0.0), low = vec3(0.0);
    for (uint i = gl_LocalInvocationID.x; i < groups; i += 256u)
        PlanetFarAdd(high, low, PlanetPhotonValues[first+i].rgb);
    vec3 total = PlanetFarReduce(high, low);
    if (gl_LocalInvocationID.x != 0u) return;
    PlanetData planet = Planets[index].Surface;
    PlanetFrame frame = PlanetFrames[index];
    vec3 mean = total / (3.14159265359 * frame.FarRadiance.w) + frame.Emission.rgb;
    mean += PlanetAirglowFarMean(index,planet.Shape.x);
    if (planet.Shape.w > 0.0 || planet.State.w > 0u) mean += Planets[index].Climate.ThermalEmission.rgb;
    PlanetFrames[index].FarRadiance.rgb = mean;
}
