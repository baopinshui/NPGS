#ifndef NPGS_PLANET_DROPLET_LAYOUT
#define NPGS_PLANET_DROPLET_LAYOUT
#ifdef __cplusplus
namespace Npgs::World
{
#define PLANET_DROPLET_CONSTANT inline constexpr unsigned
#else
#define PLANET_DROPLET_CONSTANT const uint
#endif

PLANET_DROPLET_CONSTANT PlanetDropletAngles = 513u;
PLANET_DROPLET_CONSTANT PlanetDropletStride = PlanetDropletAngles + 5u;
PLANET_DROPLET_CONSTANT PlanetFiniteAngles = 2049u;
PLANET_DROPLET_CONSTANT PlanetFiniteRadii = 129u;
PLANET_DROPLET_CONSTANT PlanetFiniteNormalizations = 8u * (PlanetFiniteRadii - 1u) + 1u;
PLANET_DROPLET_CONSTANT PlanetFiniteNormalizationOffset = PlanetFiniteAngles * PlanetFiniteRadii;
PLANET_DROPLET_CONSTANT PlanetFinitePhaseCount = PlanetFiniteNormalizationOffset + PlanetFiniteNormalizations;
// A render-resident record starts with (angular scale, radius scale, 0, 0).
PLANET_DROPLET_CONSTANT PlanetFiniteRecordStride = 1u + PlanetFinitePhaseCount;

#ifdef __cplusplus
}
#endif
#undef PLANET_DROPLET_CONSTANT
#endif
