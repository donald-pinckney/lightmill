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

struct KernelContext_0
{
    packed_float2 device* entryPointParams_pair_0;
    float device* entryPointParams_p_0;
};

[[kernel]] void teq_ab(uint3 id_1 [[thread_position_in_grid]], packed_float2 device* entryPointParams_pair_1 [[buffer(0)]], float device* entryPointParams_p_1 [[buffer(1)]])
{
    thread KernelContext_0 kernelContext_0;
    (&kernelContext_0)->entryPointParams_pair_0 = entryPointParams_pair_1;
    (&kernelContext_0)->entryPointParams_p_0 = entryPointParams_p_1;
    thread uint i_1;
    bool _S4 = outside_0(id_1, entryPointParams_p_1, &i_1);
    if(_S4)
    {
        return;
    }
    float2 _S5 = float2(*((&kernelContext_0)->entryPointParams_pair_0+i_1)) ;
    float _S6 = _S5.x;
    float _S7 = max(_S5.y - _S6 * _S6, 0.0f);
    float a_0 = _S7 / (_S7 + (&kernelContext_0)->entryPointParams_p_0[int(2)]);
    *((&kernelContext_0)->entryPointParams_pair_0+i_1) = packed_float2(float2(a_0, _S6 * (1.0f - a_0))) ;
    return;
}

