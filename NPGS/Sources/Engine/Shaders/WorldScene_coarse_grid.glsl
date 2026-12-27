#include "Common/WorldCriticalFrame.h"
layout(std430, set = 1, binding = 44) buffer WorldCoarseCellBuffer
{
    WorldCriticalFrame CameraCriticalFrame;
    uint CoarseCellAccepted[];
};

// Only traced anchors can enter a stencil. Adjacent rejected cells can require
// the preceding sample from either axis, including across a parent boundary.
bool WorldNeedsChildTrace(uvec2 pixel, uint index, uint stride, uint parent,
    uint parentIndex, uint childBase, uvec2 size, uvec2 cell, uint width)
{
    uvec2 offset=uvec2(pixel)%parent;
    if(all(equal(offset,uvec2(0))))
    {
        Coarse[childBase+index]=Coarse[parentIndex];
        return false;
    }
    // A rejected child reads one preceding grid sample per axis.
    // Its far corner also needs both edge predecessors for the quadratic.
    bool needed=CoarseCellAccepted[parentIndex]==0u;
    bool left=offset.x==0u && cell.x>0u;
    bool above=offset.y==0u && cell.y>0u;
    bool right=offset.x+stride>=parent && (cell.x+1u)*parent<size.x;
    bool below=offset.y+stride>=parent && (cell.y+1u)*parent<size.y;
    if(left) needed=needed || CoarseCellAccepted[parentIndex-1u]==0u;
    if(above) needed=needed || CoarseCellAccepted[parentIndex-width]==0u;
    if(right) needed=needed || CoarseCellAccepted[parentIndex+1u]==0u;
    if(below) needed=needed || CoarseCellAccepted[parentIndex+width]==0u;
    if(right && above) needed=needed || CoarseCellAccepted[parentIndex+1u-width]==0u;
    if(below && left) needed=needed || CoarseCellAccepted[parentIndex+width-1u]==0u;
    if(!needed)
    {
        Coarse[childBase+index].Route=ivec4(-1,0,0,256);
        return false;
    }
    return true;
}
