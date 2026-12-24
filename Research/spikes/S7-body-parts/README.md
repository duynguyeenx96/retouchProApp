# S7 — skin or clothes (docs/ADR-0050)

`convert_multiclass_to_coreml.py` downloads MediaPipe's `selfie_multiclass_256x256.tflite`
(16 MB, SHA-256 pinned, Apache-2.0 according to its model card), converts it to
`models/BodyParts6.mlpackage` and compares the two on S1's face crops.

    cd Research/spikes/S7-body-parts
    ../S1-landmark/.venv/bin/python convert_multiclass_to_coreml.py

`models/` is not tracked. The app target needs the `.mlpackage`, so run this once in a
fresh clone, as for S1 and S2.
