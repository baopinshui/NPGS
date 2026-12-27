#ifndef NPGS_PLANET_CLOUD_QUALITY
#define NPGS_PLANET_CLOUD_QUALITY
bool PlanetCloudSharedGridEnabled()
{
#ifdef NPGS_PLANET_LIGHT_GRID_CONSUMER
    return PlanetSharedCloudLighting;
#else
    return false;
#endif
}

bool PlanetVolumeCloudsEnabled()
{
#ifdef NPGS_PLANET_VOLUME_SPECIALIZATION
    return PlanetVolumeClouds;
#else
    return Scene.PlanetVolumetricClouds!=0;
#endif
}

#endif
