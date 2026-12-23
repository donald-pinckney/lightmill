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


#line 250
float3 mul3_0(float device* p_1, int o_0, float3 v_0)
{
    float _S4 = v_0.x;

#line 252
    float _S5 = v_0.y;

#line 252
    float _S6 = v_0.z;

#line 252
    return float3(p_1[o_0] * _S4 + p_1[o_0 + int(1)] * _S5 + p_1[o_0 + int(2)] * _S6, p_1[o_0 + int(3)] * _S4 + p_1[o_0 + int(4)] * _S5 + p_1[o_0 + int(5)] * _S6, p_1[o_0 + int(6)] * _S4 + p_1[o_0 + int(7)] * _S5 + p_1[o_0 + int(8)] * _S6);
}


#line 259
float signedCbrt_0(float v_1)
{

#line 259
    float _S7;

#line 259
    if(v_1 < 0.0f)
    {

#line 259
        _S7 = - pow(- v_1, 0.3333333432674408f);

#line 259
    }
    else
    {

#line 259
        _S7 = pow(v_1, 0.3333333432674408f);

#line 259
    }

#line 259
    return _S7;
}


#line 882
struct KernelContext_0
{
    packed_float4 device* entryPointParams_image_0;
    float device* entryPointParams_lut_0;
    float device* entryPointParams_p_0;
};


#line 882
[[kernel]] void ceq_apply(uint3 id_1 [[thread_position_in_grid]], packed_float4 device* entryPointParams_image_1 [[buffer(0)]], float device* entryPointParams_lut_1 [[buffer(1)]], float device* entryPointParams_p_1 [[buffer(2)]])
{

#line 882
    thread KernelContext_0 kernelContext_0;

#line 882
    (&kernelContext_0)->entryPointParams_image_0 = entryPointParams_image_1;

#line 882
    (&kernelContext_0)->entryPointParams_lut_0 = entryPointParams_lut_1;

#line 882
    (&kernelContext_0)->entryPointParams_p_0 = entryPointParams_p_1;

#line 887
    thread uint i_1;

#line 887
    bool _S8 = outside_0(id_1, entryPointParams_p_1, &i_1);

#line 887
    if(_S8)
    {

#line 887
        return;
    }

#line 887
    float4 _S9 = float4(*((&kernelContext_0)->entryPointParams_image_0+i_1)) ;

    float3 lms_0 = mul3_0((&kernelContext_0)->entryPointParams_p_0, int(5), _S9.xyz);
    float3 lab_0 = mul3_0((&kernelContext_0)->entryPointParams_p_0, int(23), float3(signedCbrt_0(lms_0.x), signedCbrt_0(lms_0.y), signedCbrt_0(lms_0.z)));
    float _S10 = lab_0.y;

#line 891
    float _S11 = lab_0.z;

#line 891
    float c_0 = sqrt(_S10 * _S10 + _S11 * _S11);
    if(c_0 <= 9.99999997475242708e-07f)
    {

#line 892
        return;
    }

#line 893
    float threshold_0 = (&kernelContext_0)->entryPointParams_p_0[int(4)];

#line 893
    float w_1;

    if(threshold_0 > 0.0f)
    {

#line 896
        float _S12 = min(c_0 / (0.15000000596046448f * threshold_0), 1.0f);

#line 896
        w_1 = _S12 * _S12 * (3.0f - 2.0f * _S12);

#line 895
    }
    else
    {

#line 895
        w_1 = 1.0f;

#line 895
    }



    if(w_1 <= 0.0f)
    {

#line 899
        return;
    }

#line 900
    float h_1 = atan2(_S11, _S10) * 180.0f / 3.1415927410125732f;

#line 900
    float h_2;
    if(h_1 < 0.0f)
    {

#line 901
        h_2 = h_1 + 360.0f;

#line 901
    }
    else
    {

#line 901
        h_2 = h_1;

#line 901
    }
    int n_0 = int((&kernelContext_0)->entryPointParams_p_0[int(2)]);
    float xf_0 = h_2 * (&kernelContext_0)->entryPointParams_p_0[int(3)];
    int i0_0 = clamp(int(xf_0), int(0), n_0 - int(1));
    float f_0 = xf_0 - float(i0_0);
    int i1_0 = (i0_0 + int(1)) % n_0;

    int _S13 = n_0 + i0_0;
    int _S14 = int(2) * n_0;

#line 909
    int _S15 = _S14 + i0_0;

    float newHue_0 = (h_2 + (*((&kernelContext_0)->entryPointParams_lut_0+_S13) + (*((&kernelContext_0)->entryPointParams_lut_0+(n_0 + i1_0)) - *((&kernelContext_0)->entryPointParams_lut_0+_S13)) * f_0) * w_1) * 3.1415927410125732f / 180.0f;
    float _S16 = lab_0.x;
    float k_0 = exp2((*((&kernelContext_0)->entryPointParams_lut_0+_S15) + (*((&kernelContext_0)->entryPointParams_lut_0+(_S14 + i1_0)) - *((&kernelContext_0)->entryPointParams_lut_0+_S15)) * f_0) * min(11.199999809265137f * c_0 / max(_S16, 0.05000000074505806f), 3.0f) * w_1 / 3.0f);
    float newC_0 = max(c_0 * (1.0f + (*((&kernelContext_0)->entryPointParams_lut_0+i0_0) + (*((&kernelContext_0)->entryPointParams_lut_0+i1_0) - *((&kernelContext_0)->entryPointParams_lut_0+i0_0)) * f_0 - 1.0f) * w_1), 0.0f) * k_0;

    float3 l_0 = mul3_0((&kernelContext_0)->entryPointParams_p_0, int(32), float3(_S16 * k_0, newC_0 * cos(newHue_0), newC_0 * sin(newHue_0)));

#line 916
    *((&kernelContext_0)->entryPointParams_image_0+i_1) = packed_float4(float4(mul3_0((&kernelContext_0)->entryPointParams_p_0, int(14), l_0 * l_0 * l_0), _S9.w)) ;

    return;
}

