#ifndef NPGS_PLANET_OPTICAL_QUADRATURE
#define NPGS_PLANET_OPTICAL_QUADRATURE
// Two positive Gaussian nodes for exp(-t) dt on [0,optical]. Exact for a
// cubic source function in optical depth; no opacity cutoff or omitted tail.
vec4 PlanetOpticalQuadrature(float optical)
{
    if(optical==0.0) return vec4(0.0);
    vec4 moments;
    float scale=1.0;
    if(optical<1.0)
    {
        // Unit-interval moments avoid cancellation in a transparent shell.
        moments=vec4(0.0);
        float term=1.0;
        for(uint k=0u;k<12u;++k)
        {
            moments+=term/(vec4(1.0,2.0,3.0,4.0)+float(k));
            term*=-optical/float(k+1u);
        }
        scale=optical;
    }
    else
    {
        float tail=exp(-optical);
        moments.x=1.0-tail;
        // Form the exponentially weighted powers in this order: even a
        // very opaque finite column must not produce infinity times zero.
        tail*=optical;
        moments.y=moments.x-tail;
        tail*=optical;
        moments.z=2.0*moments.y-tail;
        tail*=optical;
        moments.w=3.0*moments.z-tail;
    }
    float determinant=moments.x*moments.z-moments.y*moments.y;
    float center=0.5*(moments.x*moments.w-moments.y*moments.z)/determinant;
    float constant=(moments.y*moments.w-moments.z*moments.z)/determinant;
    float radius=sqrt(max(0.0,center*center-constant));
    vec2 nodes=vec2(center-radius,center+radius);
    float second=(moments.y-moments.x*nodes.x)/(2.0*radius);
    return vec4(scale*nodes,scale*vec2(moments.x-second,second));
}
#endif
