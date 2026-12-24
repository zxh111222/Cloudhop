# Skydive protocol

`skydive-protocol.v1.json` is the client-brain wire contract as JSON Schema
(draft 2020-12). One WebSocket per session at `ws://127.0.0.1:8765/v1/session`.
Each text frame is one JSON envelope `{type, id, session, ts, data}` and
validates against the schema; binary frames carry media with a 13-byte header
(`x-media`).

## What the file holds

- `$defs/Envelope`: the envelope, the list of event types, and which `data`
  schema each type uses. Brain frames always carry `id`, `session` and `ts`.
- One `$defs` entry per payload, with `x-events` (the event names that use it),
  `x-direction` (`client-to-brain` or `brain-to-client`), `x-swift` (the
  Swift type) and `examples`.
- `x-media`, `x-modes` (`dry-run` is the default), `x-capabilities`,
  `x-client-errors` and `x-observed-via`: the enumerations clients share.
- `x-draw`: drawing on screen (shapes, ink, the answer card): the lines, options,
  limits and user controls. The macOS client implements it; Windows and Linux
  are marked TODO there and do not send the `draw` capability yet.

Unknown fields are rejected (`additionalProperties: false`), so a field added
on one side and not here fails the tests.

## Who checks it

| Implementation | Test |
|---|---|
| Python brain | `tests/test_protocol_spec.py`: the events the brain receives and emits match the spec, emitted keyword fields are known, every frame of a fake dry-run session validates, the media header and modes match |
| Swift client | `tests/test_protocol_spec.py` reads `Protocol.swift` (events, fields, JSON types, what may be null); `ProtocolSpecTests.swift` decodes every example into the Swift types |
| Rust clients | `clients/core/tests/spec.rs`: events, media header, modes, client payload keys, brain examples parse |
| Rust brain | `clients/protocol/tests/spec.rs`: every client example decodes for each of its events, every payload accepts all of its schema's properties and rejects unknown ones |

`make test-protocol` runs all four.

## Changing the protocol

1. Edit the schema first, with an example for any new payload.
2. Update the brain, the Swift client and `clients/protocol/src/` (`lib.rs`
   for the clients, `brain.rs` for what the brain receives).
3. `make test-protocol`. A new optional field keeps v1; removing or renaming a
   field, or changing what a field means, needs v2 at a new path.

## Rules every client keeps

- Dry-run is the default mode: plan every event, post nothing.
- Guide mode never acts: the client itself refuses every input-posting line
  (click, press, type, element lines) in a guide session, whatever the brain sends.
- `session.create.platform` (`macos`, `windows`, `linux`; absent: the brain
  assumes its own OS) tells the brain which keyboard to plan for: ctrl
  shortcuts on Windows and Linux, where `cmd` is the Windows or Super key.
- Full-screen capture is the default; Private mode binds to one app instance
  (pid plus start time) and fails closed (no window, no frame; a foreign frame
  or a reused pid stops capture for good).
