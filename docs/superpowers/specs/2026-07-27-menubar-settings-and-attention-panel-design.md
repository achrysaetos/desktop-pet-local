# Menubar Settings and Attention Panel Design

**Status:** Approved design
**Date:** 2026-07-27

## Summary

Replace the current floating settings panel with a compact native macOS menu. The menu will contain task controls, character settings, and concise read-only runtime status. It will be available from both the existing menu-bar item and a right-click on the character.

The floating panel remains only for rich requests that do not belong in an `NSMenu`, such as approvals, structured questions, secure input, and MCP forms. It appears automatically while attention is required and hides after the final request is resolved.

The implementation removes the settings-specific presentation model and collapsed-panel state instead of preserving dead abstractions. Existing task, character, conversation, and request behavior remains authoritative in the objects that already own it.

## Goals

- Put task controls and character settings in the existing menu-bar dropdown.
- Present the same menu when the character is right-clicked.
- Keep the menu native, compact, keyboard-accessible, and consistent with macOS.
- Preserve the existing left-click conversation behavior.
- Preserve rich pending-request forms in an attention-only floating panel.
- Remove duplicate state and settings-panel coordination that no longer has a purpose.
- Keep all menu state current without introducing a second observation graph.
- Retain current functionality and error reporting while reducing the UI and lifecycle surface.
- Make menu construction and command routing independently testable.

## Non-goals

- Embedding SwiftUI controls inside custom `NSMenuItem` views.
- Migrating the app to `MenuBarExtra`.
- Putting conversation history, response bodies, tool output, secure fields, or arbitrary forms in the menu.
- Redesigning pending-request cards or their request protocols.
- Adding new task, model, reviewer, character, or recovery capabilities.
- Refactoring session data that is still consumed outside the removed panel.
- Adding a migration solely to delete the obsolete collapsed-panel defaults value.
- Turning the menu controller into another source of application state.

## Current-system findings

`DesktopPetAppDelegate` constructs `PetSession`, `CharacterSettingsModel`, `PetPanelController`, and `CharacterCoordinator`. The coordinator owns the status item, character window, conversation controller, character preferences, renderer recovery, and most actions currently exposed through the settings model.

The status menu currently contains only `Open Panel` and `Quit`. The floating `PetRootView` contains four different concerns:

- Rich pending-request cards.
- Task selection, model, reviewer, and conversation-display controls.
- Character preferences and recovery controls.
- Response, tool-activity, and diagnostic status.

`CharacterSettingsModel` does not own these settings. It mirrors coordinator and preference state for the SwiftUI panel, then forwards intents back through a delegate. Once the settings UI moves to the menu, that mirror and delegate layer become redundant.

The whole panel's visible/collapsed state is persisted through `PetSession.isCollapsed` and `PetPreferences`; disclosure expansion is separate local view state. The conversation controller also receives `setSettingsPresented` calls so focus-loss behavior can distinguish the settings panel from other windows. Neither concept remains meaningful when the panel is attention-only.

Pending requests are the exception to the menu migration. They can contain multiple buttons, structured choices, text editors, secure input, and raw MCP response forms. Keeping those controls in a focused SwiftUI panel is both lighter and safer than simulating forms inside a native menu.

## Chosen approach

Use a native hierarchical `NSMenu` managed by one small `DesktopPetMenuController`.

The alternatives were rejected:

- Custom SwiftUI menu-item views would preserve panel-like layouts at the cost of fragile sizing, keyboard behavior, accessibility, and substantially more state synchronization.
- Replacing the status item with `MenuBarExtra` would broaden the change into app and window lifecycle work without improving the requested behavior.
- Growing all menu construction directly inside `CharacterCoordinator` would minimize the file count but further combine unrelated AppKit construction, session coordination, renderer recovery, and character behavior in an already central object.

The selected approach adds one focused UI object while removing a larger settings model and its presentation state.

## Architecture

```text
PetSession + character preferences + renderer state
                         |
                         | snapshot on menu open
                         v
              DesktopPetMenuController
                  |              |
                  |              +-- native NSMenu presentation
                  |
                  +-- typed DesktopPetMenuCommand
                                  |
                                  v
                       CharacterCoordinator
                         |              |
                         |              +-- existing character actions
                         |
                         +-- existing PetSession actions

PetSession.pendingRequests
             |
             v
AttentionPanelController --> AttentionRootView --> PendingRequestCard
```

Responsibilities remain narrow:

