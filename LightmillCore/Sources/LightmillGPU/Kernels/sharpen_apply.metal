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

float lcLuminance_0(float l_0)
{
    float _S4;
    if(l_0 > 0.079999998211860657f)
    {
        _S4 = pow((l_0 + 0.15999999642372131f) / 1.1599999666213989f, 3.0f);
    }
    else
    {
        _S4 = l_0 * 100.0f * 27.0f / 24389.0f;
    }
    return _S4;
}

struct KernelContext_0
{
    packed_float4 device* entryPointParams_image_0;
    float device* entryPointParams_lightness_0;
    float device* entryPointParams_blurred_0;
    float device* entryPointParams_p_0;
};

[[kernel]] void sharpen_apply(uint3 id_1 [[thread_position_in_grid]], packed_float4 device* entryPointParams_image_1 [[buffer(0)]], float device* entryPointParams_lightness_1 [[buffer(1)]], float device* entryPointParams_blurred_1 [[buffer(2)]], float device* entryPointParams_p_1 [[buffer(3)]])
{
    thread KernelContext_0 kernelContext_0;
    (&kernelContext_0)->entryPointParams_image_0 = entryPointParams_image_1;
    (&kernelContext_0)->entryPointParams_lightness_0 = entryPointParams_lightness_1;
    (&kernelContext_0)->entryPointParams_blurred_0 = entryPointParams_blurred_1;
    (&kernelContext_0)->entryPointParams_p_0 = entryPointParams_p_1;
    thread uint i_1;
    bool _S5 = outside_0(id_1, entryPointParams_p_1, &i_1);
    if(_S5)
    {
        return;
    }
    float device* _S6 = (&kernelContext_0)->entryPointParams_lightness_0+i_1;
    float l_1 = *_S6;
    float d_0 = *_S6 - *((&kernelContext_0)->entryPointParams_blurred_0+i_1);
    float excess_0 = abs(d_0) - (&kernelContext_0)->entryPointParams_p_0[int(3)];
    if(excess_0 <= 0.0f)
    {
        return;
    }
    float _S7 = (&kernelContext_0)->entryPointParams_p_0[int(2)];
    float _S8;
    if(d_0 > 0.0f)
    {
        _S8 = excess_0;
    }
    else
    {
        _S8 = - excess_0;
    }
    float s_0 = l_1 + _S7 * _S8;
    float before_0 = lcLuminance_0(l_1);
    if(before_0 <= 9.99999997475242708e-07f)
    {
        return;
    }
    float4 _S9 = float4(*((&kernelContext_0)->entryPointParams_image_0+i_1)) ;
    *((&kernelContext_0)->entryPointParams_image_0+i_1) = packed_float4(float4(_S9.xyz * float3((lcLuminance_0(max(s_0, 0.0f)) / before_0)) , _S9.w)) ;
    return;
}

