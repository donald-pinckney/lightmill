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


#line 493
struct KernelContext_0
{
    float device* entryPointParams_before_0;
    float device* entryPointParams_after_0;
    float device* entryPointParams_change_0;
    float device* entryPointParams_p_0;
};


#line 493
[[kernel]] void lap_change(uint3 id_1 [[thread_position_in_grid]], float device* entryPointParams_before_1 [[buffer(0)]], float device* entryPointParams_after_1 [[buffer(1)]], float device* entryPointParams_change_1 [[buffer(2)]], float device* entryPointParams_p_1 [[buffer(3)]])
{

#line 493
    thread KernelContext_0 kernelContext_0;

#line 493
    (&kernelContext_0)->entryPointParams_before_0 = entryPointParams_before_1;

#line 493
    (&kernelContext_0)->entryPointParams_after_0 = entryPointParams_after_1;

#line 493
    (&kernelContext_0)->entryPointParams_change_0 = entryPointParams_change_1;

#line 493
    (&kernelContext_0)->entryPointParams_p_0 = entryPointParams_p_1;

#line 499
    thread uint i_1;

#line 499
    bool _S4 = outside_0(id_1, entryPointParams_p_1, &i_1);

#line 499
    if(_S4)
    {

#line 499
        return;
    }

#line 500
    *((&kernelContext_0)->entryPointParams_change_0+i_1) = *((&kernelContext_0)->entryPointParams_after_0+i_1) - *((&kernelContext_0)->entryPointParams_before_0+i_1);
    return;
}