- `PetSession` remains authoritative for connection, task, thread, model, reviewer, request, response, and tool state.
- `CharacterPreferences` and renderer-recovery state remain authoritative for character menu values.
- `CharacterCoordinator` continues to own AppKit shell behavior and applies commands through existing action methods.
- `DesktopPetMenuController` owns menu construction, checkmarks, enablement, presentation, and command emission. It owns no user or session setting.
- `AttentionPanelController` observes only pending requests and manages the attention panel's visibility and placement.

`DesktopPetMenuController` receives:

- A snapshot provider that builds `DesktopPetMenuSnapshot` from current authoritative state.
- A command handler that receives `DesktopPetMenuCommand`.

Both callbacks capture the coordinator weakly. The coordinator owns the menu controller, so the menu and status item cannot form a retain cycle back to it.

## Menu refresh and command model

The menu rebuilds when it is about to open. This applies equally to opening from the status item and right-clicking the character. Rebuilding on demand has several useful properties:

- Checkmarks and enabled states reflect current authoritative values.
- Dynamic recent tasks and model lists cannot remain stale.
- No Combine subscriptions or parallel menu state are needed.
- Async actions can finish normally; the next opening reflects their result.

`DesktopPetMenuSnapshot` is an immutable value containing only display and enablement facts needed to build the menu. Dynamic options use stable identifiers and display labels. It does not contain callbacks, AppKit objects, or mutable models.

The menu feature stops at one snapshot type, one command enum, and one controller. Private construction helpers may group repeated `NSMenuItem` setup, but no separate builder hierarchy, per-item view models, or section observers are introduced.

`DesktopPetMenuCommand` is a typed enum covering:

- Opening the conversation or attention panel.
- Choosing a folder, selecting a recent task, and starting a new task.
- Reconnecting after the Codex connection disconnects or fails.
- Selecting a model or reviewer override.
- Toggling the latest-reply preference.
- Selecting avatar and scale.
- Toggling character preferences.
- Resetting or retrying the character.
- Copying current non-content diagnostics.
- Quitting.

Menu items target the menu controller. Each actionable item carries a typed command in a small private Objective-C-compatible wrapper rather than relying on fragile integer tags or parsing item titles. The controller forwards the command without changing application state.

All menu work and command dispatch occur on the main actor. Existing session APIs continue to own async behavior and error publication.

## Menu hierarchy

The root menu stays intentionally short.

### Primary action

When no request is pending:

- `Open Conversation`

When one or more requests are pending, that item is replaced with:

- `Attention Required (n)…`

The attention action brings the pending-request panel forward. This keeps the primary item truthful and prevents a conversation action from competing with an unresolved modal request.

### Conditional recovery

`Reconnect` appears as a root item directly after the primary action only when the Codex connection is disconnected or failed. It is enabled only when no turn or input submission is active.

Connection recovery is intentionally not placed under Task because it repairs the application service rather than changing task configuration. Keeping it conditional preserves the short normal-state root menu while making recovery prominent when needed.

### Task submenu

- `Choose Folder…`
- `Recent Tasks`
- `New Task`
- separator
- `Model`
- `Approval Reviewer`
- `Keep Latest Reply Visible`

Rules:

- Choose Folder is enabled by `canChangeSelection`.
- Recent Tasks is enabled when the recent list is nonempty and `canChangeSelection` is true.
- New Task requires an existing thread and `canChangeSelection`.
- Model selection requires an existing thread and no input submission in flight. It remains editable during an active turn, matching the current UI.
- Approval Reviewer requires an existing thread, no input submission in flight, and `canOverrideReviewer`.
- Recent tasks and models are dynamic submenus.
- An empty dynamic submenu contains one disabled explanatory item.
- The model and reviewer submenus include `Codex Default`; it is checked when no pending override is selected.
- Current explicit selections use native checkmarks.
- Approval reviewer choices are disabled when the effective approval policy makes reviewer selection inapplicable.
- `Keep Latest Reply Visible` is a native checked toggle.
- No menu action duplicates task-transition rules locally.

### Character submenu

- `Avatar`
  - `Female`
  - `Male`
- `Size`
  - `Small`
  - `Medium`
  - `Large`
- separator
- `Click Through`
- `Pause Animations`
- `Reduce Motion`
- `Dancing`
- separator
- `Reset Position`
- `Retry Character`, only when the renderer is in fallback and recovery is available

Avatar and size choices use native checkmarks. Boolean preferences use checked menu items.

The Reduce Motion checkmark represents the app's explicit override. Effective Reduced Motion, including the macOS accessibility setting, suppresses dancing without erasing the user's requested Dancing state. While effective Reduced Motion is enabled, Dancing remains checked if requested but is disabled, making the distinction between requested state and current effect visible without introducing another setting.

