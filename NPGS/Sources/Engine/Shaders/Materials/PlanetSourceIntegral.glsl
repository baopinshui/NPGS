#ifndef NPGS_PLANET_SOURCE_INTEGRAL
#define NPGS_PLANET_SOURCE_INTEGRAL

// 光深坐标内的指数源函数可解析积分；平行平面直达单散射是其精确极限。
vec3 PlanetSourceIntegral(vec3 depth, vec3 delta, vec3 first, vec3 last)
{
    vec3 result=vec3(0.0);
    for (int channel=0;channel<3;++channel)
    {
        float dt=delta[channel],a=first[channel],b=last[channel];
        if (!(dt>0.0)) continue;
        if (a>0.0 && b>0.0)
        {
            float start=log(a)-depth[channel],end=log(b)-depth[channel]-dt;
            float distance=abs(end-start);
            float average=distance<0.5
                ? 1.0-distance*(0.5-distance*(1.0/6.0-distance*(1.0/24.0
                    -distance*(1.0/120.0-distance*(1.0/720.0-distance*(1.0/5040.0-distance/40320.0))))))
                : (1.0-exp(-distance))/distance;
            result[channel]=exp(max(start,end))*dt*average;
        }
        else
        {
            // 地平线遮挡或表格零端点采用线性源；避免对零取对数。
            float transmission=exp(-dt);
            float total=dt<0.5 ? dt*(1.0-dt*(0.5-dt*(1.0/6.0-dt*(1.0/24.0
                -dt*(1.0/120.0-dt*(1.0/720.0-dt*(1.0/5040.0-dt/40320.0))))))) : 1.0-transmission;
            float moment=dt<0.5 ? dt*(0.5-dt*(1.0/3.0-dt*(1.0/8.0-dt*(1.0/30.0
                -dt*(1.0/144.0-dt*(1.0/840.0-dt*(1.0/5760.0-dt/45360.0)))))))
                : total/dt-transmission;
            if (a>0.0 && total>moment)
                result[channel]+=exp(log(a)-depth[channel]+log(total-moment));
            if (b>0.0 && moment>0.0)
                result[channel]+=exp(log(b)-depth[channel]+log(moment));
        }
    }
    return result;
}
#endif
