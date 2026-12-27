#version 450
#pragma shader_stage(compute)
layout(local_size_x = 8, local_size_y = 8) in;
layout(rg32f, set=0, binding=0) uniform writeonly image2DArray Kernel;
layout(push_constant) uniform Parameters
{
    float CanvasWidth;
    int Mode;
    float Amplitude;
    float Zoom;
    int Ring;
    int Layers;
    float Gain;
    int SpectrumLength;
};
#define PI 3.141592654579
float Vec2Theta(vec2 a,vec2 b)
{
if(dot(a,b)>0.0){
  return asin(0.999*(a.x*b.y-a.y*b.x)/length(a)/length(b));
 }else if(dot(a,b)<0.0 && (-a.x*b.y+a.y*b.x)<0.0){
 return PI-asin(0.999*(a.x*b.y-a.y*b.x)/length(a)/length(b));
 }else if(dot(a,b)<0.0 && (-a.x*b.y+a.y*b.x)>0.0){
 return -PI-asin(0.999*(a.x*b.y-a.y*b.x)/length(a)/length(b));
 }
 
 
}

float Hash11(float p)
{
    p = fract(p * 0.1031);
    p *= p + 33.33;
    p *= p + p;
    return fract(p);
}

vec3 Hash31(float p)
{
   vec3 p3 = fract(vec3(p) * vec3(0.1031, 0.1030, 0.0973));
   p3 += dot(p3, p3.yzx+33.33);
   return fract((p3.xxy+p3.yzz)*p3.zyx); 
}


float Hold(float x){// 平滑截止，暂时没用到
return log(exp(2.0)+1.0)/2.0-log(exp(-2.0*x+2.0)+1.0)/2.0;
}

vec4 Blend(vec4 Dest,vec4 Src){
    return vec4(
    (Src.r*Src.a+Dest.r*(1.0-Src.a)),
    (Src.g*Src.a+Dest.g*(1.0-Src.a)),
    (Src.b*Src.a+Dest.b*(1.0-Src.a)),   
    (Src.a+Dest.a*(1.0-Src.a)));

}


vec3 RGB(float T) {

    float _ = (T - 6500.0) / (6500.0 * T * 2.2);
    float R = exp(2.05539304255011812e+04 * _);
    float G = exp(2.63463675111716257e+04 * _);
    float B = exp(3.30145738821726118e+04 * _);
    float LmulRate = 1.0 / max(max(R, G), B);
    R *= LmulRate;
    G *= LmulRate;
    B *= LmulRate;
    return vec3(R, G, B);
}


float ContinuousRandom(vec2 Pos,float Multipler){// 随机，用于光晕条纹
return (sin(Multipler*47.0*atan(Pos.y/Pos.x))+sin(Multipler*10.0*atan(Pos.y/Pos.x))+sin(Multipler*sqrt(10.0)*atan(Pos.y/Pos.x))+sin(Multipler*11.0*atan(Pos.y/Pos.x))+sin(Multipler*31.0*atan(Pos.y/Pos.x)));
}


float AsterismParallelField(float Dist,float Strength,float Zoom){// 星芒沿线强度
    float Result=(0.5*cos(Zoom*200.0*Dist*Dist)+0.5)/(cosh(Strength*10.0*Dist)+5.0/(50.0*Dist*Dist+1.0));
    return Result;
}




float AsterismField(vec2 Pos,float Theta,float Strength,float Zoom){// 一条完整星芒，theta是方向，strength是强度，zoom是缩放，这个缩放只缩放星芒尺寸但不缩放亮度衰减
float vx=dot(Pos,vec2(cos(Theta),sin(Theta)));
float vy=dot(Pos,vec2(cos(Theta+0.5*PI),sin(Theta+0.5*PI)));
float Result=0.0;
if(abs((200.0+500.0*abs(vx))*vy)<4.0){
    Result+=(AsterismParallelField(vx,Strength,Zoom)/(cosh((200.0+500.0*abs(vx))*vy)-0.9));
}
return Result;
}

