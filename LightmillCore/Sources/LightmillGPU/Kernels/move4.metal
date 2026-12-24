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
    packed_float4 device* entryPointParams_src_0;
    packed_float4 device* entryPointParams_dst_0;
    float device* entryPointParams_p_0;
};

[[kernel]] void move4(uint3 id_1 [[thread_position_in_grid]], packed_float4 device* entryPointParams_src_1 [[buffer(0)]], packed_float4 device* entryPointParams_dst_1 [[buffer(1)]], float device* entryPointParams_p_1 [[buffer(2)]])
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
    int x_0 = int(id_1.x);
    int y_0 = int(id_1.y);
    *((&kernelContext_0)->entryPointParams_dst_0+i_1) = packed_float4(float4(*((&kernelContext_0)->entryPointParams_src_0+((int((&kernelContext_0)->entryPointParams_p_0[int(4)]) + x_0 * int((&kernelContext_0)->entryPointParams_p_0[int(6)]) + y_0 * int((&kernelContext_0)->entryPointParams_p_0[int(8)])) * int((&kernelContext_0)->entryPointParams_p_0[int(2)]) + (int((&kernelContext_0)->entryPointParams_p_0[int(3)]) + x_0 * int((&kernelContext_0)->entryPointParams_p_0[int(5)]) + y_0 * int((&kernelContext_0)->entryPointParams_p_0[int(7)]))))) ) ;
    return;
}

