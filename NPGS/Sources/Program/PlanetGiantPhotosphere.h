#pragma once
#include "PlanetCloudModel.h"

namespace Npgs::World
{
// Effective visible photosphere, not a liquid-condensation calculation.
// Cold mixed aerosols and hot condensate/absorbing gas share the same finite
// transfer layer. The temperature sequence is a rendering prior inspired by
// Sudarsky et al. (2000); it is not a retrieved molecular abundance or EOS.
inline void AddPlanetGiantPhotosphere(std::array<FPlanetCloudLayerGpu, 4>& Layers,
    const FPlanetWeatherPhysical& Weather, double Radius, double Gravity,
    double Temperature, double Pressure, double MolarMass, double Spin, double Wind,
    double IceGiantFraction = 0.0)
{
    if (!Weather.Enabled || !(Temperature > 0 && Pressure > 0 && MolarMass > 0)) return;
    auto Free = std::find_if(Layers.rbegin(), Layers.rend(),
        [](const auto& Layer) { return !(Layer.Shape.z > 0); });
    if (Free == Layers.rend()) return;
    double Height = 8.31446261815324 * Temperature / (MolarMass * Gravity);
    double Rhines = std::abs(Spin) > 0 && Wind > 0
        ? std::sqrt(Wind * Radius / (2 * std::abs(Spin))) : Radius;
    double Correlation = Radius * Rhines / std::hypot(Radius, Rhines);
    // A broad finite support contains the varying cloud top and its opaque
    // interior. Reference pressure still belongs to the catalog radius.
    double Bottom = -0.8 * Height, Top = 1.8 * Height;
    double Rd=8.31446261815324/MolarMass, Cp=3.5*Rd;
    auto Reaction=PlanetSulfurReactionLevel(Weather,IceGiantFraction,Temperature,Pressure,Gravity,Cp,Rd);
    double Ammonia=PlanetGiantCloudAbundance(Weather,1,IceGiantFraction);
    double Sulfide=PlanetGiantCloudAbundance(Weather,4,IceGiantFraction);
    double ResidualSulfide=Reaction.Valid ? std::max(0.0,Sulfide-Ammonia) : Sulfide;
    auto SulfideIce=PlanetTraceCloudLevel(Temperature,Pressure,ResidualSulfide,1.0,
        Gravity,Cp,Rd,std::max(20.0,0.6*Temperature),187.57,
        [](double T) { return PlanetHydrogenSulfideSaturation(T).Pressure; });
    auto Main=SulfideIce.Valid ? SulfideIce : Reaction;
    unsigned Material=6u; // Unresolved hot/deep aerosol, not a named pure condensate.
    if(Main.Valid)
    {
        // An effective optically thick sulfur deck keeps the existing column
        // material path. Its height now follows condensation rather than an
        // arbitrary opaque shell above every independent crystal deck.
        double LocalScale=Rd*Main.Temperature/Gravity;
        Bottom=Main.Height;
        Top=Bottom+Weather.LayerLogPressureExtent*LocalScale;
        Material=SulfideIce.Valid ? 4u : 5u; // H2S ice / reactive NH4SH aerosol.
    }
    if (!(Top>Bottom && Radius+Bottom>0.0)) return;
    double Extinction = 48.0 / (Top - Bottom);
    auto& Layer = *Free;
    Layer.Shape = glm::vec4(Bottom, Top, Extinction * (2.0 * 1000.0e-6 / 3.0), Correlation);
    Layer.Extinction = glm::vec4(Extinction, Extinction, Extinction, 0.55);
    Layer.Scattering = glm::vec4(glm::vec3(float(Extinction)), 1.0f);
    Layer.Microphysics = glm::vec4(1e-6f, 0.1f, 1000.0f, Main.Valid ? Main.Temperature : Temperature);
    Layer.State = glm::uvec4(Material, 0u, 1u, 1u); // Effective mixture, no liquid Mie table.
    if (SulfideIce.Valid)
        Layer.Dynamics.x=float(PlanetCondensationInhibition(0.0340809,MolarMass,ResidualSulfide,
            Main.Temperature,PlanetHydrogenSulfideSaturation(Main.Temperature).LogPressureDerivative));
    if (SulfideIce.Valid && Reaction.Valid)
    {
        auto Deep=std::find_if(Layers.begin(),Layers.end(),
            [](const auto& Candidate) { return !(Candidate.Shape.z>0.0f); });
        if (Deep!=Layers.end())
        {
            double Depth=Weather.LayerLogPressureExtent*Rd*Reaction.Temperature/Gravity;
            double TopT=std::max(180.0,Reaction.Temperature-Gravity*Depth/Cp);
            Depth=Cp*(Reaction.Temperature-TopT)/Gravity;
            double Column=0.0;
            if (Depth>0.0 && Radius+Reaction.Height>0.0)
            {
                for (unsigned I=0;I<64;++I)
                {
                    double T=Reaction.Temperature-(Reaction.Temperature-TopT)*(I+0.5)/64.0;
                    double P=Reaction.Pressure*std::pow(T/Reaction.Temperature,Cp/Rd);
                    double Amount=PlanetAmmoniumHydrosulfideExtent(T,P,Ammonia,Sulfide);
                    Column+=0.2*Weather.RetainedCondensate*Amount*0.051111*P/(8.31446261815324*T)*Depth/64.0;
                }
                // Particle size/density are suspended-aerosol priors; this is
                // a reactive crystal deck, not a spherical-droplet Mie material.
                constexpr double ParticleRadius=30e-6, ParticleDensity=1200.0;
                double Density=Column/Depth;
                double Coefficient=1.5*Density/(ParticleRadius*ParticleDensity);
                Deep->Shape=glm::vec4(Reaction.Height,Reaction.Height+Depth,Density,Correlation);
                Deep->Extinction=glm::vec4(Coefficient,Coefficient,Coefficient,0.75);
                Deep->Scattering=glm::vec4(glm::vec3(float(0.999*Coefficient)),Weather.RelativeHumidity);
                Deep->Microphysics=glm::vec4(ParticleRadius,0.1,ParticleDensity,Reaction.Temperature);
                Deep->State=glm::uvec4(5u,0u,1u,3u);
            }
        }
    }
}
}
