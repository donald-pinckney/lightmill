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
    float device* entryPointParams_mask_0;
    float device* entryPointParams_p_0;
};

[[kernel]] void teq_apply(uint3 id_1 [[thread_position_in_grid]], packed_float4 device* entryPointParams_image_1 [[buffer(0)]], float device* entryPointParams_mask_1 [[buffer(1)]], float device* entryPointParams_p_1 [[buffer(2)]])
{
    thread KernelContext_0 kernelContext_0;
    (&kernelContext_0)->entryPointParams_image_0 = entryPointParams_image_1;
    (&kernelContext_0)->entryPointParams_mask_0 = entryPointParams_mask_1;
    (&kernelContext_0)->entryPointParams_p_0 = entryPointParams_p_1;
    thread uint i_1;
    bool _S4 = outside_0(id_1, entryPointParams_p_1, &i_1);
    if(_S4)
    {
        return;
    }
    float _S5 = clamp(*((&kernelContext_0)->entryPointParams_mask_0+i_1), -8.0f, 0.0f);
    float sigma_0 = (&kernelContext_0)->entryPointParams_p_0[int(2)];
    float _S6 = -1.0f / (2.0f * sigma_0 * sigma_0);
    int c_0 = int(0);
    float sum_0 = 0.0f;
    for(;;)
    {
        if(c_0 < int(9))
        {
        }
        else
        {
            break;
        }
        float d_0 = _S5 - (float(c_0) - 8.0f);
        float sum_1 = sum_0 + (&kernelContext_0)->entryPointParams_p_0[int(3) + c_0] * exp(d_0 * d_0 * _S6);
        c_0 = c_0 + int(1);
        sum_0 = sum_1;
    }
    float _S7 = *((&kernelContext_0)->entryPointParams_mask_0+i_1);
    int l_0 = int(0);
    for(;;)
    {
        if(l_0 < int((&kernelContext_0)->entryPointParams_p_0[int(12)]))
        {
        }
        else
        {
            break;
        }
        int o_0 = int(13) + int(4) * l_0;
        bool _S8;
        if(_S7 > ((&kernelContext_0)->entryPointParams_p_0)[o_0])
        {
            _S8 = _S7 < ((&kernelContext_0)->entryPointParams_p_0)[o_0 + int(1)];
        }
        else
        {
            _S8 = false;
        }
        if(_S8)
        {
            sum_0 = (&kernelContext_0)->entryPointParams_p_0[o_0 + int(2)] + (&kernelContext_0)->entryPointParams_p_0[o_0 + int(3)] * _S7;
        }
        l_0 = l_0 + int(1);
    }
    float4 _S9 = float4(*((&kernelContext_0)->entryPointParams_image_0+i_1)) ;
    *((&kernelContext_0)->entryPointParams_image_0+i_1) = packed_float4(float4(_S9.xyz * float3(exp2(sum_0)) , _S9.w)) ;
    return;
}

