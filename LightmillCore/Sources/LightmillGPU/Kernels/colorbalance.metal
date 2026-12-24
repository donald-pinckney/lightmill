#include <metal_stdlib>
#include <metal_math>
#include <metal_texture>
using namespace metal;
bool outside_0(uint3 id_0, float device* p_0, uint thread* i_0)
{
    uint w_0 = uint(p_0[int(0)]);
    uint h_0 = uint(p_0[int(1)]);
    uint _S1 = id_0.y;
    uint _S2 = id_0.x;
    *i_0 = _S1 * w_0 + _S2;
    bool _S3;
    if(_S2 >= w_0)
    {
        _S3 = true;
    }
    else
    {
        _S3 = _S1 >= h_0;
    }
    return _S3;
}

float3 p3_0(float device* p_1, int o_0)
{
    return float3(p_1[o_0], p_1[o_0 + int(1)], p_1[o_0 + int(2)]);
}

float3 mul3_0(float device* p_2, int o_1, float3 v_0)
{
    float _S4 = v_0.x;
    float _S5 = v_0.y;
    float _S6 = v_0.z;
    return float3(p_2[o_1] * _S4 + p_2[o_1 + int(1)] * _S5 + p_2[o_1 + int(2)] * _S6, p_2[o_1 + int(3)] * _S4 + p_2[o_1 + int(4)] * _S5 + p_2[o_1 + int(5)] * _S6, p_2[o_1 + int(6)] * _S4 + p_2[o_1 + int(7)] * _S5 + p_2[o_1 + int(8)] * _S6);
}

float signedCbrt_0(float v_1)
{
    float _S7;
    if(v_1 < 0.0f)
    {
        _S7 = - pow(- v_1, 0.3333333432674408f);
    }
    else
    {
        _S7 = pow(v_1, 0.3333333432674408f);
    }
    return _S7;
}

struct KernelContext_0
{
    packed_float4 device* entryPointParams_image_0;
    float device* entryPointParams_p_0;
};

