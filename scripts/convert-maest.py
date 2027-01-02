"""Converts MAEST, which recognizes 519 styles of music, to Core ML.

get-models.sh downloads the model, sets up Python and runs this. To run it yourself, delete Models/MAEST.mlmodelc, then:

    scripts/get-models.sh --keep
    build/models/venv/bin/python scripts/convert-maest.py build/models/maest Models

Add --onnx to make only MAEST.onnx, for other systems; see onnx_export.py. Give it a folder other than Models, whose
contents all go into the Mac app.

build/models/maest holds config.json and model.safetensors of huggingface.co/mtg-upf/discogs-maest-30s-pw-129e-519l.
Its makers, the Music Technology Group in Barcelona, license their models for non-commercial use (CC BY-NC-SA 4.0).
"""
import json, shutil, sys
from pathlib import Path

import coremltools as ct
import numpy as np
import torch
from transformers import ASTForAudioClassification
from transformers.audio_utils import mel_filter_bank

FRAMES, HOP, SIZE = 1876, 256, 512
SAMPLES = FRAMES * HOP  # 30 seconds at 16 kHz
MEAN, STD = 2.06755686098554, 1.268292820667291


class Styles(torch.nn.Module):
    """Thirty seconds of 16 kHz mono audio in, how likely each style is out."""

    def __init__(self, model):
        super().__init__()
        self.model = model
        n = torch.arange(SIZE, dtype=torch.float64)
        window = 0.5 - 0.5 * torch.cos(2 * torch.pi * n / SIZE)
        angle = 2 * torch.pi * torch.arange(SIZE // 2 + 1, dtype=torch.float64)[:, None] * n[None] / SIZE
        # The Fourier transform written as a convolution.
        self.register_buffer("cosine", (torch.cos(angle) * window).float()[:, None])
        self.register_buffer("sine", (torch.sin(angle) * window).float()[:, None])
        mel = mel_filter_bank(SIZE // 2 + 1, 96, 0, 8000, 16000, norm="slaney", mel_scale="slaney")
        self.register_buffer("mel", torch.tensor(mel, dtype=torch.float32))

    def forward(self, audio):
        audio = torch.nn.functional.pad(audio[:, None], (SIZE // 2, SIZE // 2))
        real = torch.nn.functional.conv1d(audio, self.cosine, stride=HOP)
        imaginary = torch.nn.functional.conv1d(audio, self.sine, stride=HOP)
        power = (real * real + imaginary * imaginary).transpose(1, 2)[:, :FRAMES]
        mel = torch.log10(1 + 10000 * torch.matmul(power, self.mel))
        return torch.sigmoid(self.model(input_values=(mel - MEAN) / (STD * 2)).logits)


def main(source, out, to_onnx=False):
    out.mkdir(parents=True, exist_ok=True)
    model = ASTForAudioClassification.from_pretrained(source, attn_implementation="eager", use_safetensors=True).eval()
    if not to_onnx:
        names = [model.config.id2label[i] for i in range(model.config.num_labels)]
        (out / "styles.json").write_text(json.dumps(names, ensure_ascii=False, indent=0))
    styles = Styles(model).eval()
    noise = np.random.default_rng(0).normal(0, 0.1, SAMPLES).astype("float32")
    t = np.arange(SAMPLES) / 16_000
    chord = (sum(np.sin(2 * np.pi * f * t) for f in (110, 220, 277, 330)) * 0.2).astype("float32")

    def compare(format, predict):
        with torch.no_grad():
            for name, sound in (("noise", noise), ("a bare chord", chord)):
                wanted = styles(torch.tensor(sound)[None])[0].numpy()
                print(f"{format}'s largest difference on {name}:", float(np.abs(predict(sound) - wanted).max()))

    if to_onnx:
        from onnx_export import export
        compare("ONNX", export(styles, noise, "styles", out / "MAEST.onnx",
                               "MAEST (discogs-maest-30s-pw-129e-519l) by the Music Technology Group, CC BY-NC-SA 4.0, converted to ONNX."))
        return

    with torch.no_grad():
        traced = torch.jit.trace(styles, torch.tensor(noise)[None], check_trace=False)

    # The steps up to and including the logarithm span too wide a range for half precision.
    def half(op):
        allowed = half.log_seen
        half.log_seen = half.log_seen or op.op_type == "log"
        return allowed
    half.log_seen = False
    converted = ct.convert(traced, inputs=[ct.TensorType("audio", (1, SAMPLES), dtype=np.float32)], outputs=[ct.TensorType("styles")],
                           minimum_deployment_target=ct.target.macOS14, compute_units=ct.ComputeUnit.CPU_AND_GPU,
                           compute_precision=ct.transform.FP16ComputePrecision(op_selector=half))
    converted.short_description = "MAEST (discogs-maest-30s-pw-129e-519l) by the Music Technology Group, CC BY-NC-SA 4.0, converted to Core ML."
    package, compiled = out / "MAEST.mlpackage", out / "MAEST.mlmodelc"
    converted.save(str(package))
    compare("Core ML", lambda sound: converted.predict({"audio": sound[None]})["styles"][0])
    shutil.rmtree(compiled, ignore_errors=True)
    ct.models.utils.compile_model(str(package), str(compiled))
    shutil.rmtree(package)
    print("wrote", compiled, "and styles.json")


main(Path(sys.argv[1]), Path(sys.argv[2]), "--onnx" in sys.argv)
