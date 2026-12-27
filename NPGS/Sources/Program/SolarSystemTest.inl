namespace Npgs
{
void FApplication::LoadSolarTest()
{
    if (!_World.Catalog) return;
    if (_SolarTest.Ids.empty())
    {
        _SolarTest.Origin=_World.Scene.GlobalOrigin().Offset(glm::dvec3(1e15,0,0));
        auto Ids=_World.Catalog->AllocateObjectIds(std::size(World::SolarTestBodies));
        std::vector<World::FCatalogStar> Stars;
        std::vector<World::FPlanetPhysical> Models;
        std::vector<glm::dvec3> Positions;
        constexpr double Pi=3.14159265358979323846;
        for (std::size_t I=0;I<std::size(World::SolarTestBodies);++I)
        {
            const auto& Body=World::SolarTestBodies[I];
            double Phase=std::fmod(double(I)*2.399963229728653,2.0*Pi);
            auto Position=Body.Parent<0 ? glm::dvec3(0.0)
                : Positions[Body.Parent]+1000.0*Body.DistanceKm*glm::dvec3(std::cos(Phase),0.0,std::sin(Phase));
            Positions.push_back(Position);
            World::FCatalogStar Star;
            Star.Id=Ids[I];
            Star.Position=_SolarTest.Origin.Offset(Position);
            Star.MassKg=Body.Mass;
            Star.RadiusMeters=1000.0*Body.RadiusKm;
            Star.Temperature=float(Body.Temperature);
            Star.Spin=float(3600.0*Body.SpinHours);
            double Tilt=Body.ObliquityDegrees*Pi/180.0;
            Star.SpinAxis=glm::vec3(std::sin(Tilt),std::cos(Tilt),0);
            Star.AgeYears=4.57e9;
            Star.EvolutionPhase=std::max(0,Body.Type);
            Star.Appearance=Body.Type<0 ? World::EStellarAppearance::Disk : World::EStellarAppearance::Planet;
            Star.ParentId=Body.Parent<0 ? 0u : Stars[Body.Parent].Id;
            Star.Oblateness=float(Body.Flattening);
            if (Body.Type<0)
            {
                Star.Radiance=glm::vec3(Radiometry::BlackbodyRadiance(Body.Temperature));
                Star.VisualIntensity=Pi*Star.RadiusMeters*Star.RadiusMeters
                    *glm::dot(glm::dvec3(Star.Radiance),glm::dvec3(.2126,.7152,.0722));
            }
            World::FPlanetPhysical Physical;
            Physical.Provenance=2;
            Physical.BondAlbedo=float(Body.Albedo);
            Physical.EffectiveEmissivity=1.0f;
            Physical.Oblateness=float(Body.Flattening);
            Physical.AtmosphereMass={Body.Atmosphere,0,0};
            Physical.Airglow.OxygenResponse=float(Body.OxygenAirglowResponse);
            Physical.Airglow.SodiumResponse=float(Body.SodiumAirglowResponse);
            Physical.OceanMass={Body.Water*8.0/9.0,Body.Water/9.0,0};
            Physical.CoreMass={Body.Mass-Body.Atmosphere-Body.Water,0,0};
            if (Body.RingMass > 0.0)
            {
                Physical.Rings.MassKg=Body.RingMass;
                Physical.Rings.InnerRadius=1000.0*Body.RingInnerKm;
                Physical.Rings.OuterRadius=1000.0*Body.RingOuterKm;
                Physical.Rings.HalfThickness=5.0f;
                Physical.Rings.ParticleRadius=1.0f;
                Physical.Rings.ParticleDensity=900.0f;
                Physical.Rings.SingleScatteringAlbedo=glm::vec3(0.88f,0.85f,0.78f);
                Physical.Rings.Provenance=2;
            }
            double SolarDistance=I==0 ? 1.0 : glm::length(Position);
            Physical.ReferenceIrradiance=float(3.828e26/(4.0*Pi*SolarDistance*SolarDistance));
            Physical.EscapeVelocity=float(std::sqrt(2.0*6.67430e-11*Body.Mass/Star.RadiusMeters));
            Stars.push_back(Star);
            Models.push_back(Physical);
            _SolarTest.Ids.push_back(Star.Id);
        }
        _World.Catalog->AddStars(Stars);
        World::FCatalogSystem System;
        System.Id = _World.Catalog->AllocateObjectIds(1)[0];
        System.Center = _SolarTest.Origin;
        System.Members[0] = Stars.front().Id;
        _World.Catalog->AddSystem(System, _SolarTest.Ids);
        for (std::size_t I=1;I<Stars.size();++I) _World.Catalog->SetPlanetPhysical(Stars[I].Id,Models[I]);
    }
    _World.Scene.SetCatalogRegion(_World.Catalog.get(),_SolarTest.Origin,1e8);
    _World.ShowcaseIndex=-1;
    _World.Paused=true;
    _World.PlaybackRate=1.0;
    _SolarTest.FlashActive=false;
    _SolarTest.FollowSpin=false;
    World::FStellarCatalog::FRadianceUpdate Reset{_SolarTest.Ids[4],glm::vec3(0)};
    _World.Catalog->UpdateRadiances(std::span(&Reset,1));
    SetWorldView(_SolarTest.Ids[3],3.0*World::SolarTestBodies[3].RadiusKm*1000.0/1e8);
    _World.Fov=60.0f;
    if (_Renderer) _Renderer->ResetHistory();
    std::cout<<"SOLAR_TEST bodies="<<_SolarTest.Ids.size()<<" mars="<<_SolarTest.Ids[4]<<std::endl;
}

void FApplication::UpdateSolarTest(double DeltaSeconds)
{
    if (!_World.Catalog) return;
    static bool GeneratedProbe=false;
    if (!GeneratedProbe && std::getenv("NPGS_GENERATED_PLANET_TEST"))
    {
        GeneratedProbe=true;
        std::uint32_t Target=0;
        for (const auto& System:_World.Catalog->Systems())
        {
            if (System.PlanetsGenerated) continue;
            _World.Catalog->EnsureSystem(System.Members[0]);
            for (auto Id:_World.Catalog->Members(System.Members[0]))
            {
                const auto* Star=_World.Catalog->Find(Id);
                const auto* Physical=_World.Catalog->PlanetPhysical(Id);
                if (Star && Physical && Physical->Provenance==1 && Star->Motion!=0
                    && Star->EvolutionPhase<5 && Physical->AtmosphereMassKg()>0.0)
                { Target=Id; break; }
            }
            if (Target) break;
        }
        if (!Target) throw std::runtime_error("Generated planet test found no atmospheric hard surface");
        const auto* Star=_World.Catalog->Find(Target);
        const auto* Physical=_World.Catalog->PlanetPhysical(Target);
        auto Position=_World.Catalog->Evaluate(Target,_World.TimeSeconds).Position;
        _World.Scene.SetCatalogRegion(_World.Catalog.get(),Position,1e8);
        _World.ShowcaseIndex=-1;
        _World.Paused=false;
        _World.PlaybackRate=1.0;
        SetWorldView(Target,3.0*Star->RadiusMeters/1e8);
        _World.Fov=60.0f;
        if (_Renderer) _Renderer->ResetHistory();
        std::cout<<"GENERATED_PLANET_TEST id="<<Target<<" motion="<<Star->Motion
            <<" provenance="<<Physical->Provenance<<" radius="<<Star->RadiusMeters
            <<" atmosphere_kg="<<Physical->AtmosphereMassKg()<<" ocean_kg="<<Physical->OceanMassKg()
            <<" oblateness="<<Physical->Oblateness<<std::endl;
    }
    if (_SolarTest.Ids.empty() && std::getenv("NPGS_SOLAR_TEST"))
    {
        LoadSolarTest();
        _SolarTest.FlashActive=std::getenv("NPGS_SOLAR_STATIC_TEST")==nullptr;
        _SolarTest.FollowSpin=_SolarTest.FlashActive && std::getenv("NPGS_SOLAR_FLASH_STATIC_TEST")==nullptr;
        SetWorldOrbitAxis();
    }
    double Step=DeltaSeconds*_SolarTest.TestRate;
    if (_SolarTest.FlashActive && _SolarTest.Ids.size()>4)
    {
        _SolarTest.FlashAge+=Step;
        auto Id=_SolarTest.Ids[4];
        if (const auto* Mars=_World.Catalog->Find(Id))
        {
            World::FStellarCatalog::FRadianceUpdate Change{Id,World::ExponentialFlashRadiance(Mars->RadiusMeters,_SolarTest.FlashAge,Mars->Oblateness)};
            _World.Catalog->UpdateRadiances(std::span(&Change,1));
        }
    }
    if (_SolarTest.FollowSpin && !_bGeodesicMode && _FreeCamera->GetCameraMode())
    {
        if (const auto* Target=_World.Catalog->Find(_World.Reference);
            Target && !World::HasCompactSpacetime(Target->Appearance) && Target->Spin!=0.0f)
        {
            SetWorldOrbitAxis();
            _FreeCamera->ProcessOrbital(360.0*Step/double(Target->Spin),0.0);
        }
    }
}

void FApplication::SetStellarFlashTest(bool Enabled)
{
    if (!_World.Catalog || Enabled == _StellarFlash.Active) return;
    if (!Enabled)
    {
        std::vector<World::FStellarCatalog::FRadianceUpdate> Changes;
        for (const auto& Source : _StellarFlash.Sources)
            Changes.push_back({Source.Id, Source.Original});
        auto Restored = _World.Catalog->UpdateRadiances(Changes);
        _StellarFlash.Active = false;
        _StellarFlash.Sources.clear();
        std::cout << "STELLAR_FLASH disabled restored=" << Restored << std::endl;
        return;
    }

    // Legacy snapshots retain the solar bodies in the catalog, but have no UI test IDs.
    const World::FCatalogStar* Sun = nullptr;
    if (!_SolarTest.Ids.empty()) Sun = _World.Catalog->Find(_SolarTest.Ids.front());
    if (!Sun)
        for (const auto& Star : _World.Catalog->Stars())
        {
            const auto* Physical = _World.Catalog->PlanetPhysical(Star.Id);
            if (!Physical || Physical->Provenance != 2) continue;
            const auto* Parent = _World.Catalog->Find(Star.ParentId);
            if (Parent && Parent->Appearance == World::EStellarAppearance::Disk)
            { Sun = Parent; break; }
        }
    if (!Sun)
    {
        LoadSolarTest();
        Sun = _World.Catalog->Find(_SolarTest.Ids.front());
    }
    auto Origin = _World.Catalog->Evaluate(Sun->Id, _World.TimeSeconds).Position;
    constexpr double Au = 149597870700.0, Pi = 3.14159265358979323846;
    double TargetY = 10.0 * Sun->VisualIntensity / (Au * Au);
    std::vector<std::pair<double, std::uint32_t>> Nearby;
    for (const auto& Star : _World.Catalog->Stars())
    {
        if (Star.Appearance != World::EStellarAppearance::Disk || Star.Id == Sun->Id
            || (Sun->System && Star.System == Sun->System) || !(Star.RadiusMeters > 0.0)) continue;
        auto Relative = Star.Position.RelativeTo(Origin);
        Nearby.emplace_back(glm::dot(Relative, Relative), Star.Id);
    }
    if (Nearby.size() < 100)
    {
        _Snapshot.Notice = "恒星闪光测试需要至少 100 颗外部恒星";
        _Snapshot.NoticeUntil = glfwGetTime() + 8.0;
        return;
    }
    // One activation-time query; frame updates only visit the selected 100 sources.
    std::size_t Count = std::min<std::size_t>(1024, Nearby.size());
    if (Count < Nearby.size())
        std::nth_element(Nearby.begin(), Nearby.begin() + Count, Nearby.end());
    Nearby.resize(Count);
    std::sort(Nearby.begin(), Nearby.end());
    std::mt19937 Random(_StellarFlash.Seed);
    _StellarFlash.Sources.clear();
    double MaximumCalibrationError = 0.0;
    for (std::size_t I = 0; I < 100; ++I)
    {
        std::uniform_int_distribution<std::size_t> Pick(I, Count - 1);
        std::swap(Nearby[I], Nearby[Pick(Random)]);
        const auto& Star = *_World.Catalog->Find(Nearby[I].second);
        auto Relative = _World.Catalog->Evaluate(Star.Id, _World.TimeSeconds).Position.RelativeTo(Origin);
        double DistanceSquare = glm::dot(Relative, Relative);
        double Area = Pi * Star.RadiusMeters * Star.RadiusMeters
            * World::CatalogProjectedRatio(Star, glm::normalize(Relative));
        FStellarFlashSource Source;
        Source.Id = Star.Id;
        Source.Original = Star.Radiance;
        Source.Flash = glm::vec3(0.0f, float(TargetY * DistanceSquare / (0.7152 * Area)), 0.0f);
        Source.Period = 0.001 * std::uniform_int_distribution<int>(50, 1000)(Random);
        Source.Phase = Source.Period * (double(Random()) / 4294967296.0);
        MaximumCalibrationError = std::max(MaximumCalibrationError,
            std::abs(0.7152 * Source.Flash.y * Area / DistanceSquare / TargetY - 1.0));
        _StellarFlash.Sources.push_back(Source);
        if (std::getenv("NPGS_STELLAR_FLASH_TEST"))
            std::cout << "STELLAR_FLASH_SOURCE id=" << Source.Id << " period_ms=" << 1000.0 * Source.Period
                << " phase_ms=" << 1000.0 * Source.Phase << " distance_m=" << std::sqrt(DistanceSquare)
                << " green=" << Source.Flash.y << std::endl;
    }
    _StellarFlash.Elapsed = 0.0;
    _StellarFlash.LastWallTime = glfwGetTime();
    _StellarFlash.Active = true;
    std::cout << "STELLAR_FLASH enabled count=" << _StellarFlash.Sources.size()
        << " seed=" << _StellarFlash.Seed << " target_y=" << TargetY
        << " calibration_relative_error=" << MaximumCalibrationError << std::endl;
}

void FApplication::UpdateStellarFlashTest()
{
    bool Probe = std::getenv("NPGS_STELLAR_FLASH_TEST") != nullptr;
    if (Probe && !_StellarFlash.EnvironmentStarted && _Snapshot.CaptureFrames >= 8)
    {
        _StellarFlash.EnvironmentStarted = true;
        SetStellarFlashTest(true);
    }
    double Now = glfwGetTime();
    if (!_StellarFlash.Active) return;
    double Step = std::max(0.0, Now - _StellarFlash.LastWallTime);
    _StellarFlash.LastWallTime = Now;
    if (_Snapshot.Replay && !Probe) return;
    if (Probe)
    {
        if (const char* Fixed = std::getenv("NPGS_STELLAR_FLASH_STEP_MS"))
            Step = std::max(0.0, std::strtod(Fixed, nullptr) * 0.001);
        if (const char* Stop = std::getenv("NPGS_STELLAR_FLASH_STOP_FRAME");
            Stop && _Snapshot.CaptureFrames >= std::strtoul(Stop, nullptr, 10))
        { SetStellarFlashTest(false); return; }
    }
    _StellarFlash.Elapsed += Step;
    std::array<World::FStellarCatalog::FRadianceUpdate, 100> Changes;
    std::size_t Count = 0, OnCount = 0;
    for (auto& Source : _StellarFlash.Sources)
    {
        bool On = std::fmod(_StellarFlash.Elapsed + Source.Phase, Source.Period) < 0.5 * Source.Period;
        OnCount += On;
        if (On == Source.On) continue;
        Changes[Count++] = {Source.Id, Source.Original + (On ? Source.Flash : glm::vec3(0.0f))};
        Source.On = On;
    }
    double Begin = glfwGetTime();
    if (Count) _World.Catalog->UpdateRadiances(std::span(Changes.data(), Count));
    if (Probe)
        std::cout << "STELLAR_FLASH_UPDATE frame=" << _FrameCount << " capture=" << _Snapshot.CaptureFrames
            << " elapsed_ms=" << 1000.0 * _StellarFlash.Elapsed << " changed=" << Count << " on=" << OnCount
            << " cpu_ms=" << 1000.0 * (glfwGetTime() - Begin) << std::endl;
}

void FApplication::DrawSolarTestUI()
{
    ImGui::SetNextWindowCollapsed(true,ImGuiCond_Once);
    ImGui::SetNextWindowSize(ImVec2(410,0),ImGuiCond_FirstUseEver);
    if (ImGui::Begin("行星与瞬变光源测试（临时）"))
    {
        bool StellarFlash = _StellarFlash.Active;
        if (ImGui::Checkbox("100 颗恒星绿色闪光", &StellarFlash)) SetStellarFlashTest(StellarFlash);
        ImGui::TextWrapped("太阳系附近 1024 颗恒星中随机选 100 颗；周期 50–1000 ms，半周期亮。每颗绿色增量在太阳系处约为太阳在 1 AU 处视亮度的 10 倍。按现实时间更新，关闭恢复原辐射。");
        if (ImGui::Button("重新随机选星"))
        {
            SetStellarFlashTest(false);
            ++_StellarFlash.Seed;
            SetStellarFlashTest(true);
        }
        ImGui::Text("闪光随机种子：%u", _StellarFlash.Seed);
        if (ImGui::Button("载入太阳系测试场景")) LoadSolarTest();
        ImGui::SameLine();
        if (ImGui::Button("地球静止观测") && _World.Catalog)
        {
            if (_SolarTest.Ids.empty()) LoadSolarTest();
            _World.Paused=true;
            _SolarTest.FollowSpin=false;
            if (_World.Reference!=_SolarTest.Ids[3])
            {
                const auto* Earth=_World.Catalog->Find(_SolarTest.Ids[3]);
                _World.Scene.SetCatalogRegion(_World.Catalog.get(),Earth->Position,1e8);
                SetWorldView(Earth->Id,3.0*Earth->RadiusMeters/1e8);
            }
        }
        ImGui::TextWrapped("地球固定、不公转。静止观测暂停世界时间、关闭相机同步自转，火星闪光仍按测试时钟正常衰减；已在地球旁时保留当前视点。移动相机或改变光源仍会正常更新天空。");
        ImGui::TextWrapped("真实尺度、固定示意轨道相位，非星历。每颗行星最多四颗卫星；冥王星选取四颗较大卫星。暂不含环和云。");
        ImGui::TextWrapped("测试时钟按现实秒推进，独立于世界暂停；倍率同时作用于闪光与相机同步。");
        ImGui::InputDouble("测试时间倍率",&_SolarTest.TestRate,1.0,10.0,"%.3f");
        if (!std::isfinite(_SolarTest.TestRate) || _SolarTest.TestRate<0.0) _SolarTest.TestRate=0.0;
        if (ImGui::Checkbox("绕转相机同步目标自转",&_SolarTest.FollowSpin)) SetWorldOrbitAxis();
        if (!_SolarTest.Ids.empty())
        {
            if (ImGui::Button("火星闪光：1e28 J / 半衰期 10 s"))
            {
                _SolarTest.FlashAge=0.0;
                _SolarTest.FlashActive=true;
                UpdateSolarTest(0.0);
            }
            ImGui::SameLine();
            if (ImGui::Button("熄灭"))
            {
                _SolarTest.FlashActive=false;
                World::FStellarCatalog::FRadianceUpdate Change{_SolarTest.Ids[4],glm::vec3(0)};
                _World.Catalog->UpdateRadiances(std::span(&Change,1));
            }
            ImGui::TextWrapped("闪光假设：6000 K 黑体谱、火星椭球表面均匀发射；1e28 J 是全波段积分能量。手动熄灭会截断尾部能量。");
            if (_SolarTest.FlashActive)
                ImGui::Text("t = %.3f s    P = %.6g W",_SolarTest.FlashAge,World::ExponentialFlashPower(_SolarTest.FlashAge));
            if (ImGui::CollapsingHeader("选择绕转天体",ImGuiTreeNodeFlags_DefaultOpen))
                for (std::size_t I=0;I<_SolarTest.Ids.size();++I)
                {
                    if (ImGui::Selectable(World::SolarTestBodies[I].Name,_World.Reference==_SolarTest.Ids[I]))
                    {
                        auto Id=_SolarTest.Ids[I];
                        const auto* Body=_World.Catalog->Find(Id);
                        _World.Scene.SetCatalogRegion(_World.Catalog.get(),Body->Position,1e8);
                        SetWorldView(Id,3.0*Body->RadiusMeters/1e8);
                    }
                }
        }
    }
    ImGui::End();
}
}
