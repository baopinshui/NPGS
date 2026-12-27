// 本地黑洞背景的 RGB 波长映射；频移仅作用于显示辐射，不改光线动量。
#ifndef NPGS_BLACK_HOLE_SKY
#define NPGS_BLACK_HOLE_SKY

vec3 WavelengthToRgb(float wavelength)
{
    vec3 color = vec3(0.0);
    if (wavelength <= 380.0)
    {
        color.r = 1.0;
        color.g = 0.0;
        color.b = 1.0;
    }
    else if (wavelength >= 380.0 && wavelength < 440.0)
    {
        color.r = -(wavelength - 440.0) / (440.0 - 380.0);
        color.g = 0.0;
        color.b = 1.0;
    }
    else if (wavelength >= 440.0 && wavelength < 490.0)
    {
        color.r = 0.0;
        color.g = (wavelength - 440.0) / (490.0 - 440.0);
        color.b = 1.0;
    }
    else if (wavelength >= 490.0 && wavelength < 510.0)
    {
        color.r = 0.0;
        color.g = 1.0;
        color.b = -(wavelength - 510.0) / (510.0 - 490.0);
    }
    else if (wavelength >= 510.0 && wavelength < 580.0)
    {
        color.r = (wavelength - 510.0) / (580.0 - 510.0);
        color.g = 1.0;
        color.b = 0.0;
    }
    else if (wavelength >= 580.0 && wavelength < 645.0)
    {
        color.r = 1.0;
        color.g = -(wavelength - 645.0) / (645.0 - 580.0);
        color.b = 0.0;
    }
    else if (wavelength >= 645.0 && wavelength <= 750.0)
    {
        color.r = 1.0;
        color.g = 0.0;
        color.b = 0.0;
    }
    else if (wavelength >= 750.0)
    {
        color.r = 1.0;
        color.g = 0.0;
        color.b = 0.0;
    }
    float factor = 0.3;
    if (wavelength >= 380.0 && wavelength < 420.0)
        factor = 0.3 + 0.7 * (wavelength - 380.0) / (420.0 - 380.0);
    else if (wavelength >= 420.0 && wavelength < 645.0)
        factor = 1.0;
    else if (wavelength >= 645.0 && wavelength <= 750.0)
        factor = 0.3 + 0.7 * (750.0 - wavelength) / (750.0 - 645.0);
    return color * factor / pow(color.r * color.r + 2.25 * color.g * color.g + 0.36 * color.b * color.b, 0.5) *
           (0.1 * (color.r + color.g + color.b) + 0.9);
}

#endif
