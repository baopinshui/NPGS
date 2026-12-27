#pragma once

#include <cstdint>
#include <string>
#include <nlohmann/json.hpp>
#include "DataStructures.h"

namespace Npgs
{
nlohmann::ordered_json MakeShaderParameterDump(const FGameArgs& GameArgs, const FGameArgs& PrepassArgs,
                                               const FBlackHoleArgs& BlackHoleArgs, std::uint64_t Frame,
                                               const std::string& DiskTexture);
}
