#ifndef NPGS_PLANET_REFLECTION_SURFACE
#define NPGS_PLANET_REFLECTION_SURFACE
#include "WorldMaterialScratch.glsl"
vec4 ReadReflectionPixel(uint plane,uint index) { return ReadMaterialPixel(plane,index); }
void WriteReflectionPixel(uint plane,uint index,vec4 value) { WriteMaterialPixel(plane,index,value); }
#endif
