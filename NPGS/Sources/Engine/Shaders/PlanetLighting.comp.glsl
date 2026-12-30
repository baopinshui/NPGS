#version 450
#extension GL_KHR_shader_subgroup_basic : require
#extension GL_KHR_shader_subgroup_shuffle : require
#pragma shader_stage(compute)
#define NPGS_PLANET_LIGHT_WRITE
#include "Common/ScaledVector.glsl"
#include "Materials/PlanetAtmosphere.glsl"
#include "Materials/PlanetGasIncidentCache.glsl"
#define NPGS_PLANET_INCIDENT_COLUMN
layout(std430,set=0,binding=50) buffer PlanetIncidentColumnBuffer { vec4 SharedIncidentColumns[]; };
#ifndef NPGS_PLANET_INCIDENT_ONLY
shared vec3 IncidentColumn[512];
#endif
uint IncidentColumnHeight;
vec3 ReadIncidentColumn(uint node)
{
#ifdef NPGS_PLANET_INCIDENT_ONLY
    return SharedIncidentColumns[IncidentColumnHeight*512u+node].rgb;
#else
    return IncidentColumn[node];
#endif
}
shared float IncidentHorizon;
shared uint CachedIncidentColumn;

vec3 PlanetIlluminationTransmittance(PlanetData planet, float altitude, float mu, float metric)
{
    if (CachedIncidentColumn == 0u) return PlanetTransmittanceToSpace(planet, altitude, mu, metric);
    if (CachedIncidentColumn == 2u)
    {
        float coordinate = PlanetGasIncidentCoordinate(mu);
        uint first = min(uint(coordinate),254u) + (mu < 0.0 ? 0u : 256u);
        vec3 logarithm = mix(ReadIncidentColumn(first), ReadIncidentColumn(first+1u), coordinate-float(first%256u));
        vec3 transmission = exp(-exp(logarithm+PlanetGasIncidentLogDensity(planet,altitude,mu))/metric);
        return mix(vec3(1.0),transmission,greaterThan(planet.Rayleigh.rgb,vec3(0.0)));
    }
    if (mu < IncidentHorizon) return vec3(0.0);
    bool inward = mu < 0.0;
    float height=altitude-PlanetOpaqueHeight(planet);
    float tangent = height - (planet.Shape.x+altitude)*mu*mu/(1.0+sqrt(max(0.0,1.0-mu*mu)));
    float u = inward ? 0.636619772368*asin(sqrt(clamp(tangent/height,0.0,1.0)))
        : pow(mu,0.333333333333);
    float coordinate = u*255.0;
    uint first = min(uint(coordinate),254u) + (inward ? 0u : 256u);
    vec3 logarithm = mix(ReadIncidentColumn(first),ReadIncidentColumn(first+1u),coordinate-float(first%256u));
    return exp(-exp(logarithm)/metric);
}
#include "Materials/PlanetLighting.glsl"
#include "Materials/PlanetAngularBuild.glsl"
#include "Materials/PlanetSkyDelta.glsl"
#ifndef NPGS_PLANET_INCIDENT_SIZE
#define NPGS_PLANET_INCIDENT_SIZE 256
#endif
layout(local_size_x = NPGS_PLANET_INCIDENT_SIZE) in;
layout(push_constant) uniform PlanetLightingArgs { uint PlanetIndex; uint Phase; uint SourceCount; uint Incremental; } Lighting;
struct PlanetEmissionUpdate { uvec4 Source; vec4 Previous; };
layout(std430, set = 0, binding = 28) readonly buffer PlanetEmissionUpdates { PlanetEmissionUpdate EmissionUpdates[]; };
shared vec3 Sum[NPGS_PLANET_INCIDENT_SIZE];
shared vec3 Remainder[NPGS_PLANET_INCIDENT_SIZE];

// Neumaier 补偿保留亮源之下的弱场；减旧加新后不丢掉夜侧能量。
void AddMoment(inout vec3 high, inout vec3 low, vec3 value)
{
    precise vec3 sum = high + value;
    precise vec3 left = (high-sum)+value;
    precise vec3 right = (value-sum)+high;
    low += mix(right,left,greaterThanEqual(abs(high),abs(value)));
    high = sum;
}
// Each subgroup retains a compensated pair. Cross-subgroup exchange uses a
// disjoint output slot, so two barriers suffice for the complete workgroup.
void IncidentSubgroupPair(inout vec3 high,inout vec3 low)
{
    for(uint step=gl_SubgroupSize/2u;step>0u;step>>=1u)
    {
        vec3 otherHigh=subgroupShuffleXor(high,step);
        vec3 otherLow=subgroupShuffleXor(low,step);
        if(gl_SubgroupInvocationID<step)
        {
            AddMoment(high,low,otherHigh);
            AddMoment(high,low,otherLow);
        }
    }
    high=subgroupShuffle(high,0u);low=subgroupShuffle(low,0u);
}
void ReduceIncidentMoments(inout vec3 high,inout vec3 low)
{
    IncidentSubgroupPair(high,low);
    if(gl_NumSubgroups==1u) return;
    if(gl_SubgroupInvocationID==0u)
    {
        Sum[gl_SubgroupID]=high;Remainder[gl_SubgroupID]=low;
    }
    barrier();
    if(gl_SubgroupID==0u)
    {
        high=vec3(0.0);low=vec3(0.0);
        for(uint i=gl_SubgroupInvocationID;i<gl_NumSubgroups;i+=gl_SubgroupSize)
        {
            AddMoment(high,low,Sum[i]);AddMoment(high,low,Remainder[i]);
        }
        IncidentSubgroupPair(high,low);
        if(gl_SubgroupInvocationID==0u)
        {
            Sum[gl_WorkGroupSize.x-1u]=high;Remainder[gl_WorkGroupSize.x-1u]=low;
        }
    }
    barrier();
    high=Sum[gl_WorkGroupSize.x-1u];low=Remainder[gl_WorkGroupSize.x-1u];
}