Click Through remains recoverable from the menu bar even when the character no longer accepts pointer interaction.

### Status submenu

Status contains disabled native information rows for the available values:

- Connection state.
- Codex version.
- Workspace.
- Effective model.
- Sandbox mode.
- Approval policy.
- Effective reviewer.
- Connection warning, discovery warning, and current error as separate rows when present.

After a separator, `Copy Diagnostics` copies the complete current diagnostic fields to the pasteboard with stable labels. This includes connection, Codex version and home, workspace, effective model, sandbox, approval, reviewer, warnings, and error when available. Values are not display-truncated in the copied form.

The submenu is diagnostic context, not an activity viewer. Pending-request values, response bodies, tool commands, and tool-activity history do not appear in its rows or copied output.

### Quit

`Quit` remains the final root item after a separator.

## Shared menu presentation

The status item uses the menu controller's native menu normally.

`CharacterInteractionOverlayDelegate` is adjusted so a right-click supplies the originating event and overlay view. The coordinator asks the menu controller to present the same menu at that event using normal AppKit context-menu behavior. The event is used only for presentation and is not retained.

Left-click behavior is unchanged: it continues to toggle or activate the conversation subject to the existing pending-request guard.

## Attention-only panel

`PetPanelController` and `PetRootView` become `AttentionPanelController` and `AttentionRootView`. The panel contains only pending-request cards and the minimal framing required to identify an attention request.

The controller observes `PetSession.pendingRequests`:

1. An empty list keeps the panel hidden.
2. The first pending request presents the panel using the existing character-relative placement without forcing application activation.
3. Additional requests update the existing panel.
4. Server resolution and removal of the final request hides the panel immediately.

Answered requests remain visible in their existing disabled `Resolving…` state until the server sends `requestResolved`; entering `respondingRequestIDs` alone does not hide the panel. Receiving a replacement for an existing request ID updates `pendingRequests` with one atomic array assignment, preventing a transient empty publication and panel flicker.

The panel retains the current request constraints:

- Approval and permission actions.
- Structured question choices.
- Free-form and secure text entry.
- MCP response forms.
- Request-specific validation and response submission.

The panel is not dismissible while a request is pending. It does not expose settings, task controls, response history, tool history, or diagnostics.

Choosing `Attention Required (n)…` from the menu explicitly activates and focuses the existing panel so keyboard-based request forms are ready for input. Automatic request arrival preserves the current non-focus-stealing behavior.

The controller is created once with the application shell and remains hidden when unused. Avoiding a lazy factory keeps request arrival and AppKit ownership simple; removing the panel's persistent views and observers provides the meaningful reduction.

## State and lifecycle cleanup

The implementation removes:

- `CharacterSettingsModel` and its delegate/intents.
- Settings-model construction and synchronization in the app delegate and coordinator.
- Settings disclosure and summary types.
- `PetSession.isCollapsed` and `setCollapsed`.
- Collapsed-panel persistence reads and writes in `PetPreferences`.
- `ConversationPanelControlling.setSettingsPresented`.
- Conversation focus-loss branches that exist only for a visible settings panel.
- Tests dedicated to the deleted abstractions.

The obsolete user-defaults key is left in existing installations and simply stops being read. A one-time deletion migration would add code without changing behavior.

Removing the Activity view does not automatically authorize deleting response or tool state from `PetSession`. Each field must be removed only if repository-wide call-site analysis confirms it has no remaining conversation, projection, diagnostic, or test consumer.

When an attention request arrives, the current request-first behavior remains: the attention panel comes forward and the conversation does not compete for focus. When the request queue empties, the attention panel hides; it does not restore or open another window implicitly.

## Reliability, security, and accessibility

- Secure input, pending-request values, tool payloads, and the current response body never enter menu status or diagnostic labels. The user-derived strings needed for selection, such as recent-task labels, are handled by the shared formatter.
- One shared label formatter converts dynamic labels to a single line, removes control characters, and bounds visible length. This applies to task names, paths, model labels, and error text as a general menu-integrity policy.
- `Copy Diagnostics` is an explicit user action. Its structured formatter preserves complete field values while excluding pending-request, response, and tool content.
- Stable identifiers, not visible labels, are used to dispatch selections.
- Native `NSMenu` semantics provide standard keyboard navigation, VoiceOver roles, checkmarks, disabled states, and submenu behavior.
- No optimistic state is stored in the menu. Failed operations remain unchanged and surface through existing session error state.
- The menu controller does not subscribe to publishers, start long-lived tasks, or retain the right-click event.
- Attention-panel observation is owned and cancelled with its controller.
- Existing request-card handling continues to own secure-field lifetime and submission validation.

