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
float sampleBicubic_0(float device* src_0, int w_1, int h_1, float edge_1, int2 at_0, float2 offset_0)
{
    float2 whole_0 = floor(offset_0);
    float2 t_2 = offset_0 - whole_0;
    int2 k_1 = at_0 + int2(whole_0);
    if(!isInside_0(k_1, t_2, w_1, h_1, edge_1))
    {

#line 966
        return 0.0f;
    }

#line 967
    float4 _S6 = cubicWeights_0(t_2.x);

#line 967
    float4 _S7 = cubicWeights_0(t_2.y);

#line 967
    float lo_0 = 0.0f;

#line 967
    float hi_0 = 0.0f;

#line 967
    int j_0 = int(0);

#line 967
    float acc_0 = 0.0f;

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
        int _S8 = clamp(k_1.y - int(1) + j_0, int(0), h_1 - int(1)) * w_1;

#line 970
        float lo_1 = lo_0;

#line 970
        float hi_1 = hi_0;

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

#line 972
            float device* _S9 = src_0+(_S8 + clamp(k_1.x - int(1) + i_0, int(0), w_1 - int(1)));

#line 972
            float v_0 = *_S9;
            float acc_1 = acc_0 + _S6[i_0] * _S7[j_0] * *_S9;
            bool _S10 = i_0 == int(1);

#line 974
            bool _S11;

#line 974
            if(_S10)
            {

#line 974
                _S11 = true;

#line 974
            }
            else
            {

#line 974
                _S11 = i_0 == int(2);

#line 974
            }

#line 974
            bool _S12;

#line 974
            if(_S11)
            {

#line 974
                if(j_0 == int(1))
                {

#line 974
                    _S12 = true;

#line 974
                }
                else
                {

#line 974
                    _S12 = j_0 == int(2);

#line 974
                }

#line 974
            }
            else
            {

#line 974
                _S12 = false;

#line 974
            }

#line 974
            if(_S12)
            {

#line 974
                bool first_0;
                if(_S10)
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
                float _S13;
                if(first_0)
                {

#line 976
                    _S13 = v_0;

#line 976
                }
                else
                {

#line 976
                    _S13 = min(lo_1, v_0);

#line 976
                }

#line 976
                float _S14;
                if(first_0)
                {

#line 977
                    _S14 = v_0;

#line 977
                }
                else
                {

#line 977
                    _S14 = max(hi_1, v_0);

#line 977
                }

#line 977
                lo_1 = _S13;

#line 977
                hi_1 = _S14;

#line 974
            }

#line 971
            i_0 = i_0 + int(1);

#line 971
            acc_0 = acc_1;

#line 971
        }

#line 969
        int _S15 = j_0 + int(1);

#line 969
        lo_0 = lo_1;

#line 969
        hi_0 = hi_1;

#line 969
        j_0 = _S15;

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
    uint _S16 = id_0.y;

#line 19
    uint _S17 = id_0.x;

#line 19
    *i_1 = _S16 * w_2 + _S17;

#line 19
    bool _S18;
    if(_S17 >= w_2)
    {

#line 20
        _S18 = true;

#line 20
    }
    else
    {

#line 20
        _S18 = _S16 >= h_2;

#line 20
    }

#line 20
    return _S18;
}


#line 996
void lookUp_0(packed_float4 device* grid_0, int2 at_1, int spacing_0, int columns_0, bool split_0, float4 thread* green_0, float4 thread* others_0)
{
    int2 cell_0 = at_1 / int2(spacing_0) ;
    int _S19 = cell_0.x;

#line 999
    float _S20 = float(spacing_0);

#line 999
    float4 _S21 = cubicWeights_0(float(at_1.x - _S19 * spacing_0) / _S20);
    int _S22 = cell_0.y;

#line 1000
    float4 _S23 = cubicWeights_0(float(at_1.y - _S22 * spacing_0) / _S20);
    float4 _S24 = float4(0.0f) ;

#line 1001
    *green_0 = _S24;

#line 1001
    *others_0 = _S24;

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
            int node_0 = int(2) * ((_S22 + b_0) * columns_0 + _S19 + a_0);

#line 1004
            float4 _S25 = float4((_S21[a_0] * _S23[b_0])) ;

            *green_0 = *green_0 + _S25 * float4(*(grid_0+node_0)) ;
            if(split_0)
            {

#line 1007
                *others_0 = *others_0 + _S25 * float4(*(grid_0+(node_0 + int(1)))) ;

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


#line 1047
struct KernelContext_0
{
    float device* entryPointParams_src_0;
    packed_float4 device* entryPointParams_grid_0;
    float device* entryPointParams_dst_0;
    float device* entryPointParams_p_0;
};


#line 1047
[[kernel]] void warp_mask(uint3 id_1 [[thread_position_in_grid]], float device* entryPointParams_src_1 [[buffer(0)]], packed_float4 device* entryPointParams_grid_1 [[buffer(1)]], float device* entryPointParams_dst_1 [[buffer(2)]], float device* entryPointParams_p_1 [[buffer(3)]])
{

#line 1047
    thread KernelContext_0 kernelContext_0;

#line 1047
    (&kernelContext_0)->entryPointParams_src_0 = entryPointParams_src_1;

#line 1047
    (&kernelContext_0)->entryPointParams_grid_0 = entryPointParams_grid_1;

#line 1047
    (&kernelContext_0)->entryPointParams_dst_0 = entryPointParams_dst_1;

#line 1047
    (&kernelContext_0)->entryPointParams_p_0 = entryPointParams_p_1;

#line 1053
    thread uint i_2;

#line 1053
    bool _S26 = outside_0(id_1, entryPointParams_p_1, &i_2);

#line 1053
    if(_S26)
    {

#line 1053
        return;
    }

#line 1054
    int2 at_2 = int2(int(id_1.x), int(id_1.y));
    thread float4 from_0;

#line 1055
    thread float4 unused_0;

#line 1055
    lookUp_0((&kernelContext_0)->entryPointParams_grid_0, at_2, int((&kernelContext_0)->entryPointParams_p_0[int(4)]), int((&kernelContext_0)->entryPointParams_p_0[int(5)]), false, &from_0, &unused_0);

    float device* _S27 = (&kernelContext_0)->entryPointParams_dst_0+i_2;

#line 1057
    float _S28 = sampleBicubic_0((&kernelContext_0)->entryPointParams_src_0, int((&kernelContext_0)->entryPointParams_p_0[int(2)]), int((&kernelContext_0)->entryPointParams_p_0[int(3)]), (&kernelContext_0)->entryPointParams_p_0[int(6)], at_2, from_0.xy);

#line 1057
    *_S27 = _S28;
    return;
}

