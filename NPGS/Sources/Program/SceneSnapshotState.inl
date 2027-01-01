// Scene snapshot schema 1. Matrices are column-major; quaternions are xyzw.
// Fixed-point positions/times use their defined 16-byte little-endian wire format.
struct FSceneSnapshotAccess
{
    using Json = nlohmann::ordered_json;
    template<class T> static void Value(Json& J, T& V, bool Read)
    {
        if constexpr (std::is_floating_point_v<T>)
        {
            if (Read)
            {
                if (J.is_string())
                {
                    const auto S = J.get<std::string>();
                    if (S == "NaN") V = std::numeric_limits<T>::quiet_NaN();
                    else if (S == "Infinity") V = std::numeric_limits<T>::infinity();
                    else if (S == "-Infinity") V = -std::numeric_limits<T>::infinity();
                    else throw std::runtime_error("Invalid snapshot floating-point value");
                }
                else V = J.get<T>();
            }
            else if (std::isnan(V)) J = "NaN";
            else if (std::isinf(V)) J = V < 0 ? "-Infinity" : "Infinity";
            else J = V;
        }
        else if constexpr (std::is_arithmetic_v<T> || std::is_enum_v<T> || std::is_same_v<T, std::string>)
        {
            if (Read) V = J.get<T>();
            else J = V;
        }
        else Fields(J, V, Read);
    }
    template<class T> static void Field(Json& J, const char* Name, T& V, bool Read)
    {
        Value(Read ? J.at(Name) : J[Name], V, Read);
    }
    template<class T> static Json Encode(T V)
    {
        Json J;
        Value(J, V, false);
        return J;
    }
    template<class T> static T Decode(Json J)
    {
        T V{};
        Value(J, V, true);
        return V;
    }
    template<class T> static void Value(Json& J, std::vector<T>& V, bool Read)
    {
        if (Read) V.resize(J.size());
        else J = Json::array();
        for (std::size_t Index = 0; Index < V.size(); ++Index)
        {
            if (!Read) J.push_back(nullptr);
            Value(J.at(Index), V[Index], Read);
        }
    }
    template<class T, std::size_t N> static void Value(Json& J, std::array<T, N>& V, bool Read)
    {
        if (!Read) J = Json::array();
        if (Read && J.size() != N) throw std::runtime_error("Snapshot array size mismatch");
        for (std::size_t I = 0; I < N; ++I)
        {
            if (!Read) J.push_back(nullptr);
            Value(J.at(I), V[I], Read);
        }
    }
    template<class T, std::size_t N> static void Value(Json& J, T (&V)[N], bool Read)
    {
        if (!Read) J = Json::array();
        if (Read && J.size() != N) throw std::runtime_error("Snapshot array size mismatch");
        for (std::size_t I = 0; I < N; ++I)
        {
            if (!Read) J.push_back(nullptr);
            Value(J.at(I), V[I], Read);
        }
    }
    template<class T> static void Value(Json& J, std::optional<T>& V, bool Read)
    {
        if (Read) V = J.is_null() ? std::nullopt : std::optional<T>(Decode<T>(J));
        else J = V ? Encode(*V) : Json(nullptr);
    }
    template<class K, class T> static void Value(Json& J, std::unordered_map<K, T>& V, bool Read)
    {
        if (Read)
        {
            V.clear();
            for (const auto& Item : J) V.emplace(Item.at("Id").get<K>(), Decode<T>(Item.at("Value")));
        }
        else
        {
            J = Json::array();
            std::vector<K> Keys;
            for (const auto& Item : V) Keys.push_back(Item.first);
            std::sort(Keys.begin(), Keys.end());
            for (auto Key : Keys) J.push_back({{"Id", Key}, {"Value", Encode(V.at(Key))}});
        }
    }
    template<glm::length_t N, class T, glm::qualifier Q> static void Value(Json& J, glm::vec<N,T,Q>& V, bool Read)
    {
        if (!Read) J = Json::array();
        if (Read && J.size() != N) throw std::runtime_error("Snapshot vector size mismatch");
        for (int I = 0; I < N; ++I)
        {
            if (!Read) J.push_back(nullptr);
            Value(J.at(I), V[I], Read);
        }
    }
    template<glm::length_t C, glm::length_t R, class T, glm::qualifier Q>
    static void Value(Json& J, glm::mat<C,R,T,Q>& V, bool Read)
    {
        if (!Read) J = Json::array();
        if (Read && J.size() != C) throw std::runtime_error("Snapshot matrix size mismatch");
        for (int I = 0; I < C; ++I)
        {
            if (!Read) J.push_back(nullptr);
            Value(J.at(I), V[I], Read);
        }
    }
    template<class T, glm::qualifier Q> static void Value(Json& J, glm::qua<T,Q>& V, bool Read)
    {
        std::array<T,4> A{V.x,V.y,V.z,V.w};
        Value(J, A, Read);
        if (Read) V = {A[3], A[0], A[1], A[2]};
    }
    template<unsigned Bits> static void Value(Json& J, World::TFixed128<Bits>& V, bool Read)
    {
        auto Bytes = V.Encode();
        Value(J, Bytes, Read);
        if (Read) V = World::TFixed128<Bits>::Decode(Bytes);
    }
    static void Fields(Json& J, World::FPosition& V, bool Read)
    {
        Field(J, "X", V.X, Read);
        Field(J, "Y", V.Y, Read);
        Field(J, "Z", V.Z, Read);
    }
    static void Fields(Json& J, World::FInstant& V, bool Read)
    {
        Field(J, "SinceEpoch", V.SinceEpoch, Read);
    }
    static void Fields(Json& J, World::FWorldEvent& V, bool Read)
    {
        Field(J, "PositionMeters", V.PositionMeters, Read);
        Field(J, "TimeSeconds", V.TimeSeconds, Read);
    }
    static void Fields(Json& J, World::FWorldObserver& V, bool Read)
    {
        Field(J, "Event", V.Event, Read);
        Field(J, "Frame", V.Frame, Read);
        Field(J, "CausalSign", V.CausalSign, Read);
        Field(J, "OpticalScale", V.OpticalScale, Read);
        Field(J, "Carrier", V.Carrier, Read);
        Field(J, "HasCarrier", V.HasCarrier, Read);
        Field(J, "RayBasis", V.RayBasis, Read);
        Field(J, "RayRotation", V.RayRotation, Read);
        Field(J, "RayBoost", V.RayBoost, Read);
    }
    static void Fields(Json& J, World::FInertialTransform& V, bool Read)
    {
        Field(J, "Reference", V.Reference, Read);
        Field(J, "VelocityMetersPerSecond", V.VelocityMetersPerSecond, Read);
        Field(J, "WorldFromLocal", V.WorldFromLocal, Read);
        Field(J, "LengthUnitMeters", V.LengthUnitMeters, Read);
    }
    static void Fields(Json& J, World::FWorldFreeFrame& V, bool Read)
    {
        Field(J, "Observer", V.Observer, Read);
        Field(J, "Initialized", V.Initialized, Read);
        Field(J, "_Anchor", V._Anchor, Read);
        Field(J, "_OpticalBasis", V._OpticalBasis, Read);
    }
    static void Fields(Json& J, World::FWorldMotion& V, bool Read)
    {
        Field(J, "PositionMeters", V.PositionMeters, Read);
        Field(J, "VelocityMetersPerSecond", V.VelocityMetersPerSecond, Read);
    }
    static void Fields(Json& J, World::FConicSettings& V, bool Read)
    {
        Field(J, "Enabled", V.Enabled, Read);
        Field(J, "Energy", V.Energy, Read);
        Field(J, "AngularMomentum", V.AngularMomentum, Read);
    }
    static void Fields(Json& J, World::FBinaryObjectData& V, bool Read)
    {
        Field(J, "PrimaryMass", V.PrimaryMass, Read);
        Field(J, "SecondaryMass", V.SecondaryMass, Read);
        Field(J, "PrimarySpin", V.PrimarySpin, Read);
        Field(J, "SecondarySpin", V.SecondarySpin, Read);
        Field(J, "PrimaryCharge", V.PrimaryCharge, Read);
        Field(J, "SecondaryCharge", V.SecondaryCharge, Read);
        Field(J, "Separation", V.Separation, Read);
        Field(J, "Conic", V.Conic, Read);
        Field(J, "Members", V.Members, Read);
        if (Read) V.Methods = decltype(V.Methods)(World::SeparatedMethod);
        else Field(J, "Methods", V.Methods, false);
        Field(J, "Contents", V.Contents, Read);
    }
    static void Fields(Json& J, World::FWorldObject& V, bool Read)
    {
        Field(J, "Id", V.Id, Read);
        Field(J, "Parent", V.Parent, Read);
        Field(J, "Name", V.Name, Read);
        Field(J, "Kind", V.Kind, Read);
        Field(J, "Motion", V.Motion, Read);
        Field(J, "WorldFromLocal", V.WorldFromLocal, Read);
        Field(J, "LengthUnitMeters", V.LengthUnitMeters, Read);
        Field(J, "FadeRadiusMeters", V.FadeRadiusMeters, Read);
        Field(J, "QueryRadiusMeters", V.QueryRadiusMeters, Read);
        Field(J, "BinaryWeight", V.BinaryWeight, Read);
        Field(J, "RemnantWeight", V.RemnantWeight, Read);
        Field(J, "Emission", V.Emission, Read);
        Field(J, "ExtinctionPerMeter", V.ExtinctionPerMeter, Read);
        Field(J, "Temperature", V.Temperature, Read);
        Field(J, "Density", V.Density, Read);
        Field(J, "Material", V.Material, Read);
        Field(J, "Mass", V.Mass, Read);
        Field(J, "Spin", V.Spin, Read);
        Field(J, "Charge", V.Charge, Read);
        if (!Read || J.contains("MagneticCharge")) Field(J, "MagneticCharge", V.MagneticCharge, Read);
        if (!Read || J.contains("ImaginaryCharges")) Field(J, "ImaginaryCharges", V.ImaginaryCharges, Read);
        Field(J, "Method", V.Method, Read);
        Field(J, "Content", V.Content, Read);
        Field(J, "Member", V.Member, Read);
        Field(J, "BinaryMember", V.BinaryMember, Read);
        Field(J, "Binary", V.Binary, Read);
        Field(J, "EpochSeconds", V.EpochSeconds, Read);
        Field(J, "SystemCenterMeters", V.SystemCenterMeters, Read);
        if (!Read)
        {
            Field(J, "ObservationOffsetMeters", V.ObservationOffsetMeters, false);
            Field(J, "ObservationReady", V.ObservationReady, false);
        }
        Field(J, "MotionSource", V.MotionSource, Read);
        Field(J, "CoordinateUnitMeters", V.CoordinateUnitMeters, Read);
        if (!Read || J.contains("Enabled")) Field(J, "Enabled", V.Enabled, Read);
    }
    static void Fields(Json& J, World::FWorldObjectDefinition& V, bool Read)
    {
        Field(J, "Object", V.Object, Read);
        Field(J, "Motion", V.Motion, Read);
        Field(J, "LengthUnitMeters", V.LengthUnitMeters, Read);
        if (Read && V.Motion != World::EObjectMotion::Catalog)
            V.Object.Method = World::SeparatedMethod;
    }
    static void Fields(Json& J, World::FWorldScene& V, bool Read)
    {
        if (!Read || J.contains("_TimeReference")) Field(J, "_TimeReference", V._TimeReference, Read);
        else V._TimeReference = {};
        Field(J, "_Parameters", V._Parameters, Read);
        if (!Read || J.contains("FilterBinaryOrbit")) Field(J, "FilterBinaryOrbit", V.FilterBinaryOrbit, Read);
        else V.FilterBinaryOrbit = true;
        Field(J, "_GlobalOrigin", V._GlobalOrigin, Read);
        Field(J, "_ActiveBlackHole", V._ActiveBlackHole, Read);
        if (Read) V._CompactCharges = {}; // 载入后由演示参数重新派生。
        if (!Read || J.contains("_Objects")) Field(J, "_Objects", V._Objects, Read);
        else V._Objects.reset();
        if (Read && V._ActiveBlackHole == World::NoObject)
            V.SetObjects(V.DescribeLocalObjects());
    }
    static void Fields(Json& J, World::FWorldBookmark& V, bool Read)
    {
        Field(J, "Name", V.Name, Read);
        Field(J, "Target", V.Target, Read);
        Field(J, "Companion", V.Companion, Read);
        Field(J, "ViewDistance", V.ViewDistance, Read);
        Field(J, "Fov", V.Fov, Read);
    }
    static void Fields(Json& J, World::FShowcaseSite& V, bool Read)
    {
        Field(J, "Center", V.Center, Read);
        Field(J, "ClearanceMeters", V.ClearanceMeters, Read);
    }
    static void Fields(Json& J, FApplicationSettings& V, bool Read)
    {
        Field(J, "GameArgs", V.GameArgs, Read);
        Field(J, "BlackHoleArgs", V.BlackHoleArgs, Read);
        Field(J, "Fov", V.Fov, Read);
        Field(J, "CameraSmoothing", V.CameraSmoothing, Read);
        Field(J, "AutoOrbitOnGeodesicFailure", V.AutoOrbitOnGeodesicFailure, Read);
        Field(J, "RefineDiskOnPrepass", V.RefineDiskOnPrepass, Read);
        if (!Read || J.contains("LensedStarArcs")) Field(J, "LensedStarArcs", V.LensedStarArcs, Read);
        else V.LensedStarArcs = true;
        if (!Read || J.contains("PlanetVolumetricClouds"))
            Field(J, "PlanetVolumetricClouds", V.PlanetVolumetricClouds, Read);
        else V.PlanetVolumetricClouds = true;
        if (!Read || J.contains("LensedStarArcThresholdMicroradians"))
            Field(J, "LensedStarArcThresholdMicroradians", V.LensedStarArcThresholdMicroradians, Read);
        else V.LensedStarArcThresholdMicroradians = 50.0f;
        Field(J, "CameraCharge", V.CameraCharge, Read);
        Field(J, "ElectricCharge", V.ElectricCharge, Read);
        Field(J, "MagneticCharge", V.MagneticCharge, Read);
        Field(J, "ImaginaryCharges", V.ImaginaryCharges, Read);
    }
    static void Fields(Json& J, World::FTestSceneParameters& V, bool Read)
    {
        Field(J, "OriginMeters", V.OriginMeters, Read);
        Field(J, "EpochSeconds", V.EpochSeconds, Read);
        Field(J, "HoleRadiusMeters", V.HoleRadiusMeters, Read);
        Field(J, "FadeRadiusRs", V.FadeRadiusRs, Read);
        Field(J, "InitialSeparationRs", V.InitialSeparationRs, Read);
        Field(J, "Conic", V.Conic, Read);
        Field(J, "JoiningSeparationRs", V.JoiningSeparationRs, Read);
        Field(J, "JoinBegin", V.JoinBegin, Read);
        Field(J, "JoinEnd", V.JoinEnd, Read);
        Field(J, "MergeEnd", V.MergeEnd, Read);
        Field(J, "SettleEnd", V.SettleEnd, Read);
        Field(J, "AngularRate", V.AngularRate, Read);
        Field(J, "FlybyBeta", V.FlybyBeta, Read);
        Field(J, "FlybyPosition", V.FlybyPosition, Read);
        Field(J, "FlybyMass", V.FlybyMass, Read);
        Field(J, "FlybySpin", V.FlybySpin, Read);
        Field(J, "PrimaryMass", V.PrimaryMass, Read);
        Field(J, "SecondaryMass", V.SecondaryMass, Read);
        Field(J, "PrimarySpin", V.PrimarySpin, Read);
        Field(J, "SecondarySpin", V.SecondarySpin, Read);
        Field(J, "PrimaryCharge", V.PrimaryCharge, Read);
        Field(J, "SecondaryCharge", V.SecondaryCharge, Read);
        Field(J, "CloudRadius", V.CloudRadius, Read);
        Field(J, "CloudOpticalDepth", V.CloudOpticalDepth, Read);
        Field(J, "CloudBrightness", V.CloudBrightness, Read);
        Field(J, "SurfaceRadius", V.SurfaceRadius, Read);
        Field(J, "SurfaceBeta", V.SurfaceBeta, Read);
        Field(J, "SurfaceBrightness", V.SurfaceBrightness, Read);
        Field(J, "SurfaceTemperature", V.SurfaceTemperature, Read);
        Field(J, "SurfaceDensity", V.SurfaceDensity, Read);
        Field(J, "SurfacePosition", V.SurfacePosition, Read);
        Field(J, "PairOrientation", V.PairOrientation, Read);
        Field(J, "EnableSurfaceTest", V.EnableSurfaceTest, Read);
        Field(J, "SingleOnly", V.SingleOnly, Read);
        Field(J, "SingleSurface", V.SingleSurface, Read);
        if (Read) V.SingleMethods = glm::ivec4(World::SeparatedMethod);
        else Field(J, "SingleMethods", V.SingleMethods, false);
        Field(J, "SingleContent", V.SingleContent, Read);
    }
    static void Fields(Json& J, World::FAnimationClock& V, bool Read)
    {
        Field(J, "ObservationDelay", V.ObservationDelay, Read);
        Field(J, "Start", V.Start, Read);
        Field(J, "Seed", V.Seed, Read);
        Field(J, "Epoch", V.Epoch, Read);
        Field(J, "PreviousSeconds", V.PreviousSeconds, Read);
        Field(J, "LastFrame", V.LastFrame, Read);
        Field(J, "Generation", V.Generation, Read);
    }

