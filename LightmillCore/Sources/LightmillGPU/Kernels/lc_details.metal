#include <metal_stdlib>
#include <metal_math>
#include <metal_texture>
using namespace metal;

#line 387 "Shaders/Kernels.slang"
constant array<float, int(5)> LC_TAPS_0 = { { 0.0625f, 0.25f, 0.375f, 0.25f, 0.0625f } };

#line 16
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


#line 461
void nearestReferences_0(float t_0, int references_0, int thread* s_0, float2 thread* weights_0)
{
    int _S4 = clamp(int(t_0), int(0), references_0 - int(2));

#line 463
    *s_0 = _S4;
    *weights_0 = float2(max(0.0f, 1.0f - abs(t_0 - float(_S4))), max(0.0f, 1.0f - abs(t_0 - float(_S4 + int(1)))));
    return;
}


#line 526
float lcRemap_0(float x_0, float g_0, float gain_0, float sigma_0)
{
    float d_0 = x_0 - g_0;
    return g_0 + d_0 * (1.0f + (gain_0 - 1.0f) * exp(- d_0 * d_0 / (2.0f * sigma_0 * sigma_0)));
}


#line 401
float expand_0(float device* coarse_0, int cw_0, int ch_0, int plane_0, int x_1, int y_0)
{

#line 401
    int jy_0 = (y_0 - int(1)) >> 1U;

#line 401
    float v_0 = 0.0f;


    for(;;)
    {

#line 404
        int _S5 = int(2) * jy_0;

#line 404
        if(_S5 <= (y_0 + int(2)))
        {
        }
        else
        {

#line 404
            break;
        }

#line 404
        float v_1;
        if(_S5 < (y_0 - int(2)))
        {

#line 405
            v_1 = v_0;

#line 405
            jy_0 = jy_0 + int(1);

#line 405
            v_0 = v_1;

#line 404
            continue;
        }
        float _S6 = 2.0f * LC_TAPS_0[_S5 - y_0 + int(2)];
        int _S7 = plane_0 * ch_0 + clamp(jy_0, int(0), ch_0 - int(1));

#line 407
        int jx_0 = (x_1 - int(1)) >> 1U;

#line 407
        v_1 = v_0;
        for(;;)
        {

#line 408
            int _S8 = int(2) * jx_0;

#line 408
            if(_S8 <= (x_1 + int(2)))
            {
            }
            else
            {

#line 408
                break;
            }

#line 409
            if(_S8 < (x_1 - int(2)))
            {

#line 409
                jx_0 = jx_0 + int(1);

#line 408
                continue;
            }

#line 408
            v_1 = v_1 + _S6 * (2.0f * LC_TAPS_0[_S8 - x_1 + int(2)]) * *(coarse_0+uint(_S7 * cw_0 + clamp(jx_0, int(0), cw_0 - int(1))));

#line 408
            jx_0 = jx_0 + int(1);

#line 408
        }

#line 404
        jy_0 = jy_0 + int(1);

#line 404
        v_0 = v_1;

#line 404
    }

#line 414
    return v_0;
}


#line 557
struct KernelContext_0
{
    float device* entryPointParams_guide_0;
    float device* entryPointParams_coarse_0;
    float device* entryPointParams_details_0;
    float device* entryPointParams_p_0;
};


#line 557
[[kernel]] void lc_details(uint3 id_1 [[thread_position_in_grid]], float device* entryPointParams_guide_1 [[buffer(0)]], float device* entryPointParams_coarse_1 [[buffer(1)]], float device* entryPointParams_details_1 [[buffer(2)]], float device* entryPointParams_p_1 [[buffer(3)]])
{

#line 557
    thread KernelContext_0 kernelContext_0;

#line 557
    (&kernelContext_0)->entryPointParams_guide_0 = entryPointParams_guide_1;

#line 557
    (&kernelContext_0)->entryPointParams_coarse_0 = entryPointParams_coarse_1;

#line 557
    (&kernelContext_0)->entryPointParams_details_0 = entryPointParams_details_1;

#line 557
    (&kernelContext_0)->entryPointParams_p_0 = entryPointParams_p_1;

#line 563
    thread uint i_1;

#line 563
    bool _S9 = outside_0(id_1, entryPointParams_p_1, &i_1);

#line 563
    if(_S9)
    {

#line 563
        return;
    }

#line 564
    thread int s_1;

#line 564
    thread float2 weights_1;
    nearestReferences_0((clamp(*((&kernelContext_0)->entryPointParams_guide_0+i_1), (&kernelContext_0)->entryPointParams_p_0[int(5)], (&kernelContext_0)->entryPointParams_p_0[int(6)]) - (&kernelContext_0)->entryPointParams_p_0[int(5)]) * (&kernelContext_0)->entryPointParams_p_0[int(7)], int((&kernelContext_0)->entryPointParams_p_0[int(4)]), &s_1, &weights_1);

#line 565
    int k_0 = int(0);

#line 565
    float v_2 = 0.0f;

    for(;;)
    {

#line 567
        if(k_0 < int(2))
        {
        }
        else
        {

#line 567
            break;
        }

#line 567
        int _S10 = k_0;
        if((weights_1[_S10]) > 0.0f)
        {

#line 569
            float _S11 = weights_1[_S10];

#line 569
            float _S12 = lcRemap_0(*((&kernelContext_0)->entryPointParams_guide_0+i_1), (&kernelContext_0)->entryPointParams_p_0[int(5)] + float(s_1 + k_0) / (&kernelContext_0)->entryPointParams_p_0[int(7)], (&kernelContext_0)->entryPointParams_p_0[int(8)], (&kernelContext_0)->entryPointParams_p_0[int(9)]);
            float _S13 = expand_0((&kernelContext_0)->entryPointParams_coarse_0, int((&kernelContext_0)->entryPointParams_p_0[int(2)]), int((&kernelContext_0)->entryPointParams_p_0[int(3)]), s_1 + k_0, int(id_1.x), int(id_1.y));

#line 570
            v_2 = v_2 + _S11 * (_S12 - _S13);

#line 568
        }

#line 567
        k_0 = k_0 + int(1);

#line 567
    }

#line 573
    *((&kernelContext_0)->entryPointParams_details_0+i_1) = v_2;
    return;
}

