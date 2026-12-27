#ifndef NPGS_PLANET_PATH_LAYOUT
#define NPGS_PLANET_PATH_LAYOUT
#ifdef __cplusplus
namespace Npgs::PlanetPath
{
#define PLANET_PATH_CONSTANT inline constexpr unsigned
#else
#define PLANET_PATH_CONSTANT const uint
#endif

PLANET_PATH_CONSTANT PlanetPathSuns = 64u;
PLANET_PATH_CONSTANT PlanetPathAzimuths = 16u;
PLANET_PATH_CONSTANT PlanetPathViews = 128u;
PLANET_PATH_CONSTANT PlanetPathCells = 64u;
PLANET_PATH_CONSTANT PlanetPathNodes = PlanetPathCells + 1u;
PLANET_PATH_CONSTANT PlanetPathFields = 3u;
PLANET_PATH_CONSTANT PlanetPathSlots = 4u;
PLANET_PATH_CONSTANT PlanetPathGeometryStride = 1u + PlanetPathCells * 9u;
PLANET_PATH_CONSTANT PlanetPathSlotDepth = PlanetPathNodes * PlanetPathFields;

#ifdef __cplusplus
}
#endif
#undef PLANET_PATH_CONSTANT
#endif
