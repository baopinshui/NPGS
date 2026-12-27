#ifndef NPGS_PLANET_REFLECTION_PROJECTION
#define NPGS_PLANET_REFLECTION_PROJECTION
vec2 MirrorCentralAngles(float psi, vec2 inverse, vec2 eta, out vec2 derivative)
{
    float sn=sin(psi), cs=cos(psi);
    vec2 root=sqrt(inverse*inverse*(cs*cs)+eta);
    vec2 denominator=root+inverse*cs;
    derivative=eta/(root*denominator);
    return atan(sn*eta/denominator,cs*root+inverse*(sn*sn));
}

vec3 MirrorScale(vec3 v,vec3 axis,float ratio)
{
    return v+(ratio-1.0)*dot(axis,v)*axis;
}
float MirrorFeasibleStep(float a,float b,float c)
{
    float discriminant=b*b-4.0*a*c;
    if(discriminant<=0.0 || (a<=0.0 && b<=0.0)) return 1.0;
    float root=sqrt(discriminant);
    float crossing=b>=0.0 ? -2.0*c/(b+root) : (-b+root)/(2.0*a);
    return crossing>=0.0 && crossing<1.0 ? 0.9*crossing : 1.0;
}
bool PlanetMirrorPoint(vec4 data,vec4 shape,out vec3 towardCamera,out vec3 normal,out vec3 point)
{
    vec3 axis=normalize(shape.xyz);
    vec2 inverse=1.0/(1.0+data.xy);
    vec2 eta=(data.xy/(1.0+data.xy))*(1.0+inverse);
    float maximum=dot(atan(sqrt(eta),inverse),vec2(1.0));
    if(data.z>maximum)
    {
        return false;
    }
    float psi=1.5707963267948966;
    for(uint step=0u;step<20u;++step)
    {
        vec2 derivative;
        vec2 theta=MirrorCentralAngles(psi,inverse,eta,derivative);
        psi-=(theta.x+theta.y-data.z)/(derivative.x+derivative.y);
    }
    vec2 derivative;
    vec2 theta=MirrorCentralAngles(psi,inverse,eta,derivative);
    float sn=sin(psi),cs=cos(psi);
    float root=sqrt(inverse.x*inverse.x*cs*cs+eta.x);
    float sine=sn*eta.x/(root+inverse.x*cs);
    float cosine=cs*root+inverse.x*sn*sn;
    vec2 t=vec2(sine/(length(vec2(sine,cosine))+cosine),0.0);
    float ca=cos(data.z), sa=sin(data.z);
    float cm1=-2.0*pow(sin(0.5*data.z),2.0);
    for(uint step=0u;step<4u;++step)
    {
        float square=dot(t,t), divisor=1.0+square;
        vec3 p=vec3(2.0*t,1.0-square)/divisor;
        float radialDelta=-2.0*square/divisor;
        vec3 camera=MirrorScale(vec3(-p.xy,data.x-radialDelta),axis,shape.w);
        vec3 source=MirrorScale(vec3((1.0+data.y)*sa-p.x,-p.y,
            data.y*ca+cm1-radialDelta),axis,shape.w);
        float dc=length(camera), ds=length(source);
        vec3 q=camera/dc, s=source/ds;
        vec3 bx=MirrorScale(vec3(1,0,0)-t.x*(p+vec3(0,0,1)),axis,shape.w);
        vec3 by=MirrorScale(vec3(0,1,0)-t.y*(p+vec3(0,0,1)),axis,shape.w);
        vec3 gradient=MirrorScale(p,axis,1.0/shape.w);
        float sourceCoefficient=ca+inverse.y;
        float sourceGap=sourceCoefficient*square-2.0*sa*t.x-data.y/(1.0+data.y)-cm1;
        float cameraGap=fma(-(2.0+data.x),square,data.x);
        float lambda=(cameraGap/dc-sourceGap*((1.0+data.y)/ds))
            /(divisor*dot(gradient,gradient));
        vec2 g=vec2(dot(bx,q+s),dot(by,q+s));
        vec3 xq=cross(bx,q), yq=cross(by,q);
        vec3 xs=cross(bx,s), ys=cross(by,s);
        float xx=dot(xq,xq)/dc+dot(xs,xs)/ds+lambda;
        float yy=dot(yq,yq)/dc+dot(ys,ys)/ds+lambda;
        float xy=dot(xq,yq)/dc+dot(xs,ys)/ds;
        // Cauchy-Binet keeps the determinant a sum of nonnegative terms.
        // xx*yy-xy*xy loses the small eigenvalue at a grazing surface.
        vec3 cq=cross(xq,yq), crossS=cross(xs,ys);
        mat3 mixed=outerProduct(xq,ys)-outerProduct(yq,xs);
        float mixedNorm=dot(mixed[0],mixed[0])+dot(mixed[1],mixed[1])+dot(mixed[2],mixed[2]);
        float determinant=dot(cq,cq)/(dc*dc)+dot(crossS,crossS)/(ds*ds)+mixedNorm/(dc*ds)
            +lambda*(xx+yy-lambda);
        vec2 change=vec2(fma(yy,g.x,-xy*g.y),fma(xx,g.y,-xy*g.x))/determinant;
        float displacement=length(bx*change.x+by*change.y);
        // Keep the local quadratic model within half the nearest endpoint distance.
        float localStep=min(1.0,0.5*min(dc,ds)/displacement);
        change*=localStep;
        vec2 dt=0.5*divisor*change;
        float cameraCap=data.x/(2.0+data.x);
        float amount=MirrorFeasibleStep(dot(dt,dt),2.0*dot(t,dt),square-cameraCap);
        float a=ca+inverse.y;

        amount=min(amount,MirrorFeasibleStep(a*dot(dt,dt),
            2.0*(a*dot(t,dt)-sa*dt.x),sourceGap));
        t+=amount*dt;
    }
    float square=dot(t,t), divisor=1.0+square;
    vec3 p=vec3(2.0*t,1.0-square)/divisor;
    float radialDelta=-2.0*square/divisor;
    towardCamera=normalize(MirrorScale(vec3(-p.xy,data.x-radialDelta),axis,shape.w));
    normal=normalize(MirrorScale(p,axis,1.0/shape.w));
    point=MirrorScale(p,axis,shape.w);
    return !any(isnan(t)) && !any(isinf(t)) && dot(towardCamera,normal)>0.0;
}