    static void Fields(Json& J, World::FCatalogStar& V, bool Read)
    {
        Field(J, "Id", V.Id, Read);
        Field(J, "Position", V.Position, Read);
        Field(J, "MassKg", V.MassKg, Read);
        Field(J, "RadiusMeters", V.RadiusMeters, Read);
        Field(J, "AgeYears", V.AgeYears, Read);
        Field(J, "Temperature", V.Temperature, Read);
        Field(J, "Spin", V.Spin, Read);
        Field(J, "SpinAxis", V.SpinAxis, Read);
        if (!Read || J.contains("Oblateness")) Field(J, "Oblateness", V.Oblateness, Read);
        Field(J, "FeH", V.FeH, Read);
        Field(J, "EvolutionPhase", V.EvolutionPhase, Read);
        Field(J, "Appearance", V.Appearance, Read);
        if (!Read || J.contains("KerrSpin")) Field(J, "KerrSpin", V.KerrSpin, Read);
        else if (V.Appearance == World::EStellarAppearance::NeutronStar)
        {
            V.KerrSpin = World::DenseKerrSpinFromPeriod(V);
            V.Spin = World::DenseRotationPeriod(V);
        }
        Field(J, "Radiance", V.Radiance, Read);
        Field(J, "VisualIntensity", V.VisualIntensity, Read);
        Field(J, "System", V.System, Read);
        Field(J, "ParentId", V.ParentId, Read);
        Field(J, "Motion", V.Motion, Read);
        Field(J, "OrbitBound", V.OrbitBound, Read);
        Field(J, "PlanetaryBound", V.PlanetaryBound, Read);
    }
    static void Fields(Json& J, World::FObservationContext& V, bool Read)
    {
        Field(J, "Mode", V.Mode, Read);
        Field(J, "Time", V.Time, Read);
        Field(J, "Receiver", V.Receiver, Read);
        Field(J, "ReceptionPosition", V.ReceptionPosition, Read);
        if (Read) V.ReceptionReady = V.Mode == World::EObservationMode::Universal;
        if (Read && V.Mode != World::EObservationMode::Universal && V.Mode != World::EObservationMode::Receiver)
            throw std::runtime_error("Invalid observation mode");
        if (Read && V.Mode == World::EObservationMode::Receiver && !V.Receiver)
            throw std::runtime_error("Receiver observation has no receiver identity");
    }
    static void Fields(Json& J, World::FKeplerOrbit& V, bool Read)
    {
        Field(J, "SemiMajorAxis", V.SemiMajorAxis, Read);
        Field(J, "Normal", V.Normal, Read);
        Field(J, "Eccentricity", V.Eccentricity, Read);
        Field(J, "Epoch", V.Epoch, Read);
        Field(J, "MeanAtEpoch", V.MeanAtEpoch, Read);
        Field(J, "PeriodSeconds", V.PeriodSeconds, Read);
        Field(J, "SemiMinorAxis", V.SemiMinorAxis, Read);
    }
    static void Fields(Json& J, World::FCatalogMotion& V, bool Read)
    {
        Field(J, "Orbit", V.Orbit, Read);
        Field(J, "Parent", V.Parent, Read);
        Field(J, "Scale", V.Scale, Read);
        Field(J, "Bound", V.Bound, Read);
    }
    static void Fields(Json& J, World::FCatalogOrbit& V, bool Read)
    {
        Field(J, "Elements", V.Elements, Read);
        Field(J, "Center", V.Center, Read);
        if (!Read || J.contains("Kind")) Field(J, "Kind", V.Kind, Read);
        if (!Read || J.contains("Joint")) Field(J, "Joint", V.Joint, Read);
    }
    static void Fields(Json& J, World::FCatalogJointOrbit& V, bool Read)
    {
        Field(J, "Mass", V.Mass, Read);
        Field(J, "Spin", V.Spin, Read);
        Field(J, "Charge", V.Charge, Read);
        Field(J, "Separation", V.Separation, Read);
        Field(J, "LengthUnitMeters", V.LengthUnitMeters, Read);
        Field(J, "Epoch", V.Epoch, Read);
        Field(J, "Orientation", V.Orientation, Read);
        Field(J, "Conic", V.Conic, Read);
        if (Read) V.Methods = decltype(V.Methods)(World::SeparatedMethod);
        else Field(J, "Methods", V.Methods, false);
        Field(J, "Contents", V.Contents, Read);
    }
    static void Fields(Json& J, World::FStarSurfaceGpu& V, bool Read)
    {
        Field(J, "Thermal", V.Thermal, Read);
        Field(J, "Grain", V.Grain, Read);
        Field(J, "Spots", V.Spots, Read);
        Field(J, "Activity", V.Activity, Read);
        Field(J, "Limb1", V.Limb1, Read);
        Field(J, "Limb2", V.Limb2, Read);
        Field(J, "Orientation", V.Orientation, Read);
        Field(J, "Normalization", V.Normalization, Read);
        Field(J, "QuietMean", V.QuietMean, Read);
        Field(J, "Epoch", V.Epoch, Read);
        Field(J, "Rotation", V.Rotation, Read);
        Field(J, "Granulation", V.Granulation, Read);
        Field(J, "Groups", V.Groups, Read);
        Field(J, "Omega", V.Omega, Read);
        Field(J, "Shear", V.Shear, Read);
        Field(J, "GranRate", V.GranRate, Read);
        Field(J, "GroupRate", V.GroupRate, Read);
        Field(J, "SpotLongitude", V.SpotLongitude, Read);
    }
    static void Fields(Json& J, World::TWorldSingleMaterial<float>& V, bool Read)
    {
        Field(J, "InnerRadius", V.InnerRadius, Read);
        Field(J, "OuterRadius", V.OuterRadius, Read);
        Field(J, "Thickness", V.Thickness, Read);
        Field(J, "Flare", V.Flare, Read);
        Field(J, "AccretionRate", V.AccretionRate, Read);
        Field(J, "DiskBrightness", V.DiskBrightness, Read);
        Field(J, "DiskOpacity", V.DiskOpacity, Read);
        Field(J, "DiskSaturation", V.DiskSaturation, Read);
        Field(J, "JetBrightness", V.JetBrightness, Read);
        Field(J, "JetSaturation", V.JetSaturation, Read);
        Field(J, "MaterialCharge", V.MaterialCharge, Read);
        Field(J, "PhotonRingBoost", V.PhotonRingBoost, Read);
        Field(J, "Reddening", V.Reddening, Read);
        Field(J, "RedshiftColor", V.RedshiftColor, Read);
        Field(J, "RedshiftIntensity", V.RedshiftIntensity, Read);
        Field(J, "Enabled", V.Enabled, Read);
    }
    static void Fields(Json& J, FBlackHoleRenderer::FDisplaySettings& V, bool Read)
    {
        Field(J, "ExposureEV", V.ExposureEV, Read);
        Field(J, "BloomStrength", V.BloomStrength, Read);
        Field(J, "ToneMapping", V.ToneMapping, Read);
    }
    static void Fields(Json& J, FLensOptics::FSettings& V, bool Read)
    {
        Field(J, "Diffraction", V.Diffraction, Read);
        Field(J, "Ghosts", V.Ghosts, Read);
        Field(J, "Enabled", V.Enabled, Read);
        Field(J, "ApertureDiameterMeters", V.ApertureDiameterMeters, Read);
        Field(J, "WavelengthNanometers", V.WavelengthNanometers, Read);
    }
    static void Fields(Json& J, FLensOptics::FCameraSettings& V, bool Read)
    {
        Field(J, "ExposureEV", V.ExposureEV, Read);
        Field(J, "SensorBloom", V.SensorBloom, Read);
        Field(J, "ArtisticBloom", V.ArtisticBloom, Read);
        Field(J, "LocalContrast", V.LocalContrast, Read);
        Field(J, "SensorEnabled", V.SensorEnabled, Read);
        Field(J, "HdrMode", V.HdrMode, Read);
        Field(J, "Glow", V.Glow, Read);
        Field(J, "MeteringMode", V.MeteringMode, Read);
        Field(J, "ExposureCompensation", V.ExposureCompensation, Read);
        Field(J, "AdaptBright", V.AdaptBright, Read);
        Field(J, "AdaptDark", V.AdaptDark, Read);
        Field(J, "MeterCenterX", V.MeterCenterX, Read);
        Field(J, "MeterCenterY", V.MeterCenterY, Read);
        Field(J, "MeterRadius", V.MeterRadius, Read);
        Field(J, "DeltaSeconds", V.DeltaSeconds, Read);
        Field(J, "SensorMode", V.SensorMode, Read);
        Field(J, "MaxShadowBoost", V.MaxShadowBoost, Read);
        Field(J, "LocalRange", V.LocalRange, Read);
        Field(J, "LocalAdaptSeconds", V.LocalAdaptSeconds, Read);
        Field(J, "PupilTransmission", V.PupilTransmission, Read);
        Field(J, "ScatterDisplayLimit", V.ScatterDisplayLimit, Read);
        Field(J, "DirectTransmission", V.DirectTransmission, Read);
        Field(J, "HdrBeforeLens", V.HdrBeforeLens, Read);
    }
    static void Fields(Json& J, FLuminanceCurve::FPoint& V, bool Read)
    {
        Field(J, "X", V.X, Read);
        Field(J, "Y", V.Y, Read);
    }
    static void Fields(Json& J, FLuminanceCurve& V, bool Read)
    {
        Field(J, "Points", V.Points, Read);
        Field(J, "Count", V.Count, Read);
        Field(J, "Selected", V.Selected, Read);
        Field(J, "Minimum", V.Minimum, Read);
        Field(J, "Maximum", V.Maximum, Read);
    }
    static void Fields(Json& J, World::FGuideSettings& V, bool Read)
    {
        Field(J, "Orbits", V.Orbits, Read);
        Field(J, "Occluded", V.Occluded, Read);
        Field(J, "Width", V.Width, Read);
        Field(J, "Opacity", V.Opacity, Read);
        Field(J, "EnabledCategories", V.EnabledCategories, Read);
    }
    static void Fields(Json& J, World::FStellarCatalog::FVisibility& V, bool Read)
    {
        Field(J, "Enabled", V.Enabled, Read);
        Field(J, "PixelBrightness", V.PixelBrightness, Read);
        Field(J, "Hysteresis", V.Hysteresis, Read);
        Field(J, "LensQueries", V.LensQueries, Read);
        Field(J, "DomainRadius", V.DomainRadius, Read);
        Field(J, "FrustumPlanes", V.FrustumPlanes, Read);
        Field(J, "PixelSolidAngle", V.PixelSolidAngle, Read);
        Field(J, "BlackHolesEmit", V.BlackHolesEmit, Read);
        Field(J, "DiskIntensityPerRadiusSquared", V.DiskIntensityPerRadiusSquared, Read);
        Field(J, "Conservative", V.Conservative, Read);
        Field(J, "Selected", V.Selected, Read);
    }
    static void Fields(Json& J, System::Spatial::FCamera& V, bool Read)
    {
        Field(J, "_Orientation", V._Orientation, Read);
        Field(J, "_OrbitCameraToWorld", V._OrbitCameraToWorld, Read);
        Field(J, "_Position", V._Position, Read);
        Field(J, "_Front", V._Front, Read);
        Field(J, "_Up", V._Up, Read);
        Field(J, "_Right", V._Right, Read);
        Field(J, "_WorldUp", V._WorldUp, Read);
        Field(J, "_InputTranslationVector", V._InputTranslationVector, Read);
        Field(J, "_InputRollValue", V._InputRollValue, Read);
        Field(J, "_InputOrbitAxis", V._InputOrbitAxis, Read);
        Field(J, "_ObjectiveSwayYaw", V._ObjectiveSwayYaw, Read);
        Field(J, "_ObjectiveSwayPitch", V._ObjectiveSwayPitch, Read);
        Field(J, "_CurrentSwayYaw", V._CurrentSwayYaw, Read);
        Field(J, "_CurrentSwayPitch", V._CurrentSwayPitch, Read);
        Field(J, "_AxisDir", V._AxisDir, Read);
        Field(J, "_ObjectivetAxisDir", V._ObjectivetAxisDir, Read);
        Field(J, "_OrbitalCenter", V._OrbitalCenter, Read);
        Field(J, "_ObjectivetOrbitalCenter", V._ObjectivetOrbitalCenter, Read);
        Field(J, "_Theta", V._Theta, Read);
        Field(J, "_Phi", V._Phi, Read);
        Field(J, "_DistanceToOrbitalCenter", V._DistanceToOrbitalCenter, Read);
        Field(J, "_ObjectivetTargetDistanceToOrbitalCenter", V._ObjectivetTargetDistanceToOrbitalCenter, Read);
        if (!Read || J.contains("_OrbitSurfaceRadius")) Field(J, "_OrbitSurfaceRadius", V._OrbitSurfaceRadius, Read);
        if (!Read || J.contains("_OrbitSurfacePolarRatio")) Field(J, "_OrbitSurfacePolarRatio", V._OrbitSurfacePolarRatio, Read);
        if (!Read || J.contains("_OrbitSurfaceClearance")) Field(J, "_OrbitSurfaceClearance", V._OrbitSurfaceClearance, Read);
        if (!Read || J.contains("_OrbitSurfaceAxis")) Field(J, "_OrbitSurfaceAxis", V._OrbitSurfaceAxis, Read);
        Field(J, "_RotationSmoothCoefficient", V._RotationSmoothCoefficient, Read);
        Field(J, "_OrbitDistanceRotationSmoothCoefficient", V._OrbitDistanceRotationSmoothCoefficient, Read);
        Field(J, "_OrbitCenterChangeSmoothCoefficient", V._OrbitCenterChangeSmoothCoefficient, Read);
        Field(J, "_OrbitAxisChangeSmoothCoefficient", V._OrbitAxisChangeSmoothCoefficient, Read);
        Field(J, "_RollSmoothCoefficient", V._RollSmoothCoefficient, Read);
        Field(J, "_Sensitivity", V._Sensitivity, Read);
        Field(J, "_Speed", V._Speed, Read);
        Field(J, "_Zoom", V._Zoom, Read);
        Field(J, "_ObjectivetOffsetX", V._ObjectivetOffsetX, Read);
        Field(J, "_ObjectivetOffsetY", V._ObjectivetOffsetY, Read);
        Field(J, "_ObjectiveRoll", V._ObjectiveRoll, Read);
        Field(J, "_OffsetX", V._OffsetX, Read);
        Field(J, "_OffsetY", V._OffsetY, Read);
        Field(J, "_TimeSinceModeChange", V._TimeSinceModeChange, Read);
        Field(J, "_bIsOrbiting", V._bIsOrbiting, Read);
        if (Read)
        {
            V._OrbitSurfaceHeight = {};
            if (!J.contains("_OrbitSurfaceRadius")) V._OrbitSurfaceRadius = 0.0;
            if (V._bIsOrbiting && V._OrbitSurfaceRadius > 0.0)
            {
                // 地形采样器由恢复后的目录重建。以保存的位置恢复中心距，同时保留滚轮尚未走完的距离。
                double Current = glm::distance(V._Position, V._OrbitalCenter);
                double Remaining = std::exp(V._ObjectivetTargetDistanceToOrbitalCenter)
                    - std::exp(V._DistanceToOrbitalCenter);
                V._OrbitSurfaceRadius = 0.0;
                V._DistanceToOrbitalCenter = Current;
                V._ObjectivetTargetDistanceToOrbitalCenter = Current + Remaining;
            }
        }
    }
    static void Fields(Json& J, FGeodesicCamera& V, bool Read)
    {
        Field(J, "State", V.State, Read);
        Field(J, "IsOutgoing", V.IsOutgoing, Read);
        Field(J, "UniverseSign", V.UniverseSign, Read);
        Field(J, "ProperAcceleration", V.ProperAcceleration, Read);
        Field(J, "CameraCharge", V.CameraCharge, Read);
        Field(J, "ProperTime", V.ProperTime, Read);
        Field(J, "ElectricCharge", V.ElectricCharge, Read);
        Field(J, "MagneticCharge", V.MagneticCharge, Read);
        Field(J, "ImaginaryCharges", V.ImaginaryCharges, Read);
        Field(J, "MassSign", V.MassSign, Read);
        Field(J, "CausalSign", V.CausalSign, Read);
        Field(J, "IntegrationFailed", V.IntegrationFailed, Read);
        Field(J, "UnadvancedTime", V.UnadvancedTime, Read);
        Field(J, "UniverseOffset", V.UniverseOffset, Read);
        Field(J, "SpacelikeMode", V.SpacelikeMode, Read);
        Field(J, "SpacelikeChart", V.SpacelikeChart, Read);
        Field(J, "ViewLimit", V.ViewLimit, Read);
        Field(J, "CompactView", V.CompactView, Read);
        Field(J, "LorentzView", V.LorentzView, Read);
        Field(J, "ViewCorrection", V.ViewCorrection, Read);
        Field(J, "ViewOrientation", V.ViewOrientation, Read);
        Field(J, "BridgeActive", V.BridgeActive, Read);
        Field(J, "BridgeElapsed", V.BridgeElapsed, Read);
        Field(J, "BridgeBand", V.BridgeBand, Read);
        Field(J, "GlobalTimeOrientation", V.GlobalTimeOrientation, Read);
        Field(J, "BridgeEndBasis", V.BridgeEndBasis, Read);
    }
    static void Fields(Json& J, FGameArgs& V, bool Read)
    {
#define GAME_ARG(Type, Name) Field(J, #Name, V.Name, Read);
#include "GameArgsFields.inc"
#undef GAME_ARG
    }
    static void Fields(Json& J, FBlackHoleArgs& V, bool Read)
    {
#define BLACK_HOLE_ARG(Type, Name) Field(J, #Name, V.Name, Read);
#include "BlackHoleArgsFields.inc"
#undef BLACK_HOLE_ARG
    }
    static void Fields(Json& J, World::TWorldBinaryData<float>& V, bool Read)
    {
        Field(J, "ConicParameters", V.ConicParameters, Read);
        if (!Read || J.contains("ConicRange")) Field(J, "ConicRange", V.ConicRange, Read);
        Field(J, "PrimarySpin", V.PrimarySpin, Read);
        Field(J, "SecondarySpin", V.SecondarySpin, Read);
        Field(J, "PrimaryMass", V.PrimaryMass, Read);
        Field(J, "SecondaryMass", V.SecondaryMass, Read);
        Field(J, "InitialSeparation", V.InitialSeparation, Read);
        Field(J, "PrimaryCharge", V.PrimaryCharge, Read);
        Field(J, "SecondaryCharge", V.SecondaryCharge, Read);
        Field(J, "RemnantMass", V.RemnantMass, Read);
        if (!Read || J.contains("WorldlineTimeOffset")) Field(J, "WorldlineTimeOffset", V.WorldlineTimeOffset, Read);
        else V.WorldlineTimeOffset = glm::vec2(0.0f);
        if (!Read || J.contains("WorldlineTimeScale")) Field(J, "WorldlineTimeScale", V.WorldlineTimeScale, Read);
        if (!Read || J.contains("MotionTimeOffset")) Field(J, "MotionTimeOffset", V.MotionTimeOffset, Read);
        if (!Read || J.contains("ClockPrepared")) Field(J, "ClockPrepared", V.ClockPrepared, Read);
        if (!Read || J.contains("CatalogJoint")) Field(J, "CatalogJoint", V.CatalogJoint, Read);
        if (!Read || J.contains("OrbitalCoefficients")) Field(J, "OrbitalCoefficients", V.OrbitalCoefficients, Read);
        if (!Read || J.contains("MotionBegin")) Field(J, "MotionBegin", V.MotionBegin, Read);
        if (!Read || J.contains("MotionEnd")) Field(J, "MotionEnd", V.MotionEnd, Read);
        if (!Read || J.contains("MergerTime")) Field(J, "MergerTime", V.MergerTime, Read);
        if (!Read || J.contains("MinimumLag")) Field(J, "MinimumLag", V.MinimumLag, Read);
        if (!Read || J.contains("OrbitFilter")) Field(J, "OrbitFilter", V.OrbitFilter, Read);
        else V.OrbitFilter = 0.0f;
        if (!Read || J.contains("MergerCenter")) Field(J, "MergerCenter", V.MergerCenter, Read);
        if (!Read || J.contains("KickVelocity")) Field(J, "KickVelocity", V.KickVelocity, Read);
        if (!Read || J.contains("FinalSpin")) Field(J, "FinalSpin", V.FinalSpin, Read);
        if (!Read || J.contains("TotalMass")) Field(J, "TotalMass", V.TotalMass, Read);
        if (!Read || J.contains("SymmetricMassRatio")) Field(J, "SymmetricMassRatio", V.SymmetricMassRatio, Read);
        if (!Read || J.contains("MassDifference")) Field(J, "MassDifference", V.MassDifference, Read);
        if (!Read || J.contains("EffectiveSpin")) Field(J, "EffectiveSpin", V.EffectiveSpin, Read);
        if (!Read || J.contains("EffectiveGravity")) Field(J, "EffectiveGravity", V.EffectiveGravity, Read);
        if (!Read || J.contains("IscoRadius")) Field(J, "IscoRadius", V.IscoRadius, Read);
        if (!Read || J.contains("PrecessionRate")) Field(J, "PrecessionRate", V.PrecessionRate, Read);
        if (!Read || J.contains("InitialTimeRoot")) Field(J, "InitialTimeRoot", V.InitialTimeRoot, Read);
        if (Read && (!J.contains("MergerCenter") || J.contains("LogTimeScale")))
            V.ClockPrepared = 0.0f;
    }
    static void Fields(Json& J, World::TWorldDomain<float>& V, bool Read)
    {
        Field(J, "Center", V.Center, Read);
        Field(J, "CenterLow", V.CenterLow, Read);
        Field(J, "Velocity", V.Velocity, Read);
        Field(J, "Spin", V.Spin, Read);
        Field(J, "Orientation", V.Orientation, Read);
        Field(J, "Mass", V.Mass, Read);
        if (!Read || J.contains("ChargeSquared")) Field(J, "ChargeSquared", V.ChargeSquared, Read);
        else
        {
            float Charge = J.at("Charge").get<float>();
            V.ChargeSquared = Charge * Charge;
        }
        Field(J, "Motion", V.Motion, Read);
        Field(J, "Member", V.Member, Read);
        Field(J, "OrbitMajor", V.OrbitMajor, Read);
        Field(J, "OrbitMinor", V.OrbitMinor, Read);
        Field(J, "OrbitPhase", V.OrbitPhase, Read);
        Field(J, "Material", V.Material, Read);
        Field(J, "AnimationClock", V.AnimationClock, Read);
        Field(J, "Method", V.Method, Read);
        Field(J, "Content", V.Content, Read);
        Field(J, "Active", V.Active, Read);
        if (!Read || J.contains("Reserved")) Field(J, "Reserved", V.Reserved, Read);
        Field(J, "Binary", V.Binary, Read);
    }
    static void Fields(Json& J, World::FWorldSceneGpu& V, bool Read)
    {
        Field(J, "CameraFrame", V.CameraFrame, Read);
        Field(J, "CameraEvent", V.CameraEvent, Read);
        Field(J, "FrameTime", V.FrameTime, Read);
        Field(J, "CatalogTimeScale", V.CatalogTimeScale, Read);
        Field(J, "Quality", V.Quality, Read);
        Field(J, "FovRadians", V.FovRadians, Read);
        Field(J, "Resolution", V.Resolution, Read);
        Field(J, "CausalSign", V.CausalSign, Read);
        Field(J, "CameraDomain", V.CameraDomain, Read);
        Field(J, "MaxSteps", V.MaxSteps, Read);
        Field(J, "Debug", V.Debug, Read);
        Field(J, "FadeRadiusRs", V.FadeRadiusRs, Read);
        Field(J, "CameraEnergyScale", V.CameraEnergyScale, Read);
        Field(J, "LensedStarArcs", V.LensedStarArcs, Read);
        Field(J, "BinaryOrbitFilter", V.BinaryOrbitFilter, Read);
        Field(J, "VolumeJitterTime", V.VolumeJitterTime, Read);
        Field(J, "BackgroundBrightness", V.BackgroundBrightness, Read);
        Field(J, "CameraRayBasis", V.CameraRayBasis, Read);
        Field(J, "CameraRayRotation", V.CameraRayRotation, Read);
        Field(J, "CameraRayBoost", V.CameraRayBoost, Read);
        Field(J, "MaterialSecondsHigh", V.MaterialSecondsHigh, Read);
        Field(J, "MaterialSecondsLow", V.MaterialSecondsLow, Read);
        if (!Read || J.contains("LensedStarArcThreshold"))
            Field(J, "LensedStarArcThreshold", V.LensedStarArcThreshold, Read);
        else V.LensedStarArcThreshold = 50e-6f;
        if (!Read || J.contains("PlanetVolumetricClouds"))
            Field(J, "PlanetVolumetricClouds", V.PlanetVolumetricClouds, Read);
        else V.PlanetVolumetricClouds = 1;
        Field(J, "CatalogSources", V.CatalogSources, Read);
        Field(J, "Domains", V.Domains, Read);
        if (!Read || J.contains("CameraTopology"))
        {
            Field(J, "CameraTopology", V.CameraTopology, Read);
            Field(J, "CameraSinglePosition", V.CameraSinglePosition, Read);
            Field(J, "BackgroundShiftMax", V.BackgroundShiftMax, Read);
            Field(J, "CameraKerr", V.CameraKerr, Read);
        }
        if (!Read || J.contains("CameraPenrose"))
            Field(J, "CameraPenrose", V.CameraPenrose, Read);
        else V.CameraPenrose = glm::mat3x4(0.0f);
    }
    static void Fields(Json& J, World::FWorldSurfaceGpu& V, bool Read)
    {
        Field(J, "Position", V.Position, Read);
        Field(J, "Velocity", V.Velocity, Read);
        Field(J, "Emission", V.Emission, Read);
        Field(J, "ScreenBounds", V.ScreenBounds, Read);
        Field(J, "Radius", V.Radius, Read);
        Field(J, "Id", V.Id, Read);
        Field(J, "Temperature", V.Temperature, Read);
        Field(J, "Density", V.Density, Read);
        Field(J, "MaterialTime", V.MaterialTime, Read);
        Field(J, "MaterialTimeRate", V.MaterialTimeRate, Read);
        Field(J, "Material", V.Material, Read);
        Field(J, "Extinction", V.Extinction, Read);
        if (!Read || J.contains("PositionLow")) Field(J, "PositionLow", V.PositionLow, Read);
        if (!Read || J.contains("SurfaceIndex")) Field(J, "SurfaceIndex", V.SurfaceIndex, Read);
        if (!Read || J.contains("ShapeAxis")) Field(J, "ShapeAxis", V.ShapeAxis, Read);
        if (!Read || J.contains("RotationPeriod")) Field(J, "RotationPeriod", V.RotationPeriod, Read);
    }
    static void Fields(Json& J, World::FWorldSurfacesGpu& V, bool Read)
    {
        Field(J, "Count", V.Count, Read);
        Field(J, "Objects", V.Objects, Read);
    }

