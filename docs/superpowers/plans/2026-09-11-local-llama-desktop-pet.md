# Desktop Pet Local (llama.cpp) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build a new `DesktopPetLocal` app target that runs local-model chat through an app-managed `llama-server` process, with the existing VRM pet, menus, and persistent conversations — and none of the Codex, voice, or approval machinery.

**Architecture:** One new Xcode app target under `DesktopPetLocal/`. Services with one responsibility each: `LlamaServer` supervises the bundled process, `OpenAIChatEngine` streams SSE from its OpenAI-compatible API, `ConversationStore` persists JSON chats, `ChatSession` is the single MainActor brain, and `LocalCharacterAdapter` maps chat state onto the reused character protocol v3. The old `DesktopPet` target is untouched.

**Tech Stack:** Swift 6, AppKit + SwiftUI (macOS 14+), Foundation, CryptoKit, Swift Testing for new tests, llama.cpp prebuilt `llama-server`, Vite-built VRM renderer reused from `Character/`.

## Global Constraints

- The existing `DesktopPet` target, its sources, its tests, and `scripts/check` must not change.
- New app target name: `DesktopPetLocal`; test target: `DesktopPetLocalTests`; scheme: `DesktopPetLocal`; bundle ID: `com.lecktang.DesktopPetLocal`.
- No third-party Swift dependencies. Allowed: Foundation, AppKit, SwiftUI, Combine, CryptoKit, Darwin.
- No voice, tools, approvals, attention panel, Codex types, or task discovery anywhere in the new target.
- Persistence root: `~/Library/Application Support/DesktopPetLocal/` with `Models/` and `conversations/`.
- Builds must not use the network. `scripts/fetch-llama.sh` is run manually during setup, like `cd Character && npm ci`.
- Pinned llama.cpp release: `b10636`; the tarball SHA-256 is recorded in `scripts/llama-release.sha256`. If the spike picks a different release, update both the script default and that file.
- Server launch arguments: `-m <model> --host 127.0.0.1 --port <port> -c <context> -ngl 99` plus the web-UI disable flag confirmed by the Task 1 spike.
- Chat parameters: `stream: true`, `max_tokens: 1024`, `temperature: 0.7`.
- System prompt: `You are a friendly desktop pet assistant. Keep replies concise.`
- Context estimate: `ceil(utf8Bytes / 3.5)` tokens; output reserve 1024; margin 256.
- SSE line buffer cap: 1 MiB. Server stdout/stderr ring buffer cap: 256 KiB.
- No automatic server restart in V1.
- New tests use Swift Testing (`import Testing`, `@Test`, `#expect`). The old target keeps XCTest.
- Each task ends with a build/test command and a commit. Commit messages use the repo's `feat(local):` / `test(local):` prefix style.

---

### Task 1: Spike the bundled llama.cpp runtime and add the fetch script

**Files:**
- Create: `scripts/fetch-llama.sh`
- Create: `scripts/llama-release.sha256`
- Create: `docs/local-llama-spike.md`
- Modify: `.gitignore` (add `Vendor/`)

**Interfaces:**
- Consumes: nothing.
- Produces: `Vendor/llama/llama-server` plus its dylibs (gitignored, reproducible via the script), `scripts/llama-release.sha256`, and the spike findings that fix the exact server flags used by Task 8's argument builder.

- [ ] **Step 1: Add `Vendor/` to `.gitignore`**

Append one line to `.gitignore`:

```gitignore
Vendor/
```

- [ ] **Step 2: Write `scripts/fetch-llama.sh`**

```sh
#!/bin/sh
set -eu

repo_root=$(CDPATH= cd -P "$(dirname "$0")/.." && pwd)
version="${LLAMA_VERSION:-b10636}"
url="https://github.com/ggml-org/llama.cpp/releases/download/${version}/llama-${version}-bin-macos-arm64.tar.gz"
sha_file="$repo_root/scripts/llama-release.sha256"
vendor="$repo_root/Vendor/llama"
tmp="$repo_root/Vendor/.llama-download"

command -v curl >/dev/null 2>&1 || { echo "error: curl is required" >&2; exit 1; }
command -v tar >/dev/null 2>&1 || { echo "error: tar is required" >&2; exit 1; }

rm -rf "$tmp"
mkdir -p "$tmp"

echo "Downloading $url"
curl -fL --retry 3 --retry-delay 2 -o "$tmp/llama.tar.gz" "$url"

actual=$(shasum -a 256 "$tmp/llama.tar.gz" | awk '{print $1}')
if [ ! -f "$sha_file" ]; then
  echo "No recorded checksum in scripts/llama-release.sha256." >&2
  echo "Create that file with this exact line, then rerun:" >&2
  echo "$actual" >&2
  exit 1
fi
expected=$(tr -d '[:space:]' < "$sha_file")
if [ "$actual" != "$expected" ]; then
  echo "Checksum mismatch for $url" >&2
  echo "expected: $expected" >&2
  echo "actual:   $actual" >&2
  exit 1
fi

tar -xzf "$tmp/llama.tar.gz" -C "$tmp"

server=$(find "$tmp" -type f -name llama-server | head -n 1)
if [ -z "$server" ]; then
  echo "error: llama-server not found in archive" >&2
  exit 1
fi
source_dir=$(dirname "$server")

rm -rf "$vendor"
mkdir -p "$vendor"
cp -R "$source_dir/." "$vendor/"

if ! "$vendor/llama-server" --version >/dev/null 2>&1; then
  echo "error: vendored llama-server failed to execute" >&2
  echo "Inspect dylib references with: otool -L $vendor/llama-server" >&2
  echo "If paths are absolute build paths, fix them with install_name_tool" >&2
  echo "so every referenced dylib resolves next to the binary." >&2
  exit 1
fi

rm -rf "$tmp"
echo "llama.cpp $version staged at Vendor/llama"
```

- [ ] **Step 3: Run the script once to capture the checksum**

Run: `chmod +x scripts/fetch-llama.sh && ./scripts/fetch-llama.sh`
Expected: FAIL with `No recorded checksum in scripts/llama-release.sha256.` and a 64-character hex digest printed on stderr.

- [ ] **Step 4: Record the digest and rerun**

Write the printed digest, with no surrounding whitespace, into `scripts/llama-release.sha256`. Then run: `./scripts/fetch-llama.sh`
Expected: `llama.cpp b10636 staged at Vendor/llama` and exit 0.

If the release no longer exists, choose the current release tag from `https://github.com/ggml-org/llama.cpp/releases`, rerun with `LLAMA_VERSION=<tag> ./scripts/fetch-llama.sh`, record its digest, and update the default version in the script.

- [ ] **Step 5: Verify the binary runs and inspect dylib resolution**

Run:

```sh
Vendor/llama/llama-server --version
otool -L Vendor/llama/llama-server | head -n 20
```

Expected: a version line. Every `@rpath/...` entry must resolve to a dylib that exists in `Vendor/llama/`; if any entry is an absolute path (for example `/Users/runner/work/...`), fix it with `install_name_tool -change <old> @loader_path/<dylib> Vendor/llama/llama-server`, rerun `Vendor/llama/llama-server --version`, and add the exact `install_name_tool` commands to `scripts/fetch-llama.sh` right before the `--version` check.

- [ ] **Step 6: Spike the server against a real model**

Use the Ollama blob already on this machine (it is a GGUF):

```sh
BLOB=$(find "$HOME/.ollama/models/blobs" -type f -size +1G | head -n 1)
echo "$BLOB"
file "$BLOB"
Vendor/llama/llama-server -m "$BLOB" --host 127.0.0.1 --port 18080 -ngl 99 -c 4096 >/tmp/llama-server.log 2>&1 &
SERVER_PID=$!
for i in $(seq 1 120); do curl -sf http://127.0.0.1:18080/health >/dev/null && break; sleep 1; done
curl -s http://127.0.0.1:18080/health
curl -s http://127.0.0.1:18080/props | python3 -m json.tool | head -n 40
curl -N -s -X POST http://127.0.0.1:18080/v1/chat/completions \
  -H 'Content-Type: application/json' \
  -d '{"model":"local","messages":[{"role":"user","content":"Say hi in five words."}],"stream":true,"max_tokens":64}' | head -n 20
Vendor/llama/llama-server --help | grep -i webui || true
kill "$SERVER_PID"
```

If the blob fails to load, download a small fallback model and repeat:

```sh
curl -fL -o /tmp/qwen2.5-0.5b-q4.gguf \
  https://huggingface.co/Qwen/Qwen2.5-0.5B-Instruct-GGUF/resolve/main/qwen2.5-0.5b-instruct-q4_k_m.gguf
```

Expected: `/health` returns a ready status; `/props` returns JSON containing a context length; the chat request emits `data: {...}` lines ending with `data: [DONE]`.

- [ ] **Step 7: Record the spike findings**

Write `docs/local-llama-spike.md` containing: the llama.cpp release tag; the tarball SHA-256; whether dylibs resolved in place or needed `install_name_tool` (with exact commands if any); the exact `/health` and `/props` response shapes; the context-length JSON path; the exact flag that disables the web UI (or a note that the flag does not exist and the web UI is acceptable); the working model path used; and a verbatim sample of one SSE chunk. If the web-UI flag differs from `--no-webui`, update the Global Constraints server flags line in this plan to the confirmed flag.

- [ ] **Step 8: Commit**

```bash
git add .gitignore scripts/fetch-llama.sh scripts/llama-release.sha256 docs/local-llama-spike.md
git commit -m "feat(local): add pinned llama-server fetch script and runtime spike findings"
```

---

### Task 2: Add the DesktopPetLocal Xcode target and test target

**Files:**
- Create: `DesktopPetLocal/App/LocalPetApp.swift`
- Create: `DesktopPetLocalTests/SmokeTests.swift`
- Create: `DesktopPet.xcodeproj/xcshareddata/xcschemes/DesktopPetLocal.xcscheme`
- Modify: `DesktopPet.xcodeproj/project.pbxproj`

**Interfaces:**
- Consumes: `Vendor/llama/` from Task 1 (only needed for the Copy Llama Runtime phase; the smoke test does not launch the server).
- Produces: a building `DesktopPetLocal` target whose file-system-synchronized group automatically picks up every file later tasks add under `DesktopPetLocal/`; a running `DesktopPetLocalTests` target with `@testable import DesktopPetLocal`; explicit membership of eight shared character files (`CharacterProtocol`, `CharacterCommandQueue`, `CharacterWebViewHost`, `CharacterRecoveryStateMachine`, `CharacterRuntimeAssetScheme`, `CharacterInteraction`, `CharacterPlacement`, `CharacterPreferences`).

- [ ] **Step 1: Create the minimal app entry**

`DesktopPetLocal/App/LocalPetApp.swift`:

```swift
import AppKit
import SwiftUI

@main
struct LocalPetApp: App {
    @NSApplicationDelegateAdaptor(LocalPetAppDelegate.self) private var appDelegate

    var body: some Scene {
        Settings {
            EmptyView()
        }
        .commands {
            CommandGroup(replacing: .appSettings) {}
        }
    }
}

@MainActor
final class LocalPetAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.accessory)
    }
}
```

- [ ] **Step 2: Create the smoke test**

`DesktopPetLocalTests/SmokeTests.swift`:

```swift
import Testing
@testable import DesktopPetLocal

@Test func sharedCharacterProtocolIsCompiledIntoTheNewTarget() {
    #expect(CharacterProtocol.version == 3)
}
```

- [ ] **Step 3: Add the new sections to `project.pbxproj`**

Use these identifiers consistently:

- `F10000000000000000000002` = `DesktopPetLocal.app` product
- `F10000000000000000000003` = `DesktopPetLocalTests.xctest` product
- `F10000000000000000000004` = `DesktopPetLocal` synchronized group
- `F10000000000000000000005` = `DesktopPetLocalTests` synchronized group
- `F10000000000000000000010` = app target, `F10000000000000000000020` = test target
- `F10000000000000000000011`/`12`/`13` = app Frameworks/Sources/Resources, `F10000000000000000000014`/`15`/`16` = test phases
- `F10000000000000000000017` = Copy Llama Runtime, `F10000000000000000000018` = Build Character Resources
- `F10000000000000000000021` = container proxy, `F10000000000000000000022` = test dependency
- `F10000000000000000000030`/`31`/`32` = configuration lists, `F10000000000000000000040`–`45` = build configurations
- `F10000000000000000000051`–`58` = shared character file references (in order: CharacterProtocol, CharacterCommandQueue, CharacterWebViewHost, CharacterRecoveryStateMachine, CharacterRuntimeAssetScheme, CharacterInteraction, CharacterPlacement, CharacterPreferences)
- `F10000000000000000000061`–`68` = the matching Sources build files

Insert into `/* Begin PBXBuildFile section */`:

```text
		F10000000000000000000061 /* CharacterProtocol.swift in Sources */ = {isa = PBXBuildFile; fileRef = F10000000000000000000051 /* CharacterProtocol.swift */; };
		F10000000000000000000062 /* CharacterCommandQueue.swift in Sources */ = {isa = PBXBuildFile; fileRef = F10000000000000000000052 /* CharacterCommandQueue.swift */; };
		F10000000000000000000063 /* CharacterWebViewHost.swift in Sources */ = {isa = PBXBuildFile; fileRef = F10000000000000000000053 /* CharacterWebViewHost.swift */; };
		F10000000000000000000064 /* CharacterRecoveryStateMachine.swift in Sources */ = {isa = PBXBuildFile; fileRef = F10000000000000000000054 /* CharacterRecoveryStateMachine.swift */; };
		F10000000000000000000065 /* CharacterRuntimeAssetScheme.swift in Sources */ = {isa = PBXBuildFile; fileRef = F10000000000000000000055 /* CharacterRuntimeAssetScheme.swift */; };
		F10000000000000000000066 /* CharacterInteraction.swift in Sources */ = {isa = PBXBuildFile; fileRef = F10000000000000000000056 /* CharacterInteraction.swift */; };
		F10000000000000000000067 /* CharacterPlacement.swift in Sources */ = {isa = PBXBuildFile; fileRef = F10000000000000000000057 /* CharacterPlacement.swift */; };
		F10000000000000000000068 /* CharacterPreferences.swift in Sources */ = {isa = PBXBuildFile; fileRef = F10000000000000000000058 /* CharacterPreferences.swift */; };
```

Insert into `/* Begin PBXContainerItemProxy section */`:

```text
		F10000000000000000000021 /* PBXContainerItemProxy */ = {
			isa = PBXContainerItemProxy;
			containerPortal = F00000000000000000000001 /* Project object */;
			proxyType = 1;
			remoteGlobalIDString = F10000000000000000000010;
			remoteInfo = DesktopPetLocal;
		};
```

Insert into `/* Begin PBXFileReference section */`:

```text
		F10000000000000000000002 /* DesktopPetLocal.app */ = {isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = DesktopPetLocal.app; sourceTree = BUILT_PRODUCTS_DIR; };
		F10000000000000000000003 /* DesktopPetLocalTests.xctest */ = {isa = PBXFileReference; explicitFileType = wrapper.cfbundle; includeInIndex = 0; path = DesktopPetLocalTests.xctest; sourceTree = BUILT_PRODUCTS_DIR; };
		F10000000000000000000051 /* CharacterProtocol.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = DesktopPet/Character/CharacterProtocol.swift; sourceTree = SOURCE_ROOT; };
		F10000000000000000000052 /* CharacterCommandQueue.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = DesktopPet/Character/CharacterCommandQueue.swift; sourceTree = SOURCE_ROOT; };
		F10000000000000000000053 /* CharacterWebViewHost.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = DesktopPet/Character/CharacterWebViewHost.swift; sourceTree = SOURCE_ROOT; };
		F10000000000000000000054 /* CharacterRecoveryStateMachine.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = DesktopPet/Character/CharacterRecoveryStateMachine.swift; sourceTree = SOURCE_ROOT; };
		F10000000000000000000055 /* CharacterRuntimeAssetScheme.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = DesktopPet/Character/CharacterRuntimeAssetScheme.swift; sourceTree = SOURCE_ROOT; };
		F10000000000000000000056 /* CharacterInteraction.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = DesktopPet/Character/CharacterInteraction.swift; sourceTree = SOURCE_ROOT; };
		F10000000000000000000057 /* CharacterPlacement.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = DesktopPet/Character/CharacterPlacement.swift; sourceTree = SOURCE_ROOT; };
		F10000000000000000000058 /* CharacterPreferences.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = DesktopPet/Character/CharacterPreferences.swift; sourceTree = SOURCE_ROOT; };
```

Insert into `/* Begin PBXFileSystemSynchronizedRootGroup section */`:

```text
		F10000000000000000000004 /* DesktopPetLocal */ = {
			isa = PBXFileSystemSynchronizedRootGroup;
			path = DesktopPetLocal;
			sourceTree = "<group>";
		};
		F10000000000000000000005 /* DesktopPetLocalTests */ = {
			isa = PBXFileSystemSynchronizedRootGroup;
			path = DesktopPetLocalTests;
			sourceTree = "<group>";
		};
```

Insert into `/* Begin PBXFrameworksBuildPhase section */`:

```text
		F10000000000000000000011 /* Frameworks */ = {isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0; };
		F10000000000000000000014 /* Frameworks */ = {isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0; };
```

In `/* Begin PBXGroup section */`, add `F10000000000000000000004`, `F10000000000000000000005` to the main group's `children` (before `F00000000000000000000007 /* Products */`), and add `F10000000000000000000002`, `F10000000000000000000003` to the Products group's `children`.

Insert into `/* Begin PBXNativeTarget section */`:

```text
		F10000000000000000000010 /* DesktopPetLocal */ = {
			isa = PBXNativeTarget;
			buildConfigurationList = F10000000000000000000031 /* Build configuration list for PBXNativeTarget "DesktopPetLocal" */;
			buildPhases = (
				F10000000000000000000012 /* Sources */,
				F10000000000000000000011 /* Frameworks */,
				F10000000000000000000013 /* Resources */,
				F10000000000000000000017 /* Copy Llama Runtime */,
				F10000000000000000000018 /* Build Character Resources */,
			);
			buildRules = (
			);
			dependencies = (
			);
			fileSystemSynchronizedGroups = (
				F10000000000000000000004 /* DesktopPetLocal */,
			);
			name = DesktopPetLocal;
			packageProductDependencies = (
			);
			productName = DesktopPetLocal;
			productReference = F10000000000000000000002 /* DesktopPetLocal.app */;
			productType = "com.apple.product-type.application";
		};
		F10000000000000000000020 /* DesktopPetLocalTests */ = {
			isa = PBXNativeTarget;
			buildConfigurationList = F10000000000000000000032 /* Build configuration list for PBXNativeTarget "DesktopPetLocalTests" */;
			buildPhases = (
				F10000000000000000000015 /* Sources */,
				F10000000000000000000014 /* Frameworks */,
				F10000000000000000000016 /* Resources */,
			);
			buildRules = (
			);
			dependencies = (
				F10000000000000000000022 /* PBXTargetDependency */,
			);
			fileSystemSynchronizedGroups = (
				F10000000000000000000005 /* DesktopPetLocalTests */,
			);
			name = DesktopPetLocalTests;
			packageProductDependencies = (
			);
			productName = DesktopPetLocalTests;
			productReference = F10000000000000000000003 /* DesktopPetLocalTests.xctest */;
			productType = "com.apple.product-type.bundle.unit-test";
		};
```

In `/* Begin PBXProject section */`, add to `targets`: `F10000000000000000000010 /* DesktopPetLocal */, F10000000000000000000020 /* DesktopPetLocalTests */,`. Add to `TargetAttributes`:

```text
					F10000000000000000000010 = {
						CreatedOnToolsVersion = 26.6;
					};
					F10000000000000000000020 = {
						CreatedOnToolsVersion = 26.6;
						TestTargetID = F10000000000000000000010;
					};
```

Insert into `/* Begin PBXResourcesBuildPhase section */`:

```text
		F10000000000000000000013 /* Resources */ = {isa = PBXResourcesBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0; };
		F10000000000000000000016 /* Resources */ = {isa = PBXResourcesBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0; };
```

Insert into `/* Begin PBXShellScriptBuildPhase section */`:

