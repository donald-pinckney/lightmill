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
    packed_float4 device* entryPointParams_dst_0;
    packed_float4 device* entryPointParams_under_0;
    packed_float4 device* entryPointParams_over_0;
    float device* entryPointParams_mask_0;
    float device* entryPointParams_p_0;
};

[[kernel]] void mix_over(uint3 id_1 [[thread_position_in_grid]], packed_float4 device* entryPointParams_dst_1 [[buffer(0)]], packed_float4 device* entryPointParams_under_1 [[buffer(1)]], packed_float4 device* entryPointParams_over_1 [[buffer(2)]], float device* entryPointParams_mask_1 [[buffer(3)]], float device* entryPointParams_p_1 [[buffer(4)]])
{
    thread KernelContext_0 kernelContext_0;
    (&kernelContext_0)->entryPointParams_dst_0 = entryPointParams_dst_1;
    (&kernelContext_0)->entryPointParams_under_0 = entryPointParams_under_1;
    (&kernelContext_0)->entryPointParams_over_0 = entryPointParams_over_1;
    (&kernelContext_0)->entryPointParams_mask_0 = entryPointParams_mask_1;
    (&kernelContext_0)->entryPointParams_p_0 = entryPointParams_p_1;
    thread uint i_1;
    bool _S4 = outside_0(id_1, entryPointParams_p_1, &i_1);
    if(_S4)
    {
        return;
    }
    float4 _S5 = float4(*((&kernelContext_0)->entryPointParams_under_0+i_1)) ;
    float4 _S6 = float4(*((&kernelContext_0)->entryPointParams_over_0+i_1)) ;
    float4 full_0;
    if((&kernelContext_0)->entryPointParams_p_0[int(4)] == 1.0f)
    {
        full_0 = float4(_S5.xyz + _S6.xyz, _S5.w);
    }
    else
    {
        full_0 = _S6;
    }
    if((&kernelContext_0)->entryPointParams_p_0[int(4)] == 2.0f)
    {
        full_0 = float4(_S5.xyz * _S6.xyz, _S5.w);
    }
    if((&kernelContext_0)->entryPointParams_p_0[int(4)] == 3.0f)
    {
        float3 _S7 = float3(0.0f) ;
        float3 _S8 = float3(1.0f) ;
        float3 a_0 = clamp(_S5.xyz, _S7, _S8);
        float3 b_0 = clamp(_S6.xyz, _S7, _S8);
        full_0 = float4(a_0 + b_0 - a_0 * b_0, _S5.w);
    }
    float amount_0 = (&kernelContext_0)->entryPointParams_p_0[int(2)];
    float amount_1;
    if((&kernelContext_0)->entryPointParams_p_0[int(3)] != 0.0f)
    {
        amount_1 = amount_0 * clamp(*((&kernelContext_0)->entryPointParams_mask_0+i_1), 0.0f, 1.0f);
    }
    else
    {
        amount_1 = amount_0;
    }
    *((&kernelContext_0)->entryPointParams_dst_0+i_1) = packed_float4((_S5 + (full_0 - _S5) * float4(amount_1) )) ;
    return;
}

