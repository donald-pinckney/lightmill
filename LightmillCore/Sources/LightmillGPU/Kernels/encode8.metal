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

float srgbEncode_0(float v_0)
{
    float _S4;
    if(v_0 <= 0.0031308000907301903f)
    {
        _S4 = 12.920000076293945f * max(v_0, 0.0f);
    }
    else
    {
        _S4 = 1.0549999475479126f * pow(v_0, 0.4166666567325592f) - 0.054999999701976776f;
    }
    return _S4;
}

struct KernelContext_0
{
    packed_float4 device* entryPointParams_image_0;
    uint device* entryPointParams_encoded_0;
    float device* entryPointParams_p_0;
};

[[kernel]] void encode8(uint3 id_1 [[thread_position_in_grid]], packed_float4 device* entryPointParams_image_1 [[buffer(0)]], uint device* entryPointParams_encoded_1 [[buffer(1)]], float device* entryPointParams_p_1 [[buffer(2)]])
{
    thread KernelContext_0 kernelContext_0;
    (&kernelContext_0)->entryPointParams_image_0 = entryPointParams_image_1;
    (&kernelContext_0)->entryPointParams_encoded_0 = entryPointParams_encoded_1;
    (&kernelContext_0)->entryPointParams_p_0 = entryPointParams_p_1;
    thread uint i_1;
    bool _S5 = outside_0(id_1, entryPointParams_p_1, &i_1);
    if(_S5)
    {
        return;
    }
    float3 c_0 = (float4(*((&kernelContext_0)->entryPointParams_image_0+i_1)) ).xyz;
    float _S6 = c_0.x;
    float _S7 = c_0.y;
    float _S8 = c_0.z;
    float _S9 = (&kernelContext_0)->entryPointParams_p_0[int(2)] * _S6 + (&kernelContext_0)->entryPointParams_p_0[int(3)] * _S7 + (&kernelContext_0)->entryPointParams_p_0[int(4)] * _S8;
    float _S10 = (&kernelContext_0)->entryPointParams_p_0[int(5)] * _S6 + (&kernelContext_0)->entryPointParams_p_0[int(6)] * _S7 + (&kernelContext_0)->entryPointParams_p_0[int(7)] * _S8;
    float _S11 = (&kernelContext_0)->entryPointParams_p_0[int(8)] * _S6 + (&kernelContext_0)->entryPointParams_p_0[int(9)] * _S7 + (&kernelContext_0)->entryPointParams_p_0[int(10)] * _S8;
    float3 v_1 = float3(_S9, _S10, _S11);
    float _S12 = max((&kernelContext_0)->entryPointParams_p_0[int(11)] * _S9 + (&kernelContext_0)->entryPointParams_p_0[int(12)] * _S10 + (&kernelContext_0)->entryPointParams_p_0[int(13)] * _S11, 0.0f);
    float _S13 = min(_S9, min(_S10, _S11));
    float3 v_2;
    if(_S13 < 0.0f)
    {
        float3 _S14 = float3(_S12) ;
        v_2 = _S14 + (v_1 - _S14) * float3((_S12 / max(_S12 - _S13, 9.99999971718068537e-10f))) ;
    }
    else
    {
        v_2 = v_1;
    }
    float3 v_3 = clamp(v_2, float3(0.0f) , float3(1.0f) );
    *((&kernelContext_0)->entryPointParams_encoded_0+i_1) = ((uint(srgbEncode_0(v_3.x) * 255.0f + 0.5f) | (uint(srgbEncode_0(v_3.y) * 255.0f + 0.5f) << 8U)) | (uint(srgbEncode_0(v_3.z) * 255.0f + 0.5f) << 16U)) | 4278190080U;
    return;
}

