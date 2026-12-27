# NPGS

## 黑洞渲染 / Black hole rendering

如果你是通过此前发布的黑洞渲染演示或着色器链接找到这个仓库的，可以从 [独立单黑洞演示程序 BlackHoleDemo](BlackHoleDemo/README.md) 或以下两个单文件着色器开始。

If you found this repository through an earlier black hole rendering demo or a link to the shader, you can start with the [standalone demo for a single black hole (BlackHoleDemo)](BlackHoleDemo/README.md) or either of the two single-file shaders below.

| [单文件着色器 / Single-file shaders](NPGS/Sources/Engine/Shaders/新黑洞单文件/README.md) | 积分方法与推荐用途 / Integration method and recommended use |
| --- | --- |
| [`BlackHole_common哈密顿方程.glsl`](NPGS/Sources/Engine/Shaders/新黑洞单文件/BlackHole_common哈密顿方程.glsl) | 逐步更新光线的位置和动量，推荐用于吸积盘、喷流等需要体积积分的场景。<br>Updates position and momentum at each step. Recommended for volume integration through accretion disks and jets. |
| [`BlackHole_common分离变量.glsl`](NPGS/Sources/Engine/Shaders/新黑洞单文件/BlackHole_common分离变量.glsl) | 分别求解径向运动和球面运动，推荐用于纯光路追踪，例如观察背景星空的高阶像。<br>Solves radial and angular motion separately. Recommended for tracing rays without volume integration, for example to view higher-order images of the star field. |

NPGS 重构后，游戏已改用模块化的着色器。为方便阅读和移植，我会继续维护这两个单文件版本。原来的 [`BlackHole_common.glsl`](NPGS/Sources/Engine/Shaders/BlackHole_common.glsl) 保留了源码索引和两种积分方法的说明。

NPGS switched to modular shaders during the refactor. I will continue to maintain both single-file versions for ease of reading and porting. The original [`BlackHole_common.glsl`](NPGS/Sources/Engine/Shaders/BlackHole_common.glsl) still contains an index of the source files and an overview of both integration methods.

### Kerr–Newman 时空实时渲染 / Real-time rendering in Kerr–Newman spacetime

两个版本均支持 Kerr–Newman 时空的最大解析延拓。演示程序默认关闭此功能。将设置中的 `Whitehole` 调至 `1`，即可观察穿过内外视界、经由白洞抵达其他宇宙的光线。

Both versions support the maximal analytic extension of Kerr–Newman spacetime. The demo disables this feature by default. Set `Whitehole` to `1` to observe light rays that cross the outer and inner horizons and reach other universes through a white hole.

相机支持静态、自由运动和测地线三种观者模式。在内外静界面之间，保持空间坐标不变的世界线为类空曲线。两个版本均已支持类空观者，因此也能呈现这一区域内静态观者的视野。

The camera supports static, free-flight and geodesic observer modes. Between the inner and outer static limits, a worldline with fixed spatial coordinates is spacelike. Both versions now support spacelike observers and can therefore render the view of a static observer in this region.

演示程序还提供时空拓扑图和 Penrose 图，用于标示观者所在的位置。吸积盘渲染考虑了引力频移、多普勒效应及光在弯曲时空中的偏振演化。

The demo shows the observer’s position on a spacetime topology map and a Penrose diagram. The accretion disk renderer accounts for gravitational frequency shifts, the Doppler effect and the evolution of light polarization in curved spacetime.

### 哈密顿方程法的已知问题 / Known issues with the Hamiltonian method

1. 对于角动量接近临界值的光线，内流和外流 Kerr–Schild 坐标下的积分都可能在内视界附近失去数值稳定性，导致画面中出现黑线。

   For rays with near-critical angular momentum, integration can become numerically unstable near the inner horizon in both ingoing and outgoing Kerr–Schild coordinates. This can produce black lines in the image.

