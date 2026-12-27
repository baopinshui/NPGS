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
        { radii.push_back(f*scale); if(!m.Spherical())radii.push_back(-f*scale); }
    }
    else if(band==Pen::Band::Exterior)
        for(double f:{0.02,0.1,0.4,1.0,2.0,5.0,12.0}) radii.push_back(m.RPlus+f*scale);
    else if(band==Pen::Band::Between)
    {
        const double lower=m.Spherical()?std::max(0.0,m.RMinus):m.RMinus;
        for(double f:{0.03,0.15,0.35,0.5,0.65,0.85,0.97})
            radii.push_back(lower+(m.RPlus-lower)*f);
    }
    else if(m.Spherical())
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
    else if(band==Pen::Band::Interior) drawZero=true;
    else if(band==Pen::Band::Between && !m.HasAccessibleInnerBlock()) drawZero=true;
    if(drawZero) grid.ZeroRadius=PenroseRadiusCurve(m,0.0);
    return grid;
}

static void PenroseControls(Pen::Session& session)
{
    auto& state=session.Plot;
    if(ImGui::CollapsingHeader("Penrose: conformal coordinates / 3-cycle"))
    {
        ImGui::TextWrapped("Symmetry-axis Kerr-Newman (1+1), with THREE identified universes. This is not a causal projection of every 4D direction.");
        ImGui::Checkbox("Global Killing-time rolling",&state.FollowTime);
        ImGui::SameLine();
        if(ImGui::Button("Reset time offset"))state.RollingTime=0.0;
        ImGui::Text("Shared time offset: %.8g Rs/c",state.RollingTime);
        ImGui::InputDouble("Equal-t spacing",&state.GridTimeStep,0.5,2.0,"%.3f");
        state.GridTimeStep=std::clamp(state.GridTimeStep,0.01,1e6);
        ImGui::Text("Trace: %zu steps / %zu chart switches / %zu horizon crossings",
                    session.AcceptedSteps,session.ChartChanges,session.HorizonCrossings);
        ImGui::Text("Scene universe: %d | diagram: %d",session.SceneUniverse,
                    state.Physics.Kind==Pen::Geometry::NoHorizon?session.SceneUniverse:
                    Pen::Mod3(session.Current.UniverseIndex));
        ImGui::TextWrapped("%s",session.Status.c_str());
        ImGui::TextWrapped("%s",state.Message.c_str());
        static const char* choices="I (right exterior)\0I' (left exterior)\0II\0III (left inner)\0III' (right inner)\0IV\0Extremal exterior\0Extremal interior\0No horizon\0\0";
        ImGui::Combo("Initial atlas block",&state.AnchorChoice,choices);
        if(ImGui::Button("Re-anchor here / clear trail"))
            session.Reanchor(static_cast<Pen::Region>(state.AnchorChoice));
        ImGui::TextWrapped("Re-anchor only chooses a new initial sheet. Subsequent cells come from ordered numerical path events, never from CausalSign.");
    }
}

