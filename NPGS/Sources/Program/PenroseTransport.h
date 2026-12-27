#pragma once
#include "PenroseDiagram.h"
#include "GeodesicTrace.h"
#include <array>
#include <functional>

namespace Npgs { namespace Penrose {

inline int Mod3(std::int64_t n) { return int((n%3+3)%3); }
inline double DiagramPeriod(const Model& m)
{ return m.Kind==Geometry::TwoSimpleHorizons ? 12.0 :
         m.Kind==Geometry::DoubleHorizon ? 6.0 : 0.0; }
inline double DiagramBottom(const Model& m)
{ return m.Kind==Geometry::TwoSimpleHorizons ? -3.0 : -1.0; }
// The cut is along II's upper null edges, not through the middle of a block.
// All returned coordinates are still (X,T); CutCoordinate is only for clipping.
inline double CutCoordinate(const Model& m,double x,double t)
{ return m.Kind==Geometry::TwoSimpleHorizons ? t+std::abs(x) : t-x; }
inline double PeriodicT(const Model& m,double t,double x=0.0)
{
    const double period=DiagramPeriod(m), low=DiagramBottom(m);
    if (!(period>0.0)) return t;
    return t-period*std::floor((CutCoordinate(m,x,t)-low)/period);
}
struct Segment2 { double X0,T0,X1,T1; };
inline std::vector<std::array<double,2>> PeriodicPointCopies(const Model& m,double x,double t)
{
    if(!std::isfinite(x)||!std::isfinite(t))return {};
    const double shown=PeriodicT(m,t,x),period=DiagramPeriod(m);
    std::vector<std::array<double,2>> out={{{x,shown}}};
    if(period>0.0)
    {
        const double w=CutCoordinate(m,x,shown),low=DiagramBottom(m);
        const double tol=32*std::numeric_limits<double>::epsilon()*(1.0+std::abs(w));
        if(std::abs(w-low)<=tol)out.push_back({x,shown+period});
        else if(std::abs(w-low-period)<=tol)out.push_back({x,shown-period});
    }
    return out;
}
// Clip translated copies along the identified null edges. Never draw a line
// between independently wrapped endpoints (the source of false long chords).
inline std::vector<Segment2> PeriodicSegments(const Model& m,double x0,double t0,double x1,double t1)
{
    std::vector<Segment2> out;
    if (!std::isfinite(x0)||!std::isfinite(t0)||!std::isfinite(x1)||!std::isfinite(t1)) return out;
    const double period=DiagramPeriod(m), low=DiagramBottom(m);
    if (!(period>0.0)) {out.push_back({x0,t0,x1,t1});return out;}
    // A line crossing X=0 needs two linear clipping problems for |X|.
    if(m.Kind==Geometry::TwoSimpleHorizons && x0*x1<0.0)
    {
        const double u=-x0/(x1-x0),tm=t0+(t1-t0)*u;
        out=PeriodicSegments(m,x0,t0,0.0,tm);
        const auto b=PeriodicSegments(m,0.0,tm,x1,t1);
        out.insert(out.end(),b.begin(),b.end());return out;
    }
    double w0=CutCoordinate(m,x0,t0),w1=CutCoordinate(m,x1,t1);
    const double base=std::floor((std::min(w0,w1)-low)/period)*period;
    t0-=base;t1-=base;w0-=base;w1-=base;
    const double high=low+period;
    const auto first=static_cast<long long>(std::ceil((low-std::max(w0,w1))/period));
    const auto last=static_cast<long long>(std::floor((high-std::min(w0,w1))/period));
    if(last-first>8) return out; // a missing multi-block segment is not fabricated
    for(auto k=first;k<=last;++k)
    {
        const double a=w0+double(k)*period,b=w1+double(k)*period;
        double u=0.0,v=1.0;
        if(a==b) {if(a<low||a>=high)continue;}
        else {double s=(low-a)/(b-a),e=(high-a)/(b-a);if(s>e)std::swap(s,e);
              u=std::max(0.0,s);v=std::min(1.0,e);if(v<=u)continue;}
        out.push_back({x0+(x1-x0)*u,t0+double(k)*period+(t1-t0)*u,
                       x0+(x1-x0)*v,t0+double(k)*period+(t1-t0)*v});
    }
    return out;
}

namespace Detail {
using Polynomial=std::vector<long double>;
inline long double Evaluate(const Polynomial& p,long double s)
{ long double x=0.0L; for(auto i=p.rbegin();i!=p.rend();++i)x=x*s+*i;return x; }
inline void UniqueRoots(std::vector<long double>& roots)
{
    std::sort(roots.begin(),roots.end());
    roots.erase(std::unique(roots.begin(),roots.end(),[](long double a,long double b)
        {return std::abs(a-b)<=32*std::numeric_limits<long double>::epsilon();}),roots.end());
}
// Isolate roots between derivative roots: degree <=6, no fixed sampling grid.
// Tangencies are retained here; the transport distinguishes touch vs crossing.
inline std::vector<long double> Roots(Polynomial p)
{
    while(p.size()>1 && p.back()==0.0L)p.pop_back();
    if(p.size()<=1)return {};
    // Bernstein convex-hull bound on [0,1]: most remote horizons are skipped
    // without derivative recursion. This changes cost, not root locations.
    const std::size_t degree=p.size()-1;
    long double minimum=std::numeric_limits<long double>::infinity(),maximum=-minimum;
    for(std::size_t k=0;k<=degree;++k)
    {
        long double value=p[0],ratio=1.0L;
        for(std::size_t j=1;j<=k;++j)
        {ratio*=static_cast<long double>(k-j+1)/static_cast<long double>(degree-j+1);value+=ratio*p[j];}
        minimum=std::min(minimum,value);maximum=std::max(maximum,value);
    }
    long double boundScale=0.0L;for(auto c:p)boundScale+=std::abs(c);
    const long double roundoff=64*std::numeric_limits<long double>::epsilon()*boundScale;
    if(minimum>roundoff || maximum<-roundoff)return {};
    if(p.size()==2)
    {long double s=-p[0]/p[1];return s>=0.0L&&s<=1.0L?std::vector<long double>{s}:std::vector<long double>{};}
    Polynomial d(p.size()-1);
    for(std::size_t i=1;i<p.size();++i)d[i-1]=i*p[i];
    auto critical=Roots(d);critical.push_back(0.0L);critical.push_back(1.0L);UniqueRoots(critical);
    long double norm=0;for(auto c:p)norm+=std::abs(c);
    const long double tolerance=32*std::numeric_limits<long double>::epsilon()*norm;
    std::vector<long double> result;
    for(auto s:critical)if(std::abs(Evaluate(p,s))<=tolerance)result.push_back(s);
    for(std::size_t i=1;i<critical.size();++i)
    {
        auto lo=critical[i-1],hi=critical[i];auto a=Evaluate(p,lo),b=Evaluate(p,hi);
        if(a==0||b==0||std::signbit(a)==std::signbit(b))continue;
        for(int k=0;k<100;++k)
        {auto mid=lo+(hi-lo)*.5L;if(mid==lo||mid==hi)break;auto c=Evaluate(p,mid);
         if(c==0){lo=hi=mid;break;}if(std::signbit(c)==std::signbit(a)){lo=mid;a=c;}else hi=mid;}
        result.push_back(lo+(hi-lo)*.5L);
    }
    UniqueRoots(result);return result;
}
inline Polynomial HorizonPolynomial(const FGeodesicTraceEvent& e,double r)
{
    Polynomial p(7,0.0L);
    const long double rr=(long double)r*r,aa=(long double)e.A*e.A;
    // Multiply through denominators; valid for r!=0.
    const long double weight[3]={rr,rr+aa,rr};
    for(int k=0;k<3;++k)for(int i=0;i<4;++i)for(int j=0;j<4;++j)
        p[i+j]+=weight[k]*(long double)e.Position[k][i]*e.Position[k][j];
    p[0]-=rr*(rr+aa);return p;
}
inline Cell Cross(const Model& m,Cell c,Clock clock,double horizon)
{
    const bool ingoing=clock==Clock::IngoingKS;
    if(m.Kind==Geometry::DoubleHorizon)
    {
        const bool exterior=m.CellBand(c)==Band::Exterior;
        if(ingoing)c.Q+=exterior?1:-1;else c.P+=exterior?-1:1;
        return c;
    }
    auto& axis=ingoing?c.Q:c.P;
    const bool high=horizon==m.RMinus; // H(+infinity) at inner horizon
    const bool upper=high?!Odd(axis):Odd(axis);
    axis+=upper?1:-1;return c;
}
} // namespace Detail

struct Session
{
    State Plot;
    Sample Current;
    bool HasCurrent=false, Faulted=false, Geodesic=false, AwaitingValidInitial=false;
    std::uint64_t ResetID=0;
    std::size_t AcceptedSteps=0, ChartChanges=0, HorizonCrossings=0;
    int SceneUniverse=0;
    std::int64_t ExpectedIndex=0;
    std::string Status="Waiting for the simulation.";

