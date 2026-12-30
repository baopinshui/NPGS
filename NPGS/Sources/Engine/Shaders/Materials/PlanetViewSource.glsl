#ifndef NPGS_PLANET_VIEW_SOURCE
#define NPGS_PLANET_VIEW_SOURCE

bool PlanetViewSourceEligible(PlanetData planet)
{
    return planet.Rayleigh.w > 0.0
        && (!any(notEqual(planet.MieExtinction.rgb, vec3(0.0))) || planet.MieScattering.w == planet.Rayleigh.w)
        && (!any(notEqual(planet.Absorption.rgb, vec3(0.0))) || planet.Absorption.w == planet.Rayleigh.w);
}

uint PlanetViewSourceBase(uint index)
{
    uint slots = uint(PlanetSkyValues.length()) / PlanetViewSlotValues;
    uint slot = PlanetFrames[index].State.w / (PlanetLightCellStride * PlanetLightCells);
    return 3u * PlanetSkyPixels * slots + slot * PlanetViewSourceValues;
}

float PlanetViewSourceFraction(uint node)
{
    float angle = 3.141592653589793 * float(node) / float(PlanetViewSourceCells);
    return 0.5 - 0.5 * cos(angle);
}

// A uniform column chart loses the entrance skin of an optically thick
// chord. Map the same representatives through log(1 + tau_max); their
// values and the transfer between knots still live in true column mass.
float PlanetViewColumnFraction(uint node,float depth)
{
    float fraction=PlanetViewSourceFraction(node);
    if(depth<0.01 || node==0u || node==PlanetViewSourceCells) return fraction;
    float x=fraction*log(1.0+depth);
    return (x<0.01 ? x*(1.0+x*(0.5+x/6.0)) : exp(x)-1.0)/depth;
}

PlanetLocalRay PlanetViewSourceRay(uint index, vec3 direction, out float distance, out bool opaqueEnd)
{
    PlanetData planet = Planets[index].Surface;
    PlanetLocalRay ray = PlanetCameraRay(index, direction);
    float maximum = 1e30;
    vec2 advance;
    ray = PlanetReanchorMaterialRay(planet, ray, direction, maximum, advance);
    vec4 segment = PlanetAtmosphereBoundSegment(planet, ray, maximum);
    opaqueEnd=false;
    if(planet.Shape.w==0.0 && segment.w!=0.0)
    {
        float visible=PlanetGasVisibleEnd(planet,ray,segment.xy);
        opaqueEnd=visible<segment.y;
        segment.y=visible;
    }
    distance = segment.w != 0.0 ? max(0.0, segment.y - segment.x) : 0.0;
    return PlanetAdvanceLocalRay(planet, ray, direction, vec2(segment.x / ray.MetricLength, 0.0));
}

#ifdef NPGS_PLANET_SKY_WRITE
#include "PlanetCloudProjection.glsl"

