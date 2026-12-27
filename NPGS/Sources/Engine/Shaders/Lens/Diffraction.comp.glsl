#version 450
#pragma shader_stage(compute)

layout(local_size_x=8,local_size_y=8) in;
layout(std430,set=0,binding=0) readonly buffer PupilPower { float Power[]; };
layout(rg32f,set=0,binding=1) uniform writeonly image2DArray SpatialKernel;
layout(push_constant) uniform Sampling { float FrequencyPerPixel; };

void main()
{
    ivec3 pixel=ivec3(gl_GlobalInvocationID);
    ivec2 size=imageSize(SpatialKernel).xy;
    const vec3 wavelengths=vec3(650.0/550.0,1.0,450.0/550.0);
    ivec2 signedPixel=pixel.xy-mix(ivec2(0),size,greaterThanEqual(pixel.xy,size/2));
    vec2 frequency=vec2(signedPixel)*(FrequencyPerPixel/wavelengths[pixel.z]);
    float power=0.0;
    if(all(lessThan(abs(frequency),vec2(size/2-1))))
    {
        ivec2 first=ivec2(floor(frequency));
        ivec2 lo=(first+size)%size, hi=(lo+1)%size;
        vec2 f=fract(frequency);
        power=mix(mix(Power[lo.y*size.x+lo.x],Power[lo.y*size.x+hi.x],f.x),
            mix(Power[hi.y*size.x+lo.x],Power[hi.y*size.x+hi.x],f.x),f.y);
    }
    // Each channel's FFT DC is its discrete integral at the current aperture and FOV.
    imageStore(SpatialKernel,pixel,vec4(power,0,0,0));
}
