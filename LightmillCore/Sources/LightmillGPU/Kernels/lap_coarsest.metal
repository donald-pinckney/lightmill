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


#line 944
float4 cubicWeights_0(float t_0)
{
    float t2_0 = t_0 * t_0;

#line 946
    float t3_0 = t2_0 * t_0;
    float _S4 = 0.5f * t_0;

#line 947
    return float4(-0.5f * t3_0 + t2_0 - _S4, 1.5f * t3_0 - 2.5f * t2_0 + 1.0f, -1.5f * t3_0 + 2.0f * t2_0 + _S4, 0.5f * t3_0 - 0.5f * t2_0);
}


#line 512
struct KernelContext_0
{
    float device* entryPointParams_guide_0;
    float device* entryPointParams_change_0;
    float device* entryPointParams_dst_0;
    float device* entryPointParams_p_0;
};


#line 512
[[kernel]] void lap_coarsest(uint3 id_1 [[thread_position_in_grid]], float device* entryPointParams_guide_1 [[buffer(0)]], float device* entryPointParams_change_1 [[buffer(1)]], float device* entryPointParams_dst_1 [[buffer(2)]], float device* entryPointParams_p_1 [[buffer(3)]])
{

#line 512
    thread KernelContext_0 kernelContext_0;

#line 512
    (&kernelContext_0)->entryPointParams_guide_0 = entryPointParams_guide_1;

#line 512
    (&kernelContext_0)->entryPointParams_change_0 = entryPointParams_change_1;

#line 512
    (&kernelContext_0)->entryPointParams_dst_0 = entryPointParams_dst_1;

#line 512
    (&kernelContext_0)->entryPointParams_p_0 = entryPointParams_p_1;

#line 518
    thread uint i_1;

#line 518
    bool _S5 = outside_0(id_1, entryPointParams_p_1, &i_1);

#line 518
    if(_S5)
    {

#line 518
        return;
    }

#line 519
    int _S6 = int((&kernelContext_0)->entryPointParams_p_0[int(2)]);

#line 519
    int _S7 = int((&kernelContext_0)->entryPointParams_p_0[int(3)]);
    float _S8 = float(id_1.x) * (&kernelContext_0)->entryPointParams_p_0[int(4)] + (&kernelContext_0)->entryPointParams_p_0[int(5)];

#line 520
    float _S9 = float(id_1.y) * (&kernelContext_0)->entryPointParams_p_0[int(6)] + (&kernelContext_0)->entryPointParams_p_0[int(7)];
    int2 _S10 = int2(floor(float2(_S8, _S9)));
    int _S11 = _S10.x;

#line 522
    float4 _S12 = cubicWeights_0(_S8 - float(_S11));

#line 522
    int _S13 = _S10.y;

#line 522
    float4 _S14 = cubicWeights_0(_S9 - float(_S13));

#line 522
    int j_0 = int(0);

#line 522
    float v_0 = 0.0f;

    for(;;)
    {

#line 524
        if(j_0 < int(4))
        {
        }
        else
        {

#line 524
            break;
        }

#line 525
        int _S15 = clamp(_S13 + j_0 - int(1), int(0), _S7 - int(1)) * _S6;

#line 525
        int n_0 = int(0);
        for(;;)
        {

#line 526
            if(n_0 < int(4))
            {
            }
            else
            {

#line 526
                break;
            }

#line 526
            float v_1 = v_0 + _S14[j_0] * _S12[n_0] * *((&kernelContext_0)->entryPointParams_change_0+uint(_S15 + clamp(_S11 + n_0 - int(1), int(0), _S6 - int(1))));

#line 526
            n_0 = n_0 + int(1);

#line 526
            v_0 = v_1;

#line 526
        }

#line 524
        j_0 = j_0 + int(1);

#line 524
    }



    *((&kernelContext_0)->entryPointParams_dst_0+i_1) = *((&kernelContext_0)->entryPointParams_guide_0+i_1) + v_0;
    return;
}