// Positive half-space quadrature for the unresolved angular field. An
// external source seen below the local tangent also crosses the overlying
// column on its way out. Fold the two signs of mu before the expansion.
vec3 PlanetResidualVisibility(uint index,vec3 radial,float altitude,PlanetIncidentMoments m)
{
    vec3 total=m.XX+m.YY+m.ZZ;
    if(!any(greaterThan(total,vec3(0.0)))) return vec3(1.0);
    PlanetData planet=Planets[index].Surface;
    vec3 normal=PlanetSurfaceNormal(planet,radial);
    vec3 axial=m.XX*normal.x*normal.x+m.YY*normal.y*normal.y+m.ZZ*normal.z*normal.z
        +2.0*(m.XY*normal.x*normal.y+m.XZ*normal.x*normal.z+m.YZ*normal.y*normal.z);
    vec3 q=vec3(0.0);
    for(int k=0;k<3;++k)
        if(total[k]>0.0) q[k]=axial[k]/total[k];

    // Integrate the shared mean profiles, not a new realization of the droplets.
    vec3 depth=vec3(0.0);
    const vec2 cosine=vec2(0.2113248654,0.7886751346);
    for(uint slot=0u;slot<4u;++slot)
    {
        PlanetCloudLayer layer=PlanetClouds[4u*index+slot];
        float start=max(altitude,layer.Shape.x);
        if(!(layer.Shape.z>0.0 && start<layer.Shape.y)) continue;
        float density=0.0;
        for(int j=0;j<2;++j)
        {
            float h=mix(start,layer.Shape.y,cosine[j]);
            density+=PlanetCloudDensities(index,radial,h,0.0,1u<<slot,false,true)[slot];
        }
        depth+=0.5*(layer.Shape.y-start)*density*PlanetLocalCloudOptics(index,slot,radial).Extinction.rgb;
    }
    depth*=length(PlanetPhysicalPosition(planet,radial));
    // Seven-point Gauss quadrature after mu=t^2 resolves the narrow
    // attenuation near grazing incidence. Constants and mu^2 integrate exactly.
    const float mu[7]=float[7](0.00064750115,0.016701532,0.088254996,0.25,
        0.49410015,0.75823272,0.94975541);
    const float weight[7]=float[7](0.0032948801,0.036147560,0.11343309,0.20897959,
        0.26839696,0.24355783,0.12619009);
    vec3 visibility=vec3(0.0);
    for(int i=0;i<7;++i)
    {
        vec3 kernel=(3.0-q)+(3.0*q-1.0)*(mu[i]*mu[i]);
        visibility+=0.375*weight[i]*kernel*exp(-depth/mu[i]);
    }
    return visibility;
}

vec3 PlanetShadowedViewSource(uint index,vec3 radial,float altitude,vec3 view,
    float footprint,float top,uint families)
{
    PlanetData planet=Planets[index].Surface;
    PlanetIncidentMoments residual;
    vec3 irradiance;
    PlanetIncidentFieldInternal(index,radial,altitude,false,residual,irradiance);
    vec3 scattered=PlanetRayleighIncident(residual,view,planet.Chemistry.y);
    if(altitude<top) scattered*=PlanetResidualVisibility(index,radial,altitude,residual);

    vec3 point=planet.Shape.x*PlanetPhysicalPosition(planet,radial*(1.0+altitude/planet.Shape.x));
    uint base=PlanetAnalyticBase(index);
    uint count=floatBitsToUint(PlanetLightValues[base].x);
    for(uint source=0u;source<count;++source)
    {
        uint at=base+1u+4u*source;
        PlanetLight light=PlanetLight(PlanetLightValues[at],PlanetLightValues[at+1u],PlanetLightValues[at+2u]);
        vec3 incoming;
        vec3 energy=PlanetDirectEnergy(planet,light,radial,altitude,incoming);
        if(!any(greaterThan(energy,vec3(0.0)))) continue;
        if(altitude<top)
        {
            energy*=PlanetBeamTransmission(index,source,families,radial,altitude,point,
                incoming,footprint,light.PositionRadius);
        }
        else
        {
            // A grazing stellar ray can enter the shell below a high receiver.
            // Query the first intersection, never the radial point underneath.
            vec3 direction=PlanetDensityPosition(planet,incoming);
            float metric=length(direction);
            direction/=metric;
            float mu=dot(radial,direction);
            if(mu<0.0)
            {
                float toDisk=planet.Shape.x*max(0.0,WorldLength(light.PositionRadius.xyz
                    -point/planet.Shape.x)-light.PositionRadius.w);
                vec4 cut=PlanetClipSegment(planet.Shape.x,top,altitude,mu,metric*toDisk,false);
                if(cut.w!=0.0)
                {
                    vec3 entry=normalize(radial+direction*(cut.x/(planet.Shape.x+altitude)));
                    energy*=PlanetCloudCachedTransmission(index,source,entry,top,
                        point+incoming*(cut.x/metric),incoming,footprint);
                }
            }
        }
        scattered+=energy*PlanetRayleighDisk(incoming,light.Direction.w,view,planet.Chemistry.y);
    }
    return scattered;
}

