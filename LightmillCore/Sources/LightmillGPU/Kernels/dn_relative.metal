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


#line 779
float dnTrust_0(float y_0, float a_0, float b_0, float lo_0, float hi_0)
{
    float x_0 = clamp((y_0 / sqrt(a_0 * y_0 + b_0) - lo_0) / (hi_0 - lo_0), 0.0f, 1.0f);
    return x_0 * x_0 * (3.0f - 2.0f * x_0);
}


#line 801
struct KernelContext_0
{
    packed_float4 device* entryPointParams_image_0;
    packed_float4 device* entryPointParams_c_0;
    packed_float4 device* entryPointParams_acc_0;
    float device* entryPointParams_p_0;
};


#line 801
[[kernel]] void dn_relative(uint3 id_1 [[thread_position_in_grid]], packed_float4 device* entryPointParams_image_1 [[buffer(0)]], packed_float4 device* entryPointParams_c_1 [[buffer(1)]], packed_float4 device* entryPointParams_acc_1 [[buffer(2)]], float device* entryPointParams_p_1 [[buffer(3)]])
{

#line 801
    thread KernelContext_0 kernelContext_0;

#line 801
    (&kernelContext_0)->entryPointParams_image_0 = entryPointParams_image_1;

#line 801
    (&kernelContext_0)->entryPointParams_c_0 = entryPointParams_c_1;

#line 801
    (&kernelContext_0)->entryPointParams_acc_0 = entryPointParams_acc_1;

#line 801
    (&kernelContext_0)->entryPointParams_p_0 = entryPointParams_p_1;

#line 807
    thread uint i_1;

#line 807
    bool _S4 = outside_0(id_1, entryPointParams_p_1, &i_1);

#line 807
    if(_S4)
    {

#line 807
        return;
    }

#line 808
    float3 v_0 = (float4(*((&kernelContext_0)->entryPointParams_image_0+i_1)) ).xyz;
    float _S5 = v_0.x;

#line 809
    float _S6 = v_0.y;

#line 809
    float _S7 = v_0.z;

#line 809
    float Y_0 = (_S5 + _S6 + _S7) / 3.0f;

#line 809
    float _S8 = max((float4(*((&kernelContext_0)->entryPointParams_c_0+i_1)) ).x + (float4(*((&kernelContext_0)->entryPointParams_acc_0+i_1)) ).x, (&kernelContext_0)->entryPointParams_p_0[int(2)]);
    float _S9 = max(_S8 + dnTrust_0(_S8, (&kernelContext_0)->entryPointParams_p_0[int(3)], (&kernelContext_0)->entryPointParams_p_0[int(4)], (&kernelContext_0)->entryPointParams_p_0[int(5)], (&kernelContext_0)->entryPointParams_p_0[int(6)]) * (Y_0 - _S8), (&kernelContext_0)->entryPointParams_p_0[int(2)]);

#line 810
    *((&kernelContext_0)->entryPointParams_c_0+i_1) = packed_float4(float4(Y_0, (_S5 - _S7) / 2.0f / _S9, ((_S5 + _S7) / 2.0f - _S6) / _S9, 0.0f)) ;

#line 810
    *((&kernelContext_0)->entryPointParams_acc_0+i_1) = packed_float4(float4(0.0f, 0.0f, 0.0f, _S9)) ;


    return;
}

