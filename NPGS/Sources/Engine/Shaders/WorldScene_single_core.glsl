// 单洞传播只在这里把目录或驻留域的材质参数映射到局部核心。
#include "BlackHoleSingleParameters.glsl"

WorldSingleMaterial CurrentWorldMaterial;
WorldDenseSurface CurrentDenseSurface;
vec3 SingleSurfaceAxis;
bool SingleHoleOptics;

void SetWorldMaterial(int domain)
{
    WorldDomain object = WorldReadDomain(domain);
    CurrentWorldMaterial = object.Material;
    SingleHoleOptics = object.Motion != WorldBinaryMemberMotion;
    CurrentDenseSurface = WorldDenseSurface(iDensestarsurfaceR, 6000.0, 0.0, 0.0);
    SingleSurfaceAxis = vec3(0.0, 1.0, 0.0);
    uint source = WorldDomainCatalogSource(domain);
    if (source != 0xffffffffu)
    {
        CatalogStar star = CatalogRepresentCompact(WorldSkyRootStar(source));
        SingleHoleOptics = SingleHoleOptics && int(star.Properties.x) != 3;
        CurrentDenseSurface = CatalogMaterials[WorldCatalogMaterialIndex(star)].Surface;
        SingleSurfaceAxis = star.SpinAxis.xyz;
    }
    if (CurrentWorldMaterial.Enabled != 0.0) return;
    CurrentWorldMaterial.InnerRadius = iInterRadiusRs;
    CurrentWorldMaterial.OuterRadius = iOuterRadiusRs;
    CurrentWorldMaterial.Thickness = iThinRs;
    CurrentWorldMaterial.Flare = iHopper;
    CurrentWorldMaterial.AccretionRate = iAccretionRate;
    CurrentWorldMaterial.DiskBrightness = iBrightmut;
    CurrentWorldMaterial.DiskOpacity = iDarkmut;
    CurrentWorldMaterial.DiskSaturation = iSaturation;
    CurrentWorldMaterial.JetBrightness = iJetBrightmut;
    CurrentWorldMaterial.JetSaturation = iJetSaturation;
    CurrentWorldMaterial.MaterialCharge = iMu;
    CurrentWorldMaterial.PhotonRingBoost = iPhotonRingBoost;
    CurrentWorldMaterial.Reddening = iReddening;
    CurrentWorldMaterial.RedshiftColor = iRedShiftColorExponent;
    CurrentWorldMaterial.RedshiftIntensity = iRedShiftIntensityExponent;
}

#define iDensestarsurfaceR CurrentDenseSurface.Radius
#define NPGS_DENSE_SURFACE_TEMPERATURE CurrentDenseSurface.Temperature
#define iInterRadiusRs CurrentWorldMaterial.InnerRadius
#define iOuterRadiusRs CurrentWorldMaterial.OuterRadius
#define iThinRs CurrentWorldMaterial.Thickness
#define iHopper CurrentWorldMaterial.Flare
#define iAccretionRate CurrentWorldMaterial.AccretionRate
#define iBrightmut CurrentWorldMaterial.DiskBrightness
#define iDarkmut CurrentWorldMaterial.DiskOpacity
#define iSaturation CurrentWorldMaterial.DiskSaturation
#define iJetBrightmut CurrentWorldMaterial.JetBrightness
#define iJetSaturation CurrentWorldMaterial.JetSaturation
#define iMu CurrentWorldMaterial.MaterialCharge
#define iPhotonRingBoost CurrentWorldMaterial.PhotonRingBoost
#define iReddening CurrentWorldMaterial.Reddening
#define iRedShiftColorExponent CurrentWorldMaterial.RedshiftColor
#define iRedShiftIntensityExponent CurrentWorldMaterial.RedshiftIntensity
#define NPGS_BH_WORLD_RAY
#define CubicInterpolate SingleMaterialCubicInterpolate
#define WavelengthToRgb SingleMaterialWavelengthToRgb
// 演示的网格与诊断按旧显示值给出，写入 HDR 场景前抵消 DemoDisplay 的曝光。
#define NPGS_BH_OVERLAY_SCALE WorldSingleOverlayScale()
#define NPGS_SIGNED_CAMERA (Scene.CameraTopology.x != 0 || SingleExtension != 0)
#ifdef NPGS_BH_SEPARATED
#include "BlackHole/SingleSeparated.glsl"
#else
#include "BlackHole/SingleHamilton.glsl"
#endif
#undef NPGS_SIGNED_CAMERA
#undef NPGS_BH_OVERLAY_SCALE
#undef WavelengthToRgb
#undef CubicInterpolate
#undef NPGS_BH_WORLD_RAY
#undef iDensestarsurfaceR
#undef NPGS_DENSE_SURFACE_TEMPERATURE
#undef iInterRadiusRs
#undef iOuterRadiusRs
#undef iThinRs
#undef iHopper
#undef iAccretionRate
#undef iBrightmut
#undef iDarkmut
#undef iSaturation
#undef iJetBrightmut
#undef iJetSaturation
#undef iMu
#undef iPhotonRingBoost
#undef iReddening
#undef iRedShiftColorExponent
#undef iRedShiftIntensityExponent
#undef iGrid
#undef iInWhichUniverse
#undef iSpin
#undef iBlackHoleMassSol
#undef iQ2
#undef iQuality
#undef iDEBUG
#undef iWhitehole
#undef iEnableShadowCulling