uint AggregateVisits=0u,GeometryRejects=0u;
vec3 CellVariation=vec3(0),CellVariationLow=vec3(0);
shared vec3 CellErrorBudget;
shared uint CellNeedsFull;




PlanetLight ReadPhoton(uint index)
{
    uint at = 4u * index;
    return PlanetLight(PlanetPhotonValues[at], PlanetPhotonValues[at+1u], PlanetPhotonValues[at+2u]);
}
float LightMagnitude(vec3 value) { return max(value.x, max(value.y, value.z)); }
void AccumulatePhoton(PlanetData planet, PlanetLight light, vec3 radial, float altitude, vec3 normal,
    inout vec3 values[10], inout vec3 errors[10])
{
    light.Energy.rgb *= 1.0 - light.Energy.w;
    if (!(LightMagnitude(abs(light.Energy.rgb)) > 0.0)) return;
    vec3 direction;
    vec3 energy = PlanetDirectEnergy(planet, light, radial, altitude, direction);
    AddMoment(CellVariation,CellVariationLow,abs(energy));
    float parallel = (1.0 + light.Direction.w + light.Direction.w * light.Direction.w) / 3.0;
    float perpendicular = 0.5 * (1.0 - parallel);
    vec3 isotropic = energy * perpendicular;
    vec3 axial = energy * (parallel - perpendicular);
    AddMoment(values[0], errors[0], isotropic + axial * direction.x * direction.x);
    AddMoment(values[1], errors[1], isotropic + axial * direction.y * direction.y);
    AddMoment(values[2], errors[2], isotropic + axial * direction.z * direction.z);
    if (!PlanetHasIncidentVolume(planet))
    {
        AddMoment(values[3], errors[3], energy * direction.x);
        AddMoment(values[4], errors[4], energy * direction.y);
        AddMoment(values[5], errors[5], energy * direction.z);
    }
    else
    {
        AddMoment(values[3], errors[3], axial * direction.x * direction.y);
        AddMoment(values[4], errors[4], axial * direction.x * direction.z);
        AddMoment(values[5], errors[5], axial * direction.y * direction.z);
    }
    AddMoment(values[6], errors[6], energy * max(0.0, dot(normal, direction)));
    vec3 first = energy * (0.5 * (1.0 + light.Direction.w));
    AddMoment(values[7], errors[7], first * direction.x);
    AddMoment(values[8], errors[8], first * direction.y);
    AddMoment(values[9], errors[9], first * direction.z);
}

