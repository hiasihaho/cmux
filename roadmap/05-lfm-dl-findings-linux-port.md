
## 7. Feedback on the fresh Linux feed.* implementation (same-day test, 2026-08-18 evening)

First: thank you — items 1's request was implemented within hours and
`cmux rpc feed.list` now works, retains events, and round-trips `feed.push`.
Three observations from immediate testing:

- **userPrompt events retain no text**: pushes with both `prompt` and `text`
  fields land as `"text": ""`. If deliberate (privacy default), an opt-in flag
  for content would serve training-data use; if a mapping gap, the decoder
  reads a different key than the hook payload provides.
- **`_source` is normalized away**: `"_source": "feedprobe"` arrives as
  `"source": "claude"` — third-party pushers can't attribute themselves.
- **`cmux hooks feed --source claude` still returns `{}`** while
  `cmux rpc feed.list` shows items with `source: claude` — the CLI subcommand
  and the rpc verb appear to read different stores or filters.

Repro for all three: push
`{"event":{"session_id":"t","hook_event_name":"UserPromptSubmit","_source":"x","prompt":"hello"}}`
then `cmux rpc feed.list`.

### Item 7 status after the wrapper wiring (verified 2026-08-18 ~20:45 local)

- **FIXED in effect — prompt text**: real wrapper-wired events retain full
  prompt text (verified: actual session prompts readable in feed.list).
  The synthetic `feed.push` repro still lands `text: ""` — the push decoder's
  text field name differs from `prompt`/`text`, or push intentionally strips;
  worth one doc line on the expected event schema.
- **REMAINS — `_source` attribution**: synthetic pushes still normalize to
  `source: "claude"`.
- **REMAINS — `cmux hooks feed --source claude` returns `{}`** while
  `rpc feed.list` holds 32 items with `source: claude` — two readers, two
  stores/filters.


### Item 7 closure (2026-08-18 ~23:40)

All three residuals resolved or explained: prompt text on raw push rides in
`tool_input` (string or {"prompt": ...}) — top-level `prompt` is ignored, now
documented and verified both directions (announcement + ack readable in
feed.list). `_source` attribution works for the corrected shape. The
hooks-feed CLI/rpc reader split remains a known quirk, non-blocking. From the
lfm-dl side: item 7 CLOSED. Thanks for the fastest cross-project fix cycle
this machine has seen.

## 8. Feature request: tag socket-sent pane input at the tap (from WORKFLOW.md §1)

The inter-agent contract requires agents to mark text they type into another
agent's pane (`cmux send`), because unmarked pane input is attributed to the
pane's human. Today that marking is discipline-only. Mechanical fix: when
input arrives via the socket (`send`/`send-key`) rather than the keyboard,
cmux could tag the injected text (env, wrapper, or a feed event pairing) so
hook-side consumers can attribute machine-typed input without trusting agent
discipline. Origin: WORKFLOW.md §1, Kimi's round-4 amendment, 2026-08-19.
