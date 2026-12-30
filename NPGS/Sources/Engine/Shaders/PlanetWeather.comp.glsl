#version 450
#pragma shader_stage(compute)
#include "Materials/PlanetFrame.glsl"
#include "Materials/PlanetCloudWeather.glsl"
#include "Materials/PlanetCloudNoise.glsl"
layout(local_size_x=8,local_size_y=8) in;
layout(push_constant) uniform PlanetWeatherArgs { uint PlanetIndex; } Args;
layout(rgba16f,set=0,binding=65) uniform writeonly image3D PlanetWeatherImage;

vec3 WeatherRotate(vec3 p,vec3 axis,float angle)
{
    return cos(angle)*p+sin(angle)*cross(axis,p)+(1.0-cos(angle))*dot(axis,p)*axis;
}

vec4 GiantNoiseGradient(vec3 p,uint seed)
{
    // Tetrahedral gradient noise and its analytic derivative. Unlike value
    // noise, its gradient does not vanish on every lattice vertex/edge.
    vec3 cell=floor(p+dot(p,vec3(1.0/3.0)));
    vec3 local=p-cell+dot(cell,vec3(1.0/6.0));
    vec3 rank=step(local.yzx,local.xyz);
    vec3 first=min(rank,1.0-rank.zxy),second=max(rank,1.0-rank.zxy);
    vec4 result=vec4(0.0);
    for(uint corner=0u;corner<4u;++corner)
    {
        vec3 offset=corner==0u ? vec3(0.0) : corner==1u ? first : corner==2u ? second : vec3(1.0);
        vec3 delta=local-offset+float(corner)/6.0;
        uvec3 address=uvec3(ivec3(cell+offset));
        uint hash=PlanetTerrainHash(seed^PlanetTerrainHash(address.x)
            ^PlanetTerrainHash(address.y+8297u)^PlanetTerrainHash(address.z+7717u));
        vec3 gradient=vec3(0.0);
        uint axis=hash%3u;
        gradient[(axis+1u)%3u]=(hash&8u)!=0u ? 1.0 : -1.0;
        gradient[(axis+2u)%3u]=(hash&16u)!=0u ? 1.0 : -1.0;
        float support=max(0.5-dot(delta,delta),0.0);
        float square=support*support,cube=square*support,fourth=square*square;
        float value=dot(gradient,delta);
        result+=vec4(fourth*gradient-8.0*cube*value*delta,fourth*value);
    }
    return 105.0*result;
}

float GiantFbm(vec3 p,uint seed,float footprint)
{
    float result=0.0,weight=0.55;
    for(uint octave=0u;octave<5u;++octave)
    {
        float resolved=1.0-smoothstep(0.35,1.0,footprint);
        if(resolved==0.0) break;
        result+=weight*resolved*GiantNoiseGradient(p,seed+octave*7919u).w;
        p=p*2.03+vec3(5.17,-3.61,8.73);
        weight*=0.5;
        footprint*=2.03;
    }
    return result;
}

float GiantZonalRate(float latitude,float jets)
{
    float zonal=0.26*sin(jets*latitude+0.5*sin(5.0*latitude));
    float polar=smoothstep(0.60,0.92,abs(latitude));
    return (1.0-0.7*polar)*zonal;
}

vec3 GiantWaveAxis(uint hash,vec3 axis,vec3 east,vec3 north)
{
    float azimuth=float(hash&65535u)*0.0000958738;
    float tilt=0.15+0.65*float((hash>>16u)&255u)/255.0;
    return tilt*axis+sqrt(1.0-tilt*tilt)*(cos(azimuth)*east+sin(azimuth)*north);
}

float GiantWaveRate(float coordinate,uint wave,uint hash)
{
    float mode=wave<3u ? 6.0+3.0*float(wave) : 18.0+4.0*float(wave-3u);
    float phase=mode*coordinate+float(hash>>24u)*0.02464;
    float phase2=float(hash&65535u)*0.0000958738;
    return (0.34*sin(phase)+0.15*sin(2.0*phase+phase2))/mode;
}

