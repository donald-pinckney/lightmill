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


#line 50
struct KernelContext_0
{
    packed_float4 device* entryPointParams_image_0;
    float device* entryPointParams_p_0;
};


#line 50
[[kernel]] void exposure(uint3 id_1 [[thread_position_in_grid]], packed_float4 device* entryPointParams_image_1 [[buffer(0)]], float device* entryPointParams_p_1 [[buffer(1)]])
{

#line 50
    thread KernelContext_0 kernelContext_0;

#line 50
    (&kernelContext_0)->entryPointParams_image_0 = entryPointParams_image_1;

#line 50
    (&kernelContext_0)->entryPointParams_p_0 = entryPointParams_p_1;



    thread uint i_1;

#line 54
    bool _S4 = outside_0(id_1, entryPointParams_p_1, &i_1);

#line 54
    if(_S4)
    {

#line 54
        return;
    }

#line 54
    float4 _S5 = float4(*((&kernelContext_0)->entryPointParams_image_0+i_1)) ;

#line 54
    *((&kernelContext_0)->entryPointParams_image_0+i_1) = packed_float4(float4((_S5.xyz - float3((&kernelContext_0)->entryPointParams_p_0[int(2)]) ) * float3((&kernelContext_0)->entryPointParams_p_0[int(3)]) , _S5.w)) ;


    return;
}

