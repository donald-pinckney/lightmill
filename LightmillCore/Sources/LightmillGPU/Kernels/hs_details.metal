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

float hsCurve_0(float device* curve_0, float x_0, float end_0, float perEV_0)
{
    float inside_0 = clamp(x_0, - end_0, end_0);
    float t_0 = (inside_0 + end_0) * perEV_0;
    uint _S4 = min(uint(t_0), uint(2.0f * end_0 * perEV_0) - 1U);
    return mix(*(curve_0+_S4), *(curve_0+(_S4 + 1U)), t_0 - float(_S4)) + (x_0 - inside_0);
}

void nearestReferences_0(float t_1, int references_0, int thread* s_0, float2 thread* weights_0)
{
    int _S5 = clamp(int(t_1), int(0), references_0 - int(2));
    *s_0 = _S5;
    *weights_0 = float2(max(0.0f, 1.0f - abs(t_1 - float(_S5))), max(0.0f, 1.0f - abs(t_1 - float(_S5 + int(1)))));
    return;
}

struct Reference_0
{
    float brightness_0;
    float kept_0;
    float center_0;
    float above_0;
    float below_0;
};

Reference_0 Reference_x24init_0(float brightness_1, float kept_1, float center_1, float above_1, float below_1)
{
    thread Reference_0 _S6;
    (&_S6)->brightness_0 = brightness_1;
    (&_S6)->kept_0 = kept_1;
    (&_S6)->center_0 = center_1;
    (&_S6)->above_0 = above_1;
    (&_S6)->below_0 = below_1;
    return _S6;
}

Reference_0 hsReference_0(float device* p_1, int plane_0)
{
    int at_0 = int(10) + int(5) * plane_0;
    return Reference_x24init_0(p_1[at_0], p_1[at_0 + int(1)], p_1[at_0 + int(2)], p_1[at_0 + int(3)], p_1[at_0 + int(4)]);
}

float hsRemap_0(const Reference_0 thread* r_0, float x_1, float curved_0)
{
    float d_0 = x_1 - r_0->brightness_0;
    float _S7;
    if((abs(d_0)) <= (r_0->kept_0))
    {
        _S7 = r_0->center_0 + d_0;
    }
    else
    {
        if(d_0 > 0.0f)
        {
            _S7 = r_0->above_0;
        }
        else
        {
            _S7 = r_0->below_0;
        }
        _S7 = curved_0 + _S7;
    }
    return _S7;
}

float expand_0(float device* coarse_0, int cw_0, int ch_0, int plane_1, int x_2, int y_0)
{
    int jy_0 = (y_0 - int(1)) >> 1U;
    float v_0 = 0.0f;
    for(;;)
    {
        int _S8 = int(2) * jy_0;
        if(_S8 <= (y_0 + int(2)))
        {
        }
        else
        {
            break;
        }
        float v_1;
        if(_S8 < (y_0 - int(2)))
        {
            v_1 = v_0;
            jy_0 = jy_0 + int(1);
            v_0 = v_1;
            continue;
        }
        float _S9 = 2.0f * LC_TAPS_0[_S8 - y_0 + int(2)];
        int _S10 = plane_1 * ch_0 + clamp(jy_0, int(0), ch_0 - int(1));
        int jx_0 = (x_2 - int(1)) >> 1U;
        v_1 = v_0;
        for(;;)
        {
            int _S11 = int(2) * jx_0;
            if(_S11 <= (x_2 + int(2)))
            {
            }
            else
            {
                break;
            }
            if(_S11 < (x_2 - int(2)))
            {
                jx_0 = jx_0 + int(1);
                continue;
            }
            v_1 = v_1 + _S9 * (2.0f * LC_TAPS_0[_S11 - x_2 + int(2)]) * *(coarse_0+uint(_S10 * cw_0 + clamp(jx_0, int(0), cw_0 - int(1))));
            jx_0 = jx_0 + int(1);
        }
        jy_0 = jy_0 + int(1);
        v_0 = v_1;
    }
    return v_0;
}

struct KernelContext_0
{
    float device* entryPointParams_guide_0;
    float device* entryPointParams_coarse_0;
    float device* entryPointParams_details_0;
    float device* entryPointParams_curve_0;
    float device* entryPointParams_p_0;
};

[[kernel]] void hs_details(uint3 id_1 [[thread_position_in_grid]], float device* entryPointParams_guide_1 [[buffer(0)]], float device* entryPointParams_coarse_1 [[buffer(1)]], float device* entryPointParams_details_1 [[buffer(2)]], float device* entryPointParams_curve_1 [[buffer(3)]], float device* entryPointParams_p_1 [[buffer(4)]])
{
    thread KernelContext_0 kernelContext_0;
    (&kernelContext_0)->entryPointParams_guide_0 = entryPointParams_guide_1;
    (&kernelContext_0)->entryPointParams_coarse_0 = entryPointParams_coarse_1;
    (&kernelContext_0)->entryPointParams_details_0 = entryPointParams_details_1;
    (&kernelContext_0)->entryPointParams_curve_0 = entryPointParams_curve_1;
    (&kernelContext_0)->entryPointParams_p_0 = entryPointParams_p_1;
    thread uint i_1;
    bool _S12 = outside_0(id_1, entryPointParams_p_1, &i_1);
    if(_S12)
    {
        return;
    }
    float device* _S13 = (&kernelContext_0)->entryPointParams_guide_0+i_1;
    float x_3 = *_S13;
    float _S14 = hsCurve_0((&kernelContext_0)->entryPointParams_curve_0, *_S13, (&kernelContext_0)->entryPointParams_p_0[int(8)], (&kernelContext_0)->entryPointParams_p_0[int(9)]);
    thread int s_1;
    thread float2 weights_1;
    nearestReferences_0((clamp(x_3, (&kernelContext_0)->entryPointParams_p_0[int(5)], (&kernelContext_0)->entryPointParams_p_0[int(6)]) - (&kernelContext_0)->entryPointParams_p_0[int(5)]) * (&kernelContext_0)->entryPointParams_p_0[int(7)], int((&kernelContext_0)->entryPointParams_p_0[int(4)]), &s_1, &weights_1);
    int k_0 = int(0);
    float v_2 = 0.0f;
    for(;;)
    {
        if(k_0 < int(2))
        {
        }
        else
        {
            break;
        }
        int _S15 = k_0;
        if((weights_1[_S15]) > 0.0f)
        {
            float _S16 = weights_1[_S15];
            thread Reference_0 _S17 = hsReference_0((&kernelContext_0)->entryPointParams_p_0, int(1) + s_1 + k_0);
            float _S18 = hsRemap_0(&_S17, x_3, _S14);
            float _S19 = expand_0((&kernelContext_0)->entryPointParams_coarse_0, int((&kernelContext_0)->entryPointParams_p_0[int(2)]), int((&kernelContext_0)->entryPointParams_p_0[int(3)]), int(1) + s_1 + k_0, int(id_1.x), int(id_1.y));
            v_2 = v_2 + _S16 * (_S18 - _S19);
        }
        k_0 = k_0 + int(1);
    }
    *((&kernelContext_0)->entryPointParams_details_0+i_1) = v_2;
    return;
}

