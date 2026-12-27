#include "Application.h"
#include "BlackHoleRenderer.h"
#include <chrono>
#include <cmath>
#include <filesystem>
#include <iostream>
#define STB_IMAGE_WRITE_IMPLEMENTATION
#include <stb_image_write.h>
#include "Engine/Core/Math/NumericConstants.h"

namespace Npgs
{
namespace
{
double get_orbit_energy(double x, double a, double q2)
{
    if (x < q2)
        return 1e100; // 低于理论极限，返回极大罚值防止越界

    // sqrt(x - q^2) 是广义相对论测地线方程中提取出的公共项
    double sq = std::sqrt(std::fmax(0.0, x - q2));

    // 分母内部的判别式，其最大根对应光子球 (Photon Sphere)
    double F = x * x - 3.0 * x + 2.0 * q2 + 2.0 * a * sq;

    // 如果处在光子球内部或边界，轨道不稳定或不存在，赋予极大的能量值
    if (F <= 1e-15)
        return 1e100;

    // 分子部分
    double num = x * x - 2.0 * x + q2 + a * sq;

    // 完整的圆轨道能量公式
    return num / (x * std::sqrt(F));
}

/**
 * @brief 核心函数：计算 Kerr-Newman 黑洞的最内稳定圆轨道 (ISCO) 半径
 *
 * @param M 黑洞质量
 * @param a_star 无量纲自旋参数 a/M (绝对值 <= 1, 带符号表示顺/逆行)
 * @param Q_star 无量纲电荷参数 Q/M
 * @return double ISCO 半径
 */
double calculate_KN_ISCO(double M, double a_star, double Q_star)
{
    double a = a_star;
    double q2 = Q_star * Q_star;

    // 1. 物理有效性检查：必须满足 a^2 + Q^2 <= M^2
    if (a * a + q2 > 1.0 + 1e-9)
    {
        std::cerr << "错误: 参数不构成黑洞 (a^2 + Q^2 > M^2)，为裸奇点。" << std::endl;
        return -1.0;
    }

    // 2. 特殊情况拦截：极端 Kerr 顺行轨道
    // 在极端Kerr下，ISCO 刚好位于视界 (x=1)，此时 E(x) 出现 0/0 奇点。
    // 在此直接返回已知的解析极限结果。
    if (abs(a - 1.0) < 1e-7 && q2 < 1e-7)
    {
        return M * 1.0;
    }

    // 3. 黄金分割搜索求极小值点 (ISCO 对应 E(x) 曲线的最低点)
    double left = std::fmax(1.0, q2) + 1e-5;
    double right = 15.0; // ISCO 理论最大值为 9M (逆行极端Kerr)，设 15 为安全上限

    const double invphi = (std::sqrt(5.0) - 1.0) / 2.0;
    const double invphi2 = (3.0 - std::sqrt(5.0)) / 2.0;

    double c = left + invphi2 * (right - left);
    double d = left + invphi * (right - left);

    double fc = get_orbit_energy(c, a, q2);
    double fd = get_orbit_energy(d, a, q2);

    double tol = 1e-11; // 极高精度容差

    while ((right - left) > tol)
    {
        if (fc < fd)
        {
            right = d;
            d = c;
            fd = fc;
            c = left + invphi2 * (right - left);
            fc = get_orbit_energy(c, a, q2);
        }
        else
        {
            left = c;
            c = d;
            fc = fd;
            d = left + invphi * (right - left);
            fd = get_orbit_energy(d, a, q2);
        }
    }

    // 返回最低点对应的半径
    double x_isco = 0.5 * (left + right);
    return x_isco * M;
}

} // namespace
void FApplication::CaptureScreenshots()
{

    _bRequestScreenshot = false;
    std::cout << "[Screenshot] Starting Automated 4K High-Quality Batch Capture..." << std::endl;

    _VulkanContext->WaitIdle();

    // 1. 备份当前帧状态
    vk::Extent2D OldWindowSize = _WindowSize;
    FGameArgs OldGameArgs = _Settings.GameArgs;
    FBlackHoleArgs OldBlackHoleArgs = _Settings.BlackHoleArgs;
    float Old_cfov = _Settings.Fov; // 备份相机FOV

    // 2. 覆盖全局渲染设定为 4K (3840x2160) 和高精度
    _WindowSize = vk::Extent2D{3840, 2160};
    _Settings.GameArgs.Resolution = glm::vec2(3840.0f, 2160.0f);
    _Settings.BlackHoleArgs.Prepass = 0;     // 强制禁用 Prepass，全分辨率采样
    _Settings.BlackHoleArgs.Quality = 10.0f; // 高精度步长

    // 重新创建 4K 的 Framebuffers 和 Descriptors
    _Renderer->ResizeTargets();

    struct ScreenshotTask
    {
        int MaxExtension;       // 是否开启最大延拓 (0 / 1)
        int Universe;           // 相机位于哪个宇宙
        float a;                // 自旋
        float Q;                // 电荷
        float ThinRs;           // 盘的厚度
        float Hopper;           // 盘的斜率
        float Phi;              // 相机倾角
        float UniverseSign;     // 相机在 r>0侧(1.0f) 还是 r<0侧(-1.0f)
        int Polarization;       // 是否绘制偏振 (0 / 1)
        float FOV;              // fov
        std::string NameSuffix; // 任务描述后缀
    };

    std::vector<ScreenshotTask> captureTasks = {
        // MaxExt, Univ, a,    Q,    ThinRs, Hop,  Phi,   Sign,  Pol, FOV,   NameSuffix
        //{ 0,       0,    0.2f, 0.0f, 0.0f,   0.5f, 80.0f, 1.0f,  0,   15.0f, "fig5" },
        //{ 1,       1,    0.2f, 0.0f, 0.0f,   0.5f, 80.0f, 1.0f,  0,   15.0f, "fig5" },
        //{ 1,       1,    0.2f, 0.0f, 0.0f,   0.5f, 80.0f, -1.0f,  0,   0.2f, "fig5" },
        //
        //{ 0,       0,    0.6f, 0.0f, 0.0f,   0.5f, 80.0f, 1.0f,  0,   15.0f, "fig5" },
        //{ 1,       1,    0.6f, 0.0f, 0.0f,   0.5f, 80.0f, 1.0f,  0,   15.0f, "fig5" },
        //{ 1,       1,    0.6f, 0.0f, 0.0f,   0.5f, 80.0f, -1.0f,  0,   0.9f, "fig5" },
        //
        //{ 0,       0,    0.8f, 0.0f, 2.0f,   0.0f, 17.0f, 1.0f, 1,   15.0f, "fig11" },
        {1, 1, 0.8f, 0.0f, 2.0f, 0.0f, 17.0f, 1.0f, 1, 15.0f, "fig11"},
        // { 1,       1,    0.8f, 0.0f, 2.0f,   0.0f, 17.0f, -1.0f,  1,   1.5f, "fig11" },

        // 可在此处继续追加你的不同参数配置列表...
    };

    // 获取时间前缀并创建目录
    auto now = std::chrono::system_clock::now();
    auto time = std::chrono::system_clock::to_time_t(now);
    char timeStr[64];
    std::strftime(timeStr, sizeof(timeStr), "%Y%m%d_%H%M%S", std::localtime(&time));

    std::string folderName = "Screenshot_Batch_" + std::string(timeStr);
    std::filesystem::create_directories(folderName); // 创建文件夹

    const int AccumulationFrames = 8; // 渲染多帧进行等权重混合，消除噪点

    bool Complete = true;
    for (const auto& task : captureTasks)
    {
        // 1. 设置当前任务的所有物理与外观参数
        _Settings.BlackHoleArgs.Whitehole = task.MaxExtension;
        _Settings.BlackHoleArgs.InWhichUniverse = task.Universe;
        _Settings.BlackHoleArgs.Spin = task.a;
        _Settings.BlackHoleArgs.Q2 = pow(task.Q, 2.0);
        _Settings.BlackHoleArgs.ThinRs = task.ThinRs;
        _Settings.BlackHoleArgs.Hopper = task.Hopper;
        _Settings.BlackHoleArgs.UniverseSign = task.UniverseSign;
        _Settings.BlackHoleArgs.Polarization = task.Polarization;
        _Settings.BlackHoleArgs.Grid = 0; // 默认关闭网格

        {
            double a_star = task.a;
            double q_star = task.Q;
            double q2_star = q_star * q_star;

            // 计算 ISCO 半径 (单位: Rs)
            double isco_Rs = calculate_KN_ISCO(0.5, a_star, q_star);

            // 计算外视界半径 (单位: Rs)
            double horizon_discriminant = 1.0 - a_star * a_star - q2_star;
            double outer_horizon_Rs = 0.0;
            if (horizon_discriminant >= 0.0)
            {
                outer_horizon_Rs = 0.5 * (1.0 + sqrt(horizon_discriminant));
            }

            // 设置吸积盘内边界为 ISCO 和 (视界+0.1) 中的较大值
            _Settings.BlackHoleArgs.InterRadiusRs = std::fmax((float)isco_Rs, (float)outer_horizon_Rs + 0.1f);

            std::cout << "  [Param Update] a*=" << a_star << ", Q*=" << q_star << " -> ISCO=" << isco_Rs
                      << " Rs, Horizon+ =" << outer_horizon_Rs << " Rs"
                      << " -> InterRadiusRs set to " << _Settings.BlackHoleArgs.InterRadiusRs << std::endl;
        }

        std::cout << "[Screenshot] Capturing Task: " << task.NameSuffix << " ..." << std::endl;

        // 2. 设置相机角度与 FOV
        _FreeCamera->TeleportOrbit(0.0f, task.Phi);
        _Settings.Fov = task.FOV;
        _FreeCamera->SetFov(_Settings.Fov);
        _Settings.GameArgs.FovRadians = glm::radians(_Settings.Fov);

        // 计算画面横向跨度 (tan(0.5 * fov) * 距离)
        // 计算画面横向跨度 (tan(0.5 * fov) * 距离) 仅用于记录
        // 3. 提前计算 Rs (用于将世界距离转换为以 Rs 为单位)
        float Rs = 2.0 * abs(_Settings.BlackHoleArgs.BlackHoleMassSol) * kGravityConstant / pow(kSpeedOfLight, 2) *
                   kSolarMass / kLightYearToMeter;

        // 计算画面横向跨度 (tan(0.5 * fov) * 距离)，并除以 Rs 转换为 Rs 单位
        glm::vec3 camWorldPos = _FreeCamera->GetCameraVector(System::Spatial::FCamera::EVectorType::kPosition);
        float distance = glm::length(camWorldPos);
        float span = (std::tan(glm::radians(_Settings.Fov * 0.5f)) * distance) / Rs;

        // 更新相机相关的 Shader 矩阵参数 (必须使用原版的 ViewMatrix 乘法)
        _Settings.BlackHoleArgs.InverseCamRot = glm::mat4_cast(glm::conjugate(_FreeCamera->GetOrientation()));
        _Settings.BlackHoleArgs.BlackHoleRelativePosRs =
            glm::vec4(glm::vec3(_FreeCamera->GetViewMatrix() * glm::vec4(0.0f, 0.0f, 0.0f, 1.0f)) / Rs, 1.0f);
        _Settings.BlackHoleArgs.BlackHoleRelativeDiskNormal =
            (glm::mat4_cast(_FreeCamera->GetOrientation()) * glm::vec4(0.0f, 1.0f, 0.0f, 0.0f));
        _Settings.BlackHoleArgs.BlackHoleRelativeDiskTangen =
            (glm::mat4_cast(_FreeCamera->GetOrientation()) * glm::vec4(1.0f, 0.0f, 0.0f, 0.0f));
        // ★★★ 必须清空历史帧缓冲！否则切换视角后前几帧会有严重残影 ★★★
        _Renderer->ResetHistory();

        // 4. 多帧累积循环
        auto Pixels =
            _Renderer->CaptureHDR(_Settings.GameArgs, _Settings.BlackHoleArgs, AccumulationFrames); // 结束多帧混合循环
        if (Pixels.empty())
        {
            Complete = false;
            break;
        }

        // 5. 保存曝光前的线性亮度；.hdr 使用 RGBE 编码，会有量化。
        // 文件名拼接（将除FOV以外的所有参量展开，并包含算出的横向跨度 Span）
        std::string filename = folderName + "/Data_4K_" + std::string(timeStr) + "_" + task.NameSuffix + "_Ext" +
                               std::to_string(task.MaxExtension) + "_Univ" + std::to_string(task.Universe) + "_a" +
                               std::to_string(task.a) + "_Q" + std::to_string(task.Q) + "_Thin" +
                               std::to_string(task.ThinRs) + "_Hop" + std::to_string(task.Hopper) + "_Phi" +
                               std::to_string(task.Phi) + "_Sign" + std::to_string(task.UniverseSign) + "_Pol" +
                               std::to_string(task.Polarization) + "_Span" + std::to_string(span) + ".hdr";

        // CaptureHDR 返回 float32 RGB，写出时转换为 RGBE。
        stbi_write_hdr(filename.c_str(), 3840, 2160, 3, Pixels.data());
        std::cout << "  -> Saved RAW HDR: " << filename << std::endl;

    } // 结束任务列表的单层遍历

    std::cout << (Complete ? "[Screenshot] Batch Capture Completed!"
        : "[Screenshot] Motion history pending; capture stopped and settings restored.") << std::endl;

    // 6. 清理内存并还原初始状态

    _WindowSize = OldWindowSize;
    _Settings.GameArgs = OldGameArgs;
    _Settings.BlackHoleArgs = OldBlackHoleArgs;
    _Settings.Fov = Old_cfov;
    _FreeCamera->SetFov(_Settings.Fov);

    _Renderer->UploadParameters(_Settings.GameArgs, _Settings.BlackHoleArgs);

    // 回复正常尺寸的 Attachments 和 Descriptors
    _Renderer->ResizeTargets();
    _Renderer->ResetHistory();
    _CurrentTime = glfwGetTime();
    _LastFrameTime = _CurrentTime;
}
} // namespace Npgs
