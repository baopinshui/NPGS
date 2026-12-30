// Included by StellarCatalog.cpp: generation adapters share its anonymous namespace.
namespace Npgs::World
{
const FCatalogSystem* FStellarCatalog::FindSystem(std::uint32_t Id) const
{
    if (auto It = _SystemIds.find(Id); It != _SystemIds.end()) return &_Systems[It->second];
    const auto* Member = Find(Id);
    return Member && Member->System ? &_Systems[Member->System - 1] : nullptr;
}

const FCatalogJointOrbit* FStellarCatalog::JointOrbit(std::uint32_t Id) const
{
    const auto* System = FindSystem(Id);
    const auto* Member = System ? Find(System->Members[0]) : nullptr;
    if (!Member || !Member->Motion) return nullptr;
    const auto& Orbit = _Orbits[_Motions[Member->Motion - 1].Orbit];
    return Orbit.Kind == ECatalogOrbitKind::Joint ? &_JointOrbits[Orbit.Joint] : nullptr;
}

std::uint32_t FStellarCatalog::JointSlot(std::uint32_t Id) const
{
    const auto* Orbit = JointOrbit(Id);
    return Orbit ? std::uint32_t(Orbit - _JointOrbits.data()) : ~0u;
}

FConicHistory FStellarCatalog::JointHistory(std::uint32_t Id) const
{
    auto Slot = JointSlot(Id);
    if (Slot == ~0u) throw std::out_of_range("Unknown joint history");
    return _JointHistories[Slot];
}

std::vector<FCatalogJointQuery> FStellarCatalog::PredictJointQueries(std::span<const FCatalogJointQuery> Requests,
    std::span<const std::uint32_t> RequiredSystems) const
{
    std::vector<FCatalogJointQuery> Result;
    Result.reserve(Requests.size() + RequiredSystems.size());
    for (auto Query : Requests)
    {
        auto Slot = JointSlot(Query.System);
        if (Slot == ~0u) continue;
        if (Query.Version)
        {
            if (Query.Generation != _Frame.Generation || !_Frame.JointVersions
                || Query.Version != (*_Frame.JointVersions)[Slot]) continue;
            if (Query.ReferenceValid)
            {
                double Shift = (Query.Reference - ResolveObservedSystem(Query.System).Time).ToDouble();
                Query.BeginSeconds += Shift;
                Query.EndSeconds += Shift;
            }
        }
        Query.Reference = ResolveObservedSystem(Query.System).Time;
        Result.push_back(Query);
    }
    for (auto Id : RequiredSystems)
        Result.push_back({Id, 0.0, 0.0});
    std::erase_if(Result, [&](const auto& Query) { return !JointOrbit(Query.System); });
    for (auto& Query : Result)
    {
        const auto* Orbit = JointOrbit(Query.System);
        // 两段域尺度的传播和源迟滞作为预取；临界绕行继续按真实缺失反馈扩展。
        double Radius = 1.5 * (Orbit->Separation + 2.0 * Visibility.DomainRadius
            * (Orbit->Mass[0] + Orbit->Mass[1]));
        double Margin = 4.0 * Radius * Orbit->LengthUnitMeters / 299792458.0;
        Query.BeginSeconds -= Margin;
        Query.EndSeconds += Margin;
    }
    return Result;
}

FCatalogJointMotionGpu FStellarCatalog::PrepareJointMotion(std::uint32_t Id, FInstant Reference,
    std::span<const glm::dvec2> Intervals, double UnitMeters,
    std::shared_ptr<const FCatalogWorldlineBlock>& Worldline)
{
    double BeginSeconds = std::numeric_limits<double>::infinity();
    double EndSeconds = -BeginSeconds;
    for (auto Interval : Intervals)
    {
        if (!std::isfinite(Interval.x) || !std::isfinite(Interval.y) || Interval.x > Interval.y)
            throw std::invalid_argument("Invalid joint motion query interval");
        BeginSeconds = std::min(BeginSeconds, Interval.x);
        EndSeconds = std::max(EndSeconds, Interval.y);
    }
    const auto* Data = JointOrbit(Id);
    if (!Data || !(UnitMeters > 0.0) || !std::isfinite(UnitMeters)
        || !std::isfinite(BeginSeconds) || !std::isfinite(EndSeconds) || BeginSeconds > EndSeconds)
        throw std::invalid_argument("Invalid joint motion query interval");
    Binary::FBinaryMotion Motion(Data->Separation, Data->Mass[0], Data->Spin[0], Data->Spin[1],
        Data->Mass[1], Data->Charge[0], Data->Charge[1], Data->Conic, JointHistory(Id));
    double Scale = Motion.SYS.m * Data->LengthUnitMeters / UnitMeters;
    double ReferenceTime = (Reference - Data->Epoch).ToDouble()
        * (299792458.0 / (Data->LengthUnitMeters * Motion.SYS.m));
    auto& Trajectory = *Motion.ConicTrajectory;
    bool FrameReady;
    double FrameTime = Trajectory.AvailableTime(ReferenceTime, FrameReady);
    auto Frame = Motion.ComputeKinematics(FrameTime * Motion.SYS.m, 0.0);
    auto FrameCenter = Motion.ConicPointCenter;
    _ObservationReady = _ObservationReady && FrameReady;
    FCatalogJointMotionGpu Result;
    std::array<double, 3> Bounds{};
    double Begin = BeginSeconds * (299792458.0 / UnitMeters);
    double End = EndSeconds * (299792458.0 / UnitMeters);
    Result.Coverage = glm::vec2(Begin, End);
    if (double(Result.Coverage.x) > Begin)
        Result.Coverage.x = std::nextafter(Result.Coverage.x, -std::numeric_limits<float>::infinity());
    if (double(Result.Coverage.y) < End)
        Result.Coverage.y = std::nextafter(Result.Coverage.y, std::numeric_limits<float>::infinity());
    // 将 GPU 实际可请求的浮点端点也计入准备范围；不夹紧时间或用末段外推。
    double FirstTime = ReferenceTime + double(Result.Coverage.x) / Scale;
    double LastTime = ReferenceTime + double(Result.Coverage.y) / Scale;
    Trajectory.Request(FirstTime, LastTime, false);
    // 数据未就绪时只声明真实覆盖范围；GPU 保留端点读出并继续报告缺失事件。
    double AvailableEnd = std::isfinite(Trajectory.MergerEnd)
        ? std::numeric_limits<double>::infinity() : Trajectory.Last.Time;
    if (LastTime < Trajectory.First.Time)
    {
        FirstTime = Trajectory.First.Time;
        LastTime = Trajectory.FirstSegmentEnd();
    }
    else if (FirstTime > AvailableEnd)
    {
        FirstTime = Trajectory.LastSegmentBegin();
        LastTime = AvailableEnd;
    }
    else
    {
        FirstTime = std::max(FirstTime, Trajectory.First.Time);
        LastTime = std::min(LastTime, AvailableEnd);
    }
    double CoveredBegin = (FirstTime - ReferenceTime) * Scale;
    double CoveredEnd = (LastTime - ReferenceTime) * Scale;
    Result.Coverage = glm::vec2(CoveredBegin, CoveredEnd);
    if (double(Result.Coverage.x) < CoveredBegin)
        Result.Coverage.x = std::nextafter(Result.Coverage.x, std::numeric_limits<float>::infinity());
    if (double(Result.Coverage.y) > CoveredEnd)
        Result.Coverage.y = std::nextafter(Result.Coverage.y, -std::numeric_limits<float>::infinity());
    // 浮点时间经拆分倒数映射后也必须位于真实区间内；不能只检查 double 端点。
    if (Binary::Conic::WorldlineTimeDifference(ReferenceTime, Result.Coverage.x, 1.0 / Scale, FirstTime) < 0.0f)
        Result.Coverage.x = std::nextafter(Result.Coverage.x, std::numeric_limits<float>::infinity());
    if (Binary::Conic::WorldlineTimeDifference(ReferenceTime, Result.Coverage.y, 1.0 / Scale, LastTime) > 0.0f)
        Result.Coverage.y = std::nextafter(Result.Coverage.y, -std::numeric_limits<float>::infinity());
    Motion.RefreshConicRemnant();
    if (FirstTime < Trajectory.MergerEnd)
    {
        FCatalogWorldlineBlocks Children;
        auto AddBlock = [&](auto& History) {
            auto Key = std::tuple(Motion.ConicId, History.Begin, History.End);
            auto& Cached = _WorldlineBlocks[Key];
            auto Child = Cached.lock();
            if (!Child)
            {
                // GPU 已持有的块不依赖 CPU 热系数；只有真正缺失的上传块才触发重建。
                if (History.RenderSegments().empty()) Trajectory.RequestRead(History, false);
                if (History.RenderSegments().empty()) { _ObservationReady = false; return; }
                Trajectory.Touch(History);
                const auto& Segments = History.RenderSegments();
                auto Block = std::make_shared<FCatalogWorldlineBlock>();
                Block->Model = Motion.ConicId;
                Block->Begin = Segments.front().Begin;
                Block->End = Segments.back().End;
                Block->Reference = std::midpoint(Block->Begin, Block->End);
                auto Range = Binary::Conic::AppendWorldline(Segments,
                    Trajectory.PlanarSymmetry, Block->Reference, 1.0, Block->Coefficients);
                Block->Range = glm::vec4(0.0f, float(Range.Count), 0.0f, Range.EndLow);
                Block->Stride = Range.Stride;
                for (const auto& Segment : Segments)
                    for (unsigned I = 0; I < Bounds.size(); ++I)
                        Block->Bounds[I] = std::max(Block->Bounds[I], Segment.Bounds[I]);
                Child = std::move(Block);
                Cached = Child;
            }
            Children.push_back(std::move(Child));
        };
        for (auto Interval : Intervals)
        {
            double RequestedBegin = ReferenceTime + Interval.x * (299792458.0 / UnitMeters) / Scale;
            double RequestedEnd = ReferenceTime + Interval.y * (299792458.0 / UnitMeters) / Scale;
            double SelectedBegin = std::clamp(RequestedBegin, FirstTime, LastTime);
            double SelectedEnd = std::clamp(RequestedEnd, FirstTime, LastTime);
            if (SelectedBegin >= Trajectory.MergerEnd) continue;
            // CPU 冷块只排队重建；缺口保留给 GPU 反馈，不能上传跨越缺口的假连续范围。
            Trajectory.VisitBlocks(SelectedBegin, SelectedEnd, AddBlock);
        }
        if (Children.empty())
        {
            // 未就绪阶段复用真实存在的端点块，其余事件仍由覆盖检查报告缺失。
            bool Ready;
            double Available = Trajectory.AvailableTime(FrameTime, Ready);
            Trajectory.VisitBlocks(Available, Available, AddBlock);
        }
        std::sort(Children.begin(), Children.end(), [](const auto& A, const auto& B) { return A->Begin < B->Begin; });
        Children.erase(std::unique(Children.begin(), Children.end()), Children.end());
        std::size_t DirectoryWords = 3 * Children.size();
        if (Trajectory.MergerContinuation)
            DirectoryWords += Motion.RingCurveWords;
        if (!Worldline || Worldline->Children != Children || Worldline->Coefficients.size() != DirectoryWords)
        {
            auto Directory = std::make_shared<FCatalogWorldlineBlock>();
            Directory->Model = Motion.ConicId;
            Directory->Begin = Children.front()->Begin;
            Directory->End = Children.back()->End;
            Directory->Stride = Children.front()->Stride;
            Directory->Range = glm::vec4(0.0f, float(Children.size()), 0.0f, 0.0f);
            Directory->Coefficients.reserve(DirectoryWords);
            std::size_t Offset = DirectoryWords;
            auto Split = [](double Time) { return glm::vec2(float(Time), float(Time - double(float(Time)))); };
            for (const auto& Child : Children)
            {
                Directory->Coefficients.emplace_back(Split(Child->Begin), Split(Child->End));
                Directory->Coefficients.emplace_back(glm::uintBitsToFloat(std::uint32_t(Offset)), Child->Range.y, float(Child->Stride), Child->Range.w);
                Directory->Coefficients.emplace_back(Split(Child->Reference), 0.0f, 0.0f);
                Offset += Child->Coefficients.size();
                for (unsigned I = 0; I < Bounds.size(); ++I)
                    Directory->Bounds[I] = std::max(Directory->Bounds[I], Child->Bounds[I]);
            }
            Motion.AppendRingCurves(Directory->Coefficients);
            Directory->Children = std::move(Children);
            Worldline = std::move(Directory);
        }
        Result.Range = Worldline->Range;
        Result.Stride = Worldline->Stride;
        Bounds = Worldline->Bounds;
        Result.WorldlineTimeOffset = glm::vec2(float(ReferenceTime), float(ReferenceTime - double(float(ReferenceTime))));
    }
    if (LastTime >= Trajectory.MergerEnd || ReferenceTime >= Trajectory.MergerEnd)
    {
        const auto& C = Trajectory.MergerCenter;
        const auto& V = Trajectory.KickVelocity;
        glm::dvec3 Center(C.x, C.y, C.z), Velocity(V.x, V.y, V.z);
        // 本帧已是残骸时，渲染沿整条惯性世界线查询；包络也覆盖合并前的查询时刻。
        double RemnantBegin = ReferenceTime >= Trajectory.MergerEnd
            ? FirstTime : std::max(FirstTime, Trajectory.MergerEnd);
        for (double Time : {RemnantBegin, LastTime})
        {
            auto Offset = (Time - Trajectory.MergerEnd) * Velocity;
            double Radius = glm::length(Center + Offset) + 64.0 * std::numeric_limits<float>::epsilon()
                * (glm::length(Center) + glm::length(Offset));
            for (auto& Bound : Bounds) Bound = std::max(Bound, Radius);
        }
    }
    for (unsigned I = 0; I < Bounds.size(); ++I)
        Result.BoundRadii[I] = std::nextafter(float(Scale * Bounds[I]), std::numeric_limits<float>::infinity());
    // 包络只增长，已有页与异步天空快照按公共失效链更新；未请求的时间区间不由本包保证。
    const auto& System = *FindSystem(Id);
    std::vector<std::uint32_t> Changed;
    for (unsigned I = 0; I < System.Members.size(); ++I)
    {
        auto Source = _IdToIndex.at(System.Members[I]);
        auto& Member = _Stars[Source];
        double RequiredRadius = double(std::max(Result.BoundRadii[1], Result.BoundRadii[2])) * UnitMeters;
        if (RequiredRadius <= Member.OrbitBound) continue;
        // 先消耗已留的包络余量，再扩大；否则每次微小增长仍会重建空间树。
        double Radius = 1.5 * RequiredRadius;
        Member.OrbitBound = Radius;
        _Motions[Member.Motion - 1].Bound = Radius;
        _DirtyMotions.push_back(Member.Motion - 1);
        Changed.push_back(Source);
    }
    if (!Changed.empty())
    {
        _MotionPrepared = _MotionSelection.Valid = false;
        RefitSources(Changed);
    }
    Result.Orientation = glm::vec4(Data->Orientation.x, Data->Orientation.y,
        Data->Orientation.z, Data->Orientation.w);
    Result.LengthScale = float(Scale);
    Result.MergerTime = float((Trajectory.MergerEnd - ReferenceTime) * Scale);
    const auto& Center = Trajectory.MergerCenter;
    const auto& Velocity = Trajectory.KickVelocity;
    Result.MergerCenter = glm::vec4(Center.x, Center.y, Center.z, 0.0);
    Result.KickVelocity = glm::vec4(Velocity.x, Velocity.y, Velocity.z, 0.0);
    double UnitScale = Data->LengthUnitMeters / UnitMeters;
    auto& Clock = Result.Binary;
    Clock.ConicParameters = glm::vec4(Data->Conic.Energy, Data->Conic.AngularMomentum, Data->Conic.Enabled ? 1.0 : 0.0, 0.0);
    Clock.PrimaryMass = float(Data->Mass[0] * UnitScale);
    Clock.SecondaryMass = float(Data->Mass[1] * UnitScale);
    Clock.PrimarySpin = glm::vec4(Data->Orientation * Data->Spin[0] * UnitScale, 0.0);
    Clock.SecondarySpin = glm::vec4(Data->Orientation * Data->Spin[1] * UnitScale, 0.0);
    Clock.PrimaryCharge = float(Data->Charge[0]);
    Clock.SecondaryCharge = float(Data->Charge[1]);
    Clock.InitialSeparation = float(Data->Separation * UnitScale);
    Clock.CatalogJoint = JointSlot(Id);
    Motion.PrepareReferenceClock(Clock, ReferenceTime * Motion.SYS.m, UnitScale);
    Clock.WorldlineTimeOffset = Result.WorldlineTimeOffset;
    Clock.ConicRange.x = Result.Range.x;
    Clock.ConicRange.y = Result.Range.y;
    Clock.ConicRange.w = Result.Range.w;
    Clock.OrbitalCoefficients.y = float(Result.Stride);
    Clock.MotionBegin = Result.Coverage.x;
    Clock.MotionEnd = Result.Coverage.y;
    glm::dvec2 Remnant(2.0 * Motion.SYS.M_fin * Data->LengthUnitMeters / 2953.339382 * kSolarMass,
        glm::length(Motion.SYS.a_fin_up));
    if (_Frame.Materials->JointRemnants[Clock.CatalogJoint] != Remnant)
        UpdateJointMaterials(System.Id, Remnant);
    Result.Sources = glm::uvec4(System.Id, _IdToIndex.at(System.Members[0]), _IdToIndex.at(System.Members[1]),
        _Frame.Materials->JointEntries[Clock.CatalogJoint] + 1u);
    Result.Methods = glm::ivec4(Data->Methods, 0);
    Result.Contents = glm::ivec4(Data->Contents, 0);
    Result.FrameSeparation = float(glm::length(Frame.X1_up - Frame.X2_up) * UnitScale);
    Result.UnitScale = float(UnitScale);
    glm::dvec4 CenterOffset(Data->Orientation * FrameCenter * UnitScale, 0.0);
    Result.ObservationCenter = glm::vec4(CenterOffset);
    Result.ObservationCenterLow = glm::vec4(CenterOffset - glm::dvec4(Result.ObservationCenter));
    double MemberWeight = BinaryObservationMemberWeight(glm::length(Frame.X1_up - Frame.X2_up),
        Motion.SYS.m, Visibility.DomainRadius);
    for (unsigned Member = 0; Member < 2; ++Member)
    {
        auto Local = FrameCenter + MemberWeight * ((Member == 0 ? Frame.X1_up : Frame.X2_up) - FrameCenter);
        glm::dvec4 Position(Data->Orientation * Local * UnitScale, 0.0);
        Result.ObservationMembers[Member] = glm::vec4(Position);
        Result.ObservationMembersLow[Member] = glm::vec4(Position - glm::dvec4(Result.ObservationMembers[Member]));
    }
    return Result;
}

bool FStellarCatalog::SetObjectEpoch(std::uint32_t Id, FInstant Epoch)
{
    const auto* Existing = JointOrbit(Id);
    if (!Existing) return false;
    auto Orbit = *Existing;
    Orbit.Epoch = Epoch;
    return UpdateJointOrbit(Id, Orbit);
}

bool FStellarCatalog::UpdateJointOrbit(std::uint32_t Id, const FCatalogJointOrbit& Orbit)
{
    const auto* Existing = JointOrbit(Id);
    const auto* System = FindSystem(Id);
    if (!Existing || !System) return false;
    for (int I = 0; I < 3; ++I)
        if (Orbit.Methods[I] < 0 || Orbit.Methods[I] > 1 || Orbit.Contents[I] < 0 || Orbit.Contents[I] > 3)
            return false;
    if (!(Orbit.LengthUnitMeters > 0.0) || !std::isfinite(Orbit.LengthUnitMeters)
        || !(Orbit.Mass[0] > 0.0) || !(Orbit.Mass[1] > 0.0)) return false;
    Binary::FBinaryMotion Validate(Orbit.Separation, Orbit.Mass[0], Orbit.Spin[0], Orbit.Spin[1],
        Orbit.Mass[1], Orbit.Charge[0], Orbit.Charge[1], Orbit.Conic);
    auto Initial = Validate.ComputeKinematics(0.0, 0.0);
    CollectSky();
    auto Slot = std::size_t(Existing - _JointOrbits.data());
    _JointOrbits[Slot] = Orbit;
    _JointHistories[Slot] = Validate.History();
    // Changing the individual charges can leave the orbital model unchanged.
    if (Slot < _JointWorldlines.size()) _JointWorldlines[Slot].reset();
    _ObservedSystemTimes.erase(System->Id);
    if (auto It = _ObservationSlots.find(System->Id); It != _ObservationSlots.end())
    {
        auto Observation = It->second;
        (*_Frame.Observations)[Observation].Stamp = 0;
        ++(*_Frame.ObservationVersions)[Observation];
        (*_Frame.ObservationBlockVersions)[Observation / CatalogObservationBlockSize]
            = ++_Frame.ObservationRevision;
    }
    auto Versions = std::make_shared<std::vector<std::uint32_t>>(*_Frame.JointVersions);
    ++(*Versions)[Slot];
    _Frame.JointVersions = std::move(Versions);
    std::array<std::uint32_t, 2> Changed;
    double TotalMass = Orbit.Mass[0] + Orbit.Mass[1];
    for (unsigned I = 0; I < 2; ++I)
    {
        auto Source = Changed[I] = _IdToIndex.at(System->Members[I]);
        auto& Member = _Stars[Source];
        Member.MassKg = (2.0 * Orbit.Mass[I] * Orbit.LengthUnitMeters / 2953.339382) * kSolarMass;
        Member.RadiusMeters = CompactGravityRadius(Member);
        auto Spin = Orbit.Orientation * Orbit.Spin[I];
        auto Magnitude = glm::length(Spin);
        Member.Spin = float(Magnitude / Orbit.Mass[I]);
        Member.SpinAxis = Magnitude > 0.0 ? glm::vec3(Spin / Magnitude) : glm::vec3(0.0f, 1.0f, 0.0f);
        auto Position = I == 0 ? Initial.X1_up : Initial.X2_up;
        Member.OrbitBound = Orbit.LengthUnitMeters * (glm::length(Position) + Orbit.Separation);
        auto& Motion = _Motions[Member.Motion - 1];
        Motion.Scale = (I == 0 ? Orbit.Mass[1] : -Orbit.Mass[0]) / TotalMass;
        Motion.Bound = Member.OrbitBound;
        _DirtyMotions.push_back(Member.Motion - 1);
        UpdateMaterial(Source);
    }
    UpdateJointMaterials(System->Id, {2.0 * Validate.SYS.M_fin * Orbit.LengthUnitMeters / 2953.339382 * kSolarMass,
        glm::length(Validate.SYS.a_fin_up)});
    _MotionPrepared = false;
    _MotionSelection.Valid = false;
    return true;
}

bool FStellarCatalog::UpdateJointMember(const FCatalogStar& Member)
{
    const auto* Previous = Find(Member.Id);
    const auto* Existing = JointOrbit(Member.Id);
    if (!Previous || !Existing || Member.Appearance != Previous->Appearance
        || Member.Position != Previous->Position || !(Member.MassKg > 0.0)
        || !std::isfinite(Member.MassKg) || !std::isfinite(Member.Spin)
        || !std::isfinite(Member.SpinAxis.x) || !std::isfinite(Member.SpinAxis.y)
        || !std::isfinite(Member.SpinAxis.z)) return false;
    bool MassChanged = Member.MassKg != Previous->MassKg;
    bool SpinChanged = Member.Spin != Previous->Spin;
    bool AxisChanged = Member.SpinAxis != Previous->SpinAxis;
    if (!MassChanged && !SpinChanged && !AxisChanged) return false;
    auto Orbit = *Existing;
    unsigned Index = FindSystem(Member.Id)->Members[0] == Member.Id ? 0 : 1;
    double OldMass = Orbit.Mass[Index];
    double SpinMagnitude = glm::length(Orbit.Spin[Index]);
    if (MassChanged)
        Orbit.Mass[Index] = Member.MassKg / kSolarMass * (2953.339382 / (2.0 * Orbit.LengthUnitMeters));
    if (SpinChanged || AxisChanged)
    {
        glm::dvec3 Axis;
        if (AxisChanged || SpinMagnitude == 0.0)
        {
            double Length = glm::length(glm::dvec3(Member.SpinAxis));
            if (!(Length > 0.0)) return false;
            Axis = glm::inverse(Orbit.Orientation) * (glm::dvec3(Member.SpinAxis) / Length);
        }
        else Axis = Orbit.Spin[Index] / SpinMagnitude;
        double Spin = SpinChanged ? double(Member.Spin) : SpinMagnitude / OldMass;
        Orbit.Spin[Index] = Axis * (Spin * Orbit.Mass[Index]);
    }
    else Orbit.Spin[Index] *= Orbit.Mass[Index] / OldMass;
    // 成员只是联合物理状态的目录读出；普通编辑入口也必须更新其唯一所有者。
    try { return UpdateJointOrbit(Member.Id, Orbit); }
    catch (const std::invalid_argument&) { return false; }
}

FOrbitState FStellarCatalog::EvaluateOrbit(std::uint32_t Index, double Scale, FInstant Time, bool Wait,
    FKinematicCoverage* Coverage) const
{
    const auto& Orbit = _Orbits[Index];
    if (Orbit.Kind == ECatalogOrbitKind::Kepler)
    {
        auto State = Orbit.Elements.Evaluate(Time);
        return {Scale * State.Position, Scale * State.Velocity};
    }
    const auto& Data = _JointOrbits[Orbit.Joint];
    Binary::FBinaryMotion Motion(Data.Separation, Data.Mass[0], Data.Spin[0], Data.Spin[1],
        Data.Mass[1], Data.Charge[0], Data.Charge[1], Data.Conic, _JointHistories[Orbit.Joint]);
    double NormalizedTime = (Time - Data.Epoch).ToDouble()
        * (299792458.0 / (Data.LengthUnitMeters * Motion.SYS.m));
    bool Ready = true;
    if (Scale == 0.0 && Motion.ConicTrajectory->PlanarSymmetry) return {};
    if (!Wait) NormalizedTime = Motion.ConicTrajectory->AvailableTime(NormalizedTime, Ready);
    else if (Coverage) Motion.ConicTrajectory->Ensure(NormalizedTime, NormalizedTime);
    if (Coverage)
    {
        const auto& Trajectory = *Motion.ConicTrajectory;
        double SecondsPerUnit = Data.LengthUnitMeters * Motion.SYS.m / 299792458.0;
        FKinematicCoverage Available;
        Available.Begin = Data.Epoch + FDuration::FromDouble(Trajectory.First.Time * SecondsPerUnit);
        if (!std::isfinite(Trajectory.MergerEnd))
            Available.End = Data.Epoch + FDuration::FromDouble(Trajectory.Last.Time * SecondsPerUnit);
        Coverage->Intersect(Available);
    }
    if (Scale == 0.0)
    {
        auto [Center, Rate] = Motion.ConicTrajectory->EvaluateCenter(NormalizedTime);
        return {Data.LengthUnitMeters * Motion.SYS.m * (Data.Orientation * glm::dvec3(Center.x, Center.y, Center.z)),
            299792458.0 * (Data.Orientation * glm::dvec3(Rate.x, Rate.y, Rate.z)), Ready};
    }
    auto State = Motion.ComputeKinematics(NormalizedTime * Motion.SYS.m, 0.0);
    auto Position = Motion.ConicPointCenter + Scale * (State.X1_up - State.X2_up);
    auto Velocity = Motion.ConicPointVelocity + Scale * (State.V1_up - State.V2_up);
    return {Data.LengthUnitMeters * (Data.Orientation * Position),
        299792458.0 * (Data.Orientation * Velocity), Ready};
}

#include "CatalogSystemRegistration.inl"

void FStellarCatalog::AddBinarySystem(FCatalogSystem System, const FCatalogJointOrbit& Orbit,
    std::array<FCatalogStar, 2> Members)
{
    if (!System.Id || _SystemIds.contains(System.Id) || Find(System.Id)
        || !Members[0].Id || !Members[1].Id || Members[0].Id == Members[1].Id
        || Members[0].Id == System.Id || Members[1].Id == System.Id
        || Find(Members[0].Id) || Find(Members[1].Id)
        || _SystemIds.contains(Members[0].Id) || _SystemIds.contains(Members[1].Id))
        throw std::invalid_argument("Catalog system identity is missing or already registered");
    for (int I = 0; I < 3; ++I)
        if (Orbit.Methods[I] < 0 || Orbit.Methods[I] > 1 || Orbit.Contents[I] < 0 || Orbit.Contents[I] > 3)
            throw std::invalid_argument("Invalid compact propagation policy");
    if (!(Orbit.LengthUnitMeters > 0.0) || !std::isfinite(Orbit.LengthUnitMeters)
        || !(Orbit.Mass[0] > 0.0) || !(Orbit.Mass[1] > 0.0))
        throw std::invalid_argument("Invalid joint orbit physical scale");
    Binary::FBinaryMotion Validate(Orbit.Separation, Orbit.Mass[0], Orbit.Spin[0], Orbit.Spin[1],
        Orbit.Mass[1], Orbit.Charge[0], Orbit.Charge[1], Orbit.Conic);
    auto Initial = Validate.ComputeKinematics(0.0, 0.0);
    auto SystemIndex = std::uint32_t(_Systems.size());
    auto OrbitIndex = std::uint32_t(_Orbits.size());
    System.Members = {Members[0].Id, Members[1].Id};
    System.PlanetsGenerated = true;
    RegisterSystem(System, System.Members);
    FCatalogOrbit Stored;
    Stored.Center = System.Center;
    Stored.Kind = ECatalogOrbitKind::Joint;
    Stored.Joint = std::uint32_t(_JointOrbits.size());
    _JointOrbits.push_back(Orbit);
    _JointHistories.push_back(Validate.History());
    auto Versions = std::make_shared<std::vector<std::uint32_t>>(_Frame.JointVersions
        ? *_Frame.JointVersions : std::vector<std::uint32_t>{});
    Versions->push_back(1);
    _Frame.JointVersions = std::move(Versions);
    auto JointSystems = _Frame.JointSystems && (_Frame.JointSystems.use_count() == 1)
        ? std::const_pointer_cast<std::vector<std::uint32_t>>(_Frame.JointSystems)
        : std::make_shared<std::vector<std::uint32_t>>(_Frame.JointSystems
            ? *_Frame.JointSystems : std::vector<std::uint32_t>{});
    JointSystems->push_back(System.Id);
    _Frame.JointSystems = std::move(JointSystems);
    _Orbits.push_back(Stored);
    double TotalMass = Orbit.Mass[0] + Orbit.Mass[1];
    for (unsigned I = 0; I < Members.size(); ++I)
    {
        auto& Member = Members[I];
        Member.Position = System.Center;
        Member.System = SystemIndex + 1;
        Member.ParentId = System.Id;
        Member.Appearance = EStellarAppearance::BlackHole;
        Member.MassKg = (2.0 * Orbit.Mass[I] * Orbit.LengthUnitMeters / 2953.339382) * kSolarMass;
        Member.RadiusMeters = CompactGravityRadius(Member);
        auto Spin = Orbit.Orientation * Orbit.Spin[I];
        auto Magnitude = glm::length(Spin);
        Member.Spin = float(Magnitude / Orbit.Mass[I]);
        Member.SpinAxis = Magnitude > 0.0 ? glm::vec3(Spin / Magnitude) : glm::vec3(0.0f, 1.0f, 0.0f);
        Member.Temperature = 0.0f;
        Member.Radiance = glm::vec3(0.0f);
        Member.VisualIntensity = 0.0;
        double Scale = (I == 0 ? Orbit.Mass[1] : -Orbit.Mass[0]) / TotalMass;
        auto Position = I == 0 ? Initial.X1_up : Initial.X2_up;
        Member.OrbitBound = Orbit.LengthUnitMeters * (glm::length(Position) + Orbit.Separation);
        _Motions.push_back({OrbitIndex, 0, Scale, Member.OrbitBound});
        Member.Motion = std::uint32_t(_Motions.size());
    }
    // 材质行复用公共表；Joint槽只保存派生索引，成员物理材质不被覆盖。
    auto& Materials = EditMaterials();
    auto MaterialBase = std::uint32_t(Materials.Entries.size());
    Materials.JointEntries.push_back(MaterialBase);
    Materials.JointRemnants.emplace_back(0.0);
    for (unsigned I = 0; I < 3; ++I)
    {
        Materials.Entries.emplace_back().Material = _DefaultMaterial;
        Materials.Versions.push_back(0);
        ++Materials.MethodCounts[0];
        ++Materials.StagedCount;
        _MaterialOverrides.push_back(false);
    }
    _CompactRadii.resize(Materials.Entries.size(), 0.0f);
    AddStars({Members[0], Members[1]});
    UpdateJointMaterials(System.Id, {2.0 * Validate.SYS.M_fin * Orbit.LengthUnitMeters / 2953.339382 * kSolarMass,
        glm::length(Validate.SYS.a_fin_up)});
    ReserveObjectId(System.Id);
}

glm::dvec3 FStellarCatalog::OrbitAxis(std::uint32_t Id) const
{
    const auto* System = FindSystem(Id);
    bool SystemTarget = System && System->Id == Id;
    const auto* Body = Find(SystemTarget ? System->Members[0] : Id);
    if (const auto* Joint = JointOrbit(Id))
        return Joint->Orientation * glm::dvec3(0.0, 1.0, 0.0);
    if (!Body) return {0.0, 1.0, 0.0};
    if (Body->Appearance == EStellarAppearance::Planet) return glm::dvec3(Body->SpinAxis);
    if (Body->System)
    {
        const auto& System = _Systems[Body->System - 1];
        const auto* Primary = Find(System.Members[0]);
        // 系统及恒星成员共用轨道基准，不随观察距离切换到成员自转轴。
        if (Primary && Primary->Motion)
            return _Orbits[_Motions[Primary->Motion - 1].Orbit].Elements.Normal;
        return SystemTarget ? GeneratedAxis(System.Normal) : glm::dvec3(Body->SpinAxis);
    }
    return glm::dvec3(Body->SpinAxis);
}

std::uint32_t FStellarCatalog::SystemAt(const FPosition& Camera) const
{
    std::uint32_t Result = 0;
    double Best = std::numeric_limits<double>::infinity();
    for (std::uint32_t I = 0; I < _Topology.size();)
    {
        const auto& Node = _Topology[I];
        const auto& Bounds = _Bounds[I];
        auto Offset = Camera.RelativeTo(Bounds.Origin);
        auto Gap = glm::max(glm::max(Bounds.Minimum - Offset, Offset - Bounds.Maximum), glm::dvec3(0.0));
        if (glm::dot(Gap, Gap) > Bounds.MaximumPlanetaryBound * Bounds.MaximumPlanetaryBound)
        {
            I = Node.End;
            continue;
        }
        ++I;
        if (Node.Star < 0) continue;
        const auto& Star = _Stars[Node.Star];
        if (!Star.System || Star.Appearance == EStellarAppearance::Planet) continue;
        // 系统边界取生成盘包络与双星跨度；不依赖当前选中或跟随对象。
        double Radius = Star.PlanetaryBound + Star.OrbitBound + Star.RadiusMeters;
        if (_Systems[Star.System - 1].PlanetsGenerated)
            Radius = std::max(Radius, _SystemRadiometryRadii.at(Star.System - 1)
                + glm::length(Star.Position.RelativeTo(_Systems[Star.System - 1].Center)));
        double Distance = glm::length(Star.Position.RelativeTo(Camera));
        double Relative = Distance / Radius;
        if (Relative <= 1.0 && (Relative < Best || (Relative == Best && Star.System < Result)))
        {
            Result = Star.System;
            Best = Relative;
        }
    }
    return Result;
}

std::vector<FGuideSegment> FStellarCatalog::OrbitGuides(const FPosition& Camera, double UnitMeters,
    double Seconds, const FGuideView& View, const FGuideSettings& Settings)
{
    static const bool Profile = std::getenv("NPGS_FRAME_PROFILE") != nullptr;
    auto Now = [&] { return Profile ? std::chrono::steady_clock::now() : std::chrono::steady_clock::time_point{}; };
    auto Started = Now();
    std::vector<FGuideSegment> Result;
    GuideOrbitCount = GuideVisitedNodes = 0;
    if (!Settings.Orbits || !(Settings.EnabledCategories & (1u << unsigned(EGuideCategory::Orbit)))
        || Settings.Opacity <= 0.0f || !(Visibility.PixelSolidAngle > 0.0)) return Result;
    std::unordered_map<std::uint32_t, FGuideArcCache> ActiveCaches;
    double Pixel = std::sqrt(Visibility.PixelSolidAngle);
    for (std::uint32_t I = 0; I < _Topology.size();)
    {
        const auto& Node = _Topology[I];
        const auto& Bounds = _Bounds[I];
        ++GuideVisitedNodes;
        auto Offset = Camera.RelativeTo(Bounds.Origin);
        auto Gap = glm::max(glm::max(Bounds.Minimum - Offset, Offset - Bounds.Maximum), glm::dvec3(0.0));
        double Reach = Bounds.MaximumOrbitBound / (4.0 * Pixel);
        if (!(Reach > 0.0) || glm::dot(Gap, Gap) > Reach * Reach)
        {
            I = Node.End;
            continue;
        }
        // BVH 已含所有父层级的轨道包络；先排除整条轨道都不可见的子树。
        auto HalfExtent = 0.5 * (Bounds.Maximum - Bounds.Minimum);
        auto Center = 0.5 * (Bounds.Minimum + Bounds.Maximum) - Offset;
        if (View.Outside(Center, glm::length(HalfExtent)))
        {
            I = Node.End;
            continue;
        }
        ++I;
        if (Node.Star < 0) continue;
        const auto& Star = _Stars[Node.Star];
        if (!Star.Motion) continue;
        const auto& Motion = _Motions[Star.Motion - 1];
        if (_Orbits[Motion.Orbit].Kind != ECatalogOrbitKind::Kepler) continue;
        auto Orbit = _Orbits[Motion.Orbit].Elements;
        Orbit.SemiMajorAxis *= Motion.Scale;
        Orbit.SemiMinorAxis *= Motion.Scale;
        double Distance = glm::length(Star.Position.RelativeTo(Camera));
        double Pixels = Orbit.Bound() / (Pixel * std::max(Distance - Star.OrbitBound, Orbit.Bound() * 1e-12));
        if (Pixels <= 4.0) continue;
        double Fade = std::clamp((Pixels - 4.0) / 4.0, 0.0, 1.0);
        Fade *= Fade * (3.0 - 2.0 * Fade);
        FInstant Event;
        auto ObservedState = Observed(Star.Id, Camera, 0.0, 0.0, &Event);
        if (!ObservedState.Ready) continue;
        double Mean = Orbit.MeanAt(Event);
        double Phase = KeplerEccentricAnomaly(Mean, Orbit.Eccentricity);
        if (Phase < 0.0) Phase += OrbitTau;
        // 从同一发射时刻的天体位置扣除自身位移，保留全部父层级的平移。
        auto PhasePosition = GuideOrbitPosition(Orbit, Phase);
        auto FocusState = EvaluateAvailable(Star.Id, Event);
        if (!FocusState.Ready) continue;
        auto Focus = FocusState.Position.RelativeTo(Camera) - PhasePosition;
        if (View.Outside(Focus - Orbit.Eccentricity * Orbit.SemiMajorAxis, glm::length(Orbit.SemiMajorAxis))) continue;
        auto Old = _GuideArcs.find(Star.Id);
        auto& Cache = ActiveCaches[Star.Id];
        if (Old != _GuideArcs.end()) Cache = std::move(Old->second);
        Cache.Update(Orbit, Focus, View);
        if (Cache.Arcs.empty()) continue;
        ++GuideOrbitCount;
        double PhaseMean = KeplerMean(Phase, Orbit.Eccentricity);
        auto Alpha = [&](double E) {
            double Age = std::fmod(PhaseMean - KeplerMean(E, Orbit.Eccentricity) + OrbitTau, OrbitTau) / OrbitTau;
            return float(Settings.Opacity * Fade * (1.0 - Age));
        };
        auto Append = [&](const glm::dvec3& Begin, const glm::dvec3& End, float StartAlpha, float EndAlpha) {
            FGuideSegment Segment;
            Segment.Start = glm::vec4((Focus + Begin) / UnitMeters, StartAlpha);
            Segment.End = glm::vec4((Focus + End) / UnitMeters, EndAlpha);
            Segment.ColorWidth = {0.0f, 1.0f, 1.0f, Settings.Width};
            Segment.Through = !Settings.Occluded;
            Result.push_back(Segment);
        };
        for (std::size_t ArcIndex = 0; ArcIndex < Cache.Arcs.size(); ++ArcIndex)
        {
            const auto& Arc = Cache.Arcs[ArcIndex];
            const auto& Points = Cache.Positions[ArcIndex];
            if (Arc.x < Phase && Phase < Arc.y)
            {
                Append(Points[0], PhasePosition, Alpha(Arc.x), float(Settings.Opacity * Fade));
                Append(PhasePosition, Points[1], 0.0f, Alpha(Arc.y));
            }
            else Append(Points[0], Points[1], Arc.x == Phase ? 0.0f : Alpha(Arc.x),
                Arc.y == Phase || (Phase == 0.0 && Arc.y == OrbitTau) ? float(Settings.Opacity * Fade) : Alpha(Arc.y));
        }
    }
    _GuideArcs = std::move(ActiveCaches);
    if (Profile)
        std::cout << "GUIDE_PROFILE cpu_ms=" << std::chrono::duration<double, std::milli>(Now() - Started).count()
            << " visited=" << GuideVisitedNodes << " orbits=" << GuideOrbitCount << std::endl;
    return Result;
}

void FStellarCatalog::EnsureNearbySystems(const FPosition& Camera)
{
    std::vector<std::uint32_t> Wanted;
    double Pixel = std::sqrt(Visibility.PixelSolidAngle);
    if (!(Pixel > 0.0)) return;
    for (std::uint32_t I = 0; I < _Topology.size();)
    {
        const auto& Node = _Topology[I];
        const auto& Bounds = _Bounds[I];
        auto Offset = Camera.RelativeTo(Bounds.Origin);
        auto Separation = glm::max(glm::max(Bounds.Minimum - Offset, Offset - Bounds.Maximum), glm::dvec3(0.0));
        // 上界来自原生成盘的外径及恒星失质量膨胀；额外球面角宽提前准备驻留数据。
        if (!(Bounds.MaximumPlanetaryBound > 0.0)
            || glm::length(Separation) > Bounds.MaximumPlanetaryBound + 1e9 / (0.125 * Pixel))
        {
            I = Node.End;
            continue;
        }
        ++I;
        if (Node.Star < 0) continue;
        const auto& Star = _Stars[Node.Star];
        if (Star.System && !_Systems[Star.System - 1].PlanetsGenerated) Wanted.push_back(Star.Id);
    }
    for (auto Id : Wanted) RequestSystem(Id);
}

void FStellarCatalog::AppendStars(const std::vector<FCatalogStar>& Stars, std::span<const FPreparedPlanet> Materials)
{
    if (Stars.empty()) return;
    CollectSky();
    auto Begin = std::uint32_t(_Stars.size());
    _Stars.insert(_Stars.end(), Stars.begin(), Stars.end());
    _SurfaceIndices.resize(_Stars.size(), 0);
    _StarPages.resize(_Stars.size());
    _StarLeaves.resize(_Stars.size());
    _StarMaterials.resize(_Stars.size(), 0xffffffffu);
    _BuildPositions.resize(_Stars.size());
    for (std::uint32_t I = Begin; I < _Stars.size(); ++I) _IdToIndex.emplace(_Stars[I].Id,I);
    std::vector<std::uint32_t> Order;
    for (std::uint32_t I = Begin; I < _Stars.size(); ++I)
    {
        const auto& Star = _Stars[I];
        if (Star.Appearance == EStellarAppearance::Disk && Star.EvolutionPhase == 0)
        {
            if (!_Frame.Surfaces) _Frame.Surfaces = std::make_shared<FStarSurfaceTable>();
            auto& Entries = _Frame.Surfaces->Entries;
            Entries.push_back(MakeStarSurface(Star.Temperature, Star.MassKg / kSolarMass,
                Star.RadiusMeters / kSolarRadius, Star.Spin, Star.FeH, Star.Id));
            SetStarSurfaceAxis(Entries.back(), Star.SpinAxis);
            _SurfaceIndices[I] = std::uint32_t(Entries.size());
            _Frame.Surfaces->Changes.push_back(std::uint32_t(Entries.size() - 1));
        }
        if (HasCompactSpacetime(Star.Appearance))
        {
            auto Index = std::uint32_t(_Frame.Materials->Entries.size());
            _StarMaterials[I] = Index;
            _Holes.push_back(I);
            ++_Frame.HoleCounts[Star.Motion != 0u ? 1 : 0];
            auto& Materials = EditMaterials();
            Materials.Entries.emplace_back().Material = _DefaultMaterial;
            ++Materials.MethodCounts[0];
            ++Materials.StagedCount;
            Materials.Versions.push_back(0);
            _MaterialOverrides.push_back(false);
            UpdateMaterial(I);
        }
        if (Materials.empty()) RefreshPlanet(Star);
        else PublishPlanet(Star, Materials[I - Begin]);
        _BuildPositions[I] = _Stars[I].Position.RelativeTo({});
        Order.push_back(I);
    }
    // 目录是线性森林；新增系统只追加自己的子树和页，不重排已驻留恒星。
    Build(Order, 0, Order.size());
    _BuildPositions.clear();
    for (std::size_t Offset = 0; Offset < Order.size();)
    {
        bool Reuse = !_Pages.empty() && _Pages.back().PlanetPage && _Pages.back().Indices.size() < 256
            && _Pages.back().Origin == _Stars[Order[Offset]].Position;
        auto Index = std::uint32_t(_Pages.size() - (Reuse ? 1 : 0));
        if (!Reuse) _Pages.emplace_back();
        auto& Page = _Pages[Index];
        if (!Reuse) Page.Origin = _Stars[Order[Offset]].Position;
        Page.PlanetPage = true;
        auto End = std::min(Order.size(), Offset + 256 - Page.Indices.size());
        for (auto I = Offset; I < End; ++I)
        {
            _StarPages[Order[I]] = Index;
            // 所有追加来源使用同一页及材质登记；保留既有对象的槽位和编辑状态。
            Page.Indices.push_back(Order[I]);
        }
        RebuildPage(Index);
        Offset = End;
    }
    _Frame.Pages.resize(_Pages.size());
    _Frame.StarCount = std::uint32_t(_Pages.size() * 257);
    // Appending members can enlarge a system represented in older BVH trees.
    std::vector<std::uint32_t> ChangedSystems;
    for (std::uint32_t Source = Begin; Source < _Stars.size(); ++Source)
        if (_Stars[Source].System) ChangedSystems.push_back(Source);
    RefitSources(ChangedSystems);
}

bool FStellarCatalog::MotionOrbit(std::uint32_t Id, FKeplerOrbit& Orbit, double Seconds) const
{
    const auto* Star = Find(Id);
    if (!Star || !Star->Motion) return false;
    const auto& Motion = _Motions[Star->Motion - 1];
    if (_Orbits[Motion.Orbit].Kind != ECatalogOrbitKind::Kepler) return false;
    if (Motion.Parent) throw std::logic_error("Active compact object must use a root orbit");
    Orbit = _Orbits[Motion.Orbit].Elements;
    Orbit.MeanAtEpoch = Orbit.MeanAt(ResolveObservedSystem(Id).Time + FDuration::FromDouble(Seconds - _LocalSeconds));
    Orbit.SemiMajorAxis *= Motion.Scale;
    Orbit.SemiMinorAxis *= Motion.Scale;
    return true;
}

FCatalogState FStellarCatalog::Evaluate(std::uint32_t Id, double Seconds) const
{
    return Evaluate(Id, _Observation.Time + FDuration::FromDouble(Seconds - _LocalSeconds));
}

FCatalogState FStellarCatalog::Evaluate(std::uint32_t Id, FInstant Time) const
{
    return EvaluateState(Id, Time, true);
}

FCatalogState FStellarCatalog::EvaluateAvailable(std::uint32_t Id, FInstant Time) const
{
    auto State = EvaluateState(Id, Time, false);
    _ObservationReady = _ObservationReady && State.Ready;
    return State;
}

FKinematicHistorySample FStellarCatalog::ReadKinematicHistory(std::uint32_t Id, FInstant Time) const
{
    FKinematicHistorySample Result;
    Result.Requested = Time;
    Result.State = EvaluateState(Id, Time, false, &Result.Coverage);
    _ObservationReady = _ObservationReady && Result.State.Ready;
    return Result;
}

FCatalogState FStellarCatalog::EvaluateState(std::uint32_t Id, FInstant Time, bool Wait,
    FKinematicCoverage* Coverage) const
{
    const auto* Star = Find(Id);
    if (!Star)
    {
        if (const auto* System = FindSystem(Id))
        {
            const auto* Member = Find(System->Members[0]);
            if (Member && Member->Motion && JointOrbit(Id))
            {
                auto State = EvaluateOrbit(_Motions[Member->Motion - 1].Orbit, 0.0, Time, Wait, Coverage);
                return {System->Center.Offset(State.Position), State.Velocity, State.Ready};
            }
            return {System->Center, {0.0, 0.0, 0.0}};
        }
        throw std::out_of_range("Unknown orbital object");
    }
    FCatalogState Result{Star->Position, {0.0, 0.0, 0.0}};
    for (auto Link = Star->Motion; Link; Link = _Motions[Link - 1].Parent)
    {
        const auto& Motion = _Motions[Link - 1];
        auto State = EvaluateOrbit(Motion.Orbit, Motion.Scale, Time, Wait, Coverage);
        Result.Position = Result.Position.Offset(State.Position);
        Result.Velocity += State.Velocity;
        Result.Ready = Result.Ready && State.Ready;
    }
    return Result;
}

void FStellarCatalog::SetTime(FInstant Time, double LocalSeconds)
{
    if (_Observation.Time != Time) ++_ObservationStamp;
    _ObservationReady = _Observation.Mode == EObservationMode::Universal || _Observation.ReceptionReady;
    _Observation.Time = Time;
    _LocalSeconds = LocalSeconds;
}

void FStellarCatalog::SetObservation(const FObservationContext& Context)
{
    if (Context.Mode == EObservationMode::Receiver && !Context.Receiver)
        throw std::invalid_argument("Receiver observation requires an explicit identity");
    if (_Observation == Context) return;
    if (_Observation.ReceptionPosition != Context.ReceptionPosition) ++_ReceptionRevision;
    if (_Observation.Mode != Context.Mode || _Observation.Receiver != Context.Receiver
        || _Observation.ReceptionPosition != Context.ReceptionPosition
        || _Observation.ReceptionReady != Context.ReceptionReady) ++_ObservationContextStamp;
    _Observation = Context;
    _ObservationReady = Context.Mode == EObservationMode::Universal || Context.ReceptionReady;
    ++_ObservationStamp;
    _MotionPrepared = false;
}

std::uint32_t FStellarCatalog::ObservationSlot(std::uint32_t Id)
{
    if (const auto* System = FindSystem(Id)) Id = System->Id;
    if (auto It = _ObservationSlots.find(Id); It != _ObservationSlots.end()) return It->second;
    if (!_Frame.Observations)
    {
        _Frame.Observations = std::make_shared<std::vector<FCatalogObservationGpu>>(1);
        _Frame.ObservationVersions = std::make_shared<std::vector<std::uint32_t>>(1, 1);
        _Frame.ObservationBlockVersions = std::make_shared<std::vector<std::uint64_t>>(1, ++_Frame.ObservationRevision);
        _Frame.ObservationSystems = std::make_shared<std::vector<std::uint32_t>>(1, 0);
    }
    auto Slot = std::uint32_t(_Frame.Observations->size());
    _ObservationSlots.emplace(Id, Slot);
    _ObservationLastUsed.resize(Slot + 1);
    if (JointOrbit(Id)) _DynamicObservationSlots.push_back(Slot);
    _Frame.Observations->push_back({{}, Id, 0, {}});
    _Frame.ObservationVersions->push_back(1);
    _Frame.ObservationBlockVersions->resize(Slot / CatalogObservationBlockSize + 1);
    (*_Frame.ObservationBlockVersions)[Slot / CatalogObservationBlockSize] = ++_Frame.ObservationRevision;
    // 在途反馈继续持有发布时的身份映射；仅增加身份时复制。
    auto Systems = std::const_pointer_cast<std::vector<std::uint32_t>>(_Frame.ObservationSystems);
    if (Systems.use_count() > 2) Systems = std::make_shared<std::vector<std::uint32_t>>(*Systems);
    Systems->push_back(Id);
    _Frame.ObservationSystems = std::move(Systems);
    return Slot;
}

void FStellarCatalog::TouchObservedSystem(std::uint32_t Slot)
{
    if (!_ObservationLastUsed[Slot]) _ObservationWorkingSet.push_back(Slot);
    _ObservationLastUsed[Slot] = _ObservationFrame + 1;
}

bool FStellarCatalog::ObservedSystemPrepared(std::uint32_t Slot) const
{
    auto Stamp = (*_Frame.Observations)[Slot].Stamp;
    auto Expected = (Stamp & 1u) ? (2u * _ObservationStamp + 1u) : (2u * _ObservationContextStamp);
    return Stamp != 0 && Stamp == Expected;
}

void FStellarCatalog::PrepareObservedSystem(std::uint32_t Id)
{
    auto Slot = ObservationSlot(Id);
    auto& Target = (*_Frame.Observations)[Slot];
    if (_Observation.Mode == EObservationMode::Universal || ObservedSystemPrepared(Slot)) return;
    PublishObservedSystem(Slot, ResolveObservedSystem(Target.System));
}

void FStellarCatalog::PublishObservedSystem(std::uint32_t Slot, const FSystemObservation& Binding)
{
    auto& Target = (*_Frame.Observations)[Slot];
    auto LightTime = _Observation.Time - Binding.Time;
    auto Bytes = LightTime.Encode();
    auto Previous = Target;
    std::memcpy(&Target.LightTime, Bytes.data(), Bytes.size());
    double Delay = LightTime.ToDouble();
    Target.Delay = glm::vec2(float(Delay), float(Delay - double(float(Delay))));
    Target.Stamp = Binding.Ready ? (JointOrbit(Binding.System)
        ? 2u * _ObservationStamp + 1u : 2u * _ObservationContextStamp) : 0;
    if (std::memcmp(&Target, &Previous, sizeof(Target)) != 0)
    {
        ++(*_Frame.ObservationVersions)[Slot];
        (*_Frame.ObservationBlockVersions)[Slot / CatalogObservationBlockSize] = ++_Frame.ObservationRevision;
    }
}

void FStellarCatalog::RequestObservedSystems(std::span<const std::uint32_t> Systems)
{
    if (_Observation.Mode == EObservationMode::Universal) return;
    for (auto Id : Systems)
        if (FindSystem(Id) || Find(Id))
        {
            auto Slot = ObservationSlot(Id);
            if (!ObservedSystemPrepared(Slot)) _PendingObservations.push_back(Slot);
            TouchObservedSystem(Slot);
        }
}

void FStellarCatalog::RequestObservedSystems(std::span<const FCatalogObservationQuery> Queries)
{
    if (_Observation.Mode == EObservationMode::Universal) return;
    for (const auto& Query : Queries)
    {
        if (_Frame.Observations && Query.Slot < _Frame.Observations->size()
            && (*_Frame.Observations)[Query.Slot].System == Query.System && Query.System != 0)
        {
            if (!ObservedSystemPrepared(Query.Slot)) _PendingObservations.push_back(Query.Slot);
            TouchObservedSystem(Query.Slot);
        }
        else RequestObservedSystems(std::span(&Query.System, 1));
    }
}

FSystemObservation FStellarCatalog::ResolveObservedSystem(std::uint32_t Id) const
{
    const auto* System = FindSystem(Id);
    std::uint32_t Key = System ? System->Id : Id;
    const auto* Star = System ? nullptr : Find(Id);
    if (!System && !Star) throw std::out_of_range("Unknown observation system");
    if (_Observation.Mode == EObservationMode::Universal) return {Key, _Observation.Time, true};
    const auto& Anchor = System ? System->Center : Star->Position;
    auto& Cached = _ObservedSystemTimes[Key];
    if (Cached.ReceptionRevision != _ReceptionRevision || Cached.Anchor != Anchor)
    {
        Cached.Anchor = Anchor;
        Cached.LightTime = ObservationLightTime(Anchor, _Observation.ReceptionPosition);
        Cached.ReceptionRevision = _ReceptionRevision;
        Cached.Stamp = 0;
    }
    if (Cached.Stamp == _ObservationStamp) return {Key, Cached.Time, true};
    auto Time = _Observation.Time + (-Cached.LightTime);
    bool Ready = _Observation.ReceptionReady;
    _ObservationReady = _ObservationReady && Ready;
    if (Ready && JointOrbit(Key))
    {
        // 质心偏移来自同一连续轨迹；巨大公共延迟已在定点数中消去。
        for (int Iteration = 0; Iteration < 32; ++Iteration)
        {
            auto Center = EvaluateAvailable(Key, Time);
            if (!Center.Ready) { Ready = false; break; }
            auto Residual = (_Observation.Time - Time)
                - ObservationLightTime(Center.Position, _Observation.ReceptionPosition);
            auto Relative = Center.Position.RelativeTo(_Observation.ReceptionPosition);
            double Distance = glm::length(Relative);
            double Derivative = 1.0 + (Distance > 0.0
                ? glm::dot(Relative / Distance, Center.Velocity) / 299792458.0 : 0.0);
            auto Step = FDuration::FromDouble(Residual.ToDouble() / Derivative);
            if (std::abs(Residual.ToDouble()) <= std::ldexp(2.0, -40) || Step == FDuration{}) break;
            Time = Time + Step;
            if (Iteration == 31) throw std::runtime_error("Observation center time did not converge");
        }
    }
    if (Ready)
    {
        Cached.Time = Time;
        Cached.Stamp = _ObservationStamp;
    }
    return {Key, Time, Ready};
}

FCatalogState FStellarCatalog::Observed(std::uint32_t Id, const FPosition& View,
    double LocalSeconds, double AngularTolerance, FInstant* EmissionTime) const
{
    const auto* Star = Find(Id);
    auto Binding = ResolveObservedSystem(Id);
    auto Time = Binding.Time;
    const auto* System = FindSystem(Id);
    auto CenterState = EvaluateAvailable(System ? System->Id : Id, Time);
    if (Star && HasCompactSpacetime(Star->Appearance))
    {
        auto MemberState = EvaluateAvailable(Id, Time);
        if (const auto* Joint = JointOrbit(Id))
        {
            auto Other = EvaluateAvailable(System->Members[Id == System->Members[0] ? 1 : 0], Time);
            double Separation = glm::length(MemberState.Position.RelativeTo(Other.Position));
            double Weight = BinaryObservationMemberWeight(Separation,
                (Joint->Mass[0] + Joint->Mass[1]) * Joint->LengthUnitMeters, Visibility.DomainRadius);
            CenterState.Position = CenterState.Position.Offset(Weight * MemberState.Position.RelativeTo(CenterState.Position));
            CenterState.Ready = CenterState.Ready && MemberState.Ready && Other.Ready;
        }
        else CenterState = MemberState;
    }
    auto State = EvaluateRetardedState(Id, Time, View, CenterState.Position, LocalSeconds, AngularTolerance, EmissionTime);
    State.Ready = State.Ready && CenterState.Ready && Binding.Ready;
    return State;
}

FCatalogState FStellarCatalog::EvaluateRetardedState(std::uint32_t Id, FInstant Time,
    const FPosition& View, const FPosition& Center, double LocalSeconds, double AngularTolerance,
    FInstant* EmissionTime) const
{
    if (EmissionTime) *EmissionTime = Time + FDuration::FromDouble(LocalSeconds);
    const auto* Star = Find(Id);
    auto Reference = Center.RelativeTo(View);
    double Distance = glm::length(Reference);
    double Tolerance = AngularTolerance >= 0.0 ? AngularTolerance : 0.125 * std::sqrt(Visibility.PixelSolidAngle);
    if (Star && (!Star->Motion || Star->OrbitBound < Tolerance * std::max(0.0, Distance - Star->OrbitBound)))
        return {Star->Position, {0.0, 0.0, 0.0}};
    double Offset = LocalSeconds;
    for (int Iteration = 0; Iteration < 8; ++Iteration)
    {
        auto State = EvaluateAvailable(Id, Time + FDuration::FromDouble(Offset));
        if (!State.Ready) return State;
        auto Displacement = State.Position.RelativeTo(Center);
        double Residual = Offset - LocalSeconds
            + ObservationDistanceDifference(Reference, Displacement) / 299792458.0;
        auto Relative = Reference + Displacement;
        double Length = glm::length(Relative);
        double Derivative = 1.0 + (Length > 0.0 ? glm::dot(Relative / Length, State.Velocity) / 299792458.0 : 0.0);
        double Step = Residual / Derivative;
        Offset -= Step;
        if (std::abs(Step) <= 1e-12 * std::max(1.0, std::abs(Offset))) break;
    }
    auto Event = Time + FDuration::FromDouble(Offset);
    if (EmissionTime) *EmissionTime = Event;
    return EvaluateAvailable(Id, Event);
}

std::vector<std::uint32_t> FStellarCatalog::Members(std::uint32_t Id) const
{
    const auto* System = FindSystem(Id);
    return System ? _SystemMembers[System - _Systems.data()] : std::vector<std::uint32_t>{};
}

void FStellarCatalog::PrepareJointQueries(std::span<const FCatalogJointQuery> Queries, double UnitMeters)
{
    if (_JointOrbits.empty())
    {
        _Frame.JointMotions.reset();
        _Frame.MotionWorldlines.reset();
        _Frame.JointMotionsReady = true;
        return;
    }
    // 只合并重叠区间；同系统的远隔查询不要求中间历史常驻 GPU。
    struct FRequest
    {
        std::size_t Index;
        FCatalogJointQuery Query;
        std::vector<glm::dvec2> Intervals;
    };
    std::vector<FRequest> Requests;
    std::unordered_map<std::size_t, std::size_t> RequestIndices;
    for (const auto& Query : Queries)
    {
        const auto* Joint = JointOrbit(Query.System);
        if (!Joint || !std::isfinite(Query.BeginSeconds) || !std::isfinite(Query.EndSeconds)
            || Query.BeginSeconds > Query.EndSeconds)
            throw std::invalid_argument("Invalid joint motion query interval");
        auto Index = std::size_t(Joint - _JointOrbits.data());
        auto [It, Added] = RequestIndices.try_emplace(Index, Requests.size());
        if (Added) Requests.push_back({Index, Query, {}});
        auto& Request = Requests[It->second];
        Request.Intervals.emplace_back(Query.BeginSeconds, Query.EndSeconds);
        Request.Query.BeginSeconds = std::min(Request.Query.BeginSeconds, Query.BeginSeconds);
        Request.Query.EndSeconds = std::max(Request.Query.EndSeconds, Query.EndSeconds);
    }
    if (!(UnitMeters > 0.0) || !std::isfinite(UnitMeters))
        throw std::invalid_argument("Invalid joint motion unit");
    std::sort(Requests.begin(), Requests.end(), [](const auto& A, const auto& B) { return A.Index < B.Index; });
    for (auto& Request : Requests)
    {
        auto& Intervals = Request.Intervals;
        std::sort(Intervals.begin(), Intervals.end(), [](auto A, auto B) { return A.x < B.x; });
        std::size_t Count = 0;
        for (auto Interval : Intervals)
        {
            if (Count && Interval.x <= Intervals[Count - 1].y)
                Intervals[Count - 1].y = std::max(Intervals[Count - 1].y, Interval.y);
            else Intervals[Count++] = Interval;
        }
        Intervals.resize(Count);
    }
    // 暂停帧、同帧多视图只复用相同物理版本、参考事件和单位下已覆盖的只读包。
    std::vector<std::size_t> RequestSlots;
    for (const auto& Request : Requests) RequestSlots.push_back(Request.Index);
    bool Reuse = RequestSlots == _PreparedJointSlots
        && _MotionPrepared && _MotionPreparedTime.SinceEpoch == _Observation.Time.SinceEpoch
        && _MotionUnit == UnitMeters && _JointObservationRadius == Visibility.DomainRadius && _Frame.JointMotions
        && _Frame.JointMotions->size() == _JointOrbits.size();
    if (Reuse)
        for (const auto& Request : Requests)
        {
            const auto& Packet = (*_Frame.JointMotions)[Request.Index];
            double Begin = Request.Query.BeginSeconds * (299792458.0 / UnitMeters);
            double End = Request.Query.EndSeconds * (299792458.0 / UnitMeters);
            bool Covered = Packet.UnitScale > 0.0f && Packet.Coverage.x <= Begin && Packet.Coverage.y >= End;
            if (Covered && Request.Index < _JointWorldlines.size() && _JointWorldlines[Request.Index])
            {
                const auto& Blocks = _JointWorldlines[Request.Index]->Children;
                double Reference = double(Packet.WorldlineTimeOffset.x) + Packet.WorldlineTimeOffset.y;
                for (auto Interval : Request.Intervals)
                {
                    double First = Reference + Interval.x * (299792458.0 / UnitMeters) / Packet.LengthScale;
                    double Last = Reference + Interval.y * (299792458.0 / UnitMeters) / Packet.LengthScale;
                    if (Interval.x * (299792458.0 / UnitMeters) >= Packet.MergerTime) continue;
                    bool Resident = false;
                    for (const auto& Block : Blocks)
                    {
                        if (Block->Begin > First) break;
                        if (Block->End < First) continue;
                        First = Block->End;
                        if (First >= Last) { Resident = true; break; }
                    }
                    Covered = Covered && Resident;
                }
            }
            if (Covered) continue;
            Reuse = false;

        }
    if (Reuse) return;
    auto Packets = std::make_shared<std::vector<FCatalogJointMotionGpu>>(_JointOrbits.size());
    auto Worldlines = std::make_shared<FCatalogWorldlineBlocks>(_JointOrbits.size());
    _JointWorldlines.resize(_JointOrbits.size());
    _JointPreparedTimes.resize(_JointOrbits.size());
    auto References = std::make_shared<std::vector<FInstant>>(_JointOrbits.size());
    std::size_t Offset = 0;
    for (const auto& Request : Requests)
    {
        auto& Block = (*Worldlines)[Request.Index];
        Block = _JointWorldlines[Request.Index];
        auto& Packet = (*Packets)[Request.Index];
        (*References)[Request.Index] = ResolveObservedSystem(Request.Query.System).Time;
        Packet = PrepareJointMotion(Request.Query.System, (*References)[Request.Index],
            Request.Intervals, UnitMeters, Block);
        if (Packet.Range.y > 0.0f)
        {
            Packet.Range.x = Packet.Binary.ConicRange.x = glm::uintBitsToFloat(std::uint32_t(Offset));
            Offset += Block->WordCount();
        }
        else Block.reset();
    }
    std::erase_if(_WorldlineBlocks, [](const auto& Item) { return Item.second.expired(); });
    _PreparedJointSlots = std::move(RequestSlots);
    _JointWorldlines = *Worldlines;
    // 缺失历史仍可触发准备重试，但同一不可变GPU包不应再次失效所有接收者缓存。
    bool SamePackets = _Frame.JointMotions && _Frame.JointMotions->size() == Packets->size()
        && (Packets->empty() || std::memcmp(_Frame.JointMotions->data(), Packets->data(),
            Packets->size() * sizeof(FCatalogJointMotionGpu)) == 0);
    if (!SamePackets) _Frame.JointMotions = std::move(Packets);
    if (!_Frame.MotionWorldlines || *_Frame.MotionWorldlines != *Worldlines)
        _Frame.MotionWorldlines = std::move(Worldlines);
    _JointPreparedTimes = *References;
    _JointObservationRadius = Visibility.DomainRadius;
    _Frame.JointReferences = std::move(References);
}

void FStellarCatalog::PrepareMotions(const FPosition& Camera, double UnitMeters)
{
    static const bool Profile = std::getenv("NPGS_FRAME_PROFILE") != nullptr;
    auto Now = [&] { return Profile ? std::chrono::steady_clock::now() : std::chrono::steady_clock::time_point{}; };
    auto Started = Now();
    unsigned Visited = 0;
    if (!_Frame.Motions) _Frame.Motions = std::make_shared<std::vector<FCatalogMotionGpu>>();
    auto& Gpu = *_Frame.Motions;
    auto PreviousCount = Gpu.empty() ? std::size_t(0) : Gpu.size() - 1;
    bool IdentitiesChanged = false;
    if (_OrbitSystems.size() != _Orbits.size() || _OrbitSystemsSourceCount != _Stars.size())
    {
        // 生成行星只追加源和轨道。已有身份映射保持有效，重登记系统才显式从零重建。
        bool Append = _OrbitSystemsSourceCount != 0 && _Frame.MotionSystems;
        IdentitiesChanged = !Append;
        if (!Append)
        {
            _OrbitSystems.clear();
        }
        _OrbitSystems.resize(_Orbits.size(), 0);
        auto Systems = Append
            ? std::make_shared<std::vector<std::uint32_t>>(*_Frame.MotionSystems)
            : std::make_shared<std::vector<std::uint32_t>>();
        Systems->resize(_Motions.size() + 1);
        for (std::size_t Source = Append ? _OrbitSystemsSourceCount : 0; Source < _Stars.size(); ++Source)
        {
            const auto& Star = _Stars[Source];
            auto Id = Star.System ? _Systems[Star.System - 1].Id : Star.Id;
            ObservationSlot(Id);
            for (auto Link = Star.Motion; Link; Link = _Motions[Link - 1].Parent)
            {
                if ((*Systems)[Link]) continue;
                (*Systems)[Link] = Id;
                _OrbitSystems[_Motions[Link - 1].Orbit] = Id;
            }
        }
        _Frame.MotionSystems = std::move(Systems);
        _OrbitSystemsSourceCount = _Stars.size();
        _MotionSelection.Valid = false;
    }
    ++_ObservationFrame;
    std::erase_if(_ObservationWorkingSet, [&](auto Slot) {
        if (_ObservationFrame + 1 - _ObservationLastUsed[Slot] <= 120) return false;
        _ObservationLastUsed[Slot] = 0;
        return true;
    });
    if (!_Frame.MotionVersions) _Frame.MotionVersions = std::make_shared<std::vector<std::uint32_t>>();
    auto& Versions = *_Frame.MotionVersions;
    Versions.resize(_Motions.size() + 1);
    bool UnitChanged = _MotionUnit != UnitMeters;
    _MotionUnit = UnitMeters;
    Gpu.resize(_Motions.size() + 1);
    auto Clock = _Observation.Time.SinceEpoch.Encode();
    if (std::memcmp(&Gpu[0].Anomaly, Clock.data(), Clock.size()) != 0 || !Versions[0])
    {
        std::memcpy(&Gpu[0].Anomaly, Clock.data(), Clock.size());
        ++Versions[0];
    }
    auto CameraWords = Camera.Words();
    if (Gpu[0].Position != CameraWords)
    {
        Gpu[0].Position = CameraWords;
        ++Versions[0];
    }
    float UsageFeedback = (_ObservationFrame & 63u) == 0u ? 1.0f : 0.0f;
    if (Gpu[0].Timing.z != UsageFeedback)
    {
        Gpu[0].Timing.z = UsageFeedback;
        ++Versions[0];
    }
    auto FrameStamp = 2u * _ObservationStamp + 1u;
    auto Stamp = std::bit_cast<float>(FrameStamp);
    auto ReceiverMode = _Observation.Mode == EObservationMode::Receiver ? 1.0f : 0.0f;
    if (Gpu[0].Timing.w != ReceiverMode || std::bit_cast<std::uint32_t>(Gpu[0].Padding.x) != FrameStamp)
    {
        Gpu[0].Timing.w = ReceiverMode;
        Gpu[0].Padding.x = Stamp;
        ++Versions[0];
    }
    auto ContextStamp = 2u * _ObservationContextStamp;
    if (Gpu[0].Reserved.x != ContextStamp)
    {
        Gpu[0].Reserved.x = ContextStamp;
        ++Versions[0];
    }
    auto& Selection = _MotionSelection;
    auto& Active = Selection.Active;
    double Angle = 0.125 * std::sqrt(Visibility.PixelSolidAngle);
    bool SkyEnabled = Visibility.LensQueries;
    if (const auto* Owner = Find(_Frame.SkyOwner))
    {
        auto Offset = Owner->Position.RelativeTo(Camera);
        double Distance = glm::length(Offset);
        bool Visible = 2.0 * Pi * Owner->RadiusMeters >= 0.1 * Visibility.PixelSolidAngle * Distance;
        for (const auto& Plane : Visibility.FrustumPlanes)
        {
            glm::dvec3 Normal(Plane[0], Plane[1], Plane[2]);
            double Margin = (Owner->RadiusMeters * Visibility.DomainRadius + Owner->OrbitBound)
                * (glm::length(Normal) + std::abs(Plane[3]));
            Visible = Visible && glm::dot(Normal, Offset) + Plane[3] * Distance >= -Margin;
        }
        SkyEnabled = SkyEnabled || Visible || Visibility.Conservative;
    }
    auto Within = [](const FPosition& Position, const FPosition& Previous, double Clearance) {
        return Position == Previous || glm::length(Position.RelativeTo(Previous)) < Clearance;
    };
    double FrustumChange = 0.0;
    for (std::size_t I = 0; I < Selection.Frustum.size(); ++I)
    {
        const auto& A = Selection.Frustum[I];
        const auto& B = Visibility.FrustumPlanes[I];
        FrustumChange = std::max(FrustumChange,
            glm::length(glm::dvec3(A[0] - B[0], A[1] - B[1], A[2] - B[2])) + std::abs(A[3] - B[3]));
    }
    bool Reuse = Selection.Valid && Active.size() == _Motions.size() && Angle == Selection.Angle
        && SkyEnabled == Selection.SkyEnabled
        && (FrustumChange == 0.0 || FrustumChange < Selection.FrustumClearance)
        && Selection.Conservative == Visibility.Conservative
        && Within(Camera, Selection.Camera, Selection.CameraClearance)
        && (!SkyEnabled || Within(_Frame.SkyOrigin, Selection.Sky, Selection.SkyClearance));
    std::vector<std::uint32_t> PreviousIndices;
    if (!Reuse)
    {
        PreviousIndices = std::move(Selection.Indices);
        Active.assign(_Motions.size(), false);
        Selection.CameraClearance = Selection.SkyClearance = std::numeric_limits<double>::infinity();
        Selection.FrustumClearance = std::numeric_limits<double>::infinity();
        // 将线性森林切成互不重叠的子树；按节点数分割，避免单个大分支占住整帧。
        std::priority_queue<std::pair<std::uint32_t, std::uint32_t>> Frontier;
        for (std::uint32_t I = 0; I < _Topology.size(); I = _Topology[I].End)
            Frontier.emplace(_Topology[I].End - I, I);
        auto Limit = 4u * std::clamp(std::thread::hardware_concurrency(), 1u, 64u);
        while (!Frontier.empty() && Frontier.size() < Limit && Frontier.top().first > 512)
        {
            auto Root = Frontier.top().second;
            Frontier.pop();
            auto Left = Root + 1, Right = _Topology[Left].End;
            Frontier.emplace(Right - Left, Left);
            Frontier.emplace(_Topology[Root].End - Right, Right);
        }
        struct FQuery
        {
            std::uint32_t Root = 0, Visited = 0;
            double CameraClearance = std::numeric_limits<double>::infinity();
            double SkyClearance = std::numeric_limits<double>::infinity();
            double FrustumClearance = std::numeric_limits<double>::infinity();
            std::vector<std::uint32_t> Motions;
        };
        std::vector<FQuery> Queries(Frontier.size());
        for (auto& Query : Queries)
        {
            Query.Root = Frontier.top().second;
            Frontier.pop();
        }
        CatalogParallelFor(Queries.size(), [&](std::size_t Index) {
            auto& Query = Queries[Index];
            auto End = _Topology[Query.Root].End;
            for (auto I = Query.Root; I < End;)
            {
                ++Query.Visited;
                const auto& Node = _Topology[I];
                const auto& Bounds = _Bounds[I];
                if (!(Bounds.MaximumOrbitBound > 0.0)) { I = Node.End; continue; }
                double Reach = Bounds.MaximumOrbitBound / Angle;
                // 激活集合外留空间余量，已选轨道可暂时多保留；原始角误差界仍决定安全复用距离。
                double Guard = 0.25 * Reach;
                double SearchReach = Reach + Guard;
                auto DistanceSquared = [&](const FPosition& Origin) {
                    auto Offset = Origin.RelativeTo(Bounds.Origin);
                    auto Gap = glm::max(glm::max(Bounds.Minimum - Offset, Offset - Bounds.Maximum), glm::dvec3(0.0));
                    return glm::dot(Gap, Gap);
                };
                double CameraDistance = DistanceSquared(Camera);
                double SkyDistance = SkyEnabled ? DistanceSquared(_Frame.SkyOrigin) : 0.0;
                bool CameraNear = CameraDistance <= SearchReach * SearchReach;
                if (CameraNear && !Visibility.Conservative)
                {
                    auto Center = Bounds.Origin.RelativeTo(Camera) + 0.5 * (Bounds.Minimum + Bounds.Maximum);
                    double Radius = 0.5 * glm::length(Bounds.Maximum - Bounds.Minimum);
                    double Distance = glm::length(Center);
                    for (const auto& Plane : Visibility.FrustumPlanes)
                    {
                        glm::dvec3 Normal(Plane[0], Plane[1], Plane[2]);
                        double Norm = glm::length(Normal) + std::abs(Plane[3]);
                        double Gap = -(glm::dot(Normal, Center) + Plane[3] * Distance) - Radius * Norm;
                        if (Gap <= Guard * Norm) continue;
                        CameraNear = false;
                        double Translation = 0.5 * Gap / Norm;
                        Query.CameraClearance = std::min(Query.CameraClearance, Translation);
                        // 平移与视锥系数变化各用一半间隙；包含平移后的距离上界。
                        Query.FrustumClearance = std::min(Query.FrustumClearance,
                            0.5 * Gap / (Distance + Radius + Translation));
                        break;
                    }
                }
                bool Near = CameraNear || (SkyEnabled && SkyDistance <= SearchReach * SearchReach);
                if (!Near)
                {
                    // 到固定 AABB 的距离是 1-Lipschitz。移动小于所有剪枝间隙时，不会漏入新轨道。
                    // 留半个间隙，并扣除距离运算的舍入尺度；复用集合允许保留已远离的轨道。
                    auto Clearance = [&](double Squared) {
                        double Distance = std::sqrt(Squared);
                        return std::max(0.0, 0.5 * (Distance - Reach) - 1e-12 * (Distance + Reach));
                    };
                    if (CameraDistance > SearchReach * SearchReach)
                        Query.CameraClearance = std::min(Query.CameraClearance, Clearance(CameraDistance));
                    if (SkyEnabled && SkyDistance > SearchReach * SearchReach)
                        Query.SkyClearance = std::min(Query.SkyClearance, Clearance(SkyDistance));
                    I = Node.End;
                    continue;
                }
                ++I;
                if (Node.Star < 0) continue;
                if (auto Motion = _Stars[Node.Star].Motion)
                {
                    Query.Motions.push_back(Motion);
                    // 退场重筛按轨道尺度触发，不再被任一叶恰好贴着判定边缘拖成逐帧全遍历。
                    // 排除节点的原始边界间隙仍是硬安全界，额外激活范围不会漏掉新近轨道。
                    if (CameraNear) Query.CameraClearance = std::min(Query.CameraClearance, 0.5 * Guard);
                    if (SkyEnabled && SkyDistance <= SearchReach * SearchReach)
                        Query.SkyClearance = std::min(Query.SkyClearance, 0.5 * Guard);
                }
            }
        }, 1);
        for (const auto& Query : Queries)
        {
            Visited += Query.Visited;
            Selection.CameraClearance = std::min(Selection.CameraClearance, Query.CameraClearance);
            Selection.SkyClearance = std::min(Selection.SkyClearance, Query.SkyClearance);
            Selection.FrustumClearance = std::min(Selection.FrustumClearance, Query.FrustumClearance);
            for (auto Motion : Query.Motions)
                for (auto Link = Motion; Link; Link = _Motions[Link - 1].Parent) Active[Link - 1] = true;
        }
        Selection.Camera = Camera;
        Selection.Sky = _Frame.SkyOrigin;
        Selection.Angle = Angle;
        Selection.Frustum = Visibility.FrustumPlanes;
        Selection.Conservative = Visibility.Conservative;
        Selection.SkyEnabled = SkyEnabled;
        Selection.Valid = true;
        Selection.Indices.clear();
        Selection.JointIndices.clear();
        Selection.ObservationSlots.clear();
        for (std::uint32_t I = 0; I < Active.size(); ++I)
        {
            if (!Active[I]) continue;
            Selection.Indices.push_back(I);
            Selection.ObservationSlots.push_back(_ObservationSlots.at((*_Frame.MotionSystems)[I + 1]));
            if (_Orbits[_Motions[I].Orbit].Kind == ECatalogOrbitKind::Joint)
                Selection.JointIndices.push_back(I);
        }
        auto& ObservationSlots = Selection.ObservationSlots;
        std::sort(ObservationSlots.begin(), ObservationSlots.end());
        ObservationSlots.erase(std::unique(ObservationSlots.begin(), ObservationSlots.end()), ObservationSlots.end());
    }
    // 普通模式只准备实际需求的系统。GPU 未见过的精细源通过公共反馈补入工作集。
    bool ObservationChanged = false;
    auto ObservationStarted = Now();
    double LightTimeMilliseconds = 0.0;
    std::size_t LightTimeCount = 0;
    if (_Observation.Mode == EObservationMode::Receiver)
    {
        auto Slots = std::move(_PendingObservations);
        _PendingObservations.clear();
        if (!Reuse || _PreparedObservationContextStamp != _ObservationContextStamp)
            Slots.insert(Slots.end(), Selection.ObservationSlots.begin(), Selection.ObservationSlots.end());
        // 固定质心的延迟只随接收上下文改变。新请求单独入队，动态质心仍逐帧准备。
        if (_PreparedObservationContextStamp != _ObservationContextStamp)
            Slots.insert(Slots.end(), _ObservationWorkingSet.begin(), _ObservationWorkingSet.end());
        for (auto Slot : _DynamicObservationSlots)
            if (_ObservationLastUsed[Slot]) Slots.push_back(Slot);
        std::sort(Slots.begin(), Slots.end());
        Slots.erase(std::unique(Slots.begin(), Slots.end()), Slots.end());
        struct FObservationUpdate
        {
            std::uint32_t Slot;
            FObservedSystemTime* Cached;
            const FPosition* Anchor;
            bool Joint;
            FSystemObservation Binding;
        };
        std::vector<FObservationUpdate> Updates;
        Updates.reserve(Slots.size());
        for (auto Slot : Slots)
        {
            const auto& Row = (*_Frame.Observations)[Slot];
            if (ObservedSystemPrepared(Slot)) continue;
            const auto* System = FindSystem(Row.System);
            const auto* Member = System ? Find(System->Members[0]) : nullptr;
            bool Joint = Member && Member->Motion
                && _Orbits[_Motions[Member->Motion - 1].Orbit].Kind == ECatalogOrbitKind::Joint;
            const auto& Anchor = System ? System->Center : Find(Row.System)->Position;
            auto& Cached = _ObservedSystemTimes[Row.System];
            Updates.push_back({Slot, &Cached, &Anchor, Joint, {Row.System, {}, _Observation.ReceptionReady}});
        }
        // 身份登记完成后，各任务只更新独占缓存行；批内不再反复查找系统和观测槽。
        // 联合轨道历史查询与块版本发布仍由主线程完成。
        auto LightTimeStarted = Now();
        LightTimeCount = Updates.size();
        CatalogParallelFor(Updates.size(), [&](std::size_t I) {
            auto& Update = Updates[I];
            auto& Cached = *Update.Cached;
            if (Cached.ReceptionRevision != _ReceptionRevision || Cached.Anchor != *Update.Anchor)
            {
                Cached.LightTime = ObservationLightTime(*Update.Anchor, _Observation.ReceptionPosition);
                Cached.Anchor = *Update.Anchor;
                Cached.ReceptionRevision = _ReceptionRevision;
                Cached.Stamp = 0;
            }
            if (!Update.Joint)
            {
                Update.Binding.Time = _Observation.Time + (-Cached.LightTime);
                if (Update.Binding.Ready)
                {
                    Cached.Time = Update.Binding.Time;
                    Cached.Stamp = _ObservationStamp;
                }
            }
        });
        LightTimeMilliseconds = std::chrono::duration<double, std::milli>(Now() - LightTimeStarted).count();
        _ObservationReady = _ObservationReady && _Observation.ReceptionReady;
        for (auto& Update : Updates)
        {
            if (Update.Joint) Update.Binding = ResolveObservedSystem(Update.Binding.System);
            auto Version = (*_Frame.ObservationVersions)[Update.Slot];
            PublishObservedSystem(Update.Slot, Update.Binding);
            ObservationChanged = ObservationChanged || (*_Frame.ObservationVersions)[Update.Slot] != Version;
        }
        for (auto Slot : Selection.ObservationSlots) TouchObservedSystem(Slot);
        _PreparedObservationContextStamp = _ObservationContextStamp;
    }
    auto ObservationDone = Now();
    auto PreparedTime = [&](std::uint32_t Slot) {
        if (_Observation.Mode == EObservationMode::Universal) return _Observation.Time;
        const auto& Words = (*_Frame.Observations)[Slot].LightTime;
        auto Delay = FDuration::FromWords(std::uint64_t(Words.x) | (std::uint64_t(Words.y) << 32),
            std::uint64_t(Words.z) | (std::uint64_t(Words.w) << 32));
        return FInstant{_Observation.Time.SinceEpoch - Delay};
    };
    _Frame.JointMotionsReady = true;
    // 已筛选出的联合运动单独保留；普通轨道不承担数值历史覆盖检查。
    for (auto I : Selection.JointIndices)
    {
        const auto& Orbit = _Orbits[_Motions[I].Orbit];
        if (!_Frame.JointMotions || (*_Frame.JointMotions)[Orbit.Joint].Coverage.x
            > (*_Frame.JointMotions)[Orbit.Joint].Coverage.y) _Frame.JointMotionsReady = false;
    }
    auto TraversalDone = Now();
    bool ReferenceCached = Reuse && _MotionPrepared && !ObservationChanged
        && _Observation.Time.SinceEpoch == _MotionPreparedTime.SinceEpoch;
    if (ReferenceCached && !UnitChanged && !IdentitiesChanged && _DirtyMotions.empty())
    {
        if (Profile) std::cout << "MOTION_PROFILE cached=1 updates_ms=0 references_ms=0" << std::endl;
        return;
    }
    _MotionPrepared = false;
    // 全部层级共用当前帧参考时刻，父子位置在定点世界坐标中合成。
    // GPU 只求到发射时刻的小增量，避免远处母星的光行时导致近处卫星坐标相消。
    auto& References = _OrbitReferences;
    auto& Slots = _OrbitReferenceSlots;
    if (!Reuse)
    {
        References.clear();
        Slots.resize(_Orbits.size());
        _OrbitMotionNext.resize(_Motions.size());
        _SharedMotionOffsets.assign(_Motions.size(), 0);
        for (auto I : Selection.Indices)
        {
            auto Index = _Motions[I].Orbit;
            if (_Orbits[Index].Kind == ECatalogOrbitKind::Joint) continue;
            auto Slot = Slots[Index];
            if (Slot >= References.size() || References[Slot].Orbit != Index)
            {
                Slots[Index] = std::uint32_t(References.size());
                FOrbitReference Reference;
                Reference.Orbit = Index;
                Reference.Observation = _ObservationSlots.at(_OrbitSystems[Index]);
                References.push_back(Reference);
            }
            if (auto Parent = _Motions[I].Parent) _SharedMotionOffsets[Parent - 1] = 1;
        }
        // 只有被子轨道再次使用的祖先位移值得缓存，叶位移在目标线程直接求值。
        for (auto I : Selection.Indices)
        {
            if (!_SharedMotionOffsets[I]) continue;
            auto& Reference = References[Slots[_Motions[I].Orbit]];
            _OrbitMotionNext[I] = Reference.FirstMotion;
            Reference.FirstMotion = I;
        }
    }
    auto& Offsets = _MotionOffsets;
    Offsets.resize(_Motions.size());
    if (!ReferenceCached) CatalogParallelFor(References.size(), [&](std::size_t I) {
        auto& Reference = References[I];
        const auto& Elements = _Orbits[Reference.Orbit].Elements;
        Reference.Time = PreparedTime(Reference.Observation);
        Reference.Mean = Elements.MeanAt(Reference.Time);
        Reference.Anomaly = KeplerEccentricAnomaly(Reference.Mean, Elements.Eccentricity);
        Reference.State = Elements.EvaluateEccentricAnomaly(Reference.Anomaly);
        // 同一轨道的实例共用刚求出的参考位置，不另开并行阶段再读取。
        for (auto Motion = Reference.FirstMotion; Motion != UINT32_MAX; Motion = _OrbitMotionNext[Motion])
            Offsets[Motion] = FPosition{}.Offset(_Motions[Motion].Scale * Reference.State.Position);
    });
    auto ReferencesDone = Now();
    auto ReferenceAt = [&](std::uint32_t Index) -> const FOrbitReference& { return References[Slots[Index]]; };
    bool FullUpdate = IdentitiesChanged || UnitChanged;
    std::sort(_DirtyMotions.begin(), _DirtyMotions.end());
    _DirtyMotions.erase(std::unique(_DirtyMotions.begin(), _DirtyMotions.end()), _DirtyMotions.end());
    std::vector<std::uint32_t> ChangedIndices;
    std::span<const std::uint32_t> UpdateIndices = Selection.Indices;
    if (!FullUpdate && (!Reuse || !_DirtyMotions.empty() || PreviousCount != _Motions.size()))
    {
        // 重筛只改变活动集合；退场行恢复懒求值，不重写其余静止参数。
        ChangedIndices = Selection.Indices;
        ChangedIndices.insert(ChangedIndices.end(), PreviousIndices.begin(), PreviousIndices.end());
        ChangedIndices.insert(ChangedIndices.end(), _DirtyMotions.begin(), _DirtyMotions.end());
        for (auto I = PreviousCount; I < _Motions.size(); ++I) ChangedIndices.push_back(std::uint32_t(I));
        std::sort(ChangedIndices.begin(), ChangedIndices.end());
        ChangedIndices.erase(std::unique(ChangedIndices.begin(), ChangedIndices.end()), ChangedIndices.end());
        UpdateIndices = ChangedIndices;
    }
    CatalogParallelFor(FullUpdate ? _Motions.size() : UpdateIndices.size(), [&](std::size_t Index) {
        auto I = FullUpdate ? Index : UpdateIndices[Index];
        auto& Target = Gpu[I + 1];
        const auto Previous = Target;
        auto Publish = [&] {
            if (!Versions[I + 1] || std::memcmp(&Previous, &Target, sizeof(Target)) != 0)
                ++Versions[I + 1];
        };
        const auto& Motion = _Motions[I];
        const auto& Orbit = _Orbits[Motion.Orbit];
        bool ParametersChanged = FullUpdate || !Versions[I + 1]
            || std::binary_search(_DirtyMotions.begin(), _DirtyMotions.end(), I);
        auto SystemId = (*_Frame.MotionSystems)[I + 1];

        auto BindObservation = [&](const FPosition& Reference) {
            Target.Observation = _ObservationSlots.at(SystemId);
            // 此位移属于运动参考事件，不依赖观测表的发布时间戳。
            const auto* System = FindSystem(SystemId);
            const auto& Center = System ? System->Center : Find(SystemId)->Position;
            Target.SystemOffset = glm::vec3(Center.RelativeTo(Reference) / UnitMeters);
        };
        if (Orbit.Kind == ECatalogOrbitKind::Joint)
        {
            Target = {};
            Target.Kind = std::uint32_t(Orbit.Kind);
            Target.Position = Orbit.Center.Words();
            Target.Timing = glm::vec4(0.0, 0.0, Motion.Bound / UnitMeters, Active[I] ? 1.0 : 0.0);
            Target.Padding = glm::vec2(std::bit_cast<float>(Orbit.Joint), float(Motion.Scale));
            BindObservation(Orbit.Center);
            Publish();
            return;
        }
        if (!Active[I] && !ParametersChanged && Target.Timing.w == 0.0f) return;
        Target.Kind = std::uint32_t(Orbit.Kind);
        const auto& E = Orbit.Elements;
        FOrbitReference ReferenceState;
        if (Active[I])
        {
            ReferenceState = ReferenceAt(Motion.Orbit);
        }
        else ReferenceState.Mean = E.MeanAt(FInstant{});

        auto Position = Orbit.Center;
        if (Active[I])
        {
            // 在定点世界坐标中合成层级；视图只上传公共相机原点，不重写物理参考位置。
            for (auto Link = std::uint32_t(I + 1); Link; Link = _Motions[Link - 1].Parent)
            {
                const auto& Part = _Motions[Link - 1];
                if (_SharedMotionOffsets[Link - 1])
                {
                    const auto& Offset = Offsets[Link - 1];
                    Position.X += Offset.X;
                    Position.Y += Offset.Y;
                    Position.Z += Offset.Z;
                }
                else Position = Position.Offset(Part.Scale * ReferenceAt(Part.Orbit).State.Position);
            }
        }
        BindObservation(Position);
        double Anomaly = ReferenceState.Anomaly;
        Target.Position = Position.Words();
        Target.Mean = float(ReferenceState.Mean);
        Target.Timing.w = Active[I] ? 1.0f : 0.0f;
        Target.Anomaly = glm::vec4(std::sin(Anomaly), std::cos(Anomaly), 0.0, 0.0);
        auto EncodePeriod = [](double Period, glm::vec2& Mantissa) {
            int Power;
            auto Bits = std::uint64_t(std::ldexp(std::frexp(Period, &Power), 53));
            Mantissa = glm::vec2(std::bit_cast<float>(std::uint32_t(Bits)), std::bit_cast<float>(std::uint32_t(Bits >> 32)));
            return Power - 53;
        };
        if (ParametersChanged)
        {
            Target.Major = glm::vec4(E.SemiMajorAxis * Motion.Scale / UnitMeters, 1.0 - E.Eccentricity);
            Target.Minor = glm::vec4(E.SemiMinorAxis * Motion.Scale / UnitMeters,
                OrbitTau / E.PeriodSeconds * UnitMeters / 299792458.0);
            Target.Timing.x = 0.0f;
            Target.Timing.y = float(E.PeriodSeconds * 299792458.0 / UnitMeters);
            Target.Timing.z = float(Motion.Bound / UnitMeters);
            Target.Parent = Motion.Parent;
            Target.PeriodExponent = EncodePeriod(E.PeriodSeconds, Target.Padding);
        }
        if (!Active[I])
        {
            glm::vec2 Mantissa;
            Target.Anomaly.z = std::bit_cast<float>(EncodePeriod(E.PeriodSeconds * 299792458.0 / UnitMeters, Mantissa));
            Target.Anomaly.x = Mantissa.x;
            Target.Anomaly.y = Mantissa.y;
        }
        Publish();
    });
    _DirtyMotions.clear();
    ++_Frame.MotionRevision;
    _MotionPreparedTime = _Observation.Time;
    // 运动引用就绪与任一无关历史请求的就绪状态分开。观测行变化单独使其失效。
    _MotionPrepared = true;
    if (Profile)
        std::cout << "MOTION_PROFILE references_cached=" << ReferenceCached << " traversal_ms=" << std::chrono::duration<double, std::milli>(TraversalDone - Started).count()
            << " updates_ms=" << std::chrono::duration<double, std::milli>(Now() - TraversalDone).count()
            << " references_ms=" << std::chrono::duration<double, std::milli>(ReferencesDone - TraversalDone).count()
            << " observed_ms=" << std::chrono::duration<double, std::milli>(ObservationDone - ObservationStarted).count()
            << " light_ms=" << LightTimeMilliseconds << " light_count=" << LightTimeCount
            << " observed_systems=" << _ObservationWorkingSet.size()
            << " visited=" << Visited << " active=" << Selection.Indices.size()
            << " references=" << References.size()
            << " shared_offsets=" << std::count(_SharedMotionOffsets.begin(), _SharedMotionOffsets.end(), 1) << " full_update=" << FullUpdate
            << " update_rows=" << (FullUpdate ? _Motions.size() : UpdateIndices.size()) << std::endl;
}

std::vector<FStellarCatalog::FSystemPlanet> FStellarCatalog::LoadSystem(
    const FCatalogSystem& Stored, const std::vector<FCatalogStar>& Parents)
{
    struct FHeader { std::uint32_t Version, Size, Count; };
    constexpr std::uint32_t PlanetCacheVersion = 20261227u;
    auto Directory = std::filesystem::path("Cache/PlanetSystems-v3");
    auto Path = Directory / (std::to_string(StarsPerField) + "-" + std::to_string(Stored.Seed) + ".bin");
    std::vector<FCatalogStar> Planets;
    std::vector<FSystemPlanet> Cached;
    FHeader Header{};
    std::ifstream Input(Path, std::ios::binary);
    bool Loaded = bool(Input.read(reinterpret_cast<char*>(&Header), sizeof(Header)))
        && Header.Version == PlanetCacheVersion && Header.Size == sizeof(FSystemPlanet) && Header.Count < 4096;
    if (Loaded)
    {
        Cached.resize(Header.Count);
        Loaded = bool(Input.read(reinterpret_cast<char*>(Cached.data()), Cached.size() * sizeof(FSystemPlanet)));
    }
    Input.close();
    if (Loaded) return Cached;
    {
        Cached.clear();
        auto System = RestoreSystem(Stored);
        std::seed_seq Seed{20261016u, Stored.Seed};
        System::Generator::FOrbitalGenerator Generator(Seed);
        Generator.GenerateOrbitals(System);
        std::unordered_map<std::uint32_t, FPlanetPhysical> Physical;
        std::unordered_map<const void*, std::uint32_t> Ids;
        for (unsigned I = 0; I < System.StarsData().size(); ++I) Ids[System.StarsData()[I].get()] = Stored.Members[I];
        if (System.PlanetsData().size() >= 4096) throw std::overflow_error("System exceeds planetary identity range");
        for (std::size_t I = 0; I < System.PlanetsData().size(); ++I)
        {
            const auto& Source = *System.PlanetsData()[I];
            FCatalogStar Planet;
            Planet.Id = 0x80000000u | (Stored.Seed << 12u) | std::uint32_t(I);
            Planet.Position = Stored.Center;
            Planet.MassKg = Source.GetMassDigital<double>();
            Planet.RadiusMeters = Source.GetRadius();
            Planet.AgeYears = Source.GetAge();
            Planet.Spin = Source.GetSpin();
            Planet.Temperature = Source.GetBalanceTemperature();
            Planet.Appearance = EStellarAppearance::Planet;
            Planet.EvolutionPhase = int(Source.GetPlanetType());
            Planet.System = Parents.front().System;
            // 基色由详细物理参数生成；目录 Radiance 只表达额外自发光。
            Planet.Radiance = glm::vec3(0.0f);
            if (!(Planet.RadiusMeters > 0.0) || !(Planet.MassKg > 0.0)
                || !std::isfinite(Planet.RadiusMeters) || !std::isfinite(Planet.MassKg))
                throw std::runtime_error("Orbital generator returned invalid planet: " + std::to_string(Planet.Id)
                    + " mass=" + std::to_string(Planet.MassKg) + " radius=" + std::to_string(Planet.RadiusMeters)
                    + " type=" + std::to_string(Planet.EvolutionPhase));
            const auto& Extra = Source.GetExtendedProperties();
            auto Mass = [](const Astro::FComplexMass& Value) {
                return std::array<double, 3>{Value.Z.convert_to<double>(),
                    Value.Volatiles.convert_to<double>(), Value.EnergeticNuclide.convert_to<double>()};
            };
            auto& Detail = Physical[Planet.Id];
            Detail.AtmosphereMass = Mass(Extra.AtmosphereMass);
            Detail.CoreMass = Mass(Extra.CoreMass);
            Detail.OceanMass = Mass(Extra.OceanMass);
            Detail.CrustMineralMass = Source.GetCrustMineralMassDigital<double>();
            if (Extra.CivilizationData)
                Detail.OrganismBiomassKg = Extra.CivilizationData->GetOrganismBiomassDigital<double>();
            Detail.BondAlbedo = Extra.BondAlbedo;
            Detail.EffectiveEmissivity = Extra.EffectiveEmissivity;
            Detail.ReferenceIrradiance = Extra.ReferenceIrradiance;
            Detail.Oblateness = Source.GetOblateness();
            Planet.Oblateness = Detail.Oblateness;
            Detail.MagneticField = Source.GetMagneticField();
            Detail.EscapeVelocity = Source.GetEscapeVelocity();
            Detail.Migrated = Extra.bIsMigrated ? 1u : 0u;
            Detail.Provenance = 1;
            Ids[&Source] = Planet.Id;
            Planets.push_back(Planet);
        }
        std::unordered_map<std::uint32_t, FCatalogStar*> Pending;
        for (auto& Planet : Planets) Pending.emplace(Planet.Id, &Planet);
        auto FindBody = [&](std::uint32_t Body) -> const FCatalogStar* {
            auto It = Pending.find(Body);
            if (It != Pending.end()) return It->second;
            for (const auto& Parent : Parents) if (Parent.Id == Body) return &Parent;
            throw std::out_of_range("Unknown generated orbital parent");
        };
        std::unordered_map<std::uint32_t, std::pair<Astro::FOrbit*, double>> Paths;
        for (const auto& Orbit : System.OrbitsData())
        {
            const void* Parent = nullptr;
            if (Orbit->GetParent().GetObjectType() == Astro::FOrbit::EObjectType::kStar)
                Parent = Orbit->GetParent().GetObject<Astro::AStar>();
            else if (Orbit->GetParent().GetObjectType() == Astro::FOrbit::EObjectType::kPlanet)
                Parent = Orbit->GetParent().GetObject<Astro::APlanet>();
            if (!Parent) continue;
            for (auto& Detail : Orbit->ObjectsData())
            {
                if (auto* Ring = Detail.GetOrbitalObject().GetObject<Astro::AAsteroidCluster>();
                    Ring && Orbit->GetParent().GetObjectType() == Astro::FOrbit::EObjectType::kPlanet && Ids.contains(Parent))
                {
                    auto Body = Ids.at(Parent);
                    auto* Host = Pending.at(Body);
                    double Center = Orbit->GetSemiMajorAxis();
                    // 生成器只提供平均轨道；将质量分布在其邻域并留在实体外，宽度属于标明的模型先验。
                    double HalfWidth = std::min(0.2 * Center, 0.5 * (Center - Host->RadiusMeters));
                    if (HalfWidth > 0.0)
                    {
                        auto& Target = Physical.at(Body).Rings;
                        Target.MassKg = Ring->GetMassDigital<double>();
                        Target.InnerRadius = Center - HalfWidth;
                        Target.OuterRadius = Center + HalfWidth;
                        bool Icy = Ring->GetAsteroidType() == Astro::AAsteroidCluster::EAsteroidType::kRockyIce;
                        Target.ParticleDensity = Icy ? 1000.0f : 3000.0f;
                        Target.SingleScatteringAlbedo = Icy ? glm::vec3(0.65f, 0.67f, 0.7f) : glm::vec3(0.12f, 0.10f, 0.08f);
                        Target.Provenance = 1;
                    }
                    continue;
                }
                auto* Object = Detail.GetOrbitalObject().GetObject<Astro::APlanet>();
                if (!Object || !Ids.contains(Object)) continue;
                auto Body = Ids.at(Object);
                Pending.at(Body)->ParentId = Ids.at(Parent);
                Paths.emplace(Body, std::make_pair(Orbit.get(), Detail.GetInitialTrueAnomaly()));
            }
        }
        std::function<void(FCatalogStar&)> Attach = [&](FCatalogStar& Planet) {
            if (Planet.Motion) return;
            if (!Paths.contains(Planet.Id)) throw std::runtime_error("Planet has no orbital parent");
            if (Pending.contains(Planet.ParentId)) Attach(*Pending.at(Planet.ParentId));
            const auto& Parent = *FindBody(Planet.ParentId);
            auto [Source, Anomaly] = Paths.at(Planet.Id);
            glm::vec2 Normal = Source->GetNormal();
            if (Normal == glm::vec2(0.0f)) Normal = Stored.Normal;
            auto Orbit = AdaptOrbit(*Source, Normal, Parent.MassKg + Planet.MassKg,
                Source->GetSemiMajorAxis(), Anomaly);
            // 以应用轨道倾角后的实际法向采样；生成器将潮汐锁定自转周期写成轨道周期。
            bool Synchronous = Source->GetPeriod() > 0.0f && Planet.Spin == Source->GetPeriod();
            if (Synchronous) Planet.Spin = float(Orbit.PeriodSeconds);
            Planet.SpinAxis = GeneratePlanetSpinAxis(Planet, Orbit, Synchronous);
            Planet.OrbitBound = Parent.OrbitBound + Orbit.Bound();
            Cached.push_back({Planet, Orbit, Physical.at(Planet.Id)});
            Planet.Motion = std::uint32_t(Cached.size());
        };
        for (auto& Planet : Planets) Attach(Planet);
        std::filesystem::create_directories(Directory);
        std::ofstream Output(Path, std::ios::binary | std::ios::trunc);
        Header = {PlanetCacheVersion, sizeof(FSystemPlanet), std::uint32_t(Cached.size())};
        Output.write(reinterpret_cast<const char*>(&Header), sizeof(Header));
        Output.write(reinterpret_cast<const char*>(Cached.data()), Cached.size() * sizeof(FSystemPlanet));
        if (!Output) throw std::runtime_error("Cannot save planetary system");
    }
    return Cached;
}

FStellarCatalog::FPreparedSystem FStellarCatalog::PrepareSystem(
    const FCatalogSystem& Stored, const std::vector<FCatalogStar>& Parents)
{
    FPreparedSystem Result;
    Result.Planets = LoadSystem(Stored, Parents);
    std::unordered_map<std::uint32_t, std::size_t> Indices;
    for (std::size_t I = 0; I < Result.Planets.size(); ++I) Indices.emplace(Result.Planets[I].Star.Id, I);
    for (const auto& Entry : Result.Planets)
    {
        const auto* Orbit = &Entry;
        while (true)
        {
            auto Parent = Indices.find(Orbit->Star.ParentId);
            if (Parent == Indices.end()) break;
            Orbit = &Result.Planets[Parent->second];
        }
        Result.Materials.push_back(PreparePlanet(Entry.Star, &Entry.Physical, &Orbit->Orbit,
            Orbit == &Entry, Result.Droplets));
    }
    return Result;
}

void FStellarCatalog::CommitSystem(std::uint32_t SystemIndex, FPreparedSystem Prepared)
{
    auto& Stored = _Systems[SystemIndex];
    if (Stored.PlanetsGenerated) return;
    const auto& Cached = Prepared.Planets;
    // 后台任务持有值副本；物性和 Mie 表准备完成后才发布到活动目录。
    CollectSky();
    if (!_Frame.Planets) _Frame.Planets = std::make_shared<FPlanetTable>();
    auto& Droplets = _Frame.Planets->Droplets;
    std::vector<std::uint32_t> Models;
    for (std::size_t I = 0; I < Prepared.Droplets.Keys.size(); ++I)
    {
        const auto& Key = Prepared.Droplets.Keys[I];
        auto [It, Added] = Droplets.Indices.try_emplace(Key, std::uint32_t(Droplets.Keys.size()));
        if (Added)
        {
            Droplets.Keys.push_back(Key);
            auto Begin = Prepared.Droplets.Values.begin() + I * PlanetDropletStride;
            Droplets.Values.insert(Droplets.Values.end(), Begin, Begin + PlanetDropletStride);
        }
        Models.push_back(It->second);
    }
    for (auto& Material : Prepared.Materials)
        for (auto& Layer : Material.Clouds)
            // 只有液滴槽保存 Mie 索引。冰云槽保存母层编号，气溶胶不引用液滴表。
            if (Layer.Shape.z > 0.0f && Layer.State.w == 0u) Layer.State.y = Models.at(Layer.State.y);
    std::vector<FCatalogStar> Planets;
    for (const auto& Entry : Cached)
    {
        _PlanetPhysical[Entry.Star.Id] = Entry.Physical;
        Planets.push_back(Entry.Star);
        Planets.back().Motion = 0;
        // 旧生成缓存曾把占位基色放在 Radiance；生成对象的发射初值应为零。
        Planets.back().Radiance=glm::vec3(0.0f);
        Planets.back().VisualIntensity=0.0;
        Planets.back().Oblateness=Entry.Physical.Oblateness;
    }
    std::unordered_map<std::uint32_t, std::size_t> Indices;
    for (std::size_t I = 0; I < Planets.size(); ++I) Indices.emplace(Planets[I].Id, I);
    std::function<void(std::size_t)> Attach = [&](std::size_t I) {
        auto& Planet = Planets[I];
        if (Planet.Motion) return;
        const FCatalogStar* Parent;
        if (auto It = Indices.find(Planet.ParentId); It != Indices.end())
        {
            Attach(It->second);
            Parent = &Planets[It->second];
        }
        else Parent = Find(Planet.ParentId);
        auto Index = std::uint32_t(_Orbits.size());
        _Orbits.push_back({Cached[I].Orbit, Stored.Center});
        _Motions.push_back({Index, Parent->Motion, 1.0, Parent->OrbitBound + Cached[I].Orbit.Bound()});
        Planet.Motion = std::uint32_t(_Motions.size());
        Planet.Position = Stored.Center;
        Planet.OrbitBound = _Motions.back().Bound;
        Planet.System = SystemIndex + 1;
    };
    for (std::size_t I = 0; I < Planets.size(); ++I) Attach(I);
    Stored.PlanetsGenerated = true;
    if (Planets.empty()) return;
    for (const auto& Planet : Planets) _SystemMembers[SystemIndex].push_back(Planet.Id);
    AppendStars(Planets, Prepared.Materials);
    // 行星追加不改变黑洞材质；天空拓扑由 PrepareSky 的源数量检查更新。
    std::cout << "STELLAR_SYSTEM id=" << Stored.Id << " planets=" << Planets.size()
        << " motions=" << _Motions.size() << std::endl;
}

void FStellarCatalog::EnsureSystem(std::uint32_t Id)
{
    const auto* System = FindSystem(Id);
    if (!System) return;
    auto Index = std::uint32_t(System - _Systems.data());
    const auto& Stored = _Systems[Index];
    if (Stored.PlanetsGenerated) return;
    if (_PendingSystem.valid() && _PendingSystemIndex == Index)
    {
        CommitSystem(Index, _PendingSystem.get());
        return;
    }
    std::vector<FCatalogStar> Parents;
    for (auto Parent : Stored.Members) if (Parent) Parents.push_back(*Find(Parent));
    CommitSystem(Index, PrepareSystem(Stored, Parents));
}

void FStellarCatalog::RequestSystem(std::uint32_t Id)
{
    const auto* System = FindSystem(Id);
    if (!System) return;
    auto Index = std::uint32_t(System - _Systems.data());
    if (_Systems[Index].PlanetsGenerated || (_PendingSystem.valid() && _PendingSystemIndex == Index)
        || std::find(_SystemRequests.begin(), _SystemRequests.end(), Index) != _SystemRequests.end()) return;
    _SystemRequests.push_back(Index);
}

void FStellarCatalog::PrepareSystems()
{
    if (_PendingSystem.valid())
    {
        if (_PendingSystem.wait_for(std::chrono::seconds(0)) != std::future_status::ready) return;
        CommitSystem(_PendingSystemIndex, _PendingSystem.get());
    }
    while (!_SystemRequests.empty())
    {
        auto Index = _SystemRequests.front();
        _SystemRequests.pop_front();
        if (_Systems[Index].PlanetsGenerated) continue;
        auto Stored = _Systems[Index];
        std::vector<FCatalogStar> Parents;
        for (auto Parent : Stored.Members) if (Parent) Parents.push_back(*Find(Parent));
        _PendingSystemIndex = Index;
        // 工作线程仅持有本系统的值副本，不读取或修改活动目录。
        _PendingSystem = std::async(std::launch::async,
            [Stored, Parents = std::move(Parents)] { return PrepareSystem(Stored, Parents); });
        break;
    }
}
}