float AsterismAndBloom(vec2 Pos,float Strength,float Zoom){// 星芒加光晕
float Result=0.5*(AsterismField(Pos,0.0,1.0/smoothstep(0.0,1.0,Strength),Zoom));// 星芒

Result*=Strength;
Result*=(0.5+0.5*tanh(30.0*(Strength-0.25)));

float EquivalentRadius=70.0*length(Pos);

float Bloom=0.0;
if(length(Pos)<0.2*Strength){
    float HighDistanceStrength=(0.5+0.5*tanh(10.0*(Strength-0.1)));
    Bloom+=HighDistanceStrength*0.7/(5.0+0.01*exp(+60.0/smoothstep(0.0,1.0,Strength)*(0.75*EquivalentRadius/70.0*1.2)))*  (  (1.0-exp(-0.1*EquivalentRadius*EquivalentRadius/Strength/Strength))*(0.5+0.5*tanh(30.0*(Strength-0.25))  )*(ContinuousRandom(Pos,1.5)/6.0*0.15+ContinuousRandom(Pos,11.4)/6.0*0.05)  +0.9);
    Bloom+=HighDistanceStrength*10.5/(10.0+exp(+24.0/smoothstep(0.0,1.0,Strength)*((1.5*EquivalentRadius/70.0*1.7)-0.0)))*(  (1.0-exp(-0.1*EquivalentRadius*EquivalentRadius/Strength/Strength))*(0.5+0.5*tanh(30.0*(Strength-0.25))  )*(ContinuousRandom(Pos,1.0)/6.0*0.15+ContinuousRandom(Pos,11.4)/6.0*0.05)  +0.9);
}
Result=Bloom+0.4*Result;
return Result;
}




// 这几个是小星芒和光晕的，因为光晕缩小星芒不变的需要所以改了点参数
float SmallAsterismParallelField(float Dist,float Strength,float Zoom){// 沿线分布
    float Result=(0.5*cos(Zoom*20.0*Dist*Dist)+0.5)/(cosh(Strength*15.0*Dist)+6.0/(50.0*Dist*Dist+1.0));
    return Result;
}




float SmallAsterismField(vec2 Pos,float Theta,float Strength,float Zoom){// 沿线以及粗细
float vx=dot(Pos,vec2(cos(Theta),sin(Theta)));
float vy=dot(Pos,vec2(cos(Theta+0.5*PI),sin(Theta+0.5*PI)));
float Result=0.0;
if(abs(0.5*(200.0+500.0*abs(vx))*vy)<4.0){
    Result+=(SmallAsterismParallelField(vx,Strength,Zoom)/(cosh(0.5*(200.0+500.0*abs(vx))*vy)-0.9));
}
return Result;
}




float SmallAsterismAndBloom(vec2 Pos,float Strength,float Zoom){
float Result=0.5*(SmallAsterismField(Pos*(0.5+0.5*tanh(5.0*Strength-1.5)),0.0,1.0/smoothstep(0.0,1.0,Strength),Zoom));// 星芒，此处的(0.5+0.5*tanh(5.0*Strength-2.5))与下方保持一致，使得调整小光晕大小与bright的关系时星芒大小不变
Result*=1.0/exp(10.0*(0.5-0.5*tanh(5.0*(Strength-0.3))));// 这一行决定了小星芒亮度如何减弱


float Bloom=0.0;
if(length(Pos)<0.2*Strength){
    Bloom+=0.7/(5.0+0.01*exp(+60.0/smoothstep(0.0,1.0,Strength)*length(0.75*Pos*1.2)));
    Bloom+=10.5/(10.0+exp(+24.0/smoothstep(0.0,1.0,Strength)*(length(1.5*Pos*1.7)-0.0)));
}
Result=max(0.7*Result,Bloom)+0.3*Result;
return Result;

}

