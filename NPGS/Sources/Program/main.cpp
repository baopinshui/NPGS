#define GLM_FORCE_ALIGNED_GENTYPES
#include "Npgs.h"
#include "Application.h"
#include <cstdlib>
#include <cstdio>
#include <filesystem>

using namespace Npgs;
using namespace Npgs::Util;

int main(int ArgumentCount, char** Arguments)
{
    std::string Snapshot;
    if (ArgumentCount == 3 && std::string(Arguments[1]) == "--scene-snapshot")
        Snapshot = std::filesystem::absolute(Arguments[2]).string();
    // 支持从 Win64 双击启动，也保留 IDE 已设置的资源工作目录。
    if (!std::filesystem::exists("Assets/Shaders/WorldScene_init.frag.spv"))
    {
        auto ExecutableDirectory = std::filesystem::absolute(Arguments[0]).parent_path();
        for (const auto& Directory : {ExecutableDirectory, ExecutableDirectory.parent_path()})
        {
            if (std::filesystem::exists(Directory / "Assets/Shaders/WorldScene_init.frag.spv"))
            {
                std::filesystem::current_path(Directory);
                break;
            }
        }
    }
    FLogger::Initialize();

    bool Smoke = std::getenv("NPGS_WORLD_SMOKE") != nullptr;
    vk::Extent2D Size = Smoke && std::getenv("NPGS_WORLD_PROFILE") ? vk::Extent2D{1920, 1080} : vk::Extent2D{1280, 960};
    if (Smoke)
        if (const char* Resolution = std::getenv("NPGS_WORLD_RESOLUTION"))
        {
            unsigned Width, Height;
            if (std::sscanf(Resolution, "%ux%u", &Width, &Height) != 2 || !Width || !Height) return 1;
            Size = vk::Extent2D{Width, Height};
        }
    FApplication App(Size, "NPGS", false, !Smoke);
    if (!Snapshot.empty()) App.Command("/scene-load " + Snapshot);
    App.ExecuteMainRender();
    return 0;
}