```text
		F10000000000000000000017 /* Copy Llama Runtime */ = {
			isa = PBXShellScriptBuildPhase;
			alwaysOutOfDate = 1;
			buildActionMask = 2147483647;
			files = (
			);
			inputFileListPaths = (
			);
			inputPaths = (
			);
			name = "Copy Llama Runtime";
			outputFileListPaths = (
			);
			outputPaths = (
			);
			runOnlyForDeploymentPostprocessing = 0;
			shellPath = /bin/bash;
			shellScript = "set -eu\nsrc=\"${SRCROOT}/Vendor/llama\"\ndst=\"${TARGET_BUILD_DIR}/${UNLOCALIZED_RESOURCES_FOLDER_PATH}/Llama\"\nif [ ! -x \"$src/llama-server\" ]; then\n  echo \"error: llama runtime missing. Run: ./scripts/fetch-llama.sh\" >&2\n  exit 1\nfi\nrm -rf \"$dst\"\nmkdir -p \"$dst\"\ncp -R \"$src/.\" \"$dst/\"\n";
			showEnvVarsInLog = 0;
		};
		F10000000000000000000018 /* Build Character Resources */ = {
			isa = PBXShellScriptBuildPhase;
			alwaysOutOfDate = 0;
			buildActionMask = 2147483647;
			files = (
			);
			inputFileListPaths = (
				"$(SRCROOT)/Character/XcodeCharacterInputs.xcfilelist",
			);
			inputPaths = (
			);
			name = "Build Character Resources";
			outputFileListPaths = (
				"$(SRCROOT)/Character/XcodeCharacterOutputs.xcfilelist",
			);
			outputPaths = (
			);
			runOnlyForDeploymentPostprocessing = 0;
			shellPath = /bin/bash;
			shellScript = "\"${SRCROOT}/Character/scripts/build-xcode-resources.sh\" \"${TARGET_BUILD_DIR}/${UNLOCALIZED_RESOURCES_FOLDER_PATH}/Character\"\n";
			showEnvVarsInLog = 0;
		};
```

Insert into `/* Begin PBXSourcesBuildPhase section */`:

```text
		F10000000000000000000012 /* Sources */ = {
			isa = PBXSourcesBuildPhase;
			buildActionMask = 2147483647;
			files = (
				F10000000000000000000061 /* CharacterProtocol.swift in Sources */,
				F10000000000000000000062 /* CharacterCommandQueue.swift in Sources */,
				F10000000000000000000063 /* CharacterWebViewHost.swift in Sources */,
				F10000000000000000000064 /* CharacterRecoveryStateMachine.swift in Sources */,
				F10000000000000000000065 /* CharacterRuntimeAssetScheme.swift in Sources */,
				F10000000000000000000066 /* CharacterInteraction.swift in Sources */,
				F10000000000000000000067 /* CharacterPlacement.swift in Sources */,
				F10000000000000000000068 /* CharacterPreferences.swift in Sources */,
			);
			runOnlyForDeploymentPostprocessing = 0;
		};
		F10000000000000000000015 /* Sources */ = {isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0; };
```

Insert into `/* Begin PBXTargetDependency section */`:

```text
		F10000000000000000000022 /* PBXTargetDependency */ = {isa = PBXTargetDependency; target = F10000000000000000000010 /* DesktopPetLocal */; targetProxy = F10000000000000000000021 /* PBXContainerItemProxy */; };
```

Insert into `/* Begin XCBuildConfiguration section */`:

```text
		F10000000000000000000042 /* Debug */ = {isa = XCBuildConfiguration; buildSettings = {CODE_SIGN_IDENTITY = "-"; CODE_SIGN_STYLE = Manual; CURRENT_PROJECT_VERSION = 1; ENABLE_APP_SANDBOX = NO; ENABLE_USER_SCRIPT_SANDBOXING = YES; GENERATE_INFOPLIST_FILE = YES; INFOPLIST_KEY_LSApplicationCategoryType = "public.app-category.developer-tools"; INFOPLIST_KEY_LSUIElement = YES; LD_RUNPATH_SEARCH_PATHS = "$(inherited) @executable_path/../Frameworks"; MARKETING_VERSION = 0.1.0; PRODUCT_BUNDLE_IDENTIFIER = com.lecktang.DesktopPetLocal; PRODUCT_NAME = "$(TARGET_NAME)"; SWIFT_EMIT_LOC_STRINGS = YES; }; name = Debug; };
		F10000000000000000000043 /* Release */ = {isa = XCBuildConfiguration; buildSettings = {CODE_SIGN_IDENTITY = "-"; CODE_SIGN_STYLE = Manual; CURRENT_PROJECT_VERSION = 1; ENABLE_APP_SANDBOX = NO; ENABLE_USER_SCRIPT_SANDBOXING = YES; GENERATE_INFOPLIST_FILE = YES; INFOPLIST_KEY_LSApplicationCategoryType = "public.app-category.developer-tools"; INFOPLIST_KEY_LSUIElement = YES; LD_RUNPATH_SEARCH_PATHS = "$(inherited) @executable_path/../Frameworks"; MARKETING_VERSION = 0.1.0; PRODUCT_BUNDLE_IDENTIFIER = com.lecktang.DesktopPetLocal; PRODUCT_NAME = "$(TARGET_NAME)"; SWIFT_EMIT_LOC_STRINGS = YES; }; name = Release; };
		F10000000000000000000044 /* Debug */ = {isa = XCBuildConfiguration; buildSettings = {BUNDLE_LOADER = "$(TEST_HOST)"; CODE_SIGN_IDENTITY = "-"; CODE_SIGN_STYLE = Manual; GENERATE_INFOPLIST_FILE = YES; MACOSX_DEPLOYMENT_TARGET = 14.0; PRODUCT_BUNDLE_IDENTIFIER = com.lecktang.DesktopPetLocalTests; PRODUCT_NAME = "$(TARGET_NAME)"; SWIFT_VERSION = 6.0; TEST_HOST = "$(BUILT_PRODUCTS_DIR)/DesktopPetLocal.app/Contents/MacOS/DesktopPetLocal"; }; name = Debug; };
		F10000000000000000000045 /* Release */ = {isa = XCBuildConfiguration; buildSettings = {BUNDLE_LOADER = "$(TEST_HOST)"; CODE_SIGN_IDENTITY = "-"; CODE_SIGN_STYLE = Manual; GENERATE_INFOPLIST_FILE = YES; MACOSX_DEPLOYMENT_TARGET = 14.0; PRODUCT_BUNDLE_IDENTIFIER = com.lecktang.DesktopPetLocalTests; PRODUCT_NAME = "$(TARGET_NAME)"; SWIFT_VERSION = 6.0; TEST_HOST = "$(BUILT_PRODUCTS_DIR)/DesktopPetLocal.app/Contents/MacOS/DesktopPetLocal"; }; name = Release; };
```

Insert into `/* Begin XCConfigurationList section */`:

```text
		F10000000000000000000031 /* Build configuration list for PBXNativeTarget "DesktopPetLocal" */ = {isa = XCConfigurationList; buildConfigurations = (F10000000000000000000042 /* Debug */, F10000000000000000000043 /* Release */); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release; };
		F10000000000000000000032 /* Build configuration list for PBXNativeTarget "DesktopPetLocalTests" */ = {isa = XCConfigurationList; buildConfigurations = (F10000000000000000000044 /* Debug */, F10000000000000000000045 /* Release */); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release; };
```

- [ ] **Step 4: Add the shared scheme**

`DesktopPet.xcodeproj/xcshareddata/xcschemes/DesktopPetLocal.xcscheme`:

```xml
<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion="2660" version="1.7">
   <BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES">
      <BuildActionEntries>
         <BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForProfiling="YES" buildForArchiving="YES" buildForAnalyzing="YES">
            <BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="F10000000000000000000010" BuildableName="DesktopPetLocal.app" BlueprintName="DesktopPetLocal" ReferencedContainer="container:DesktopPet.xcodeproj"/>
         </BuildActionEntry>
         <BuildActionEntry buildForTesting="YES" buildForRunning="NO" buildForProfiling="NO" buildForArchiving="NO" buildForAnalyzing="NO">
            <BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="F10000000000000000000020" BuildableName="DesktopPetLocalTests.xctest" BlueprintName="DesktopPetLocalTests" ReferencedContainer="container:DesktopPet.xcodeproj"/>
         </BuildActionEntry>
      </BuildActionEntries>
   </BuildAction>
   <TestAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.DebuggerFoundation.Launcher.LLDB" shouldUseLaunchSchemeArgsEnv="YES">
      <Testables>
         <TestableReference skipped="NO">
            <BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="F10000000000000000000020" BuildableName="DesktopPetLocalTests.xctest" BlueprintName="DesktopPetLocalTests" ReferencedContainer="container:DesktopPet.xcodeproj"/>
         </TestableReference>
      </Testables>
   </TestAction>
   <LaunchAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.DebuggerFoundation.Launcher.LLDB" launchStyle="0" useCustomWorkingDirectory="NO" ignoresPersistentStateOnLaunch="NO" debugDocumentVersioning="YES" debugServiceExtension="internal" allowLocationSimulation="YES">
      <BuildableProductRunnable runnableDebuggingMode="0">
         <BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="F10000000000000000000010" BuildableName="DesktopPetLocal.app" BlueprintName="DesktopPetLocal" ReferencedContainer="container:DesktopPet.xcodeproj"/>
      </BuildableProductRunnable>
   </LaunchAction>
   <ProfileAction buildConfiguration="Release" shouldUseLaunchSchemeArgsEnv="YES" savedToolIdentifier="" useCustomWorkingDirectory="NO" debugDocumentVersioning="YES">
      <BuildableProductRunnable runnableDebuggingMode="0">
         <BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="F10000000000000000000010" BuildableName="DesktopPetLocal.app" BlueprintName="DesktopPetLocal" ReferencedContainer="container:DesktopPet.xcodeproj"/>
      </BuildableProductRunnable>
   </ProfileAction>
   <AnalyzeAction buildConfiguration="Debug"/>
   <ArchiveAction buildConfiguration="Release" revealArchiveInOrganizer="YES"/>
</Scheme>
```

- [ ] **Step 5: Validate the project and run the smoke test**

Run:

```sh
plutil -lint DesktopPet.xcodeproj/project.pbxproj
xcodebuild -list -project DesktopPet.xcodeproj
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPetLocal -destination 'platform=macOS' -derivedDataPath "$PWD/DerivedData" CODE_SIGNING_ALLOWED=NO
```

Expected: `plutil` prints `OK`; the scheme list shows both `DesktopPet` and `DesktopPetLocal`; the test run ends with `** TEST SUCCEEDED **` and the smoke test passes. If the Copy Llama Runtime phase fails, run `./scripts/fetch-llama.sh` and retry.

- [ ] **Step 6: Commit**

```bash
git add DesktopPetLocal/App/LocalPetApp.swift DesktopPetLocalTests/SmokeTests.swift DesktopPet.xcodeproj/project.pbxproj DesktopPet.xcodeproj/xcshareddata/xcschemes/DesktopPetLocal.xcscheme
git commit -m "feat(local): add DesktopPetLocal app target and test target"
```

---

### Task 3: Chat types, SSE parser, and streaming engine

**Files:**
- Create: `DesktopPetLocal/Chat/ChatTypes.swift`
- Create: `DesktopPetLocal/Chat/ChatEngine.swift`
- Test: `DesktopPetLocalTests/ChatEngineTests.swift`

**Interfaces:**
- Consumes: nothing.
- Produces: `ChatMessage`, `WireMessage`, `ChatRequest`, `ChatEvent`, `ChatEngine.stream(_:)`, `ChatStreamingTransport.stream(_:)`, `SSEParser`, `OpenAIChatEngine.init(transport:)`, `OpenAIChatEngine.makeRequest(_:)`, `URLSessionChatTransport`, `ChatEngineError`.

- [ ] **Step 1: Write the failing tests**

`DesktopPetLocalTests/ChatEngineTests.swift`:

```swift
import Foundation
import Testing
@testable import DesktopPetLocal

private struct ScriptedTransport: ChatStreamingTransport {
    let chunks: [Data]

    func stream(_ request: URLRequest) -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream { continuation in
            for chunk in chunks { continuation.yield(chunk) }
            continuation.finish()
        }
    }
}

private func sse(_ text: String) -> Data { Data(text.utf8) }

private func sampleRequest() -> ChatRequest {
    ChatRequest(
        baseURL: URL(string: "http://127.0.0.1:1")!,
        model: "local",
        messages: [WireMessage(role: "user", content: "hi")]
    )
}

@Test func sseParserExtractsPayloadsAcrossChunks() throws {
    var parser = SSEParser()
    var payloads = try parser.append(sse("data: {\"a\":1}\n"))
    payloads += try parser.append(sse("data: [DONE]\n"))
    #expect(payloads == ["{\"a\":1}", "[DONE]"])
}

@Test func sseParserHandlesCRLFAndIgnoresOtherLines() throws {
    var parser = SSEParser()
    let payloads = try parser.append(sse(": comment\r\nevent: x\r\ndata: hello\r\n\r\n"))
    #expect(payloads == ["hello"])
}

@Test func sseParserRejectsOversizedBuffer() {
    var parser = SSEParser()
    #expect(throws: SSEParserError.bufferOverflow) {
        _ = try parser.append(Data(repeating: 0x41, count: SSEParser.maximumBufferBytes + 1))
    }
}

@Test func engineStreamsDeltasThenCompletion() async throws {
    let engine = OpenAIChatEngine(transport: ScriptedTransport(chunks: [
        sse("data: {\"choices\":[{\"delta\":{\"content\":\"Hel\"}}]}\n\n"),
        sse("data: {\"choices\":[{\"delta\":{\"content\":\"lo\"}}]}\n\n"),
        sse("data: [DONE]\n\n")
    ]))
    var events: [ChatEvent] = []
    for try await event in engine.stream(sampleRequest()) { events.append(event) }
    #expect(events == [.delta("Hel"), .delta("lo"), .completed])
}

@Test func engineIgnoresChunksWithoutContent() async throws {
    let engine = OpenAIChatEngine(transport: ScriptedTransport(chunks: [
        sse("data: {\"choices\":[{\"delta\":{}}]}\ndata: [DONE]\n")
    ]))
    var events: [ChatEvent] = []
    for try await event in engine.stream(sampleRequest()) { events.append(event) }
    #expect(events == [.completed])
}

@Test func enginePropagatesTransportErrors() async {
    struct FailingTransport: ChatStreamingTransport {
        func stream(_ request: URLRequest) -> AsyncThrowingStream<Data, Error> {
            AsyncThrowingStream { $0.finish(throwing: ChatEngineError.httpStatus(500)) }
        }
    }
    let engine = OpenAIChatEngine(transport: FailingTransport())
    await #expect(throws: ChatEngineError.httpStatus(500)) {
        for try await _ in engine.stream(sampleRequest()) {}
    }
}

@Test func makeRequestBuildsStreamingChatBody() throws {
    let request = try OpenAIChatEngine.makeRequest(sampleRequest())
    #expect(request.url?.absoluteString == "http://127.0.0.1:1/v1/chat/completions")
    #expect(request.httpMethod == "POST")
    #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
    let body = try #require(request.httpBody)
    let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
    #expect(json["stream"] as? Bool == true)
    #expect(json["max_tokens"] as? Int == 1024)
    #expect(json["temperature"] as? Double == 0.7)
    #expect(json["model"] as? String == "local")
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPetLocal -destination 'platform=macOS' -derivedDataPath "$PWD/DerivedData" CODE_SIGNING_ALLOWED=NO -only-testing:DesktopPetLocalTests/ChatEngineTests`
Expected: FAIL to compile with `cannot find 'SSEParser'` / `cannot find 'OpenAIChatEngine'`.

- [ ] **Step 3: Write `ChatTypes.swift`**

```swift
import Foundation

struct ChatMessage: Identifiable, Codable, Equatable, Sendable {
    enum Role: String, Codable, Sendable {
        case system
        case user
        case assistant
    }

    let id: UUID
    var role: Role
    var text: String
    var createdAt: Date
    var isFailed: Bool

    init(
        id: UUID = UUID(),
        role: Role,
        text: String,
        createdAt: Date = Date(),
        isFailed: Bool = false
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.createdAt = createdAt
        self.isFailed = isFailed
    }
}

struct WireMessage: Codable, Equatable, Sendable {
    let role: String
    let content: String
}

struct ChatRequest: Equatable, Sendable {
    var baseURL: URL
    var model: String
    var messages: [WireMessage]
    var maxTokens: Int = 1024
    var temperature: Double = 0.7
}

enum ChatEngineError: Error, Equatable {
    case invalidResponse
    case httpStatus(Int)
}

enum ChatEvent: Equatable, Sendable {
    case delta(String)
    case completed
}
```

- [ ] **Step 4: Write `ChatEngine.swift`**

```swift
import Foundation

protocol ChatEngine: Sendable {
    func stream(_ request: ChatRequest) -> AsyncThrowingStream<ChatEvent, Error>
}

protocol ChatStreamingTransport: Sendable {
    func stream(_ request: URLRequest) -> AsyncThrowingStream<Data, Error>
}

enum SSEParserError: Error, Equatable {
    case bufferOverflow
}

struct SSEParser: Sendable {
    static let maximumBufferBytes = 1024 * 1024

    private var buffer = Data()

    mutating func append(_ data: Data) throws -> [String] {
        buffer.append(data)
        guard buffer.count <= Self.maximumBufferBytes else {
            buffer.removeAll()
            throw SSEParserError.bufferOverflow
        }
        var payloads: [String] = []
        while let newline = buffer.firstIndex(of: 0x0A) {
            let lineData = buffer[buffer.startIndex..<newline]
            buffer.removeSubrange(buffer.startIndex...newline)
            var line = String(decoding: lineData, as: UTF8.self)
            if line.hasSuffix("\r") { line.removeLast() }
            guard line.hasPrefix("data:") else { continue }
            payloads.append(
                String(line.dropFirst("data:".count))
                    .trimmingCharacters(in: .whitespaces)
            )
        }
        return payloads
    }

    mutating func reset() {
        buffer.removeAll()
    }
}

struct OpenAIChatEngine: ChatEngine {
    static let systemPrompt = "You are a friendly desktop pet assistant. Keep replies concise."

    let transport: any ChatStreamingTransport

    func stream(_ request: ChatRequest) -> AsyncThrowingStream<ChatEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let urlRequest = try Self.makeRequest(request)
                    var parser = SSEParser()
                    for try await data in transport.stream(urlRequest) {
                        for payload in try parser.append(data) {
                            if payload == "[DONE]" {
                                continuation.yield(.completed)
                                continuation.finish()
                                return
                            }
                            if let delta = try Self.decodeDelta(payload) {
                                continuation.yield(.delta(delta))
                            }
                        }
                    }
                    continuation.yield(.completed)
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    static func makeRequest(_ request: ChatRequest) throws -> URLRequest {
        var urlRequest = URLRequest(
            url: request.baseURL.appending(path: "v1/chat/completions")
        )
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.httpBody = try JSONEncoder().encode(RequestBody(
            model: request.model,
            messages: request.messages,
            stream: true,
            maxTokens: request.maxTokens,
            temperature: request.temperature
        ))
        return urlRequest
    }

    private static func decodeDelta(_ payload: String) throws -> String? {
        guard let data = payload.data(using: .utf8) else { return nil }
        guard !payload.isEmpty, payload != "[DONE]" else { return nil }
        let chunk = try JSONDecoder().decode(StreamChunk.self, from: data)
        return chunk.choices.first?.delta?.content
    }

    private struct RequestBody: Encodable {
        let model: String
        let messages: [WireMessage]
        let stream: Bool
        let maxTokens: Int
        let temperature: Double

        enum CodingKeys: String, CodingKey {
            case model, messages, stream, temperature
            case maxTokens = "max_tokens"
        }
    }

    private struct StreamChunk: Decodable {
        struct Choice: Decodable {
            struct Delta: Decodable {
                let content: String?
            }
            let delta: Delta?
        }
        let choices: [Choice]
    }
}

struct URLSessionChatTransport: ChatStreamingTransport {
    let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func stream(_ request: URLRequest) -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let (bytes, response) = try await session.bytes(for: request)
                    if let http = response as? HTTPURLResponse,
                       !(200..<300).contains(http.statusCode) {
                        throw ChatEngineError.httpStatus(http.statusCode)
                    }
                    var buffer = Data()
                    for try await byte in bytes {
                        buffer.append(byte)
                        if buffer.count >= 4096 {
                            continuation.yield(buffer)
                            buffer.removeAll(keepingCapacity: true)
                        }
                    }
                    if !buffer.isEmpty { continuation.yield(buffer) }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
```

- [ ] **Step 5: Run the tests to verify they pass**

Run the Step 2 command.
Expected: PASS (7 tests).

- [ ] **Step 6: Commit**

```bash
git add DesktopPetLocal/Chat/ChatTypes.swift DesktopPetLocal/Chat/ChatEngine.swift DesktopPetLocalTests/ChatEngineTests.swift
git commit -m "feat(local): add streaming chat engine and SSE parser"
```

---

### Task 4: Chat context budgeting

**Files:**
- Create: `DesktopPetLocal/Chat/ChatContext.swift`
- Test: `DesktopPetLocalTests/ChatContextTests.swift`

**Interfaces:**
- Consumes: `ChatMessage`, `WireMessage` from Task 3.
- Produces: `ChatContext.wireMessages(systemPrompt:history:contextLength:)`, `ChatContext.estimatedTokens(_:)`, `ChatContextError.messageTooLong`, constants `outputReserveTokens` (1024) and `marginTokens` (256).

- [ ] **Step 1: Write the failing tests**

`DesktopPetLocalTests/ChatContextTests.swift`:

```swift
import Foundation
import Testing
@testable import DesktopPetLocal

private func message(_ role: ChatMessage.Role, _ text: String) -> ChatMessage {
    ChatMessage(role: role, text: text)
}

@Test func estimatedTokensRoundsUpByBytes() {
    #expect(ChatContext.estimatedTokens("abcd") == 2)
    #expect(ChatContext.estimatedTokens("") == 1)
}

@Test func wireMessagesKeepSystemAndHistoryWithinBudget() throws {
    let history = [
        message(.user, "one"),
        message(.assistant, "two"),
        message(.user, "three")
    ]
    let wire = try ChatContext.wireMessages(
        systemPrompt: "sys",
        history: history,
        contextLength: 8192
    )
    #expect(wire.map(\.role) == ["system", "user", "assistant", "user"])
    #expect(wire.map(\.content) == ["sys", "one", "two", "three"])
}

@Test func wireMessagesDropOldestWhenOverBudget() throws {
    let long = String(repeating: "x", count: 400)
    let history = [
        message(.user, long),
        message(.assistant, long),
        message(.user, long),
        message(.assistant, long),
        message(.user, "latest")
    ]
    let wire = try ChatContext.wireMessages(
        systemPrompt: "sys",
        history: history,
        contextLength: 1024 + 256 + 250
    )
    #expect(wire.first?.role == "system")
    #expect(wire.dropFirst().map(\.content) == [long, "latest"])
}

@Test func wireMessagesRejectOversizeLatestMessage() {
    let huge = String(repeating: "x", count: 20_000)
    #expect(throws: ChatContextError.messageTooLong) {
        _ = try ChatContext.wireMessages(
            systemPrompt: "sys",
            history: [message(.user, huge)],
            contextLength: 4096
        )
    }
}

@Test func wireMessagesRejectWhenSystemPromptExceedsBudget() {
    #expect(throws: ChatContextError.messageTooLong) {
        _ = try ChatContext.wireMessages(
            systemPrompt: String(repeating: "s", count: 100),
            history: [],
            contextLength: 1100
        )
    }
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPetLocal -destination 'platform=macOS' -derivedDataPath "$PWD/DerivedData" CODE_SIGNING_ALLOWED=NO -only-testing:DesktopPetLocalTests/ChatContextTests`
Expected: FAIL to compile with `cannot find 'ChatContext'`.

- [ ] **Step 3: Write `ChatContext.swift`**

```swift
import Foundation

enum ChatContextError: Error, Equatable {
    case messageTooLong
}

enum ChatContext {
    static let outputReserveTokens = 1024
    static let marginTokens = 256

    static func estimatedTokens(_ text: String) -> Int {
        max(1, Int((Double(text.utf8.count) / 3.5).rounded(.up)))
    }

    static func wireMessages(
        systemPrompt: String,
        history: [ChatMessage],
        contextLength: Int
    ) throws -> [WireMessage] {
        let budget = max(1, contextLength - outputReserveTokens - marginTokens)
        var remaining = budget - estimatedTokens(systemPrompt)
        guard remaining > 0 else { throw ChatContextError.messageTooLong }

        let system = WireMessage(role: "system", content: systemPrompt)
        guard let latest = history.last else { return [system] }
        guard estimatedTokens(latest.text) <= remaining else {
            throw ChatContextError.messageTooLong
        }

        var selected: [ChatMessage] = []
        for message in history.reversed() {
            let cost = estimatedTokens(message.text)
            guard cost <= remaining else { break }
            selected.append(message)
            remaining -= cost
        }
        return [system] + selected.reversed().map {
            WireMessage(role: $0.role.rawValue, content: $0.text)
        }
    }
}
```

- [ ] **Step 4: Run the tests to verify they pass**

Run the Step 2 command.
Expected: PASS (5 tests).

- [ ] **Step 5: Commit**

```bash
git add DesktopPetLocal/Chat/ChatContext.swift DesktopPetLocalTests/ChatContextTests.swift
git commit -m "feat(local): add bounded chat context builder"
```

---

### Task 5: Conversations and JSON persistence

**Files:**
- Create: `DesktopPetLocal/Chat/Conversation.swift`
- Create: `DesktopPetLocal/Chat/ConversationStore.swift`
- Test: `DesktopPetLocalTests/ConversationStoreTests.swift`

**Interfaces:**
- Consumes: `ChatMessage` from Task 3.
- Produces: `Conversation`, `ConversationSummary`, `Conversation.title(from:)`, `ConversationStoring` (`loadAll`/`save`/`delete`), `FileConversationStore(directory:)`, `FileConversationStore.applicationDefault()`.

- [ ] **Step 1: Write the failing tests**

`DesktopPetLocalTests/ConversationStoreTests.swift`:

```swift
import Foundation
import Testing
@testable import DesktopPetLocal

private func temporaryDirectory() -> URL {
    FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
}

@Test func titleUsesFirstLineCollapsedAndTruncated() {
    #expect(Conversation.title(from: "  hello \n world  ") == "hello world")
    #expect(Conversation.title(from: "   ") == Conversation.untitled)
    let long = String(repeating: "a", count: 80)
    #expect(Conversation.title(from: long).count == 61)
}

@Test func storeRoundTripsAndSortsByRecency() throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try FileConversationStore(directory: directory)

    let older = Conversation(
        id: "a",
        title: "older",
        updatedAt: Date(timeIntervalSince1970: 100),
        messages: [ChatMessage(role: .user, text: "hi")]
    )
    let newer = Conversation(
        id: "b",
        title: "newer",
        updatedAt: Date(timeIntervalSince1970: 200),
        messages: []
    )
    try store.save(older)
    try store.save(newer)

    let loaded = try store.loadAll()
    #expect(loaded.map(\.id) == ["b", "a"])
    #expect(loaded.last?.messages.first?.text == "hi")
}

@Test func storeSkipsCorruptFiles() throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try FileConversationStore(directory: directory)
    try store.save(Conversation(id: "good", title: "Good", updatedAt: Date(), messages: []))
    try Data("not json".utf8).write(to: directory.appending(path: "bad.json"))

    #expect(try store.loadAll().map(\.id) == ["good"])
}

@Test func storeDeletesConversation() throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try FileConversationStore(directory: directory)
    try store.save(Conversation(id: "x", title: "X", updatedAt: Date(), messages: []))
    try store.delete(id: "x")
    #expect(try store.loadAll().isEmpty)
    try store.delete(id: "missing")
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPetLocal -destination 'platform=macOS' -derivedDataPath "$PWD/DerivedData" CODE_SIGNING_ALLOWED=NO -only-testing:DesktopPetLocalTests/ConversationStoreTests`
Expected: FAIL to compile with `cannot find 'Conversation'`.

- [ ] **Step 3: Write `Conversation.swift`**

```swift
import Foundation

struct Conversation: Identifiable, Codable, Equatable, Sendable {
    static let untitled = "New Conversation"
    static let titleLimit = 60

    let id: String
    var title: String
    var updatedAt: Date
    var messages: [ChatMessage]

    init(
        id: String = UUID().uuidString,
        title: String = Conversation.untitled,
        updatedAt: Date = Date(),
        messages: [ChatMessage] = []
    ) {
        self.id = id
        self.title = title
        self.updatedAt = updatedAt
        self.messages = messages
    }

    static func title(from text: String) -> String {
        let normalized = text
            .components(separatedBy: .newlines)
            .joined(separator: " ")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        guard !normalized.isEmpty else { return untitled }
        guard normalized.count > titleLimit else { return normalized }
        return String(normalized.prefix(titleLimit))
            .trimmingCharacters(in: .whitespaces) + "…"
    }
}

struct ConversationSummary: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let updatedAt: Date
}
```

- [ ] **Step 4: Write `ConversationStore.swift`**

```swift
import Foundation
import OSLog

protocol ConversationStoring: Sendable {
    func loadAll() throws -> [Conversation]
    func save(_ conversation: Conversation) throws
    func delete(id: String) throws
}

struct FileConversationStore: ConversationStoring {
    private static let logger = Logger(
        subsystem: "com.lecktang.DesktopPetLocal",
        category: "ConversationStore"
    )

    let directory: URL

    init(directory: URL) throws {
        self.directory = directory
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
    }

    static func applicationDefault() throws -> FileConversationStore {
        let base = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "DesktopPetLocal/conversations")
        return try FileConversationStore(directory: base)
    }

    func loadAll() throws -> [Conversation] {
        let urls = try FileManager.default
            .contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
        var conversations: [Conversation] = []
        for url in urls {
            do {
                let data = try Data(contentsOf: url)
                conversations.append(try JSONDecoder().decode(Conversation.self, from: data))
            } catch {
                Self.logger.error(
                    "Skipping unreadable conversation \(url.lastPathComponent, privacy: .public)"
                )
            }
        }
        return conversations.sorted { $0.updatedAt > $1.updatedAt }
    }

    func save(_ conversation: Conversation) throws {
        let data = try JSONEncoder().encode(conversation)
        try data.write(to: fileURL(for: conversation.id), options: .atomic)
    }

    func delete(id: String) throws {
        let url = fileURL(for: id)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.removeItem(at: url)
    }

    func fileURL(for id: String) -> URL {
        directory.appending(path: "\(id).json")
    }
}
```

- [ ] **Step 5: Run the tests to verify they pass**

Run the Step 2 command.
Expected: PASS (4 tests).

- [ ] **Step 6: Commit**

```bash
git add DesktopPetLocal/Chat/Conversation.swift DesktopPetLocal/Chat/ConversationStore.swift DesktopPetLocalTests/ConversationStoreTests.swift
git commit -m "feat(local): add conversation model and JSON store"
```

---

### Task 6: Model catalog, model store, and verified installer

**Files:**
- Create: `DesktopPetLocal/Model/ModelCatalog.swift`
- Create: `DesktopPetLocal/Model/ModelStore.swift`
- Create: `DesktopPetLocal/Model/ModelInstaller.swift`
- Create: `DesktopPetLocal/Model/catalog.json`
- Test: `DesktopPetLocalTests/ModelTests.swift`

**Interfaces:**
- Consumes: nothing (async download uses Foundation only).
- Produces: `ModelCatalogEntry`, `InstalledModel`, `ModelCatalog.load(from:)`, `ModelCatalog.decode(_:)`, `ModelStore(modelsDirectory:)`, `ModelStore.applicationDefault()`, `ModelStore.fileURL(for:)`, `ModelStore.isInstalled(_:)`, `ModelStore.installedModels(from:)`, `ModelInstaller`, protocols `ModelDownloading`, `FileHashing`, `DiskSpaceChecking`, defaults `URLSessionModelDownloader`, `CryptoKitFileHasher`, `VolumeDiskSpaceChecker`.

- [ ] **Step 1: Write the failing tests**

`DesktopPetLocalTests/ModelTests.swift`:

```swift
import Foundation
import Testing
@testable import DesktopPetLocal

private struct FakeDownloader: ModelDownloading {
    let payload: Data

    func download(
        from url: URL,
        to destination: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        try payload.write(to: destination)
        progress(1)
    }
}

private struct FakeHasher: FileHashing {
    let digest: String
    func sha256(ofFileAt url: URL) throws -> String { digest }
}

private struct FakeDiskSpace: DiskSpaceChecking {
    let available: Int64
    func availableBytes(at url: URL) throws -> Int64 { available }
}

private func entry(
    sha256: String = String(repeating: "a", count: 64),
    byteCount: Int64 = 4
) -> ModelCatalogEntry {
    ModelCatalogEntry(
        id: "test-model",
        displayName: "Test Model",
        fileName: "test.gguf",
        url: URL(string: "https://example.com/test.gguf")!,
        sha256: sha256,
        byteCount: byteCount,
        contextLength: 8192,
        minimumMemoryGB: 8
    )
}

@Test func bundledCatalogIsPinnedAndWellFormed() throws {
    let catalog = try ModelCatalog.load()
    #expect(!catalog.isEmpty)
    for model in catalog {
        #expect(model.sha256.count == 64)
        #expect(model.sha256.allSatisfy(\.isHexDigit))
        #expect(model.byteCount > 0)
        #expect(model.contextLength > 0)
        #expect(model.url.scheme == "https")
    }
}

@Test func storeDetectsInstalledModelBySize() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try ModelStore(modelsDirectory: directory)
    let model = entry()

    #expect(!store.isInstalled(model))
    try Data(repeating: 0, count: 4).write(to: store.fileURL(for: model))
    #expect(store.isInstalled(model))
    #expect(store.installedModels(from: [model]).map(\.id) == ["test-model"])
}

@MainActor
@Test func installerVerifiesAndMovesModel() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try ModelStore(modelsDirectory: directory)
    let model = entry()
    let installer = ModelInstaller(
        catalog: [model],
        store: store,
        downloader: FakeDownloader(payload: Data(repeating: 0, count: 4)),
        hasher: FakeHasher(digest: model.sha256),
        diskSpace: FakeDiskSpace(available: 1_000_000_000),
        temporaryDirectory: directory
    )

    installer.download(model)
    try await Task.sleep(for: .milliseconds(100))

    #expect(installer.phases[model.id] == .idle)
    #expect(store.isInstalled(model))
}

@MainActor
@Test func installerRemovesPartialOnChecksumMismatch() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try ModelStore(modelsDirectory: directory)
    let model = entry()
    let installer = ModelInstaller(
        catalog: [model],
        store: store,
        downloader: FakeDownloader(payload: Data(repeating: 0, count: 4)),
        hasher: FakeHasher(digest: String(repeating: "b", count: 64)),
        diskSpace: FakeDiskSpace(available: 1_000_000_000),
        temporaryDirectory: directory
    )

    installer.download(model)
    try await Task.sleep(for: .milliseconds(100))

    if case .failed = installer.phases[model.id] {} else {
        Issue.record("expected failed phase, got \(String(describing: installer.phases[model.id]))")
    }
    #expect(!store.isInstalled(model))
    #expect(!FileManager.default.fileExists(atPath: directory.appending(path: "\(model.id).partial").path))
}

@MainActor
@Test func installerRejectsInsufficientDiskSpace() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try ModelStore(modelsDirectory: directory)
    let model = entry()
    let installer = ModelInstaller(
        catalog: [model],
        store: store,
        downloader: FakeDownloader(payload: Data()),
        hasher: FakeHasher(digest: model.sha256),
        diskSpace: FakeDiskSpace(available: 1),
        temporaryDirectory: directory
    )

    installer.download(model)
    try await Task.sleep(for: .milliseconds(100))

    if case .failed = installer.phases[model.id] {} else {
        Issue.record("expected failed phase, got \(String(describing: installer.phases[model.id]))")
    }
    #expect(!store.isInstalled(model))
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPetLocal -destination 'platform=macOS' -derivedDataPath "$PWD/DerivedData" CODE_SIGNING_ALLOWED=NO -only-testing:DesktopPetLocalTests/ModelTests`
Expected: FAIL to compile with `cannot find 'ModelCatalog'`.

- [ ] **Step 3: Write `ModelCatalog.swift`**

```swift
import Foundation

struct ModelCatalogEntry: Identifiable, Codable, Equatable, Sendable {
    let id: String
    let displayName: String
    let fileName: String
    let url: URL
    let sha256: String
    let byteCount: Int64
    let contextLength: Int
    let minimumMemoryGB: Int
}

enum ModelCatalogError: Error, Equatable {
    case missingResource
}

enum ModelCatalog {
    static func load(from bundle: Bundle = .main) throws -> [ModelCatalogEntry] {
        guard let url = bundle.url(forResource: "catalog", withExtension: "json") else {
            throw ModelCatalogError.missingResource
        }
        return try decode(try Data(contentsOf: url))
    }

    static func decode(_ data: Data) throws -> [ModelCatalogEntry] {
        try JSONDecoder().decode([ModelCatalogEntry].self, from: data)
    }
}
```

- [ ] **Step 4: Pin the catalog entries**

Resolve current official GGUF repositories and their SHA-256 values:

```sh
python3 - <<'PY'
import json, urllib.request
repos = [
    "Qwen/Qwen3-4B-Instruct-2507-GGUF",
    "Qwen/Qwen2.5-3B-Instruct-GGUF",
    "Qwen/Qwen2.5-1.5B-Instruct-GGUF",
]
for repo in repos:
    url = f"https://huggingface.co/api/models/{repo}/tree/main?recursive=true"
    try:
        with urllib.request.urlopen(url) as response:
            entries = json.load(response)
    except Exception as error:
        print(f"{repo}: unavailable ({error})")
        continue
    for entry in entries:
        path = entry["path"]
        if path.endswith("q4_k_m.gguf"):
            print(repo, path, entry.get("size"), entry.get("lfs", {}).get("oid"))
PY
```

For each printed line, build the URL `https://huggingface.co/<repo>/resolve/main/<path>` and verify it:

```sh
curl -sIL "https://huggingface.co/<repo>/resolve/main/<path>" | grep -Ei '^(HTTP/|content-length)'
```

Write `DesktopPetLocal/Model/catalog.json` with one object per model, using the verified `size` as `byteCount`, the `lfs.oid` as `sha256`, the repo's card for `contextLength` (use 8192 when unspecified), and a sensible `minimumMemoryGB`. Shape:

```json
[
  {
    "id": "qwen3-4b-instruct-q4km",
    "displayName": "Qwen3 4B Instruct (Q4_K_M)",
    "fileName": "Qwen3-4B-Instruct-2507-Q4_K_M.gguf",
    "url": "https://huggingface.co/Qwen/Qwen3-4B-Instruct-2507-GGUF/resolve/main/Qwen3-4B-Instruct-2507-Q4_K_M.gguf",
    "sha256": "<64 hex characters from lfs.oid>",
    "byteCount": 2497283328,
    "contextLength": 8192,
    "minimumMemoryGB": 8
  }
]
```

Every value must come from the commands above; no entry may ship with a placeholder digest or a zero byte count, because `bundledCatalogIsPinnedAndWellFormed` enforces this.

- [ ] **Step 5: Write `ModelStore.swift`**

```swift
import Foundation

struct InstalledModel: Identifiable, Equatable, Sendable {
    let entry: ModelCatalogEntry
    let fileURL: URL

    var id: String { entry.id }
}

struct ModelStore {
    let modelsDirectory: URL

    init(modelsDirectory: URL) throws {
        self.modelsDirectory = modelsDirectory
        try FileManager.default.createDirectory(
            at: modelsDirectory,
            withIntermediateDirectories: true
        )
    }

    static func applicationDefault() throws -> ModelStore {
        let base = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "DesktopPetLocal/Models")
        return try ModelStore(modelsDirectory: base)
    }

    func fileURL(for entry: ModelCatalogEntry) -> URL {
        modelsDirectory.appending(path: entry.fileName)
    }

    func isInstalled(_ entry: ModelCatalogEntry) -> Bool {
        guard
            let attributes = try? FileManager.default.attributesOfItem(
                atPath: fileURL(for: entry).path
            ),
            let size = attributes[.size] as? Int64
        else { return false }
        return size == entry.byteCount
    }

    func installedModels(from catalog: [ModelCatalogEntry]) -> [InstalledModel] {
        catalog.filter(isInstalled).map {
            InstalledModel(entry: $0, fileURL: fileURL(for: $0))
        }
    }
}
```

- [ ] **Step 6: Write `ModelInstaller.swift`**

