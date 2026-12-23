#include <metal_stdlib>
#include <metal_math>
#include <metal_texture>
using namespace metal;

#line 952 "Shaders/Kernels.slang"
bool isInside_0(int2 k_0, float2 t_0, int w_0, int h_0, float edge_0)
{
    int _S1 = k_0.x;

#line 954
    float _S2 = t_0.x;

#line 954
    float _S3 = - edge_0;

#line 954
    bool _S4;

#line 954
    if((float(_S1) + _S2) > _S3)
    {

#line 954
        _S4 = (float(k_0.y) + t_0.y) > _S3;

#line 954
    }
    else
    {

#line 954
        _S4 = false;

#line 954
    }
    if(_S4)
    {

#line 955
        _S4 = (float(_S1 - (w_0 - int(1))) + _S2) < edge_0;

#line 955
    }
    else
    {

#line 955
        _S4 = false;

#line 955
    }

#line 955
    if(_S4)
    {

#line 955
        _S4 = (float(k_0.y - (h_0 - int(1))) + t_0.y) < edge_0;

#line 955
    }
    else
    {

#line 955
        _S4 = false;

#line 955
    }

#line 954
    return _S4;
}


#line 944
float4 cubicWeights_0(float t_1)
{
    float t2_0 = t_1 * t_1;

#line 946
    float t3_0 = t2_0 * t_1;
    float _S5 = 0.5f * t_1;

#line 947
    return float4(-0.5f * t3_0 + t2_0 - _S5, 1.5f * t3_0 - 2.5f * t2_0 + 1.0f, -1.5f * t3_0 + 2.0f * t2_0 + _S5, 0.5f * t3_0 - 0.5f * t2_0);
}


#line 961
float4 sampleBicubic_0(packed_float4 device* src_0, int w_1, int h_1, float edge_1, int2 at_0, float2 offset_0)
{
    float2 whole_0 = floor(offset_0);
    float2 t_2 = offset_0 - whole_0;
    int2 k_1 = at_0 + int2(whole_0);
    if(!isInside_0(k_1, t_2, w_1, h_1, edge_1))
    {

#line 966
        return float4(0.0f) ;
    }

#line 967
    float4 _S6 = cubicWeights_0(t_2.x);

#line 967
    float4 _S7 = cubicWeights_0(t_2.y);
    float4 _S8 = float4(0.0f) ;

#line 968
    float4 lo_0 = _S8;

#line 968
    float4 hi_0 = _S8;

#line 968
    int j_0 = int(0);

#line 968
    float4 acc_0 = _S8;
    for(;;)
    {

#line 969
        if(j_0 < int(4))
        {
        }
        else
        {

#line 969
            break;
        }

#line 970
        int _S9 = clamp(k_1.y - int(1) + j_0, int(0), h_1 - int(1)) * w_1;

#line 970
        float4 lo_1 = lo_0;

#line 970
        float4 hi_1 = hi_0;

#line 970
        int i_0 = int(0);
        for(;;)
        {

#line 971
            if(i_0 < int(4))
            {
            }
            else
            {

#line 971
                break;
            }

#line 971
            float4 _S10 = float4(*(src_0+(_S9 + clamp(k_1.x - int(1) + i_0, int(0), w_1 - int(1))))) ;

            float4 acc_1 = acc_0 + float4((_S6[i_0] * _S7[j_0]))  * _S10;
            bool _S11 = i_0 == int(1);

#line 974
            bool _S12;

#line 974
            if(_S11)
            {

#line 974
                _S12 = true;

#line 974
            }
            else
            {

#line 974
                _S12 = i_0 == int(2);

#line 974
            }

#line 974
            bool _S13;

#line 974
            if(_S12)
            {

#line 974
                if(j_0 == int(1))
                {

#line 974
                    _S13 = true;

#line 974
                }
                else
                {

#line 974
                    _S13 = j_0 == int(2);

#line 974
                }

#line 974
            }
            else
            {

#line 974
                _S13 = false;

#line 974
            }

#line 974
            if(_S13)
            {

#line 974
                bool first_0;
                if(_S11)
                {

#line 975
                    first_0 = j_0 == int(1);

#line 975
                }
                else
                {

#line 975
                    first_0 = false;

#line 975
                }

#line 975
                float4 _S14;
                if(first_0)
                {

#line 976
                    _S14 = _S10;

#line 976
                }
                else
                {

#line 976
                    _S14 = min(lo_1, _S10);

#line 976
                }

#line 976
                float4 _S15;
                if(first_0)
                {

#line 977
                    _S15 = _S10;

#line 977
                }
                else
                {

#line 977
                    _S15 = max(hi_1, _S10);

#line 977
                }

#line 977
                lo_1 = _S14;

#line 977
                hi_1 = _S15;

#line 974
            }

#line 971
            i_0 = i_0 + int(1);

#line 971
            acc_0 = acc_1;

#line 971
        }

#line 969
        int _S16 = j_0 + int(1);

#line 969
        lo_0 = lo_1;

#line 969
        hi_0 = hi_1;

#line 969
        j_0 = _S16;

#line 969
    }

#line 981
    return min(max(acc_0, lo_0), hi_0);
}


