#include <metal_stdlib>
#include <metal_math>
#include <metal_texture>
using namespace metal;

#line 741 "Shaders/Kernels.slang"
float4 cubicWeights_0(float t_0)
{
    float t2_0 = t_0 * t_0;

#line 743
    float t3_0 = t2_0 * t_0;
    float _S1 = 0.5f * t_0;

#line 744
    return float4(-0.5f * t3_0 + t2_0 - _S1, 1.5f * t3_0 - 2.5f * t2_0 + 1.0f, -1.5f * t3_0 + 2.0f * t2_0 + _S1, 0.5f * t3_0 - 0.5f * t2_0);
}




float4 sampleBicubic_0(packed_float4 device* src_0, int w_0, int h_0, float edge_0, int2 at_0, float2 offset_0)
{
    float2 whole_0 = floor(offset_0);
    float2 t_1 = offset_0 - whole_0;
    int2 k_0 = at_0 + int2(whole_0);

    int _S2 = k_0.x;

#line 756
    float _S3 = t_1.x;

#line 756
    float _S4 = - edge_0;

#line 756
    bool _S5;

#line 756
    if((float(_S2) + _S3) > _S4)
    {

#line 756
        _S5 = (float(k_0.y) + t_1.y) > _S4;

#line 756
    }
    else
    {

#line 756
        _S5 = false;

#line 756
    }
    if(_S5)
    {

#line 757
        _S5 = (float(_S2 - (w_0 - int(1))) + _S3) < edge_0;

#line 757
    }
    else
    {

#line 757
        _S5 = false;

#line 757
    }

#line 757
    if(_S5)
    {

#line 757
        _S5 = (float(k_0.y - (h_0 - int(1))) + t_1.y) < edge_0;

#line 757
    }
    else
    {

#line 757
        _S5 = false;

#line 757
    }

#line 756
    if(!_S5)
    {

#line 757
        return float4(0.0f) ;
    }

#line 758
    float4 _S6 = cubicWeights_0(_S3);

#line 758
    float4 _S7 = cubicWeights_0(t_1.y);
    float4 _S8 = float4(0.0f) ;

#line 759
    float4 lo_0 = _S8;

#line 759
    float4 hi_0 = _S8;

#line 759
    int j_0 = int(0);

#line 759
    float4 acc_0 = _S8;
    for(;;)
    {

#line 760
        if(j_0 < int(4))
        {
        }
        else
        {

#line 760
            break;
        }

#line 761
        int _S9 = clamp(k_0.y - int(1) + j_0, int(0), h_0 - int(1)) * w_0;

#line 761
        float4 lo_1 = lo_0;

#line 761
        float4 hi_1 = hi_0;

#line 761
        int i_0 = int(0);
        for(;;)
        {

#line 762
            if(i_0 < int(4))
            {
            }
            else
            {

#line 762
                break;
            }

#line 762
            float4 _S10 = float4(*(src_0+(_S9 + clamp(_S2 - int(1) + i_0, int(0), w_0 - int(1))))) ;

            float4 acc_1 = acc_0 + float4((_S6[i_0] * _S7[j_0]))  * _S10;
            bool _S11 = i_0 == int(1);

#line 765
            if(_S11)
            {

#line 765
                _S5 = true;

#line 765
            }
            else
            {

#line 765
                _S5 = i_0 == int(2);

#line 765
            }

#line 765
            bool _S12;

#line 765
            if(_S5)
            {

#line 765
                if(j_0 == int(1))
                {

#line 765
                    _S12 = true;

#line 765
                }
                else
                {

#line 765
                    _S12 = j_0 == int(2);

#line 765
                }

#line 765
            }
            else
            {

#line 765
                _S12 = false;

#line 765
            }

#line 765
            if(_S12)
            {

#line 765
                bool first_0;
                if(_S11)
                {

#line 766
                    first_0 = j_0 == int(1);

#line 766
                }
                else
                {

#line 766
                    first_0 = false;

#line 766
                }

#line 766
                float4 _S13;
                if(first_0)
                {

#line 767
                    _S13 = _S10;

#line 767
                }
                else
                {

#line 767
                    _S13 = min(lo_1, _S10);

#line 767
                }

#line 767
                float4 _S14;
                if(first_0)
                {

#line 768
                    _S14 = _S10;

#line 768
                }
                else
                {

#line 768
                    _S14 = max(hi_1, _S10);

#line 768
                }

#line 768
                lo_1 = _S13;

#line 768
                hi_1 = _S14;

#line 765
            }

#line 762
            i_0 = i_0 + int(1);

#line 762
            acc_0 = acc_1;

#line 762
        }

#line 760
        int _S15 = j_0 + int(1);

#line 760
        lo_0 = lo_1;

#line 760
        hi_0 = hi_1;

#line 760
        j_0 = _S15;

#line 760
    }

#line 772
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


#line 777
void lookUp_0(packed_float4 device* grid_0, int2 at_1, int spacing_0, int columns_0, bool split_0, float4 thread* green_0, float4 thread* others_0)
{
    int2 cell_0 = at_1 / int2(spacing_0) ;
    int _S19 = cell_0.x;

#line 780
    float _S20 = float(spacing_0);

#line 780
    float4 _S21 = cubicWeights_0(float(at_1.x - _S19 * spacing_0) / _S20);
    int _S22 = cell_0.y;

#line 781
    float4 _S23 = cubicWeights_0(float(at_1.y - _S22 * spacing_0) / _S20);
    float4 _S24 = float4(0.0f) ;

#line 782
    *green_0 = _S24;

#line 782
    *others_0 = _S24;

#line 782
    int b_0 = int(0);
    for(;;)
    {

#line 783
        if(b_0 < int(4))
        {
        }
        else
        {

#line 783
            break;
        }

#line 783
        int a_0 = int(0);
        for(;;)
        {

#line 784
            if(a_0 < int(4))
            {
            }
            else
            {

#line 784
                break;
            }

#line 785
            int node_0 = int(2) * ((_S22 + b_0) * columns_0 + _S19 + a_0);

#line 785
            float4 _S25 = float4((_S21[a_0] * _S23[b_0])) ;

            *green_0 = *green_0 + _S25 * float4(*(grid_0+node_0)) ;
            if(split_0)
            {

#line 788
                *others_0 = *others_0 + _S25 * float4(*(grid_0+(node_0 + int(1)))) ;

#line 788
            }

#line 784
            a_0 = a_0 + int(1);

#line 784
        }

#line 783
        b_0 = b_0 + int(1);

#line 783
    }

#line 791
    return;
}



struct KernelContext_0
{
    packed_float4 device* entryPointParams_src_0;
    packed_float4 device* entryPointParams_grid_0;
    packed_float4 device* entryPointParams_dst_0;
    float device* entryPointParams_p_0;
};


#line 796
[[kernel]] void warp(uint3 id_1 [[thread_position_in_grid]], packed_float4 device* entryPointParams_src_1 [[buffer(0)]], packed_float4 device* entryPointParams_grid_1 [[buffer(1)]], packed_float4 device* entryPointParams_dst_1 [[buffer(2)]], float device* entryPointParams_p_1 [[buffer(3)]])
{

#line 796
    thread KernelContext_0 kernelContext_0;

#line 796
    (&kernelContext_0)->entryPointParams_src_0 = entryPointParams_src_1;

#line 796
    (&kernelContext_0)->entryPointParams_grid_0 = entryPointParams_grid_1;

#line 796
    (&kernelContext_0)->entryPointParams_dst_0 = entryPointParams_dst_1;

#line 796
    (&kernelContext_0)->entryPointParams_p_0 = entryPointParams_p_1;

#line 802
    thread uint i_2;

#line 802
    bool _S26 = outside_0(id_1, entryPointParams_p_1, &i_2);

#line 802
    if(_S26)
    {

#line 802
        return;
    }

#line 803
    int w_2 = int((&kernelContext_0)->entryPointParams_p_0[int(2)]);

#line 803
    int h_2 = int((&kernelContext_0)->entryPointParams_p_0[int(3)]);
    int2 at_2 = int2(int(id_1.x), int(id_1.y));
    bool split_1 = (&kernelContext_0)->entryPointParams_p_0[int(7)] != 0.0f;
    thread float4 green_1;

#line 806
    thread float4 others_1;

#line 806
    lookUp_0((&kernelContext_0)->entryPointParams_grid_0, at_2, int((&kernelContext_0)->entryPointParams_p_0[int(4)]), int((&kernelContext_0)->entryPointParams_p_0[int(5)]), split_1, &green_1, &others_1);

#line 806
    float4 _S27 = sampleBicubic_0((&kernelContext_0)->entryPointParams_src_0, w_2, h_2, (&kernelContext_0)->entryPointParams_p_0[int(6)], at_2, green_1.xy);

    thread float4 v_0 = _S27;
    if(split_1)
    {

#line 809
        float4 _S28 = sampleBicubic_0((&kernelContext_0)->entryPointParams_src_0, w_2, h_2, (&kernelContext_0)->entryPointParams_p_0[int(6)], at_2, green_1.xy + others_1.xy);
        v_0.x = _S28.x;

#line 810
        float4 _S29 = sampleBicubic_0((&kernelContext_0)->entryPointParams_src_0, w_2, h_2, (&kernelContext_0)->entryPointParams_p_0[int(6)], at_2, green_1.xy + others_1.zw);
        v_0.z = _S29.z;

#line 809
    }

#line 809
    *((&kernelContext_0)->entryPointParams_dst_0+i_2) = packed_float4(float4(v_0.xyz * float3(green_1.z) , v_0.w)) ;

#line 814
    return;
}

