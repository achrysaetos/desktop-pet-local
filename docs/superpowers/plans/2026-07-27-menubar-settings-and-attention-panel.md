# Menubar Settings and Attention Panel Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the floating settings/activity panel with one native menu shared by the status item and character right-click, while retaining rich pending requests in an attention-only panel.

**Architecture:** `DesktopPetMenuController` builds an `NSMenu` from one immutable snapshot whenever the menu opens and emits typed commands back to `CharacterCoordinator`. `AttentionPanelController` observes the raw pending-request queue, presents without stealing focus, and hides only after server resolution. The integration deletes the settings mirror, collapsed-panel persistence, and conversation/settings coupling rather than adapting them.

**Tech Stack:** Swift 6, macOS 14+, AppKit (`NSMenu`, `NSStatusItem`, `NSPanel`, `NSPasteboard`), SwiftUI, Combine, XCTest, Xcode 26.

## Global Constraints

- Use one `DesktopPetMenuSnapshot`, one `DesktopPetMenuCommand`, and one `DesktopPetMenuController`; do not add a builder hierarchy, per-item view models, or menu-specific observers.
- Rebuild menu content only when it opens. The menu controller must not own mutable application settings or optimistic state.
- Use raw `PetSession.pendingRequests` for panel visibility, menu attention count, and conversation-entry guards so `Resolving…` requests remain blocking and visible.
- Keep `PetPresentationState.pendingAttentionRequests` filtered to actionable requests for health and character behavior.
- Preserve exact existing enablement rules for folder, recent-task, new-task, model, reviewer, and reconnect actions.
- Keep visible dynamic menu labels single-line and at most 80 characters. Preserve complete non-content diagnostic values only for explicit `Copy Diagnostics`.
- Exclude pending-request values, secure input, response bodies, tool commands, and tool activity from status rows and copied diagnostics.
- Use stable identifiers for commands; never parse visible titles or use integer tags.
- Use weak snapshot and command callbacks so AppKit menu ownership cannot retain `CharacterCoordinator`.
- Do not add dependencies or touch renderer sources.
- The Xcode project uses filesystem-synchronized groups. Do not edit `DesktopPet.xcodeproj/project.pbxproj` for Swift file additions, removals, or renames.
- Run Xcode tests with repo-local ignored `DerivedData`:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO
```

---

## File Structure

Final production ownership:

- `DesktopPet/UI/DesktopPetMenuController.swift`
  - Owns the snapshot/command boundary, safe menu text formatting, diagnostics serialization, native hierarchy, and command emission.
- `DesktopPet/UI/AttentionPanel.swift`
  - Owns attention-window geometry, AppKit lifecycle, raw-request observation, placement, and explicit focus.
- `DesktopPet/UI/AttentionRootView.swift`
  - Owns only the minimal attention header and `PendingRequestCard` list.
- `DesktopPet/UI/PendingRequestCard.swift`
  - Retains all existing request forms and resets private form state when a same-ID request changes.
- `DesktopPet/Character/CharacterCoordinator.swift`
  - Builds current menu snapshots, applies typed commands, owns the status item, and anchors conversation/attention surfaces.
- `DesktopPet/Character/CharacterInteraction.swift`
  - Forwards the original right-click event synchronously and keeps left-click conversation semantics.
- `DesktopPet/Conversation/ConversationPanelController.swift`
  - Owns conversation presentation and blocks entry/focus while any raw request remains.
- `DesktopPet/Session/PetSession.swift`
  - Owns atomic request replacement and authoritative task/request state; no panel visibility or panel-only activity history remains.
- `DesktopPet/Session/PetPreferences.swift`
  - Persists folder, task, and latest-reply preference only.

Final test ownership:

- `DesktopPetTests/DesktopPetMenuControllerTests.swift`
  - Tests snapshot formatting, hierarchy, checks, enablement, and typed command routing.
- `DesktopPetTests/AttentionPanelTests.swift`
  - Tests attention geometry, request-driven visibility, resolving behavior, placement, disposal, and retention.
- Existing session, conversation, interaction, preferences, projection, composer, and surface-model suites retain their current domain coverage.

Files removed after integration:

- `DesktopPet/UI/PetPanel.swift`
- `DesktopPet/UI/PetRootView.swift`
- `DesktopPet/Character/CharacterSettingsModel.swift`
- `DesktopPetTests/PetPanelLayoutTests.swift`
- `DesktopPetTests/CharacterSettingsModelTests.swift`

---

### Task 1: Make Pending-Request Replacement Atomic and Draft-Safe

**Files:**

- Modify: `DesktopPet/Session/PetSession.swift:797-806, 1008-1028`
- Modify: `DesktopPet/UI/PendingRequestCard.swift:196-388`
- Modify: `DesktopPetTests/PetSessionTests.swift:980-1105, 1329-1357`

**Interfaces:**

- Consumes: Existing `PendingServerRequest`, `pendingRequests`, `respondingRequestIDs`, and auto-resolution tasks.
- Produces: `PetSession.upsertPendingRequest(_:)`, which makes exactly one array assignment, preserves queue position, and safely replaces same-ID requests.

- [ ] **Step 1: Add failing tests for one-publication replacement and preserved order**

Add `import Combine` to `PetSessionTests.swift`, then add:

```swift
func testSameIDRequestReplacementPublishesOnceWithoutEmptyingOrReordering() async {
    let service = FakeCodexService()
    let session = makeConnectedSession(service: service)
    await session.connect()

    let original = PendingServerRequest(
        id: .integer(70),
        method: "item/commandExecution/requestApproval",
        params: selectedRequestParams(["command": .string("pwd")])
    )
    let second = PendingServerRequest(
        id: .integer(71),
        method: "item/fileChange/requestApproval",
        params: selectedRequestParams()
    )
    session.receive(.pendingRequest(original))
    session.receive(.pendingRequest(second))

    var emissions: [[PendingServerRequest]] = []
    let cancellable = session.$pendingRequests
        .dropFirst()
        .sink { emissions.append($0) }

    let replacement = PendingServerRequest(
        id: original.id,
        method: "item/commandExecution/requestApproval",
        params: selectedRequestParams(["command": .string("git status")])
    )
    session.receive(.pendingRequest(replacement))

    XCTAssertEqual(emissions, [[replacement, second]])
    XCTAssertFalse(emissions.contains(where: \.isEmpty))
    withExtendedLifetime(cancellable) {}
}
```

Add a timer-replacement regression:

```swift
func testReplacingTimedInputWithNonTimedSameIDCancelsOldTimer() async throws {
    let service = FakeCodexService()
    let session = makeConnectedSession(service: service)
    await session.connect()

    let timed = PendingServerRequest(
        id: .string("replacement"),
        method: "item/tool/requestUserInput",
        params: selectedRequestParams([
            "autoResolutionMs": .number(40),
            "questions": .array([
                .object([
                    "id": .string("choice"),
                    "options": .array([
                        .object(["label": .string("Recommended")]),
                    ]),
                ]),
            ]),
        ])
    )
    let replacement = PendingServerRequest(
        id: timed.id,
        method: "item/commandExecution/requestApproval",
        params: selectedRequestParams(["command": .string("pwd")])
    )

    session.receive(.pendingRequest(timed))
    session.receive(.pendingRequest(replacement))
    try await Task.sleep(for: .milliseconds(80))

    XCTAssertEqual(session.pendingRequests, [replacement])
    let responses = await service.responses
    XCTAssertTrue(responses.isEmpty)
}
```

Rename `testConcurrentRequestsForceOpenAndResolvedNotificationRemovesOnlyMatchingCard` to `testConcurrentRequestsAndResolvedNotificationRemovesOnlyMatchingCard`; leave its queue/removal assertions for Task 4 and remove only the collapse assertions there.

- [ ] **Step 2: Run the session tests and confirm the new regressions fail**

Run:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/PetSessionTests
```

