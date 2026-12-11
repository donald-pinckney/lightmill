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


#line 167
struct KernelContext_0
{
    packed_float2 device* entryPointParams_src_0;
    packed_float2 device* entryPointParams_dst_0;
    float device* entryPointParams_p_0;
};


#line 167
[[kernel]] void box_h(uint3 id_1 [[thread_position_in_grid]], packed_float2 device* entryPointParams_src_1 [[buffer(0)]], packed_float2 device* entryPointParams_dst_1 [[buffer(1)]], float device* entryPointParams_p_1 [[buffer(2)]])
{

#line 167
    thread KernelContext_0 kernelContext_0;

#line 167
    (&kernelContext_0)->entryPointParams_src_0 = entryPointParams_src_1;

#line 167
    (&kernelContext_0)->entryPointParams_dst_0 = entryPointParams_dst_1;

#line 167
    (&kernelContext_0)->entryPointParams_p_0 = entryPointParams_p_1;

#line 172
    thread uint i_1;

#line 172
    bool _S4 = outside_0(id_1, entryPointParams_p_1, &i_1);

#line 172
    if(_S4)
    {

#line 172
        return;
    }

#line 173
    int w_1 = int((&kernelContext_0)->entryPointParams_p_0[int(0)]);

#line 173
    int r_0 = int((&kernelContext_0)->entryPointParams_p_0[int(2)]);
    int x_0 = int(id_1.x);
    int _S5 = max(int(0), x_0 - r_0);

#line 175
    int _S6 = min(w_1 - int(1), x_0 + r_0);
    uint _S7 = id_1.y * uint(w_1);
    float2 _S8 = float2(0.0f) ;

#line 177
    int k_0 = _S5;

#line 177
    float2 acc_0 = _S8;
    for(;;)
    {

#line 178
        if(k_0 <= _S6)
        {
        }
        else
        {

#line 178
            break;
        }

#line 178
        float2 acc_1 = acc_0 + float2(*((&kernelContext_0)->entryPointParams_src_0+(_S7 + uint(k_0)))) ;

#line 178
        k_0 = k_0 + int(1);

#line 178
        acc_0 = acc_1;

#line 178
    }

#line 178
    *((&kernelContext_0)->entryPointParams_dst_0+i_1) = packed_float2((acc_0 / float2(float(_S6 - _S5 + int(1))) )) ;

    return;
}

