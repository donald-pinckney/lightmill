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
    float device* entryPointParams_mask_0;
    uint device* entryPointParams_encoded_0;
    float device* entryPointParams_p_0;
};

[[kernel]] void mask_overlay(uint3 id_1 [[thread_position_in_grid]], float device* entryPointParams_mask_1 [[buffer(0)]], uint device* entryPointParams_encoded_1 [[buffer(1)]], float device* entryPointParams_p_1 [[buffer(2)]])
{
    thread KernelContext_0 kernelContext_0;
    (&kernelContext_0)->entryPointParams_mask_0 = entryPointParams_mask_1;
    (&kernelContext_0)->entryPointParams_encoded_0 = entryPointParams_encoded_1;
    (&kernelContext_0)->entryPointParams_p_0 = entryPointParams_p_1;
    thread uint i_1;
    bool _S4 = outside_0(id_1, entryPointParams_p_1, &i_1);
    if(_S4)
    {
        return;
    }
    uint a_0 = uint(clamp(*((&kernelContext_0)->entryPointParams_mask_0+i_1), 0.0f, 1.0f) * (&kernelContext_0)->entryPointParams_p_0[int(2)] * 255.0f + 0.5f);
    *((&kernelContext_0)->entryPointParams_encoded_0+i_1) = a_0 | (a_0 << 24U);
    return;
}