vec4 PlanetReflectionWindow(vec3 q,float cone,PlanetFrame frame,vec4 bodyBounds)
{
    vec4 photon=PlanetBoost(vec4(-q,-1.0),-frame.Velocity.xyz);
    vec3 camera=WorldCameraVector(photon);
    vec3 cx=WorldCameraVector(PlanetBoost(vec4(1,0,0,0),-frame.Velocity.xyz));
    vec3 cy=WorldCameraVector(PlanetBoost(vec4(0,1,0,0),-frame.Velocity.xyz));
    vec3 cz=WorldCameraVector(PlanetBoost(vec4(0,0,1,0),-frame.Velocity.xyz));
    vec3 margin=cone*sqrt(cx*cx+cy*cy+cz*cz);
    float depth=-camera.z;
    if(depth+margin.z<=0.0) return vec4(0.0);
    // Reject against homogeneous side planes before dividing by depth.
    // Include the same pixel filter support as the final screen rectangle.
    vec2 tangentWindow=tan(0.5*Scene.FovRadians)
        *vec2((Scene.Resolution.x+4.0)/Scene.Resolution.y,1.0+4.0/Scene.Resolution.y);
    if(any(greaterThan(abs(camera.xy),depth*tangentWindow+margin.xy+margin.z*tangentWindow))) return vec4(0.0);
    if(depth<=margin.z) return bodyBounds;
    vec2 projected=vec2(camera.x,-camera.y);
    vec2 a=(projected-margin.xy)/(depth-margin.z), b=(projected-margin.xy)/(depth+margin.z);
    vec2 c=(projected+margin.xy)/(depth-margin.z), d=(projected+margin.xy)/(depth+margin.z);
    float focal=0.5*Scene.Resolution.y/tan(0.5*Scene.FovRadians);
    vec4 bounds=vec4(0.5*Scene.Resolution+focal*min(min(a,b),min(c,d))-2.0,
        0.5*Scene.Resolution+focal*max(max(a,b),max(c,d))+2.0);
    return vec4(max(bounds.xy,bodyBounds.xy),min(bounds.zw,bodyBounds.zw));
}

vec4 PlanetReflectionVisibleCap(PlanetData planet,PlanetLocalRay cameraRay,
    vec4 light,float orbit,PlanetFrame frame,vec4 bodyBounds)
{
    // A moving receiver needs an event-displacement bound in its rest frame.
    if(any(notEqual(frame.Velocity.xyz,vec3(0.0)))) return bodyBounds;
    float height=cameraRay.Altitude/planet.Shape.x;
    float inverse=1.0/(1.0+height);
    float eta=(height/(1.0+height))*(1.0+inverse);
    vec3 z=cameraRay.Radial;
    vec3 mapped=PlanetDensityPosition(planet,light.xyz);
    float distance=length(mapped);
    vec3 incident=mapped/distance;
    float ratio=planet.Shape.y+planet.Geometry.y;
    // Any emitting point, at any source orbital phase, must satisfy this plane.
    float sourceRadius=(light.w+2.0*orbit)*max(1.0,1.0/ratio);
    float sourceCap=(1.0-sourceRadius)/distance;
    if(sourceCap<=-1.0) return bodyBounds;
    // Outward rounding of normalized dot products and cap offsets in FP32.
    const float roundoff=16.0*1.1920928955078125e-7;
    float cameraCap=inverse-roundoff;
    sourceCap-=roundoff;
    eta+=roundoff*(2.0*inverse-roundoff);
    float cosine=dot(z,incident);
    vec3 tangent=cross(cross(z,incident),z);
    float sine=length(tangent);
    if(!(sine*sine>roundoff)) return bodyBounds;
    // Positive combinations of the two visibility planes enclose their intersection.
    if(sourceCap<=cameraCap*cosine || cameraCap<=sourceCap*cosine) return bodyBounds;
    float transverse=(sourceCap-cameraCap*cosine)/sine;
    float radiusSquared=fma(-transverse,transverse,eta)
        +roundoff*(1.0+transverse*transverse);
    if(radiusSquared<0.0) return bodyBounds;
    vec3 center=cameraCap*z+(transverse/sine)*tangent;
    float radius=sqrt(radiusSquared)*max(1.0,ratio);
    // Subtract near the surface before adding the small observer altitude.
    vec3 offset=MirrorScale(center-z-height*z,normalize(planet.SpinAxis.xyz),ratio);
    float observerDistance=length(offset);
    if(observerDistance<=radius) return bodyBounds;
    float angularSine=radius/observerDistance;
    float chord=angularSine*sqrt(2.0/(1.0+sqrt((1.0-angularSine)*(1.0+angularSine))));
    return PlanetReflectionWindow(-offset/observerDistance,chord,frame,bodyBounds);
}