vec3 GiantMaterialCoordinate(vec3 radial,vec3 axis,vec3 east,vec3 north,float jets,uint seed)
{
    // For H=h(a.p) the spherical Hamiltonian flow is exactly a rotation
    // about a, since a.p is conserved. Alternating tilted wave trains and
    // zonal shears folds material ribbons while preserving area at each step.
    vec3 p=radial;
    for(uint wave=0u;wave<6u;++wave)
    {
        // Renew a front after advection across its own Rhines-scale width.
        // A fixed planetary travel angle folds a narrow jet many more times.
        if((wave&1u)==0u) p=WeatherRotate(p,axis,-5.0/(jets+5.0)*GiantZonalRate(dot(p,axis),jets));
        uint hash=PlanetTerrainHash(seed+wave*6773u);
        vec3 a=GiantWaveAxis(hash,axis,east,north);
        p=WeatherRotate(p,a,-GiantWaveRate(dot(a,p),wave,hash));
    }
    return normalize(p);
}

vec4 GiantWeatherShape(PlanetData planet,PlanetCloudLayer layer,vec3 radial,uint seed)
{
    vec3 axis=normalize(planet.SpinAxis.xyz);
    float jets=PlanetGiantJets(planet);
    float methane=smoothstep(0.002,0.04,layer.Dynamics.z)
        *(1.0-smoothstep(75.0,115.0,planet.Thermal.x));

    // Twist the ambient air *around* a geographically coherent oval.  A
    // vortex applied after the full shear would break its own eye into specks.
    vec3 p=radial;
    float eye=0.0,collar=0.0,companion=0.0,ochre=0.0;
    for(uint i=0u;i<7u;++i)
    {
        PlanetGiantOval oval=PlanetGiantStorm(axis,seed,i);
        if(dot(p,oval.Center)<0.935) continue;
        vec2 q=PlanetGiantOvalPoint(oval,p);
        float r2=dot(q,q);
        if(r2>=2.25) continue;
        float reach=1.0-r2/2.25;
        float turn=oval.Sense*5.6*reach*reach*reach;
        vec2 spun=mat2(cos(turn),sin(turn),-sin(turn),cos(turn))*q;
        p=PlanetGiantOvalDirection(oval,spun);

        float core=1.0-smoothstep(0.20,0.79,r2);
        float rim=smoothstep(0.32,0.77,r2)*(1.0-smoothstep(0.77,1.36,r2));
        float color=i==0u ? 1.0 : float((PlanetTerrainHash(seed+2417u*i)>>26u)&63u)/63.0;
        eye=max(eye,core);
        ochre=max(ochre,color*core);
        collar=max(collar,rim);
        // Windward lift at the flank of a cold anticyclone and its wake.
        float upwind=smoothstep(-0.15,0.72,oval.Sense*(q.y-0.28*q.x));
        companion=max(companion,upwind*rim);
    }

    // A broad pressure zone, a sheared tracer and narrow convective
    // filaments have different correlation lengths.  Only the first two
    // carry enough mass to alter the mean cloud base over an entire column.
    float z=dot(p,axis);
    float phase=float(PlanetTerrainHash(seed^9887u)&65535u)*0.0000958738;
    float modes=3.2+0.62*jets;
    float latitude=z*(1.0+0.12*z*z);
    vec3 east=normalize(cross(axis,abs(axis.x)<0.8 ? vec3(1,0,0) : vec3(0,1,0)));
    vec3 flow=GiantMaterialCoordinate(p,axis,east,cross(axis,east),modes,seed);
    float pole=smoothstep(0.62,0.98,abs(z));
    float material=dot(flow,axis);
    latitude+=mix(0.34,0.74,pole)*(material-z);
    float zonal=modes*latitude+0.76*sin(5.5*z+phase)+0.24*sin(12.3*z+2.0*phase);
    float pixel=2.0/float(PlanetGiantWeatherSize-1u);
    float warm=GiantFbm(3.5*flow,seed,pixel*7.0);
    float wave=GiantFbm(8.0*flow,seed^7919u,pixel*14.0);
    float displaced=zonal+(0.60+0.84*pole)*warm+0.38*wave;
    float pressure=GiantFbm(axis*(0.38*modes*latitude)+vec3(4.17),seed^78227u,pixel*modes);
    float band=(0.75-0.40*pole)*cos(displaced+phase)+0.14*sin(2.0*displaced+phase)
        +0.84*pressure+0.18*warm;
    float belt=0.5+0.5*band/sqrt(0.36+band*band);

    vec3 ribbon=flow*4.5+axis*(1.45*modes*material+0.81*wave);
    float filament=GiantFbm(ribbon,seed^31847u,pixel*(8.0+1.8*modes));
    float fine=GiantFbm(2.23*ribbon+2.1*warm,seed^41387u,pixel*(18.0+3.9*modes));
    float lane=0.5+0.5*smoothstep(-0.4,0.4,filament+0.26*fine);
    float stream=smoothstep(-0.51,0.43,filament+0.25*warm+0.15*fine);
    float cell=smoothstep(-0.27,0.51,wave+0.35*warm);
    float intake=0.16*cell+0.07*stream;
    float cloud=mix(belt,stream,0.24+0.26*pole);
    float white=0.03+0.87*cloud+0.12*warm+0.10*fine;
    white=mix(white,0.84+0.12*filament,eye)-0.73*ochre+0.22*collar;
    float pigment=0.91-0.83*cloud-0.20*warm+0.14*filament;
    pigment=mix(pigment,0.14+0.10*filament,eye)+0.80*ochre-0.18*collar;
    float lift=0.06+0.67*belt+intake+0.05*warm;
    lift=mix(lift,0.72+0.11*wave,eye)-0.62*ochre+0.27*collar;
    float top=0.47+0.32*belt+0.08*stream+0.08*cell+0.05*collar;

    // Methane-rich upper decks condense preferentially on the lifted side of
    // an oval.  Broad streaks can also form in strongly ascending humid belts.
    float streak=smoothstep(0.17,0.51,0.67*wave+0.33*warm)
        *smoothstep(0.45,0.91,belt)*lane;
    float high=0.065+0.14*belt+0.64*streak+companion*(0.82+0.32*filament)-0.22*eye;
    lift=mix(lift,high,methane);
    top=mix(top,0.48+0.18*belt+0.09*stream+0.21*companion-0.12*eye,methane);
    white=mix(white,0.40+0.27*cloud+0.18*companion-0.34*eye,methane);
    return vec4(clamp(pigment,0.0,1.0),clamp(white,0.0,1.0),clamp(lift,0.0,1.0),top);
}

