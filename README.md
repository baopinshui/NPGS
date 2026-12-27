# NPGS

NPGS 是一款开发中的恒星际战争模拟游戏。当前版本可以浏览恒星系统，体验单黑洞、双黑洞的实时渲染，并从不同观者的视角观察弯曲时空中的光线传播。

NPGS is an interstellar warfare simulation game in development. The current build lets you explore stellar systems and view single and binary black holes in real time from different observer frames.

## 黑洞演示 / Black Hole Demo

如果你从以前的黑洞演示链接来到这里，可以直接打开 [BlackHoleDemo](BlackHoleDemo/README.md)。它使用 NPGS 的相机和界面，可在同一位置切换两种单文件着色器。

If you followed an older shader link, start with [BlackHoleDemo](BlackHoleDemo/README.md). It uses the NPGS camera and UI so you can compare the two standalone shaders from the same viewpoint.

| 入口 / Entry | 内容 / Contents |
| --- | --- |
| [BlackHole_common.glsl](NPGS/Sources/Engine/Shaders/BlackHole_common.glsl) | 旧链接、算法差异与已知问题 / Original link, methods and known issues |
| [哈密顿方程法 / Hamiltonian](NPGS/Sources/Engine/Shaders/新黑洞单文件/BlackHole_common哈密顿方程.glsl) | 直接积分光线的位置和动量 / Integrate position and momentum together |
| [分离变量法 / Separation of variables](NPGS/Sources/Engine/Shaders/新黑洞单文件/BlackHole_common分离变量.glsl) | 分别求解径向和球面运动 / Solve radial and angular motion separately |
| [正式版黑洞核心 / NPGS rendering cores](NPGS/Sources/Engine/Shaders/BlackHole/) | 世界场景使用的单洞和双洞模块 / Single and binary modules for the world scene |

单黑洞演示支持 Kerr–Newman 时空的最大延拓。在设置里把 `Whitehole` 从默认的 `0` 调到 `1`，即可观察穿越视界后通往其他宇宙的光路。正式版的游戏场景按天体分别设置最大延拓。

Both single-hole demos support the maximal extension of Kerr–Newman spacetime. Set `Whitehole` from its default of `0` to `1` to follow rays through the horizons into other universes. The game controls this setting per object.

## 编译与启动 / Build and run

Windows x64 · Visual Studio 2022 (MSVC v143) · Vulkan SDK · Python 3.9+

1. 安装 Visual Studio 的「使用 C++ 的桌面开发」工作负载、Windows SDK 和 vcpkg 组件。安装 Vulkan SDK，并确保终端能找到 `python`、`glslc`、`spirv-opt`、`spirv-dis` 和 `spirv-val`。
2. 打开 [NPGS.sln](NPGS.sln)，选择 **Release | x64**。将 **NPGS** 或 **BlackHoleDemo** 设为启动项目，右键该项目选择「生成」，再启动。
3. 首次生成需要联网获取 [vcpkg 依赖](NPGS/vcpkg.json)和指定版本的 glslang。首次编译着色器和创建 Vulkan 管线可能需要几分钟。之后的构建会复用通过校验的模块。

Install Visual Studio with Desktop development with C++, the Windows SDK and vcpkg integration. Install the Vulkan SDK and make the tools listed above available on PATH. Open [NPGS.sln](NPGS.sln), select **Release | x64**, set **NPGS** or **BlackHoleDemo** as the startup project, then build and run that project. The first build downloads the dependencies and a pinned glslang compiler. Shader compilation and pipeline creation can take several minutes.

| 项目 / Project | Release 输出 / Release executable | 资源目录 / Assets |
| --- | --- | --- |
| NPGS | `x64/Release/NPGS.exe` | `NPGS/Assets/` |
| BlackHoleDemo | `BlackHoleDemo/bin/x64/Release/BlackHoleDemo.exe` | `BlackHoleDemo/bin/x64/Release/Assets/` |

正式版从 Visual Studio 启动时使用 `NPGS/` 作为工作目录。独立演示始终从自己的 EXE 所在目录加载资源。详见[相机操作与着色器编译说明](BlackHoleDemo/README.md)。

Visual Studio runs the main project with `NPGS/` as its working directory. The standalone demo loads assets relative to its executable. See [camera controls and shader builds](BlackHoleDemo/README.md).
