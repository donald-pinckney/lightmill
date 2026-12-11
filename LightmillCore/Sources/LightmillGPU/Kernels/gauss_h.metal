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


#line 522
float gaussTap_0(int k_0, float sigma_0)
{

#line 522
    return exp(- float(k_0 * k_0) / (2.0f * sigma_0 * sigma_0));
}

struct KernelContext_0
{
    float device* entryPointParams_src_0;
    float device* entryPointParams_dst_0;
    float device* entryPointParams_p_0;
};


#line 525
[[kernel]] void gauss_h(uint3 id_1 [[thread_position_in_grid]], float device* entryPointParams_src_1 [[buffer(0)]], float device* entryPointParams_dst_1 [[buffer(1)]], float device* entryPointParams_p_1 [[buffer(2)]])
{

#line 525
    thread KernelContext_0 kernelContext_0;

#line 525
    (&kernelContext_0)->entryPointParams_src_0 = entryPointParams_src_1;

#line 525
    (&kernelContext_0)->entryPointParams_dst_0 = entryPointParams_dst_1;

#line 525
    (&kernelContext_0)->entryPointParams_p_0 = entryPointParams_p_1;

#line 530
    thread uint i_1;

#line 530
    bool _S4 = outside_0(id_1, entryPointParams_p_1, &i_1);

#line 530
    if(_S4)
    {

#line 530
        return;
    }

#line 531
    int w_1 = int((&kernelContext_0)->entryPointParams_p_0[int(0)]);

#line 531
    int r_0 = int((&kernelContext_0)->entryPointParams_p_0[int(2)]);
    float _S5 = (&kernelContext_0)->entryPointParams_p_0[int(3)];
    int _S6 = int(id_1.x);
    uint _S7 = id_1.y * uint(w_1);

#line 534
    int k_1 = - r_0;

#line 534
    float acc_0 = 0.0f;

#line 534
    float norm_0 = 0.0f;

    for(;;)
    {

#line 536
        if(k_1 <= r_0)
        {
        }
        else
        {

#line 536
            break;
        }

#line 537
        float t_0 = gaussTap_0(k_1, _S5);
        float acc_1 = acc_0 + t_0 * *((&kernelContext_0)->entryPointParams_src_0+(_S7 + uint(clamp(_S6 + k_1, int(0), w_1 - int(1)))));
        float norm_1 = norm_0 + t_0;

#line 536
        k_1 = k_1 + int(1);

#line 536
        acc_0 = acc_1;

#line 536
        norm_0 = norm_1;

#line 536
    }

#line 541
    *((&kernelContext_0)->entryPointParams_dst_0+i_1) = acc_0 / norm_0;
    return;
}

