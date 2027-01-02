"""Converts CLAP's audio half to Core ML and works out the vibe scales.

get-models.sh downloads the model, sets up Python and runs this. To run it yourself, delete Models/CLAP.mlmodelc, then:

    scripts/get-models.sh --keep
    build/models/venv/bin/python scripts/convert-clap.py build/models/clap Models

Add --only-scales after changing SCALES: the model stays as it is, and no song has to be listened to again.
Add --onnx to make only CLAP.onnx, for other systems; see onnx_export.py. Give it a folder other than Models, whose
contents all go into the Mac app.

build/models/clap holds the files of huggingface.co/laion/larger_clap_music_and_speech.
Its sibling larger_clap_music looks right but was published untrained: don't use it.
"""
import json, shutil, sys
from pathlib import Path

import coremltools as ct
import numpy as np
import torch
from transformers import ClapModel, ClapProcessor

SAMPLES = 480_000  # 10 seconds at 48 kHz

# Each scale is (high end, low end), described two ways. The two are averaged so that
# neither wording's quirks decide a song's place.
SCALES = {
    "dark": [("Dark, ominous, moody music with a mysterious, brooding atmosphere",
              "Bright, sunny, optimistic music with shimmering melodies"),
             ("Brooding, sinister, shadowy music", "Light, breezy, sparkling music")],
    "euphoric": [("Happy, joyful, uplifting music with a cheerful, celebratory mood",
                  "Melancholic, somber, wistful music with a sad and introspective mood"),
                 ("Euphoric feel-good music that makes you smile", "Sorrowful, reflective, emotional music that makes you think")],
    "intense": [("Aggressive, intense, heavy music with distorted sounds, loud drums, and raw energy",
                 "Calm, soft, soothing music with warm harmonies and a delicate touch"),
                ("Harsh, abrasive, noisy music with pounding drums and distortion", "Gentle, calm, peaceful music with clean, warm sounds")],
    "groovy": [("Groovy, funky, danceable music with a catchy bassline", "Airy, floating, atmospheric music with sustained pads"),
               ("Funky music with a tight bassline and irresistible groove", "Airy, drifting, ethereal soundscape")],
    "epic": [("Epic, dramatic, sweeping cinematic music with grand orchestration and powerful buildup",
              "Intimate, stripped-back, minimal bedroom recording with sparse instrumentation"),
             ("Grand, majestic film score music that builds to a huge climax", "Small, quiet, sparse home recording with very few instruments")],
    "organic": [("Organic, down to earth music performed by human musicians on guitar, bass, piano and live drums",
                 "Synthetic, sequenced electronic music made with synthesizers, drum machines and computers"),
                ("Natural, human music played by a live band on acoustic and electric instruments",
                 "Programmed, machine-made electronic music built from synths, samples and sequencers")],
}


def bicubic_matrix(n_in, n_out):
    """Bicubic resizing as a matrix, because Core ML has no bicubic resize."""
    eye = torch.eye(n_in)[None, None]
    return torch.nn.functional.interpolate(eye, (n_out, n_in), mode="bicubic", align_corners=True)[0, 0]


