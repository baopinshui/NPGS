#ifndef NPGS_PLANET_GAS_DIFFUSE
#define NPGS_PLANET_GAS_DIFFUSE

vec3 GasEscapeRemoved(vec3 depth)
{
    return mix(1.0-exp(-depth),depth*(1.0-depth*(0.5-depth/6.0)),lessThan(depth,vec3(0.001)));
}

// The angular table and the cloud-flux table share one optical axis.
// r=exp(-h/(2H)) is the square root of remaining radial mass. Resolving
// (1-r)/(1+sqrt(tau_bottom)*r) spreads samples around unit optical depth
// even when the bounding sphere is far below ground.
struct GasDiffuseGrid
{
    float Span;
    float Scale;
    float RootDepth;
    float Range;
};

float GasDiffuseFraction(float height,float scale,float rootDepth)
{
    float depth=0.5*height/scale;
    float density=exp(-depth);
    float mass=depth<0.001 ? depth*(1.0-depth*(0.5-depth/6.0)) : 1.0-density;
    return mass/(1.0+rootDepth*density);
}

GasDiffuseGrid GasDiffuseAxis(PlanetData model)
{
    float span=model.Shape.z;
    float scale=model.Rayleigh.w;
    float rootDepth=sqrt(model.Rayleigh.g*scale);
    return GasDiffuseGrid(span,scale,rootDepth,GasDiffuseFraction(span,scale,rootDepth));
}

float GasDiffuseHeight(GasDiffuseGrid grid,float u)
{
    if(u>=1.0) return grid.Span;
    float f=u*grid.Range;
    float z=f*(1.0+grid.RootDepth)/(1.0-f);
    float height=z<0.001 ? z*(1.0-z*(0.5-z/3.0)) : log(1.0+z);
    return 2.0*grid.Scale*height;
}

float GasDiffuseCoordinate(GasDiffuseGrid grid,float height)
{
    if(!(height>0.0)) return 0.0;
    if(height>=grid.Span) return 1.0;
    return GasDiffuseFraction(height,grid.Scale,grid.RootDepth)/grid.Range;
}

// Conservative Rayleigh slab pair with D=1/3. Strip the optical depth
// common to each outgoing hemisphere. This keeps the terrain correction
// finite at both endpoints, even when the sky column is subnormal.
void GasDiffuseUpper(vec3 above,float solar,out vec3 beam,out vec3 down)
{
    vec3 tau=above/solar;
    beam=exp(-tau);
    vec3 mean=PlanetSegmentIntegral(tau);
    down=0.5*mean+0.75*solar*(mean-beam);
}

void GasDiffuseJoin(vec3 above,vec3 below,float solar,vec3 beam,vec3 down,
    out vec3 upward,out vec3 downward)
{
    vec3 mean=PlanetSegmentIntegral(below/solar);
    vec3 up=beam*(0.5*mean+0.75*solar*(1.0-mean));
    vec3 exchange=0.75*(down+up);
    upward=up+above*exchange;
    downward=down+below*exchange;
}

#endif
