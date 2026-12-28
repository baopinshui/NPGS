#pragma once
// BL / radius-preserving de-dragged top view. Read-only consumer of the
// accepted Gauss position polynomials already supplied by the previous ZIP.
// Coordinates: (x,y,z,t), spin axis +y, positive azimuth atan2(-z,x).
#include "PenroseTransport.h"
#include "Engine/Shaders/BlackHole/SingleChart.h"
#include <array>
#include <deque>
#include <functional>
#include <utility>

namespace Npgs { namespace DebugOrbit {
using Vec4 = std::array<double,4>;
using Vec3 = std::array<double,3>;
constexpr double Pi = Penrose::Pi;
constexpr double NaN = Penrose::NaN;
inline bool Finite(const Vec4& v)
{ for (double x:v) if (!std::isfinite(x)) return false; return true; }
inline double Wrap(double x) { return std::remainder(x,2.0*Pi); }
inline int Sign(double x) { return std::signbit(x)?-1:1; }
inline double Norm3(const Vec3& v) { return std::hypot(std::hypot(v[0],v[1]),v[2]); }
inline double Separation(const Vec3& a,const Vec3& b)
{ return std::hypot(std::hypot(a[0]-b[0],a[1]-b[1]),a[2]-b[2]); }

struct Geometry
{
    double R=0, ChartR=0, CosTheta=1, SinTheta=0, Rho=0, Phi=0;
    double B=0, Sigma=0, Delta=0, Area=0, H=0, Omega=0, A=0;
    Vec3 GradR{};
    bool Valid=false, AngularValid=false;
};
inline Geometry At(const Penrose::Model& m,const Vec4& x,double sheet)
{
    Geometry g;g.A=m.A;
    if(!Finite(x)||!m.Valid())return g;
    g.R=Penrose::SignedRadius(x[0],x[1],x[2],m.A,sheet);
    // Absolute BL phase must use the SAME double-precision radius convention
    // as the engine's TransformKS. Keep the better-conditioned R above for
    // local geometry and the regular de-dragging integrand.
    const double aa=m.A*m.A;
    const double u=x[0]*x[0]+x[1]*x[1]+x[2]*x[2]-aa;
    const double v=4.0*aa*x[1]*x[1];
    const double r2=u>=0.0?0.5*(u+std::sqrt(u*u+v)):
        0.5*v/std::fmax(1e-20,std::sqrt(u*u+v)-u);
    g.ChartR=sheet*std::sqrt(std::fmax(r2,0.0));
    g.Rho=std::hypot(x[0],x[2]);g.Phi=std::atan2(-x[2],x[0]);
    g.B=g.R*g.R+m.A*m.A;
    if(!(g.B>0.0))return g;
    g.SinTheta=std::clamp(g.Rho/std::sqrt(g.B),0.0,1.0);
    if(std::abs(g.R)>1e-12*std::sqrt(g.B))g.CosTheta=std::clamp(x[1]/g.R,-1.0,1.0);
    else g.CosTheta=Sign(x[1])*Sign(sheet)*std::sqrt(std::max(0.0,1.0-g.SinTheta*g.SinTheta));
    g.Sigma=g.R*g.R+m.A*m.A*g.CosTheta*g.CosTheta;
    g.H=2*m.M*g.R-m.Q2;
    // Use the model's factored roots: exact endpoints retain exact zero.
    g.Delta=m.Kind==Penrose::Geometry::TwoSimpleHorizons?
        (g.R-m.RPlus)*(g.R-m.RMinus):
        m.Kind==Penrose::Geometry::DoubleHorizon?(g.R-m.M)*(g.R-m.M):
        (g.R-m.M)*(g.R-m.M)-m.Disc;
    g.Area=g.B*g.B-m.A*m.A*g.Delta*g.SinTheta*g.SinTheta;
    if(!(g.Sigma>0.0)||!std::isfinite(g.Area))return g;
    g.GradR={g.R*x[0]/g.Sigma,g.CosTheta*g.B/g.Sigma,g.R*x[2]/g.Sigma};
    g.Valid=std::isfinite(g.R);
    const double ascale=std::max(g.B*g.B,std::abs(m.A*m.A*g.Delta*g.SinTheta*g.SinTheta));
    g.AngularValid=std::abs(g.Area)>64*std::numeric_limits<double>::epsilon()*ascale;
    if(g.AngularValid)g.Omega=m.A*g.H/g.Area;
    return g;
}
inline double Radial(const Geometry& g,const Vec4& v)
{ return g.GradR[0]*v[0]+g.GradR[1]*v[1]+g.GradR[2]*v[2]; }
inline double Polar(const Geometry& g,const Vec4& x,const Vec4& v)
{
    if(!(g.Rho>0.0))return 0.0; // angular gauge at the axis is handled separately
    const double rhoDot=(x[0]*v[0]+x[2]*v[2])/g.Rho;
    return (std::sqrt(g.B)*g.CosTheta*rhoDot-g.R*g.SinTheta*v[1])/g.Sigma;
}
inline double Azimuth(const Geometry& g,const Vec4& x,const Vec4& v)
{ return g.Rho>0.0 ? (x[2]*v[0]-x[0]*v[2])/(g.Rho*g.Rho) : 0.0; }

// G'=a*H/(B*Delta), with the engine's ACTUAL angular primitive and
// branch/additive-constant convention (TransformKS, EPS=1e-16). In particular,
// a roundoff-sized negative discriminant is NOT the naked-singularity branch
// in that function. Classifying it by d<0 here introduced an O(a/sqrt(-d))
// angular constant and a visible jump at a completely ordinary chart change.
// No temporal smoothing or screen-space interpolation is used in this fix.
inline double BLShift(const Penrose::Model& m,double r)
{
    if(m.A==0.0)return 0.0;
    constexpr double engineEPS=1e-16;
    const double d=m.M*m.M-m.A*m.A-m.Q2;
    double twiceG=0.0;
    if(d>engineEPS)
    {
        const double k=std::sqrt(d);
        const double plus=m.M+k,minus=m.M-k;
        if(r==plus||r==minus)return NaN; // BL angle is undefined on a horizon
        // Deliberately match TransformKS's ratio and clamp convention. The
        // previous log1p(-gap/(r-rMinus)) also lost relative accuracy near r+.
        const double frac=std::abs(r-plus)/std::fmax(std::abs(r-minus),engineEPS);
        twiceG=(m.A/k)*std::log(std::fmax(frac,engineEPS));
    }
    else if(d<-engineEPS)
    {
        const double k=std::sqrt(-d);
        twiceG=2.0*m.A*NakedKerrPhaseIntegral(r-m.M,k);
    }
    else
    {
        const double z=r-m.M;
        if(z==0.0)return NaN;
        const double safeZ=(z>=0.0?1.0:-1.0)*std::fmax(std::abs(z),engineEPS);
        twiceG=-2.0*m.A/safeZ;
    }
    twiceG+=2.0*std::atan2(m.A,r);
    return 0.5*twiceG;
}
inline double RotationBL(const Penrose::Model& m,const Geometry& g,Penrose::Clock clock)
{ return clock==Penrose::Clock::BoyerLindquist?0.0:
    (clock==Penrose::Clock::IngoingKS?-1.0:1.0)*BLShift(m,g.ChartR); }
inline Vec3 Rotate(const Vec4& p,double rotation)
{
    const double c=std::cos(rotation),s=std::sin(rotation);
    return {p[0]*c+p[2]*s,p[1],p[2]*c-p[0]*s};
}
// Integrate the smooth CORRECTION to Cartesian azimuth, not azimuth itself.
// This has no 1/Delta, and is regular on the axis and either horizon.
// dpsi = dphi_cart - omega dt_KS - dir*a*H*Sigma/(B*Area) dr.
inline double CorrectionRate(const Geometry& g,const Vec4& derivative,Penrose::Clock clock)
{
    if(!g.Valid||!g.AngularValid)return NaN;
    double rate=-g.Omega*derivative[3];
    if(clock!=Penrose::Clock::BoyerLindquist)
        rate-=(clock==Penrose::Clock::IngoingKS?1.0:-1.0)*g.A*g.H*g.Sigma/(g.B*g.Area)*Radial(g,derivative);
    return rate;
}
inline double ResidualAzimuth(const Geometry& g,const Vec4& x,const Vec4& v,Penrose::Clock clock)
{ return Azimuth(g,x,v)+CorrectionRate(g,v,clock); }

struct LocalVector
{
    // Order (0,r,theta,phi). Scaled = sqrt(|Delta|)*orthonormal components.
    // Ratios / normalized arrows use Scaled, avoiding inf/inf at a horizon.
    Vec4 Components{NaN,NaN,NaN,NaN}, Scaled{};
    std::array<int,4> Signature{-1,1,1,1};
    bool Valid=false, Limit=false;
};
inline LocalVector ToZAMO(const Geometry& g,const Vec4& x,const Vec4& v,
                           Penrose::Clock clock,int horizonSide=1)
{
    LocalVector out;
    if(!g.Valid||!g.AngularValid||!Finite(v))return out;
    const double dr=Radial(g,v),dt=v[3],dtheta=Polar(g,x,v);
    const double root=std::sqrt(std::abs(g.Delta)),sig=std::sqrt(g.Sigma);
    const int sd=g.Delta==0?Sign(horizonSide):Sign(g.Delta),sa=Sign(g.Area);
    double timeNumerator=g.Delta*dt;
    if(clock!=Penrose::Clock::BoyerLindquist)
        timeNumerator-=(clock==Penrose::Clock::IngoingKS?1.0:-1.0)*g.H*dr;
    out.Scaled[0]=sd*std::sqrt(g.Sigma/std::abs(g.Area))*timeNumerator;
    out.Scaled[1]=sig*dr;
    out.Scaled[2]=root*sig*dtheta;
    out.Scaled[3]=root*std::sqrt(std::abs(g.Area)/g.Sigma)*g.SinTheta*ResidualAzimuth(g,x,v,clock);
    if(g.Rho==0.0)
    {
        // Regular transverse basis at the axis; chosen azimuth = 0.
        out.Scaled[2]=root*v[0]*g.CosTheta;
        out.Scaled[3]=-root*v[2];
    }
    out.Signature={-sd*sa,sd,1,sa};
    out.Limit=root==0.0;
    if(root>0)for(int i=0;i<4;++i)out.Components[i]=out.Scaled[i]/root;
    out.Valid=Finite(out.Scaled);
    return out;
}
inline Vec3 DisplayLocal(const Geometry& g,double phi,const Vec4& local)
{
    // BL oblate radial/polar directions embedded in the plotting plane.
    // Unit meridional bases, not an extra physical-coordinate rescaling.
    const double nr=g.R*g.SinTheta/std::sqrt(g.Sigma);
    const double ny=std::sqrt(g.B)*g.CosTheta/std::sqrt(g.Sigma);
    const double radial=local[1]*nr+local[2]*ny;
    return {radial*std::cos(phi)-local[3]*std::sin(phi),
            local[1]*ny-local[2]*nr,
           -radial*std::sin(phi)-local[3]*std::cos(phi)};
}
inline Vec3 BLDirection(const Penrose::Model& m,const Geometry& g,const Vec4& x,
                         const Vec4& v,Penrose::Clock clock)
{
    const double shift=RotationBL(m,g,clock);
    if(!g.Valid||!std::isfinite(shift))return {NaN,NaN,NaN};
    Vec4 changed=v;
    if(clock!=Penrose::Clock::BoyerLindquist)
    {
        if(g.Delta==0.0)return {NaN,NaN,NaN};
        const double dphi=-(clock==Penrose::Clock::IngoingKS?1.0:-1.0)*m.A*g.H/(g.B*g.Delta)*Radial(g,v);
        changed[0]+=x[2]*dphi;changed[2]-=x[0]*dphi;
    }
    return Rotate(changed,shift);
}

struct Record
{
    Vec4 X{};
    Vec3 BL{}, DeDragged{};
    double Correction=0.0, Distance=0.0, Sheet=1.0;
    bool BLValid=false, Valid=false, BreakBL=true, BreakDeDragged=true;
};
struct Session
{
    Penrose::Model Physics;
    Penrose::Clock Clock=Penrose::Clock::IngoingKS;
    Vec4 Current{};
    double Sheet=1, Correction=0, Distance=0;
    bool Ready=false, Geodesic=false, PendingBreak=false, NeedAnchor=false;
    int Mode=1, LastDeltaSide=1; // 0: BL, 1: radius-preserving de-dragged
    std::deque<Record> History;
    std::string Status="等待轨迹 / Waiting for trail";
    std::uint64_t LastSerial=0;
    std::size_t AcceptedSteps=0, ChartChanges=0;
    // Runtime evidence: same-event jumps in plotting Rs, not screen pixels.
    double LastBLChartGap=NaN, LastDeDraggedChartGap=NaN;
    double MaxBLChartGap=0.0, MaxDeDraggedChartGap=0.0;
    std::size_t Discontinuities=0, AngularFailures=0;
    static constexpr std::size_t MaxSamples=24000;
    static constexpr double TrailLength=600.0;

