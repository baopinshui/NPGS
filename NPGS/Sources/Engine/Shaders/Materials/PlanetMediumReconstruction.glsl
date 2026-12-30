#ifndef NPGS_PLANET_MEDIUM_RECONSTRUCTION
#define NPGS_PLANET_MEDIUM_RECONSTRUCTION
int PlanetReconstructionStride=2;
bool PlanetDiamondGrid=false;
vec4 PlanetReconstructionBounds; // Set once by the catalog fragment entry.
// Round the bilinear knot over [-halfWidth,halfWidth]. A full half-cell
// gives the quadratic B-spline. A narrower knot still has a continuous
// derivative, positive weights, sum(w)=1 and sum(i*w)=x.
vec3 PlanetMediumWeights(float x,float blend,float halfWidth,out vec3 slope)
{
    float d=clamp(x/halfWidth,-1.0,1.0);
    float rounded=x*d+0.5*halfWidth*(1.0-d*d);
    float width=mix(abs(x),rounded,blend);
    slope=vec3(0.5*(d-1.0),-d,0.5*(d+1.0));
    return vec3(0.5*(width-x),1.0-width,0.5*(width+x));
}

// Local height can jump across a ridge. Use only complete, same-side
// surface hits when looking for the direction of increasing slant range.
float PlanetRangeSlope(vec4 hit,ivec2 pixel,vec2 lo,vec2 hi)
{
    vec2 center=vec2(pixel)+0.5;
    if(any(lessThan(center,lo)) || any(greaterThanEqual(center,hi))) return 0.0;
    uint at=(uint(pixel.y)*uint(Scene.Resolution.x)+uint(pixel.x))%MaterialPixelCapacity();
    vec4 neighbor=ReadMaterialPixel(0u,at);
    if(neighbor.z!=hit.z || neighbor.w<0.0 || ReadMaterialPixel(1u,at).w<=0.0) return 0.0;
    return max(0.0,PlanetSplitDifference(hit.xy,neighbor.xy));
}

// At a tangent, radial shifts change chord depth as sqrt(R dx). When
// bilinear support fails over subpixel relief, look along the contour.
// This never writes depth or replaces the pixel's own ground radiance.
bool PlanetGrazingMedium(vec4 hit,float footprint,vec2 gradient,int radius,
    out vec3 light,out vec3 transmission)
{
    vec2 lo=max(PlanetReconstructionBounds.xy,vec2(0.0,MediumGrid.LayerSphere.y));
    vec2 hi=min(PlanetReconstructionBounds.zw,vec2(Scene.Resolution.x,MediumGrid.LayerSphere.z));
    ivec2 p=ivec2(gl_FragCoord.xy);
    bool sky=hit.z==0.0;
    if(!sky) gradient=vec2(
        PlanetRangeSlope(hit,p-ivec2(1,0),lo,hi)-PlanetRangeSlope(hit,p+ivec2(1,0),lo,hi),
        PlanetRangeSlope(hit,p-ivec2(0,1),lo,hi)-PlanetRangeSlope(hit,p+ivec2(0,1),lo,hi));
    bool swapAxes=abs(gradient.x)>abs(gradient.y);
    if(swapAxes)
    {
        gradient=gradient.yx;
        p=p.yx;
    }
    if(gradient.y==0.0) return false;
    float slope=-gradient.x/gradient.y;
    float total=0.0;
    float inverse=1.0/footprint;
    light=vec3(0.0);
    transmission=vec3(0.0);
    // Step along the major axis. There are at most two bracketing
    // minor-axis vertices per row of the current grid.
    int stride=PlanetReconstructionStride;
    for(int i=-(radius/stride);i<=radius/stride;++i)
    {
        int x=stride*(p.x/stride+i);
        if(abs(x-p.x)>radius) continue;
        float y=float(p.y)+slope*float(x-p.x);
        int start=stride*int(floor(y/float(stride)));
        for(int j=0;j<2;++j)
        {
            ivec2 q=ivec2(x,start+stride*j);
            if(abs(q.y-p.y)>radius) continue;
            ivec2 pixel=swapAxes ? q.yx : q;
            vec2 center=vec2(pixel)+0.5;
            if(any(lessThan(center,lo)) || any(greaterThanEqual(center,hi))) continue;
            uint at=(uint(pixel.y)*uint(Scene.Resolution.x)+uint(pixel.x))%MaterialPixelCapacity();
            vec4 t=ReadMaterialPixel(3u,at);
            if(!(t.w>0.0)) continue;
            vec4 neighbor=ReadMaterialPixel(0u,at);
            if(neighbor.z!=hit.z) continue;
            vec2 offset=vec2(q-p);
            float w;
            if(sky)
            {
                // Equal impact parameter in density coordinates is a local
                // contour of the ray cosine. Integrate along this direction
                // without broadening the support across the cloud horizon.
                float along=offset.x/float(radius);
                float across=(float(q.y)-y)/float(stride);
                float window=(1.0-along*along)*(1.0-across*across);
                w=window*window;
            }
            else
            {
                float depth=PlanetSplitDifference(neighbor.xy,hit.xy)*inverse;
                if(depth*depth>2.0*float(radius*radius)) continue;
                float cost=dot(offset,offset)+depth*depth;
                w=1.0/(cost*cost);
            }
            total+=w;
            light+=w*ReadMaterialPixel(2u,at).rgb;
            transmission+=w*t.rgb;
        }
    }
    if(!(total>0.0)) return false;
    light/=total;
    transmission/=total;
    return true;
}

