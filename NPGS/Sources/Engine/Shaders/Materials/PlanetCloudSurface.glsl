#ifndef NPGS_PLANET_CLOUD_SURFACE
#define NPGS_PLANET_CLOUD_SURFACE
#include "PlanetTwoStream.h"

// An unresolved, optically thick aerosol column is a relightable material.
// Its reflectance comes from the same column closure as the volume, while
// fine weather/albedo remains local instead of entering a coarse light grid.
float PlanetPhotosphereSurface(uint index,PlanetLocalRay ray,vec3 direction,
    vec2 interval,vec2 endpointHeights,vec2 footprintCone,bool cachedCamera,out WorldVolumeResult result)
{
    PlanetData planet=Planets[index].Surface;
    result=WorldVolume(vec3(0.0),1.0);
    uint layer=4u;
    for(uint candidate=0u;candidate<4u;++candidate)
        if(PlanetClouds[4u*index+candidate].State.w==1u
            && PlanetClouds[4u*index+candidate].Shape.z>0.0) layer=candidate;
    if(layer==4u) return 0.0;
    PlanetCloudLayer reference=PlanetClouds[4u*index+layer];
    PlanetCloudLayer cloud=reference;
    float highest=max(endpointHeights.x,endpointHeights.y);
    float closest=clamp(-(planet.Shape.x+ray.Altitude)*ray.Mu,
        interval.x*ray.MetricLength,interval.y*ray.MetricLength);
    float lowest=PlanetAltitude(planet.Shape.x,ray.Altitude,ray.Mu,closest);
    for(uint other=0u;other<4u;++other)
    {
        PlanetCloudLayer above=PlanetClouds[4u*index+other];
        // The sorted layer intervals already separate disjoint upper decks.
        // Only a second material inside this finite chord invalidates the
        // one-column closure; a remote upper cloud is composed by its caller.
        if(other!=layer && above.Shape.z>0.0 && above.Shape.y>lowest
            && above.Shape.x<highest) return 0.0;
    }
    float nominal=cloud.Shape.y-cloud.Shape.x;
    float groupScale=max(0.6*nominal,0.004*cloud.Shape.w);
    if(footprintCone.x+footprintCone.y*interval.y<=0.125*groupScale) return 0.0;
    float distance=0.5*(interval.x+interval.y);
    vec3 radial=ray.Radial;
    vec4 weather=vec4(0.0);
    float altitude=0.0,thickness=0.0,slope=0.0;
    float convection=0.0,columnMass=0.0;
    // Locate the visible optical skin using the shared height field. These
    // are two surface intersection refinements, not a density ray march.
    for(uint refinement=0u;refinement<2u;++refinement)
    {
        float mapped=distance*ray.MetricLength;
        radial=normalize(ray.Radial+mapped/(planet.Shape.x+ray.Altitude)*ray.Direction);
        slope=-dot(radial,ray.Direction)*ray.MetricLength;
        if(slope<=0.3) return 0.0;
        weather=PlanetReadWeather(index,layer,PlanetCloudBodyRadial(index,radial));
        cloud=PlanetAerosolOptics(reference,planet.Thermal.x,weather);
        thickness=nominal*(weather.w-weather.z);
        convection=smoothstep(0.15,0.85,weather.y);
        columnMass=PlanetPhotosphereMass(1.0,convection);
        float meanExtinction=dot(cloud.Extinction.rgb,vec3(0.3333333333));
        float target=slope/(meanExtinction*thickness);
        float lower=0.0,upper=1.0;
        // The thin upper sheet creates a genuine gap in density. Inverting
        // the monotone mass avoids Newton division by zero inside that gap.
        for(uint solve=0u;solve<7u;++solve)
        {
            float middle=0.5*(lower+upper);
            if(columnMass-PlanetPhotosphereMass(middle,convection)>target) lower=middle;
            else upper=middle;
        }
        float height=0.5*(lower+upper);
        altitude=cloud.Shape.x+nominal*weather.z+thickness*height;
        float hit=PlanetGroundDistance(planet.Shape.x+altitude,ray.Altitude-altitude,ray.Mu);
        if(hit<0.0) return 0.0;
        distance=hit/ray.MetricLength;
    }
    if(distance<=interval.x || distance>=interval.y) return 0.0;
    float base=cloud.Shape.x+nominal*weather.z;
    float firstAltitude=endpointHeights.x;
    float lastAltitude=endpointHeights.y;
    float firstMass=PlanetPhotosphereMass((firstAltitude-base)/thickness,convection);
    float lastMass=PlanetPhotosphereMass((lastAltitude-base)/thickness,convection);
    float maximumExtinction=max(cloud.Extinction.x,max(cloud.Extinction.y,cloud.Extinction.z));
    float clippedDepth=max(0.0,columnMass-firstMass)*thickness
        *maximumExtinction/slope;
    float clippedTail=lastMass*thickness*maximumExtinction/slope;
    // Measure an entrance cut in optical depth, not empty height above the
    // envelope. A complete column starts at its outer bound and loses no mass.
    // The narrow fade ends at 2% beam attenuation; cuts into the skin use volume.
    // The bottom profile starts at zero density. Test omitted mass here too:
    // a rounded shell endpoint must not alternate between volume and column.
    if(clippedDepth>=0.02 || clippedTail>=0.02) return 0.0;
    float mass=thickness*(firstMass-lastMass);
    vec3 depth=cloud.Extinction.rgb*(mass/slope);
    float smallest=min(depth.x,min(depth.y,depth.z));
    float weight=smoothstep(12.0,20.0,smallest)*smoothstep(0.3,0.6,slope)
        // Match the density's unresolved weight. Local weather thickness must
        // not decide which bands use a different illumination representation.
        *smoothstep(0.125,0.75,(footprintCone.x+footprintCone.y*distance)/groupScale)
        *(1.0-smoothstep(0.01,0.05,thickness/(planet.Shape.x*slope*slope)))
        *(1.0-smoothstep(0.0,0.02,clippedDepth))
        *(1.0-smoothstep(0.0,0.02,clippedTail));
    if(weight==0.0) return 0.0;
#ifdef NPGS_PLANET_COLUMN_PREPARE
    if(weight!=1.0) return weight;
#endif

    vec3 reflectance,emissivity;
    for(int channel=0;channel<3;++channel)
    {
        float albedo=cloud.Scattering[channel]/cloud.Extinction[channel];
        vec2 response=PlanetDiffuseLayer(depth[channel]*slope,albedo,cloud.Extinction.w);
        reflectance[channel]=response.x;
        emissivity[channel]=max(0.0,1.0-response.x-response.y);
    }
    vec3 normal=PlanetSurfaceNormal(planet,radial);
    vec3 irradiance=PlanetGroundIncidentAt(index,radial,altitude,normal,bvec3(true));
    vec3 upward,downward;
    // Only the light arriving from above is external to this layer. Adding
    // its cached upward flux would count the cloud reflection a second time.
    PlanetReadCloudFlux(index,radial,cloud.Shape.y,upward,downward);
    float temperature=planet.Thermal.x*exp(-Planets[index].Climate.Control.x*altitude/planet.Thermal.x);
    vec3 radiance=reflectance*(irradiance+downward)*0.3183098861837907
        +emissivity*ThermalRadiance(temperature);
    vec3 transmission=exp(-depth);
    result=WorldVolume(vec3(0.0),1.0);
    [[dont_unroll]] for(uint side=0u;side<2u;++side)
    {
        if(side==1u && all(equal(result.Transmission,vec3(0.0)))) break;
        vec2 span=side==0u ? vec2(interval.x,distance) : vec2(distance,interval.y);
        WorldVolumeResult gas=PlanetAtmospherePath(index,ray,direction,
            PlanetPathInterval(vec2(span.x,0.0),vec2(span.y,0.0)),cachedCamera);
        result.Radiance+=result.Transmission*gas.Radiance;
        result.Transmission*=gas.Transmission;
        if(side==0u)
        {
            result.Radiance+=result.Transmission*radiance;
            result.Transmission*=transmission;
        }
    }
    return weight;
}

