#ifndef NPGS_PLANET_LIGHT_LAYOUT
#define NPGS_PLANET_LIGHT_LAYOUT
#ifdef __cplusplus
namespace Npgs::World
{
#define PLANET_LIGHT_CONSTANT inline constexpr unsigned
#define PLANET_LIGHT_INLINE inline
#else
#define PLANET_LIGHT_CONSTANT const uint
#define PLANET_LIGHT_INLINE
#endif

PLANET_LIGHT_CONSTANT PlanetAnalyticCapacity = 16u;
PLANET_LIGHT_CONSTANT PlanetSkyWidth = 512u;
PLANET_LIGHT_CONSTANT PlanetSkyHeight = 128u;
PLANET_LIGHT_CONSTANT PlanetSkyPixels = PlanetSkyWidth * PlanetSkyHeight;
PLANET_LIGHT_CONSTANT PlanetViewSourceWidth = 128u;
PLANET_LIGHT_CONSTANT PlanetViewSourceHeight = 64u;
PLANET_LIGHT_CONSTANT PlanetViewSourceCells = 16u;
PLANET_LIGHT_CONSTANT PlanetViewSourceValues = PlanetViewSourceWidth * PlanetViewSourceHeight * PlanetViewSourceCells;
PLANET_LIGHT_CONSTANT PlanetViewSlotValues = 3u * PlanetSkyPixels + PlanetViewSourceValues;
PLANET_LIGHT_CONSTANT PlanetWeatherSize = 256u;
PLANET_LIGHT_CONSTANT PlanetWeatherFaceSize = PlanetWeatherSize + 2u;
// Giant decks share one circulation field. Four existing depth slices store
// its four spatial quadrants instead of four duplicate material layers.
PLANET_LIGHT_CONSTANT PlanetGiantWeatherSize = 2u * (PlanetWeatherSize - 1u) + 1u;
PLANET_LIGHT_CONSTANT PlanetFiberStep = 10u;
PLANET_LIGHT_CONSTANT PlanetFiberSize = 1u + (PlanetGiantWeatherSize-1u)/PlanetFiberStep;
PLANET_LIGHT_CONSTANT PlanetWeatherRows = 2u*PlanetWeatherFaceSize + (PlanetFiberSize+7u)/8u;
// Each update removes at most K old groups and inserts at most K new groups.
PLANET_LIGHT_CONSTANT PlanetSkyChangeStride = 4u + 32u * PlanetAnalyticCapacity;
PLANET_LIGHT_CONSTANT PlanetIncidentFields = 10u;
PLANET_LIGHT_CONSTANT PlanetCloudHeightNodes = 37u;
PLANET_LIGHT_CONSTANT PlanetGasHeightNodes = 17u;
PLANET_LIGHT_CONSTANT PlanetCloudFluxNodes = PlanetCloudHeightNodes + PlanetGasHeightNodes;
PLANET_LIGHT_CONSTANT CloudLightGridStep = 16u;
PLANET_LIGHT_CONSTANT CloudLightGridNodes = 48u;
PLANET_LIGHT_CONSTANT CloudLightGridStride = 1u + 6u * CloudLightGridNodes;
PLANET_LIGHT_CONSTANT PlanetLightLongitude = 16u;
PLANET_LIGHT_CONSTANT PlanetLightLatitude = 9u;
PLANET_LIGHT_CONSTANT PlanetLightAltitude = 9u;
PLANET_LIGHT_CONSTANT PlanetLightChartCells = PlanetLightLongitude * PlanetLightLatitude * PlanetLightAltitude;
PLANET_LIGHT_CONSTANT PlanetLightCharts = 2u;
PLANET_LIGHT_CONSTANT PlanetLightCells = PlanetLightCharts * PlanetLightChartCells;
PLANET_LIGHT_CONSTANT PlanetLightCellStride = 2u * PlanetIncidentFields;
// Angular photon bins share one receiver scratch buffer. Its fixed prefix
// holds the low-order moments of 6 x 4 x 4 directional groups.
PLANET_LIGHT_CONSTANT PlanetAngularSide = 64u;
PLANET_LIGHT_CONSTANT PlanetAngularBins = 6u * PlanetAngularSide * PlanetAngularSide;
PLANET_LIGHT_CONSTANT CoarseResidualSide = 4u;
PLANET_LIGHT_CONSTANT CoarseResidualCount = 6u * CoarseResidualSide * CoarseResidualSide;
PLANET_LIGHT_CONSTANT PlanetResidualWords = 48u;
PLANET_LIGHT_CONSTANT PlanetAngularPrefix = CoarseResidualCount * PlanetResidualWords;
PLANET_LIGHT_CONSTANT PlanetAngularBlockCandidates = PlanetAnalyticCapacity + 1u;

// 第K+1强源决定连续的能量划分；仅严格更亮的至多K组进入解析路径。
// 阈值交叉处解析权重和其一阶导数均为零，剩余能量完整进入角矩。
PLANET_LIGHT_INLINE float PlanetAnalyticWeight(float power, float threshold)
{
    if (!(power > threshold)) return 0.0f;
    float ratio = threshold / power;
    float weight = 1.0f - ratio * ratio;
    return weight * weight;
}

#ifdef __cplusplus
}
#endif
#undef PLANET_LIGHT_CONSTANT
#undef PLANET_LIGHT_INLINE
#endif
