#version 450
#pragma shader_stage(compute)
#include "Materials/PlanetCloudNoise.glsl"
layout(local_size_x=4,local_size_y=4,local_size_z=4) in;
layout(rgba16f,set=0,binding=67) uniform writeonly image3D CloudShapeImage;
layout(set=0,binding=66) uniform sampler3D CloudShapeTexture;
layout(rgba16f,set=0,binding=71) uniform writeonly image3D CloudOctaveImage;
layout(rgba16f,set=0,binding=73) uniform writeonly image3D CloudBillowImage;
layout(set=0,binding=72) uniform sampler3D CloudBillowTexture;
layout(rgba16f,set=0,binding=76) uniform writeonly image3D CloudBillowOctaveImage;
layout(push_constant) uniform CloudShapeArgs { uint Mode; } ShapeArgs;

uint ShapeHash(uint x)
{
    x^=x>>16u; x*=0x7feb352du; x^=x>>15u; x*=0x846ca68bu;
    return x^(x>>16u);
}

float ShapeCell(vec3 p,int period)
{
    ivec3 base=ivec3(floor(p));
    vec3 f=fract(p);
    float nearest=3.0;
    for(int z=-1;z<=1;++z)
        for(int y=-1;y<=1;++y)
            for(int x=-1;x<=1;++x)
            {
                ivec3 offset=ivec3(x,y,z),cell=(base+offset+period)%period;
                uint h=ShapeHash(uint(cell.x+period*(cell.y+period*cell.z)));
                vec3 jitter=vec3(h&1023u,(h>>10u)&1023u,(h>>20u)&1023u)/1024.0;
                vec3 delta=vec3(offset)+jitter-f;
                nearest=min(nearest,dot(delta,delta));
            }
    return clamp(1.0-sqrt(nearest),0.0,1.0);
}


float ShapeGradient(vec3 p,int period)
{
    ivec3 base=ivec3(floor(p));
    vec3 f=fract(p),w=f*f*f*(f*(6.0*f-15.0)+10.0);
    float result=0.0;
    for(int z=0;z<2;++z) for(int y=0;y<2;++y) for(int x=0;x<2;++x)
    {
        ivec3 o=ivec3(x,y,z),c=(base+o)%period;
        c=(c+period)%period;
        uint h=ShapeHash(uint(c.x+period*(c.y+period*c.z))+7817u);
        vec3 g=vec3((h&1u)!=0u ? 1.0 : -1.0,(h&2u)!=0u ? 1.0 : -1.0,
            (h&4u)!=0u ? 1.0 : -1.0);
        g[(h>>3u)%3u]=0.0;
        vec3 blend=mix(1.0-w,w,vec3(o));
        result+=blend.x*blend.y*blend.z*dot(0.70710678*g,f-vec3(o));
    }
    return result;
}

vec3 ShapeFlow(vec3 p)
{
    return vec3(ShapeGradient(p,4),ShapeGradient(p+vec3(0.73,2.1,1.2),4),
        ShapeGradient(p+vec3(1.81,0.31,2.72),4));
}

vec4 ShapeSample(vec3 uv)
{
    float broad=ShapeCell(4.0*uv,4),medium=ShapeCell(8.0*uv,8),fine=ShapeCell(16.0*uv,16);
    vec3 p=4.0*uv;
    vec3 q=p+1.1*ShapeFlow(p);
    vec3 r=p+1.1*ShapeFlow(q+vec3(1.3,0.4,2.1));
    float field=0.65*ShapeGradient(r,4)+0.25*ShapeGradient(2.0*r,8)
        +0.10*ShapeGradient(4.0*r,16);
    // RGB retains liquid cellular lobes; the previously unused A channel
    // holds a periodic warped gradient field for ice fibres.
    return vec4(0.7*broad+0.3*medium,0.7*medium+0.3*fine,fine,clamp(0.5+1.5*field,0.0,1.0));
}

// Smooth union of overlapping condensation cells. A signed offset in
// the spare octave channel is enough for fine orbital relief.
float ShapeCrown(vec3 p)
{
    ivec3 base=ivec3(floor(p));
    vec3 f=fract(p);
    float surface=-4.0;
    for(int k=0;k<27;++k)
    {
        ivec3 neighbor=ivec3(k%3,(k/3)%3,k/9)-1;
        vec4 random=PlanetWeatherRandom((base+neighbor)&7);
        vec3 delta=f-vec3(neighbor)-0.12-0.76*random.xyz;
        float height=0.33+0.32*random.w-length(delta);
        float w=clamp(0.5+4.4*(height-surface),0.0,1.0);
        surface=mix(surface,height,w)+0.114*w*(1.0-w);
    }
    return clamp(1.33*surface-0.085,-0.5,0.5);
}

void main()
{
    ivec3 id=ivec3(gl_GlobalInvocationID);
    if(ShapeArgs.Mode==3u)
    {
        vec3 q=(vec3(id)+0.5)/vec3(imageSize(CloudBillowOctaveImage));
        vec4 result=vec4(0.0);
        float amplitude=1.0;
        for(uint octave=0u;octave<3u;++octave)
        {
            vec4 field=textureLod(CloudBillowTexture,q,0.0);
            vec3 gradient=field.yzw;
            if(octave==1u) gradient=gradient.zxy;
            if(octave==2u) gradient=gradient.yzx;
            result.x+=amplitude*(field.x-0.480369);
            // Amplitude halves while frequency doubles, cancelling in d/dq.
            result.yzw+=gradient;
            q=fract(2.0*q.yzx+2.0*vec3(0.173,0.317,0.593));
            amplitude*=0.5;
        }
        imageStore(CloudBillowOctaveImage,id,result);
        return;
    }
    if(ShapeArgs.Mode==2u)
    {
        ivec3 size=imageSize(CloudBillowImage);
        float value=texelFetch(CloudShapeTexture,id,0).r;
        vec3 gradient;
        for(int axis=0;axis<3;++axis)
        {
            ivec3 offset=ivec3(0);
            offset[axis]=1;
            gradient[axis]=0.5*float(size[axis])
                *(texelFetch(CloudShapeTexture,(id+offset)%size,0).r
                -texelFetch(CloudShapeTexture,(id-offset+size)%size,0).r);
        }
        imageStore(CloudBillowImage,id,vec4(value,gradient));
        return;
    }
    if(ShapeArgs.Mode==1u)
    {
        vec3 q=(vec3(id)+0.5)/vec3(imageSize(CloudOctaveImage));
        vec3 shift=vec3(0.173,0.317,0.593),values;
        for(uint octave=0u;octave<3u;++octave)
        {
            values[octave]=textureLod(CloudShapeTexture,q,0.0).a-0.498255047;
            q=fract(2.0*q.yzx+2.0*shift);
        }
        vec3 p=8.0*(vec3(id)+0.5)/vec3(imageSize(CloudOctaveImage));
        imageStore(CloudOctaveImage,id,vec4(values,ShapeCrown(p)));
        return;
    }
    vec3 uv=(vec3(id)+0.5)/vec3(imageSize(CloudShapeImage));
    imageStore(CloudShapeImage,id,ShapeSample(uv));
}