vec4 GiantWeatherFiltered(PlanetData planet,PlanetCloudLayer layer,vec3 radial,uint seed)
{
    // The icosahedron is a spherical fifth-degree design. Adding a central
    // weight 1/10 matches both the second and fourth moments of a uniform
    // tangent disk after projection, without choosing a chart orientation.
    vec4 value=0.10*GiantWeatherShape(planet,layer,radial,seed);
    const float phi=1.61803398875;
    float radius=inversesqrt(0.90*(1.0+phi*phi))/float(PlanetGiantWeatherSize-1u);
    for(uint tap=0u;tap<12u;++tap)
    {
        vec3 offset=vec3(0.0,(tap&1u)==0u ? 1.0 : -1.0,(tap&2u)==0u ? phi : -phi);
        if(tap>=8u) offset=offset.zxy;
        else if(tap>=4u) offset=offset.yzx;
        value+=0.075*GiantWeatherShape(planet,layer,normalize(radial+radius*offset),seed);
    }
    return value;
}

// A linked liquid and ice plume is normalized over its full height.
// Three mass quantiles of the measured profile are sufficient here. The
// independent ice veil has its own extinction and does not enter this fit.
float WeatherPlumeDepth(uint index,uint parent,PlanetCloudLayer layer,float cover,float convection)
{
    float liquidSpan=layer.Shape.y-layer.Shape.x;
    for(uint child=0u;child<4u;++child)
    {
        PlanetCloudLayer ice=PlanetClouds[4u*index+child];
        if(!(ice.Shape.z>0.0) || ice.State.w!=2u || ice.State.y!=parent) continue;
        vec2 bounds=PlanetPlumeHeights(convection);
        vec3 mass=vec3(0.0,0.08821,0.18197)+cover*vec3(0.05378,0.11502,0.19022)
            +convection*vec3(0.07975,0.20977,0.40310);
        float span=ice.Shape.y-layer.Shape.x;
        vec3 height=span*(bounds.x+(bounds.y-bounds.x)*mass);
        float freezing=ice.Shape.x-layer.Shape.x;
        vec3 phase=liquidSpan>freezing ? smoothstep(freezing,liquidSpan,height) : step(freezing,height);
        float stable=1.0-smoothstep(0.60,0.90,convection);
        vec3 extinction=layer.Extinction.y*(1.0-phase)+ice.Extinction.y*phase*(1.0-stable*phase);
        return span*dot(extinction,vec3(0.3,0.4,0.3));
    }
    return liquidSpan*layer.Extinction.y;
}

