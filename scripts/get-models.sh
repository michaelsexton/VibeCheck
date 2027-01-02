#!/bin/sh
# Downloads CLAP and MAEST from Hugging Face and converts them to Core ML, into Models.
#
#   scripts/get-models.sh           makes whichever of the two is missing
#   scripts/get-models.sh --keep    also keeps build/models: the originals and the Python that converts them
#   scripts/get-models.sh --onnx    makes them as ONNX instead, for other systems, into build/onnx
#
# Needs an Apple silicon Mac, the Command Line Tools and about 5 GB free while it runs. build-app.sh runs it when a model is missing.
# MAEST is licensed for non-commercial use only (CC BY-NC-SA 4.0).
set -e
cd "$(dirname "$0")/.."

keep=
onnx=
for option; do
    case "$option" in
        --keep) keep=1 ;;
        --onnx) onnx=1 ;;
        *) echo "usage: scripts/get-models.sh [--keep] [--onnx]" >&2; exit 2 ;;
    esac
done

work=build/models
python=$work/venv/bin/python

fail() { echo "error: $*" >&2; exit 1; }

# fetch <repository> <commit> <file> <folder> [sha256]
# The commit fixes what is downloaded; the large files are checked too. An interrupted download is resumed.
fetch() {
    [ -f "$4/$3" ] && return
    mkdir -p "$4"
    part="$4/$3.part"
    if [ -z "${5-}" ] || ! matches "$part" "$5"; then
        echo "Downloading $3 from $1"
        curl -fL --retry 3 --progress-bar -C - -o "$part" "https://huggingface.co/$1/resolve/$2/$3" ||
            fail "couldn't download $3; run this again to resume"
    fi
    if [ -n "${5-}" ] && ! matches "$part" "$5"; then
        rm -f "$part"
        fail "$3 isn't the file that was expected, so it was deleted; run this again"
    fi
    mv "$part" "$4/$3"
}

matches() { [ -f "$1" ] && [ "$(shasum -a 256 "$1" | cut -d ' ' -f 1)" = "$2" ]; }

set_up_python() {
    ready=$work/venv/ready${onnx:+-onnx}
    [ -f "$ready" ] && return
    echo "Setting up Python for the conversion"
    if command -v uv >/dev/null; then
        uv=uv
    else
        # uv brings its own Python 3.12, so the one that comes with the Command Line Tools is enough to start from.
        /usr/bin/python3 -m venv "$work/uv"
        "$work/uv/bin/python" -m pip install --quiet --disable-pip-version-check uv
        uv=$work/uv/bin/uv
        export UV_CACHE_DIR="$PWD/$work/uv-cache" UV_PYTHON_INSTALL_DIR="$PWD/$work/uv-python"
    fi
    rm -rf "$work/venv"
    "$uv" venv --quiet --python 3.12 "$work/venv"
    extra=
    [ -z "$onnx" ] || extra="onnx==1.24.0 onnxruntime==1.32.0"
    # The date keeps what these packages depend on from changing as well.
    "$uv" pip install --python "$python" --exclude-newer 2026-12-30 \
        torch==2.7.0 transformers==5.27.1 coremltools==9.0 "numpy<2.4" $extra
    touch "$work/venv/ready" "$ready"
}

# made <name>
made() {
    if [ -n "$onnx" ]; then [ -f "build/onnx/$1.onnx" ] && [ -f "build/onnx/$1.npz" ]; else [ -d "Models/$1.mlmodelc" ]; fi
}

# convert <name> <script> <folder>
# Works in a folder of its own, so that Models only ever gets a finished model. The converters also write scales.json
# and styles.json; those are in version control already, so they are left as they are.
convert() {
    echo "Converting $1"
    if [ -n "$onnx" ]; then
        "$python" "$2" "$3" build/onnx --onnx
        made "$1" || fail "converting $1 made no model"
        return
    fi
    rm -rf "$work/out"
    "$python" "$2" "$3" "$work/out"
    [ -d "$work/out/$1.mlmodelc" ] || fail "converting $1 made no model"
    mv "$work/out/$1.mlmodelc" "Models/$1.mlmodelc"
    echo "Made Models/$1.mlmodelc"
}

if made CLAP && made MAEST; then
    folder=Models
    [ -z "$onnx" ] || folder=build/onnx
    echo "$folder has CLAP and MAEST already; delete one to make it again"
    exit
fi
[ "$(uname -m)" = arm64 ] || fail "converting the models needs an Apple silicon Mac"

if ! made CLAP; then
    repository=laion/larger_clap_music_and_speech
    commit=195c3a3e68faebb3e2088b9a79e79b43ddbda76b
    for file in config.json merges.txt preprocessor_config.json special_tokens_map.json tokenizer.json tokenizer_config.json vocab.json; do
        fetch $repository $commit $file $work/clap
    done
    fetch $repository $commit pytorch_model.bin $work/clap b73c5e596fda5b29b522a1ab3f0842977fe2b147bf8b78c2ec5f7ae6267038a1
    set_up_python
    convert CLAP scripts/convert-clap.py $work/clap
fi

if ! made MAEST; then
    repository=mtg-upf/discogs-maest-30s-pw-129e-519l
    commit=6c35f32a350f74351870937d5ae0bae1d898d1df
    fetch $repository $commit config.json $work/maest
    fetch $repository $commit model.safetensors $work/maest 881cec6abdcb6ef986367e6c0db02dc760cc0f88a52b625cb9d6e2b54d505548
    set_up_python
    convert MAEST scripts/convert-maest.py $work/maest
fi

[ -n "$keep" ] || rm -rf "$work"
