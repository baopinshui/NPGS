#ifndef NPGS_PLANET_CLOUD_SHADOW_LAYOUT
#define NPGS_PLANET_CLOUD_SHADOW_LAYOUT
#ifdef __cplusplus
#include <glm/glm.hpp>
namespace Npgs::World::CloudShadow
{
using glm::uvec4;
using glm::vec4;
#define PLANET_SHADOW_CONSTANT inline constexpr unsigned
#else
#define PLANET_SHADOW_CONSTANT const uint
#endif

PLANET_SHADOW_CONSTANT PlanetShadowCells = 16u;
PLANET_SHADOW_CONSTANT PlanetShadowNodes = PlanetShadowCells + 1u;
PLANET_SHADOW_CONSTANT PlanetShadowLayers = 4u;

struct PlanetCloudShadowRequest
{
    uvec4 Identity; // planet, layer, analytic source, physical model version
    uvec4 Storage;  // packed sample offset, width, receiver slot, radial rows
};

struct PlanetCloudShadowState
{
    vec4 Direction; // density-space incoming direction, physical metres per mapped metre
    vec4 Rotation;
    uvec4 Identity; // planet, model version, sample offset, width; width zero is unavailable
    uvec4 Dispatch; // VkDispatchIndirectCommand followed by radial row count
};

#ifdef __cplusplus
static_assert(sizeof(PlanetCloudShadowRequest) == 32);
static_assert(sizeof(PlanetCloudShadowState) == 64);
}
#endif
#undef PLANET_SHADOW_CONSTANT
#endif
