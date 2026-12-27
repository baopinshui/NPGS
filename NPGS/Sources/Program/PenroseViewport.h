#pragma once
#include "PenroseTransport.h"

namespace Npgs { namespace Penrose {

struct LocalViewport
{
    double Low=-1.0,High=1.0,CenterX=0.0;
    std::int64_t First=0; // retained for compatibility / diagnostics
    double Scale=1.0;
    double TargetHeight=2.0;
};

inline double ViewTargetHeight(const Model& m)
{
    // Simple horizons: I(n) bottom -> I(n+1) top = 6 conformal T units.
    // Extremal exterior(n) bottom -> exterior(n+1) top = 4.
    return m.Kind==Geometry::TwoSimpleHorizons ? 6.0 :
           m.Kind==Geometry::DoubleHorizon ? 4.0 : 2.0;
}

inline double ViewTargetWidth(const Model& m)
{
    // Complete horizontal atlas width plus a small label/line margin.
    // Simple-horizon cells occupy X in [-2,2]; extremal cells [-2,1].
    return m.Kind==Geometry::TwoSimpleHorizons ? 4.4 :
           m.Kind==Geometry::DoubleHorizon ? 3.3 : 2.2;
}

inline LocalViewport MakeObserverViewport(const Model& m,double observerX,double observerT,
                                          double plotWidth,double plotHeight)
{
    LocalViewport v;
    v.CenterX=m.Kind==Geometry::DoubleHorizon ? -0.5 : 0.0;
    v.TargetHeight=ViewTargetHeight(m);

    const double safeW=std::max(1.0,plotWidth);
    const double safeH=std::max(1.0,plotHeight);
    const double scaleH=safeH/v.TargetHeight;
    const double scaleW=safeW/ViewTargetWidth(m);
    // One common scale keeps 45-degree null lines at 45 degrees. Height=6/4
    // is the target only while width permits it; a narrow panel zooms OUT.
    v.Scale=std::max(1e-12,std::min(scaleH,scaleW));
    const double visibleHeight=safeH/v.Scale;

    // Use the observer's representative in the Z3 quotient as the vertical
    // centre. This is independent of I/I'/II/... block centres.
    const double shown=PeriodicT(m,observerT,observerX);
    const double centerT=std::isfinite(shown)?shown:0.0;
    v.Low=centerT-visibleHeight*0.5;
    v.High=centerT+visibleHeight*0.5;
    return v;
}

// Older cell-centred helper retained for callers outside ApplicationDebug.
inline LocalViewport MakeLocalViewport(const Model& m,Cell cell)
{
    LocalViewport v;
    if(m.Kind==Geometry::NoHorizon)return v;
    const auto n=m.Index(cell);const auto r=m.CellRegion(cell);
    if(m.Kind==Geometry::TwoSimpleHorizons)
    {
        v.First=(r==Region::III||r==Region::IIIPrime||r==Region::IV)?n-1:n;
        v.Low=4.0*double(v.First)-2;v.High=v.Low+6;v.TargetHeight=6;
    }
    else
    {
        v.First=r==Region::ExtremeInterior?n-1:n;
        v.Low=2.0*double(v.First)-1;v.High=v.Low+4;v.CenterX=-.5;v.TargetHeight=4;
    }
    return v;
}

// Display translated copies of the SAME three-cycle quotient in a local
// window. Endpoints are never independently modulo-wrapped.
inline std::vector<Segment2> WindowSegments(const Model& m,const LocalViewport& view,
                                           double x0,double t0,double x1,double t1)
{
    std::vector<Segment2> out;
    const double period=DiagramPeriod(m);
    for(const auto& part:PeriodicSegments(m,x0,t0,x1,t1))
    {
        const double low=std::min(part.T0,part.T1),high=std::max(part.T0,part.T1);
        const long long first=period>0?static_cast<long long>(std::ceil((view.Low-high)/period)):0;
        const long long last=period>0?static_cast<long long>(std::floor((view.High-low)/period)):0;
        if(last-first>32)continue; // protects against corrupted/missing atlas events
        for(auto k=first;k<=last;++k)
        {
            const double a=part.T0+k*period,b=part.T1+k*period;
            double u=0,v=1;
            if(a==b){if(a<view.Low||a>view.High)continue;}
            else
            {
                double c=(view.Low-a)/(b-a),d=(view.High-a)/(b-a);if(c>d)std::swap(c,d);
                u=std::max(0.0,c);v=std::min(1.0,d);if(v<=u)continue;
            }
            out.push_back({part.X0+(part.X1-part.X0)*u,a+(b-a)*u,
                           part.X0+(part.X1-part.X0)*v,a+(b-a)*v});
        }
    }
    return out;
}

inline std::vector<double> WindowPointTimes(const Model& m,const LocalViewport& view,double x,double t)
{
    if(!std::isfinite(x)||!std::isfinite(t))return {};
    const double p=DiagramPeriod(m),shown=PeriodicT(m,t,x);
    if(p<=0)return t>=view.Low&&t<=view.High?std::vector<double>{t}:std::vector<double>{};
    std::vector<double> out;
    const auto first=static_cast<long long>(std::ceil((view.Low-shown)/p));
    const auto last=static_cast<long long>(std::floor((view.High-shown)/p));
    if(last-first>32)return out;
    for(auto k=first;k<=last;++k)out.push_back(shown+k*p);
    return out;
}

} }
