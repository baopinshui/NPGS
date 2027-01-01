namespace
{
namespace UI = System::UI;

// 目录策略是唯一可编辑状态。切换积分器只写 Method，保留盘与喷流的开关。
class FDemoMethodSlider final : public UI::LinearTechSlider<int>
{
public:
    explicit FDemoMethodSlider(World::FWorldScene& scene)
        : LinearTechSlider("i18ntext.ui.demo_method", &_Method, 0, 1), _Scene(scene) {}

    void Update(float dt) override
    {
        _Method = _Scene.Catalog()->CompactPolicy(_Scene.ActiveBlackHole()).x;
        LinearTechSlider::Update(dt);
    }

    void OnDrag(float position) override
    {
        LinearTechSlider::OnDrag(position);
        Apply();
    }

    void SetValueFromParsedInput(double value) override
    {
        LinearTechSlider::SetValueFromParsedInput(value);
        Apply();
    }

private:
    void Apply()
    {
        auto id = _Scene.ActiveBlackHole();
        auto policy = _Scene.Catalog()->CompactPolicy(id);
        if (_Method != policy.x) _Scene.SetSinglePolicy(id, _Method, policy.y);
    }

    World::FWorldScene& _Scene;
    int _Method = World::SeparatedMethod;
};

class FDemoObjectControls : public UI::VBox
{
public:
    FDemoObjectControls(FApplication& app, World::FObjectId id, const World::FWorldSceneGpu& frame)
        : _App(app), _Id(id), _Frame(frame)
    {
        m_width = UI::Length::Stretch();
        m_height = UI::Length::Content();
        m_padding = 10.0f;
    }

    void BindSingleSettings(UI::UIElement::Ptr shadowCulling, std::span<const UI::UIElement::Ptr> single,
                            std::span<const UI::UIElement::Ptr> polarization)
    {
        _ShadowCulling = std::move(shadowCulling);
        _SingleSettings.assign(single.begin(), single.end());
        _Polarization.assign(polarization.begin(), polarization.end());
    }

    void Update(float dt) override
    {
        // 两个成员分开或合并为遗迹后才有单洞材质。轨道成员没有独立的观者标架。
        bool single = false;
        bool polarization = false;
        bool culling = false;
        for (const auto& domain : _Frame.Domains)
        {
            if (!domain.Active || domain.Motion == World::EDomainMotion::Binary) continue;
            single = true;
            polarization |= domain.Motion != World::EDomainMotion::BinaryMember;
#ifdef NPGS_SINGLE_FILE_DEMO
            culling = true;
#else
            culling |= domain.Method == World::SeparatedMethod;
#endif
        }
        for (const auto& item : _SingleSettings) item->m_visible = single;
        for (const auto& item : _Polarization) item->m_visible = polarization;
        _ShadowCulling->m_visible = culling;

        auto fields = _App.WorldObjectParameters(_Id);
        bool same = std::equal(fields.begin(), fields.end(), _Fields.begin(), _Fields.end(),
            [](const auto& a, const auto& b) { return a.Key == b.Key && a.Choices == b.Choices; });
        if (!same)
        {
            m_children.clear();
            _Values.resize(fields.size());
            for (std::size_t i = 0; i < fields.size(); ++i)
            {
                const auto& field = fields[i];
                _Values[i] = field.Value;
                std::string label = field.Key == "mass" ? "BlackHoleMassSol" :
                    field.Key == "spin" ? "Spin" : field.Key;
                if (field.Choices.empty())
                    AddChild(std::make_shared<UI::ThrottleTechSlider<double>>(label, &_Values[i],
                        field.Key == "Hopper" ? 0.01 : 0.1));
                else
                    AddChild(std::make_shared<UI::LinearTechSlider<double>>(label, &_Values[i],
                        field.Minimum, field.Maximum));
            }
        }
        // Mouse and keyboard input arrive before Update. Preserve edits during readback.
        for (std::size_t i = 0; i < fields.size(); ++i)
            if (!same || _Values[i] == _Fields[i].Value) _Values[i] = fields[i].Value;
        _Fields = std::move(fields);
        VBox::Update(dt);
        for (std::size_t i = 0; i < _Fields.size(); ++i)
        {
            const auto& field = _Fields[i];
            if (_Values[i] == field.Value) continue;
            _App.SetWorldObjectParameter(_Id, field.Key, field.Choices.empty() ? _Values[i] : std::round(_Values[i]));
            _Values[i] = field.Value; // Next frame reads the accepted value from its owner.
        }
    }

private:
    UI::UIElement::Ptr _ShadowCulling;
    FApplication& _App;
    World::FObjectId _Id;
    const World::FWorldSceneGpu& _Frame;
    std::vector<UI::UIElement::Ptr> _SingleSettings;
    std::vector<UI::UIElement::Ptr> _Polarization;
    std::vector<double> _Values;
    std::vector<World::FEditableParameter> _Fields;
};
}

