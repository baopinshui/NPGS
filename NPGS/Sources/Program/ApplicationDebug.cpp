#include "Application.h"
#include "PenroseViewport.h"
#include <algorithm>
#include <cmath>
#include <deque>
#include <cstdio>
#include <cstdint>
#include <limits>
#include <map>
#include <glm/gtc/matrix_transform.hpp>
#include "Engine/Core/Math/NumericConstants.h"

namespace Npgs
{

// 确保引入了 ImGui
// #include "imgui.h"

// ---------- Exact 1+1 conformal atlas: ImGui adapter ----------
namespace
{
namespace Pen = Npgs::Penrose;

struct FPenCurvePoint { double P, Q; bool Valid; };
using FPenCurve = std::vector<FPenCurvePoint>;
struct FPenGrid
{
    std::vector<FPenCurve> TimeCurves, RadiusCurves;
    FPenCurve ZeroRadius;
};

static FPenCurve PenroseTimeCurve(const Pen::Model& m, Pen::Band band, double tMinusShift)
{
    FPenCurve result;
    constexpr int Samples=112;
    result.reserve(Samples+1);
    for(int i=0;i<=Samples;++i)
    {
        const double p=0.5*(1.0-std::cos(Pen::Pi*double(i)/Samples));
        const double v=m.Kind==Pen::Geometry::DoubleHorizon ? -m.NullInverse(1.0-p) :
                                                               m.NullInverse(p);
        const double star=v-tMinusShift;
        const double q=m.Kind==Pen::Geometry::TwoSimpleHorizons ? m.H(v-2.0*tMinusShift) :
                                                                   m.H(2.0*tMinusShift-v);
        result.push_back({p,q,m.AllowedStar(band,star) && std::isfinite(q)});
    }
    return result;
}

static FPenCurve PenroseRadiusCurve(const Pen::Model& m, double radius)
{
    FPenCurve result;
    const double star=m.RStar(radius);
    if(!std::isfinite(star)) return result; // a horizon is drawn as its null edges
    constexpr int Samples=112;
    result.reserve(Samples+1);
    for(int i=0;i<=Samples;++i)
    {
        const double p=0.5*(1.0-std::cos(Pen::Pi*double(i)/Samples));
        const double v=m.Kind==Pen::Geometry::DoubleHorizon ? -m.NullInverse(1.0-p) :
                                                               m.NullInverse(p);
        const double q=m.Kind==Pen::Geometry::TwoSimpleHorizons ? m.H(2.0*star-v) :
                                                                   m.H(v-2.0*star);
        result.push_back({p,q,std::isfinite(q)});
    }
    return result;
}

static FPenGrid BuildPenroseGrid(const Pen::Model& m, Pen::Band band,
                                double rollingTime, double timeSpacing)
{
    FPenGrid grid;
    const double step=std::max(0.01,timeSpacing);
    // Absolute t=k*step, SAME set of slices in ALL blocks. Remainder avoids
    // subtracting two very large absolute BL times to recover a small phase.
    const double phase=std::fmod(rollingTime,step);
    for(int k=-5;k<=5;++k)
        grid.TimeCurves.push_back(PenroseTimeCurve(m,band,double(k)*step-phase));

    std::vector<double> radii;
    const double scale=std::max(m.M,std::abs(m.A));
    if(m.Kind==Pen::Geometry::NoHorizon)
    {
        for(double f:{0.05,0.2,0.5,1.0,2.0,5.0,12.0})
        { radii.push_back((m.NegativeSphere?-1.0:1.0)*f*scale); if(!m.Spherical())radii.push_back(-f*scale); }
    }
    else if(band==Pen::Band::Exterior)
        for(double f:{0.02,0.1,0.4,1.0,2.0,5.0,12.0}) radii.push_back(m.RPlus+f*scale);
    else if(band==Pen::Band::Between)
    {
        const double lower=m.NegativeSphere?m.RMinus:m.Spherical()?std::max(0.0,m.RMinus):m.RMinus;
        const double upper=m.NegativeSphere?0.0:m.RPlus;
        for(double f:{0.03,0.15,0.35,0.5,0.65,0.85,0.97})
            radii.push_back(lower+(upper-lower)*f);
    }
    else if(m.Spherical() && !m.NegativeSphere)
        for(double f:{0.03,0.15,0.35,0.5,0.65,0.85,0.97}) radii.push_back(m.RMinus*f);
    else
        for(double f:{0.02,0.1,0.4,1.0,2.0,5.0,12.0}) radii.push_back(m.RMinus-f*scale);
    for(double r:radii)
        if(m.ValidRadius(r) && m.RadialBand(r)==band)
            grid.RadiusCurves.push_back(PenroseRadiusCurve(m,r));

    // Kerr axis: r=0 is a regular locus, NOT an invented bent singularity.
    // Spherical case: it is a physical singular boundary; do not extend past it.
    bool drawZero=false;
    if(!m.Spherical()) drawZero=m.RadialBand(0.0)==band;
    else if(m.Kind==Pen::Geometry::NoHorizon) drawZero=true;
    else if(m.NegativeSphere) drawZero=band==Pen::Band::Between;
    else if(band==Pen::Band::Interior) drawZero=true;
    else if(band==Pen::Band::Between && !m.HasAccessibleInnerBlock()) drawZero=true;
    if(drawZero) grid.ZeroRadius=PenroseRadiusCurve(m,0.0);
    return grid;
}

static void PenroseControls(Pen::Session& session)
{
    auto& state=session.Plot;
    if(ImGui::CollapsingHeader("Penrose 共形图 / Conformal map (3-cycle)"))
    {
        ImGui::TextWrapped("仅表示对称轴上的因果结构 / Kerr-Newman axis only (1+1), 3 universes");
        ImGui::Checkbox("跟随 Killing 时间 / Follow Killing time",&state.FollowTime);
        ImGui::SameLine();
        if(ImGui::Button("重置偏移 / Reset offset"))state.RollingTime=0.0;
        ImGui::Text("时间偏移 / Offset: %.8g Rs/c",state.RollingTime);
        ImGui::SetNextItemWidth(170.0f);
        ImGui::InputDouble("等时线间距 / t spacing",&state.GridTimeStep,0.5,2.0,"%.3f");
        state.GridTimeStep=std::clamp(state.GridTimeStep,0.01,1e6);
        ImGui::Text("步数 Steps %zu | 换系 KS switches %zu | 穿越视界 Crossings %zu",
                    session.AcceptedSteps,session.ChartChanges,session.HorizonCrossings);
        ImGui::Text("宇宙 Universe %d | 图中 Diagram %d",session.SceneUniverse,
                    state.Physics.Kind==Pen::Geometry::NoHorizon?session.SceneUniverse:
                    Pen::Mod3(session.Current.UniverseIndex));
        ImGui::TextWrapped("%s",session.Status.c_str());
        if (state.Message != session.Status)
            ImGui::TextWrapped("%s",state.Message.c_str());
        static const char* choices="I (右外区 Right exterior)\0I' (左外区 Left exterior)\0II\0III (左内区 Left inner)\0III' (右内区 Right inner)\0IV\0极端外区 Extremal exterior\0极端内区 Extremal interior\0无视界 No horizon\0\0";
        ImGui::SetNextItemWidth(280.0f);
        ImGui::Combo("起始区 / Initial block",&state.AnchorChoice,choices);
        if(ImGui::Button("重新定位并清空轨迹 / Re-anchor & clear trail"))
            session.Reanchor(static_cast<Pen::Region>(state.AnchorChoice));
        ImGui::TextWrapped("仅重设起点，后续区域由穿越事件决定 / Only the start changes. Crossings determine later blocks.");
    }
}

static void DrawPenrosePanel(ImDrawList* draw, ImVec2 topLeft, ImVec2 size,
                             Pen::Session& session,bool showObserver,bool extended)
{
    auto& state=session.Plot;
    const auto& m=state.Physics;
    const auto& sample=session.Current;
    const ImVec2 bottomRight(topLeft.x+size.x,topLeft.y+size.y);
    draw->PushClipRect(topLeft,bottomRight,true);
    draw->AddRectFilled(topLeft,bottomRight,IM_COL32(15,20,30,255));
    const ImU32 white=IM_COL32(215,220,235,230);
    const ImU32 gridT=IM_COL32(120,155,220,90), gridR=IM_COL32(135,155,160,100);
    const ImU32 outer=IM_COL32(255,130,110,220), inner=IM_COL32(120,170,255,220);
    const ImU32 extremal=IM_COL32(240,200,100,230), zero=IM_COL32(240,110,180,230);
    const ImU32 trail=IM_COL32(0,220,240,210), now=IM_COL32(255,225,65,255);
    draw->AddText(ImVec2(topLeft.x+8,topLeft.y+7),white,"Penrose 图 / 3-cycle");
    char label[200];
    const char* kind=m.Kind==Pen::Geometry::TwoSimpleHorizons?"双视界 2H":
                     m.Kind==Pen::Geometry::DoubleHorizon?"重根 Ext.":"无视界 0H";
    std::snprintf(label,sizeof(label),"%s | 宇宙 U%d | t0 %.4g",kind,
                  !showObserver||m.Kind==Pen::Geometry::NoHorizon?session.SceneUniverse:Pen::Mod3(sample.UniverseIndex),state.RollingTime);
    draw->AddText(ImVec2(topLeft.x+8,topLeft.y+24),white,label);
    if(!showObserver)
        draw->AddText(ImVec2(topLeft.x+8,topLeft.y+42),white,"自由相机 / Free camera");
    else if(!state.HasAnchor)
        draw->AddText(ImVec2(topLeft.x+8,topLeft.y+42),outer,"未定位 / Check Penrose");
    else
    {
        std::snprintf(label,sizeof(label),"区 %s | %zu 点 | %s",
            Pen::RegionName(m.CellRegion(state.CurrentCell)),state.History.size(),
            session.Geodesic?"轨迹 Trace":sample.TimeKind==Pen::Clock::OutgoingKS?"外流 Out KS":"内流 In KS");
        draw->AddText(ImVec2(topLeft.x+8,topLeft.y+42),white,label);
    }
    Pen::Point observerPoint;
    bool haveObserverPoint=false;
    if(showObserver && state.HasAnchor)
    {
        const Pen::Recorded current{sample,state.CurrentCell,false,state.Distance};
        observerPoint=Pen::ProjectSample(m,current,state.RollingTime);
        haveObserverPoint=observerPoint.Valid();
    }
    const float plotHeight=std::max(1.0f,size.y-88.0f);
    const float plotWidth=std::max(1.0f,size.x-12.0f);
    Pen::LocalViewport view;
    if(haveObserverPoint)
        view=Pen::MakeObserverViewport(m,observerPoint.X(),observerPoint.T(),plotWidth,plotHeight);
    else
    {
        const auto fallback=Pen::MakeLocalViewport(m,showObserver&&state.HasAnchor?state.CurrentCell:
            m.MakeCell(m.Kind==Pen::Geometry::DoubleHorizon?Pen::Region::ExtremeExterior:
                       m.NegativeSphere?Pen::Region::III:Pen::Region::I,
                       session.SceneUniverse));
        view=Pen::MakeObserverViewport(m,fallback.CenterX,(fallback.Low+fallback.High)*0.5,
                                      plotWidth,plotHeight);
    }
    const double lowT=view.Low,highT=view.High;
    const double centerT=(lowT+highT)*0.5;
    // Target height is I-bottom -> next-I-top only when width allows it.
    // Narrow panels zoom out uniformly, preserving null-line slopes and width.
    const double scale=view.Scale;
    const double centerX=view.CenterX;
    const ImVec2 center(topLeft.x+size.x*0.5f,topLeft.y+63.0f+plotHeight*0.5f);
    auto screenXY=[&](double x,double t)
    { return ImVec2(center.x+float((x-centerX)*scale),center.y-float((t-centerT)*scale)); };
    auto projectedLine=[&](const Pen::Point& a,const Pen::Point& b,ImU32 color,float width)
    {
        for(const auto& part:Pen::WindowSegments(m,view,a.X(),a.T(),b.X(),b.T()))
            draw->AddLine(screenXY(part.X0,part.T0),screenXY(part.X1,part.T1),color,width);
    };
    auto regionColor=[&](Pen::Cell c,ImU32 color)
    {
        const auto region=m.CellRegion(c);
        const bool bright=extended || region==Pen::Region::I || region==Pen::Region::II ||
            region==Pen::Region::ExtremeExterior || region==Pen::Region::Naked;
        if(bright)return color;
        const auto alpha=(color>>IM_COL32_A_SHIFT)&255;
        return (color&~IM_COL32_A_MASK)|ImU32(alpha/5)<<IM_COL32_A_SHIFT;
    };
    // 共用边界只画一次，采用两侧中较亮的颜色。
    struct Boundary { ImU32 Color; float Width; };
    std::map<std::array<float,4>,Boundary> boundaries;
    auto line=[&](Pen::Cell c,double p1,double q1,double p2,double q2,ImU32 color,float width)
    {
        const auto a=m.FromBase(c,p1,q1),b=m.FromBase(c,p2,q2);
        for(const auto& part:Pen::WindowSegments(m,view,a.X(),a.T(),b.X(),b.T()))
        {
            auto x=screenXY(part.X0,part.T0),y=screenXY(part.X1,part.T1);
            if(x.x>y.x || (x.x==y.x&&x.y>y.y))std::swap(x,y);
            const std::array<float,4> key={x.x,x.y,y.x,y.y};
            auto [it,inserted]=boundaries.emplace(key,Boundary{color,width});
            if(!inserted && (color>>IM_COL32_A_SHIFT)>(it->second.Color>>IM_COL32_A_SHIFT))
                it->second={color,width};
        }
    };
    auto curve=[&](Pen::Cell c,const FPenCurve& points,ImU32 color,float width)
    {
        bool previousValid=false;Pen::Point previous;
        for(const auto& p:points)
        {
            if(!p.Valid){previousValid=false;continue;}
            const Pen::Point current=m.FromBase(c,p.P,p.Q);
            if(previousValid)projectedLine(previous,current,color,width);
            previous=current;previousValid=true;
        }
    };

    draw->PushClipRect(ImVec2(topLeft.x+2,topLeft.y+61),
                       ImVec2(bottomRight.x-2,bottomRight.y-25),true);
    // Build each geometric grid only ONCE per frame. All blocks reuse exactly
    // the same globally shifted time slices, not independent local phases.
    FPenGrid grids[3];
    const Pen::Band bands[3]={Pen::Band::Exterior,Pen::Band::Between,Pen::Band::Interior};
    for(int i=0;i<3;++i)
        if((i==0)||(i==1 && m.Kind==Pen::Geometry::TwoSimpleHorizons)||
           (i==2 && m.Kind!=Pen::Geometry::NoHorizon && m.HasAccessibleInnerBlock()))
            grids[i]=BuildPenroseGrid(m,bands[i],state.RollingTime,state.GridTimeStep);
    std::vector<Pen::Cell> cells;
    if(m.Kind==Pen::Geometry::NoHorizon) cells.push_back({0,0});
    else
    {
        // Exactly one fundamental domain of the scene's Z3 identification.
        for(std::int64_t n=0;n<3;++n)
        {
            if(m.Kind==Pen::Geometry::DoubleHorizon)
            {
                cells.push_back(m.MakeCell(Pen::Region::ExtremeExterior,n));
                cells.push_back(m.MakeCell(Pen::Region::ExtremeInterior,n));
            }
            else for(Pen::Region r:{Pen::Region::I,Pen::Region::IPrime,Pen::Region::II,
                                   Pen::Region::III,Pen::Region::IIIPrime,Pen::Region::IV})
                cells.push_back(m.MakeCell(r,n));
        }
    }
    for(Pen::Cell cell:cells)
    {
        const Pen::Band band=m.CellBand(cell);
        if(band==Pen::Band::Invalid)continue;
        const int bi=band==Pen::Band::Exterior?0:band==Pen::Band::Between?1:2;
        const auto& grid=grids[bi];
        for(const auto& c:grid.TimeCurves)curve(cell,c,regionColor(cell,gridT),1.0f);
        for(const auto& c:grid.RadiusCurves)curve(cell,c,regionColor(cell,gridR),1.0f);
        const bool cutLow=m.NegativeSphere ? band==Pen::Band::Between :
            m.Spherical() && (band==Pen::Band::Interior || m.Kind==Pen::Geometry::NoHorizon);
        const bool cutHigh=(m.NegativeSphere && m.Kind==Pen::Geometry::NoHorizon) ||
            (m.Spherical() && band==Pen::Band::Between && !m.HasAccessibleInnerBlock());
        ImU32 low=white,high=white;
        if(m.Kind==Pen::Geometry::TwoSimpleHorizons)
        {
            if(band!=Pen::Band::Interior)low=outer;
            if(band!=Pen::Band::Exterior)high=inner;
            low=regionColor(cell,low);high=regionColor(cell,high);
            if(!cutLow){line(cell,0,0,0,1,low,1.6f);line(cell,0,0,1,0,low,1.6f);}
            if(!cutHigh){line(cell,1,0,1,1,high,1.6f);line(cell,0,1,1,1,high,1.6f);}
        }
        else
        {
            if(m.Kind==Pen::Geometry::DoubleHorizon)
            {if(band==Pen::Band::Exterior)low=extremal;else high=extremal;}
            low=regionColor(cell,low);high=regionColor(cell,high);
            if(!cutLow){line(cell,0,0,0,1,low,1.6f);line(cell,0,1,1,1,low,1.6f);}
            if(!cutHigh){line(cell,0,0,1,0,high,1.6f);line(cell,1,0,1,1,high,1.6f);}
        }
        curve(cell,grid.ZeroRadius,regionColor(cell,zero),2.0f);
        // Position the label at an actual event rather than a possibly excised
        // geometric diamond centre (important for RN and Schwarzschild r=0).
        double rr;
        if(band==Pen::Band::Exterior)rr=m.Kind==Pen::Geometry::NoHorizon?(m.NegativeSphere?-2:2)*m.M:m.RPlus+2*m.M;
        else if(band==Pen::Band::Between)rr=m.NegativeSphere?m.RMinus/2.0:
            (m.RPlus+(m.Spherical()?std::max(0.0,m.RMinus):m.RMinus))/2.0;
        else rr=m.Spherical()&&!m.NegativeSphere?m.RMinus/2.0:m.RMinus-m.M;
        const Pen::Point tag=m.ProjectBL(cell,rr,state.RollingTime,state.RollingTime);
        if(tag.Valid())
        {
            std::snprintf(label,sizeof(label),"%s [%d]",Pen::RegionName(m.CellRegion(cell)),
                          m.Kind==Pen::Geometry::NoHorizon?session.SceneUniverse:Pen::Mod3(m.Index(cell)));
            for(double t:Pen::WindowPointTimes(m,view,tag.X(),tag.T()))
            {const ImVec2 p=screenXY(tag.X(),t);draw->AddText(ImVec2(p.x+3,p.y-12),regionColor(cell,white),label);}
        }
    }
    for(const auto& [p,b]:boundaries)
        draw->AddLine(ImVec2(p[0],p[1]),ImVec2(p[2],p[3]),b.Color,b.Width);

    // Paired 2<->0 cut edges, repeated with the SAME local-window logic.
    auto seam=[&](double x0,double t0,double x1,double t1)
    {
        for(const auto& part:Pen::WindowSegments(m,view,x0,t0,x1,t1))
            draw->AddLine(screenXY(part.X0,part.T0),screenXY(part.X1,part.T1),extremal,2.4f);
    };
    if(m.Kind==Pen::Geometry::TwoSimpleHorizons && m.HasAccessibleInnerBlock())
    {
        seam(-1,-4,0,-3);seam(0,-3,1,-4);
        for(double t:Pen::WindowPointTimes(m,view,0,-3))
        {const ImVec2 p=screenXY(0,t);draw->AddText(ImVec2(p.x+7,p.y-6),extremal,"2 <-> 0");}
    }
    else if(m.Kind==Pen::Geometry::DoubleHorizon)
    {
        seam(-1,-2,0,-1);
        for(double t:Pen::WindowPointTimes(m,view,-.5,-1.5))
        {const ImVec2 p=screenXY(-.5,t);draw->AddText(ImVec2(p.x+7,p.y-6),extremal,"2 <-> 0");}
    }
    Pen::Point previous;bool havePrevious=false;
    if(showObserver && session.Geodesic)for(const auto& recorded:state.History)
    {
        const Pen::Point p=Pen::ProjectSample(m,recorded,state.RollingTime);
        if(!p.Valid()){havePrevious=false;continue;}
        // No "cycle != previous cycle" rejection and no arbitrary long-line
        // threshold: topology has already been checked when accepting samples.
        if(havePrevious && !recorded.BreakBefore)
            projectedLine(previous,p,regionColor(recorded.AtlasCell,trail),1.8f);
        previous=p;havePrevious=true;
    }
    // Exactly one observer representative: vertically centred in this local
    // viewport even when a narrow panel exposes more than one periodic copy.
    if(haveObserverPoint)
        draw->AddCircleFilled(screenXY(observerPoint.X(),centerT),4.5f,now);
    draw->PopClipRect();
    ImVec2 legend(topLeft.x+8, bottomRight.y-19);
    draw->AddText(legend, gridT | IM_COL32_A_MASK, "t");
    legend.x += ImGui::CalcTextSize("t  ").x;
    draw->AddText(legend, gridR | IM_COL32_A_MASK, "r");
    legend.x += ImGui::CalcTextSize("r  ").x;
    draw->AddText(legend, zero, m.Spherical() ? "r=0 奇点 Singular" : "r=0 正则 Regular");
    draw->PopClipRect();
}
// ---------- BL / de-dragged top-view adapter ----------
namespace Orb = Npgs::DebugOrbit;
static void OrbitControls(Orb::Session& state)
{
    ImGui::Text("XZ 轨迹 / Orbit");
    ImGui::RadioButton("Boyer-Lindquist##XZ_BL",&state.Mode,0);
    if(ImGui::GetContentRegionAvail().x>=510.0f)ImGui::SameLine();
    ImGui::RadioButton("BL - ZAMO (去除拖拽 / de-dragged)##XZ_ZAMO",&state.Mode,1);
}
static std::vector<double> EquatorialCTCRoots(const Pen::Model& m)
{
    std::vector<double> roots;
    if(m.A==0.0)return roots;
    const double a2=m.A*m.A;
    auto f=[&](double r)
    { const double r2=r*r; return (r2+a2)*r2+a2*(2.0*m.M*r-m.Q2); };
    // Cauchy bound for r^4+a^2 r^2+2Ma^2 r-a^2 Q^2.
    const double bound=1.0+std::max({a2,std::abs(2.0*m.M*a2),std::abs(a2*m.Q2)});
    constexpr int Steps=1024;
    double previous=0.0,fp=f(previous);
    for(int i=1;i<=Steps;++i)
    {
        const double r=-bound*double(i)/Steps,fr=f(r);
        if((fp<0.0)!=(fr<0.0))
        {
            double lo=r,hi=previous,flo=fr;
            for(int j=0;j<56;++j)
            {
                const double mid=(lo+hi)*0.5,fm=f(mid);
                if((fm<0.0)==(flo<0.0)){lo=mid;flo=fm;}else hi=mid;
            }
            const double root=(lo+hi)*0.5;
            if(std::abs(root)>1e-10)roots.push_back(root); // never invent r=0
        }
        previous=r;fp=fr;
    }
    return roots;
}

static int SurfaceAlpha(double sheet,double radius,int active=230,int inactive=38)
{
    if(std::abs(radius)<1e-12)return active;
    return ((radius<0.0)==(sheet<0.0))?active:inactive;
}

static double TopSpecialExtent(const Pen::Model& m)
{
    double extent=std::abs(m.A);
    const double horizonDisc=m.M*m.M-m.A*m.A-m.Q2;
    if(horizonDisc>=0.0)
    {
        const double root=std::sqrt(horizonDisc);
        extent=std::max(extent,std::hypot(m.M+root,m.A));
        extent=std::max(extent,std::hypot(m.M-root,m.A));
    }
    const double ergoDisc=m.M*m.M-m.Q2;
    if(ergoDisc>=0.0)
    {
        const double root=std::sqrt(ergoDisc);
        extent=std::max(extent,std::hypot(m.M+root,m.A));
        extent=std::max(extent,std::hypot(m.M-root,m.A));
    }
    for(double r:EquatorialCTCRoots(m))extent=std::max(extent,std::hypot(r,m.A));
    return extent;
}

static void DrawTopSpecialSurfaces(ImDrawList* draw,const ImVec2& center,double scale,
                                   const Pen::Model& m,double sheet)
{
    auto circle=[&](double radius,ImU32 color,float width)
    {
        if(!std::isfinite(radius)||radius<0.0)return;
        draw->AddCircle(center,float(radius*scale),color,128,width);
    };
    // 1) Stationary-limit surfaces FIRST.
    const double ergoDisc=m.M*m.M-m.Q2;
    if(ergoDisc>=0.0)
    {
        const double root=std::sqrt(ergoDisc),rOut=m.M+root,rIn=m.M-root;
        circle(std::hypot(rOut,m.A),IM_COL32(150,255,150,SurfaceAlpha(sheet,rOut,200,28)),1.3f);
        circle(std::hypot(rIn,m.A),IM_COL32(255,200,50,SurfaceAlpha(sheet,rIn,200,28)),1.3f);
    }
    // 2) Negative-r CTC boundaries. A single real root remains that root; no
    // synthetic r=0 companion is created.
    for(double r:EquatorialCTCRoots(m))
        circle(std::hypot(r,m.A),IM_COL32(200,100,255,SurfaceAlpha(sheet,r,230,40)),1.4f);
    // 3) Horizons AFTER stationary limits, so a=0 coincidences show horizon.
    const double horizonDisc=m.M*m.M-m.A*m.A-m.Q2;
    if(horizonDisc>=0.0)
    {
        const double root=std::sqrt(horizonDisc),rPlus=m.M+root,rMinus=m.M-root;
        circle(std::hypot(rPlus,m.A),IM_COL32(255,100,100,SurfaceAlpha(sheet,rPlus)),2.0f);
        // Schwarzschild r-=0 is the singular boundary, not a second horizon.
        if(!(m.A==0.0&&std::abs(rMinus)<1e-12))
            circle(std::hypot(rMinus,m.A),IM_COL32(100,150,255,SurfaceAlpha(sheet,rMinus)),2.0f);
    }
    // 4) Ring / r=0 equatorial locus last among geometry.
    if(m.A!=0.0)circle(std::abs(m.A),IM_COL32(255,0,255,255),1.8f);
}

static void DrawTopLegend(ImDrawList* draw, ImVec2 origin, ImU32 yellow, ImU32 green, ImU32 cyan)
{
    draw->AddText(origin, yellow, "视线 Look");
    origin.x += ImGui::CalcTextSize("视线 Look  ").x;
    draw->AddText(origin, green, "速度 v");
    origin.x += ImGui::CalcTextSize("速度 v  ").x;
    draw->AddText(origin, cyan, "轨迹 Trail");
}

template<class THistory>
static void DrawFreeKSTopPanel(ImDrawList* draw,ImVec2 topLeft,ImVec2 size,
                               const Pen::Model& m,const glm::vec3& camPos,
                               const glm::vec3& camDir,const glm::vec3& camVel,
                               double sheet,const THistory& history,double odometer,double trailLength)
{
    const ImVec2 bottomRight(topLeft.x+size.x,topLeft.y+size.y);
    draw->PushClipRect(topLeft,bottomRight,true);
    draw->AddRectFilled(topLeft,bottomRight,IM_COL32(15,20,30,255));
    const ImU32 text=IM_COL32(215,220,235,235),yellow=IM_COL32(255,230,30,255);
    const ImU32 green=IM_COL32(50,245,90,255),axis=IM_COL32(100,100,110,150);
    draw->AddText(ImVec2(topLeft.x+8,topLeft.y+7),text,"俯视 Top | Kerr-Schild");
    draw->AddText(ImVec2(topLeft.x+8,topLeft.y+25),text,"直接投影 Direct (x,-z)");

    const float header=52.0f,footer=20.0f;
    if(size.x<40.0f||size.y<=header+footer){draw->PopClipRect();return;}
    const double rho=std::hypot(double(camPos.x),double(camPos.z));
    const double radius=std::max({1.5,rho*1.2,TopSpecialExtent(m)*1.10});
    const double height=std::max(1.0,double(size.y-header-footer));
    const double scale=std::min(std::max(1.0,double(size.x-16)),height)/(2.0*radius);
    const ImVec2 center(topLeft.x+size.x*.5f,topLeft.y+header+float(height*.5));
    auto screen=[&](const glm::vec3& p)
    { return ImVec2(center.x+float(p.x*scale),center.y+float(p.z*scale)); };
    draw->PushClipRect(ImVec2(topLeft.x+2,topLeft.y+header),
                       ImVec2(bottomRight.x-2,bottomRight.y-footer),true);
    draw->AddLine(ImVec2(topLeft.x,center.y),ImVec2(bottomRight.x,center.y),axis,1.0f);
    draw->AddLine(ImVec2(center.x,topLeft.y+header),ImVec2(center.x,bottomRight.y-footer),axis,1.0f);
    DrawTopSpecialSurfaces(draw,center,scale,m,sheet);

    for(std::size_t i=1;i<history.size();++i)
    {
        const auto& a=history[i-1];const auto& b=history[i];
        if(a.UniverseSign!=b.UniverseSign)continue;
        const double fade=std::clamp(1.0-(odometer-b.Odometer)/trailLength,0.0,1.0);
        const ImU32 color=b.UniverseSign==sheet?IM_COL32(0,210,245,int(220*fade)):
                                                  IM_COL32(255,80,80,int(145*fade));
        draw->AddLine(screen(a.Pos),screen(b.Pos),color,1.6f);
    }
    const ImVec2 current=screen(camPos);
    const double lineWorld=radius*.18;
    auto arrow=[&](glm::vec3 v,ImU32 color,bool speed)
    {
        const double n=glm::length(v);if(!(n>1e-12)||!std::isfinite(n))return;
        v/=float(n);
        const double length=lineWorld*(speed?std::clamp(n*1.5,.5,2.2):1.0);
        const ImVec2 e=screen(camPos+v*float(length));
        draw->AddLine(current,e,color,speed?2.5f:2.0f);
    };
    arrow(camVel,green,true);arrow(camDir,yellow,false);
    draw->AddCircleFilled(current,4.5f,yellow);
    draw->PopClipRect();
    DrawTopLegend(draw, ImVec2(topLeft.x+8,bottomRight.y-17), yellow, green, IM_COL32(0,210,245,210));
    draw->PopClipRect();
}

static void DrawOrbitPanel(ImDrawList* draw,ImVec2 topLeft,ImVec2 size,
                           const Orb::Session& state,const Orb::Vec4& tangent,
                           const Orb::Vec4& lookAxis)
{
    const ImVec2 bottomRight(topLeft.x+size.x,topLeft.y+size.y);
    draw->PushClipRect(topLeft,bottomRight,true);
    draw->AddRectFilled(topLeft,bottomRight,IM_COL32(15,20,30,255));
    const ImU32 text=IM_COL32(215,220,235,235),yellow=IM_COL32(255,230,30,255);
    const ImU32 green=IM_COL32(50,245,90,255),cyan=IM_COL32(0,210,245,210);
    draw->AddText(ImVec2(topLeft.x+8,topLeft.y+7),text,state.Mode==0?
                  "俯视 Top | Boyer-Lindquist":"俯视 Top | BL - ZAMO");
    if(!state.Ready)
    {
        draw->AddText(ImVec2(topLeft.x+8,topLeft.y+26),text,"等待首帧 / Waiting for frame");
        draw->PopClipRect();return;
    }
    const auto& m=state.Physics;
    const auto g=Orb::At(m,state.Current,state.Sheet);
    const double angle=state.Mode==0?Orb::RotationBL(m,g,state.Clock):state.Correction;
    const Orb::Vec3 current=Orb::Rotate(state.Current,angle);
    Orb::Vec3 velocity{},look{};
    bool haveVelocity=false,haveLook=false;
    char label[256];
    if(state.Mode==1)
    {
        const auto u=Orb::ToZAMO(g,state.Current,tangent,state.Clock,state.LastDeltaSide);
        const auto d=Orb::ToZAMO(g,state.Current,lookAxis,state.Clock,state.LastDeltaSide);
        if(u.Valid)
        {
            if(!u.Limit)
                std::snprintf(label,sizeof(label),"U^Z (0,r): %.5g  %.5g",
                    u.Components[0],u.Components[1]);
            else std::snprintf(label,sizeof(label),"U^Z: 视界极限 / Horizon limit");
            draw->AddText(ImVec2(topLeft.x+8,topLeft.y+25),text,label);
            if(!u.Limit)
                std::snprintf(label,sizeof(label),"U^Z (theta,phi): %.5g  %.5g",u.Components[2],u.Components[3]);
            else std::snprintf(label,sizeof(label),"方向 Dir: sqrt(|Delta|) U^Z");
            draw->AddText(ImVec2(topLeft.x+8,topLeft.y+42),text,label);
            Orb::Vec4 local=u.Scaled;
            const double denom=local[0];
            if(denom!=0.0)
            {
                for(int j=1;j<4;++j)local[j]/=denom;
                std::snprintf(label,sizeof(label),"v^Z (r,theta,phi): %.4g  %.4g  %.4g",local[1],local[2],local[3]);
            }
            else std::snprintf(label,sizeof(label),"U^Z_0 = 0 | 方向 Dir: U^i");
            draw->AddText(ImVec2(topLeft.x+8,topLeft.y+59),text,label);
            velocity=Orb::DisplayLocal(g,g.Phi+state.Correction,local);
            haveVelocity=std::isfinite(Orb::Norm3(velocity))&&Orb::Norm3(velocity)>1e-12;
        }
        else draw->AddText(ImVec2(topLeft.x+8,topLeft.y+25),text,"ZAMO 标架奇异 / Singular frame");
        if(d.Valid)
        {
            // Keep the complete optical forward FOUR-vector, including its
            // time component. Co-frame projection is not just a 3D rotation.
            look=Orb::DisplayLocal(g,g.Phi+state.Correction,d.Scaled);
            haveLook=std::isfinite(Orb::Norm3(look))&&Orb::Norm3(look)>1e-12;
        }
    }
    else
    {
        draw->AddText(ImVec2(topLeft.x+8,topLeft.y+25),text,"轨迹与箭头 / KS -> BL");
        draw->AddText(ImVec2(topLeft.x+8,topLeft.y+42),text,"视界处断线 / Horizon gaps");
        velocity=Orb::BLDirection(m,g,state.Current,tangent,state.Clock);
        look=Orb::BLDirection(m,g,state.Current,lookAxis,state.Clock);
        haveVelocity=std::isfinite(Orb::Norm3(velocity))&&Orb::Norm3(velocity)>1e-12;
        haveLook=std::isfinite(Orb::Norm3(look))&&Orb::Norm3(look)>1e-12;
    }
    char blGap[32]="n/a",zGap[32]="n/a";
    if(std::isfinite(state.LastBLChartGap))
        std::snprintf(blGap,sizeof(blGap),"%.3g",state.LastBLChartGap);
    if(std::isfinite(state.LastDeDraggedChartGap))
        std::snprintf(zGap,sizeof(zGap),"%.3g",state.LastDeDraggedChartGap);
    std::snprintf(label,sizeof(label),"换系 KS %zu | 偏差 Gap BL %s Z %s Rs",
        state.ChartChanges,blGap,zGap);
    draw->AddText(ImVec2(topLeft.x+8,topLeft.y+76),text,label);
    std::snprintf(label,sizeof(label),"重启 Resets %zu | 角积分断点 Gaps %zu",
        state.Discontinuities,state.AngularFailures);
    draw->AddText(ImVec2(topLeft.x+8,topLeft.y+93),text,label);
    const double radius=std::max({1.5,
        std::hypot(std::hypot(state.Current[0],state.Current[1]),state.Current[2])*1.2,
        TopSpecialExtent(m)*1.10});
    const float header=116.0f,footer=37.0f;
    if(size.y<=header+footer||size.x<40.0f){draw->PopClipRect();return;}
    const double height=std::max(1.0f,size.y-header-footer);
    const double scale=std::min(std::max(1.0f,size.x-16),float(height))/(2*radius);
    const ImVec2 center(topLeft.x+size.x*.5f,topLeft.y+header+float(height*.5));
    // Preserve previous screen handedness: world (x,-z), screen y downward.
    auto screen=[&](const Orb::Vec3& p)
    {return ImVec2(center.x+float(p[0]*scale),center.y+float(p[2]*scale));};
    draw->PushClipRect(ImVec2(topLeft.x+2,topLeft.y+header),
                      ImVec2(bottomRight.x-2,bottomRight.y-footer),true);
    const ImU32 axis=IM_COL32(100,100,110,150);
    draw->AddLine(ImVec2(topLeft.x,center.y),ImVec2(bottomRight.x,center.y),axis,1.0f);
    draw->AddLine(ImVec2(center.x,topLeft.y+header),ImVec2(center.x,bottomRight.y-footer),axis,1.0f);
    auto circle=[&](double rho,ImU32 color,float width)
    {
        if(!std::isfinite(rho)||rho<0)return;
        Orb::Vec3 previous{rho,0,0};
        for(int i=1;i<=128;++i)
        {const double phi=2*Orb::Pi*i/128;Orb::Vec3 p{rho*std::cos(phi),0,-rho*std::sin(phi)};
         draw->AddLine(screen(previous),screen(p),color,width);previous=p;}
    };
    // Draw all equatorial special surfaces with signed-r sheet visibility.
    // Static limits first, horizons afterwards; therefore a=0 coincidence is
    // visibly a horizon, as in the original DebugUI.
    DrawTopSpecialSurfaces(draw,center,scale,m,state.Sheet);
    for(std::size_t i=1;i<state.History.size();++i)
    {
        const auto& p=state.History[i-1];const auto& q=state.History[i];
        const bool valid=state.Mode==0?p.BLValid&&q.BLValid&&!q.BreakBL:p.Valid&&q.Valid&&!q.BreakDeDragged;
        if(!valid)continue;
        const double fade=std::clamp(1-(state.Distance-q.Distance)/Orb::Session::TrailLength,0.0,1.0);
        const ImU32 color=q.Sheet==state.Sheet?IM_COL32(0,210,245,int(210*fade)):
                                                      IM_COL32(255,80,80,int(150*fade));
        draw->AddLine(screen(state.Mode==0?p.BL:p.DeDragged),screen(state.Mode==0?q.BL:q.DeDragged),color,1.6f);
    }
    if(g.Valid&&std::isfinite(angle))
    {
        const ImVec2 p=screen(current);
        const double basePixels=std::clamp(.13*std::min(double(size.x),height),18.0,52.0);
        auto arrow=[&](const Orb::Vec3& v,ImU32 color,bool speed)
        {
            const double norm=Orb::Norm3(v);
            if(!(norm>0)||!std::isfinite(norm))return;
            // Only SCREEN length is capped. The displayed tetrad components
            // and velocity ratios above are never clipped to a speed limit.
            const double length=basePixels/scale*(speed?std::clamp(norm*1.5,.5,2.2):1.0);
            Orb::Vec3 end=current;for(int j=0;j<3;++j)end[j]+=v[j]/norm*length;
            const ImVec2 e=screen(end);
            draw->AddLine(p,e,color,speed?2.5f:2.0f);
            const float dx=e.x-p.x,dy=e.y-p.y,len=std::hypot(dx,dy);
            if(len>6){const float ux=dx/len,uy=dy/len;
                draw->AddLine(e,ImVec2(e.x-6*ux+3*uy,e.y-6*uy-3*ux),color,1.5f);
                draw->AddLine(e,ImVec2(e.x-6*ux-3*uy,e.y-6*uy+3*ux),color,1.5f);}
        };
        if(haveVelocity)arrow(velocity,green,true);
        if(haveLook)arrow(look,yellow,false);
        draw->AddCircleFilled(p,4.5f,yellow);
    }
    draw->PopClipRect();
    DrawTopLegend(draw, ImVec2(topLeft.x+8,bottomRight.y-32), yellow, green, cyan);
    draw->AddText(ImVec2(topLeft.x+8,bottomRight.y-16),cyan,state.Status.c_str());
    draw->PopClipRect();
}

} // namespace

std::optional<FApplication::FSingleCameraFrame> FApplication::ReadSingleDemoDebug() const
{
    auto Single = SingleCameraFrame();
    if (!Single) return std::nullopt;
    auto& View = *Single;
    View.Observer = World::ToLocalObserver(View.Chart, _World.Observer);
    View.Observer.Event.w += View.TimeOffset;
    if (_bGeodesicMode)
    {
        View.Observer.Event = glm::dvec4(_Geodesic.State[0], _Geodesic.State[1], _Geodesic.State[2], _Geodesic.State[3]);
        View.Look = _Geodesic.LookRay(_FreeCamera->GetOrientation());
    }
    else
    {
        auto Orientation = glm::dquat(glm::conjugate(_FreeCamera->GetOrientation()));
        auto Camera = _World.FreeFrame.View(Orientation);
        View.Look = View.Chart.ToLocalMomentum(-Camera.Frame[0] - Camera.Frame[3]);
    }
    return Single;
}

void FApplication::OnGeodesicTrace(const FGeodesicTraceEvent& Event)
{
    if (_World.Enabled && (!_BlackHoleDemo || _DemoBinary)) return;
    // 积分器直接在单洞局部 Rs 图推进。保留子步的换图、穿盘和有向内视界事件。
    _Debug.Penrose.Observe(Event, glfwGetTime(), _Settings.BlackHoleArgs.InWhichUniverse);
    _Debug.Orbit.Observe(Event);
}

void FApplication::CapturePenroseFrame()
{
    if(!_FreeCamera)return;
    auto View = ReadSingleDemoDebug();
    if (_World.Enabled && !View) return;
    const double a=View ? View->A : static_cast<double>(_Settings.BlackHoleArgs.Spin)*0.5;
    // Match the exact Q value passed to AdvanceFrame (including signed Q^2).
    const double q=std::sqrt(std::pow(_Settings.ElectricCharge,2.0)+
                             std::pow(_Settings.MagneticCharge,2.0))*0.5;
    const double q2=View ? View->Q2 : (_Settings.ImaginaryCharges==1?-1.0:1.0)*q*q;
    const double sign=View ? View->Sheet : _bGeodesicMode?_Geodesic.UniverseSign:_Settings.PhysicalSheet();
    const int Universe = _Settings.BlackHoleArgs.InWhichUniverse;
    const auto model=Penrose::Model::ForSheet(a,q2,sign);
    if(!_bGeodesicMode)
    {
        auto& session=_Debug.Penrose;
        if (View)
        {
            const auto& event = View->Observer.Event;
            auto sample = session.Make(model, {event.x, event.y, event.z, event.w}, sign,
                                       _Geodesic.IsOutgoing, glfwGetTime(), View->Observer.CausalSign);
            session.LocateCamera(model, sample, Universe);
            return;
        }
        if(session.Geodesic || !session.Plot.HasModel || !session.Plot.Physics.Same(model))
        {
            session.Plot.Clear();session.Plot.Physics=model;session.Plot.HasModel=true;
            session.HasCurrent=false;session.Geodesic=false;session.Faulted=false;
        }
        session.SceneUniverse=Pen::Mod3(Universe);
        return;
    }
    Penrose::Sample sample;
    sample.X=_Geodesic.State[0];sample.Y=_Geodesic.State[1];sample.Z=_Geodesic.State[2];
    sample.Time=_Geodesic.State[3];
    sample.TimeKind=_Geodesic.IsOutgoing?Penrose::Clock::OutgoingKS:Penrose::Clock::IngoingKS;
    sample.CausalSign=_Geodesic.CurrentCausalSign();
    sample.R=Penrose::SignedRadius(sample.X,sample.Y,sample.Z,a,sign);
    sample.WallTime=glfwGetTime();
    _Debug.Penrose.Snapshot(model,sample,Universe,true);
    _Debug.Orbit.Snapshot(model,{sample.X,sample.Y,sample.Z,sample.Time},sign,sample.TimeKind,true);
}

void FApplication::DrawTimeDirectionHint() const
{
    if (_Geodesic.IsPastDirected())
        ImGui::TextColored(ImVec4(1.0f, 0.78f, 0.36f, 1.0f), "朝向过去，平动加速时光行差反向，推力方向不变。");
}

void FApplication::RenderDebugUI()
{
    if (!_World.Enabled) SyncGeodesicParameters();
    auto View = ReadSingleDemoDebug();

    // 如果你已经有全局的 ImGui::Begin()，请确保这里的名字不冲突
    if (View)
    {
        ImGui::SetNextWindowSize(ImVec2(std::min(1100.0f, float(_WindowSize.width) - 40.0f),
            std::min(520.0f, float(_WindowSize.height) - 40.0f)), ImGuiCond_FirstUseEver);
        ImGui::SetNextWindowPos(ImVec2(20.0f, std::max(20.0f, float(_WindowSize.height) - 540.0f)),
            ImGuiCond_FirstUseEver);
    }
    if(!ImGui::Begin("黑洞拓扑图 / Black Hole Topology Map"))
    { ImGui::End(); return; }

    // BL/ZAMO modes apply only to the geodesic observer. Free/orbit camera
    // always shows the currently used KS spatial coordinates directly.
    if(_bGeodesicMode)
    {
        OrbitControls(_Debug.Orbit);
        DrawTimeDirectionHint();
    }
    else
    {
        // 用本帧主画面的分片符号；相机本身的类光极限与类空镜头的零能接缝分开显示。
        const char* camera = "未知 N/A";
        if (View && _World.ObserverValid)
        {
            if (View->Observer.OpticalScale == 0.0)
                camera = "类光极限 Null limit";
            else if (_World.Gpu.CausalSign < 0)
                camera = "类时 Timelike";
            else if (_World.Gpu.CameraEnergyScale == 0.0)
                camera = "类空 Spacelike | 接缝 Seam";
            else
                camera = _World.Gpu.CameraTopology.w < 0
                    ? "类空 Spacelike | 分片 Sheet -"
                    : "类空 Spacelike | 分片 Sheet +";
        }
        ImGui::Text("相机 Camera: %s  |  XZ: Kerr-Schild", camera);
    }
    ImGui::Separator();
    if(!ImGui::BeginChild("##DebugUIBody",ImVec2(0.0f,0.0f),false))
    { ImGui::EndChild(); ImGui::End(); return; }

    // 1. 获取基础物理参数与坐标 (按 Rs 归一化)
    float Rs = 2.0f * std::abs(_Settings.BlackHoleArgs.BlackHoleMassSol) * kGravityConstant /
               std::pow(kSpeedOfLight, 2) * kSolarMass / kLightYearToMeter;
    if (View) Rs = float(View->Chart.LengthUnitMeters / kLightYearToMeter);
    else if (Rs < 1e-6f)
        Rs = 1.0f; // 防御性除零

    float M = 0.5f; // 以 Rs 为单位，M 恒为 0.5
    float a = View ? float(View->A) : _Settings.BlackHoleArgs.Spin * M;
    float Q = View ? float(std::sqrt(std::abs(View->Q2))) : sqrt(pow(_Settings.ElectricCharge, 2.0) + pow(_Settings.MagneticCharge, 2.0)) * M;
    float a2 = a * a;
    float Q2 = View ? float(View->Q2) : static_cast<float>(_Settings.ChargeSquared() * M * M);
    const float displaySheet=static_cast<float>(View ? View->Sheet : _bGeodesicMode?_Geodesic.UniverseSign:_Settings.PhysicalSheet());
    const bool Outgoing = (View || _bGeodesicMode) && _Geodesic.IsOutgoing;
    const int Universe = _Settings.BlackHoleArgs.InWhichUniverse;
    const auto Position = View ? View->Observer.Event
        : glm::dvec4(_Geodesic.State[0], _Geodesic.State[1], _Geodesic.State[2], _Geodesic.State[3]);
    auto Tangent = _Geodesic.Tangent();
    if (View && !_bGeodesicMode)
    {
        Tangent = View->Observer.Frame[0];
        if (View->Observer.OpticalScale > 0.0) Tangent /= View->Observer.OpticalScale;
    }

    // 获取相机位置、朝向和速度矢量，并转化到 Rs 单位空间
    // 获取相机位置、朝向和速度矢量，并转化到 Rs 单位空间
    // 获取相机位置、朝向和速度矢量，并转化到 Rs 单位空间
    // 获取相机位置、朝向和速度矢量，并转化到 Rs 单位空间
    glm::vec3 camPos;
    glm::vec3 camDir;
    glm::vec3 camVel;
    bool hasStaticObserver = false;
    const double motionA = View ? View->A : double(a);
    const double motionQ = View ? std::sqrt(std::abs(View->Q2)) : double(Q);
    double physical_speed = _bGeodesicMode ? _Geodesic.LocalSpeed(motionA, motionQ, &hasStaticObserver) : 0.0;

    if (View)
    {
        camPos = glm::vec3(Position);
        camDir = glm::normalize(glm::vec3(View->Look));
        camVel = glm::vec3(Tangent);
        if (!_bGeodesicMode) physical_speed = glm::length(glm::dvec3(Tangent)) / std::abs(Tangent.w);
    }
    else if (_bGeodesicMode)
    {
        // 测地线数组已经是基于 Rs 的无量纲单位
        camPos = glm::vec3(_Geodesic.State[0], _Geodesic.State[1], _Geodesic.State[2]);
        camDir = glm::vec3(_Geodesic.LookRay(_FreeCamera->GetOrientation()));
        if (glm::length(camDir) > 1e-6f) camDir = glm::normalize(camDir);
        camVel = glm::vec3(_Geodesic.Tangent());
    }
    else
    {
        camPos = _FreeCamera->GetCameraVector(System::Spatial::FCamera::EVectorType::kPosition) / Rs;
        camDir = _FreeCamera->GetCameraVector(System::Spatial::FCamera::EVectorType::kFront);

        // 自由非物理模式下，速度就是用操作强行设定的空间位移速度
        camVel = glm::vec3(_Settings.BlackHoleArgs.CameraVelocity);
        physical_speed = glm::length(camVel);
    }

    // The legacy spatial trail drives the meridian and free-KS top view.
    // Never mix samples from the two observer modes in one polyline.
    static bool sTrailModeInitialized=false;
    static bool sTrailWasGeodesic=false;
    static double sTrailMassSign=1.0;
    if(!sTrailModeInitialized){sTrailModeInitialized=true;sTrailWasGeodesic=_bGeodesicMode;}
    else if(sTrailWasGeodesic!=_bGeodesicMode || sTrailMassSign!=_Settings.MassSign())
    {
        _Debug.TrajectoryHistory.clear();
        _Debug.TotalOdometer=0.0f;
        _Debug.LastRecordTime=float(glfwGetTime());
        sTrailWasGeodesic=_bGeodesicMode;
    }

    sTrailMassSign=_Settings.MassSign();

    // 计算 BL 半径 r (用于显示)
    float r_ui_b = (camPos.x * camPos.x + camPos.y * camPos.y + camPos.z * camPos.z) - a2;
    float r_ui_c = a2 * camPos.y * camPos.y;
    float r_ui2 = 0.5f * (r_ui_b + std::sqrt(r_ui_b * r_ui_b + 4.0f * r_ui_c));
    float r_ui = View ? float(KerrPoint(glm::dvec3(Position), View->A, View->Sheet, Outgoing).R)
        : std::sqrt(std::fmax(0.0f, r_ui2)) * displaySheet;

    double t_BL = View ? Position.w : _Settings.BlackHoleArgs.BlackHoleTime;
    if (_bGeodesicMode || View)
    {
        double Delta = r_ui * r_ui - 2.0 * M * r_ui + a2 + Q2;
        double abs_Delta_safe = std::fmax(std::abs(Delta), 1e-16);
        double delta_disc = M * M - a2 - Q2;

        double F_r = 0.0; // F_r = 2 * \int (2Mr - Q^2)/Delta dr
        if (delta_disc > 1e-16)
        {
            double K = std::sqrt(delta_disc);
            double frac = std::abs(r_ui - (M + K)) / std::fmax(std::abs(r_ui - (M - K)), 1e-16);
            F_r = 2.0 * M * std::log(abs_Delta_safe) + ((2.0 * M * M - Q2) / K) * std::log(std::fmax(frac, 1e-16));
        }
        else if (delta_disc < -1e-16)
        {
            double K = std::sqrt(-delta_disc);
            double atan_arg = std::atan((r_ui - M) / K);
            F_r = 2.0 * M * std::log(abs_Delta_safe) + (2.0 * (2.0 * M * M - Q2) / K) * atan_arg;
        }
        else // 极端黑洞
        {
            double rM = r_ui - M;
            double safe_rM = (rM >= 0 ? 1.0 : -1.0) * std::fmax(std::abs(rM), 1e-16);
            F_r = 4.0 * M * std::log(std::fmax(std::abs(rM), 1e-16)) - 2.0 * (2.0 * M * M - Q2) / safe_rM;
        }

        // KS 时 \tilde{t} 与 BL 时 t 的关系：
        // Ingoing KS:  t = \tilde{t} - 0.5 * F_r
        // Outgoing KS: t = \tilde{t} + 0.5 * F_r
        double dir = Outgoing ? 1.0 : -1.0;
        t_BL = Position.w + dir * 0.5 * F_r;
    }

    if(ImGui::CollapsingHeader("坐标、物理与推进 / Coordinates, physics & propulsion", ImGuiTreeNodeFlags_DefaultOpen))
    {
    ImGui::Text("坐标与物理 / Coordinates & physics");

    if (_bGeodesicMode || View)
    {
        // 1. 判断并高亮显示当前处于哪个坐标系 (Chart)
        const char* chartName =
            Outgoing ? "外流 Outgoing KS" : "内流 Ingoing KS";
        ImGui::TextColored(ImVec4(1.0f, 0.8f, 0.0f, 1.0f), "坐标片 Chart: %s", chartName);
        // 2. 显示 4-坐标 X^\mu = (t, x, y, z)
        ImGui::TextColored(ImVec4(0.5f, 1.0f, 0.8f, 1.0f), "X^mu (t, x, y, z):");
        ImGui::Text("  %.5f,  %.4f, %.4f, %.4f", Position.w, Position.x, Position.y, Position.z);
        // 3. 显示 4-速度 U^\mu = (U^t, U^x, U^y, U^z)
        ImGui::TextColored(ImVec4(0.8f, 0.5f, 1.0f, 1.0f), "U^mu (U^t, U^x, U^y, U^z):");
        auto tangent = Tangent;
        ImGui::Text("  %.5f,  %.5f, %.5f, %.5f", tangent.w, tangent.x, tangent.y, tangent.z);

        ImGui::Separator();
    }
    ImGui::Text("t (BL): %.5f Rs/c", t_BL);

    if (_bGeodesicMode)
    {
        // 【注意】请将下面的 _Settings.GameArgs.ProperTime 替换为你引擎中实际记录“固有时间”的变量
        // 通常在测地线积分器中会有一个累加的 tau (或 affine parameter)
        double tau = _Geodesic.ProperTime;
        float time_dilation_diff = static_cast<float>(t_BL - tau);

        // 静态变量用于维护图表的环形缓冲区 (Task Manager style)
        const int GRAPH_SAMPLES = 200; // 采样点数量

        // 初始化：防止第一帧时因为默认0导致图表Y轴缩放极其夸张
        if (_Debug.IsFirstFrame)
        {
            for (int i = 0; i < GRAPH_SAMPLES; ++i)
                _Debug.TimeDiffHistory[i] = time_dilation_diff;
            _Debug.IsFirstFrame = false;
        }

        // 控制采样刷新率 (例如每秒 60 次采样，避免图表滚动过快)
        double currentTime = ImGui::GetTime();
        if (currentTime - _Debug.LastGraphUpdateTime > (1.0 / 60.0))
        {
            _Debug.TimeDiffHistory[_Debug.HistoryOffset] = time_dilation_diff;
            _Debug.HistoryOffset = (_Debug.HistoryOffset + 1) % GRAPH_SAMPLES;
            _Debug.LastGraphUpdateTime = currentTime;
        }

        // 动态计算 Y 轴的 Min 和 Max 以实现任务管理器的自适应缩放效果
        float min_val = FLT_MAX;
        float max_val = -FLT_MAX;
        for (int i = 0; i < GRAPH_SAMPLES; ++i)
        {
            if (_Debug.TimeDiffHistory[i] < min_val)
                min_val = _Debug.TimeDiffHistory[i];
            if (_Debug.TimeDiffHistory[i] > max_val)
                max_val = _Debug.TimeDiffHistory[i];
        }
        // 给图表上下增加一点点 padding 留白，防止直线贴在边缘
        float padding = (max_val - min_val) * 0.1f;
        if (padding < 1e-4f)
            padding = 0.1f; // 防除零

        // 绘制图表
        char overlay_text[64];
        snprintf(overlay_text, sizeof(overlay_text), "t - tau: %.4f", time_dilation_diff);

        // Push 颜色让图表更有科幻感（可选）
        ImGui::PushStyleColor(ImGuiCol_FrameBg, ImVec4(0.1f, 0.15f, 0.2f, 1.0f));
        ImGui::PushStyleColor(ImGuiCol_PlotLines, ImVec4(0.0f, 0.8f, 1.0f, 1.0f));

        ImGui::PlotLines("##TimeDilationGraph", _Debug.TimeDiffHistory.data(), GRAPH_SAMPLES, _Debug.HistoryOffset,
                         overlay_text, min_val - padding, max_val + padding,
                         ImVec2(ImGui::GetContentRegionAvail().x, 60.0f)); // 高度为60

        ImGui::PopStyleColor(2);

        ImGui::Text(_Geodesic.CausalSign == -1 && !_Geodesic.BridgeActive ? "固有时 Proper time (tau): %.5f" : "路径参数 Path (s): %.5f", tau);
    }

    ImGui::Text("r (BL): %.5f Rs", r_ui);
    ImGui::Text("x: %.4f | y: %.4f | z: %.4f (Rs)", camPos.x, camPos.y, camPos.z);
    float zenithAngleDeg = (glm::length(camPos) > 0.0f) ? glm::degrees(acosf(camPos.y / glm::length(camPos))) : 0.0f;
    ImGui::Text("天顶角 Zenith: %.4f", zenithAngleDeg);
    ImGui::Text("自旋 Spin (a*): %.4f | 电荷 Charge (Q*): %.4f%s", 2.0 * a, 2.0 * Q, Q2 < 0.0f ? "i" : "");
    if (!_bGeodesicMode)
        ImGui::Text("坐标速度 Coordinate speed: %.6f c", physical_speed);
    else if (std::isnan(physical_speed))
        ImGui::TextUnformatted("静态参考速度未定义，无法沿该方向跨越光锥 / No longitudinal speed");
    else if (!hasStaticObserver)
        ImGui::Text("速度参数 %.6f c", physical_speed);
    else
        ImGui::Text("静态参考速度 Static reference speed: %.6f c", physical_speed);
    ImGui::Checkbox("积分中止时自动绕转 / Auto-orbit on integration failure", &_Settings.AutoOrbitOnGeodesicFailure);

    if (_bGeodesicMode)
    {
        ImGui::Separator();
        static const double kBridgeBandMin = 0.001, kBridgeBandMax = 0.05;
        ImGui::Text("相机 Camera: %s", _Geodesic.CurrentCausalSign() == 0 ? "类光极限 Null limit" :
                    _Geodesic.CurrentCausalSign() == 1 ? "类空 Spacelike (+,+,-)" : "类时 Timelike (+,+,+)");
        ImGui::Text("积分器 / Gauss-Legendre 6 (X, p)");
        if (_Geodesic.IntegrationFailed) ImGui::TextColored(ImVec4(1,0.4f,0.3f,1), "积分中止 / Stage solve failed");
        if (std::abs(_Geodesic.UnadvancedTime) > 1e-8)
            ImGui::Text("未推进量 Pending: %.6g Rs/c", _Geodesic.UnadvancedTime);
        if (!_BlackHoleDemo)
            ImGui::SliderScalar("近光速区间 / Near-c band", ImGuiDataType_Double, &_Geodesic.BridgeBand,
                                &kBridgeBandMin, &kBridgeBandMax, "%.3f");
        ImGui::Text("跨越耗时 1 秒，时空位置和固有时冻结 / 1 s crossing, event and tau fixed");
        const double band = _Geodesic.BridgeBand;
        const bool canBridge = !_Geodesic.BridgeActive && _Geodesic.InBridgeBand(physical_speed);
        ImGui::BeginDisabled(!canBridge);
        if (ImGui::Button(_Geodesic.CausalSign == 1 ? "跨光锥至类时 / Cross to timelike" : "跨光锥至类空 / Cross to spacelike"))
            _Geodesic.StartCausalBridge(motionA, motionQ);
        ImGui::EndDisabled();
        if (_Geodesic.BridgeActive)
            ImGui::ProgressBar(float(_Geodesic.BridgeElapsed/_Geodesic.BridgeDuration));
        else
        {
            char requirement[96];
            std::snprintf(requirement, sizeof(requirement), "启用条件 / Requires: %gc <= v <= %gc", 1.0 - band, 1.0 / (1.0 - band));
            if (ImGui::GetItemRectSize().x + ImGui::GetStyle().ItemSpacing.x + ImGui::CalcTextSize(requirement).x
                <= ImGui::GetContentRegionAvail().x)
                ImGui::SameLine();
            ImGui::TextUnformatted(requirement);
        }
        if (_Geodesic.UsesSpacelikeView())
        {
            ImGui::BeginDisabled(_Geodesic.BridgeActive);
            int mode=_Geodesic.SpacelikeMode;
            ImGui::SetNextItemWidth(260.0f);
            if(ImGui::Combo("类空视野 / Spacelike view",&mode,"A: 跨接缝 / Cross seam\0B: 固定分片 / Fixed sheet\0"))
                _Geodesic.SetSpacelikeMode(mode);
            ImGui::Text("分片 Sheet %c | 双曲视野 / Hyperbolic FOV",_Geodesic.SpacelikeChart<0?'-':'+');
            if(ImGui::Button("重置视野 / Reset view")) _Geodesic.ResetSpacelikeView(_Geodesic.SpacelikeChart);
            ImGui::SameLine();
            if(ImGui::Button("初始化另一分片 / Init opposite sheet")) _Geodesic.ResetSpacelikeView(-_Geodesic.SpacelikeChart);
            ImGui::EndDisabled();
            if(_Geodesic.ViewLimit) ImGui::TextWrapped("标架已达极限，请退离接缝再切换 / Frame limit, move away from the seam first.");
            if(std::abs(_Geodesic.CameraProjection().y)<1e-4)
                ImGui::TextWrapped("零能接缝，定向推力暂停 / Zero-energy seam, directional thrust paused.");
            ImGui::TextUnformatted("类空观者禁用偏振 / Polarization off for spacelike observers");
        }
        ImGui::Separator();
        ImGui::Text("推进 / Propulsion");

        // 提取固有加速度
        double ax = _Geodesic.ProperAcceleration[0];
        double ay = _Geodesic.ProperAcceleration[1];
        double az = _Geodesic.ProperAcceleration[2];
        double A_code = _GeodesicThrust;

        ImGui::Text("固有加速度 Proper accel.: %.4f", A_code);

        if (A_code > 1e-6)
        {
            // 在狭义相对论中，恒定固有加速度下达到速度 v 需要的固有时间为: tau = (c/A) * artanh(v/c)
            // artanh(0.1) ≈ 0.100335
            double dtau_code = 0.100335 / A_code;

            // 将代码单位时间转换回秒 (物理公式: 1单位时间 = Rs_meters / c )
            double Rs_meters = Rs * kLightYearToMeter;
            double tau_phys_sec = dtau_code * (Rs_meters / kSpeedOfLight);

            // 计算玩家在当前倍率(_TimeRate)下流逝的现实时间
            double timeTo01c_sec = tau_phys_sec / std::fmax(1e-9f, _Settings.GameArgs.TimeRate);

            if (timeTo01c_sec < 60.0)
                ImGui::Text("加速至 0.1c / Real time to 0.1c: %.2f sec", timeTo01c_sec);
            else if (timeTo01c_sec < 3600.0)
                ImGui::Text("加速至 0.1c / Real time to 0.1c: %.2f min", timeTo01c_sec / 60.0);
            else if (timeTo01c_sec < 86400.0)
                ImGui::Text("加速至 0.1c / Real time to 0.1c: %.2f hours", timeTo01c_sec / 3600.0);
            else if (timeTo01c_sec < 31536000.0)
                ImGui::Text("加速至 0.1c / Real time to 0.1c: %.2f days", timeTo01c_sec / 86400.0);
            else
                ImGui::Text("加速至 0.1c / Real time to 0.1c: %.2f years", timeTo01c_sec / 31536000.0);
        }
        else
        {
            ImGui::Text("加速至 0.1c / To 0.1c: 无推力 No thrust");
        }

        ImGui::Separator();
        ImGui::Text("瞬时加速 / Instant boost");

        ImGui::SetNextItemWidth(190.0f);
        ImGui::InputFloat("快度增量 / Rapidity (dy)", &_Debug.TargetRapidity, 0.1f, 1.0f, "%.4f");

        // 我们提供两种加速方式：沿视线、沿轨道切向
        bool bBoostLook = ImGui::Button("沿视线 / Boost along view");
        ImGui::SameLine();
        ImGui::BeginDisabled(!(physical_speed > 0.0) || _Geodesic.BridgeActive);
        bool bBoostTangent = ImGui::Button("沿速度 / Boost along velocity");
        ImGui::EndDisabled();

        if (bBoostLook || bBoostTangent)
        {
            _Geodesic.ApplyRapidity(
                _Debug.TargetRapidity, bBoostLook, _FreeCamera->GetOrientation(), motionA, motionQ);
        }
    }
    ImGui::Separator();

    } // collapsible physics details; top-level mode controls stay visible

    // Rendering never samples or infers a trajectory. CapturePenroseFrame()
    // and OnGeodesicTrace() run even when the whole UI is hidden.
    if(_bGeodesicMode) PenroseControls(_Debug.Penrose);

    // 2. 记录轨迹 (基于距离采样与总里程计算)

    const float MAX_TRAIL_LENGTH = 600.0f; // 轨迹最大保留长度 (Rs)
    bool shouldRecord = false;
    float stepDist = 0.0f;

    if (_Debug.TrajectoryHistory.empty())
    {
        shouldRecord = true;
    }
    else
    {
        const auto& lastPt = _Debug.TrajectoryHistory.back();
        stepDist = glm::distance(camPos, lastPt.Pos);

        // A. 如果发生宇宙跨越，立刻记录以切断连线，且这段突变不计入物理里程
        if (displaySheet != lastPt.UniverseSign)
        {
            shouldRecord = true;
            stepDist = 0.0f;
        }
        // B. 如果移动超过了 0.5 Rs
        else if (stepDist > 0.5f)
        {
            shouldRecord = true;
        }
        // C. 或者距上次记录已经有了微小位移(防止超低速时太久不更新)
        else
        {

            float currentTime = glfwGetTime();
            if (currentTime - _Debug.LastRecordTime > 0.1f && stepDist > 0.01f)
            {
                shouldRecord = true;
                _Debug.LastRecordTime = currentTime;
            }
        }
    }

    if (shouldRecord)
    {
        _Debug.TotalOdometer += stepDist;
        double current_t_ks = View || _bGeodesicMode ? Position.w : _Settings.BlackHoleArgs.BlackHoleTime;
        bool current_isOut = Outgoing;

        _Debug.TrajectoryHistory.push_back({camPos, displaySheet, _Debug.TotalOdometer,
                                            current_t_ks, current_isOut, Universe});
    }
    // 清理队列：剔除超过最大长度阈值的尾部旧数据
    while (!_Debug.TrajectoryHistory.empty() &&
           (_Debug.TotalOdometer - _Debug.TrajectoryHistory.front().Odometer) > MAX_TRAIL_LENGTH)
    {
        _Debug.TrajectoryHistory.pop_front();
    }

    // 判断所在宇宙状态与裸奇点
    bool isAntiverse = (displaySheet < 0.0f);
    float delta_discriminant = M * M - a2 - Q2;
    bool isNakedSingularity = (delta_discriminant < 0.0f);
    float r_outer = isNakedSingularity ? 0.0f : M + std::sqrt(delta_discriminant);
    float r_inner = isNakedSingularity ? 0.0f : M - std::sqrt(delta_discriminant);

    // 获取画布信息
    ImDrawList* draw_list = ImGui::GetWindowDrawList();
    ImVec2 canvas_p0 = ImGui::GetCursorScreenPos();
    ImVec2 canvas_sz = ImGui::GetContentRegionAvail();
    if (canvas_sz.x < 100.0f)
        canvas_sz.x = 100.0f;
    if (canvas_sz.y < 320.0f)
        canvas_sz.y = 320.0f; // meaningful canvas extent, scrollable in the body

    // 绘制背景颜色
    ImU32 bgColor = isAntiverse ? IM_COL32(40, 10, 15, 255) : IM_COL32(15, 20, 30, 255);
    draw_list->AddRectFilled(canvas_p0, ImVec2(canvas_p0.x + canvas_sz.x, canvas_p0.y + canvas_sz.y), bgColor);

    // 划分为左右两个视图
    // 划分为左、中、右三个视图 [修改部分]
    float thirdWidth = canvas_sz.x / 3.0f;
    float leftPadding = 30.0f;
    ImVec2 centerSide = ImVec2(canvas_p0.x + leftPadding, canvas_p0.y + canvas_sz.y * 0.5f);

    // 动态缩放逻辑
    float camDist = glm::length(camPos);
    float specialExtent=std::abs(a);
    if(!isNakedSingularity)
    {
        specialExtent=std::max(specialExtent,float(std::hypot(double(r_outer),double(a))));
        specialExtent=std::max(specialExtent,float(std::hypot(double(r_inner),double(a))));
        specialExtent=std::max(specialExtent,std::abs(r_outer));
        specialExtent=std::max(specialExtent,std::abs(r_inner));
    }
    const double eqDisc=double(M)*M-double(Q2);
    if(eqDisc>=0.0)
    {
        const double root=std::sqrt(eqDisc);
        specialExtent=std::max(specialExtent,float(std::hypot(double(M)+root,double(a))));
        specialExtent=std::max(specialExtent,float(std::hypot(double(M)-root,double(a))));
    }
    float displayRadius = std::max({1.5f, camDist * 1.2f, specialExtent*1.10f});
    float scale = std::min(thirdWidth, canvas_sz.y) / (2.0f * displayRadius);

    // 坐标转换 Lambda 工具
    auto ToSideScreen = [&](float x, float y) -> ImVec2
    { return ImVec2(centerSide.x + x * scale, centerSide.y - y * scale); };
    // Penrose 坐标转换：以 tau = PI 作为中心基准点高度
    // 绘制辅助网格和标题
    ImU32 axisColor = IM_COL32(100, 100, 100, 150);
    draw_list->AddLine(ImVec2(centerSide.x, centerSide.y), ImVec2(canvas_p0.x + thirdWidth, centerSide.y), axisColor,
                       1.0f);
    draw_list->AddLine(ImVec2(centerSide.x, canvas_p0.y), ImVec2(centerSide.x, canvas_p0.y + canvas_sz.y), axisColor,
                       1.0f);
    // 面板分隔线
    draw_list->AddLine(ImVec2(canvas_p0.x + thirdWidth, canvas_p0.y),
                       ImVec2(canvas_p0.x + thirdWidth, canvas_p0.y + canvas_sz.y), IM_COL32(200, 200, 200, 255), 2.0f);
    draw_list->AddLine(ImVec2(canvas_p0.x + thirdWidth * 2.0f, canvas_p0.y),
                       ImVec2(canvas_p0.x + thirdWidth * 2.0f, canvas_p0.y + canvas_sz.y), IM_COL32(200, 200, 200, 255),
                       2.0f);
    draw_list->AddText(ImVec2(centerSide.x + 10, canvas_p0.y + 10), IM_COL32(255, 255, 255, 255),
                       "子午面 Meridian (Y-X)");
    std::string univText = !isAntiverse ? "宇宙 Universe " : "反宇宙 Antiverse ";
    univText += std::to_string(Universe);
    if (View && !_bGeodesicMode && double(r_ui) * (r_ui - 1.0) + View->A * View->A + View->Q2 < 0.0)
        univText += Outgoing ? "  IV" : "  II";
    draw_list->AddText(ImVec2(centerSide.x + 10, canvas_p0.y + 30),
                       !isAntiverse ? IM_COL32(200, 255, 200, 255) : IM_COL32(255, 150, 150, 255), univText.c_str());
    // 图例说明
    draw_list->AddText(ImVec2(centerSide.x + 10, canvas_p0.y + 50), IM_COL32(255, 255, 0, 255), "视线 Look");
    draw_list->AddText(ImVec2(centerSide.x + 10, canvas_p0.y + 65), IM_COL32(0, 255, 0, 255), "速度 Velocity");
    draw_list->AddText(ImVec2(centerSide.x + 10, canvas_p0.y + 80), IM_COL32(0, 200, 255, 255),
                       "轨迹 Trail (600 Rs)");

    auto SheetAlpha=[&](double r,int active,int inactive)
    { return (std::abs(r)<1e-12||((r<0.0)==isAntiverse))?active:inactive; };
    const ImU32 colOuterHorizon=IM_COL32(255,100,100,SheetAlpha(r_outer,255,28));
    const ImU32 colInnerHorizon=IM_COL32(100,150,255,SheetAlpha(r_inner,255,28));
    const ImU32 colSingularity=IM_COL32(255,0,255,255);

    auto GetCTCRoots = [&](float cosT, float sinT, float& r_out, float& r_in) -> bool
    {
        auto G = [&](float r)
        {
            float r2 = r * r;
            return (r2 + a2) * (r2 + a2 * cosT * cosT) + a2 * sinT * sinT * (2.0f * M * r - Q2);
        };
        const double c2=double(a2)*(1.0+double(cosT)*cosT);
        const double c1=2.0*double(M)*a2*double(sinT)*sinT;
        const double c0=double(a2)*a2*double(cosT)*cosT-double(a2)*Q2*double(sinT)*sinT;
        const float r_start=0.0f;
        const float r_end=-float(1.0+std::max({std::abs(c2),std::abs(c1),std::abs(c0)}));
        int steps = 512;
        float dr = (r_end - r_start) / steps;
        std::vector<float> roots;
        float prev_G = G(r_start);

        if (std::abs(prev_G) < 1e-5f)
        {
            roots.push_back(0.0f);
            prev_G = G(r_start + dr * 0.1f);
        }
        for (int k = 1; k <= steps; ++k)
        {
            float r = r_start + k * dr;
            float curr_G = G(r);
            if (curr_G * prev_G < 0.0f)
            {
                roots.push_back(r - dr * curr_G / (curr_G - prev_G));
            }
            prev_G = curr_G;
        }
        if (roots.size() >= 2)
        {
            r_out = roots[0];
            r_in = roots.back();
            return true;
        }
        else if (roots.size() == 1)
        {
            // One physical CTC root is one surface. Do not fabricate r=0 as
            // a second root; that previously looked like a fake inner surface.
            r_out = roots[0];
            r_in = roots[0];
            return true;
        }
        return false;
    };

    // 4. 计算和绘制几何边界
    const int segments = 511;
    std::vector<ImVec2> sideOutPts, sideInPts;
    ImVec2 prev_ergo_out, prev_ergo_in, prev_ctc_out, prev_ctc_in;
    bool prev_ergo_valid = false, prev_ctc_valid = false;

    for (int i = 0; i <= segments; ++i)
    {
        // 限制 theta 范围只乘 PI (即 0 到 180 度)，只生成右半面数据
        float theta = (static_cast<float>(i) / segments) * 3.14159265f;
        float cosTheta = std::cos(theta);
        float sinTheta = std::sin(theta);

        // --- 绘制正常宇宙下的静界 (Ergosphere) ---
        float ergo_discriminant = M * M - a2 * cosTheta * cosTheta - Q2;
        bool ergo_valid = (ergo_discriminant >= 0.0f);
        if (ergo_valid)
        {
            float sqrt_disc = std::sqrt(ergo_discriminant);
            float r_ergo_out = M + sqrt_disc, r_ergo_in = M - sqrt_disc;
            ImVec2 pt_ergo_out =
                ToSideScreen(std::sqrt(r_ergo_out * r_ergo_out + a2) * sinTheta, r_ergo_out * cosTheta);
            ImVec2 pt_ergo_in = ToSideScreen(std::sqrt(r_ergo_in * r_ergo_in + a2) * sinTheta, r_ergo_in * cosTheta);

            if (prev_ergo_valid)
            {
                draw_list->AddLine(prev_ergo_out, pt_ergo_out,
                    IM_COL32(150,255,150,SheetAlpha(r_ergo_out,200,20)),1.5f);
                draw_list->AddLine(prev_ergo_in, pt_ergo_in,
                    IM_COL32(255,200,50,SheetAlpha(r_ergo_in,200,20)),1.5f);
            }
            else if (i > 0)
            {
                draw_list->AddLine(pt_ergo_out,pt_ergo_in,
                    IM_COL32(150,255,150,SheetAlpha(r_ergo_out,200,20)),1.5f);
            }
            prev_ergo_out = pt_ergo_out;
            prev_ergo_in = pt_ergo_in;
        }
        else if (prev_ergo_valid)
            draw_list->AddLine(prev_ergo_out,prev_ergo_in,IM_COL32(150,255,150,120),1.5f);
        prev_ergo_valid = ergo_valid;

        // --- 绘制反宇宙中的 CTC 边界 ---
        float r_ctc_out, r_ctc_in;
        bool ctc_valid = GetCTCRoots(cosTheta, sinTheta, r_ctc_out, r_ctc_in);
        if (ctc_valid)
        {
            ImVec2 pt_ctc_out = ToSideScreen(std::sqrt(r_ctc_out * r_ctc_out + a2) * sinTheta, r_ctc_out * cosTheta);
            ImVec2 pt_ctc_in = ToSideScreen(std::sqrt(r_ctc_in * r_ctc_in + a2) * sinTheta, r_ctc_in * cosTheta);

            if (prev_ctc_valid)
            {
                draw_list->AddLine(prev_ctc_out,pt_ctc_out,
                    IM_COL32(200,100,255,SheetAlpha(r_ctc_out,255,25)),1.5f);
                draw_list->AddLine(prev_ctc_in,pt_ctc_in,
                    IM_COL32(200,100,255,SheetAlpha(r_ctc_in,255,25)),1.5f);
            }
            else if (i > 0)
            {
                draw_list->AddLine(pt_ctc_out,pt_ctc_in,
                    IM_COL32(200,100,255,SheetAlpha(r_ctc_out,255,25)),1.5f);
            }
            prev_ctc_out = pt_ctc_out;
            prev_ctc_in = pt_ctc_in;
        }
        else if (prev_ctc_valid)
            draw_list->AddLine(prev_ctc_out,prev_ctc_in,IM_COL32(200,100,255,isAntiverse?220:35),1.5f);
        prev_ctc_valid = ctc_valid;

        // --- 绘制正常宇宙视界 ---
        if (!isNakedSingularity)
        {
            sideOutPts.push_back(ToSideScreen(std::sqrt(r_outer * r_outer + a2) * sinTheta, r_outer * cosTheta));
            sideInPts.push_back(ToSideScreen(std::sqrt(r_inner * r_inner + a2) * sinTheta, r_inner * cosTheta));
        }
    }

    if (!isNakedSingularity)
    {
        draw_list->AddPolyline(sideOutPts.data(), sideOutPts.size(), colOuterHorizon, ImDrawFlags_None, 2.0f);
        draw_list->AddPolyline(sideInPts.data(), sideInPts.size(), colInnerHorizon, ImDrawFlags_None, 2.0f);
    }

    // 5. 绘制奇环 (a)
    draw_list->AddCircleFilled(ToSideScreen(std::abs(a), 0.0f), 4.0f, colSingularity);

    auto IsInCanvas = [&](ImVec2 p)
    {
        return p.x >= canvas_p0.x && p.x <= canvas_p0.x + canvas_sz.x && p.y >= canvas_p0.y &&
               p.y <= canvas_p0.y + canvas_sz.y;
    };

    // 6. 绘制轨迹历史 (基于长度渐隐)

    for (size_t i = 1; i < _Debug.TrajectoryHistory.size(); ++i)
    {
        const auto& p1 = _Debug.TrajectoryHistory[i - 1];
        const auto& p2 = _Debug.TrajectoryHistory[i];

        // 避免跨越奇环/宇宙跳变时出现的长虚假连线
        if (p1.UniverseSign != p2.UniverseSign)
            continue;

        // 计算该线段距离最新相机的“累计长度”，从而得到 alpha
        float trailDepth = _Debug.TotalOdometer - p2.Odometer;
        float alpha = 1.0f - (trailDepth / MAX_TRAIL_LENGTH);
        alpha = std::clamp(alpha, 0.0f, 1.0f);

        // 颜色：当前宇宙用青色，不同宇宙用暗红色
        bool isCurrentUniv = (p1.UniverseSign == displaySheet);
        ImU32 col =
            isCurrentUniv ? IM_COL32(0, 200, 255, (int)(alpha * 255)) : IM_COL32(255, 50, 50, (int)(alpha * 150));

        float rho1 = std::sqrt(p1.Pos.x * p1.Pos.x + p1.Pos.z * p1.Pos.z);
        float rho2 = std::sqrt(p2.Pos.x * p2.Pos.x + p2.Pos.z * p2.Pos.z);

        ImVec2 s1 = ToSideScreen(rho1, p1.Pos.y);
        ImVec2 s2 = ToSideScreen(rho2, p2.Pos.y);

        if (IsInCanvas(s1) || IsInCanvas(s2))
            draw_list->AddLine(s1, s2, col, 1.5f);
    }

    // 7. 绘制相机位置、朝向矢量以及速度矢量

    ImU32 camColor = IM_COL32(255, 255, 0, 255); // 黄色：朝向
    ImU32 velColor = IM_COL32(0, 255, 0, 255);   // 绿色：速度

    float rho_cam = std::sqrt(camPos.x * camPos.x + camPos.z * camPos.z);
    ImVec2 camSidePos = ToSideScreen(rho_cam, camPos.y);

    // 计算朝向矢量屏幕坐标
    float drho = (rho_cam > 1e-6f) ? ((camPos.x * camDir.x + camPos.z * camDir.z) / rho_cam)
                                   : std::sqrt(camDir.x * camDir.x + camDir.z * camDir.z);
    float camLineLen = std::fmax(1.5f, camDist * 0.15f);
    ImVec2 camSideDir = ToSideScreen(rho_cam + drho * camLineLen, camPos.y + camDir.y * camLineLen);

    // 计算速度矢量屏幕坐标
    ImVec2 velSideDir;
    bool hasVelocity = false;
    float vLen = glm::length(camVel);
    if (vLen > 1e-5f)
    {
        hasVelocity = true;
        glm::vec3 vDir = camVel / vLen;
        // 动态缩放速度线长度 (根据速率伸缩，最大限制3倍朝向基准线，以防飞出屏幕)
        float drawLen = camLineLen * std::clamp(vLen * 1.5f, 0.5f, 3.0f);

        float vDrho = (rho_cam > 1e-6f) ? ((camPos.x * vDir.x + camPos.z * vDir.z) / rho_cam)
                                        : std::sqrt(vDir.x * vDir.x + vDir.z * vDir.z);
        velSideDir = ToSideScreen(rho_cam + vDrho * drawLen, camPos.y + vDir.y * drawLen);
    }

    if (IsInCanvas(camSidePos))
    {
        if (hasVelocity)
            draw_list->AddLine(camSidePos, velSideDir, velColor, 2.5f);
        draw_list->AddLine(camSidePos, camSideDir, camColor, 2.0f);
        draw_list->AddCircleFilled(camSidePos, 5.0f, camColor);
    }
    // Live vectors are not historical trace samples: boosts, head motion and
    // the frozen causal bridge must update the arrows without moving the trail.
    Orb::Vec4 liveVelocity{},liveLook{};
    if(_bGeodesicMode)
    {
        const auto u=Tangent;
        const auto d=View ? View->Look : _Geodesic.LookRay(_FreeCamera->GetOrientation());
        liveVelocity={u.x,u.y,u.z,u.w};
        liveLook={d.x,d.y,d.z,d.w}; // do NOT drop the optical axis' time component
    }
    else
    {
        liveVelocity={camVel.x,camVel.y,camVel.z,1.0};
        liveLook={camDir.x,camDir.y,camDir.z,0.0};
    }
    const Penrose::Model topModel(0.5,double(a),double(Q2));
    if(_bGeodesicMode)
    {
        DrawOrbitPanel(draw_list,ImVec2(canvas_p0.x+thirdWidth,canvas_p0.y),
                       ImVec2(thirdWidth,canvas_sz.y),_Debug.Orbit,liveVelocity,liveLook);
    }
    else
    {
        DrawFreeKSTopPanel(draw_list,ImVec2(canvas_p0.x+thirdWidth,canvas_p0.y),
                           ImVec2(thirdWidth,canvas_sz.y),topModel,camPos,camDir,camVel,
                           displaySheet,_Debug.TrajectoryHistory,
                           _Debug.TotalOdometer,MAX_TRAIL_LENGTH);
    }
    DrawPenrosePanel(draw_list,ImVec2(canvas_p0.x+thirdWidth*2.0f,canvas_p0.y),
                     ImVec2(thirdWidth,canvas_sz.y),_Debug.Penrose,_bGeodesicMode || View.has_value(),
                     View ? View->Extended : _Settings.BlackHoleArgs.Whitehole!=0);
    // Custom ImDrawList geometry does not reserve layout space by itself.
    // Register the canvas so the child can scroll to every panel.
    ImGui::Dummy(canvas_sz);
    ImGui::EndChild();
    ImGui::End();
}

} // namespace Npgs
