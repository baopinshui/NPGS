#ifndef NPGS_WORLD_MATERIAL_SCRATCH
#define NPGS_WORLD_MATERIAL_SCRATCH
// World propagation is complete. One direct layer owns these eight existing
// planes until its producer/consumer pair finishes; they are not a history.
layout(std430,set=1,binding=12) buffer WorldMaterialScratch { uvec4 MaterialPixels[]; };
uint MaterialPixelCapacity() { return uint(MaterialPixels.length())/8u; }
uint MaterialPixelAddress(uint plane,uint pixel) { return plane*MaterialPixelCapacity()+pixel; }
vec4 ReadMaterialPixel(uint plane,uint pixel)
{
    return uintBitsToFloat(MaterialPixels[MaterialPixelAddress(plane,pixel)]);
}
void WriteMaterialPixel(uint plane,uint pixel,vec4 value)
{
    MaterialPixels[MaterialPixelAddress(plane,pixel)]=floatBitsToUint(value);
}
#ifndef NPGS_MATERIAL_COORD
#define NPGS_MATERIAL_COORD gl_FragCoord
#endif
uint PlanetMaterialPixel()
{
    uint pixel=uint(NPGS_MATERIAL_COORD.y)*uint(Scene.Resolution.x)+uint(NPGS_MATERIAL_COORD.x);
    return pixel%MaterialPixelCapacity();
}
#endif
