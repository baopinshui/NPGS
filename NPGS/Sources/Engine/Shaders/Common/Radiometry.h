#ifndef NPGS_RADIOMETRY
#define NPGS_RADIOMETRY

#ifdef __cplusplus
#include <array>
#include <glm/glm.hpp>
namespace Npgs::Radiometry
{
using glm::vec2;
using glm::vec3;
using glm::vec4;
using glm::min;
using glm::max;
using glm::clamp;
using glm::mix;
using glm::smoothstep;
using glm::exp;
using glm::exp2;
using glm::log;
using glm::log2;
using glm::pow;
using glm::sqrt;
using glm::abs;
using glm::floor;
using glm::dot;
#endif

// RGB = XYZtoLinearSRGB * integral(L_lambda * CIE1931_xyz, dLambda)。
// 不乘 683、不按白点亮度归一；单位 W m^-2 sr^-1，Y 是响应加权值而非全波段功率。
// 旧素材仅作分布模板；参考、积分与系数复现见 LinearRadiance20261011/Calibrate.py。
const float kSkyRadianceScale = 1.2853324211e-5f;       // Universe0 全球平均 Y = 1e-7f
const float kNebulaRadianceScale = 1.8286159096e-7f;    // 模板 Y=1 对应 10000 R 的 H-alpha 加权 Y
const float kThermalRadianceScale = 4.4985636587e6f;    // 模板 Y=1 对应 6500 K 黑体加权 Y


#ifdef __cplusplus
#define RADIOMETRY_INLINE inline
#else
#define RADIOMETRY_INLINE
#endif

// Planck/CIE 1931 谱积分的对数 Hermite 表；生成器与误差验证随材质测试保存。
#ifdef __cplusplus
inline const vec3 ThermalLogXyz[96] = {
#else
const vec3 ThermalLogXyz[96] = vec3[96](
#endif
    vec3(-2.4861187895e+02f, -2.5008133559e+02f, -3.1526952968e+02f),
    vec3(-2.0919731384e+02f, -2.1066677046e+02f, -2.6489722141e+02f),
    vec3(-1.7582880905e+02f, -1.7729826566e+02f, -2.2228555032e+02f),
    vec3(-1.4753673350e+02f, -1.4900618995e+02f, -1.8620677690e+02f),
    vec3(-1.2348690767e+02f, -1.2495635949e+02f, -1.5562189921e+02f),
    vec3(-1.0294695531e+02f, -1.0441632430e+02f, -1.2965542229e+02f),
    vec3(-8.5255710412e+01f, -8.6724188534e+01f, -1.0757439224e+02f),
    vec3(-6.9828466078e+01f, -7.1291444125e+01f, -8.8766642413e+01f),
    vec3(-5.6241418363e+01f, -5.7685221671e+01f, -7.2712754691e+01f),
    vec3(-4.4284906222e+01f, -4.5687045805e+01f, -5.8949964109e+01f),
    vec3(-3.3852841745e+01f, -3.5188001968e+01f, -4.7039728514e+01f),
    vec3(-2.4828663014e+01f, -2.6072638539e+01f, -3.6584716007e+01f),
    vec3(-1.7068935764e+01f, -1.8200368317e+01f, -2.7320438781e+01f),
    vec3(-1.0422252862e+01f, -1.1424069567e+01f, -1.9142570972e+01f),
    vec3(-4.7435661736e+00f, -5.6042647653e+00f, -1.2001679117e+01f),
    vec3(9.9607834417e-02f, -6.1485662782e-01f, -5.8266752129e+00f),
    vec3(4.2255403553e+00f, 3.6558126310e+00f, -5.2245176920e-01f),
    vec3(7.7385657560e+00f, 7.3057879728e+00f, 4.0137861104e+00f),
    vec3(1.0729932952e+01f, 1.0420859745e+01f, 7.8816149386e+00f),
    vec3(1.3278709751e+01f, 1.3075945553e+01f, 1.1172469684e+01f),
    vec3(1.5452701137e+01f, 1.5336385056e+01f, 1.3967990956e+01f),
    vec3(1.7309529807e+01f, 1.7259171714e+01f, 1.6339951444e+01f),
    vec3(1.8897955089e+01f, 1.8894136622e+01f, 1.8350946030e+01f),
    vec3(2.0259323178e+01f, 2.0285028206e+01f, 2.0055444600e+01f),
    vec3(2.1428938249e+01f, 2.1470381350e+01f, 2.1500944793e+01f),
    vec3(2.2437185905e+01f, 2.2484102807e+01f, 2.2728999425e+01f),
    vec3(2.3310349744e+01f, 2.3355802210e+01f, 2.3775965006e+01f),
    vec3(2.4071154317e+01f, 2.4110989300e+01f, 2.4673456180e+01f),
    vec3(2.4739120459e+01f, 2.4771273640e+01f, 2.5448620811e+01f),
    vec3(2.5330833166e+01f, 2.5354649510e+01f, 2.6124389652e+01f),
    vec3(2.5860200284e+01f, 2.5875877125e+01f, 2.6719802582e+01f),
    vec3(2.6338738332e+01f, 2.6346924078e+01f, 2.7250431737e+01f),
    vec3(2.6775884168e+01f, 2.6777417888e+01f, 2.7728865685e+01f),
    vec3(2.7179312184e+01f, 2.7175069917e+01f, 2.8165202206e+01f),
    vec3(2.7555234765e+01f, 2.7546047767e+01f, 2.8567507133e+01f),
    vec3(2.7908670693e+01f, 2.7895288070e+01f, 2.8942215182e+01f),
    vec3(2.8243674625e+01f, 2.8226751371e+01f, 2.9294464887e+01f),
    vec3(2.8563527318e+01f, 2.8543625741e+01f, 2.9628370224e+01f),
    vec3(2.8870890033e+01f, 2.8848487505e+01f, 2.9947236672e+01f),
    vec3(2.9167928239e+01f, 2.9143427300e+01f, 3.0253731093e+01f),
    vec3(2.9456409963e+01f, 2.9430148728e+01f, 3.0550014516e+01f),
    vec3(2.9737783722e+01f, 2.9710045602e+01f, 3.0837845714e+01f),
    vec3(3.0013240259e+01f, 2.9984262587e+01f, 3.1118662085e+01f),
    vec3(3.0283761519e+01f, 3.0253743005e+01f, 3.1393642990e+01f),
    vec3(3.0550159641e+01f, 3.0519266694e+01f, 3.1663759559e+01f),
    vec3(3.0813108102e+01f, 3.0781480151e+01f, 3.1929814064e+01f),
    vec3(3.1073166723e+01f, 3.1040920663e+01f, 3.2192471203e+01f),
    vec3(3.1330801830e+01f, 3.1298035728e+01f, 3.2452283110e+01f),
    vec3(3.1586402586e+01f, 3.1553198772e+01f, 3.2709709448e+01f),
    vec3(3.1840294287e+01f, 3.1806721919e+01f, 3.2965133653e+01f),
    vec3(3.2092749220e+01f, 3.2058866431e+01f, 3.3218876114e+01f),
    vec3(3.2343995582e+01f, 3.2309851258e+01f, 3.3471204938e+01f),
    vec3(3.2594224813e+01f, 3.2559860089e+01f, 3.3722344764e+01f),
    vec3(3.2843597666e+01f, 3.2809047166e+01f, 3.3972484014e+01f),
    vec3(3.3092249224e+01f, 3.3057542104e+01f, 3.4221780878e+01f),
    vec3(3.3340293075e+01f, 3.3305453895e+01f, 3.4470368272e+01f),
    vec3(3.3587824787e+01f, 3.3552874241e+01f, 3.4718357950e+01f),
    vec3(3.3834924804e+01f, 3.3799880330e+01f, 3.4965843927e+01f),
    vec3(3.4081660863e+01f, 3.4046537164e+01f, 3.5212905335e+01f),
    vec3(3.4328090028e+01f, 3.4292899497e+01f, 3.5459608803e+01f),
    vec3(3.4574260378e+01f, 3.4539013467e+01f, 3.5706010457e+01f),
    vec3(3.4820212437e+01f, 3.4784917960e+01f, 3.5952157586e+01f),
    vec3(3.5065980366e+01f, 3.5030645756e+01f, 3.6198090045e+01f),
    vec3(3.5311592966e+01f, 3.5276224495e+01f, 3.6443841430e+01f),
    vec3(3.5557074525e+01f, 3.5521677483e+01f, 3.6689440067e+01f),
    vec3(3.5802445528e+01f, 3.5767024378e+01f, 3.6934909842e+01f),
    vec3(3.6047723252e+01f, 3.6012281758e+01f, 3.7180270899e+01f),
    vec3(3.6292922270e+01f, 3.6257463609e+01f, 3.7425540228e+01f),
    vec3(3.6538054878e+01f, 3.6502581730e+01f, 3.7670732161e+01f),
    vec3(3.6783131447e+01f, 3.6747646075e+01f, 3.7915858789e+01f),
    vec3(3.7028160730e+01f, 3.6992665041e+01f, 3.8160930312e+01f),
    vec3(3.7273150109e+01f, 3.7237645714e+01f, 3.8405955335e+01f),
    vec3(3.7518105815e+01f, 3.7482594074e+01f, 3.8650941120e+01f),
    vec3(3.7763033105e+01f, 3.7727515164e+01f, 3.8895893792e+01f),
    vec3(3.8007936415e+01f, 3.7972413241e+01f, 3.9140818522e+01f),
    vec3(3.8252819489e+01f, 3.8217291899e+01f, 3.9385719671e+01f),
    vec3(3.8497685484e+01f, 3.8462154168e+01f, 3.9630600921e+01f),
    vec3(3.8742537067e+01f, 3.8707002606e+01f, 3.9875465377e+01f),
    vec3(3.8987376488e+01f, 3.8951839372e+01f, 4.0120315661e+01f),
    vec3(3.9232205644e+01f, 3.9196666288e+01f, 4.0365153985e+01f),
    vec3(3.9477026137e+01f, 3.9441484891e+01f, 4.0609982216e+01f),
    vec3(3.9721839320e+01f, 3.9686296479e+01f, 4.0854801929e+01f),
    vec3(3.9966646333e+01f, 3.9931102146e+01f, 4.1099614453e+01f),
    vec3(4.0211448140e+01f, 4.0175902816e+01f, 4.1344420910e+01f),
    vec3(4.0456245552e+01f, 4.0420699270e+01f, 4.1589222247e+01f),
    vec3(4.0701039256e+01f, 4.0665492165e+01f, 4.1834019264e+01f),
    vec3(4.0945829831e+01f, 4.0910282056e+01f, 4.2078812633e+01f),
    vec3(4.1190617764e+01f, 4.1155069413e+01f, 4.2323602926e+01f),
    vec3(4.1435403468e+01f, 4.1399854630e+01f, 4.2568390621e+01f),
    vec3(4.1680187291e+01f, 4.1644638042e+01f, 4.2813176124e+01f),
    vec3(4.1924969526e+01f, 4.1889419931e+01f, 4.3057959777e+01f),
    vec3(4.2169750421e+01f, 4.2134200534e+01f, 4.3302741869e+01f),
    vec3(4.2414530186e+01f, 4.2378980052e+01f, 4.3547522643e+01f),
    vec3(4.2659308996e+01f, 4.2623758653e+01f, 4.3792302306e+01f),
    vec3(4.2904087000e+01f, 4.2868536482e+01f, 4.4037081030e+01f),
    vec3(4.3148864326e+01f, 4.3113313659e+01f, 4.4281858962e+01f)
#ifdef __cplusplus
};
#else
);
#endif
#ifdef __cplusplus
inline const vec3 ThermalLogSlope[96] = {
#else
const vec3 ThermalLogSlope[96] = vec3[96](
#endif
    vec3(4.2801252043e+01f, 4.2801252055e+01f, 5.4715260641e+01f),
    vec3(3.6217001214e+01f, 3.6217001225e+01f, 4.6270154184e+01f),
    vec3(3.0681068779e+01f, 3.0681068800e+01f, 3.9157274174e+01f),
    vec3(2.6041552609e+01f, 2.6041553195e+01f, 3.3173025575e+01f),
    vec3(2.2179587474e+01f, 2.2179602558e+01f, 2.8142308899e+01f),
    vec3(1.9010398370e+01f, 1.9010631735e+01f, 2.3912456278e+01f),
    vec3(1.6471201473e+01f, 1.6473311671e+01f, 2.0351170751e+01f),
    vec3(1.4455470625e+01f, 1.4465991094e+01f, 1.7350280585e+01f),
    vec3(1.2750974143e+01f, 1.2780399972e+01f, 1.4833973059e+01f),
    vec3(1.1177623373e+01f, 1.1231924465e+01f, 1.2764797462e+01f),
    vec3(9.7059133686e+00f, 9.7853510659e+00f, 1.1123874046e+01f),
    vec3(8.3667413021e+00f, 8.4691989565e+00f, 9.8310295470e+00f),
    vec3(7.1781830649e+00f, 7.3000950171e+00f, 8.7124536229e+00f),
    vec3(6.1394506940e+00f, 6.2758334643e+00f, 7.6502378874e+00f),
    vec3(5.2400246429e+00f, 5.3848035256e+00f, 6.6435400031e+00f),
    vec3(4.4660276372e+00f, 4.6126056459e+00f, 5.7226310037e+00f),
    vec3(3.8032111528e+00f, 3.9450500280e+00f, 4.9031242896e+00f),
    vec3(3.2380327535e+00f, 3.3691758500e+00f, 4.1860224365e+00f),
    vec3(2.7578647699e+00f, 2.8734324937e+00f, 3.5648981324e+00f),
    vec3(2.3509718804e+00f, 2.4476085989e+00f, 3.0304176004e+00f),
    vec3(2.0065923936e+00f, 2.0827494429e+00f, 2.5725747093e+00f),
    vec3(1.7151667579e+00f, 1.7711107675e+00f, 2.1817606132e+00f),
    vec3(1.4685515607e+00f, 1.5060957593e+00f, 1.8492871025e+00f),
    vec3(1.2600497941e+00f, 1.2821002081e+00f, 1.5676087840e+00f),
    vec3(1.0842311019e+00f, 1.0942520131e+00f, 1.3303045627e+00f),
    vec3(9.3663597928e-01f, 9.3812290721e-01f, 1.1318568636e+00f),
    vec3(8.1347345550e-01f, 8.0952439647e-01f, 9.6733922836e-01f),
    vec3(7.1138489411e-01f, 7.0444664381e-01f, 8.3216385631e-01f),
    vec3(6.2730732865e-01f, 6.1911462819e-01f, 7.2198179445e-01f),
    vec3(5.5843128352e-01f, 5.5008966462e-01f, 6.3272204620e-01f),
    vec3(5.0221712294e-01f, 4.9435252448e-01f, 5.6069096488e-01f),
    vec3(4.5642643965e-01f, 4.4933884974e-01f, 5.0265712286e-01f),
    vec3(4.1913925292e-01f, 4.1292777299e-01f, 4.5588603332e-01f),
    vec3(3.8874768721e-01f, 3.8339901151e-01f, 4.1812461688e-01f),
    vec3(3.6393011446e-01f, 3.5937522900e-01f, 3.8755211605e-01f),
    vec3(3.4361435638e-01f, 3.3976209529e-01f, 3.6271589692e-01f),
    vec3(3.2693774074e-01f, 3.2369319310e-01f, 3.4246559736e-01f),
    vec3(3.1320913941e-01f, 3.1048285127e-01f, 3.2589318030e-01f),
    vec3(3.0187557470e-01f, 2.9958748585e-01f, 3.1228199826e-01f),
    vec3(2.9249422037e-01f, 2.9057476185e-01f, 3.0106530493e-01f),
    vec3(2.8470962649e-01f, 2.8309939512e-01f, 2.9179333372e-01f),
    vec3(2.7823553889e-01f, 2.7688433976e-01f, 2.8410758205e-01f),
    vec3(2.7284054654e-01f, 2.7170622445e-01f, 2.7772089772e-01f),
    vec3(2.6833681523e-01f, 2.6738408659e-01f, 2.7240211676e-01f),
    vec3(2.6457126112e-01f, 2.6377064236e-01f, 2.6796421674e-01f),
    vec3(2.6141863079e-01f, 2.6074549829e-01f, 2.6425516244e-01f),
    vec3(2.5877606200e-01f, 2.5820984826e-01f, 2.6115080537e-01f),
    vec3(2.5655879213e-01f, 2.5608230841e-01f, 2.5854934968e-01f),
    vec3(2.5469675654e-01f, 2.5429562690e-01f, 2.5636701462e-01f),
    vec3(2.5313187853e-01f, 2.5279406929e-01f, 2.5453461461e-01f),
    vec3(2.5181589921e-01f, 2.5153132846e-01f, 2.5299484612e-01f),
    vec3(2.5070863041e-01f, 2.5046884425e-01f, 2.5170012224e-01f),
    vec3(2.4977654123e-01f, 2.4957444520e-01f, 2.5061083422e-01f),
    vec3(2.4899160885e-01f, 2.4882124493e-01f, 2.4969394789e-01f),
    vec3(2.4833038016e-01f, 2.4818674144e-01f, 2.4892186462e-01f),
    vec3(2.4777320230e-01f, 2.4765207868e-01f, 2.4827149247e-01f),
    vec3(2.4730358940e-01f, 2.4720143891e-01f, 2.4772348546e-01f),
    vec3(2.4690769962e-01f, 2.4682154108e-01f, 2.4726161806e-01f),
    vec3(2.4657390207e-01f, 2.4650122530e-01f, 2.4687226904e-01f),
    vec3(2.4629241717e-01f, 2.4623110787e-01f, 2.4654399426e-01f),
    vec3(2.4605501732e-01f, 2.4600329410e-01f, 2.4626717218e-01f),
    vec3(2.4585477730e-01f, 2.4581113890e-01f, 2.4603370882e-01f),
    vec3(2.4568586571e-01f, 2.4564904665e-01f, 2.4583679189e-01f),
    vec3(2.4554337049e-01f, 2.4551230389e-01f, 2.4567068545e-01f),
    vec3(2.4542315281e-01f, 2.4539693904e-01f, 2.4553055808e-01f),
    vec3(2.4532172445e-01f, 2.4529960483e-01f, 2.4541233905e-01f),
    vec3(2.4523614492e-01f, 2.4521747956e-01f, 2.4531259767e-01f),
    vec3(2.4516393502e-01f, 2.4514818417e-01f, 2.4522844202e-01f),
    vec3(2.4510300413e-01f, 2.4508971248e-01f, 2.4515743390e-01f),
    vec3(2.4505158912e-01f, 2.4504037254e-01f, 2.4509751734e-01f),
    vec3(2.4500820285e-01f, 2.4499873727e-01f, 2.4504695841e-01f),
    vec3(2.4497159089e-01f, 2.4496360289e-01f, 2.4500429468e-01f),
    vec3(2.4494069501e-01f, 2.4493395387e-01f, 2.4496829254e-01f),
    vec3(2.4491462242e-01f, 2.4490893347e-01f, 2.4493791132e-01f),
    vec3(2.4489261987e-01f, 2.4488781886e-01f, 2.4491227309e-01f),
    vec3(2.4487405184e-01f, 2.4487000016e-01f, 2.4489063714e-01f),
    vec3(2.4485838209e-01f, 2.4485496276e-01f, 2.4487237850e-01f),
    vec3(2.4484515812e-01f, 2.4484227244e-01f, 2.4485696986e-01f),
    vec3(2.4483399813e-01f, 2.4483156281e-01f, 2.4484396627e-01f),
    vec3(2.4482457993e-01f, 2.4482252468e-01f, 2.4483299226e-01f),
    vec3(2.4481663164e-01f, 2.4481489713e-01f, 2.4482373103e-01f),
    vec3(2.4480992382e-01f, 2.4480846000e-01f, 2.4481591520e-01f),
    vec3(2.4480426286e-01f, 2.4480302748e-01f, 2.4480931918e-01f),
    vec3(2.4479948537e-01f, 2.4479844278e-01f, 2.4480375258e-01f),
    vec3(2.4479545345e-01f, 2.4479457357e-01f, 2.4479905471e-01f),
    vec3(2.4479205076e-01f, 2.4479130819e-01f, 2.4479509000e-01f),
    vec3(2.4478917909e-01f, 2.4478855240e-01f, 2.4479174403e-01f),
    vec3(2.4478675557e-01f, 2.4478622668e-01f, 2.4478892022e-01f),
    vec3(2.4478471025e-01f, 2.4478426389e-01f, 2.4478653710e-01f),
    vec3(2.4478298412e-01f, 2.4478260742e-01f, 2.4478452587e-01f),
    vec3(2.4478152735e-01f, 2.4478120944e-01f, 2.4478282851e-01f),
    vec3(2.4478029793e-01f, 2.4478002962e-01f, 2.4478139603e-01f),
    vec3(2.4477926036e-01f, 2.4477903392e-01f, 2.4478018710e-01f),
    vec3(2.4477838471e-01f, 2.4477819361e-01f, 2.4477916682e-01f),
    vec3(2.4477764570e-01f, 2.4477748442e-01f, 2.4477830577e-01f),
    vec3(2.4477702202e-01f, 2.4477688591e-01f, 2.4477757908e-01f)
#ifdef __cplusplus
};
#else
);
#endif

RADIOMETRY_INLINE vec3 ThermalRadiance(float temperature)
{
    if (!(temperature > 0.0f)) return vec3(0.0f);
    float coordinate = (log2(max(temperature, 100.0f)) - 6.64385618977f) * 4.08540708401f;
    int index = int(clamp(floor(coordinate), 0.0f, 94.0f));
    float t = clamp(coordinate - float(index), 0.0f, 1.0f);
    vec3 a = ThermalLogXyz[index], b = ThermalLogXyz[index + 1];
    vec3 da = ThermalLogSlope[index], db = ThermalLogSlope[index + 1];
    vec3 logarithm = a + t * (da + t * (3.0f * (b - a) - 2.0f * da - db
        + t * (2.0f * (a - b) + da + db)));
    if (coordinate < 0.0f) logarithm = a + coordinate * da;
    vec3 xyz = exp2(logarithm) * max(1.0f, temperature / 1e9f);
    return max(vec3(3.2404542f * xyz.x - 1.5371385f * xyz.y - 0.4985314f * xyz.z,
        -0.9692660f * xyz.x + 1.8760108f * xyz.y + 0.0415560f * xyz.z,
        0.0556434f * xyz.x - 0.2040259f * xyz.y + 1.0572252f * xyz.z), vec3(0.0f));
}

// 默认 4/1/4 给出 B(T*g)；旧控制只修正相对物理黑体的幂次，不重复计入 g^4。
RADIOMETRY_INLINE vec3 ThermalSurfaceRadiance(float temperature, float shift,
    float blackbodyExponent, float colorExponent, float intensityExponent, float brightness)
{
    if (!(temperature > 0.0f) || brightness == 0.0f) return vec3(0.0f);
    float correction = brightness * pow(temperature / 6000.0f, blackbodyExponent - 4.0f)
        * pow(shift, intensityExponent - 4.0f * colorExponent);
    return ThermalRadiance(temperature * pow(shift, colorExponent)) * correction;
}

struct ThermalDiskParameters
{
    float Inner;
    float Outer;
    float Thickness;
    float Flare;
    float Argument;
    float Exponent;
    float Brightness;
    float Opacity;
    float Reddening;
    float Saturation;
};

RADIOMETRY_INLINE float ThermalDiskArgument(float mass, float spin, float charge, float rate)
{
    if (!(mass > 0.0f) || !(rate > 0.0f) || !(charge > 0.0f)) return 0.0f;
    float a = min(abs(spin), 0.99f);
    float z1 = 1.0f + pow(1.0f - a * a, 1.0f / 3.0f)
        * (pow(1.0f + a, 1.0f / 3.0f) + pow(1.0f - a, 1.0f / 3.0f));
    float z2 = sqrt(3.0f * a * a + z1 * z1);
    float rms = 3.0f + z2 - (spin < 0.0f ? -1.0f : 1.0f)
        * sqrt(max(0.0f, (3.0f - z1) * (3.0f + z1 + 2.0f * z2)));
    float energy = sqrt(max(0.001f, 1.0f - 2.0f / (3.0f * rms)));
    return 1.52491e30f / mass * charge * rate / energy;
}

// 零饱和度修饰为恒等变换；零色分量不能送入 GLSL 未定义的 pow(0, 0)。
RADIOMETRY_INLINE vec3 ThermalSaturation(vec3 color, float saturation)
{
    if (saturation != 0.0f)
    {
        // 保持原作按 R/G/B 顺序更新的颜色响应。
        color.r *= pow(3.0f * color.r / max(dot(color, vec3(1.0f)), 1e-30f), saturation);
        color.g *= pow(3.0f * color.g / max(dot(color, vec3(1.0f)), 1e-30f), saturation);
        color.b *= pow(3.0f * color.b / max(dot(color, vec3(1.0f)), 1e-30f), saturation);
    }
    return color;
}

RADIOMETRY_INLINE vec3 ThermalTint(vec3 emission, float transmission, float reddening, float saturation)
{
    float peak = max(max(emission.r, emission.g), emission.b);
    if (!(peak > 0.0f)) return vec3(0.0f);
    vec3 weight = emission / peak * pow(vec3(transmission), vec3(0.0f, 2.0f * reddening, 5.0f * reddening));
    vec3 color = weight / max(dot(weight, vec3(1.0f)), 1e-30f);
    color = ThermalSaturation(color, saturation);
    return color * dot(emission, vec3(1.0f));
}

// 发射与消光独立；透明极限保留 j*length，不能用不透明度直接乘掉发射。
RADIOMETRY_INLINE float ThermalEscape(float opticalDepth)
{
    return opticalDepth < 0.001f ? 1.0f - opticalDepth * (0.5f - opticalDepth / 6.0f)
        : (1.0f - exp(-opticalDepth)) / opticalDepth;
}

// 轴对称平均盘：保留旧径向、厚度、内圈与垂直明暗修饰，噪声取零扰动模板。
// 返回每 dr 的辐亮度乘投影面积，以及不透明投影面积；不按总光量归一。
struct ThermalDiskRingData
{
    float Radius;
    float Height;
    float Volume;
    float Emissivity;
    float Extinction;
    float Temperature;
    float Brightness;
    float FloorBrightness;
    float FaceBrightness;
    float IsotropicFraction;
    float AngularBoost;
};

RADIOMETRY_INLINE ThermalDiskRingData PrepareThermalDiskRing(ThermalDiskParameters p, float radius)
{
    const float pi = 3.14159265359f;
    float x = (radius - p.Inner) / (p.Outer - p.Inner);
    float shapeA = max(1.0f, (p.Outer - p.Inner) / 10.0f);
    float effective = shapeA == 1.0f ? x
        : 2.0f * shapeA * x / (sqrt(1.0f + 4.0f * shapeA * (shapeA - 1.0f) * x) + 1.0f);
    float density = pow(2.4f, 2.4f) / (pow(0.9f, 0.9f) * pow(1.5f, 1.5f))
        * pow(effective, 0.9f) * pow(1.0f - effective, 1.5f);
    float height = max(0.0f, p.Thickness + max(0.0f, radius - 3.0f) * p.Flare);
    float thickMix = 0.4f + 0.6f * clamp(height - 0.5f, 0.0f, 2.5f) / 2.5f;
    float perturbed = height * density * (thickMix + (1.0f - thickMix) * 0.40938389085f);
    float volume = 4.0f * pi * radius * perturbed;
    float dilution = mix(min(p.Outer, 25.0f), p.Outer,
        smoothstep(6.0f, max(0.05f * p.Outer, 12.0f), radius));
    float boost = max(5.0f / (max(p.Thickness, 0.2f) + 0.5f * p.Flare * dilution),
        100.0f / dilution * exp(-pow(20.0f * radius / dilution, 2.0f)));
    float innerBoost = mix(3.0f, 2.0f, clamp((p.Outer - 50.0f) / 50.0f, 0.0f, 1.0f));
    float innerWeight = pow(1.0f - clamp(6.0f * x, 0.0f, 1.0f), 2.0f);
    float noise = 0.69314718056f;
    if (radius > max(0.15379f * p.Outer, 0.15379f * 64.0f))
        noise *= mix(1.0f, clamp(1.05f * noise - 0.5f, 0.0f, 3.0f),
            0.5f + 0.5f * max(-1.0f, 1.0f - exp(-0.15f * (100.0f * radius / max(p.Outer, 64.0f) - 20.0f))));
    // 垂直密度的解析矩：<rho>=0.35f*d²，<rho²>=0.49f*d⁴/3；
    // 发光另带 0.2f+2|z|/h 的原修饰，积分后系数为 0.7f*(0.1f+1/3)。
    float emissivity = noise * 1.4f * 0.30333333333f * density * density * boost;
    float extinction = noise * (0.49f / 0.9f) * pow(density, 4.0f) * 0.125f * boost
        * max(p.Opacity, 0.0f) * (1.0f + (1.0f + innerBoost) * innerWeight);
    float brightness = 1.0f;
    brightness *= 1.0f + 1.2f * max(0.0f, min(1.0f, 3.0f - 2.0f * p.Thickness) * min(0.5f, 1.0f - 5.0f * p.Flare));
    brightness *= max(p.Brightness, 0.0f) * (1.0f + innerBoost * innerWeight) * min(1.0f, 1.3f * (1.0f - x));
    float profile = max(1.0f - sqrt(p.Inner / radius), 1e-6f) / (radius * radius * radius);
    float temperature = pow(max(p.Argument * profile, 0.0f), 0.25f);
    brightness *= pow(profile / 0.05665278f, 0.25f * max(p.Exponent, 0.0f));
    ThermalDiskRingData d;
    d.Radius = radius;
    d.Height = perturbed;
    d.Volume = volume;
    d.Emissivity = emissivity;
    d.Extinction = extinction;
    d.Temperature = temperature;
    d.Brightness = brightness;
    d.FloorBrightness = 0.05f * min(p.Outer / 1000.0f, 1000.0f / p.Outer);
    d.FaceBrightness = 0.55f * exp(-5.0f * effective);
    d.IsotropicFraction = clamp(height - 0.8f, 0.2f, 1.0f);
    d.AngularBoost = clamp(0.3f - 0.6f * (perturbed / max(density, 1e-6f) - 1.0f), 0.0f, 0.3f);
    return d;
}

RADIOMETRY_INLINE float ThermalDiskProjectedArea(ThermalDiskRingData d, float cosine)
{
    return 6.28318530718f * d.Radius * cosine
        + 4.0f * d.Height * sqrt(max(0.0f, 1.0f - cosine * cosine));
}

RADIOMETRY_INLINE vec4 ThermalDiskRingTransfer(ThermalDiskParameters p, ThermalDiskRingData d, float cosine,
    float area, vec3 spectrum)
{
    if (!(area > 0.0f) || !(d.Volume > 0.0f)) return vec4(0.0f);
    float column = d.Volume / area;
    float brightness = d.Brightness * (d.FloorBrightness + d.FaceBrightness
        * mix(0.2f + 0.8f * cosine, 1.0f, d.IsotropicFraction));
    brightness *= mix(1.0f, max(1.0f, cosine / 0.2f), d.AngularBoost);
    float tau = d.Extinction * column;
    vec3 emission = spectrum * (d.Emissivity * column * brightness
        * ThermalEscape((1.0f + 2.0f * p.Reddening) * tau));
    return vec4(ThermalTint(emission, exp(-0.5f * tau), p.Reddening, p.Saturation), 1.0f - exp(-tau));
}

RADIOMETRY_INLINE vec4 ThermalDiskRingRadiance(ThermalDiskParameters p, ThermalDiskRingData d, float cosine, float shift)
{
    float area = ThermalDiskProjectedArea(d, cosine);
    if (!(area > 0.0f) || !(d.Volume > 0.0f)) return vec4(0.0f);
    return ThermalDiskRingTransfer(p, d, cosine, area, ThermalRadiance(d.Temperature * shift));
}

RADIOMETRY_INLINE vec4 ThermalDiskRingShift(ThermalDiskParameters p, float radius, float cosine, float shift)
{
    ThermalDiskRingData d = PrepareThermalDiskRing(p, radius);
    return ThermalDiskRingRadiance(p, d, cosine, shift) * ThermalDiskProjectedArea(d, cosine);
}

RADIOMETRY_INLINE vec4 ThermalDiskFlatIntegral(ThermalDiskParameters p, float cosine)
{
    if (!(p.Outer > p.Inner) || !(p.Inner > 0.0f)) return vec4(0.0f);
    float step = log(p.Outer / p.Inner) / 48.0f;
    vec4 result = vec4(0.0f);
    for (int i = 0; i < 48; ++i)
    {
        float radius = p.Inner * exp((float(i) + 0.5f) * step);
        result += ThermalDiskRingShift(p, radius, cosine, 1.0f) * (radius * step);
    }
    return result;
}

// 单极弱场的环像面积：对方位角解析积分后，额外面积为 pi*Rs*(2-cos i) dr。
// 正视为 pi*Rs dr，侧视背像为 2*pi*Rs dr；当前盘半径单位为 Rs。
// 增量按各环的温度着色，不把内圈透镜像当成整个盘的等比例增亮。
RADIOMETRY_INLINE vec4 ThermalDiskRingImages(ThermalDiskParameters p, ThermalDiskRingData d, float cosine,
    vec3 spectrum, float rootRadius)
{
    float area = ThermalDiskProjectedArea(d, cosine);
    vec4 direct = ThermalDiskRingTransfer(p, d, cosine, area, spectrum) * area;
    // 背侧环像 b~sqrt(2*Rs*r)，按发射角估计柱深，避免薄盘侧视面积趋零时发散。
    float arcCosine = min(1.0f, cosine + (1.0f - cosine) * 0.90031631616f / rootRadius);
    vec4 arc = ThermalDiskRingTransfer(p, d, arcCosine, ThermalDiskProjectedArea(d, arcCosine), spectrum);
    return direct + arc * (3.14159265359f * (2.0f - cosine));
}

RADIOMETRY_INLINE vec4 ThermalDiskIntegral(ThermalDiskParameters p, float cosine)
{
    if (!(p.Outer > p.Inner) || !(p.Inner > 0.0f)) return vec4(0.0f);
    float step = log(p.Outer / p.Inner) / 48.0f;
    vec4 result = vec4(0.0f);
    for (int i = 0; i < 48; ++i)
    {
        float radius = p.Inner * exp((float(i) + 0.5f) * step);
        ThermalDiskRingData ring = PrepareThermalDiskRing(p, radius);
        if (!(ring.Volume > 0.0f)) continue;
        vec3 spectrum = ThermalRadiance(ring.Temperature);
        result += ThermalDiskRingImages(p, ring, cosine, spectrum, sqrt(radius)) * (radius * step);
    }
    return result;
}

#ifdef __cplusplus
// The catalogue publishes all inclinations together. The ring profile and Planck spectrum are common to every view.
template<std::size_t Count>
inline std::array<vec4, Count> ThermalDiskAngularIntegrals(ThermalDiskParameters p)
{
    static_assert(Count > 1);
    std::array<vec4, Count> result;
    result.fill(vec4(0.0f));
    if (!(p.Outer > p.Inner) || !(p.Inner > 0.0f)) return result;
    float step = log(p.Outer / p.Inner) / 48.0f;
    for (int i = 0; i < 48; ++i)
    {
        float radius = p.Inner * exp((float(i) + 0.5f) * step);
        ThermalDiskRingData ring = PrepareThermalDiskRing(p, radius);
        if (!(ring.Volume > 0.0f)) continue;
        vec3 spectrum = ThermalRadiance(ring.Temperature);
        float rootRadius = sqrt(radius);
        for (std::size_t angle = 0; angle < Count; ++angle)
        {
            float cosine = float(angle) / float(Count - 1);
            result[angle] += ThermalDiskRingImages(p, ring, cosine, spectrum, rootRadius) * (radius * step);
        }
    }
    return result;
}
#endif

RADIOMETRY_INLINE float ThermalJetArea(float inner)
{
    // 原双锥壳横截面的三角密度曲线解析积分，沿轴用固定求积；结果正比 inner²。
    float integral = 0.0f;
    for (int i = 0; i < 48; ++i)
    {
        float z = (float(i) + 0.5f) * (30.0f / 48.0f);
        float width = 1.0f + 0.2f * z;
        float lower = max(0.5f, pow((0.7f + 0.15f * z) / width, 2.0f));
        float upper = min(1.5f, min(pow((1.3f + 0.25f * z) / width, 2.0f), (900.0f - z * z) / (width * width)));
        if (upper <= lower) continue;
        float left = min(upper, 1.0f), right = max(lower, 1.0f);
        float section = max(0.0f, (left - lower) * (left + lower - 1.0f))
            + max(0.0f, (upper - right) * (3.0f - upper - right));
        integral += 0.5f * 3.14159265359f * width * section
            * (1.0f - exp(-z * z)) * exp(-0.005f * z * z) * (30.0f / 48.0f);
    }
    return integral * inner * inner;
}

// 喷流与盘使用相同的绝对 Planck 辐亮度。保留既有温度上限和强度修饰，
// 除去已含在频移黑体谱中的 g^4；远景积分与近景体积共用此源项。
RADIOMETRY_INLINE vec3 ThermalJetRadiance(float shift, float exponent, float maximum)
{
    float colorShift = min(shift, 1.0f);
    float intensity = min(pow(shift, exponent), maximum) / pow(colorShift, 4.0f);
    return ThermalRadiance(100000.0f * colorShift) * intensity;
}

RADIOMETRY_INLINE vec3 ThermalJetIntegral(float inner, float rate, float brightness, float saturation, float cosine)
{
    if (!(inner > 0.0f) || rate < 0.01f || !(brightness > 0.0f)) return vec3(0.0f);
    float strength = rate * rate / (rate * rate + 0.13533528324f);
    float approaching = 0.6f / (1.0f - 0.8f * cosine);
    float receding = 0.6f / (1.0f + 0.8f * cosine);
    vec3 color = ThermalJetRadiance(approaching, 4.0f, 3.0f)
        + ThermalJetRadiance(receding, 4.0f, 3.0f);
    return ThermalTint(color, 1.0f, 0.0f, saturation)
        * (ThermalJetArea(inner) * strength * brightness);
}

#undef RADIOMETRY_INLINE
#ifdef __cplusplus
}
#endif

#endif
