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


#line 938
float4 cubicWeights_0(float t_0)
{
    float t2_0 = t_0 * t_0;

#line 940
    float t3_0 = t2_0 * t_0;
    float _S4 = 0.5f * t_0;

#line 941
    return float4(-0.5f * t3_0 + t2_0 - _S4, 1.5f * t3_0 - 2.5f * t2_0 + 1.0f, -1.5f * t3_0 + 2.0f * t2_0 + _S4, 0.5f * t3_0 - 0.5f * t2_0);
}


#line 990
void lookUp_0(packed_float4 device* grid_0, int2 at_0, int spacing_0, int columns_0, bool split_0, float4 thread* green_0, float4 thread* others_0)
{
    int2 cell_0 = at_0 / int2(spacing_0) ;
    int _S5 = cell_0.x;

#line 993
    float _S6 = float(spacing_0);

#line 993
    float4 _S7 = cubicWeights_0(float(at_0.x - _S5 * spacing_0) / _S6);
    int _S8 = cell_0.y;

#line 994
    float4 _S9 = cubicWeights_0(float(at_0.y - _S8 * spacing_0) / _S6);
    float4 _S10 = float4(0.0f) ;

#line 995
    *green_0 = _S10;

#line 995
    *others_0 = _S10;

#line 995
    int b_0 = int(0);
    for(;;)
    {

#line 996
        if(b_0 < int(4))
        {
        }
        else
        {

#line 996
            break;
        }

#line 996
        int a_0 = int(0);
        for(;;)
        {

#line 997
            if(a_0 < int(4))
            {
            }
            else
            {

#line 997
                break;
            }

#line 998
            int node_0 = int(2) * ((_S8 + b_0) * columns_0 + _S5 + a_0);

#line 998
            float4 _S11 = float4((_S7[a_0] * _S9[b_0])) ;

            *green_0 = *green_0 + _S11 * float4(*(grid_0+node_0)) ;
            if(split_0)
            {

#line 1001
                *others_0 = *others_0 + _S11 * float4(*(grid_0+(node_0 + int(1)))) ;

#line 1001
            }

#line 997
            a_0 = a_0 + int(1);

#line 997
        }

#line 996
        b_0 = b_0 + int(1);

#line 996
    }

#line 1004
    return;
}


#line 1058
struct KernelContext_0
{
    float device* entryPointParams_mask_0;
    packed_float4 device* entryPointParams_grid_0;
    float device* entryPointParams_p_0;
};


#line 1058
[[kernel]] void gradient(uint3 id_1 [[thread_position_in_grid]], float device* entryPointParams_mask_1 [[buffer(0)]], packed_float4 device* entryPointParams_grid_1 [[buffer(1)]], float device* entryPointParams_p_1 [[buffer(2)]])
{

#line 1058
    thread KernelContext_0 kernelContext_0;

#line 1058
    (&kernelContext_0)->entryPointParams_mask_0 = entryPointParams_mask_1;

#line 1058
    (&kernelContext_0)->entryPointParams_grid_0 = entryPointParams_grid_1;

#line 1058
    (&kernelContext_0)->entryPointParams_p_0 = entryPointParams_p_1;

#line 1063
    thread uint i_1;

#line 1063
    bool _S12 = outside_0(id_1, entryPointParams_p_1, &i_1);

#line 1063
    if(_S12)
    {

#line 1063
        return;
    }

#line 1064
    uint _S13 = id_1.x;

#line 1064
    uint _S14 = id_1.y;

#line 1064
    float2 at_1 = float2(float(_S13), float(_S14));

#line 1064
    float2 at_2;
    if((&kernelContext_0)->entryPointParams_p_0[int(12)] != 0.0f)
    {

#line 1066
        thread float4 from_0;

#line 1066
        thread float4 unused_0;

#line 1066
        lookUp_0((&kernelContext_0)->entryPointParams_grid_0, int2(int(_S13), int(_S14)), int((&kernelContext_0)->entryPointParams_p_0[int(12)]), int((&kernelContext_0)->entryPointParams_p_0[int(13)]), false, &from_0, &unused_0);

#line 1066
        at_2 = at_1 + from_0.xy;

#line 1065
    }
    else
    {

#line 1065
        at_2 = at_1;

#line 1065
    }

#line 1070
    float2 place_0 = float2((&kernelContext_0)->entryPointParams_p_0[int(2)], (&kernelContext_0)->entryPointParams_p_0[int(3)]) + float2((&kernelContext_0)->entryPointParams_p_0[int(4)], (&kernelContext_0)->entryPointParams_p_0[int(5)]) * float2(at_2.x)  + float2((&kernelContext_0)->entryPointParams_p_0[int(6)], (&kernelContext_0)->entryPointParams_p_0[int(7)]) * float2(at_2.y) ;

#line 1070
    float distance_0;
    if((&kernelContext_0)->entryPointParams_p_0[int(9)] != 0.0f)
    {

#line 1071
        float _S15 = place_0.x;

#line 1071
        float _S16 = place_0.y;

#line 1071
        distance_0 = sqrt(_S15 * _S15 + _S16 * _S16);

#line 1071
    }
    else
    {

#line 1071
        distance_0 = place_0.x;

#line 1071
    }
    float t_1 = clamp((1.0f - distance_0) / (&kernelContext_0)->entryPointParams_p_0[int(8)], 0.0f, 1.0f);

#line 1072
    float value_0 = t_1 * t_1 * (3.0f - 2.0f * t_1);

#line 1072
    float value_1;
    if((&kernelContext_0)->entryPointParams_p_0[int(10)] != 0.0f)
    {

#line 1073
        value_1 = 1.0f - value_0;

#line 1073
    }
    else
    {

#line 1073
        value_1 = value_0;

#line 1073
    }
    *((&kernelContext_0)->entryPointParams_mask_0+i_1) = value_1 * (&kernelContext_0)->entryPointParams_p_0[int(11)];
    return;
}

