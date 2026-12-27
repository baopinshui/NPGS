#pragma once

#include <array>
#include <deque>
#include <memory>
#include <optional>
#include <string>
#include <unordered_map>
#include "ApplicationSettings.h"
#include "WorldSpacetime.h"
#include "WorldSurface.h"
#include "AnimationClock.h"
#include "Observation.h"
#include "PenroseTransport.h"
#include "DebugOrbit.h"

namespace Npgs
{
// 世界身份、时钟、导航与渲染读出；窗口和输入设备由 FApplication 持有。
struct FApplicationWorldState
{
    World::FWorldScene Scene;
    std::unique_ptr<World::FStellarCatalog> Catalog;
    std::vector<World::FShowcaseSite> ShowcaseSites;
    std::vector<World::FWorldBookmark> WorldBookmarks;
    int ShowcaseIndex = -1;
    std::array<World::FObjectId, 4> ShowcaseStars{};
    World::FInstant Epoch;
    World::FInstant MaterialEpoch;
    World::FInstant Clock;
    World::FObservationContext Observation;
    std::array<std::optional<FBlackHoleArgs>, 4> MaterialOverrides;
    std::unordered_map<World::FObjectId, FBlackHoleArgs> CatalogMaterialOverrides;
    World::FWorldObserver Observer;
    World::FObjectId Reference = World::PairId;
    World::FObjectId SingleCameraId = World::NoObject; // 局部 KS 图的归属，与选中或绕转目标无关。
    World::FObjectId InspectedObject = World::NoObject;
    World::FObjectId SelectedObject = World::NoObject;
    World::FObjectId HoveredObject = World::NoObject;
    double HoverUpdateTime = -1.0;
    std::string HoverText;
    std::uint64_t InspectionRevision = 0;
    glm::dvec3 ReferencePositionMeters{0.0};
    World::FInertialTransform OrbitChart;
    bool OrbitCoordinates = false;
    bool OrbitTrackingPending = false;
    glm::dvec3 CameraOriginMeters{0.0};
    World::FWorldFreeFrame FreeFrame;
    glm::dvec3 NavigationVelocity{0.0};
    bool FollowVelocity = false;
    World::FWorldSceneGpu Gpu;
    double TimeSeconds = 0.0;
    double DisplayTime = 0.0;
    double PlaybackRate = 1.0; // 游戏秒 / 现实秒。
    void AdvanceClock(double Elapsed)
    {
        if (Paused) return;
        double Step = Elapsed * PlaybackRate;
        Clock = Clock + World::FDuration::FromDouble(Step);
        TimeSeconds = Catalog ? (Clock - Epoch).ToDouble() : TimeSeconds + Step;
    }
    float Fov = 60.0f;
    float Quality = 1.0f;
    bool Enabled = true;
    bool Paused = false;
    bool WasCDown = false;
    bool ObserverValid = true;
    int Debug = 0;
};

// 回放临时状态与持久场景状态分开，磁盘字段名由快照适配器维护。
struct FApplicationSnapshotState
{
    bool Replay = false;
    unsigned int CaptureFrames = 0;
    double CaptureStepSeconds = 0.0;
    bool ResumePaused = false;
    bool WasSpaceDown = false;
    FGameArgs GameArgs{};
    FBlackHoleArgs HoleArgs{};
    std::string ToLoad;
    std::string Notice;
    double NoticeUntil = 0.0;
};

struct FApplicationDebugState
{
    struct FTrajectoryPoint
    {
        glm::vec3 Pos;
        float UniverseSign;
        float Odometer;
        double t_ks;
        bool isOut;
        int UnivIndex;
    };
    std::deque<FTrajectoryPoint> TrajectoryHistory;
    float TotalOdometer = 0.0f;
    std::array<float, 200> TimeDiffHistory{};
    int HistoryOffset = 0;
    double LastGraphUpdateTime = 0.0;
    bool IsFirstFrame = true;
    float TargetRapidity = 0.0f;
    float LastRecordTime = 0.0f;
    float PenroseRollingT = 0.0f; // legacy member kept for compatibility
    Penrose::Session Penrose;
    DebugOrbit::Session Orbit;
};
}
