#ifndef NPGS_PLANET_INCIDENT_TEXTURE
#define NPGS_PLANET_INCIDENT_TEXTURE

// This filtered view is derived from the compensated light accumulator.
// Latitude/altitude stay within their own tile; longitude has one periodic
// endpoint. Fields occupy separate nine-slice slabs of the same 3D image.
layout(set=0,binding=55) uniform sampler3D PlanetIncidentTexture;
#ifdef NPGS_PLANET_LIGHT_WRITE
layout(rgba32f,set=0,binding=56) uniform writeonly image3D PlanetIncidentImage;
void PlanetStoreIncident(uint slot, uint chart, uvec3 cell, uint field, vec3 value)
{
    uint columns=uint(imageSize(PlanetIncidentImage).x)/17u;
    ivec3 tile=ivec3(17u*(slot%columns),9u*(slot/columns),9u*(field+chart*PlanetIncidentFields));
    imageStore(PlanetIncidentImage,tile+ivec3(cell),vec4(value,0.0));
    if(cell.x==0u) imageStore(PlanetIncidentImage,tile+ivec3(16,cell.y,cell.z),vec4(value,0.0));
}
#endif
vec3 PlanetSampleIncident(uint slot, uint chart, vec3 coordinate, uint field)
{
    ivec3 size=textureSize(PlanetIncidentTexture,0);
    uint columns=uint(size.x)/17u;
    vec3 tile=vec3(17u*(slot%columns),9u*(slot/columns),9u*(field+chart*PlanetIncidentFields));
    return textureLod(PlanetIncidentTexture,(tile+coordinate+0.5)/vec3(size),0.0).rgb;
}
#endif