Expected: the replacement test observes an empty publication followed by an appended/reordered request, and the timer test records an obsolete auto-response.

- [ ] **Step 3: Replace remove-then-append with one in-place upsert assignment**

Add to `PetSession`:

```swift
private func upsertPendingRequest(_ request: PendingServerRequest) {
    var updated = pendingRequests
    if let index = updated.firstIndex(where: { $0.id == request.id }) {
        updated[index] = request
    } else {
        updated.append(request)
    }
    pendingRequests = updated
}
```

Change `.pendingRequest` handling to:

```swift
case let .pendingRequest(request):
    guard
        request.threadID == threadInfo?.id,
        !respondingRequestIDs.contains(request.id)
    else { return }
    if isCollapsed { setCollapsed(false) }
    upsertPendingRequest(request)
    scheduleAutoResolutionIfNeeded(for: request)
```

The `isCollapsed` line remains temporarily and is removed with the old panel in Task 4.

- [ ] **Step 4: Cancel any superseded timer before testing replacement eligibility**

Change `scheduleAutoResolutionIfNeeded(for:)` so cancellation occurs before the guard:

```swift
private func scheduleAutoResolutionIfNeeded(for request: PendingServerRequest) {
    autoResolutionTasks.removeValue(forKey: request.id)?.cancel()
    guard
        request.kind == .userInput,
        let milliseconds = request.autoResolutionMilliseconds,
        milliseconds > 0
    else { return }

    autoResolutionTasks[request.id] = Task { [weak self] in
        try? await Task.sleep(for: .milliseconds(milliseconds))
        guard
            !Task.isCancelled,
            let self,
            self.pendingRequests.contains(where: { $0.id == request.id })
        else { return }
        self.autoResolutionTasks.removeValue(forKey: request.id)
        await self.answer(request, with: request.autoResolvedUserInput)
    }
}
```

- [ ] **Step 5: Reset private form state only when same-ID request content changes**

In `UserInputRequestCard.body`, attach:

```swift
.onChange(of: request) { _, _ in
    selections = Dictionary(
        uniqueKeysWithValues: questions.map {
            ($0.id, $0.options.first?.label ?? "")
        }
    )
    freeText = [:]
}
```

In `MCPRequestCard.body`, attach:

```swift
.onChange(of: request) { _, _ in
    values = descriptor.initialValues
    rawJSON = "{}"
    validationError = nil
}
```

Because `PendingServerRequest` is `Equatable`, an unchanged duplicate preserves drafts, while genuinely changed questions, schemas, and secure fields reset.

- [ ] **Step 6: Run the focused request tests**

Run the command from Step 2.

Expected: all `PetSessionTests` pass, including existing manual/automatic response arbitration and failed-response recovery tests.

- [ ] **Step 7: Commit the request lifecycle fix**

```bash
git add \
  DesktopPet/Session/PetSession.swift \
  DesktopPet/UI/PendingRequestCard.swift \
  DesktopPetTests/PetSessionTests.swift
git commit -m "fix: replace pending requests atomically"
```

---

### Task 2: Build the Native Menu Component

**Files:**

- Create: `DesktopPet/UI/DesktopPetMenuController.swift`
- Create: `DesktopPetTests/DesktopPetMenuControllerTests.swift`

**Interfaces:**

- Consumes: Immutable menu snapshots supplied on the main actor.
- Produces:

```swift
enum DesktopPetMenuCommand: Equatable, Sendable
struct DesktopPetMenuSnapshot: Equatable, Sendable

@MainActor
final class DesktopPetMenuController: NSObject, NSMenuDelegate {
    typealias SnapshotProvider = @MainActor () -> DesktopPetMenuSnapshot?
    typealias CommandHandler = @MainActor (DesktopPetMenuCommand) -> Void

    let menu: NSMenu

    init(
        snapshotProvider: @escaping SnapshotProvider,
        commandHandler: @escaping CommandHandler
    )

    func menuNeedsUpdate(_ menu: NSMenu)
    func presentContextMenu(for event: NSEvent, in view: NSView)
}
```

- [ ] **Step 1: Define the failing menu hierarchy and command tests**

Create `DesktopPetMenuControllerTests.swift` as an `@MainActor` XCTest case. Use this representative fixture shape:

```swift
private func snapshot(
    pendingRequestCount: Int = 0,
    reconnectVisible: Bool = false,
    reconnectEnabled: Bool = false,
    task: DesktopPetMenuSnapshot.TaskSection? = nil,
    character: DesktopPetMenuSnapshot.CharacterSection? = nil
) -> DesktopPetMenuSnapshot {
    DesktopPetMenuSnapshot(
        pendingRequestCount: pendingRequestCount,
        reconnectVisible: reconnectVisible,
        reconnectEnabled: reconnectEnabled,
        task: task ?? .init(
            chooseFolderEnabled: true,
            recentTasks: [.init(id: "thread-1", title: "Recent task")],
            recentTasksEnabled: true,
            newTaskEnabled: true,
            models: [.init(id: "gpt-5", title: "GPT-5")],
            selectedModelID: nil,
            modelSelectionEnabled: true,
            selectedReviewer: nil,
            reviewerSelectionEnabled: true,
            keepsLatestReplyVisible: true
        ),
        character: character ?? .init(
            avatar: .female,
            scale: .medium,
            clickThrough: false,
            pausedAnimations: false,
            forceReducedMotion: false,
            dancing: false,
            effectiveReducedMotion: false,
            canRetry: false
        ),
        diagnostics: .init(
            connection: "Connected",
            codexVersion: "0.144.4",
            codexHome: "/Users/pet/.codex",
            workspace: "/tmp/project",
            effectiveModel: "gpt-5",
            sandbox: "workspace-write",
            approvalPolicy: "on-request",
            effectiveReviewer: "Auto-review",
            connectionWarning: nil,
            discoveryWarning: nil,
            error: nil
        )
    )
}
```

Add helpers that inspect real `NSMenu` objects:

```swift
private func item(_ title: String, in menu: NSMenu) throws -> NSMenuItem {
    try XCTUnwrap(menu.items.first { $0.title == title })
}

private func submenu(_ title: String, in menu: NSMenu) throws -> NSMenu {
    try XCTUnwrap(try item(title, in: menu).submenu)
}
```

Add tests with these exact assertions:

```swift
func testRootUsesConversationOrAttentionAndConditionalReconnect() throws {
    var current = snapshot()
    let controller = DesktopPetMenuController(
        snapshotProvider: { current },
        commandHandler: { _ in }
    )

    controller.menuNeedsUpdate(controller.menu)
    XCTAssertNotNil(controller.menu.items.first { $0.title == "Open Conversation" })
    XCTAssertNil(controller.menu.items.first { $0.title == "Reconnect" })

    current = snapshot(
        pendingRequestCount: 2,
        reconnectVisible: true,
        reconnectEnabled: false
    )
    controller.menuNeedsUpdate(controller.menu)

    XCTAssertNotNil(controller.menu.items.first {
        $0.title == "Attention Required (2)…"
    })
    XCTAssertFalse(try item("Reconnect", in: controller.menu).isEnabled)
}

func testDancingKeepsRequestedCheckButDisablesUnderReducedMotion() throws {
    let state = DesktopPetMenuSnapshot.CharacterSection(
        avatar: .male,
        scale: .large,
        clickThrough: true,
        pausedAnimations: true,
        forceReducedMotion: false,
        dancing: true,
        effectiveReducedMotion: true,
        canRetry: true
    )
    let controller = DesktopPetMenuController(
        snapshotProvider: { snapshot(character: state) },
        commandHandler: { _ in }
    )
    controller.menuNeedsUpdate(controller.menu)

    let character = try submenu("Character", in: controller.menu)
    XCTAssertEqual(try item("Dancing", in: character).state, .on)
    XCTAssertFalse(try item("Dancing", in: character).isEnabled)
    XCTAssertNotNil(character.items.first { $0.title == "Retry Character" })
}
```