// The height of a cloud visible on an oblique ray can differ from the
// height of its weather map by kilometres. Evaluate each stellar disk
// where the cloud actually scatters, including the planet's horizon.
vec3 PlanetBankLighting(uint index,PlanetLocalRay ray,vec4 bank,vec4 moment,vec3 dx,vec3 dy)
{
    if(!(bank.w>0.0 && moment.y>0.0)) return vec3(0.0);
    PlanetData planet=Planets[index].Surface;
    float height=MediumGrid.LayerBounds.y*(moment.x/moment.y);
    float distance=PlanetGroundDistance(planet.Shape.x+height,ray.Altitude-height,ray.Mu);
    if(distance<0.0) return vec3(0.0);
    vec3 radial=normalize(ray.Radial+distance/(planet.Shape.x+ray.Altitude)*ray.Direction);
    float mu=-dot(radial,ray.Direction);
    vec3 axis=normalize(planet.SpinAxis.xyz);
    vec4 rotation=PlanetFrames[index].CloudRotation;
    vec3 parallel=axis*dot(axis,bank.xyz);
    vec3 gradient=parallel+(rotation.x+rotation.z)*(bank.xyz-parallel)
        +(rotation.y+rotation.w)*cross(axis,bank.xyz);
    // Convert the grid derivative of apparent cloud height to a slope in
    // ellipsoid coordinates. The dual basis is perpendicular to the ray,
    // so displacing a hit along the ray contributes nothing to the slope.
    vec3 ex=cross(dy,ray.Direction);
    vec3 ey=cross(ray.Direction,dx);
    float span=dot(ex,dx)*distance*float(PlanetReconstructionStride);
    if(abs(span)>0.0)
    {
        vec3 rise=(moment.z*ex+moment.w*ey)*(MediumGrid.LayerBounds.y/span);
        gradient+=0.82*(rise-radial*dot(rise,radial));
    }
    vec3 reference=PlanetSurfaceNormal(planet,radial);
    vec3 facet=PlanetSurfaceNormal(planet,radial-gradient);
    vec3 delta=vec3(0.0);
    uint base=PlanetAnalyticBase(index);
    uint count=floatBitsToUint(PlanetLightValues[base].x);
    for(uint source=0u;source<count;++source)
    {
        uint at=base+1u+4u*source;
        PlanetLight light=PlanetLight(PlanetLightValues[at],PlanetLightValues[at+1u],PlanetLightValues[at+2u]);
        vec3 incoming;
        vec3 energy=PlanetAnalyticEnergy(planet,light,at,radial,height,incoming);
        float flatCos=max(0.0,dot(reference,incoming));
        float facetCos=max(0.0,dot(facet,incoming));
        delta+=energy*(facetCos-flatCos);
    }
    float area=0.69*bank.w*smoothstep(0.0,0.26,moment.y);
    vec3 air=PlanetTransmittanceToSpace(planet,height,mu,ray.MetricLength);
    return (0.31830988618*area)*delta*air;
}

