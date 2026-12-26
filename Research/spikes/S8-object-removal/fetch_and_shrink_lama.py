#!/usr/bin/env python3
"""Fetches LaMa as Core ML (Apache-2.0) and stores its weights in 8 bits.

    python fetch_and_shrink_lama.py [folder that already holds LaMa.mlpackage]

Writes models/LaMa.mlpackage. Only the weights shrink; the network still computes in the
precision it was converted with. Needs coremltools 9.0.
"""
import hashlib, json, shutil, sys, tempfile, urllib.request
from pathlib import Path

import coremltools as ct
import coremltools.optimize.coreml as cto

REPO = "https://huggingface.co/mlboydaisuke/LaMa-CoreML/resolve/main/LaMa.mlpackage/"
FILES = {
    "Manifest.json": None,
    "Data/com.apple.CoreML/model.mlmodel": "06a100ef99e0fd16326a3a8c4a687d13f7b26f544ea906a75338932d8554f953",
    "Data/com.apple.CoreML/weights/weight.bin": "d0541f6044a94cd4982bfdac074fc1ccfe11d8f1f590c299d6b5071b501fc184",
}


def fetch(target: Path) -> Path:
    for name in FILES:
        out = target / name
        out.parent.mkdir(parents=True, exist_ok=True)
        print("downloading", name)
        urllib.request.urlretrieve(REPO + name, out)
    return target


def check(package: Path) -> None:
    for name, expected in FILES.items():
        data = (package / name).read_bytes()
        if expected is None:
            json.loads(data)
        elif hashlib.sha256(data).hexdigest() != expected:
            sys.exit(f"{name}: not the file this was tested with")


def main() -> None:
    out = Path(__file__).parent / "models" / "LaMa.mlpackage"
    with tempfile.TemporaryDirectory() as folder:
        source = (
            Path(sys.argv[1]) / "LaMa.mlpackage" if len(sys.argv) > 1
            else fetch(Path(folder) / "LaMa.mlpackage"))
        check(source)
        model = ct.models.MLModel(str(source), skip_model_load=True)
        # With a zero point. "linear_symmetric" fills the hole with plain blue (README.md).
        config = cto.OptimizationConfig(
            global_config=cto.OpLinearQuantizerConfig(mode="linear", weight_threshold=2048))
        small = cto.linear_quantize_weights(model, config)
        if out.exists():
            shutil.rmtree(out)
        out.parent.mkdir(exist_ok=True)
        small.save(str(out))
    size = sum(f.stat().st_size for f in out.rglob("*") if f.is_file())
    print(f"{out} {size / 1e6:.0f} MB")


if __name__ == "__main__":
    main()
