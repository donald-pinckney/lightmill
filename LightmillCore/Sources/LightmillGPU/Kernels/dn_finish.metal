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
    packed_float4 device* entryPointParams_coarse_0;
    packed_float4 device* entryPointParams_acc_0;
    float device* entryPointParams_p_0;
};

[[kernel]] void dn_finish(uint3 id_1 [[thread_position_in_grid]], packed_float4 device* entryPointParams_image_1 [[buffer(0)]], packed_float4 device* entryPointParams_coarse_1 [[buffer(1)]], packed_float4 device* entryPointParams_acc_1 [[buffer(2)]], float device* entryPointParams_p_1 [[buffer(3)]])
{
    thread KernelContext_0 kernelContext_0;
    (&kernelContext_0)->entryPointParams_image_0 = entryPointParams_image_1;
    (&kernelContext_0)->entryPointParams_coarse_0 = entryPointParams_coarse_1;
    (&kernelContext_0)->entryPointParams_acc_0 = entryPointParams_acc_1;
    (&kernelContext_0)->entryPointParams_p_0 = entryPointParams_p_1;
    thread uint i_1;
    bool _S4 = outside_0(id_1, entryPointParams_p_1, &i_1);
    if(_S4)
    {
        return;
    }
    float4 _S5 = float4(*((&kernelContext_0)->entryPointParams_acc_0+i_1)) ;
    float4 s_0 = float4(*((&kernelContext_0)->entryPointParams_coarse_0+i_1))  + _S5;
    float y_0 = s_0.x;
    float _S6 = _S5.w;
    float u_0 = s_0.y * _S6;
    float v_0 = s_0.z * _S6;
    *((&kernelContext_0)->entryPointParams_image_0+i_1) = packed_float4(float4(y_0 + v_0 / 3.0f + u_0, y_0 - 2.0f * v_0 / 3.0f, y_0 + v_0 / 3.0f - u_0, (float4(*((&kernelContext_0)->entryPointParams_image_0+i_1)) ).w)) ;
    return;
}