// Estimate the ordering of columns at one representative cloud height.
// The green transmission locates the pixel on the response curve.
// Return the fit weight and the thin-ice prior alongside it.
// Both the mean and the slope come from the finite medium solves.
vec3 PlanetWaterGuide(uint index,PlanetLocalRay ray,float pixelWidth,out vec4 relief)
{
    relief=vec4(0.0);
    PlanetData planet=Planets[index].Surface;
    if(Scene.PlanetVolumetricClouds==0 || !(planet.Shape.w>0.0) || !(ray.Altitude>MediumGrid.LayerBounds.y)
        || !PlanetWeatherQuadrants(index)) return vec3(0.0);
    uint parent=0u;
    while(parent<4u)
    {
        PlanetCloudLayer layer=PlanetClouds[4u*index+parent];
        if(layer.State.w==0u && layer.Shape.z>0.0) break;
        ++parent;
    }
    if(parent==4u) return vec3(0.0);
    PlanetCloudLayer layer=PlanetClouds[4u*index+parent];
    float height=mix(layer.Shape.x,layer.Shape.y,0.36);
    float distance=PlanetGroundDistance(planet.Shape.x+height,ray.Altitude-height,ray.Mu);
    if(distance<0.0) return vec3(0.0);
    vec3 radial=normalize(ray.Radial+distance/(planet.Shape.x+ray.Altitude)*ray.Direction);
    float mu=-dot(radial,ray.Direction);
    float footprint=pixelWidth*distance/ray.MetricLength;
    float blend=smoothstep(0.055,0.31,mu)
        *smoothstep(0.015,0.17,footprint/(layer.Shape.y-layer.Shape.x));
    if(!(blend>0.0)) return vec3(0.0);

    vec3 body=PlanetCloudBodyRadial(index,radial);
    vec4 field=PlanetReadWeather(index,parent,body);
    vec3 slope;
    vec2 cover=PlanetCloudBanks(index,planet,body,planet.State.z^(0x68bc21ebu*(parent+1u)),
        footprint*inversesqrt(mu),field.xw,field.y,layer.Shape.y-layer.Shape.x,slope);
    float q=field.y;
    float waterDepth=PlanetPlumeColumnDepth(field,cover.x);
    float cloud=waterDepth;
    float filament=0.0;
    if(planet.State.w==2u)
    {
        for(uint slot=0u;slot<4u;++slot)
        {
            PlanetCloudLayer ice=PlanetClouds[4u*index+slot];
            if(!(ice.Shape.z>0.0) || ice.State.w!=2u || ice.State.y!=parent) continue;
            float tau=0.022*ice.Extinction.y*(ice.Shape.y-ice.Shape.x)
                *(1.0-smoothstep(0.60,0.90,q));
            filament+=tau*field.w;
            cloud+=tau*cover.y;
        }
    }
    float air=dot(vec3(planet.Rayleigh.y,planet.MieExtinction.y,planet.Absorption.y),
        vec3(planet.Rayleigh.w,planet.MieScattering.w,planet.Absorption.w));
    float opacity=1.0-exp(-cloud/mu);
    float liquid=cloud>0.0 ? waterDepth/cloud : 0.0;
    relief=vec4(slope,blend*opacity*liquid);
    float haze=smoothstep(0.0,0.055,filament)*(1.0-smoothstep(0.02,0.4,field.x));
    return vec3(exp(-(air+cloud)/mu),blend,haze);
}

