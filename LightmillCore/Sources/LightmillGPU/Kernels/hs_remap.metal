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


#line 512
struct KernelContext_0
{
    float device* entryPointParams_src_0;
    float device* entryPointParams_dst_0;
    float device* entryPointParams_curve_0;
    float device* entryPointParams_p_0;
};


#line 512
[[kernel]] void hs_remap(uint3 id_1 [[thread_position_in_grid]], float device* entryPointParams_src_1 [[buffer(0)]], float device* entryPointParams_dst_1 [[buffer(1)]], float device* entryPointParams_curve_1 [[buffer(2)]], float device* entryPointParams_p_1 [[buffer(3)]])
{

#line 512
    thread KernelContext_0 kernelContext_0;

#line 512
    (&kernelContext_0)->entryPointParams_src_0 = entryPointParams_src_1;

#line 512
    (&kernelContext_0)->entryPointParams_dst_0 = entryPointParams_dst_1;

#line 512
    (&kernelContext_0)->entryPointParams_curve_0 = entryPointParams_curve_1;

#line 512
    (&kernelContext_0)->entryPointParams_p_0 = entryPointParams_p_1;

#line 518
    thread uint i_1;

#line 518
    bool _S4 = outside_0(id_1, entryPointParams_p_1, &i_1);

#line 518
    if(_S4)
    {

#line 518
        return;
    }

#line 519
    float device* _S5 = (&kernelContext_0)->entryPointParams_src_0+i_1;

#line 519
    float x_0 = *_S5;

#line 519
    float d_0 = *_S5 - (&kernelContext_0)->entryPointParams_p_0[int(2)];

#line 519
    float end_0 = (&kernelContext_0)->entryPointParams_p_0[int(7)];

#line 519
    float perEV_0 = (&kernelContext_0)->entryPointParams_p_0[int(8)];
    if((abs(d_0)) <= ((&kernelContext_0)->entryPointParams_p_0)[int(3)])
    {

#line 520
        *((&kernelContext_0)->entryPointParams_dst_0+i_1) = (&kernelContext_0)->entryPointParams_p_0[int(4)] + d_0;

#line 520
        return;
    }

#line 521
    float inside_0 = clamp(x_0, - end_0, end_0);

#line 521
    float t_0 = (inside_0 + end_0) * perEV_0;
    uint _S6 = min(uint(t_0), uint(2.0f * end_0 * perEV_0) - 1U);
    float device* _S7 = (&kernelContext_0)->entryPointParams_dst_0+i_1;

#line 523
    float _S8 = mix(*((&kernelContext_0)->entryPointParams_curve_0+_S6), *((&kernelContext_0)->entryPointParams_curve_0+(_S6 + 1U)), t_0 - float(_S6)) + (x_0 - inside_0);

#line 523
    float _S9;

#line 523
    if(d_0 > 0.0f)
    {

#line 523
        _S9 = (&kernelContext_0)->entryPointParams_p_0[int(5)];

#line 523
    }
    else
    {

#line 523
        _S9 = (&kernelContext_0)->entryPointParams_p_0[int(6)];

#line 523
    }

#line 523
    *_S7 = _S8 + _S9;
    return;
}

