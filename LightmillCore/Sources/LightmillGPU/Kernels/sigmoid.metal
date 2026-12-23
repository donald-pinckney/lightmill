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


#line 88
float sigmoidCurve_0(float x_0, float device* p_1)
{


    return p_1[int(2)] * pow(1.0f / (1.0f + exp(min(p_1[int(5)] - p_1[int(4)] * log(max(max(x_0, 0.0f) + p_1[int(3)], 1.00000000317107685e-30f)), 80.0f))), p_1[int(6)]);
}

struct KernelContext_0
{
    packed_float4 device* entryPointParams_image_0;
    float device* entryPointParams_p_0;
};


#line 95
[[kernel]] void sigmoid(uint3 id_1 [[thread_position_in_grid]], packed_float4 device* entryPointParams_image_1 [[buffer(0)]], float device* entryPointParams_p_1 [[buffer(1)]])
{

#line 95
    thread KernelContext_0 kernelContext_0;

#line 95
    (&kernelContext_0)->entryPointParams_image_0 = entryPointParams_image_1;

#line 95
    (&kernelContext_0)->entryPointParams_p_0 = entryPointParams_p_1;



    thread uint i_1;

#line 99
    bool _S4 = outside_0(id_1, entryPointParams_p_1, &i_1);

#line 99
    if(_S4)
    {

#line 99
        return;
    }

#line 99
    float4 _S5 = float4(*((&kernelContext_0)->entryPointParams_image_0+i_1)) ;

    float3 _S6 = max(_S5.xyz, float3(0.0f) );

    if((&kernelContext_0)->entryPointParams_p_0[int(7)] != 0.0f)
    {

#line 104
        float _S7 = max(_S6.x, max(_S6.y, _S6.z));

#line 104
        float3 o_0;
        if(_S7 > 9.99999971718068537e-10f)
        {

#line 105
            o_0 = _S6 * float3((sigmoidCurve_0(_S7, (&kernelContext_0)->entryPointParams_p_0) / _S7)) ;

#line 105
        }
        else
        {

#line 105
            o_0 = float3(sigmoidCurve_0(0.0f, (&kernelContext_0)->entryPointParams_p_0)) ;

#line 105
        }

#line 105
        *((&kernelContext_0)->entryPointParams_image_0+i_1) = packed_float4(float4(o_0, _S5.w)) ;

        return;
    }

    thread float3 o_1 = float3(sigmoidCurve_0(_S6.x, (&kernelContext_0)->entryPointParams_p_0), sigmoidCurve_0(_S6.y, (&kernelContext_0)->entryPointParams_p_0), sigmoidCurve_0(_S6.z, (&kernelContext_0)->entryPointParams_p_0));
    float keep_0 = (&kernelContext_0)->entryPointParams_p_0[int(8)];
    if(keep_0 > 0.0f)
    {

#line 112
        int hi_0 = int(0);

#line 112
        int lo_0 = int(0);

#line 112
        int c_0 = int(1);


        for(;;)
        {

#line 115
            if(c_0 < int(3))
            {
            }
            else
            {

#line 115
                break;
            }

#line 115
            int _S8 = c_0;
            if((_S6[c_0]) > (_S6[hi_0]))
            {

#line 116
                hi_0 = c_0;

#line 116
            }
            if((_S6[_S8]) < (_S6[lo_0]))
            {

#line 117
                lo_0 = c_0;

#line 117
            }

#line 115
            c_0 = c_0 + int(1);

#line 115
        }

#line 114
        int _S9 = lo_0;

#line 119
        float span_0 = _S6[hi_0] - _S6[lo_0];

#line 119
        bool _S10;
        if(hi_0 != lo_0)
        {

#line 120
            _S10 = span_0 > 9.99999971718068537e-10f;

#line 120
        }
        else
        {

#line 120
            _S10 = false;

#line 120
        }

#line 120
        if(_S10)
        {

#line 121
            int mid_0 = int(3) - hi_0 - lo_0;

            o_1[mid_0] = mix(o_1[mid_0], o_1[lo_0] + (_S6[mid_0] - _S6[_S9]) / span_0 * (o_1[hi_0] - o_1[lo_0]), keep_0);

#line 120
        }

#line 112
    }

#line 112
    *((&kernelContext_0)->entryPointParams_image_0+i_1) = packed_float4(float4(o_1, _S5.w)) ;

#line 127
    return;
}

