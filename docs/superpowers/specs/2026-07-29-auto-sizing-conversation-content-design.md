# Auto-Sizing Conversation Content Design

## Context

The conversation panel already shares one composer and one response surface
between ordinary text turns and Live Voice. Two layout details prevent that
shared surface from following its content correctly:

- `ConversationComposerHeight` counts only explicit newline characters and
  caps the editor at four lines, so long wrapped input remains one line high.
- Reply text lives in a bounded, indicator-free vertical `ScrollView`, but
  streamed updates do not move that viewport to the newest content.

The result is the same in both modes: entered or transcribed text can disappear
below the composer viewport, and a streaming reply can continue below the
visible response area.

## Goals

- Size the text and voice composer from the actual wrapped text layout.
- Keep the composer between one line and an exact 105-point maximum.
- Keep the composer pinned to its newest content after typed and programmatic
  updates.
- Keep the existing 120-point reply viewport and automatically follow the
  latest streamed response content.
- Apply identical behavior to ordinary text and Live Voice.
- Show no vertical or horizontal scroll indicators.
- Preserve the current keyboard, focus, accessibility, panel placement, and
  submission behavior.

## Non-Goals

- Changing the panel's 300-point width or 420-point overall height limit.
- Changing the reply viewport's 120-point maximum height.
- Adding user-configurable sizing or scrolling preferences.
- Changing message projection, voice transcription, persistence, networking,
  or stream throttling.
- Adding animated scrolling or scroll indicators.

## Design

### Composer Layout

`ConversationComposerTextView` remains the single AppKit-backed composer used
by editable text input and the read-only Live Voice transcript.

The coordinator will measure `NSLayoutManager.usedRect` after configuring the
text container for the scroll view's current content width and ensuring layout.
The resolved height is:

```text
min(max(rendered content height, one line height), 105 points)
```

This replaces hard-newline counting. Wrapped lines, explicit line breaks,
editable text, and programmatic voice-transcript updates therefore use the
same layout path.

If the view does not yet have a usable width, the composer keeps a valid
one-line minimum and remeasures on the next SwiftUI/AppKit update. Width
changes also trigger remeasurement, so adjacent controls cannot leave the
height based on stale geometry.

The existing `NSScrollView` continues to have both indicators disabled. After
each text update and after each height calculation, the text view scrolls to
the end range of its document without changing the current selection. Once
content exceeds 105 points, the viewport remains 105 points high and follows
the insertion point or newest voice transcript without exposing a scrollbar.

### Response Auto-Follow

The existing reply `ScrollView` retains its 120-point maximum and hidden
indicators. A stable, zero-height bottom anchor is placed after the reply text
inside the scroll content.

`ScrollViewReader` scrolls directly to that anchor:

- when the reply first appears; and
- whenever that message's text changes during text or voice streaming.

The scroll is immediate rather than animated so frequent stream updates do not
queue animations or make the response lag behind. Incoming content always
wins over a manual upward scroll and returns the compact viewport to the
latest text.

Short replies retain their intrinsic height and do not reserve the full
120-point viewport. The existing overflow reporting and passive-panel mouse
handling remain unchanged.

### Shared Data Flow

No mode-specific branch is added:

1. Ordinary input updates `session.composerText`; Live Voice updates
   `ConversationVoiceComposerPresentation`.
2. Both values render through `ConversationComposerTextView`, which measures
   and follows its document end.
3. Ordinary streamed replies and Live Voice assistant captions both become
   `ConversationDisplayMessage` values.
4. Every message renders through the same reply view, whose bottom anchor
   follows text changes.

This keeps text and voice behavior synchronized through the components they
already share.

## Reliability and Accessibility

- Empty content resolves to one line.
- Height values remain finite and clamped even during initial zero-width
  layout.
- Repeated updates with unchanged height do not republish the height binding.
- Auto-follow does not alter focus or selection.
- Return, Shift-Return, Escape, marked-text input, and voice read-only behavior
  remain unchanged.
- Composer and reply accessibility labels and values remain unchanged.
- Both AppKit and SwiftUI scroll containers continue to suppress vertical and
  horizontal indicators.

## Testing

Implementation follows red-green TDD with focused native tests:

- wrapped text increases the composer height using real layout rather than
  explicit newline count;
- composer height clamps at exactly 105 points;
- empty text remains one line;
- editable text updates keep the composer at its document end;
- programmatic read-only voice updates use the same sizing and end-following
  behavior;
- streamed ordinary replies follow the bottom anchor;
- streamed Live Voice replies follow the same bottom anchor;
- composer and response containers expose no vertical or horizontal
  indicators;
- short and compact multiline replies retain intrinsic height;
- existing keyboard, focus, passive mouse handling, and panel sizing tests
  remain green.

The final repository-wide `./scripts/check` gate must pass, covering voice
JavaScript tests, the Swift suite, the universal Release build, Character
tests, and production and embedded resource verification.