class Listener(torch.nn.Module):
    """Ten seconds of 48 kHz mono audio in, a unit-length fingerprint of 512 numbers out."""

    def __init__(self, clap, features):
        super().__init__()
        self.audio, self.projection = clap.audio_model, clap.audio_projection
        size, self.hop = features.fft_window_size, features.hop_length
        n = torch.arange(size, dtype=torch.float64)
        window = 0.5 - 0.5 * torch.cos(2 * torch.pi * n / size)
        angle = 2 * torch.pi * torch.arange(size // 2 + 1, dtype=torch.float64)[:, None] * n[None] / size
        # The Fourier transform written as a convolution.
        self.register_buffer("cosine", (torch.cos(angle) * window).float()[:, None])
        self.register_buffer("sine", (torch.sin(angle) * window).float()[:, None])
        self.register_buffer("mel", torch.tensor(features.mel_filters_slaney, dtype=torch.float32))
        self.pad = size // 2
        encoder = clap.audio_model.audio_encoder
        width = encoder.spec_size * encoder.freq_ratio
        self.register_buffer("stretch", bicubic_matrix(SAMPLES // self.hop + 1, width))
        ratio = encoder.freq_ratio

        def to_image(mel):
            mel = torch.matmul(self.stretch, mel)
            mel = mel.reshape(1, ratio, width // ratio, 64).permute(0, 1, 3, 2)
            return mel.reshape(1, 1, 64 * ratio, width // ratio)

        encoder.reshape_mel2img = to_image

    def forward(self, audio):
        audio = torch.nn.functional.pad(audio[:, None], (self.pad, self.pad), mode="reflect")
        real = torch.nn.functional.conv1d(audio, self.cosine, stride=self.hop)
        imaginary = torch.nn.functional.conv1d(audio, self.sine, stride=self.hop)
        power = (real * real + imaginary * imaginary).transpose(1, 2)
        mel = 10 * torch.log10(torch.clamp(torch.matmul(power, self.mel), min=1e-10))
        pooled = self.audio(input_features=mel[:, None]).pooler_output
        vector = self.projection(pooled)
        return vector / vector.norm(dim=-1, keepdim=True)


def write_scales(clap, processor, out):
    def direction(high, low):
        with torch.no_grad():
            text = clap.get_text_features(**processor.tokenizer([high, low], padding=True, return_tensors="pt"))
        text = torch.nn.functional.normalize(getattr(text, "pooler_output", text), dim=-1)
        return [round(float(x), 6) for x in text[0] - text[1]]

    scales = {name: [direction(*pair) for pair in pairs] for name, pairs in SCALES.items()}
    (out / "scales.json").write_text(json.dumps(scales))
    print("wrote", out / "scales.json")


def main(source, out, only_scales=False, to_onnx=False):
    out.mkdir(parents=True, exist_ok=True)
    processor = ClapProcessor.from_pretrained(source)
    clap = ClapModel.from_pretrained(source, attn_implementation="eager").eval()

    if not to_onnx:
        write_scales(clap, processor, out)
    if only_scales:
        return
    noise = np.random.default_rng(0).normal(0, 0.1, SAMPLES).astype("float32")
    inputs = processor.feature_extractor([noise], sampling_rate=48_000, return_tensors="pt")
    with torch.no_grad():
        expected = clap.get_audio_features(**inputs)
        expected = getattr(expected, "pooler_output", expected)
        expected = (expected / expected.norm()).numpy()[0]

    listener = Listener(clap, processor.feature_extractor).eval()
    with torch.no_grad():
        traced = torch.jit.trace(listener, torch.tensor(noise)[None], check_trace=False)
        print("rewritten model agrees with the original:", float(traced(torch.tensor(noise)[None])[0].numpy() @ expected))

    # Also try a sound with almost nothing in the upper frequencies, which is the hard case.
    # It is rounded to 16 bits like a real recording; perfect silence there is not realistic.
    t = np.arange(SAMPLES) / 48_000
    chord = sum(np.sin(2 * np.pi * f * t) for f in (110, 220, 277, 330)) * 0.2
    chord = (np.round((chord + np.random.default_rng(1).uniform(-1, 1, SAMPLES) / 65536) * 32767) / 32767).astype("float32")

    def compare(format, predict):
        with torch.no_grad():
            for name, sound in (("noise", noise), ("a bare chord", chord)):
                print(f"{format} agrees on {name}:", float(predict(sound) @ listener(torch.tensor(sound)[None])[0].numpy()))

    if to_onnx:
        from onnx_export import export
        compare("ONNX", export(listener, noise, "vector", out / "CLAP.onnx",
                               "Audio half of LAION's larger_clap_music_and_speech (Apache 2.0), converted to ONNX."))
        return

    # The steps up to and including the logarithm span too wide a range for half precision:
    # near-silent frequencies would round to zero, and their logarithm to minus infinity.
    def half(op):
        allowed = half.log_seen
        half.log_seen = half.log_seen or op.op_type == "log"
        return allowed
    half.log_seen = False
    # The audio must be declared full precision too, or Core ML rounds it to half before any of that.
    model = ct.convert(traced, inputs=[ct.TensorType("audio", (1, SAMPLES), dtype=np.float32)], outputs=[ct.TensorType("vector")],
                       minimum_deployment_target=ct.target.macOS14, compute_units=ct.ComputeUnit.CPU_AND_NE,
                       compute_precision=ct.transform.FP16ComputePrecision(op_selector=half))
    model.short_description = "Audio half of LAION's larger_clap_music_and_speech (Apache 2.0), converted to Core ML."
    package, compiled = out / "CLAP.mlpackage", out / "CLAP.mlmodelc"
    model.save(str(package))
    compare("Core ML", lambda sound: model.predict({"audio": sound[None]})["vector"][0])
    shutil.rmtree(compiled, ignore_errors=True)
    ct.models.utils.compile_model(str(package), str(compiled))
    shutil.rmtree(package)
    print("wrote", compiled)


main(Path(sys.argv[1]), Path(sys.argv[2]), "--only-scales" in sys.argv, "--onnx" in sys.argv)
