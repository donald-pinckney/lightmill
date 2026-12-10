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


#line 210
struct KernelContext_0
{
    float device* entryPointParams_mask_0;
    packed_float2 device* entryPointParams_pair_0;
    float device* entryPointParams_p_0;
};


#line 210
[[kernel]] void teq_refine(uint3 id_1 [[thread_position_in_grid]], float device* entryPointParams_mask_1 [[buffer(0)]], packed_float2 device* entryPointParams_pair_1 [[buffer(1)]], float device* entryPointParams_p_1 [[buffer(2)]])
{

#line 210
    thread KernelContext_0 kernelContext_0;

#line 210
    (&kernelContext_0)->entryPointParams_mask_0 = entryPointParams_mask_1;

#line 210
    (&kernelContext_0)->entryPointParams_pair_0 = entryPointParams_pair_1;

#line 210
    (&kernelContext_0)->entryPointParams_p_0 = entryPointParams_p_1;

#line 215
    thread uint i_1;

#line 215
    bool _S4 = outside_0(id_1, entryPointParams_p_1, &i_1);

#line 215
    if(_S4)
    {

#line 215
        return;
    }

#line 215
    float2 _S5 = float2(*((&kernelContext_0)->entryPointParams_pair_0+i_1)) ;

    float q_0 = _S5.x * *((&kernelContext_0)->entryPointParams_mask_0+i_1) + _S5.y;
    *((&kernelContext_0)->entryPointParams_mask_0+i_1) = q_0;

#line 218
    *((&kernelContext_0)->entryPointParams_pair_0+i_1) = packed_float2(float2(q_0, q_0 * q_0)) ;

    return;
}