    Record Make(const Vec4& x,double sign,bool breakBL,bool breakDe) const
    {
        Record p;p.X=x;p.Sheet=sign;p.Distance=Distance;p.Correction=Correction;
        const auto g=At(Physics,x,sign);
        const double shift=RotationBL(Physics,g,Clock);
        p.BLValid=g.Valid&&std::isfinite(shift);
        p.Valid=g.Valid&&g.AngularValid&&std::isfinite(Correction);
        if(p.BLValid)p.BL=Rotate(x,shift);
        if(p.Valid)p.DeDragged=Rotate(x,Correction);
        p.BreakBL=breakBL||!p.BLValid;p.BreakDeDragged=breakDe||!p.Valid;
        return p;
    }
    void Push(const Vec4& x,double sign,bool breakBL=false,bool breakDe=false,bool countDistance=true)
    {
        if(countDistance&&!breakDe&&Finite(Current))
            Distance+=std::hypot(std::hypot(x[0]-Current[0],x[1]-Current[1]),x[2]-Current[2]);
        auto rec=Make(x,sign,breakBL||PendingBreak,breakDe||PendingBreak);
        if(!History.empty())
        {
            rec.BreakBL=rec.BreakBL||!History.back().BLValid;
            rec.BreakDeDragged=rec.BreakDeDragged||!History.back().Valid;
            // Never join the infinitely wound BL chart across its horizons.
            const auto old=At(Physics,Current,Sheet),now=At(Physics,x,sign);
            if(Clock!=Penrose::Clock::BoyerLindquist&&Physics.A!=0.0&&
               (old.Delta==0.0||now.Delta==0.0||Sign(old.Delta)!=Sign(now.Delta)||Sheet!=sign))rec.BreakBL=true;
        }
        Current=x;Sheet=sign;
        const auto g=At(Physics,x,sign);if(g.Delta!=0.0)LastDeltaSide=Sign(g.Delta);
        History.push_back(rec);PendingBreak=false;
        while(History.size()>MaxSamples||(History.size()>1&&Distance-History.front().Distance>TrailLength))History.pop_front();
    }
    void Reset(const Penrose::Model& m,const Vec4& x,double sign,Penrose::Clock clock,bool geodesic)
    {
        Physics=m;Clock=clock;Geodesic=geodesic;Current=x;Sheet=sign;
        Distance=0;History.clear();Ready=true;PendingBreak=false;NeedAnchor=false;AcceptedSteps=ChartChanges=0;
        const auto g=At(m,x,sign);Correction=RotationBL(m,g,clock);
        // At a horizon the absolute BL phase is undefined; the de-dragged
        // integral may still start here with a declared zero KS phase offset.
        if(!std::isfinite(Correction))Correction=0.0;
        Correction=Wrap(Correction);Push(x,sign,true,true,false);
        Status="同步记录 / BL & BL-ZAMO";
    }
    // 高速绕转时，显示轨迹所需的点远多于角积分所需的点。
    // 在区间中点的归一化坐标 u∈[-1,1] 上插值修正率，原函数供绘图细分共用。
    struct AngularIntegral
    {
        double Center, Half, A, B, C, D;

