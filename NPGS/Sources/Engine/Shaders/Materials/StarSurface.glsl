// Ordinary photosphere adapted from star_surface_demo_physical (1).html.
#ifndef STAR_SURFACE_PHYSICAL_GLSL
#define STAR_SURFACE_PHYSICAL_GLSL
#include "StarSurfaceData.glsl"

const float STAR_PI   = 3.14159265358979323846;
const float STAR_TAU  = 6.28318530717958647692;
const float STAR_DAY  = 86400.0;
const float STAR_RSUN_KM = 695700.0;
const float STAR_GSUN = 274.0; // m/s^2, for scaling only.
const int   STAR_MAX_GROUPS = 18;

struct StarDerivedParams {
    float Teff;
    float radiusSolar;
    float rotationDays;
    float seed;
    float gravityRel;
    float logg;
    float granuleDiameterKm;
    float granuleLifetimeSec;
    float quietContrast;
    float activity;
    float spotFill;
    int   groupCount;
    float groupOuterRadiusRad;
    float groupLifetimeSec;
    float activityLatitudeDeg;
    float activitySpreadDeg;
    float differentialRotation;
    float Tpen;
    float Tumb;
    vec3  limbU1;
    vec3  limbU2;
};

struct SpotField {
    float pen;      // penumbral coverage 0..1
    float umb;      // umbral coverage 0..1
    float rho;      // local radius inside the dominant individual spot
    vec2  uv;       // first umbra coordinates; uvOther belongs to the second
    float phase;    // local random phase for texture shaping
    float outerRadiusRad;
    float filament; // resolved radial magneto-convective signal
    vec2 uvOther;
    float phaseOther;
    float firstWeight; // blend shaded cells, never interpolate their coordinates
};

//------------------------------------------------------------------------------
// Random / noise utilities
//------------------------------------------------------------------------------
uvec3 starHashU(uvec3 v) {
    v = v*1664525u + 1013904223u;
    v.x += v.y*v.z; v.y += v.z*v.x; v.z += v.x*v.y;
    v ^= v >> 16u;
    v.x += v.y*v.z; v.y += v.z*v.x; v.z += v.x*v.y;
    return v;
}
vec3 starHash(vec3 p) {
    return vec3(starHashU(uvec3(ivec3(floor(p)))) >> 8u) * (1.0/16777216.0);
}
float starNoise(vec3 p) {
    vec3 i=floor(p), f=fract(p);
    f=f*f*f*(f*(f*6.0-15.0)+10.0);
    return mix(mix(mix(starHash(i).x, starHash(i+vec3(1,0,0)).x, f.x),
                   mix(starHash(i+vec3(0,1,0)).x, starHash(i+vec3(1,1,0)).x, f.x), f.y),
               mix(mix(starHash(i+vec3(0,0,1)).x, starHash(i+vec3(1,0,1)).x, f.x),
                   mix(starHash(i+vec3(0,1,1)).x, starHash(i+vec3(1,1,1)).x, f.x), f.y), f.z);
}
vec3 starRotateY(vec3 p, float a) {
    float c=cos(a), s=sin(a);
    return vec3(c*p.x+s*p.z, p.y, -s*p.x+c*p.z);
}

struct StarCell {
    float nearestDistance;
    float nextDistance;
    float value;
    float gradient;
};

// Dynamic 3D cellular field; each cell owns a stable linear brightness ramp.
StarCell starCells(vec3 p, float t, float seed) {
    vec3 cell=floor(p), f=fract(p);
    float f1=1e20, f2=1e20, cellValue=0.0;
    vec3 nearestOffset=vec3(0.0), gradientDirection=vec3(1.0,0.0,0.0);
    for(int z=-1; z<=1; ++z)
    for(int y=-1; y<=1; ++y)
    for(int x=-1; x<=1; ++x) {
        vec3 b=vec3(float(x), float(y), float(z));
        vec3 h = starHash(cell+b+vec3(seed,17.0,43.0));
        vec3 h2= starHash(cell+b+vec3(59.0,seed+101.0,137.0));
        vec3 site = 0.16+0.68*h + 0.13*sin(STAR_TAU*h2 + t*(0.65+0.45*h));
        vec3 d=b+site-f;
        float dd=dot(d,d);
        if(dd<f1) {
            f2=f1;
            f1=dd;
            cellValue=h2.x;
            nearestOffset=-d;
            gradientDirection=vec3(h2.y, h2.z, h.y)-0.5;
        }
        else if(dd<f2) { f2=dd; }
    }
    StarCell result;
    result.nearestDistance=sqrt(f1);
    result.nextDistance=sqrt(f2);
    result.value=cellValue;
    result.gradient=dot(nearestOffset, gradientDirection)
                   *inversesqrt(max(dot(gradientDirection, gradientDirection), 1e-8));
    return result;
}