- Accessibility reads only the bound target. Secure text fields and everything
  under them are never read or listed. Another app's name never goes to the
  brain (`client.state.frontmost_app` is the target's name or null).
- Esc twice stops everything (`computer.input.nack` with scope `escape`). A client
  that draws clears its drawings on one Esc and says so (`draw.event` cleared).
- Drawings never post input and are never drawn over a password field.
- A client without UI denies every `confirm.request`.
- The brain listens on loopback only unless the user opts into a remote brain.

## Saved routines

A client that owns local routines advertises `routines` in `session.create`.
Wait for `session.created.routines == true` before sending `routines.set`.
That message replaces the named plans in this session only. An empty list
clears them. Registration never starts a task or reads another client's files.

In Private mode, the last `task.updated` for a successful, user-started
planner task can include a `routine` candidate. Offer it for review before
saving. A done status alone is insufficient. Each step names a role and
label, or explicitly returns control to the planner. A search step references
a one-based word in the original request. No element numbers, coordinates,
field values or raw typing commands belong in a routine. A single left click
can become a press on the named element under it. For other gestures the
element, when known, is only a hint for the planner.

The user can type or say `run <name>` in the same target app. An explicit Run
button sets `input.text.append.routine_only` to reject a missing routine
instead of treating the stale name as a new request. A unique,
enabled target in the current table goes through normal safety checks,
confirmation and client acknowledgment. An unresolved step passes the
original request and progress to the configured planner. A denial, a stop
or an uncertain acknowledgment ends the run. Guide never acts. Clients
without this capability keep the ordinary task flow.

## Cloudhop / Skydive v1 additions

- Optional `session.create.assistant_name` is a bounded, validated display name.
- `voice.review` requests a `session.created.voice_review` acknowledgement.
  After negotiation, non-stop dictation produces a `live.transcript` with
  `review: true` for editing, without starting a task. A confirmed
  `input.text.append` uses `spoken: true` and `reviewed: true` and can also
  request `instant_only`. The pre-review cursor position is discarded.
  Unreviewed Apple fallback transcripts take the same review path. Commands
  that answer a voice question can carry `reply_to_voice: true`.
  See [the protocol notes](../docs/PROTOCOL.md).

- A paired client advertising `voice.turns` waits for `session.created.voice_turns`
  before sending hands-free turns. `input.audio.end` may use `instant_only`
  after negotiation. The final user `live.transcript` can carry `stopped`
  for a spoken stop. A transcript with `review` still needs confirmation.
  Speech playback pauses turn detection. Duplex Live audio is separate.
- `pointer.exact` associates a release-time pointer with a one-use `pointer_id`.
  `click.aim` with `ax.query` supports an optional `aim` probe for a labeled
  left click. Only a unique `matched` result can bind an `aim_id`. The client
  rechecks the target at dispatch and rejects stale or unsupported references.
  A paired Mac in Drive can additionally offer `click.find` for a complete,
  user-supplied list of two to six distinct quoted button names. Only this
  lookup sets `aim.find`. It sends zero placeholders for both coordinates
  and uses `start`, then the preceding successful click's `aim_id`. Each
  step needs a fresh frame, an exact unique enabled button in the same
  focused window, the ordinary safety decision and a new one-use binding.
  A lost acknowledgement, timeout or unchanged screen ends the sequence.
  See [the protocol notes](../docs/PROTOCOL.md) for scope and invalidation.
- The macOS client advertises `instant.only`. A supporting service sets
  `session.created.instant_only` to true. A client must see that response before
  sending `input.text.append.instant_only: true`. An unsupported peer, a
  conflicting flag or a miss must never silently reroute this request to a
  planner. A miss reports `instant_required`. Normal input retains its usual
  behaviour. This flag does not change safety checks or Live audio.
- The client advertises `planner.usage` to receive `task.updated.planner_usage`
  on completion. It carries a route and turn count. Optional input and output
  token totals come from the provider, excluding other services. An absent
  total is unknown. A local shortcut reports zero planning turns and tokens.
  A final update with usage can follow an earlier done event for the same task.
- An accessibility element may carry `focused: true` to preserve that row when
  compacting planner messages. IDs and the full execution table stay unchanged.
  The original owner proof labels remain in use for protocol compatibility.

## Paired Mac clients

- A client advertises `project.keys` and checks `session.created.project_keys` before sending a `project_id` on a typed or spoken request. The value contains the editor family and a random request reference. Only the client keeps the process identity, window number, bounds and title fingerprint. A matching `press` item must return the same reference. The client checks the same document and focus again before each key down. This channel only allows one approved chord or at most twelve identical single-frame arrows. It never grants permission to run an arbitrary script.
- With `conversation.assist` acknowledged, `answer_only` marks a question during a task. An interrupted voice turn can also mark `interjected`. A question cannot also bind a project or replay an action. The standalone `chat.only` capability is retained for wire compatibility. The Mac panel uses the independent in-task switch.
- The paired pointer and named-target paths use `pointer.exact` and `click.aim`. A lost target, expired reference, changed label or changed window must stop the action. After a review, a pre-review pointer coordinate cannot be used to click.
- A `planner.progress` client can distinguish planner activity from being disconnected. Reconnection does not replay a partially executed request.
