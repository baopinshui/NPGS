/*
================================================================================
黑洞光线追踪着色器
Black Hole Ray Tracing Shaders
================================================================================

[ 单文件版本 / Standalone Shaders ]

如果你是通过旧链接找到这里的，两个单文件版本都在下面的目录中。
If you followed an old link to this file, you can find both standalone shaders here.

NPGS/Sources/Engine/Shaders/新黑洞单文件/
https://github.com/baopinshui/NPGS/tree/master/NPGS/Sources/Engine/Shaders/新黑洞单文件

    BlackHole_common哈密顿方程.glsl    哈密顿方程法 / Hamiltonian method
    BlackHole_common分离变量.glsl      分离变量法   / Separation of variables

NPGS 重构后，正式版改用了模块化的着色器。我会继续维护这两个单文件版本。
NPGS now uses modular shaders. I will continue to maintain both standalone versions.

两个版本的相机都已支持类空观者，因此也能呈现内外静界面之间静态观者的视野。
Both versions support spacelike observers. You can now see the sky from a
fixed position even between the inner and outer static limits.

--------------------------------------------------------------------------------

[ 哈密顿方程法的已知问题 / Known Issues with the Hamiltonian Method ]

1. 对于角动量接近临界值的光线，内流和外流 Kerr–Schild 坐标下的积分都可能
   在内视界附近失去数值稳定性，画面中会出现黑线。
   For rays with near-critical angular momentum, integration can become unstable
   near the inner horizon in both ingoing and outgoing Kerr–Schild coordinates.
   This can produce black lines in the image.

2. 当内视界半径很小时，来自白洞的光线可能在极靠近奇环处折返。此时积分容易
   失稳，导致画面出现杂色。掠过奇环的光线也可能遇到同样的问题。
   When the inner horizon is very small, rays from the white hole can turn
   around so close to the ring singularity that numerical errors produce
   speckled artifacts. Rays that graze the ring can suffer the same problem.

3. 在极端 Kerr 黑洞的顺行光子轨道附近，光线可能在离开轨道前就耗尽积分步数。
   Near the prograde photon orbit of an extremal Kerr black hole, a ray can
   exhaust the available integration steps before it escapes the orbit.

4. 对于反复穿越视界的束缚光线，守恒量的数值漂移会使画面中黑色月牙的边缘扭曲。
   For bound rays that repeatedly cross the horizons, numerical drift in the
   constants of motion can distort the edge of the black crescent.

5. 在虚电荷等特殊情况下，哈密顿方程法的数值误差较大。
   Numerical errors in the Hamiltonian method are larger in special cases
   such as those involving imaginary charge.

--------------------------------------------------------------------------------

[ 分离变量法的优势与局限 / Strengths and Limitations of Separation of Variables ]

为了解决这些问题，我又写了一个基于分离变量法的积分器。在只追踪光路、绘制
背景天空时，精度和帧率都能有数量级的提升。以极端 Kerr 黑洞的顺行光子轨道
附近为例，即使光线绕行数千圈乃至数万圈，仍能以流畅的帧率显示对应的高阶像。
I wrote a second integrator using separation of variables to address these issues.
When tracing rays to the background sky alone, both accuracy and frame rate can
improve by orders of magnitude. Near the prograde photon orbit of an extremal
Kerr black hole, it can render higher-order images at interactive frame rates
even when the rays circle the black hole thousands or tens of thousands of times.

哈密顿方程法在每一步直接更新光线的位置和动量。分离变量版则先完成径向积分，
由此得到的 Mino 时长决定了接下来要在球面上积分多久。若只绘制背景天空，
只需在光路出口将球面运动的结果与径向积分中累计的拖拽相位合成一次。
The Hamiltonian integrator updates the ray's position and momentum at each step.
The separated integrator first solves the radial motion to determine how far
to advance the motion on the sphere in Mino time. For the background sky, we
only need to combine the angular solution with the accumulated frame-dragging
phase once, at the exit point.

渲染吸积盘时，每个采样点都要在同一 Mino 时刻读出径向和球面运动的结果，
再结合截至该点的拖拽相位还原空间位置。反复重建位置会使帧率大幅下降。
For the accretion disk, each sample requires evaluating both solutions at the
same Mino time and applying the frame-dragging phase accumulated up to that
point. Reconstructing the ray's position this often substantially reduces
the frame rate.

--------------------------------------------------------------------------------

[ NPGS 正式版源码 / Shaders Used by NPGS ]

以下路径均相对于 NPGS/Sources/Engine/Shaders/。
All paths below are relative to NPGS/Sources/Engine/Shaders/.

    单黑洞 · 哈密顿方程法 / Single black hole · Hamiltonian method
        BlackHole/SingleHamilton.glsl
        WorldScene_transport.glsl

    单黑洞 · 分离变量法 / Single black hole · Separation of variables
        BlackHole/SingleSeparated.glsl
        WorldScene_separated.frag.glsl

    双黑洞 / Binary black holes
        BlackHole/Binary.glsl
        WorldScene_binary.glsl

================================================================================
*/