## Testing

### Menu construction

`DesktopPetMenuControllerTests` will build menus from fixed snapshots and inspect the native item tree. Coverage includes:

- Normal and pending-attention primary actions.
- Singular and plural pending counts.
- Empty and populated recent-task/model submenus.
- Conditional Reconnect visibility and enablement.
- Independent Folder, Recent Tasks, New Task, Model, and Reviewer enablement predicates.
- Model and reviewer default checkmarks.
- Explicit model and reviewer checkmarks.
- Reviewer disablement under an inapplicable approval policy.
- Every character setting and selected value.
- Requested-but-suppressed Dancing under Reduced Motion.
- Conditional renderer retry.
- Disabled Status information rows and `Copy Diagnostics`.
- Dynamic-label normalization.

Repeated option and toggle cases use table-driven tests so coverage does not become a collection of one-off fixtures tied to incidental implementation details.

### Command routing

Tests will perform actionable menu items and assert that the exact typed command is emitted. They will also verify that disabled status items emit nothing and that menu construction does not mutate its snapshot.

Diagnostics tests will verify stable field ordering, complete untruncated values, omission of unavailable fields, and exclusion of request, response, and tool content.

### Attention panel and interaction

Tests will cover:

- Hidden state with no pending requests.
- Presentation on the first request.
- Continued presentation with multiple requests.
- Stable presentation during same-ID replacement and the `Resolving…` phase.
- Hiding after the final resolution.
- Existing placement constraints after the panel is simplified.
- Left-click retaining conversation behavior.
- Right-click requesting the shared native menu with the originating event.

### Regression and cleanup

Existing tests are updated as follows:

- Replace `CharacterSettingsModelTests` with menu snapshot and command tests.
- Replace disclosure-specific panel layout tests with attention-panel layout and visibility tests.
- Remove collapsed-preference expectations from `PetPreferencesTests` and `PetSessionTests`.
- Remove settings-presentation expectations from conversation controller tests while retaining focus-loss coverage.
- Retain request-answer, task-selection, model/reviewer, conversation, character preference, recovery, and accessibility tests.

Final verification includes:

- The complete Xcode test suite.
- Character/TypeScript tests if shared files or build inputs change unexpectedly.
- A macOS smoke check of the status-item menu, character right-click menu, left-click conversation, Click Through recovery, and a pending-request presentation/resolution cycle.

## Expected file-level impact

New:

- `DesktopPet/UI/DesktopPetMenuController.swift`
- `DesktopPetTests/DesktopPetMenuControllerTests.swift`

Renamed or simplified:

- `DesktopPet/UI/PetPanel.swift` to an attention-panel implementation.
- `DesktopPet/UI/PetRootView.swift` to an attention-only root view.
- `DesktopPetTests/PetPanelLayoutTests.swift` to attention-panel tests.

Removed:

- `DesktopPet/Character/CharacterSettingsModel.swift`
- `DesktopPetTests/CharacterSettingsModelTests.swift`
- Obsolete disclosure/presentation types if repository-wide usage confirms they are panel-only.

Modified:

- `DesktopPet/DesktopPetApp.swift`
- `DesktopPet/Character/CharacterCoordinator.swift`
- `DesktopPet/Character/CharacterInteraction.swift`
- `DesktopPet/Conversation/ConversationPanelController.swift`
- `DesktopPet/Session/PetPreferences.swift`
- `DesktopPet/Session/PetSession.swift`
- `README.md`

Exact deletions remain subject to call-site verification during implementation. Unrelated behavior and data are left intact.

## Acceptance criteria

- The former settings panel cannot be opened and no settings-panel UI remains.
- All existing task and character controls appear in the native menu with correct values and enablement.
- The status-item menu and character right-click present identical content.
- Character left-click continues to control the conversation.
- Pending requests still support every existing response form in an attention-only panel.
- The attention panel automatically appears and disappears with the request queue.
- No collapsed-settings state, settings-presentation coordination, or settings mirror model remains.
- Secure/request content is excluded from menu snapshots and labels.
- Dynamic menu labels cannot inject line breaks or unbounded content.
- Reconnect is a conditional root recovery item, and Copy Diagnostics preserves non-content diagnostic details.
- Relevant unit and integration tests pass, and the macOS smoke flow shows no regression.
