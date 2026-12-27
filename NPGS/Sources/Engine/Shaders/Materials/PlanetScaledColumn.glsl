#ifndef NPGS_PLANET_SCALED_COLUMN
#define NPGS_PLANET_SCALED_COLUMN

// 有限光段的最大密度提为对数尺度；归一化柱内的指数均不大于零。
// 即使深层真实柱超出 FP32 范围，透明度仍可与任意非零消光系数正确组合。
vec2 PlanetScaledColumn(float radius, float altitude, float mu, float distance, float height)
{
    if (!(height > 0.0) || !(distance > 0.0)) return vec2(0.0);
    float r = radius + altitude;
    float closest = clamp(-r * mu, 0.0, distance);
    float minimumAltitude = PlanetAltitude(radius, altitude, mu, closest);
    float impact = r * sqrt(max(0.0, (1.0 - mu) * (1.0 + mu)));
    float along = r * mu + closest;
    float minimumRadius = length(vec2(impact, along));
    float startHeight = altitude - minimumAltitude;
    float endHeight = PlanetAltitude(radius, altitude, mu, distance) - minimumAltitude;
    float endRadius = length(vec2(impact, r * mu + distance));
    float endMu = endRadius > 0.0 ? (r * mu + distance) / endRadius : 0.0;
    float column;
    float variation = abs(mu) * distance + distance * distance / (2.0 * r);
    if (variation < 0.5 * height)
    {
        float a = PlanetAltitude(radius, altitude, mu, distance * 0.06943184420297371) - minimumAltitude;
        float b = PlanetAltitude(radius, altitude, mu, distance * 0.33000947820757187) - minimumAltitude;
        float c = PlanetAltitude(radius, altitude, mu, distance * 0.6699905217924281) - minimumAltitude;
        float d = PlanetAltitude(radius, altitude, mu, distance * 0.9305681557970262) - minimumAltitude;
        column = distance * (0.17392742256872693 * (exp(-a / height) + exp(-d / height))
            + 0.32607257743127307 * (exp(-b / height) + exp(-c / height)));
    }
    else
    {
        float start = PlanetOutwardLookup(r, height, abs(mu)) * exp(-startHeight / height);
        float end = PlanetOutwardLookup(endRadius, height, abs(endMu)) * exp(-endHeight / height);
        if (mu >= 0.0) column = start - end;
        else if (r * mu + distance <= 0.0) column = end - start;
        else column = 2.0 * PlanetOutwardLookup(minimumRadius, height, 0.0) - start - end;
    }
    return vec2(column, -minimumAltitude / height);
}

vec3 PlanetScaledOpticalDepth(vec3 extinction, vec2 column, float metric)
{
    if(!(column.x>0.0)) return vec3(0.0);
    // Use one exponent for a shared density. If the unweighted mass itself
    // cannot be represented, keep the coefficient inside each logarithm.
    float logarithm=log2(column.x)-log2(metric)+column.y*1.4426950408889634;
    if(logarithm>=-125.0 && logarithm<=126.0) return extinction*exp2(logarithm);

    vec3 depth = vec3(0.0);
    for (int channel = 0; channel < 3; ++channel)
        if (extinction[channel]>0.0)
            depth[channel]=exp2(log2(extinction[channel])+logarithm);
    return depth;
}
#endif