#line 16
bool outside_0(uint3 id_0, float device* p_0, uint thread* i_1)
{
    uint w_2 = uint(p_0[int(0)]);

#line 18
    uint h_2 = uint(p_0[int(1)]);
    uint _S17 = id_0.y;

#line 19
    uint _S18 = id_0.x;

#line 19
    *i_1 = _S17 * w_2 + _S18;

#line 19
    bool _S19;
    if(_S18 >= w_2)
    {

#line 20
        _S19 = true;

#line 20
    }
    else
    {

#line 20
        _S19 = _S17 >= h_2;

#line 20
    }

#line 20
    return _S19;
}


#line 996
void lookUp_0(packed_float4 device* grid_0, int2 at_1, int spacing_0, int columns_0, bool split_0, float4 thread* green_0, float4 thread* others_0)
{
    int2 cell_0 = at_1 / int2(spacing_0) ;
    int _S20 = cell_0.x;

#line 999
    float _S21 = float(spacing_0);

#line 999
    float4 _S22 = cubicWeights_0(float(at_1.x - _S20 * spacing_0) / _S21);
    int _S23 = cell_0.y;

#line 1000
    float4 _S24 = cubicWeights_0(float(at_1.y - _S23 * spacing_0) / _S21);
    float4 _S25 = float4(0.0f) ;

#line 1001
    *green_0 = _S25;

#line 1001
    *others_0 = _S25;

#line 1001
    int b_0 = int(0);
    for(;;)
    {

#line 1002
        if(b_0 < int(4))
        {
        }
        else
        {

#line 1002
            break;
        }

#line 1002
        int a_0 = int(0);
        for(;;)
        {

#line 1003
            if(a_0 < int(4))
            {
            }
            else
            {

#line 1003
                break;
            }

#line 1004
            int node_0 = int(2) * ((_S23 + b_0) * columns_0 + _S20 + a_0);

#line 1004
            float4 _S26 = float4((_S22[a_0] * _S24[b_0])) ;

            *green_0 = *green_0 + _S26 * float4(*(grid_0+node_0)) ;
            if(split_0)
            {

#line 1007
                *others_0 = *others_0 + _S26 * float4(*(grid_0+(node_0 + int(1)))) ;

#line 1007
            }

#line 1003
            a_0 = a_0 + int(1);

#line 1003
        }

#line 1002
        b_0 = b_0 + int(1);

#line 1002
    }

#line 1010
    return;
}


#line 985
float4 nearest_0(packed_float4 device* src_1, int w_3, int h_3, float edge_2, int2 at_2, float2 offset_1)
{
    float2 whole_1 = floor(offset_1);

#line 987
    float2 t_3 = offset_1 - whole_1;
    int2 k_2 = at_2 + int2(whole_1);
    if(!isInside_0(k_2, t_3, w_3, h_3, edge_2))
    {

#line 989
        return float4(0.0f) ;
    }

#line 990
    int2 k_3 = clamp(k_2 + int2(t_3 + float2(0.5f) ), int2(int(0), int(0)), int2(w_3 - int(1), h_3 - int(1)));
    return float4(*(src_1+uint(k_3.y * w_3 + k_3.x))) ;
}


