# Importing an Ollama Qwen3.5 model

The pinned llama.cpp runtime (`b10919` or newer) supports the `qwen35`
architecture, but Ollama exports the model in a slightly different GGUF dialect:

1. `rope.dimension_sections` has 3 values instead of 4 (M-RoPE padding).
2. `attention.head_count_kv` is a per-layer array; upstream uses the layer-0
   value when building full-attention tensors, which is 0 for the first
   recurrent block.
3. Recurrent blocks name the time-step tensor `ssm_dt`, while upstream expects
   `ssm_dt.bias`.
4. The embedded vision tower (`v.*`) fails the text-only loader's tensor count
   check.

`scripts/import-qwen35-ollama.py` copies the weights unchanged and repairs those
four differences. Run it once:

```sh
python3 -m venv /tmp/ggufenv
/tmp/ggufenv/bin/pip install gguf tqdm

BLOB=$(find "$HOME/.ollama/models/blobs" -type f -size +1G | head -n 1)
MODEL="$HOME/Library/Application Support/DesktopPetLocal/Models/qwen3.5-abliterated-4b.gguf"
/tmp/ggufenv/bin/python scripts/import-qwen35-ollama.py "$BLOB" "$MODEL"
```

Verify the result:

```sh
Vendor/llama/llama-server -m "$MODEL" --host 127.0.0.1 --port 18080 \
  -ngl 99 -c 4096 --no-webui
curl -s http://127.0.0.1:18080/health
```

The catalog entry `qwen3.5-abliterated-4b` in
`DesktopPetLocal/Model/catalog.json` stores the converted file's exact byte
count and SHA-256. If you re-run the conversion, update those two values with:

```sh
stat -f%z "$MODEL"
shasum -a 256 "$MODEL"
```

The app treats `isLocal: true` entries as locally managed: the model manager
shows Use/Delete when the file is present instead of offering a download.