void PlanetBuildViewSource(uint index, uvec2 pixel)
{
    if (pixel.x >= PlanetViewSourceWidth || pixel.y >= PlanetViewSourceHeight) return;
    PlanetData planet = Planets[index].Surface;
    if (!PlanetViewSourceEligible(planet)) return;
    PlanetLocalRay camera = PlanetCameraRay(index, vec3(1.0, 0.0, 0.0));
    if (planet.Shape.w>0.0 && camera.Altitude < PlanetOpaqueHeight(planet)) return;
    vec2 limits = PlanetSkyLimits(planet, camera.Altitude);
    vec2 gaps = PlanetSkyAngularGaps(planet, camera.Altitude);
    bool ground = pixel.y < PlanetViewSourceHeight / 2u;
    float v = float(pixel.y % (PlanetViewSourceHeight / 2u)) / float(PlanetViewSourceHeight / 2u - 1u);
    float chord = v * (2.0 - v);
    float complement = (1.0 - v) * (1.0 - v) * (1.0 + chord);
    float mu = ground ? -complement + limits.x * chord * chord : mix(limits.x, limits.y, v * v);
    float gap = ground ? gaps.x * chord * chord : mix(gaps.x, gaps.y, v * v);
    float transverse = sqrt(max(0.0, gap * (2.0 - gap)));
    float azimuth = 6.283185307179586 * float(pixel.x) / float(PlanetViewSourceWidth);
    vec3 densityDirection = PlanetSkyBasis(camera.Radial)
        * vec3(transverse * cos(azimuth), transverse * sin(azimuth), mu);
    vec3 direction = normalize(PlanetPhysicalPosition(planet, densityDirection));
    uint base = PlanetViewSourceBase(index) + (pixel.y * PlanetViewSourceWidth + pixel.x) * PlanetViewSourceCells;
    if(planet.Shape.w==0.0 && camera.Altitude>planet.Shape.z && pixel.y+1u==PlanetViewSourceHeight)
    {
        // At the outer tangent the optical path has zero length, but its
        // incident source has a unique one-sided limit at the point of contact.
        vec3 radial=PlanetSkyBasis(camera.Radial)*vec3(-mu*cos(azimuth),-mu*sin(azimuth),transverse);
        vec3 source=PlanetScatteredField(index,radial,planet.Shape.z,-direction)
            +PlanetDiffuseGasIncident(index,radial,planet.Shape.z);
        for(uint cell=0u;cell<PlanetViewSourceCells;++cell)
            PlanetSkyValues[base+cell]=vec4(source,0.0);
        return;
    }
    float distance;
    bool opaqueEnd;
    PlanetLocalRay ray = PlanetViewSourceRay(index, direction, distance, opaqueEnd);
    float closest = clamp(-(planet.Shape.x + ray.Altitude) * ray.Mu, 0.0, distance);
    float altitude = PlanetAltitude(planet.Shape.x, ray.Altitude, ray.Mu, closest);
    float tangentMu = abs(((planet.Shape.x + ray.Altitude) * ray.Mu + closest) / (planet.Shape.x + altitude));
    float firstColumn = PlanetFiniteColumn(planet.Shape.x + altitude, 0.0, tangentMu, closest, planet.Rayleigh.w);
    float lastColumn = PlanetFiniteColumn(planet.Shape.x + altitude, 0.0, tangentMu, distance - closest, planet.Rayleigh.w);
    float total = firstColumn + lastColumn;
    vec3 beta=planet.Rayleigh.rgb+planet.MieExtinction.rgb+planet.Absorption.rgb;
    float depth=0.0;
    if(planet.Shape.w==0.0 && total>0.0)
        depth=PlanetScaledOpticalDepth(vec3(max(beta.x,max(beta.y,beta.z))),
            vec2(total,-altitude/planet.Rayleigh.w),ray.MetricLength).x;

    if(planet.Shape.w==0.0 && (!(distance>0.0) || !(total>0.0) || isinf(depth) || isnan(depth)))
    {
        for (uint node = 0u; node < PlanetViewSourceCells; ++node)
            PlanetSkyValues[base + node] = vec4(0.0, 0.0, 0.0, -1.0);
        return;
    }
    float cloudTop=0.0;
    uint families=0u;
    if(planet.Shape.w>0.0 && planet.State.w>0u && Scene.PlanetVolumetricClouds!=0)
    {
        for(uint slot=0u;slot<4u;++slot)
        {
            vec3 shape=PlanetClouds[4u*index+slot].Shape.xyz;
            if(shape.z>0.0) cloudTop=max(cloudTop,shape.y);
        }
        if(PlanetWeatherQuadrants(index)) families=PlanetCloudFamilies(index,15u);
    }
    for (uint cell = 0u; cell < PlanetViewSourceCells; ++cell)
    {
        float target=0.5*(PlanetViewColumnFraction(cell,depth)+PlanetViewColumnFraction(cell+1u,depth))*total;
        bool outward = target >= firstColumn;
        float column = outward ? lastColumn : firstColumn;
        float fraction = column > 0.0 ? (outward ? target - firstColumn : target) / column : 0.0;
        float begin = outward ? closest : 0.0;
        float end = outward ? distance : closest;
        vec2 point=PlanetOpacityPoint(planet,outward,begin,end,altitude,tangentMu,column,fraction);
        vec3 radial = normalize(ray.Radial + point.x / (planet.Shape.x + ray.Altitude) * ray.Direction);
        vec3 incident=vec3(0.0);
        if(distance>0.0)
        {
            // The table covers a full revolution, independent of display FOV.
            float width=(6.28318530718/float(PlanetViewSourceWidth))
                *(planet.Shape.x+point.y)*length(cross(camera.Radial,radial));
            incident=cloudTop>0.0
                ? PlanetShadowedViewSource(index,radial,point.y,-direction,width,cloudTop,families)
                : PlanetScatteredField(index,radial,point.y,-direction);
            incident+=PlanetDiffuseGasIncident(index,radial,point.y);
        }
        PlanetSkyValues[base + cell] = vec4(incident, 0.0);
    }
}
#endif

