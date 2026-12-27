#ifndef NPGS_PLANET_CLOUD_MORPHOLOGY
#define NPGS_PLANET_CLOUD_MORPHOLOGY

// A convective column broadens at its level of neutral buoyancy. Its compact
// upper dome remains attached to that column, above the spreading anvil.
// All coordinates are within the layer envelope; anvil height is not its cap.
float PlanetCloudConvectiveProfile(float height, float core, float billow,
    float convection, float erosion)
{
    float storm=smoothstep(0.68,0.94,convection);
    float threshold=mix(0.30,0.64,smoothstep(0.12,0.70,height));
    float tower=smoothstep(threshold-0.055,threshold+0.055,
        core+0.38*billow-erosion);
    float summit=0.43+0.36*smoothstep(0.20,1.35,core);
    float cap=1.0-smoothstep(summit-0.055,summit,height);
    float anvilTop=0.79+0.06*billow;
    float anvil=storm*smoothstep(0.60,0.71,height)
        *(1.0-smoothstep(anvilTop-0.045,anvilTop,height))
        *smoothstep(0.34,0.46,core+0.12*billow-erosion);
    float domeHeight=max(0.0,(height-0.75)/0.24);
    float dome=storm*smoothstep(0.60,0.72,height)
        *smoothstep(0.67,0.76,core-0.4*domeHeight*domeHeight+0.12*billow-erosion)
        *(1.0-smoothstep(0.97,1.0,height));
    return max(max(tower*cap,anvil),dome)*smoothstep(0.0,0.055,height);
}
#endif