    // Best-first BVH query: only nearby leaves need orbit evaluation.
    static std::vector<std::uint32_t> Nearby(World::FStellarCatalog& C, const World::FPosition& Camera)
    {
        using Entry = std::pair<double, std::uint32_t>;
        std::priority_queue<Entry, std::vector<Entry>, std::greater<Entry>> Pending;
        std::priority_queue<Entry> Nearest;
        auto Enqueue = [&](std::uint32_t Index) {
            const auto& Bounds = C._Bounds[Index];
            auto Offset = Camera.RelativeTo(Bounds.Origin);
            auto Separation = glm::max(glm::max(Bounds.Minimum - Offset, Offset - Bounds.Maximum), glm::dvec3(0.0));
            Pending.emplace(glm::length(Separation), Index);
        };
        for (std::uint32_t Root = 0; Root < C._Topology.size(); Root = C._Topology[Root].End)
            Enqueue(Root);
        while (!Pending.empty())
        {
            auto [Bound, Index] = Pending.top();
            Pending.pop();
            if (Nearest.size() == 64 && Bound > Nearest.top().first) break;
            const auto& Node = C._Topology[Index];
            if (Node.Star < 0)
            {
                Enqueue(Index + 1);
                Enqueue(C._Topology[Index + 1].End);
            }
            else
            {
                auto Id = C._Stars[Node.Star].Id;
                auto State = C.Observed(Id, Camera);
                Nearest.emplace(glm::length(State.Position.RelativeTo(Camera)), Id);
                if (Nearest.size() > 64) Nearest.pop();
            }
        }
        std::vector<std::uint32_t> Result;
        while (!Nearest.empty())
        {
            Result.push_back(Nearest.top().second);
            Nearest.pop();
        }
        std::reverse(Result.begin(), Result.end());
        return Result;
    }

