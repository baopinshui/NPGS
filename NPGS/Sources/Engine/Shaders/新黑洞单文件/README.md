# Kerr–Newman 单黑洞着色器 / Single black hole shaders

本目录提供两种单黑洞光线积分器。每个 `common` 文件都包含从相机标架、光线积分、沿途辐射到背景合成的完整实现。两者共用片元入口，可在同一相机位置比较结果。

Each `common` file implements a complete renderer, from the observer frame and ray integration to emission along the ray and the final sky composite. Both use the same fragment entry points so their results can be compared from the same camera position.

| 文件 / File | 用途 / Purpose |
| --- | --- |
| [BlackHole_common哈密顿方程.glsl](BlackHole_common哈密顿方程.glsl) | 逐步推进光线，用相邻步的事件和动量绘制盘与喷流。<br>Integrates the ray step by step and samples the disk and jets between successive events. |
| [BlackHole_common分离变量.glsl](BlackHole_common分离变量.glsl) | 分别求解径向和球面运动，支持体积盘、喷流、图片盘和致密星表面。<br>Solves radial and angular motion separately. Supports volumetric disks, jets, image disks and compact star surfaces. |
| [BlackHole_prepass.frag.glsl](BlackHole_prepass.frag.glsl) | 半分辨率追踪，输出两张浮点图。<br>Traces a half-resolution grid into two floating-point attachments. |
| [BlackHole_composite.frag.glsl](BlackHole_composite.frag.glsl) | 全分辨率复用、插值或重新追踪，最后合成天空与历史帧。<br>Reuses, interpolates or retraces rays at full resolution, then composites the sky and blends with the previous frame. |

