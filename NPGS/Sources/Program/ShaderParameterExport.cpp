#include "ShaderParameterExport.h"

#include <cmath>

namespace Npgs
{
namespace
{
using FJson = nlohmann::ordered_json;

FJson ToJson(int Value)
{
    return Value;
}

FJson ToJson(float Value)
{
    if (std::isnan(Value))
        return "NaN";
    if (std::isinf(Value))
        return Value < 0.0f ? "-Infinity" : "Infinity";
    return Value;
}

template <glm::length_t Length, typename T, glm::qualifier Q> FJson ToJson(const glm::vec<Length, T, Q>& Value)
{
    auto Result = FJson::array();
    for (glm::length_t i = 0; i < Length; ++i)
        Result.push_back(ToJson(Value[i]));
    return Result;
}

template <glm::length_t Columns, glm::length_t Rows, typename T, glm::qualifier Q>
FJson ToJson(const glm::mat<Columns, Rows, T, Q>& Value)
{
    auto Result = FJson::array();
    for (glm::length_t i = 0; i < Columns; ++i)
        Result.push_back(ToJson(Value[i]));
    return Result;
}

FJson ToJson(const FGameArgs& Value)
{
    auto Result = FJson::object();
#define GAME_ARG(Type, Name) Result[#Name] = ToJson(Value.Name);
#include "GameArgsFields.inc"
#undef GAME_ARG
    return Result;
}

FJson ToJson(const FBlackHoleArgs& Value)
{
    auto Result = FJson::object();
#define BLACK_HOLE_ARG(Type, Name) Result[#Name] = ToJson(Value.Name);
#include "BlackHoleArgsFields.inc"
#undef BLACK_HOLE_ARG
    return Result;
}
} // namespace

nlohmann::ordered_json MakeShaderParameterDump(const FGameArgs& GameArgs, const FGameArgs& PrepassArgs,
                                               const FBlackHoleArgs& BlackHoleArgs, std::uint64_t Frame,
                                               const std::string& DiskTexture)
{
    FJson Result;
    Result["SchemaVersion"] = 2;
    Result["Frame"] = Frame;
    Result["MatrixLayout"] = "column-major: matrix[column][row]";
    Result["NonFiniteValues"] = "NaN, Infinity and -Infinity are encoded as strings";
    Result["FGameArgs"] = ToJson(GameArgs);
    Result["FGameArgsPrepass"] = ToJson(PrepassArgs);
    Result["FBlackHoleArgs"] = ToJson(BlackHoleArgs);
    Result["TextureBindings"] = FJson::array();
    auto AddTexture = [&](int Binding, const char* Uniform, const std::string& Resource)
    {
        Result["TextureBindings"].push_back(
            {{"Set", 1}, {"Binding", Binding}, {"Uniform", Uniform}, {"Resource", Resource}});
    };
    AddTexture(0, "iHistoryTex", "HistoryAttachment");
    AddTexture(1, "iBackground0", "Universe0Skybox");
    AddTexture(2, "iAntiground0", "Antiverse0Skybox");
    AddTexture(3, "iBackground1", "Universe1Skybox");
    AddTexture(4, "iAntiground1", "Antiverse1Skybox");
    AddTexture(5, "iBackground2", "Universe2Skybox");
    AddTexture(6, "iAntiground2", "Antiverse2Skybox");
    AddTexture(11, "iNoiseLut", "BlackHoleNoise128RG16");
    AddTexture(7, "iPrepassDistortion", "DistortionAttachment");
    AddTexture(8, "iPrepassVolumetric", "VolumetricAttachment");
    AddTexture(9, "iImageTexture", DiskTexture);
    Result["TextureContentsIncluded"] = false;
    return Result;
}
} // namespace Npgs
