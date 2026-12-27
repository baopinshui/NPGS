#pragma once
// Mathematical two-dimensional Carter/Penrose atlas and recorded-path lift.
// Metric: ds^2 = -F(r) dt^2 + dr^2/F(r), F=Delta/(r*r+a*a).
// This is the Kerr-Newman SYMMETRY-AXIS metric, not a causal projection of
// arbitrary four-dimensional Kerr-Newman motion. See README_Penrose.md.
// C++17; no ImGui, GLM, Vulkan, or application dependencies.

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <deque>
#include <limits>
#include <string>
#include <vector>

namespace Npgs { namespace Penrose {

constexpr double Pi = 3.1415926535897932384626433832795;
constexpr double Inf = std::numeric_limits<double>::infinity();
constexpr double NaN = std::numeric_limits<double>::quiet_NaN();

enum class Geometry { TwoSimpleHorizons, DoubleHorizon, NoHorizon };
enum class Band { Exterior, Between, Interior, Horizon, Invalid };
enum class Clock { BoyerLindquist, IngoingKS, OutgoingKS };
enum class Region { I, IPrime, II, III, IIIPrime, IV, ExtremeExterior, ExtremeInterior, Naked };

inline bool Odd(std::int64_t n) { return n % 2 != 0; }
inline double SmoothStep(double x)
{
    // C-infinity step, flat at both endpoints (not an empirical projection).
    if (x <= 0.0) return 0.0;
    if (x >= 1.0) return 1.0;
    const double z = 1.0 / x - 1.0 / (1.0 - x);
    if (z >= 0.0) { const double e = std::exp(-z); return e / (1.0 + e); }
    return 1.0 / (1.0 + std::exp(z));
}

struct Cell
{
    std::int64_t P = 0, Q = 0; // integer lower bounds of the two null intervals
    bool operator==(const Cell& b) const { return P == b.P && Q == b.Q; }
    bool operator!=(const Cell& b) const { return !(*this == b); }
};

struct Point
{
    Cell Block;
    double P = NaN, Q = NaN; // fractional null coordinates, BEFORE screen conversion
    bool Valid() const { return std::isfinite(P) && std::isfinite(Q); }
    double X() const { return double(Block.P - Block.Q) + P - Q; }
    double T(std::int64_t origin = 0) const
    { return double(Block.P + Block.Q - origin) + P + Q - 1.0; }
};

struct Model
{
    double M = 0.5, A = 0.0, Q2 = 0.0, Disc = 0.25;
    double RPlus = 1.0, RMinus = 0.0, KPlus = 0.5, KMinus = 0.5;
    Geometry Kind = Geometry::TwoSimpleHorizons;
    bool NegativeSphere = false;

    Model() = default;
    Model(double m, double a, double q2) : M(m), A(a), Q2(q2)
    {
        Disc = M * M - A * A - Q2;
        // Deliberately no arbitrary 1e-5/1e-6 "extremal" band.
        Kind = Disc > 0.0 ? Geometry::TwoSimpleHorizons :
               Disc < 0.0 ? Geometry::NoHorizon : Geometry::DoubleHorizon;
        if (Kind == Geometry::TwoSimpleHorizons)
        {
            const double d = std::sqrt(Disc);
            RPlus = M + d;
            // Avoid cancellation for small inner horizons.
            RMinus = (A * A + Q2) / RPlus;
            KPlus = d / (RPlus * RPlus + A * A);
            const double den = RMinus * RMinus + A * A;
            // Schwarzschild's r=0 is a singularity, NOT an inner horizon.
            KMinus = den > 0.0 ? d / den : KPlus;
        }
        else RPlus = RMinus = M;
    }

    static Model ForSheet(double a,double q2,double sheet)
    {
        Model m(0.5,a,q2);
        m.NegativeSphere=a==0.0 && sheet<0.0;
        // 球对称的两侧被 r=0 奇点隔开；负侧只保留自身可到达的视界。
        if(m.NegativeSphere && q2>=0.0)m.Kind=Geometry::NoHorizon;
        return m;
    }