        double Rate(double u) const { return ((D*u+C)*u+B)*u+A; }
        double At(double s) const
        {
            double u=(s-Center)/Half;
            return Half*u*(A+u*(B/2+u*(C/3+u*D/4)));
        }
    };

    // Integrate smooth correction along ONE regular-coordinate dense path.
    // Disk/horizon/axis knots are supplied by Observe below.
    bool AdvanceInterval(const FGeodesicTraceEvent& e,double lo,double hi,double sign,int depth=0,
                         const AngularIntegral* curve=nullptr)
    {
        auto rate=[&](double s)
        {
            Vec4 v{};for(int i=0;i<4;++i)v[i]=(3*e.Position[i][3]*s+2*e.Position[i][2])*s+e.Position[i][1];
            // 修正率只用 dr 和 dt，位置和导数在同一个子午面内求值。
            auto x=e.PositionPolynomial(s);
            // At the r=0 disk, y=0 alone does not choose the polar chart.
            // Take the one-sided y sign of THIS integration interval.
            if(x[1]==0.0 && x[0]*x[0]+x[2]*x[2]<Physics.A*Physics.A)
                x[1]=std::copysign(0.0,v[1]*(s==hi?-1.0:1.0));
            return CorrectionRate(At(Physics,x,sign),v,Clock);
        };
        const double mid=(lo+hi)*.5,half=(hi-lo)*.5;
        // Embedded 4/8-point Gauss estimates. Interior nodes avoid choosing
        // an artificial value of the polar chart at an r=0 disk endpoint.
        constexpr double n4[]={.3399810435848562648,.8611363115940525752};
        constexpr double w4[]={.6521451548625461426,.3478548451374538574};
        constexpr double n8[]={.1834346424956498049,.5255324099163289858,.7966664774136267396,.9602898564975362317};
        constexpr double w8[]={.3626837833783619830,.3137066458778872873,.2223810344533744705,.1012285362903762592};
        double whole=0.0,halves=0.0;
        AngularIntegral local{};
        if(curve)
        {
            halves=whole=curve->At(hi)-curve->At(lo);
        }
        else
        {
            double even[2],odd[2];
            for(int i=0;i<2;++i)
            {
                double left=rate(mid-half*n4[i]),right=rate(mid+half*n4[i]);
                whole+=half*w4[i]*(left+right);
                even[i]=0.5*(right+left);
                odd[i]=0.5*(right-left)/n4[i];
            }
            double u2=n4[0]*n4[0],span=n4[1]*n4[1]-u2;
            double c=(even[1]-even[0])/span,d=(odd[1]-odd[0])/span;
            local={mid,half,even[0]-u2*c,odd[0]-u2*d,c,d};
            double residual=0.0;
            for(int i=0;i<4;++i)
            {
                double left=rate(mid-half*n8[i]),right=rate(mid+half*n8[i]);
                halves+=half*w8[i]*(left+right);
                residual=std::max({residual,std::abs(left-local.Rate(-n8[i])),
                                   std::abs(right-local.Rate(n8[i]))});
            }
            // 另用八点公式逐点核对。变化过快的区间继续独立求积。
            if(e.Azimuth[1]!=0.0 && residual*(hi-lo)<=2e-11*(hi-lo)+2e-10*std::abs(halves))
                curve=&local;
        }
        const auto x0=e.At(lo),x1=e.At(hi),xm=e.At(mid);
        const auto g0=At(Physics,x0,sign),g1=At(Physics,x1,sign),gm=At(Physics,xm,sign);
        const bool finite=std::isfinite(whole)&&std::isfinite(halves)&&g0.Valid&&g1.Valid&&gm.Valid;
        const bool pole=!(g0.Area*gm.Area>0.0&&gm.Area*g1.Area>0.0);
        const double tol=2e-11*(hi-lo)+2e-10*std::abs(halves);
        const double rawAngle=std::abs(Wrap(g1.Phi-g0.Phi));
        const double bend=std::hypot(std::hypot(xm[0]-(x0[0]+x1[0])*.5,xm[1]-(x0[1]+x1[1])*.5),xm[2]-(x0[2]+x1[2])*.5);
        const double bl0=RotationBL(Physics,g0,Clock),bl1=RotationBL(Physics,g1,Clock);
        const bool blDetail=std::isfinite(bl0)&&std::isfinite(bl1)&&g0.Delta*g1.Delta>0&&
                            std::abs(bl1-bl0)>0.12;
        const bool split=!finite||pole||std::abs(halves-whole)>tol||std::abs(halves)>0.08||
                         rawAngle>0.12||bend>0.005*std::max(1.0,gm.Rho)||(blDetail&&depth<8);
        if(split&&depth<12&&hi-lo>1e-12)
        {
            if(!finite||pole||std::abs(halves-whole)>tol)curve=nullptr;
            const bool left=AdvanceInterval(e,lo,mid,sign,depth+1,curve);
            const bool right=AdvanceInterval(e,mid,hi,sign,depth+1,curve);
            return left&&right;
        }
        if(!finite||pole||std::abs(halves-whole)>tol)
        {
            ++AngularFailures;PendingBreak=true;NeedAnchor=true;Current=x1;Sheet=sign;
            Status="角积分失败 / Angular gap";
            return false;
        }
        if(NeedAnchor)
        {
            Correction=RotationBL(Physics,g0,Clock);
            if(!std::isfinite(Correction))Correction=0.0;
            PendingBreak=true;NeedAnchor=false;
        }
        Correction=Wrap(Correction+halves);
        const bool blBreak=!std::isfinite(bl0)||!std::isfinite(bl1)||
            (Physics.A!=0&&g0.Delta*g1.Delta<=0)||blDetail;
        Push(x1,sign,blBreak,false);
        return true;
    }
    void Observe(const FGeodesicTraceEvent& e)
    {
        const auto m=Penrose::Model::ForSheet(e.A,e.Q2,e.StartSign);
        const auto clock=e.StartOutgoing?Penrose::Clock::OutgoingKS:Penrose::Clock::IngoingKS;
        if(e.Kind==FGeodesicTraceEvent::EKind::Reset||!Ready||!Geodesic||!Physics.Same(m))
        {
            Reset(m,e.Kind==FGeodesicTraceEvent::EKind::Reset?e.End:e.At(0),e.StartSign,clock,true);
            if(e.Kind==FGeodesicTraceEvent::EKind::Reset){LastSerial=e.Serial;return;}
        }
        LastSerial=e.Serial;
        if(e.Kind==FGeodesicTraceEvent::EKind::ChartChange)
        {
            // The same event in two KS charts: rotate the local angular gauge
            // only, never integrate this coordinate jump as physical motion.
            const auto before=e.At(0.0);
            const auto beforeGeometry=At(m,before,e.StartSign);
            const auto oldClock=e.StartOutgoing?Penrose::Clock::OutgoingKS:Penrose::Clock::IngoingKS;
            const auto oldBL=Rotate(before,RotationBL(m,beforeGeometry,oldClock));
            const auto oldDeDragged=Rotate(before,Correction);
            const double rho=std::hypot(before[0],before[2]);
            double jump=Wrap(std::atan2(-before[2],before[0])-std::atan2(-e.End[2],e.End[0]));
            if(rho==0.0)
            {
                const auto g=At(m,before,e.StartSign);
                const double shift=BLShift(m,g.ChartR);
                jump=(e.StartOutgoing?-2.0:2.0)*shift;
            }
            if(!std::isfinite(jump)){PendingBreak=true;Status="方位角不定 / KS azimuth gap";}
            else Correction=Wrap(Correction+jump);
            Clock=e.EndOutgoing?Penrose::Clock::OutgoingKS:Penrose::Clock::IngoingKS;
            const auto afterGeometry=At(m,e.End,e.EndSign);
            const auto newBL=Rotate(e.End,RotationBL(m,afterGeometry,Clock));
            const auto newDeDragged=Rotate(e.End,Correction);
            LastBLChartGap=Separation(oldBL,newBL);
            LastDeDraggedChartGap=Separation(oldDeDragged,newDeDragged);
            if(std::isfinite(LastBLChartGap))MaxBLChartGap=std::max(MaxBLChartGap,LastBLChartGap);
            if(std::isfinite(LastDeDraggedChartGap))MaxDeDraggedChartGap=std::max(MaxDeDraggedChartGap,LastDeDraggedChartGap);
            Push(e.End,e.EndSign,false,false,false);++ChartChanges;return;
        }
        if(e.Kind!=FGeodesicTraceEvent::EKind::AcceptedStep)return;
        ++AcceptedSteps;Clock=clock;
        // A forgotten trace / position reset must not be connected by a chord.
        double mismatch=0;for(int i=0;i<4;++i)mismatch=std::max(mismatch,std::abs(Current[i]-e.Position[i][0])/(1+std::abs(Current[i])));
        if(mismatch>1e-8)
        {++Discontinuities;Reset(m,e.At(0),e.StartSign,clock,true);}
        struct Knot{double S;bool Disk;};
        std::vector<Knot> knots={{0,false},{.25,false},{.5,false},{.75,false},{1,false}};
        if(m.A!=0)
        {
            Penrose::Detail::Polynomial y(4);for(int i=0;i<4;++i)y[i]=e.Position[1][i];
            for(auto t:Penrose::Detail::Roots(y))
            {const auto x=e.At(double(t));if(x[0]*x[0]+x[2]*x[2]<m.A*m.A)knots.push_back({double(t),true});}
        }
        if(m.Kind!=Penrose::Geometry::NoHorizon)
        {
            for(double r:{m.RPlus,m.RMinus})if(r!=0)
                for(auto t:Penrose::Detail::Roots(Penrose::Detail::HorizonPolynomial(e,r)))knots.push_back({double(t),false});
        }
        // At an axis crossing the correction stays regular. Sampling the
        // zero of rho makes the displayed Cartesian path continuous.
        Penrose::Detail::Polynomial rho2(7,0.0L);
        for(int comp:{0,2})for(int i=0;i<4;++i)for(int j=0;j<4;++j)
            rho2[i+j]+=(long double)e.Position[comp][i]*e.Position[comp][j];
        for(auto t:Penrose::Detail::Roots(rho2))knots.push_back({double(t),false});
        std::sort(knots.begin(),knots.end(),[](const Knot&a,const Knot&b){return a.S<b.S;});
        double sign=e.StartSign;bool ok=true;
        for(std::size_t k=1;k<knots.size();++k)
        {
            const double lo=std::clamp(knots[k-1].S,0.0,1.0),hi=std::clamp(knots[k].S,0.0,1.0);
            if(hi<=lo+1e-15)continue;
            // Choose the correct sheet on each open segment from all preceding
            // transverse disk roots (not from the sign of the radius).
            sign=e.StartSign;
            const double center=(lo+hi)*.5;
            double lastDisk=-1;
            for(std::size_t j=0;j<knots.size();++j)if(knots[j].Disk&&knots[j].S<center&&knots[j].S>0&&knots[j].S!=lastDisk)
            {
                const double root=knots[j].S;
                double left=0,right=1;
                for(const auto& p:knots){if(p.S<root)left=std::max(left,p.S);if(p.S>root)right=std::min(right,p.S);}
                if(Sign(e.At((left+root)*.5)[1])!=Sign(e.At((root+right)*.5)[1]))sign=-sign;
                lastDisk=root;
            }
            ok=AdvanceInterval(e,lo,hi,sign)&&ok;
        }
        Current=e.End;Sheet=e.EndSign;
        if(ok)Status="积分子步 / BL & BL-ZAMO";
    }
    void Snapshot(const Penrose::Model& m,const Vec4& x,double sign,Penrose::Clock clock,bool geodesic)
    {
        if(!Ready||!Physics.Same(m)||geodesic!=Geodesic)
        {Reset(m,x,sign,clock,geodesic);return;}
        if(geodesic)
        {
            // All displacement was already supplied by accepted-step events.
            // Bridge/rapidity changes affect live arrows, not the path integral.
            Current=x;Sheet=sign;Clock=clock;return;
        }
        bool changed=false;for(int i=0;i<4;++i)changed=changed||x[i]!=Current[i];
        if(!changed)return;
        FGeodesicTraceEvent e;e.A=m.A;e.Q2=m.Q2;
        for(int i=0;i<4;++i){e.Position[i][0]=Current[i];e.Position[i][1]=x[i]-Current[i];e.End[i]=x[i];}
        Clock=Penrose::Clock::BoyerLindquist;
        if(sign!=Sheet) {Reset(m,x,sign,clock,false);return;}
        AdvanceInterval(e,0,1,sign);Current=x;Sheet=sign;
    }
};
} } // namespace Npgs::DebugOrbit
