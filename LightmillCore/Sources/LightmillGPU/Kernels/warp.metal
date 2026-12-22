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


#line 737
float4 cubicWeights_0(float t_0)
{
    float t2_0 = t_0 * t_0;

#line 739
    float t3_0 = t2_0 * t_0;
    float _S4 = 0.5f * t_0;

#line 740
    return float4(-0.5f * t3_0 + t2_0 - _S4, 1.5f * t3_0 - 2.5f * t2_0 + 1.0f, -1.5f * t3_0 + 2.0f * t2_0 + _S4, 0.5f * t3_0 - 0.5f * t2_0);
}



float4 sampleBicubic_0(packed_float4 device* src_0, int w_1, int h_1, float edge_0, int2 at_0, float2 offset_0)
{
    float2 whole_0 = floor(offset_0);
    float2 t_1 = offset_0 - whole_0;
    int2 k_0 = at_0 + int2(whole_0);
    int _S5 = k_0.x;

#line 750
    float _S6 = t_1.x;

#line 750
    float _S7 = - edge_0;

#line 750
    bool _S8;

#line 750
    if((float(_S5) + _S6) <= _S7)
    {

#line 750
        _S8 = true;

#line 750
    }
    else
    {

#line 750
        _S8 = (float(k_0.y) + t_1.y) <= _S7;

#line 750
    }
    if(_S8)
    {

#line 751
        _S8 = true;

#line 751
    }
    else
    {

#line 751
        _S8 = (float(_S5 - (w_1 - int(1))) + _S6) >= edge_0;

#line 751
    }

#line 751
    if(_S8)
    {

#line 751
        _S8 = true;

#line 751
    }
    else
    {

#line 751
        _S8 = (float(k_0.y - (h_1 - int(1))) + t_1.y) >= edge_0;

#line 751
    }

#line 750
    if(_S8)
    {

#line 751
        return float4(0.0f) ;
    }

#line 752
    float4 _S9 = cubicWeights_0(_S6);

#line 752
    float4 _S10 = cubicWeights_0(t_1.y);
    float4 _S11 = float4(0.0f) ;

#line 753
    float4 lo_0 = _S11;

#line 753
    float4 hi_0 = _S11;

#line 753
    int j_0 = int(0);

#line 753
    float4 acc_0 = _S11;
    for(;;)
    {

#line 754
        if(j_0 < int(4))
        {
        }
        else
        {

#line 754
            break;
        }

#line 755
        int _S12 = clamp(k_0.y - int(1) + j_0, int(0), h_1 - int(1)) * w_1;

#line 755
        float4 lo_1 = lo_0;

#line 755
        float4 hi_1 = hi_0;

#line 755
        int i_1 = int(0);
        for(;;)
        {

#line 756
            if(i_1 < int(4))
            {
            }
            else
            {

#line 756
                break;
            }

#line 756
            float4 _S13 = float4(*(src_0+(_S12 + clamp(_S5 - int(1) + i_1, int(0), w_1 - int(1))))) ;

            float4 acc_1 = acc_0 + float4((_S9[i_1] * _S10[j_0]))  * _S13;
            bool _S14 = i_1 == int(1);

#line 759
            if(_S14)
            {

#line 759
                _S8 = true;

#line 759
            }
            else
            {

#line 759
                _S8 = i_1 == int(2);

#line 759
            }

#line 759
            bool _S15;

#line 759
            if(_S8)
            {

#line 759
                if(j_0 == int(1))
                {

#line 759
                    _S15 = true;

#line 759
                }
                else
                {

#line 759
                    _S15 = j_0 == int(2);

#line 759
                }

#line 759
            }
            else
            {

#line 759
                _S15 = false;

#line 759
            }

#line 759
            if(_S15)
            {

#line 759
                bool first_0;
                if(_S14)
                {

#line 760
                    first_0 = j_0 == int(1);

#line 760
                }
                else
                {

#line 760
                    first_0 = false;

#line 760
                }

#line 760
                float4 _S16;
                if(first_0)
                {

#line 761
                    _S16 = _S13;

#line 761
                }
                else
                {

#line 761
                    _S16 = min(lo_1, _S13);

#line 761
                }

#line 761
                float4 _S17;
                if(first_0)
                {

#line 762
                    _S17 = _S13;

#line 762
                }
                else
                {

#line 762
                    _S17 = max(hi_1, _S13);

#line 762
                }

#line 762
                lo_1 = _S16;

#line 762
                hi_1 = _S17;

#line 759
            }

#line 756
            i_1 = i_1 + int(1);

#line 756
            acc_0 = acc_1;

#line 756
        }

#line 754
        int _S18 = j_0 + int(1);

#line 754
        lo_0 = lo_1;

#line 754
        hi_0 = hi_1;

#line 754
        j_0 = _S18;

#line 754
    }

#line 766
    return min(max(acc_0, lo_0), hi_0);
}