Add a table-driven command test:

```swift
func testActionItemsEmitTypedCommands() throws {
    var commands: [DesktopPetMenuCommand] = []
    let controller = DesktopPetMenuController(
        snapshotProvider: { snapshot() },
        commandHandler: { commands.append($0) }
    )
    controller.menuNeedsUpdate(controller.menu)

    let task = try submenu("Task", in: controller.menu)
    let recent = try submenu("Recent Tasks", in: task)
    let model = try submenu("Model", in: task)
    let reviewer = try submenu("Approval Reviewer", in: task)

    let cases: [(NSMenuItem, DesktopPetMenuCommand)] = [
        (try item("Open Conversation", in: controller.menu), .openConversation),
        (try item("Choose Folder…", in: task), .chooseFolder),
        (try item("Recent task", in: recent), .resumeRecentThread(id: "thread-1")),
        (try item("New Task", in: task), .newTask),
        (try item("Codex Default", in: model), .selectModel(nil)),
        (try item("Ask me", in: reviewer), .selectReviewer(.user)),
        (
            try item("Keep Latest Reply Visible", in: task),
            .setKeepsLatestReplyVisible(false)
        ),
        (
            try item("Copy Diagnostics", in: try submenu("Status", in: controller.menu)),
            .copyDiagnostics
        ),
    ]

    for (menuItem, expected) in cases {
        commands.removeAll()
        XCTAssertTrue(
            NSApp.sendAction(
                try XCTUnwrap(menuItem.action),
                to: menuItem.target,
                from: menuItem
            )
        )
        XCTAssertEqual(commands, [expected])
    }
}
```

Also cover:

| Contract | Exact assertion |
|---|---|
| No recent tasks | `Recent Tasks` submenu contains one disabled `No Recent Tasks` item |
| No model options | Model submenu retains checked `Codex Default` plus disabled `No Models Available` |
| Explicit model | Matching model item is `.on`; `Codex Default` is `.off` |
| Explicit reviewer | `Ask me` or `Auto-review` is `.on`; default is `.off` |
| Disabled sections | Folder/recent/new/model/reviewer flags affect only their specified controls |
| Avatar and size | Exactly one option in each submenu is `.on` |
| Boolean settings | Checkmarks mirror snapshot values; emitted commands carry the inverse value |
| Retry | Item exists only when `canRetry` |
| Status | Information rows are disabled; `Copy Diagnostics` is enabled |
| Immutability | Snapshot before and after `menuNeedsUpdate` remains equal |

Use a second root-command test with `pendingRequestCount: 1` and visible/enabled reconnect to assert `.showAttention` and `.reconnect`. Include `Quit` in the ordinary root command assertions; the standalone controller emits `.quit` to the test closure and does not terminate the test host.

- [ ] **Step 2: Add failing text and diagnostics tests**

Add:

```swift
func testDynamicMenuTextIsSingleLineAndBounded() {
    let value = String(repeating: "a", count: 100) + "\nsecret\u{0000}"
    let display = DesktopPetMenuText.display(value, fallback: "Fallback")

    XCTAssertEqual(display.count, DesktopPetMenuText.maximumDisplayLength)
    XCTAssertFalse(display.contains("\n"))
    XCTAssertFalse(display.unicodeScalars.contains("\u{0000}"))
    XCTAssertTrue(display.hasSuffix("…"))
}

func testDiagnosticsTextUsesStableCompleteOrderingAndOmitsMissingValues() {
    let diagnostics = DesktopPetMenuSnapshot.Diagnostics(
        connection: "Connected",
        codexVersion: "0.144.4",
        codexHome: "/Users/pet/" + String(repeating: "long/", count: 20),
        workspace: "/tmp/project",
        effectiveModel: "gpt-5",
        sandbox: nil,
        approvalPolicy: "on-request",
        effectiveReviewer: nil,
        connectionWarning: "Version warning",
        discoveryWarning: nil,
        error: "Line one\nLine two"
    )

    XCTAssertEqual(
        diagnostics.text,
        """
        Connection: Connected
        Codex Version: 0.144.4
        Codex Home: /Users/pet/\(String(repeating: "long/", count: 20))
        Workspace: /tmp/project
        Model: gpt-5
        Approval: on-request
        Connection Warning: Version warning
        Error: Line one Line two
        """
    )
}
```

- [ ] **Step 3: Run the new suite and confirm it fails to compile**

Run:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/DesktopPetMenuControllerTests
```

Expected: compile failure because the menu types do not exist.

- [ ] **Step 4: Implement the snapshot and typed commands**

Define:

```swift
enum DesktopPetMenuCommand: Equatable, Sendable {
    case openConversation
    case showAttention
    case reconnect
    case chooseFolder
    case resumeRecentThread(id: String)
    case newTask
    case selectModel(String?)
    case selectReviewer(ApprovalsReviewer?)
    case setKeepsLatestReplyVisible(Bool)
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
```

Define `DesktopPetMenuSnapshot` with nested `Option`, `TaskSection`, `CharacterSection`, and `Diagnostics` exactly as used by the tests. `Diagnostics` exposes:

```swift
var text: String {
    [
        ("Connection", Optional(connection)),
        ("Codex Version", codexVersion),
        ("Codex Home", codexHome),
        ("Workspace", workspace),
        ("Model", Optional(effectiveModel)),
        ("Sandbox", sandbox),
        ("Approval", approvalPolicy),
        ("Reviewer", effectiveReviewer),
        ("Connection Warning", connectionWarning),
        ("Discovery Warning", discoveryWarning),
        ("Error", error),
    ]
    .compactMap { label, value in
        value.map { "\(label): \(DesktopPetMenuText.complete($0))" }
    }
    .joined(separator: "\n")
}
```

Implement menu text centrally:

```swift
enum DesktopPetMenuText {
    static let maximumDisplayLength = 80

    static func display(_ value: String?, fallback: String) -> String {
        let normalized = complete(value ?? "")
        let resolved = normalized.isEmpty ? fallback : normalized
        guard resolved.count > maximumDisplayLength else { return resolved }
        return String(resolved.prefix(maximumDisplayLength - 1)) + "…"
    }

    static func complete(_ value: String) -> String {
        let withoutControls = value.unicodeScalars.map { scalar in
            CharacterSet.controlCharacters.contains(scalar) ? " " : String(scalar)
        }
        .joined()
        return withoutControls
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }
}
```

- [ ] **Step 5: Implement one native controller and command wrapper**

Use:

```swift
@MainActor
final class DesktopPetMenuController: NSObject, NSMenuDelegate {
    typealias SnapshotProvider = @MainActor () -> DesktopPetMenuSnapshot?
    typealias CommandHandler = @MainActor (DesktopPetMenuCommand) -> Void

    let menu = NSMenu()
    private let snapshotProvider: SnapshotProvider
    private let commandHandler: CommandHandler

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

    func menuNeedsUpdate(_ menu: NSMenu) {
        rebuild()
    }

    func presentContextMenu(for event: NSEvent, in view: NSView) {
        NSMenu.popUpContextMenu(menu, with: event, for: view)
    }

    @objc private func performCommand(_ sender: NSMenuItem) {
        guard
            sender.isEnabled,
            let box = sender.representedObject as? CommandBox
        else { return }
        commandHandler(box.command)
    }
}

private final class CommandBox: NSObject {
    let command: DesktopPetMenuCommand