#line 1016
struct KernelContext_0
{
    packed_float4 device* entryPointParams_src_0;
    packed_float4 device* entryPointParams_grid_0;
    packed_float4 device* entryPointParams_dst_0;
    float device* entryPointParams_p_0;
};


#line 1016
[[kernel]] void warp(uint3 id_1 [[thread_position_in_grid]], packed_float4 device* entryPointParams_src_1 [[buffer(0)]], packed_float4 device* entryPointParams_grid_1 [[buffer(1)]], packed_float4 device* entryPointParams_dst_1 [[buffer(2)]], float device* entryPointParams_p_1 [[buffer(3)]])
{

#line 1016
    thread KernelContext_0 kernelContext_0;

#line 1016
    (&kernelContext_0)->entryPointParams_src_0 = entryPointParams_src_1;

#line 1016
    (&kernelContext_0)->entryPointParams_grid_0 = entryPointParams_grid_1;

#line 1016
    (&kernelContext_0)->entryPointParams_dst_0 = entryPointParams_dst_1;

#line 1016
    (&kernelContext_0)->entryPointParams_p_0 = entryPointParams_p_1;

#line 1022
    thread uint i_2;

#line 1022
    bool _S27 = outside_0(id_1, entryPointParams_p_1, &i_2);

#line 1022
    if(_S27)
    {

#line 1022
        return;
    }

#line 1023
    int w_4 = int((&kernelContext_0)->entryPointParams_p_0[int(2)]);

#line 1023
    int h_4 = int((&kernelContext_0)->entryPointParams_p_0[int(3)]);
    int2 at_3 = int2(int(id_1.x), int(id_1.y));
    bool split_1 = (&kernelContext_0)->entryPointParams_p_0[int(7)] != 0.0f;
    thread float4 green_1;

#line 1026
    thread float4 others_1;

#line 1026
    lookUp_0((&kernelContext_0)->entryPointParams_grid_0, at_3, int((&kernelContext_0)->entryPointParams_p_0[int(4)]), int((&kernelContext_0)->entryPointParams_p_0[int(5)]), split_1, &green_1, &others_1);

    thread float4 v_0;
    if((&kernelContext_0)->entryPointParams_p_0[int(8)] == 0.0f)
    {

#line 1029
        float4 _S28 = sampleBicubic_0((&kernelContext_0)->entryPointParams_src_0, w_4, h_4, (&kernelContext_0)->entryPointParams_p_0[int(6)], at_3, green_1.xy);
        v_0 = _S28;
        if(split_1)
        {

#line 1031
            float4 _S29 = sampleBicubic_0((&kernelContext_0)->entryPointParams_src_0, w_4, h_4, (&kernelContext_0)->entryPointParams_p_0[int(6)], at_3, green_1.xy + others_1.xy);
            v_0.x = _S29.x;

#line 1032
            float4 _S30 = sampleBicubic_0((&kernelContext_0)->entryPointParams_src_0, w_4, h_4, (&kernelContext_0)->entryPointParams_p_0[int(6)], at_3, green_1.xy + others_1.zw);
            v_0.z = _S30.z;

#line 1031
        }

#line 1029
    }
    else
    {

#line 1029
        float4 _S31 = nearest_0((&kernelContext_0)->entryPointParams_src_0, w_4, h_4, (&kernelContext_0)->entryPointParams_p_0[int(6)], at_3, green_1.xy);

#line 1036
        v_0 = _S31;
        if(split_1)
        {

#line 1037
            float4 _S32 = nearest_0((&kernelContext_0)->entryPointParams_src_0, w_4, h_4, (&kernelContext_0)->entryPointParams_p_0[int(6)], at_3, green_1.xy + others_1.xy);
            v_0.x = _S32.x;

#line 1038
            float4 _S33 = nearest_0((&kernelContext_0)->entryPointParams_src_0, w_4, h_4, (&kernelContext_0)->entryPointParams_p_0[int(6)], at_3, green_1.xy + others_1.zw);
            v_0.z = _S33.z;

#line 1037
        }

#line 1029
    }

#line 1029
    *((&kernelContext_0)->entryPointParams_dst_0+i_2) = packed_float4(float4(v_0.xyz * float3(green_1.z) , v_0.w)) ;

#line 1043
    return;
}

