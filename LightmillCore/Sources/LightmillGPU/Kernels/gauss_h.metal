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


#line 698
float gaussTap_0(int k_0, float sigma_0)
{

#line 698
    return exp(- float(k_0 * k_0) / (2.0f * sigma_0 * sigma_0));
}

struct KernelContext_0
{
    float device* entryPointParams_src_0;
    float device* entryPointParams_dst_0;
    float device* entryPointParams_p_0;
};


#line 701
[[kernel]] void gauss_h(uint3 id_1 [[thread_position_in_grid]], float device* entryPointParams_src_1 [[buffer(0)]], float device* entryPointParams_dst_1 [[buffer(1)]], float device* entryPointParams_p_1 [[buffer(2)]])
{

#line 701
    thread KernelContext_0 kernelContext_0;

#line 701
    (&kernelContext_0)->entryPointParams_src_0 = entryPointParams_src_1;

#line 701
    (&kernelContext_0)->entryPointParams_dst_0 = entryPointParams_dst_1;

#line 701
    (&kernelContext_0)->entryPointParams_p_0 = entryPointParams_p_1;

#line 706
    thread uint i_1;

#line 706
    bool _S4 = outside_0(id_1, entryPointParams_p_1, &i_1);

#line 706
    if(_S4)
    {

#line 706
        return;
    }

#line 707
    int w_1 = int((&kernelContext_0)->entryPointParams_p_0[int(0)]);

#line 707
    int r_0 = int((&kernelContext_0)->entryPointParams_p_0[int(2)]);
    float _S5 = (&kernelContext_0)->entryPointParams_p_0[int(3)];
    int _S6 = int(id_1.x);
    uint _S7 = id_1.y * uint(w_1);

#line 710
    int k_1 = - r_0;

#line 710
    float acc_0 = 0.0f;

#line 710
    float norm_0 = 0.0f;

    for(;;)
    {

#line 712
        if(k_1 <= r_0)
        {
        }
        else
        {

#line 712
            break;
        }

#line 713
        float t_0 = gaussTap_0(k_1, _S5);
        float acc_1 = acc_0 + t_0 * *((&kernelContext_0)->entryPointParams_src_0+(_S7 + uint(clamp(_S6 + k_1, int(0), w_1 - int(1)))));
        float norm_1 = norm_0 + t_0;

#line 712
        k_1 = k_1 + int(1);

#line 712
        acc_0 = acc_1;

#line 712
        norm_0 = norm_1;

#line 712
    }

#line 717
    *((&kernelContext_0)->entryPointParams_dst_0+i_1) = acc_0 / norm_0;
    return;
}

