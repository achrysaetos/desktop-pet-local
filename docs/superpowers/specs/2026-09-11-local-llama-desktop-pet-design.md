# Desktop Pet Local — llama.cpp Design

**Date:** 2026-09-11
**Status:** Approved design, pending written-spec review
**Topic:** A separate, minimal, clean app target that replaces the Codex app-server with an app-managed local llama.cpp server.

## 1. Goal

Build a second macOS app target, `DesktopPetLocal`, that provides local-model chat with the existing VRM pet renderer. It removes the Codex protocol, Live Voice, approvals, and task discovery, and replaces them with an OpenAI-compatible HTTP/SSE client talking to an app-supervised `llama-server` process. The existing `DesktopPet` target is not modified.

The result should be a clean foundation: small files, one clear responsibility per service, testable seams, and no legacy concepts.

## 2. Scope

### In scope (V1)

- Text chat with token streaming (composer, streaming reply, stop, retry).
- Multiple conversations persisted locally.
- VRM character pet with semantic reactions, reusing the current renderer.
- Status-item menu, preferences, model manager with in-app model downloads.
- Bundled `llama-server` runtime and an app-managed server lifecycle.

### Out of scope (V1)

- Voice input/output (the entire Live Voice subsystem).
- Tool use, shell/file access, approvals, attention panel.
- Codex interop, task/folder discovery, recent-thread lists, model/reviewer overrides.
- Provider auth, sandbox policy, remote endpoints.
- Custom sampling controls, multi-model concurrent serving, fine-tuning UI.
- Sandboxed distribution (same unsigned-local-build posture as the current app).

## 3. Decisions

| Decision | Choice | Rationale |
| --- | --- | --- |
| Success definition | Clean foundation | Architecture quality first; features can grow later. |
| Codebase shape | Approach A: one new target, service-per-file | Minimum architecture with clean seams; no package ceremony until the code earns it. |
| Model hosting | App-managed `llama-server` child process | App owns lifecycle, health, and shutdown; HTTP/SSE keeps app code thin. |
| Runtime provisioning | Bundle binary; manage model downloads in-app | No user prerequisites; catalog and verification live in the app. |
| Home | New target `DesktopPetLocal` in this repo | Old target untouched; shared repo gate and asset pipeline. |
| Renderer reuse | Reuse `Character/` as-is (renderer + assets + bridge files) | The renderer is already modular and clean; no second renderer to maintain. |
| Character panel | Fork and trim `CharacterPanel.swift` | The original conforms to the voice layer's `VoiceMediaViewMounting`; V1 has no voice. |
| Test framework | Swift Testing for the new target | Greenfield code; less boilerplate and parallel execution. Old target keeps XCTest. |
| Auto-restart | None in V1 | Predictable; nothing is lost because messages persist before send. |

## 4. Architecture

### 4.1 Target layout

All new sources live under `DesktopPetLocal/`:

```text
App/
  LocalPetApp.swift              @main, AppDelegate, composition root, termination
  AppPreferences.swift           UserDefaults: selected model/conversation, keep-latest-reply
Llama/
  LlamaServer.swift              actor: spawn/stop/restart/health/state stream/pid file
  LlamaServerConfiguration.swift binary discovery, port allocation, launch arguments
Chat/
  ChatTypes.swift                ChatMessage, ChatRole, ChatEvent, ChatRequest
  ChatEngine.swift               ChatEngine protocol + OpenAIChatEngine SSE client
  ChatContext.swift              history -> wire messages with context-budget truncation
  Conversation.swift             conversation model and title derivation
  ConversationStore.swift        JSON-per-conversation persistence (atomic writes)
  ChatSession.swift              @MainActor app brain: send/stop/stream/select/delete
Model/
  ModelCatalog.swift             pinned catalog: name, URL, SHA-256, size, context
  ModelInstaller.swift           download/verify/delete with progress
  ModelStore.swift               Application Support paths, InstalledModel listing/validation
Character/
  CharacterController.swift      panels, placement, status item, recovery, character actions
  LocalCharacterAdapter.swift    chat state -> CharacterSnapshot/events
  CharacterPanel.swift           trimmed fork of the old panel (no voice mounting)
UI/
  ChatPanelController.swift      floating panel anchored to the character, mirrored layout
  ChatView.swift                 messages, composer, status
  MenuController.swift           snapshot-driven NSMenu
  ModelManagerView.swift         download/manage models window
```

### 4.2 Interfaces

Two seams carry the architecture:

```swift
protocol ChatEngine: Sendable {
    func stream(_ request: ChatRequest) -> AsyncThrowingStream<ChatEvent, Error>
}

enum ChatEvent: Equatable, Sendable {
    case delta(String)
    case completed
}

actor LlamaServer {
    enum State: Equatable, Sendable {
        case stopped
        case starting
        case ready(baseURL: URL, contextLength: Int)
        case failed(String)
        case stopping
    }

    var states: AsyncStream<State> { get }
    @discardableResult
    func ensureRunning(model: InstalledModel) async throws -> URL // ready base URL
    func stop() async
}
```

