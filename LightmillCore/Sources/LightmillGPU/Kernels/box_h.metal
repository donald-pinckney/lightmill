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


#line 171
struct KernelContext_0
{
    packed_float2 device* entryPointParams_src_0;
    packed_float2 device* entryPointParams_dst_0;
    float device* entryPointParams_p_0;
};


#line 171
[[kernel]] void box_h(uint3 id_1 [[thread_position_in_grid]], packed_float2 device* entryPointParams_src_1 [[buffer(0)]], packed_float2 device* entryPointParams_dst_1 [[buffer(1)]], float device* entryPointParams_p_1 [[buffer(2)]])
{

#line 171
    thread KernelContext_0 kernelContext_0;

#line 171
    (&kernelContext_0)->entryPointParams_src_0 = entryPointParams_src_1;

#line 171
    (&kernelContext_0)->entryPointParams_dst_0 = entryPointParams_dst_1;

#line 171
    (&kernelContext_0)->entryPointParams_p_0 = entryPointParams_p_1;

#line 176
    thread uint i_1;

#line 176
    bool _S4 = outside_0(id_1, entryPointParams_p_1, &i_1);

#line 176
    if(_S4)
    {

#line 176
        return;
    }

#line 177
    int w_1 = int((&kernelContext_0)->entryPointParams_p_0[int(0)]);

#line 177
    int r_0 = int((&kernelContext_0)->entryPointParams_p_0[int(2)]);
    int x_0 = int(id_1.x);
    int _S5 = max(int(0), x_0 - r_0);

#line 179
    int _S6 = min(w_1 - int(1), x_0 + r_0);
    uint _S7 = id_1.y * uint(w_1);
    float2 _S8 = float2(0.0f) ;

#line 181
    int k_0 = _S5;

#line 181
    float2 acc_0 = _S8;
    for(;;)
    {

#line 182
        if(k_0 <= _S6)
        {
        }
        else
        {

#line 182
            break;
        }

#line 182
        float2 acc_1 = acc_0 + float2(*((&kernelContext_0)->entryPointParams_src_0+(_S7 + uint(k_0)))) ;

#line 182
        k_0 = k_0 + int(1);

#line 182
        acc_0 = acc_1;

#line 182
    }

#line 182
    *((&kernelContext_0)->entryPointParams_dst_0+i_1) = packed_float2((acc_0 / float2(float(_S6 - _S5 + int(1))) )) ;

    return;
}

