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
    // 资源、缓存、日志和 UI 布局跟随本程序，忽略从正式版目录启动时继承的工作目录。
    std::filesystem::current_path(std::filesystem::absolute(Arguments[0]).parent_path());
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
    FApplication App(Size, "Black Hole Demo", false, !Smoke);
    App.ExecuteMainRender();
    return 0;
}