    bool Valid() const
    { return M > 0.0 && std::isfinite(M) && std::isfinite(A) && std::isfinite(Q2); }
    bool Same(const Model& b) const
    { return M == b.M && A == b.A && Q2 == b.Q2 && NegativeSphere == b.NegativeSphere; }
    bool Spherical() const { return A == 0.0; }
    bool HasAccessibleInnerBlock() const
    { return NegativeSphere || !Spherical() || (Kind != Geometry::NoHorizon && RMinus > 0.0); }
    bool ValidRadius(double r) const
    { return std::isfinite(r) && (!Spherical() || (NegativeSphere?r<0.0:r>0.0)); }
    double F(double r) const
    {
        const double x = r - M;
        return (x * x - Disc) / (r * r + A * A);
    }
    Band RadialBand(double r) const
    {
        if (!ValidRadius(r)) return Band::Invalid;
        if (Kind == Geometry::NoHorizon) return Band::Exterior;
        if (r == RPlus || (Kind == Geometry::TwoSimpleHorizons && r == RMinus))
            return Band::Horizon;
        if (r > RPlus) return Band::Exterior;
        if (Kind == Geometry::TwoSimpleHorizons && r > RMinus) return Band::Between;
        return Band::Interior;
    }

    // J=r_*-r, using the same additive convention as the uploaded KS<->BL
    // conversion: J=M log|Delta| + (2M^2-Q2)/(2sqrt(D)) log|(r-r+)/(r-r-)|.
    // All input coordinates are already dimensionless, normalized by Rs.
    double J(double r) const
    {
        const long double m = M, a = A, q2 = Q2;
        const long double x = (long double)r - m;
        if (Disc > 0.0)
        {
            if (r == RPlus) return -Inf;
            if (r == RMinus)
            {
                if (RMinus * RMinus + A * A > 0.0) return Inf;
                // Schwarzschild removable 0*log(0) in the primitive.
                return double(2.0L * m * std::log(std::abs((long double)r - 2.0L*m)));
            }
            const long double d = std::sqrt((long double)Disc);
            const long double dp = (long double)r - (long double)RPlus;
            const long double dm = (long double)r - (long double)RMinus;
            // Outside the interval, log1p prevents cancellation of the logs
            // as the two horizons approach each other.
            long double ratio;
            const long double gap = (long double)RPlus - (long double)RMinus;
            if (dp > 0.0L) ratio = std::log1p(-gap / dm);
            else if (dm < 0.0L) ratio = std::log1p(gap / (-dm));
            else ratio = std::log(std::abs(dp)) - std::log(std::abs(dm));
            return double(m * (std::log(std::abs(dp)) + std::log(std::abs(dm))) +
                          (2.0L*m*m-q2) / (2.0L*d) * ratio);
        }
        if (Disc == 0.0)
        {
            if (x == 0.0L) return NaN; // choose the one-sided limit using a Cell
            return double(2.0L*m*std::log(std::abs(x)) - (m*m+a*a)/x);
        }
        const long double d = std::sqrt(-(long double)Disc);
        return double(m * std::log(x*x+d*d) +
                      (2.0L*m*m-q2)/d * std::atan(x/d));
    }
    double RStar(double r) const { return r + J(r); }

