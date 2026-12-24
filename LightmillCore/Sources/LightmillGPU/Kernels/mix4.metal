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
    packed_float4 device* entryPointParams_before_0;
    float device* entryPointParams_mask_0;
    float device* entryPointParams_p_0;
};

[[kernel]] void mix4(uint3 id_1 [[thread_position_in_grid]], packed_float4 device* entryPointParams_image_1 [[buffer(0)]], packed_float4 device* entryPointParams_before_1 [[buffer(1)]], float device* entryPointParams_mask_1 [[buffer(2)]], float device* entryPointParams_p_1 [[buffer(3)]])
{
    thread KernelContext_0 kernelContext_0;
    (&kernelContext_0)->entryPointParams_image_0 = entryPointParams_image_1;
    (&kernelContext_0)->entryPointParams_before_0 = entryPointParams_before_1;
    (&kernelContext_0)->entryPointParams_mask_0 = entryPointParams_mask_1;
    (&kernelContext_0)->entryPointParams_p_0 = entryPointParams_p_1;
    thread uint i_1;
    bool _S4 = outside_0(id_1, entryPointParams_p_1, &i_1);
    if(_S4)
    {
        return;
    }
    float4 _S5 = float4(*((&kernelContext_0)->entryPointParams_before_0+i_1)) ;
    float4 change_0 = float4(*((&kernelContext_0)->entryPointParams_image_0+i_1))  - _S5;
    float4 change_1;
    if((&kernelContext_0)->entryPointParams_p_0[int(3)] != 0.0f)
    {
        change_1 = change_0 * float4(clamp(*((&kernelContext_0)->entryPointParams_mask_0+i_1), 0.0f, 1.0f)) ;
    }
    else
    {
        change_1 = change_0;
    }
    *((&kernelContext_0)->entryPointParams_image_0+i_1) = packed_float4((_S5 + change_1 * float4((&kernelContext_0)->entryPointParams_p_0[int(2)]) )) ;
    return;
}

