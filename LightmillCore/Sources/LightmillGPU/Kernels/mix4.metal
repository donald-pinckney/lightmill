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


#line 38
struct KernelContext_0
{
    packed_float4 device* entryPointParams_image_0;
    packed_float4 device* entryPointParams_before_0;
    float device* entryPointParams_mask_0;
    float device* entryPointParams_p_0;
};


#line 38
[[kernel]] void mix4(uint3 id_1 [[thread_position_in_grid]], packed_float4 device* entryPointParams_image_1 [[buffer(0)]], packed_float4 device* entryPointParams_before_1 [[buffer(1)]], float device* entryPointParams_mask_1 [[buffer(2)]], float device* entryPointParams_p_1 [[buffer(3)]])
{

#line 38
    thread KernelContext_0 kernelContext_0;

#line 38
    (&kernelContext_0)->entryPointParams_image_0 = entryPointParams_image_1;

#line 38
    (&kernelContext_0)->entryPointParams_before_0 = entryPointParams_before_1;

#line 38
    (&kernelContext_0)->entryPointParams_mask_0 = entryPointParams_mask_1;

#line 38
    (&kernelContext_0)->entryPointParams_p_0 = entryPointParams_p_1;

#line 44
    thread uint i_1;

#line 44
    bool _S4 = outside_0(id_1, entryPointParams_p_1, &i_1);

#line 44
    if(_S4)
    {

#line 44
        return;
    }

#line 44
    float4 _S5 = float4(*((&kernelContext_0)->entryPointParams_before_0+i_1)) ;

    float4 change_0 = float4(*((&kernelContext_0)->entryPointParams_image_0+i_1))  - _S5;

#line 46
    float4 change_1;
    if((&kernelContext_0)->entryPointParams_p_0[int(3)] != 0.0f)
    {

#line 47
        change_1 = change_0 * float4(clamp(*((&kernelContext_0)->entryPointParams_mask_0+i_1), 0.0f, 1.0f)) ;

#line 47
    }
    else
    {

#line 47
        change_1 = change_0;

#line 47
    }

#line 47
    *((&kernelContext_0)->entryPointParams_image_0+i_1) = packed_float4((_S5 + change_1 * float4((&kernelContext_0)->entryPointParams_p_0[int(2)]) )) ;

    return;
}

