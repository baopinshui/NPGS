#include "Application.h"
#include <cmath>
#include <iostream>
#include "Engine/Core/Math/NumericConstants.h"

namespace Npgs
{
namespace SysSpa = System::Spatial;
void FApplication::ProcessInput()
{
    if (_World.Enabled)
    {
        ProcessWorldInput();
    }

    // 1. 获取状态 & UI 阻挡判断

    ImGuiIO& io = ImGui::GetIO();
    auto& ui_ctx = Npgs::System::UI::UIContext::Get();

    const double ViewFov = _World.Enabled ? _World.Fov : _FreeCamera->GetFov();
    const double LookScale = std::min(1.0, ViewFov / 10.0);
    bool bMouseBlocked = io.WantCaptureMouse;
    bool bKeyboardBlocked = io.WantCaptureKeyboard || (ui_ctx.m_focused_element != nullptr);

    if (bKeyboardBlocked && _bGeodesicMode)
        std::fill(std::begin(_Geodesic.ProperAcceleration), std::end(_Geodesic.ProperAcceleration), 0.0);

    // 2. 获取当前鼠标位置

    double currX, currY;
    glfwGetCursorPos(_Window, &currX, &currY);

    // 3. 处理中键：平滑归零摆头 (新增)

    bool isMiddleDown = glfwGetMouseButton(_Window, GLFW_MOUSE_BUTTON_MIDDLE) == GLFW_PRESS;
    if (isMiddleDown && !bMouseBlocked)
    {
        if (_bGeodesicMode && _Geodesic.UsesSpacelikeView())
        { if (!_Geodesic.BridgeActive) _Geodesic.ResetSpacelikeView(_Geodesic.SpacelikeChart); }
        else _FreeCamera->ResetSway();
    }

    // 4. 处理左键：绕轨道旋转中心 (原有逻辑)

    bool isLeftDown = io.MouseDown[ImGuiMouseButton_Left];

    if (_LeftFrameCooldown > 0)
    {
        _LeftFrameCooldown--;
    }

    if (_bLeftMousePressedInWorld && std::hypot(currX - _DragStartX, currY - _DragStartY)
        >= io.MouseDragThreshold)
        _LeftDragExceeded = true;

    // [Case A]: 刚按下左键 (Rising Edge)
    if (isLeftDown && !_WasLeftDown)
    {
        if (!bMouseBlocked && _LeftFrameCooldown == 0)
        {
            _bLeftMousePressedInWorld = true;
            _LeftDragExceeded = false;
            _LeftWasDoubleClick = ImGui::IsMouseDoubleClicked(ImGuiMouseButton_Left);
            _DragStartX = currX;
            _DragStartY = currY;

            _bIsDraggingInWorld = true;
            glfwSetInputMode(_Window, GLFW_CURSOR, GLFW_CURSOR_DISABLED);
            _bFirstMouse = true;
        }
    }
    // [Case B]: 刚松开左键 (Falling Edge)
    else if (!isLeftDown && _WasLeftDown)
    {
        if (_bLeftMousePressedInWorld)
        {
            if (_World.Enabled && !_bHideUIAndMouse && !_LeftDragExceeded && !_LeftWasDoubleClick)
                SelectWorldTarget(_DragStartX, _DragStartY);
            _bLeftMousePressedInWorld = false;
            _bIsDraggingInWorld = false;

            // 仅当右键没有在拖动时才恢复鼠标显示，防止左右键冲突
            if (!_bIsDraggingRightInWorld && !_bHideUIAndMouse)
            {
                glfwSetInputMode(_Window, GLFW_CURSOR, GLFW_CURSOR_NORMAL);
            }

            glfwSetCursorPos(_Window, _DragStartX, _DragStartY);
            io.MousePos = ImVec2((float)_DragStartX, (float)_DragStartY);

            _LeftFrameCooldown = 3;
        }
    }
    // [Case C]: 持续按住并拖动
    else if (_bLeftMousePressedInWorld && _bIsDraggingInWorld && _LeftFrameCooldown == 0)
    {
        if (_bFirstMouse)
        {
            _LastX = currX;
            _LastY = currY;
            _bFirstMouse = false;
        }
        else
        {
            double deltaX = (currX - _LastX) * LookScale;
            double deltaY = (currY - _LastY) * LookScale;

            _LastX = currX;
            _LastY = currY;

            if (deltaX != 0.0 || deltaY != 0.0)
            {
                if (_bGeodesicMode && _Geodesic.UsesSpacelikeView())
                {
                    int width, height;
                    glfwGetWindowSize(_Window, &width, &height);
                    double sensitivity=(_Geodesic.SpacelikeMode==0?6.283185307179586:2.2)/std::max(width,1);
                    _Geodesic.LookSpacelike(sensitivity*deltaX,-sensitivity*deltaY);
                }
                else if (!_bGeodesicMode || !_Geodesic.BridgeActive) _FreeCamera->ProcessMouseMovement(deltaX, deltaY);
            }
        }
    }

    // 5. 处理右键：摄像机摆头 (新增逻辑，与左键高度对称)

    bool isRightDown = io.MouseDown[ImGuiMouseButton_Right];

    if (_RightFrameCooldown > 0)
    {
        _RightFrameCooldown--;
    }

    if (_bRightMousePressedInWorld && std::hypot(currX - _DragRightStartX, currY - _DragRightStartY)
        >= io.MouseDragThreshold)
        _RightDragExceeded = true;

    // [Case A]: 刚按下右键 (Rising Edge)
    if (isRightDown && !_WasRightDown)
    {
        if (!bMouseBlocked && _RightFrameCooldown == 0)
        {
            _bRightMousePressedInWorld = true;
            _RightDragExceeded = false;
            _DragRightStartX = currX;
            _DragRightStartY = currY;

            _bIsDraggingRightInWorld = true;
            glfwSetInputMode(_Window, GLFW_CURSOR, GLFW_CURSOR_DISABLED);
            _bFirstMouseRight = true;
        }
    }
    // [Case B]: 刚松开右键 (Falling Edge)
    else if (!isRightDown && _WasRightDown)
    {
        if (_bRightMousePressedInWorld)
        {
            bool ClickedObject = _World.Enabled && !_bHideUIAndMouse
                && !_RightDragExceeded;
            if (ClickedObject) InspectWorldTarget(_DragRightStartX, _DragRightStartY);

            _bRightMousePressedInWorld = false;
            _bIsDraggingRightInWorld = false;

            // 仅当左键没有在拖动时才恢复鼠标显示
            if (!_bIsDraggingInWorld && !_bHideUIAndMouse)
            {
                glfwSetInputMode(_Window, GLFW_CURSOR, GLFW_CURSOR_NORMAL);
            }

            glfwSetCursorPos(_Window, _DragRightStartX, _DragRightStartY);
            io.MousePos = ImVec2((float)_DragRightStartX, (float)_DragRightStartY);

            _RightFrameCooldown = 3;
        }
    }
    // [Case C]: 右键持续按住并拖动
    else if (_bRightMousePressedInWorld && _bIsDraggingRightInWorld && _RightFrameCooldown == 0)
    {
        if (_bFirstMouseRight)
        {
            _LastRightX = currX;
            _LastRightY = currY;
            _bFirstMouseRight = false;
        }
        else
        {
            double deltaX = (currX - _LastRightX) * LookScale;
            double deltaY = (currY - _LastRightY) * LookScale;

            _LastRightX = currX;
            _LastRightY = currY;

            if (deltaX != 0.0 || deltaY != 0.0)
            {
                // 调用新增的摆头处理函数
                if (_bGeodesicMode && _Geodesic.UsesSpacelikeView())
                {
                    int width, height;
                    glfwGetWindowSize(_Window, &width, &height);
                    double sensitivity=(_Geodesic.SpacelikeMode==0?6.283185307179586:2.2)/std::max(width,1);
                    _Geodesic.LookSpacelike(sensitivity*deltaX,-sensitivity*deltaY);
                }
                else if (!_bGeodesicMode || !_Geodesic.BridgeActive) _FreeCamera->ProcessSwayMovement(deltaX, deltaY);
            }
        }
    }

    // 更新鼠标按键历史状态
    _WasLeftDown = isLeftDown;
    _WasRightDown = isRightDown;

    // 6. 处理滚轮缩放 (消费 Buffer)

    // 6. 处理滚轮缩放 / 推力控制 (消费 Buffer)

    if (_BufferedScrollY != 0.0f)
    {
        if (!bMouseBlocked)
        {
            if (_bGeodesicMode)
            {
                // 测地模式：滚轮控制推力（指数增减，每次滚动改变 20%），体验更平滑
                _GeodesicThrust *= std::pow(1.2f, _BufferedScrollY);

                std::cout << "[Geodesic Mode] Thrust power adjusted to: " << _GeodesicThrust << std::endl;
            }
            else
            {
                // 普通模式：滚轮控制相机缩放 (FOV)
                _FreeCamera->ProcessMouseScroll(_BufferedScrollY);
                if (_World.Enabled && _FreeCamera->GetCameraMode() && _BufferedScrollY < 0.0f)
                    AscendWorldOrbit();
            }
        }
        _BufferedScrollY = 0.0f;
    }

    // 7. 处理键盘移动

    if (!bKeyboardBlocked)
    {
        // 模式切换

        bool isTDown = glfwGetKey(_Window, GLFW_KEY_T) == GLFW_PRESS;
        if (isTDown && !_WasTDown && !_bGeodesicMode)
        {
            _FreeCamera->ProcessModeChange();
        }
        _WasTDown = isTDown;

        // 模式切换

        bool isGDown = glfwGetKey(_Window, GLFW_KEY_G) == GLFW_PRESS;
        if (isGDown && !_WasGDown)
        {
            if (_World.Enabled)
            {
                ToggleWorldGeodesic();
            }
            else
            {
                _bGeodesicMode = !_bGeodesicMode;
                if (_bGeodesicMode)
                {
    
                    _FreeCamera->SetCameraMode(false);
    
                    float Rs = 2.0 * abs(_Settings.BlackHoleArgs.BlackHoleMassSol) * kGravityConstant /
                               pow(kSpeedOfLight, 2) * kSolarMass / kLightYearToMeter;
                    glm::vec3 pos = _FreeCamera->GetCameraVector(SysSpa::FCamera::EVectorType::kPosition) / Rs;
    
                    // 获取相机此刻的物理三维坐标速度 (v/c)
                    glm::vec3 velo = glm::vec3(_Settings.BlackHoleArgs.CameraVelocity);
    
                    _Geodesic.IsOutgoing = false; // 初始为 Ingoing
                    _Geodesic.MassSign = _Settings.MassSign();
                    _Geodesic.UniverseSign = _Settings.PhysicalSheet();
                    _Geodesic.ProperTime = 0.0;
                    _Geodesic.ImaginaryCharges = _Settings.ImaginaryCharges == 1;
                    // 将位置和速度一起传入测地线积分器
                    _Geodesic.InitializeGeodesicState(
                        pos, velo, _Settings.BlackHoleArgs.Spin * 0.5,
                        sqrt(pow(_Settings.ElectricCharge, 2.0) + pow(_Settings.MagneticCharge, 2.0)) * 0.5);
                }
                else
                {
                    _Settings.BlackHoleArgs.CameraVelocity = glm::vec4(0.0f);
                    _Settings.BlackHoleArgs.CameraProjection = glm::vec4(0.0f);
                }
            }
        }
        _WasGDown = isGDown;

        bool isODown = glfwGetKey(_Window, GLFW_KEY_O) == GLFW_PRESS;
        if (isODown && !_WasODown)
        {
            if (!_DiskTextures.empty())
            {
                // 第一次按下时记录体积盘原状态
                if (_CurrentDiskState == -1)
                {
                    _OriginalThinRs = _Settings.BlackHoleArgs.ThinRs;
                    _OriginalHopper = _Settings.BlackHoleArgs.Hopper;
                }
                _CurrentDiskState++;

                // 循环到底后恢复体积盘状态
                if (_CurrentDiskState >= _DiskTextures.size())
                {
                    _CurrentDiskState = -1;
                    _Settings.BlackHoleArgs.ThinRs = _OriginalThinRs;
                    _Settings.BlackHoleArgs.Hopper = _OriginalHopper;
                    _Settings.BlackHoleArgs.UseImageDisk = 0;
                    _Settings.BlackHoleArgs.Prepass = 1;
                    _DiskStateChanged = true;
                }
                else
                {
                    // 隐藏体积盘开启图片盘
                    _Settings.BlackHoleArgs.ThinRs = 0.0f;
                    _Settings.BlackHoleArgs.Hopper = 0.0f;
                    _Settings.BlackHoleArgs.UseImageDisk = 1;
                    _Settings.BlackHoleArgs.Prepass = 0;
                    _DiskStateChanged = true;
                }
            }
            else
            {
                std::cout << "[Warning] Assets/Textures/Disk 文件夹下没有找到图片!" << std::endl;
            }
        }
        _WasODown = isODown;

        bool isHDown = glfwGetKey(_Window, GLFW_KEY_H) == GLFW_PRESS;
        if (isHDown && !_WasHDown)
        {
            _bHideUIAndMouse = !_bHideUIAndMouse;
            if (_bHideUIAndMouse)
            {
                glfwSetInputMode(_Window, GLFW_CURSOR, GLFW_CURSOR_DISABLED);
            }
            else if (!_bIsDraggingInWorld && !_bIsDraggingRightInWorld)
            {
                glfwSetInputMode(_Window, GLFW_CURSOR, GLFW_CURSOR_NORMAL);
            }
        }
        _WasHDown = isHDown;

        bool isCtrlDown = glfwGetKey(_Window, GLFW_KEY_LEFT_CONTROL) == GLFW_PRESS ||
                          glfwGetKey(_Window, GLFW_KEY_RIGHT_CONTROL) == GLFW_PRESS;
        bool isAltDown = glfwGetKey(_Window, GLFW_KEY_LEFT_ALT) == GLFW_PRESS ||
                         glfwGetKey(_Window, GLFW_KEY_RIGHT_ALT) == GLFW_PRESS;
        bool isSDownLocal = glfwGetKey(_Window, GLFW_KEY_S) == GLFW_PRESS;

        if (isCtrlDown && isAltDown && isSDownLocal && !_WasCaptureDown)
        {
            _bRequestScreenshot = true;
        }
        _WasCaptureDown = isCtrlDown && isAltDown && isSDownLocal;

        if (glfwGetKey(_Window, GLFW_KEY_ESCAPE) == GLFW_PRESS)
        {
            glfwSetWindowShouldClose(_Window, GLFW_TRUE);
        }

        if (!isCtrlDown && !isAltDown)
        {
            if (_bGeodesicMode)
            {

                glm::vec3 accel_cam(0.0f);
                if (glfwGetKey(_Window, GLFW_KEY_W) == GLFW_PRESS)
                    accel_cam.z -= 1.0f; // Forward
                if (glfwGetKey(_Window, GLFW_KEY_S) == GLFW_PRESS)
                    accel_cam.z += 1.0f; // Back
                if (glfwGetKey(_Window, GLFW_KEY_A) == GLFW_PRESS)
                    accel_cam.x -= 1.0f; // Left
                if (glfwGetKey(_Window, GLFW_KEY_D) == GLFW_PRESS)
                    accel_cam.x += 1.0f; // Right
                if (glfwGetKey(_Window, GLFW_KEY_R) == GLFW_PRESS)
                    accel_cam.y += 1.0f; // Up
                if (glfwGetKey(_Window, GLFW_KEY_F) == GLFW_PRESS)
                    accel_cam.y -= 1.0f; // Down

                if (glm::length(accel_cam) > 0.1f)
                {
                    if (!_Geodesic.UsesSpacelikeView()) accel_cam = glm::normalize(accel_cam);

                    // 将相机的局部推力方向请求通过相机的取向转换到标架(世界)空间
                    glm::dvec3 accel_ship = _Geodesic.ThrustCoefficients(accel_cam, _FreeCamera->GetOrientation());

                    float thrust = _GeodesicThrust;
                    _Geodesic.ProperAcceleration[0] = accel_ship.x * thrust;
                    _Geodesic.ProperAcceleration[1] = accel_ship.y * thrust;
                    _Geodesic.ProperAcceleration[2] = accel_ship.z * thrust;
                }
                else
                {
                    _Geodesic.ProperAcceleration[0] = 0.0;
                    _Geodesic.ProperAcceleration[1] = 0.0;
                    _Geodesic.ProperAcceleration[2] = 0.0;
                }
            }
            else
            {
                // === 原有的非物理自由漫游模式(魔法移动) ===
                if (glfwGetKey(_Window, GLFW_KEY_W) == GLFW_PRESS)
                    _FreeCamera->ProcessKeyboard(SysSpa::FCamera::EMovement::kForward);
                if (glfwGetKey(_Window, GLFW_KEY_S) == GLFW_PRESS)
                    _FreeCamera->ProcessKeyboard(SysSpa::FCamera::EMovement::kBack);
                if (glfwGetKey(_Window, GLFW_KEY_A) == GLFW_PRESS)
                    _FreeCamera->ProcessKeyboard(SysSpa::FCamera::EMovement::kLeft);
                if (glfwGetKey(_Window, GLFW_KEY_D) == GLFW_PRESS)
                    _FreeCamera->ProcessKeyboard(SysSpa::FCamera::EMovement::kRight);
                if (glfwGetKey(_Window, GLFW_KEY_R) == GLFW_PRESS)
                    _FreeCamera->ProcessKeyboard(SysSpa::FCamera::EMovement::kUp);
                if (glfwGetKey(_Window, GLFW_KEY_F) == GLFW_PRESS)
                    _FreeCamera->ProcessKeyboard(SysSpa::FCamera::EMovement::kDown);
            }

            if (_bGeodesicMode && _Geodesic.UsesSpacelikeView())
            {
                double roll=double(glfwGetKey(_Window,GLFW_KEY_E)==GLFW_PRESS)
                           -double(glfwGetKey(_Window,GLFW_KEY_Q)==GLFW_PRESS);
                _Geodesic.RollSpacelike(roll*_DeltaTime);
            }
            else if (!_bGeodesicMode || !_Geodesic.BridgeActive)
            {
                if (glfwGetKey(_Window, GLFW_KEY_Q) == GLFW_PRESS)
                    _FreeCamera->ProcessKeyboard(SysSpa::FCamera::EMovement::kRollLeft);
                if (glfwGetKey(_Window, GLFW_KEY_E) == GLFW_PRESS)
                    _FreeCamera->ProcessKeyboard(SysSpa::FCamera::EMovement::kRollRight);
            }
        }
    }
}

void FApplication::MouseButtonCallback(GLFWwindow* window, int button, int action, int mods)
{
    auto* App = static_cast<FApplication*>(glfwGetWindowUserPointer(window));
    if (App)
    {
        App->HandleMouseButton(button, action, mods);
    }
}

void FApplication::KeyCallback(GLFWwindow* window, int key, int scancode, int action, int mods)
{
    auto* App = static_cast<FApplication*>(glfwGetWindowUserPointer(window));
    if (App)
    {
        App->HandleKey(key, scancode, action, mods);
    }
}

void FApplication::CharCallback(GLFWwindow* window, unsigned int codepoint)
{
    auto* App = static_cast<FApplication*>(glfwGetWindowUserPointer(window));
    if (App)
    {
        App->HandleChar(codepoint);
    }
}

void FApplication::FramebufferSizeCallback(GLFWwindow* Window, int Width, int Height)
{
    auto* App = reinterpret_cast<FApplication*>(glfwGetWindowUserPointer(Window));
    if (App)
        App->HandleFramebufferSize(Width, Height);
}

void FApplication::CursorPosCallback(GLFWwindow* window, double posX, double posY)
{
    auto* App = static_cast<FApplication*>(glfwGetWindowUserPointer(window));
    if (App)
    {
        App->HandleCursorPos(posX, posY);
    }
}

void FApplication::ScrollCallback(GLFWwindow* Window, double OffsetX, double OffsetY)
{
    auto* App = reinterpret_cast<FApplication*>(glfwGetWindowUserPointer(Window));
    if (App)
        App->HandleScroll(OffsetX, OffsetY);
}

// Application.cpp

void FApplication::HandleMouseButton(int button, int action, int mods)
{
}

void FApplication::HandleKey(int key, int scancode, int action, int mods)
{
}

void FApplication::HandleChar(unsigned int codepoint)
{
}

void FApplication::HandleFramebufferSize(int Width, int Height)
{
    if (Width == 0 || Height == 0)
        return;

    _WindowSize.width = Width;
    _WindowSize.height = Height;
    _bFramebufferResized = true;
}
// Application.cpp

void FApplication::HandleCursorPos(double posX, double posY)
{
}
void FApplication::HandleScroll(double OffsetX, double OffsetY)
{
    if (_Startup || _Snapshot.Replay) return;
    _BufferedScrollY += (float)OffsetY;
}

} // namespace Npgs