    static void Fields(Json& J, World::FPlanetClimatePhysical& V, bool Read)
    {
        Field(J, "HeatTransport", V.HeatTransport, Read);
        Field(J, "ObliquityCosine", V.ObliquityCosine, Read);
        Field(J, "DragTime", V.DragTime, Read);
        Field(J, "LapseRate", V.LapseRate, Read);
        Field(J, "InternalFlux", V.InternalFlux, Read);
        Field(J, "SurfaceEmissivity", V.SurfaceEmissivity, Read);
        Field(J, "FrostMassColumn", V.FrostMassColumn, Read);
        Field(J, "SnowGrainRadius", V.SnowGrainRadius, Read);
        Field(J, "IceGrainRadius", V.IceGrainRadius, Read);
        Field(J, "SnowAsymmetry", V.SnowAsymmetry, Read);
        Field(J, "SolidDensity", V.SolidDensity, Read);
        Field(J, "FrozenAbsorption", V.FrozenAbsorption, Read);
        Field(J, "SurfaceCondensate", V.SurfaceCondensate, Read);
        Field(J, "Provenance", V.Provenance, Read);
    }

    static void Fields(Json& J, World::FPlanetGeologyPhysical& V, bool Read)
    {
        Field(J, "ContinentalFraction", V.ContinentalFraction, Read);
        Field(J, "ContinentalThickness", V.ContinentalThickness, Read);
        Field(J, "OceanicThickness", V.OceanicThickness, Read);
        Field(J, "ContinentalTransitionWidth", V.ContinentalTransitionWidth, Read);
        Field(J, "ContinentalDensity", V.ContinentalDensity, Read);
        Field(J, "OceanicDensity", V.OceanicDensity, Read);
        Field(J, "MantleDensity", V.MantleDensity, Read);
        Field(J, "WaterLoadRelaxation", V.WaterLoadRelaxation, Read);
        Field(J, "Provenance", V.Provenance, Read);
    }

