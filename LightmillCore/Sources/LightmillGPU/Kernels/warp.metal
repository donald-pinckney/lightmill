#include <metal_stdlib>
#include <metal_math>
#include <metal_texture>
using namespace metal;

#line 905 "Shaders/Kernels.slang"
float4 cubicWeights_0(float t_0)
{
    float t2_0 = t_0 * t_0;

#line 907
    float t3_0 = t2_0 * t_0;
    float _S1 = 0.5f * t_0;

#line 908
    return float4(-0.5f * t3_0 + t2_0 - _S1, 1.5f * t3_0 - 2.5f * t2_0 + 1.0f, -1.5f * t3_0 + 2.0f * t2_0 + _S1, 0.5f * t3_0 - 0.5f * t2_0);
}




float4 sampleBicubic_0(packed_float4 device* src_0, int w_0, int h_0, float edge_0, int2 at_0, float2 offset_0)
{
    float2 whole_0 = floor(offset_0);
    float2 t_1 = offset_0 - whole_0;
    int2 k_0 = at_0 + int2(whole_0);

    int _S2 = k_0.x;

#line 920
    float _S3 = t_1.x;

#line 920
    float _S4 = - edge_0;

#line 920
    bool _S5;

#line 920
    if((float(_S2) + _S3) > _S4)
    {

#line 920
        _S5 = (float(k_0.y) + t_1.y) > _S4;

#line 920
    }
    else
    {

#line 920
        _S5 = false;

#line 920
    }
    if(_S5)
    {

#line 921
        _S5 = (float(_S2 - (w_0 - int(1))) + _S3) < edge_0;

#line 921
    }
    else
    {

#line 921
        _S5 = false;

#line 921
    }

#line 921
    if(_S5)
    {

#line 921
        _S5 = (float(k_0.y - (h_0 - int(1))) + t_1.y) < edge_0;

#line 921
    }
    else
    {

#line 921
        _S5 = false;

#line 921
    }

#line 920
    if(!_S5)
    {

#line 921
        return float4(0.0f) ;
    }

#line 922
    float4 _S6 = cubicWeights_0(_S3);

#line 922
    float4 _S7 = cubicWeights_0(t_1.y);
    float4 _S8 = float4(0.0f) ;

#line 923
    float4 lo_0 = _S8;

#line 923
    float4 hi_0 = _S8;

#line 923
    int j_0 = int(0);

#line 923
    float4 acc_0 = _S8;
    for(;;)
    {

#line 924
        if(j_0 < int(4))
        {
        }
        else
        {

#line 924
            break;
        }

#line 925
        int _S9 = clamp(k_0.y - int(1) + j_0, int(0), h_0 - int(1)) * w_0;

#line 925
        float4 lo_1 = lo_0;

#line 925
        float4 hi_1 = hi_0;

#line 925
        int i_0 = int(0);
        for(;;)
        {

#line 926
            if(i_0 < int(4))
            {
            }
            else
            {

#line 926
                break;
            }

#line 926
            float4 _S10 = float4(*(src_0+(_S9 + clamp(_S2 - int(1) + i_0, int(0), w_0 - int(1))))) ;

            float4 acc_1 = acc_0 + float4((_S6[i_0] * _S7[j_0]))  * _S10;
            bool _S11 = i_0 == int(1);

#line 929
            if(_S11)
            {

#line 929
                _S5 = true;

#line 929
            }
            else
            {

#line 929
                _S5 = i_0 == int(2);

#line 929
            }

#line 929
            bool _S12;

#line 929
            if(_S5)
            {

#line 929
                if(j_0 == int(1))
                {

#line 929
                    _S12 = true;

#line 929
                }
                else
                {

#line 929
                    _S12 = j_0 == int(2);

#line 929
                }

#line 929
            }
            else
            {

#line 929
                _S12 = false;

#line 929
            }

#line 929
            if(_S12)
            {

#line 929
                bool first_0;
                if(_S11)
                {

#line 930
                    first_0 = j_0 == int(1);

#line 930
                }
                else
                {

#line 930
                    first_0 = false;

#line 930
                }

#line 930
                float4 _S13;
                if(first_0)
                {

#line 931
                    _S13 = _S10;

#line 931
                }
                else
                {

#line 931
                    _S13 = min(lo_1, _S10);

#line 931
                }

#line 931
                float4 _S14;
                if(first_0)
                {

#line 932
                    _S14 = _S10;

#line 932
                }
                else
                {

#line 932
                    _S14 = max(hi_1, _S10);

#line 932
                }

#line 932
                lo_1 = _S13;

#line 932
                hi_1 = _S14;

#line 929
            }

#line 926
            i_0 = i_0 + int(1);

#line 926
            acc_0 = acc_1;

#line 926
        }

#line 924
        int _S15 = j_0 + int(1);

#line 924
        lo_0 = lo_1;

#line 924
        hi_0 = hi_1;

#line 924
        j_0 = _S15;

#line 924
    }

#line 936
    return min(max(acc_0, lo_0), hi_0);
}