`OpenAIChatEngine` talks `POST /v1/chat/completions` with `stream: true`, parses SSE `data:` lines, and yields `.delta` events. `LlamaServer` spawns the bundled binary with `-m <path> --host 127.0.0.1 --port <port> -c <context> -ngl 99`, polls health, and reads context length from the server's properties endpoint.

### 4.3 State ownership

- `ChatSession` (MainActor, `ObservableObject`) is the only mutable app brain: active conversation, messages, streaming buffer, busy/error state, server status. Target size ~300 lines. It has no generations, epochs, overrides, ownership tracking, request resolution, or health ladder.
- `LlamaServer` (actor) solely owns process life and readiness. It publishes state and never touches UI or conversations.
- `ConversationStore` is the only code that reads or writes conversation files.
- `ModelInstaller` is the only code that writes model files; `ModelStore` the only code that resolves their paths.
- `CharacterController` owns windows and forwards chat state into the existing v3 character protocol. It never talks to the engine.
- `ChatPanelController` is the only UI component that depends on the concrete `ChatSession` type.

### 4.4 Reused and removed code

Reused unchanged by explicit file references into the new target:

- `CharacterProtocol.swift`, `CharacterCommandQueue.swift`, `CharacterWebViewHost.swift`,
  `CharacterRecoveryStateMachine.swift`, `CharacterRuntimeAssetScheme.swift`,
  `CharacterInteraction.swift`, `CharacterPlacement.swift`, `CharacterPreferences.swift`.
- The entire renderer build pipeline: `Character/scripts/build-xcode-resources.sh`,
  `Character/Embedded/`, `asset-manifest.json`, VRM/VRMA assets, and generated catalog.

Forked and trimmed:

- `CharacterPanel.swift`: copy into `DesktopPetLocal/Character/`, remove the
  `VoiceMediaViewMounting` conformance and the voice-media mount/unmount code. Keep the
  panel, the native fallback view, and the interaction hit-region geometry.

Not reused (rewritten smaller):

- Character state adapter (~120 lines) and character/window controller (~300 lines),
  because the old versions are coupled to `PetPresentationState`/`PetSession`/Live Voice.
- Menu controller (~250 lines) and chat UI (~350 lines).

Dropped entirely:

- Bridge: `CodexAppServer`, `ProcessRPCTransport`, `RPCTransport`, `Subprocess`, `CodexLaunchPolicy`.
- Protocol: `CodexModels`, `CodexRealtimeModels`, `CodexRequestFactory`, `JSONValue`, `RPCMessage`, `MCPFormDescriptor`, `ServerRequestAnswer`.
- Voice: `LiveVoiceCoordinator`, `VoiceWebViewHost`, `LiveVoiceModels`, `VoiceResources/Voice/*`, voice tests.
- Session/UI: `PetSession`, `PetPreferences`, `PetPresentationState`, `AttentionPanel*`, `PendingRequestCard`, `DesktopPetMenuController`, `Conversation*` (all of it), `PetSurfaceMetrics`.
- Old tests remain with the old target and do not run for the new target.

Removal budget (production lines):

| Area | Old target | New target |
| --- | --- | --- |
| Codex bridge/protocol/session | ~7.0k | 0 |
| Voice | ~3.4k | 0 |
| Approvals/attention | ~1.0k | 0 |
| Chat/conversation UI + menu | ~3.5k | ~0.9k new |
| Character native | ~3.8k | ~0.4k new + ~2.9k reused |
| Server/model/chat core (new) | 0 | ~1.3k |
| **Production total** | **~16.1k** | **~5.5k (about 65% smaller)** |
| Tests | ~27.4k | ~2.5–3k |

### 4.5 Xcode integration

- The new target uses a file-system-synchronized group for `DesktopPetLocal/`.
- Shared character files are added as explicit `PBXFileReference`/`PBXBuildFile` entries in
  the new target's Sources phase (same pattern the old project uses for the two voice files).
- Build phases for the new target: Sources, Frameworks, Resources, Copy Llama Runtime,
  Build Character Resources (same script as the old target).
- `scripts/fetch-llama.sh` downloads the pinned llama.cpp arm64 tarball, verifies its
  SHA-256, and stages `llama-server` plus dylibs into gitignored `Vendor/llama/`. Development
  setup runs it once, mirroring the existing `cd Character && npm ci` step. Builds stay
  offline; if `Vendor/llama/` is missing, the Copy phase fails with the recovery command.
- New scheme `DesktopPetLocal`; new `scripts/check-local` runs its unit tests and a Debug
  build. It joins `scripts/check` after the target is stable.