2. 当内视界半径很小时，来自白洞的光线可能在极靠近奇环处折返。此时积分容易失稳，导致画面出现杂色。掠过奇环的光线也可能遇到同样的问题。

   When the inner horizon has a very small radius, rays from the white hole may turn around extremely close to the ring singularity. Numerical instability near the turning point can produce speckled artifacts. Rays that graze the ring can exhibit the same problem.

3. 在极端 Kerr 黑洞的顺行光子轨道附近，光线可能在离开轨道前就耗尽积分步数，导致部分高阶像缺失。

   Near the prograde photon orbit of an extremal Kerr black hole, rays may exhaust the available integration steps before leaving the orbit. As a result, some higher-order images may be missing.

4. 对于反复穿越视界的束缚光线，守恒量的数值漂移会使画面中黑色月牙的边缘扭曲。

   For bound rays that repeatedly cross the horizons, numerical drift in the constants of motion can distort the edge of the black crescent in the image.

5. 在虚电荷等特殊情况下，哈密顿方程法的数值误差较大。

   Numerical errors in the Hamiltonian method are larger in special cases such as those involving imaginary charge.

### 分离变量法的优势与局限 / Strengths and limitations of separation of variables

为了解决上述问题，我编写了另一个基于分离变量法的积分器。在仅追踪光路、绘制背景天空的情况下，精度和帧率都能有数量级的提升。以极端 Kerr 黑洞的顺行光子轨道附近为例，即使光线绕行数千圈乃至数万圈，仍能以流畅的帧率显示对应的高阶像。

To address these issues, I wrote a second integrator based on separation of variables. When tracing rays to render only the background sky, both accuracy and frame rate can improve by orders of magnitude. Near the prograde photon orbit of an extremal Kerr black hole, for example, the integrator can render higher-order images at interactive frame rates even when the corresponding rays circle the black hole thousands or tens of thousands of times.

两种方法在渲染吸积盘时的性能差异，主要来自获取光线沿途位置的方式。

When rendering an accretion disk, the performance difference between the two methods stems mainly from how they determine a ray’s position at intermediate points along its path.

哈密顿方程法在每一步直接更新光线的位置和动量。分离变量版则先完成径向积分，由此得到的 Mino 时长决定了球面运动的积分区间。若只绘制背景天空，只需在光路出口将球面运动的结果与径向积分中累计的拖拽相位合成一次。

The Hamiltonian method updates the ray’s position and momentum directly at each step. The separated integrator first completes the radial integration. The elapsed Mino time then determines the interval over which to integrate the motion on the sphere. For the background sky, the integrator combines the angular solution with the frame-dragging phase accumulated during radial integration just once, at the ray’s exit point.

渲染吸积盘时，每个采样点都要在同一 Mino 时刻读出径向和球面运动的结果，再结合截至该点的拖拽相位还原空间位置。沿光路反复重建位置会使分离变量版的帧率大幅下降。

Rendering the accretion disk requires evaluating the radial and angular solutions at the same Mino time for each sample, then applying the frame-dragging phase accumulated up to that point to reconstruct the ray’s position. Repeating this reconstruction along the ray substantially reduces the frame rate of the separated integrator.

### NPGS 实际使用的黑洞着色器 / Black hole shaders used by NPGS

| 积分方法 / Integration method | 光线积分 / Ray integration | 世界场景入口 / World scene entry point |
| --- | --- | --- |
| 单黑洞 · 哈密顿方程法<br>Single black hole · Hamiltonian | [SingleHamilton.glsl](NPGS/Sources/Engine/Shaders/BlackHole/SingleHamilton.glsl) | [WorldScene_transport.glsl](NPGS/Sources/Engine/Shaders/WorldScene_transport.glsl) |
| 单黑洞 · 分离变量法<br>Single black hole · Separation of variables | [SingleSeparated.glsl](NPGS/Sources/Engine/Shaders/BlackHole/SingleSeparated.glsl) | [WorldScene_separated.frag.glsl](NPGS/Sources/Engine/Shaders/WorldScene_separated.frag.glsl) |
| 双黑洞<br>Binary black holes | [Binary.glsl](NPGS/Sources/Engine/Shaders/BlackHole/Binary.glsl) | [WorldScene_binary.glsl](NPGS/Sources/Engine/Shaders/WorldScene_binary.glsl) |

