#include <metal_stdlib>
#include <metal_math>
#include <metal_texture>
using namespace metal;
constant array<float, int(5)> DN_TAPS_0 = { { 0.0625f, 0.25f, 0.375f, 0.25f, 0.0625f } };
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
    packed_float4 device* entryPointParams_src_0;
    packed_float4 device* entryPointParams_dst_0;
    float device* entryPointParams_p_0;
};

[[kernel]] void dn_atrous_v(uint3 id_1 [[thread_position_in_grid]], packed_float4 device* entryPointParams_src_1 [[buffer(0)]], packed_float4 device* entryPointParams_dst_1 [[buffer(1)]], float device* entryPointParams_p_1 [[buffer(2)]])
{
    thread KernelContext_0 kernelContext_0;
    (&kernelContext_0)->entryPointParams_src_0 = entryPointParams_src_1;
    (&kernelContext_0)->entryPointParams_dst_0 = entryPointParams_dst_1;
    (&kernelContext_0)->entryPointParams_p_0 = entryPointParams_p_1;
    thread uint i_1;
    bool _S4 = outside_0(id_1, entryPointParams_p_1, &i_1);
    if(_S4)
    {
        return;
    }
    int _S5 = int((&kernelContext_0)->entryPointParams_p_0[int(0)]);
    int _S6 = int((&kernelContext_0)->entryPointParams_p_0[int(1)]);
    int _S7 = int((&kernelContext_0)->entryPointParams_p_0[int(2)]);
    float4 _S8 = float4(0.0f) ;
    int k_0 = int(-2);
    float4 a_0 = _S8;
    for(;;)
    {
        if(k_0 <= int(2))
        {
        }
        else
        {
            break;
        }
        float4 a_1 = a_0 + float4(DN_TAPS_0[k_0 + int(2)])  * float4(*((&kernelContext_0)->entryPointParams_src_0+(uint(clamp(int(id_1.y) + k_0 * _S7, int(0), _S6 - int(1))) * uint(_S5) + id_1.x))) ;
        k_0 = k_0 + int(1);
        a_0 = a_1;
    }
    *((&kernelContext_0)->entryPointParams_dst_0+i_1) = packed_float4(a_0) ;
    return;
}

