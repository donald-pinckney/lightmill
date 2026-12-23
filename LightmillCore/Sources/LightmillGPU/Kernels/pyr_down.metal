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


#line 424
struct KernelContext_0
{
    float device* entryPointParams_src_0;
    float device* entryPointParams_dst_0;
    float device* entryPointParams_p_0;
};


#line 424
[[kernel]] void pyr_down(uint3 id_1 [[thread_position_in_grid]], float device* entryPointParams_src_1 [[buffer(0)]], float device* entryPointParams_dst_1 [[buffer(1)]], float device* entryPointParams_p_1 [[buffer(2)]])
{

#line 424
    thread KernelContext_0 kernelContext_0;

#line 424
    (&kernelContext_0)->entryPointParams_src_0 = entryPointParams_src_1;

#line 424
    (&kernelContext_0)->entryPointParams_dst_0 = entryPointParams_dst_1;

#line 424
    (&kernelContext_0)->entryPointParams_p_0 = entryPointParams_p_1;

#line 429
    thread uint i_1;

#line 429
    bool _S4 = outside_0(id_1, entryPointParams_p_1, &i_1);

#line 429
    if(_S4)
    {

#line 429
        return;
    }

#line 430
    int _S5 = int((&kernelContext_0)->entryPointParams_p_0[int(2)]);

#line 430
    int _S6 = int((&kernelContext_0)->entryPointParams_p_0[int(3)]);
    int _S7 = int(id_1.x) * int(2);

#line 431
    int _S8 = int(id_1.y) * int(2);

#line 431
    int ty_0 = int(-2);

#line 431
    float v_0 = 0.0f;

    for(;;)
    {

#line 433
        if(ty_0 <= int(2))
        {
        }
        else
        {

#line 433
            break;
        }

#line 434
        int _S9 = clamp(_S8 + ty_0, int(0), _S6 - int(1));

#line 434
        int tx_0 = int(-2);

#line 434
        float row_0 = 0.0f;

        for(;;)
        {

#line 436
            if(tx_0 <= int(2))
            {
            }
            else
            {

#line 436
                break;
            }

#line 436
            float row_1 = row_0 + LC_TAPS_0[tx_0 + int(2)] * *((&kernelContext_0)->entryPointParams_src_0+uint(_S9 * _S5 + clamp(_S7 + tx_0, int(0), _S5 - int(1))));

#line 436
            tx_0 = tx_0 + int(1);

#line 436
            row_0 = row_1;

#line 436
        }
        float v_1 = v_0 + LC_TAPS_0[ty_0 + int(2)] * row_0;

#line 433
        ty_0 = ty_0 + int(1);

#line 433
        v_0 = v_1;

#line 433
    }

#line 439
    *((&kernelContext_0)->entryPointParams_dst_0+i_1) = v_0;
    return;
}

