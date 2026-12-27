#ifndef NPGS_PLANET_GAS_FIELD_CHARTS
#define NPGS_PLANET_GAS_FIELD_CHARTS

// Two overlapping paraboloid charts have no polar coordinate singularity.
// The extra rim covers |z| < 0.2 for continuous chart blending.
vec3 PlanetParaboloidNormal(vec2 cell,vec2 extent,uint chart)
{
    vec2 p=1.25*(2.0*cell/extent-1.0);
    float square=dot(p,p);
    return vec3(2.0*p,(chart==0u ? 1.0 : -1.0)*(1.0-square))/(1.0+square);
}

vec2 PlanetParaboloidCoordinate(vec3 radial,vec2 extent,uint chart)
{
    float sign=chart==0u ? 1.0 : -1.0;
    return (0.5+0.4*radial.xy/(1.0+sign*radial.z))
        *extent;
}

vec3 PlanetGasFieldNormal(uint longitude,uint latitude,uint chart)
{
    return PlanetParaboloidNormal(vec2(longitude,latitude),
        vec2(PlanetLightLongitude-1u,PlanetLightLatitude-1u),chart);
}

vec2 PlanetGasFieldCoordinate(vec3 radial,uint chart)
{
    return PlanetParaboloidCoordinate(radial,
        vec2(PlanetLightLongitude-1u,PlanetLightLatitude-1u),chart);
}

void PlanetReadGasCharts(uint base,vec3 radial,uint height,float heightFraction,uint fields,
    out PlanetIncidentMoments moments,out vec3 irradiance,out PlanetFirstMoment firstMoment)
{
    vec3 result[10];
    for(uint k=0u;k<fields;++k) result[k]=vec3(0.0);
    float blend=smoothstep(-0.15,0.15,radial.z);
    for(uint chart=0u;chart<2u;++chart)
    {
        float chartWeight=chart==0u ? blend : 1.0-blend;
        if(chartWeight==0.0) continue;
        vec2 coordinate=PlanetGasFieldCoordinate(radial,chart);
        uvec2 first=min(uvec2(coordinate),uvec2(PlanetLightLongitude-2u,PlanetLightLatitude-2u));
        vec2 fraction=coordinate-vec2(first);
        for(uint corner=0u;corner<4u;++corner)
        {
            uvec2 step=uvec2(corner&1u,corner>>1u),cell=first+step;
            vec2 weights=mix(1.0-fraction,fraction,vec2(step));
            float weight=chartWeight*weights.x*weights.y;
            uint low=base+PlanetLightCellStride*(chart*PlanetLightChartCells
                +(height*PlanetLightLatitude+cell.y)*PlanetLightLongitude+cell.x);
            uint high=low+PlanetLightCellStride*PlanetLightLatitude*PlanetLightLongitude;
            vec3 traceLow=vec3(0.0),traceHigh=vec3(0.0);
            for(uint k=0u;k<3u;++k)
            {
                traceLow+=PlanetLightValues[low+k].rgb+PlanetLightValues[low+PlanetIncidentFields+k].rgb;
                traceHigh+=PlanetLightValues[high+k].rgb+PlanetLightValues[high+PlanetIncidentFields+k].rgb;
            }
            bvec3 logarithmic=greaterThan(min(traceLow,traceHigh),vec3(0.0));
            vec3 trace=vec3(0.0);
            for(int channel=0;channel<3;++channel)
                if(logarithmic[channel]) trace[channel]=exp(mix(log(traceLow[channel]),log(traceHigh[channel]),heightFraction));
            for(uint k=0u;k<fields;++k)
            {
                vec3 a=PlanetLightValues[low+k].rgb+PlanetLightValues[low+PlanetIncidentFields+k].rgb;
                vec3 b=PlanetLightValues[high+k].rgb+PlanetLightValues[high+PlanetIncidentFields+k].rgb;
                vec3 value=mix(a,b,heightFraction);
                for(int channel=0;channel<3;++channel)
                    if(logarithmic[channel]) value[channel]=trace[channel]
                        *mix(a[channel]/traceLow[channel],b[channel]/traceHigh[channel],heightFraction);
                result[k]+=weight*value;
            }
        }
    }
    moments=PlanetIncidentMoments(result[0],result[1],result[2],result[3],result[4],result[5]);
    irradiance=result[6];
    firstMoment=PlanetFirstMoment(vec3(0.0),vec3(0.0),vec3(0.0));
    if(fields>7u) firstMoment=PlanetFirstMoment(result[7],result[8],result[9]);
}
#endif
