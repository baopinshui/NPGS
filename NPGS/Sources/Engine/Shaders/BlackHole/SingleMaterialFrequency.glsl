void AccretionToIngoing(inout vec4 X, inout vec4 P, float a, float q2)
{
    transformKerrSchild_YSpin(X, 1.0, P, 0.5, a, q2, true);
}

// 恢复同一归一化下的发射和接收能量，保留异号分支。
struct VolumeFrequency
{
    float Ratio;
    bool OppositeEnergy;
};

float RestoreDiskEmissionEnergy(vec3 position, vec4 momentum, float conservedEnergy, float angularVelocity,
                                float timeComponent)
{
    float angularMomentum = position.z * momentum.x - position.x * momentum.z;
#if defined(NPGS_BH_MATERIAL_ONLY) || defined(NPGS_BH_WORLD_RAY)
    return timeComponent * (-momentum.w - angularVelocity * angularMomentum);
#else
    return timeComponent * (conservedEnergy - angularVelocity * angularMomentum);
#endif
}

VolumeFrequency RestoreVolumeFrequency(float emitterEnergy, float observerEnergy)
{
    return VolumeFrequency(abs(observerEnergy) / max(abs(emitterEnergy), 1e-6),
                           emitterEnergy * observerEnergy < 0.0);
}

int VolumePolarizationMode()
{
    return RayPolarization();
}
