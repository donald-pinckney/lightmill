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


#line 373
struct KernelContext_0
{
    packed_float4 device* entryPointParams_image_0;
    packed_uint2 device* entryPointParams_encoded_0;
    float device* entryPointParams_p_0;
};


#line 373
[[kernel]] void encode_half(uint3 id_1 [[thread_position_in_grid]], packed_float4 device* entryPointParams_image_1 [[buffer(0)]], packed_uint2 device* entryPointParams_encoded_1 [[buffer(1)]], float device* entryPointParams_p_1 [[buffer(2)]])
{

#line 373
    thread KernelContext_0 kernelContext_0;

#line 373
    (&kernelContext_0)->entryPointParams_image_0 = entryPointParams_image_1;

#line 373
    (&kernelContext_0)->entryPointParams_encoded_0 = entryPointParams_encoded_1;

#line 373
    (&kernelContext_0)->entryPointParams_p_0 = entryPointParams_p_1;

#line 378
    thread uint i_1;

#line 378
    bool _S4 = outside_0(id_1, entryPointParams_p_1, &i_1);

#line 378
    if(_S4)
    {

#line 378
        return;
    }

#line 379
    float3 c_0 = (float4(*((&kernelContext_0)->entryPointParams_image_0+i_1)) ).xyz;
    float _S5 = c_0.x;

#line 380
    float _S6 = c_0.y;

#line 380
    float _S7 = c_0.z;

#line 380
    float _S8 = (&kernelContext_0)->entryPointParams_p_0[int(2)] * _S5 + (&kernelContext_0)->entryPointParams_p_0[int(3)] * _S6 + (&kernelContext_0)->entryPointParams_p_0[int(4)] * _S7;
    float _S9 = (&kernelContext_0)->entryPointParams_p_0[int(5)] * _S5 + (&kernelContext_0)->entryPointParams_p_0[int(6)] * _S6 + (&kernelContext_0)->entryPointParams_p_0[int(7)] * _S7;
    float _S10 = (&kernelContext_0)->entryPointParams_p_0[int(8)] * _S5 + (&kernelContext_0)->entryPointParams_p_0[int(9)] * _S6 + (&kernelContext_0)->entryPointParams_p_0[int(10)] * _S7;

#line 380
    float3 v_0 = float3(_S8, _S9, _S10);


    float _S11 = max((&kernelContext_0)->entryPointParams_p_0[int(11)] * _S8 + (&kernelContext_0)->entryPointParams_p_0[int(12)] * _S9 + (&kernelContext_0)->entryPointParams_p_0[int(13)] * _S10, 0.0f);
    float _S12 = min(_S8, min(_S9, _S10));

#line 384
    float3 v_1;
    if(_S12 < 0.0f)
    {
        float3 _S13 = float3(_S11) ;

#line 387
        v_1 = _S13 + (v_0 - _S13) * float3((_S11 / max(_S11 - _S12, 9.99999971718068537e-10f))) ;

#line 385
    }
    else
    {

#line 385
        v_1 = v_0;

#line 385
    }



    float3 v_2 = clamp(v_1, float3(0.0f) , float3((&kernelContext_0)->entryPointParams_p_0[int(14)]) );

#line 389
    *((&kernelContext_0)->entryPointParams_encoded_0+i_1) = packed_uint2(uint2((uint(as_type<ushort>((half)((v_2.x))))) | ((uint(as_type<ushort>((half)((v_2.y))))) << 16U), (uint(as_type<ushort>((half)((v_2.z))))) | ((uint(as_type<ushort>((half)((1.0f))))) << 16U))) ;

    return;
}