```swift
import CryptoKit
import Foundation

protocol ModelDownloading: Sendable {
    func download(
        from url: URL,
        to destination: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws
}

protocol FileHashing: Sendable {
    func sha256(ofFileAt url: URL) throws -> String
}

protocol DiskSpaceChecking: Sendable {
    func availableBytes(at url: URL) throws -> Int64
}

enum ModelInstallerError: Error, Equatable {
    case insufficientDiskSpace(required: Int64, available: Int64)
    case checksumMismatch(expected: String, actual: String)
}

@MainActor
final class ModelInstaller: ObservableObject {
    enum Phase: Equatable {
        case idle
        case downloading(Double)
        case installing
        case failed(String)
    }

    static let diskSpaceMarginBytes: Int64 = 64 * 1024 * 1024

    @Published private(set) var phases: [String: Phase] = [:]

    let catalog: [ModelCatalogEntry]
    private let store: ModelStore
    private let downloader: any ModelDownloading
    private let hasher: any FileHashing
    private let diskSpace: any DiskSpaceChecking
    private let temporaryDirectory: URL
    private var tasks: [String: Task<Void, Never>] = [:]

    init(
        catalog: [ModelCatalogEntry],
        store: ModelStore,
        downloader: any ModelDownloading = URLSessionModelDownloader(),
        hasher: any FileHashing = CryptoKitFileHasher(),
        diskSpace: any DiskSpaceChecking = VolumeDiskSpaceChecker(),
        temporaryDirectory: URL = FileManager.default.temporaryDirectory
    ) {
        self.catalog = catalog
        self.store = store
        self.downloader = downloader
        self.hasher = hasher
        self.diskSpace = diskSpace
        self.temporaryDirectory = temporaryDirectory
    }

    func phase(for entry: ModelCatalogEntry) -> Phase {
        phases[entry.id] ?? .idle
    }

    func download(_ entry: ModelCatalogEntry) {
        guard tasks[entry.id] == nil else { return }
        phases[entry.id] = .downloading(0)
        tasks[entry.id] = Task { [weak self] in
            guard let self else { return }
            let partial = self.temporaryDirectory.appending(path: "\(entry.id).partial")
            defer { self.tasks[entry.id] = nil }
            do {
                let available = try self.diskSpace.availableBytes(at: self.store.modelsDirectory)
                guard available >= entry.byteCount + Self.diskSpaceMarginBytes else {
                    throw ModelInstallerError.insufficientDiskSpace(
                        required: entry.byteCount + Self.diskSpaceMarginBytes,
                        available: available
                    )
                }
                try? FileManager.default.removeItem(at: partial)
                try await self.downloader.download(from: entry.url, to: partial) { progress in
                    Task { @MainActor [weak self] in
                        self?.phases[entry.id] = .downloading(progress)
                    }
                }
                self.phases[entry.id] = .installing
                let digest = try self.hasher.sha256(ofFileAt: partial)
                guard digest.lowercased() == entry.sha256.lowercased() else {
                    throw ModelInstallerError.checksumMismatch(
                        expected: entry.sha256,
                        actual: digest
                    )
                }
                let destination = self.store.fileURL(for: entry)
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.moveItem(at: partial, to: destination)
                self.phases[entry.id] = .idle
            } catch is CancellationError {
                try? FileManager.default.removeItem(at: partial)
                self.phases[entry.id] = .idle
            } catch {
                try? FileManager.default.removeItem(at: partial)
                self.phases[entry.id] = .failed(error.localizedDescription)
            }
        }
    }

    func cancel(_ entry: ModelCatalogEntry) {
        tasks[entry.id]?.cancel()
        tasks[entry.id] = nil
        phases[entry.id] = .idle
    }

    func delete(_ entry: ModelCatalogEntry) throws {
        tasks[entry.id]?.cancel()
        tasks[entry.id] = nil
        let url = store.fileURL(for: entry)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        phases[entry.id] = .idle
    }
}

struct URLSessionModelDownloader: ModelDownloading {
    let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func download(
        from url: URL,
        to destination: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        let (bytes, response) = try await session.bytes(from: url)
        if let http = response as? HTTPURLResponse,
           !(200..<300).contains(http.statusCode) {
            throw ChatEngineError.httpStatus(http.statusCode)
        }
        _ = FileManager.default.createFile(atPath: destination.path, contents: nil)
        let handle = try FileHandle(forWritingTo: destination)
        var written: Int64 = 0
        var buffer = Data()
        let expected = response.expectedContentLength
        do {
            for try await byte in bytes {
                buffer.append(byte)
                if buffer.count >= 1 << 18 {
                    try handle.write(contentsOf: buffer)
                    written += Int64(buffer.count)
                    buffer.removeAll(keepingCapacity: true)
                    if expected > 0 {
                        progress(min(1, Double(written) / Double(expected)))
                    }
                }
            }
            if !buffer.isEmpty {
                try handle.write(contentsOf: buffer)
                written += Int64(buffer.count)
            }
            try handle.close()
        } catch {
            try? handle.close()
            throw error
        }
        progress(1)
    }
}

struct CryptoKitFileHasher: FileHashing {
    func sha256(ofFileAt url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

struct VolumeDiskSpaceChecker: DiskSpaceChecking {
    func availableBytes(at url: URL) throws -> Int64 {
        let values = try url.resourceValues(
            forKeys: [.volumeAvailableCapacityForImportantUsageKey]
        )
        return values.volumeAvailableCapacityForImportantUsage ?? 0
    }
}
```

- [ ] **Step 7: Run the tests to verify they pass**

Run the Step 2 command.
Expected: PASS (5 tests). The catalog test fails until Step 4's pins are filled in.

- [ ] **Step 8: Commit**

```bash
git add DesktopPetLocal/Model/ModelCatalog.swift DesktopPetLocal/Model/ModelStore.swift DesktopPetLocal/Model/ModelInstaller.swift DesktopPetLocal/Model/catalog.json DesktopPetLocalTests/ModelTests.swift
git commit -m "feat(local): add model catalog, store, and verified installer"
```

---

### Task 7: Llama server configuration, process seams, and supervisor

**Files:**
- Create: `DesktopPetLocal/Llama/LlamaServerConfiguration.swift`
- Create: `DesktopPetLocal/Llama/LlamaServer.swift`
- Test: `DesktopPetLocalTests/LlamaServerTests.swift`

**Interfaces:**
- Consumes: `InstalledModel` from Task 6.
- Produces: `LlamaServerConfiguration.arguments`, `LlamaServerConfiguration.bundledExecutable(in:)`, `LlamaServerState`, `ServerRunning`, `LaunchedProcess`, `ProcessLaunching`, `HealthProbing`, `PortAllocating`, `ServerPidFile`, `LlamaServer.init(configuration:launcher:health:ports:)`, `LlamaServer.ensureRunning(model:)`, `LlamaServer.stop()`, `LlamaServer.stateStream()`, and default implementations `FoundationProcessLauncher`, `URLSessionHealthProbe`, `SystemPortAllocator`.

- [ ] **Step 1: Write the failing tests**

`DesktopPetLocalTests/LlamaServerTests.swift`:

```swift
import Foundation
import Testing
@testable import DesktopPetLocal

private func executableFile() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appending(path: "llama-server-\(UUID().uuidString)")
    try Data().write(to: url)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    return url
}

private func installedModel(contextLength: Int = 8192) -> InstalledModel {
    InstalledModel(
        entry: ModelCatalogEntry(
            id: "test-model",
            displayName: "Test",
            fileName: "test.gguf",
            url: URL(string: "https://example.com/test.gguf")!,
            sha256: String(repeating: "a", count: 64),
            byteCount: 1,
            contextLength: contextLength,
            minimumMemoryGB: 8
        ),
        fileURL: URL(fileURLWithPath: "/tmp/test.gguf")
    )
}

private final class LaunchRecorder: @unchecked Sendable {
    private(set) var executable: URL?
    private(set) var arguments: [String] = []
    func record(executable: URL, arguments: [String]) {
        self.executable = executable
        self.arguments = arguments
    }
}

private final class FakeProcess: LaunchedProcess, @unchecked Sendable {
    let stdoutLines = AsyncStream<String> { $0.finish() }
    let stderrLines = AsyncStream<String> { $0.finish() }
    var isRunning: Bool
    let processIdentifier: Int32 = 4242
    private(set) var terminateCount = 0
    private(set) var forceKillCount = 0

    init(isRunning: Bool = true) {
        self.isRunning = isRunning
    }

    func terminate() {
        terminateCount += 1
        isRunning = false
    }

    func forceKill() {
        forceKillCount += 1
        isRunning = false
    }

    func waitForExit() async -> Int32 { 0 }
}

private struct FakeLauncher: ProcessLaunching {
    let process: FakeProcess
    let recorder: LaunchRecorder

    func launch(executable: URL, arguments: [String]) throws -> any LaunchedProcess {
        recorder.record(executable: executable, arguments: arguments)
        return process
    }
}

private final class FakeHealth: HealthProbing, @unchecked Sendable {
    private let ready: Bool
    private(set) var isReadyCalls = 0

    init(ready: Bool) {
        self.ready = ready
    }

    func isReady(at baseURL: URL) async -> Bool {
        isReadyCalls += 1
        return ready
    }

    func contextLength(at baseURL: URL) async -> Int? { 8192 }
}

private final class FakePorts: PortAllocating, @unchecked Sendable {
    private var results: [Result<Int, Error>]

    init(results: [Result<Int, Error>]) {
        self.results = results
    }

    func allocate() throws -> Int {
        guard !results.isEmpty else { return 18080 }
        return try results.removeFirst().get()
    }
}

private func configuration(executable: URL, pidFile: URL) -> LlamaServer.Configuration {
    LlamaServer.Configuration(
        executableURL: executable,
        pidFileURL: pidFile,
        readinessTimeout: .milliseconds(200),
        pollInterval: .milliseconds(10),
        terminationGrace: .milliseconds(50),
        launchAttempts: 3
    )
}

@Test func argumentsIncludeModelPortContextAndGpuLayers() {
    let configuration = LlamaServerConfiguration(
        executableURL: URL(fileURLWithPath: "/tmp/llama-server"),
        modelURL: URL(fileURLWithPath: "/tmp/model.gguf"),
        port: 18080,
        contextLength: 8192
    )
    let arguments = configuration.arguments
    #expect(arguments.contains("/tmp/model.gguf"))
    #expect(arguments.contains("18080"))
    #expect(arguments.contains("8192"))
    #expect(arguments.contains("99"))
    #expect(arguments.contains("--no-webui"))
    #expect(arguments.contains("127.0.0.1"))
}

@Test func serverBecomesReadyAndWritesPidFile() async throws {
    let executable = try executableFile()
    let pidFile = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).pid")
    defer {
        try? FileManager.default.removeItem(at: executable)
        try? FileManager.default.removeItem(at: pidFile)
    }
    let process = FakeProcess()
    let server = LlamaServer(
        configuration: configuration(executable: executable, pidFile: pidFile),
        launcher: FakeLauncher(process: process, recorder: LaunchRecorder()),
        health: FakeHealth(ready: true),
        ports: FakePorts(results: [.success(18080)])
    )

    let baseURL = try await server.ensureRunning(model: installedModel())
    #expect(baseURL.absoluteString == "http://127.0.0.1:18080")
    #expect(try String(contentsOf: pidFile, encoding: .utf8) == "4242")

    var states: [LlamaServerState] = []
    for await state in await server.stateStream() { states.append(state); break }
    #expect(states.first == .ready(baseURL: baseURL, contextLength: 8192))
}

@Test func serverFailsWhenProcessExits() async throws {
    let executable = try executableFile()
    let pidFile = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).pid")
    defer {
        try? FileManager.default.removeItem(at: executable)
        try? FileManager.default.removeItem(at: pidFile)
    }
    let server = LlamaServer(
        configuration: configuration(executable: executable, pidFile: pidFile),
        launcher: FakeLauncher(process: FakeProcess(isRunning: false), recorder: LaunchRecorder()),
        health: FakeHealth(ready: false),
        ports: FakePorts(results: [.success(18080)])
    )

    await #expect(throws: LlamaServerError.self) {
        try await server.ensureRunning(model: installedModel())
    }
    var finalState: LlamaServerState?
    for await state in await server.stateStream() { finalState = state; break }
    if case .failed(let message) = finalState {
        #expect(message.contains("exited"))
    } else {
        Issue.record("expected failed state, got \(String(describing: finalState))")
    }
}

@Test func serverRetriesPorts() async throws {
    let executable = try executableFile()
    let pidFile = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).pid")
    defer {
        try? FileManager.default.removeItem(at: executable)
        try? FileManager.default.removeItem(at: pidFile)
    }
    let server = LlamaServer(
        configuration: configuration(executable: executable, pidFile: pidFile),
        launcher: FakeLauncher(process: FakeProcess(), recorder: LaunchRecorder()),
        health: FakeHealth(ready: true),
        ports: FakePorts(results: [
            .failure(POSIXError(.EADDRINUSE)),
            .success(18181)
        ])
    )

    let baseURL = try await server.ensureRunning(model: installedModel())
    #expect(baseURL.absoluteString == "http://127.0.0.1:18181")
}

@Test func pidFileIgnoresUnrelatedProcesses() throws {
    let pidFile = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).pid")
    defer { try? FileManager.default.removeItem(at: pidFile) }
    let pid = ProcessInfo.processInfo.processIdentifier
    try "\(pid)".write(to: pidFile, atomically: true, encoding: .utf8)

    ServerPidFile(url: pidFile).terminateOrphan(
        ifExecutableIs: URL(fileURLWithPath: "/tmp/llama-server")
    )
    #expect(kill(pid, 0) == 0)
}

@Test func stopTerminatesProcessAndClearsPidFile() async throws {
    let executable = try executableFile()
    let pidFile = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).pid")
    defer {
        try? FileManager.default.removeItem(at: executable)
        try? FileManager.default.removeItem(at: pidFile)
    }
    let process = FakeProcess()
    let server = LlamaServer(
        configuration: configuration(executable: executable, pidFile: pidFile),
        launcher: FakeLauncher(process: process, recorder: LaunchRecorder()),
        health: FakeHealth(ready: true),
        ports: FakePorts(results: [.success(18080)])
    )
    _ = try await server.ensureRunning(model: installedModel())
    await server.stop()

    #expect(process.terminateCount == 1)
    #expect(!FileManager.default.fileExists(atPath: pidFile.path))
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPetLocal -destination 'platform=macOS' -derivedDataPath "$PWD/DerivedData" CODE_SIGNING_ALLOWED=NO -only-testing:DesktopPetLocalTests/LlamaServerTests`
Expected: FAIL to compile with `cannot find 'LlamaServerConfiguration'`.

- [ ] **Step 3: Write `LlamaServerConfiguration.swift`**

```swift
import Foundation

struct LlamaServerConfiguration: Equatable, Sendable {
    var executableURL: URL
    var modelURL: URL
    var port: Int
    var contextLength: Int
    var host: String = "127.0.0.1"
    var gpuLayers: Int = 99
    var extraArguments: [String] = []

    var arguments: [String] {
        [
            "-m", modelURL.path,
            "--host", host,
            "--port", String(port),
            "-c", String(contextLength),
            "-ngl", String(gpuLayers),
            "--no-webui"
        ] + extraArguments
    }

    static func bundledExecutable(in bundle: Bundle = .main) -> URL? {
        bundle.url(forResource: "llama-server", withExtension: nil, subdirectory: "Llama")
    }
}
```

If the Task 1 spike confirmed a different web-UI flag, replace `--no-webui` here and in the test before running Step 4.

- [ ] **Step 4: Write `LlamaServer.swift`**

```swift
import Darwin
import Foundation

enum LlamaServerState: Equatable, Sendable {
    case stopped
    case starting
    case ready(baseURL: URL, contextLength: Int)
    case stopping
    case failed(String)
}

enum LlamaServerError: Error, Equatable {
    case executableMissing
    case launchFailed(String)
}

protocol ServerRunning: Sendable {
    func stateStream() async -> AsyncStream<LlamaServerState>
    @discardableResult
    func ensureRunning(model: InstalledModel) async throws -> URL
    func stop() async
}

protocol LaunchedProcess: AnyObject, Sendable {
    var stdoutLines: AsyncStream<String> { get }
    var stderrLines: AsyncStream<String> { get }
    var isRunning: Bool { get }
    var processIdentifier: Int32 { get }
    func terminate()
    func forceKill()
    func waitForExit() async -> Int32
}

protocol ProcessLaunching: Sendable {
    func launch(executable: URL, arguments: [String]) throws -> any LaunchedProcess
}

protocol HealthProbing: Sendable {
    func isReady(at baseURL: URL) async -> Bool
    func contextLength(at baseURL: URL) async -> Int?
}

protocol PortAllocating: Sendable {
    func allocate() throws -> Int
}

struct ServerPidFile {
    let url: URL

    func write(pid: Int32) {
        try? String(pid).data(using: .utf8)?.write(to: url, options: .atomic)
    }

    func remove() {
        try? FileManager.default.removeItem(at: url)
    }

    func terminateOrphan(ifExecutableIs executableURL: URL) {
        guard
            let data = try? Data(contentsOf: url),
            let pid = Int32(
                String(decoding: data, as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            ),
            pid > 1
        else { return }

        var buffer = [UInt8](repeating: 0, count: Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return }
        let path = String(decoding: buffer[0..<Int(length)], as: UTF8.self)
        guard path.hasSuffix(executableURL.lastPathComponent) else { return }

        kill(pid, SIGTERM)
        for _ in 0..<20 {
            usleep(50_000)
            if kill(pid, 0) != 0 { return }
        }
        kill(pid, SIGKILL)
    }
}

actor LlamaServer: ServerRunning {
    struct Configuration: Sendable {
        var executableURL: URL
        var pidFileURL: URL
        var readinessTimeout: Duration = .seconds(90)
        var pollInterval: Duration = .milliseconds(250)
        var terminationGrace: Duration = .seconds(2)
        var launchAttempts = 3
    }

    private static let logTailLimit = 200

    private let configuration: Configuration
    private let launcher: any ProcessLaunching
    private let health: any HealthProbing
    private let ports: any PortAllocating
    private let pidFile: ServerPidFile

    private var process: (any LaunchedProcess)?
    private var currentModelID: String?
    private var state: LlamaServerState = .stopped
    private var continuations: [UUID: AsyncStream<LlamaServerState>.Continuation] = [:]
    private var logTail: [String] = []

    init(
        configuration: Configuration,
        launcher: any ProcessLaunching = FoundationProcessLauncher(),
        health: any HealthProbing = URLSessionHealthProbe(),
        ports: any PortAllocating = SystemPortAllocator()
    ) {
        self.configuration = configuration
        self.launcher = launcher
        self.health = health
        self.ports = ports
        self.pidFile = ServerPidFile(url: configuration.pidFileURL)
    }

    func stateStream() -> AsyncStream<LlamaServerState> {
        AsyncStream { continuation in
            continuation.yield(state)
            let id = UUID()
            continuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeContinuation(id) }
            }
        }
    }

    private func removeContinuation(_ id: UUID) {
        continuations[id] = nil
    }

    private func setState(_ newState: LlamaServerState) {
        state = newState
        for continuation in continuations.values { continuation.yield(newState) }
    }

    @discardableResult
    func ensureRunning(model: InstalledModel) async throws -> URL {
        if case .ready(let baseURL, _) = state, currentModelID == model.id {
            return baseURL
        }
        if process != nil || state != .stopped {
            await stop()
        }
        setState(.starting)
        pidFile.terminateOrphan(ifExecutableIs: configuration.executableURL)

        guard FileManager.default.isExecutableFile(atPath: configuration.executableURL.path) else {
            let message = "llama-server is missing. Run ./scripts/fetch-llama.sh"
            setState(.failed(message))
            throw LlamaServerError.executableMissing
        }

        var lastError = "llama-server failed to start."
        for _ in 0..<configuration.launchAttempts {
            let port: Int
            do {
                port = try ports.allocate()
            } catch {
                lastError = "No free port: \(error.localizedDescription)"
                continue
            }
            let baseURL = URL(string: "http://127.0.0.1:\(port)")!
            let serverConfiguration = LlamaServerConfiguration(
                executableURL: configuration.executableURL,
                modelURL: model.fileURL,
                port: port,
                contextLength: model.entry.contextLength
            )
            do {
                let launched = try launcher.launch(
                    executable: serverConfiguration.executableURL,
                    arguments: serverConfiguration.arguments
                )
                process = launched
                currentModelID = model.id
                observe(launched.stdoutLines)
                observe(launched.stderrLines)
                pidFile.write(pid: launched.processIdentifier)

                let deadline = ContinuousClock.now.advanced(by: configuration.readinessTimeout)
                var exited = false
                while ContinuousClock.now < deadline {
                    if !launched.isRunning {
                        lastError = "llama-server exited: \(logTail.suffix(4).joined(separator: " | "))"
                        exited = true
                        break
                    }
                    if await health.isReady(at: baseURL) {
                        let context = await health.contextLength(at: baseURL)
                            ?? model.entry.contextLength
                        setState(.ready(baseURL: baseURL, contextLength: context))
                        return baseURL
                    }
                    try? await Task.sleep(for: configuration.pollInterval)
                }
                if !exited {
                    lastError = "llama-server did not become ready in time."
                }
                launched.terminate()
                _ = await launched.waitForExit()
                process = nil
                currentModelID = nil
                pidFile.remove()
            } catch {
                lastError = error.localizedDescription
            }
        }
        setState(.failed(lastError))
        throw LlamaServerError.launchFailed(lastError)
    }

    func stop() async {
        setState(.stopping)
        if let process {
            process.terminate()
            let grace = configuration.terminationGrace
            let exited = await withTaskGroup(of: Bool.self) { group in
                group.addTask {
                    _ = await process.waitForExit()
                    return true
                }
                group.addTask {
                    try? await Task.sleep(for: grace)
                    return false
                }
                let first = await group.next() ?? false
                group.cancelAll()
                return first
            }
            if !exited { process.forceKill() }
        }
        process = nil
        currentModelID = nil
        logTail.removeAll()
        pidFile.remove()
        setState(.stopped)
    }

    private func observe(_ lines: AsyncStream<String>) {
        Task { [weak self] in
            for await line in lines {
                await self?.appendLog(line)
            }
        }
    }

    private func appendLog(_ line: String) {
        logTail.append(line)
        if logTail.count > Self.logTailLimit {
            logTail.removeFirst(logTail.count - Self.logTailLimit)
        }
    }
}

final class LineBufferBox: @unchecked Sendable {
    var buffer = LineBuffer()

    func consume(_ data: Data) -> [String] {
        buffer.consume(data)
    }
}

struct LineBuffer {
    private var buffer = Data()

    mutating func consume(_ data: Data) -> [String] {
        buffer.append(data)
        var lines: [String] = []
        while let newline = buffer.firstIndex(of: 0x0A) {
            var line = String(decoding: buffer[buffer.startIndex..<newline], as: UTF8.self)
            buffer.removeSubrange(buffer.startIndex...newline)
            if line.hasSuffix("\r") { line.removeLast() }
            lines.append(line)
        }
        return lines
    }
}

final class FoundationLaunchedProcess: LaunchedProcess, @unchecked Sendable {
    let stdoutLines: AsyncStream<String>
    let stderrLines: AsyncStream<String>

    private let process: Process
    private let stdoutContinuation: AsyncStream<String>.Continuation
    private let stderrContinuation: AsyncStream<String>.Continuation

    init(process: Process, stdout: FileHandle, stderr: FileHandle) {
        self.process = process
        var stdoutContinuation: AsyncStream<String>.Continuation!
        var stderrContinuation: AsyncStream<String>.Continuation!
        self.stdoutLines = AsyncStream { stdoutContinuation = $0 }
        self.stderrLines = AsyncStream { stderrContinuation = $0 }
        self.stdoutContinuation = stdoutContinuation
        self.stderrContinuation = stderrContinuation

        let stdoutBuffer = LineBufferBox()
        stdout.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                stdoutContinuation.finish()
                return
            }
            for line in stdoutBuffer.consume(data) {
                stdoutContinuation.yield(line)
            }
        }
        let stderrBuffer = LineBufferBox()
        stderr.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                stderrContinuation.finish()
                return
            }
            for line in stderrBuffer.consume(data) {
                stderrContinuation.yield(line)
            }
        }
    }

    var isRunning: Bool { process.isRunning }

    var processIdentifier: Int32 { process.processIdentifier }

    func terminate() {
        guard process.isRunning else { return }
        process.terminate()
    }

    func forceKill() {
        guard process.isRunning else { return }
        kill(process.processIdentifier, SIGKILL)
    }

    func waitForExit() async -> Int32 {
        guard process.isRunning else { return process.terminationStatus }
        return await withCheckedContinuation { continuation in
            process.terminationHandler = { finished in
                continuation.resume(returning: finished.terminationStatus)
            }
        }
    }
}

struct FoundationProcessLauncher: ProcessLaunching {
    func launch(executable: URL, arguments: [String]) throws -> any LaunchedProcess {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        try process.run()
        return FoundationLaunchedProcess(
            process: process,
            stdout: stdoutPipe.fileHandleForReading,
            stderr: stderrPipe.fileHandleForReading
        )
    }
}

struct URLSessionHealthProbe: HealthProbing {
    let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func isReady(at baseURL: URL) async -> Bool {
        var request = URLRequest(url: baseURL.appending(path: "health"))
        request.timeoutInterval = 2
        guard
            let (_, response) = try? await session.data(for: request),
            let http = response as? HTTPURLResponse
        else { return false }
        return (200..<300).contains(http.statusCode)
    }

    func contextLength(at baseURL: URL) async -> Int? {
        var request = URLRequest(url: baseURL.appending(path: "props"))
        request.timeoutInterval = 2
        guard
            let (data, response) = try? await session.data(for: request),
            let http = response as? HTTPURLResponse,
            (200..<300).contains(http.statusCode),
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let settings = object["default_generation_settings"] as? [String: Any],
            let context = settings["n_ctx"] as? Int
        else { return nil }
        return context
    }
}

struct SystemPortAllocator: PortAllocating {
    func allocate() throws -> Int {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw POSIXError(.EIO) }
        defer { close(descriptor) }

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = inet_addr("127.0.0.1")

        let bindResult = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else { throw POSIXError(.EADDRINUSE) }

        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameResult = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(descriptor, $0, &length)
            }
        }
        guard nameResult == 0 else { throw POSIXError(.EIO) }
        return Int(UInt16(bigEndian: address.sin_port))
    }
}
```

