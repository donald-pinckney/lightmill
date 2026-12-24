#include <metal_stdlib>
#include <metal_math>
#include <metal_texture>
using namespace metal;
bool outside_0(uint3 id_0, float device* p_0, uint thread* i_0)
{
    uint w_0 = uint(p_0[int(0)]);
    uint h_0 = uint(p_0[int(1)]);
    uint _S1 = id_0.y;
    uint _S2 = id_0.x;
    *i_0 = _S1 * w_0 + _S2;
    bool _S3;
    if(_S2 >= w_0)
    {
        _S3 = true;
    }
    else
    {
        _S3 = _S1 >= h_0;
    }
    return _S3;
}

float3 mul3_0(float device* p_1, int o_0, float3 v_0)
{
    float _S4 = v_0.x;
    float _S5 = v_0.y;
    float _S6 = v_0.z;
    return float3(p_1[o_0] * _S4 + p_1[o_0 + int(1)] * _S5 + p_1[o_0 + int(2)] * _S6, p_1[o_0 + int(3)] * _S4 + p_1[o_0 + int(4)] * _S5 + p_1[o_0 + int(5)] * _S6, p_1[o_0 + int(6)] * _S4 + p_1[o_0 + int(7)] * _S5 + p_1[o_0 + int(8)] * _S6);
}

float signedCbrt_0(float v_1)
{
    float _S7;
    if(v_1 < 0.0f)
    {
        _S7 = - pow(- v_1, 0.3333333432674408f);
    }
    else
    {
        _S7 = pow(v_1, 0.3333333432674408f);
    }
    return _S7;
}

float3 p3_0(float device* p_2, int o_1)
{
    return float3(p_2[o_1], p_2[o_1 + int(1)], p_2[o_1 + int(2)]);
}

float largest_0(float3 v_2)
{
    return max(v_2.x, max(v_2.y, v_2.z));
}

struct KernelContext_0
{
    packed_float4 device* entryPointParams_image_0;
    float device* entryPointParams_lut_0;
    float device* entryPointParams_p_0;
};

[[kernel]] void ceq_apply(uint3 id_1 [[thread_position_in_grid]], packed_float4 device* entryPointParams_image_1 [[buffer(0)]], float device* entryPointParams_lut_1 [[buffer(1)]], float device* entryPointParams_p_1 [[buffer(2)]])
{
    thread KernelContext_0 kernelContext_0;
    (&kernelContext_0)->entryPointParams_image_0 = entryPointParams_image_1;
    (&kernelContext_0)->entryPointParams_lut_0 = entryPointParams_lut_1;
    (&kernelContext_0)->entryPointParams_p_0 = entryPointParams_p_1;
    thread uint i_1;
    bool _S8 = outside_0(id_1, entryPointParams_p_1, &i_1);
    if(_S8)
    {
        return;
    }
    float4 _S9 = float4(*((&kernelContext_0)->entryPointParams_image_0+i_1)) ;
    float3 _S10 = _S9.xyz;
    float3 _S11 = min(_S10, float3(0.0f) );
    float3 light_0 = _S10 - _S11;
    float3 lms_0 = mul3_0((&kernelContext_0)->entryPointParams_p_0, int(5), light_0);
    float3 lab_0 = mul3_0((&kernelContext_0)->entryPointParams_p_0, int(23), float3(signedCbrt_0(lms_0.x), signedCbrt_0(lms_0.y), signedCbrt_0(lms_0.z)));
    float _S12 = lab_0.y;
    float _S13 = lab_0.z;
    float c_0 = sqrt(_S12 * _S12 + _S13 * _S13);
    if(c_0 <= 9.99999997475242708e-07f)
    {
        return;
    }
    float threshold_0 = (&kernelContext_0)->entryPointParams_p_0[int(4)];
    float w_1;
    if(threshold_0 > 0.0f)
    {
        float _S14 = min(c_0 / (0.15000000596046448f * threshold_0), 1.0f);
        w_1 = _S14 * _S14 * (3.0f - 2.0f * _S14);
    }
    else
    {
        w_1 = 1.0f;
    }
    if(w_1 <= 0.0f)
    {
        return;
    }
    float h_1 = atan2(_S13, _S12) * 180.0f / 3.1415927410125732f;
    float h_2;
    if(h_1 < 0.0f)
    {
        h_2 = h_1 + 360.0f;
    }
    else
    {
        h_2 = h_1;
    }
    int n_0 = int((&kernelContext_0)->entryPointParams_p_0[int(2)]);
    float xf_0 = h_2 * (&kernelContext_0)->entryPointParams_p_0[int(3)];
    int i0_0 = clamp(int(xf_0), int(0), n_0 - int(1));
    float f_0 = xf_0 - float(i0_0);
    int i1_0 = (i0_0 + int(1)) % n_0;
    int _S15 = n_0 + i0_0;
    int _S16 = int(2) * n_0;
    int _S17 = _S16 + i0_0;
    float gain_0 = 1.0f + (*((&kernelContext_0)->entryPointParams_lut_0+i0_0) + (*((&kernelContext_0)->entryPointParams_lut_0+i1_0) - *((&kernelContext_0)->entryPointParams_lut_0+i0_0)) * f_0 - 1.0f) * w_1;
    float newHue_0 = (h_2 + (*((&kernelContext_0)->entryPointParams_lut_0+_S15) + (*((&kernelContext_0)->entryPointParams_lut_0+(n_0 + i1_0)) - *((&kernelContext_0)->entryPointParams_lut_0+_S15)) * f_0) * w_1) * 3.1415927410125732f / 180.0f;
    float _S18 = lab_0.x;
    float k_0 = exp2((*((&kernelContext_0)->entryPointParams_lut_0+_S17) + (*((&kernelContext_0)->entryPointParams_lut_0+(_S16 + i1_0)) - *((&kernelContext_0)->entryPointParams_lut_0+_S17)) * f_0) * min(11.199999809265137f * c_0 / max(_S18, 0.05000000074505806f), 3.0f) * w_1 / 3.0f);
    float newC_0 = max(c_0 * gain_0, 0.0f) * k_0;
    float3 l_0 = mul3_0((&kernelContext_0)->entryPointParams_p_0, int(32), float3(_S18 * k_0, newC_0 * cos(newHue_0), newC_0 * sin(newHue_0)));
    float3 gray_0 = float3(dot(p3_0((&kernelContext_0)->entryPointParams_p_0, int(41)), _S11)) ;
    float _S19 = largest_0(light_0);
    *((&kernelContext_0)->entryPointParams_image_0+i_1) = packed_float4(float4(mul3_0((&kernelContext_0)->entryPointParams_p_0, int(14), l_0 * l_0 * l_0) + (_S11 + ((gray_0 + (_S11 - gray_0) * float3(min(gain_0, 1.0f)) ) * float3((k_0 * k_0 * k_0))  - _S11) * float3((_S19 / (_S19 + largest_0(- _S11)))) ), _S9.w)) ;
    return;
}

