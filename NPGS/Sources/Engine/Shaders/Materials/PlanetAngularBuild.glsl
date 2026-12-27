layout(std430, set=0, binding=30) coherent buffer PlanetAngularScratch { uint AngularWords[]; };

vec4 PlanetResidualMoment(uint group, uint field)
{
    uint at = PlanetResidualWords * group + 4u * field;
    return uintBitsToFloat(uvec4(AngularWords[at], AngularWords[at+1u], AngularWords[at+2u], AngularWords[at+3u]));
}

uint AngularCounts() { return PlanetAngularPrefix; }
uint AngularStarts() { return AngularCounts()+PlanetAngularBins; }
uint AngularBlocks() { return AngularStarts()+PlanetAngularBins; }
uint AngularSources() { return AngularBlocks()+256u; }
uint AngularGroups() { return AngularSources()+PlanetSourceCount; }
uint AngularBin(vec3 direction)
{
    vec3 a=abs(direction);
    uint axis=a.x>=a.y && a.x>=a.z ? 0u : (a.y>=a.z ? 1u : 2u);
    float major=direction[axis];
    vec2 uv=axis==0u ? direction.yz : (axis==1u ? direction.xz : direction.xy);
    uv=0.5+0.5*uv/abs(major);
    uvec2 cell=min(uvec2(uv*float(PlanetAngularSide)),uvec2(PlanetAngularSide-1u));
    uint face=2u*axis+(major<0.0 ? 1u : 0u);
    return (face*PlanetAngularSide+cell.y)*PlanetAngularSide+cell.x;
}
vec4 AngularRead(uint group,uint field)
{
    uint at=AngularGroups()+16u*group+4u*field;
    return uintBitsToFloat(uvec4(AngularWords[at],AngularWords[at+1u],AngularWords[at+2u],AngularWords[at+3u]));
}
void AngularWrite(uint group,uint field,vec4 value)
{
    uint at=AngularGroups()+16u*group+4u*field;
    uvec4 word=floatBitsToUint(value);
    for(uint k=0u;k<4u;++k) AngularWords[at+k]=word[k];
}
float AngularPower(vec3 energy) { return dot(energy,vec3(0.2126,0.7152,0.0722)); }

uint AngularChanges() { return AngularGroups()+16u*PlanetAngularBins; }

uint AngularFlags() { return AngularChanges()+PlanetSourceCount; }
uint AngularDirty() { return AngularFlags()+PlanetSourceCount; }
uint AngularGroupHistory(uint planetIndex)
{
    uint slot=PlanetFrames[planetIndex].State.w/(PlanetLightCellStride * PlanetLightCells);
    return 4u*(1u+PlanetReceiverCount)*PlanetSourceCount+4u*PlanetAngularBins*slot;
}
