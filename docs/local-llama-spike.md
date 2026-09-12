# Local llama.cpp Spike

Status: verified runtime spike (Task 1)

Verified on 2026-09-11 on Apple M1, 16 GB RAM, macOS 26.6.2, using the
pinned prebuilt macOS arm64 release. Reproduced by `scripts/fetch-llama.sh`,
which stages `Vendor/llama` (gitignored; never committed).

## Pinned release

- Release tag: `b10636`
- Asset: `llama-b10636-bin-macos-arm64.tar.gz`
- Tarball SHA-256: `d3b97acc7e617cfa19a7d33fd0c63ea03a6c188aa79ee37e861bc19322264dc9`
- `llama-server --version`:

  ```
  version: 0.3.0-dev (build 10636, commit 4d19b2876)
  built with AppleClang 21.0.0.21000101 for Darwin arm64
  ```

The tag was still available, so no version substitution was needed. The
digest is recorded in `scripts/llama-release.sha256` and the fetch script
refuses to stage a tarball whose digest does not match.

## Dylib resolution

No `install_name_tool` fixups were required. All `@rpath/...` dependencies
resolve from the extracted folder:

```
$ otool -L Vendor/llama/llama-server | head -n 12
Vendor/llama/llama-server:
	@rpath/libllama-server-impl.dylib (compatibility version 0.0.0, current version 0.0.0)
	@rpath/libllama-common.0.dylib (compatibility version 0.0.0, current version 0.0.0)
	@rpath/libmtmd.0.dylib (compatibility version 0.0.0, current version 0.0.0)
	@rpath/libllama.0.dylib (compatibility version 0.0.0, current version 0.0.0)
	@rpath/libggml.0.dylib (compatibility version 0.0.0, current version 0.22.0)
	@rpath/libggml-cpu.0.dylib (compatibility version 0.0.0, current version 0.22.0)
	@rpath/libggml-blas.0.dylib (compatibility version 0.0.0, current version 0.22.0)
	@rpath/libggml-metal.0.dylib (compatibility version 0.0.0, current version 0.22.0)
	@rpath/libggml-rpc.0.dylib (compatibility version 0.0.0, current version 0.22.0)
	@rpath/libggml-base.0.dylib (compatibility version 0.0.0, current version 0.22.0)
```

The binary declares `LC_RPATH = @loader_path`, every referenced dylib is
present next to the binary, and `Vendor/llama/llama-server --version`
exits 0. The vendored folder can be moved as a unit: the paths are
relative to the executable, not to an absolute build directory.

## HTTP behavior

Server started as:

```sh
Vendor/llama/llama-server -m <model> --host 127.0.0.1 --port 18080 -ngl 99 -c 4096 >/tmp/llama-server.log 2>&1 &
```

### `/health`

Ready response, exact body (no trailing newline):

```json
{"status":"ok"}
```

A plain 2xx check is sufficient for readiness.

### `/props`

Top-level keys observed with this build:

```
default_generation_settings, total_slots, model_alias, model_ftype,
model_path, modalities, media_marker, endpoint_slots, endpoint_props,
endpoint_metrics, ui, ui_settings, chat_template, chat_template_caps,
bos_token, eos_token, build_info, is_sleeping, cors_proxy_enabled
```

Shape (elided where large):

```json
{
  "default_generation_settings": {
    "params": { "temperature": 0.8, "...": "..." },
    "n_ctx": 4096
  },
  "total_slots": 4,
  "model_alias": "/tmp/qwen2.5-0.5b-q4.gguf",
  "model_ftype": "Q4_K - Medium",
  "model_path": "/tmp/qwen2.5-0.5b-q4.gguf",
  "build_info": "b10636-4d19b2876",
  "is_sleeping": false
}
```

**Context-length JSON path: `default_generation_settings.n_ctx`.** There is
no top-level `n_ctx` key in this build. With `-c 4096` the value was
`4096`. This matches the `URLSessionHealthProbe.contextLength(at:)` parser
in the plan (Task 7), so no plan change is required.