vec4 PlanetReflectionBounds(uint source,uint catalogIndex)
{
    vec4 empty=vec4(0.0);
    CatalogStar object=CatalogObjects[catalogIndex];
    if(int(object.Properties.x)!=5 || object.SurfaceIndex==0u
        || CatalogWork[catalogIndex].State.Active==0u || CatalogWork[catalogIndex].State.Type!=0u) return empty;
    uint index=object.SurfaceIndex-1u;
    PlanetData planet=Planets[index].Surface;
    PlanetFrame frame=PlanetFrames[index];
    if(planet.Shape.w<=0.0 || planet.Ocean.y<=0.0 || planet.Ocean.w!=0.0) return empty;
    CatalogStar star=SkySources[source].Star;
    if(star.ObjectId==frame.State.z) return empty;
    uint slot=frame.State.w/(PlanetLightCellStride * PlanetLightCells);
    uint packet=4u*(1u+slot)*PlanetSourceCount+4u*source;
    vec4 light=PlanetPhotonValues[packet];
    if(!any(notEqual(PlanetPhotonValues[packet+1u].rgb,vec3(0.0)))
        && !WorldHasCompactSpacetime(int(star.Properties.x))) return empty;
    vec4 bodyBounds=CatalogWork[catalogIndex].Bounds;
    if(Scene.CausalSign>=0) return bodyBounds;
    PlanetLocalRay cameraRay=PlanetCameraRay(index,vec3(1,0,0));
    vec3 z=cameraRay.Radial;
    vec3 mapped=PlanetDensityPosition(planet,light.xyz);
    float lightDistance=length(mapped);
    float hc=cameraRay.Altitude/planet.Shape.x, hs=lightDistance-1.0;
    if(hc<=0.0 || hs<=0.0) return bodyBounds;
    vec3 incident=mapped/lightDistance;
    vec3 tangent=cross(cross(z,incident),z);
    float sine=length(tangent), cosine=dot(z,incident);
    vec3 x=sine>0.0 ? tangent/sine : normalize(cross(z,abs(z.y)<0.9 ? vec3(0,1,0) : vec3(1,0,0)));
    vec3 y=cross(z,x);
    mat3 axes=mat3(x,y,z);
    vec3 bodyAxis=normalize(planet.SpinAxis.xyz);
    vec4 shape=vec4(transpose(axes)*bodyAxis,planet.Shape.y+planet.Geometry.y);
    float alpha=atan(sine,cosine);
    float support=light.w/max(1e-20,length(light.xyz)-1.0);
    float maximum=acos(1.0/(1.0+hc))+acos(1.0/(1.0+hs));
    if(alpha>maximum+support) return empty;
    float orbit=star.Motion!=0u ? CatalogMotions[star.Motion].Timing.z
        *frame.PositionHigh.w/planet.Shape.x : 0.0;
    vec3 q,n,p;
    if(!PlanetMirrorPoint(vec4(hc,hs,alpha,0),shape,q,n,p))
        return PlanetReflectionVisibleCap(planet,cameraRay,light,orbit,frame,bodyBounds);
    q=axes*q; n=axes*n; p=axes*p;
    vec3 fromSource=normalize(light.xyz-p);
    if(dot(fromSource,n)<=0.0)
        return PlanetReflectionVisibleCap(planet,cameraRay,light,orbit,frame,bodyBounds);
    float residual=length(reflect(-q,n)-fromSource);
    // Include receiver parallax and the existing source orbit envelope.
    float nearest=length(light.xyz)-1.0-orbit;
    if(nearest<=0.0) return bodyBounds;
    float cone=support+residual+(4.0+2.0*orbit)/nearest;
    return PlanetReflectionWindow(q,cone,frame,bodyBounds);
}
#endif
