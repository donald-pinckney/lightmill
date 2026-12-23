#include <metal_stdlib>
#include <metal_math>
#include <metal_texture>
using namespace metal;

#line 16 "Shaders/Kernels.slang"
bool outside_0(uint3 id_0, float device* p_0, uint thread* i_0)
{
    uint w_0 = uint(p_0[int(0)]);

#line 18
    uint h_0 = uint(p_0[int(1)]);
    uint _S1 = id_0.y;

#line 19
    uint _S2 = id_0.x;

#line 19
    *i_0 = _S1 * w_0 + _S2;

#line 19
    bool _S3;
    if(_S2 >= w_0)
    {

#line 20
        _S3 = true;

#line 20
    }
    else
    {

#line 20
        _S3 = _S1 >= h_0;

#line 20
    }

#line 20
    return _S3;
}


#line 931
struct KernelContext_0
{
    packed_float4 device* entryPointParams_src_0;
    packed_float4 device* entryPointParams_dst_0;
    float device* entryPointParams_p_0;
};


#line 931
[[kernel]] void move4(uint3 id_1 [[thread_position_in_grid]], packed_float4 device* entryPointParams_src_1 [[buffer(0)]], packed_float4 device* entryPointParams_dst_1 [[buffer(1)]], float device* entryPointParams_p_1 [[buffer(2)]])
{

#line 931
    thread KernelContext_0 kernelContext_0;

#line 931
    (&kernelContext_0)->entryPointParams_src_0 = entryPointParams_src_1;

#line 931
    (&kernelContext_0)->entryPointParams_dst_0 = entryPointParams_dst_1;

#line 931
    (&kernelContext_0)->entryPointParams_p_0 = entryPointParams_p_1;

#line 936
    thread uint i_1;

#line 936
    bool _S4 = outside_0(id_1, entryPointParams_p_1, &i_1);

#line 936
    if(_S4)
    {

#line 936
        return;
    }

#line 937
    int x_0 = int(id_1.x);

#line 937
    int y_0 = int(id_1.y);

#line 937
    *((&kernelContext_0)->entryPointParams_dst_0+i_1) = packed_float4(float4(*((&kernelContext_0)->entryPointParams_src_0+((int((&kernelContext_0)->entryPointParams_p_0[int(4)]) + x_0 * int((&kernelContext_0)->entryPointParams_p_0[int(6)]) + y_0 * int((&kernelContext_0)->entryPointParams_p_0[int(8)])) * int((&kernelContext_0)->entryPointParams_p_0[int(2)]) + (int((&kernelContext_0)->entryPointParams_p_0[int(3)]) + x_0 * int((&kernelContext_0)->entryPointParams_p_0[int(5)]) + y_0 * int((&kernelContext_0)->entryPointParams_p_0[int(7)]))))) ) ;



    return;
}