struct KernelContext_0
{
    packed_float4 device* entryPointParams_src_0;
    packed_float4 device* entryPointParams_grid_0;
    packed_float4 device* entryPointParams_dst_0;
    float device* entryPointParams_p_0;
};


#line 772
[[kernel]] void warp(uint3 id_1 [[thread_position_in_grid]], packed_float4 device* entryPointParams_src_1 [[buffer(0)]], packed_float4 device* entryPointParams_grid_1 [[buffer(1)]], packed_float4 device* entryPointParams_dst_1 [[buffer(2)]], float device* entryPointParams_p_1 [[buffer(3)]])
{

#line 772
    thread KernelContext_0 kernelContext_0;

#line 772
    (&kernelContext_0)->entryPointParams_src_0 = entryPointParams_src_1;

#line 772
    (&kernelContext_0)->entryPointParams_grid_0 = entryPointParams_grid_1;

#line 772
    (&kernelContext_0)->entryPointParams_dst_0 = entryPointParams_dst_1;

#line 772
    (&kernelContext_0)->entryPointParams_p_0 = entryPointParams_p_1;

#line 778
    thread uint i_2;

#line 778
    bool _S19 = outside_0(id_1, entryPointParams_p_1, &i_2);

#line 778
    if(_S19)
    {

#line 778
        return;
    }

#line 779
    int w_2 = int((&kernelContext_0)->entryPointParams_p_0[int(2)]);

#line 779
    int h_2 = int((&kernelContext_0)->entryPointParams_p_0[int(3)]);

#line 779
    int spacing_0 = int((&kernelContext_0)->entryPointParams_p_0[int(4)]);

#line 779
    int _S20 = int((&kernelContext_0)->entryPointParams_p_0[int(5)]);
    int _S21 = int(id_1.x);

#line 780
    int _S22 = int(id_1.y);

#line 780
    int2 at_1 = int2(_S21, _S22);
    int2 cell_0 = at_1 / int2(spacing_0) ;
    int _S23 = cell_0.x;

#line 782
    float _S24 = float(spacing_0);

#line 782
    float4 _S25 = cubicWeights_0(float(_S21 - _S23 * spacing_0) / _S24);
    int _S26 = cell_0.y;

#line 783
    float4 _S27 = cubicWeights_0(float(_S22 - _S26 * spacing_0) / _S24);
    bool split_0 = (&kernelContext_0)->entryPointParams_p_0[int(7)] != 0.0f;
    float4 _S28 = float4(0.0f) ;

#line 785
    int b_0 = int(0);

#line 785
    float4 green_0 = _S28;

#line 785
    float4 others_0 = _S28;
    for(;;)
    {

#line 786
        if(b_0 < int(4))
        {
        }
        else
        {

#line 786
            break;
        }

#line 786
        int a_0 = int(0);

#line 786
        float4 others_1 = others_0;
        for(;;)
        {

#line 787
            if(a_0 < int(4))
            {
            }
            else
            {

#line 787
                break;
            }

#line 788
            int node_0 = int(2) * ((_S26 + b_0) * _S20 + _S23 + a_0);

#line 788
            float4 _S29 = float4((_S25[a_0] * _S27[b_0])) ;

            float4 green_1 = green_0 + _S29 * float4(*((&kernelContext_0)->entryPointParams_grid_0+node_0)) ;
            if(split_0)
            {

#line 791
                others_1 = others_1 + _S29 * float4(*((&kernelContext_0)->entryPointParams_grid_0+(node_0 + int(1)))) ;

#line 791
            }

#line 787
            a_0 = a_0 + int(1);

#line 787
            green_0 = green_1;

#line 787
        }

#line 786
        b_0 = b_0 + int(1);

#line 786
        others_0 = others_1;

#line 786
    }

#line 794
    float2 _S30 = green_0.xy;

#line 794
    float4 _S31 = sampleBicubic_0((&kernelContext_0)->entryPointParams_src_0, w_2, h_2, (&kernelContext_0)->entryPointParams_p_0[int(6)], at_1, _S30);

#line 794
    thread float4 v_0 = _S31;
    if(split_0)
    {

#line 795
        float4 _S32 = sampleBicubic_0((&kernelContext_0)->entryPointParams_src_0, w_2, h_2, (&kernelContext_0)->entryPointParams_p_0[int(6)], at_1, _S30 + others_0.xy);
        v_0.x = _S32.x;

#line 796
        float4 _S33 = sampleBicubic_0((&kernelContext_0)->entryPointParams_src_0, w_2, h_2, (&kernelContext_0)->entryPointParams_p_0[int(6)], at_1, _S30 + others_0.zw);
        v_0.z = _S33.z;

#line 795
    }

#line 795
    *((&kernelContext_0)->entryPointParams_dst_0+i_2) = packed_float4(float4(v_0.xyz * float3(green_0.z) , v_0.w)) ;

#line 800
    return;
}

