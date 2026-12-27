#pragma once

#include <memory>

namespace Npgs::World
{
namespace Binary::Conic { struct FTrajectory; }

// 物理模型的共享历史引用；单位换算和视图不重新构造轨迹身份。
struct FConicHistory
{
    unsigned Id = 0;
    std::shared_ptr<Binary::Conic::FTrajectory> Trajectory;
};

struct FConicSettings
{
    // False selects a circular initial datum; true selects explicit E and L. Both use numerical EOB.
    bool Enabled = false;
    double Energy = 0.001;           // Binding energy per reduced mass, c=1.
    double AngularMomentum = 4.5;    // L/(mu M), signed about the local orbit normal.
};
}