void FApplication::PopulateDemoMenu(System::UI::NeuralMenu& menu)
{
    if (!_BlackHoleDemo) return;
    auto& args = _Settings.BlackHoleArgs;
    auto& items = menu.m_settings_content_box->m_children;
    if (!_DemoBinary)
    {
        auto common = items.size();
        menu.m_settings_content_box->AddChild(std::make_shared<FDemoMethodSlider>(_World.Scene));
        menu.AddThrottle("i18ntext.ui.demo_electric", &_Settings.ElectricCharge, 0.1);
        menu.AddThrottle("i18ntext.ui.demo_magnetic", &_Settings.MagneticCharge, 0.1);
        menu.AddLinear("i18ntext.ui.demo_imaginary", &_Settings.ImaginaryCharges, 0, 1);
        menu.AddThrottle("i18ntext.ui.demo_camera_charge", &_Settings.CameraCharge, 0.1f);
        std::rotate(items.begin(), items.begin() + common, items.end());
    }
    menu.AddLinear("DEBUG", &_World.Debug, 0, _DemoBinary ? 1 : 6);
    menu.AddLinear("Prepass", &args.Prepass, 0, 1);
    if (!_DemoBinary)
    {
        menu.AddLinear("Whitehole", &args.Whitehole, 0, 1);
        menu.AddLinear("InWhichUniverse", &args.InWhichUniverse, 0, 2);
        menu.AddLinear("EnableHeatHaze", &args.EnableHeatHaze, 0, 1);
        menu.AddThrottle("HeatHaze", &args.HeatHaze);
    }
    menu.AddThrottle("Quality", &_World.Quality);
    auto controls = std::make_shared<FDemoObjectControls>(*this, _World.Scene.ActiveBlackHole(), _World.Gpu);
    menu.m_settings_content_box->AddChild(controls);
    menu.AddLinear("BackShiftMax", &args.BackShiftMax, 1.0f, 10000.0f);
    menu.AddThrottle("BackgroundBrightmut", &args.BackgroundBrightmut);

    menu.AddLinear("EnableShadowCulling", &args.EnableShadowCulling, 0, 1);
    auto shadowCulling = items.back();

    auto firstSingle = items.size();
    menu.AddLinear("Grid", &args.Grid, 0, 1);
    menu.AddLinear("UseImageDisk", &args.UseImageDisk, 0, 1);
    menu.AddThrottle("ImageRotationSpeed", &args.ImageRotationSpeed);
    menu.AddThrottle("DensestarsurfaceR", &args.DensestarsurfaceR);
    menu.AddThrottle("DensestarBlackbodyIntensityExponent", &args.DensestarBlackbodyIntensityExponent);
    menu.AddThrottle("DensestarRedShiftColorExponent", &args.DensestarRedShiftColorExponent);
    menu.AddThrottle("DensestarRedShiftIntensityExponent", &args.DensestarRedShiftIntensityExponent);
    menu.AddThrottle("DensestarBrightmut", &args.DensestarBrightmut);
    menu.AddThrottle("BlackbodyIntensityExponent", &args.BlackbodyIntensityExponent);
    menu.AddThrottle("PhotonRingColorTempBoost", &args.PhotonRingColorTempBoost);
    menu.AddThrottle("BoostRot", &args.BoostRot);
    menu.AddThrottle("JetRedShiftIntensityExponent", &args.JetRedShiftIntensityExponent);
    menu.AddThrottle("JetShiftMax", &args.JetShiftMax);

    auto firstPolarizer = items.size();
    menu.AddLinear("Polarization", &args.Polarization, 0, 2);
    menu.AddLinear("PolarizationAngle", &args.PolarizationAngle, 0.0f, 6.2831853f);
    auto settings = std::span(items);
    controls->BindSingleSettings(shadowCulling, settings.subspan(firstSingle, firstPolarizer - firstSingle),
                                 settings.subspan(firstPolarizer));
}