#ifdef NPGS_PLANET_COLUMN_PREPARE
bool PlanetPhotosphereOpaquePath(uint index,PlanetLocalRay ray,vec3 direction,
    vec4 gas,float maximumMeters,vec2 footprintCone,bool cachedCamera,out WorldVolumeResult result)
{
    PlanetData planet=Planets[index].Surface;
    result=WorldVolume(vec3(0.0),1.0);
    if(planet.Shape.w>0.0 || gas.w==0.0 || planet.RingShape.w>0.0) return false;
    // This closure ends on an optically opaque interior, not on a foreground
    // cut. Transparent channels and clipped/interior views keep finite transport.
    if(!all(equal(PlanetSegmentTransmittance(planet,ray,gas.x,gas.y),vec3(0.0)))) return false;
    for(uint layer=0u;layer<4u;++layer)
    {
        PlanetCloudLayer cloud=PlanetClouds[4u*index+layer];
        if(cloud.State.w!=1u || !(cloud.Shape.z>0.0)) continue;
        bool upperDeck=false;
        for(uint other=0u;other<4u;++other)
        {
            PlanetCloudLayer above=PlanetClouds[4u*index+other];
            upperDeck=upperDeck || (other!=layer && above.Shape.z>0.0 && above.Shape.y>cloud.Shape.x);
        }
        // This whole-path shortcut cannot replace the separate upper-layer
        // transport. The interval-level column closure remains available.
        if(upperDeck) return false;
        vec2 endpointHeights;
        PlanetRingSegments segments=PlanetCloudIntervalsWithHeights(planet,ray,cloud.Shape.xy,
            maximumMeters,endpointHeights);
        if(segments.Count==0) continue;
        if(PlanetPhotosphereSurface(index,ray,direction,segments.Near,endpointHeights,
            footprintCone,cachedCamera,result)!=1.0)
            return false;
        float mapped=segments.Near.y*ray.MetricLength;
        vec3 radial=normalize(ray.Radial+mapped/(planet.Shape.x+ray.Altitude)*ray.Direction);
        vec3 upward,downward;
        PlanetReadCloudFlux(index,radial,cloud.Shape.x,upward,downward);
        // The lower layers already contribute to this shared interface flux.
        // Use its diffuse angular closure beneath the resolved outer column.
        result.Radiance+=result.Transmission*upward*0.3183098861837907;
        result.Transmission=vec3(0.0);
        WorldVolumeResult front=PlanetAtmospherePath(index,ray,direction,
            PlanetPathInterval(vec2(gas.x/ray.MetricLength,0.0),vec2(segments.Near.x,0.0)),cachedCamera);
        result.Radiance=front.Radiance+front.Transmission*result.Radiance;
        return true;
    }
    return false;
}
#endif
#endif
