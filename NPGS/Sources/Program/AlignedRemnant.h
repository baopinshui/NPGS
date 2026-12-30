#pragma once

namespace Npgs::World::Binary::Conic
{
    struct FAlignedRemnant
    {
        double MassFraction;
        double Spin;
    };

    // Jimenez-Forteza et al., arXiv:1611.00332v2, Eqs. (16), (28), LIGO-P1600270-v4.
    // Quasicircular uncharged BHs. Spins are signed along the initial orbital angular momentum.
    inline FAlignedRemnant FitAlignedRemnant(double MassFraction1, double Chi1, double Chi2)
    {
        const double MassFraction2 = 1.0 - MassFraction1;
        const double Eta = MassFraction1 * MassFraction2;
        const double Eta2 = Eta * Eta;
        const double Eta3 = Eta * Eta2;
        const double Spin = MassFraction1 * MassFraction1 * Chi1 + MassFraction2 * MassFraction2 * Chi2;
        const double S = Spin / (1.0 - 2.0 * Eta);
        const double DeltaChi = Chi1 - Chi2;
        const double Asymmetry = (MassFraction1 - MassFraction2) * DeltaChi;

        // The quadratics and cubics equal 1 at eta = 1/4. Keep that constraint explicit.
        auto Quadratic = [=](double A, double B) {
            return A + Eta * (B + Eta * (16.0 * (1.0 - A) - 4.0 * B));
        };
        auto Cubic = [=](double A, double B, double C) {
            return A + Eta * (B + Eta * (C + Eta * (64.0 * (1.0 - A) - 16.0 * B - 4.0 * C)));
        };

        const double E0 = Eta * (0.05719095841793663 + Eta * (0.5609904135313374 +
            Eta * (-0.84667563764404 + Eta * 3.145145224278187)));
        const double E1 = -0.346 * 0.2091189048177395 * Quadratic(1.8083565298668276, 15.738082204419655);
        const double E2 = -0.211 * 0.19709136361080587 * Quadratic(4.271313308472851, 0.0);
        const double E3 = -0.128 * 0.1588185739358418 * Quadratic(31.08987570280556, -243.6299258830685);
        const double E5 = -0.212 * 2.9852925538232014 * Quadratic(1.5673498395263061, -0.5808669012986468);
        const double EqualSpinLoss = E0 * (1.0 + S * (E1 + S * (E2 + S * E3))) / (1.0 + S * E5);
        const double UnequalSpinLoss =
            Asymmetry * Eta * (-0.09803730445895877 * Eta * (1.0 - 3.2283713377939134 * Eta)
                            - 0.01978238971523653 * S * (1.0 - 4.91667749015812 * Eta))
            + 0.01118530335431078 * Eta3 * DeltaChi * DeltaChi;

        const double L0 = Eta * (3.4641016151377546 + Eta * (5.24 * 3.8326341618708577
                          - 1.3 * 9.487364155598392 * Eta)) / (1.0 + 2.88 * 2.5134875145648374 * Eta);
        const double L1 = -0.194 * 1.0009563702914628 * Cubic(0.0, 4.409160174224525, 0.5118334706832706);
        const double L2 = 0.0851 * 0.7877509372255369 * Cubic(0.0, 8.77367320110712, -32.060648277652994);
        const double L3 = 0.00954 * 0.6540138407185817 * Cubic(0.0, 22.830033250479833, -153.83722669033995);
        const double L5 = -0.579 * 0.8396665722805308 * Cubic(1.8804718791591157, -4.770246856212403, 0.0);
        const double EqualSpinOrbit = L0 + S * (L1 + S * (L2 + S * L3)) / (1.0 + S * L5);
        const double UnequalSpinOrbit =
            Asymmetry * Eta2 * (0.3223660562764661 * (1.0 + 9.332575956437443 * Eta)
                              + 2.3170397514509933 * S * Eta * (1.0 - 3.2624649875884852 * Eta))
            - 0.059808322561702126 * Eta3 * DeltaChi * DeltaChi;

        return {1.0 - (EqualSpinLoss + UnequalSpinLoss), Spin + EqualSpinOrbit + UnequalSpinOrbit};
    }
}