float HaloOutside(vec2 Pos,vec2 Translate,float Strength,float Zoom){
    Translate*=0.2;
    Pos+=1.2*Translate;
    float EquivalentRadius=1.5*Zoom*length(Pos);
    float Theta=atan(Pos.y/Pos.x);
    float Result=0.0;
    if(-0.4+EquivalentRadius<0.2 && -0.4+EquivalentRadius>-0.2){
    Result+=0.8*pow(cos(Strength-1.0),12.0)*(0.4+0.1*pow(cos(Theta),50.0))*exp(-200.0*(-0.4+EquivalentRadius)*(-0.4+EquivalentRadius)*(1.0-0.5*pow(cos(Theta),4.0)))*((ContinuousRandom(Pos,3.3)/6.0*0.35*((0.8-(0.4+0.3*pow(cos(Theta),50.0)))/0.8))+0.65+0.4*((0.4+0.3*pow(cos(Theta),50.0))));
    }

return 1.5*Result;


}
float HaloThin(vec2 Pos,vec2 Translate,float Strength,float Zoom){

    float Result=0.0;
    Pos+=1.2*Translate;
    float EquivalentRadius=1.5*length(Pos);

    if(abs(-0.47+EquivalentRadius)<0.02){
        vec2 PosforThe=Pos-0.2*Translate;
    float Theta=Vec2Theta(PosforThe,Translate);
    float ThetaPpposite=Vec2Theta(-PosforThe,Translate);
    float ThetaStrength=exp(-8.*Theta*Theta)+exp(-24.0*(ThetaPpposite-40.0*Translate.x*Translate.y)*(ThetaPpposite-40.0*Translate.x*Translate.y));
        Result+=smoothstep(0.0,1.0,   exp(-200.0*length(Translate)*length(Translate))+ exp(-500.0*pow(length(Translate),4.0))*0.7*max(1.0,length(Translate)*length(Translate))*ThetaStrength        )*pow(cos(Strength-1.0),8.0)*(0.6)*exp(-25000.0*(-0.47+EquivalentRadius)*(-0.47+EquivalentRadius))*((ContinuousRandom(Pos,11.4)/6.0*0.2)+0.8);
    }
return Result;


}
float HaloInside(vec2 Pos,vec2 Translate,float Strength,float Zoom){
    Translate*=0.2;
    Pos+=0.0*Translate;
    float EquivalentRadius=1.5*Zoom*length(Pos);
    float Theta=atan(Pos.y/Pos.x);
    float Result=0.0;
    if(-0.4+EquivalentRadius<0.2 && -0.4+EquivalentRadius>-0.2){
        Result+=3.0*pow(cos(Strength-1.0),12.0)*(0.4+0.3*pow(cos(Theta),30.0))*exp(-200.0*(-0.4+EquivalentRadius)*(-0.4+EquivalentRadius)*(1.0-0.5*pow(cos(Theta),4.0)))*((ContinuousRandom(Pos,3.0)/6.0*0.35*((0.8-(0.4+0.3*pow(cos(Theta),50.0)))/0.8))+0.65+0.4*((0.4+0.3*pow(cos(Theta),50.0))));
        Result-=3.0*pow(cos(Strength-1.0),12.0)*(0.4+0.3*pow(cos(Theta),100.0))*exp(-200.0*(-0.4+EquivalentRadius)*(-0.4+EquivalentRadius)*(1.0-0.5*pow(cos(Theta),4.0)))*((ContinuousRandom(Pos,3.0)/6.0*0.35*((0.8-(0.4+0.3*pow(cos(Theta),50.0)))/0.8))+0.65+0.4*((0.4+0.3*pow(cos(Theta),50.0))));
        Result+=0.3*pow(cos(Strength-1.0),12.0)*exp(-200.0*(-0.4+EquivalentRadius)*(-0.4+EquivalentRadius))*((ContinuousRandom(Pos,3.0)/6.0*0.35)+0.65+0.4);
    }
    return 0.75*Result;


}


