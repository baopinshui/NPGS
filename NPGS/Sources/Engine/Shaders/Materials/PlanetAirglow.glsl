#ifndef NPGS_PLANET_AIRGLOW
#define NPGS_PLANET_AIRGLOW

// Compact, normalized layer. The C1 edge needs no screen-space rim mask.
float PlanetAirglowProfile(vec4 profile,float altitude)
{
    float x=(altitude-profile.x)/profile.y;
    float shape=max(0.0,1.0-x*x);
    return (15.0/16.0)*shape*shape/profile.y;
}

vec3 PlanetIntegrateAirglow(uint index,PlanetLocalRay ray,vec4 gas,
    PlanetRingSegments rings,float footprintMeters)
{
    PlanetData planet=Planets[index].Surface;
    vec3 result=vec3(0.0);
    float cloudTop=0.0;
    for(uint layer=0u;layer<4u;++layer)
    {
        PlanetCloudLayer cloud=PlanetClouds[4u*index+layer];
        if(cloud.Shape.z>0.0) cloudTop=max(cloudTop,cloud.Shape.y);
    }
    const vec4 nodes=vec4(.1834346425,.5255324099,.7966664774,.9602898565);
    const vec4 weights=vec4(.3626837834,.3137066459,.2223810345,.1012285363);
    for(uint lineIndex=0u;lineIndex<3u;++lineIndex)
    {
        PlanetAirglowLine line=PlanetEmissions[index].Airglow[lineIndex];
        if(!(line.Profile.y>0.0)) continue;
        PlanetRingSegments shells=PlanetCloudIntervals(planet,ray,line.Profile.zw,gas.y/ray.MetricLength);
        bool cloudsBelow=cloudTop<line.Profile.z;
        for(int side=0;side<shells.Count;++side)
        {
            PlanetPathInterval shell=PlanetRingIntervalAt(shells,side);
            float length=PlanetSplitDifference(shell.Last,shell.First);
            float centre=shell.First.x+(shell.First.y+0.5*length);
            vec3 cloudTransmission=cloudsBelow
                ? PlanetCloudSegmentTransmission(index,ray,0.0,centre,footprintMeters) : vec3(1.0);
            for(uint sampleIndex=0u;sampleIndex<8u;++sampleIndex)
            {
                uint pair=sampleIndex/2u;
                float node=(sampleIndex%2u==0u ? -1.0 : 1.0)*nodes[pair];
                float distance=centre+0.5*length*node;
                float mapped=distance*ray.MetricLength;
                float altitude=PlanetAltitude(planet.Shape.x,ray.Altitude,ray.Mu,mapped);
                vec3 transmission=PlanetSegmentTransmittance(planet,ray,0.0,mapped);
                transmission*=cloudsBelow ? cloudTransmission
                    : PlanetCloudSegmentTransmission(index,ray,0.0,distance,footprintMeters);
                float ringLength=0.0;
                for(int ringSide=0;ringSide<rings.Count;++ringSide)
                {
                    PlanetPathInterval ring=PlanetRingIntervalAt(rings,ringSide);
                    vec2 last=PlanetPathMinimum(vec2(distance,0.0),ring.Last);
                    ringLength+=max(0.0,PlanetSplitDifference(last,ring.First));
                }
                if(ringLength>0.0)
                    transmission*=exp(-planet.RingShape.w*ringLength/(2.0*planet.RingShape.z));
                result+=0.5*length*weights[pair]*PlanetAirglowProfile(line.Profile,altitude)
                    *transmission*line.Spectrum.rgb;
            }
        }
    }
    return result;
}
#endif