// Fade cell-specific offsets and ramps into the common dark boundary.
float starCellBrightness(StarCell cell, float px) {
    float gap = max(cell.nextDistance-cell.nearestDistance, 0.0);
    float width = 0.20;
    float lane = exp(-gap*gap/(width*width));
    float interior = 1.0-lane;
    return 0.85-1.65*lane
         +(0.40*(cell.value-0.5) + 0.65*cell.gradient
           +0.35*(0.7-cell.nearestDistance))*interior;
}

// Generic cellular granulation-like signal around zero mean.
float starCellularSignal(vec3 p, float px, float t, float seed) {
    vec3 w = vec3(starNoise(p*0.55+vec3(0.0,0.0,t*0.08)),
                  starNoise(p*0.55+vec3(31.0,13.0,t*0.07)),
                  starNoise(p*0.55+vec3(7.0,61.0,-t*0.06))) - 0.5;
    StarCell c = starCells(p + 1.20*w, t, seed);
    float fine = (starNoise(p*3.8+vec3(11.0,27.0,t*0.19))-0.5)
               * (1.0-smoothstep(0.12,0.42,px));
    return starCellBrightness(c, px) + 0.40*fine;
}

//------------------------------------------------------------------------------
// Physics-inspired parameter derivation
//------------------------------------------------------------------------------
float starRoughDistance(vec2 xy, float phase, float seed) {
    float r = length(xy);
    float a = atan(xy.y, xy.x+1e-10);
    float rough = 1.0
                + 0.07*sin(5.0*a + phase)
                + 0.04*sin(9.0*a - 1.3*phase)
                + 0.08*(starNoise(vec3(xy*3.0, seed+phase))-0.5);
    return r/max(rough, 0.35);
}

// Circular azimuth has no seam. The logarithmic radial coordinate gives
// |dP/dr| = frequency/(4*r), |dP/(r*dtheta)| = frequency/r: local stretch 4:1.
vec3 starSpotTextureDomain(vec2 uv, float frequency, float phase, float t) {
    float rho = length(uv);
    vec2 direction = uv/max(rho, 1e-5);
    // The regularized center lies entirely inside the opaque umbra.
    return vec3(direction*frequency,
                0.25*frequency*log(max(rho, 0.20)) - 0.12*t + phase);
}

vec3 starSpotFilaments(vec2 uv, float radiusKm, float grainKm,
                       float phase, float t, float footprint) {
    float rho = length(uv);
    float frequency = max(4.0, radiusKm/(0.45*grainKm));
    vec3 domain = starSpotTextureDomain(uv, frequency, phase, t);
    float px = frequency*footprint/max(rho, 0.20);
    float visible = 1.0-smoothstep(0.25, 1.0, px);
    float fineVisible = 1.0-smoothstep(0.25, 1.0, 2.1*px);
    float strand = visible > 0.0 ? visible*(starNoise(domain)-0.5) : 0.0;
    float fine = fineVisible > 0.0 ? fineVisible*(starNoise(domain*2.1+17.0)-0.5) : 0.0;
    float bundle = (1.0-smoothstep(0.25, 1.0, 0.28*px))
                 *(starNoise(domain*0.28+39.0)-0.5);
    return vec3(1.7*strand + 0.65*fine + 0.55*bundle,
                0.19*bundle + 0.12*strand + 0.045*fine,
                0.065*bundle + 0.075*strand + 0.025*fine);
}

double starLatitudeSinSquared(double latitude)
{
    double x = latitude * latitude;
    double s = latitude * (1.0LF + x * (-1.0LF / 6.0LF + x * (1.0LF / 120.0LF
        + x * (-1.0LF / 5040.0LF + x * (1.0LF / 362880.0LF + x * (-1.0LF / 39916800.0LF
        + x * (1.0LF / 6227020800.0LF + x * (-1.0LF / 1307674368000.0LF))))))));
    return s * s;
}