[运行演示 / Demo](#demo) · [单遍接入 / Single pass](#single) · [资源与参数 / Bindings](#bindings) · [相机 / Camera](#camera) · [双遍渲染 / Two passes](#passes) · [源码导读 / Code guide](#code) · [调试 / Debugging](#debug)

<a id="demo"></a>
## 1. 运行与比较 / Running the demo

在仓库根目录打开 `NPGS.sln`，选择 **Release | x64**，将 **BlackHoleDemo** 设为启动项目并生成。环境要求见[根目录说明](../../../../../README.md)，操作见[独立演示说明](../../../../../BlackHoleDemo/README.md)。游戏中的单洞和双洞使用[模块化着色器](../BlackHole/)。修改这里的文件后，请启动独立演示检查结果。

Open `NPGS.sln` at the repository root, select **Release | x64**, set **BlackHoleDemo** as the startup project and build it. See the [prerequisites](../../../../../README.md) and [demo controls](../../../../../BlackHoleDemo/README.md). The game uses [modular shaders](../BlackHole/) for single and binary black holes. Use the standalone demo to test changes in this directory.

1. **比较光路 / Compare rays**<br>
   在设置中切换第一项，`0` 为哈密顿方程法，`1` 为分离变量法。关闭「盘与喷流」，将 `Prepass`、`Grid` 和 `DEBUG` 设为 `0`。保持视角和黑洞参数不变，比较背景恒星在光子环附近的高阶像。<br>
   The first setting selects `0` for Hamiltonian integration or `1` for separation of variables. Disable the disk and jets and set `Prepass`, `Grid` and `DEBUG` to `0`. Keep the viewpoint and black hole parameters fixed and compare the higher-order images of stars near the photon ring.
2. **观察延拓 / Explore the extension**<br>
   `Whitehole` 默认关闭。将其设为 `1` 可观察通往其他宇宙的光路。开启 `Grid` 查看彩色参考网格。用 `T` 切换绕转和自由模式，`G` 进入或退出测地线模式。<br>
   Set `Whitehole` to `1` to enable the maximal extension and `Grid` to `1` for the colored reference grid. Press `T` to switch between orbit and free flight, or `G` to enter or leave geodesic mode.
3. **比较材质开销 / Compare material costs**<br>
   先用 `Prepass = 0` 比较纯天空、盘和喷流，再开启预通道。分离变量版在径向求积时保存部分积分值，按需恢复材质所在的光段。段内曲线提供样点的位置、坐标时和动量。采样间距不参与径向求积和球面整步的分配。<br>
   With `Prepass = 0`, compare the sky alone, the disk and the jets. Then enable the prepass. The separated method stores partial radial integrals and reconstructs the segments that can contain material. A local curve supplies the sample position, coordinate time and momentum. Sample spacing leaves radial quadrature and full angular steps unchanged.

首次完整生成后，如只改动 GLSL，退出演示，在仓库根目录运行以下命令，再重新启动。脚本编译两种方法各自的预通道与合成入口，以及演示用的 `ColorBlend`，并检查 SPIR-V 和 `BlackHoleArgs` 字段偏移。

After the first full build, close the demo and run this command from the repository root for GLSL-only changes. Restart the demo afterwards. The script builds both pairs of fragment shaders and the demo’s `ColorBlend`, validates the SPIR-V and checks the `BlackHoleArgs` member offsets.

```powershell
python BlackHoleDemo/BuildShaders.py --shaders-only
```

<a id="single"></a>
## 2. 最小单遍入口 / Minimal single-pass entry point

移植时建议先用单遍。`common` 没有 `main()`，需要在片元着色器中包含其中一份。两份都依赖 [CoordConverter.glsl](../Common/CoordConverter.glsl) 和 [NumericConstants.glsl](../Common/NumericConstants.glsl)。保留 `Common/` 目录结构，并将上一级 `Shaders/` 加入 include 搜索路径。

For a port, start with one pass. Each `common` file needs a fragment entry point. Include one implementation and retain the two shared files linked above under `Common/`. Add the parent `Shaders/` directory to the include path.

将以下内容另存为本目录下的 `Single.frag`。切换算法只需替换 `#include` 并同步切换参数布局。<br>
Save this example as `Single.frag` in this directory. To change methods, switch both the include and the uniform layout.

```glsl
#version 450
#extension GL_GOOGLE_include_directive : require
#include "BlackHole_common哈密顿方程.glsl"

layout(location = 0) out vec4 FragColor;

void main()
{
    vec2 uv = gl_FragCoord.xy / iResolution;
    FragColor = RenderBlackHole(uv, iResolution);
}
```

在本目录运行 / Run from this directory

```powershell
glslc --target-env=vulkan1.2 -fshader-stage=frag -I.. Single.frag -o Single.frag.spv
spirv-val --target-env vulkan1.2 Single.frag.spv
```

`iResolution` 传完整画幅。`TraceRay` 内部会翻转 Y 并按像素和 `iTime` 生成抖动，入口无需再次翻转或添加整帧偏移。`RenderBlackHole` 返回已合成天空的 HDR 颜色，alpha 为 1。显示到普通屏幕前还需处理曝光和色调映射。两份文件中的 `ApplyToneMapping` 当前都直接返回输入。

Pass the full image dimensions. `TraceRay` flips Y internally and computes per-pixel jitter from the coordinates and `iTime`. Avoid a second flip or a frame-wide offset. `RenderBlackHole` returns HDR color including the sky, with alpha set to one. Apply exposure and tone mapping in the display pipeline. Both versions of `ApplyToneMapping` currently return their input unchanged.

### 第一帧的参考参数 / First-frame setup

以下是便于核对坐标的静态相机示例。参数块先清零，再填写下表。相机位于黑洞局部 `(0, 0, 40) Rs`，沿 `-Z` 看向原点，自旋轴朝 `+Y`。先为六个天空槽绑定有效的立方体贴图，可暂时复用同一张有方向标记的贴图。盘纹理槽也应绑定有效资源。

For a coordinate check, zero both blocks, then set the fields below. The camera is at `(0, 0, 40) Rs` looking along `-Z`, with spin along `+Y`. Bind valid cubemaps to all six sky slots. One labeled cubemap can be reused initially. Bind a valid image to the disk texture slot as well.

| 字段 / Field | 示例值 / Example |
| --- | --- |
| `iResolution`, `iFovRadians` | `(1280, 720)`, `1.57079633` |
| `iInverseCamRot` | `mat4(1.0)` |
| `iBlackHoleRelativePosRs` | `(0, 0, -40, 0)` |
| `iBlackHoleRelativeDiskNormal`, `iBlackHoleRelativeDiskTangen` | `(0, 1, 0, 0)`, `(1, 0, 0, 0)` |
| `iBlackHoleMassSol`, `iSpin`, `iQ2` | `10`, `0.3`, `0` |
| `iObserverMode`, `iUniverseSign`, `iInWhichUniverse` | `0`, `+1`, `0` |
| `iQuality`, `iBackShiftMax`, `iBackgroundBrightmut`, `iBlendWeight` | `2`, `1`, `1`, `1` |
| `iInterRadiusRs`, `iOuterRadiusRs`, `iJetBrightmut`, `iDensestarsurfaceR` | `6`, `6`, `0`, `0` |

**只追踪天空。** 表中令盘的内外半径相等，使 `IsAccretionDiskVisible` 直接返回假。`iUseImageDisk`、`iJetBrightmut`、`iDensestarsurfaceR`、`iGrid` 和 `iEnableHeatHaze` 均为 `0`。`iBackShiftMax = 1` 消除背景频移，便于核对方向。

**Sky only.** Equal inner and outer radii make `IsAccretionDiskVisible` return false. Leave the image disk, jets, compact star surface, grid and heat haze off. A sky shift limit of `1` makes it easier to check orientation.

演示中关闭「盘与喷流」会把 `iBrightmut`、`iDarkmut` 和 `iJetBrightmut` 设为零。分离变量版会跳过普通体积读出。只关闭发光时，盘仍可能消光。跨算法测试纯天空时建议使用上表设置。

The demo zeros disk brightness, disk opacity and jet brightness when the disk and jets are disabled. The separated method then skips ordinary volume readout. A dark disk can still absorb light if opacity is nonzero. Use the settings above for sky-only comparisons across both methods.

<a id="bindings"></a>
## 3. Vulkan 资源与参数 / Vulkan bindings and parameters

### 描述符 / Descriptors

| Set | Binding | GLSL | 用途 / Purpose |
| --- | --- | --- | --- |
| 0 | 0 | `GameArgs` | 画幅、水平视场角、时间 / Resolution, horizontal FOV and time |
| 0 | 1 | `BlackHoleArgs` | 相机、时空、材质与开关 / Camera, spacetime, materials and switches |
| 1 | 0 | `texture2D iHistoryTex` | 合成入口读取的上一帧，使用 sampled image，无独立采样器 / Previous frame, sampled image without a sampler |
| 1 | 1, 3, 5 | `samplerCube iBackground0/1/2` | 正宇宙天空 / Universe cubemaps |
| 1 | 2, 4, 6 | `samplerCube iAntiground0/1/2` | 反宇宙天空 / Antiverse cubemaps |
| 1 | 7, 8 | `sampler2D` | 合成入口读取的两张半分辨率图 / Prepass images read by the composite pass |
| 1 | 9 | `sampler2D iImageTexture` | 赤道盘面贴图 / Equatorial disk texture |
| 1 | 10 | `GridPhaseBuffer` | 分离变量双遍版的 `std430` 存储缓冲 / Grid phase SSBO for the two-pass separated method |

`samplerCube` 和 `sampler2D` 使用 combined image sampler。按各阶段实际编译出的资源布局绑定。单遍示例不读取历史帧、预通道图像或网格相位缓存。<br>
Use combined image samplers for `samplerCube` and `sampler2D`. Match the descriptors to the compiled stage. The single-pass example does not read a history image, prepass images or the phase buffer.

### 参数块布局 / Uniform layout

`GameArgs` 依次为 `iResolution`（vec2）、`iFovRadians`、`iTime`、`iGameTime`、`iTimeDelta`、`iTimeRate`（均为 float）。字节偏移依次为 `0, 8, 12, 16, 20, 24`。按 std140 分配 32 字节。两版均未读取最后三个时间字段，保留其布局即可。<br>
`GameArgs` starts with a vec2 followed by five floats at the byte offsets above. Reserve 32 bytes for the std140 block. Keep the last three time fields in the layout even though neither shader reads them.

**切换算法时必须切换 `BlackHoleArgs` 布局。** 分离变量版在 `iU_up` 后插入了 160 字节，后续字段整体移动。直接截取长参数块的前 384 字节会把相机矩阵误读成控制参数。

**Switch the `BlackHoleArgs` layout with the integrator.** The separated version inserts 160 bytes after `iU_up`. Copying the first 384 bytes of the larger block would interpret matrix data as control fields.

| 字节偏移 / Offset in bytes | 哈密顿 / Hamiltonian | 分离变量 / Separated |
| --- | ---: | ---: |
| `iInverseCamRot` | 0 | 0 |
| `iU_up` | 176 | 176 |
| `iCameraView` | — | 192 |
| `iCameraProjection` | — | 256 |
| `iCameraRayFrame` | — | 272 |
| `iCameraRadialFrame` | — | 336 |
| `iCamDataCoordisOutgoing` | 192 | 352 |
| `iBlendWeight` | 380 | 540 |
| 总字节数 / Total | **384** | **544** |

字段顺序见 [GameArgsFields.inc](../../../Program/GameArgsFields.inc) 和 [BlackHoleArgsFields.inc](../../../Program/BlackHoleArgsFields.inc)。[DemoArgs.h](../../../../../BlackHoleDemo/Sources/DemoArgs.h) 用 `NPGS_COMPACT_CAMERA_ARGS` 生成哈密顿版结构。[BuildShaders.py](../../../../../BlackHoleDemo/BuildShaders.py) 逐字段检查名称和偏移。修改接口后应同时检查两种方法的两遍入口。

The field lists above define the CPU layout. `DemoArgs.h` builds the compact Hamiltonian structure with `NPGS_COMPACT_CAMERA_ARGS`. `BuildShaders.py` checks each field name and offset. After an interface change, validate both passes of both methods.

### 积分精度 / Integration quality

**`iQuality` 取正值。数值越大，通常步长越小、步数越多，光路精度越高，帧率越低。** 比较光子环附近的高阶像时，固定相机和 `iTime`，将 `iPrepass` 设为 `0`，再把 `iQuality` 从 `1` 调到 `2`，观察星像的位置和形状是否趋于稳定。

**Use a positive `iQuality`. Higher values generally give smaller steps, more steps, more accurate rays and a lower frame rate.** To check higher-order images near the photon ring, fix the camera and `iTime`, set `iPrepass = 0` and increase `iQuality` from `1` to `2`. Compare the positions and shapes of the star images.

- **哈密顿方程法**随 `iQuality` 增大而缩小几何与受力给出的步长上限，同时收紧自适应误差容限并提高总步数上限。<br>
  **Hamiltonian integration** reduces the step limit set by geometry and force, tightens the adaptive tolerance and raises the step budget.
- **分离变量法**增加径向积分的分段数和球面运动的数值积分步数。多处按 `max(iQuality, 1)` 计算，降到 `1` 以下时这些部分不再减少计算量。球对称情形的解析旋转也不受角向步数影响。<br>
  **Separation of variables** increases the radial panel count and the number of numerical angular steps. Several counts use `max(iQuality, 1)`, so reducing the value below `1` saves no work there. Analytic rotation in spherical symmetry needs no angular steps.

### 光路与背景 / Rays and sky

| 参数 / Uniform | 调节效果 / Effect |
| --- | --- |
| `iWhitehole` | `0` 关闭最大延拓，`1` 允许追踪通向其他宇宙的光线。<br>Set to `1` to follow rays into other universes, `0` to disable the extension. |
| `iGrid` | `1` 叠加彩色参考网格，`0` 关闭。可单独开启，不必打开最大延拓。<br>Set to `1` for the colored grid or `0` to hide it. The grid works with either extension setting. |
| `iPrepass`, `iBlendWeight` | 双遍合成时，`iPrepass = 1` 允许复用半分辨率结果，`0` 逐像素重算。混合权重从 `0` 到 `1`，分别对应全用历史帧到全用当前帧。详见[第 5 节](#passes)。<br>Enable half-resolution reuse with `1` or trace every pixel with `0`. The blend weight ranges from history only (`0`) to current frame only (`1`). |
| `iEnableShadowCulling` | 设为 `1` 可提前剔除落入阴影的光线。要求存在视界、位于正宇宙且网格和最大延拓均关闭。哈密顿版还要求观者模式为 `0` 或 `1`。<br>Set to `1` to cull captured rays early. This requires horizons, the positive sheet, and both grid and extension off. The Hamiltonian version also requires mode `0` or `1`. |
| `iBackShiftMax` | 设 `B ≥ 1`，背景频率比限制在 `[1/B, B]`。亮度乘以该比值的四次方。`B = 1` 消除背景频移，`B = 2` 允许蓝移把亮度提高到 16 倍。<br>Clamp the sky frequency ratio to `[1/B, B]`. Brightness scales with its fourth power. Use `1` for no sky shift or `2` for up to 16× brightening. |
| `iBackgroundBrightmut` | 线性缩放整片天空的亮度。仅蓝移区域过亮时，先调低 `iBackShiftMax`。<br>Scales the whole sky linearly. If only blueshifted regions are too bright, lower `iBackShiftMax` first. |
| `iEnableHeatHaze`, `iHeatHaze` | `iEnableHeatHaze = 1` 在 0 号宇宙的正侧启用热折射。`iHeatHaze` 控制偏折强度，演示初值为 `0.2`，设为 `0` 时没有偏折。<br>Set `iEnableHeatHaze = 1` for refraction on the positive sheet of universe 0. `iHeatHaze` sets the strength. The demo starts at `0.2`, and `0` gives no deflection. |

### 吸积盘与喷流 / Accretion disk and jets

两版都在正质量、正宇宙且沿光路所在的宇宙编号为 3 的倍数时绘制盘和喷流。跨过视界后，先确认光线进入了哪个宇宙。下表用 `g` 表示接收与发射频率之比的绝对值。

Both versions draw the disk and jets for positive mass on the positive sheet in universes numbered in multiples of three. After a horizon crossing, check which universe the ray has entered. Below, `g` denotes the absolute received-to-emitted frequency ratio.

| 参数 / Uniform | 调节效果 / Effect |
| --- | --- |
| `iInterRadiusRs`, `iOuterRadiusRs` | 盘的内、外半径，单位为 `Rs`。增大内半径会扩大中心空洞。<br>Inner and outer radii in `Rs`. Increase the inner radius to enlarge the central opening. |
| `iThinRs`, `iHopper` | 体积盘的基础半厚度和向外张开的斜率。以 `Rs` 计，距自旋轴 `ρ` 处的几何半厚度为 `iThinRs + max(0, (ρ - 3) * iHopper)`。<br>Base half-thickness and flaring slope. For a positive slope, the disk starts to flare at cylindrical radius `3 Rs`. |
| `iAccretionRate`, `iMu` | 吸积率以爱丁顿吸积率为单位。`iMu` 为吸积物质比荷参数。其余参数固定且均为正时，盘温度随两者乘积的四次方根升高。<br>Accretion rate in Eddington units and the material’s specific-charge parameter. For positive inputs, disk temperature scales with the fourth root of their product. |
| `iBrightmut`, `iDarkmut` | 分别控制发光和消光。只把前者设为 `0`，仍可看到盘遮挡背景。<br>Emission and opacity multipliers. A disk with zero emission can still obscure the sky. |
| `iUseImageDisk`, `iImageRotationSpeed` | 非零开关会额外在赤道面采样 `iImageTexture`。旋转角为转速乘以发射时刻，转速单位为弧度每 `Rs/c`，取负值可反转。<br>A nonzero flag adds the equatorial image layer. Its rotation angle is the rate in radians per `Rs/c` times the emission time. Negate the rate to reverse rotation. |
| `iBlackbodyIntensityExponent` | 亮度乘以 `(盘温度 / 峰值温度)^指数`。指数越大，低温区相对越暗。<br>Weights brightness by the disk-to-peak temperature ratio raised to this power. Higher values darken cooler regions relative to the peak. |
| `iRedShiftColorExponent`, `iRedShiftIntensityExponent` | 依次控制频移对色温和亮度的影响。体积盘的色温乘以 `g^色温指数`，亮度乘以 `min(g^亮度指数, 1)`。<br>The volume disk scales apparent temperature by `g^colorExponent` and brightness by `min(g^intensityExponent, 1)`. |
| `iPhotonRingBoost`, `iPhotonRingColorTempBoost` | 按光线在光子壳内累计的转角增强盘的亮度、提高盘的色温。只画天空时两项都无效。<br>Increase disk brightness and color temperature with the angle accumulated in the photon shell. Neither affects a sky-only image. |
| `iBoostRot` | 调整光子环增强效果在顺行和逆行方向上的差异。自旋为零，或上面两项都为零时无效。<br>Adjusts the prograde–retrograde asymmetry of the ring enhancement. It has no effect at zero spin or when both ring boosts are zero. |
| `iJetBrightmut`, `iAccretionRate` | 喷流要求亮度乘数大于 `0` 且吸积率至少为 `0.01`。<br>Jets require a positive brightness multiplier and an accretion rate of at least `0.01`. |
| `iJetRedShiftIntensityExponent`, `iJetShiftMax` | 喷流亮度乘以 `min(g^指数, iJetShiftMax)`。降低上限可压低蓝移端的亮度峰值。<br>Jet brightness scales by `min(g^exponent, iJetShiftMax)`. Lower the cap to reduce peak blueshift brightening. |
| `iReddening`, `iSaturation`, `iJetSaturation` | 正的红化系数使盘和喷流的光穿过吸收层后偏红。后两项分别增强盘和喷流的饱和度，设为 `0` 保留原有色彩。<br>Positive reddening preferentially attenuates blue in absorbing layers. The two saturation controls adjust disk and jet colors separately. Zero leaves saturation unchanged. |

### 致密星表面与偏振 / Compact star surface and polarization

| 参数 / Uniform | 调节效果 / Effect |
| --- | --- |
| `iDensestarsurfaceR`, `iDensestarBrightmut` | 表面半径以 `Rs` 计，`0` 关闭。存在视界时须大于外视界半径。后者缩放表面亮度。<br>Surface radius in `Rs` and brightness multiplier. Use zero radius to disable the surface. With horizons present, place it outside the outer horizon. |
| `iDensestarBlackbodyIntensityExponent` | 表面本征亮度按 `(温度 / 6000 K)^指数` 缩放。<br>Scales intrinsic surface brightness by `(temperature / 6000 K)^exponent`. |
| `iDensestarRedShiftColorExponent`, `iDensestarRedShiftIntensityExponent` | 分别用 `g` 的对应次幂缩放表面色温和亮度。指数设为 `0` 可单独去掉相应的频移效果。<br>Scale apparent surface temperature and brightness by the respective powers of `g`. Set either exponent to `0` to remove that effect. |
| `iPolarization`, `iPolarizationAngle` | `0` 关闭。`1` 用色相表示偏振方向、亮度表示偏振强度。`2` 模拟线偏振片，角度以弧度计。类空观者禁用偏振。<br>`0` off. Mode `1` maps polarization angle to hue and polarized intensity to brightness. Mode `2` applies a linear polarizer at the given angle in radians. Disabled for spacelike observers. |

<a id="camera"></a>
## 4. 坐标与相机 / Coordinates and camera

### 单位与坐标片 / Units and charts

- 长度单位为 `Rs`，时间单位为 `Rs/c`。几何单位下 `M = 1/2`，`a = iSpin/2`，`Q² = iQ2/4`。`iQ2` 已是带符号的无量纲平方量，虚电荷可取负值。`iBlackHoleMassSol` 以太阳质量为单位。当 `iSpin² + iQ2 = 1` 时内外视界重合，大于 `1` 时没有视界。<br>
  Lengths use `Rs` and times use `Rs/c`. The geometric mass is `1/2`. Supply the signed squared charge parameter in `iQ2`, including negative values for imaginary charge. Supply the mass in solar masses. The horizons coincide at `iSpin² + iQ2 = 1` and disappear above that value.
- 四维分量顺序为 `(x, y, z, t)`，号差 `+++-`。自旋沿 Y 轴，`iSpin` 的正负决定旋向，赤道面为 `XZ`。`X` 为事件，`U` 为逆变观者切向量，`P_cov` 为协变光子动量，守恒能量 `E = -P_cov.w`。<br>
  Four-vectors use `(x, y, z, t)` and signature `+++-`. Spin is along Y, with its sense set by the sign of `iSpin`. `X` is the event, `U` the contravariant observer tangent and `P_cov` the photon covector.
- `iBlackHoleTime` 是相机事件的 KS 时刻。光路内部以相机事件为时间原点，材质可用 `iBlackHoleTime + X.w` 求发射时刻。`iTime` 另用于随机采样，复查同一条光线时可固定它。<br>
  `iBlackHoleTime` is the camera’s KS time. The ray carries a relative time offset. Materials add it to the camera time to obtain the emission time. Freeze `iTime` for repeatable jitter.
- `iUniverseSign` 表示空间侧，正宇宙为 `+1`，反宇宙为 `-1`。`iInWhichUniverse` 表示延拓中的宇宙编号。恰在奇环围成的盘面上时，传入 `y ≥ 0` 一侧的符号。`r` 是有符号 BL 半径，不能用 `length(X.xyz)` 代替。<br>
  `iUniverseSign` selects the spatial sheet, while `iInWhichUniverse` identifies the universe in the extension. On the disk inside the ring, supply the sign on the `y ≥ 0` side. The signed BL radius `r` differs from the Euclidean distance.
- 从 `|r| = 100` 到 `B = max(501, iOuterRadiusRs + 1, 2 * iSpin)`，`RadialFade` 将权重 `w` 从 1 降到 0。两版都用 `(2Mr − Q²)w` 和径向长度元 `ds = dr + dw/2`。在 `r = B` 处，内流、外流两张 KS 图的时刻和方位角相同。<br>
  Between `|r| = 100` and `B = max(501, iOuterRadiusRs + 1, 2 * iSpin)`, `RadialFade` decreases the weight `w` from 1 to 0. Both shaders use `(2Mr − Q²)w` and the radial length element `ds = dr + dw/2`. The ingoing and outgoing KS charts agree in time and azimuth at `r = B`.

### 观者模式 / Observer modes

| `iObserverMode` | 输入 / Input | KS 坐标片 / Chart |
| ---: | --- | --- |
| 0 | 静态，保持空间坐标不变 / Static at fixed spatial coordinates | 内流 Ingoing |
| 1 | 由 `GetFreeFallVelocity` 求局部落体四速 / Local free-fall velocity | 内流 Ingoing |
| 2 | `V = (iCameraVelocity.xyz, 1)` | 按输入 / Supplied |
| 3 | `V = (-iCameraVelocity.xyz, 1)` | 按输入 / Supplied |
| -1 | 外传四维标架 / Supplied tetrad | 按输入 / Supplied |

表中“按输入”指 `iCamDataCoordisOutgoing = 0` 选内流，`1` 选外流。位置、时间、速度及标架须属于同一坐标片。模式 `0` 的静态观者在两视界之间位于 II 区。模式 `2`、`3` 即使三速为零也保留指定的坐标片。

For a supplied chart, set `iCamDataCoordisOutgoing` to `0` for ingoing or `1` for outgoing. Use the same chart for position, time, velocity and frame. Mode `0` places a static observer between the horizons in region II. Modes `2` and `3` retain the selected chart even at zero velocity.

在衰减区内，模式 `2`、`3` 仍传 KS 坐标速度，模式 `-1` 仍传按完整 Kerr–Newman 度规输运的标架。着色器将速度或标架换到衰减后的度规下，宿主无需预先换算。

In the transition region, supply KS coordinate velocities for modes `2` and `3`, or a tetrad transported in the full Kerr–Newman metric for mode `-1`. The shader converts these inputs to the local metric with falloff.

**落体标架与测地线输运 / Free fall and geodesic transport**

- `iObserverMode = 1` 在当前事件构造瞬时落体标架。两版的 `GetKSObserverFrame` 都用 KS 主零矢量 `ℓ` 构造辅助正交标架 `E = I − (f/2) ℓ^μ ℓ_ν`。`GetFreeFallVelocity` 给出四速 `U`，再对辅助标架做一次纯洛伦兹变换（boost），将时间轴对齐到 `U`，不附加空间旋转。`geo.f ≤ 0` 时该函数返回归一化的静态四速。<br>
  Mode `1` builds an instantaneous frame at the camera event. Both shaders construct the auxiliary tetrad from the KS principal null vector `ℓ`. A pure Lorentz boost aligns its time axis with the four-velocity returned by `GetFreeFallVelocity`, with no extra spatial rotation. For `geo.f ≤ 0` the function returns the normalized static four-velocity.
- 在独立演示中按 `G` 进入测地线模式时，宿主沿轨迹输运标架，通过 `iObserverMode = -1` 传入着色器。模式 `1` 本身不推进相机位置，也不保留上一帧的姿态。<br>
  Pressing `G` in the demo selects mode `-1`. The host transports the tetrad along the trajectory and supplies it to the shader. Mode `1` alone neither advances the camera nor carries orientation between frames.

**三维输入（0 至 3） / 3D input.** `iBlackHoleRelativePosRs.xyz` 是相机坐标系中从相机指向黑洞的向量。`iInverseCamRot` 将相机方向转到世界轴。`iBlackHoleRelativeDiskNormal` 和 `iBlackHoleRelativeDiskTangen` 分别提供相机系下的局部 Y 轴和 X 轴方向，二者不能平行。着色器正交化两轴、取 `Z = X × Y`，再把相对位置取反并转入黑洞局部系。模式 2、3 的 `iCameraVelocity.xyz` 已经是黑洞局部 KS 坐标三速 `dx/dt`。

Supply the vector **from the camera to the hole** in camera coordinates. `iInverseCamRot` maps camera directions to world axes. The disk normal and tangent specify local Y and X in camera coordinates and must be nonparallel. The shader orthogonalizes them, constructs Z, then negates and rotates the position into the hole’s frame. The coordinate velocity for modes 2 and 3 is already in local KS coordinates.

**四维输入（-1） / 4D input.** 同一位置字段直接填写相机的局部 KS 空间坐标。第 2 节的示例在这里应传 `(0, 0, 40, 0)`，并另行提供标架。基础接口用 `mat4(ie1_up, ie2_up, ie3_up, iU_up)` 按列构造镜头标架。类时观者的前三列是空间轴。类空观者的第三列为类时轴 H，第四列为镜头的类空纵轴。传入前应先核对局部度规下的正交性与符号。盘轴和逆旋转仍用于确定天空的世界方向。

Use the camera’s local KS position directly in the same field. For the example in section 2, supply `(0, 0, 40, 0)` and a separate tetrad. The basic interface takes lens-aligned contravariant columns in the order shown above. For timelike observers the first three are spatial. For spacelike observers the third is timelike H and the fourth is the spacelike lens axis. Check orthogonality and signature in the local metric. The disk axes and inverse camera rotation still orient the sky.

**基础四维接口的接收量 / Receiver projection in the basic 4D interface**

两版都用镜头标架生成光子动量。若镜头已按时间定向或类空分片换向，传入 `iCameraVelocity = vec4(0, 0, E0, s)`。其中 `E0 = −p₀·U` 是中心光线相对实际观者的接收量，`s = U²`，类时取 −1，类空取 +1。类时全屏接收量为 `E0`，类空为 `E0 / cosh(ρ)`。零能接缝上取 `E0 = 0`。若第四列直接传入实际单位 U，令 `iCameraVelocity = vec4(0)`，着色器从标架判断类型，此时类时、类空的 `E0` 分别为 +1、−1。

Both shaders form photon momenta in the lens frame. If the lens has been oriented for the time direction or spacelike sheet, pass `iCameraVelocity = vec4(0, 0, E0, s)`. Here `E0 = −p₀·U` is the central ray’s projection onto the actual observer and `s = U²`. Timelike observers (−1) receive `E0` across the screen. Spacelike observers (+1) receive `E0 / cosh(ρ)`. Set `E0 = 0` at the zero-energy seam. If the fourth column is the actual unit U, pass `vec4(0)` to infer the signature from the frame, with `E0 = +1` for timelike observers and `−1` for spacelike observers.

分离变量版在 `iCameraProjection.w = 0` 时也使用基础接口。非零时，`HasCausalCamera` 启用机身标架、`iCameraView` 和桥接投影。`x` 选择双曲视场，`y` 保存分片系数或时间定向，`z` 为桥接逆洛伦兹因子，`w` 的符号标记机身 U 的模方符号。`abs(w) = 2` 或 `3` 时还需提供 `iCameraRayFrame` 和 `iCameraRadialFrame`。完整上传示例见 [DemoCamera.inl](../../../../../BlackHoleDemo/Sources/DemoCamera.inl)。

The separated version also uses the basic interface when `iCameraProjection.w = 0`. A nonzero value selects the body frame, `iCameraView` and bridge projection. The components encode the hyperbolic lens flag, sheet coefficient or time orientation, inverse bridge Lorentz factor and sign of the body tangent norm. For `abs(w) = 2` or `3`, supply both extra ray and radial frames. See `UploadDemoFrame` for the complete upload sequence.

**近视界的光线初值 / Near-horizon ray data**

类时和类空观者都可以使用这组初值。当 KS 标架分量很大时，先在 CPU 上用双精度处理每根轴 `k`，再按 `(U, e1, e2, e3)` 的列序上传。令 `p = g · k`，`N` 为相机位置在辅助单位球上的方向，`ρ = sqrt(r² + a²)`。

Both timelike and spacelike cameras can use these initial values. For large KS frame components, compute the following quantities in double precision on the CPU for each axis `k`. Upload the columns in `(U, e1, e2, e3)` order. Here `p = g · k`, `N` is the camera direction on the auxiliary unit sphere and `ρ = sqrt(r² + a²)`.

```text
W₀ = (ρ pₓ, r pᵧ, ρ p_z)
W  = W₀ − N (N · W₀)
iCameraRayFrame[j]    = (W, −p_t)
iCameraRadialFrame[j] = ∇r · k.xyz
```

着色器用生成光线的同一组系数组合这四列，得到角向动量、守恒能量和径向导数。这样可以避免从单精度四动量中相减两个大数。独立演示程序在严格 KN 区域内（`|r| < 100`），且标架的最大分量绝对值达到 16 时启用此接口。

The shader combines these columns with the same coefficients used to construct the ray. This gives the angular momentum data, conserved energy and radial derivative without subtracting large terms in single precision. The standalone demo enables this input in the exact KN region (`|r| < 100`) when the largest absolute frame component reaches 16.

独立演示使用 `abs(w) = 3`，还会在 CPU 上用双精度计算有符号 BL 半径与 1/2 的差，把 `float(r − 0.5)` 写入 `iBlackHoleRelativePosRs.w`。极限黑洞的视界就在 `r = 1/2`。靠近视界时，着色器用这个偏移和径向导数判断光线在哪两个转向点之间，避免把束缚光线误判为能逃逸。`abs(w) = 2` 仍从 KS 空间坐标计算半径，无需填写这个分量。

The demo uses `abs(w) = 3`. It subtracts 1/2 from the signed BL radius in double precision on the CPU and writes `float(r − 0.5)` to `iBlackHoleRelativePosRs.w`. Near an extremal horizon at `r = 1/2`, the shader uses this offset and the radial derivative to locate the ray between its turning points. This helps distinguish bound rays from escaping ones. With `abs(w) = 2`, the shader still derives the radius from the KS position and ignores this component.

**视场与分片 / FOV and sheets.** `iFovRadians` 为水平视场角。若宿主提供垂直视场角 `f`，令 `A = width/height`、`t = tan(f/2)`，按下式换算。类空分片由镜头相对实际 U 的方向决定，与内流、外流坐标片及宇宙编号是不同的概念。

The shader expects a horizontal FOV in radians. Convert a vertical FOV `f` using aspect ratio `A` and `t = tan(f/2)`. The spacelike view sheet is set by the lens orientation relative to U, independently of the KS chart and universe index.

```glsl
float horizontal = spacelike ? sinh(A * asinh(t)) : A * t;
float fovRadians = 2.0 * atan(horizontal);
```

<a id="passes"></a>
## 5. 预通道与全分辨率合成 / Prepass and full-resolution composite

两遍必须选择同一种方法。定义 `NPGS_BH_HAMILTON` 或不定义宏时使用哈密顿版，定义 `NPGS_BH_SEPARATED` 时使用分离变量版，同时定义两者会产生编译错误。`GRID_PHASE_WRITE` 和 `GRID_PHASE_READ` 由两个入口自行设置。

Compile both passes with the same method. Use `NPGS_BH_HAMILTON` or neither macro for Hamiltonian integration, or `NPGS_BH_SEPARATED` for separation of variables. Defining both is an error. The entry points set the grid phase macros themselves.

| 项目 / Item | 预通道 / Prepass | 合成 / Composite |
| --- | --- | --- |
| 附件尺寸 / Attachment extent | `max(1, floor(W/2)) × max(1, floor(H/2))` | `W × H` |
| `iResolution` | `(0.5 W, 0.5 H)`，浮点数 / floating point | `(W, H)` |
| 片元位置 / Sample position | `(2x + 0.5, 2y + 0.5)` | `(x + 0.5, y + 0.5)` |
| 输出 / Output | `location 0, 1`，两张 / two RGBA32F | `location 0`，HDR |

**奇数尺寸示例 / Odd dimensions.** 画幅为 `1281 × 721` 时，预通道附件为 `640 × 360`，传入的 `iResolution` 则为 `(640.5, 360.5)`。预通道用两倍分辨率还原完整画幅。边缘缺少插值端点时，`ReadPrepass` 返回 `false`，由合成入口重新追踪。

For `1281 × 721`, allocate `640 × 360` attachments but pass `(640.5, 360.5)`. The prepass doubles that uniform to recover the full dimensions. The composite pass retraces pixels that lack a neighbor at an edge.

### 两张图分别保存什么 / Attachment encoding

| 输出 / Output | 通道 / Channel | 内容 / Contents |
| --- | --- | --- |
| `OutDistortionFlag` → binding 7 | xyz | `EscapeDir * FreqShift`，长度为显示频移 / Vector length encodes the display shift |
| | w | 类时 / timelike `Status`，类空 / spacelike `-(Status + 1)` |
| `OutVolumetric` → binding 8 | rgb | 沿途已累计的辐亮度 / Accumulated radiance before adding the sky |
| | a | 剩余透射率 `T` / Remaining transmittance |

`DecodePrepass` 先恢复观者类型，再解码状态。直接保存 `T` 可保留极微弱的背景透射。`AccumColor.a` 对应 `1 - T`，不能与第二张图的 alpha 混用。

`DecodePrepass` recovers the observer type before decoding status. Storing `T` directly preserves faint transmission. The alpha of `AccumColor` is `1 - T`, the complement of the second attachment’s alpha.

- `FinishRay` 对未逸出且仍有透射的光线使用 `0`，完全不透射时使用 `3`。`DebugColor` 也使用 `3`。这两种状态都不再采样天空。<br>
  `0` denotes a stopped ray with transmission left. `3` denotes an opaque result or a diagnostic color. Neither samples the sky.
- 逸出光线的整数码是 `side + 3 × offset`，正侧 `side = 1`，负侧 `side = 2`。发射与接收投影异号时再加 `0.2`。用 `round(Status)` 恢复整数码，不直接对带小数的值取模。<br>
  For an escaping ray, the integer code is `side + 3 × offset`, with `1` for the positive side and `2` for the negative side. Opposite signs add `0.2`. Round before taking the remainder.
- 例如 `w = -5.2` 表示类空观者，解码为 `Status = 4.2`。整数码 `4 = 1 + 3 × 1`，表示正侧、偏移 1、发射与接收异号。相机编号为 0 时，天空编号为 `mod(0 - 1, 3) = 2`。<br>
  For example, `w = -5.2` decodes to a spacelike observer and `Status = 4.2`. The ray exits on the positive side with offset 1 and opposite projection signs. Camera universe 0 therefore selects sky index 2.

### 复用判定与同步 / Reuse and synchronization

`ReadPrepass` 用 `texelFetch` 读取整数像素。偶数行与偶数列的交点可直接复用。其他像素检查两个或四个端点。状态不同或方向夹角的余弦小于 `0.99` 时重新追踪。允许插值时，插值对象是带频移的方向向量、沿途辐亮度和透射率，状态码保持不变。

`ReadPrepass` fetches integer texels. Even/even pixels reuse an exact sample. Other pixels compare two or four neighbors. Different status codes or a directional cosine below `0.99` trigger a new trace. Interpolation operates on the shift-weighted direction, radiance and transmittance, leaving the status code intact.

- `DEBUG = 6` 需要真实逸出方向，非原采样点重新追踪。哈密顿版开启网格时也如此。<br>
  Mode 6 retraces unsampled pixels for accurate direction derivatives. The Hamiltonian grid uses the same policy.
- 分离变量版的 `GridPhaseRay` 包含一个计数和八个 `GridPhaseHit`。每个交点保存 `U, V, WidthU, WidthV, Tag`，步幅为 `4 + 8 × 20 = 164` 字节。`GridPhaseNeedsTrace` 在交点数或标识不一致、缓存越界、计数溢出或相位范围可能覆盖网格线时要求重追。<br>
  The separated grid stores up to eight tagged hits per coarse ray in a 164-byte record. A mismatch, unavailable record, overflow or possible line crossing forces a retrace.
- 两遍之间须让颜色附件写入对片元采样可见，并将图像切换至可读布局。分离变量版还需同步片元阶段的 SSBO 写入与读取。跨帧复用缓冲前等待前次读取结束。限定缓存大小时按 `maxStorageBufferRange` 取整到完整记录。<br>
  Make attachment writes visible to fragment sampling and transition the images to a readable layout. Synchronize fragment SSBO writes with reads and finish earlier reads before reusing the buffer. Cap the allocation at a whole number of records within `maxStorageBufferRange`.

`iPrepass = 0` 时合成入口逐像素调用 `TraceRay`。当前独立演示仍录制预通道绘制。需要完全省去该绘制时，可直接使用第 2 节的单遍入口。合成入口始终读取 `iHistoryTex`，最后执行 `mix(PrevColor, FinalColor, iBlendWeight)`。演示将权重设为 `1`。自建双遍管线仍需绑定并初始化可读的历史图。

With `iPrepass = 0` the composite pass traces every pixel. The demo still records the prepass draw. Use the single-pass entry in section 2 to omit it entirely. The composite shader always fetches the history image before blending. The demo sets the current-frame weight to `1`. A custom two-pass pipeline still needs a valid, initialized history image.

宿主参考 / Host implementation — [DemoRenderer.inl](../../../../../BlackHoleDemo/Sources/DemoRenderer.inl) · [BlackHoleRenderer.cpp](../../../Program/BlackHoleRenderer.cpp) (`RecordPrepass`, `RecordComposite`)

<a id="code"></a>
## 6. 从一条光线读源码 / Following one ray through the code

从文件末尾的 `RenderBlackHole` 开始，沿着 `TraceRay` 读到 `FinishRay`，最后回到 `CompositeRay`。双遍版将这条调用链拆开，在两者之间保存、恢复 `TraceResult`。下图列出主要函数，分支表示可选路径。

Start at `RenderBlackHole` near the end of either file. Follow `TraceRay` through `FinishRay`, then return to `CompositeRay`. The two-pass version stores and restores `TraceResult` between tracing and compositing. The branches below show alternative paths.

```text
TraceRay
  ComputeGeometryScalars → GetKSObserverFrame
  CameraViewDirection → GetInitialMomentum
  ├─ Hamiltonian
  │    StepGeodesicAdaptive → StepGeodesicRK4_Optimized
  │    ImageDiskColor / DensestarColor
  └─ Separated
       SeparatedFullEndpoint
       ├─ ReadMedia → ShadeMediaSegment → ImageAt
       ├─ ReadDenseSurface → DenseSurfaceAt
       ├─ DrawGridRadiusRange
       ├─ SharedCursorBegin → SharedCursorNext
       └─ BeginNearVolume → StepNearVolume
  DiskColor / JetColor / GridColorSimple
  FinishRay → TraceResult

CompositeRay
  SampleBackground → RGB transmission → SpacelikeDisplayColor
```

### 相机与光子初值 / Camera and photon initialization

`ComputeGeometryScalars` 在相机处求有符号半径和 KS 度规所需的几何量。`GetKSObserverFrame` 处理三维输入时用 KS 主零矢量构造辅助标架，按观者切向量的模方区分类时、类空。静态模式在内外静界面之间为类空。自旋非零时，`r = 0` 的盘内点与 `Σ = 0` 的奇环须区别处理。

`ComputeGeometryScalars` evaluates the signed radius and local KS geometry. `GetKSObserverFrame` uses the KS principal null vector to build the auxiliary frame for 3D input and classifies the observer by the norm of its tangent. A static observer is spacelike between the static limits. For nonzero spin, interior points of the `r = 0` disk are distinct from the singular ring at `Σ = 0`.

`CameraViewDirection` 在类时模式下使用针孔投影，在类空模式下使用双曲视场。`GetInitialMomentum` 生成 `P_cov` 并记下接收量 `-P_mu U^mu`。类空观者的接收量是沿 U 的动量投影，可能为负。`GetSpacelikeMomentum` 将共同尺度保留在光子动量和接收量中，避免在分片接缝处除以零。

`CameraViewDirection` selects a pinhole or hyperbolic projection. `GetInitialMomentum` returns the photon covector and records the receiver projection. For a spacelike observer this is a signed momentum component along U. `GetSpacelikeMomentum` keeps a common scale in the photon momentum and receiver projection to avoid division by zero at the seam.

### 哈密顿方程法 / Hamiltonian integration

以 `X` 和 `P_cov` 为状态，沿光路反向推进。`GetDerivativesAnalytic` 计算哈密顿方程的导数。`StepGeodesicRK4_Optimized` 完成一步，`ApplyHamiltonianCorrection` 修正端点动量。`StepGeodesicAdaptive` 比较第四级导数与实际端点导数，结合到奇环的距离估计下一步步长。当前步直接保留。

The state consists of position and covariant momentum. `GetDerivativesAnalytic` evaluates Hamilton’s equations. The RK4 step corrects the endpoint momentum. The adaptive controller compares the fourth stage with the endpoint derivative and accounts for the distance to the ring to predict the next step. It accepts the current step without retrying it.

主循环保留相邻两个端点，供材质求交和采样。检查内流、外流 KS 换系时可搜索 `transformKerrSchild_YSpin`，同时跟踪事件、协变动量和空间侧。<br>
The main loop retains successive endpoints for intersections and material sampling. Follow `transformKerrSchild_YSpin` to inspect how chart changes affect the event and covector, and track the spatial sheet separately.

### 分离变量法 / Separation of variables

`InitializeSeparatedRay` 从初值建立径向和球面运动。采用 Mino 参数 `γ`，满足 `dλ = Σ dγ`。径向积分确定各段的 Mino 时长并累计拖拽相位。球面运动以单位向量 `N` 和 `W = dN/dγ` 表示。读出空间位置时，需要在同一 `γ` 上合并两部分结果。

`InitializeSeparatedRay` prepares radial and angular motion in Mino time `γ`. Radial integration supplies each interval’s duration and accumulated frame-dragging phase. The angular state uses the unit vector `N` and its derivative `W`. Both solutions must be evaluated at the same `γ` to reconstruct a point.

| 要研究的路径 / Path | 源码入口 / Where to look |
| --- | --- |
| 纯天空 / Sky only | `SeparatedFullEndpoint` 求出口或终止状态。只需终点时可直接进入 `FinishRay`。<br>Resolve escape or termination and finish without reconstructing intermediate positions. |
| 径向转向与临界轨道 / Turning points | `NearRayRootBounds`、`NearRaySegment`、`FarRaySegment` 处理根和分段积分。`PairAdd`、`PairMul` 等保留易相消计算的低位。<br>Inspect the radial roots, segment integrals and compensated arithmetic. |
| 盘与喷流 / Disk and jets | `StreamBegin`、`StreamRecord` 记录径向前缀。`ReadMedia` 复用球面整步，`StreamMaterialPoint` 与 `StreamMaterialCovector` 在段内读取事件和协变动量。<br>Partial radial integrals and the shared angular steps define a local curve for sampling events and covectors. |
| 致密星表面 / Compact star surface | `SurfaceEnd` 将单调径向段截到星面。`DenseSurfaceAt` 用能量、轴向角动量和命中纬度求发射频率。<br>`SurfaceEnd` ends the radial leg at the surface. `DenseSurfaceAt` computes the emitted frequency from the conserved energy, axial angular momentum and latitude. |
| 图片盘 / Image disk | `ImageCrossing` 在体积采样曲线上求赤道交点。`ShadeMediaSegment` 依次合成前方体积、图片和后方体积。<br>`ImageCrossing` intersects the volume sampling curve with the equatorial plane. `ShadeMediaSegment` composites the front volume, image and remaining volume in that order. |
| 网格与材质 / Grid with materials | `ReadMedia` 按 Mino 时依次读出网格交点和体积段。在同一径向支和坐标图内，交点将所在段分成两段，前后沿用同一份透射率。<br>`ReadMedia` merges grid hits and volume intervals in Mino time. A hit splits its interval on the same radial leg and chart. Both parts share the accumulated transmission. |
| 仅网格 / Grid only | `BeginGridRadiusQueries` 登记半径，`DrawGridRadiusRange` 依次绘制命中的网格。<br>`BeginGridRadiusQueries` registers the radii and `DrawGridRadiusRange` draws the intersections in ray order. |
| 后备路径 / Fallback | 未使用共享光段计划且仍需追踪时，进入 `BeginNearVolume`、`StepNearVolume`。<br>Rays that still require tracing without an active shared plan use the near-volume stepper. |

### 沿途辐射与背景 / Radiance and background

从 `TraceRay` 进入 `DiskColor` 可找到两版实际使用的体积盘。打开图片盘后，哈密顿版用 `ImageDiskColor`，分离变量版用 `ImageAt`。`GetWalkerPenrose` 提供偏振参考量。`AddLayer` 从近到远合成各层，前层的透射率决定后层还有多少光能到达相机。

Follow `TraceRay` into `DiskColor` for the active volume disk. With the image disk enabled, the Hamiltonian method calls `ImageDiskColor` and the separated method calls `ImageAt`. `GetWalkerPenrose` supplies the polarization reference. `AddLayer` composites layers from near to far, weighting each contribution by the transmission through the layers in front of it.

```glsl
radiance += transmission * emission;
transmission *= 1.0 - clamp(opacity, 0.0, 1.0);
```

1. `CameraFrequencyRatio` 使用接收与发射投影之比的绝对值。`ApplyEmissionSign` 和 `SampleBackground` 另行判断符号。投影异号时，`iWhitehole` 开启则色相反转，关闭则不显示该贡献。<br>
   Frequency shifts use the absolute ratio. Opposite signs select the complementary hue with maximal extension enabled and suppress that contribution otherwise.
2. `SampleBackground` 按 `mod(iInWhichUniverse - offset, 3)` 选天空编号。负质量时还会交换正、反天空组。背景的光谱和四次方亮度共用限幅后的频移。<br>
   The sky index cycles modulo three. Negative mass swaps the two cubemap sets. The spectrum and fourth-power brightness use the same clamped sky shift.
3. `CompositeRay` 以 `(T, T^1.6, T^2.5)` 分通道衰减背景，再加到沿途辐射上。类空观者最后由 `SpacelikeDisplayColor` 将合成颜色的 HSV 色相逆时针旋转 90°，灰色保持不变。<br>
   Apply the three transmittance factors to the sky and add it to the accumulated radiance. For spacelike observers, the final HSV hue rotates 90° counterclockwise. Grays remain unchanged.

<a id="debug"></a>
## 7. 调试与已知局限 / Debugging and limitations

| `iDEBUG` | 观察内容 / Interpretation |
| ---: | --- |
| 0 | 正常渲染 / Normal rendering |
| 1 | 青色表示达到终止半径或被捕获，暗绿表示步数耗尽，亮绿表示阴影剔除，品红表示径向转向次数超限。热折射开启时还会叠加扰动信息。<br>Cyan marks termination or capture, dark green an exhausted step budget, brighter green shadow culling and magenta too many radial turns. Heat haze adds its own diagnostics. |
| 2 | 初始光子动量与类光约束，通道含义见下文。<br>Initial photon momentum and null check. See the channel guide below. |
| 3 | 步数从少到多由蓝转红。哈密顿版按 `步数 / MaxStep` 着色，分离变量版用 `步数 / (步数 + 128)`，其中端点路径统计角向步数。两版同色不代表步数相同。<br>Blue to red indicates increasing work. Hamiltonian uses `steps / MaxStep`, separated uses `steps / (steps + 128)` and counts angular steps on its endpoint path. The scales differ. |
| 4 | 红色表示蓝移，蓝色表示红移。用对数刻度，`iBackShiftMax = 1` 时全部取中间色。<br>Red indicates blueshift and blue indicates redshift on a log scale. A limit of `1` gives the midpoint color for all escaping rays. |
| 5 | 致密星表面的八分区与棋盘格，需命中启用的表面。<br>Octants and checkerboard on a visible compact star surface. |
| 6 | 在 `gl_FragCoord.y > iResolution.y / 2` 的半屏将背景乘以屏幕与天空立体角之比，另一半保留原亮度。<br>Only the half with larger fragment Y multiplies sky brightness by the screen-to-sky solid angle ratio. |

表中颜色均指类空观者的 90° 色相旋转之前的颜色。`DEBUG = 1` 的诊断色会和沿途辐射叠加，辨认终止原因时建议先关闭盘与喷流。<br>
The colors above precede the 90° hue rotation for spacelike observers. Turn off the disk and jets to see the termination colors in mode `1` without their radiance mixed in.

**如何读 `DEBUG = 2` / Reading the initial momentum**

在 `DebugInitialMomentum` 的原始输出中，R 为 `1` 表示通过类光约束检查。普通类时标架的 G、B 是局部单位动量方向的 x、y 分量从 `[-1, 1]` 映射到 `[0, 1]` 的结果。类空观者或分离变量版启用 `HasCausalCamera()` 时，G 为 `1` 表示接收量为负，B 为 `min(1, abs(接收量))`。类空画面在合成时还会旋转色相，需在 `CompositeRay` 转色前读取原始通道。

In the raw output of `DebugInitialMomentum`, R is `1` when the null check passes. For a basic timelike frame, G and B encode the local unit momentum’s x and y components remapped to `[0, 1]`. For a spacelike observer or the separated shader’s `HasCausalCamera()` path, G is `1` for a negative receiver projection and B is its absolute value capped at `1`. Inspect these channels before `CompositeRay` rotates the hue for a spacelike view.

**排查顺序 / Troubleshooting**

- **整个画面异常 / Invalid image.** 先检查参数块大小、`iResolution`、相机位置的正负号和盘轴。固定 `iTime`，关闭预通道复用，再用 `DEBUG = 2` 检查初始动量。<br>
  Check the uniform layout, resolution, position sign and disk axes. Freeze jitter, disable prepass reuse and inspect initial momentum in mode 2.
- **网格附近漏光或断线 / Grid artifacts.** 比较 `Prepass = 0/1`。只在双遍复用时出现的差异，先检查全、半画幅的对应关系、透射率、状态码和相位缓冲同步。<br>
  Compare direct tracing with prepass reuse. Check extents, transmission, status encoding and buffer synchronization first.
- **体积耗时 / Volume cost.** 分别检查纯天空、仅网格、仅体积以及网格与体积同时开启的结果。步数图只显示球面运动的积分步数，无法计入曲线读出、噪声和逐样点合成。<br>
  Check the sky, the grid, the volume and their combination separately. The angular step heatmap excludes curve reconstruction, noise and per-sample compositing.
- **强场误差 / Strong-field errors.** 哈密顿版在内视界附近、掠过奇环、极端 Kerr 顺行光子轨道、反复穿越视界的束缚光路及虚电荷等特殊情况下可能出现较大误差。详见[算法说明与已知问题](../BlackHole_common.glsl)。<br>
  The Hamiltonian method can lose accuracy near the inner horizon, for grazing or bound rays, near the extremal prograde photon orbit and for imaginary charge. See the [method notes](../BlackHole_common.glsl).