- [ ] **Step 5: Run the tests to verify they pass**

Run the Step 2 command.
Expected: PASS (6 tests).

- [ ] **Step 6: Commit**

```bash
git add DesktopPetLocal/Llama/LlamaServerConfiguration.swift DesktopPetLocal/Llama/LlamaServer.swift DesktopPetLocalTests/LlamaServerTests.swift
git commit -m "feat(local): add llama-server supervisor with health, pid, and port handling"
```

---

### Task 8: ChatSession state machine

**Files:**
- Create: `DesktopPetLocal/App/AppPreferences.swift`
- Create: `DesktopPetLocal/Chat/ChatSession.swift`
- Test: `DesktopPetLocalTests/ChatSessionTests.swift`

**Interfaces:**
- Consumes: `ChatEngine`, `ChatRequest`, `ChatEvent`, `ChatContext`, `Conversation`, `ConversationStoring`, `ConversationSummary`, `ModelCatalogEntry`, `InstalledModel`, `ModelStore`, `ServerRunning`, `LlamaServerState`.
- Produces: `AppPreferences`, `AppPreferencesStoring`, `UserDefaultsAppPreferencesStore`, `ChatAvailability`, `LocalChatPresentation` (`Phase`: `needsModel`/`connecting`/`ready`/`working`/`streaming`/`failed`; fields `conversationID`, `phase`, `errorMessage`), and `ChatSession` with `load()`, `send()`, `stop()`, `retryLast()`, `newConversation()`, `selectConversation(id:)`, `deleteCurrentConversation()`, `selectModel(id:)`, `setKeepsLatestReplyVisible(_:)`, published `composerText`, `conversations`, `conversation`, `availability`, `isStreaming`, `lastError`, `selectedModelID`, `keepsLatestReplyVisible`, `presentation`, and `canSend`.

- [ ] **Step 1: Write the failing tests**

`DesktopPetLocalTests/ChatSessionTests.swift`:

```swift
import Foundation
import Testing
@testable import DesktopPetLocal

private final class ScriptedEngine: ChatEngine, @unchecked Sendable {
    private let events: [ChatEvent]
    private let failure: (any Error)?
    private(set) var requests: [ChatRequest] = []

    init(events: [ChatEvent] = [.completed], failure: (any Error)? = nil) {
        self.events = events
        self.failure = failure
    }

    func stream(_ request: ChatRequest) -> AsyncThrowingStream<ChatEvent, Error> {
        requests.append(request)
        let events = events
        let failure = failure
        return AsyncThrowingStream { continuation in
            for event in events { continuation.yield(event) }
            if let failure {
                continuation.finish(throwing: failure)
            } else {
                continuation.finish()
            }
        }
    }
}

private actor ScriptedServer: ServerRunning {
    nonisolated func stateStream() -> AsyncStream<LlamaServerState> {
        AsyncStream { $0.finish() }
    }

    func ensureRunning(model: InstalledModel) async throws -> URL {
        URL(string: "http://127.0.0.1:18080")!
    }

    func stop() async {}
}

private final class InMemoryStore: ConversationStoring, @unchecked Sendable {
    var conversations: [Conversation] = []
    private(set) var saveOrder: [String] = []

    func loadAll() throws -> [Conversation] {
        conversations.sorted { $0.updatedAt > $1.updatedAt }
    }

    func save(_ conversation: Conversation) throws {
        conversations.removeAll { $0.id == conversation.id }
        conversations.append(conversation)
        saveOrder.append(conversation.id)
    }

    func delete(id: String) throws {
        conversations.removeAll { $0.id == id }
    }
}

private final class InMemoryPreferences: AppPreferencesStoring, @unchecked Sendable {
    var value = AppPreferences()
    func load() -> AppPreferences { value }
    func save(_ preferences: AppPreferences) { value = preferences }
}

private func catalogEntry(contextLength: Int = 8192) -> ModelCatalogEntry {
    ModelCatalogEntry(
        id: "test-model",
        displayName: "Test",
        fileName: "test.gguf",
        url: URL(string: "https://example.com/test.gguf")!,
        sha256: String(repeating: "a", count: 64),
        byteCount: 1,
        contextLength: contextLength,
        minimumMemoryGB: 8
    )
}

@MainActor
private func makeSession(
    engine: ScriptedEngine = ScriptedEngine(),
    store: InMemoryStore = InMemoryStore(),
    preferences: InMemoryPreferences = InMemoryPreferences(),
    contextLength: Int = 8192
) throws -> ChatSession {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let modelStore = try ModelStore(modelsDirectory: directory)
    let entry = catalogEntry(contextLength: contextLength)
    try Data(repeating: 0, count: 1).write(to: modelStore.fileURL(for: entry))
    preferences.value.selectedModelID = entry.id
    return ChatSession(
        engine: engine,
        server: ScriptedServer(),
        store: store,
        modelStore: modelStore,
        catalog: [entry],
        preferencesStore: preferences
    )
}

@MainActor
@Test func sendPersistsUserMessageAndStreamsAssistantReply() async throws {
    let engine = ScriptedEngine(events: [.delta("Hel"), .delta("lo"), .completed])
    let store = InMemoryStore()
    let session = try makeSession(engine: engine, store: store)
    await session.load()
    session.composerText = "Hi there"

    await session.send()

    #expect(session.composerText.isEmpty)
    #expect(session.conversation.title == "Hi there")
    #expect(session.conversation.messages.map(\.role) == [.user, .assistant])
    #expect(session.conversation.messages.last?.text == "Hello")
    #expect(session.conversation.messages.last?.isFailed == false)
    #expect(store.conversations.first?.messages.last?.text == "Hello")
    #expect(engine.requests.count == 1)
    #expect(engine.requests.first?.messages.last?.content == "Hi there")
    #expect(session.presentation.phase == .ready)
    #expect(!session.isStreaming)
}

@MainActor
@Test func streamFailureMarksAssistantMessageFailed() async throws {
    struct EngineFailure: Error {}
    let engine = ScriptedEngine(events: [.delta("partial")], failure: EngineFailure())
    let session = try makeSession(engine: engine)
    await session.load()
    session.composerText = "Hi"

    await session.send()

    #expect(session.conversation.messages.last?.isFailed == true)
    #expect(session.conversation.messages.last?.text == "partial")
    #expect(session.availability == .ready)
    #expect(session.lastError != nil)
}

@MainActor
@Test func oversizeMessageRestoresComposerWithoutPersisting() async throws {
    let engine = ScriptedEngine()
    let store = InMemoryStore()
    let session = try makeSession(engine: engine, store: store, contextLength: 1100)
    await session.load()
    session.composerText = String(repeating: "x", count: 20_000)

    await session.send()

    #expect(session.composerText.count == 20_000)
    #expect(session.conversation.messages.isEmpty)
    #expect(engine.requests.isEmpty)
    #expect(store.conversations.allSatisfy { $0.messages.isEmpty })
    #expect(session.lastError == "Message is too long for this model's context.")
}

@MainActor
@Test func retryRemovesFailedReplyAndResendsUserTurn() async throws {
    struct EngineFailure: Error {}
    let engine = ScriptedEngine(events: [.delta("bad")], failure: EngineFailure())
    let session = try makeSession(engine: engine)
    await session.load()
    session.composerText = "Question"
    await session.send()
    #expect(session.conversation.messages.count == 2)
    #expect(engine.requests.count == 1)

    await session.retryLast()

    #expect(engine.requests.count == 2)
    #expect(engine.requests.last?.messages.filter { $0.role == "user" }.count == 1)
    #expect(session.conversation.messages.map(\.role) == [.user, .assistant])
    #expect(session.conversation.messages.last?.isFailed == true)
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPetLocal -destination 'platform=macOS' -derivedDataPath "$PWD/DerivedData" CODE_SIGNING_ALLOWED=NO -only-testing:DesktopPetLocalTests/ChatSessionTests`
Expected: FAIL to compile with `cannot find 'ChatSession'`.

- [ ] **Step 3: Write `AppPreferences.swift`**

```swift
import Foundation

struct AppPreferences: Equatable, Sendable {
    var selectedModelID: String?
    var selectedConversationID: String?
    var keepsLatestReplyVisible: Bool = true
}

protocol AppPreferencesStoring: Sendable {
    func load() -> AppPreferences
    func save(_ preferences: AppPreferences)
}

struct UserDefaultsAppPreferencesStore: AppPreferencesStoring {
    private enum Key {
        static let selectedModelID = "local.selectedModelID"
        static let selectedConversationID = "local.selectedConversationID"
        static let keepsLatestReplyVisible = "local.keepsLatestReplyVisible"
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func load() -> AppPreferences {
        var preferences = AppPreferences()
        preferences.selectedModelID = defaults.string(forKey: Key.selectedModelID)
        preferences.selectedConversationID = defaults.string(forKey: Key.selectedConversationID)
        if defaults.object(forKey: Key.keepsLatestReplyVisible) != nil {
            preferences.keepsLatestReplyVisible = defaults.bool(
                forKey: Key.keepsLatestReplyVisible
            )
        }
        return preferences
    }

    func save(_ preferences: AppPreferences) {
        set(preferences.selectedModelID, forKey: Key.selectedModelID)
        set(preferences.selectedConversationID, forKey: Key.selectedConversationID)
        defaults.set(
            preferences.keepsLatestReplyVisible,
            forKey: Key.keepsLatestReplyVisible
        )
    }

    private func set(_ value: String?, forKey key: String) {
        if let value {
            defaults.set(value, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }
}
```

- [ ] **Step 4: Write `ChatSession.swift`**

```swift
import Combine
import Foundation

enum ChatAvailability: Equatable, Sendable {
    case needsModel
    case connecting
    case ready
    case failed(String)
}

struct LocalChatPresentation: Equatable, Sendable {
    enum Phase: Equatable, Sendable {
        case needsModel
        case connecting
        case ready
        case working
        case streaming
        case failed
    }

    var conversationID: String?
    var phase: Phase
    var errorMessage: String?
}

@MainActor
final class ChatSession: ObservableObject {
    @Published var composerText = ""
    @Published private(set) var conversations: [ConversationSummary] = []
    @Published private(set) var conversation = Conversation()
    @Published private(set) var availability: ChatAvailability = .needsModel
    @Published private(set) var isStreaming = false
    @Published private(set) var lastError: String?
    @Published private(set) var selectedModelID: String?
    @Published private(set) var keepsLatestReplyVisible = true
    @Published private(set) var presentation = LocalChatPresentation(
        conversationID: nil,
        phase: .needsModel
    )

    let catalog: [ModelCatalogEntry]

    private let engine: any ChatEngine
    private let server: any ServerRunning
    private let store: any ConversationStoring
    private let modelStore: ModelStore
    private let preferencesStore: any AppPreferencesStoring

    private var preferences = AppPreferences()
    private var serverBaseURL: URL?
    private var streamTask: Task<Void, Never>?
    private var serverObservationTask: Task<Void, Never>?

    var canSend: Bool {
        availability == .ready && streamTask == nil
    }

    init(
        engine: any ChatEngine,
        server: any ServerRunning,
        store: any ConversationStoring,
        modelStore: ModelStore,
        catalog: [ModelCatalogEntry],
        preferencesStore: any AppPreferencesStoring
    ) {
        self.engine = engine
        self.server = server
        self.store = store
        self.modelStore = modelStore
        self.catalog = catalog
        self.preferencesStore = preferencesStore
    }

    func load() async {
        preferences = preferencesStore.load()
        keepsLatestReplyVisible = preferences.keepsLatestReplyVisible
        selectedModelID = preferences.selectedModelID

        let stored = (try? store.loadAll()) ?? []
        conversations = stored.map(Self.summary)
        if let selected = preferences.selectedConversationID,
           let match = stored.first(where: { $0.id == selected }) {
            conversation = match
        } else if let newest = stored.first {
            conversation = newest
        } else {
            conversation = Conversation()
            try? store.save(conversation)
        }
        preferences.selectedConversationID = conversation.id
        preferencesStore.save(preferences)
        refreshConversationList()

        observeServer()
        await startServerIfPossible()
        updatePresentation()
    }

    func send() async {
        let text = composerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, canSend else { return }
        composerText = ""
        await submit(text)
    }

    func stop() {
        streamTask?.cancel()
    }

    func retryLast() async {
        guard streamTask == nil else { return }
        if let last = conversation.messages.last, last.role == .assistant {
            conversation.messages.removeLast()
        }
        guard let lastUser = conversation.messages.last, lastUser.role == .user else {
            updatePresentation()
            return
        }
        conversation.messages.removeLast()
        await submit(lastUser.text)
    }

    func newConversation() {
        guard streamTask == nil else { return }
        conversation = Conversation()
        persist()
        updatePresentation()
    }

    func selectConversation(id: String) {
        guard streamTask == nil,
              let selected = (try? store.loadAll())?.first(where: { $0.id == id })
        else { return }
        conversation = selected
        preferences.selectedConversationID = id
        preferencesStore.save(preferences)
        updatePresentation()
    }

    func deleteCurrentConversation() {
        guard streamTask == nil else { return }
        try? store.delete(id: conversation.id)
        refreshConversationList()
        if let newest = (try? store.loadAll())?.first {
            conversation = newest
        } else {
            conversation = Conversation()
            try? store.save(conversation)
            refreshConversationList()
        }
        preferences.selectedConversationID = conversation.id
        preferencesStore.save(preferences)
        updatePresentation()
    }

    func selectModel(id: String) {
        guard streamTask == nil else { return }
        preferences.selectedModelID = id
        selectedModelID = id
        preferencesStore.save(preferences)
        guard installedModel(id: id) != nil else {
            availability = .needsModel
            updatePresentation()
            return
        }
        serverBaseURL = nil
        Task { [weak self] in
            guard let self else { return }
            await self.server.stop()
            await self.startServerIfPossible()
            self.updatePresentation()
        }
    }

    func setKeepsLatestReplyVisible(_ enabled: Bool) {
        guard keepsLatestReplyVisible != enabled else { return }
        keepsLatestReplyVisible = enabled
        preferences.keepsLatestReplyVisible = enabled
        preferencesStore.save(preferences)
    }

    func clearError() {
        lastError = nil
        updatePresentation()
    }

    private func submit(_ text: String) async {
        lastError = nil
        guard
            let model = selectedInstalledModel(),
            let baseURL = serverBaseURL ?? (try? await server.ensureRunning(model: model))
        else {
            composerText = text
            lastError = "The model server is not ready."
            updatePresentation()
            return
        }
        serverBaseURL = baseURL

        let prospect = conversation.messages + [ChatMessage(role: .user, text: text)]
        do {
            _ = try ChatContext.wireMessages(
                systemPrompt: OpenAIChatEngine.systemPrompt,
                history: prospect,
                contextLength: model.entry.contextLength
            )
        } catch {
            composerText = text
            lastError = "Message is too long for this model's context."
            updatePresentation()
            return
        }

        conversation.messages.append(ChatMessage(role: .user, text: text))
        if conversation.title == Conversation.untitled {
            conversation.title = Conversation.title(from: text)
        }
        conversation.updatedAt = Date()
        persist()
        updatePresentation(phaseOverride: .working)

        let request = ChatRequest(
            baseURL: baseURL,
            model: model.entry.id,
            messages: (try? ChatContext.wireMessages(
                systemPrompt: OpenAIChatEngine.systemPrompt,
                history: conversation.messages,
                contextLength: model.entry.contextLength
            )) ?? []
        )
        streamTask = Task { [weak self] in
            guard let self else { return }
            await self.streamResponse(request)
        }
        await streamTask?.value
        streamTask = nil
        updatePresentation()
    }

    private func streamResponse(_ request: ChatRequest) async {
        let assistantID = UUID()
        var started = false
        var text = ""
        do {
            for try await event in engine.stream(request) {
                try Task.checkCancellation()
                switch event {
                case .delta(let delta):
                    if !started {
                        started = true
                        conversation.messages.append(
                            ChatMessage(id: assistantID, role: .assistant, text: "")
                        )
                        updatePresentation(phaseOverride: .streaming)
                    }
                    text += delta
                    if let index = conversation.messages.lastIndex(where: { $0.id == assistantID }) {
                        conversation.messages[index].text = text
                    }
                case .completed:
                    break
                }
            }
        } catch is CancellationError {
            if started { finalizeAssistant(id: assistantID, failed: false) }
        } catch {
            if started {
                finalizeAssistant(id: assistantID, failed: true)
            }
            lastError = error.localizedDescription
        }
        conversation.updatedAt = Date()
        persist()
    }

    private func finalizeAssistant(id: UUID, failed: Bool) {
        guard let index = conversation.messages.lastIndex(where: { $0.id == id }) else { return }
        conversation.messages[index].isFailed = failed
    }

    private func persist() {
        do {
            try store.save(conversation)
        } catch {
            lastError = error.localizedDescription
        }
        refreshConversationList()
        preferences.selectedConversationID = conversation.id
        preferencesStore.save(preferences)
    }

    private func refreshConversationList() {
        conversations = ((try? store.loadAll()) ?? []).map(Self.summary)
    }

    private static func summary(_ conversation: Conversation) -> ConversationSummary {
        ConversationSummary(
            id: conversation.id,
            title: conversation.title,
            updatedAt: conversation.updatedAt
        )
    }

    private func observeServer() {
        serverObservationTask?.cancel()
        serverObservationTask = Task { [weak self] in
            guard let self else { return }
            let states = await self.server.stateStream()
            for await state in states {
                guard !Task.isCancelled else { return }
                self.apply(serverState: state)
            }
        }
    }

    private func apply(serverState: LlamaServerState) {
        switch serverState {
        case .stopped:
            if selectedModelID == nil { availability = .needsModel }
        case .starting, .stopping:
            availability = .connecting
        case .ready(let baseURL, _):
            serverBaseURL = baseURL
            availability = .ready
        case .failed(let message):
            serverBaseURL = nil
            availability = .failed(message)
            lastError = message
        }
        updatePresentation()
    }

    private func startServerIfPossible() async {
        guard
            let selectedModelID,
            let model = installedModel(id: selectedModelID)
        else {
            availability = .needsModel
            return
        }
        availability = .connecting
        do {
            serverBaseURL = try await server.ensureRunning(model: model)
            availability = .ready
        } catch {
            availability = .failed(error.localizedDescription)
            lastError = error.localizedDescription
        }
    }

    private func selectedInstalledModel() -> InstalledModel? {
        guard let selectedModelID else { return nil }
        return installedModel(id: selectedModelID)
    }

    private func installedModel(id: String) -> InstalledModel? {
        guard
            let entry = catalog.first(where: { $0.id == id }),
            modelStore.isInstalled(entry)
        else { return nil }
        return InstalledModel(entry: entry, fileURL: modelStore.fileURL(for: entry))
    }

    private func updatePresentation(phaseOverride: LocalChatPresentation.Phase? = nil) {
        let phase: LocalChatPresentation.Phase
        if let phaseOverride {
            phase = phaseOverride
        } else if case .failed = availability {
            phase = .failed
        } else if streamTask != nil {
            phase = isStreaming ? .streaming : .working
        } else {
            switch availability {
            case .needsModel: phase = .needsModel
            case .connecting: phase = .connecting
            case .ready: phase = .ready
            case .failed: phase = .failed
            }
        }
        isStreaming = phase == .streaming
        presentation = LocalChatPresentation(
            conversationID: conversation.id,
            phase: phase,
            errorMessage: lastError
        )
    }
}
```

