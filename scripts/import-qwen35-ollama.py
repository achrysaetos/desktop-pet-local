#!/usr/bin/env python3
"""Convert an Ollama qwen3.5 GGUF blob into a stock llama.cpp-compatible GGUF.

Ollama's qwen3.5 exports differ from stock llama.cpp in four ways that this
script repairs while copying the tensor data unchanged:

  1. `qwen35.rope.dimension_sections` has 3 values; stock llama.cpp expects 4,
     so a trailing 0 is appended.
  2. `qwen35.attention.head_count_kv` is a per-layer array; upstream's qwen35
     tensor creation uses the layer-0 value, so it is replaced with the scalar
     full-attention KV head count (default 4).
  3. Recurrent blocks store `blk.N.ssm_dt`; upstream expects
     `blk.N.ssm_dt.bias`.
  4. The embedded vision tower (`v.*` tensors and `qwen35.vision.*` keys) makes
     the text-only loader fail its tensor-count check, so it is dropped.

Usage (once, from the repository root):

    python3 -m venv /tmp/ggufenv
    /tmp/ggufenv/bin/pip install gguf tqdm
    BLOB=$(find "$HOME/.ollama/models/blobs" -type f -size +1G | head -n 1)
    /tmp/ggufenv/bin/python scripts/import-qwen35-ollama.py \
        "$BLOB" "$HOME/Library/Application Support/DesktopPetLocal/Models/qwen3.5-abliterated-4b.gguf"

After conversion, verify with the vendored runtime:

    Vendor/llama/llama-server -m "<destination>" --host 127.0.0.1 --port 18080 \
        -ngl 99 -c 4096 --no-webui

The catalog entry `qwen3.5-abliterated-4b` must list the destination file's
exact byte count and SHA-256.
"""

import argparse
import sys
from pathlib import Path

import gguf
from tqdm import tqdm

ROPE_KEY = "qwen35.rope.dimension_sections"
HEAD_KV_KEY = "qwen35.attention.head_count_kv"
VISION_PREFIX = "qwen35.vision."
VISION_TENSOR_PREFIX = "v."


def mapped_tensor_name(name: str) -> str:
    if name.startswith("blk.") and name.endswith(".ssm_dt"):
        return name + ".bias"
    return name


def convert(source: Path, destination: Path, head_count_kv: int) -> None:
    reader = gguf.GGUFReader(source)

    rope = reader.get_field(ROPE_KEY)
    rope_values = [int(value) for value in rope.contents()]
    if len(rope_values) == 3:
        rope_values = rope_values + [0]
    elif len(rope_values) != 4:
        raise SystemExit(f"unexpected {ROPE_KEY} length: {rope_values}")

    architecture = reader.get_field(gguf.Keys.General.ARCHITECTURE).contents()
    writer = gguf.GGUFWriter(destination, architecture)

    for field in reader.fields.values():
        if field.name == gguf.Keys.General.ARCHITECTURE or field.name.startswith("GGUF."):
            continue
        if field.name.startswith(VISION_PREFIX):
            continue
        if field.name == ROPE_KEY:
            writer.add_key_value(
                field.name,
                rope_values,
                gguf.GGUFValueType.ARRAY,
                sub_type=field.types[-1],
            )
            continue
        if field.name == HEAD_KV_KEY:
            writer.add_key_value(field.name, head_count_kv, gguf.GGUFValueType.UINT32)
            continue
        value_type = field.types[0]
        sub_type = field.types[-1] if value_type == gguf.GGUFValueType.ARRAY else None
        writer.add_key_value(field.name, field.contents(), value_type, sub_type=sub_type)

    tensors = [
        tensor for tensor in reader.tensors
        if not tensor.name.startswith(VISION_TENSOR_PREFIX)
    ]
    for tensor in tensors:
        writer.add_tensor_info(
            mapped_tensor_name(tensor.name),
            tensor.data.shape,
            tensor.data.dtype,
            tensor.data.nbytes,
            tensor.tensor_type,
        )

    writer.write_header_to_file()
    writer.write_kv_data_to_file()
    writer.write_ti_data_to_file()

    total = sum(tensor.n_bytes for tensor in tensors)
    bar = tqdm(desc="Writing", total=total, unit="byte", unit_scale=True)
    for tensor in tensors:
        writer.write_tensor_data(tensor.data, tensor_endianess=reader.endianess)
        bar.update(tensor.n_bytes)
    writer.close()

    print(f"wrote {destination} with {len(tensors)} tensors")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path, help="Ollama GGUF blob to convert")
    parser.add_argument("destination", type=Path, help="output GGUF path")
    parser.add_argument(
        "--head-count-kv",
        type=int,
        default=4,
        help="full-attention KV head count (default: 4)",
    )
    args = parser.parse_args()

    if not args.source.is_file():
        print(f"error: no such file: {args.source}", file=sys.stderr)
        raise SystemExit(1)
    args.destination.parent.mkdir(parents=True, exist_ok=True)
    convert(args.source, args.destination, args.head_count_kv)


if __name__ == "__main__":
    main()