    static void Fields(Json& J, World::FPlanetAuroraPhysical& V, bool Read)
    {
        Field(J, "DipoleAxis", V.DipoleAxis, Read);
        Field(J, "WindCoupling", V.WindCoupling, Read);
        Field(J, "ElectronEnergyKeV", V.ElectronEnergyKeV, Read);
        Field(J, "OvalWidth", V.OvalWidth, Read);
        Field(J, "OxygenResponse", V.OxygenResponse, Read);
        Field(J, "NitrogenResponse", V.NitrogenResponse, Read);
        Field(J, "ExternalPressure", V.ExternalPressure, Read);
        Field(J, "ExternalEnergyFlux", V.ExternalEnergyFlux, Read);
        Field(J, "DriftPeriod", V.DriftPeriod, Read);
        Field(J, "Enabled", V.Enabled, Read);
        Field(J, "Provenance", V.Provenance, Read);
    }

    static void Fields(Json& J, World::FPlanetAirglowPhysical& V, bool Read)
    {
        Field(J, "OxygenResponse", V.OxygenResponse, Read);
        Field(J, "SodiumResponse", V.SodiumResponse, Read);
        Field(J, "Activity", V.Activity, Read);
        Field(J, "ZenithRayleigh", V.ZenithRayleigh, Read);
        Field(J, "PeakPressurePa", V.PeakPressurePa, Read);
        Field(J, "LogPressureHalfWidth", V.LogPressureHalfWidth, Read);
        Field(J, "PeakAltitudeMeters", V.PeakAltitudeMeters, Read);
    }

    static void Fields(Json& J, World::FPlanetWeatherPhysical& V, bool Read)
    {
        Field(J, "CondensableMoleFraction", V.CondensableMoleFraction, Read);
        if (!Read || J.contains("HydrogenSulfideMoleFraction"))
            Field(J, "HydrogenSulfideMoleFraction", V.HydrogenSulfideMoleFraction, Read);
        Field(J, "RelativeHumidity", V.RelativeHumidity, Read);
        Field(J, "DropletRadius", V.DropletRadius, Read);
        Field(J, "DropletVariance", V.DropletVariance, Read);
        Field(J, "RetainedCondensate", V.RetainedCondensate, Read);
        Field(J, "LayerLogPressureExtent", V.LayerLogPressureExtent, Read);
        if (!Read || J.contains("NumberDensityTransitionMeters"))
            Field(J, "NumberDensityTransitionMeters", V.NumberDensityTransitionMeters, Read);
        Field(J, "Enabled", V.Enabled, Read);
        Field(J, "Provenance", V.Provenance, Read);
    }

    static void Fields(Json& J, World::FPlanetRingPhysical& V, bool Read)
    {
        Field(J, "MassKg", V.MassKg, Read);
        Field(J, "InnerRadius", V.InnerRadius, Read);
        Field(J, "OuterRadius", V.OuterRadius, Read);
        Field(J, "HalfThickness", V.HalfThickness, Read);
        Field(J, "ParticleRadius", V.ParticleRadius, Read);
        Field(J, "ParticleDensity", V.ParticleDensity, Read);
        Field(J, "SingleScatteringAlbedo", V.SingleScatteringAlbedo, Read);
        Field(J, "Provenance", V.Provenance, Read);
    }

    static void Fields(Json& J, World::FPlanetPhysical& V, bool Read)
    {
        Field(J, "AtmosphereMass", V.AtmosphereMass, Read);
        Field(J, "CoreMass", V.CoreMass, Read);
        Field(J, "OceanMass", V.OceanMass, Read);
        Field(J, "CrustMineralMass", V.CrustMineralMass, Read);
        if (!Read || J.contains("OrganismBiomassKg")) Field(J, "OrganismBiomassKg", V.OrganismBiomassKg, Read);
        Field(J, "BondAlbedo", V.BondAlbedo, Read);
        Field(J, "EffectiveEmissivity", V.EffectiveEmissivity, Read);
        Field(J, "ReferenceIrradiance", V.ReferenceIrradiance, Read);
        if (!Read || J.contains("AtmosphereReferencePressure"))
            Field(J, "AtmosphereReferencePressure", V.AtmosphereReferencePressure, Read);
        Field(J, "Oblateness", V.Oblateness, Read);
        Field(J, "MagneticField", V.MagneticField, Read);
        Field(J, "EscapeVelocity", V.EscapeVelocity, Read);
        Field(J, "Migrated", V.Migrated, Read);
        Field(J, "Provenance", V.Provenance, Read);
        if (!Read || J.contains("Rings")) Field(J, "Rings", V.Rings, Read);
        if (!Read || J.contains("Weather")) Field(J, "Weather", V.Weather, Read);
        if (!Read || J.contains("Aurora")) Field(J, "Aurora", V.Aurora, Read);
        if (!Read || J.contains("Airglow")) Field(J, "Airglow", V.Airglow, Read);
        if (!Read || J.contains("Geology")) Field(J, "Geology", V.Geology, Read);
        if (!Read || J.contains("Climate")) Field(J, "Climate", V.Climate, Read);
        if (!Read || J.contains("WindSpeed19m")) Field(J, "WindSpeed19m", V.WindSpeed19m, Read);
        if (!Read || J.contains("ReliefStress")) Field(J, "ReliefStress", V.ReliefStress, Read);
        if (!Read || J.contains("SurfaceModel")) Field(J, "SurfaceModel", V.SurfaceModel, Read);
    }

    #include "CatalogSystemSnapshot.inl"

