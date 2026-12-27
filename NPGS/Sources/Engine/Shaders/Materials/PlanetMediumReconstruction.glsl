#ifndef NPGS_PLANET_MEDIUM_RECONSTRUCTION
#define NPGS_PLANET_MEDIUM_RECONSTRUCTION
int PlanetReconstructionStride=2;
bool PlanetDiamondGrid=false;
vec4 PlanetReconstructionBounds; // Set once by the catalog fragment entry.
// Quadratic B-spline weights give a C1 spatial kernel using a 3x3 stencil.
// A positive range kernel preserves the same convex hull for light and
// transmission. An exiting sample has zero weight at a half-cell switch.
vec3 PlanetGiantWeights(float x,float blend)
{
    float left=0.5-x,right=0.5+x;
    vec3 quadratic=vec3(0.5*left*left,0.75-x*x,0.5*right*right);
    vec3 linear=vec3(max(-x,0.0),1.0-abs(x),max(x,0.0));
    return mix(linear,quadratic,blend);
}

bool PlanetReconstructGiant(uint index,vec3 radial,float blend,
    out vec3 light,out vec3 transmission)
{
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
    vec3 wx=PlanetGiantWeights(delta.x,blend);
    vec3 wy=PlanetGiantWeights(delta.y,blend);
    uint row=uint(origin.y)*uint(Scene.Resolution.x)+uint(origin.x);
    uint pitch=uint(stride)*uint(Scene.Resolution.x);
    vec3 lightSum=vec3(0.0),transmissionSum=vec3(0.0);
    float guide=PlanetGiantGuide(index,radial);
    float rangeScale=blend/0.045;
    float sum=0.0;
    for(int y=0;y<3;++y)
    {
        uint at=row%MaterialPixelCapacity();
        for(int x=0;x<3;++x)
        {
            uint pixel=(at+uint(stride*x))%MaterialPixelCapacity();
            vec4 t=ReadMaterialPixel(3u,pixel);
            if(!(t.w>0.0)) return false;
            vec4 l=ReadMaterialPixel(2u,pixel);
            if(l.w<0.0) return false;
            float deltaGuide=rangeScale*(l.w-guide);
            float w=wx[x]*wy[y]/(1.0+deltaGuide*deltaGuide);
            sum+=w;
            lightSum+=w*l.rgb;
            transmissionSum+=w*t.rgb;
        }
        row+=pitch;
    }
    float reciprocal=1.0/sum;
    light=reciprocal*lightSum;
    transmission=reciprocal*transmissionSum;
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
