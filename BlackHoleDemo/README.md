# 单黑洞演示 / Black Hole Demo

启动后直接进入单黑洞场景。用设置面板的第一个滑条在 **0 哈密顿方程** 和 **1 分离变量** 之间切换，也可以在「世界场景」中选择「单文件着色器」。切换时保留相机位置、黑洞和吸积盘参数。

The demo opens directly in a single black hole scene. Use the first slider in Settings or the shader selector in the world panel to switch between **0 Hamiltonian** and **1 Separation of variables** without resetting the camera, black hole or disk.

## 相机 / Camera

| 按键 / Input | 操作 / Action |
| --- | --- |
| 鼠标拖动 / Drag | 绕转或改变视线 / Orbit or look around |
| `T` | 在绕转和自由模式间切换 / Switch between orbit and free flight |
| `W` `S` / `A` `D` / `R` `F` | 自由模式下前后、左右、上下移动 / Move forward and back, sideways, up and down in free flight |
| `Q` `E` | 滚转 / Roll |
| `G` | 进入或退出测地线模式 / Toggle geodesic motion |
| `H` | 显示或隐藏界面与鼠标 / Toggle the interface and cursor |
| `O` | 轮换吸积盘贴图并返回体积盘 / Cycle disk textures and return to the volumetric disk |

## 观察与比较 / Comparing the two methods

- **Whitehole** 默认关闭。调到 `1` 后开启最大延拓。 / Set to `1` to enable maximal extension. The default is `0`.
- **InWhichUniverse** 开启最大延拓后选择 0、1 或 2 号宇宙。关闭延拓会把编号归零。 / Select universe 0, 1 or 2 with maximal extension enabled. Disabling it resets the index to 0.
- **Grid** 调到 `1` 显示彩色参考网格。 / Set to `1` to display the colored reference grid.
- **Prepass** 控制低分辨率预计算。比较逐像素光路时可将它调到 `0`。 / Disable the low-resolution prepass with `0` for a per-pixel comparison.
- **EnableHeatHaze** 开启热折射，**HeatHaze** 调节强度，初值为 `0.2`。 / Enable heat haze and adjust its strength with **HeatHaze**. The initial strength is `0.2`.
- **BackShiftMax** 限制背景频移的显示范围。 / Limit the displayed frequency shift of the background sky.

想观察高阶像，可以先关掉「盘与喷流」，比较两种方法下的背景天空，再打开吸积盘观察性能变化。[算法说明](../NPGS/Sources/Engine/Shaders/BlackHole_common.glsl)列出了两种积分器的适用范围和已知问题。

To examine higher-order images, disable the disk and jets, compare the sky with both methods, then enable the disk to see the performance cost. See the [method notes](../NPGS/Sources/Engine/Shaders/BlackHole_common.glsl) for numerical limitations.

## 生成与运行 / Build and run

按[根目录说明](../README.md)安装依赖。打开 `NPGS.sln`，选择 **Release | x64**，将 **BlackHoleDemo** 设为启动项目。也可以在 VS 开发者终端中从仓库根目录单独生成。

Install the [prerequisites](../README.md). Select **BlackHoleDemo** as the startup project in `NPGS.sln` with **Release | x64**, or run these commands from the repository root in a Visual Studio Developer PowerShell.

```powershell
msbuild BlackHoleDemo/BlackHoleDemo.vcxproj /p:Configuration=Release /p:Platform=x64
./BlackHoleDemo/bin/x64/Release/BlackHoleDemo.exe
```

只修改了[单文件着色器](../NPGS/Sources/Engine/Shaders/新黑洞单文件/)时，退出演示后运行下列命令并重新启动。它会重新编译两种方法各自的预计算、合成着色器以及演示显示着色器，并校验参数布局。

After editing just the [standalone GLSL files](../NPGS/Sources/Engine/Shaders/新黑洞单文件/), close the demo, run the following command and restart. It rebuilds both prepass/composite pairs and the display shader, and checks the parameter layouts.

```powershell
python BlackHoleDemo/BuildShaders.py --shaders-only
```

演示和正式版共用引擎源码与资源。单文件相机转换和管线绑定在 [Sources](Sources/) 中。移动程序时请一并复制 EXE、同目录的 DLL 和完整的 `Assets/` 文件夹。缓存和日志会在运行时重新生成。

The demo shares engine sources and assets with NPGS. Its camera conversion and pipeline bindings are in [Sources](Sources/). To move the demo, keep the executable, its DLLs and the entire `Assets/` directory together. Caches and logs are generated locally.
