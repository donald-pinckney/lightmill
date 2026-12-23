#include <metal_stdlib>
#include <metal_math>
#include <metal_texture>
using namespace metal;

#line 783 "Shaders/Kernels.slang"
float4 cubicWeights_0(float t_0)
{
    float t2_0 = t_0 * t_0;

#line 785
    float t3_0 = t2_0 * t_0;
    float _S1 = 0.5f * t_0;

#line 786
    return float4(-0.5f * t3_0 + t2_0 - _S1, 1.5f * t3_0 - 2.5f * t2_0 + 1.0f, -1.5f * t3_0 + 2.0f * t2_0 + _S1, 0.5f * t3_0 - 0.5f * t2_0);
}




float sampleBicubic_0(float device* src_0, int w_0, int h_0, float edge_0, int2 at_0, float2 offset_0)
{
    float2 whole_0 = floor(offset_0);
    float2 t_1 = offset_0 - whole_0;
    int2 k_0 = at_0 + int2(whole_0);

    int _S2 = k_0.x;

#line 798
    float _S3 = t_1.x;

#line 798
    float _S4 = - edge_0;

#line 798
    bool _S5;

#line 798
    if((float(_S2) + _S3) > _S4)
    {

#line 798
        _S5 = (float(k_0.y) + t_1.y) > _S4;

#line 798
    }
    else
    {

#line 798
        _S5 = false;

#line 798
    }
    if(_S5)
    {

#line 799
        _S5 = (float(_S2 - (w_0 - int(1))) + _S3) < edge_0;

#line 799
    }
    else
    {

#line 799
        _S5 = false;

#line 799
    }

#line 799
    if(_S5)
    {

#line 799
        _S5 = (float(k_0.y - (h_0 - int(1))) + t_1.y) < edge_0;

#line 799
    }
    else
    {

#line 799
        _S5 = false;

#line 799
    }

#line 798
    if(!_S5)
    {

#line 799
        return 0.0f;
    }

#line 800
    float4 _S6 = cubicWeights_0(_S3);

#line 800
    float4 _S7 = cubicWeights_0(t_1.y);

#line 800
    float lo_0 = 0.0f;

#line 800
    float hi_0 = 0.0f;

#line 800
    int j_0 = int(0);

#line 800
    float acc_0 = 0.0f;

    for(;;)
    {

#line 802
        if(j_0 < int(4))
        {
        }
        else
        {

#line 802
            break;
        }

#line 803
        int _S8 = clamp(k_0.y - int(1) + j_0, int(0), h_0 - int(1)) * w_0;

#line 803
        float lo_1 = lo_0;

#line 803
        float hi_1 = hi_0;

#line 803
        int i_0 = int(0);
        for(;;)
        {

#line 804
            if(i_0 < int(4))
            {
            }
            else
            {

#line 804
                break;
            }

#line 805
            float device* _S9 = src_0+(_S8 + clamp(_S2 - int(1) + i_0, int(0), w_0 - int(1)));

#line 805
            float v_0 = *_S9;
            float acc_1 = acc_0 + _S6[i_0] * _S7[j_0] * *_S9;
            bool _S10 = i_0 == int(1);

#line 807
            if(_S10)
            {

#line 807
                _S5 = true;

#line 807
            }
            else
            {

#line 807
                _S5 = i_0 == int(2);

#line 807
            }

#line 807
            bool _S11;

#line 807
            if(_S5)
            {

#line 807
                if(j_0 == int(1))
                {

#line 807
                    _S11 = true;

#line 807
                }
                else
                {

#line 807
                    _S11 = j_0 == int(2);

#line 807
                }

#line 807
            }
            else
            {

#line 807
                _S11 = false;

#line 807
            }

#line 807
            if(_S11)
            {

#line 807
                bool first_0;
                if(_S10)
                {

#line 808
                    first_0 = j_0 == int(1);

#line 808
                }
                else
                {

#line 808
                    first_0 = false;

#line 808
                }

#line 808
                float _S12;
                if(first_0)
                {

#line 809
                    _S12 = v_0;

#line 809
                }
                else
                {

#line 809
                    _S12 = min(lo_1, v_0);

#line 809
                }

#line 809
                float _S13;
                if(first_0)
                {

#line 810
                    _S13 = v_0;

#line 810
                }
                else
                {

#line 810
                    _S13 = max(hi_1, v_0);

#line 810
                }

#line 810
                lo_1 = _S12;

#line 810
                hi_1 = _S13;

#line 807
            }

#line 804
            i_0 = i_0 + int(1);

#line 804
            acc_0 = acc_1;

#line 804
        }

#line 802
        int _S14 = j_0 + int(1);

#line 802
        lo_0 = lo_1;

#line 802
        hi_0 = hi_1;

#line 802
        j_0 = _S14;

#line 802
    }

#line 814
    return min(max(acc_0, lo_0), hi_0);
}


