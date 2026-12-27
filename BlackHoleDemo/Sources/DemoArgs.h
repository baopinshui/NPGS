#pragma once

// 哈密顿单文件的参数表不含世界相机附加的投影、光学标架和径向导数。
struct FViewerArgs
{
#define BLACK_HOLE_ARG(Type, Name) Type Name;
#define NPGS_COMPACT_CAMERA_ARGS
#include "BlackHoleArgsFields.inc"
#undef NPGS_COMPACT_CAMERA_ARGS
#undef BLACK_HOLE_ARG
};
static_assert(offsetof(FViewerArgs, iCamDataCoordisOutgoing) == 192);
static_assert(sizeof(FViewerArgs) == 384);
static_assert(sizeof(FBlackHoleArgs) == 544);
