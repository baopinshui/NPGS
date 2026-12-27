#pragma once

#define GLM_FORCE_ALIGNED_GENTYPES

#include <glm/glm.hpp>
#include <glm/gtc/type_aligned.hpp>

// Vertex structs
// --------------
struct FVertex
{
    glm::vec3 Position;
    glm::vec3 Normal;
    glm::vec2 TexCoord;
};

struct FInstanceData
{
    glm::mat4x4 Model{glm::mat4x4(1.0f)};
};

struct FSkyboxVertex
{
    glm::vec3 Position;
};

struct FQuadVertex
{
    glm::vec2 Position;
    glm::vec2 TexCoord;
};

struct FQuadOnlyVertex
{
    glm::vec2 Position;
};

// Uniform buffer structs
// ----------------------
struct FGameArgs
{
#define GAME_ARG(Type, Name) Type Name;
#include "GameArgsFields.inc"
#undef GAME_ARG
};

struct FBlackHoleArgs
{
#define BLACK_HOLE_ARG(Type, Name) Type Name;
#include "BlackHoleArgsFields.inc"
#undef BLACK_HOLE_ARG
};

struct FMatrices
{
    glm::aligned_mat4x4 View{glm::mat4x4(1.0f)};
    glm::aligned_mat4x4 Projection{glm::mat4x4(1.0f)};
    glm::aligned_mat4x4 LightSpaceMatrix{glm::mat4x4(1.0f)};
};

struct FMaterial
{
    alignas(16) float Shininess;
};

struct FLight
{
    glm::aligned_vec3 Position;
    glm::aligned_vec3 Ambient;
    glm::aligned_vec3 Diffuse;
    glm::aligned_vec3 Specular;
};

struct FLightMaterial
{
    FMaterial Material;
    FLight Light;
    glm::aligned_vec3 ViewPos;
};
