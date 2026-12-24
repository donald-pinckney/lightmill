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
    thread Reference_0 _S5;
    (&_S5)->brightness_0 = brightness_1;
    (&_S5)->kept_0 = kept_1;
    (&_S5)->center_0 = center_1;
    (&_S5)->above_0 = above_1;
    (&_S5)->below_0 = below_1;
    return _S5;
}

Reference_0 hsReference_0(float device* p_1, int plane_0)
{
    int at_0 = int(10) + int(5) * plane_0;
    return Reference_x24init_0(p_1[at_0], p_1[at_0 + int(1)], p_1[at_0 + int(2)], p_1[at_0 + int(3)], p_1[at_0 + int(4)]);
}

float hsRemap_0(const Reference_0 thread* r_0, float x_1, float curved_0)
{
    float d_0 = x_1 - r_0->brightness_0;
    float _S6;
    if((abs(d_0)) <= (r_0->kept_0))
    {
        _S6 = r_0->center_0 + d_0;
    }
    else
    {
        if(d_0 > 0.0f)
        {
            _S6 = r_0->above_0;
        }
        else
        {
            _S6 = r_0->below_0;
        }
        _S6 = curved_0 + _S6;
    }
    return _S6;
}

struct KernelContext_0
{
    float device* entryPointParams_src_0;
    float device* entryPointParams_planes_0;
    float device* entryPointParams_curve_0;
    float device* entryPointParams_p_0;
};

[[kernel]] void hs_remap_down(uint3 id_1 [[thread_position_in_grid]], float device* entryPointParams_src_1 [[buffer(0)]], float device* entryPointParams_planes_1 [[buffer(1)]], float device* entryPointParams_curve_1 [[buffer(2)]], float device* entryPointParams_p_1 [[buffer(3)]])
{
    thread KernelContext_0 kernelContext_0;
    (&kernelContext_0)->entryPointParams_src_0 = entryPointParams_src_1;
    (&kernelContext_0)->entryPointParams_planes_0 = entryPointParams_planes_1;
    (&kernelContext_0)->entryPointParams_curve_0 = entryPointParams_curve_1;
    (&kernelContext_0)->entryPointParams_p_0 = entryPointParams_p_1;
    thread uint i_1;
    bool _S7 = outside_0(id_1, entryPointParams_p_1, &i_1);
    if(_S7)
    {
        return;
    }
    int _S8 = int((&kernelContext_0)->entryPointParams_p_0[int(2)]);
    int _S9 = int((&kernelContext_0)->entryPointParams_p_0[int(3)]);
    int _S10 = int(id_1.x) * int(2);
    int _S11 = int(id_1.y) * int(2);
    thread array<float, int(25)> near_0;
    thread array<float, int(25)> curved_1;
    int k_0 = int(0);
    for(;;)
    {
        if(k_0 < int(25))
        {
        }
        else
        {
            break;
        }
        float device* _S12 = (&kernelContext_0)->entryPointParams_src_0+uint(clamp(_S11 + k_0 / int(5) - int(2), int(0), _S9 - int(1)) * _S8 + clamp(_S10 + k_0 % int(5) - int(2), int(0), _S8 - int(1)));
        near_0[k_0] = *_S12;
        int _S13 = k_0;
        float _S14 = hsCurve_0((&kernelContext_0)->entryPointParams_curve_0, *_S12, (&kernelContext_0)->entryPointParams_p_0[int(8)], (&kernelContext_0)->entryPointParams_p_0[int(9)]);
        curved_1[_S13] = _S14;
        k_0 = k_0 + int(1);
    }
    int plane_1 = int(0);
    for(;;)
    {
        if(plane_1 <= int((&kernelContext_0)->entryPointParams_p_0[int(4)]))
        {
        }
        else
        {
            break;
        }
        Reference_0 _S15 = hsReference_0((&kernelContext_0)->entryPointParams_p_0, plane_1);
        int ty_0 = int(0);
        float v_0 = 0.0f;
        for(;;)
        {
            if(ty_0 < int(5))
            {
            }
            else
            {
                break;
            }
            int tx_0 = int(0);
            float row_0 = 0.0f;
            for(;;)
            {
                if(tx_0 < int(5))
                {
                }
                else
                {
                    break;
                }
                int _S16 = ty_0 * int(5) + tx_0;
                thread Reference_0 _S17 = _S15;
                float _S18 = hsRemap_0(&_S17, near_0[_S16], curved_1[_S16]);
                float row_1 = row_0 + LC_TAPS_0[tx_0] * _S18;
                tx_0 = tx_0 + int(1);
                row_0 = row_1;
            }
            float v_1 = v_0 + LC_TAPS_0[ty_0] * row_0;
            ty_0 = ty_0 + int(1);
            v_0 = v_1;
        }
        *((&kernelContext_0)->entryPointParams_planes_0+(uint(plane_1) * uint((&kernelContext_0)->entryPointParams_p_0[int(0)]) * uint((&kernelContext_0)->entryPointParams_p_0[int(1)]) + i_1)) = v_0;
        plane_1 = plane_1 + int(1);
    }
    return;
}

