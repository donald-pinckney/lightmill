#include <metal_stdlib>
#include <metal_math>
#include <metal_texture>
using namespace metal;
constant array<float, int(5)> LC_TAPS_0 = { { 0.0625f, 0.25f, 0.375f, 0.25f, 0.0625f } };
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

float expand_0(float device* coarse_0, int cw_0, int ch_0, int plane_0, int x_0, int y_0)
{
    int jy_0 = (y_0 - int(1)) >> 1U;
    float v_0 = 0.0f;
    for(;;)
    {
        int _S4 = int(2) * jy_0;
        if(_S4 <= (y_0 + int(2)))
        {
        }
        else
        {
            break;
        }
        float v_1;
        if(_S4 < (y_0 - int(2)))
        {
            v_1 = v_0;
            jy_0 = jy_0 + int(1);
            v_0 = v_1;
            continue;
        }
        float _S5 = 2.0f * LC_TAPS_0[_S4 - y_0 + int(2)];
        int _S6 = plane_0 * ch_0 + clamp(jy_0, int(0), ch_0 - int(1));
        int jx_0 = (x_0 - int(1)) >> 1U;
        v_1 = v_0;
        for(;;)
        {
            int _S7 = int(2) * jx_0;
            if(_S7 <= (x_0 + int(2)))
            {
            }
            else
            {
                break;
            }
            if(_S7 < (x_0 - int(2)))
            {
                jx_0 = jx_0 + int(1);
                continue;
            }
            v_1 = v_1 + _S5 * (2.0f * LC_TAPS_0[_S7 - x_0 + int(2)]) * *(coarse_0+uint(_S6 * cw_0 + clamp(jx_0, int(0), cw_0 - int(1))));
            jx_0 = jx_0 + int(1);
        }
        jy_0 = jy_0 + int(1);
        v_0 = v_1;
    }
    return v_0;
}

struct KernelContext_0
{
    float device* entryPointParams_coarse_0;
    float device* entryPointParams_base_0;
    float device* entryPointParams_dst_0;
    float device* entryPointParams_p_0;
};

[[kernel]] void pyr_up(uint3 id_1 [[thread_position_in_grid]], float device* entryPointParams_coarse_1 [[buffer(0)]], float device* entryPointParams_base_1 [[buffer(1)]], float device* entryPointParams_dst_1 [[buffer(2)]], float device* entryPointParams_p_1 [[buffer(3)]])
{
    thread KernelContext_0 kernelContext_0;
    (&kernelContext_0)->entryPointParams_coarse_0 = entryPointParams_coarse_1;
    (&kernelContext_0)->entryPointParams_base_0 = entryPointParams_base_1;
    (&kernelContext_0)->entryPointParams_dst_0 = entryPointParams_dst_1;
    (&kernelContext_0)->entryPointParams_p_0 = entryPointParams_p_1;
    thread uint i_1;
    bool _S8 = outside_0(id_1, entryPointParams_p_1, &i_1);
    if(_S8)
    {
        return;
    }
    float device* _S9 = (&kernelContext_0)->entryPointParams_dst_0+i_1;
    float _S10 = *((&kernelContext_0)->entryPointParams_base_0+i_1);
    float _S11 = expand_0((&kernelContext_0)->entryPointParams_coarse_0, int((&kernelContext_0)->entryPointParams_p_0[int(2)]), int((&kernelContext_0)->entryPointParams_p_0[int(3)]), int(0), int(id_1.x), int(id_1.y));
    *_S9 = _S10 + _S11;
    return;
}

