# Descriptive Codex Activity Notes Design

**Status:** Approved design
**Date:** 2026-07-29

## Summary

Replace the generic `Thinking…` and `Working…` labels with a short description
of Codex's current activity whenever the existing app-server event stream
provides enough information. Keep the two generic labels only as fallbacks.

The implementation adds one small projection in `PetSession`. It converts
already-received Codex item events into one bounded, user-visible activity
string. `ConversationSurfaceModel` presents that string in the existing status
slot for both text and voice. No new view, history, setting, timer, dependency,
or protocol request is added.

## Goals

- Show the most useful current Codex activity instead of a generic busy state.
- Prefer Codex-authored commentary, reasoning summaries, and the current plan
  step when those user-facing fields are available.
- Give each existing Codex item type a stable, plain-language fallback.
- Use the same activity note in the normal text composer and the unified voice
  composer.
- Keep presentation bounded, transient, deterministic, and safe to render.
- Preserve `Thinking…` and `Working…` as quiet and unknown-activity fallbacks.

## Non-goals

- A raw event log, activity history, transcript, progress panel, or completion
  notification.
- Displaying commands, paths, arguments, diffs, tool output, URLs, search
  queries, prompts, errors, or raw reasoning.
- Heuristically parsing command strings to invent more specific descriptions.
- Covering deprecated notifications, hook lifecycle events, or every possible
  future protocol edge case.
- Changing Codex execution, cancellation, conversation persistence, or voice
  transport behavior.
- Adding user configuration for activity notes.

## Current-system Findings

`PetSession` already receives complete `item/started` and `item/completed`
payloads, but reduces active work to a count of item identifiers.
`ConversationProjection` consequently knows only whether the count is zero and
maps the turn to `Thinking…` or `Working…`.

`ConversationSurfaceView` also hard-codes `Thinking…` for its waiting state, so
the richer live status computed elsewhere is not visible while a response is
pending.

The existing Codex protocol supplies enough semantic information to improve the
label without creating another data source. Its current thread items are:

- user message, hook prompt, agent message, plan, and reasoning;
- command execution, file change, MCP tool call, and dynamic tool call;
- collaboration tool call and subagent activity;
- web search, image view, sleep, and image generation;
- enter review mode, exit review mode, and context compaction.

## Chosen Approach

Add a single `CodexActivityProjection` owned by `PetSession`.

The projection keeps an ordered collection of active item identifiers and their
already-mapped display notes. Starting or updating an item makes it the current
activity. Completing it removes it and reveals the newest remaining active
item. Turn completion, task changes, disconnects, and terminal session states
clear the projection.

Only three event sources may supply dynamic text:

1. commentary-phase agent messages;
2. user-facing reasoning summaries;
3. the current in-progress plan step.

All other item data maps to fixed application-owned phrases. This preserves the
useful detail Codex intentionally exposes while avoiding a general-purpose
event renderer and accidental disclosure of operational payloads.

`ConversationSurfaceModel` reads the projected note alongside the existing
conversation presentation. The status priority is:

1. existing attention or error presentation;
2. the active voice transcript in the shared composer;
3. the descriptive Codex activity note;
4. `Working…` when an unknown item is active;
5. `Thinking…` when a turn is active but no item is recognizable.

The current 250 ms presentation coalescing remains the only update throttle.

## Minimal Item Mapping

| Codex item | Display note |
|---|---|
| User message | No activity note |
| Hook prompt | No activity note |
| Agent commentary | Bounded commentary text |
| Final or unclassified agent message | `Responding…` |
| Plan | Current in-progress step, otherwise `Planning the work…` |
| Reasoning | User-facing summary, otherwise `Analyzing the task…` |
| Command execution: read | `Reading files…` |
| Command execution: list | `Listing files…` |
| Command execution: search | `Searching the codebase…` |
| Command execution: recognized mixed action | `Inspecting the codebase…` |
| Command execution: unknown action | `Running a command…` |
| File change | `Editing a file…` or `Editing N files…` |
| MCP tool call | `Using <app name>…` when a bounded app name is supplied, otherwise `Using a connected tool…` |
| Dynamic tool call | `Using a tool…` |
| Collaboration: spawn | `Starting a subagent…` |
| Collaboration: send input | `Updating a subagent…` |
| Collaboration: resume | `Resuming a subagent…` |
| Collaboration: wait | `Waiting for subagents…` |
| Collaboration: close | `Closing a subagent…` |
| Subagent started | `A subagent started working…` |
| Subagent interacted | `Coordinating with a subagent…` |
| Subagent interrupted | `A subagent was interrupted…` |
| Web search | `Searching the web…` |
| Open web page | `Reading a web page…` |
| Find in web page | `Searching within a web page…` |
| Other web action | `Browsing the web…` |
| Image view | `Inspecting an image…` |
| Sleep | `Waiting…` |
| Image generation | `Generating an image…` |
| Enter review mode | `Starting a review…` |
| Exit review mode | `Finishing the review…` |
| Context compaction | `Summarizing conversation context…` |
| Unknown active item | `Working…` |
| Active turn without an item | `Thinking…` |

Command subtypes use the protocol's structured action metadata. They do not
inspect shell text. When that metadata is absent or unrecognized, the generic
command note is sufficient.

## Narrative Text Rules

Commentary, reasoning summaries, plan steps, and MCP app names pass through one
small display-text normalizer:

- collapse line breaks and repeated whitespace into one compact line;
- discard empty output;
- cap the result at 512 UTF-8 bytes without splitting a scalar;
- append an ellipsis when truncation occurs.

No other raw protocol field is eligible for interpolation. Narrative text lives
only in transient presentation state and is never added to
`PetPresentationState`, persistence, diagnostics, or request history.

## Activity Selection and Lifetime

The newest started or meaningfully updated active item wins. This produces a
stable answer for ordinary overlap without a special case for every possible
event ordering.

Commentary and reasoning-summary updates may remain visible after their item
completes until a newer activity starts or response streaming begins. They are
explanatory context, not operation entries. Once displaced by a newer activity,
they are not resurrected.

The first assistant response content takes presentation priority and replaces
the activity note through the existing reply flow. Activity state is also
cleared at the existing lifecycle boundaries. There are no artificial
completion flashes or delay timers.

## Text and Voice Presentation

The activity string occupies the existing interaction/status slot. Text and
voice consume the same value and the same response bubble.

Voice lifecycle labels remain suppressed. Starting, listening, muting, and
stopping voice do not create activity text. When recognized speech exists it
continues to occupy the shared composer; otherwise an active Codex activity may
use the normal status slot exactly as it does for text.

## Testing

Focused unit tests cover:

1. each fixed item mapping and the three approved dynamic-text sources;
2. newest-active selection, item completion, and lifecycle reset;
3. unknown-item and quiet-turn fallbacks;
4. whitespace normalization, byte bounds, and rejection of raw payload fields;
5. response streaming replacing the activity note;
6. the same note appearing through text and voice presentation.

View tests need only verify that the existing waiting/status slot renders the
model-provided note rather than a hard-coded label.
