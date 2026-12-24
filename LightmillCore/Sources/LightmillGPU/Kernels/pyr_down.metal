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

struct KernelContext_0
{
    float device* entryPointParams_src_0;
    float device* entryPointParams_dst_0;
    float device* entryPointParams_p_0;
};

[[kernel]] void pyr_down(uint3 id_1 [[thread_position_in_grid]], float device* entryPointParams_src_1 [[buffer(0)]], float device* entryPointParams_dst_1 [[buffer(1)]], float device* entryPointParams_p_1 [[buffer(2)]])
{
    thread KernelContext_0 kernelContext_0;
    (&kernelContext_0)->entryPointParams_src_0 = entryPointParams_src_1;
    (&kernelContext_0)->entryPointParams_dst_0 = entryPointParams_dst_1;
    (&kernelContext_0)->entryPointParams_p_0 = entryPointParams_p_1;
    thread uint i_1;
    bool _S4 = outside_0(id_1, entryPointParams_p_1, &i_1);
    if(_S4)
    {
        return;
    }
    int _S5 = int((&kernelContext_0)->entryPointParams_p_0[int(2)]);
    int _S6 = int((&kernelContext_0)->entryPointParams_p_0[int(3)]);
    int h_1 = int((&kernelContext_0)->entryPointParams_p_0[int(1)]) / int((&kernelContext_0)->entryPointParams_p_0[int(4)]);
    int _S7 = int(id_1.y);
    int plane_0 = _S7 / h_1;
    int _S8 = int(id_1.x) * int(2);
    int _S9 = (_S7 - plane_0 * h_1) * int(2);
    int ty_0 = int(-2);
    float v_0 = 0.0f;
    for(;;)
    {
        if(ty_0 <= int(2))
        {
        }
        else
        {
            break;
        }
        int _S10 = plane_0 * _S6 + clamp(_S9 + ty_0, int(0), _S6 - int(1));
        int tx_0 = int(-2);
        float row_0 = 0.0f;
        for(;;)
        {
            if(tx_0 <= int(2))
            {
            }
            else
            {
                break;
            }
            float row_1 = row_0 + LC_TAPS_0[tx_0 + int(2)] * *((&kernelContext_0)->entryPointParams_src_0+uint(_S10 * _S5 + clamp(_S8 + tx_0, int(0), _S5 - int(1))));
            tx_0 = tx_0 + int(1);
            row_0 = row_1;
        }
        float v_1 = v_0 + LC_TAPS_0[ty_0 + int(2)] * row_0;
        ty_0 = ty_0 + int(1);
        v_0 = v_1;
    }
    *((&kernelContext_0)->entryPointParams_dst_0+i_1) = v_0;
    return;
}