- [ ] **Step 5: Run the tests to verify they pass**

Run the Step 2 command.
Expected: PASS (4 tests).

- [ ] **Step 6: Commit**

```bash
git add DesktopPetLocal/App/AppPreferences.swift DesktopPetLocal/Chat/ChatSession.swift DesktopPetLocalTests/ChatSessionTests.swift
git commit -m "feat(local): add chat session state machine and preferences"
```

---

### Task 9: Local character adapter

**Files:**
- Create: `DesktopPetLocal/Character/LocalCharacterAdapter.swift`
- Test: `DesktopPetLocalTests/LocalCharacterAdapterTests.swift`

**Interfaces:**
- Consumes: `LocalChatPresentation` from Task 8; reused `CharacterSnapshot`, `CharacterEvent`, `CharacterMode`, `CharacterRenderPolicy`, `CharacterAvatar`, `CharacterScale` from the shared character files.
- Produces: `LocalCharacterConfiguration`, `LocalCharacterAdapter` with `hydrate(presentation:configuration:)`, `runtimeBecameReady(presentation:configuration:)`, `update(presentation:configuration:)`, and `snapshot`.

- [ ] **Step 1: Write the failing tests**

`DesktopPetLocalTests/LocalCharacterAdapterTests.swift`:

```swift
import Foundation
import Testing
@testable import DesktopPetLocal

@MainActor
private final class Recorder {
    var snapshots: [CharacterSnapshot] = []
    var events: [CharacterEvent] = []
}

@MainActor
private func makeAdapter() -> (LocalCharacterAdapter, Recorder) {
    let recorder = Recorder()
    let adapter = LocalCharacterAdapter(
        onSnapshot: { recorder.snapshots.append($0) },
        onEvent: { recorder.events.append($0) }
    )
    return (adapter, recorder)
}

private func presentation(
    _ phase: LocalChatPresentation.Phase,
    conversationID: String? = "chat-1"
) -> LocalChatPresentation {
    LocalChatPresentation(conversationID: conversationID, phase: phase, errorMessage: nil)
}

@MainActor
@Test func hydratePublishesReadySnapshot() {
    let (adapter, recorder) = makeAdapter()
    adapter.hydrate(presentation: presentation(.ready), configuration: .default)

    #expect(recorder.snapshots.count == 1)
    #expect(recorder.snapshots.first?.mode == .ready)
    #expect(recorder.snapshots.first?.isStreaming == false)
    #expect(recorder.snapshots.first?.hasActiveTool == false)
    #expect(recorder.events.isEmpty)
}

@MainActor
@Test func streamingMapsToWorkingMode() {
    let (adapter, recorder) = makeAdapter()
    adapter.hydrate(presentation: presentation(.ready), configuration: .default)
    adapter.update(presentation: presentation(.streaming), configuration: .default)

    #expect(recorder.snapshots.last?.mode == .working)
    #expect(recorder.snapshots.last?.isStreaming == true)
}

@MainActor
@Test func completionEmitsSingleTurnCompletedEvent() {
    let (adapter, recorder) = makeAdapter()
    adapter.hydrate(presentation: presentation(.ready), configuration: .default)
    adapter.update(presentation: presentation(.working), configuration: .default)
    adapter.update(presentation: presentation(.streaming), configuration: .default)
    adapter.update(presentation: presentation(.ready), configuration: .default)
    adapter.update(presentation: presentation(.ready), configuration: .default)

    #expect(recorder.events.map(\.kind) == [.turnCompleted])
}

@MainActor
@Test func failureEmitsTurnFailedEvent() {
    let (adapter, recorder) = makeAdapter()
    adapter.hydrate(presentation: presentation(.ready), configuration: .default)
    adapter.update(presentation: presentation(.streaming), configuration: .default)
    adapter.update(presentation: presentation(.failed), configuration: .default)

    #expect(recorder.events.map(\.kind) == [.turnFailed])
    #expect(recorder.snapshots.last?.mode == .error)
}

@MainActor
@Test func conversationChangeAdvancesContextEpoch() {
    let (adapter, recorder) = makeAdapter()
    adapter.hydrate(presentation: presentation(.ready), configuration: .default)
    adapter.update(presentation: presentation(.ready, conversationID: "chat-2"), configuration: .default)

    let epochs = recorder.snapshots.map(\.contextEpoch)
    #expect(epochs == [0, 1])
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPetLocal -destination 'platform=macOS' -derivedDataPath "$PWD/DerivedData" CODE_SIGNING_ALLOWED=NO -only-testing:DesktopPetLocalTests/LocalCharacterAdapterTests`
Expected: FAIL to compile with `cannot find 'LocalCharacterAdapter'`.

- [ ] **Step 3: Write `LocalCharacterAdapter.swift`**

```swift
import Foundation

struct LocalCharacterConfiguration: Equatable, Sendable {
    var reducedMotion: Bool
    var renderPolicy: CharacterRenderPolicy
    var avatar: CharacterAvatar
    var scale: CharacterScale
    var dancing: Bool

    static let `default` = LocalCharacterConfiguration(
        reducedMotion: false,
        renderPolicy: .active,
        avatar: .female,
        scale: .medium,
        dancing: false
    )
}

@MainActor
final class LocalCharacterAdapter {
    private struct SnapshotContent: Equatable {
        let contextEpoch: UInt64
        let mode: CharacterMode
        let isStreaming: Bool
        let reducedMotion: Bool
        let renderPolicy: CharacterRenderPolicy
        let avatar: CharacterAvatar
        let scale: CharacterScale
        let dancing: Bool
    }

    private let onSnapshot: @MainActor (CharacterSnapshot) -> Void
    private let onEvent: @MainActor (CharacterEvent) -> Void

    private(set) var snapshot: CharacterSnapshot?
    private var content: SnapshotContent?
    private var revision: UInt64 = 0
    private var contextEpoch: UInt64 = 0
    private var nextEventSequence: UInt64 = 0
    private var previousConversationID: String?
    private var previousPhase: LocalChatPresentation.Phase?
    private var hydrated = false

    init(
        onSnapshot: @escaping @MainActor (CharacterSnapshot) -> Void,
        onEvent: @escaping @MainActor (CharacterEvent) -> Void
    ) {
        self.onSnapshot = onSnapshot
        self.onEvent = onEvent
    }

    func hydrate(
        presentation: LocalChatPresentation,
        configuration: LocalCharacterConfiguration
    ) {
        apply(
            presentation: presentation,
            configuration: configuration,
            suppressEvents: true,
            forceSnapshot: true
        )
        hydrated = true
    }

    func runtimeBecameReady(
        presentation: LocalChatPresentation,
        configuration: LocalCharacterConfiguration
    ) {
        guard hydrated else {
            hydrate(presentation: presentation, configuration: configuration)
            return
        }
        apply(
            presentation: presentation,
            configuration: configuration,
            suppressEvents: true,
            forceSnapshot: true
        )
    }

    func update(
        presentation: LocalChatPresentation,
        configuration: LocalCharacterConfiguration
    ) {
        guard hydrated else {
            hydrate(presentation: presentation, configuration: configuration)
            return
        }
        apply(
            presentation: presentation,
            configuration: configuration,
            suppressEvents: false,
            forceSnapshot: false
        )
    }

    private func apply(
        presentation: LocalChatPresentation,
        configuration: LocalCharacterConfiguration,
        suppressEvents: Bool,
        forceSnapshot: Bool
    ) {
        if previousConversationID != presentation.conversationID {
            contextEpoch &+= 1
            previousPhase = nil
        }

        if !suppressEvents, let previousPhase, previousPhase != presentation.phase {
            if presentation.phase == .ready,
               previousPhase == .working || previousPhase == .streaming {
                emit(.turnCompleted)
            } else if presentation.phase == .failed, previousPhase != .failed {
                emit(.turnFailed)
            }
        }

        previousConversationID = presentation.conversationID
        previousPhase = presentation.phase

        let newContent = SnapshotContent(
            contextEpoch: contextEpoch,
            mode: CharacterMode(presentation.phase),
            isStreaming: presentation.phase == .streaming,
            reducedMotion: configuration.reducedMotion,
            renderPolicy: configuration.renderPolicy,
            avatar: configuration.avatar,
            scale: configuration.scale,
            dancing: configuration.dancing
        )
        if content != nil, content != newContent {
            revision &+= 1
        }
        guard forceSnapshot || content != newContent || snapshot == nil else { return }
        content = newContent
        let newSnapshot = CharacterSnapshot(
            revision: revision,
            contextEpoch: contextEpoch,
            mode: newContent.mode,
            isStreaming: newContent.isStreaming,
            hasActiveTool: false,
            reducedMotion: newContent.reducedMotion,
            renderPolicy: newContent.renderPolicy,
            avatar: newContent.avatar,
            scale: newContent.scale,
            dancing: newContent.dancing
        )
        snapshot = newSnapshot
        onSnapshot(newSnapshot)
    }

    private func emit(_ kind: CharacterEventKind) {
        onEvent(CharacterEvent(
            sequence: nextEventSequence,
            contextEpoch: contextEpoch,
            kind: kind
        ))
        nextEventSequence &+= 1
    }
}

private extension CharacterMode {
    init(_ phase: LocalChatPresentation.Phase) {
        switch phase {
        case .needsModel: self = .needsFolder
        case .connecting: self = .connecting
        case .ready: self = .ready
        case .working, .streaming: self = .working
        case .failed: self = .error
        }
    }
}
```

The `CharacterSnapshot`, `CharacterEvent`, and `CharacterEventKind` initializers are the shared ones from `DesktopPet/Character/CharacterProtocol.swift`; check their parameter labels there before running the tests.

- [ ] **Step 4: Run the tests to verify they pass**

Run the Step 2 command.
Expected: PASS (5 tests).

- [ ] **Step 5: Commit**

```bash
git add DesktopPetLocal/Character/LocalCharacterAdapter.swift DesktopPetLocalTests/LocalCharacterAdapterTests.swift
git commit -m "feat(local): map chat state onto the character protocol"
```

---

### Task 10: Trimmed character panel and character controller

**Files:**
- Create: `DesktopPetLocal/Character/CharacterPanel.swift` (copied from `DesktopPet/Character/CharacterPanel.swift`, then trimmed)
- Create: `DesktopPetLocal/Character/CharacterController.swift`
- Test: `DesktopPetLocalTests/CharacterControllerTests.swift`

**Interfaces:**
- Consumes: `CharacterWebViewHost`, `CharacterInteractionOverlayDelegate`, `CharacterInteractionGeometry`, `CharacterPlacement`, `CharacterPreferences`, `CharacterPreferencesStoring`, `CharacterLegacyPositionStoring`, `CharacterWebViewHostStatus`, `CharacterRendererMessage` (all shared), plus `LocalCharacterAdapter` and `LocalChatPresentation`.
- Produces: `CharacterPanel` (no voice conformance), `CharacterController` with `onOpenConversation`, `onRequestMenu`, `onCharacterFrameChanged` closures; `avatar`, `scale`, `clickThrough`, `pausedAnimations`, `forceReducedMotion`, `effectiveReducedMotion`, `canRetryCharacter`; methods `selectAvatar(_:)`, `selectScale(_:)`, `setClickThrough(_:)`, `setPausedAnimations(_:)`, `setReducedMotion(_:)`, `setDancing(_:)`, `resetPosition()`, `retryCharacter()`, `dispose()`; and `LocalCharacterRenderPolicy.resolve(pausedAnimations:phase:)`.

- [ ] **Step 1: Write the failing test**

`DesktopPetLocalTests/CharacterControllerTests.swift`:

```swift
import Testing
@testable import DesktopPetLocal

@Test func renderPolicyFollowsPauseAndActivity() {
    #expect(
        LocalCharacterRenderPolicy.resolve(pausedAnimations: true, phase: .streaming)
            == .suspended
    )
    #expect(
        LocalCharacterRenderPolicy.resolve(pausedAnimations: false, phase: .streaming)
            == .active
    )
    #expect(
        LocalCharacterRenderPolicy.resolve(pausedAnimations: false, phase: .working)
            == .active
    )
    #expect(
        LocalCharacterRenderPolicy.resolve(pausedAnimations: false, phase: .ready)
            == .idle
    )
    #expect(
        LocalCharacterRenderPolicy.resolve(pausedAnimations: false, phase: .connecting)
            == .idle
    )
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPetLocal -destination 'platform=macOS' -derivedDataPath "$PWD/DerivedData" CODE_SIGNING_ALLOWED=NO -only-testing:DesktopPetLocalTests/CharacterControllerTests`
Expected: FAIL to compile with `cannot find 'LocalCharacterRenderPolicy'`.

- [ ] **Step 3: Copy and trim the panel**

Run: `cp DesktopPet/Character/CharacterPanel.swift DesktopPetLocal/Character/CharacterPanel.swift`

Apply exactly three edits to the copy:

1. Change `final class CharacterPanel: NSPanel, VoiceMediaViewMounting {` to `final class CharacterPanel: NSPanel {`.
2. Delete the two stored properties:

```swift
    private var voiceMediaView: NSView?
    private var voiceMediaConstraints: [NSLayoutConstraint] = []
```

3. Delete the entire block from `func mountVoiceMediaView(_ view: NSView) {` through the closing brace of `private func removeVoiceMediaView()`, including the `override func close()` in between. Everything else in the file (interaction geometry, `CharacterInteractionPanel`, `CharacterNativeFallbackView`) stays byte-identical.

Verify: `rg -n "VoiceMedia|voiceMedia" DesktopPetLocal/Character/CharacterPanel.swift` prints nothing.

- [ ] **Step 4: Write `CharacterController.swift`**

```swift
import AppKit
import Combine

enum LocalCharacterRenderPolicy {
    static func resolve(
        pausedAnimations: Bool,
        phase: LocalChatPresentation.Phase
    ) -> CharacterRenderPolicy {
        if pausedAnimations { return .suspended }
        switch phase {
        case .working, .streaming: return .active
        case .needsModel, .connecting, .ready, .failed: return .idle
        }
    }
}

@MainActor
final class CharacterController: NSObject {
    var onOpenConversation: (() -> Void)?
    var onRequestMenu: ((NSEvent, NSView) -> Void)?
    var onCharacterFrameChanged: ((NSRect, NSRect) -> Void)?

    private let chat: ChatSession
    private let preferencesStore: any CharacterPreferencesStoring
    private let bundle: Bundle

    private var preferences: CharacterPreferences
    private var characterPanel: CharacterPanel!
    private var interactionPanel: CharacterInteractionPanel!
    private var webViewHost: CharacterWebViewHost?
    private var rendererStatus: CharacterWebViewHostStatus = .loading
    private var hostRecreationFailed = false
    private var adapter: LocalCharacterAdapter!
    private var cancellables: Set<AnyCancellable> = []
    private var dancing = false
    private var disposed = false
    private lazy var nativeFallbackView = CharacterNativeFallbackView(frame: .zero)

    var avatar: CharacterAvatar { preferences.avatar }
    var scale: CharacterScale { preferences.scale }
    var clickThrough: Bool { preferences.clickThrough }
    var pausedAnimations: Bool { preferences.pausedAnimations }
    var forceReducedMotion: Bool { preferences.forceReducedMotion }
    var effectiveReducedMotion: Bool {
        preferences.forceReducedMotion
            || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }
    var canRetryCharacter: Bool {
        rendererStatus == .fallback
            && (webViewHost != nil
                || (!hostRecreationFailed && CharacterWebViewHost.resourceURL(in: bundle) != nil))
    }

    init(
        chat: ChatSession,
        preferencesStore: any CharacterPreferencesStoring = UserDefaultsCharacterPreferencesStore(),
        bundle: Bundle = .main
    ) {
        self.chat = chat
        self.preferencesStore = preferencesStore
        self.bundle = bundle
        preferences = preferencesStore.load()
        if preferences.resetLaunchControls() {
            _ = preferencesStore.save(preferences)
        }
        super.init()
        configure()
    }

    func dispose() {
        guard !disposed else { return }
        disposed = true
        cancellables.removeAll()
        interactionPanel?.interactionOverlay.delegate = nil
        if let interactionPanel {
            characterPanel?.removeChildWindow(interactionPanel)
            interactionPanel.close()
        }
        interactionPanel = nil
        webViewHost?.dispose()
        webViewHost = nil
        characterPanel?.close()
        characterPanel = nil
    }

    func selectAvatar(_ avatar: CharacterAvatar) {
        guard preferences.avatar != avatar else { return }
        preferences.avatar = avatar
        persist()
        refresh()
    }

    func selectScale(_ scale: CharacterScale) {
        guard preferences.scale != scale else { return }
        preferences.scale = scale
        persist()
        repositionCharacter()
    }

    func setClickThrough(_ enabled: Bool) {
        guard preferences.clickThrough != enabled else { return }
        preferences.clickThrough = enabled
        interactionPanel.setClickThrough(enabled)
        persist()
    }

    func setPausedAnimations(_ enabled: Bool) {
        guard preferences.pausedAnimations != enabled else { return }
        preferences.pausedAnimations = enabled
        persist()
        refresh()
    }

    func setReducedMotion(_ enabled: Bool) {
        guard preferences.forceReducedMotion != enabled else { return }
        preferences.forceReducedMotion = enabled
        persist()
        refresh()
    }

    func setDancing(_ enabled: Bool) {
        guard dancing != enabled else { return }
        dancing = enabled
        refresh()
    }

    func resetPosition() {
        let screens = NSScreen.screens.map(\.characterGeometry)
        guard let screen = CharacterPlacement.resolveScreen(
            savedNumber: preferences.screenNumber,
            referenceFrame: characterPanel.frame,
            screens: screens,
            mainScreenNumber: NSScreen.main?.characterGeometry.number
        ) else { return }
        characterPanel.setFrameOrigin(
            CharacterPlacement.resetOrigin(
                size: characterPanel.frame.size,
                in: screen.visibleFrame
            )
        )
        saveCharacterPosition(on: screen)
        notifyFrameChanged(on: screen)
    }

    func retryCharacter() {
        guard rendererStatus == .fallback, canRetryCharacter else { return }
        if let webViewHost {
            rendererStatus = .loading
            characterPanel.installRendererView(nativeFallbackView)
            webViewHost.retry()
            return
        }
        guard
            CharacterWebViewHost.resourceURL(in: bundle) != nil,
            let replacement = CharacterWebViewHost(frame: .zero, bundle: bundle)
        else {
            hostRecreationFailed = true
            rendererStatus = .fallback
            characterPanel.installRendererView(nativeFallbackView)
            return
        }
        replacement.delegate = self
        webViewHost = replacement
        hostRecreationFailed = false
        rendererStatus = .loading
        characterPanel.installRendererView(nativeFallbackView)
    }

    private func configure() {
        let frame = resolvedCharacterFrame()
        let host = CharacterWebViewHost(frame: .zero, bundle: bundle)
        webViewHost = host
        rendererStatus = host == nil ? .fallback : .loading
        host?.delegate = self

        characterPanel = CharacterPanel(frame: frame, rendererView: nativeFallbackView)
        interactionPanel = CharacterInteractionPanel(
            rendererFrame: frame,
            clickThrough: preferences.clickThrough
        )
        interactionPanel.interactionOverlay.delegate = self
        characterPanel.addChildWindow(interactionPanel, ordered: .above)

        adapter = LocalCharacterAdapter(
            onSnapshot: { [weak self] snapshot in
                self?.webViewHost?.replaceSnapshot(snapshot)
            },
            onEvent: { [weak self] event in
                self?.webViewHost?.enqueue(event)
            }
        )
        adapter.hydrate(
            presentation: chat.presentation,
            configuration: snapshotConfiguration()
        )
        chat.$presentation
            .dropFirst()
            .sink { [weak self] presentation in
                guard let self, !self.disposed else { return }
                self.adapter.update(
                    presentation: presentation,
                    configuration: self.snapshotConfiguration()
                )
            }
            .store(in: &cancellables)

        characterPanel.orderFrontRegardless()
        notifyFrameChanged()
    }

    private func snapshotConfiguration() -> LocalCharacterConfiguration {
        LocalCharacterConfiguration(
            reducedMotion: effectiveReducedMotion,
            renderPolicy: LocalCharacterRenderPolicy.resolve(
                pausedAnimations: preferences.pausedAnimations,
                phase: chat.presentation.phase
            ),
            avatar: preferences.avatar,
            scale: preferences.scale,
            dancing: dancing
        )
    }

    private func refresh() {
        adapter.update(
            presentation: chat.presentation,
            configuration: snapshotConfiguration()
        )
    }

    private func persist() {
        _ = preferencesStore.save(preferences)
    }

    private func resolvedCharacterFrame() -> NSRect {
        let screens = NSScreen.screens.map(\.characterGeometry)
        if let placement = CharacterPlacement.characterFrame(
            preferences: preferences,
            currentFrame: characterPanel?.frame,
            screens: screens,
            mainScreenNumber: NSScreen.main?.characterGeometry.number
        ) {
            return placement.frame
        }
        let visibleFrame = NSScreen.main?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        return NSRect(
            origin: CharacterPlacement.resetOrigin(
                size: preferences.scale.windowSize,
                in: visibleFrame
            ),
            size: preferences.scale.windowSize
        )
    }

    private func repositionCharacter() {
        guard !disposed else { return }
        characterPanel.setFrame(resolvedCharacterFrame(), display: true)
        interactionPanel.align(to: characterPanel.frame)
        saveCharacterPosition()
        notifyFrameChanged()
    }

    private func moveCharacter(by delta: NSPoint) {
        guard !disposed else { return }
        let proposed = characterPanel.frame.offsetBy(dx: delta.x, dy: delta.y)
        let screens = NSScreen.screens.map(\.characterGeometry)
        guard let screen = CharacterPlacement.resolveScreen(
            savedNumber: nil,
            referenceFrame: proposed,
            screens: screens,
            mainScreenNumber: NSScreen.main?.characterGeometry.number
        ) else { return }
        characterPanel.setFrameOrigin(
            CharacterPlacement.clampedOrigin(
                proposed.origin,
                size: proposed.size,
                in: screen.visibleFrame
            )
        )
        saveCharacterPosition(on: screen)
        notifyFrameChanged(on: screen)
    }

    private func saveCharacterPosition(on knownScreen: CharacterScreenGeometry? = nil) {
        let screens = NSScreen.screens.map(\.characterGeometry)
        let screen = knownScreen ?? CharacterPlacement.resolveScreen(
            savedNumber: nil,
            referenceFrame: characterPanel.frame,
            screens: screens,
            mainScreenNumber: NSScreen.main?.characterGeometry.number
        )
        guard
            let screen,
            let position = CharacterPlacement.normalizedPosition(
                for: characterPanel.frame.origin,
                size: characterPanel.frame.size,
                in: screen.visibleFrame
            )
        else { return }
        preferences.position = position
        preferences.screenNumber = screen.number
        persist()
    }

    private func notifyFrameChanged(on knownScreen: CharacterScreenGeometry? = nil) {
        let screens = NSScreen.screens.map(\.characterGeometry)
        let screen = knownScreen ?? CharacterPlacement.resolveScreen(
            savedNumber: nil,
            referenceFrame: characterPanel.frame,
            screens: screens,
            mainScreenNumber: NSScreen.main?.characterGeometry.number
        )
        guard let screen else { return }
        onCharacterFrameChanged?(characterPanel.frame, screen.visibleFrame)
    }
}

extension CharacterController: CharacterInteractionOverlayDelegate {
    func characterInteractionOverlayDidRequestConversation(
        _ overlay: CharacterInteractionOverlay
    ) {
        onOpenConversation?()
    }

    func characterInteractionOverlay(
        _ overlay: CharacterInteractionOverlay,
        didRequestMenuFor event: NSEvent
    ) {
        onRequestMenu?(event, overlay)
    }

    func characterInteractionOverlay(
        _ overlay: CharacterInteractionOverlay,
        didDragBy delta: NSPoint
    ) {
        moveCharacter(by: delta)
    }

    func characterInteractionOverlay(
        _ overlay: CharacterInteractionOverlay,
        didHoverAtScreenPoint point: NSPoint?
    ) {
        let normalized = CharacterInteractionGeometry.normalizedPointer(
            point,
            in: characterPanel.frame
        )
        webViewHost?.replacePointer(
            normalized.flatMap { CharacterPointer(x: $0.x, y: $0.y) }
        )
    }

    func characterInteractionOverlay(
        _ overlay: CharacterInteractionOverlay,
        didChangeDirectInteraction isActive: Bool
    ) {}
}

extension CharacterController: CharacterWebViewHostDelegate {
    func characterWebViewHost(
        _ host: CharacterWebViewHost,
        didChangeStatus status: CharacterWebViewHostStatus
    ) {
        guard host === webViewHost else { return }
        rendererStatus = status
        if status == .ready {
            characterPanel.installRendererView(host.view)
        } else {
            characterPanel.installRendererView(nativeFallbackView)
        }
    }

    func characterWebViewHost(
        _ host: CharacterWebViewHost,
        didReceive message: CharacterRendererMessage
    ) {
        guard host === webViewHost, case .ready = message else { return }
        adapter.runtimeBecameReady(
            presentation: chat.presentation,
            configuration: snapshotConfiguration()
        )
    }
}
```