    init(_ command: DesktopPetMenuCommand) {
        self.command = command
    }
}
```

Every root and submenu must set `autoenablesItems = false`. Each actionable item must target the controller, use `#selector(performCommand(_:))`, and store a `CommandBox` in `representedObject`.

Start `rebuild()` with:

```swift
menu.removeAllItems()
guard let snapshot = snapshotProvider() else { return }
```

This leaves no stale commands if the weak coordinator callback is unavailable.

- [ ] **Step 6: Build the exact native hierarchy**

Implement `rebuild()` from this table:

| Location | Title | State / enablement | Command |
|---|---|---|---|
| Root | `Open Conversation` | when count is zero | `.openConversation` |
| Root | `Attention Required (n)…` | when count is nonzero | `.showAttention` |
| Root | `Reconnect` | only when visible; snapshot enablement | `.reconnect` |
| Task | `Choose Folder…` | `chooseFolderEnabled` | `.chooseFolder` |
| Recent Tasks | option title | `recentTasksEnabled` | `.resumeRecentThread(id:)` |
| Task | `New Task` | `newTaskEnabled` | `.newTask` |
| Model | `Codex Default` | selected ID is nil | `.selectModel(nil)` |
| Model | option title | ID equals selected ID | `.selectModel(id)` |
| Approval Reviewer | `Codex Default` | selected reviewer is nil | `.selectReviewer(nil)` |
| Approval Reviewer | `Ask me` | selected reviewer is `.user` | `.selectReviewer(.user)` |
| Approval Reviewer | `Auto-review` | selected reviewer is `.autoReview` | `.selectReviewer(.autoReview)` |
| Task | `Keep Latest Reply Visible` | checked from snapshot | inverse setter command |
| Avatar | `Female`, `Male` | exactly one checked | `.selectAvatar` |
| Size | `Small`, `Medium`, `Large` | exactly one checked | `.selectScale` |
| Character | Four boolean settings | checked from snapshot | inverse setter command |
| Character | `Dancing` | checked from requested value; disabled by effective reduced motion | `.setDancing` |
| Character | `Reset Position` | enabled | `.resetPosition` |
| Character | `Retry Character` | conditional | `.retryCharacter` |
| Status | Labeled diagnostic rows | disabled | none |
| Status | `Copy Diagnostics` | enabled | `.copyDiagnostics` |
| Root | `Quit` | enabled, final after separator | `.quit` |

Status rows pass the complete labeled string—such as `Workspace: <path>`—through `DesktopPetMenuText.display`, so the entire visible title stays within 80 characters. `Diagnostics.text` remains untruncated.

Build information rows in this exact order:

1. `Connection: <connection>`
2. `Codex: v<version>` or `Codex: —`
3. `Workspace: <path>` or `Workspace: —`
4. `Model: <effective model>`
5. `Sandbox: <mode>` or `Sandbox: —`
6. `Approval: <policy>` or `Approval: —`
7. `Reviewer: <effective reviewer>` or `Reviewer: Codex Default`
8. Optional `Connection Warning:`, `Discovery Warning:`, and `Error:` rows

Then add a separator and `Copy Diagnostics`.

- [ ] **Step 7: Run the menu suite**

Run the command from Step 3.

Expected: all `DesktopPetMenuControllerTests` pass.

- [ ] **Step 8: Commit the standalone menu component**

```bash
git add \
  DesktopPet/UI/DesktopPetMenuController.swift \
  DesktopPetTests/DesktopPetMenuControllerTests.swift
git commit -m "feat: add native desktop pet menu"
```

---

### Task 3: Build the Attention-Only Panel as a Standalone Component

**Files:**

- Create: `DesktopPet/UI/AttentionPanel.swift`
- Create: `DesktopPet/UI/AttentionRootView.swift`
- Create: `DesktopPetTests/AttentionPanelTests.swift`

**Interfaces:**

- Consumes: `PetSession.pendingRequests` and existing `PendingRequestCard`.
- Produces:

```swift
@MainActor
final class AttentionPanelController: NSObject {
    init(session: PetSession)
    func focusPendingRequest()
    func setAnchor(characterFrame: NSRect, visibleFrame: NSRect)
    func dispose()
    private(set) var panel: AttentionPanel!
    var isVisible: Bool { get }
}
```

- [ ] **Step 1: Add failing geometry and lifecycle tests**

Create an `@MainActor` `AttentionPanelTests` suite. Port the existing geometry, content-measurement, and refit assertions using the renamed types:

```swift
func testGeometryClampsToSharedSurfaceBounds() {
    let visible = NSRect(x: 0, y: 0, width: 800, height: 700)
    XCTAssertEqual(
        AttentionPanelGeometry.size(contentHeight: 188, visibleFrame: visible),
        NSSize(width: 300, height: 188)
    )
    XCTAssertEqual(
        AttentionPanelGeometry.size(contentHeight: 900, visibleFrame: visible),
        NSSize(width: 300, height: 420)
    )
}
```

Add request-driven lifecycle coverage:

```swift
func testPanelShowsForRawRequestAndHidesOnlyAfterResolution() async {
    let session = makeAttentionSession()
    await session.connect()
    let controller = AttentionPanelController(session: session)
    defer { controller.dispose() }
    XCTAssertFalse(controller.isVisible)

    let request = attentionRequest(id: .integer(1))
    session.receive(.pendingRequest(request))
    XCTAssertTrue(controller.isVisible)

    await session.answer(request, with: .approval(.decline))
    XCTAssertTrue(session.presentationState.pendingAttentionRequests.isEmpty)
    XCTAssertEqual(session.pendingRequests, [request])
    XCTAssertTrue(controller.isVisible)

    session.receive(
        .requestResolved(threadId: "attention-thread", requestId: request.id)
    )
    XCTAssertFalse(controller.isVisible)
}

func testPanelRemainsVisibleAcrossReplacementAndFocusLoss() async {
    let session = makeAttentionSession()
    await session.connect()
    let controller = AttentionPanelController(session: session)
    defer { controller.dispose() }

    let original = attentionRequest(id: .integer(2), command: "pwd")
    let replacement = attentionRequest(id: .integer(2), command: "git status")
    session.receive(.pendingRequest(original))
    session.receive(.pendingRequest(replacement))

    NotificationCenter.default.post(
        name: NSApplication.didResignActiveNotification,
        object: NSApp
    )
    NotificationCenter.default.post(
        name: NSWindow.didResignKeyNotification,
        object: controller.panel
    )

    XCTAssertTrue(controller.isVisible)
    XCTAssertEqual(session.pendingRequests, [replacement])
}
```

Also test:

- Initially hidden.
- Multiple requests reuse one visible panel.
- A failed response remains visible and actionable.
- `focusPendingRequest()` does nothing when the queue is empty.
- A hidden panel stores a changed anchor and uses it on its next presentation.
- `dispose()` hides the panel and prevents later requests from reopening it.
- Combine observation does not retain the controller.

Use these private fixtures:

```swift
@MainActor
private func makeAttentionSession(
    service: AttentionTestService = AttentionTestService()
) -> PetSession {
    PetSession(
        serviceFactory: { service },
        preferencesStore: AttentionTestPreferencesStore(
            preferences: PetPreferences(selectedFolderPath: "/tmp")
        )
    )
}

private func attentionRequest(
    id: RPCID,
    command: String = "pwd"
) -> PendingServerRequest {
    PendingServerRequest(
        id: id,
        method: "item/commandExecution/requestApproval",
        params: .object([
            "threadId": .string("attention-thread"),
            "turnId": .string("attention-turn"),
            "command": .string(command),
        ])
    )
}

private actor AttentionTestService: CodexServing {
    private let responseError: (any Error)?

    init(responseError: (any Error)? = nil) {
        self.responseError = responseError
    }

    func connect(
        eventHandler: @escaping @Sendable (CodexEvent) async -> Void
    ) async throws -> ConnectionInfo {
        ConnectionInfo(
            codexVersion: "test",
            codexHome: nil,
            userAgent: nil,
            warning: nil
        )
    }

    func listRecentThreads(cwd: String, limit: Int) async throws -> [ThreadSummary] {
        []
    }

    func listModels() async throws -> [ModelOption] { [] }

    func startThread(cwd: String) async throws -> ThreadInfo {
        ThreadInfo(
            id: "attention-thread",
            cwd: cwd,
            runtimeStatus: .idle,
            model: nil,
            sandbox: nil,
            approvalPolicy: nil
        )
    }

    func resumeThread(threadId: String, cwd: String) async throws -> ThreadInfo {
        try await startThread(cwd: cwd)
    }

    func unsubscribeThread(threadId: String) async throws {}

    func startTurn(
        threadId: String,
        text: String,
        overrides: TurnOverrides
    ) async throws -> TurnInfo {
        TurnInfo(id: "turn")
    }

    func steerTurn(
        threadId: String,
        expectedTurnId: String,
        text: String
    ) async throws {}

    func interrupt(threadId: String, turnId: String) async throws {}

    func respond(requestId: RPCID, result: JSONValue) async throws {
        if let responseError { throw responseError }
    }

    func disconnect() async {}
}

private final class AttentionTestPreferencesStore:
    PetPreferencesStoring,
    @unchecked Sendable
{
    private var preferences: PetPreferences

    init(preferences: PetPreferences) {
        self.preferences = preferences
    }

    func load() -> PetPreferences { preferences }

    func save(_ preferences: PetPreferences) {
        self.preferences = preferences
    }
}
```

Use a private test error with `AttentionTestService(responseError:)` for the failed-response visibility case.

- [ ] **Step 2: Run the new suite and confirm missing-type failures**

Run:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/AttentionPanelTests
```

Expected: compile failure because the attention types do not exist.

- [ ] **Step 3: Implement the minimal attention root view**

Create:

```swift
struct AttentionRootView: View {
    @ObservedObject var session: PetSession
    let onContentHeightChange: (CGFloat) -> Void