#line 16
bool outside_0(uint3 id_0, float device* p_0, uint thread* i_1)
{
    uint w_1 = uint(p_0[int(0)]);

#line 18
    uint h_1 = uint(p_0[int(1)]);
    uint _S16 = id_0.y;

#line 19
    uint _S17 = id_0.x;

#line 19
    *i_1 = _S16 * w_1 + _S17;

#line 19
    bool _S18;
    if(_S17 >= w_1)
    {

#line 20
        _S18 = true;

#line 20
    }
    else
    {

#line 20
        _S18 = _S16 >= h_1;

#line 20
    }

#line 20
    return _S18;
}


#line 941
void lookUp_0(packed_float4 device* grid_0, int2 at_1, int spacing_0, int columns_0, bool split_0, float4 thread* green_0, float4 thread* others_0)
{
    int2 cell_0 = at_1 / int2(spacing_0) ;
    int _S19 = cell_0.x;

#line 944
    float _S20 = float(spacing_0);

#line 944
    float4 _S21 = cubicWeights_0(float(at_1.x - _S19 * spacing_0) / _S20);
    int _S22 = cell_0.y;

#line 945
    float4 _S23 = cubicWeights_0(float(at_1.y - _S22 * spacing_0) / _S20);
    float4 _S24 = float4(0.0f) ;

#line 946
    *green_0 = _S24;

#line 946
    *others_0 = _S24;

#line 946
    int b_0 = int(0);
    for(;;)
    {

#line 947
        if(b_0 < int(4))
        {
        }
        else
        {

#line 947
            break;
        }

#line 947
        int a_0 = int(0);
        for(;;)
        {

#line 948
            if(a_0 < int(4))
            {
            }
            else
            {

#line 948
                break;
            }

#line 949
            int node_0 = int(2) * ((_S22 + b_0) * columns_0 + _S19 + a_0);

#line 949
            float4 _S25 = float4((_S21[a_0] * _S23[b_0])) ;

            *green_0 = *green_0 + _S25 * float4(*(grid_0+node_0)) ;
            if(split_0)
            {

#line 952
                *others_0 = *others_0 + _S25 * float4(*(grid_0+(node_0 + int(1)))) ;

#line 952
            }

#line 948
            a_0 = a_0 + int(1);

#line 948
        }

#line 947
        b_0 = b_0 + int(1);

#line 947
    }

#line 955
    return;
}



struct KernelContext_0
{
    packed_float4 device* entryPointParams_src_0;
    packed_float4 device* entryPointParams_grid_0;
    packed_float4 device* entryPointParams_dst_0;
    float device* entryPointParams_p_0;
};


#line 960
[[kernel]] void warp(uint3 id_1 [[thread_position_in_grid]], packed_float4 device* entryPointParams_src_1 [[buffer(0)]], packed_float4 device* entryPointParams_grid_1 [[buffer(1)]], packed_float4 device* entryPointParams_dst_1 [[buffer(2)]], float device* entryPointParams_p_1 [[buffer(3)]])
{

#line 960
    thread KernelContext_0 kernelContext_0;

#line 960
    (&kernelContext_0)->entryPointParams_src_0 = entryPointParams_src_1;

#line 960
    (&kernelContext_0)->entryPointParams_grid_0 = entryPointParams_grid_1;

#line 960
    (&kernelContext_0)->entryPointParams_dst_0 = entryPointParams_dst_1;

#line 960
    (&kernelContext_0)->entryPointParams_p_0 = entryPointParams_p_1;

#line 966
    thread uint i_2;

#line 966
    bool _S26 = outside_0(id_1, entryPointParams_p_1, &i_2);

#line 966
    if(_S26)
    {

#line 966
        return;
    }

#line 967
    int w_2 = int((&kernelContext_0)->entryPointParams_p_0[int(2)]);

#line 967
    int h_2 = int((&kernelContext_0)->entryPointParams_p_0[int(3)]);
    int2 at_2 = int2(int(id_1.x), int(id_1.y));
    bool split_1 = (&kernelContext_0)->entryPointParams_p_0[int(7)] != 0.0f;
    thread float4 green_1;

#line 970
    thread float4 others_1;

#line 970
    lookUp_0((&kernelContext_0)->entryPointParams_grid_0, at_2, int((&kernelContext_0)->entryPointParams_p_0[int(4)]), int((&kernelContext_0)->entryPointParams_p_0[int(5)]), split_1, &green_1, &others_1);

#line 970
    float4 _S27 = sampleBicubic_0((&kernelContext_0)->entryPointParams_src_0, w_2, h_2, (&kernelContext_0)->entryPointParams_p_0[int(6)], at_2, green_1.xy);

    thread float4 v_0 = _S27;
    if(split_1)
    {

#line 973
        float4 _S28 = sampleBicubic_0((&kernelContext_0)->entryPointParams_src_0, w_2, h_2, (&kernelContext_0)->entryPointParams_p_0[int(6)], at_2, green_1.xy + others_1.xy);
        v_0.x = _S28.x;

#line 974
        float4 _S29 = sampleBicubic_0((&kernelContext_0)->entryPointParams_src_0, w_2, h_2, (&kernelContext_0)->entryPointParams_p_0[int(6)], at_2, green_1.xy + others_1.zw);
        v_0.z = _S29.z;

#line 973
    }

#line 973
    *((&kernelContext_0)->entryPointParams_dst_0+i_2) = packed_float4(float4(v_0.xyz * float3(green_1.z) , v_0.w)) ;

#line 978
    return;
}