SpotField starSpotField(vec3 n, double elapsed, double groupClock, float tgran, float footprint,
                        StarSurfaceData p, StarDerivedParams d) {
    SpotField outF;
    outF.uvOther = vec2(0.0);
    outF.phaseOther = 0.0;
    outF.firstWeight = 1.0;
    outF.filament = 0.0;
    outF.pen = 0.0;
    outF.umb = 0.0;
    outF.rho = 2.0;
    outF.uv  = vec2(0.0);
    outF.phase = 0.0;
    outF.outerRadiusRad = d.groupOuterRadiusRad;
    if(d.groupCount <= 0) return outF;

    
    for(int i=0; i<STAR_MAX_GROUPS; ++i) {
        if(i >= d.groupCount) break;
        vec3 h0 = starHash(vec3(float(i), p.Grain.w, 901.0));
        double clock = groupClock + double(h0.x);
        int generation = int(floor(clock));
        float age = float(fract(clock));
        vec3 h = vec3(starHashU(uvec3(i + 127, uint(p.Grain.w), uint(generation))) >> 8u) * (1.0/16777216.0);
        vec3 j = vec3(starHashU(uvec3(i + 397, uint(p.Grain.w) + 53u, uint(generation))) >> 8u) * (1.0/16777216.0);

        float envelope = smoothstep(0.0, 0.16, age) * (1.0-smoothstep(0.68, 1.0, age));
        float radius = d.groupOuterRadiusRad * (0.60 + 0.95*j.x) * sqrt(max(envelope, 0.0));
        float resolved = smoothstep(0.20*footprint, 1.4*footprint, radius);
        if(radius < 1e-6 || resolved <= 0.0) continue;

        precise float lat0 = d.activityLatitudeDeg + d.activitySpreadDeg*(2.0*h.y-1.0);
        float lat = radians(clamp(lat0, 0.0, 80.0));
        if(h.z < 0.5) lat = -lat;
        float sl=sin(lat), cl=cos(lat);
        float lon = STAR_TAU*h.x + p.SpotLongitude[i] + float(mod(elapsed * (p.Omega - p.Shear * starLatitudeSinSquared(double(clamp(lat0, 0.0, 80.0)) * (3.14159265358979323846LF / 180.0LF))), 6.28318530717958647692LF));
        float sn=sin(lon), cs=cos(lon);
        vec3 center = vec3(cl*sn, sl, cl*cs);

        float nc = dot(n, center);
        if(nc < cos(min(1.2, 3.3*radius + 3.0*footprint))) continue;

        vec3 east = normalize(vec3(cs, 0.0, -sn));
        vec3 north = normalize(cross(center, east));
        vec2 xy = vec2(dot(n, east), dot(n, north))/max(sin(radius), 1e-6);

        // Simple Joy's-law-like tilt and mild north-south asymmetry.
        float tilt = (j.y-0.5)*0.9 + 0.14*sign(lat)*(abs(lat)/radians(30.0));
        float ct=cos(tilt), st=sin(tilt);
        xy = mat2(ct, st, -st, ct) * xy;
        xy.y *= 1.02 + 0.30*j.z;

        vec2 c1 = vec2(-0.38,  0.06);
        vec2 c2 = vec2( 0.62, -0.08);
        vec2 uv1 = xy-c1;
        vec2 uv2 = (xy-c2)/0.68;
        float phase1 = STAR_TAU*j.z + 0.4*age;
        float phase2 = STAR_TAU*(j.z+0.27) + 0.3*age;
        float d1 = starRoughDistance(uv1, phase1, p.Grain.w+11.0*float(i));
        float d2 = starRoughDistance(uv2, phase2, p.Grain.w+19.0*float(i));

        float localFootprint = footprint*(1.02+0.30*j.z)/max(sin(radius), 1e-6);
        float aa1 = max(0.003, localFootprint);
        float aa2 = max(0.003, localFootprint/0.68);
        float radiusKm = radius*STAR_RSUN_KM*d.radiusSolar;
        float t = tgran;
        vec3 f1 = starSpotFilaments(uv1, radiusKm, d.granuleDiameterKm,
                                   phase1, t, localFootprint);
        vec3 f2 = starSpotFilaments(uv2, 0.68*radiusKm, d.granuleDiameterKm,
                                   phase2, t, localFootprint/0.68);

        // Bright filaments penetrate the umbra and extend into quiet granulation.
        float umb1 = 1.0-smoothstep(0.355-aa1, 0.395+aa1, d1+f1.z);
        float umb2 = 1.0-smoothstep(0.355-aa2, 0.395+aa2, d2+f2.z);
        float umb = max(umb1, umb2);
        float pen1 = 1.0-smoothstep(0.91-aa1, 1.015+aa1, d1-f1.y);
        float pen2 = 1.0-smoothstep(0.91-aa2, 1.015+aa2, d2-f2.y);
        float pen = max(pen1, pen2);
        // A few cells across, with a slightly irregular transition instead of a cut.
        float transition = d2-d1
                         +0.045*(starNoise(vec3(xy*5.0, phase1))-0.5);
        float firstWeight = smoothstep(-0.22, 0.22, transition);
        float weight1 = firstWeight*pen1;
        float weight2 = (1.0-firstWeight)*pen2;
        firstWeight = weight1/max(weight1+weight2, 1e-6);
        pen = max(pen, umb);
        pen *= resolved;
        umb *= resolved;

        // Keep the dominant nearby group; overlaps are rare and visually acceptable.
        if(pen > outF.pen) {
            outF.pen = pen;
            outF.umb = umb;
            outF.uv = uv1;
            outF.uvOther = uv2;
            outF.rho = mix(d2, d1, firstWeight);
            outF.phase = phase1;
            outF.phaseOther = phase2;
            outF.outerRadiusRad = radius;
            outF.firstWeight = firstWeight;
            outF.filament = mix(f2.x, f1.x, firstWeight);
        } else {
            outF.umb = max(outF.umb, umb);
        }
    }
    return outF;
}

