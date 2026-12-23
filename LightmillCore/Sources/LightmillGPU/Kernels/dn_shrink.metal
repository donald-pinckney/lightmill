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


#line 773
float dnTrust_0(float y_0, float a_0, float b_0, float lo_0, float hi_0)
{
    float x_0 = clamp((y_0 / sqrt(a_0 * y_0 + b_0) - lo_0) / (hi_0 - lo_0), 0.0f, 1.0f);
    return x_0 * x_0 * (3.0f - 2.0f * x_0);
}


#line 840
struct KernelContext_0
{
    packed_float4 device* entryPointParams_fine_0;
    packed_float4 device* entryPointParams_coarse_0;
    packed_float4 device* entryPointParams_acc_0;
    float device* entryPointParams_p_0;
};


#line 840
[[kernel]] void dn_shrink(uint3 id_1 [[thread_position_in_grid]], packed_float4 device* entryPointParams_fine_1 [[buffer(0)]], packed_float4 device* entryPointParams_coarse_1 [[buffer(1)]], packed_float4 device* entryPointParams_acc_1 [[buffer(2)]], float device* entryPointParams_p_1 [[buffer(3)]])
{

#line 840
    thread KernelContext_0 kernelContext_0;

#line 840
    (&kernelContext_0)->entryPointParams_fine_0 = entryPointParams_fine_1;

#line 840
    (&kernelContext_0)->entryPointParams_coarse_0 = entryPointParams_coarse_1;

#line 840
    (&kernelContext_0)->entryPointParams_acc_0 = entryPointParams_acc_1;

#line 840
    (&kernelContext_0)->entryPointParams_p_0 = entryPointParams_p_1;

#line 846
    thread uint i_1;

#line 846
    bool _S4 = outside_0(id_1, entryPointParams_p_1, &i_1);

#line 846
    if(_S4)
    {

#line 846
        return;
    }

#line 846
    float4 _S5 = float4(*((&kernelContext_0)->entryPointParams_coarse_0+i_1)) ;

    float _S6 = max(_S5.x, 0.0f);
    float3 d_0 = (float4(*((&kernelContext_0)->entryPointParams_fine_0+i_1)) ).xyz - _S5.xyz;
    float3 k_0 = float3((&kernelContext_0)->entryPointParams_p_0[int(8)], (&kernelContext_0)->entryPointParams_p_0[int(9)], (&kernelContext_0)->entryPointParams_p_0[int(10)]);
    float _S7 = max(_S6, (&kernelContext_0)->entryPointParams_p_0[int(11)]);
    float more_0 = (&kernelContext_0)->entryPointParams_p_0[int(16)] + (1.0f - (&kernelContext_0)->entryPointParams_p_0[int(16)]) * dnTrust_0(_S7, (&kernelContext_0)->entryPointParams_p_0[int(12)], (&kernelContext_0)->entryPointParams_p_0[int(13)], (&kernelContext_0)->entryPointParams_p_0[int(14)], (&kernelContext_0)->entryPointParams_p_0[int(15)]);
    float colour_0 = more_0 * more_0 / (_S7 * _S7);
    float3 t2_0 = k_0 * k_0 * (float3((&kernelContext_0)->entryPointParams_p_0[int(2)], (&kernelContext_0)->entryPointParams_p_0[int(3)], (&kernelContext_0)->entryPointParams_p_0[int(4)]) * float3(_S6)  + float3((&kernelContext_0)->entryPointParams_p_0[int(5)], (&kernelContext_0)->entryPointParams_p_0[int(6)], (&kernelContext_0)->entryPointParams_p_0[int(7)])) * float3(1.0f, colour_0, colour_0);
    float3 d2_0 = d_0 * d_0;
    float _S8 = d2_0.x;

#line 856
    float _S9 = t2_0.x;

#line 856
    float _S10;

#line 856
    if(_S8 > _S9)
    {

#line 856
        _S10 = d_0.x * (1.0f - _S9 / _S8);

#line 856
    }
    else
    {

#line 856
        _S10 = 0.0f;

#line 856
    }
    float _S11 = d2_0.y;

#line 857
    float _S12 = t2_0.y;

#line 857
    float _S13;

#line 857
    if(_S11 > _S12)
    {

#line 857
        _S13 = d_0.y * (1.0f - _S12 / _S11);

#line 857
    }
    else
    {

#line 857
        _S13 = 0.0f;

#line 857
    }
    float _S14 = d2_0.z;

#line 858
    float _S15 = t2_0.z;

#line 858
    float _S16;

#line 858
    if(_S14 > _S15)
    {

#line 858
        _S16 = d_0.z * (1.0f - _S15 / _S14);

#line 858
    }
    else
    {

#line 858
        _S16 = 0.0f;

#line 858
    }

#line 858
    *((&kernelContext_0)->entryPointParams_acc_0+i_1) = packed_float4((float4(*((&kernelContext_0)->entryPointParams_acc_0+i_1))  + float4(float3(_S10, _S13, _S16), 0.0f))) ;

    return;
}

