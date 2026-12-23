#include <metal_stdlib>
#include <metal_math>
#include <metal_texture>
using namespace metal;

#line 382 "Shaders/Kernels.slang"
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


#line 396
float lcExpand_0(float device* coarse_0, int cw_0, int ch_0, int x_0, int y_0)
{

#line 396
    int jy_0 = (y_0 - int(1)) >> 1U;

#line 396
    float v_0 = 0.0f;


    for(;;)
    {

#line 399
        int _S4 = int(2) * jy_0;

#line 399
        if(_S4 <= (y_0 + int(2)))
        {
        }
        else
        {

#line 399
            break;
        }

#line 399
        float v_1;
        if(_S4 < (y_0 - int(2)))
        {

#line 400
            v_1 = v_0;

#line 400
            jy_0 = jy_0 + int(1);

#line 400
            v_0 = v_1;

#line 399
            continue;
        }
        float _S5 = 2.0f * LC_TAPS_0[_S4 - y_0 + int(2)];
        int _S6 = clamp(jy_0, int(0), ch_0 - int(1));

#line 402
        int jx_0 = (x_0 - int(1)) >> 1U;

#line 402
        v_1 = v_0;
        for(;;)
        {

#line 403
            int _S7 = int(2) * jx_0;

#line 403
            if(_S7 <= (x_0 + int(2)))
            {
            }
            else
            {

#line 403
                break;
            }

#line 404
            if(_S7 < (x_0 - int(2)))
            {

#line 404
                jx_0 = jx_0 + int(1);

#line 403
                continue;
            }

#line 403
            v_1 = v_1 + _S5 * (2.0f * LC_TAPS_0[_S7 - x_0 + int(2)]) * *(coarse_0+uint(_S6 * cw_0 + clamp(jx_0, int(0), cw_0 - int(1))));

#line 403
            jx_0 = jx_0 + int(1);

#line 403
        }

#line 399
        jy_0 = jy_0 + int(1);

#line 399
        v_0 = v_1;

#line 399
    }

#line 409
    return v_0;
}


#line 443
struct KernelContext_0
{
    float device* entryPointParams_coarse_0;
    float device* entryPointParams_base_0;
    float device* entryPointParams_dst_0;
    float device* entryPointParams_p_0;
};


#line 443
[[kernel]] void pyr_up(uint3 id_1 [[thread_position_in_grid]], float device* entryPointParams_coarse_1 [[buffer(0)]], float device* entryPointParams_base_1 [[buffer(1)]], float device* entryPointParams_dst_1 [[buffer(2)]], float device* entryPointParams_p_1 [[buffer(3)]])
{

#line 443
    thread KernelContext_0 kernelContext_0;

#line 443
    (&kernelContext_0)->entryPointParams_coarse_0 = entryPointParams_coarse_1;

#line 443
    (&kernelContext_0)->entryPointParams_base_0 = entryPointParams_base_1;

#line 443
    (&kernelContext_0)->entryPointParams_dst_0 = entryPointParams_dst_1;

#line 443
    (&kernelContext_0)->entryPointParams_p_0 = entryPointParams_p_1;

#line 449
    thread uint i_1;

#line 449
    bool _S8 = outside_0(id_1, entryPointParams_p_1, &i_1);

#line 449
    if(_S8)
    {

#line 449
        return;
    }

#line 450
    float device* _S9 = (&kernelContext_0)->entryPointParams_dst_0+i_1;

#line 450
    float _S10 = *((&kernelContext_0)->entryPointParams_base_0+i_1);

#line 450
    float _S11 = lcExpand_0((&kernelContext_0)->entryPointParams_coarse_0, int((&kernelContext_0)->entryPointParams_p_0[int(2)]), int((&kernelContext_0)->entryPointParams_p_0[int(3)]), int(id_1.x), int(id_1.y));

#line 450
    *_S9 = _S10 + _S11;
    return;
}