//------------------------------------------------------------------------------
// Spectrum and limb darkening
//------------------------------------------------------------------------------
vec3 starLimbDarkening(float mu, vec3 u1, vec3 u2) {
    float x = 1.0-clamp(mu, 0.0, 1.0);
    vec3 profile = max(vec3(0.0), vec3(1.0)-u1*x-u2*x*x);
    vec3 normalization = vec3(1.0)-u1/3.0-u2/6.0;
    return profile/max(normalization, vec3(0.05));
}

//------------------------------------------------------------------------------
// Main physically constrained API
//------------------------------------------------------------------------------
float starPenumbralCells(vec2 uv, float angularRadius, float radiusKm,
                         float grainKm, float phase, float t, float footprint, float seed) {
    float frequency = max(4.0, angularRadius*radiusKm/(0.45*grainKm));
    vec3 domain = starSpotTextureDomain(uv, frequency, phase, t);
    float px = 1.32*frequency*footprint/(angularRadius*max(length(uv), 0.20));
    float visible = 1.0-smoothstep(0.20, 1.0, px);
    if(visible <= 0.0) return 0.0;
    return visible*starCellBrightness(starCells(domain, 0.82*t, seed+31.0), px);
}

float starUmbralGrains(vec2 km, float grainKm, float phase, float t) {
    vec3 domain = vec3(km/(1.35*grainKm), 0.55*t+phase+13.0);
    return 0.18*(starNoise(domain*1.4)-0.5)
         + 0.12*(starNoise(domain*3.0+vec3(7.0))-0.5);
}

