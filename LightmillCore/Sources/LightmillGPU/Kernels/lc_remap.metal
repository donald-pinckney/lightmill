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


#line 449
struct KernelContext_0
{
    float device* entryPointParams_src_0;
    float device* entryPointParams_dst_0;
    float device* entryPointParams_p_0;
};


#line 449
[[kernel]] void lc_remap(uint3 id_1 [[thread_position_in_grid]], float device* entryPointParams_src_1 [[buffer(0)]], float device* entryPointParams_dst_1 [[buffer(1)]], float device* entryPointParams_p_1 [[buffer(2)]])
{

#line 449
    thread KernelContext_0 kernelContext_0;

#line 449
    (&kernelContext_0)->entryPointParams_src_0 = entryPointParams_src_1;

#line 449
    (&kernelContext_0)->entryPointParams_dst_0 = entryPointParams_dst_1;

#line 449
    (&kernelContext_0)->entryPointParams_p_0 = entryPointParams_p_1;

#line 454
    thread uint i_1;

#line 454
    bool _S4 = outside_0(id_1, entryPointParams_p_1, &i_1);

#line 454
    if(_S4)
    {

#line 454
        return;
    }

#line 455
    float g_0 = (&kernelContext_0)->entryPointParams_p_0[int(2)];

#line 455
    float sigma_0 = (&kernelContext_0)->entryPointParams_p_0[int(4)];
    float d_0 = *((&kernelContext_0)->entryPointParams_src_0+i_1) - g_0;
    *((&kernelContext_0)->entryPointParams_dst_0+i_1) = g_0 + d_0 * (1.0f + ((&kernelContext_0)->entryPointParams_p_0[int(3)] - 1.0f) * exp(- d_0 * d_0 / (2.0f * sigma_0 * sigma_0)));
    return;
}