#line 16
bool outside_0(uint3 id_0, float device* p_0, uint thread* i_1)
{
    uint w_1 = uint(p_0[int(0)]);

#line 18
    uint h_1 = uint(p_0[int(1)]);
    uint _S15 = id_0.y;

#line 19
    uint _S16 = id_0.x;

#line 19
    *i_1 = _S15 * w_1 + _S16;

#line 19
    bool _S17;
    if(_S16 >= w_1)
    {

#line 20
        _S17 = true;

#line 20
    }
    else
    {

#line 20
        _S17 = _S15 >= h_1;

#line 20
    }

#line 20
    return _S17;
}


#line 819
void lookUp_0(packed_float4 device* grid_0, int2 at_1, int spacing_0, int columns_0, bool split_0, float4 thread* green_0, float4 thread* others_0)
{
    int2 cell_0 = at_1 / int2(spacing_0) ;
    int _S18 = cell_0.x;

#line 822
    float _S19 = float(spacing_0);

#line 822
    float4 _S20 = cubicWeights_0(float(at_1.x - _S18 * spacing_0) / _S19);
    int _S21 = cell_0.y;

#line 823
    float4 _S22 = cubicWeights_0(float(at_1.y - _S21 * spacing_0) / _S19);
    float4 _S23 = float4(0.0f) ;

#line 824
    *green_0 = _S23;

#line 824
    *others_0 = _S23;

#line 824
    int b_0 = int(0);
    for(;;)
    {

#line 825
        if(b_0 < int(4))
        {
        }
        else
        {

#line 825
            break;
        }

#line 825
        int a_0 = int(0);
        for(;;)
        {

#line 826
            if(a_0 < int(4))
            {
            }
            else
            {

#line 826
                break;
            }

#line 827
            int node_0 = int(2) * ((_S21 + b_0) * columns_0 + _S18 + a_0);

#line 827
            float4 _S24 = float4((_S20[a_0] * _S22[b_0])) ;

            *green_0 = *green_0 + _S24 * float4(*(grid_0+node_0)) ;
            if(split_0)
            {

#line 830
                *others_0 = *others_0 + _S24 * float4(*(grid_0+(node_0 + int(1)))) ;

#line 830
            }

#line 826
            a_0 = a_0 + int(1);

#line 826
        }

#line 825
        b_0 = b_0 + int(1);

#line 825
    }

#line 833
    return;
}


#line 860
struct KernelContext_0
{
    float device* entryPointParams_src_0;
    packed_float4 device* entryPointParams_grid_0;
    float device* entryPointParams_dst_0;
    float device* entryPointParams_p_0;
};


#line 860
[[kernel]] void warp_mask(uint3 id_1 [[thread_position_in_grid]], float device* entryPointParams_src_1 [[buffer(0)]], packed_float4 device* entryPointParams_grid_1 [[buffer(1)]], float device* entryPointParams_dst_1 [[buffer(2)]], float device* entryPointParams_p_1 [[buffer(3)]])
{

#line 860
    thread KernelContext_0 kernelContext_0;

#line 860
    (&kernelContext_0)->entryPointParams_src_0 = entryPointParams_src_1;

#line 860
    (&kernelContext_0)->entryPointParams_grid_0 = entryPointParams_grid_1;

#line 860
    (&kernelContext_0)->entryPointParams_dst_0 = entryPointParams_dst_1;

#line 860
    (&kernelContext_0)->entryPointParams_p_0 = entryPointParams_p_1;

#line 866
    thread uint i_2;

#line 866
    bool _S25 = outside_0(id_1, entryPointParams_p_1, &i_2);

#line 866
    if(_S25)
    {

#line 866
        return;
    }

#line 867
    int2 at_2 = int2(int(id_1.x), int(id_1.y));
    thread float4 from_0;

#line 868
    thread float4 unused_0;

#line 868
    lookUp_0((&kernelContext_0)->entryPointParams_grid_0, at_2, int((&kernelContext_0)->entryPointParams_p_0[int(4)]), int((&kernelContext_0)->entryPointParams_p_0[int(5)]), false, &from_0, &unused_0);

    float device* _S26 = (&kernelContext_0)->entryPointParams_dst_0+i_2;

#line 870
    float _S27 = sampleBicubic_0((&kernelContext_0)->entryPointParams_src_0, int((&kernelContext_0)->entryPointParams_p_0[int(2)]), int((&kernelContext_0)->entryPointParams_p_0[int(3)]), (&kernelContext_0)->entryPointParams_p_0[int(6)], at_2, from_0.xy);

#line 870
    *_S26 = _S27;
    return;
}