    // Inverse of H for the nonextremal atlas. This is an explicit monotone
    // function, with the correct *different* logarithmic residues at 0 and 1.
    // Related construction: Soltani, arXiv:2307.11026, equations (28)-(36).
    double SimpleNullInverse(double h) const
    {
        if (h <= 0.0) return -Inf;
        if (h >= 1.0) return Inf;
        const double g = SmoothStep(h);
        // A coordinate-scale choice, not a radial projection correction. The
        // extra term is monotone and flat at either end; it leaves the
        // logarithmic residues and smooth horizon gluing unchanged.
        const double stretch=2.0*M;
        return (1.0-g)*std::log(h)/KPlus - g*std::log1p(-h)/KMinus +
               stretch*(2.0*g-1.0);
    }
    double ExtremeNullInverse(double h) const
    {
        if (h <= 0.0) return -Inf;
        if (h >= 1.0) return Inf;
        // Exact generalized-Kruskal tail based on r_*, retaining the log term
        // as well as the double pole. A bare kappa=0 exponential is invalid.
        const double ell = 0.25*M;
        const double g = SmoothStep((h-0.25)/0.5);
        // Evaluate in x=r-M directly; do not subtract nearby radii.
        auto starAtX = [&](double x)
        { return M+x+2.0*M*std::log(std::abs(x))-(M*M+A*A)/x; };
        if (g == 0.0) return -2.0*starAtX(-ell*h);
        if (g == 1.0) return -2.0*starAtX(ell*(1.0-h));
        return -2.0*((1.0-g)*starAtX(-ell*h)+g*starAtX(ell*(1.0-h)));
    }
    double NullInverse(double h) const
    {
        if (Kind == Geometry::TwoSimpleHorizons) return SimpleNullInverse(h);
        if (Kind == Geometry::DoubleHorizon) return ExtremeNullInverse(h);
        if (h <= 0.0) return -Inf;
        if (h >= 1.0) return Inf;
        return 4.0*M*std::tan(Pi*(h-0.5));
    }
    double H(double s) const
    {
        if (std::isnan(s)) return NaN;
        if (s == -Inf) return 0.0;
        if (s == Inf) return 1.0;
        if (Kind == Geometry::NoHorizon)
            return 0.5+std::atan(s/(4.0*M))/Pi;
        if (Kind == Geometry::TwoSimpleHorizons)
        {
            // In these tails the flat step is zero/one to double precision.
            // This also avoids a bisection floor when exp(k*s) is tiny.
            const double stretch=2.0*M;
            if (KPlus*(s+stretch) < -8.0) return std::exp(KPlus*(s+stretch));
            if (KMinus*(s-stretch) > 8.0) return -std::expm1(-KMinus*(s-stretch));
        }
        double lo = 0.0, hi = 1.0;
        for (int i=0; i<64; ++i)
        {
            const double mid = lo+(hi-lo)*0.5;
            if (mid == lo || mid == hi) break;
            if (NullInverse(mid) < s) lo = mid; else hi = mid;
        }
        return lo+(hi-lo)*0.5;
    }

    Band CellBand(Cell c) const
    {
        if (Kind == Geometry::NoHorizon)
            return c == Cell{0,0} ? Band::Exterior : Band::Invalid;
        if (Kind == Geometry::DoubleHorizon)
        {
            if (c.P == c.Q) return Band::Exterior;
            if (c.Q == c.P+1 && HasAccessibleInnerBlock()) return Band::Interior;
            return Band::Invalid;
        }
        if (std::abs(c.P-c.Q) > 1) return Band::Invalid;
        if (c.P == c.Q) return Band::Between;
        const auto hi = std::max(c.P,c.Q);
        if (!Odd(hi)) return NegativeSphere?Band::Invalid:Band::Exterior;
        return HasAccessibleInnerBlock() ? Band::Interior : Band::Invalid;
    }
    std::int64_t Index(Cell c) const
    {
        if (Kind == Geometry::NoHorizon) return 0;
        if (Kind == Geometry::DoubleHorizon) return c.Q;
        const auto hi = std::max(c.P,c.Q);
        return Odd(hi) ? (hi+1)/2 : hi/2;
    }
    Region CellRegion(Cell c) const
    {
        if (Kind == Geometry::NoHorizon) return Region::Naked;
        if (Kind == Geometry::DoubleHorizon)
            return c.P==c.Q ? Region::ExtremeExterior : Region::ExtremeInterior;
        if (c.P==c.Q) return Odd(c.P) ? Region::IV : Region::II;
        if (CellBand(c)==Band::Exterior) return c.P>c.Q ? Region::I : Region::IPrime;
        return c.P>c.Q ? Region::IIIPrime : Region::III;
    }
    Cell MakeCell(Region region, std::int64_t n) const
    {
        switch (region)
        {
        case Region::I: return {2*n,2*n-1};
        case Region::IPrime: return {2*n-1,2*n};
        case Region::II: return {2*n,2*n};
        case Region::III: return {2*n-2,2*n-1};
        case Region::IIIPrime: return {2*n-1,2*n-2};
        case Region::IV: return {2*n-1,2*n-1};
        case Region::ExtremeExterior: return {n,n};
        case Region::ExtremeInterior: return {n-1,n};
        case Region::Naked: return {0,0};
        }
        return {0,0};
    }
    bool CellFits(Cell c, double r, std::int64_t index) const
    {
        if (CellBand(c)==Band::Invalid) return false;
        if (Kind != Geometry::NoHorizon && Index(c)!=index) return false;
        const Band b = RadialBand(r), cb = CellBand(c);
        if (b==Band::Horizon)
        {
            if (Kind==Geometry::DoubleHorizon) return true;
            return r==RPlus ? cb!=Band::Interior : cb!=Band::Exterior;
        }
        return b==cb;
    }
    bool AllowedStar(Band b, double s) const
    {
        if (!Spherical()) return true;
        const double z = RStar(0.0);
        if(NegativeSphere)
            return Kind==Geometry::NoHorizon ? s<=z : b!=Band::Between || s>=z;
        if (Kind==Geometry::NoHorizon || b==Band::Interior) return s >= z;
        if (b==Band::Between && !HasAccessibleInnerBlock()) return s <= z;
        return true;
    }
    std::int64_t ViewOrigin(std::int64_t index) const
    { return Kind==Geometry::TwoSimpleHorizons ? 4*index :
             Kind==Geometry::DoubleHorizon ? 2*index : 0; }