    static Json Catalog(FApplication& App)
    {
        if (!App._World.Catalog) return nullptr;
        auto& C = *App._World.Catalog;
        const auto Camera = C._Frame.Camera;
        Json J;
        J["Generation"] = "StellarSystems-20261020/PlanetSystems-20261227";
        J["SourcePath"] = C._SourcePath.generic_string();
        J["PersistentData"] = World::PersistentJson::Encode(C.PersistentData());
        J["TotalObjects"] = C._Stars.size();
        J["AnimationFrame"] = C._AnimationFrame;
        J["AnimationClocks"] = Json::array();
        for (const auto& [Id, Clock] : C._AnimationClocks)
            J["AnimationClocks"].push_back({{"Id", Id}, {"Clock", Encode(Clock)}});
        J["SystemCount"] = C._Systems.size();
        J["BaseSystemCount"] = C._Systems.size() - C._AddedSystemIds.size();
        J["ExplicitSystems"] = ExplicitSystems(C);
        J["JointSystems"] = Json::array();
        for (const auto& System : C._Systems)
            if (const auto* Orbit = C.JointOrbit(System.Id))
            {
                auto Material = C._Frame.Materials->JointEntries[C.JointSlot(System.Id)];
                J["JointSystems"].push_back({{"Id", System.Id}, {"Center", Encode(System.Center)},
                    {"Members", Encode(std::array{*C.Find(System.Members[0]), *C.Find(System.Members[1])})},
                    {"Orbit", Encode(*Orbit)}, {"Material", Encode(*C.Material(System.Id))},
                    {"MaterialOverride", bool(C._MaterialOverrides[Material])}});
            }
        J["CameraGlobalMetersFixed32"] = Encode(Camera);
        J["Visibility"] = Encode(C.Visibility);
        J["DefaultMaterial"] = Encode(C._DefaultMaterial);
        J["BlackbodyExponent"] = C._BlackbodyExponent;
        J["GeneratedSystems"] = Json::array();
        std::unordered_set<std::uint32_t> AddedSystems(C._AddedSystemIds.begin(), C._AddedSystemIds.end());
        for (const auto& System : C._Systems)
            if (System.PlanetsGenerated && !AddedSystems.contains(System.Id))
                J["GeneratedSystems"].push_back(System.Members[0]);

        auto Nearest = Nearby(C, Camera);
        J["Nearest64"] = Nearest;
        std::set<std::uint32_t> Wanted(Nearest.begin(), Nearest.end());
        std::set<std::uint32_t> Added(C._AddedStarIds.begin(), C._AddedStarIds.end());
        Wanted.insert(Added.begin(), Added.end());
        for (auto Id : {App._World.Reference, App._World.InspectedObject, App._World.SelectedObject,
                        App._World.Scene.ActiveBlackHole()})
            if (C.Find(Id)) Wanted.insert(Id);
        for (auto Index : C._Holes) Wanted.insert(C._Stars[Index].Id);
        for (const auto& Item : C._SnapshotOriginalStars) Wanted.insert(Item.first);
        for (const auto& Item : App._World.CatalogMaterialOverrides) Wanted.insert(Item.first);
        auto Related = Wanted;
        for (auto Id : Related)
            for (auto Member : C.Members(Id)) if (C.Find(Member)) Wanted.insert(Member);

        J["Objects"] = Json::array();
        for (auto Id : Wanted)
        {
            const auto* Star = C.Find(Id);
            if (!Star) continue;
            const auto Index = std::size_t(Star - C._Stars.data());
            auto State = C.EvaluateAvailable(Id, C._Observation.Time);
            auto Observed = C.Observed(Id, Camera);
            Json Item{{"Star", Encode(*Star)}, {"PositionAtFrame", Encode(State.Position)},
                {"CameraRelativeMeters", Encode(State.Position.RelativeTo(Camera))},
                {"VelocityMetersPerSecond", Encode(State.Velocity)},
                {"ObservedCameraRelativeMeters", Encode(Observed.Position.RelativeTo(Camera))},
                {"DistanceMeters", glm::length(State.Position.RelativeTo(Camera))}};
            Item["FrameStateReady"] = State.Ready;
            Item["ObservedStateReady"] = Observed.Ready;
            Item["Edited"] = C._SnapshotOriginalStars.contains(Id);
            Item["Added"] = Added.contains(Id);
            Item["OrbitChain"] = Json::array();
            for (auto Motion = Star->Motion; Motion != 0; Motion = C._Motions.at(Motion - 1).Parent)
            {
                const auto& M = C._Motions.at(Motion - 1);
                Item["OrbitChain"].push_back({{"Motion", Encode(M)}, {"Orbit", Encode(C._Orbits.at(M.Orbit))}});
            }
            if (const auto* Physical = C.PlanetPhysical(Id))
                Item["PlanetPhysical"] = Encode(*Physical);
            if (C._SurfaceIndices[Index] != 0)
                Item["Surface"] = Encode(C._Frame.Surfaces->Entries.at(C._SurfaceIndices[Index] - 1));
            if (World::HasCompactSpacetime(Star->Appearance))
            {
                Item["CompactPolicy"] = Encode(C.CompactPolicy(Id));
                Item["Material"] = Encode(C._Frame.Materials->Entries.at(C._StarMaterials[Index]).Material);
                Item["MaterialOverride"] = bool(C._MaterialOverrides.at(C._StarMaterials[Index]));
            }
            J["Objects"].push_back(std::move(Item));
        }
        return J;
    }

    static void MigrateDenseSurfaceParameters(Json& Dump)
    {
        auto& State = Dump.at("State");
        if (Dump.value("DenseSurfaceParametersVersion", 0) >= 1 || !State.value("_WorldEnabled", true)) return;
        auto Repair = [](Json& Args) {
            if (Args.value("BackShiftMax", 1.5f) == 0.0f) Args["BackShiftMax"] = 1.5f;
            constexpr const char* Names[]{"DensestarBlackbodyIntensityExponent", "DensestarRedShiftColorExponent",
                "DensestarRedShiftIntensityExponent", "DensestarBrightmut"};
            for (const auto* Name : Names)
                if (Args.at(Name).get<float>() != 0.0f) return;
            FBlackHoleArgs Defaults{};
            InitializeDenseSurfaceParameters(Defaults);
            const float Values[]{Defaults.DensestarBlackbodyIntensityExponent, Defaults.DensestarRedShiftColorExponent,
                Defaults.DensestarRedShiftIntensityExponent, Defaults.DensestarBrightmut};
            for (unsigned I = 0; I < 4; ++I) Args[Names[I]] = Values[I];
        };
        // 只迁移旧世界快照的完整未初始化组合；新版显式零亮度保持不变。
        Repair(State.at("_Settings").at("BlackHoleArgs"));
        Repair(Dump.at("FBlackHoleArgs"));
    }

    // 旧格式的 Edited 只描述整颗天体，改温度、质量或发光也会置位。
    // 在恢复任何轨道前与生成值核对，避免同一母轨道被别的卫星先写回。
    struct FRestoredStar
    {
        World::FCatalogStar Star;
        bool LegacyPlanet = false;
        bool RestoreThermal = false;
        bool Synchronous = false;
    };

    static bool LegacyGeneratedSpin(const World::FCatalogStar& Saved, const World::FCatalogStar& Generated,
        const World::FPlanetPhysical& Physical, const World::FKeplerOrbit& Orbit, const World::FStoredStar* Host)
    {
        if (!std::isfinite(Saved.Spin)) return true; // 旧远轨道的 float a³ 曾上溢。
        bool Locked = Saved.Oblateness == 0.0f && Saved.Spin > 0.0f;
        if (Saved.SpinAxis != World::FStellarCatalog::GeneratePlanetSpinAxis(Saved, Orbit, Locked))
            return false;
        if (Saved.Spin <= 0.0f)
            return !Host && Saved.AgeYears == 0.0 && Saved.Spin == -1.0f && Saved.Oblateness == 0.0f;
        if (Saved.EvolutionPhase != Generated.EvolutionPhase) return false;

        constexpr double FourPiSquared = 4.0 * Math::kPi * Math::kPi;
        if (Locked)
        {
            // 旧绕星周期仅计母星质量，半长轴和引力参数在生成器内为单精度。
            if (!Host) return false;
            double Axis = float(glm::length(Orbit.SemiMajorAxis));
            double Mu = kGravityConstant * float(Host->Extended.Mass);
            return Saved.Spin == float(std::sqrt(FourPiSquared * Axis * Axis * Axis / Mu));
        }

        // 旧版先算扁率，之后才添加次生大气和类地海洋。只接受同一组物理量的舍入差。
        double Mass = Generated.MassKg;
        if (World::PlanetHasHardSurface(Generated.EvolutionPhase))
        {
            Mass = Physical.CoreMass[0] + Physical.CoreMass[1] + Physical.CoreMass[2];
            using Type = Astro::APlanet::EPlanetType;
            auto Kind = static_cast<Type>(Generated.EvolutionPhase);
            if (Kind == Type::kIcePlanet || Kind == Type::kOceanic) Mass += Physical.OceanMassKg();
        }
        // 早期冰卫星仍使用岩质半径。保存下来的扁率对应当时的半径。
        double Radius = Saved.RadiusMeters;
        double Expected = FourPiSquared * Radius * Radius * Radius
            / (double(Saved.Spin) * Saved.Spin * kGravityConstant * Mass);
        return std::abs(Saved.Oblateness - Expected) <= 4.0 * std::numeric_limits<float>::epsilon() * Expected;
    }

    static void MigrateGeneratedPlanet(FRestoredStar& Entry, const World::FStellarCatalog& Catalog,
        const World::FCatalogStar& Generated, bool Edited)
    {
        const auto& Orbit = Catalog._Orbits.at(Catalog._Motions.at(Generated.Motion - 1).Orbit);
        const auto* Physical = Catalog.PlanetPhysical(Generated.Id);
        if (!Physical || Orbit.Kind != World::ECatalogOrbitKind::Kepler) return;

        auto& Star = Entry.Star;
        const auto& System = Catalog._Systems.at(Generated.System - 1);
        const World::FStoredStar* Host = nullptr;
        for (std::size_t I = 0; I < System.Members.size(); ++I)
            if (System.Members[I] == Generated.ParentId) Host = &System.Stars[I];

        Entry.LegacyPlanet = true;
        Entry.RestoreThermal = !Edited || !std::isfinite(Star.Temperature);
        if (Entry.RestoreThermal) Star.Temperature = Generated.Temperature;
        if (!Edited || LegacyGeneratedSpin(Star, Generated, *Physical, Orbit.Elements, Host))
        {
            Star.Spin = Generated.Spin;
            Star.SpinAxis = Generated.SpinAxis;
            Star.Oblateness = Generated.Oblateness;
            Entry.Synchronous = Generated.Spin == float(Orbit.Elements.PeriodSeconds);
        }
        // 原生卫星未填年龄，普通行星曾写入单精度原行星盘寿命。
        double LegacyAge = Host
            ? double(float(Host->Age - std::min(0.0, Host->Extended.Lifetime) - Generated.AgeYears)) : 0.0;
        if (!Edited || Star.AgeYears == LegacyAge || !std::isfinite(Star.AgeYears))
            Star.AgeYears = Generated.AgeYears;
    }