vec3 PlanetReadViewSourceNode(uvec4 addresses, vec4 weights, uint node)
{
    return weights.x * PlanetSkyValues[addresses.x + node].rgb
        + weights.y * PlanetSkyValues[addresses.y + node].rgb
        + weights.z * PlanetSkyValues[addresses.z + node].rgb
        + weights.w * PlanetSkyValues[addresses.w + node].rgb;
}

struct PlanetViewGasRay
{
    float First;
    float Span;
    float ChartDepth;
    bool OpaqueEnd;
    float Total;
    float Altitude;
    float Mu;
    uvec4 Addresses;
    vec4 Weights;
    vec3 Depth;
    vec3 Albedo;
};

// All clear intervals cut by clouds on this ray share the same angular
// stencil and reference column. Distances remain in ellipsoidal density space.
bool PlanetPrepareViewGasRay(uint index, PlanetLocalRay local, vec3 direction, out PlanetViewGasRay path)
{
    PlanetData planet = Planets[index].Surface;
    if (!PlanetViewSourceEligible(planet)) return false;
    PlanetLocalRay camera = PlanetCameraRay(index, direction);
    if (planet.Shape.w>0.0 && camera.Altitude < PlanetOpaqueHeight(planet)) return false;
    PlanetLocalRay origin = PlanetViewSourceRay(index, direction, path.Span, path.OpaqueEnd);
    if (!(path.Span > 0.0)) return false;
    path.Altitude = origin.Altitude;
    path.Mu = origin.Mu;
    path.Total = PlanetFiniteColumn(planet.Shape.x, origin.Altitude, origin.Mu, path.Span, planet.Rayleigh.w);
    if (!(path.Total > 0.0)) return false;
    vec3 delta = (local.OriginHigh - origin.OriginHigh) + (local.OriginLow - origin.OriginLow);
    path.First = dot(delta, direction) * local.MetricLength;
    vec3 basisDirection = transpose(PlanetSkyBasis(camera.Radial)) * camera.Direction;
    vec2 gaps = PlanetSkyAngularGaps(planet, camera.Altitude);
    float gap = PlanetSkyRayGap(camera);
    bool ground = gap < gaps.x;
    float v = ground ? 1.0 - sqrt(1.0 - sqrt(clamp(gap / gaps.x, 0.0, 1.0)))
        : sqrt(clamp((gap - gaps.x) / max(1e-30, gaps.y - gaps.x), 0.0, 1.0));
    vec2 coordinate = vec2(mod(atan(basisDirection.y, basisDirection.x) / 6.283185307179586, 1.0)
        * float(PlanetViewSourceWidth), v * float(PlanetViewSourceHeight / 2u - 1u));
    uvec2 cell = uvec2(floor(coordinate));
    cell.y = min(cell.y, PlanetViewSourceHeight / 2u - 2u);
    vec2 weight = coordinate - vec2(cell);
    // A tiny negative azimuth can round to a full turn. Retain the
    // fraction before wrapping the left column back to zero.
    cell.x %= PlanetViewSourceWidth;
    if (!ground) cell.y += PlanetViewSourceHeight / 2u;
    uint base = PlanetViewSourceBase(index);
    uint right = (cell.x + 1u) % PlanetViewSourceWidth;
    path.Addresses = base + PlanetViewSourceCells * uvec4(cell.y * PlanetViewSourceWidth + cell.x,
        cell.y * PlanetViewSourceWidth + right, (cell.y + 1u) * PlanetViewSourceWidth + cell.x,
        (cell.y + 1u) * PlanetViewSourceWidth + right);
    path.Weights = vec4((1.0 - weight.x) * (1.0 - weight.y), weight.x * (1.0 - weight.y),
        (1.0 - weight.x) * weight.y, weight.x * weight.y);
    if(planet.Shape.w==0.0)
        for(uint corner=0u;corner<4u;++corner)
            if(path.Weights[corner]>0.0 && PlanetSkyValues[path.Addresses[corner]].w<0.0) return false;
    vec3 beta = planet.Rayleigh.rgb + planet.MieExtinction.rgb + planet.Absorption.rgb;
    path.Depth = beta * (path.Total / local.MetricLength);
    path.ChartDepth=planet.Shape.w==0.0 ? max(path.Depth.x,max(path.Depth.y,path.Depth.z)) : 0.0;
    if(isinf(path.ChartDepth) || isnan(path.ChartDepth)) return false;
    for (int channel = 0; channel < 3; ++channel)
        path.Albedo[channel] = beta[channel] > 0.0 ? planet.Rayleigh[channel] / beta[channel] : 0.0;
    return true;
}

