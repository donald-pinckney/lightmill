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

float gaussTap_0(int k_0, float sigma_0)
{
    return exp(- float(k_0 * k_0) / (2.0f * sigma_0 * sigma_0));
}

struct KernelContext_0
{
    float device* entryPointParams_src_0;
    float device* entryPointParams_dst_0;
    float device* entryPointParams_p_0;
};

[[kernel]] void gauss_v(uint3 id_1 [[thread_position_in_grid]], float device* entryPointParams_src_1 [[buffer(0)]], float device* entryPointParams_dst_1 [[buffer(1)]], float device* entryPointParams_p_1 [[buffer(2)]])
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
    int _S5 = int((&kernelContext_0)->entryPointParams_p_0[int(0)]);
    int _S6 = int((&kernelContext_0)->entryPointParams_p_0[int(1)]);
    int r_0 = int((&kernelContext_0)->entryPointParams_p_0[int(2)]);
    float _S7 = (&kernelContext_0)->entryPointParams_p_0[int(3)];
    int _S8 = int(id_1.y);
    int k_1 = - r_0;
    float acc_0 = 0.0f;
    float norm_0 = 0.0f;
    for(;;)
    {
        if(k_1 <= r_0)
        {
        }
        else
        {
            break;
        }
        float t_0 = gaussTap_0(k_1, _S7);
        float acc_1 = acc_0 + t_0 * *((&kernelContext_0)->entryPointParams_src_0+(uint(clamp(_S8 + k_1, int(0), _S6 - int(1))) * uint(_S5) + id_1.x));
        float norm_1 = norm_0 + t_0;
        k_1 = k_1 + int(1);
        acc_0 = acc_1;
        norm_0 = norm_1;
    }
    *((&kernelContext_0)->entryPointParams_dst_0+i_1) = acc_0 / norm_0;
    return;
}