- [ ] **Step 5: Run the test and build**

Run: `xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPetLocal -destination 'platform=macOS' -derivedDataPath "$PWD/DerivedData" CODE_SIGNING_ALLOWED=NO -only-testing:DesktopPetLocalTests/CharacterControllerTests`
Expected: PASS (1 test) and the whole target compiles with the trimmed panel.

- [ ] **Step 6: Commit**

```bash
git add DesktopPetLocal/Character/CharacterPanel.swift DesktopPetLocal/Character/CharacterController.swift DesktopPetLocalTests/CharacterControllerTests.swift
git commit -m "feat(local): add trimmed character panel and window controller"
```

---

### Task 11: Chat panel and SwiftUI surface

**Files:**
- Create: `DesktopPetLocal/UI/ChatPanelController.swift`
- Create: `DesktopPetLocal/UI/ChatView.swift`
- Test: `DesktopPetLocalTests/ChatPanelTests.swift`

**Interfaces:**
- Consumes: `ChatSession`, `CharacterPlacement.conversationPlacement`, `CharacterConversationSide`.
- Produces: `ChatSurfaceSection`, `ChatSurfaceLayout.sections(for:)`, `ChatPanel`, `ChatPanelController(session:)` with `activateFromCharacter()`, `setAnchor(characterFrame:visibleFrame:)`, `collapse()`, `dispose()`, `isVisible`.

- [ ] **Step 1: Write the failing tests**

`DesktopPetLocalTests/ChatPanelTests.swift`:

```swift
import Testing
@testable import DesktopPetLocal

@Test func mirroredLayoutPutsComposerNearestTheCharacter() {
    #expect(ChatSurfaceLayout.sections(for: .above) == [.replies, .composer])
    #expect(ChatSurfaceLayout.sections(for: .below) == [.composer, .replies])
}

@Test func panelUsesTheSharedSurfaceMetrics() {
    #expect(ChatPanel.surfaceWidth == 340)
    #expect(ChatPanel.minimumHeight == 120)
    #expect(ChatPanel.maximumHeight == 300)
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPetLocal -destination 'platform=macOS' -derivedDataPath "$PWD/DerivedData" CODE_SIGNING_ALLOWED=NO -only-testing:DesktopPetLocalTests/ChatPanelTests`
Expected: FAIL to compile with `cannot find 'ChatSurfaceLayout'`.

- [ ] **Step 3: Write `ChatView.swift`**

```swift
import SwiftUI

enum ChatSurfaceSection: Equatable, Sendable {
    case replies
    case composer
}

enum ChatSurfaceLayout {
    static func sections(for side: CharacterConversationSide) -> [ChatSurfaceSection] {
        switch side {
        case .above: return [.replies, .composer]
        case .below: return [.composer, .replies]
        }
    }
}

struct ChatView: View {
    @ObservedObject var session: ChatSession
    var side: CharacterConversationSide
    var onDismiss: () -> Void
    var onOpenModelManager: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(ChatSurfaceLayout.sections(for: side), id: \.self) { section in
                switch section {
                case .replies:
                    replies
                case .composer:
                    composer
                }
            }
        }
        .padding(10)
        .frame(width: ChatPanel.surfaceWidth)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    @ViewBuilder
    private var replies: some View {
        if let message = session.conversation.messages.last {
            ScrollView {
                Text(message.text.isEmpty ? "…" : message.text)
                    .font(.system(size: 13))
                    .foregroundStyle(message.isFailed ? .red : .primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .accessibilityLabel("Desktop Pet says")
            }
            .frame(maxHeight: 160)
        } else {
            Text(statusText)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var composer: some View {
        if session.availability == .needsModel {
            Button("Choose a Model…", action: onOpenModelManager)
        } else {
            HStack(spacing: 6) {
                TextField("Message…", text: $session.composerText, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...5)
                    .onSubmit(send)
                    .disabled(!session.canSend)
                if session.isStreaming {
                    Button("Stop") { session.stop() }
                } else {
                    Button("Send", action: send)
                        .disabled(!session.canSend || trimmed.isEmpty)
                }
            }
            if let error = session.lastError {
                Text(error)
                    .font(.system(size: 11))
                    .foregroundStyle(.red)
                    .lineLimit(2)
            }
        }
    }

    private var trimmed: String {
        session.composerText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var statusText: String {
        switch session.availability {
        case .needsModel: "Download a model to start chatting."
        case .connecting: "Starting the model…"
        case .ready: "Say something."
        case .failed(let message): message
        }
    }

    private func send() {
        guard !trimmed.isEmpty else { return }
        Task { await session.send() }
    }
}
```

- [ ] **Step 4: Write `ChatPanelController.swift`**

```swift
import AppKit
import Combine
import SwiftUI

@MainActor
final class ChatPanel: NSPanel {
    static let surfaceWidth: CGFloat = 340
    static let minimumHeight: CGFloat = 120
    static let maximumHeight: CGFloat = 300
    static let defaultSize = NSSize(width: surfaceWidth, height: minimumHeight)

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        animationBehavior = .none
        hidesOnDeactivate = false
    }

    override func cancelOperation(_ sender: Any?) {
        orderOut(nil)
    }
}

@MainActor
final class ChatPanelController: NSObject {
    private let session: ChatSession
    private let panel: ChatPanel
    private let onOpenModelManager: () -> Void
    private var hostingController: NSHostingController<ChatView>!
    private var anchorCharacterFrame: NSRect?
    private var anchorVisibleFrame: NSRect?
    private var currentSide: CharacterConversationSide = .above
    private var cancellables: Set<AnyCancellable> = []
    private var disposed = false

    var isVisible: Bool { panel.isVisible }

    init(
        session: ChatSession,
        onOpenModelManager: @escaping () -> Void
    ) {
        self.session = session
        self.onOpenModelManager = onOpenModelManager
        panel = ChatPanel(contentRect: NSRect(origin: .zero, size: ChatPanel.defaultSize))
        super.init()

        hostingController = NSHostingController(rootView: makeRootView(side: currentSide))
        panel.contentViewController = hostingController
        panel.delegate = self

        session.$presentation
            .sink { [weak self] _ in
                self?.refitAndPosition()
            }
            .store(in: &cancellables)
        session.$conversation
            .sink { [weak self] _ in
                self?.refitAndPosition()
            }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification, object: panel)
            .sink { [weak self] _ in
                self?.handleFocusLoss()
            }
            .store(in: &cancellables)
    }

    func activateFromCharacter() {
        guard !disposed else { return }
        session.clearError()
        NSApplication.shared.activate(ignoringOtherApps: true)
        refitAndPosition()
        panel.makeKeyAndOrderFront(nil)
    }

    func setAnchor(characterFrame: NSRect, visibleFrame: NSRect) {
        anchorCharacterFrame = characterFrame
        anchorVisibleFrame = visibleFrame
        if panel.isVisible { refitAndPosition() }
    }

    func collapse() {
        panel.orderOut(nil)
    }

    func dispose() {
        guard !disposed else { return }
        disposed = true
        cancellables.removeAll()
        panel.delegate = nil
        panel.contentViewController = nil
        panel.close()
        hostingController = nil
    }

    private func handleFocusLoss() {
        if session.keepsLatestReplyVisible {
            return
        }
        collapse()
    }

    private func refitAndPosition() {
        guard !disposed else { return }
        hostingController.view.layoutSubtreeIfNeeded()
        let fitting = hostingController.view.fittingSize
        let height = min(max(fitting.height, ChatPanel.minimumHeight), ChatPanel.maximumHeight)
        let size = NSSize(width: ChatPanel.surfaceWidth, height: height)

        guard let characterFrame = anchorCharacterFrame ?? fallbackCharacterFrame(),
              let visibleFrame = anchorVisibleFrame ?? NSScreen.main?.visibleFrame
        else { return }
        let placement = CharacterPlacement.conversationPlacement(
            surfaceSize: size,
            characterFrame: characterFrame,
            visibleFrame: visibleFrame
        )
        if placement.side != currentSide {
            currentSide = placement.side
            hostingController.rootView = makeRootView(side: placement.side)
        }
        panel.setContentSize(size)
        panel.setFrame(placement.frame, display: false)
    }

    private func makeRootView(side: CharacterConversationSide) -> ChatView {
        ChatView(
            session: session,
            side: side,
            onDismiss: { [weak self] in self?.collapse() },
            onOpenModelManager: onOpenModelManager
        )
    }

    private func fallbackCharacterFrame() -> NSRect? {
        guard let visibleFrame = NSScreen.main?.visibleFrame else { return nil }
        return NSRect(
            x: visibleFrame.midX,
            y: visibleFrame.midY,
            width: 220,
            height: 352
        )
    }
}

extension ChatPanelController: NSWindowDelegate {}
```

- [ ] **Step 5: Run the tests and build**

Run: `xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPetLocal -destination 'platform=macOS' -derivedDataPath "$PWD/DerivedData" CODE_SIGNING_ALLOWED=NO -only-testing:DesktopPetLocalTests/ChatPanelTests`
Expected: PASS (2 tests).

- [ ] **Step 6: Commit**

```bash
git add DesktopPetLocal/UI/ChatPanelController.swift DesktopPetLocal/UI/ChatView.swift DesktopPetLocalTests/ChatPanelTests.swift DesktopPetLocal/Chat/ChatSession.swift
git commit -m "feat(local): add mirrored chat panel and composer"
```

---

### Task 12: Shared menu and model manager

**Files:**
- Create: `DesktopPetLocal/UI/MenuController.swift`
- Create: `DesktopPetLocal/UI/ModelManagerView.swift`
- Test: `DesktopPetLocalTests/MenuSnapshotTests.swift`

**Interfaces:**
- Consumes: `ChatAvailability`, `ConversationSummary`, `ModelCatalogEntry`, `ModelInstaller`, `ModelStore`, `CharacterAvatar`, `CharacterScale`, `MenuSnapshot.CharacterSection`.
- Produces: `MenuCommand`, `MenuSnapshot` (+ `.placeholder`), `MenuSnapshotBuilder.make(...)`, `MenuSnapshotBuilder.serverLabel(_:)`, `MenuController(snapshotProvider:commandHandler:)` with `menu` and `presentContextMenu(for:in:)`, `ModelManagerModel`, `ModelManagerView`, `ModelManagerWindowController`.

- [ ] **Step 1: Write the failing tests**

`DesktopPetLocalTests/MenuSnapshotTests.swift`:

```swift
import Foundation
import Testing
@testable import DesktopPetLocal

private func catalogEntry(_ id: String, _ name: String) -> ModelCatalogEntry {
    ModelCatalogEntry(
        id: id,
        displayName: name,
        fileName: "\(id).gguf",
        url: URL(string: "https://example.com/\(id).gguf")!,
        sha256: String(repeating: "a", count: 64),
        byteCount: 1,
        contextLength: 8192,
        minimumMemoryGB: 8
    )
}

@Test func serverLabelReflectsAvailability() {
    #expect(MenuSnapshotBuilder.serverLabel(.ready) == "ready")
    #expect(MenuSnapshotBuilder.serverLabel(.connecting) == "starting")
    #expect(MenuSnapshotBuilder.serverLabel(.needsModel) == "needs a model")
    #expect(MenuSnapshotBuilder.serverLabel(.failed("boom")) == "failed: boom")
}

@Test func snapshotDiagnosticsNameServerModelAndFolder() {
    let snapshot = MenuSnapshotBuilder.make(
        availability: .ready,
        selectedModelID: "b",
        models: [catalogEntry("a", "Alpha"), catalogEntry("b", "Beta")],
        installedModelIDs: ["a"],
        conversations: [],
        selectedConversationID: nil,
        keepsLatestReplyVisible: true,
        character: MenuSnapshot.CharacterSection(
            avatar: .female,
            scale: .medium,
            clickThrough: false,
            pausedAnimations: false,
            forceReducedMotion: false,
            effectiveReducedMotion: false,
            dancing: false,
            canRetryCharacter: false
        ),
        modelsDirectory: "/tmp/models"
    )
    #expect(snapshot.diagnostics.contains("Server: ready"))
    #expect(snapshot.diagnostics.contains("Model: Beta"))
    #expect(snapshot.diagnostics.contains("/tmp/models"))
    #expect(snapshot.installedModelIDs == ["a"])
}

@Test func snapshotCarriesCheckmarkInputs() {
    let snapshot = MenuSnapshotBuilder.make(
        availability: .needsModel,
        selectedModelID: nil,
        models: [catalogEntry("a", "Alpha")],
        installedModelIDs: [],
        conversations: [
            ConversationSummary(id: "c1", title: "First", updatedAt: Date())
        ],
        selectedConversationID: "c1",
        keepsLatestReplyVisible: false,
        character: MenuSnapshot.CharacterSection(
            avatar: .male,
            scale: .small,
            clickThrough: true,
            pausedAnimations: true,
            forceReducedMotion: true,
            effectiveReducedMotion: true,
            dancing: false,
            canRetryCharacter: true
        ),
        modelsDirectory: "/tmp/models"
    )
    #expect(snapshot.selectedConversationID == "c1")
    #expect(snapshot.keepsLatestReplyVisible == false)
    #expect(snapshot.character.avatar == .male)
    #expect(snapshot.character.canRetryCharacter == true)
    #expect(snapshot.diagnostics.contains("Model: none selected"))
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPetLocal -destination 'platform=macOS' -derivedDataPath "$PWD/DerivedData" CODE_SIGNING_ALLOWED=NO -only-testing:DesktopPetLocalTests/MenuSnapshotTests`
Expected: FAIL to compile with `cannot find 'MenuSnapshotBuilder'`.

- [ ] **Step 3: Write `MenuController.swift`**

