// 仅两种正式单洞实现；相机与天空在传播核心之外。
#define NPGS_BH_DISPLAY_ONLY
#if defined(NPGS_BH_SEPARATED) && defined(NPGS_BH_HAMILTON)
#error Select exactly one single black hole method
#elif defined(NPGS_BH_SEPARATED)
#include "BlackHole/SingleSeparated.glsl"
#else
#ifndef NPGS_BH_HAMILTON
#define NPGS_BH_HAMILTON
#endif
#include "BlackHole/SingleHamilton.glsl"
#endif

#include "BlackHoleSingleCamera.glsl"
