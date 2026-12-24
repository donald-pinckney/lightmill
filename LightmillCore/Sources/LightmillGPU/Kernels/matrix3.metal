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

struct KernelContext_0
{
    packed_float4 device* entryPointParams_image_0;
    float device* entryPointParams_p_0;
};

[[kernel]] void matrix3(uint3 id_1 [[thread_position_in_grid]], packed_float4 device* entryPointParams_image_1 [[buffer(0)]], float device* entryPointParams_p_1 [[buffer(1)]])
{
    thread KernelContext_0 kernelContext_0;
    (&kernelContext_0)->entryPointParams_image_0 = entryPointParams_image_1;
    (&kernelContext_0)->entryPointParams_p_0 = entryPointParams_p_1;
    thread uint i_1;
    bool _S4 = outside_0(id_1, entryPointParams_p_1, &i_1);
    if(_S4)
    {
        return;
    }
    float4 _S5 = float4(*((&kernelContext_0)->entryPointParams_image_0+i_1)) ;
    float3 c_0 = _S5.xyz;
    float _S6 = c_0.x;
    float _S7 = c_0.y;
    float _S8 = c_0.z;
    float3 o_0 = float3((&kernelContext_0)->entryPointParams_p_0[int(2)] * _S6 + (&kernelContext_0)->entryPointParams_p_0[int(3)] * _S7 + (&kernelContext_0)->entryPointParams_p_0[int(4)] * _S8, (&kernelContext_0)->entryPointParams_p_0[int(5)] * _S6 + (&kernelContext_0)->entryPointParams_p_0[int(6)] * _S7 + (&kernelContext_0)->entryPointParams_p_0[int(7)] * _S8, (&kernelContext_0)->entryPointParams_p_0[int(8)] * _S6 + (&kernelContext_0)->entryPointParams_p_0[int(9)] * _S7 + (&kernelContext_0)->entryPointParams_p_0[int(10)] * _S8);
    float3 o_1;
    if((&kernelContext_0)->entryPointParams_p_0[int(11)] != 0.0f)
    {
        o_1 = float3(dot(float3((&kernelContext_0)->entryPointParams_p_0[int(12)], (&kernelContext_0)->entryPointParams_p_0[int(13)], (&kernelContext_0)->entryPointParams_p_0[int(14)]), o_0)) ;
    }
    else
    {
        o_1 = o_0;
    }
    *((&kernelContext_0)->entryPointParams_image_0+i_1) = packed_float4(float4(o_1, _S5.w)) ;
    return;
}

