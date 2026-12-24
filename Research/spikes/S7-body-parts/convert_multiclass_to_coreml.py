#!/usr/bin/env python
"""Convert MediaPipe's selfie_multiclass_256x256.tflite to Core ML (docs/ADR-0050).

Classes: 0 background, 1 hair, 2 body-skin, 3 face-skin, 4 clothes, 5 others.
The TFLite graph ends in logits; the softmax is added here, so `parts` holds
probabilities, [1, 6, 256, 256]. Same approach as S1's converter: every op is emitted
1:1 into MIL and compared with the TFLite interpreter afterwards.

Usage, with the S1 environment:
    ../S1-landmark/.venv/bin/python convert_multiclass_to_coreml.py
"""
import hashlib
import os
import sys
import urllib.request

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "S1-landmark"))
from convert_tflite_to_coreml import PAD_SAME, TFLiteGraph, apply_activation  # noqa: E402

import coremltools as ct  # noqa: E402
from coremltools.converters.mil import Builder as mb  # noqa: E402
from tflite.AddOptions import AddOptions  # noqa: E402
from tflite.Conv2DOptions import Conv2DOptions  # noqa: E402
from tflite.DepthwiseConv2DOptions import DepthwiseConv2DOptions  # noqa: E402
from tflite.MulOptions import MulOptions  # noqa: E402
from tflite.ReducerOptions import ReducerOptions  # noqa: E402
from tflite.ResizeBilinearOptions import ResizeBilinearOptions  # noqa: E402
from tflite.ResizeNearestNeighborOptions import ResizeNearestNeighborOptions  # noqa: E402
from tflite.TransposeConvOptions import TransposeConvOptions  # noqa: E402

URL = ("https://storage.googleapis.com/mediapipe-models/image_segmenter/"
       "selfie_multiclass_256x256/float32/latest/selfie_multiclass_256x256.tflite")
SHA256 = "c6748b1253a99067ef71f7e26ca71096cd449baefa8f101900ea23016507e0e0"
TFLITE = os.path.join(HERE, "models", "selfie_multiclass_256x256.tflite")
OUT = os.path.join(HERE, "models", "BodyParts6.mlpackage")
TO_NCHW, TO_NHWC = [0, 3, 1, 2], [0, 2, 3, 1]


def fetch():
    if not os.path.exists(TFLITE):
        os.makedirs(os.path.dirname(TFLITE), exist_ok=True)
        urllib.request.urlretrieve(URL, TFLITE)
    digest = hashlib.sha256(open(TFLITE, "rb").read()).hexdigest()
    assert digest == SHA256, "unexpected model file: %s" % digest