vec3 starSurfaceSample(vec3 n, vec3 geometricNormal, vec3 towardObserver, double elapsed, double groupClock,
                       float tgran, float angularPixelFootprint, StarSurfaceData p, StarDerivedParams d) {
    float mu = dot(geometricNormal, towardObserver);
    if(mu <= 0.0) return vec3(0.0);

    float footprint = max(angularPixelFootprint, 1e-7);

    float phase = float(mod(p.Rotation + elapsed * p.Omega, 6.28318530717958647692LF));
    vec3 q = starRotateY(n, -phase);

    float radiusKm = STAR_RSUN_KM*d.radiusSolar;
    float granFreq = radiusKm/max(d.granuleDiameterKm, 1.0);
    float pxQuiet = granFreq*footprint;
    float quietVisible = d.quietContrast > 0.0 ? 1.0-smoothstep(0.22, 0.95, pxQuiet) : 0.0;

    vec3 pQuiet = q*granFreq + vec3(0.13, -0.19, 0.17)*tgran;
    float gQuiet = (quietVisible > 0.0) ? starCellularSignal(pQuiet, pxQuiet, tgran, d.seed) : 0.0;

    SpotField sf = starSpotField(n, elapsed, groupClock, tgran, footprint, p, d);

    float Tlocal = d.Teff;
    float quietThermalSignal = d.quietContrast * gQuiet;
    Tlocal *= quietVisible > 0.0 ? pow((1.0 + quietThermalSignal) / (1.0 + d.quietContrast * 0.0975978922856), 0.25) : 1.0;
    vec3 quietSample = starBlackbodyRGB(Tlocal);
    vec3 quietFiltered = mix(p.QuietMean.rgb, quietSample, quietVisible);

    if(sf.pen > 1e-5) {
        // Shade both complete fields only inside their shared transition band.
        float weight = sf.firstWeight;
        float gPen = 0.0;
        if(sf.umb < 1.0) {
            if(weight > 0.0) {
                gPen += weight*starPenumbralCells(sf.uv, sf.outerRadiusRad, radiusKm,
                         d.granuleDiameterKm, sf.phase, tgran, footprint, d.seed);
            }
            if(weight < 1.0) {
                gPen += (1.0-weight)*starPenumbralCells(sf.uvOther, 0.68*sf.outerRadiusRad,
                         radiusKm, d.granuleDiameterKm, sf.phaseOther, tgran, footprint, d.seed);
            }
        }
        float filamentBoost = 0.18*gPen + 0.04*sf.filament;

        float Tpen = d.Tpen * (1.0 + filamentBoost);
        Tlocal = mix(Tlocal, Tpen, clamp(sf.pen, 0.0, 1.0));

        if(sf.umb > 1e-5) {
            float gUmb = 0.0;
            if(weight > 0.0) {
                vec2 km = sf.uv*(sf.outerRadiusRad*radiusKm);
                gUmb += weight*starUmbralGrains(km, d.granuleDiameterKm, sf.phase, tgran);
            }
            if(weight < 1.0) {
                vec2 km = sf.uvOther*(0.68*sf.outerRadiusRad*radiusKm);
                gUmb += (1.0-weight)*starUmbralGrains(km, d.granuleDiameterKm, sf.phaseOther, tgran);
            }
            float Tumb = d.Tumb * (1.0 + 0.05*gUmb);
            Tlocal = mix(Tlocal, Tumb, clamp(sf.umb, 0.0, 1.0));
        }
    }

    vec3 radiance = starBlackbodyRGB(Tlocal) + (1.0 - sf.pen) * (quietFiltered - quietSample);
    return radiance * starLimbDarkening(mu, d.limbU1, d.limbU2);
}

// Display helpers.
StarDerivedParams starUnpack(StarSurfaceData p)
{
    StarDerivedParams d;
    d.Teff = p.Thermal.x;
    d.Tumb = p.Thermal.y;
    d.Tpen = p.Thermal.z;
    d.quietContrast = p.Thermal.w;
    d.radiusSolar = p.Grain.x / STAR_RSUN_KM;
    d.granuleDiameterKm = p.Grain.y;
    d.granuleLifetimeSec = p.Grain.z;
    d.seed = p.Grain.w;
    d.groupOuterRadiusRad = p.Spots.x;
    d.groupLifetimeSec = p.Spots.y;
    d.activityLatitudeDeg = p.Spots.z;
    d.activitySpreadDeg = p.Spots.w;
    d.groupCount = int(p.Activity.x);
    d.limbU1 = p.Limb1.rgb;
    d.limbU2 = p.Limb2.rgb;
    return d;
}

vec3 starLocalVector(vec3 v, vec4 orientation)
{
    vec3 q = -orientation.xyz;
    return v + 2.0 * cross(q, cross(q, v) + orientation.w * v);
}

// 时钟先在 double 中减去编辑历元，周期相位缩小后再进入昂贵的 FP32 纹理。
double starElapsed(StarSurfaceData p, float offset, vec2 delay)
{
    return ((double(Scene.MaterialSecondsHigh) - double(delay.x)) - p.Epoch)
        + (double(Scene.MaterialSecondsLow) - double(delay.y))
        + double(offset) / double(Scene.CatalogTimeScale);
}

