"""Writes a copy of an ONNX model with a fixed input size and no stored intermediate shapes, so
a runtime that wants static shapes (tract) works them out itself.
Usage: python -I fix_shapes.py <in.onnx> <out.onnx> <size>"""
import sys

import onnx

src, dst, size = sys.argv[1], sys.argv[2], int(sys.argv[3])
m = onnx.load(src)
inp = m.graph.input[0]
for d, v in zip(inp.type.tensor_type.shape.dim, [1, 3, size, size]):
    d.ClearField("dim_param")
    d.dim_value = v
m.graph.ClearField("value_info")
for o in m.graph.output:
    for d in o.type.tensor_type.shape.dim:
        d.ClearField("dim_param")
        d.ClearField("dim_value")
onnx.save(m, dst)
print("wrote", dst, [i.name for i in m.graph.input], {n.op_type for n in m.graph.node} & {"DynamicQuantizeLinear", "MatMulInteger", "ConvInteger", "QLinearMatMul"})
