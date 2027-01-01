// 先把光线的时间原点绑定到入射系统，再在同一事件求运动和材质动画。
void WorldBindDomainRay(int domain, inout WorldRay ray)
{
    uint system = WorldDomainSystem(domain);
    WorldObservationSystem = ray.ObservationSystem;
    if (system != 0u && system == ray.ObservationSystem) return;
    vec4 origin = ray.FlatLine.Valid ? ray.FlatLine.Origin : ray.Event;
    vec4 originLow = ray.FlatLine.Valid ? ray.FlatLine.OriginLow : ray.EventLow;
    vec4 previous = ray.Event, previousLow = ray.EventLow;
    WorldObservationBinding binding = WorldPrepareObservationBinding(domain, WorldReadDomain(domain));
    WorldBindObservationEvent(binding, origin, originLow, ray.Momentum, ray.Event, ray.EventLow);
    // 仅平移时间标签；空间路径和四动量不变，平直锚点仍描述同一入射光线。
    WorldAddOffset(ray.FlatLine.Origin, ray.FlatLine.OriginLow, vec4(0.0, 0.0, 0.0, -previous.w));
    WorldAddOffset(ray.FlatLine.Origin, ray.FlatLine.OriginLow, vec4(0.0, 0.0, 0.0, -previousLow.w));
    WorldAddOffset(ray.FlatLine.Origin, ray.FlatLine.OriginLow, vec4(0.0, 0.0, 0.0, ray.Event.w));
    WorldAddOffset(ray.FlatLine.Origin, ray.FlatLine.OriginLow, vec4(0.0, 0.0, 0.0, ray.EventLow.w));
    ray.ObservationSystem = WorldObservationSystem = system;
}