const uint CoarseResidualSpan=PlanetAngularSide/CoarseResidualSide;
const uint CoarseResidualChildren=CoarseResidualSpan*CoarseResidualSpan;
bool CanUseCoarseResidual()
{
    return Lighting.SourceCount>PlanetAngularBins;
}
uint CoarseResidualBin(uint group,uint child)
{
    uint x=group%CoarseResidualSide,y=(group/CoarseResidualSide)%CoarseResidualSide;
    uint face=group/(CoarseResidualSide*CoarseResidualSide);
    return (face*PlanetAngularSide+CoarseResidualSpan*y+child/CoarseResidualSpan)
        *PlanetAngularSide+CoarseResidualSpan*x+child%CoarseResidualSpan;
}
void WriteCoarseResidual(uint node,uint field,vec4 value)
{
    uint at=PlanetResidualWords*node+4u*field;uvec4 words=floatBitsToUint(value);
    for(uint c=0u;c<4u;++c) AngularWords[at+c]=words[c];
}
void BuildCoarseResidual()
{
    uint group=gl_GlobalInvocationID.x;
    if(!CanUseCoarseResidual() || group>=CoarseResidualCount || PlanetResidualChanged==0u) return;
    vec3 energy=vec3(0.0),energyLow=vec3(0.0),axis=vec3(0.0);
    vec3 firstX=vec3(0.0),firstY=vec3(0.0),firstZ=vec3(0.0);
    vec3 xx=vec3(0.0),yy=vec3(0.0),zz=vec3(0.0),xy=vec3(0.0),xz=vec3(0.0),yz=vec3(0.0);
    float nearest=1e30;
    PlanetData planet=Planets[Lighting.PlanetIndex].Surface;
    float maximumTravel=max(1.0,planet.Shape.y)*(1.0+max(0.0,planet.Shape.z)/planet.Shape.x);
    uint nearMask[8];
    for(uint word=0u;word<8u;++word) nearMask[word]=0u;
    uint nearWords=0u;
    for(uint child=0u;child<CoarseResidualChildren;++child)
    {
        uint bin=CoarseResidualBin(group,child);
        vec4 e=AngularRead(bin,1u),d=AngularRead(bin,2u),p=AngularRead(bin,0u);
        vec3 flux=e.rgb*(1.0-e.w);
        if(!any(greaterThan(flux,vec3(0.0)))) continue;
        float distance=max(0.0,WorldLength(p.xyz)-p.w);
        // A nearby bin must not force every distant neighbour back to fine work.
        // This partition covers every field altitude and keeps all of its energy.
        if(distance<=maximumTravel*(1.0+1.0/0.00005))
        {
            uint word=child/32u;
            nearMask[word]|=1u<<(child%32u);
            nearWords|=1u<<word;
            continue;
        }
        AddMoment(energy,energyLow,flux);
        axis+=AngularPower(flux)*d.xyz;
        nearest=min(nearest,distance);
        vec3 first=flux*(0.5*(1.0+d.w));
        firstX+=first*d.x;firstY+=first*d.y;firstZ+=first*d.z;
        float parallel=(1.0+d.w+d.w*d.w)/3.0,perpendicular=0.5*(1.0-parallel);
        vec3 isotropic=flux*perpendicular,axial=flux*(parallel-perpendicular);
        xx+=isotropic+axial*d.x*d.x;yy+=isotropic+axial*d.y*d.y;zz+=isotropic+axial*d.z*d.z;
        xy+=axial*d.x*d.y;xz+=axial*d.x*d.z;yz+=axial*d.y*d.z;
    }
    vec3 direction=dot(axis,axis)>0.0 ? normalize(axis) : vec3(0.0,1.0,0.0);
    float width=0.0;
    for(uint child=0u;child<CoarseResidualChildren;++child)
    {
        if((nearMask[child/32u]&(1u<<(child%32u)))!=0u) continue;
        uint bin=CoarseResidualBin(group,child);
        vec4 e=AngularRead(bin,1u),d=AngularRead(bin,2u);
        if(any(greaterThan(e.rgb*(1.0-e.w),vec3(0.0))))
            width=max(width,length(d.xyz-direction)+sqrt(max(0.0,2.0-2.0*d.w)));
    }
    WriteCoarseResidual(group,0u,vec4(direction,width));
    WriteCoarseResidual(group,1u,vec4(nearest,uintBitsToFloat(nearWords),0.0,0.0));
    WriteCoarseResidual(group,2u,vec4(energy+energyLow,0.0));
    WriteCoarseResidual(group,3u,vec4(firstX,0.0));WriteCoarseResidual(group,4u,vec4(firstY,0.0));
    WriteCoarseResidual(group,5u,vec4(firstZ,0.0));WriteCoarseResidual(group,6u,vec4(xx,0.0));
    WriteCoarseResidual(group,7u,vec4(yy,0.0));WriteCoarseResidual(group,8u,vec4(zz,0.0));
    WriteCoarseResidual(group,9u,vec4(xy,0.0));WriteCoarseResidual(group,10u,vec4(xz,0.0));
    WriteCoarseResidual(group,11u,vec4(yz,0.0));
    // RGB moment fields retain their layout; unused alpha stores sparse membership.
    for(uint word=0u;word<8u;++word)
        AngularWords[PlanetResidualWords*group+4u*(3u+word)+3u]=nearMask[word];
}
// The residual already represents broad illumination. Preserve its RGB moments
// under a finite cone transfer; nearby sources still expand to their fine bins.
bool AccumulateResidualCone(uint group,PlanetData planet,vec3 radial,float altitude,
    vec3 normal,float travel,inout vec3 values[10],inout vec3 errors[10])
{
    vec3 flux=PlanetResidualMoment(group,2u).rgb;
    if(!any(greaterThan(flux,vec3(0.0)))) return true;
    vec4 cone=PlanetResidualMoment(group,0u);
    float nearest=PlanetResidualMoment(group,1u).x-travel;
    if(nearest<=0.0 || travel>0.00005*nearest) { ++GeometryRejects;return false; }
    float cosineRadius=max(-1.0,1.0-0.5*cone.w*cone.w);
    // Hemisphere-spanning residuals are not representable by one source disc.
    if(cosineRadius<=0.0) return false;
    float sineRadius=sqrt(max(0.0,(1.0-cosineRadius)*(1.0+cosineRadius)));
    vec3 direction=cone.xyz;
    PlanetLight proxy=PlanetLight(vec4(0.0),vec4(1.0,1.0,1.0,0.0),vec4(direction,cosineRadius));
    vec3 transmission=PlanetDirectEnergyGeometry(planet,proxy,radial,altitude,1.0,sineRadius,direction);
    ++AggregateVisits;
    AddMoment(CellVariation,CellVariationLow,abs(transmission*flux));
    for(uint k=0u;k<6u;++k)
    {
        uint field=!PlanetHasIncidentVolume(planet) && k>=3u ? k : 6u+k;
        AddMoment(values[k],errors[k],transmission*PlanetResidualMoment(group,field).rgb);
    }
    for(uint k=0u;k<3u;++k)
        AddMoment(values[7u+k],errors[7u+k],transmission*PlanetResidualMoment(group,3u+k).rgb);
    float cosine=dot(normal,cone.xyz);
    float width=sineRadius*sqrt(max(0.0,1.0-cosine*cosine));
    vec3 irradiance=normal.x*PlanetResidualMoment(group,3u).rgb
        +normal.y*PlanetResidualMoment(group,4u).rgb+normal.z*PlanetResidualMoment(group,5u).rgb;
    if(cosine>=width) irradiance=max(irradiance,vec3(0.0));
    else if(cosine<=-width) irradiance=vec3(0.0);
    else
    {
        float lower=-cosine/width;
        float positive=cosine*PlanetDiskVisibleFraction(lower)
            +width*0.212206590789*pow(max(0.0,1.0-lower*lower),1.5);
        irradiance=flux*positive;
    }
    AddMoment(values[6],errors[6],transmission*irradiance);
    return true;
}

void AccumulateCoarseResidual(PlanetData planet,vec3 radial,float altitude,vec3 normal,
    inout vec3 values[10],inout vec3 errors[10])
{
    float travel=WorldLength(PlanetPhysicalPosition(planet,radial*(1.0+altitude/planet.Shape.x)));
    for(uint group=gl_LocalInvocationID.x;group<CoarseResidualCount;group+=gl_WorkGroupSize.x)
    {
        bool consumed=AccumulateResidualCone(group,planet,radial,altitude,normal,travel,values,errors);
        uint words=floatBitsToUint(PlanetResidualMoment(group,1u).y);
        while(words!=0u)
        {
            uint word=uint(findLSB(words));
            words&=words-1u;
            uint mask=floatBitsToUint(PlanetResidualMoment(group,3u+word).w);
            while(mask!=0u)
            {
                uint child=32u*word+uint(findLSB(mask));
                mask&=mask-1u;
                uint bin=CoarseResidualBin(group,child);
                AccumulatePhoton(planet,PlanetLight(AngularRead(bin,0u),AngularRead(bin,1u),AngularRead(bin,2u)),
                    radial,altitude,normal,values,errors);
            }
        }
        if(!consumed)
            for(uint child=0u;child<CoarseResidualChildren;++child)
            {
                uint mask=floatBitsToUint(PlanetResidualMoment(group,3u+child/32u).w);
                if((mask&(1u<<(child%32u)))!=0u) continue;
                uint bin=CoarseResidualBin(group,child);
                AccumulatePhoton(planet,PlanetLight(AngularRead(bin,0u),AngularRead(bin,1u),AngularRead(bin,2u)),
                    radial,altitude,normal,values,errors);
            }
    }
}

