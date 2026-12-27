#ifndef NPGS_DIRECTIONAL_PHOTOMETRY
#define NPGS_DIRECTIONAL_PHOTOMETRY

// The caller provides DirectionalPhotometryCoefficient(index). Read directly
// from its immutable packet; do not copy the coefficient array per ray.
// Real orthonormal SH, Condon-Shortley convention, index l*l+l+m.
vec3 DirectionalPhotometryRaw(uint offset, vec3 direction)
{
    float x=direction.x, y=direction.y, z=direction.z;
    float xx=x*x, yy=y*y, zz=z*z;
    vec3 value=0.28209479177387814*DirectionalPhotometryCoefficient(offset);
    value+=(-0.4886025119029199*y)*DirectionalPhotometryCoefficient(offset+1u);
    value+=(0.4886025119029199*z)*DirectionalPhotometryCoefficient(offset+2u);
    value+=(-0.4886025119029199*x)*DirectionalPhotometryCoefficient(offset+3u);
    value+=(1.0925484305920792*x*y)*DirectionalPhotometryCoefficient(offset+4u);
    value+=(-1.0925484305920792*y*z)*DirectionalPhotometryCoefficient(offset+5u);
    value+=(0.31539156525252005*(3.0*zz-1.0))*DirectionalPhotometryCoefficient(offset+6u);
    value+=(-1.0925484305920792*x*z)*DirectionalPhotometryCoefficient(offset+7u);
    value+=(0.5462742152960396*(xx-yy))*DirectionalPhotometryCoefficient(offset+8u);
    value+=(-0.5900435899266435*y*(3.0*xx-yy))*DirectionalPhotometryCoefficient(offset+9u);
    value+=(2.890611442640554*x*y*z)*DirectionalPhotometryCoefficient(offset+10u);
    value+=(-0.4570457994644658*y*(5.0*zz-1.0))*DirectionalPhotometryCoefficient(offset+11u);
    value+=(0.3731763325901154*z*(5.0*zz-3.0))*DirectionalPhotometryCoefficient(offset+12u);
    value+=(-0.4570457994644658*x*(5.0*zz-1.0))*DirectionalPhotometryCoefficient(offset+13u);
    value+=(1.445305721320277*z*(xx-yy))*DirectionalPhotometryCoefficient(offset+14u);
    value+=(-0.5900435899266435*x*(xx-3.0*yy))*DirectionalPhotometryCoefficient(offset+15u);
    value+=(2.5033429417967046*x*y*(xx-yy))*DirectionalPhotometryCoefficient(offset+16u);
    value+=(-1.7701307697799304*y*z*(3.0*xx-yy))*DirectionalPhotometryCoefficient(offset+17u);
    value+=(0.9461746957575601*x*y*(7.0*zz-1.0))*DirectionalPhotometryCoefficient(offset+18u);
    value+=(-0.6690465435572892*y*z*(7.0*zz-3.0))*DirectionalPhotometryCoefficient(offset+19u);
    value+=(0.10578554691520431*(35.0*zz*zz-30.0*zz+3.0))*DirectionalPhotometryCoefficient(offset+20u);
    value+=(-0.6690465435572892*x*z*(7.0*zz-3.0))*DirectionalPhotometryCoefficient(offset+21u);
    value+=(0.47308734787878004*(xx-yy)*(7.0*zz-1.0))*DirectionalPhotometryCoefficient(offset+22u);
    value+=(-1.7701307697799304*x*z*(xx-3.0*yy))*DirectionalPhotometryCoefficient(offset+23u);
    value+=(0.6258357354491761*(xx*xx-6.0*xx*yy+yy*yy))*DirectionalPhotometryCoefficient(offset+24u);
    return value;
}

vec3 DirectionalPhotometryIntensity(uint offset, vec3 direction)
{
    return max(DirectionalPhotometryRaw(offset,direction),vec3(0.0));
}
#endif
