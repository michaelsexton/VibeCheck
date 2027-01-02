"""Saves the models as ONNX, for systems without Core ML. Used by convert-clap.py and convert-maest.py with --onnx.

`scripts/get-models.sh --onnx` sets up Python with the two more packages this needs, and runs both.
"""
import numpy as np
import onnx
import onnxruntime
import torch


def sounds(example):
    """The example, something like music, and silence, which is the hard case for a logarithm."""
    length = example.shape[0]
    t = np.linspace(0, 1, length, endpoint=False)
    chord = sum(np.sin(2 * np.pi * f * t) for f in (1100, 2200, 2770, 3300, 9900)) * 0.1
    beat = np.exp(-40 * (t * 20 % 1)) * np.random.default_rng(2).normal(0, 0.3, length)
    return np.stack([example, chord + beat, np.zeros(length)]).astype("float32")


def export(module, example, output, path, description):
    """Writes `module`, which takes "audio" shaped like `example`, and returns a function that runs the file.

    What `module` itself makes of a few sounds goes into a file next to it, for check-onnx.py to compare with elsewhere.
    """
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
    audio = sounds(example)
    with torch.no_grad():
        expected = np.stack([module(torch.tensor(sound)[None])[0].numpy() for sound in audio])
    np.savez(path.with_suffix(".npz"), audio=audio, expected=expected)
    print("wrote", path)
    session = onnxruntime.InferenceSession(str(path), providers=["CPUExecutionProvider"])
    return lambda sound: session.run([output], {"audio": sound[None]})[0][0]