## 5. Runtime flows

### 5.1 Startup and server lifecycle

1. `LocalPetApp` builds preferences, stores, catalog, installer, `LlamaServer`,
   `ConversationStore`, `ChatSession`, then `CharacterController` and UI.
2. If no model is installed or the selected file is missing, `ChatSession` state becomes
   `needsModel`; the composer is disabled and the menu points to Model Manager. No server starts.
3. Otherwise `LlamaServer.ensureRunning(model)`:
   - Allocate a free localhost port (bind port 0, close, pass to the server; retry up to 3 times on conflict).
   - Check the pid file for an orphaned server from a previous crash; if the pid is alive and its
     command line contains our bundled server path, terminate it before starting.
   - Spawn the bundled binary with `-m`, `--host 127.0.0.1`, `--port`, `-c <context from catalog>`, `-ngl 99`.
   - Drain stdout/stderr into a bounded ring buffer (256 KiB) for diagnostics.
   - Poll the health endpoint until ready (90 s cap), aborting early if the process exits.
   - Read the served context length from the properties endpoint; fall back to the catalog value.
4. `ChatSession` loads the selected conversation from disk or creates an empty one.
5. On quit, SIGTERM the server, then SIGKILL after a grace period, and remove the pid file.
6. Model switch: stop the server, start with the new model. If the start fails, revert the
   selection to the previous model and surface the failure.

### 5.2 Chat turn and character mapping

