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


#line 430
struct KernelContext_0
{
    float device* entryPointParams_src_0;
    float device* entryPointParams_dst_0;
    float device* entryPointParams_p_0;
};


#line 430
[[kernel]] void pyr_down(uint3 id_1 [[thread_position_in_grid]], float device* entryPointParams_src_1 [[buffer(0)]], float device* entryPointParams_dst_1 [[buffer(1)]], float device* entryPointParams_p_1 [[buffer(2)]])
{

#line 430
    thread KernelContext_0 kernelContext_0;

#line 430
    (&kernelContext_0)->entryPointParams_src_0 = entryPointParams_src_1;

#line 430
    (&kernelContext_0)->entryPointParams_dst_0 = entryPointParams_dst_1;

#line 430
    (&kernelContext_0)->entryPointParams_p_0 = entryPointParams_p_1;

#line 435
    thread uint i_1;

#line 435
    bool _S4 = outside_0(id_1, entryPointParams_p_1, &i_1);

#line 435
    if(_S4)
    {

#line 435
        return;
    }

#line 436
    int _S5 = int((&kernelContext_0)->entryPointParams_p_0[int(2)]);

#line 436
    int _S6 = int((&kernelContext_0)->entryPointParams_p_0[int(3)]);

#line 436
    int h_1 = int((&kernelContext_0)->entryPointParams_p_0[int(1)]) / int((&kernelContext_0)->entryPointParams_p_0[int(4)]);

#line 436
    int _S7 = int(id_1.y);

#line 436
    int plane_0 = _S7 / h_1;
    int _S8 = int(id_1.x) * int(2);

#line 437
    int _S9 = (_S7 - plane_0 * h_1) * int(2);

#line 437
    int ty_0 = int(-2);

#line 437
    float v_0 = 0.0f;

    for(;;)
    {

#line 439
        if(ty_0 <= int(2))
        {
        }
        else
        {

#line 439
            break;
        }

#line 440
        int _S10 = plane_0 * _S6 + clamp(_S9 + ty_0, int(0), _S6 - int(1));

#line 440
        int tx_0 = int(-2);

#line 440
        float row_0 = 0.0f;

        for(;;)
        {

#line 442
            if(tx_0 <= int(2))
            {
            }
            else
            {

#line 442
                break;
            }

#line 442
            float row_1 = row_0 + LC_TAPS_0[tx_0 + int(2)] * *((&kernelContext_0)->entryPointParams_src_0+uint(_S10 * _S5 + clamp(_S8 + tx_0, int(0), _S5 - int(1))));

#line 442
            tx_0 = tx_0 + int(1);

#line 442
            row_0 = row_1;

#line 442
        }
        float v_1 = v_0 + LC_TAPS_0[ty_0 + int(2)] * row_0;

#line 439
        ty_0 = ty_0 + int(1);

#line 439
        v_0 = v_1;

#line 439
    }

#line 445
    *((&kernelContext_0)->entryPointParams_dst_0+i_1) = v_0;
    return;
}

