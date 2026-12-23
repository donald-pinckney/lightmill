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


#line 388
float lcLuminance_0(float l_0)
{

#line 388
    float _S4;

    if(l_0 > 0.079999998211860657f)
    {

#line 390
        _S4 = pow((l_0 + 0.15999999642372131f) / 1.1599999666213989f, 3.0f);

#line 390
    }
    else
    {

#line 390
        _S4 = l_0 * 100.0f * 27.0f / 24389.0f;

#line 390
    }

#line 390
    return _S4;
}


#line 482
struct KernelContext_0
{
    packed_float4 device* entryPointParams_image_0;
    float device* entryPointParams_before_0;
    float device* entryPointParams_after_0;
    float device* entryPointParams_p_0;
};


#line 482
[[kernel]] void lc_apply(uint3 id_1 [[thread_position_in_grid]], packed_float4 device* entryPointParams_image_1 [[buffer(0)]], float device* entryPointParams_before_1 [[buffer(1)]], float device* entryPointParams_after_1 [[buffer(2)]], float device* entryPointParams_p_1 [[buffer(3)]])
{

#line 482
    thread KernelContext_0 kernelContext_0;

#line 482
    (&kernelContext_0)->entryPointParams_image_0 = entryPointParams_image_1;

#line 482
    (&kernelContext_0)->entryPointParams_before_0 = entryPointParams_before_1;

#line 482
    (&kernelContext_0)->entryPointParams_after_0 = entryPointParams_after_1;

#line 482
    (&kernelContext_0)->entryPointParams_p_0 = entryPointParams_p_1;

#line 488
    thread uint i_1;

#line 488
    bool _S5 = outside_0(id_1, entryPointParams_p_1, &i_1);

#line 488
    if(_S5)
    {

#line 488
        return;
    }

#line 489
    float y0_0 = lcLuminance_0(*((&kernelContext_0)->entryPointParams_before_0+i_1));
    if(y0_0 <= 9.99999997475242708e-07f)
    {

#line 490
        return;
    }

#line 490
    float4 _S6 = float4(*((&kernelContext_0)->entryPointParams_image_0+i_1)) ;

#line 490
    *((&kernelContext_0)->entryPointParams_image_0+i_1) = packed_float4(float4(_S6.xyz * float3((lcLuminance_0(max(*((&kernelContext_0)->entryPointParams_after_0+i_1), 0.0f)) / y0_0)) , _S6.w)) ;



    return;
}