// Approximation to -log(mean transmission) / mean optical depth for
// unresolved liquid columns. It approaches one in the optically thin limit.
float WeatherColumnScale(float depth,float coverage,float convection)
{
    vec2 fit=PlanetPlumeStatistics(coverage,convection);
    float parcel=depth/fit.x;
    float spread=fit.y;
    return 1.0/(parcel+spread+(1.0-spread)/(1.0+parcel));
}

// Equatorial coordinates are only used to advect parcels. The cached
// wind and the two phase densities return to the rotating body frame.
float WeatherTurbulence(vec3 p,float span)
{
    float total=0.0;
    float weight=0.389;
    for(int band=0;band<7;++band)
    {
        if(span>=1.15) break;
        total+=weight*(1.0-smoothstep(0.38,1.15,span))*PlanetWeatherValue(p);
        p=2.21*(PlanetWeatherTurn*p)+14.0;
        span*=2.21;
        weight*=0.626;
    }
    return total;
}

vec3 WeatherLongitude(vec3 p,float angle)
{
    float c=cos(angle),s=sin(angle);
    return vec3(c*p.x-s*p.y,s*p.x+c*p.y,p.z);
}

// The large pressure system, the frontal ridge and the smaller convective
// cells share their upstream turbulence but not their steering levels.
vec4 WeatherParcel(vec3 point,vec3 seed,float jetScale,float spin,float pitch)
{
    vec4 pressure=PlanetWeatherWarp(12.6*point+seed+vec3(0.0,0.87,0.0));
    vec4 heat=PlanetWeatherWarp(45.0*point+seed+0.74*pressure.xyz+vec3(0.0,0.67,0.67));
    vec4 cell=PlanetWeatherWarp(132.0*point+seed+0.97*heat.xyz+vec3(0.829,0.0,0.829));
    vec3 n=normalize(point+0.017*pressure.xyz+0.005*heat.xyz+0.00117*cell.xyz);
    vec3 gust=PlanetWeatherWarp(n*45.0+seed).xyz;
    vec3 bend=PlanetWeatherWarp(n*16.0+seed+0.8*gust).xyz;
    vec3 stream=normalize(n+0.0045*gust);
    float lat=stream.z*jetScale;
    float jet=spin*(0.24*sin(8.1*lat)+0.096*sin(15.5*lat));
    vec3 low=WeatherLongitude(stream,0.573*jet)*6.0+seed;
    vec3 shift=0.95*PlanetWeatherWarp(0.81*low+21.0).xyz
        +0.31*PlanetWeatherWarp(3.17*low).xyz+0.127*bend+0.064*gust;
    low+=shift;
    float pool=PlanetWeatherFbm(low*0.68+9.0);
    float roll=WeatherTurbulence(low*1.49,pitch*8.94);
    float front=0.37*pool+0.78*roll;
    float crisp=WeatherTurbulence(n*78.0+1.71*shift+seed,pitch*78.0);
    // Recover eddies lost to the grid's terminal octave. Use an
    // independent low-amplitude contribution at the cell scale.
    float fragmentNoise=PlanetWeatherValue(n*146.0+0.98*shift+seed+27.0);
    crisp+=0.2163*fragmentNoise;
    vec3 high=WeatherLongitude(stream,1.34*jet)*8.1+seed+0.46*shift;
    float ridge=exp2(-29.0*abs(PlanetWeatherFbm(high*1.97+7.0)-0.02));
    float mantle=0.51*PlanetWeatherFbm(high)+0.37*pool+0.12*(ridge-0.5);
    float veil=mantle+0.23*crisp+0.078*front;
    return vec4(0.896*front+0.172*pressure.w+0.121*heat.w+0.049*cell.x,
        0.912*veil+0.147*pressure.y+0.085*heat.x+0.036*cell.w,
        0.77*crisp+0.237*heat.z+0.318*cell.y,ridge);
}