float CicFlarefield(vec2 Pos,float Strength,float Zoom){
    float EquivalentRadius=Zoom*length(Pos);
    float Result=max(0.0,exp(-pow(EquivalentRadius,8.0))+0.1*exp(-16.0*(EquivalentRadius-0.9)*(EquivalentRadius-0.9))+0.1*exp(-16.0*(EquivalentRadius+0.9)*(EquivalentRadius+0.9))-0.7*exp(-pow(EquivalentRadius,2.0)));
    
    
    return Result*pow(cos(Strength-1.0),20.0);
}
float DotFlarefield(vec2 Pos,float Strength,float Zoom){
    float EquivalentRadius=Zoom*length(Pos);
    float Result=exp(-pow(EquivalentRadius,2.0));
    
    
    return Result*pow(cos(Strength-1.0),20.0);
}

vec3 CoreResponse(vec2 P, float Strength)
{
    vec3 Large = min(vec3(AsterismAndBloom(P, Strength, 1.0),
                         AsterismAndBloom(P, Strength, 1.1),
                         AsterismAndBloom(P, Strength, 1.2)), vec3(1.0));
    vec2 SmallP = 3.0 * P / (0.5 + 0.5 * tanh(5.0 * (Strength - 0.15)));
    float Small = min(SmallAsterismAndBloom(SmallP, Strength, 1.0), 1.0);
    float Radius = length(3.0 * P * 960.0);
    float Point = Radius <= 3.0 ? min(27.0 * Strength * exp(-0.5 * Radius), 1.0) : 0.0;
    return max(vec3(Small) + Large * (1.0 - Small), vec3(Point));
}

void main()
{
    ivec2 Pixel = ivec2(gl_GlobalInvocationID.xy);
    ivec2 Size = ivec2(SpectrumLength);
    uint Index = uint(Pixel.y * Size.x + Pixel.x);
    if (Index >= uint(Size.x * Size.y)) return;
    ivec2 Offset = ivec2(Index % uint(Size.x), Index / uint(Size.x));
    if (Offset.x >= Size.x / 2) Offset.x -= Size.x;
    if (Offset.y >= Size.y / 2) Offset.y -= Size.y;
    vec2 P = vec2(Offset) * 1.0 / CanvasWidth;
    float Strength = 0.92276195666441;
    
    vec3 Color = vec3(0.0);
    if (Mode == 0)
    {
        Color = CoreResponse(P, Strength);
    }
    else if (Mode == 1)
    {
        Color = vec3(HaloInside(P, vec2(0), Strength, 1.2),
                     HaloInside(P, vec2(0), Strength, 1.1),
                     HaloInside(P, vec2(0), Strength, 1.0));
        Color *= Color.b;
    }
    else if (Mode == 2)
    {
        Color = vec3(HaloOutside(P, vec2(0), Strength, 1.2),
                     HaloOutside(P, vec2(0), Strength, 1.1),
                     HaloOutside(P, vec2(0), Strength, 1.0));
        Color *= Color.b * (1.0 - HaloInside(P, vec2(0), Strength, 1.0));
    }
    else if (Mode == 3)
    {
        float R = 1.5 * length(P) - 0.47;
        if (abs(R) < 0.02)
        {
            float Value = 0.6 * pow(cos(Strength - 1.0), 8.0) * exp(-25000.0 * R * R);
            Value *= 0.8 + ContinuousRandom(P, 11.4) / 30.0;
            Color = vec3(Value * Value);
        }
    }
    else
    {
        float R = Zoom * length(P);
        float Value = exp(-R * R);
        if (Ring != 0)
            Value = max(0.0, exp(-pow(R, 8.0)) + 0.1 * exp(-16.0 * (R - 0.9) * (R - 0.9))
                + 0.1 * exp(-16.0 * (R + 0.9) * (R + 0.9)) - 0.7 * exp(-R * R));
        Color = vec3(pow(Amplitude * Value * pow(cos(Strength - 1.0), 20.0), 3.0));
    }
    // Kernels have one undefined angular sample at their origin; its radial support is zero
    // for rings. The core's finite central limit is white.
    if (any(isnan(Color)) || any(isinf(Color))) Color = Mode == 0 ? vec3(1.0) : vec3(0.0);
    for (int Channel = 0; Channel < Layers; ++Channel)
        imageStore(Kernel, ivec3(Pixel, Channel), vec4(Color[Channel] * Gain, 0.0, 0.0, 0.0));
}
