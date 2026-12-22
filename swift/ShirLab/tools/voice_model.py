# Makes Resources/Voice.mlmodelc, the model that finds the singer for Sing (karaoke):
#   pip install onnx coremltools; python tools/voice_model.py; xcrun coremlcompiler compile Voice.mlpackage Sources/ShirLab/Resources
# The model is UVR-MDX-NET-Voc_FT by the Ultimate Vocal Remover project (github.com/Anjok07/ultimatevocalremovergui).
import os, urllib.request
import onnx, numpy as np, coremltools as ct
import coremltools.optimize.coreml as cto
from onnx import numpy_helper as nh
from coremltools.converters.mil import Builder as mb
from coremltools.converters.mil.mil import types
F='UVR-MDX-NET-Voc_FT.onnx'
if not os.path.exists(F): urllib.request.urlretrieve('https://github.com/TRvlvr/model_repo/releases/download/all_public_uvr_models/'+F,F)
g=onnx.load(F).graph
W={i.name:nh.to_array(i) for i in g.initializer}
def attrs(n): return {a.name:onnx.helper.get_attribute_value(a) for a in n.attribute}
@mb.program(input_specs=[mb.TensorSpec(shape=(1,4,3072,256),dtype=types.fp32)],opset_version=ct.target.iOS17)
def prog(input):
    V={'input':input}
    get=lambda k: V[k] if k in V else W[k]
    for n in g.node:
        a=attrs(n); i=n.input; t=n.op_type; p=a.get('pads',[0]*4)
        if t in ('Conv','ConvTranspose'):
            assert a.get('group',1)==1 and not any(a.get('output_padding',[0]))
            kw=dict(x=V[i[0]],weight=W[i[1]],strides=a.get('strides',[1,1]),pad_type='custom',pad=[p[0],p[2],p[1],p[3]])
            if len(i)>2: kw['bias']=W[i[2]]
            if t=='Conv': r=mb.conv(dilations=a.get('dilations',[1,1]),**kw)
            else: r=mb.conv_transpose(**kw)
        elif t=='BatchNormalization': r=mb.batch_norm(x=V[i[0]],gamma=W[i[1]],beta=W[i[2]],mean=W[i[3]],variance=W[i[4]],epsilon=np.float32(a.get('epsilon',1e-5)))
        elif t=='Relu': r=mb.relu(x=V[i[0]])
        elif t=='MatMul': r=mb.linear(x=V[i[0]],weight=W[i[1]].T) if i[1] in W else mb.matmul(x=V[i[0]],y=V[i[1]])
        elif t=='Add': r=mb.add(x=get(i[0]),y=get(i[1]))
        elif t=='Mul': r=mb.mul(x=get(i[0]),y=get(i[1]))
        elif t=='Transpose': r=mb.transpose(x=V[i[0]],perm=a['perm'])
        else: raise Exception(t)
        V[n.output[0]]=r
    return mb.identity(x=V[g.output[0].name],name='output')
m=ct.convert(prog,minimum_deployment_target=ct.target.iOS17,compute_precision=ct.precision.FLOAT16,compute_units=ct.ComputeUnit.CPU_AND_NE,skip_model_load=True)
m.author='Ultimate Vocal Remover (UVR-MDX-NET-Voc_FT)'; m.short_description='Finds the singing in a song: spectrum in, spectrum of the voice out.'
m.save('VoiceF16.mlpackage')
q=cto.linear_quantize_weights(m,config=cto.OptimizationConfig(global_config=cto.OpLinearQuantizerConfig(mode='linear_symmetric',dtype='int8',granularity='per_channel',weight_threshold=2048)))
q.save('Voice.mlpackage')