1. Send appends the user message to the conversation and persists it **before** starting the request.
2. `ChatContext` builds the wire message list: a short fixed system prompt ("You are a friendly
   desktop pet assistant. Keep replies concise."), then history trimmed to
   `contextLength - outputReserve - margin` using a conservative token estimate
   (characters / 3.5). Oldest whole turns are dropped first; the latest user turn is always
   kept. An input that alone exceeds the budget is rejected with an explicit message.
3. `ChatEngine.stream` sends the request with `stream: true`, `max_tokens` 1024, and a default
   temperature of 0.7, and yields deltas.
4. `ChatSession` creates the assistant message on the first delta, updates it in place while
   streaming, finalizes and persists it on completion, and marks it failed on error.
5. Stop cancels the streaming task and finalizes the partial reply.
6. Character mapping is derived from `ChatSession` state each update:
   `idle -> ready`, request in flight -> `working`, streaming -> `working + isStreaming`.
   Completion and failure emit `turnCompleted` / `turnFailed` one-shot events. Conversation
   switches bump the context epoch and clear dedupe state, mirroring the existing adapter's rules.

### 5.3 Model download

1. Model Manager lists catalog entries with name, quantization, size, and status
   (not installed / downloading with progress / installed).
2. Download streams to a temporary file with progress updates; verifies SHA-256; atomically
   moves the file into the models directory; updates the installed list.
3. A disk-space check runs before starting (file size plus a margin). One download at a time.
4. Cancel or failure removes the partial file and surfaces a retryable error.
5. Choosing an installed model updates the selection and triggers a server restart if needed.

### 5.4 Conversations

1. Storage: one JSON file per conversation under
   `~/Library/Application Support/DesktopPetLocal/conversations/<uuid>.json`, written with
   `Data.write(options: .atomic)`.
2. There is no separate index. Startup scans the directory, skips undecodable files with a
   diagnostic, and orders conversations by `updatedAt`.
3. Deleting the active conversation selects the most recent remaining conversation, or creates
   a new one when none remain.
4. Titles derive from the first user message (normalized to one line, capped at 60 characters);
   an untitled conversation shows as "New Conversation".
5. During streaming, the assistant message is persisted on completion only. A crash mid-stream
   keeps the user message and loses the partial reply.

### 5.5 Menus and preferences

Menu:

- Open Conversation.
- Chat: New Conversation, Recent Conversations (dynamic), Delete Current Conversation.
- Model: installed models (checkmarks), Download Models…, Restart Server, Stop Server.
- Character: Avatar (Female/Male), Size (S/M/L), Click Through, Pause Animations,
  Reduce Motion, Dancing, Reset Position, Retry Character (conditional).
- Status: server state, selected model, Copy Diagnostics.
- Quit.

Preferences (`UserDefaults`, new bundle ID `com.lecktang.DesktopPetLocal`):

- Selected model ID, selected conversation ID, keep-latest-reply-visible.
- The existing `CharacterPreferences` blob, reused unchanged in the new defaults domain.
- Click Through, Pause Animations, and Reduce Motion still reset to defaults each launch.

## 6. Failure handling

- **Server binary missing or unlaunchable:** `failed` with the stderr tail and the recovery
  command; chat stays open but sending is disabled; menu offers diagnostics and restart.
- **Server exits during the session:** state `failed`; the in-flight reply fails; one-click
  Restart Server; no automatic restart.
- **Port conflict:** up to 3 allocation retries, then `failed`.
- **Slow model load:** visible `starting` state with a Stop Server action; 90 s timeout.
- **Missing or corrupt selected model:** fall back to `needsModel`; never crash.
- **Stream error mid-reply:** assistant message marked failed with a short reason; Retry
  resends the last user turn.
- **Quit mid-stream or mid-download:** cancel tasks, terminate the server, remove partial
  downloads; the user message is already persisted.
- **Malformed SSE:** line-buffered parsing with a 1 MiB cap, then a stream error.
- **Corrupt conversation file:** skipped with a diagnostic; never overwritten or deleted.

## 7. Model catalog

A small pinned catalog ships as a JSON resource. Candidate entries for an M1/16 GB machine:

- A 4B-class instruct model at Q4_K_M (~2.5 GB) as the default.
- A 3B-class instruct model at Q4_K_M (~2.0 GB) as a lighter option.
- A 1.5–2B-class instruct model at Q4_K_M (~1.1 GB) for maximum speed.

Exact models, download URLs, SHA-256 values, license notes, and default context sizes are
pinned during implementation; the catalog is data-only, so updates require no code changes.
Each entry carries: display name, file name, URL, SHA-256, byte size, default context length,
and a minimum-memory note.

## 8. Testing

Unit seams (all runnable without an app host):

- `ChatEngine`: scripted byte-stream transport; SSE parsing, delta assembly, completion,
  HTTP/stream errors, cancellation, malformed and oversized frames.
- `ChatContext`: budget math, oldest-turn dropping, system and latest kept, oversize rejection,
  Unicode handling.
- `ConversationStore`: round-trip, atomic write, corrupt-file skip, delete/selection fallback,
  title derivation.
- `LlamaServer`: injected launcher, health prober, and port allocator; launch arguments,
  readiness timeout, early death, port retries, pid-file orphan cleanup, state ordering.
- `ModelInstaller`: injected downloader and hasher; success, checksum mismatch, cancel cleanup,
  disk-space rejection.
- `LocalCharacterAdapter`: chat state to snapshot/event mapping; context epoch on conversation change.
- `ChatSession`: scripted engine plus in-memory store; send/stop/failure/retry state machine
  and persist-before-send ordering.

Phase 0 spike, executed before the app is built. Spike outputs must be recorded:

1. The pinned llama.cpp arm64 tarball's `llama-server` and dylibs run from an app-bundle-like
   folder without rpath or install-name changes.
2. The health and properties endpoints return the shapes the design assumes.
3. `/v1/chat/completions` streams SSE correctly from a small GGUF on this machine.
4. The flag that disables the web UI, and the exact launch arguments that work.
5. The bundled binary launches on Apple silicon with Metal and produces first token output.

Verification loop:

- `scripts/check-local` builds the new target and runs its unit tests.
- A manual smoke checklist covers bundled binary launch, end-to-end model download, chat and
  stop, kill-server-then-restart, click-through, character reactions, and no orphan process
  after quit.

Not tested: character renderer internals and reused bridge files (covered by the old suite),
plus appearance and animation quality.

## 9. Non-goals and future work

- Voice can return later as a separate subsystem without touching chat or character boundaries.
- Tools/approvals can be added behind `ChatEngine` by extending `ChatEvent` and adding a
  confirmation UI; the current design keeps that seam open.
- Local Swift package extraction (Approach B) is a possible later refactor if the target grows.
- Auto-restart and server health backoff can be added if manual restart proves annoying.

## 10. Success criteria

- The new target builds and runs while the old target and its tests are untouched.
- With a downloaded model, the app can chat offline end-to-end with streaming and the pet
  reacting to working/completed/failed states.
- Conversations survive relaunch; selecting and deleting conversations works.
- The server lifecycle is clean: no orphaned process after quit or after killing the app.
- Model download verifies SHA-256 and handles cancel, failure, and disk-space limits.
- New production code is at most ~6k lines including reused character files, and the new test
  suite is at most ~3k lines.
- The three spike unknowns are resolved with recorded evidence before implementation.

## 11. Risks

- **Bundled dylib resolution:** prebuilt llama.cpp binaries can reference dylibs by absolute
  build paths. The spike must prove in-place resolution; mitigation is fixing install names
  with `install_name_tool` in `scripts/fetch-llama.sh`, or a locally built static binary.
- **Model download URLs and licenses:** pins and license notes are verified at implementation;
  a dead URL breaks new installs, so the catalog should prefer stable release URLs.
- **16 GB memory headroom:** a 4B Q4 model plus 8k context fits comfortably; the catalog should
  not offer models that exceed available memory without a warning.
- **Old target drift:** shared character files may change under the old app later; new-target
  tests must compile the shared files so drift surfaces at build time.
