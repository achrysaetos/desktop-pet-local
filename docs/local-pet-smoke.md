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