### Streaming chat completions

`POST /v1/chat/completions` with `"stream":true` returns `data: {...}`
lines separated by blank lines and terminated by `data: [DONE]`. Verbatim
sample of one content chunk (with its preceding and following blank line):

```
data: {"choices":[{"finish_reason":null,"index":0,"delta":{"content":"Hello"}}],"created":1789178636,"id":"chatcmpl-cqZk0PhtKUDUB0NcuUJQ3SM7ae3xUp2Y","model":"/tmp/qwen2.5-0.5b-q4.gguf","system_fingerprint":"b10636-4d19b2876","object":"chat.completion.chunk"}

```

The stream ended with a final chunk carrying
`"finish_reason":"stop","delta":{}` plus a `timings` object, then:

```
data: [DONE]
```

Note: the response `model` field echoes the loaded model path, not the
`model` string sent in the request body. Clients must not depend on the
request `model` name being echoed back.

### Web UI flag

`--no-webui` exists and is the flag that disables the web UI:

```
$ Vendor/llama/llama-server --help | grep -i webui
--ui-config, --webui-config JSON        JSON that provides default UI settings (overrides UI defaults)
--ui-config-file, --webui-config-file PATH
--ui-mcp-proxy, --webui-mcp-proxy, --no-ui-mcp-proxy, --no-webui-mcp-proxy
--ui,  --webui, --no-ui, --no-webui     whether to enable the Web UI (default: enabled)
```

Confirmed behaviorally: with `--no-webui`, `GET /` returns HTTP 404 with
`{"error":{"message":"File Not Found","type":"not_found_error","code":404}}`.
`--no-ui` is an alias. This matches the plan's Global Constraints flags
(`--no-webui`), so no plan change is required.

## Models

### Ollama blob (failed)

The only locally available blob was Ollama's
`huihui_ai/qwen3.5-abliterated:4b`:

```
/Users/lecktang/.ollama/models/blobs/sha256-460a1ec4580a90414bd43796cd71e845b063a0f565449a9cdf6f0397f843c37e
```

It failed to load on b10636:

```
E llama_model_load: error loading model: error loading model hyperparameters:
  key qwen35.rope.dimension_sections has wrong array length; expected 4, got 3
E llama_model_load_from_file_impl: failed to load model
```

This is an architecture-support gap in the pinned build, not a corrupt
file. Models whose GGUF metadata declares the `qwen35` architecture must
not be offered with this pinned runtime.

### Fallback spike model (working)

```
/tmp/qwen2.5-0.5b-q4.gguf
SHA-256: 74a4da8c9fdbcd15bd1f6d01d621410d31c6fc00986f5eb687824e7b93d7a9db
```

Downloaded from
`https://huggingface.co/Qwen/Qwen2.5-0.5B-Instruct-GGUF/resolve/main/qwen2.5-0.5b-instruct-q4_k_m.gguf`
only to complete this spike; it is not vendored or committed. The server
loaded it, reported ready on `/health`, and streamed a chat completion.

## Reproduction

```sh
./scripts/fetch-llama.sh
Vendor/llama/llama-server --version
Vendor/llama/llama-server -m /tmp/qwen2.5-0.5b-q4.gguf \
  --host 127.0.0.1 --port 18080 -ngl 99 -c 4096
# then, from another shell:
curl -s http://127.0.0.1:18080/health
curl -s http://127.0.0.1:18080/props
```

## Update 2026-09-11: qwen3.5 support

The runtime pin moved to `b10919` so the `qwen35` architecture loads. Ollama's
qwen3.5 GGUF dialect still differs from upstream in metadata and tensor naming;
`scripts/import-qwen35-ollama.py` converts it in place. See
`docs/qwen35-ollama-import.md`. The bundled `qwen3.5-abliterated-4b` catalog
entry is a local (`isLocal: true`) model produced by that script; it loads and
streams on `b10919`, and replies strip a leading ` thinking` reasoning block.
