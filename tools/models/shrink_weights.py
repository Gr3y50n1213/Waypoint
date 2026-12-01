"""Stores the large weights of an ONNX model as int8 with one scale per output column, behind
Cast and Mul nodes (any opset), so the file is about a quarter of the size. The arithmetic stays
float: tract folds the constant Cast and Mul at load, so speed is unchanged.
Usage: python -I shrink_weights.py <in.onnx> <out.onnx>
"""
import sys

import numpy as np
import onnx
from onnx import helper, numpy_helper


def main():
    src, dst = sys.argv[1], sys.argv[2]
    m = onnx.load(src)
    g = m.graph
    users = {}
    for n in g.node:
        for i in n.input:
            users.setdefault(i, []).append(n.op_type)
    keep, new_nodes, shrunk, saved = [], [], 0, 0
    for init in g.initializer:
        a = numpy_helper.to_array(init)
        if a.dtype != np.float32 or a.ndim != 2 or a.size < 4096 or not set(users.get(init.name, [])) <= {"MatMul", "Gemm"}:
            keep.append(init)
            continue
        # One scale per output column (axis 1 of a MatMul weight).
        scale = np.abs(a).max(axis=0) / 127.0
        scale[scale == 0] = 1.0
        q = np.clip(np.round(a / scale), -127, 127).astype(np.int8)
        qn, sn, fn = init.name + "_q", init.name + "_scale", init.name + "_f"
        keep += [numpy_helper.from_array(q, qn), numpy_helper.from_array(scale.astype(np.float32)[None, :], sn)]
        new_nodes.append(helper.make_node("Cast", [qn], [fn], to=onnx.TensorProto.FLOAT))
        new_nodes.append(helper.make_node("Mul", [fn, sn], [init.name]))
        shrunk += 1
        saved += a.nbytes - q.nbytes
    del g.initializer[:]
    g.initializer.extend(keep)
    nodes = new_nodes + list(g.node)
    del g.node[:]
    g.node.extend(nodes)
    onnx.save(m, dst)
    print(f"{shrunk} weights stored as int8, {saved / 1e6:.0f} MB saved")


if __name__ == "__main__":
    main()