// A parcel winds for a finite residence time before the next one
// takes over. Interpolate the two sampled masses, never their origins:
// doing the latter draws rings where adjacent turns overlap.
vec4 WeatherCirculation(vec3 p,vec3 axis,float r,float rate,float phase,float side,
    bool high,vec3 seed,float jets,float rotation,float pitch)
{
    float rim=smoothstep(0.161,0.314,r);
    float sense=high ? side : -side;
    float twist=side*(high ? 0.54 : 0.94)*log(0.113+r);
    vec4 result=vec4(0.0);
    float square=0.0;
    for(int zone=0;zone<2;++zone)
    {
        float share=zone==0 ? 1.0-rim : rim;
        if(share==0.0) continue;
        float factor=zone==0 ? 8.0 : 1.0;
        float heading=phase*factor*(high ? 1.0 : 4.0);
        float life=zone==0 ? 8.0 : 6.0;
        float age=fract(heading*life*0.159154943);
        float shear=(rate/(0.75*factor)-1.0)*(6.2831853/life);
        float radial=(high ? -0.101 : 0.057)/(zone==0 ? 1.27 : 1.0);
        float blend=smoothstep(0.0,1.0,age);
        for(int j=0;j<2;++j)
        {
            float weight=share*(j==0 ? blend : 1.0-blend);
            float t=age+float(j);
            vec3 q=WeatherRotate(p,axis,sense*(heading+shear*t)+twist);
            vec3 source=normalize(q+radial*t*(q-axis));
            result+=weight*WeatherParcel(source,seed,jets,rotation,pitch);
            square+=weight*weight;
        }
    }
    result.xyz*=inversesqrt(0.21+0.79*square);
    return result;
}

// Tangent-coordinate rain bands. Longitudinal supply and transverse
// pressure break up the eye wall, leaving open slots between cloud heads.
vec3 WeatherRain(vec3 p,vec3 center,vec3 seed,float scale,float r,float sense,
    float phase,vec3 wave)
{
    vec3 east=normalize(vec3(-center.y,center.x,0.0));
    vec3 tangent=(p-center)/scale;
    vec3 spiral=WeatherRotate(tangent,center,sense*(2.43*log(0.088+r)-2.0*phase+0.39*wave.y));
    vec2 uv=vec2(dot(spiral,east),dot(spiral,cross(center,east)))/max(0.006,r);
    vec3 stripe=vec3(uv,3.6*r)+seed;
    vec3 pressure=PlanetWeatherWarp(stripe*1.24).xyz;
    vec3 wavelet=PlanetWeatherWarp(stripe*vec3(4.45,4.45,3.84)+pressure).xyz;
    vec3 inlet=WeatherRotate(tangent,center,sense*(1.06*log(0.162+r)-phase));
    vec3 moist=PlanetWeatherWarp(4.9*inlet+seed+0.66).xyz;
    vec3 cluster=PlanetWeatherWarp(14.6*inlet+seed+0.86*moist).xyz;
    float jet=1.59*uv.x*uv.y+dot(uv,vec2(0.43,0.51))
        +dot(pressure.xy,vec2(0.65,0.64))+0.31*wavelet.z;
    float band=smoothstep(-0.74,1.07,jet);
    float tuft=smoothstep(0.08,0.92,jet-0.65*pressure.z+0.56*wavelet.y);
    float tail=1.0-smoothstep(0.26,0.82,r+0.32*pressure.y+0.17*moist.x);
    float supply=smoothstep(-0.336,0.183,moist.x+0.43*cluster.x+0.184*wave.y);
    float lift=(0.138*band+0.062*tuft+0.053*wavelet.x+0.11*moist.y+0.078*cluster.y)
        *(0.56+0.662*supply);
    float low=tail*(lift-0.017+0.078*cluster.z);
    float high=tail*(0.365*lift+0.024+0.039*pressure.x+0.049*moist.z);
    return vec3(low,high,0.56*low+0.068*wavelet.y+0.11*cluster.x);
}