// Surface pixels gate the same kernel by the native opaque hit. A giant
// instead supplies the guide on its reference ellipsoid.
// Integrate a small part of the scattering lobe on this native ray. The
// range comes from the visible events, not a choice between shell roots.
// A thin layer at grazing incidence may be in front of a second crossing.
float PlanetLocalCloudCover(uint index,PlanetLocalRay ray,float pixelWidth,float distance,
    float mean,float varianceRange,vec4 ground,bool isolated)
{
    PlanetData planet=Planets[index].Surface;
    if(!(distance>0.0) || planet.State.w==0u || !PlanetWeatherQuadrants(index)) return mean;
    uint families=PlanetCloudFamilies(index,15u);
    if(bitCount(families&15u)!=1) return mean;
    uint parent=uint(findLSB(families&15u));
    PlanetCloudLayer layer=PlanetClouds[4u*index+parent];
    if(layer.State.w!=0u || !(layer.Extinction.y>0.0)) return mean;

    float pixel=pixelWidth*distance;
    float width=pixel*float(PlanetReconstructionStride);
    float thickness=layer.Shape.y-layer.Shape.x;
    float resolved=1.0-smoothstep(0.065,0.34,width/thickness);
    // A mean range between separate cloud banks need not lie in either.
    // Suppress point corrections when the stencil spans several depths.
    float reach=0.35*thickness;
    float ratio=varianceRange/(reach*reach);
    resolved*=1.0-smoothstep(0.25,4.0,ratio);
    if(!(resolved>0.0)) return mean;
    uint child=bitfieldExtract(families,int(4u+3u*parent),3)-1u;

    // A narrow, bright edge can come from either phase. Trace its small
    // cross section on this pixel with the same density as the view ray.
    // For a broad liquid lobe retain the mean-free-path neighbourhood.
    float radius=isolated ? 1.375*pixel : max(0.75*width,2.0/layer.Extinction.y);
    float begin=max(0.0,distance-radius);
    float end=distance+radius;
    if(ground.z>0.0)
    {
        // Stored ground distances start at the material anchor.
        vec2 advance;
        float limit=end;
        vec3 direction=PlanetPhysicalPosition(planet,ray.Direction)*ray.MetricLength;
        PlanetReanchorMaterialRay(planet,ray,direction,limit,advance);
        end=min(end,advance.x+(advance.y+(ground.x+ground.y)));
    }
    if(!(end>begin)) return mean;
    if(isolated)
    {
        uint layers=1u<<parent;
        if(child<4u) layers|=1u<<child;
        float step=(end-begin)/5.0;
        float sum=0.0;
        for(int i=0;i<5;++i)
        {
            float at=(begin+(float(i)+0.5)*step)*ray.MetricLength;
            vec3 radial=normalize(ray.Radial+at/(planet.Shape.x+ray.Altitude)*ray.Direction);
            float altitude=PlanetAltitude(planet.Shape.x,ray.Altitude,ray.Mu,at);
            vec4 density=PlanetCloudFamilyDensities(index,radial,altitude,pixel,layers,families,
                false,false,-1,vec4(0.0));
            sum+=density[parent]*layer.Extinction.y;
            if(child<4u) sum+=density[child]*PlanetClouds[4u*index+child].Extinction.y;
        }
        return mix(mean,1.0-exp(-step*sum),resolved);
    }

    float mapped=distance*ray.MetricLength;
    vec3 radial=normalize(ray.Radial+mapped/(planet.Shape.x+ray.Altitude)*ray.Direction);
    vec3 body=PlanetCloudBodyRadial(index,radial);
    vec4 weather=PlanetReadWeather(index,parent,body);
    if(!(weather.x>0.0)) return mean;
    float column=weather.z/weather.x;
    uint seed=planet.State.z^(0x68bc21ebu*(parent+1u));
    float split=layer.Shape.y;
    float iceBase=split;
    if(child<4u)
    {
        PlanetCloudLayer ice=PlanetClouds[4u*index+child];
        iceBase=ice.Shape.x;
        layer.Shape.y=ice.Shape.y;
    }
    float center=PlanetAltitude(planet.Shape.x,ray.Altitude,ray.Mu,mapped);
    if(split>iceBase) resolved*=1.0-smoothstep(iceBase,split,center);
    if(!(resolved>0.0) || center>=split) return mean;
    weather.x=PlanetCloudBanks(index,planet,body,seed,pixel,weather.xw,weather.y,thickness).x;
    weather.zw=PlanetPlumeHeights(weather.y);
    float span=layer.Shape.y-layer.Shape.x;
    float base=layer.Shape.x+span*weather.z;
    float depth=span*(weather.w-weather.z);
    float step=(end-begin)/3.0;
    float sum=0.0;
    for(int i=0;i<3;++i)
    {
        float at=(begin+(float(i)+0.5)*step)*ray.MetricLength;
        float altitude=PlanetAltitude(planet.Shape.x,ray.Altitude,ray.Mu,at);
        float u=(altitude-base)/depth;
        if(u>0.0 && u<1.0)
        {
            vec3 normal=normalize(ray.Radial+at/(planet.Shape.x+ray.Altitude)*ray.Direction);
            vec3 parcel=PlanetCloudBodyRadial(index,normal);
            vec2 boundary;
            sum+=PlanetLiquidCloudDensity(planet,layer,parcel,weather,u,pixel,seed,column,false,boundary);
        }
    }
    float probability=1.0-exp(-step*sum*layer.Extinction.y);
    float variance=mean*(1.0-mean);
    return mix(mean,probability,resolved*variance/(variance+0.027));
}