    // s=r_* on an exactly represented horizon needs a one-sided limit.
    double StarInCell(double r, Cell c) const
    {
        if (Kind==Geometry::DoubleHorizon && r==M)
            return CellBand(c)==Band::Exterior ? -Inf : Inf;
        return RStar(r);
    }
    Point FromBase(Cell c, double p, double q) const
    {
        if (Kind==Geometry::TwoSimpleHorizons)
            return {c, Odd(c.P)?1.0-p:p, Odd(c.Q)?1.0-q:q};
        return {c,p,q};
    }
    // v and minusU are ALREADY shifted by the SAME global Killing-time offset.
    Point ProjectNull(Cell c, double v, double minusU) const
    {
        if (Kind==Geometry::TwoSimpleHorizons) return FromBase(c,H(v),H(minusU));
        if (Kind==Geometry::DoubleHorizon) return {c,1.0-H(-v),H(-minusU)};
        return {c,H(v),H(-minusU)};
    }
    Point ProjectBL(Cell c, double r, double t, double shift=0.0) const
    {
        const double star = StarInCell(r,c);
        if (!std::isfinite(star)) return {c,NaN,NaN}; // BL does not label a regular horizon event
        return ProjectNull(c,(t-shift)+star,-(t-shift)+star);
    }
    Point ProjectKS(Cell c, double r, double tKS, bool outgoing, double shift=0.0) const
    {
        const double star=StarInCell(r,c);
        // Never construct t_BL first and then subtract r_* near a horizon.
        // Ingoing: v=tKS+r. Outgoing: u=tKS-r.
        if (outgoing)
        {
            const double u=tKS-r-shift;
            return ProjectNull(c,u+2.0*star,-u);
        }
        const double v=tKS+r-shift;
        return ProjectNull(c,v,2.0*star-v);
    }
};

inline const char* RegionName(Region r)
{
    switch(r)
    {
    case Region::I: return "I"; case Region::IPrime: return "I'";
    case Region::II: return "II"; case Region::III: return "III";
    case Region::IIIPrime: return "III'"; case Region::IV: return "IV";
    case Region::ExtremeExterior: return "Exterior";
    case Region::ExtremeInterior: return "Interior";
    case Region::Naked: return "No horizon";
    }
    return "?";
}

inline double SignedRadius(double x, double y, double z, double a, double sign)
{
    const long double aa=(long double)a*a;
    const long double b=(long double)x*x+(long double)y*y+(long double)z*z-aa;
    const long double c=aa*(long double)y*y;
    const long double d=std::sqrt(b*b+4.0L*c);
    // Rationalized quadratic root avoids cancellation in/near the disk.
    const long double r2=b>=0.0L ? (b+d)*0.5L :
                         c>0.0L ? (2.0L*c)/(d-b) : 0.0L;
    return (sign<0.0 ? -1.0:1.0)*double(std::sqrt(std::max(0.0L,r2)));
}

struct Sample
{
    double R=0.0, Time=0.0, WallTime=0.0;
    Clock TimeKind=Clock::IngoingKS;
    std::int64_t UniverseIndex=0;
    double X=0.0,Y=0.0,Z=0.0; // only used for a bounded coordinate-distance trail
    int CausalSign=-1; // display metadata only; NEVER selects a block
    std::uint64_t ResetSerial=0;
    bool HasAtlasCell=false;
    Cell AtlasCell;
};
struct Recorded
{
    Sample Raw;
    Cell AtlasCell;
    bool BreakBefore=true;
    double Distance=0.0;
};

inline Point ProjectSample(const Model& m, const Recorded& s, double shift)
{
    if (s.Raw.TimeKind==Clock::BoyerLindquist)
        return m.ProjectBL(s.AtlasCell,s.Raw.R,s.Raw.Time,shift);
    return m.ProjectKS(s.AtlasCell,s.Raw.R,s.Raw.Time,
                       s.Raw.TimeKind==Clock::OutgoingKS,shift);
}

struct State
{
    Model Physics;
    bool HasModel=false, HasAnchor=false, FollowTime=true;
    // Compatibility mode is CONDITIONAL: each observed crossing must occur in
    // a single regular KS chart, with no hidden intermediate crossings.
    // For an unconditional lift, supply Sample.HasAtlasCell at each integrator
    // sample and call Push there, including reset/discontinuity serials.
    bool AllowRegularKSInference=true;
    bool UseAuthoritativeCell=false;
    Cell AuthoritativeCell;
    std::uint64_t ResetSerial=0;
    int AnchorChoice=0;
    double RollingTime=0.0, LastWallTime=NaN, Distance=0.0;
    double ViewCenterT=0.0;
    bool ViewReady=false;
    double GridTimeStep=4.0, ResponseSeconds=0.25;
    std::size_t MaxSamples=8192;
    double MaxTrailDistance=600.0;
    Cell CurrentCell;
    Sample Previous;
    std::deque<Recorded> History;
    std::string Message="Select an atlas anchor; default is exterior I.";

