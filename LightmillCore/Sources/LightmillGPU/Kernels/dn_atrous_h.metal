#include <metal_stdlib>
#include <metal_math>
#include <metal_texture>
using namespace metal;

#line 593 "Shaders/Kernels.slang"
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


#line 634
struct KernelContext_0
{
    packed_float4 device* entryPointParams_src_0;
    packed_float4 device* entryPointParams_dst_0;
    float device* entryPointParams_p_0;
};


#line 634
[[kernel]] void dn_atrous_h(uint3 id_1 [[thread_position_in_grid]], packed_float4 device* entryPointParams_src_1 [[buffer(0)]], packed_float4 device* entryPointParams_dst_1 [[buffer(1)]], float device* entryPointParams_p_1 [[buffer(2)]])
{

#line 634
    thread KernelContext_0 kernelContext_0;

#line 634
    (&kernelContext_0)->entryPointParams_src_0 = entryPointParams_src_1;

#line 634
    (&kernelContext_0)->entryPointParams_dst_0 = entryPointParams_dst_1;

#line 634
    (&kernelContext_0)->entryPointParams_p_0 = entryPointParams_p_1;

#line 639
    thread uint i_1;

#line 639
    bool _S4 = outside_0(id_1, entryPointParams_p_1, &i_1);

#line 639
    if(_S4)
    {

#line 639
        return;
    }

#line 640
    int w_1 = int((&kernelContext_0)->entryPointParams_p_0[int(0)]);

#line 640
    int _S5 = int((&kernelContext_0)->entryPointParams_p_0[int(2)]);
    uint _S6 = id_1.y * uint(w_1);
    float4 _S7 = float4(0.0f) ;

#line 642
    int k_0 = int(-2);

#line 642
    float4 a_0 = _S7;
    for(;;)
    {

#line 643
        if(k_0 <= int(2))
        {
        }
        else
        {

#line 643
            break;
        }

#line 643
        float4 a_1 = a_0 + float4(DN_TAPS_0[k_0 + int(2)])  * float4(*((&kernelContext_0)->entryPointParams_src_0+(_S6 + uint(clamp(int(id_1.x) + k_0 * _S5, int(0), w_1 - int(1)))))) ;

#line 643
        k_0 = k_0 + int(1);

#line 643
        a_0 = a_1;

#line 643
    }

#line 643
    *((&kernelContext_0)->entryPointParams_dst_0+i_1) = packed_float4(a_0) ;

    return;
}