static void DrawPenrosePanel(ImDrawList* draw, ImVec2 topLeft, ImVec2 size,
                             Pen::Session& session)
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
    draw->AddText(ImVec2(topLeft.x+8,topLeft.y+7),white,"Carter-Penrose: axis metric / 3-cycle");
    char label[200];
    const char* kind=m.Kind==Pen::Geometry::TwoSimpleHorizons?"simple horizons":
                     m.Kind==Pen::Geometry::DoubleHorizon?"double horizon":"no horizon";
    std::snprintf(label,sizeof(label),"%s | universe %d | t0 %.4g",kind,
                  m.Kind==Pen::Geometry::NoHorizon?session.SceneUniverse:Pen::Mod3(sample.UniverseIndex),state.RollingTime);
    draw->AddText(ImVec2(topLeft.x+8,topLeft.y+24),white,label);
    if(!state.HasAnchor)
        draw->AddText(ImVec2(topLeft.x+8,topLeft.y+42),outer,"Atlas unresolved: open Penrose controls.");
    else
    {
        std::snprintf(label,sizeof(label),"Block %s | %zu samples | %s",
            Pen::RegionName(m.CellRegion(state.CurrentCell)),state.History.size(),
            session.Geodesic?"integrator trace":"free BL camera");
        draw->AddText(ImVec2(topLeft.x+8,topLeft.y+42),white,label);
    }
    const float plotHeight=std::max(1.0f,size.y-88.0f);
    const float plotWidth=std::max(1.0f,size.x-16.0f);
    const double lowT=m.Kind==Pen::Geometry::TwoSimpleHorizons?-4.15:
                      m.Kind==Pen::Geometry::DoubleHorizon?-2.15:-1.15;
    const double highT=m.Kind==Pen::Geometry::TwoSimpleHorizons?9.15:
                       m.Kind==Pen::Geometry::DoubleHorizon?5.15:1.15;
    const double centerT=(lowT+highT)*0.5;
    const double halfWidth=m.Kind==Pen::Geometry::DoubleHorizon?1.65:2.25;
    const double scale=std::min(double(plotWidth)/(2.0*halfWidth),double(plotHeight)/(highT-lowT));
    const double centerX=m.Kind==Pen::Geometry::DoubleHorizon?-0.5:0.0;
    const ImVec2 center(topLeft.x+size.x*0.5f,topLeft.y+63.0f+plotHeight*0.5f);
    auto screenXY=[&](double x,double t)
    { return ImVec2(center.x+float((x-centerX)*scale),center.y-float((t-centerT)*scale)); };
    auto screenPoint=[&](const Pen::Point& p)
    { return screenXY(p.X(),Pen::PeriodicT(m,p.T(),p.X())); };
    auto projectedLine=[&](const Pen::Point& a,const Pen::Point& b,ImU32 color,float width)
    {
        for(const auto& part:Pen::PeriodicSegments(m,a.X(),a.T(),b.X(),b.T()))
            draw->AddLine(screenXY(part.X0,part.T0),screenXY(part.X1,part.T1),color,width);
    };
    auto line=[&](Pen::Cell c,double p1,double q1,double p2,double q2,ImU32 color,float width)
    { projectedLine(m.FromBase(c,p1,q1),m.FromBase(c,p2,q2),color,width); };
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
        for(const auto& c:grid.TimeCurves)curve(cell,c,gridT,1.0f);
        for(const auto& c:grid.RadiusCurves)curve(cell,c,gridR,1.0f);
        const bool cutLow=m.Spherical() && (band==Pen::Band::Interior || m.Kind==Pen::Geometry::NoHorizon);
        const bool cutHigh=m.Spherical() && band==Pen::Band::Between && !m.HasAccessibleInnerBlock();
        ImU32 low=white,high=white;
        if(m.Kind==Pen::Geometry::TwoSimpleHorizons)
        {
            if(band!=Pen::Band::Interior)low=outer;
            if(band!=Pen::Band::Exterior)high=inner;
            if(!cutLow){line(cell,0,0,0,1,low,1.6f);line(cell,0,0,1,0,low,1.6f);}
            if(!cutHigh){line(cell,1,0,1,1,high,1.6f);line(cell,0,1,1,1,high,1.6f);}
        }
        else
        {
            if(m.Kind==Pen::Geometry::DoubleHorizon)
            {if(band==Pen::Band::Exterior)low=extremal;else high=extremal;}
            if(!cutLow){line(cell,0,0,0,1,low,1.6f);line(cell,0,1,1,1,low,1.6f);}
            if(!cutHigh){line(cell,0,0,1,0,high,1.6f);line(cell,1,0,1,1,high,1.6f);}
        }
        curve(cell,grid.ZeroRadius,zero,2.0f);
        // Position the label at an actual event rather than a possibly excised
        // geometric diamond centre (important for RN and Schwarzschild r=0).
        double rr;
        if(band==Pen::Band::Exterior)rr=m.Kind==Pen::Geometry::NoHorizon?2*m.M:m.RPlus+2*m.M;
        else if(band==Pen::Band::Between)rr=(m.RPlus+(m.Spherical()?std::max(0.0,m.RMinus):m.RMinus))/2.0;
        else rr=m.Spherical()?m.RMinus/2.0:m.RMinus-m.M;
        const Pen::Point tag=m.ProjectBL(cell,rr,state.RollingTime,state.RollingTime);
        if(tag.Valid())
        {
            const ImVec2 p=screenPoint(tag);
            std::snprintf(label,sizeof(label),"%s [%d]",Pen::RegionName(m.CellRegion(cell)),
                          m.Kind==Pen::Geometry::NoHorizon?session.SceneUniverse:Pen::Mod3(m.Index(cell)));
            draw->AddText(ImVec2(p.x+3,p.y-12),white,label);
        }
    }

    // Paired cut edges: crossing the upper 2->0 edge continues at the
    // correspondingly marked lower edge. No line spans the whole diagram.
    if(m.Kind==Pen::Geometry::TwoSimpleHorizons && m.HasAccessibleInnerBlock())
    {
        for(double base:{-3.0,9.0})
        {
            draw->AddLine(screenXY(-1,base-1),screenXY(0,base),extremal,2.4f);
            draw->AddLine(screenXY(0,base),screenXY(1,base-1),extremal,2.4f);
            const ImVec2 p=screenXY(0,base);
            draw->AddText(ImVec2(p.x+7,p.y-6),extremal,"2 <-> 0");
        }
    }
    else if(m.Kind==Pen::Geometry::DoubleHorizon)
    {
        for(double base:{-1.0,5.0})
        {
            draw->AddLine(screenXY(-1,base-1),screenXY(0,base),extremal,2.4f);
            const ImVec2 p=screenXY(-.5,base-.5);
            draw->AddText(ImVec2(p.x+7,p.y-6),extremal,"2 <-> 0");
        }
    }
    Pen::Point previous;bool havePrevious=false;
    for(const auto& recorded:state.History)
    {
        const Pen::Point p=Pen::ProjectSample(m,recorded,state.RollingTime);
        if(!p.Valid()){havePrevious=false;continue;}
        // No "cycle != previous cycle" rejection and no arbitrary long-line
        // threshold: topology has already been checked when accepting samples.
        if(havePrevious && !recorded.BreakBefore)
            projectedLine(previous,p,trail,1.8f);
        previous=p;havePrevious=true;
    }
    if(state.HasAnchor)
    {
        const Pen::Recorded current{sample,state.CurrentCell,false,state.Distance};
        const Pen::Point p=Pen::ProjectSample(m,current,state.RollingTime);
        if(p.Valid())for(const auto& copy:Pen::PeriodicPointCopies(m,p.X(),p.T()))
            draw->AddCircleFilled(screenXY(copy[0],copy[1]),4.5f,now);
    }
    draw->PopClipRect();
    draw->AddText(ImVec2(topLeft.x+8,bottomRight.y-19),white,
                  m.Spherical()?"t: blue | r: gray | r=0 singular: pink":
                                "t: blue | r: gray | r=0 regular: pink");
    draw->PopClipRect();
}
} // namespace