    void Fail(const char* text)
    {
        Faulted=true;Plot.HasAnchor=false;Plot.Message=text;Status=text;
        // Keep accepted history for diagnosis; never draw a guessed continuation.
    }
    Sample Make(const Model& m,const std::array<double,4>& x,double sign,bool outgoing,
                double wall,int causal) const
    {
        Sample s;s.X=x[0];s.Y=x[1];s.Z=x[2];s.Time=x[3];s.WallTime=wall;
        s.TimeKind=outgoing?Clock::OutgoingKS:Clock::IngoingKS;
        s.R=SignedRadius(s.X,s.Y,s.Z,m.A,sign);s.CausalSign=causal;s.ResetSerial=ResetID;
        return s;
    }
    Region DefaultAnchor(const Model& m,const Sample& s) const
    {
        const auto band=m.RadialBand(s.R);
        if(m.Kind==Geometry::NoHorizon)return Region::Naked;
        if(m.Kind==Geometry::DoubleHorizon)
            return band==Band::Interior?Region::ExtremeInterior:Region::ExtremeExterior;
        if(band==Band::Interior)return Region::III;
        if(band==Band::Between)return s.TimeKind==Clock::OutgoingKS?Region::IV:Region::II;
        return Region::I;
    }
    void Reset(const Model& m,Sample s,int index,bool geodesic)
    {
        ++ResetID;Faulted=false;AwaitingValidInitial=false;Geodesic=geodesic;SceneUniverse=Mod3(index);
        AcceptedSteps=ChartChanges=HorizonCrossings=0;
        s.ResetSerial=ResetID;s.UniverseIndex=SceneUniverse;s.HasAtlasCell=false;
        ExpectedIndex=m.Kind==Geometry::NoHorizon?0:SceneUniverse;
        Plot.Clear();Plot.Physics=m;Plot.HasModel=true;
        Plot.AllowRegularKSInference=false;
        if(!m.Valid()||!m.ValidRadius(s.R)||!std::isfinite(s.Time))
        {Current=s;HasCurrent=true;AwaitingValidInitial=true;Fail("Waiting for a valid nonsingular initial event.");return;}
        const Region initial=DefaultAnchor(m,s); // declared reset convention only
        if(!Plot.Anchor(m,s,initial)) {Current=s;HasCurrent=true;Fail("Choose a valid initial atlas block.");return;}
        Current=s;Current.HasAtlasCell=true;Current.AtlasCell=Plot.CurrentCell;
        HasCurrent=true;Status="Accepted substeps / 3-cycle quotient";
        Plot.Previous=Current;
        Plot.LastWallTime=s.WallTime;
        Plot.Message="Initial KS-sheet convention; re-anchor controls can change the starting branch.";
    }
    void Reanchor(Region r)
    {
        if(!HasCurrent)return;
        Sample s=Current;s.UniverseIndex=Mod3(s.UniverseIndex);s.ResetSerial=++ResetID;
        if(Plot.Anchor(Plot.Physics,s,r))
        {ExpectedIndex=Plot.Physics.Kind==Geometry::NoHorizon?0:s.UniverseIndex;Faulted=false;Current=s;Current.HasAtlasCell=true;Current.AtlasCell=Plot.CurrentCell;Status="Explicitly re-anchored.";}
    }
    void Append(const Model& m,Sample s,Cell cell)
    {
        s.ResetSerial=ResetID;s.UniverseIndex=m.Index(cell);s.AtlasCell=cell;s.HasAtlasCell=true;
        Plot.Push(m,s);Current=s;HasCurrent=true;
        if(!Plot.HasAnchor)Fail("Trace cell/radius inconsistency; no continuation fabricated.");
    }
    void Observe(const FGeodesicTraceEvent& e,double wall,int sceneIndex)
    {
        const Model m=Model::ForSheet(e.A,e.Q2,e.StartSign);
        const auto start=e.At(0.0);
        if(e.Kind==FGeodesicTraceEvent::EKind::Reset||!HasCurrent||!Plot.HasModel||
           !Plot.Physics.Same(m)||!Geodesic)
        {
            Reset(m,Make(m,e.Kind==FGeodesicTraceEvent::EKind::Reset?e.End:start,
                         e.StartSign,e.StartOutgoing,wall,e.CausalSign),sceneIndex,true);
            if(e.Kind==FGeodesicTraceEvent::EKind::Reset)return;
        }
        if(Faulted)return;
        const auto clock=e.StartOutgoing?Clock::OutgoingKS:Clock::IngoingKS;
        if(e.Kind==FGeodesicTraceEvent::EKind::ChartChange)
        {
            Sample before=Make(m,start,e.StartSign,e.StartOutgoing,wall,e.CausalSign);
            Sample after=Make(m,e.End,e.EndSign,e.EndOutgoing,wall,e.CausalSign);
            const auto cell=Plot.CurrentCell;
            const auto a=m.ProjectKS(cell,before.R,before.Time,e.StartOutgoing,Plot.RollingTime);
            const auto b=m.ProjectKS(cell,after.R,after.Time,e.EndOutgoing,Plot.RollingTime);
            if(!a.Valid()||!b.Valid()||std::abs(a.X()-b.X())+std::abs(a.T()-b.T())>2e-7)
            {Fail("KS switch changed the projected event; check coordinate precision.");return;}
            // A chart change is NOT a physical displacement or a new region.
            Plot.Previous=after;Plot.Previous.ResetSerial=ResetID;
            Append(m,after,cell);++ChartChanges;return;
        }
        if(e.Kind!=FGeodesicTraceEvent::EKind::AcceptedStep)return;
        ++AcceptedSteps;
        ExpectedIndex+=e.UniverseDelta;
        struct Knot{long double S; int Type; double Radius;};
        // Type 0: ordinary dense sample; 1: disk; 2: horizon.
        std::vector<Knot> knots={{0,0,0},{.25L,0,0},{.5L,0,0},{.75L,0,0},{1,0,0}};
        const bool rotating=m.A!=0.0;
        if(rotating)
        {
            Detail::Polynomial y(4);for(int i=0;i<4;++i)y[i]=e.Position[1][i];
            for(auto t:Detail::Roots(y))
            {
                const auto x=e.At(double(t));
                if((long double)x[0]*x[0]+(long double)x[2]*x[2]<(long double)m.A*m.A)
                    knots.push_back({t,1,0.0});
            }
        }
        if(!rotating)
        {
            Detail::Polynomial norm2(7,0.0L);
            for(int component=0;component<3;++component)for(int i=0;i<4;++i)for(int j=0;j<4;++j)
                norm2[i+j]+=(long double)e.Position[component][i]*e.Position[component][j];
            for(auto t:Detail::Roots(norm2))knots.push_back({t,3,0.0});
        }
        if(m.Kind!=Geometry::NoHorizon)
        {
            std::vector<double> horizons={m.RPlus};
            if(m.Kind==Geometry::TwoSimpleHorizons && m.RMinus!=m.RPlus &&
               (m.RMinus!=0.0 || rotating))horizons.push_back(m.RMinus);
            for(double r:horizons)
            {
                if(r==0.0)continue; // r=0 rotating horizon is handled by disk knots
                for(auto t:Detail::Roots(Detail::HorizonPolynomial(e,r)))knots.push_back({t,2,r});
            }
        }
        std::stable_sort(knots.begin(),knots.end(),[](const Knot&a,const Knot&b)
            {return a.S<b.S||(a.S==b.S && a.Type<b.Type);});
        // Determine radial bands on open intervals. This handles multiple
        // horizon crossings and turning points inside ONE accepted substep.
        double sign=e.StartSign;
        for(std::size_t k=0;k<knots.size();++k)
        {
            const auto& knot=knots[k];const double s=double(knot.S);
            if(s<0.0||s>1.0)continue;
            if(knot.Type==3){Fail("Spherical r=0 is a singular boundary, not a traversable seam.");return;}
            auto x=e.At(s);Sample sample=Make(m,x,sign,e.StartOutgoing,wall,e.CausalSign);
            if(knot.Type==0)
            {
                // Exact endpoint-on-horizon is resolved by adjacent interval events.
                if(!m.CellFits(Plot.CurrentCell,sample.R,m.Index(Plot.CurrentCell)))
                {
                    const double margin=128*std::numeric_limits<double>::epsilon()*std::max(1.0,std::abs(sample.R));
                    if(std::abs(sample.R-m.RPlus)<=margin)sample.R=m.RPlus;
                    else if(m.Kind==Geometry::TwoSimpleHorizons&&std::abs(sample.R-m.RMinus)<=margin)sample.R=m.RMinus;
                    else {Fail("Unresolved dense-path crossing; no guessed line.");return;}
                }
                Append(m,sample,Plot.CurrentCell);if(Faulted)return;
                continue;
            }
            long double lo=0,hi=1;
            for(std::size_t j=k;j>0;--j)if(knots[j-1].Type!=0 && knots[j-1].S<knot.S){lo=knots[j-1].S;break;}
            for(std::size_t j=k+1;j<knots.size();++j)if(knots[j].Type!=0 && knots[j].S>knot.S){hi=knots[j].S;break;}
            const auto left=e.At(double((lo+knot.S)*.5L));
            const auto right=e.At(double((hi+knot.S)*.5L));
            if(knot.Type==1)
            {
                const bool crossing=(left[1]<0)!=(right[1]<0);
                sample.R=0.0;Append(m,sample,Plot.CurrentCell);
                if(crossing && s>0 && s<1)sign=-sign;
                if(m.Kind==Geometry::TwoSimpleHorizons&&m.RMinus==0.0&&crossing)
                {
                    const Cell next=Detail::Cross(m,Plot.CurrentCell,clock,0.0);
                    Append(m,sample,next);++HorizonCrossings;
                }
                if(Faulted)return;
                continue;
            }
            if((sign<0)!=(knot.Radius<0))continue; // other sheet of same ellipsoid
            const double rr=SignedRadius(right[0],right[1],right[2],m.A,sign);
            sample.R=knot.Radius;
            const auto old=Plot.CurrentCell;
            Append(m,sample,old);if(Faulted)return;
            if(s<1.0 && !m.CellFits(old,rr,m.Index(old)))
            {
                const Cell next=Detail::Cross(m,old,clock,knot.Radius);
                // For a root at the start, cross only when leaving the retained cell.
                if(!m.CellFits(old,rr,m.Index(old)))
                {
                    if(!m.CellFits(next,rr,m.Index(next)))
                    {Fail("Horizon event does not lead to an adjacent atlas cell.");return;}
                    Append(m,sample,next);++HorizonCrossings;
                }
            }
            if(Faulted)return;
        }
        if((sign<0)!=(e.EndSign<0))
        {Fail("Dense disk crossings disagree with the integrator sheet sign.");return;}
        // Exactly-on-boundary endpoints are counted by the integrator convention
        // and resolved on the next substep; allow that one pending boundary.
        if(m.Index(Plot.CurrentCell)!=ExpectedIndex && m.RadialBand(Current.R)!=Band::Horizon)
        {Fail("Substep atlas/index mismatch: upstream crossing count differs.");return;}
        Status="Accepted Gauss substeps; ordered horizon and KS events.";
    }
    // Navigation supplies a KS event and its sheet each frame, without an integrator trail.
    void LocateCamera(const Model& m, Sample s, int index)
    {
        Region region = DefaultAnchor(m, s);
        if (m.Kind == Geometry::TwoSimpleHorizons && s.R == m.RMinus)
            region = s.TimeKind == Clock::OutgoingKS ? Region::IV : Region::II;
        const auto cell = m.MakeCell(region, Mod3(index));
        if (Geodesic || !Plot.HasModel || !Plot.Physics.Same(m))
        {
            Plot.Clear();
            Plot.Physics = m;
            Plot.HasModel = true;
            Geodesic = false;
        }
        SceneUniverse = Mod3(index);
        s.UniverseIndex = SceneUniverse;
        s.AtlasCell = cell;
        s.HasAtlasCell = m.Valid() && m.CellFits(cell, s.R, SceneUniverse) && std::isfinite(s.Time);
        Plot.HasAnchor = s.HasAtlasCell;
        Plot.CurrentCell = cell;
        if (Plot.FollowTime) Plot.RollingTime = s.Time;
        Current = s;
        HasCurrent = true;
        Faulted = !s.HasAtlasCell;
    }

