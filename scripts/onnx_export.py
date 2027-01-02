"""Saves the models as ONNX, for systems without Core ML. Used by convert-clap.py and convert-maest.py with --onnx.

It needs two more packages than Core ML does, with a Python set up by `scripts/get-models.sh --keep`:

    uv pip install --python build/models/venv/bin/python onnx==1.24.0 onnxruntime==1.32.0
"""
import onnx
import onnxruntime
import torch


def export(module, example, output, path, description):
    """Writes `module`, which takes "audio" shaped like `example`, and returns a function that runs the file."""
    path.parent.mkdir(parents=True, exist_ok=True)
    # Only a finished model gets the real name.
    part = path.with_suffix(".part")
    with torch.no_grad():
        torch.onnx.export(module, (torch.tensor(example)[None],), str(part), input_names=["audio"], output_names=[output],
                          opset_version=17, dynamo=False)
    model = onnx.load(str(part))
    model.doc_string = description
    onnx.checker.check_model(model, full_check=True)
    onnx.save(model, str(part))
    part.replace(path)
    print("wrote", path)
    session = onnxruntime.InferenceSession(str(path), providers=["CPUExecutionProvider"])
    return lambda sound: session.run([output], {"audio": sound[None]})[0][0]