def build(tg):
    """Activations stay NHWC as in TFLite; Core ML folds the transposes round the
    convolutions away."""
    g = tg.g
    source, sink = int(g.Inputs(0)), int(g.Outputs(0))

    @mb.program(input_specs=[mb.TensorSpec(shape=(1, 3, 256, 256))],
                opset_version=ct.target.iOS18)
    def prog(image):
        made = {source: mb.transpose(x=image, perm=TO_NHWC)}

        def get(i):
            if i in made:
                return made[i]
            k = tg.const(i)
            assert k is not None, "tensor %d has no producer" % i
            return k

        for oi in range(g.OperatorsLength()):
            op = g.Operators(oi)
            kind = tg.opnames[op.OpcodeIndex()]
            ins = [int(x) for x in op.InputsAsNumpy()]
            out = int(op.OutputsAsNumpy()[0])

            def options(cls):
                o = cls()
                o.Init(op.BuiltinOptions().Bytes, op.BuiltinOptions().Pos)
                return o

            if kind in ("CONV_2D", "DEPTHWISE_CONV_2D"):
                deep = kind == "DEPTHWISE_CONV_2D"
                o = options(DepthwiseConv2DOptions if deep else Conv2DOptions)
                assert not deep or o.DepthMultiplier() == 1
                w = get(ins[1]).astype(np.float32)
                y = mb.conv(
                    x=mb.transpose(x=get(ins[0]), perm=TO_NCHW),
                    weight=np.transpose(w, (3, 0, 1, 2) if deep else (0, 3, 1, 2)),
                    bias=get(ins[2]).astype(np.float32),
                    strides=[o.StrideH(), o.StrideW()],
                    pad_type="same" if o.Padding() == PAD_SAME else "valid",
                    dilations=[o.DilationHFactor(), o.DilationWFactor()],
                    groups=w.shape[3] if deep else 1)
                y = apply_activation(y, o.FusedActivationFunction(), "act%d" % oi)
                y = mb.transpose(x=y, perm=TO_NHWC)
            elif kind == "TRANSPOSE_CONV":
                o = options(TransposeConvOptions)
                w = get(ins[1]).astype(np.float32)  # [out, h, w, in]
                assert (o.StrideH(), o.StrideW()) == (2, 2) and w.shape[1:3] == (2, 2)
                y = mb.conv_transpose(
                    x=mb.transpose(x=get(ins[2]), perm=TO_NCHW),
                    weight=np.transpose(w, (3, 0, 1, 2)),
                    bias=get(ins[3]).astype(np.float32), strides=[2, 2], pad_type="valid")
                y = apply_activation(y, o.FusedActivationFunction(), "act%d" % oi)
                y = mb.transpose(x=y, perm=TO_NHWC)
            elif kind in ("ADD", "MUL"):
                o = options(AddOptions if kind == "ADD" else MulOptions)
                y = (mb.add if kind == "ADD" else mb.mul)(x=get(ins[0]), y=get(ins[1]))
                y = apply_activation(y, o.FusedActivationFunction(), "act%d" % oi)
            elif kind == "RESHAPE":
                y = mb.reshape(x=get(ins[0]), shape=tg.shape(out))
            elif kind == "TRANSPOSE":
                y = mb.transpose(x=get(ins[0]), perm=get(ins[1]).tolist())
            elif kind == "SOFTMAX":
                y = mb.softmax(x=get(ins[0]), axis=-1)
            elif kind == "SUM":
                axes = np.atleast_1d(get(ins[1])).astype(np.int32).tolist()
                y = mb.reduce_sum(
                    x=get(ins[0]), axes=axes, keep_dims=bool(options(ReducerOptions).KeepDims()))
            elif kind in ("RESIZE_BILINEAR", "RESIZE_NEAREST_NEIGHBOR"):
                before, after = tg.shape(ins[0]), tg.shape(out)
                up = [after[k] // before[k] for k in (1, 2)]
                x = mb.transpose(x=get(ins[0]), perm=TO_NCHW)
                if kind == "RESIZE_BILINEAR":
                    o = options(ResizeBilinearOptions)
                    y = mb.upsample_bilinear(
                        x=x, scale_factor_height=float(up[0]), scale_factor_width=float(up[1]),
                        align_corners=bool(o.AlignCorners()),
                        half_pixel_centers=bool(o.HalfPixelCenters()))
                else:
                    assert not options(ResizeNearestNeighborOptions).AlignCorners()
                    y = mb.upsample_nearest_neighbor(
                        x=x, scale_factor_height=up[0], scale_factor_width=up[1])
                y = mb.transpose(x=y, perm=TO_NHWC)
            else:
                raise NotImplementedError("op %s at %d" % (kind, oi))
            made[out] = y

        return mb.softmax(x=mb.transpose(x=made[sink], perm=TO_NCHW), axis=1, name="parts")

    return prog


def reference(rgb):
    import ai_edge_litert.interpreter as lite
    run = lite.Interpreter(TFLITE)
    run.allocate_tensors()
    run.set_tensor(run.get_input_details()[0]["index"], (rgb.astype(np.float32) / 127.5 - 1)[None])
    run.invoke()
    y = run.get_tensor(run.get_output_details()[0]["index"])[0]
    e = np.exp(y - y.max(-1, keepdims=True))
    return e / e.sum(-1, keepdims=True)


def main():
    fetch()
    model = ct.convert(
        build(TFLiteGraph(TFLITE)),
        inputs=[ct.ImageType(name="image", shape=(1, 3, 256, 256), scale=1 / 127.5,
                             bias=[-1, -1, -1], color_layout=ct.colorlayout.RGB)],
        convert_to="mlprogram", compute_precision=ct.precision.FLOAT16,
        minimum_deployment_target=ct.target.iOS18)
    model.author = "converted from MediaPipe selfie_multiclass_256x256.tflite (Apache-2.0)"
    model.short_description = (
        "Per-pixel probabilities of background, hair, body-skin, face-skin, clothes, others.")
    model.save(OUT)

    from PIL import Image
    face = os.path.join(HERE, "..", "S1-landmark", "crops")
    names = [os.path.join(face, n) for n in sorted(os.listdir(face)) if n.endswith(".png")][:6]
    for name in sys.argv[1:] or names:
        rgb = Image.open(name).convert("RGB").resize((256, 256), Image.BILINEAR)
        want = reference(np.asarray(rgb))
        got = np.transpose(np.asarray(model.predict({"image": rgb})["parts"])[0], (1, 2, 0))
        same = (want.argmax(-1) == got.argmax(-1)).mean()
        print("%-28s same class %.4f  mean |dp| %.5f" % (
            os.path.basename(name), same, np.abs(want - got).mean()))
        assert same > 0.99


if __name__ == "__main__":
    main()