// A ridge behind an opaque foreground cloud must not split the cloud filter.
// Only inspect the window when its terrain test actually rejects a tap.
// Require complete extinction in every channel and a separated, cloud-dominated
// scattering distribution. Its mean bounds the fraction beyond d by mean/d.
bool PlanetOpaqueForeground(vec4 hit, uint first, uint pitch, uint capacity, int stride)
{
    float nearest=hit.z>0.0 ? hit.x+hit.y : 1e30;
    float farthest=0.0;
    for(int y=0;y<3;++y)
    {
        for(int x=0;x<3;++x)
        {
            uint pixel=first+uint(stride*x);
            if(pixel>=capacity) pixel-=capacity;
            vec4 t=ReadMaterialPixel(3u,pixel);
            if(!(t.w>1.0) || any(notEqual(t.rgb,vec3(0.0)))) return false;
            vec2 moment=unpackHalf2x16(floatBitsToUint(ReadMaterialPixel(2u,pixel).w));
            if(!(moment.y>=0.9)) return false;
            farthest=max(farthest,t.w-1.0);
            vec4 ground=ReadMaterialPixel(0u,pixel);
            if(ground.z>0.0) nearest=min(nearest,ground.x+ground.y);
        }
        first+=pitch;
    }
    return 16.0*farthest<nearest;
}

