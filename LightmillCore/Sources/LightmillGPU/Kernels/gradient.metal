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

void lookUp_0(packed_float4 device* grid_0, int2 at_0, int spacing_0, int columns_0, bool split_0, float4 thread* green_0, float4 thread* others_0)
{
    int2 cell_0 = at_0 / int2(spacing_0) ;
    int _S5 = cell_0.x;
    float _S6 = float(spacing_0);
    float4 _S7 = cubicWeights_0(float(at_0.x - _S5 * spacing_0) / _S6);
    int _S8 = cell_0.y;
    float4 _S9 = cubicWeights_0(float(at_0.y - _S8 * spacing_0) / _S6);
    float4 _S10 = float4(0.0f) ;
    *green_0 = _S10;
    *others_0 = _S10;
    int b_0 = int(0);
    for(;;)
    {
        if(b_0 < int(4))
        {
        }
        else
        {
            break;
        }
        int a_0 = int(0);
        for(;;)
        {
            if(a_0 < int(4))
            {
            }
            else
            {
                break;
            }
            int node_0 = int(2) * ((_S8 + b_0) * columns_0 + _S5 + a_0);
            float4 _S11 = float4((_S7[a_0] * _S9[b_0])) ;
            *green_0 = *green_0 + _S11 * float4(*(grid_0+node_0)) ;
            if(split_0)
            {
                *others_0 = *others_0 + _S11 * float4(*(grid_0+(node_0 + int(1)))) ;
            }
            a_0 = a_0 + int(1);
        }
        b_0 = b_0 + int(1);
    }
    return;
}

struct KernelContext_0
{
    float device* entryPointParams_mask_0;
    packed_float4 device* entryPointParams_grid_0;
    float device* entryPointParams_p_0;
};

[[kernel]] void gradient(uint3 id_1 [[thread_position_in_grid]], float device* entryPointParams_mask_1 [[buffer(0)]], packed_float4 device* entryPointParams_grid_1 [[buffer(1)]], float device* entryPointParams_p_1 [[buffer(2)]])
{
    thread KernelContext_0 kernelContext_0;
    (&kernelContext_0)->entryPointParams_mask_0 = entryPointParams_mask_1;
    (&kernelContext_0)->entryPointParams_grid_0 = entryPointParams_grid_1;
    (&kernelContext_0)->entryPointParams_p_0 = entryPointParams_p_1;
    thread uint i_1;
    bool _S12 = outside_0(id_1, entryPointParams_p_1, &i_1);
    if(_S12)
    {
        return;
    }
    uint _S13 = id_1.x;
    uint _S14 = id_1.y;
    float2 at_1 = float2(float(_S13), float(_S14));
    float2 at_2;
    if((&kernelContext_0)->entryPointParams_p_0[int(12)] != 0.0f)
    {
        thread float4 from_0;
        thread float4 unused_0;
        lookUp_0((&kernelContext_0)->entryPointParams_grid_0, int2(int(_S13), int(_S14)), int((&kernelContext_0)->entryPointParams_p_0[int(12)]), int((&kernelContext_0)->entryPointParams_p_0[int(13)]), false, &from_0, &unused_0);
        at_2 = at_1 + from_0.xy;
    }
    else
    {
        at_2 = at_1;
    }
    float2 place_0 = float2((&kernelContext_0)->entryPointParams_p_0[int(2)], (&kernelContext_0)->entryPointParams_p_0[int(3)]) + float2((&kernelContext_0)->entryPointParams_p_0[int(4)], (&kernelContext_0)->entryPointParams_p_0[int(5)]) * float2(at_2.x)  + float2((&kernelContext_0)->entryPointParams_p_0[int(6)], (&kernelContext_0)->entryPointParams_p_0[int(7)]) * float2(at_2.y) ;
    float distance_0;
    if((&kernelContext_0)->entryPointParams_p_0[int(9)] != 0.0f)
    {
        float _S15 = place_0.x;
        float _S16 = place_0.y;
        distance_0 = sqrt(_S15 * _S15 + _S16 * _S16);
    }
    else
    {
        distance_0 = place_0.x;
    }
    float t_1 = clamp((1.0f - distance_0) / (&kernelContext_0)->entryPointParams_p_0[int(8)], 0.0f, 1.0f);
    float value_0 = t_1 * t_1 * (3.0f - 2.0f * t_1);
    float value_1;
    if((&kernelContext_0)->entryPointParams_p_0[int(10)] != 0.0f)
    {
        value_1 = 1.0f - value_0;
    }
    else
    {
        value_1 = value_0;
    }
    *((&kernelContext_0)->entryPointParams_mask_0+i_1) = value_1 * (&kernelContext_0)->entryPointParams_p_0[int(11)];
    return;
}