```swift
import AppKit
import Foundation

struct MenuSnapshot: Equatable {
    struct CharacterSection: Equatable {
        var avatar: CharacterAvatar
        var scale: CharacterScale
        var clickThrough: Bool
        var pausedAnimations: Bool
        var forceReducedMotion: Bool
        var effectiveReducedMotion: Bool
        var dancing: Bool
        var canRetryCharacter: Bool
    }

    var availability: ChatAvailability
    var selectedModelID: String?
    var models: [ModelCatalogEntry]
    var installedModelIDs: Set<String>
    var conversations: [ConversationSummary]
    var selectedConversationID: String?
    var keepsLatestReplyVisible: Bool
    var character: CharacterSection
    var diagnostics: String

    static let placeholder = MenuSnapshot(
        availability: .needsModel,
        selectedModelID: nil,
        models: [],
        installedModelIDs: [],
        conversations: [],
        selectedConversationID: nil,
        keepsLatestReplyVisible: true,
        character: CharacterSection(
            avatar: .female,
            scale: .medium,
            clickThrough: false,
            pausedAnimations: false,
            forceReducedMotion: false,
            effectiveReducedMotion: false,
            dancing: false,
            canRetryCharacter: false
        ),
        diagnostics: "Server: unavailable"
    )
}

enum MenuSnapshotBuilder {
    static func make(
        availability: ChatAvailability,
        selectedModelID: String?,
        models: [ModelCatalogEntry],
        installedModelIDs: Set<String>,
        conversations: [ConversationSummary],
        selectedConversationID: String?,
        keepsLatestReplyVisible: Bool,
        character: MenuSnapshot.CharacterSection,
        modelsDirectory: String
    ) -> MenuSnapshot {
        var lines = ["Server: \(serverLabel(availability))"]
        if let selectedModelID {
            let name = models.first(where: { $0.id == selectedModelID })?.displayName
            lines.append("Model: \(name ?? selectedModelID)")
        } else {
            lines.append("Model: none selected")
        }
        lines.append("Models folder: \(modelsDirectory)")
        return MenuSnapshot(
            availability: availability,
            selectedModelID: selectedModelID,
            models: models,
            installedModelIDs: installedModelIDs,
            conversations: conversations,
            selectedConversationID: selectedConversationID,
            keepsLatestReplyVisible: keepsLatestReplyVisible,
            character: character,
            diagnostics: lines.joined(separator: "\n")
        )
    }

    static func serverLabel(_ availability: ChatAvailability) -> String {
        switch availability {
        case .needsModel: "needs a model"
        case .connecting: "starting"
        case .ready: "ready"
        case .failed(let message): "failed: \(message)"
        }
    }
}

enum MenuCommand: Equatable {
    case openConversation
    case newConversation
    case selectConversation(String)
    case deleteConversation
    case selectModel(String)
    case openModelManager
    case restartServer
    case stopServer
    case selectAvatar(CharacterAvatar)
    case selectScale(CharacterScale)
    case setClickThrough(Bool)
    case setPausedAnimations(Bool)
    case setReducedMotion(Bool)
    case setDancing(Bool)
    case resetPosition
    case retryCharacter
    case copyDiagnostics
    case quit
}

@MainActor
final class MenuController: NSObject {
    typealias SnapshotProvider = @MainActor () -> MenuSnapshot
    typealias CommandHandler = @MainActor (MenuCommand) -> Void

    let menu = NSMenu()

    private let snapshotProvider: SnapshotProvider
    private let commandHandler: CommandHandler
    private var snapshot = MenuSnapshot.placeholder

    init(
        snapshotProvider: @escaping SnapshotProvider,
        commandHandler: @escaping CommandHandler
    ) {
        self.snapshotProvider = snapshotProvider
        self.commandHandler = commandHandler
        super.init()
        menu.autoenablesItems = false
        menu.delegate = self
        rebuild()
    }

    func presentContextMenu(for event: NSEvent, in view: NSView) {
        rebuild()
        NSMenu.popUpContextMenu(menu, with: event, for: view)
    }

    private func rebuild() {
        snapshot = snapshotProvider()
        menu.removeAllItems()

        menu.addItem(item("Open Conversation", .openConversation))
        menu.addItem(.separator())

        let chat = NSMenu()
        chat.autoenablesItems = false
        chat.addItem(item("New Conversation", .newConversation, enabled: snapshot.availability != .connecting))
        if !snapshot.conversations.isEmpty {
            chat.addItem(.separator())
            for conversation in snapshot.conversations.prefix(10) {
                chat.addItem(item(
                    conversation.title,
                    .selectConversation(conversation.id),
                    enabled: snapshot.availability != .connecting,
                    checked: conversation.id == snapshot.selectedConversationID
                ))
            }
        }
        chat.addItem(.separator())
        chat.addItem(item("Delete Current Conversation", .deleteConversation))
        menu.addItem(submenu("Chat", chat))

        let model = NSMenu()
        model.autoenablesItems = false
        for entry in snapshot.models {
            model.addItem(item(
                entry.displayName,
                .selectModel(entry.id),
                enabled: snapshot.installedModelIDs.contains(entry.id),
                checked: entry.id == snapshot.selectedModelID
            ))
        }
        if !snapshot.models.isEmpty { model.addItem(.separator()) }
        model.addItem(item("Download Models…", .openModelManager))
        model.addItem(item("Restart Server", .restartServer))
        model.addItem(item("Stop Server", .stopServer))
        menu.addItem(submenu("Model", model))

        let character = snapshot.character
        let characterMenu = NSMenu()
        characterMenu.autoenablesItems = false
        characterMenu.addItem(item("Female", .selectAvatar(.female), checked: character.avatar == .female))
        characterMenu.addItem(item("Male", .selectAvatar(.male), checked: character.avatar == .male))
        characterMenu.addItem(.separator())
        characterMenu.addItem(item("Small", .selectScale(.small), checked: character.scale == .small))
        characterMenu.addItem(item("Medium", .selectScale(.medium), checked: character.scale == .medium))
        characterMenu.addItem(item("Large", .selectScale(.large), checked: character.scale == .large))
        characterMenu.addItem(.separator())
        characterMenu.addItem(item("Click Through", .setClickThrough(!character.clickThrough), checked: character.clickThrough))
        characterMenu.addItem(item("Pause Animations", .setPausedAnimations(!character.pausedAnimations), checked: character.pausedAnimations))
        characterMenu.addItem(item("Reduce Motion", .setReducedMotion(!character.forceReducedMotion), checked: character.forceReducedMotion))
        characterMenu.addItem(item("Dancing", .setDancing(!character.dancing), enabled: !character.effectiveReducedMotion, checked: character.dancing))
        characterMenu.addItem(.separator())
        characterMenu.addItem(item("Reset Position", .resetPosition))
        if character.canRetryCharacter {
            characterMenu.addItem(item("Retry Character", .retryCharacter))
        }
        menu.addItem(submenu("Character", characterMenu))

        let status = NSMenu()
        for line in snapshot.diagnostics.components(separatedBy: "\n") {
            let info = NSMenuItem(title: line, action: nil, keyEquivalent: "")
            info.isEnabled = false
            status.addItem(info)
        }
        status.addItem(.separator())
        status.addItem(item("Copy Diagnostics", .copyDiagnostics))
        menu.addItem(submenu("Status", status))

        menu.addItem(.separator())
        menu.addItem(item("Quit", .quit))
    }

    private func submenu(_ title: String, _ submenu: NSMenu) -> NSMenuItem {
        let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        parent.submenu = submenu
        return parent
    }

    private func item(
        _ title: String,
        _ command: MenuCommand,
        enabled: Bool = true,
        checked: Bool = false
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(performCommand(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = CommandBox(command)
        item.isEnabled = enabled
        item.state = checked ? .on : .off
        return item
    }

    @objc private func performCommand(_ sender: NSMenuItem) {
        guard let box = sender.representedObject as? CommandBox else { return }
        commandHandler(box.command)
    }
}

extension MenuController: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        rebuild()
    }
}

private final class CommandBox: NSObject {
    let command: MenuCommand

    init(_ command: MenuCommand) {
        self.command = command
    }
}
```

- [ ] **Step 4: Write `ModelManagerView.swift`**

```swift
import AppKit
import Combine
import SwiftUI

@MainActor
final class ModelManagerModel: ObservableObject {
    @Published private(set) var installedModelIDs: Set<String> = []

    let catalog: [ModelCatalogEntry]
    let installer: ModelInstaller

    private let store: ModelStore

    init(installer: ModelInstaller, store: ModelStore) {
        self.installer = installer
        self.store = store
        self.catalog = installer.catalog
        refresh()
    }

    func refresh() {
        installedModelIDs = Set(catalog.filter(store.isInstalled).map(\.id))
    }

    func download(_ entry: ModelCatalogEntry) {
        installer.download(entry)
    }

    func cancel(_ entry: ModelCatalogEntry) {
        installer.cancel(entry)
    }

    func delete(_ entry: ModelCatalogEntry) {
        try? installer.delete(entry)
        refresh()
    }
}

struct ModelManagerView: View {
    @ObservedObject var model: ModelManagerModel
    var onUse: (ModelCatalogEntry) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Models")
                .font(.title3.bold())
            ForEach(model.catalog) { entry in
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.displayName)
                        Text("\(entry.byteCount / 1_000_000) MB · context \(entry.contextLength) · needs \(entry.minimumMemoryGB) GB RAM")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    controls(for: entry)
                }
            }
            if !model.installedModelIDs.isEmpty {
                Text("Models are stored in Application Support and never leave this Mac.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(width: 480)
    }

    @ViewBuilder
    private func controls(for entry: ModelCatalogEntry) -> some View {
        let installed = model.installedModelIDs.contains(entry.id)
        switch model.installer.phase(for: entry) {
        case .downloading(let progress):
            ProgressView(value: progress)
                .frame(width: 100)
            Button("Cancel") { model.cancel(entry) }
        case .installing:
            ProgressView()
                .controlSize(.small)
        case .failed(let message):
            Text(message)
                .font(.caption)
                .foregroundStyle(.red)
                .lineLimit(2)
            Button("Retry") { model.download(entry) }
        case .idle where installed:
            Button("Use") { onUse(entry) }
            Button("Delete") { model.delete(entry) }
        case .idle:
            Button("Download") { model.download(entry) }
        }
    }
}

@MainActor
final class ModelManagerWindowController: NSObject {
    private let window: NSWindow
    private let model: ModelManagerModel
    private var cancellables: Set<AnyCancellable> = []

    init(
        installer: ModelInstaller,
        store: ModelStore,
        onUse: @escaping (ModelCatalogEntry) -> Void
    ) {
        model = ModelManagerModel(installer: installer, store: store)
        let hosting = NSHostingController(rootView: ModelManagerView(
            model: model,
            onUse: onUse
        ))
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 320),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "Models"
        window.contentViewController = hosting
        window.isReleasedWhenClosed = false
        super.init()

        installer.$phases
            .sink { [weak self] _ in
                self?.model.refresh()
            }
            .store(in: &cancellables)
    }

    func show() {
        model.refresh()
        window.center()
        NSApplication.shared.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func dispose() {
        cancellables.removeAll()
        window.close()
    }
}
```

- [ ] **Step 5: Run the tests to verify they pass**

Run the Step 2 command.
Expected: PASS (3 tests).

- [ ] **Step 6: Commit**

```bash
git add DesktopPetLocal/UI/MenuController.swift DesktopPetLocal/UI/ModelManagerView.swift DesktopPetLocalTests/MenuSnapshotTests.swift
git commit -m "feat(local): add shared menu and model manager"
```

---

### Task 13: App wiring, termination, check script, and smoke checklist

**Files:**
- Modify: `DesktopPetLocal/App/LocalPetApp.swift`
- Modify: `DesktopPetLocal/Chat/ChatSession.swift`
- Create: `scripts/check-local`
- Create: `docs/local-pet-smoke.md`

**Interfaces:**
- Consumes: every service from Tasks 1–12.
- Produces: a runnable app that wires `ChatSession`, `CharacterController`, `ChatPanelController`, `MenuController`, `ModelInstaller`, `ModelManagerWindowController`, and `LlamaServer`; `ChatSession.clearError()`, `restartServer()`, `stopServer()`, `shutdown()`; `scripts/check-local`.

- [ ] **Step 1: Add the missing ChatSession methods**

Modify `DesktopPetLocal/Chat/ChatSession.swift` by adding:

```swift
    func restartServer() {
        Task { [weak self] in
            guard let self else { return }
            await self.server.stop()
            await self.startServerIfPossible()
            self.updatePresentation()
        }
    }

    func stopServer() {
        Task { [weak self] in
            guard let self else { return }
            await self.server.stop()
            self.serverBaseURL = nil
            self.availability = self.selectedModelID == nil
                ? .needsModel
                : .failed("Server stopped.")
            self.updatePresentation()
        }
    }

    func shutdown() async {
        streamTask?.cancel()
        streamTask = nil
        serverObservationTask?.cancel()
        await server.stop()
    }
```

- [ ] **Step 2: Replace `LocalPetApp.swift` with the full wiring**

```swift
import AppKit
import SwiftUI

@main
struct LocalPetApp: App {
    @NSApplicationDelegateAdaptor(LocalPetAppDelegate.self) private var appDelegate

    var body: some Scene {
        Settings {
            EmptyView()
        }
        .commands {
            CommandGroup(replacing: .appSettings) {}
        }
    }
}

@MainActor
final class LocalPetAppDelegate: NSObject, NSApplicationDelegate {
    private var session: ChatSession?
    private var characterController: CharacterController?
    private var chatPanelController: ChatPanelController?
    private var menuController: MenuController?
    private var statusItem: NSStatusItem?
    private var modelInstaller: ModelInstaller?
    private var modelStore: ModelStore?
    private var modelManagerController: ModelManagerWindowController?
    private var isTerminating = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.accessory)
        do {
            let preferencesStore = UserDefaultsAppPreferencesStore()
            let catalog = try ModelCatalog.load()
            let conversationStore = try FileConversationStore.applicationDefault()
            let modelStore = try ModelStore.applicationDefault()
            let installer = ModelInstaller(catalog: catalog, store: modelStore)
            let base = FileManager.default
                .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appending(path: "DesktopPetLocal")
            let server = LlamaServer(configuration: LlamaServer.Configuration(
                executableURL: LlamaServerConfiguration.bundledExecutable()
                    ?? URL(fileURLWithPath: "/nonexistent/llama-server"),
                pidFileURL: base.appending(path: "server.pid")
            ))
            let session = ChatSession(
                engine: OpenAIChatEngine(transport: URLSessionChatTransport()),
                server: server,
                store: conversationStore,
                modelStore: modelStore,
                catalog: catalog,
                preferencesStore: preferencesStore
            )
            let character = CharacterController(chat: session)
            let chatPanel = ChatPanelController(
                session: session,
                onOpenModelManager: { [weak self] in self?.showModelManager() }
            )
            character.onOpenConversation = { [weak chatPanel] in
                chatPanel?.activateFromCharacter()
            }
            character.onCharacterFrameChanged = { [weak chatPanel] frame, visible in
                chatPanel?.setAnchor(characterFrame: frame, visibleFrame: visible)
            }
            let menu = MenuController(
                snapshotProvider: { [weak self] in self?.makeSnapshot() ?? .placeholder },
                commandHandler: { [weak self] command in self?.handle(command) }
            )
            character.onRequestMenu = { [weak menu] event, view in
                menu?.presentContextMenu(for: event, in: view)
            }
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            item.button?.image = NSImage(
                systemSymbolName: "pawprint.fill",
                accessibilityDescription: "Desktop Pet"
            )
            item.button?.toolTip = "Desktop Pet"
            item.menu = menu.menu

            self.session = session
            self.characterController = character
            self.chatPanelController = chatPanel
            self.menuController = menu
            self.statusItem = item
            self.modelInstaller = installer
            self.modelStore = modelStore

            Task { await session.load() }
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !isTerminating else { return .terminateLater }
        isTerminating = true
        Task {
            await session?.shutdown()
            characterController?.dispose()
            chatPanelController?.dispose()
            modelManagerController?.dispose()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    private func showModelManager() {
        guard let installer = modelInstaller, let modelStore, let session else { return }
        if modelManagerController == nil {
            modelManagerController = ModelManagerWindowController(
                installer: installer,
                store: modelStore,
                onUse: { [weak session] entry in
                    session?.selectModel(id: entry.id)
                }
            )
        }
        modelManagerController?.show()
    }

    private func makeSnapshot() -> MenuSnapshot {
        guard let session, let character = characterController, let modelStore else {
            return .placeholder
        }
        let installed = Set(
            session.catalog
                .filter(modelStore.isInstalled)
                .map(\.id)
        )
        return MenuSnapshotBuilder.make(
            availability: session.availability,
            selectedModelID: session.selectedModelID,
            models: session.catalog,
            installedModelIDs: installed,
            conversations: session.conversations,
            selectedConversationID: session.conversation.id,
            keepsLatestReplyVisible: session.keepsLatestReplyVisible,
            character: MenuSnapshot.CharacterSection(
                avatar: character.avatar,
                scale: character.scale,
                clickThrough: character.clickThrough,
                pausedAnimations: character.pausedAnimations,
                forceReducedMotion: character.forceReducedMotion,
                effectiveReducedMotion: character.effectiveReducedMotion,
                dancing: false,
                canRetryCharacter: character.canRetryCharacter
            ),
            modelsDirectory: modelStore.modelsDirectory.path
        )
    }

    private func handle(_ command: MenuCommand) {
        guard let session, let character = characterController else { return }
        switch command {
        case .openConversation:
            chatPanelController?.activateFromCharacter()
        case .newConversation:
            session.newConversation()
        case .selectConversation(let id):
            session.selectConversation(id: id)
        case .deleteConversation:
            session.deleteCurrentConversation()
        case .selectModel(let id):
            session.selectModel(id: id)
        case .openModelManager:
            showModelManager()
        case .restartServer:
            session.restartServer()
        case .stopServer:
            session.stopServer()
        case .selectAvatar(let avatar):
            character.selectAvatar(avatar)
        case .selectScale(let scale):
            character.selectScale(scale)
        case .setClickThrough(let enabled):
            character.setClickThrough(enabled)
        case .setPausedAnimations(let enabled):
            character.setPausedAnimations(enabled)
        case .setReducedMotion(let enabled):
            character.setReducedMotion(enabled)
        case .setDancing(let enabled):
            character.setDancing(enabled)
        case .resetPosition:
            character.resetPosition()
        case .retryCharacter:
            character.retryCharacter()
        case .copyDiagnostics:
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(makeSnapshot().diagnostics, forType: .string)
        case .quit:
            NSApplication.shared.terminate(nil)
        }
    }
}
```

`CharacterController` already defaults its preferences store and bundle, so the app delegate constructs it with `CharacterController(chat: session)`.

- [ ] **Step 3: Write `scripts/check-local`**

```sh
#!/bin/sh
set -eu

repo_root=$(CDPATH= cd -P "$(dirname "$0")/.." && pwd)
cd "$repo_root"

xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPetLocal \
  -destination 'platform=macOS' \
  -derivedDataPath "$repo_root/DerivedData" \
  CODE_SIGNING_ALLOWED=NO

xcodebuild build \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPetLocal \
  -configuration Release \
  -derivedDataPath "$repo_root/DerivedData" \
  CODE_SIGNING_ALLOWED=NO
```

Run: `chmod +x scripts/check-local && ./scripts/check-local`
Expected: `** TEST SUCCEEDED **` then `** BUILD SUCCEEDED **`.

- [ ] **Step 4: Write the smoke checklist**

`docs/local-pet-smoke.md`:

```markdown
# Desktop Pet Local Smoke Checklist

Run after `scripts/check-local` and `./scripts/fetch-llama.sh`.

1. Launch DesktopPetLocal from Xcode with no models installed. The character
   appears; the chat panel offers "Choose a Model…"; no server process starts.
2. Download the default model from Model Manager. Progress advances; on
   completion the button changes to Use/Delete.
3. Choose Use. The menu Status shows Server: starting, then ready. The pet
   stops showing the needs-model state.
4. Open the conversation from the status item and by left-clicking the
   character. Send a message. Tokens stream; the reply bubble updates; the pet
   switches to the working mode and reacts when the turn completes.
5. Press Stop mid-reply. The partial reply remains and the composer re-enables.
6. Kill the llama-server process from Activity Monitor. Status shows failed;
   Restart Server recovers without relaunching the app.
7. Create a second conversation, switch between conversations via Chat ▸
   Recent, and delete one. Relaunch the app and confirm history persists.
8. Toggle Click Through; confirm the character stops accepting clicks and the
   status item still works. Toggle Pause Animations and Reduce Motion.
9. Quit the app. Confirm no llama-server process remains (`pgrep -fl llama-server`).
```

- [ ] **Step 5: Run the full local gate one more time**

Run: `./scripts/check-local`
Expected: tests and Release build succeed.

- [ ] **Step 6: Commit**

```bash
git add DesktopPetLocal/App/LocalPetApp.swift DesktopPetLocal/Chat/ChatSession.swift scripts/check-local docs/local-pet-smoke.md
git commit -m "feat(local): wire the app, termination, and local check gate"
```

---

## Self-Review

**Spec coverage:**

- Bundled runtime and fetch script → Task 1; Copy Llama Runtime phase → Task 2.
- New target, scheme, shared character files, retired voice panel → Tasks 2 and 10.
- `ChatEngine`/SSE, context budgeting, conversations, model catalog/installer → Tasks 3–6.
- Server lifecycle, health, port retry, pid file, no auto-restart → Task 7.
- Chat state machine and preferences, persist-before-send, stop, retry → Task 8.
- Character mapping (modes, streaming, completion/failure events, context epoch) → Task 9.
- Character controller, click-through, placement, recovery retry → Task 10.
- Mirrored chat panel and composer → Task 11.
- Menu, model manager, diagnostics → Task 12.
- App wiring, termination, `scripts/check-local`, smoke checklist → Task 13.
- Testing strategy and Phase 0 spike → Task 1 and per-task tests.

**Placeholder scan:** the only data that cannot be embedded in this document is the model catalog's pinned URLs/SHA-256 values; Task 6 Step 4 defines the exact resolution commands and the tests reject unpinned values. No other placeholders exist.

**Type consistency:** `ChatEvent.delta/completed`, `ChatRequest` fields, `LocalChatPresentation.Phase`, `LlamaServerState`, `ServerRunning.ensureRunning/stop/stateStream`, `ConversationStoring.loadAll/save/delete`, `ModelCatalogEntry` fields, and `CharacterSnapshot`/`CharacterEvent` initializer labels are used consistently across tasks. `LocalCharacterRenderPolicy.resolve(pausedAnimations:phase:)` is defined in Task 10 and tested there.

---

## Execution Handoff

Plan complete and saved to `docs/superpowers/plans/2026-09-11-local-llama-desktop-pet.md`. Two execution options:

1. **Subagent-Driven (recommended)** — a fresh subagent per task, review between tasks, fast iteration.
2. **Inline Execution** — execute tasks in this session with checkpoints for review.

Which approach?