bool PlanetReconstructFiltered(uint index,vec3 radial,float blend,bool giant,vec3 water,vec4 hit,float footprint,
    PlanetLocalRay ray,float pixelWidth,
    out vec3 light,out vec3 transmission,out vec4 moment)
{
    moment=vec4(0.0);
    int stride=PlanetReconstructionStride;
    vec2 position=(gl_FragCoord.xy-0.5)/float(stride);
    ivec2 center=ivec2(floor(position+0.5));
    ivec2 origin=(center-ivec2(1))*stride;
    ivec2 last=origin+ivec2(2*stride);
    vec4 bounds=PlanetReconstructionBounds;
    // The scratch buffer can wrap between rendering strips. Never read a
    // row that has not been cleared and solved for the current layer.
    if(float(origin.y)<MediumGrid.LayerSphere.y || float(last.y)>=MediumGrid.LayerSphere.z
        || origin.x<0 || last.x>=int(Scene.Resolution.x)
        || any(lessThan(vec2(origin)+0.5,bounds.xy))
        || any(greaterThanEqual(vec2(last)+0.5,bounds.zw))) return false;

    vec2 delta=position-vec2(center);
    float halfWidth=giant || stride<3 ? 0.5 : mix(0.28,0.5,water.y);
    // The slope follows the smooth component alone. The quotient rule
    // below multiplies its contribution by blend, holding the guide fixed.
    vec3 dwx,dwy;
    vec3 wx=PlanetMediumWeights(delta.x,blend,halfWidth,dwx);
    vec3 wy=PlanetMediumWeights(delta.y,blend,halfWidth,dwy);
    vec2 weightGradient=vec2(0.0);
    const float columnTransition=0.42;
    bool localFit=!giant && stride>=3 && water.y<columnTransition;
    float rangeOrigin=0.0,rangeFirst=0.0,rangeSecond=0.0;
    float scatterPower=0.0,flatPower=0.0,weightedRange=0.0;
    vec3 clearSource=vec3(0.0),clearThrough=vec3(0.0);
    float clearMass=0.0;
    // The whole validated 3x3 window lies inside a single scratch strip.
    // Its linear span is smaller than capacity even if the strip wraps.
    uint capacity=MaterialPixelCapacity();
    uint row=uint(origin.y)*uint(Scene.Resolution.x)+uint(origin.x);
    if(row>=capacity) row%=capacity;
    uint pitch=uint(stride)*uint(Scene.Resolution.x);
    uint firstPixel=row;
    bool checkedFront=false,sharedFront=false;
    vec3 lightSum=vec3(0.0),transmissionSum=vec3(0.0);
    float guide=giant ? PlanetGiantGuide(index,radial) : 0.0;
    float rangeScale=blend/0.045;
    float sum=0.0,support=0.0;
    vec3 columnLight=vec3(0.0),columnThrough=vec3(0.0);
    vec3 momentLight=vec3(0.0),momentTransmission=vec3(0.0);
    for(int y=0;y<3;++y)
    {
        for(int x=0;x<3;++x)
        {
            uint pixel=row+uint(stride*x);
            if(pixel>=capacity) pixel-=capacity;
            vec4 t=ReadMaterialPixel(3u,pixel);
            if(!(t.w>0.0))
            {
                if(giant) return false;
                continue;
            }
            float w=wx[x]*wy[y];
            if(!giant)
            {
                vec4 neighbor=ReadMaterialPixel(0u,pixel);
                if(neighbor.z!=hit.z
                    || (hit.z>0.0 && abs(PlanetSplitDifference(neighbor.xy,hit.xy))>8.0*footprint))
                {
                    if(!checkedFront)
                    {
                        checkedFront=true;
                        // Inside the atmosphere both depths use the camera anchor.
                        if(stride>=3 && water.y==0.0 && ray.Altitude<Planets[index].Surface.Shape.z)
                            sharedFront=PlanetOpaqueForeground(hit,firstPixel,pitch,capacity,stride);
                    }
                    if(!sharedFront) continue;
                }
            }
            vec4 l=ReadMaterialPixel(2u,pixel);
            if(giant)
            {
                if(l.w<0.0) return false;
                float deltaGuide=rangeScale*(l.w-guide);
                w/=1.0+deltaGuide*deltaGuide;
            }
            support+=w;
            if(!giant)
            {
                float d=t.y-water.x;
                float filterWeight=1.0/(1.0+5.0*d*d*water.y);
                w*=filterWeight;
                vec2 m=unpackHalf2x16(floatBitsToUint(l.w));
                if(localFit)
                {
                    // Translate by a contributing node before accumulating
                    // the moments. Only the local spread controls confidence.
                    float range=t.w-1.0;
                    if(rangeOrigin==0.0 && m.y>0.0) rangeOrigin=range;
                    float offset=range-rangeOrigin;
                    float contribution=w*m.y;
                    rangeFirst+=contribution*offset;
                    rangeSecond+=contribution*offset*offset;
                    flatPower+=w*w;
                    scatterPower+=contribution*contribution;
                    weightedRange+=contribution*contribution*offset;
                    momentLight+=contribution*l.rgb;
                    momentTransmission+=contribution*t.rgb;

                    // Prefer the clear end of this stencil for the background.
                    float clear=1.0-m.y;
                    clear*=clear;
                    clear*=clear;
                    clear=w*clear*clear;
                    clearMass+=clear;
                    clearSource+=clear*l.rgb;
                    clearThrough+=clear*t.rgb;
                }
                if(water.y>0.0)
                {
                    columnLight+=(w*d)*l.rgb;
                    columnThrough+=(w*d)*t.rgb;
                }
                vec2 deriv=filterWeight*vec2(dwx[x]*wy[y],wx[x]*dwy[y]);
                moment.xy+=w*m;
                moment.zw+=deriv*m.x;
                weightGradient+=deriv*m.y;
            }
            sum+=w;
            lightSum+=w*l.rgb;
            transmissionSum+=w*t.rgb;
        }
        row+=pitch;
    }
    // Do not stretch a weakly supported estimate across a depth break.
    if(!giant && support<0.5) return false;
    float reciprocal=1.0/sum;
    light=reciprocal*lightSum;
    moment.xy*=reciprocal;
    // For H=M1/M0, M0*dH=dM1-H*dM0. A change of opacity at constant
    // height cannot tilt the cloud. Preserve the scattering weight so
    // the contribution of a vanishing cloud also tends to zero.
    if(moment.y>0.0)
        moment.zw=(moment.zw-(moment.x/moment.y)*weightGradient)*(reciprocal*blend);
    // Each input is at most one. Roundoff in the reciprocal can otherwise
    // reverse the two endpoint bounds of a fully transparent channel.
    transmission=min(vec3(1.0),reciprocal*transmissionSum);
    vec3 filteredLight=light,filteredThrough=transmission;
    if(!giant && water.y>0.0)
    {
        // Fit L and T against green transmission. Centering the sample
        // moments on the local guide keeps a nearly clear sky well scaled.
        float mean=transmission.y;
        if(mean>0.0 && mean<1.0)
        {
            float offset=water.x-mean;
            vec3 covarianceT=columnThrough*reciprocal+offset*transmission;
            vec3 covarianceL=columnLight*reciprocal+offset*light;
            // A guide error near 0.02 and the distance from observed values
            // regularize the slope in uniform or poorly sampled regions.
            float uncertainty=0.0005+0.04*offset*offset;
            float inverse=1.0/(max(0.0,covarianceT.y)+uncertainty);
            float low=1.0/mean,high=1.0/(1.0-mean);
            // Bound both ends of the fit over [0,1]. Light stays positive
            // and the three throughputs stay monotone and within [0,1].
            vec3 source=high*light;
            vec3 limit=min(low*transmission,high*(1.0-transmission));
            vec3 slopeL=clamp(covarianceL*inverse,-source,low*light);
            vec3 slopeT=clamp(covarianceT*inverse,vec3(0.0),limit);
            // With little variation in the stencil a constant source
            // obeys dL/dT=-L/(1-T). Retain the measured response
            // where the neighboring columns already resolve the strands.
            float blendIce=water.z*(uncertainty*inverse);
            slopeL=mix(slopeL,-source,blendIce);
            slopeT=mix(slopeT,limit,blendIce);
            float stepT=water.y*offset;
            light+=stepT*slopeL;
            transmission+=stepT*slopeT;
        }
    }
    if(localFit && moment.y>0.0 && moment.y<1.0)
    {
        float mean=moment.y;
        float mass=sum*mean;
        float offset=rangeFirst/mass;
        float varianceRange=max(0.0,fma(-offset,offset,rangeSecond/mass));
        // Compare the inverse effective sample count against a uniform
        // cloud under this exact stencil. Narrowing the reconstruction
        // knot must not make a lone scattering tap look like a full bank.
        float uniformPower=flatPower*reciprocal*reciprocal;
        float concentration=scatterPower/(mass*mass);
        float sparse=uniformPower<1.0
            ? smoothstep(0.2,0.9,(concentration-uniformPower)/(1.0-uniformPower)) : 0.0;
        vec3 guidedLight=light,guidedThrough=transmission;
        light=filteredLight;
        transmission=filteredThrough;
        if(sparse<1.0)
        {
            float native=PlanetLocalCloudCover(index,ray,pixelWidth,rangeOrigin+offset,
                mean,varianceRange,hit,false);
            if(native!=mean)
            {
                float scale=native/mean;
                float rest=(1.0-native)/(1.0-mean);
                light=reciprocal*(scale*momentLight+rest*max(vec3(0.0),lightSum-momentLight));
                transmission=min(vec3(1.0),reciprocal*(scale*momentTransmission
                    +rest*max(vec3(0.0),transmissionSum-momentTransmission)));
            }
        }
        if(sparse>0.0 && clearMass>0.0)
        {
            float at=rangeOrigin+weightedRange/scatterPower;
            float native=PlanetLocalCloudCover(index,ray,pixelWidth,at,mean,varianceRange,hit,true);
            // Redistribute just the unsupported portion. Radiance and
            // transmission use the same positive, normalised weights.
            float remove=max(0.0,1.0-native/mean);
            vec3 rimLight=mix(filteredLight,clearSource/clearMass,remove);
            vec3 rimThrough=mix(filteredThrough,clearThrough/clearMass,remove);
            light=mix(light,rimLight,sparse);
            transmission=mix(transmission,min(vec3(1.0),rimThrough),sparse);
        }
        // A small column weight must not disable native cloud relief. Both
        // estimates use the same finite segment and the same nine texels.
        float columnConfidence=smoothstep(0.0,columnTransition,water.y);
        light=mix(light,guidedLight,columnConfidence);
        transmission=mix(transmission,guidedThrough,columnConfidence);
    }
    return true;
}

