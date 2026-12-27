#ifndef NPGS_PLANET_CLOUD_SAMPLING
#define NPGS_PLANET_CLOUD_SAMPLING

uint PlanetCloudSampleHash(uvec2 pixel,uint seed)
{
    uint bits=pixel.x*1597334677u ^ pixel.y*3812015801u ^ seed;
    bits=(bits^(bits>>16u))*0x7feb352du;
    bits=(bits^(bits>>15u))*0x846ca68bu;
    bits^=bits>>16u;
    return bits;
}

float PlanetCloudSamplePhase(uvec2 pixel,uint seed)
{
    // Every aligned 2x2 block covers four quarters, and every 4x4 block
    // covers sixteen strata. Nested scrambles remove a repeating Bayer order.
    uint coarse=((pixel.x^pixel.y)&1u)*2u+(pixel.y&1u);
    coarse^=PlanetCloudSampleHash(pixel>>1u,seed)&3u;
    uvec2 parent=pixel>>1u;
    uint fine=((parent.x^parent.y)&1u)*2u+(parent.y&1u);
    fine^=PlanetCloudSampleHash(pixel>>2u,seed^0x68bc21ebu)&3u;
    uint rank=4u*coarse+fine;
    uint fraction=PlanetCloudSampleHash(pixel,seed^0x9e3779b9u)&0x7ffffu;
    // 23 bits plus the half-unit are exactly representable; neither endpoint
    // can round onto the neighbouring integration cell.
    return (float((rank<<19u)|fraction)+0.5)/8388608.0;
}

struct PlanetCloudCells
{
    float Length;
    float LinearLength;
    float FirstStep;
    float AngularWidth;
    float Budget;
    float Entrance;
    uint Count;
};

float PlanetCloudLogOnePlus(float x)
{
    return x<0.125 ? x*(1.0+x*(-0.5+x*(1.0/3.0+x*(-0.25+x*(0.2-x/6.0))))) : log(1.0+x);
}

float PlanetCloudExpMinusOne(float x)
{
    return x<0.125 ? x*(1.0+x*(0.5+x*(1.0/6.0+x*(1.0/24.0+x/120.0)))) : exp(x)-1.0;
}

PlanetCloudCells PlanetCloudMakeCells(float length, float minimumStep, vec2 cone,float capacity,bool uniformCone)
{
    PlanetCloudCells cells;
    cells.Length=length;
    cells.FirstStep=max(minimumStep,cone.x);
    cells.AngularWidth=cone.y;
    cells.LinearLength=cone.y>0.0 ? min(length,(cells.FirstStep-cone.x)/cone.y) : length;
    float tail=length-cells.LinearLength;
    cells.Budget=cells.LinearLength/cells.FirstStep;
    if(tail>0.0)
        cells.Budget+=PlanetCloudLogOnePlus(cone.y*tail/cells.FirstStep)/cone.y;
    cells.Count=uint(clamp(ceil(cells.Budget),2.0,capacity));
    cells.Entrance=uniformCone ? cells.Budget : min(cells.Budget,float(cells.Count));
    return cells;
}

float PlanetCloudCellBoundary(PlanetCloudCells cells,uint boundary)
{
    if(boundary==0u) return 0.0;
    if(boundary==cells.Count) return cells.Length;
    // Invert the integral of 1/max(minimumStep,pixelFootprint). A resolved
    // plume shares one budget across its full liquid-to-ice column.
    float fraction=float(boundary)/float(cells.Count);
    float entrance=cells.Entrance;
    float coordinate=fraction*(entrance+(cells.Budget-entrance)*fraction);
    float linearBudget=cells.LinearLength/cells.FirstStep;
    if(coordinate<=linearBudget) return cells.FirstStep*coordinate;
    return cells.LinearLength+cells.FirstStep/cells.AngularWidth
        *PlanetCloudExpMinusOne(cells.AngularWidth*(coordinate-linearBudget));
}

uint PlanetCloudBoundaryIndex(PlanetCloudCells cells,float distance)
{
    if(distance<=0.0) return 0u;
    if(distance>=cells.Length) return cells.Count;
    float q=min(distance,cells.LinearLength)/cells.FirstStep;
    if(distance>cells.LinearLength)
        q+=PlanetCloudLogOnePlus(cells.AngularWidth*(distance-cells.LinearLength)/cells.FirstStep)/cells.AngularWidth;
    float a=cells.Entrance;
    float fraction=2.0*q/(a+sqrt(a*a+4.0*(cells.Budget-a)*q));
    return min(cells.Count,uint(fraction*float(cells.Count)));
}

#endif
