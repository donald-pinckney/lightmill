#include <metal_stdlib>
#include <metal_math>
#include <metal_texture>
using namespace metal;

#line 393 "Shaders/Kernels.slang"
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


#line 532
float lcRemap_0(float x_0, float g_0, float gain_0, float sigma_0)
{
    float d_0 = x_0 - g_0;
    return g_0 + d_0 * (1.0f + (gain_0 - 1.0f) * exp(- d_0 * d_0 / (2.0f * sigma_0 * sigma_0)));
}



struct KernelContext_0
{
    float device* entryPointParams_src_0;
    float device* entryPointParams_planes_0;
    float device* entryPointParams_p_0;
};


#line 540
[[kernel]] void lc_remap_down(uint3 id_1 [[thread_position_in_grid]], float device* entryPointParams_src_1 [[buffer(0)]], float device* entryPointParams_planes_1 [[buffer(1)]], float device* entryPointParams_p_1 [[buffer(2)]])
{

#line 540
    thread KernelContext_0 kernelContext_0;

#line 540
    (&kernelContext_0)->entryPointParams_src_0 = entryPointParams_src_1;

#line 540
    (&kernelContext_0)->entryPointParams_planes_0 = entryPointParams_planes_1;

#line 540
    (&kernelContext_0)->entryPointParams_p_0 = entryPointParams_p_1;

#line 545
    thread uint i_1;

#line 545
    bool _S4 = outside_0(id_1, entryPointParams_p_1, &i_1);

#line 545
    if(_S4)
    {

#line 545
        return;
    }

#line 546
    int _S5 = int((&kernelContext_0)->entryPointParams_p_0[int(2)]);

#line 546
    int _S6 = int((&kernelContext_0)->entryPointParams_p_0[int(3)]);
    int _S7 = int(id_1.x) * int(2);

#line 547
    int _S8 = int(id_1.y) * int(2);
    thread array<float, int(25)> near_0;

#line 548
    int k_0 = int(0);
    for(;;)
    {

#line 549
        if(k_0 < int(25))
        {
        }
        else
        {

#line 549
            break;
        }

#line 549
        near_0[k_0] = *((&kernelContext_0)->entryPointParams_src_0+uint(clamp(_S8 + k_0 / int(5) - int(2), int(0), _S6 - int(1)) * _S5 + clamp(_S7 + k_0 % int(5) - int(2), int(0), _S5 - int(1))));

#line 549
        k_0 = k_0 + int(1);

#line 549
    }

#line 549
    int s_0 = int(0);
    for(;;)
    {

#line 550
        if(s_0 < int((&kernelContext_0)->entryPointParams_p_0[int(4)]))
        {
        }
        else
        {

#line 550
            break;
        }

#line 551
        float _S9 = (&kernelContext_0)->entryPointParams_p_0[int(5)] + float(s_0) / (&kernelContext_0)->entryPointParams_p_0[int(7)];

#line 551
        int ty_0 = int(0);

#line 551
        float v_0 = 0.0f;
        for(;;)
        {

#line 552
            if(ty_0 < int(5))
            {
            }
            else
            {

#line 552
                break;
            }

#line 552
            int tx_0 = int(0);

#line 552
            float row_0 = 0.0f;

            for(;;)
            {

#line 554
                if(tx_0 < int(5))
                {
                }
                else
                {

#line 554
                    break;
                }

#line 554
                float row_1 = row_0 + LC_TAPS_0[tx_0] * lcRemap_0(near_0[ty_0 * int(5) + tx_0], _S9, (&kernelContext_0)->entryPointParams_p_0[int(8)], (&kernelContext_0)->entryPointParams_p_0[int(9)]);

#line 554
                tx_0 = tx_0 + int(1);

#line 554
                row_0 = row_1;

#line 554
            }
            float v_1 = v_0 + LC_TAPS_0[ty_0] * row_0;

#line 552
            ty_0 = ty_0 + int(1);

#line 552
            v_0 = v_1;

#line 552
        }

#line 557
        *((&kernelContext_0)->entryPointParams_planes_0+(uint(s_0) * uint((&kernelContext_0)->entryPointParams_p_0[int(0)]) * uint((&kernelContext_0)->entryPointParams_p_0[int(1)]) + i_1)) = v_0;

#line 550
        s_0 = s_0 + int(1);

#line 550
    }

#line 559
    return;
}