uint PlanetIncidentColumnMode(PlanetData planet)
{
    bool pureGas = planet.Shape.w == 0.0 && planet.Rayleigh.w > 0.0
        && all(equal(planet.MieExtinction.rgb, vec3(0.0))) && all(equal(planet.Absorption.rgb, vec3(0.0)));
    return PlanetHasIncidentVolume(planet) ? (pureGas ? 2u : (planet.Shape.w > 0.0 ? 1u : 0u)) : 0u;
}
vec3 BuildIncidentColumn(PlanetData planet,float altitude,uint node,uint mode)
{
    if(mode==2u) return PlanetGasIncidentLogColumn(planet,altitude,PlanetGasIncidentMu(node));
    float u=float(node%256u)/255.0;
    float bottom=PlanetOpaqueHeight(planet),height=altitude-bottom;
    float tangent=height*pow(sin(1.570796326795*u),2.0);
    float mu=node<256u
        ? -sqrt(max(0.0,(height-tangent)*(2.0*(planet.Shape.x+bottom)+height+tangent)))/(planet.Shape.x+altitude)
        : u*u*u;
    vec3 tau=PlanetOpticalDepth(planet,PlanetColumnLookup(planet,altitude,mu));
    return log(max(tau,vec3(1e-30)));
}
void BuildSharedIncidentColumns()
{
    if(PlanetResidualChanged==0u)return;
    uint index=gl_GlobalInvocationID.x;
    if(index>=512u*PlanetLightAltitude)return;
    PlanetData planet=Planets[Lighting.PlanetIndex].Surface;
    uint mode=PlanetIncidentColumnMode(planet);
    if(mode==0u)return;
    float altitude=PlanetFieldAltitude(planet,index/512u);
    SharedIncidentColumns[index]=vec4(BuildIncidentColumn(planet,altitude,index%512u,mode),0);
}
void IntegrateIncident()
{
    if (PlanetResidualChanged == 0u) return;
    uint cell = gl_WorkGroupID.x;
    if (cell >= PlanetLightCells) return;
    uint lane = gl_LocalInvocationID.x;
    PlanetData planet = Planets[Lighting.PlanetIndex].Surface;
    uint longitude = cell % PlanetLightLongitude;
    uint latitude = (cell / PlanetLightLongitude) % PlanetLightLatitude;
    uint chart = cell / PlanetLightChartCells;
    uint height = (cell / (PlanetLightLongitude * PlanetLightLatitude)) % PlanetLightAltitude;
    IncidentColumnHeight=height;
    uint fieldBase=PlanetFrames[Lighting.PlanetIndex].State.w;
    vec4 region=(Lighting.Incremental&4u)!=0u ? PlanetStoredFieldRegion(fieldBase) : PlanetFieldRegion(Lighting.PlanetIndex);
    // The second chart covers the whole receiver; it never depends on the camera cap.
    bool gas=planet.Shape.w==0.0 && planet.Rayleigh.w>0.0 && PlanetHasIncidentVolume(planet);
    if(!gas && chart!=0u && region.w>=3.14159265359) return;
    vec3 radial = gas ? PlanetGasFieldNormal(longitude,latitude,chart)
        : chart==0u ? PlanetFieldNormal(region,longitude,latitude) : PlanetGlobalFieldNormal(longitude,latitude);
    float altitude = PlanetFieldAltitude(planet, height);
    if (lane == 0u)
    {
        CachedIncidentColumn=PlanetIncidentColumnMode(planet);
        float bottom=PlanetOpaqueHeight(planet),height=altitude-bottom;
        IncidentHorizon = planet.Shape.w>0.0
            ? -sqrt(height*(2.0*(planet.Shape.x+bottom)+height))/(planet.Shape.x+altitude) : -1.0;
    }
    barrier();
#ifndef NPGS_PLANET_INCIDENT_ONLY
    if (CachedIncidentColumn != 0u)
    {
        for (uint node = lane; node < 512u; node += gl_WorkGroupSize.x)
        {
            IncidentColumn[node]=(Lighting.Incremental&32u)!=0u
                ? SharedIncidentColumns[height*512u+node].rgb
                : BuildIncidentColumn(planet,altitude,node,CachedIncidentColumn);
        }
    }
    barrier();
#endif
    vec3 normal = PlanetSurfaceNormal(planet, radial);
    vec3 values[10], errors[10];
    for (uint k = 0u; k < PlanetIncidentFields; ++k) { values[k] = vec3(0.0); errors[k] = vec3(0.0); }
    // The horizon of a projected angular cone is not the sum of the
    // horizons of its individual photons. A sparse +/- photon update
    // is valid only if the resident field was projected per photon.
    bool delta=!CanUseCoarseResidual() && (Lighting.Incremental&4u)!=0u
        && PlanetReserved1==0u && PlanetResidualChanged<Lighting.SourceCount/8u;
    {
        uint count=delta ? PlanetResidualChanged : Lighting.SourceCount;
        uint slot=fieldBase/(PlanetLightCellStride * PlanetLightCells);
        if(!delta && CanUseCoarseResidual())
            AccumulateCoarseResidual(planet,radial,altitude,normal,values,errors);
        else
        for(uint index=lane;index<count;index+=gl_WorkGroupSize.x)
        {
            uint source=delta ? AngularWords[AngularChanges()+index] : index;
            PlanetLight light=ReadPhoton(source);
            AccumulatePhoton(planet,light,radial,altitude,normal,values,errors);
            if(delta)
            {
                uint old=(4u+4u*slot)*Lighting.SourceCount+4u*source;
                light=PlanetLight(PlanetPhotonValues[old],PlanetPhotonValues[old+1u],PlanetPhotonValues[old+2u]);
                light.Energy.rgb=-light.Energy.rgb;
                AccumulatePhoton(planet,light,radial,altitude,normal,values,errors);
            }
        }
    }
    uint base = PlanetFrames[Lighting.PlanetIndex].State.w + PlanetLightCellStride * cell;
    // Error accounting uses flux: every directional second moment is bounded by it.
    // A cancellation that would expose lost low-order energy rebuilds this cell.
    for(uint pass=0u;pass<2u;++pass)
    {
        vec3 high=vec3(0),low=vec3(0);
        if(pass==0u)
            for(uint k=0u;k<3u;++k)
            {
                AddMoment(high,low,values[k]);
                AddMoment(high,low,errors[k]);
            }
        else { high=CellVariation;low=CellVariationLow; }
        ReduceIncidentMoments(high,low);
        if(lane==0u)
        {
            if(pass==0u)
            {
                vec3 fluxHigh=high,fluxLow=low;
                if(delta)
                    for(uint k=0u;k<3u;++k)
                    {
                        AddMoment(fluxHigh,fluxLow,PlanetLightValues[base+k].rgb);
                        AddMoment(fluxHigh,fluxLow,PlanetLightValues[base + PlanetIncidentFields + k].rgb);
                    }
                CellErrorBudget=fluxHigh+fluxLow;
            }
            else
            {
                float operations=float(delta ? 2u*PlanetResidualChanged+1u : Lighting.SourceCount+1u);
                vec3 error=(16.0*3.552713678800501e-15*operations)*(high+low);
                if(delta) error+=vec3(PlanetLightValues[base+8u].w,PlanetLightValues[base+9u].w,PlanetLightValues[base+10u].w);
                CellNeedsFull=delta && (any(lessThan(CellErrorBudget,vec3(0)))
                    || any(greaterThan(error,1e-6*CellErrorBudget))) ? 1u : 0u;
                CellErrorBudget=error;
            }
        }
        barrier();
    }
    if(CellNeedsFull!=0u)
    {
        delta=false;
        for(uint k=0u;k < PlanetIncidentFields;++k) { values[k]=vec3(0);errors[k]=vec3(0); }
        CellVariation=vec3(0);CellVariationLow=vec3(0);
        if(CanUseCoarseResidual())
            AccumulateCoarseResidual(planet,radial,altitude,normal,values,errors);
        else
        for(uint source=lane;source<Lighting.SourceCount;source+=gl_WorkGroupSize.x)
            AccumulatePhoton(planet,ReadPhoton(source),radial,altitude,normal,values,errors);
    }
    for (uint k = 0u; k < PlanetIncidentFields; ++k)
    {
        vec3 total=values[k],tail=errors[k];
        ReduceIncidentMoments(total,tail);
        if (lane == 0u)
        {
            vec3 high = total, low = tail;
            if (delta)
            {
                high = PlanetLightValues[base+k].rgb;
                low = PlanetLightValues[base + PlanetIncidentFields + k].rgb;
                AddMoment(high, low, total);
                AddMoment(high, low, tail);
            }
            PlanetLightValues[base+k].rgb = high;
            PlanetLightValues[base + PlanetIncidentFields + k].rgb = low;
            PlanetStoreIncident(fieldBase/(PlanetLightCellStride*PlanetLightCells),
                chart,uvec3(longitude,latitude,height),k,high+low);
            if (cell!=0u || k<4u || k>7u) PlanetLightValues[base+k].w=0.0;
            PlanetLightValues[base + PlanetIncidentFields + k].w=0.0;
        }
        barrier();
    }
    if(lane==0u)
    {
        if(!delta)
        {
            vec3 flux=vec3(0);
            for(uint k=0u;k<3u;++k) flux+=PlanetLightValues[base+k].rgb+PlanetLightValues[base + PlanetIncidentFields + k].rgb;
            CellErrorBudget=(16.0*3.552713678800501e-15*float(Lighting.SourceCount+1u))*abs(flux);
        }
        PlanetLightValues[base+8u].w=CellErrorBudget.x;
        PlanetLightValues[base+9u].w=CellErrorBudget.y;
        PlanetLightValues[base+10u].w=CellErrorBudget.z;
    }
    vec3 counts=vec3(0.0,AggregateVisits,GeometryRejects),countsLow=vec3(0.0);
    ReduceIncidentMoments(counts,countsLow);
    if (lane==0u)
    {
        PlanetLightValues[base].w=counts.x;
        PlanetLightValues[base+1u].w=counts.y;
        PlanetLightValues[base+2u].w=counts.z;
        PlanetLightValues[base+3u].w=0.0;
        if (cell==0u && (Lighting.Incremental&4u)==0u)
        {
            PlanetLightValues[base+4u].w=region.x;
            PlanetLightValues[base+5u].w=region.y;
            PlanetLightValues[base+6u].w=region.z;
            PlanetLightValues[base+7u].w=region.w;
        }
    }

}
// 每个源继承所在角组的连续解析权重；未选能量完整留在当地剩余场。
void ClassifyAnalyticSources()
{
    uint source = gl_GlobalInvocationID.x;
    if (source >= Lighting.SourceCount || Lighting.Incremental == 0u) return;
    PlanetData planet = Planets[Lighting.PlanetIndex].Surface;
    uint at = 4u * source;
    vec4 energy = PlanetPhotonValues[at+1u];
    uint bin=floatBitsToUint(PlanetPhotonValues[at+3u].x);
    float analytic = AngularRead(bin,1u).w;
    PlanetPhotonValues[at+1u].w = analytic;
    uint slot = PlanetFrames[Lighting.PlanetIndex].State.w / (PlanetLightCellStride * PlanetLightCells);
    uint history = (4u + 4u * slot) * Lighting.SourceCount + at;
    if ((Lighting.Incremental & 4u) != 0u)
    {
        float previousAnalytic = PlanetPhotonValues[history+1u].w;
        vec3 previousResidual = PlanetPhotonValues[history+1u].rgb * (1.0-previousAnalytic);
        vec3 residual = energy.rgb * (1.0-analytic);
        bool changed = any(notEqual(previousResidual, residual));
        if (any(notEqual(previousResidual, vec3(0.0))) || any(notEqual(residual, vec3(0.0))))
            changed = changed || any(notEqual(PlanetPhotonValues[history], PlanetPhotonValues[at]))
                || any(notEqual(PlanetPhotonValues[history+2u], PlanetPhotonValues[at+2u]));
        if(changed)
        {
            // A large radiance collapse will usually expose the low field below
            // the two-float error budget. Choose its positive rebuild up front;
            // the per-cell error check remains for all other delta updates.
            float after=max(LightMagnitude(abs(residual)),uintBitsToFloat(PlanetReserved0));
            if(LightMagnitude(abs(previousResidual))>1e4*after)
                atomicOr(PlanetReserved1,1u);
            uint entry=atomicAdd(PlanetResidualChanged,1u);
            AngularWords[AngularChanges()+entry]=source;
        }
    }


}

