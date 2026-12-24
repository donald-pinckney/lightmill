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

float4 cubicWeights_0(float t_0)
{
    float t2_0 = t_0 * t_0;
    float t3_0 = t2_0 * t_0;
    float _S4 = 0.5f * t_0;
    return float4(-0.5f * t3_0 + t2_0 - _S4, 1.5f * t3_0 - 2.5f * t2_0 + 1.0f, -1.5f * t3_0 + 2.0f * t2_0 + _S4, 0.5f * t3_0 - 0.5f * t2_0);
}

struct KernelContext_0
{
    float device* entryPointParams_guide_0;
    float device* entryPointParams_change_0;
    float device* entryPointParams_dst_0;
    float device* entryPointParams_p_0;
};

[[kernel]] void lap_coarsest(uint3 id_1 [[thread_position_in_grid]], float device* entryPointParams_guide_1 [[buffer(0)]], float device* entryPointParams_change_1 [[buffer(1)]], float device* entryPointParams_dst_1 [[buffer(2)]], float device* entryPointParams_p_1 [[buffer(3)]])
{
    thread KernelContext_0 kernelContext_0;
    (&kernelContext_0)->entryPointParams_guide_0 = entryPointParams_guide_1;
    (&kernelContext_0)->entryPointParams_change_0 = entryPointParams_change_1;
    (&kernelContext_0)->entryPointParams_dst_0 = entryPointParams_dst_1;
    (&kernelContext_0)->entryPointParams_p_0 = entryPointParams_p_1;
    thread uint i_1;
    bool _S5 = outside_0(id_1, entryPointParams_p_1, &i_1);
    if(_S5)
    {
        return;
    }
    int _S6 = int((&kernelContext_0)->entryPointParams_p_0[int(2)]);
    int _S7 = int((&kernelContext_0)->entryPointParams_p_0[int(3)]);
    float _S8 = float(id_1.x) * (&kernelContext_0)->entryPointParams_p_0[int(4)] + (&kernelContext_0)->entryPointParams_p_0[int(5)];
    float _S9 = float(id_1.y) * (&kernelContext_0)->entryPointParams_p_0[int(6)] + (&kernelContext_0)->entryPointParams_p_0[int(7)];
    int2 _S10 = int2(floor(float2(_S8, _S9)));
    int _S11 = _S10.x;
    float4 _S12 = cubicWeights_0(_S8 - float(_S11));
    int _S13 = _S10.y;
    float4 _S14 = cubicWeights_0(_S9 - float(_S13));
    int j_0 = int(0);
    float v_0 = 0.0f;
    for(;;)
    {
        if(j_0 < int(4))
        {
        }
        else
        {
            break;
        }
        int _S15 = clamp(_S13 + j_0 - int(1), int(0), _S7 - int(1)) * _S6;
        int n_0 = int(0);
        for(;;)
        {
            if(n_0 < int(4))
            {
            }
            else
            {
                break;
            }
            float v_1 = v_0 + _S14[j_0] * _S12[n_0] * *((&kernelContext_0)->entryPointParams_change_0+uint(_S15 + clamp(_S11 + n_0 - int(1), int(0), _S6 - int(1))));
            n_0 = n_0 + int(1);
            v_0 = v_1;
        }
        j_0 = j_0 + int(1);
    }
    *((&kernelContext_0)->entryPointParams_dst_0+i_1) = *((&kernelContext_0)->entryPointParams_guide_0+i_1) + v_0;
    return;
}

