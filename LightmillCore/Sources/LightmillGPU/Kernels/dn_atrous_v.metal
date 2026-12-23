#include <metal_stdlib>
#include <metal_math>
#include <metal_texture>
using namespace metal;

#line 572 "Shaders/Kernels.slang"
constant array<float, int(5)> DN_TAPS_0 = { { 0.0625f, 0.25f, 0.375f, 0.25f, 0.0625f } };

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


#line 627
struct KernelContext_0
{
    packed_float4 device* entryPointParams_src_0;
    packed_float4 device* entryPointParams_dst_0;
    float device* entryPointParams_p_0;
};


#line 627
[[kernel]] void dn_atrous_v(uint3 id_1 [[thread_position_in_grid]], packed_float4 device* entryPointParams_src_1 [[buffer(0)]], packed_float4 device* entryPointParams_dst_1 [[buffer(1)]], float device* entryPointParams_p_1 [[buffer(2)]])
{

#line 627
    thread KernelContext_0 kernelContext_0;

#line 627
    (&kernelContext_0)->entryPointParams_src_0 = entryPointParams_src_1;

#line 627
    (&kernelContext_0)->entryPointParams_dst_0 = entryPointParams_dst_1;

#line 627
    (&kernelContext_0)->entryPointParams_p_0 = entryPointParams_p_1;

#line 632
    thread uint i_1;

#line 632
    bool _S4 = outside_0(id_1, entryPointParams_p_1, &i_1);

#line 632
    if(_S4)
    {

#line 632
        return;
    }

#line 633
    int _S5 = int((&kernelContext_0)->entryPointParams_p_0[int(0)]);

#line 633
    int _S6 = int((&kernelContext_0)->entryPointParams_p_0[int(1)]);

#line 633
    int _S7 = int((&kernelContext_0)->entryPointParams_p_0[int(2)]);
    float4 _S8 = float4(0.0f) ;

#line 634
    int k_0 = int(-2);

#line 634
    float4 a_0 = _S8;
    for(;;)
    {

#line 635
        if(k_0 <= int(2))
        {
        }
        else
        {

#line 635
            break;
        }

#line 635
        float4 a_1 = a_0 + float4(DN_TAPS_0[k_0 + int(2)])  * float4(*((&kernelContext_0)->entryPointParams_src_0+(uint(clamp(int(id_1.y) + k_0 * _S7, int(0), _S6 - int(1))) * uint(_S5) + id_1.x))) ;

#line 635
        k_0 = k_0 + int(1);

#line 635
        a_0 = a_1;

#line 635
    }

#line 635
    *((&kernelContext_0)->entryPointParams_dst_0+i_1) = packed_float4(a_0) ;

    return;
}