shared uint AngularScan[256];
shared vec3 AngularAxis;
shared float AngularDistance;
void PrefixAngular(bool blocks)
{
    uint lane=gl_LocalInvocationID.x;
    uint group=gl_WorkGroupID.x;
    uint count=blocks ? PlanetAngularBins/256u : PlanetAngularBins;
    uint index=group*256u+lane;
    uint source=blocks ? AngularBlocks() : AngularCounts();
    uint value=index<count ? AngularWords[source+index] : 0u;
    AngularScan[lane]=value;
    barrier();
    for(uint step=1u;step<256u;step<<=1u)
    {
        uint previous=lane>=step ? AngularScan[lane-step] : 0u;
        barrier();
        AngularScan[lane]+=previous;
        barrier();
    }
    if(index<count)
        AngularWords[(blocks ? AngularBlocks() : AngularStarts())+index]=AngularScan[lane]-value;
    if(!blocks && lane==255u) AngularWords[AngularBlocks()+group]=AngularScan[255];
}
void ScatterAngular()
{
    uint source=gl_GlobalInvocationID.x;
    if(source>=Lighting.SourceCount) return;
    uvec2 entry=floatBitsToUint(PlanetPhotonValues[4u*source+3u].xy);
    uint start=AngularWords[AngularStarts()+entry.x]+AngularWords[AngularBlocks()+entry.x/256u];
    AngularWords[AngularSources()+start+entry.y]=source;
}
vec3 ReduceAngular(vec3 high,vec3 low)
{
    uint lane=gl_LocalInvocationID.x;
    Sum[lane]=high;Remainder[lane]=low;
    barrier();
    for(uint step=128u;step>0u;step>>=1u)
    {
        if(lane<step)
        {
            AddMoment(Sum[lane],Remainder[lane],Sum[lane+step]);
            AddMoment(Sum[lane],Remainder[lane],Remainder[lane+step]);
        }
        barrier();
    }
    vec3 result=Sum[0]+Remainder[0];
    barrier();
    return result;
}
vec3 ReduceAngularSubgroup(vec3 high,vec3 low)
{
    for(uint step=gl_SubgroupSize/2u;step>0u;step>>=1u)
    {
        vec3 otherHigh=subgroupShuffleXor(high,step);
        vec3 otherLow=subgroupShuffleXor(low,step);
        if(gl_SubgroupInvocationID<step)
        {
            AddMoment(high,low,otherHigh);
            AddMoment(high,low,otherLow);
        }
    }
    return subgroupShuffle(high+low,0u);
}
void ReduceAngularGroups()
{
    uint group=gl_WorkGroupID.x*gl_NumSubgroups+gl_SubgroupID;
    uint bin=group,lane=gl_SubgroupInvocationID;
    if(group>=((Lighting.Incremental&8u)!=0u ? Lighting.SourceCount : PlanetAngularBins)) return;
    if((Lighting.Incremental&8u)!=0u)
    {
        uint source=EmissionUpdates[group].Source.x;
        bin=floatBitsToUint(PlanetPhotonValues[4u*source+3u].x);
        if (EmissionUpdates[group].Source.y != 0u)
        {
            uint slot = PlanetFrames[Lighting.PlanetIndex].State.w / (PlanetLightCellStride * PlanetLightCells);
            uint history = (4u + 4u * slot) * PlanetSourceCount + 4u * source;
            uint previous = AngularBin(PlanetPhotonValues[history+2u].xyz);
            if (previous == bin) return;
            bin = previous;
        }
        // Several edited sources can share a bin; its smallest source index owns the rebuild.
        if(AngularWords[AngularDirty()+bin]!=source) return;
    }
    // A changing clock can leave most receiver-local photons unchanged.
    // Restore their previous groups and rebuild only actual changed bins.
    if((Lighting.Incremental&4u)!=0u && AngularWords[AngularDirty()+bin]==0xffffffffu) return;
    uint count=AngularWords[AngularCounts()+bin];
    if(count==0u)
    {
        if(lane==0u) for(uint k=0u;k<4u;++k) AngularWrite(bin,k,vec4(0));
        return;
    }
    uint start=AngularWords[AngularStarts()+bin]+AngularWords[AngularBlocks()+bin/256u];
    vec3 energy=vec3(0),energyLow=vec3(0),axis=vec3(0),axisLow=vec3(0),ranges=vec3(0),rangesLow=vec3(0);
    for(uint i=lane;i<count;i+=gl_SubgroupSize)
    {
        uint source=AngularWords[AngularSources()+start+i];
        PlanetLight light=ReadPhoton(source);
        float power=AngularPower(light.Energy.rgb);
        AddMoment(energy,energyLow,light.Energy.rgb);
        AddMoment(axis,axisLow,power*light.Direction.xyz);
        if(power>0.0) AddMoment(ranges,rangesLow,vec3(power/WorldLength(light.PositionRadius.xyz),power,0));
    }
    vec3 totalEnergy=ReduceAngularSubgroup(energy,energyLow);
    vec3 mean=ReduceAngularSubgroup(axis,axisLow);
    vec3 totalRanges=ReduceAngularSubgroup(ranges,rangesLow);
    vec3 meanAxis=dot(mean,mean)>0.0 ? normalize(mean) : vec3(0,1,0);
    float distance=totalRanges.x>0.0 ? totalRanges.y/totalRanges.x : 0.0;
    vec3 width=vec3(0),widthLow=vec3(0);
    for(uint i=lane;i<count;i+=gl_SubgroupSize)
    {
        uint source=AngularWords[AngularSources()+start+i];
        PlanetLight light=ReadPhoton(source);
        float power=AngularPower(light.Energy.rgb);
        if(!(power>0.0)) continue;
        float sineRadius=min(1.0,light.PositionRadius.w/WorldLength(light.PositionRadius.xyz));
        vec3 difference=light.Direction.xyz-meanAxis;
        AddMoment(width,widthLow,vec3(power*(sineRadius*sineRadius+2.0*dot(difference,difference)),0,0));
    }
    vec3 totalWidth=ReduceAngularSubgroup(width,widthLow);
    if(lane==0u)
    {
        float sineSquared=totalRanges.y>0.0 ? min(1.0,totalWidth.x/totalRanges.y) : 0.0;
        AngularWrite(bin,0u,vec4(meanAxis*distance,sqrt(sineSquared)*distance));
        AngularWrite(bin,1u,vec4(totalEnergy,0));
        AngularWrite(bin,2u,vec4(meanAxis,sqrt(1.0-sineSquared)));
        AngularWrite(bin,3u,vec4(0));
    }
}
layout(std430,set=0,binding=49) buffer PlanetAngularOrderBuffer { vec4 AngularOrder[]; };
shared uint AngularChosen[PlanetAngularBlockCandidates];
shared vec3 AngularSelected[PlanetAngularBlockCandidates];
shared float AngularBrightest;