    static std::unique_ptr<World::FStellarCatalog> RestoreCatalog(Json& J,
        const World::FDenseSurfaceRadiometry& DenseSettings, bool SingleDemo)
    {
        if (J.is_null()) return {};
        bool LegacyPlanet = J.at("Generation") != "StellarSystems-20261020/PlanetSystems-20261227";
        if (LegacyPlanet && J.at("Generation") != "StellarSystems-20261020/PlanetSystems-20261022"
            && J.at("Generation") != "StellarSystems-20261020/PlanetSystems-20261024")
            throw std::runtime_error("Snapshot catalog generation is incompatible");
        auto C = std::make_unique<World::FStellarCatalog>();
        if (J.contains("SourcePath"))
        {
            const auto SourcePath = J.at("SourcePath").get<std::string>();
            // A catalog made entirely from registered objects has no base file.
            if (!SourcePath.empty()) C->Load(SourcePath);
        }
        else C->Generate();
        if (C->_Systems.size() != J.value("BaseSystemCount", J.at("SystemCount").get<std::size_t>()))
            throw std::runtime_error("Snapshot catalog size differs from the current world");
        for (const auto& Id : J.at("GeneratedSystems")) C->EnsureSystem(Id.get<std::uint32_t>());
        if (J.contains("JointSystems"))
            for (const auto& Item : J.at("JointSystems"))
            {
                World::FCatalogSystem System;
                System.Id = Item.at("Id").get<std::uint32_t>();
                System.Center = Decode<World::FPosition>(Item.at("Center"));
                C->AddBinarySystem(System, Decode<World::FCatalogJointOrbit>(Item.at("Orbit")),
                    Decode<std::array<World::FCatalogStar, 2>>(Item.at("Members")));
                if (Item.contains("Material") && Item.value("MaterialOverride", false))
                    C->SetMaterial(System.Id, Decode<World::TWorldSingleMaterial<float>>(Item.at("Material")));
            }
        // 追加对象与生成目录共用登记；先成批恢复，再应用表面、材质和时钟。
        std::vector<World::FCatalogStar> Added;
        std::vector<FRestoredStar> Objects;
        Objects.reserve(J.at("Objects").size());
        for (const auto& Item : J.at("Objects"))
        {
            auto& Entry = Objects.emplace_back();
            auto& Star = Entry.Star;
            Star = Decode<World::FCatalogStar>(Item.at("Star"));
            bool LegacyAdded = !Item.contains("Added") && !C->Find(Star.Id)
                && Star.System == 0 && Star.ParentId == 0 && Star.Motion == 0;
            if (Item.value("Added", false) || LegacyAdded)
            {
                if (C->Find(Star.Id))
                {
                    if (C->JointOrbit(Star.Id)) continue;
                    throw std::runtime_error("Snapshot added object already exists");
                }
                if (Item.contains("PlanetPhysical"))
                    C->_PlanetPhysical[Star.Id] = Decode<World::FPlanetPhysical>(Item.at("PlanetPhysical"));
                Star.System = 0; // Slot indices are rebuilt from stable system/member IDs below.
                Added.push_back(Star);
            }
            else if (LegacyPlanet && Star.Appearance == World::EStellarAppearance::Planet
                && Item.contains("PlanetPhysical") && Item.at("PlanetPhysical").value("Provenance", 0) == 1)
            {
                const auto* Original = C->Find(Star.Id);
                if (Original && Original->System && Original->Motion && Original->Appearance == Star.Appearance)
                {
                    if (!Item.at("Star").contains("Oblateness"))
                        Star.Oblateness = Item.at("PlanetPhysical").at("Oblateness").get<float>();
                    MigrateGeneratedPlanet(Entry, *C, *Original, Item.at("Edited").get<bool>());
                }
            }
        }
        if (!Added.empty()) C->AddStars(Added);
        if (J.contains("ExplicitSystems")) RestoreExplicitSystems(*C, J.at("ExplicitSystems"));
        else
        {
            std::vector<std::uint32_t> Ids;
            for (const auto& Star : Added) Ids.push_back(Star.Id);
            RestoreLegacyParentSystems(*C, Ids);
        }
        C->SetDefaultMaterial(Decode<World::TWorldSingleMaterial<float>>(J.at("DefaultMaterial")),
            J.at("BlackbodyExponent").get<float>(), DenseSettings);
        for (std::size_t I = 0; I < Objects.size(); ++I)
        {
            const auto& Item = J.at("Objects").at(I);
            auto& Entry = Objects[I];
            auto& Star = Entry.Star;
            auto* Existing = C->Find(Star.Id);
            if (!Existing || Existing->Position != Star.Position || Existing->Appearance != Star.Appearance)
                throw std::runtime_error("Snapshot object differs from catalog: " + std::to_string(Star.Id));
            if (!Entry.LegacyPlanet && !Item.at("Star").contains("Oblateness")) Star.Oblateness = Existing->Oblateness;
            Star.Motion = Existing->Motion; // Lazy generation can change slot order.
            Star.System = Existing->System; // Stable IDs, not saved vector slots, define ownership.
            auto Motion = Star.Motion;
            for (const auto& Link : Item.at("OrbitChain"))
            {
                if (!Motion) throw std::runtime_error("Snapshot orbit hierarchy mismatch");
                auto& M = C->_Motions.at(Motion - 1);
                auto Saved = Decode<World::FCatalogMotion>(Link.at("Motion"));
                auto SavedOrbit = Decode<World::FCatalogOrbit>(Link.at("Orbit"));
                auto& Orbit = C->_Orbits.at(M.Orbit);
                if (SavedOrbit.Kind != Orbit.Kind) throw std::runtime_error("Snapshot orbit model mismatch");
                if (Orbit.Kind == World::ECatalogOrbitKind::Kepler)
                {
                    M.Scale = Saved.Scale;
                    M.Bound = Saved.Bound;
                    Orbit = SavedOrbit;
                    if (Entry.Synchronous && Motion == Star.Motion)
                    {
                        const auto& Elements = Orbit.Elements;
                        if (Star.Spin != float(Elements.PeriodSeconds)
                            || Star.RadiusMeters != Existing->RadiusMeters || Star.MassKg != Existing->MassKg)
                        {
                            double Omega = 2.0 * std::numbers::pi / Elements.PeriodSeconds;
                            double Radius = Star.RadiusMeters;
                            Star.Oblateness = float(Omega * Omega * Radius * Radius * Radius / (kGravityConstant * Star.MassKg));
                            Star.Spin = float(Elements.PeriodSeconds);
                        }
                        Star.SpinAxis = World::FStellarCatalog::GeneratePlanetSpinAxis(Star, Elements, true);
                    }
                }
                // Joint 的成员权重、包围与中心来自已恢复的系统物理组件，不反写派生缓存。
                Motion = M.Parent;
            }
            if (Motion) throw std::runtime_error("Snapshot orbit hierarchy mismatch");
            if (Item.at("Edited").get<bool>()) C->_SnapshotOriginalStars.try_emplace(Star.Id, *Existing);
            C->UpdateStar(Star);
            World::FStellarCatalog::FRadianceUpdate Emission{Star.Id, Star.Radiance};
            C->UpdateRadiances(std::span(&Emission, 1));
            auto Index = std::size_t(C->Find(Star.Id) - C->_Stars.data());
            if (Item.contains("Surface"))
            {
                auto Surface = C->_SurfaceIndices.at(Index);
                if (!Surface) throw std::runtime_error("Snapshot surface type mismatch");
                C->_Frame.Surfaces->Entries.at(Surface - 1) = Decode<World::FStarSurfaceGpu>(Item.at("Surface"));
                C->_Frame.Surfaces->Changes.push_back(Surface - 1);
            }
            if (Item.contains("Material") && Item.at("MaterialOverride").get<bool>())
                C->SetMaterial(Star.Id, Decode<World::TWorldSingleMaterial<float>>(Item.at("Material")));
            if (Item.contains("CompactPolicy") && !C->JointOrbit(Star.Id))
            {
                auto Policy = Decode<glm::ivec2>(Item.at("CompactPolicy"));
                // 仅单洞演示恢复滑条位置。游戏沿用当前算法，保留盘、喷流及最大延拓。
                int Method = SingleDemo ? Policy.x : World::CompactMethod(Star.Appearance);
                C->SetCompactPolicy(Star.Id, Method, Policy.y);
            }
            // 同步气候依赖已恢复的平均轨道方向，在轨道链就绪之后再派生材质。
            if (Item.contains("PlanetPhysical"))
            {
                auto Physical = Decode<World::FPlanetPhysical>(Item.at("PlanetPhysical"));
                if (Entry.LegacyPlanet)
                {
                    const auto* Original = C->PlanetPhysical(Star.Id);
                    if (Original && !Item.at("PlanetPhysical").contains("OrganismBiomassKg"))
                        Physical.OrganismBiomassKg = Original->OrganismBiomassKg;
                    Physical.Oblateness = Star.Oblateness;
                    if (Original && Entry.RestoreThermal)
                    {
                        Physical.ReferenceIrradiance = Original->ReferenceIrradiance;
                        Physical.BondAlbedo = Original->BondAlbedo;
                        Physical.EffectiveEmissivity = Original->EffectiveEmissivity;
                    }
                }
                C->SetPlanetPhysical(Star.Id, Physical);
            }
        }
        if (J.contains("AnimationClocks"))
        {
            C->_AnimationFrame = J.value("AnimationFrame", std::uint64_t(0));
            for (const auto& Item : J.at("AnimationClocks"))
                C->_AnimationClocks[Item.at("Id").get<std::uint32_t>()] = Decode<World::FAnimationClock>(Item.at("Clock"));
        }
        Value(J.at("Visibility"), C->Visibility, true);
        // 身份与惰性生成成员先恢复。旧快照缺少此节时保持默认零资产。
        if (J.contains("PersistentData"))
            C->RestorePersistentData(World::PersistentJson::Decode(J.at("PersistentData")));
        return C;
    }

    static std::vector<World::FObjectId> SnapshotDomainIds(Json& Scene, World::FStellarCatalog* Catalog, double Time)
    {
        auto Physical = Decode<World::FWorldScene>(Scene);
        Physical._Catalog = Catalog;
        std::vector<World::FObjectId> Result;
        for (const auto& Object : Physical.Evaluate(Time, Time).Objects)
            if (Object.Kind == World::EObjectKind::SingleBlackHole || Object.Kind == World::EObjectKind::BinaryBlackHole)
                Result.push_back(Object.Id);
        return Result;
    }