    void Snapshot(const Model& m,Sample s,int index,bool geodesic)
    {
        SceneUniverse=Mod3(index);
        if(!HasCurrent||!Plot.HasModel||!m.Same(Plot.Physics)||geodesic!=Geodesic||
           (AwaitingValidInitial&&m.ValidRadius(s.R)&&std::isfinite(s.Time)))
            Reset(m,s,index,geodesic);
        if(Faulted)
        {
            // Keep the live event available for an explicit re-anchor. Keeping
            // only the last accepted point would make recovery impossible.
            s.UniverseIndex=Mod3(index);s.ResetSerial=ResetID;s.HasAtlasCell=false;
            Current=s;HasCurrent=true;return;
        }
        if(geodesic)
        {
            // No frame-level crossing inference. All motion must already be traced.
            if(!m.CellFits(Plot.CurrentCell,s.R,m.Index(Plot.CurrentCell)))
            {Fail("Missing numerical trace events before frame snapshot.");return;}
            Append(m,s,Plot.CurrentCell);
        }
        else
        {
            // Free-camera time is BL, not a horizon-regular KS time.
            if(!m.CellFits(Plot.CurrentCell,s.R,m.Index(Plot.CurrentCell)))
            {Fail("Free BL camera crossed a horizon: re-anchor this discontinuous path.");return;}
            Append(m,s,Plot.CurrentCell);
        }
        Plot.UpdateRolling(Current);
    }
};
} } // namespace Npgs::Penrose