// Intersect the chart [0,span] with the physical interval before adding
// its width to a much larger camera distance. The four terms are the
// lengths of the two intervals and the two opposite-end separations.
float PlanetViewOverlap(float origin,float span,float metric,vec2 interval,
    out float first,out float remainingAfter)
{
    vec2 outer = PlanetSplitSum(span,-origin);
    first = clamp(fma(interval.x,metric,origin),0.0,span);
    float available = fma(-interval.x,metric,outer.x)+outer.y;
    remainingAfter = fma(-interval.y,metric,outer.x)+outer.y;
    float farEnd = fma(interval.y,metric,origin);
    return max(0.0,min(min(span,(interval.y-interval.x)*metric),min(farEnd,available)));
}

bool PlanetViewGasPortion(uint index, PlanetViewGasRay path, float metricLength, vec2 interval,
    out vec3 radiance, out vec3 transmission)
{
    PlanetData planet = Planets[index].Surface;
    float first,remainingAfter;
    float length = PlanetViewOverlap(path.First,path.Span,metricLength,interval,first,remainingAfter);
    float before = PlanetFiniteColumn(planet.Shape.x, path.Altitude, path.Mu, first, planet.Rayleigh.w);
    float partAltitude = PlanetAltitude(planet.Shape.x, path.Altitude, path.Mu, first);
    float partMu = ((planet.Shape.x + path.Altitude) * path.Mu + first) / (planet.Shape.x + partAltitude);
    float amount = PlanetFiniteColumn(planet.Shape.x, partAltitude, partMu, length, planet.Rayleigh.w);
    // A camera-ray cache cannot answer a finite query starting behind
    // its opaque boundary. Only an already extinguished suffix can be omitted.
    if(path.OpaqueEnd && remainingAfter<0.0)
    {
        vec3 tau=path.Depth*(amount/path.Total);
        if(min(tau.x,min(tau.y,tau.z))<192.695) return false;
    }
    vec3 beta = planet.Rayleigh.rgb + planet.MieExtinction.rgb + planet.Absorption.rgb;
    radiance = vec3(0.0);
    transmission = vec3(1.0);
    if (!(amount > 0.0)) return true;

    // Measure each cached source interval from the beginning of *this*
    // physical gas column. A thin gap can have a representable optical
    // depth even when (before+amount)/total rounds onto before/total.
    float lower = -before;
    float lowerFraction = 0.0;
    vec3 sourceAtLower = vec3(0.0);
    bool haveSource = false;
    for (uint node = 0u; node <= PlanetViewSourceCells; ++node)
    {
        uint right = min(node, PlanetViewSourceCells - 1u);
        float nextFraction = PlanetViewColumnFraction(right + 1u, path.ChartDepth);
        float upper = node == PlanetViewSourceCells ? amount
            : fma(0.5 * (lowerFraction + nextFraction), path.Total, -before);
        lowerFraction = nextFraction;
        if (upper > 0.0 && lower < amount)
        {
            uint left = node > 0u ? node - 1u : 0u;
            if (!haveSource)
                sourceAtLower = PlanetReadViewSourceNode(path.Addresses,path.Weights,left);
            vec3 sourceAtUpper = left == right ? sourceAtLower
                : PlanetReadViewSourceNode(path.Addresses,path.Weights,right);
            float start = max(0.0,lower);
            float end = min(amount,upper);
            if (end > start)
            {
                // The first and last half-cells extend their representative
                // as a constant source, including at a rounded chart endpoint.
                vec3 first = sourceAtLower, last = sourceAtUpper;
                if (left != right)
                {
                    first = mix(sourceAtLower,sourceAtUpper,(start-lower)/(upper-lower));
                    last = mix(sourceAtLower,sourceAtUpper,(end-lower)/(upper-lower));
                }
                vec3 tau = beta * ((end-start)/metricLength);
                vec3 attenuated = exp(-tau), opacity, moment;
                for (int channel=0; channel<3; ++channel)
                {
                    float x=tau[channel];
                    opacity[channel]=x<0.01 ? x*(1.0-x*(0.5-x/6.0)) : 1.0-attenuated[channel];
                    // Integral of u*tau*exp(-tau*u), u in [0,1].
                    // Near zero the two terms of the closed form cancel.
                    moment[channel]=x<0.25
                        ? x*(0.5+x*(-1.0/3.0+x*(0.125+x*(-1.0/30.0+x/144.0))))
                        : opacity[channel]/x-attenuated[channel];
                }
                radiance += transmission * path.Albedo * ((opacity-moment)*first+moment*last);
                transmission *= attenuated;
            }
            sourceAtLower = sourceAtUpper;
            haveSource = true;
        }
        if (upper >= amount) break;
        lower = upper;
    }
    transmission = exp(-beta * (amount / metricLength));
    return true;
}

bool PlanetViewGasInterval(uint index, PlanetLocalRay local, vec3 direction, float distance,
    out vec3 radiance, out vec3 transmission)
{
    PlanetViewGasRay path;
    if (PlanetPrepareViewGasRay(index, local, direction, path))
    {
        return PlanetViewGasPortion(index,path,local.MetricLength,vec2(0.0,distance),radiance,transmission);
    }
    radiance = vec3(0.0);
    transmission = vec3(1.0);
    return false;
}
#endif