    static void ImportLegacyObjects(Json& Scene, World::FStellarCatalog& Catalog)
    {
        // 旧目录单洞的编辑曾暂存在场景读出副本；恢复时归还目录并删除副本。
        if (Scene.contains("_Objects") && Scene.at("_Objects").is_array()
            && Scene.at("_Objects").size() == 1)
        {
            auto Definition = Decode<World::FWorldObjectDefinition>(Scene.at("_Objects").front());
            const auto& Object = Definition.Object;
            if (Definition.Motion == World::EObjectMotion::Catalog
                && Object.Id == Scene.value("_ActiveBlackHole", 0u)
                && Catalog.Find(Object.Id))
            {
                Catalog.SetCompactPolicy(Object.Id, Catalog.CompactPolicy(Object.Id).x, Object.Content);
                Scene["_Objects"] = nullptr;
            }
        }
        if (!Scene.contains("_RegisteredObjects") || Scene.at("_RegisteredObjects").is_null())
        {
            if (Scene.value("_ActiveBlackHole", 0u) != 0u) return;
            auto Legacy = Decode<World::FWorldScene>(Scene);
            auto Objects = Legacy.DescribeObjects();
            std::erase_if(Objects, [](const auto& Definition) {
                const auto& Object = Definition.Object;
                return !Object.Enabled || (Object.Kind == World::EObjectKind::SingleBlackHole && !(Object.Mass > 0.0));
            });
            std::vector<World::FWorldObjectDefinition> Missing;
            for (const auto& Definition : Objects)
                if (!Catalog.Find(Definition.Object.Id) && !Catalog.FindSystem(Definition.Object.Id))
                    Missing.push_back(Definition);
            World::AppendSceneObjects(Catalog, Missing, Legacy._GlobalOrigin, Legacy._TimeReference);
            // 旧参数只是载入数据；后续编辑和运动由目录物理组件持有。
            for (const auto& Definition : Objects)
                if (Definition.Motion == World::EObjectMotion::Binary)
                {
                    Scene["_ActiveBlackHole"] = Definition.Object.Id;
                    Scene["_Objects"] = nullptr;
                    return;
                }
            for (const auto& Definition : Objects)
                if (Definition.Object.Kind == World::EObjectKind::SingleBlackHole)
                {
                    Scene["_ActiveBlackHole"] = Definition.Object.Id;
                    Scene["_Objects"] = nullptr;
                    return;
                }
            return;
        }
        for (const auto& Record : Scene.at("_RegisteredObjects"))
        {
            auto Definition = Decode<World::FWorldObjectDefinition>(Record.at("Definition"));
            World::AppendSceneObjects(Catalog, {Definition}, Decode<World::FPosition>(Record.at("Position")),
                Decode<World::FInstant>(Record.at("Epoch")));
        }
        if (Scene.value("_ActiveBlackHole", 0u) == 0u && Scene.contains("_ResidentObjects"))
            for (const auto& Item : Scene.at("_ResidentObjects"))
            {
                auto Id = Item.get<std::uint32_t>();
                auto* Body = Catalog.Find(Id);
                if (!Catalog.JointOrbit(Id) && (!Body || !World::HasCompactSpacetime(Body->Appearance))) continue;
                Scene["_ActiveBlackHole"] = Id;
                Scene["_Objects"] = nullptr;
                break;
            }
        Scene.erase("_RegisteredObjects");
        Scene.erase("_ResidentObjects");
    }

    static void BindCatalog(FApplication& App)
    {
        App._World.Scene._Catalog = App._World.Catalog.get();
        App.SynchronizeWorldMaterials();
    }

    static void Fields(Json& J, FApplication::FStellarFlashSource& V, bool Read)
    {
        Field(J, "Id", V.Id, Read);
        Field(J, "Original", V.Original, Read);
        Field(J, "Flash", V.Flash, Read);
        Field(J, "Period", V.Period, Read);
        Field(J, "Phase", V.Phase, Read);
        Field(J, "On", V.On, Read);
        if (Read && (!(V.Period >= 0.05 && V.Period <= 1.0) || !std::isfinite(V.Phase)))
            throw std::runtime_error("Invalid stellar flash period or phase");
    }
    static void Fields(Json& J, FApplication::FStellarFlashTest& V, bool Read)
    {
        Field(J, "Sources", V.Sources, Read);
        Field(J, "Seed", V.Seed, Read);
        Field(J, "Elapsed", V.Elapsed, Read);
        Field(J, "Active", V.Active, Read);
        if (Read)
        {
            if ((V.Active && V.Sources.size() != 100) || !std::isfinite(V.Elapsed))
                throw std::runtime_error("Invalid stellar flash test state");
            V.LastWallTime = glfwGetTime();
            V.EnvironmentStarted = false;
        }
    }

    static void Application(Json& J, FApplication& V, bool Read, bool Apply = true)
    {
        auto Field = [&](const char* Name, auto& Item) {
            if (Read)
            {
                auto Copy = Item;
                Value(J.at(Name), Copy, true);
                if (Apply) Item = std::move(Copy);
            }
            else Value(J[Name], Item, false);
        };
        Field("_Settings", V._Settings);
        if (!Read || J.contains("_BlackHoleDemo"))
        {
            Field("_BlackHoleDemo", V._BlackHoleDemo);
            Field("_DemoBinary", V._DemoBinary);
            Field("_DemoBackground", V._DemoBackground);
            if (!Read || J.contains("_DemoSkyExposure")) Field("_DemoSkyExposure", V._DemoSkyExposure);
        }
        else if (Apply) V._BlackHoleDemo = false;
        Field("_WorldScene", V._World.Scene);
        Field("_WorldShowcaseSites", V._World.ShowcaseSites);
        if (!Read || J.contains("_WorldBookmarks")) Field("_WorldBookmarks", V._World.WorldBookmarks);
        else if (Apply) V._World.WorldBookmarks.clear();
        Field("_WorldShowcaseIndex", V._World.ShowcaseIndex);
        if (!Read || J.contains("_WorldShowcaseStars")) Field("_WorldShowcaseStars", V._World.ShowcaseStars);
        else if (Apply)
            V._World.ShowcaseStars = {300000, 300001, 300002, 300003}; // 旧快照固定身份的格式迁移。
        Field("_WorldEpoch", V._World.Epoch);
        Field("_WorldMaterialEpoch", V._World.MaterialEpoch);
        Field("_WorldClock", V._World.Clock);
        if (!Read || J.contains("_StellarFlash")) Field("_StellarFlash", V._StellarFlash);
        else if (Apply) V._StellarFlash = {};
        if (!Read || J.contains("_WorldObservation")) Field("_WorldObservation", V._World.Observation);
        else if (Apply) V._World.Observation = {}; // 旧快照迁移为统一世界时刻，不保留相机迟滞模式。
        Field("_WorldMaterialOverrides", V._World.MaterialOverrides);
        if (!Read) J["WorldMaterialDefaults"] = 1;
        else if (Apply && !J.contains("WorldMaterialDefaults") && J.value("_WorldEnabled", true)
            && V._World.MaterialOverrides[0])
        {
            // 旧格式把目录默认材质放在第一个测试对象槽；只在读档时迁移这层数据关系。
            auto& Defaults = V._Settings.BlackHoleArgs;
            for (auto& Override : V._World.MaterialOverrides)
                if (!Override) Override = Defaults;
            const auto& Legacy = *V._World.MaterialOverrides[0];
            for (auto Member : {&FBlackHoleArgs::InterRadiusRs, &FBlackHoleArgs::OuterRadiusRs,
                &FBlackHoleArgs::ThinRs, &FBlackHoleArgs::Hopper, &FBlackHoleArgs::AccretionRate,
                &FBlackHoleArgs::Brightmut, &FBlackHoleArgs::Darkmut, &FBlackHoleArgs::Saturation,
                &FBlackHoleArgs::JetBrightmut, &FBlackHoleArgs::JetSaturation, &FBlackHoleArgs::Mu,
                &FBlackHoleArgs::PhotonRingBoost, &FBlackHoleArgs::Reddening,
                &FBlackHoleArgs::RedShiftColorExponent, &FBlackHoleArgs::RedShiftIntensityExponent})
                Defaults.*Member = Legacy.*Member;
        }
        Field("_CatalogMaterialOverrides", V._World.CatalogMaterialOverrides);
        Field("_WorldObserver", V._World.Observer);
        Field("_WorldReference", V._World.Reference);
        if (!Read || J.contains("_WorldSingleCameraId")) Field("_WorldSingleCameraId", V._World.SingleCameraId);
        else if (Apply) V._World.SingleCameraId = World::NoObject;
        Field("_WorldInspectedObject", V._World.InspectedObject);
        Field("_WorldSelectedObject", V._World.SelectedObject);
        Field("_WorldReferencePositionMeters", V._World.ReferencePositionMeters);
        Field("_WorldOrbitChart", V._World.OrbitChart);
        Field("_WorldOrbitCoordinates", V._World.OrbitCoordinates);
        if (!Read || J.contains("_WorldOrbitTrackingPending"))
            Field("_WorldOrbitTrackingPending", V._World.OrbitTrackingPending);
        else if (Apply) V._World.OrbitTrackingPending = false;
        Field("_WorldCameraOriginMeters", V._World.CameraOriginMeters);
        Field("_WorldFreeFrame", V._World.FreeFrame);
        Field("_WorldNavigationVelocity", V._World.NavigationVelocity);
        Field("_WorldFollowVelocity", V._World.FollowVelocity);
        if (!Read) Field("_WorldGpu", V._World.Gpu);
        Field("_WorldTimeSeconds", V._World.TimeSeconds);
        Field("_WorldDisplayTime", V._World.DisplayTime);
        Field("_WorldPlaybackRate", V._World.PlaybackRate);
        Field("_WorldFov", V._World.Fov);
        Field("_WorldQuality", V._World.Quality);
        Field("_WorldEnabled", V._World.Enabled);
        Field("_WorldPaused", V._World.Paused);
        Field("_WorldObserverValid", V._World.ObserverValid);
        Field("_WorldDebug", V._World.Debug);
        if (Read && Apply && V._World.Enabled && (!V._BlackHoleDemo || !V._DemoBinary))
        {
            auto& Args = V._Settings.BlackHoleArgs;
            Args.Grid = Args.Grid > 0 ? 1 : 0;
        }
        Field("_Geodesic", V._Geodesic);
        Field("_bGeodesicMode", V._bGeodesicMode);
        Field("_CurrentDiskState", V._CurrentDiskState);
        Field("_OriginalThinRs", V._OriginalThinRs);
        Field("_OriginalHopper", V._OriginalHopper);
        Field("_GeodesicThrust", V._GeodesicThrust);
        Field("_LastCameraWorldPos", V._LastCameraWorldPos);
        Field("_RealityTime", V._RealityTime);
        Field("_GameTime", V._GameTime);
        Field("_TimeRate", V._TimeRate);
        Field("_FrameCount", V._FrameCount);
        Field("_DeltaTime", V._DeltaTime);
        Field("_LastDeltaTime", V._LastDeltaTime);
        Field("FreeCamera", *V._FreeCamera);
        Field("Display", V._Renderer->GetDisplaySettings());
        Field("Optics", V._Renderer->GetOpticsSettings());
        Field("Sensor", V._Renderer->GetCameraSettings());
        Field("LuminanceCurve", V._Renderer->GetLuminanceCurve());
        Field("Guides", V._Renderer->GetGuideSettings());
    }
};
