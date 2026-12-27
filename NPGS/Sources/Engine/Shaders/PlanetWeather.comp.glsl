#version 450
#pragma shader_stage(compute)
#include "Materials/PlanetFrame.glsl"
#include "Materials/PlanetCloudWeather.glsl"
layout(local_size_x=8,local_size_y=8) in;
layout(push_constant) uniform PlanetWeatherArgs { uint PlanetIndex; } Args;
layout(rgba16f,set=0,binding=65) uniform writeonly image3D PlanetWeatherImage;

float WeatherFilteredFbm(vec3 p,uint seed,float footprint)
{
    float value=0.0,weight=0.52;
    for(uint octave=0u;octave<5u;++octave)
    {
        float resolved=1.0-smoothstep(0.25,0.75,footprint);
        if(resolved==0.0) break;
        value+=weight*resolved*PlanetCloudNoise(p,seed+octave*7919u);
        p=mat3(0.0,0.8,0.6,-0.8,0.36,-0.48,-0.6,-0.48,0.64)*p*2.03;
        weight*=0.48;
        footprint*=2.03;
    }
    return value;
}

float WeatherFbm(vec3 p,uint seed)
{
    return WeatherFilteredFbm(p,seed,0.0);
}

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

vec4 WeatherShape(uint index,uint layerIndex,vec3 radial)
{
    PlanetData planet=Planets[index].Surface;
    PlanetCloudLayer layer=PlanetClouds[4u*index+layerIndex];
    if(!(layer.Shape.z>0.0)) return vec4(0.0);
    if(layer.State.w==2u) return vec4(0.0); // Reads alias the parent liquid weather tile.
    uint seed=planet.State.z^(0x68bc21ebu*(layerIndex+1u));
    vec3 axis=normalize(planet.SpinAxis.xyz);
    float latitude=dot(radial,axis);
    float frequency=planet.Shape.x/layer.Shape.w;
    // Rhines length comes from the physical model. These are morphology
    // priors (fronts, jets, convection), not a solved global weather system.
    float jets=clamp(frequency*0.45,2.0,28.0);
    float rotationStrength=abs(planet.SpinAxis.w)*planet.Shape.x
        /(max(planet.OceanWaves.y,1.0)+abs(planet.SpinAxis.w)*planet.Shape.x);
    float banded=mix(0.25,1.0,1.0-smoothstep(0.0,1.0,planet.Shape.w/planet.Shape.x));
    vec3 p=WeatherRotate(radial,axis,rotationStrength*(0.18*sin(jets*latitude)
        +0.4*latitude*latitude));
    // A few spherical vortices deform the same 3D field without longitude
    // coordinates. Compact support keeps their exterior map continuous.
    for(uint storm=0u;storm<12u;++storm)
    {
        uint hash=PlanetTerrainHash(seed+storm*8297u);
        float z=2.0*(float(storm)+0.5)/12.0-1.0;
        float angle=2.39996323*float(storm)+float(hash&65535u)*0.0000958738;
        vec3 center=vec3(sqrt(1.0-z*z)*cos(angle),z,sqrt(1.0-z*z)*sin(angle));
        float radius=mix(0.10,0.28,float((hash>>16u)&255u)/255.0);
        float r=length(p-center)/radius;
        float spin=(dot(axis,center)<0.0 ? -1.0 : 1.0)*3.6;
        if(r<1.0) p=WeatherRotate(p,center,spin*pow(1.0-r*r,3.0));
    }
    vec3 warp=vec3(WeatherFbm(p*3.1,seed),WeatherFbm(p*3.1,seed^7717u),
        WeatherFbm(p*3.1,seed^181u));
    vec3 flow=p*max(3.0,0.35*frequency)+0.7*warp;
    float organization=WeatherFbm(flow,seed^2131u);
    float jet=sin(jets*latitude+2.5*organization);
    float fronts=1.0-smoothstep(0.04,0.25,abs(organization+0.12*jet));
    float cells=WeatherFbm(p*frequency+1.4*warp,seed^98141u);
    float humidity=layer.Scattering.w;
    float broad=smoothstep(0.12-0.8*humidity,0.4-0.65*humidity,
        organization+0.18*banded*jet);
    float cellularCover=0.4+0.6*smoothstep(-0.35,0.25,cells);
    // Fronts fill the remaining clear fraction of the same moist region.
    // Adding both covers double-counted their overlap and clipped broad areas
    // to exactly one, erasing the breakup of stratiform cloud.
    float coverage=broad*(cellularCover+(1.0-cellularCover)*0.6*fronts);
    float convection=smoothstep(-0.15,0.35,cells+0.15*(1.0-abs(latitude)));
    float top=mix(0.35,1.0,convection);
    float base=0.06*(1.0-convection);
    return vec4(coverage,convection,base,top);
}

void main()
{
    uvec3 id=gl_GlobalInvocationID;
    if(any(greaterThanEqual(id.xy,uvec2(PlanetWeatherFaceSize))) || id.z>=24u) return;
    uint face=id.z%6u,layer=id.z/6u;
    bool giant=Planets[Args.PlanetIndex].Surface.Shape.w==0.0;
    vec2 coordinate;
    if(giant)
    {
        // Mirror the integer nodes before division. Adding half a quadrant
        // after division can round opposite cube edges to different texels.
        uvec2 node=id.xy+(PlanetWeatherSize-1u)*uvec2(layer&1u,layer>>1u);
        coordinate=vec2(ivec2(node)-ivec2(PlanetWeatherSize))/float(PlanetWeatherSize-1u);
    }
    else coordinate=(2.0*vec2(id.xy)-float(PlanetWeatherSize+1u))/float(PlanetWeatherSize-1u);
    vec3 radial=PlanetCubeDirection(face,coordinate);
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
    else weather=WeatherShape(Args.PlanetIndex,layer,radial);
    imageStore(PlanetWeatherImage,address,weather);
}
