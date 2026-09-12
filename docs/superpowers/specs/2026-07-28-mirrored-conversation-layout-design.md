# Mirrored Conversation Layout Design

## Goal

Make the conversation surface look like the same composition reflected across
the character's horizontal axis when it moves from above the character to
below it.

The textbox or waiting control remains the bubble nearest the character.
Replies extend away from the character: upward when the surface is above and
downward when it is below. The surface uses the same character overlap on both
sides.

## Current Behavior

`CharacterPlacement.conversationPlacement` centers an anchored surface
horizontally and chooses an above or below position based on the available
screen space.

The two vertical positions are currently asymmetric:

- Above starts at `characterFrame.maxY - overlap`, where `overlap` is 18% of
  the character height.
- Below ends 10 points below `characterFrame.minY`.

`ConversationSurfaceView` moves the thought tail to the character-facing edge,
but it always renders replies before the textbox or waiting control. As a
result, replies remain above the textbox even when the whole surface is below
the character.

## Placement Geometry

Keep the existing above position as the source of truth. Define the below
position as its exact vertical reflection across `characterFrame.midY`.

With:

```text
overlap = characterFrame.height * conversationOverlapRatio
```

the candidate origins are:

```text
aboveY = characterFrame.maxY - overlap
belowY = characterFrame.minY + overlap - surfaceHeight
```

The character-facing surface edges are therefore:

```text
above bottom edge = characterFrame.maxY - overlap
below top edge    = characterFrame.minY + overlap
```

Both candidates overlap the character by the same amount. The obsolete
below-only `conversationGap` constant is removed.

Available-room comparison uses the same candidate edges:

```text
roomAbove = usableFrame.maxY - characterFrame.maxY + overlap
roomBelow = characterFrame.minY - usableFrame.minY + overlap
```

The existing selection policy remains unchanged:

1. Prefer above when the complete above candidate fits.
2. Otherwise choose below when the complete below candidate fits.
3. When neither fits, choose the side with more room, preferring above on a
   tie.
4. Clamp the chosen frame to the inset visible screen frame.

Screen clamping can necessarily prevent a literal mirror when neither candidate
fits. No new exceptional positioning rules are added.

The same geometry helper remains authoritative for both the conversation and
attention panels. The attention panel therefore inherits symmetric
character-facing placement, while its internal form layout remains unchanged.

## Conversation Content Order

Represent the three surface sections explicitly:

- replies: retained response messages and any live status
- interaction: textbox while composing or waiting control during a turn
- tail: the two-dot thought tail when bubble content exists

Order them by side:

```text
above: replies -> interaction -> tail -> character
below: character -> tail -> interaction -> replies
```

The side-dependent order is defined once in a small pure layout policy and
consumed by `ConversationSurfaceView`. Individual section rendering remains in
the view, avoiding duplicated reply, composer, waiting, or tail implementations.
Stable section identities let SwiftUI move the same logical sections rather
than maintaining two separate surface trees.

This ordering applies only to the conversation surface. Attention forms retain
their existing internal order.

## Unchanged Behavior

The change does not alter:

- horizontal centering or visible-screen horizontal clamping;
- surface width, measured height, maximum height, or reply scrolling;
- which side is preferred when both complete candidates fit;
- textbox focus, submission, waiting, stop, collapse, or passive-reply
  behavior;
- conversation and character panel levels or activation behavior;
- character placement, dragging, sizing, persistence, or interaction region;
- message contents, response projection, animation timing, or accessibility
  labels.

No new preference, persisted state, observer, timer, or panel is introduced.

## Testing

Focused automated tests cover:

1. Above and below candidate frames use equal overlap and are exact vertical
   reflections for symmetric inputs.
2. A character near the top falls back below using the mirrored candidate.
3. When neither candidate fits, available-room comparison is symmetric and the
   chosen frame remains clamped to the usable screen.
4. The above section order is replies, interaction, tail.
5. The below section order is tail, interaction, replies.
6. Tail omission does not disturb the relative order of replies and
   interaction.

The full test suite verifies that existing conversation, attention, placement,
focus, session, and renderer behavior remains intact.

Manual verification places the character once near the bottom and once near the
top, then confirms:

- the textbox is equally close to the character in both states;
- the tail remains on the character-facing edge;
- replies grow upward above the character and downward below it;
- long replies remain scrollable;
- moving or resizing the character repositions the visible surface correctly.

## Alternatives Rejected

### Equal External Gap

Giving both sides a fixed clear gap would be symmetric, but it would change the
approved above composition and move the surface farther from the character.
The requested behavior is a reflection of the current above state, so the
existing overlap is preserved.

### Reorder Content Only

Reversing the below content order without changing panel geometry would leave
the unequal above overlap and below gap. It would not satisfy equal vertical
distance.

### Separate Conversation and Attention Placement

Forking the shared anchor geometry would duplicate side selection and clamping
logic. The same symmetric character-facing distance is appropriate for both
anchored surfaces, while only the conversation needs internal section
reordering.
