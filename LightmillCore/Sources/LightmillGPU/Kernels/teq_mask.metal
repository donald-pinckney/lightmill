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


#line 140
struct KernelContext_0
{
    packed_float4 device* entryPointParams_image_0;
    float device* entryPointParams_mask_0;
    packed_float2 device* entryPointParams_pair_0;
    float device* entryPointParams_p_0;
};


#line 140
[[kernel]] void teq_mask(uint3 id_1 [[thread_position_in_grid]], packed_float4 device* entryPointParams_image_1 [[buffer(0)]], float device* entryPointParams_mask_1 [[buffer(1)]], packed_float2 device* entryPointParams_pair_1 [[buffer(2)]], float device* entryPointParams_p_1 [[buffer(3)]])
{

#line 140
    thread KernelContext_0 kernelContext_0;

#line 140
    (&kernelContext_0)->entryPointParams_image_0 = entryPointParams_image_1;

#line 140
    (&kernelContext_0)->entryPointParams_mask_0 = entryPointParams_mask_1;

#line 140
    (&kernelContext_0)->entryPointParams_pair_0 = entryPointParams_pair_1;

#line 140
    (&kernelContext_0)->entryPointParams_p_0 = entryPointParams_p_1;

#line 146
    thread uint i_1;

#line 146
    bool _S4 = outside_0(id_1, entryPointParams_p_1, &i_1);

#line 146
    if(_S4)
    {

#line 146
        return;
    }

#line 147
    float3 _S5 = max((float4(*((&kernelContext_0)->entryPointParams_image_0+i_1)) ).xyz, float3(0.0f) );

#line 147
    float lum_0;


    switch(int((&kernelContext_0)->entryPointParams_p_0[int(2)]))
    {
    case int(0):
        {

#line 150
            lum_0 = (_S5.x + _S5.y + _S5.z) / 3.0f;
            break;
        }
    case int(1):
        {

#line 152
            float _S6 = _S5.x;

#line 152
            float _S7 = _S5.y;

#line 152
            float _S8 = _S5.z;

#line 152
            lum_0 = (max(_S6, max(_S7, _S8)) + min(_S6, min(_S7, _S8))) / 2.0f;

#line 152
            break;
        }
    case int(2):
        {

#line 152
            lum_0 = max(_S5.x, max(_S5.y, _S5.z));
            break;
        }
    case int(3):
        {

#line 153
            lum_0 = _S5.x + _S5.y + _S5.z;
            break;
        }
    case int(5):
        {

#line 156
            float3 c2_0 = _S5 * _S5;
            float den_0 = c2_0.x + c2_0.y + c2_0.z;
            if(den_0 > 0.0f)
            {

#line 158
                lum_0 = dot(c2_0, _S5) / den_0;

#line 158
            }
            else
            {

#line 158
                lum_0 = 0.0f;

#line 158
            }
            break;
        }
    case int(6):
        {

#line 159
            lum_0 = pow(_S5.x * _S5.y * _S5.z, 0.3333333432674408f);

            break;
        }
    default:
        {

#line 161
            lum_0 = sqrt(dot(_S5, _S5));
            break;
        }
    }
    float q_0 = log2(max(lum_0 * (&kernelContext_0)->entryPointParams_p_0[int(3)], 9.99999997475242708e-07f) / 0.18449999392032623f) * (&kernelContext_0)->entryPointParams_p_0[int(4)] + log2(0.18449999392032623f);
    *((&kernelContext_0)->entryPointParams_mask_0+i_1) = q_0;

#line 166
    *((&kernelContext_0)->entryPointParams_pair_0+i_1) = packed_float2(float2(q_0, q_0 * q_0)) ;

    return;
}