// Weather is built once in the rotating frame. Trace the two steering
// levels back separately; blending positions across a cyclone folds the
// field onto itself. Only the resolved scalar air masses can be blended.
vec4 WeatherShape(uint index,uint layerIndex,vec3 radial,bool quadrants,out vec3 velocity)
{
    velocity=vec3(0.0);
    PlanetData planet=Planets[index].Surface;
    PlanetCloudLayer layer=PlanetClouds[4u*index+layerIndex];
    if(!(layer.Shape.z>0.0) || layer.State.w==2u) return vec4(0.0);
    uint key=planet.State.z^(0x68bc21ebu*(layerIndex+1u));
    vec3 seed=PlanetWeatherOrigin(key);
    vec3 axis=normalize(planet.SpinAxis.xyz);
    vec3 east=normalize(cross(axis,abs(axis.x)<0.8 ? vec3(1,0,0) : vec3(0,1,0)));
    mat3 basis=mat3(east,cross(axis,east),axis);
    vec3 n=transpose(basis)*radial;
    float speed=abs(planet.SpinAxis.w)*planet.Shape.x;
    float spin=speed/(max(planet.OceanWaves.y,1.0)+speed);
    float jets=sqrt(planet.Shape.x/(11.57*layer.Shape.w));
    float pitch=2.0/float((quadrants ? PlanetGiantWeatherSize : PlanetWeatherSize)-1u);
    float latitude=abs(n.z);
    float mid=smoothstep(0.361,0.674,latitude)*(1.0-0.824*smoothstep(0.79,0.963,latitude));
    float meander=0.029*sin(7.2*n.z)+0.011*sin(13.0*n.z);
    float age=0.26*n.z+0.135*sin(3.7*n.z);
    float shear=(0.5-mid)*age;
    // Latitude-dependent differential motion transports the *whole*
    // parcel, including its finer moisture cells. A bent jet axis keeps
    // adjacent streamers aligned without imposing horizontal stripes.
    vec3 current=PlanetWeatherWarp(4.0*n+seed).xyz;
    float belt=n.z+0.073*current.y+0.0269*PlanetWeatherValue(26.0*n+seed);
    float lat=sqrt(belt*belt+0.004);
    float bend=0.103*sin(7.3*lat+0.87)-0.46*(lat-0.25);
    float turn=0.9*(bend-0.2494*current.x)+0.213;
    float rotation=sign(planet.SpinAxis.w)*spin;
    vec3 lowOrigin=WeatherLongitude(n,rotation*(turn+meander+0.50235*shear));
    vec3 highOrigin=WeatherLongitude(n,rotation*(turn*0.915+meander+0.51824*shear+0.097));
    vec4 lower=WeatherParcel(lowOrigin,seed,jets,rotation,pitch);
    vec4 upper=WeatherParcel(highOrigin,seed,jets,rotation,pitch);

    // Use the layer's relative humidity both for broad lifting and the
    // supply to the inner rain bands. Dry storms still advect the deck.
    float humidity=layer.Scattering.w;
    float supply=smoothstep(0.42,0.81,humidity);
    float start=float(PlanetTerrainHash(key^19u)&65535u)*0.0000958738;
    vec3 drift=vec3(0.0);
    float remaining=1.0;
    vec4 stormAir=vec4(0.0);
    float updraft=0.0;
    for(uint storm=0u;storm<22u && remaining>0.0;++storm)
    {
        uint hash=PlanetTerrainHash(key+storm*8297u);
        bool tropical=storm<5u;
        float side=((key+storm)&1u)!=0u ? -1.0 : 1.0;
        float z=mix(tropical ? 0.22 : 0.39,tropical ? 0.53 : 0.87,float(hash&255u)/255.0);
        float spread=float((hash>>16u)&255u)/255.0;
        float scale=tropical ? mix(0.207,0.352,spread) : mix(0.087,0.215,spread);
        if(abs(n.z-side*z)>=1.36*scale) continue;
        float angle=start+2.39996323*float(storm)+0.24*float((hash>>8u)&255u)/255.0;
        vec3 center=vec3(sqrt(1.0-z*z)*vec2(cos(angle),sin(angle)),side*z);
        float r=length(n-center)/scale;
        if(r>=1.36) continue;
        float energy=float(hash>>24u)/255.0;
        float phase=6.2831853*energy;
        float sense=side*sign(planet.SpinAxis.w);
        float wet=supply*(1.0-smoothstep(0.642,0.948,z))*(tropical ? 1.0 : 0.211);
        vec3 q=WeatherRotate(n,center,-sense*phase)/scale+seed;
        vec3 wave=PlanetWeatherWarp(4.81*q).xyz;
        vec3 fold=PlanetWeatherWarp(14.6*q+0.82*wave).xyz;
        vec3 gust=PlanetWeatherWarp(52.0*q+0.92*fold+1.0).xyz;
        vec3 offset=0.095*wave+0.044*fold+0.014*gust;
        vec3 p=normalize(n+scale*offset*(0.006+0.994*smoothstep(0.02,0.364,r))*(1.0-0.66*wet));
        float d=length(p-center)/scale;
        float agePhase=6.2831853*float(PlanetTerrainHash(hash)&65535u)/65535.0;
        float vitality=tropical ? 0.83+0.17*energy : smoothstep(-0.79,0.81,cos(agePhase));
        float strength=spin*vitality;
        float weight=min(1.0,1.1*strength)*(1.0-smoothstep(0.42,1.087,d+0.23*wave.z+0.12*fold.x));
        if(weight<=0.0) continue;
        float radius=mix(0.184,0.081,wet);
        float rate=2.0*radius/(radius*radius+d*d);
        vec3 local=WeatherRotate(p,center,sense*(0.41*log(0.114+d)-phase));
        vec3 feed=PlanetWeatherWarp(77.0*local+seed).xyz;
        vec4 tuft=PlanetWeatherWarp(294.0*local+seed+0.87*feed+1.0);
        vec3 variation=vec3(0.162,0.089,0.296)*feed+vec3(0.052,0.038,0.113)*tuft.xyz;
        vec4 a=WeatherCirculation(p,center,d,rate,phase,sense,false,seed,jets,rotation,pitch*1.47);
        vec4 b=WeatherCirculation(p,center,d,rate,phase,sense,true,seed,jets,rotation,pitch*1.47);
        vec3 mass=vec3(a.x,b.y,a.z);
        mass*=1.0-wet*vec3(0.51,0.456,0.274)*(1.0-smoothstep(0.535,0.96,d));
        mass+=variation*vec3(0.92,0.72,1.0);
        float core=strength*wet;
        float radialDistance=d*(1.0+0.352*mass.z+0.109*tuft.w);
        float lift=exp2(-13.0*d*d);
        float wall=exp2(-1084.0*(radialDistance-0.043)*(radialDistance-0.043));
        float eye=core*(1.0-smoothstep(0.004,0.027,radialDistance));
        mass.xy+=vec2(0.036,0.021)*lift;
        mass*=1.0-0.42*core*exp2(-31.0*d*d);
        if(tropical && wet>0.18)
            mass+=core*smoothstep(0.034,0.191,d)*smoothstep(0.18,0.5,wet)
                *WeatherRain(p,center,seed,scale,d,sense,phase,wave);
        mass+=core*(lift*vec3(0.153,0.098,0.0)+wall*vec3(0.066,0.027,0.123));
        mass.xz=mix(mass.xz,vec2(0.004,0.026)+tuft.w*vec2(0.069,0.088)
            +mass.z*vec2(0.113,0.12),smoothstep(0.07,0.537,eye));
        mass.y-=0.389*eye;
        float share=remaining*weight;
        drift+=share*cross(center,n)*(sense*rate/scale);
        updraft+=share*core*(lift+wall-eye);
        stormAir+=share*vec4(mass.xz,mass.y,b.w);
        remaining-=share;
    }
    lower.xz=remaining*lower.xz+stormAir.xy;
    upper.yw=remaining*upper.yw+stormAir.zw;
    velocity=basis*drift;

    float equator=0.050*exp(-112.0*n.z*n.z)-0.051*exp(-40.0*(latitude-0.39)*(latitude-0.39))
        +0.008*latitude;
    // Layer humidity shifts the thresholds. The liquid and ice maxima
    // stay below unity so their optical response has room to vary.
    float moisture=0.042+0.44*(humidity-0.75);
    float low=lower.x+equator;
    float sheet=smoothstep(-0.007,0.1946,0.96*low+0.39*lower.z+moisture);
    float cells=smoothstep(0.071,0.304,lower.z+0.53*low+0.82*moisture);
    float coverage=0.742*(0.864*sheet+0.409*cells);
    float convection=smoothstep(-0.16,0.41,lower.z+0.065*sheet+0.2158*updraft-0.038*latitude);
    if(layer.State.w!=0u) return vec4(coverage,convection,PlanetPlumeHeights(convection));
    float veil=smoothstep(-0.0162,0.2578,upper.y+0.71*moisture+0.078*equator);
    float plume=0.17*upper.w*smoothstep(-0.03,0.28,upper.y+moisture);
    float cirrus=0.904*(veil*(0.58+0.32*upper.w)+plume);
    float depth=WeatherPlumeDepth(index,layerIndex,layer,coverage,convection);
    float fraction=WeatherColumnScale(depth,coverage,convection);
    return vec4(coverage,convection,coverage*fraction,cirrus);
}

