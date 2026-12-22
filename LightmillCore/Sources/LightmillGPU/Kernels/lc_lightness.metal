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


#line 379
float lcLightness_0(float y_0)
{

#line 379
    float _S4;

    if(y_0 > 0.0088564520701766014f)
    {

#line 381
        _S4 = 1.1599999666213989f * pow(y_0, 0.3333333432674408f) - 0.15999999642372131f;

#line 381
    }
    else
    {

#line 381
        _S4 = y_0 * 903.29632568359375f / 100.0f;

#line 381
    }

#line 381
    return _S4;
}


#line 408
struct KernelContext_0
{
    packed_float4 device* entryPointParams_image_0;
    float device* entryPointParams_lightness_0;
    float device* entryPointParams_p_0;
};


#line 408
[[kernel]] void lc_lightness(uint3 id_1 [[thread_position_in_grid]], packed_float4 device* entryPointParams_image_1 [[buffer(0)]], float device* entryPointParams_lightness_1 [[buffer(1)]], float device* entryPointParams_p_1 [[buffer(2)]])
{

#line 408
    thread KernelContext_0 kernelContext_0;

#line 408
    (&kernelContext_0)->entryPointParams_image_0 = entryPointParams_image_1;

#line 408
    (&kernelContext_0)->entryPointParams_lightness_0 = entryPointParams_lightness_1;

#line 408
    (&kernelContext_0)->entryPointParams_p_0 = entryPointParams_p_1;

#line 413
    thread uint i_1;

#line 413
    bool _S5 = outside_0(id_1, entryPointParams_p_1, &i_1);

#line 413
    if(_S5)
    {

#line 413
        return;
    }

#line 414
    float3 c_0 = (float4(*((&kernelContext_0)->entryPointParams_image_0+i_1)) ).xyz;
    *((&kernelContext_0)->entryPointParams_lightness_0+i_1) = lcLightness_0(max((&kernelContext_0)->entryPointParams_p_0[int(2)] * c_0.x + (&kernelContext_0)->entryPointParams_p_0[int(3)] * c_0.y + (&kernelContext_0)->entryPointParams_p_0[int(4)] * c_0.z, 0.0f));
    return;
}