## 关于 NPGS / About NPGS

NPGS 是一款开发中的恒星际战争模拟游戏。近几个月的工作主要集中在宇宙场景的构建、天体渲染、相对论效应与镜头成像上。

NPGS is an interstellar warfare simulation game in development. Work over the past few months has focused on building the game’s universe, rendering celestial bodies and simulating relativistic effects and camera optics.

## 开发现状 / Development status

NPGS 仍处于开发早期，许多功能尚在实验阶段。近几个月新增的代码中，有相当一部分是通过 Vibe Coding 完成的，各模块的实现质量和验证程度参差不齐。

NPGS is still in early development, and many features remain experimental. A substantial portion of the code added in recent months was written using vibe coding. Both implementation quality and the extent of testing vary considerably across modules.

仅凭渲染效果很难判断物理模型和数值方法是否可靠。参考或移植相关代码时，请谨慎核对其中的物理假设、算法的适用范围及具体实现。

Visual results alone are a poor guide to the reliability of the underlying physical models and numerical methods. Before using this code as a reference or porting it, carefully check the physical assumptions, the range of validity of the algorithms and the implementation details.

**在我(baopinsui)负责的部分中，目前最值得参考的可能仍是黑洞渲染。**

**Of the parts of this project I (baopinsui) am responsible for, the black hole renderer may still be the most useful reference.**

## 编译与启动 / Build and run

Windows x64 · Visual Studio 2022 (MSVC v143) · Vulkan SDK · Python 3.9+

1. 安装 Visual Studio 的「使用 C++ 的桌面开发」工作负载、Windows SDK 和 vcpkg 组件。安装 Vulkan SDK，并确保终端能找到 `python`、`glslc`、`spirv-opt`、`spirv-dis` 和 `spirv-val`。

   In Visual Studio Installer, install the **Desktop development with C++** workload, the Windows SDK and the vcpkg component. Install the Vulkan SDK and make sure `python`, `glslc`, `spirv-opt`, `spirv-dis` and `spirv-val` are available on your `PATH`.

2. 打开 [NPGS.sln](NPGS.sln)，选择 **Release | x64**。将 **NPGS** 或 **BlackHoleDemo** 设为启动项目，右键单击该项目，选择「生成」，完成后启动。

   Open [NPGS.sln](NPGS.sln) and select **Release | x64**. Set either **NPGS** or **BlackHoleDemo** as the startup project. Right-click the project, select **Build**, then run it once the build finishes.

3. 首次生成需要联网获取 [vcpkg 依赖](NPGS/vcpkg.json)和指定版本的 glslang。首次编译着色器和创建 Vulkan 管线可能需要几分钟。后续构建会复用通过校验的模块。

   The first build requires an internet connection to download the [vcpkg dependencies](NPGS/vcpkg.json) and a specific version of glslang. Initial shader compilation and Vulkan pipeline creation may take several minutes. Subsequent builds reuse validated modules.

| 项目 / Project | Release 输出 / Release executable | 资源目录 / Asset directory |
| --- | --- | --- |
| NPGS | `x64/Release/NPGS.exe` | `NPGS/Assets/` |
| BlackHoleDemo | `BlackHoleDemo/bin/x64/Release/BlackHoleDemo.exe` | `BlackHoleDemo/bin/x64/Release/Assets/` |

从 Visual Studio 启动 NPGS 时，工作目录为 `NPGS/`。独立演示程序从可执行文件所在的目录加载资源。详见[相机操作与着色器编译说明](BlackHoleDemo/README.md)。

When you launch NPGS from Visual Studio, the working directory is `NPGS/`. The standalone demo loads assets from the directory containing its executable. See [Camera controls and shader compilation](BlackHoleDemo/README.md) for details.
