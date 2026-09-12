# Desktop Pet Local Smoke Checklist

Run `./scripts/fetch-llama.sh` before `./scripts/check-local` (the Copy Llama
Runtime phase always runs).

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
6. Kill the llama-server process from Activity Monitor. Status shows failed
   within ~1 second; Restart Server recovers without relaunching the app.
7. Create a second conversation; the recent conversations appear directly
   under the Chat submenu. Switch between and delete one. Relaunch the app and
   confirm history persists.
8. Toggle Click Through; confirm the character stops accepting clicks and the
   status item still works. Toggle Pause Animations and Reduce Motion.
9. Quit the app. Confirm no llama-server process remains (`pgrep -fl llama-server`).

## Automated live integration test

With the vendored runtime and a local model installed, this drives the real
stack (bundled llama-server, real model, `ChatSession`) through two exchanges
and asserts persistence, thinking-stripping, and clean shutdown:

```sh
launchctl setenv DESKTOPPET_LIVE_MODEL_TESTS 1
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPetLocal \
  -destination 'platform=macOS' -derivedDataPath "$PWD/DerivedData" \
  CODE_SIGNING_ALLOWED=NO \
  -only-testing:'DesktopPetLocalTests/liveLocalModelAnswersTwoTurnsAndPersists()'
launchctl unsetenv DESKTOPPET_LIVE_MODEL_TESTS
```

Overrides: `DESKTOPPET_LLAMA_SERVER` (runtime path), `DESKTOPPET_LOCAL_MODEL`
(model path). Without the environment flag the test is skipped, so the normal
`./scripts/check-local` gate stays fast.