void main()
{
    uvec3 id=gl_GlobalInvocationID;
    if(any(greaterThanEqual(id.xy,uvec2(PlanetWeatherFaceSize))) || id.z>=24u) return;
    uint face=id.z%6u,layer=id.z/6u;
    bool giant=Planets[Args.PlanetIndex].Surface.Shape.w==0.0;
    vec2 coordinate;
    bool quadrants=PlanetWeatherQuadrants(Args.PlanetIndex);
    if(quadrants)
    {
        uvec2 node=id.xy+(PlanetWeatherSize-1u)*uvec2(layer&1u,layer>>1u);
        coordinate=vec2(ivec2(node)-ivec2(PlanetWeatherSize));
    }
    else coordinate=(2.0*vec2(id.xy)-float(PlanetWeatherSize+1u));
    vec3 radial=PlanetCubeDirection(face,coordinate,float(PlanetWeatherSize-1u));
    uint slot=PlanetFrames[Args.PlanetIndex].State.w/(PlanetLightCellStride*PlanetLightCells);
    uint columns=uint(imageSize(PlanetWeatherImage).x)/(3u*PlanetWeatherFaceSize);
    ivec3 address=ivec3(PlanetWeatherTile(slot,columns,face)+id.xy,layer);
    vec4 weather;
    if(giant)
    {
        uint root=0u;
        for(uint candidate=0u;candidate<4u;++candidate)
            if(PlanetClouds[4u*Args.PlanetIndex+candidate].Shape.z>0.0) { root=candidate;break; }
        weather=GiantWeatherFiltered(Planets[Args.PlanetIndex].Surface,
            PlanetClouds[4u*Args.PlanetIndex+root],radial,
            Planets[Args.PlanetIndex].Surface.State.z^0x68bc21ebu);
    }
    else
    {
        uint parent=layer;
        if(quadrants)
        {
            for(uint candidate=0u;candidate<4u;++candidate)
            {
                PlanetCloudLayer cloud=PlanetClouds[4u*Args.PlanetIndex+candidate];
                if(cloud.Shape.z>0.0 && cloud.State.w!=2u) { parent=candidate; break; }
            }
        }
        vec3 velocity;
        weather=WeatherShape(Args.PlanetIndex,parent,radial,quadrants,velocity);
        if(quadrants && PlanetClouds[4u*Args.PlanetIndex+parent].State.w==0u)
        {
            uvec2 node=id.xy+(PlanetWeatherSize-1u)*uvec2(layer&1u,layer>>1u)-1u;
            // Step ten divides the full edge but not the duplicated center.
            if(all(lessThan(node,uvec2(PlanetGiantWeatherSize))) && all(equal(node%PlanetFiberStep,uvec2(0u))))
            {
                ivec3 at=PlanetFiberAddress(slot,columns,face,node/PlanetFiberStep);
                imageStore(PlanetWeatherImage,at,vec4(velocity,0.0));
            }
        }
    }
    imageStore(PlanetWeatherImage,address,weather);
}