[[kernel]] void colorbalance(uint3 id_1 [[thread_position_in_grid]], packed_float4 device* entryPointParams_image_1 [[buffer(0)]], float device* entryPointParams_p_1 [[buffer(1)]])
{
    thread KernelContext_0 kernelContext_0;
    (&kernelContext_0)->entryPointParams_image_0 = entryPointParams_image_1;
    (&kernelContext_0)->entryPointParams_p_0 = entryPointParams_p_1;
    thread uint i_1;
    bool _S8 = outside_0(id_1, entryPointParams_p_1, &i_1);
    if(_S8)
    {
        return;
    }
    float4 _S9 = float4(*((&kernelContext_0)->entryPointParams_image_0+i_1)) ;
    float3 _S10 = _S9.xyz;
    thread float3 rgb_0 = _S10;
    float white_0 = (&kernelContext_0)->entryPointParams_p_0[int(59)];
    float u_0 = clamp(pow(max(dot(p3_0((&kernelContext_0)->entryPointParams_p_0, int(56)), _S10), 0.0f) / white_0, 0.4166666567325592f), 0.0f, 1.0f);
    float ws_0 = pow(1.0f - u_0, 2.0f * max((&kernelContext_0)->entryPointParams_p_0[int(60)], 0.0099999997764825821f));
    float wh_0 = pow(u_0, 2.0f * max((&kernelContext_0)->entryPointParams_p_0[int(61)], 0.0099999997764825821f));
    float3 w_1 = float3(ws_0, max(0.0f, 1.0f - ws_0 - wh_0), wh_0);
    if((&kernelContext_0)->entryPointParams_p_0[int(82)] != 0.0f)
    {
        rgb_0 = rgb_0 * float3(max(1.0f + (&kernelContext_0)->entryPointParams_p_0[int(62)] + dot(float3((&kernelContext_0)->entryPointParams_p_0[int(63)], (&kernelContext_0)->entryPointParams_p_0[int(64)], (&kernelContext_0)->entryPointParams_p_0[int(65)]), w_1), 0.0f)) ;
    }
    float3 _S11 = rgb_0 + float3(0.018500000238418579f)  * (float3((&kernelContext_0)->entryPointParams_p_0[int(66)])  + p3_0((&kernelContext_0)->entryPointParams_p_0, int(67)));
    rgb_0 = _S11;
    float3 _S12 = _S11 + float3((0.18449999392032623f * ws_0))  * (float3((&kernelContext_0)->entryPointParams_p_0[int(70)])  + p3_0((&kernelContext_0)->entryPointParams_p_0, int(71)));
    rgb_0 = _S12;
    rgb_0 = _S12 * (float3(1.0f)  + float3(wh_0)  * (float3((&kernelContext_0)->entryPointParams_p_0[int(74)])  + p3_0((&kernelContext_0)->entryPointParams_p_0, int(75))));
    if((&kernelContext_0)->entryPointParams_p_0[int(83)] != 0.0f)
    {
        float3 _S13 = float3((1.0f + (&kernelContext_0)->entryPointParams_p_0[int(78)]))  + p3_0((&kernelContext_0)->entryPointParams_p_0, int(79));
        int c_0 = int(0);
        for(;;)
        {
            if(c_0 < int(3))
            {
            }
            else
            {
                break;
            }
            int _S14 = c_0;
            if((rgb_0[_S14]) > 0.0f)
            {
                rgb_0[_S14] = white_0 * pow(rgb_0[_S14] / white_0, 1.0f / max(_S13[c_0], 0.05000000074505806f));
            }
            c_0 = c_0 + int(1);
        }
    }
    if((&kernelContext_0)->entryPointParams_p_0[int(84)] != 0.0f)
    {
        float y_0 = dot(p3_0((&kernelContext_0)->entryPointParams_p_0, int(56)), rgb_0);
        float grey_0 = (&kernelContext_0)->entryPointParams_p_0[int(88)];
        if(y_0 > 9.99999997475242708e-07f)
        {
            rgb_0 = rgb_0 * float3((grey_0 * pow(y_0 / grey_0, 1.0f + (&kernelContext_0)->entryPointParams_p_0[int(87)]) / y_0)) ;
        }
    }
    if((&kernelContext_0)->entryPointParams_p_0[int(85)] != 0.0f)
    {
        float3 lms_0 = mul3_0((&kernelContext_0)->entryPointParams_p_0, int(20), mul3_0((&kernelContext_0)->entryPointParams_p_0, int(2), rgb_0));
        float3 _S15 = mul3_0((&kernelContext_0)->entryPointParams_p_0, int(29), float3(signedCbrt_0(lms_0.x), signedCbrt_0(lms_0.y), signedCbrt_0(lms_0.z)));
        thread float3 lab_0 = _S15;
        float a_0 = _S15.y;
        float bb_0 = _S15.z;
        float a_1;
        float bb_1;
        if((&kernelContext_0)->entryPointParams_p_0[int(86)] != 0.0f)
        {
            float cs_0 = (&kernelContext_0)->entryPointParams_p_0[int(89)];
            float sn_0 = (&kernelContext_0)->entryPointParams_p_0[int(90)];
            float _S16 = a_0 * sn_0 + bb_0 * cs_0;
            a_1 = a_0 * cs_0 - bb_0 * sn_0;
            bb_1 = _S16;
        }
        else
        {
            a_1 = a_0;
            bb_1 = bb_0;
        }
        float c_1 = sqrt(a_1 * a_1 + bb_1 * bb_1);
        if(c_1 > 9.99999997475242708e-07f)
        {
            float sat_0 = (&kernelContext_0)->entryPointParams_p_0[int(96)] + dot(float3((&kernelContext_0)->entryPointParams_p_0[int(97)], (&kernelContext_0)->entryPointParams_p_0[int(98)], (&kernelContext_0)->entryPointParams_p_0[int(99)]), w_1);
            float gainC_0 = (1.0f + (&kernelContext_0)->entryPointParams_p_0[int(91)] + dot(float3((&kernelContext_0)->entryPointParams_p_0[int(92)], (&kernelContext_0)->entryPointParams_p_0[int(93)], (&kernelContext_0)->entryPointParams_p_0[int(94)]), w_1)) * (1.0f + (&kernelContext_0)->entryPointParams_p_0[int(95)] * max(0.0f, 1.0f - c_1 / 0.20000000298023224f)) * (1.0f + sat_0);
            lab_0.x = lab_0.x * max(0.20000000298023224f, 1.0f - 0.5f * sat_0 * c_1 / (c_1 + 0.05000000074505806f));
            float _S17 = max(c_1 * gainC_0, 0.0f);
            float bb_2 = bb_1 * (_S17 / c_1);
            a_1 = a_1 * (_S17 / c_1);
            bb_1 = bb_2;
        }
        lab_0.y = a_1;
        lab_0.z = bb_1;
        float3 l_0 = mul3_0((&kernelContext_0)->entryPointParams_p_0, int(47), lab_0);
        rgb_0 = mul3_0((&kernelContext_0)->entryPointParams_p_0, int(11), mul3_0((&kernelContext_0)->entryPointParams_p_0, int(38), l_0 * l_0 * l_0));
    }
    *((&kernelContext_0)->entryPointParams_image_0+i_1) = packed_float4(float4(rgb_0, _S9.w)) ;
    return;
}