// Only derived current-layer samples. Full-resolution ground and finite
// foreground clipping decide whether this interpolation is admissible.
bool PlanetReconstructMedium(vec4 hit,float footprint,out vec3 light,out vec3 transmission)
{
    vec2 samplePosition=(gl_FragCoord.xy-0.5)/float(PlanetReconstructionStride);
    if(PlanetDiamondGrid)
        samplePosition=vec2(samplePosition.x+samplePosition.y,samplePosition.y-samplePosition.x);
    ivec2 first=ivec2(floor(samplePosition));
    vec2 fraction=fract(samplePosition);
    ivec2 maximum=(ivec2(Scene.Resolution)-ivec2(1))/PlanetReconstructionStride;
    vec4 bounds=PlanetReconstructionBounds;
    light=vec3(0.0);transmission=vec3(0.0);
    float totalWeight=0.0;
    for(uint corner=0u;corner<4u;++corner)
    {
        ivec2 step=ivec2(corner&1u,(corner>>1u)&1u);
        vec2 weight=mix(vec2(1.0)-fraction,fraction,vec2(step));
        float w=weight.x*weight.y;
        if(w==0.0) continue;
        ivec2 vertex=first+step;
        ivec2 pixel;
        if(PlanetDiamondGrid)
        {
            // Each parity owns a square sublattice. Keep that parity at
            // viewport edges, where an independently clamped x/y can be empty.
            ivec2 lattice=ivec2(vertex.x-vertex.y,vertex.x+vertex.y);
            int halfStride=PlanetReconstructionStride/2;
            int phase=(lattice.y&1)*halfStride;
            ivec2 last=(ivec2(Scene.Resolution)-ivec2(1+phase))/PlanetReconstructionStride;
            pixel=clamp(halfStride*lattice,ivec2(phase),last*PlanetReconstructionStride+phase);
        }
        else pixel=PlanetReconstructionStride*clamp(vertex,ivec2(0),maximum);
        vec2 center=vec2(pixel)+0.5;
        if(any(lessThan(center,bounds.xy)) || any(greaterThanEqual(center,bounds.zw))) continue;
        uint at=(uint(pixel.y)*uint(Scene.Resolution.x)+uint(pixel.x))%MaterialPixelCapacity();
        vec4 t=ReadMaterialPixel(3u,at);
        if(t.w==0.0) continue;
        vec4 neighbor=ReadMaterialPixel(0u,at);
        if(neighbor.z!=hit.z) continue;
        if(hit.z>0.0 && abs(PlanetSplitDifference(neighbor.xy,hit.xy))>8.0*footprint) continue;
        totalWeight+=w;
        light+=w*ReadMaterialPixel(2u,at).rgb;
        transmission+=w*t.rgb;
    }
    if(totalWeight==0.0) return false;
    // One-sided reconstruction at an opaque silhouette must never borrow a
    // far-side sample. Normalize only the neighbors with the same finite segment.
    light/=totalWeight;
    transmission/=totalWeight;
    return true;
}
#endif
