#ifndef NPGS_PLANET_GAS_INCIDENT_CACHE
#define NPGS_PLANET_GAS_INCIDENT_CACHE

// 两个三次半轴加密掠射区；气体没有实体地平线。
float PlanetGasIncidentCoordinate(float mu)
{
    return pow(abs(mu), 0.333333333333) * 255.0;
}
float PlanetGasIncidentMu(uint node)
{
    float u = float(node % 256u) / 255.0;
    return (node < 256u ? -1.0 : 1.0) * u*u*u;
}
float PlanetGasIncidentLogDensity(PlanetData planet, float altitude, float mu)
{
    float minimum = mu < 0.0 ? altitude - (planet.Shape.x+altitude)*mu*mu
        / (1.0+sqrt(max(0.0,(1.0-mu)*(1.0+mu)))) : altitude;
    return -minimum / planet.Rayleigh.w;
}
vec3 PlanetGasIncidentLogColumn(PlanetData planet, float altitude, float mu)
{
    float distance = PlanetTopDistance(planet.Shape.x, planet.Shape.z, altitude, mu);
    vec2 column = PlanetScaledColumn(planet.Shape.x, altitude, mu, distance, planet.Rayleigh.w);
    vec3 result = vec3(log(1e-30));
    if (column.x > 0.0)
    {
        float logarithm = log(column.x);
        for (int channel = 0; channel < 3; ++channel)
            if (planet.Rayleigh[channel] > 0.0)
                result[channel] = log(planet.Rayleigh[channel]) + logarithm;
    }
    return result;
}
#endif
