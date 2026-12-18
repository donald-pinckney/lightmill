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


#line 636
struct KernelContext_0
{
    packed_float4 device* entryPointParams_fine_0;
    packed_float4 device* entryPointParams_coarse_0;
    packed_float4 device* entryPointParams_acc_0;
    float device* entryPointParams_p_0;
};


#line 636
[[kernel]] void dn_shrink(uint3 id_1 [[thread_position_in_grid]], packed_float4 device* entryPointParams_fine_1 [[buffer(0)]], packed_float4 device* entryPointParams_coarse_1 [[buffer(1)]], packed_float4 device* entryPointParams_acc_1 [[buffer(2)]], float device* entryPointParams_p_1 [[buffer(3)]])
{

#line 636
    thread KernelContext_0 kernelContext_0;

#line 636
    (&kernelContext_0)->entryPointParams_fine_0 = entryPointParams_fine_1;

#line 636
    (&kernelContext_0)->entryPointParams_coarse_0 = entryPointParams_coarse_1;

#line 636
    (&kernelContext_0)->entryPointParams_acc_0 = entryPointParams_acc_1;

#line 636
    (&kernelContext_0)->entryPointParams_p_0 = entryPointParams_p_1;

#line 642
    thread uint i_1;

#line 642
    bool _S4 = outside_0(id_1, entryPointParams_p_1, &i_1);

#line 642
    if(_S4)
    {

#line 642
        return;
    }

#line 642
    float4 _S5 = float4(*((&kernelContext_0)->entryPointParams_coarse_0+i_1)) ;

    float _S6 = max(_S5.x, 0.0f);
    float3 d_0 = (float4(*((&kernelContext_0)->entryPointParams_fine_0+i_1)) ).xyz - _S5.xyz;
    float3 k_0 = float3((&kernelContext_0)->entryPointParams_p_0[int(8)], (&kernelContext_0)->entryPointParams_p_0[int(9)], (&kernelContext_0)->entryPointParams_p_0[int(10)]);
    float _S7 = max(_S6, (&kernelContext_0)->entryPointParams_p_0[int(11)]);
    float _S8 = _S7 * _S7;

#line 648
    float3 t2_0 = k_0 * k_0 * (float3((&kernelContext_0)->entryPointParams_p_0[int(2)], (&kernelContext_0)->entryPointParams_p_0[int(3)], (&kernelContext_0)->entryPointParams_p_0[int(4)]) * float3(_S6)  + float3((&kernelContext_0)->entryPointParams_p_0[int(5)], (&kernelContext_0)->entryPointParams_p_0[int(6)], (&kernelContext_0)->entryPointParams_p_0[int(7)])) / float3(1.0f, _S8, _S8);
    float3 d2_0 = d_0 * d_0;
    float _S9 = d2_0.x;

#line 650
    float _S10 = t2_0.x;

#line 650
    float _S11;

#line 650
    if(_S9 > _S10)
    {

#line 650
        _S11 = d_0.x * (1.0f - _S10 / _S9);

#line 650
    }
    else
    {

#line 650
        _S11 = 0.0f;

#line 650
    }
    float _S12 = d2_0.y;

#line 651
    float _S13 = t2_0.y;

#line 651
    float _S14;

#line 651
    if(_S12 > _S13)
    {

#line 651
        _S14 = d_0.y * (1.0f - _S13 / _S12);

#line 651
    }
    else
    {

#line 651
        _S14 = 0.0f;

#line 651
    }
    float _S15 = d2_0.z;

#line 652
    float _S16 = t2_0.z;

#line 652
    float _S17;

#line 652
    if(_S15 > _S16)
    {

#line 652
        _S17 = d_0.z * (1.0f - _S16 / _S15);

#line 652
    }
    else
    {

#line 652
        _S17 = 0.0f;

#line 652
    }

#line 652
    *((&kernelContext_0)->entryPointParams_acc_0+i_1) = packed_float4((float4(*((&kernelContext_0)->entryPointParams_acc_0+i_1))  + float4(float3(_S11, _S14, _S17), 0.0f))) ;

    return;
}