bool AngularBetter(vec3 a, vec3 b)
{
    return a.z>b.z || (a.z==b.z && (a.x>b.x
        || (a.x==b.x && floatBitsToUint(a.y)<floatBitsToUint(b.y))));
}
void SortAngularBlocks()
{
    uint lane=gl_LocalInvocationID.x,bin=gl_GlobalInvocationID.x;
    vec3 energy=AngularRead(bin,1u).rgb;
    vec4 position=AngularRead(bin,0u);
    float power=max(energy.x,max(energy.y,energy.z));
    // Keep the brightest candidates in every block first. Angular breadth
    // alone would promote tiny background groups above the actual sun.
    vec3 value=vec3(power,uintBitsToFloat(bin),0.0);
    Sum[lane]=value;
    barrier();
    for(uint width=2u;width<=256u;width<<=1u)
        for(uint step=width/2u;step>0u;step>>=1u)
        {
            vec3 other=Sum[lane^step];
            bool best=((lane&width)==0u)==((lane&step)==0u);
            value=AngularBetter(value,other)==best ? value : other;
            barrier();
            Sum[lane]=value;
            barrier();
        }
    if(lane<PlanetAngularBlockCandidates)
    {
        vec3 chosen=Sum[lane];
        vec4 position=AngularRead(floatBitsToUint(chosen.y),0u);
        chosen.z=position.w>0.001*length(position.xyz) ? 1.0 : 0.0;
        AngularOrder[gl_WorkGroupID.x*PlanetAngularBlockCandidates+lane]=vec4(chosen,0.0);
    }
}
void SumAngularPower()
{
    uint lane=gl_LocalInvocationID.x;
    float threshold=0.0;
    float peak=0.0;
    for(uint candidate=lane;candidate<96u*PlanetAngularBlockCandidates;candidate+=256u)
        peak=max(peak,AngularOrder[candidate].x);
    Sum[lane]=vec3(peak);
    barrier();
    for(uint step=128u;step>0u;step>>=1u)
    {
        if(lane<step) Sum[lane]=max(Sum[lane],Sum[lane+step]);
        barrier();
    }
    if(lane==0u) AngularBrightest=Sum[0].x;
    barrier();
    for(uint rank=0u;rank<PlanetAngularBlockCandidates;++rank)
    {
        vec3 best=vec3(0.0,uintBitsToFloat(0xffffffffu),0.0);
        for(uint candidate=lane;candidate<96u*PlanetAngularBlockCandidates;candidate+=256u)
        {
            vec3 value=AngularOrder[candidate].xyz;
            bool significant=value.x>=0.01*AngularBrightest;
            bool finiteBright=value.z>0.0 && value.x>=0.001*AngularBrightest;
            value.z=significant || finiteBright ? 1.0 : 0.0;
            bool used=false;
            for(uint previous=0u;previous<rank;++previous)
                used=used || AngularChosen[previous]==floatBitsToUint(value.y);
            if(!used && AngularBetter(value,best)) best=value;
        }
        Sum[lane]=best;
        barrier();
        for(uint step=128u;step>0u;step>>=1u)
        {
            if(lane<step && AngularBetter(Sum[lane+step],Sum[lane])) Sum[lane]=Sum[lane+step];
            barrier();
        }
        if(lane==0u)
        {
            AngularChosen[rank]=floatBitsToUint(Sum[0].y);
            AngularSelected[rank]=Sum[0];
        }
        threshold=Sum[0].x;
        barrier();
    }
    if(lane==0u)
    {
        SkyChangeWords[PlanetSkyChangeBase(Lighting.PlanetIndex)]=0u;
        PlanetReserved0=floatBitsToUint(threshold);
        // Keep the selected set in angular-bin order. Brightness changes do
        // not randomly permute source slots and invalidate geometric shadows.
        uint count=0u;
        for(uint rank=0u;rank<PlanetAnalyticCapacity;++rank)
        {
            vec3 selected=AngularSelected[rank];
            float weight=selected.z>AngularSelected[PlanetAnalyticCapacity].z ? 1.0
                : PlanetAnalyticWeight(selected.x,threshold);
            // Keep dim angular bins in the existing residual field. Over the
            // transition each bin contributes w to its analytic disc and 1-w
            // to the directional moments used on both sides of the terminator.
            if(selected.z==0.0 && AngularBrightest>0.0)
            {
                float share=selected.x/AngularBrightest;
                weight*=smoothstep(1.0/262144.0,1.0/65536.0,share);
            }
            if(!(selected.x>0.0 && weight>0.0)) continue;
            uint place=count;
            while(place>0u && floatBitsToUint(AngularOrder[place-1u].y)>floatBitsToUint(selected.y))
            { AngularOrder[place]=AngularOrder[place-1u]; --place; }
            AngularOrder[place]=vec4(selected,weight);
            ++count;
        }
        PlanetAnalyticCount=count;
    }
}
void EmitSkyChange(vec4 position,vec4 energy,vec4 direction)
{
    if(!any(notEqual(energy.rgb,vec3(0.0))))return;
    uint base=PlanetSkyChangeBase(Lighting.PlanetIndex);
    uint at=base+4u+16u*atomicAdd(SkyChangeWords[base],1u);
    float inverseDistance=1.0/WorldLength(position.xyz);
    vec4 fields[4]=vec4[4](position,energy,direction,
        vec4(inverseDistance,position.w*inverseDistance,0,0));
    for(uint field=0u;field<4u;++field)
    {
        uvec4 word=floatBitsToUint(fields[field]);
        for(uint k=0u;k<4u;++k)SkyChangeWords[at+4u*field+k]=word[k];
    }
}
void CompareSkyGroup(uint bin,vec4 energy)
{
    if((Lighting.Incremental&4u)==0u)return;
    uint old=AngularGroupHistory(Lighting.PlanetIndex)+4u*bin;
    vec4 previous=PlanetPhotonValues[old+1u];
    vec3 before=previous.rgb*previous.w;
    vec3 after=energy.rgb*energy.w;
    vec4 position=AngularRead(bin,0u),direction=AngularRead(bin,2u);
    if(all(equal(before,after)) && all(equal(position,PlanetPhotonValues[old]))
        && all(equal(direction,PlanetPhotonValues[old+2u])))return;
    EmitSkyChange(PlanetPhotonValues[old],vec4(-before,0),PlanetPhotonValues[old+2u]);
    EmitSkyChange(position,vec4(after,0),direction);
}
void SelectAngularGroups()
{
    uint bin=gl_GlobalInvocationID.x;
    if(bin>=PlanetAngularBins) return;
    vec4 energy=AngularRead(bin,1u);
    energy.w=0.0;
    uint selected=0u;
    for(uint candidate=0u;candidate<PlanetAnalyticCount;++candidate)
        if(floatBitsToUint(AngularOrder[candidate].y)==bin)
        { energy.w=AngularOrder[candidate].w; selected=candidate; break; }
    AngularWrite(bin,1u,energy);
    CompareSkyGroup(bin,energy);
    if (!(energy.w>0.0)) return;
    uint target=PlanetAnalyticBase(Lighting.PlanetIndex)+1u+4u*selected;
    for(uint k=0u;k<4u;++k) PlanetLightValues[target+k]=AngularRead(bin,k);
    PlanetLightValues[target+1u].rgb = energy.rgb * energy.w;
    vec4 position=PlanetLightValues[target];
    float inverseDistance=1.0/WorldLength(position.xyz);
    PlanetLightValues[target+3u]=vec4(inverseDistance,position.w*inverseDistance,0.0,0.0);
}
void CommitAngularHistory()
{
    uint source=gl_GlobalInvocationID.x;
    if(source<Lighting.SourceCount)
    {
        uint slot=PlanetFrames[Lighting.PlanetIndex].State.w/(PlanetLightCellStride * PlanetLightCells);
        uint old=(4u+4u*slot)*Lighting.SourceCount+4u*source;
        for(uint k=0u;k<4u;++k) PlanetPhotonValues[old+k]=PlanetPhotonValues[4u*source+k];
    }
    if(source<PlanetAngularBins)
        for(uint k=0u;k<4u;++k) PlanetPhotonValues[AngularGroupHistory(Lighting.PlanetIndex)+4u*source+k]=AngularRead(source,k);
}
void RestoreAngularGroups()
{
    uint bin=gl_GlobalInvocationID.x;
    if(bin>=PlanetAngularBins) return;
    for(uint k=0u;k<4u;++k)
        AngularWrite(bin,k,PlanetPhotonValues[AngularGroupHistory(Lighting.PlanetIndex)+4u*bin+k]);
}
void main()
{
#ifdef NPGS_PLANET_INCIDENT_ONLY
    if(gl_GlobalInvocationID.x==0u)
        PlanetLightValues[PlanetAnalyticBase(Lighting.PlanetIndex)] = vec4(uintBitsToFloat(PlanetAnalyticCount),0,0,0);
    IntegrateIncident();
#else
    if(Lighting.Phase==10u) { RestoreAngularGroups(); return; }
    if(Lighting.Phase==8u) { CommitAngularHistory(); return; }
    if(Lighting.Phase==2u) { PrefixAngular(false); return; }
    if(Lighting.Phase==3u) { PrefixAngular(true); return; }
    if(Lighting.Phase==4u) { ScatterAngular(); return; }
    if(Lighting.Phase==5u) { ReduceAngularGroups(); return; }
    if(Lighting.Phase==12u) { BuildSharedIncidentColumns(); return; }
    if(Lighting.Phase==13u) { BuildCoarseResidual(); return; }
    if(Lighting.Phase==11u) { SortAngularBlocks(); return; }
    if(Lighting.Phase==6u) { SumAngularPower(); return; }
    if(Lighting.Phase==7u) { SelectAngularGroups(); return; }
    if (Lighting.Phase == 0u)
    {
        ClassifyAnalyticSources();
        return;
    }
    if (gl_GlobalInvocationID.x == 0u)
        PlanetLightValues[PlanetAnalyticBase(Lighting.PlanetIndex)] = vec4(uintBitsToFloat(PlanetAnalyticCount),0,0,0);
    IntegrateIncident();
#endif
}
