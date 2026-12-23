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


#line 229
struct KernelContext_0
{
    packed_float4 device* entryPointParams_image_0;
    float device* entryPointParams_mask_0;
    float device* entryPointParams_p_0;
};


#line 229
[[kernel]] void teq_apply(uint3 id_1 [[thread_position_in_grid]], packed_float4 device* entryPointParams_image_1 [[buffer(0)]], float device* entryPointParams_mask_1 [[buffer(1)]], float device* entryPointParams_p_1 [[buffer(2)]])
{

#line 229
    thread KernelContext_0 kernelContext_0;

#line 229
    (&kernelContext_0)->entryPointParams_image_0 = entryPointParams_image_1;

#line 229
    (&kernelContext_0)->entryPointParams_mask_0 = entryPointParams_mask_1;

#line 229
    (&kernelContext_0)->entryPointParams_p_0 = entryPointParams_p_1;

#line 234
    thread uint i_1;

#line 234
    bool _S4 = outside_0(id_1, entryPointParams_p_1, &i_1);

#line 234
    if(_S4)
    {

#line 234
        return;
    }

#line 235
    float _S5 = clamp(*((&kernelContext_0)->entryPointParams_mask_0+i_1), -8.0f, 0.0f);
    float sigma_0 = (&kernelContext_0)->entryPointParams_p_0[int(2)];
    float _S6 = -1.0f / (2.0f * sigma_0 * sigma_0);

#line 237
    int c_0 = int(0);

#line 237
    float sum_0 = 0.0f;

    for(;;)
    {

#line 239
        if(c_0 < int(9))
        {
        }
        else
        {

#line 239
            break;
        }

#line 240
        float d_0 = _S5 - (float(c_0) - 8.0f);
        float sum_1 = sum_0 + (&kernelContext_0)->entryPointParams_p_0[int(3) + c_0] * exp(d_0 * d_0 * _S6);

#line 239
        c_0 = c_0 + int(1);

#line 239
        sum_0 = sum_1;

#line 239
    }



    float _S7 = *((&kernelContext_0)->entryPointParams_mask_0+i_1);

#line 243
    int l_0 = int(0);
    for(;;)
    {

#line 244
        if(l_0 < int((&kernelContext_0)->entryPointParams_p_0[int(12)]))
        {
        }
        else
        {

#line 244
            break;
        }

#line 245
        int o_0 = int(13) + int(4) * l_0;

#line 245
        bool _S8;
        if(_S7 > ((&kernelContext_0)->entryPointParams_p_0)[o_0])
        {

#line 246
            _S8 = _S7 < ((&kernelContext_0)->entryPointParams_p_0)[o_0 + int(1)];

#line 246
        }
        else
        {

#line 246
            _S8 = false;

#line 246
        }

#line 246
        if(_S8)
        {

#line 246
            sum_0 = (&kernelContext_0)->entryPointParams_p_0[o_0 + int(2)] + (&kernelContext_0)->entryPointParams_p_0[o_0 + int(3)] * _S7;

#line 246
        }

#line 244
        l_0 = l_0 + int(1);

#line 244
    }

#line 244
    float4 _S9 = float4(*((&kernelContext_0)->entryPointParams_image_0+i_1)) ;

#line 244
    *((&kernelContext_0)->entryPointParams_image_0+i_1) = packed_float4(float4(_S9.xyz * float3(exp2(sum_0)) , _S9.w)) ;

#line 250
    return;
}