    void Clear(const char* message="History cleared; atlas anchor required.")
    {
        HasAnchor=false; History.clear(); Distance=0.0;
        LastWallTime=NaN; RollingTime=0.0; ViewReady=false; Message=message;
    }
    bool Anchor(const Model& m, const Sample& s, Region region)
    {
        const Cell c=m.MakeCell(region,s.UniverseIndex);
        if (!m.CellFits(c,s.R,s.UniverseIndex))
        { Message="Anchor does not match r / index / geometry."; return false; }
        Clear(); Physics=m; HasModel=true; CurrentCell=c;
        AnchorChoice=static_cast<int>(region);
        Previous=s; HasAnchor=true;
        History.push_back({s,c,true,0.0});
        Message="Atlas anchored. KS-inferred transitions are conditional, not authoritative.";
        return true;
    }
    bool Adjacent(Cell a,Cell b) const
    { return std::abs(a.P-b.P)+std::abs(a.Q-b.Q)==1; }

    void Push(const Model& m,const Sample& s)
    {
        if (!m.Valid() || !m.ValidRadius(s.R) || !std::isfinite(s.Time))
        { Clear("Invalid/singular sample: no point fabricated."); return; }
        if (!HasModel || !Physics.Same(m))
        {
            Clear("Metric changed: old samples belong to a different spacetime.");
            Physics=m; HasModel=true;
        }
        if (HasAnchor && (s.ResetSerial!=Previous.ResetSerial ||
            ((s.TimeKind==Clock::BoyerLindquist)!=(Previous.TimeKind==Clock::BoyerLindquist))))
            Clear("Reset or camera mode changed: select a new atlas anchor.");

        if (!HasAnchor)
        {
            if (s.HasAtlasCell && m.CellFits(s.AtlasCell,s.R,s.UniverseIndex))
            {
                CurrentCell=s.AtlasCell; HasAnchor=true; Previous=s;
                History.push_back({s,CurrentCell,true,Distance});
                Message="Authoritative atlas cell.";
            }
            // Do NOT infer a left/right branch from UniverseSign or IsOutgoing.
            return;
        }

        Cell next=CurrentCell;
        bool breakBefore=false;
        if (s.HasAtlasCell)
        {
            if (!m.CellFits(s.AtlasCell,s.R,s.UniverseIndex))
            { Clear("Authoritative cell conflicts with radius/index."); return; }
            next=s.AtlasCell;
            // Endpoints alone cannot reconstruct a multi-cell path.
            breakBefore=next!=CurrentCell && !Adjacent(CurrentCell,next);
            Message=breakBefore ? "Missing intermediate atlas events: segment omitted." :
                                 "Authoritative atlas cell.";
        }
        else if (!m.CellFits(CurrentCell,s.R,s.UniverseIndex))
        {
            if (!AllowRegularKSInference || s.TimeKind==Clock::BoyerLindquist ||
                s.TimeKind!=Previous.TimeKind)
            {
                Clear("Ambiguous crossing: supply atlas event or re-anchor; no guessed segment.");
                return;
            }
            std::vector<Cell> candidates;
            const Cell steps[4]={{CurrentCell.P-1,CurrentCell.Q},{CurrentCell.P+1,CurrentCell.Q},
                                 {CurrentCell.P,CurrentCell.Q-1},{CurrentCell.P,CurrentCell.Q+1}};
            for (Cell c:steps)
            {
                // A chart regular on this crossing identifies the divergent
                // null coordinate, NOT the causal character of the observer.
                const bool rightNullAxis=s.TimeKind==Clock::IngoingKS ? c.P==CurrentCell.P :
                                                                               c.Q==CurrentCell.Q;
                if (rightNullAxis && m.CellFits(c,s.R,s.UniverseIndex)) candidates.push_back(c);
            }
            if (candidates.size()!=1)
            {
                Clear("No unique adjacent block: missing crossing event / inconsistent index.");
                return;
            }
            next=candidates.front();
            Message="Crossing lifted using unchanged regular KS chart (conditional).";
        }
        CurrentCell=next;
        const double dx=s.X-Previous.X,dy=s.Y-Previous.Y,dz=s.Z-Previous.Z;
        Distance+=std::sqrt(dx*dx+dy*dy+dz*dz);
        // Time changes are samples too: a stationary observer has a worldline.
        const bool changed=History.empty() || s.R!=Previous.R || s.Time!=Previous.Time ||
            s.TimeKind!=Previous.TimeKind || s.CausalSign!=Previous.CausalSign ||
            next!=History.back().AtlasCell || breakBefore;
        if (changed) History.push_back({s,next,breakBefore,Distance});
        Previous=s;
        while (History.size()>MaxSamples || (History.size()>1 &&
               Distance-History.front().Distance>MaxTrailDistance)) History.pop_front();
    }

    void UpdateRolling(const Sample& s)
    {
        const double dt=std::isfinite(LastWallTime) ? std::max(0.0,s.WallTime-LastWallTime):0.0;
        LastWallTime=s.WallTime;
        if (!HasAnchor || !FollowTime) return;
        if (Physics.CellBand(CurrentCell)==Band::Between) return;
        // Do not chase divergent BL time near either horizon. The offset is
        // shared globally; this test only controls WHEN the global offset follows.
        if (!(Physics.F(s.R)>0.20)) return;
        double target=s.Time;
        if (s.TimeKind!=Clock::BoyerLindquist)
            target+=(s.TimeKind==Clock::OutgoingKS?1.0:-1.0)*Physics.J(s.R);
        if (!std::isfinite(target)) return;
        const double alpha=1.0-std::exp(-dt/std::max(0.001,ResponseSeconds));
        RollingTime+=alpha*(target-RollingTime);
    }
};

} } // namespace Npgs::Penrose
