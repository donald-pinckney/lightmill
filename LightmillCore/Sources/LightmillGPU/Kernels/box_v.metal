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


#line 183
struct KernelContext_0
{
    packed_float2 device* entryPointParams_src_0;
    packed_float2 device* entryPointParams_dst_0;
    float device* entryPointParams_p_0;
};


#line 183
[[kernel]] void box_v(uint3 id_1 [[thread_position_in_grid]], packed_float2 device* entryPointParams_src_1 [[buffer(0)]], packed_float2 device* entryPointParams_dst_1 [[buffer(1)]], float device* entryPointParams_p_1 [[buffer(2)]])
{

#line 183
    thread KernelContext_0 kernelContext_0;

#line 183
    (&kernelContext_0)->entryPointParams_src_0 = entryPointParams_src_1;

#line 183
    (&kernelContext_0)->entryPointParams_dst_0 = entryPointParams_dst_1;

#line 183
    (&kernelContext_0)->entryPointParams_p_0 = entryPointParams_p_1;

#line 188
    thread uint i_1;

#line 188
    bool _S4 = outside_0(id_1, entryPointParams_p_1, &i_1);

#line 188
    if(_S4)
    {

#line 188
        return;
    }

#line 189
    int _S5 = int((&kernelContext_0)->entryPointParams_p_0[int(0)]);

#line 189
    int r_0 = int((&kernelContext_0)->entryPointParams_p_0[int(2)]);
    int y_0 = int(id_1.y);
    int _S6 = max(int(0), y_0 - r_0);

#line 191
    int _S7 = min(int((&kernelContext_0)->entryPointParams_p_0[int(1)]) - int(1), y_0 + r_0);
    float2 _S8 = float2(0.0f) ;

#line 192
    int k_0 = _S6;

#line 192
    float2 acc_0 = _S8;
    for(;;)
    {

#line 193
        if(k_0 <= _S7)
        {
        }
        else
        {

#line 193
            break;
        }

#line 193
        float2 acc_1 = acc_0 + float2(*((&kernelContext_0)->entryPointParams_src_0+(uint(k_0) * uint(_S5) + id_1.x))) ;

#line 193
        k_0 = k_0 + int(1);

#line 193
        acc_0 = acc_1;

#line 193
    }

#line 193
    *((&kernelContext_0)->entryPointParams_dst_0+i_1) = packed_float2((acc_0 / float2(float(_S7 - _S6 + int(1))) )) ;

    return;
}