    var body: some View {
        ScrollView(.vertical) {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Label(
                        "Attention Required",
                        systemImage: "exclamationmark.bubble.fill"
                    )
                    .font(.subheadline.weight(.semibold))
                    Spacer(minLength: 8)
                    Text(
                        session.pendingRequests.count == 1
                            ? "1 request"
                            : "\(session.pendingRequests.count) requests"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .padding(12)

                Divider().opacity(0.55)

                VStack(spacing: 10) {
                    ForEach(session.pendingRequests) { request in
                        PendingRequestCard(session: session, request: request)
                    }
                }
                .padding(12)
                .accessibilityLabel("Attention required")
            }
            .background {
                GeometryReader { proxy in
                    Color.clear.preference(
                        key: AttentionContentHeightPreferenceKey.self,
                        value: proxy.size.height
                    )
                }
            }
        }
        .frame(width: PetSurfaceMetrics.width)
        .background(.ultraThickMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .onPreferenceChange(AttentionContentHeightPreferenceKey.self) { height in
            guard height.isFinite, height > 0 else { return }
            onContentHeightChange(height)
        }
    }
}
```

Define the private preference key in the same file. Preserve the current reduce-transparency background fallback and border styling from `PetRootView`.

- [ ] **Step 4: Implement geometry and request-owned visibility**

Port and rename the reusable existing types:

```swift
enum AttentionPanelGeometry
struct AttentionPanelContentMeasurement
enum AttentionPanelRefitPolicy
final class AttentionPanel: NSPanel
```

Implement the controller with one raw-request subscription:

```swift
session.$pendingRequests
    .map { !$0.isEmpty }
    .removeDuplicates()
    .sink { [weak self] hasPendingRequest in
        guard let self, !self.disposed else { return }
        if hasPendingRequest {
            self.presentWithoutActivation()
        } else {
            self.panel.orderOut(nil)
        }
    }
    .store(in: &cancellables)
```

`presentWithoutActivation()` refits then calls `orderFrontRegardless()`. `focusPendingRequest()` must guard the raw queue, refit, activate the app, and call `makeKeyAndOrderFront(nil)`.

`setAnchor` always stores the new frames but refits only while visible:

```swift
func setAnchor(characterFrame: NSRect, visibleFrame: NSRect) {
    anchor = (characterFrame, visibleFrame)
    guard panel.isVisible else { return }
    refitAndPosition(contentHeight: contentHeightForPresentation())
}
```

`dispose()` must be idempotent, clear cancellables, and order the panel out. Do not add outside-dismissal observers, collapse state, generic open/toggle APIs, settings controls, or a quit button.

- [ ] **Step 5: Run attention tests**

Run the command from Step 2.

Expected: all `AttentionPanelTests` pass.

- [ ] **Step 6: Commit the standalone attention surface**

```bash
git add \
  DesktopPet/UI/AttentionPanel.swift \
  DesktopPet/UI/AttentionRootView.swift \
  DesktopPetTests/AttentionPanelTests.swift
git commit -m "feat: add attention-only request panel"
```

---

### Task 4: Integrate the Menu and Delete the Settings Architecture

**Files:**

- Modify: `DesktopPet/DesktopPetApp.swift:12-43`
- Modify: `DesktopPet/Character/CharacterCoordinator.swift:95-152, 188-342, 360-697`
- Modify: `DesktopPet/Character/CharacterInteraction.swift:76-102, 163-165`
- Modify: `DesktopPet/Conversation/ConversationPanelController.swift:5-10, 107-202, 269-290, 480-570`
- Modify: `DesktopPet/Session/PetPreferences.swift:3-62`
- Modify: `DesktopPet/Session/PetSession.swift:78-135, 797-806, 945-955`
- Modify: `DesktopPetTests/CharacterInteractionTests.swift:82-117, 167-172, 302-334`
- Modify: `DesktopPetTests/ConversationPanelTests.swift:12-33` and add raw-request coverage
- Modify: `DesktopPetTests/PetPreferencesTests.swift:5-31`
- Modify: `DesktopPetTests/PetSessionTests.swift:1329-1357`
- Delete: `DesktopPet/UI/PetPanel.swift`
- Delete: `DesktopPet/UI/PetRootView.swift`
- Delete: `DesktopPet/Character/CharacterSettingsModel.swift`
- Delete: `DesktopPetTests/PetPanelLayoutTests.swift`
- Delete: `DesktopPetTests/CharacterSettingsModelTests.swift`

**Interfaces:**

- Consumes: Menu and attention APIs from Tasks 2–3.
- Produces:
  - `CharacterCoordinator.makeMenuSnapshot() -> DesktopPetMenuSnapshot`
  - `CharacterCoordinator.handleMenuCommand(_:)`
  - One status-item menu shared with synchronous character right-click.
  - No settings model, settings panel, collapsed state, or settings/conversation protocol.

- [ ] **Step 1: Change interaction tests to require original-event menu forwarding**

Replace the old right-click test with:

```swift
func testRightClickForwardsOriginalEventForContextMenu() throws {
    let overlay = CharacterInteractionOverlay(frame: .zero)
    let delegate = InteractionDelegateSpy()
    overlay.delegate = delegate
    let event = try XCTUnwrap(
        NSEvent.mouseEvent(
            with: .rightMouseDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 1,
            windowNumber: 0,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 1
        )
    )

    overlay.rightMouseDown(with: event)

    XCTAssertTrue(delegate.menuOverlay === overlay)
    XCTAssertTrue(delegate.menuEvent === event)
}
```

Change the spy to store:

```swift
private(set) weak var menuOverlay: CharacterInteractionOverlay?
private(set) var menuEvent: NSEvent?

func characterInteractionOverlay(
    _ overlay: CharacterInteractionOverlay,
    didRequestMenuFor event: NSEvent
) {
    menuOverlay = overlay
    menuEvent = event
}
```

Remove `testStatusMenuContainsOnlyOpenAndQuit`.

Rename the spy's `toggleCount` to `conversationRequestCount`, implement `characterInteractionOverlayDidRequestConversation(_:)`, and update the accessibility/left-click assertions to expect one conversation request.

- [ ] **Step 2: Add a conversation regression for the full resolving interval**

Delete `testSettingsPresentationHidesConversationWithoutMutatingSurfaceState` and add:

```swift
func testRawRequestBlocksConversationUntilServerResolution() async {
    let service = ConversationPanelTestService(startedThreadIDs: ["task"])
    let session = makeConversationPanelSession(service: service)
    await session.connect()
    let controller = ConversationPanelController(session: session)
    defer { controller.dispose() }

    let request = PendingServerRequest(
        id: .integer(90),
        method: "item/commandExecution/requestApproval",
        params: .object([
            "threadId": .string("task"),
            "turnId": .string("turn"),
            "command": .string("pwd"),
        ])
    )
    session.receive(.pendingRequest(request))
    controller.activateFromCharacter()
    XCTAssertFalse(controller.isVisible)

    await session.answer(request, with: .approval(.decline))
    XCTAssertTrue(session.presentationState.pendingAttentionRequests.isEmpty)
    XCTAssertEqual(session.pendingRequests, [request])
    controller.activateFromCharacter()
    XCTAssertFalse(controller.isVisible)

    session.receive(
        .requestResolved(threadId: "task", requestId: request.id)
    )
    controller.activateFromCharacter()
    XCTAssertTrue(controller.isVisible)
}
```

Update preferences tests to construct and compare `PetPreferences` without `isCollapsed`. Remove collapsed-state setup/assertions from the renamed concurrent-request session test while retaining queue assertions.

- [ ] **Step 3: Run the affected suites and confirm compile/test failures**

Run:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/DesktopPetMenuControllerTests \
  -only-testing:DesktopPetTests/AttentionPanelTests \
  -only-testing:DesktopPetTests/CharacterInteractionTests \
  -only-testing:DesktopPetTests/ConversationPanelTests \
  -only-testing:DesktopPetTests/PetPreferencesTests \
  -only-testing:DesktopPetTests/PetSessionTests
```

Expected: interaction delegate and raw-request conversation expectations fail against the old coordinator/protocol; preference tests do not compile after the production field is removed in the next steps.

- [ ] **Step 4: Replace the interaction command vocabulary**

Remove `CharacterMenuCommand`. Rename the left-click callback to describe its actual behavior:

```swift
func characterInteractionOverlayDidRequestConversation(
    _ overlay: CharacterInteractionOverlay
)

func characterInteractionOverlay(
    _ overlay: CharacterInteractionOverlay,
    didRequestMenuFor event: NSEvent
)
```

Forward left mouse-up and accessibility press to the conversation callback. Forward `rightMouseDown(with:)` synchronously:

```swift
override func rightMouseDown(with event: NSEvent) {
    delegate?.characterInteractionOverlay(self, didRequestMenuFor: event)
}
```

- [ ] **Step 5: Construct only the attention controller at app launch**

Change `applicationDidFinishLaunching` to:

```swift
func applicationDidFinishLaunching(_ notification: Notification) {
    NSApplication.shared.setActivationPolicy(.accessory)
    let attentionPanelController = AttentionPanelController(session: session)
    characterCoordinator = CharacterCoordinator(
        session: session,
        attentionPanelController: attentionPanelController
    )
    Task { await session.connect() }
}
```

Remove the app-delegate `CharacterSettingsModel`, `PetPanelController` property, and startup `show()`. Keep the empty SwiftUI `Settings` scene because it is the app lifecycle scene, not the deleted floating panel.

- [ ] **Step 6: Give the coordinator direct menu and attention ownership**

Change stored properties and initialization:

```swift
private let session: PetSession
private let attentionPanelController: AttentionPanelController
private var menuController: DesktopPetMenuController?

init(
    session: PetSession,
    attentionPanelController: AttentionPanelController,
    preferencesStore: any CharacterPreferencesStoring =
        UserDefaultsCharacterPreferencesStore(),
    legacyPositionStore: any CharacterLegacyPositionStoring =
        UserDefaultsCharacterLegacyPositionStore(),
    bundle: Bundle = .main
)
```

Remove all `settingsModel` ownership, delegate registration, publication, and conformance code.

Configure the status item with weak callbacks:

```swift
private func configureStatusItem() {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    item.button?.image = NSImage(
        systemSymbolName: "pawprint.fill",
        accessibilityDescription: "Desktop Pet"
    )
    item.button?.toolTip = "Desktop Pet"

    let controller = DesktopPetMenuController(
        snapshotProvider: { [weak self] in
            self?.makeMenuSnapshot()
        },
        commandHandler: { [weak self] command in
            self?.handleMenuCommand(command)
        }
    )
    item.menu = controller.menu
    menuController = controller
    statusItem = item
}
```

During `dispose()`, clear `statusItem?.menu`, remove the status item, nil the menu controller, and call `attentionPanelController.dispose()`.

- [ ] **Step 7: Build snapshots directly from authoritative state**

Implement:

```swift
private func makeMenuSnapshot() -> DesktopPetMenuSnapshot {
    let effectiveReducedMotion =
        preferences.forceReducedMotion
        || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    let reconnectVisible: Bool
    switch session.connectionState {
    case .disconnected, .failed:
        reconnectVisible = true
    case .connecting, .connected:
        reconnectVisible = false
    }

    return DesktopPetMenuSnapshot(
        pendingRequestCount: session.pendingRequests.count,
        reconnectVisible: reconnectVisible,
        reconnectEnabled: !session.isTurnActive && !session.isSubmittingInput,
        task: .init(
            chooseFolderEnabled: session.canChangeSelection,
            recentTasks: session.recentThreads.map {
                .init(id: $0.id, title: recentThreadTitle($0))
            },
            recentTasksEnabled:
                !session.recentThreads.isEmpty && session.canChangeSelection,
            newTaskEnabled:
                session.threadInfo != nil && session.canChangeSelection,
            models: session.modelOptions.map {
                .init(
                    id: $0.model,
                    title: $0.displayName.isEmpty ? $0.model : $0.displayName
                )
            },
            selectedModelID: session.pendingOverrides.model,
            modelSelectionEnabled:
                session.threadInfo != nil && !session.isSubmittingInput,
            selectedReviewer: session.pendingOverrides.approvalsReviewer,
            reviewerSelectionEnabled:
                session.threadInfo != nil
                && !session.isSubmittingInput
                && session.canOverrideReviewer,
            keepsLatestReplyVisible: session.keepsLatestReplyVisible
        ),
        character: .init(
            avatar: preferences.avatar,
            scale: preferences.scale,
            clickThrough: preferences.clickThrough,
            pausedAnimations: preferences.pausedAnimations,
            forceReducedMotion: preferences.forceReducedMotion,
            dancing: dancing,
            effectiveReducedMotion: effectiveReducedMotion,
            canRetry: rendererStatus == .fallback && isRetryAvailable
        ),
        diagnostics: .init(
            connection: connectionLabel,
            codexVersion: session.connectionInfo?.codexVersion,
            codexHome: session.connectionInfo?.codexHome,
            workspace: session.threadInfo?.cwd ?? session.selectedFolderPath,
            effectiveModel: session.effectiveModel ?? "Codex Default",
            sandbox: session.threadInfo?.sandbox,
            approvalPolicy: session.threadInfo?.approvalPolicy,
            effectiveReviewer: reviewerLabel(session.effectiveReviewer),
            connectionWarning: session.connectionInfo?.warning,
            discoveryWarning: session.discoveryWarning,
            error: session.lastError
        )
    )
}
```

`recentThreadTitle(_:)` must preserve the existing order: trimmed nonempty name, trimmed nonempty preview, then thread ID. `connectionLabel` maps disconnected/connecting/connected/failed to `Disconnected`, `Connecting…`, `Connected`, and `Failed`. `reviewerLabel` maps `.user` to `Ask me`, `.autoReview` to `Auto-review`, and nil to nil.

- [ ] **Step 8: Route every menu command directly**

Implement the complete switch:

```swift
private func handleMenuCommand(_ command: DesktopPetMenuCommand) {
    guard !disposed else { return }
    switch command {
    case .openConversation:
        conversationController?.activateFromCharacter()
    case .showAttention:
        guard !session.pendingRequests.isEmpty else { return }
        conversationController?.collapse()
        positionAttentionPanel()
        attentionPanelController.focusPendingRequest()
    case .reconnect:
        let session = session
        Task { await session.reconnect() }
    case .chooseFolder:
        chooseFolder()
    case let .resumeRecentThread(id):
        guard let thread = session.recentThreads.first(where: { $0.id == id }) else {
            return
        }
        let session = session
        Task { await session.resumeRecentThread(thread) }
    case .newTask:
        let session = session
        Task { await session.newTask() }
    case let .selectModel(model):
        session.selectModel(model)
    case let .selectReviewer(reviewer):
        session.selectReviewer(reviewer)
    case let .setKeepsLatestReplyVisible(enabled):
        session.setKeepsLatestReplyVisible(enabled)
    case let .selectAvatar(avatar):
        selectAvatar(avatar)
    case let .selectScale(scale):
        selectScale(scale)
    case let .setClickThrough(enabled):
        setClickThrough(enabled)
    case let .setPausedAnimations(enabled):
        setPausedAnimations(enabled)
    case let .setReducedMotion(enabled):
        setReducedMotion(enabled)
    case let .setDancing(enabled):
        setDancing(enabled)
    case .resetPosition:
        resetPosition()
    case .retryCharacter:
        retryCharacter()
    case .copyDiagnostics:
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(makeMenuSnapshot().diagnostics.text, forType: .string)
    case .quit:
        NSApplication.shared.terminate(nil)
    }
}
```

Move the existing folder picker from `PetRootView` into coordinator unchanged:

```swift
private func chooseFolder() {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = false
    panel.canCreateDirectories = true
    panel.prompt = "Select Folder"
    guard panel.runModal() == .OK, let url = panel.url else { return }
    let session = session
    Task { await session.selectFolder(url) }
}
```

- [ ] **Step 9: Replace panel coordination with stable attention anchoring**

After creating character and conversation panels, call both placement methods unconditionally:

```swift
positionConversationPanel()
positionAttentionPanel()
```

Update the attention anchor after screen changes, dragging, scale changes, and reset position even while hidden. `AttentionPanelController` stores hidden anchors cheaply.

Remove coordinator calls that open, toggle, dismiss, or present the old panel. The left-click delegate simply calls `conversationController?.activateFromCharacter()`. The right-click delegate calls:

```swift
menuController?.presentContextMenu(for: event, in: overlay)
```

Remove coordinator-side conversation collapse/panel presentation from the `presentationState` sink; the conversation controller and attention controller now observe the raw queue for their own window behavior. Keep the sink's state-adapter update.

Keep character render policy based on actionable `presentationState.pendingAttentionRequests`; do not replace it with the raw queue.

- [ ] **Step 10: Remove conversation/settings coupling and use raw request gates**

Delete `setSettingsPresented` from `CharacterConversationControlling`, delete `settingsPresented`, its setter, the focus-loss exception, and the early return in `updatePanelPresentation`.

Add one raw-queue observation:

```swift
session.$pendingRequests
    .map { !$0.isEmpty }
    .removeDuplicates()
    .sink { [weak self] hasPendingRequest in
        guard hasPendingRequest else { return }
        self?.collapse()
    }
    .store(in: &cancellables)
```

Remove the two actionable-presentation collapse branches from the existing `presentationState` subscriptions; the new raw-queue subscription is the sole conversation-window collapse trigger.

Replace conversation activation, deferred focus, waiting reconciliation, refocus, and composer-focus checks with:

```swift
session.pendingRequests.isEmpty
```

Continue feeding `presentationState` into `ConversationSurfaceModel`; only window-entry/focus gating changes to the raw queue.

- [ ] **Step 11: Delete collapsed settings state and the old UI**

Remove from `PetPreferences`:

```swift
var isCollapsed: Bool
static let collapsed = "pet.isCollapsed"
```

Remove the initializer argument and all load/save reads and writes. Do not add a migration to remove the old defaults key.

Remove `PetSession.isCollapsed`, its initialization, `setCollapsed(_:)`, and the temporary collapse line in pending-request receipt.

Delete the five obsolete production/test files listed in this task. Do not edit `project.pbxproj`.

Remove `publishSettingsState()` and calls that existed only to refresh the old model. Character operations that affect renderer behavior must still call `publishCurrentConfiguration()`.

- [ ] **Step 12: Run the focused integration gate**

Run the command from Step 3.

Expected: all six affected suites pass. The menu controller must remain explicitly retained, right-click must use the original event synchronously, and the conversation must stay blocked during `Resolving…`.

- [ ] **Step 13: Confirm no Xcode project-file churn**

Run:

```bash
git diff -- DesktopPet.xcodeproj/project.pbxproj
```

Expected: no output.

- [ ] **Step 14: Commit the integrated shell cleanup**

```bash
git add -A -- \
  DesktopPet/DesktopPetApp.swift \
  DesktopPet/Character/CharacterCoordinator.swift \
  DesktopPet/Character/CharacterInteraction.swift \
  DesktopPet/Character/CharacterSettingsModel.swift \
  DesktopPet/Conversation/ConversationPanelController.swift \
  DesktopPet/Session/PetPreferences.swift \
  DesktopPet/Session/PetSession.swift \
  DesktopPet/UI/PetPanel.swift \
  DesktopPet/UI/PetRootView.swift \
  DesktopPetTests/CharacterInteractionTests.swift \
  DesktopPetTests/CharacterSettingsModelTests.swift \
  DesktopPetTests/ConversationPanelTests.swift \
  DesktopPetTests/PetPanelLayoutTests.swift \
  DesktopPetTests/PetPreferencesTests.swift \
  DesktopPetTests/PetSessionTests.swift
git commit -m "feat: move settings into native menu"
```

---

### Task 5: Remove Panel-Only Session Data

**Files:**

- Modify: `DesktopPet/Session/PetSession.swift:29-48, 78-95, 145-160, 590-635, 720-775, 1120-1134`
- Modify: `DesktopPetTests/PetSessionTests.swift:90-120, 250-275`

**Interfaces:**

- Consumes: The final menu/attention UI, which has no activity history or resume banner.
- Produces: A smaller `PetSession` retaining response projection and active-tool counts, but no unused `ToolActivity` or `resumedThreadInfo`.

- [ ] **Step 1: Update resume tests to assert authoritative selected-thread state**

Replace assertions such as:

```swift
XCTAssertEqual(session.resumedThreadInfo?.preview, "Continue the saved work")
XCTAssertEqual(session.resumedThreadInfo?.name, "Recent task")
```

with:

```swift
XCTAssertEqual(session.threadInfo?.preview, "Continue the saved work")
XCTAssertEqual(session.threadInfo?.name, "Recent task")
```

These tests continue to prove the correct task was resumed without retaining a second UI-only copy.

- [ ] **Step 2: Remove unused activity history and resumed-selection duplication**

Delete:

- `ToolActivity`.
- `@Published toolActivity`.
- Every `toolActivity = []`.
- Activity append/bounding branches in `.itemStarted` and `.itemCompleted`.
- `activity(from:completed:)`.
- `@Published resumedThreadInfo`.
- Every assignment to `resumedThreadInfo`.

Keep:

- `responseText`, `responseRevision`, and conversation projection.
- `activeToolItemIDs` and `PetPresentationState.activeToolCount`.
- `cacheFileChange(_:)`, because approval cards use its bounded context.

Simplify connection selection from `(thread: ThreadInfo, resumed: Bool)` to `ThreadInfo`. Remove the `resumed` arguments from `replaceSelection` and `commitSelection`:

```swift
let loaded: ThreadInfo
if let savedThreadID = preferences.threadID, !savedThreadID.isEmpty {
    do {
        loaded = try await newService.resumeThread(
            threadId: savedThreadID,
            cwd: folder
        )
    } catch {
        guard Self.isUnavailableResume(error) else { throw error }
        loaded = try await newService.startThread(cwd: folder)
    }
} else {
    loaded = try await newService.startThread(cwd: folder)
}
let generation = commitSelection(folder: folder, thread: loaded)
```

- [ ] **Step 3: Run the session suite**

Run:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/PetSessionTests
```

Expected: all tests pass; task resume/fallback behavior and active-tool presentation remain covered.

- [ ] **Step 4: Verify panel-only symbols are gone**

Run:

```bash
rg -n "ToolActivity|toolActivity|resumedThreadInfo" DesktopPet DesktopPetTests
```

Expected: no matches.

- [ ] **Step 5: Commit session pruning**

```bash
git add DesktopPet/Session/PetSession.swift DesktopPetTests/PetSessionTests.swift
git commit -m "refactor: remove panel-only session history"
```

---

### Task 6: Update Product Copy, Documentation, and Complete Verification

**Files:**

- Modify: `DesktopPet/Conversation/ConversationProjection.swift:132-145`
- Modify: `DesktopPet/Conversation/ConversationComposer.swift:120-140`
- Modify: `DesktopPetTests/ConversationProjectionTests.swift:245-270`
- Modify: `DesktopPetTests/ConversationSurfaceModelTests.swift:215-240`
- Modify: `DesktopPetTests/ConversationComposerTests.swift:130-160`
- Modify: `README.md:35-145`
- Modify: `Character/README.md:139-143`

**Interfaces:**

- Consumes: Final menu/attention behavior.
- Produces: No user-facing references to deleted Settings, Activity, Open Panel, status panel, control panel, or old type names.

- [ ] **Step 1: Change copy expectations first**

Update projection/surface-model assertions to:

```swift
XCTAssertEqual(
    attention.text,
    "Approval needed in the attention panel."
)
```

Expand composer availability coverage:

```swift
func testAvailabilityExplainsCurrentMenuBasedRecovery() {
    XCTAssertEqual(
        ConversationComposerInputs(
            isConnected: false,
            hasTask: false,
            isSwitchingTask: false,
            isSubmitting: false,
            isTurnActive: false
        ).availability,
        .unavailable("Desktop Pet is not connected.")
    )

    XCTAssertEqual(
        ConversationComposerInputs(
            isConnected: true,
            hasTask: false,
            isSwitchingTask: false,
            isSubmitting: false,
            isTurnActive: false
        ).availability,
        .unavailable("Choose a workspace from the Task menu.")
    )
}
```

Change the externally active assertion to:

```swift
.unavailable("This task is active elsewhere.")
```

- [ ] **Step 2: Run copy-focused tests and confirm old strings fail**

Run:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/ConversationProjectionTests \
  -only-testing:DesktopPetTests/ConversationSurfaceModelTests \
  -only-testing:DesktopPetTests/ConversationComposerTests
```

Expected: failures show the old Settings/Activity text.

- [ ] **Step 3: Replace stale production guidance**

Use this exact health copy:

```swift
case .needsApproval:
    text = "Approval needed in the attention panel."
case .needsInput:
    text = "Input needed in the attention panel."
case .needsAttention:
    text = "Multiple responses needed in the attention panel."
case .error:
    text = "Attention needed — open Status from the menu."
```

Use this exact composer copy:

```swift
guard isConnected else {
    return .unavailable("Desktop Pet is not connected.")
}
guard hasTask else {
    return .unavailable("Choose a workspace from the Task menu.")
}
guard !isSwitchingTask, !isSubmitting else {
    return .unavailable("Desktop Pet is getting ready…")
}
if isTurnActive {
    return .unavailable("This task is active elsewhere.")
}
```

Run the command from Step 2.

Expected: all three suites pass.

- [ ] **Step 4: Rewrite README behavior and architecture**

Update `README.md` to state:

- Persisted pet state is folder, task ID, latest-reply preference, and versioned character preferences; no collapsed settings state remains.
- Folder, recent task, new task, model, reviewer, and latest-reply controls live under the native Task submenu.
- Character settings live under the native Character submenu.
- Reconnect is a conditional root recovery item.
- Status is compact and `Copy Diagnostics` copies only non-content diagnostics.
- `AttentionPanelController` presents pending forms automatically without stealing focus and hides after server resolution.
- `DesktopPetMenuController` builds the status/right-click menu from current state.
- Renderer fallback recovery uses `Retry Character` in the Character submenu; `Open Panel` no longer exists.
- The smoke flow covers status-item menu, character right-click, left-click conversation, Click Through recovery, attention auto-show/`Resolving…`/auto-hide, and absence of settings/activity UI.

Update `Character/README.md` so renderer failure refers to the native menu, Codex session, attention panel, and pending requests rather than a generic settings panel.

- [ ] **Step 5: Run the focused integration gate**

Run:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/DesktopPetMenuControllerTests \
  -only-testing:DesktopPetTests/AttentionPanelTests \
  -only-testing:DesktopPetTests/CharacterInteractionTests \
  -only-testing:DesktopPetTests/ConversationPanelTests \
  -only-testing:DesktopPetTests/PetPreferencesTests \
  -only-testing:DesktopPetTests/PetSessionTests \
  -only-testing:DesktopPetTests/ConversationComposerTests \
  -only-testing:DesktopPetTests/ConversationProjectionTests \
  -only-testing:DesktopPetTests/ConversationSurfaceModelTests
```

Expected: all affected suites pass.

- [ ] **Step 6: Audit stale references and project-file integrity**

Run:

```bash
rg -n \
  "Open Panel|open Settings|in Settings|Open Activity|status panel|control panel|PetPanelController|PetRootView|CharacterSettingsModel|isCollapsed|setCollapsed|setSettingsPresented|pet\\.isCollapsed" \
  DesktopPet DesktopPetTests README.md Character/README.md
```

Expected: no matches. The `Settings { EmptyView() }` app scene is intentionally not matched or removed.

Run:

```bash
git diff -- DesktopPet.xcodeproj/project.pbxproj
git diff --check
```

Expected: both commands produce no output.

- [ ] **Step 7: Run the complete Xcode suite**

Run:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO
```

Expected: the complete Swift/Xcode suite passes. Do not run `npm` because no Character source or build input changed.

- [ ] **Step 8: Perform the macOS smoke flow**

Build:

```bash
xcodebuild build \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO
```

Launch `DerivedData/Build/Products/Debug/DesktopPet.app` interactively and verify:

1. The status item contains Open Conversation, Task, Character, Status, and Quit; Reconnect is absent while healthy.
2. Every checkmark and enablement state matches current session/character state.
3. Right-clicking the character opens identical content at the pointer; left-click still opens the conversation.
4. Click Through prevents character input and remains recoverable from the status item.
5. Copy Diagnostics produces full, stable, labeled fields and contains no request values, response body, or tool command.
6. A harmless structured request auto-presents the attention panel without activating the app.
7. The menu primary changes to `Attention Required (1)…`; choosing it focuses the form.
8. After submission, the card stays visible and disabled as `Resolving…`; server resolution hides the panel without reopening the conversation.
9. No settings disclosure, activity history, Open Panel command, or independently openable settings surface remains.

- [ ] **Step 9: Commit documentation and final verification changes**

```bash
git add \
  DesktopPet/Conversation/ConversationProjection.swift \
  DesktopPet/Conversation/ConversationComposer.swift \
  DesktopPetTests/ConversationProjectionTests.swift \
  DesktopPetTests/ConversationSurfaceModelTests.swift \
  DesktopPetTests/ConversationComposerTests.swift \
  README.md \
  Character/README.md
git commit -m "docs: document menubar settings workflow"
```
