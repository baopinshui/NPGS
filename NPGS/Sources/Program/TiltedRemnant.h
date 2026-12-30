#pragma once

#include <cmath>
#include "AlignedRemnant.h"

namespace Npgs::World::Binary::Conic
{
    template <typename V> struct FTiltedRemnant
    {
        double MassFraction;
        V Spin;
    };

    // Quasicircular black holes. Chi_i = S_i / m_i^2, Charge_i = Q_i / m_i.
    // Supply all vectors in one frame, with a unit orbital normal at the same instant.
    template <typename V>
    inline FTiltedRemnant<V> FitTiltedRemnant(double MassFraction1, V Chi1, V Chi2, V Normal,
                                              double Charge1, double Charge2)
    {
        const double X = MassFraction1;
        const double Y = 1.0 - X;
        const double Eta = X * Y;
        const double Z1 = Dot(Chi1, Normal);
        const double Z2 = Dot(Chi2, Normal);
        const auto Aligned = FitAlignedRemnant(X, Z1, Z2);

        const V A = Chi1 - Normal * Z1;
        const V B = Chi2 - Normal * Z2;
        const V Mean = A * X + B * Y;
        const double P = Dot(Mean, Mean);
        const double W = X * Dot(A, A) + Y * Dot(B, B);
        const double Z = X * Z1 + Y * Z2;

        // Leading even corrections in the in-plane spins, calibrated on SXS v3 metadata.
        const double TiltLoss = Eta * ((0.038 - 0.10 * Eta + 0.036 * Z) * W + 0.024 * P);
        const double NeutralMass = Aligned.MassFraction - TiltLoss;
        const double NeutralSpin = Aligned.Spin - Eta * (0.23 + 0.087 * Z) * P;

        const V Transverse = A * (X * X) + B * (Y * Y);
        if (Charge1 == 0.0 && Charge2 == 0.0)
            return {NeutralMass, Normal * NeutralSpin + Transverse};

        // Q is conserved. Opposite charges enhance dipole losses. Evaluate 1-Q^2
        // as the mean of the two deficits plus the weighted variance.
        const double Q = X * Charge1 + Y * Charge2;
        const double Q2 = Q * Q;
        const double Difference = Charge1 - Charge2;
        const double Variance = Eta * Difference * Difference;
        const double Deficit = X * ((1.0 - Charge1) * (1.0 + Charge1))
                             + Y * ((1.0 - Charge2) * (1.0 + Charge2)) + Variance;
        const double Loss = (1.0 - NeutralMass) * (1.0 + 0.70 * Q2 + 1.85 * Variance);
        const double Mass = 1.0 - Deficit * Loss;

        // Map the neutral orbital contribution to the available Kerr-Newman spin.
        // Mass^2 - Q^2 = (1-Q^2) [1 - Loss (1+Mass)] avoids cancellation near |Q|=1.
        const double Intrinsic = X * X * Z1 + Y * Y * Z2;
        const double InPlane2 = Dot(Transverse, Transverse);
        const double Budget = Deficit * (1.0 - Loss * (1.0 + Mass)) / (Mass * Mass);
        const double NeutralOrbit = std::sqrt(1.0 - InPlane2) - Intrinsic;
        const double ChargedOrbit = std::sqrt(Budget - InPlane2) - Intrinsic;
        const double Fraction = (NeutralSpin - Intrinsic) / NeutralOrbit;

        // Charge dependence estimated from arXiv:2104.06978, Figs. 14-15, and 2309.04368, Fig. 1.
        const double Correction = 0.16 * (Q2 + Variance) - 0.5 * Q2 * Q2;
        const double Axial = Intrinsic + ChargedOrbit * Fraction * (1.0 + Correction * (1.0 - Fraction));
        return {Mass, Normal * Axial + Transverse};
    }
}
