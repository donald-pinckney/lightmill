#include <metal_stdlib>
#include <metal_math>
#include <metal_texture>
using namespace metal;

#line 16 "Shaders/Kernels.slang"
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


#line 497
float gaussTap_0(int k_0, float sigma_0)
{

#line 497
    return exp(- float(k_0 * k_0) / (2.0f * sigma_0 * sigma_0));
}


#line 520
struct KernelContext_0
{
    float device* entryPointParams_src_0;
    float device* entryPointParams_dst_0;
    float device* entryPointParams_p_0;
};


#line 520
[[kernel]] void gauss_v(uint3 id_1 [[thread_position_in_grid]], float device* entryPointParams_src_1 [[buffer(0)]], float device* entryPointParams_dst_1 [[buffer(1)]], float device* entryPointParams_p_1 [[buffer(2)]])
{

#line 520
    thread KernelContext_0 kernelContext_0;

#line 520
    (&kernelContext_0)->entryPointParams_src_0 = entryPointParams_src_1;

#line 520
    (&kernelContext_0)->entryPointParams_dst_0 = entryPointParams_dst_1;

#line 520
    (&kernelContext_0)->entryPointParams_p_0 = entryPointParams_p_1;

#line 525
    thread uint i_1;

#line 525
    bool _S4 = outside_0(id_1, entryPointParams_p_1, &i_1);

#line 525
    if(_S4)
    {

#line 525
        return;
    }

#line 526
    int _S5 = int((&kernelContext_0)->entryPointParams_p_0[int(0)]);

#line 526
    int _S6 = int((&kernelContext_0)->entryPointParams_p_0[int(1)]);

#line 526
    int r_0 = int((&kernelContext_0)->entryPointParams_p_0[int(2)]);
    float _S7 = (&kernelContext_0)->entryPointParams_p_0[int(3)];
    int _S8 = int(id_1.y);

#line 528
    int k_1 = - r_0;

#line 528
    float acc_0 = 0.0f;

#line 528
    float norm_0 = 0.0f;

    for(;;)
    {

#line 530
        if(k_1 <= r_0)
        {
        }
        else
        {

#line 530
            break;
        }

#line 531
        float t_0 = gaussTap_0(k_1, _S7);
        float acc_1 = acc_0 + t_0 * *((&kernelContext_0)->entryPointParams_src_0+(uint(clamp(_S8 + k_1, int(0), _S6 - int(1))) * uint(_S5) + id_1.x));
        float norm_1 = norm_0 + t_0;

#line 530
        k_1 = k_1 + int(1);

#line 530
        acc_0 = acc_1;

#line 530
        norm_0 = norm_1;

#line 530
    }

#line 535
    *((&kernelContext_0)->entryPointParams_dst_0+i_1) = acc_0 / norm_0;
    return;
}