vec3 starSurfaceRadiance(uint index, vec3 normal, vec3 geometricNormal, vec3 towardObserver, float offset, float footprint, vec2 delay)
{
    StarSurfaceData p = StarSurfaces[index];
    StarDerivedParams d = starUnpack(p);
    vec3 n = starLocalVector(normal, p.Orientation);
    vec3 geometry = starLocalVector(geometricNormal, p.Orientation);
    vec3 view = starLocalVector(towardObserver, p.Orientation);
    double elapsed = starElapsed(p, offset, delay);
    double granulation = p.Granulation + elapsed * p.GranRate;
    double groups = p.Groups + elapsed * p.GroupRate;
    // 噪声平移和细胞振荡有多个频率，不能分别截断 t 后硬拼。重叠窗口在边界连续换代。
    double window = floor(granulation / 4096.0);
    float local = float(granulation - window * 4096.0);
    float blend = smoothstep(4032.0, 4096.0, local);
    float seed = d.seed;
    d.seed = float(starHashU(uvec3(uint(seed), uint(int(window)), 173u)).x & 0xffffffu);
    // 黑子种子来自持久参数，噪声窗口仅改变米粒实现。
    vec3 a = starSurfaceSample(n, geometry, view, elapsed, groups, local, footprint, p, d);
    if (blend > 0.0)
    {
        d.seed = float(starHashU(uvec3(uint(seed), uint(int(window)) + 1u, 173u)).x & 0xffffffu);
        vec3 b = starSurfaceSample(n, geometry, view, elapsed, groups, local - 4096.0, footprint, p, d);
        a = mix(a, b, blend);
    }
    return a * p.Normalization.rgb;
}

vec3 starSurfaceRadiance(uint index, vec3 normal, vec3 towardObserver, float offset, float footprint, vec2 delay)
{
    return starSurfaceRadiance(index, normal, normal, towardObserver, offset, footprint, delay);
}

// 黑子双斑的投影面积近似；未分辨恒星保留活动光变，不执行细胞纹理。
vec3 starDiskRadiance(uint index, vec3 towardObserver, float offset, vec2 delay)
{
    StarSurfaceData p = StarSurfaces[index];
    vec3 view = starLocalVector(towardObserver, p.Orientation);
    double elapsed = starElapsed(p, offset, delay);
    double clock = p.Groups + elapsed * p.GroupRate;
    vec3 quiet = p.QuietMean.rgb;
    vec3 result = quiet;
    vec3 pen = starBlackbodyRGB(p.Thermal.z) - quiet;
    vec3 umb = starBlackbodyRGB(p.Thermal.y) - starBlackbodyRGB(p.Thermal.z);
    for (int i = 0; i < int(p.Activity.x); ++i)
    {
        vec3 h0 = starHash(vec3(float(i), p.Grain.w, 901.0));
        double groupClock = clock + double(h0.x);
        uint generation = uint(int(floor(groupClock)));
        float age = float(fract(groupClock));
        vec3 h = vec3(starHashU(uvec3(i + 127, uint(p.Grain.w), generation)) >> 8u) * (1.0/16777216.0);
        vec3 j = vec3(starHashU(uvec3(i + 397, uint(p.Grain.w) + 53u, generation)) >> 8u) * (1.0/16777216.0);
        float envelope = smoothstep(0.0, 0.16, age) * (1.0 - smoothstep(0.68, 1.0, age));
        float radius = p.Spots.x * (0.60 + 0.95 * j.x) * sqrt(envelope);
        if (radius == 0.0) continue;
        precise float lat0 = p.Spots.z + p.Spots.w * (2.0 * h.y - 1.0);
        float latitude = radians(clamp(lat0, 0.0, 80.0)) * (h.z < 0.5 ? -1.0 : 1.0);
        double sin2 = starLatitudeSinSquared(double(clamp(lat0, 0.0, 80.0)) * (3.14159265358979323846LF / 180.0LF));
        float longitude = STAR_TAU * h.x + p.SpotLongitude[i]
            + float(mod(elapsed * (p.Omega - p.Shear * sin2), 6.28318530717958647692LF));
        vec3 center = vec3(cos(latitude) * sin(longitude), sin(latitude), cos(latitude) * cos(longitude));
        float mu = dot(center, view);
        if (mu <= -radius) continue;
        float projected = max(mu, 0.0);
        if (mu < radius)
        {
            float x = mu / radius;
            float edge = sqrt(max(0.0, 1.0 - x*x));
            projected = mu * (acos(-x) + x * edge) / STAR_PI + radius * (2.0 / (3.0 * STAR_PI)) * edge*edge*edge;
        }
        float area = radius * radius * projected / (1.02 + 0.30 * j.z);
        result += area * (1.268924924 * pen + 0.20565 * umb)
            * starLimbDarkening(max(mu, 0.0), p.Limb1.rgb, p.Limb2.rgb);
    }
    return max(result, vec3(0.0)) * p.Normalization.rgb;
}
#endif
