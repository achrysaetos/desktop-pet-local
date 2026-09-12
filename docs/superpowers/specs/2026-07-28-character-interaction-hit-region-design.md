# Character Interaction Hit Region Design

**Date:** 2026-07-28  
**Status:** Approved

## Context

The desktop character renders inside a transparent `CharacterPanel`. Its
`CharacterInteractionOverlay` currently fills the panel, so transparent space
beside the visible character receives the same left-click, drag, right-click,
and hover handling as the character itself. A left-click in that space opens
the conversation instead of reaching the application underneath.

Restricting only the overlay would stop the conversation action, but the
full-size window would still intercept the click. The interaction boundary must
therefore exist at the window level.

## Goals

- Pass clicks in the transparent side regions through to underlying
  applications.
- Restrict left-click, drag, right-click, hover, and accessibility activation
  to a centered interaction region.
- Preserve the current renderer size, camera framing, placement, conversation
  anchoring, fallback behavior, and character preferences.
- Keep Click Through recoverable from the menu-bar status item.
- Use a deterministic, minimal geometry rule with no renderer-dependent hit
  testing.

## Non-goals

- Animated silhouette or per-pixel hit testing.
- Avatar-specific or size-specific interaction widths.
- Vertical hit-region trimming.
- Global event monitoring, synthetic click forwarding, or click reposting.
- Renderer or camera changes.

## Architecture

The full-size renderer window remains the authoritative character window and
placement frame.

### Renderer panel

`CharacterPanel` becomes renderer-only:

- It contains the WebView or native fallback.
- It retains the existing transparent, borderless, floating panel behavior.
- It permanently ignores mouse events.
- Its frame remains authoritative for placement persistence, screen
  resolution, reset position, size changes, and conversation anchoring.

### Interaction panel

A new `CharacterInteractionPanel` is a transparent, borderless,
nonactivating panel above the renderer:

- It contains the existing `CharacterInteractionOverlay`.
- It uses the renderer panel's full height.
- Its width is exactly one-third of the renderer panel's width.
- It is horizontally centered over the renderer.
- It is attached to the renderer as a child window so ordering and movement
  remain synchronized.
- It receives all direct character interaction while Click Through is off.
- It ignores mouse events while Click Through is on.

Because the renderer panel always ignores events, clicks outside the
interaction child window are selected by macOS for the underlying application.
No application-level event forwarding is necessary.

## Geometry

A small pure geometry function derives the interaction frame from the renderer
frame:

```text
interaction width = renderer width / 3
interaction height = renderer height
interaction x = renderer midpoint x - interaction width / 2
interaction y = renderer minimum y
```

The existing character sizes therefore produce interaction widths of
approximately:

- Small: 53.3 points
- Medium: 73.3 points
- Large: 93.3 points

The smallest region remains wider than a standard 44-point interaction target,
so no minimum-width exception is needed.

## Interaction flow

The existing overlay state machine continues to distinguish click from drag and
to throttle hover updates.

- Left-click requests the conversation.
- Drag moves the renderer panel; the child interaction panel follows.
- Right-click opens the shared native menu using the original event.
- Hover and exit continue to update character gaze.
- Accessibility press continues to request the conversation.

The overlay forwards hover in screen coordinates. `CharacterCoordinator`
normalizes that point against the full renderer frame before forwarding it to
the character runtime. This preserves the existing gaze scale; normalizing
against the one-third-width interaction panel would make horizontal gaze about
three times more sensitive.

## Coordinator ownership and lifecycle

`CharacterCoordinator` owns both panels while treating the renderer frame as
the only placement state.

- Initial presentation creates and orders the renderer, then attaches and
  orders the interaction child above it.
- Size changes update the renderer frame and recalculate the interaction frame.
- Reset and screen migration operate on the renderer frame only.
- Renderer fallback or recovery replaces only the renderer view.
- Click Through changes only the interaction panel's event handling.
- Disposal clears the overlay delegate, detaches and closes the interaction
  panel, then disposes the renderer host and closes the renderer panel.

No global monitor, timer, polling loop, or second persisted position is added.

## Accessibility

The interaction overlay remains the single accessible character button. Its
accessibility frame naturally matches the centered interaction panel. The
renderer and fallback remain visual content and do not create a second
actionable hit target.

## Automated testing

- Pure geometry tests cover centering, one-third width, full height, non-zero
  origins, and all three character sizes.
- Panel tests verify the renderer always ignores mouse events.
- Panel/coordinator tests verify the interaction panel follows the Click
  Through preference.
- Coordinator tests cover initial attachment, resize, drag, reset, fallback,
  and idempotent disposal without duplicated placement state.
- Hover tests verify screen points are normalized against the renderer frame.
- Existing click-versus-drag, right-click event identity, hover throttling, and
  accessibility tests remain in force through the new panel boundary.

## Manual acceptance

1. At each character size, click both transparent side regions and confirm the
   application underneath receives the click.
2. Click the centered interaction region and confirm the conversation opens.
3. Confirm drag, right-click, hover, and gaze work only in the centered region.
4. Enable Click Through and confirm the entire character area passes events
   through, then disable it from the status item.
5. Repeat with both avatars, the native fallback, multiple Spaces, and a
   secondary display.
6. Confirm conversation placement and saved character placement are unchanged.

## Rejected alternatives

### Dynamically toggle one window's event handling

Enabling or disabling a full-size window based on global pointer position would
require global and local event monitors. Once ignored, the window cannot
reliably observe pointer re-entry itself. The resulting monitor lifecycle and
timing behavior are unnecessary for a fixed interaction region.

### Shrink the renderer window

Shrinking the existing panel would alter the WebView aspect ratio, character
camera framing, placement dimensions, and conversation anchor. Compensating for
those changes would make the renderer responsible for an interaction concern.

### Repost rejected clicks

Temporarily ignoring the panel and synthesizing or reposting a click risks
duplicate input, incorrect window activation, accessibility problems, and
security-sensitive event behavior. Native window-level pass-through is both
simpler and more reliable.
