# cmux Linux Port — Progress Log

Companion to [`PORTING.md`](PORTING.md) (the plan). This file records what has
actually been done, the decisions taken, and how each step was verified.
Newest entries last. Started 2026-07-16.

This log is chronological evidence — the right shape for "what happened
on the 21st?". For "we're about to do X, what do we already know?", read
[`LESSONS.md`](LESSONS.md), which distills the transferable lessons and
points back here for the evidence.

## 2026-07-16 — Bootstrap, analysis, Phase 0, Phase 1

### Toolchain bootstrap (Fedora 43 host)

- swiftly does **not** support Fedora ("Unsupported Linux platform").
- Interim: swift.org **ubi9 tarball** (Swift 6.2.4) extracted to
  `~/.local/swift-toolchain/` — runs and compiles fine on Fedora 43.
- Final: Fedora's `swift-lang 6.2-4.fc43` package installed (user-run
  `sudo dnf install swift-lang`); plain `swift build` now works. The tarball
  is redundant (≈5 GB, safe to delete).
- zig 0.15.2 tarball at `~/.local/zig/zig-x86_64-linux-0.15.2/` for
  libghostty (system zig 0.16.0 is too new for the ghostty fork's
  `minimum_zig_version = 0.15.2`).

### Codebase analysis

Full subsystem survey of the macOS app (48 files, ~74k lines Swift) — results
folded into the disposition table in `PORTING.md`. Headlines:

- Terminal rendering is entirely inside **libghostty** (cmux passes an
  `NSView*` and callbacks; Metal/IOSurface code on the cmux side is
  observation/debug only) → discarded on Linux, ghostty renders via GL.
- `TerminalWindowPortal`/`BrowserWindowPortal` (~2.9k lines) are AppKit
  compositing workarounds → not ported at all.
- Control socket protocol (v1 text + v2 JSON) and the CLI are
  Foundation/POSIX → ported nearly as-is (see Phase 1).
- Big rewrites ahead: Bonsplit (splits/tabs) and WKWebView browser panels.

### Phase 0 — walking skeleton ✅

`linux/` SwiftPM package, UI via **Adwaita for Swift**:

- `cmux-adw` binary: `AdwApplicationWindow` + `OverlaySplitView`, vertical-tab
  sidebar with attention dots (●), tab create/close/select, placeholder
  content page. Verified running on the host Wayland session.
- **adwaita-swift pinned to `664cadd`** (last GNOME 49-compatible commit).
  Its `main` targets the GNOME 50 SDK and uses e.g.
  `gtk_picture_set_isolate_contents` (GTK 4.22) → fails against Fedora 43's
  GTK 4.20 headers. Discovered via `git log -S`; pin documented in
  `linux/Package.swift`.

### Dual-target GNOME 49 + GNOME 50 ✅

- `CMUX_GNOME=50 swift build` switches the adwaita-swift dependency to
  `main` (env var read at manifest evaluation).
- `linux/scripts/build-gnome50.sh` builds in a **Fedora 44 podman container**
  (GTK 4.22.4 / libadwaita 1.9.2 verified), artifacts in `.build-gnome50/`
  (`--userns=keep-id`, SELinux `:Z` mount). Both variants verified:
  `Build complete!` on 49 (host) and 50 (container, adwaita-swift `main`
  d3dab6a).
- The 50-built binary happens to start on the 49 host (lazy PLT binding, no
  GNOME-50-only API used yet) — do not rely on this.

### Phase 1 — control plane ✅

**Server** (`linux/Sources/CmuxAdw/`):

- `ControlSocketServer.swift` — AF_UNIX server; socket at
  `$CMUX_SOCKET_PATH` → `$XDG_RUNTIME_DIR/cmux.sock` → `/tmp/cmux-$UID.sock`,
  mode 0600. Thread per connection; **multiple newline-delimited
  request/response rounds per connection** (the macOS server loops — the CLI
  reuses one connection for a whole command run; a close-after-one-reply
  server breaks `cmux notify`). `SIGPIPE` ignored (a hanging-up client must
  not kill the app). Commands are marshalled to the GTK main loop via GLib
  idle sources (`Idle` + semaphore) because Meta/Adwaita state is
  main-thread-only.
- `ControlProtocol.swift` — wire-compatible verb subset.
  v1: `ping, auth, list_workspaces, new_workspace, select_workspace,
  current_workspace, close_workspace, notify, notify_surface, notify_target,
  list_notifications, clear_notifications, help`.
  v2: `system.ping, system.capabilities, window.list, workspace.list/
  create/select/current/close, surface.list, notification.create/list/clear`.
  Response shapes copied from `Sources/TerminalController.swift` handlers.
- `RefRegistry.swift` — `workspace:<n>`-style handle refs (ordinal per kind,
  encounter order), like the macOS v2 ref registry.
- Each tab carries a placeholder `surfaceId` so the CLI's
  workspace→surface resolution works before real surfaces exist (Phase 2).

**CLI** (`CLI/cmux.swift`, shared source — Linux fixes behind `#if`):

- `import Darwin` → Glibc with a tiny `enum Darwin` shim for the four
  `Darwin.`-qualified syscalls (close/connect/read/write).
- `SOCK_STREAM` is `__socket_type` on Glibc → `Int32` shadow constant.
- `_NSGetExecutablePath` → `/proc/self/exe` readlink.
- New shared `cmuxDefaultSocketPath()` (XDG path on Linux).
- Built as target `CmuxCLI` via symlink `linux/Sources/CmuxCLI → ../../CLI`
  (SwiftPM follows it); binary named `cmux`.

**Verified end-to-end** (app running on Wayland, real CLI binary):

```text
$ cmux ping                          → PONG
$ cmux list-workspaces               → * workspace:1  Terminal 1  [selected]
$ cmux new-workspace --cwd ~/cmux    → OK workspace:2
$ cmux notify --title "Claude Code" --subtitle "Task done" \
      --body "Agent needs your review"          → OK
$ cmux select-workspace --workspace 0           → OK workspace:1
$ cmux notify --workspace workspace:2 --title "Second ping" --body "from CLI" → OK
$ cmux list-notifications
0:…|read|Claude Code|Task done|Agent needs your review
1:…|unread|Second ping||from CLI
```

Attention dot appears on the non-selected workspace's sidebar row; selecting
a workspace marks its notifications read and clears the dot (macOS
mark-read-on-focus semantics).

### Phase 2 groundwork — libghostty ✅ (build) / gap identified (embedding)

- `ghostty/` submodule (manaflow-ai/ghostty fork, 1.3.0-dev) checked out;
  requires zig 0.15.2 (fetched, see toolchain).
- `zig build -Dapp-runtime=none` **succeeds on Linux**: produces
  `zig-out/lib/libghostty.{a,so}`, `libghostty-vt.so` and
  `zig-out/include/ghostty.h`.
- **Gap:** the C embedder API in the produced `ghostty.h` only defines
  `GHOSTTY_PLATFORM_MACOS/IOS` (`ghostty_platform_u` = `{nsview}`/`{uiview}`)
  — there is no GTK/Linux platform variant. Ghostty's own Linux app links
  the Zig `apprt/gtk` code directly instead of using libghostty's C API.
  Embedding options, in preference order:
  1. **VTE stopgap** (`vte291-gtk4-devel`): a real terminal widget behind a
     `TerminalSurfaceWidget` abstraction — working shells, titles, bells in
     days, swappable later.
  2. **Zig C-shim around ghostty's GTK apprt**: export a small C API
     (`cmux_ghostty_surface_widget_new(...) -> GtkWidget*`) from a Zig
     module linking the fork's `apprt/gtk` internals — true Ghostty fidelity,
     medium effort, needs maintenance against the fork.
  3. **Track upstream libghostty**: upstream is factoring out embeddable
     pieces (`libghostty-vt` already ships — VT state machine without
     renderer); a cross-platform embedder API is the stated direction.

### Phase 2 (part 1) — real terminals via VTE ✅

Repo forked to https://github.com/hiasihaho/cmux (branch `linux-port`;
`upstream` remote = manaflow-ai). Then:

- `CVte` system-library target (`pkgConfig: vte-2.91-gtk4`) — GTK4 widget
  structs are opaque in GTK4 headers, so most gtk_* calls take
  `OpaquePointer`; only `VteTerminal*`/`GtkWidget*` are typed.
- `TerminalSurfaces.swift` — `TerminalStackWidget`, a custom `AdwaitaWidget`
  hosting a `GtkStack` with one VTE terminal (in a `GtkScrolledWindow`) per
  tab. Children are managed imperatively in `update()` and kept alive across
  tab switches (declarative diffing would respawn shells). `SurfaceRegistry`
  maps surfaceId → `VteTerminal*` for the control protocol.
- Shells spawn via `vte_terminal_spawn_async` with the cmux environment:
  `CMUX_WORKSPACE_ID`, `CMUX_SURFACE_ID`, `CMUX_SOCKET_PATH` — so `cmux`
  invoked *inside* a tab targets that tab, like on macOS.
- Signals: `window-title-changed` → tab title (bash's OSC title works out of
  the box: tabs show `user@host:dir`); `bell` → attention dot + notification.
- New protocol methods: v2 `surface.send_text` / `surface.read_text`
  (CLI `send` / `read-screen`), v1 `send`.

Verified end-to-end against the running app:

```text
$ cmux list-workspaces          → * workspace:1  hias@fedora:~  [selected]
$ cmux send 'echo linux-port-test-2\n'; cmux read-screen
  hias@fedora:~$ echo linux-port-test-2
  linux-port-test-2
$ cmux send 'printf "\\a"\n'; cmux list-notifications
  0:…|unread|Bell||Terminal bell in hias@fedora:~
$ cmux new-workspace --cwd /tmp; cmux send 'pwd\n'; cmux read-screen
  hias@fedora:/tmp$ pwd
  /tmp
```

Remaining for Phase 2: Ghostty fidelity behind the same
`SurfaceRegistry`/stack slot (Zig C-shim around the fork's GTK apprt or
upstream's embedder API), scrollbar polish, `send-key`, focus-follows-click
feedback into the model.

### Phase 3 (part 1) — desktop notifications + send-key ✅

- `DesktopNotifier.swift`: GNotification via `g_application_get_default()`
  (AdwaitaApp's GtkApplication pointer is module-internal). Delivered only
  when the target tab is not selected — approximates macOS
  suppress-when-focused. GNOME requires a matching `.desktop` file to display
  GNotifications → `linux/scripts/install-desktop-entry.sh` installs
  `com.manaflow.cmux.desktop` per user.
- v2 `surface.send_key` (CLI `send-key`): named keys → PTY bytes
  (enter/tab/esc/backspace/arrows/ctrl-<letter>/sigint/eof/sigtstp/sigquit —
  same names as macOS `sendNamedKey`). Verified: `send 'sleep 60\n'` +
  `send-key sigint` → `^C` on screen, sleep interrupted.

### Phase 4a — split panes ✅

- Model: `PaneNode` (leaf = `PaneLeaf` with paneId/surfaceId/cwd, split =
  orientation + two subtrees) with pure `splitting`/`removing` operations —
  the Linux counterpart of Bonsplit's tree (MVP: one surface per pane, no
  per-pane tab strips yet).
- Widget: each tab's GtkStack child is now a nested-`GtkPaned` skeleton with
  the live VTE containers as leaves. On layout change the skeleton is
  rebuilt; terminals are **reparented, never recreated** (shells survive).
  Split-off shells inherit the source shell's OSC-7 cwd.
- Focus: a `GtkEventControllerFocus` per terminal feeds clicks back into the
  model (`focusedSurfaceId`); the focused surface drives the tab title and is
  the default target for send/read/notify.
- Protocol: v2 `surface.split`, `surface.close`, `pane.list`, `pane.focus`
  (+ v1 `new_split`); `v2RefreshKnownRefs` equivalent so handle refs resolve
  before their first listing (matches macOS). Header-bar split buttons.
- Verified: 3-way split with all shells alive and individually addressable
  (`send --surface surface:N` / `read-screen --surface surface:N`),
  cross-workspace splits, `close-surface` collapsing the tree, 12-round
  focus/send stress — zero Gtk/VTE criticals.

**Reparenting lessons (cost a segfault):**
1. `GtkPaned` silently refuses a child that still has a parent
   (Gtk-CRITICAL) — the child then dies with the old skeleton and any
   pointer map (SurfaceRegistry) dangles → use-after-free in later
   `vte_terminal_*` calls. Always detach containers from their old parents
   (paned: `set_start/end_child(NULL)`; stack: `gtk_stack_remove`) before
   assembling the new tree, holding a `g_object_ref_sink` across the move.
2. A single-leaf tab's stack child IS the terminal container — after
   detaching, there is no separate skeleton left to remove.

### Phase 4a polish + Phase 4b — session persistence ✅

Split polish:
- Divider positions survive skeleton rebuilds (captured/restored keyed by
  tree path).
- Header close button now closes the **focused pane** (last pane closes the
  workspace) — shared logic with v2 `surface.close`.
- Keyboard shortcuts: Ctrl+Shift+T (new tab), Ctrl+Shift+D (split right),
  Ctrl+Shift+S (split down), Ctrl+Shift+W (close pane). Note:
  `.keyboardShortcut()` is Button-specific — apply it *before* AnyView
  modifiers like `.tooltip()`.
- Deferred: pane zoom/equalize, directional focus navigation, resize-pane,
  visible focus ring, per-pane tab strips (full Bonsplit parity).

Session persistence (`SessionStore.swift`):
- Versioned JSON at `$XDG_DATA_HOME/cmux/session-linux.json` (atomic,
  deduped writes): workspaces, pane trees, focused leaf, selection,
  tab counter. Leaf cwds are captured **live** via OSC 7 at save time.
- Saves on every structural change (scene body) + every 15 s (GLib timeout)
  to pick up shell cwd drift; restore happens in `CmuxApp.init` by writing
  `State.rawValue` (no premature view updates).
- Verified: 2 workspaces with a 3-pane split, `cd /tmp` in the focused
  pane → kill → relaunch → layout, selection, focus and the `/tmp` cwd all
  restored.

### Phase 3b — notifications page UI ✅

- Sidebar toggles between the workspace list and a notifications page
  (bell button in the sidebar header; window title shows unread count).
- Rows render `● title: subtitle — body` (dot = unread, newest first);
  clicking a row jumps to the workspace, focuses the exact surface when it
  still exists, marks read (select-marks-read semantics), and flips back to
  the workspace list. "Clear all" wipes entries + attention dots.
- Minor quirk to watch: a restored shell emitted one phantom bell right
  after session restore (single occurrence; likely prompt/startup output
  containing BEL).

### Phase 5 (part 1) — WebKitGTK browser panels ✅

- `CWebKit` system-library target (`webkitgtk-6.0`); `PaneLeaf` gained a
  `kind` (terminal | browser(initialURL)). Browser surfaces are plain
  `WebKitWebView` widgets in the same pane tree/registry — the registry
  stores containers as `OpaquePointer` so CVte- and CWebKit-bound files
  never mix typed GTK imports.
- Page titles flow through `notify::title` into the tab title; focus
  controller same as terminals. Session persistence stores the **live page
  URL** (schema v2 — v1 files are discarded once).
- Protocol: `browser.open_split` (splits right of the target surface),
  `browser.navigate`, `browser.url.get`, `browser.get.title`,
  `browser.back/forward/reload`. Note the CLI's verb names are irregular:
  `url` → `browser.url.get` but `back` → `browser.back` (template).
- Verified: `browser open https://example.org` → rendered page, tab title
  "Example Domain", `url`/`goto`/`back` round-trips, browser pane +
  URL restored across an app restart. Zero criticals.
- Remaining for later: the big `browser.*` automation surface (eval,
  snapshot, click/type/find — needs async JS eval plumbing), address-bar UI,
  downloads, cookies.

### Dogfooding fixes (reported by a Claude session running inside the port)

- `pane.surfaces` implemented (CLI `list-pane-surfaces` — was unknown_method).
- Closing a surface drops its notifications (whole workspace's on last
  pane) — the list no longer points at dead surface ids.
- Bell policy: 2 s post-spawn grace (fastfetch-style startup banners emit
  BEL — this was also the "phantom bell on restore") and 1 s burst
  coalescing (dot refresh, no duplicate entries). Mirrors macOS's
  notification-burst coalescing.
- Dev-instance support: `CMUX_APP_ID` + `CMUX_SESSION_PATH` env overrides
  (with the existing `CMUX_SOCKET_PATH`) let a second instance run beside
  the daily one — used to verify these fixes without killing the primary
  instance (which was hosting a live Claude session).
- `read-screen` truncating wide startup banners = VTE line wrapping at the
  pane's actual width; expected, not a bug.
- **Shared-CLI fix (upstreamable):** `browser <subcommand>` parsing consumed
  any first word as the optional positional surface handle, so
  `browser url` failed with "requires a subcommand". Now only
  UUID/ref/index-shaped args are treated as handles, and when no handle is
  given the CLI falls back to the workspace's **only** browser surface
  (clear errors for none/multiple). `cmux browser url` from a terminal pane
  next to one browser pane now just works.

### Closed-loop dogfooding: cycle 1 → fixes

First automated cycle (`scripts/dogfood.sh`, headless Claude QA agent inside
the app — user-approved) verified all of the day's fixes and found one real
bug + gaps; fixed same-day:

- **Stale tab title after closing/refocusing surfaces**: the title now
  refreshes from the newly-focused surface's live state (VTE window title /
  WebKit page title) on `surface.close`, `pane.focus`, and focus clicks.
- `surface.read_text` honors `lines` (last N; scrollback capture still todo).
- Minimal `system.identify` (platform/port + caller ids/refs) so agents can
  feature-detect and locate themselves.
- `workspace.create` honors `focus: false`; the dogfood wrapper uses it (raw
  v2 JSON via python) so spawning a tester never steals the human's view,
  and shows a banner instead of a blank cleared pane.
- Not-a-bug from the report: `--id-format` must precede the subcommand
  (global-flag parsing, same on macOS); headless `claude -p` is silent by
  design — hence the banner.

### Dogfood cycle 2 → fixes

Cycle 2 confirmed all cycle-1 fixes and exposed a root-cause chain: my
`system.identify` ignored the CLI's nested `params["caller"]` and returned
the *selected* workspace — the tester mis-identified itself all run, which
manufactured two phantom bugs (browser split "in the wrong workspace",
"inconsistent UUIDs"). Real fixes:

- `system.identify` resolves `params["caller"]` (falls back to selected)
  and echoes a `caller` block.
- **Background terminals work**: default 80×24 PTY size before mapping
  (spawned-in-background shells stalled on a ~0×0 pty), and
  `surface.read_text` reads the screenful **ending at the cursor**
  (`vte_terminal_get_text_range_format`) instead of the viewport — an
  unmapped terminal never scrolls its viewport, so reads returned a stale
  first screenful forever.
- Selection history (`SelectionHistory`): closing the selected workspace
  returns to the previously-selected one, not an arbitrary neighbor.
- CLI `new-workspace --background` → `focus:false` (agents don't steal the
  human's view); dogfood prompt now teaches flag ordering and env-identity
  so testers don't chase phantoms.
- Deferred (documented): `--id-format`/global flags must precede the
  subcommand (upstream CLI ergonomics), help doesn't mark Linux-unimplemented
  verbs, merging repeat bell entries per surface.

### Dogfood cycle 3 → fixes

Cycle 3 (with the taught tester: flag order, env identity, `--background`)
confirmed the cycle-2 fixes and left three real items, all fixed:

- **Workspace close now drops the workspace's notifications** (cleanup had
  only been wired into the surface-close path) — central `removeWorkspace`.
- **Selection-steal race fixed**: the sidebar GtkListBox emits
  `selected_rows_changed` echoes while its rows are diffed after
  socket-driven tab mutations; a `SocketDispatchGuard` marks socket dispatch
  windows and the selection binding ignores row echoes during them (they are
  never user clicks — both run serialized on the main loop).
- **`pane.create`/`surface.create` implemented** (CLI `new-pane`/
  `new-surface`) — with one surface per pane, both are "split with a typed
  surface"; enables browser panes in background workspaces. `browser.identify`
  returns a payload (CLI prints bare OK without `--json` by design).
- Explained, not bugs: `identify --workspace X` reports X as caller because
  the CLI *replaces* the caller env with the flag (macOS-identical);
  the "swallowed bell" was the 2s post-spawn grace on a young scratch
  workspace.

## 2026-07-16 — Phase 5b: browser automation verbs + async socket dispatch

The socket dispatcher went completion-based so verbs can reply from async
GLib callbacks: `ControlSocketServer.dispatcher` is now
`(String, @escaping (String) -> Void) -> Void`, the per-connection socket
thread parks on a poisoned-after-timeout `OneShotResponse`, and the GTK
main loop is never blocked (macOS pumps a nested RunLoop instead — we
verified pings answer in ~110ms while a 3s `browser.eval` promise runs).
v2 transport timeouts now return a JSON error envelope instead of a bare
`ERROR:` line.

On top of that, `BrowserAutomation.swift` ports the macOS automation
surface over `webkit_web_view_call_async_javascript_function` (the GTK
analog of `callAsyncJavaScript`: implicit async function, promises
awaited) + `jsc_value_to_json`: eval, snapshot (role/name tree with `@eN`
refs), wait (50ms GLib-timeout polling), click/dblclick/hover/focus,
fill/type/press/keydown/keyup, check/uncheck/select, scroll/
scroll_into_view, get.text/html/value/attr/count/box/styles,
is.visible/enabled/checked — with the macOS retry loop (3×80ms),
element-not-found diagnostics script, and `snapshot_after` merging.
`system.capabilities` finally reports the real method list. Feature
tracking moved to [PARITY.md](PARITY.md).

Dev-instance verification found (and the human independently reported)
that **fresh splits collapsed browser panes to ~1px**: GtkPaned derives
its initial position from the children's natural widths and WebKitWebView
requests ~0. Fixed in `TerminalStackWidget`: panes whose tree path has no
preserved divider position get a one-shot tick callback that sets the
divider to 50% at first allocation; dragged/rebuilt positions are
untouched. Side effect: session-restored layouts open balanced (divider
positions aren't persisted yet — schema v3 candidate).

Verified end-to-end on the isolated dev instance via the shared CLI
against a local fixture page: eval value types (number/string/object/
promise/undefined sentinel/JS exception→js_error), snapshot refs,
click-by-ref mutating the DOM, fill/check/select reflected in page state,
wait resolving in ~1.5s for a delayed element, wait timeout, not-found
diagnostics, and main-loop responsiveness under a slow eval. A focused
dogfood cycle ran against the dev instance socket (CMUX_SOCKET_PATH is
honored by dogfood.sh).

### Dogfood cycle 4 (browser automation) → fixes

A focused cycle against the dev instance (`CMUX_SOCKET_PATH` is honored by
dogfood.sh) validated the whole automation surface and returned six real
findings. Raw-wire probes root-caused two of them to the shared CLI, not
the app — the wire had `"value":0` and the correct workspace all along:

- **CLI `displayBrowserValue` corrupted `eval` results 0/1 into
  false/true**: the bool-first `as? Bool` cast succeeds for the NSNumbers
  0/1 on Linux corelibs Foundation. Numbers now render via a JSON
  fragment round-trip, which keeps booleans and numbers apart on both
  platforms.
- **CLI `browser identify`** sent `system.identify` without caller
  context (top-level refs described the *selected* workspace — the same
  class of bug as cycle 2's identify saga) and printed a bare `OK` in
  plain mode. It now passes `$CMUX_WORKSPACE_ID`/`$CMUX_SURFACE_ID` as
  caller and renders surface/url/title lines.
- **`select` with a non-matching value silently cleared the selection and
  reported OK** — now validated against `el.options` first;
  `invalid_params: No <option> matches the given value`, selection
  untouched. (macOS inherits this bug; deviation noted in PARITY.md.)
- **`dblclick` never fired `click` events** so onclick handlers didn't
  run — now click, click, dblclick per spec. (Deviation; macOS only
  dispatches dblclick.)
- **`press` with a printable key was a silent no-op on inputs** —
  synthetic KeyboardEvents are untrusted so the default text-insertion
  action never runs; single printable chars now insert at the selection
  (setRangeText) + input event. (Deviation; macOS dispatches events only.)
- **Snapshot accessible names ignored `<label for=…>`** — checkboxes were
  all named "on". `__nameFor` now checks label[for] and wrapping labels
  after aria-*. (Deviation; macOS misses labels too.)

Known limitation (documented, not fixed): browser panes in never-selected
background workspaces run at a 0×0 viewport — GtkStack doesn't allocate
unmapped children. Event-driven verbs (click/fill/eval) work fine;
layout-dependent reads (snapshot visibility, get.box) see degenerate
geometry until the workspace is first shown.

## 2026-07-16 — Phase 5c: screenshot, find locators, frames, dialogs, cookies

Closes the main browser-automation parity gaps flagged in PARITY.md after
5b. All five verb groups reuse the phase-5b async completion pattern
(respond fires from GLib callbacks, main loop never blocks):

- **browser.screenshot** — `webkit_web_view_get_snapshot` (visible region)
  → `GdkTexture` → `gdk_texture_save_to_png_bytes` → `g_base64_encode`,
  carried through a file-scope `SnapshotCallbackBox` (the C-callback
  no-capture rule again). The shared CLI's `--out` path writes a valid PNG.
- **browser.find.*** — all ten locators (role/text/label/placeholder/alt/
  title/testid/first/last/nth), finder scripts copied verbatim from the
  macOS `v2BrowserFind*` handlers; found elements get `@eN` refs via the
  same cssPath machinery as snapshot. find.first keeps the caller's
  selector, last/nth append `:nth-of-type` (macOS quirks preserved).
- **browser.frame.select / main** — `BrowserJS.run` grew the macOS frame
  prelude: a per-surface selector (`BrowserFrameSelectors`) resolves the
  same-origin iframe and shadows `document` inside the eval envelope, so
  *every* automation verb (eval/click/find/snapshot/…) is frame-aware.
  Cross-origin iframes → `not_supported`, like macOS.
- **browser.dialog.accept / dismiss** — the macOS JS-hook design:
  window.alert/confirm/prompt are overridden into `__cmuxDialogQueue`
  (FIFO) + `__cmuxDialogDefaults`, armed lazily by the first dialog verb
  (which returns `not_found` on an empty queue — that call is the arming
  step). Deviation noted in PARITY: pre-arm native dialogs are WebKitGTK's
  own, not deferred like macOS's WKUIDelegate queue.
- **browser.cookies.get / set / clear** — WebKitNetworkSession cookie
  manager. get_all_cookies transfers ownership of the GList *and* the
  SoupCookies (free both); add/delete are async per cookie, so a
  file-scope `CookieChainBox` chains them sequentially and frees the
  cookies when the chain ends. Wire shape matches the macOS HTTPCookie
  dict (session_only == no expiry; expires as Unix seconds).

Verified end-to-end against the dev instance on a local HTTP test page
(cookies need an http origin — data: URLs won't exercise them): all ten
locators return working selectors/refs, clicking a returned `@ref`
mutates the page, frame-scoped eval/click/find round-trip through
`frame #inner` → `frame main`, dialog FIFO + defaults behave exactly like
macOS (accept consumes the *oldest* entry; a prompt default only applies
once a prompt entry is consumed), cookie set/get/clear round-trips
including `document.cookie` visibility and expires, and the screenshot is
a pixel-faithful capture of the mutated page.

**Dogfood cycle 5** (focused on these verbs) passed everything except two
real bugs, both fixed and re-verified:

- **browser.screenshot on background-workspace surfaces** failed with a
  raw localized WebKit GError — unmapped GtkStack children can't be
  snapshotted. Now guarded with `gtk_widget_get_mapped` and a stable
  `invalid_state` message ("select its workspace once to enable
  screenshots"). Testing gotcha found while reproducing: `new-workspace
  --background` prints plain `OK workspace:N` even under `--json`, so
  scripts that grep JSON out of it get an empty ref and silently target
  the *selected* workspace — the first repro attempt tested nothing.
- **CLI `find role <role> <name>`** silently dropped a positional name
  and matched the first element of that role (shared-CLI bug, macOS
  inherits the fix): positional name is now honored Playwright-style
  (`--name` still takes precedence); the `browser find` help lines now
  spell out all locator forms.

A code-review pass over the diff (8 finder angles) surfaced four more
fixes, applied in the same commit:

- **frame.select validation now runs top-relative** (deviation from
  macOS, which validates inside the currently selected frame): the
  run-time prelude resolves stored selectors against the top document,
  so validating in the old frame rejected valid sibling-iframe switches
  (`frame '#a'` → `frame '#b'` failed with "Frame not found").
- **find.last/nth return the element's own CSS path** instead of the
  macOS `<query>:nth-of-type(n)` composite — :nth-of-type counts
  per-parent/per-tag, so for matches spread across parents the macOS
  selector points at a *different* element than the one matched (or
  none). Verified with a three-parent fixture.
- **Closed surfaces now clear their automation registries**
  (`BrowserElementRefs` + `BrowserFrameSelectors`) in
  `SurfaceRegistry.unregister` — previously refs accumulated for the
  process lifetime.
- Dialog verbs collapsed to a single JS round-trip; cookie helpers
  deduplicated (single `soup_cookie_get_expires` bind, `intParam` for
  expires parsing).

Rejected review candidates worth remembering: the always-on
`const document = __cmuxDoc` shadowing, the silent top-document fallback
when a selected frame disappears/turns cross-origin, substring domain
matching in cookies.get/clear, and the `all`-key quirk in cookies.clear
are all **verbatim macOS envelope/handler semantics** — kept for parity,
not bugs to fix unilaterally.

## 2026-07-16 — Parity sweep: storage, console/errors, download.wait, workspace verbs, notification aliases

Small-verb sweep that finishes the agent-facing automation surface, all on
the established patterns (async browser verbs, sync workspace verbs):

- **browser.storage.get/set/clear** — local/session via the frame-aware
  runner; get without a key returns the whole map (macOS scripts).
- **browser.console.list/clear + browser.errors.list** — the macOS
  telemetry hook script (console.* wrap + error/unhandledrejection ring
  buffers) ported like the dialog hooks: idempotent install prepended to
  the read script, one JS round-trip, armed lazily by the first call.
- **browser.download.wait** — path branch polls the filesystem off the
  main loop (g_timeout, 50ms). The no-path event branch times out by
  design: macOS's `v2BrowserDownloadEventsBySurface` has no writer
  anywhere, so its event branch *also* always times out. Real WebKitGTK
  downloads need a decide-destination handler — future work, noted in
  PARITY.
- **workspace.rename/next/previous/last** — rename pins a `customTitle`
  on the tab (new model field, persisted in the session snapshot as an
  optional so v2 files keep decoding): OSC title updates stop overwriting
  it, verified across a dev-instance restart. next/previous wrap;
  last reuses `SelectionHistory` (all selection paths already funnel
  through `select()`, including sidebar clicks). Focus-intent verbs per
  the socket focus policy.
- **notification.create_for_surface/create_for_target** — v2 aliases with
  macOS param/result shapes; for_surface defaults to the selected
  workspace, for_target requires workspace_id; both validate the surface
  belongs to the workspace.

Everything verified against the dev instance (storage isolation between
local/session, console capture-after-arming, error events, download file
appearing mid-wait, wrap-around stepping, last-toggling, rename pin
surviving restart + fresh OSC titles, both notification aliases over the
raw wire). INSIDE-CMUX.md's milestone line updated — the automation
surface is done; next up is the Ghostty Zig C-shim, then Flatpak.

## 2026-07-16 — Ghostty embedding shim: scouting + increment 1 (live surface)

Started the Ghostty-fidelity milestone. Full design in
[GHOSTTY-SHIM.md](GHOSTTY-SHIM.md) (written from three deep source sweeps
over the fork at `80d3fa0`); the shim itself lives on ghostty branch
**`linux-gtk-embed`** (local commit `eb3fac7`, unpushed — see below).

Increment 1 works end-to-end: `zig build lib-gtk -Dapp-runtime=gtk
-Dversion-string=1.3.0-dev` produces `libghostty-gtk.so` +
`ghostty_gtk_embed.h`, and the C harness
(`linux/tests/ghostty-embed-smoke.c`) hosts a **live Ghostty terminal
surface inside a plain foreign GtkApplication**: shell spawns, GL
renders, and the OSC title flows core → performAction → GObject `title`
property → host `notify::title` handler (`smoke: title changed:
hias@fedora:~`). No crash over the test window's lifetime.

What the fork changes are (all embed-gated, standalone Ghostty
unchanged): `.lib` artifact + `-Dapp-runtime=gtk` now selects the GTK
apprt; lib builds get the GTK/glad/gresource deps; `Application.default()`
resolves through an embed global (the process-default GApplication is the
host's); `wakeup()` pumps `core_app.tick` via coalesced idle sources
(`run()` never executes in embed mode); `setGtkEnv` skipped (host already
initialized GTK — its assertion trips otherwise, found by the first smoke
run).

Human-verified: typing, command execution, and rendering all work in the
smoke harness (`echo` round-trip on screen). Also observed: the embedded
shell inherits the host process's cwd — per-surface working-directory
plumbing is required for cmux integration.

Known issues for increment 2: a non-fatal GLib CRITICAL
(`g_application_get_dbus_connection` on the unregistered Application —
find and gate the call site); `startup()` never runs so its CSS-provider
attach is missing (overlay styling may look off); per-surface
working-directory/command plumbing (likely via a cloned per-surface
`config` GObject property).

**Blocked on repo topology**: hiasihaho has no push access to
manaflow-ai/ghostty, so `linux-gtk-embed` is local-only and the parent
submodule pointer stays at `80d3fa0` for now. (That base commit is itself
unreachable from any remote branch — a pre-existing orphan risk from the
macOS side; pushing our branch anywhere rescues it.) Options: a
hiasihaho/ghostty fork + .gitmodules URL switch on the linux-port branch,
or manaflow grants access / pulls the branch.

## 2026-07-17 — Ghostty shim increment 2: surfaces live inside cmux-adw

Ghostty terminals now run inside cmux-adw behind a double opt-in:
build with `CMUX_GHOSTTY=1 swift build` (links the shim; the
`CGhosttyEmbed` module only exists then, so `#if canImport` keeps
default builds VTE-only) and launch with `CMUX_TERM=ghostty`.

- Shim v2 (`ghostty` branch `linux-gtk-embed`, `1131dbb`): per-surface
  working directory + env vars via a cloned per-surface config —
  smoke-verified (`title changed: hias@fedora:/tmp`), and the human
  verified typing/rendering in the increment-1 harness.
- cmux side: `GhosttySurfaceFactory` mirrors the VTE factory (same
  CMUX_* identity env, cwd, scrolled-window container, registry entry);
  titles arrive via `notify::title`, bell via `notify::bell-ringing`
  rising edge, focus via an EventControllerFocus. `SurfaceRegistry` grew
  a third surface kind; title/cwd queries dispatch to GObject
  properties (`title`, `pwd`) for ghostty surfaces.
- Verified on the dev instance: OSC titles flow into the tab model
  (visible and background→selected workspaces, incl. cwd `/tmp`
  round-trip), session restore, splits (two ghostty panes), no crashes.

Known limitations (increment 3 backlog):
- `surface.send_text/send_key/read_text` are VTE-typed — ghostty panes
  need shim exports (`core_surface.textCallback`/`dumpTextLocked`; the
  embedded apprt shows the pattern). Until then the closed loop
  (agents driving panes) only works in VTE mode.
- Shells in never-shown background workspaces don't spawn until the
  workspace is first selected (unmapped GLArea → no core surface); VTE
  pre-sizes 80×24 and spawns immediately. Needs a realize-offscreen
  strategy or eager PTY sizing.
- `no resources dir set, shell integration disabled` — ghostty's shell
  integration scripts aren't found; consider exporting
  GHOSTTY_RESOURCES_DIR from the zig-out share dir.
- One unexplained one-off: in the first dev run, a background-created
  workspace's title never propagated (shell spawned fine); did not
  reproduce after rebuild. Watch during dogfood.
- The GLib CRITICAL (`g_application_get_dbus_connection` on the
  unregistered app) appears at surface spawn (systemd scope
  transition, gtk_post_fork) — harmless but should be gated.

## 2026-07-17 — SurfaceRegistry strong refs (daily-instance SIGSEGV)

The user's daily instance segfaulted at 00:06 inside
`vte_terminal_get_current_directory_uri` ← `g_type_check_instance_is_a`
(coredump pid 1207432): the 15-second session-autosave timer queried the
OSC 7 cwd through `SurfaceRegistry`, which held RAW widget pointers — a
destroyed VteTerminal left a dangling pointer and the type check faulted.
Forensics gotchas from the triage: the frame symbols in `coredumpctl
info` were garbage because the on-disk binary had been rebuilt since the
process started (only shared-lib frames were trustworthy), and grepping
the core for env vars matches *terminal scrollback* text too — anchor
exact `KEY=value` strings to tell the env block from displayed text.

Fix: the registry now takes a GObject strong ref on every registered
widget/container (terminal, browser, ghostty) and releases it in
`unregister`. A disposed-but-referenced widget degrades getters to nil
instead of crashing; refs on floating widgets don't sink them, so
container ownership is unchanged. Verified with workspace churn spanning
multiple autosave ticks in both VTE and ghostty modes.

## 2026-07-17 — Ghostty shim increment 3 + dogfood cycle 6 (first in ghostty mode)

Agents can drive ghostty panes: `surface.send_text/send_key/read_text`
dispatch by surface kind. The shim exports raw PTY writes (via the
now-pub `Surface.queueIo`, readonly guard intact — NOT paste semantics)
and screen-text reads (`dumpTextLocked` over an untracked selection:
active screenful, or the whole buffer for `--scrollback` — richer than
the VTE path). send_key reuses the VTE escape-sequence table through the
shared `sendBytes` path. Polish shipped alongside: `start.sh` dev2 slot
(the dev slot hosts the live self-hosted session now) and
GHOSTTY_RESOURCES_DIR export, resources installed by `zig build lib-gtk`
→ shell integration auto-injects; post_fork checks `getIsRegistered`
before asking for a dbus connection (the per-spawn GLib CRITICAL is
gone). The CSS worry from the design doc was moot — the provider
attaches in `Application.new`, not `startup()`.

**Dogfood cycle 6** (first on embedded Ghostty, against dev2): all seven
focus areas pass — verb round-trips, scrollback/lines variants,
background-workspace error + select-once recovery, churn stability (no
crash), OSC title tracking, bell → notification with correct refs, shell
integration env. Findings, all fixed same-day:

- `send` to an exited-shell pane silently returned OK → now errors
  `unavailable: Surface shell has exited` (Swift reads the Surface's
  `child-exited` GObject property; no shim change needed).
- The `unavailable` hint said "select its workspace once", which misled
  for splits added to a non-selected workspace (they need a RE-select) →
  reworded to "select its workspace to start it". True eager spawn stays
  on the increment-4 list.
- Unknown v1 verbs returned bare `ERROR: Unknown command` while v2 had
  the friendly not-implemented message → aligned.
- `workspace.list` rows now carry `needs_attention` (Linux extension) so
  agents can poll attention without a second call.

Increment 4 backlog: eager background spawn (unmapped GLArea — includes
the split-in-nonselected-workspace case), child-exited → auto-close pane
(the `close_surface` action hook; `child-exited` property notify is the
easy Swift-side trigger), the unreproduced title flake, then the default
flip to ghostty.

## 2026-07-17 — Ghostty increment 4 (part 1): window autoresize + auto-close

Two user-facing fixes, verified on dev2:

- **Panes now track the host window size.** The factory hosted surfaces
  in a plain `GtkScrolledWindow` (automatic policies) — a GtkScrollable
  child keeps its natural size there, so ghostty panes never resized
  with the window (split reallocation worked; window growth/shrink
  didn't). Fix: new shim export `ghostty_embed_surface_container_new`
  wraps the surface in Ghostty's own `SurfaceScrolledWindow`
  (hscrollbar never, vscrollbar bound to the user's `scrollbar` config).
- **Clean shell exits close the pane** via the Surface's `close-request`
  signal (designed exactly for embedding containers): same code path as
  the close-pane shortcut, last pane closes its workspace. Abnormal
  exits keep ghostty's overlay and don't auto-close. VTE panes keep
  their lingering behavior (no clean/abnormal distinction available
  without C varargs marshalling).

**Eager background spawn — assessed, deliberately deferred.** The two
viable designs are (a) fork-side: decouple `initSurface`/CoreSurface
creation from GLArea realization so the PTY spawns at 80×24 pre-map like
VTE — renderer-init surgery (OpenGL prepareContext runs off the realized
context); or (b) host-side: replace the workspace GtkStack with an
always-mapped container (GtkOverlay + opacity/can-target) so GLAreas
realize immediately — GPU/occlusion cost for every hidden workspace.
Both are half-day+ with real risk; the agent-facing gap is already
covered (clear `unavailable` error, select-once recovery, dogfood.sh
auto-select). Revisit before the default flip.

## 2026-07-17 — OPEN BUG: ghostty pane freezes after window resize

Reproduced with the user driving resizes while a monitor watched (dev2,
ghostty mode): after interactively resizing the window, the resized
pane's GLArea stops presenting frames — it keeps compositing its last
texture, so the pane LOOKS dead (typing shows nothing) and further
resizes don't repaint it. Fresh panes work until their first resize.

Forensics (all on the live wedged instance):
- Core is fully healthy: socket `send` reaches the shell (a keystroke
  typed at the GTK layer even reached the PTY — the pane is
  display-frozen, not input-dead), `read_text` returns instantly (no
  renderer-mutex deadlock), io thread processed 263 resize messages, the
  grid/PTY size is CORRECT for the final window size, CPU idle, all
  threads sleeping normally, no GL errors, no unrealize, no warnings.
- The embed tick is NOT the cause: `App.Mailbox.push` calls
  `rt_app.wakeup()` (App.zig:581) so redraw pushes do wake us; gdb on
  the wedged process shows `embed_tick_pending=false` (nothing starved),
  and post-wedge socket probes were fully processed (title changes in
  the log) — ticks run.
- Occlusion/visibility is not the mechanism (no `.visible` renderer
  messages at all in the run); focus events flow normally.
- Renderer `redraw_surface` pushes are unlogged (App.zig:243 filters
  them) — next session: instrument `glareaRender`/`Surface.redraw`/
  `redrawSurface` in the fork, reproduce, and trace where the chain
  renderer→app-tick→queueRender→GLArea::render breaks after a resize.

Further findings: the freeze survives a full unmap/remap cycle
(workspace switch away and back does NOT recover the pane) — remap
forces GLArea::render → drawFrame(true) synchronously, so a stale
result there means the RENDERER THREAD's prepared frame state stopped
updating, not just a missed queueRender. The renderer thread still
drains its mailbox post-wedge (resize/focus/reset_cursor_blink logged)
and there is no pause/resume mechanism in renderer/Thread.zig.

**RESOLVED DIRECTION: standalone ghostty from the same fork build
(zig-out/bin/ghostty) freezes identically after window resize — the
embedding shim is NOT the cause.** The bug lives in ghostty-core /
GTK-renderer / driver territory on this stack (fork base 80d3fa0,
GTK 4.20, GNOME 49 Wayland, AMD Mesa 25.3.6). Next-session leads, in
order: (1) GSK_RENDERER=gl / cairo comparison (first run handed to the
user tonight — capture the result); (2) search upstream ghostty issues
for post-resize freeze on AMD/GTK 4.20; (3) build upstream ghostty tip
and test — if fixed, rebase the fork; (4) if all reproduce, it's a
Mesa/GTK interaction — try GDK_DEBUG=gl-disable-* toggles and a distro
ghostty package for comparison.

Also shipped while investigating: `ghostty_embed_surface_grab_focus`
export + cmux uses it in the sync focus path (the Surface bin is
focusable:false; ghostty's own grabFocus targets the inner GLArea).
Resize itself was CONFIRMED WORKING at the core level (the earlier
"doesn't scale" impression was stale probe reads + old content laid out
for the previous width). **The default flip to ghostty is blocked on
this freeze.**

## 2026-07-17 — Resize freeze ROOT-CAUSED AND FIXED (fork patch, Darwin-gated)

The post-resize freeze was **a manaflow fork patch, not upstream and not
our embedding**: an anti-flash change in the SHARED `renderer/generic.zig`
re-presents the last completed frame on synchronous draws during size
changes ("let the normal render loop catch up on the next tick"). On
macOS async display-link draws eventually deliver the new frame; on GTK
every draw is synchronous (`drawFrame(true)` from the GLArea render
callback), so the early return latches after the first resize and the
surface replays its stale, old-size frame forever — terminal looks
frozen while input still reaches the PTY.

How it was found (the bisect that never needed to run):
- Build mode acquitted: fork ReleaseFast froze like Debug.
- Upstream acquitted: upstream@fork-date (worktree build) was healthy on
  the same machine — so the delta had to be fork patches.
- The fork is a GRAFT (squashed import, history unrelated to upstream) —
  `git merge-base` fails; compare CONTENT instead:
  `git diff <upstream-commit> <fork-base> -- src/` was small and pointed
  straight at `renderer/generic.zig` (+ the fork base commit's own title,
  "keep top-left gravity for stale-frame replay").
- An X11 screenshot-diff freeze detector was built
  (`linux/tests/ghostty-resize-bisect.sh`) but is UNRELIABLE on this
  stack: GTK ignores synthetic XSendEvent keys (use XTEST after
  windowactivate) and `import` cannot capture GL-presented pixels of
  XWayland windows (diff=0 even on healthy builds). xdotool windowsize
  works fine. Kept for reference/CI-on-X11 ideas.

Fix (ghostty `ae8ba5f0a`): both replay guards are now
`comptime isDarwin()`-gated — macOS compiles the identical code as
before; non-Darwin gets the pre-patch draw path. Verified: standalone
fork build survives aggressive resizing (human), and the embedded
cmux-adw dev2 instance resizes/splits/types cleanly with the rebuilt
shim (human). **The ghostty default flip is unblocked**; eager
background spawn remains the one open item before flipping.

## 2026-07-20 — Scroll snappiness fixed; ReleaseSafe cleared; mid-init leak found

Scroll felt sluggish embedded. Two causes, both fixed: the embed tick ran
at idle priority (starved behind input/redraw during scroll storms → now
G_PRIORITY_DEFAULT, ghostty `e9f17029e`) and the shim was a Debug build
(unoptimized renderer → ReleaseSafe is now the documented standard). Human
confirmed "supersmooth". Also: the desktop launcher is now the canonical
daily starter — the binary self-locates GHOSTTY_RESOURCES_DIR by walking
up from /proc/self/exe (cmux `571f85930`), and dogfood cycles now STREAM
the QA agent's live tool calls into the pane (`19dca2da4`,
dogfood-stream.py) instead of a silent banner.

**Investigation: dogfood cycle 7's "P1/P2 ReleaseSafe regression" was a
MISDIAGNOSIS — corrected.** The claim was that ReleaseSafe broke
socket-driven surface spawning and --cwd. Findings:
- The ReleaseSafe shim works perfectly in isolation (smoke harness with
  cwd=/tmp sets the title to /tmp, spawns the shell).
- A FRESH ReleaseSafe cmux instance passes P1 and P2 cleanly. My earlier
  "Debug fixes it" A/B was confounded: the fix was the RESTART, not the
  build mode (the dogfood ran on a dev2 churned through 122 cycles).
- **ReleaseSafe is safe for the daily** — normal use and normal
  dogfooding (QA cycles do real work per surface, so surfaces realize).
- Real bug, narrow: a **close-during-init race**. Clean slow measurement
  (each surface realized + shell-confirmed before close): fresh baseline
  35 threads → 61 after the first surface (one-time Mesa GL driver
  thread pool, NOT a leak) → stable at 61 across cycles 2-5 (realized
  surfaces close with ZERO per-cycle leak). But FAST churn (create+close
  within ~1-2s, before GLArea realize) leaks ~1.5 threads/close and does
  not settle (44→74 stable) — GL context / renderer+io threads spawned
  during async init aren't fully reclaimed when the widget is torn down
  mid-init. Ghostty side: core surface deinit (thread join) runs in
  finalize; GL release runs in glareaUnrealize → displayUnrealized, which
  has a "OpenGL resources likely leaked" bail-out if makeCurrent fails.
  The validation soak's artificial 122-cycles-in-115s hit this and
  eventually exhausted resources → the "P1/P2" spawn failures.

Status: the leak affects only sub-realize churn, which real workflows
don't do. Filed as a scoped future task (guard close against in-flight
init, or make dogfood soaks pace above realize). NOT blocking; the daily
is snappy and correct.

## 2026-07-20 — Terminal find overlay (nearly free from ghostty)

Find-in-terminal, a feature the VTE path never had. Ghostty's Surface
already ships the entire search overlay (entry box, next/prev, match
highlighting, Escape-to-close) — `Surface.setSearchActive(active, needle)`
is public and does all of it. Total cost to expose it: a ~10-line shim
export (`ghostty_embed_surface_set_search`, ghostty `aba33f97a`) plus a
header-bar magnifier button bound to Ctrl+Shift+F
(`findInFocusedPane` → `SurfaceRegistry.ghosttySetSearch`). Human-verified
on dev2: Ctrl+Shift+F opens the bar, typing highlights matches, Enter
cycles, Esc closes. Ghostty-only (VTE panes no-op).

## 2026-07-21 — Strict-CSP sites: automation un-broken via isolated-world fallback

Found while dogfooding browser verbs from inside the port: on GitHub every
DOM-level verb (snapshot, get.text, find, click, eval) failed with
`js_error: EvalError: Refused to evaluate a string as JavaScript…` — only
the WebKit-native reads (title, URL) worked. Root cause: WKWebView exempts
user-agent scripts from page CSP, but WebKitGTK main-world evaluation is
subject to it, and our eval envelope string-evals the verb script
(`eval(...)` in `BrowserJS.run`), which strict `script-src` policies
(GitHub: `script-src github.githubassets.com`, no `unsafe-eval`) refuse.
So the whole automation surface silently degraded on strict-CSP sites —
GitHub, most banks, many SPAs.

Fix (`BrowserAutomation.swift`): `BrowserJS.run` still evaluates in the
main world first (exact previous behavior; `browser eval` keeps seeing
page globals, macOS parity), and on a CSP eval-refusal (`"Refused to
evaluate a string as JavaScript"`) retries once in the named isolated
script world `cmuxAutomation` via the `world_name` parameter of
`webkit_web_view_call_async_javascript_function`. Isolated worlds share
the DOM but bypass main-world CSP, so DOM verbs behave identically there.
Verified on the dev instance against github.com: snapshot returns the full
role/name tree, `get text h1` reads, `eval` counts 721 anchors, and
`click` on the Releases link performs a real navigation (isolated-world
event dispatch reaches page handlers). Regression-checked main-world eval
on ghostty.org. Residual deviation: on strict-CSP pages `browser eval`
runs in the isolated world, so page JS globals are invisible there
(macOS sees them everywhere) — noted in PARITY.md.

## 2026-07-21 — Direction decided: WebKit-native automation, no CDP

Follow-up questions from the CSP session ("do we want CDP? what about the
console? why did dev say vte?") settled the architecture question. Full
reasoning + increment list: `../../roadmap/06-webkit-native-automation.md`.
Summary of record:

- Our JS-injection verbs are the content-script/WebDriver-classic subset —
  the same mechanism Playwright uses for element interaction. Kept as the
  workhorse.
- What page-JS can never reach (trusted input, network interception,
  debugger, cross-origin frames, CSP-proof console capture) we take from
  the **native WebKitGTK API**, not from a CDP engine: WebKit doesn't
  speak CDP, and Chromium/CEF embedding is rejected (dependency swap,
  loses GTK integration). Fedora ships `/usr/bin/WebKitWebDriver`
  (webkitgtk6.0 2.52.4); WebKitAutomationSession is in our headers.
- Console verbs verified working live (wrap-based, main world) on normal
  sites; strict-CSP blind spot documented — the lazy-armed wrap lands in
  the isolated world there and captures nothing the page logs. Fix is
  roadmap/06 increment 1 (document-start user script + script message
  handler; user scripts are CSP-exempt user-agent scripts).
- Sighting explained: `start.sh status` reported the ghostty daily as
  `terminals=vte` — an artifact of `ldd` on a "(deleted)" `/proc/pid/exe`
  after a rebuild, plus my plain `swift build` really had produced a
  VTE-only binary (both fixed/documented above and in the gotchas).

## 2026-07-21 — Console capture v2 (roadmap/06 increment 1) ✅

Killed the strict-CSP console blind spot documented the same day. The old
hooks wrapped `window.console` via the eval envelope, armed lazily on
first use — on a strict-CSP site that arming landed in the isolated world,
wrapped the wrong world's console, and captured nothing the page logged.

Replaced with the native WebKit path: a **document-start user script**
(`webkit_user_script_new` + `webkit_user_content_manager_add_script`)
wraps console.*/error/unhandledrejection in the MAIN world and posts each
entry through a **script message handler**
(`register_script_message_handler`, signal connected first per the
WebKitGTK race warning) into a per-surface app-side ring buffer
(`BrowserConsoleLog`, 512 entries, cleared in `SurfaceRegistry.unregister`).
User scripts are user-agent scripts — exempt from page CSP and eval-free.
`console.list/clear` and `errors.list` keep their exact wire shape but now
read the app-side buffer (no JS round-trip).

Verified on a purpose-built strict-CSP page (`script-src 'self'`, served
with the header, logging at load): main-world eval was refused (`eval 1+1`
answered 2 via the isolated-world fallback, proving CSP really was
strict), yet console list returned the page's own log/warn/error **with no
arming call ever made**, and errors.list caught a thrown error with its
source file. Regression-checked on a non-CSP page (capture + main-world
eval seeing page globals), plus clear and per-surface isolation.

Deliberate semantic: entries logged by our own isolated-world automation
are NOT captured — we record what the page logs, not what we log.

## 2026-07-21 — W3C WebDriver opt-in (roadmap/06 increment 2) ✅

Trusted input, the one thing our JS-injection verbs fundamentally cannot
do. WebKitGTK speaks W3C WebDriver (not CDP); an app opts in by allowing
automation on its web context, then answers two signals.

Implementation (`BrowserWebDriver.swift`, gated on `CMUX_WEBDRIVER=1`):
`webkit_web_context_set_automation_allowed` on the default context,
`automation-started` → set application info + connect the session's
`create-web-view`, which constructs the driver's view with the
construct-only `is-controlled-by-automation` property (6.0 ships only
`webkit_web_view_new(void)`, so `g_object_new_with_properties`) on the
automation network session (ephemeral profile — the driver does NOT get
the human's cookies) and presents it in its own window.

**API archaeology:** WebKitGTK 6.0 exports `set_automation_allowed` /
`is_automation_allowed` / `get_network_session_for_automation` and
documents `WebKitWebContext::automation-started` in
`/usr/share/gir-1.0/WebKit-6.0.gir`, but Fedora's installed C headers
OMIT the two functions. Prototypes are therefore declared in
`Sources/CWebKit/shim.h` against the real exported symbols.

Verified end-to-end with the real `/usr/bin/WebKitWebDriver`:
- Session creation returns `"browserName":"cmux","browserVersion":"1"` —
  our application info surfacing through WebDriver capabilities, proving
  the whole handshake fired.
- Navigation, element lookup, click and send-keys all work.
- **The payoff, measured on one page:** WebDriver click/keys →
  `click isTrusted=true | keydown isTrusted=true`; the same page driven
  by our JS verbs → `click isTrusted=false`.

Gotchas found: capabilities must OMIT `browserName` (we report "cmux", so
asking for "webkitgtk"/"MiniBrowser" fails capability matching); the
driver launches the browser binary itself, so point
`webkitgtk:browserOptions.binary` at a wrapper that sets an isolated
CMUX_APP_ID/SOCKET_PATH — otherwise it collides with the daily; and one
session at a time unless `--replace-on-new-session`.

Scope note: this drives a driver-owned window in a driver-launched
instance, not the human's existing panes (that is the WebDriver model).
Adopting a cmux split as the automation view is the follow-up.

## 2026-07-21 — WebDriver split adoption: driver and cmux share one pane ✅

The automation view is now a real cmux pane instead of an orphan window.
`create-web-view` builds the driver's view, then hands it to
`BrowserAdoption.adoptIntoSplit` (wired in CmuxApp, which owns the model
bindings): a `.browser` leaf is spliced into the selected workspace and
the pre-made view is registered in `BrowserAdoption.pending`;
`BrowserSurfaceFactory.create` adopts that view instead of constructing
its own. Standalone-window fallback remains when there is no UI yet.

**Bug found and fixed while verifying — ordering matters.** The first
implementation registered the pending view *after* calling `split()`.
Mutating the tab layout can trigger a re-render (and therefore the
surface factory) before the call returns, so the factory built its own
blank view: WebDriver drove an invisible orphan while the visible pane
stayed empty (measured: driver url = the test page, cmux url on the pane
= empty, `#out` not found). `adoptBrowserSplit(register:)` now invokes
the registration callback BEFORE the model mutation. Same class of race
as any "publish before you mutate" ordering bug.

Verified in attach mode against a running instance:
- Session creation grows the workspace 1 pane → 2 panes.
- **Same surface from both sides**: WebDriver `GET /url` and cmux
  `browser url --surface surface:2` both report the test page.
- **Combined power on one pane**: WebDriver trusted click → cmux
  `get text #out` reads `click isTrusted=true`; cmux `snapshot` returns
  the role/name tree with element refs; console capture v2 records
  entries — all against the driver-controlled view.

## 2026-07-21 — WebDriver test harness: 9/9 incl. a live GitHub click

`linux/tests/webdriver-smoke.sh` (+ `linux/tests/README.md`) is now the
regression test for the whole WebDriver stack, runnable beside the daily
instance (own app id/socket/session). Nine assertions: automation opt-in ·
attach session without launching a browser · split adoption grows the
workspace · driver and cmux report the same URL for the adopted pane ·
WebDriver click yields `isTrusted=true` · console capture v2 on the
driver-controlled pane · cmux snapshot on github.com (isolated-world CSP
fallback) · a WebDriver click really navigates GitHub
(`/cmux` → `/cmux/issues`) · cmux observes that navigation on the same
pane. Result: **9 passed, 0 failed.**

Getting there cost four rounds, each a lesson now encoded in the harness
and its README:

- **Hidden elements.** `a[href$="/issues"]` matches several nodes on
  GitHub; the first three are `displayed=False` and WebDriver correctly
  refuses with `element not interactable`. That strictness is a genuine
  behavioral difference from our JS verbs, which would dispatch on a
  hidden node regardless — real-user semantics vs. blind dispatch. The
  harness now picks the first *displayed* match.
- **Hand-escaped JSON.** Selectors contain double quotes, so
  `"value":"$1"` produced invalid JSON and matched nothing. Payloads are
  built with `json.dumps` now.
- **A false-passing assertion.** "cmux sees the driver's navigation"
  compared two URLs that were both unchanged. Navigation assertions must
  require `after != before`.
- **Stale test state.** A `--keep` run leaves the fixture server holding
  its port, which poisoned the next run into five unrelated-looking
  failures. The script now frees its ports and kills its own app-id
  instance before starting.

Also confirmed while debugging: **each WebDriver session adopts its own
pane** (a second session added a third pane), and a suspected staleness
bug in `browser url` was a false alarm — the query had targeted the first
session's pane; the correct pane agreed with `location.href` and the
snapshot title.

## 2026-07-21 — Flakiness check: 8/8 green, plus a leak the green runs hid

Ran `webdriver-smoke.sh` five times, then three more after hardening.
**All 8 runs: 9 passed, 0 failed** — no flakiness in the WebDriver /
adoption stack. Runtime was near-identical each run because it is
dominated by fixed waits, not variance.

The exercise still paid for itself twice:

- **Leaked fixture server, masked by the green runs.** The suite started
  its HTTP server as `cd "$WORK" && python3 -m http.server &`, so `$!`
  held the *wrapper subshell's* pid; cleanup killed the wrapper and
  orphaned the server, which kept holding the port after every run. It
  never showed up as a failure because the pre-flight cleanup frees that
  port at the start of the next run — a self-masking leak. Fixed with
  `--directory` (no subshell) plus a `free_port` backstop in cleanup;
  verified by checking the port immediately after each of three runs.
- **Latent timing flake removed.** The GitHub section used a fixed
  `sleep 6`; on a slower network that fails in a way that looks like a
  product bug. Now polls for the link (≤20s), which is both more robust
  and *faster* in practice: 27s → 20s per run.

Lesson worth generalizing: "the suite is green" is not the same as "the
suite is clean" — check for leaked processes/ports after a run, not just
exit codes.

## Known gotchas (for future sessions)

- Filter `swift build` output: pkg-config emits huge
  `circular dependency freetype2↔harfbuzz` / `prohibited flag` warning spam
  on Fedora; it is harmless.
- Don't `pkill -f cmux-adw` from a script whose own command line contains the
  pattern; use `pkill -x cmux-adw`.
- `Package.resolved` is gitignored in `linux/` — it flips between the two
  GNOME pins.
- The root `Package.swift` (SwiftTerm stub) is the legacy macOS manifest; the
  real macOS build is `GhosttyTabs.xcodeproj`. Don't try to `swift build` the
  repo root.
- Swift closures passed as C function pointers (GAsyncReadyCallback,
  GSourceFunc, GtkTickCallback) may not capture ANYTHING — including local
  types and unqualified static members of the enclosing type. Put the box
  classes and the completion logic in file-scope declarations and pass state
  through `user_data` via `Unmanaged`.
- `browser.eval window.innerWidth` right after creating a pane can race the
  first frame tick (the 50/50 divider balancing runs at first allocation) —
  a 1px reading milliseconds after `new-pane` is not the collapse bug.
- When talking to ANOTHER instance's socket (e.g. the dev instance), unset
  `CMUX_WORKSPACE_ID`/`CMUX_SURFACE_ID` or pass explicit `--workspace`:
  the CLI injects your caller identity as the default target and those
  UUIDs don't exist over there ("Workspace not found").
- `cmux new-workspace --background` prints plain `OK workspace:N` even
  with `--json` — a script that greps JSON keys out of it gets an empty
  ref, and a later `--workspace $EMPTY` silently falls through to the
  SELECTED workspace (the flag value gets eaten by the adjacent arg).
  Parse the `OK <ref>` line, and verify the target workspace in the
  reply of whatever you create next.
- A plain `swift build` produces a VTE-ONLY binary and silently overwrites
  the shim-linked one on disk (`Package.swift` gates the shim on the
  `CMUX_GHOSTTY=1` env var at manifest evaluation time). Promotion trap:
  the next daily restart would demote the human's terminals to VTE. Always
  `CMUX_GHOSTTY=1 swift build` before promoting; verify with
  `ldd .build/debug/cmux-adw | grep libghostty-gtk`. (`start.sh status`
  now reads `/proc/<pid>/maps`, so a post-rebuild "(deleted)" exe no
  longer misreports the running backend as vte.)
- Adwaita model mutations can re-render (and run the surface factory)
  before the mutating call returns. Anything the factory must see —
  e.g. a pre-made web view for WebDriver adoption — has to be registered
  BEFORE the model is touched, never after.
- WebKitGTK main-world JS evaluation is subject to the PAGE's CSP (unlike
  WKWebView, which exempts user-agent scripts). Anything injected with
  `call_async_javascript_function`/`evaluate_javascript` that string-evals
  will throw `EvalError: Refused to evaluate…` on strict-CSP sites unless
  it runs in a named isolated world (which shares the DOM but bypasses
  main-world CSP). `BrowserJS.run` handles this; new injection paths must
  too.

## 2026-07-21 — SPA extraction dogfood (pocketyoga): two real bugs, one fixed

Dogfood cycle 6, run against the **dev** instance (see trap below), focus:
"extract all yoga poses from a client-rendered Vue SPA using ONLY cmux
browser verbs". Result: the agent extracted **563/563 poses, 0 missed, 0
spurious, 562/562 descriptions**, scored against the site's own
`poses.json`. The browser stack is genuinely capable of this job — the
value of the run was the two defects it surfaced on the way.

**Bug A — `browser eval` result transfer was quadratic (FIXED).**
`SocketClient.send` in `CLI/cmux.swift` rescanned the *entire* accumulated
`Data` for a newline after every 8 KB read: `N/8192 × O(N)`. Measured
before → after: 1 MB 1.43s → 0.24s, 3 MB 11.65s → 0.50s, 6 MB 44.32s →
0.87s (51×), 16 MB ~5min projected → 2.15s. Now linear. `sawNewline` is
monotonic, so scanning only the newly-read chunk is semantically
identical; the change is plain Swift stdlib in the shared CLI, so macOS
gets it too. Symptom worth remembering: **no error, no truncation — it
just looked like a hang**, which is worse than failing.

**Bug B — `goto` returns before the navigation commits (OPEN).**
`v2BrowserNavigate` (`BrowserSurfaces.swift:131`) calls
`webkit_web_view_load_uri` and returns OK synchronously. WebKit loads
async, so a following `eval`/`wait` can run against the *previous*
document and report success. Reproduced independently of the agent:
12 × (`goto` → `eval 'location.pathname'`) gave **10 correct, 2 stale**.
This is the dangerous class — not a crash but silent wrong data, and a
`wait` predicate that happens to be true on the old page passes
instantly. Fix direction: defer the response until
`WEBKIT_LOAD_COMMITTED` (the socket layer already supports async
`respond`), and/or `goto --wait-selector/--wait-function` as an atomic
navigation barrier. Decide whether blocking becomes the default.

Verified-good in the same run: `browser wait --selector/--function` with
correct OK/rc=1 semantics (settle detection needs **zero sleeps** — an
85-page crawl ran at 0.64 s/page), `fill` triggering real Vue reactivity
and debounced refetch, JS state persisting across `eval` calls on one
document, and honest error surfaces (`js_error`/`not_found`/`timeout`).
Known friction: `snapshot` truncates node text at ~110 chars with no
override; no `eval --file`/stdin, so scripts must be inlined into shell
strings.

Traps this cycle added:

- **Dogfood must target the dev instance now that Ghostty is default.**
  Ghostty surfaces spawn their shell on first map, so the tester's
  *background* workspace stays shell-less — and on the daily instance the
  harness deliberately skips the `select-workspace` that would start it
  (focus etiquette). A daily-targeted run would sit there and time out.
  `CMUX_SOCKET_PATH=/tmp/cmux-dev.sock linux/scripts/dogfood.sh …`.
- **An oracle is ground truth only for the surface under test.**
  `poses.json` holds 563 poses, but `visibility` splits them 167
  primary / 312 secondary / 84 tertiary, and the index page links *only*
  the 167 primary. Asserting "did you get all 563?" against an
  index-only extraction would score a perfect result as a 70% failure.
  (The agent got all 563 anyway, by reading the app's in-memory store and
  crawling detail pages.)
- **Check the product's own surface before declaring a primitive
  missing.** The pre-run design note claimed a `wait_for_js` wrapper was
  "the key missing primitive"; it was inferred from the *test harness's*
  helpers rather than from `cmux browser --help`, where
  `wait --selector/--text/--url-contains/--load-state/--function
  --timeout-ms` has existed all along. The QA agent found it in two
  minutes. Grep the CLI surface before designing a replacement for it.

## 2026-07-21 — navigation barrier: `goto` no longer returns on a stale page

Fixes bug B from the SPA-extraction dogfood above, blocking-by-default as
decided. `browser.navigate` / `back` / `forward` / `reload` moved from the
synchronous v2 group into the async one and now hold their response until
the new document is committed.

**How it resolves**, in order: `WEBKIT_LOAD_FINISHED` (fully loaded — what
a caller means by "go here"), else `WEBKIT_LOAD_COMMITTED` once the
deadline passes (the stale-document hazard is gone, subresources may still
be in flight; reported as `load_state`), else a real `timeout` error —
with no commit at all the *old* page would still be answering, so claiming
success would be a lie. Default budget 10s, `--timeout-ms` to change it,
`--no-wait` to opt back into fire-and-forget.

`load-changed` is connected **before** the load is requested; polling after
the fact is precisely what made the old code race. Optional
`--wait-selector`/`--wait-function`/`--wait-load-state` chain into the
existing `browser.wait` machinery *inside* the same barrier — issued as two
separate commands there is still a gap the old document can answer in.

Result: the live-site race went 2-stale-in-12 → **0 in 30**; against the
new suite's deliberately delayed fixture, 20/20 clean where `--no-wait`
(the old behavior) is 20/20 stale.

Three further bugs surfaced while building it:

- **Stale load events settle the wrong barrier.** Starting a navigation
  cancels any in-flight one, and the cancellation *also* emits
  `LOAD_FINISHED` — the first version honored it and returned "finished"
  for a load that was never ours (the unreachable-host assertion returned
  OK in 116ms). Fixed by requiring `COMMITTED` before `FINISHED` counts:
  a commit is the earliest point the event is provably ours. **My own
  regression test caught this in my own fix** — worth remembering as an
  argument for writing the test before believing the patch.
- **The transport silently truncated every `timeout_ms` over 15s.** Both
  `ControlSocketServer.dispatchOnMainLoop` and the CLI capped at a flat
  15s, so `wait --timeout-ms 20000` died at 15s with a transport timeout
  that reads *exactly* like the condition never being met — the caller
  cannot distinguish "your predicate failed" from "we hung up on you".
  This is almost certainly the dogfood agent's "transient 20s timeout".
  Both ends now derive their budget from the request's own `timeout_ms`.
- **`goto` folded trailing flags into the URL.** `subArgs.joined(" ")`
  took *all* remaining args, so `goto <url> --snapshot-after` navigated to
  `"<url> --snapshot-after"`. Flags are now parsed out first.

macOS has the same navigation race (`v2BrowserNavigate` → `navigateSmart`
→ immediate `.ok`), so the barrier is a genuine Linux-side improvement
rather than a port artifact; noted in FEATURES.md and worth mentioning
upstream.

New suite: `linux/tests/browser-navigation-smoke.sh` — 8 assertions,
4 clean runs, and `webdriver-smoke.sh` still 9/9.

## 2026-07-21 — screenshot papercuts (found by a second session using the app)

A parallel Claude session driving a browser pane from a fresh workspace
reported that `browser screenshot` is undocumented and discards the image
without `--out`. Both true, with a nuance worth recording: the verb *is*
in `cmux browser --help`, and was missing only from the global
`cmux --help` browser list — which is where anyone looks first.

Three fixes:

- **Global `cmux --help` now lists `browser screenshot`.** A verb
  documented in only one of two help surfaces is undiscoverable in
  practice.
- **The no-`--out` case no longer lies.** The PNG was captured,
  base64'd across the socket, and dropped on the floor while printing a
  bare `OK` — which reads as "screenshot taken" and sends the caller
  hunting for a file that was never written. It now says the image was
  not saved and names both ways to keep it (`--out`, `--json`). Same
  class as the quadratic transfer and the 15s cap: *no error, no
  truncation, just behavior that looks like something else.*
- **New `--full-page`.** We asked WebKit for
  `WEBKIT_SNAPSHOT_REGION_VISIBLE`, so a page laid out wider or taller
  than the pane was silently cut off — the reporting session's screenshot
  had every description line severed mid-word, and nothing in the image
  says so. `--full-page` uses `WEBKIT_SNAPSHOT_REGION_FULL_DOCUMENT`:
  measured 408x704 (viewport) vs 980x1202 (full document) on the same
  pane, with the clipped text, the second transition section and the
  footer all restored. Viewport stays the default — it is what the human
  sees, and it matches macOS.

Not a bug, checked: the page rendered "Mountain with Prayer Hands" for
`/pose/Mountain`. Straight after shipping a navigation barrier that is
exactly the right shape to cause that, it had to be ruled out — the
site's own data file gives `name: "Mountain"` the display name "Mountain
with Prayer Hands" (tadasana + pranamasana), so the render was correct
and the oracle agreed.

macOS parity note: `BrowserPanel.takeSnapshot` uses a default
`WKSnapshotConfiguration`, i.e. the visible viewport too — so the
clipping is shared behavior, and `--full-page` is a Linux-side addition
rather than a port fix.

## 2026-07-21 — Web Inspector pane (roadmap/06 increment 3)

`cmux browser inspect` opens DevTools for a browser surface in a real cmux
split beside it. Human-confirmed rendering on the dev instance.

**The API is not shaped the way it looks.** Probed empirically before
writing anything (`inspector-probe.c`, webkitgtk-6.0 2.52.4):

- `webkit_web_inspector_get_web_view()` returns **NULL** both before and
  after `show()`. The widget exists only *inside* the placement signal
  handler — so the destination pane must already exist when `show()` is
  called; there is no "create it, then fetch the widget".
- The returned object is a `WebKitWebViewBase` with **`WEBKIT_IS_WEB_VIEW`
  false**. It is a GtkWidget but NOT a WebKitWebView, so it must never go
  through the browser surface factory, which calls `webkit_web_view_*` on
  whatever it adopts. Reusing `BrowserAdoption` would have been UB.

**The bug the probe could not catch.** The isolated probe (a web view
alone in a GtkWindow) emitted `attach`. Inside cmux's pane tree WebKit
emits **`open-window`** instead — it decides it cannot dock. The first
implementation claimed `open-window` (returned TRUE) without placing
anything, which suppressed the window *and* left an empty pane: strictly
worse than either alone. The human's screenshot is what caught it; the
app reported success throughout. Both signals now route through one
placement path, and TRUE is returned **only if placement succeeded**,
otherwise WebKit keeps its fallback. Lesson filed in LESSONS.md: a probe
in a simplified environment does not transfer — the surrounding widget
tree changed WebKit's decision, and nothing in the probe could have
revealed that.

**Async, like the navigation barrier.** WebKit places the inspector on its
own schedule, well after the split lands. `browser.inspect` therefore
completes asynchronously and polls up to 3s, returning `attached:
true/false` — reporting OK at split time would have claimed a DevTools
pane that was in fact empty. Verified end state: `attached: true`, widget
allocation 408x347, `mapped=1`.

**Not persisted, deliberately.** WebKit only surrenders the widget during
its own signal, so a restored inspector pane would be permanently empty.
`layoutSnapshot` now returns nil for them and a split with one pruned side
collapses to the survivor (a workspace of nothing else falls back to a
terminal, so the workspace itself is never lost).

macOS parity note, checked rather than assumed: macOS cmux **does** have
DevTools (`BrowserPanel.toggleDeveloperTools/showDeveloperTools`, via
WKWebView's private `_inspector` through runtime selectors). The
difference is presentation — theirs is WebKit's own inspector, ours is a
first-class cmux pane you can move and close like any other — and that we
use public API. Not a ★ feature; a differently-shaped one.

Also removed here: the superseded synchronous `v2BrowserHistory` in
BrowserSurfaces.swift. It had been dead since the navigation barrier
landed (ControlProtocol routes to the async version), but a racy
implementation sitting in the tree is an invitation to re-route to it.

## 2026-07-21 — popup routing: window.open lands in a pane (roadmap/06 increment 5)

`window.open()` and `target="_blank"` now open a browser pane beside their
opener instead of doing nothing. Human-confirmed rendering.

**The hole was a default.** `javascript-can-open-windows-automatically`
defaults to **FALSE**, and while it is off WebKit never emits `create` at
all — so popups produced no pane, no error, and `window.open` returning
null. OAuth flows, payment popups and "open in new tab" links all
dead-ended silently. Same family as today's other finds: it looked like
something else and reported nothing.

Probed first (`linux/tests/popup-probe.c`), which corrected three things
before they became bugs:

- `webkit_web_view_new_with_related_view()` **does not exist in
  WebKitGTK 6.0**. The opener relationship is a **construct-only**
  `related-view` property, so it must go through
  `g_object_new_with_properties` (the variadic `g_object_new` is unusable
  from Swift) — the same shape as WebDriver's
  `is-controlled-by-automation`. Sharing the web process is what keeps
  `window.opener` alive; verified `true` on a `window.open` popup.
- **WebKit loads the target URL into the view we return.** The probe
  deliberately loaded nothing and `ready-to-show` still reported the
  target URI. Loading it ourselves would fetch every popup twice.
- Returning NULL is a clean block — the page simply sees `window.open`
  return null.

`adoptBrowserSplit` gained a `nextTo:` anchor: a popup must land beside
its **opener**, which is not necessarily the focused surface and may live
in a workspace the human is not looking at. It also now only moves focus
when the anchor's workspace is already selected, so a background popup
cannot reach out and steal focus (socket focus policy).

**Burst budget.** Enabling the setting disables the popup blocker, so a
page can ask for panes in a loop. Routing them into visible panes is
friendlier than hidden windows, but it is still an unbounded request from
the page: 5 popups per opener per 10s, excess declined and logged.
Verified 8 requested → 5 created. Compare roadmap/05 — page- or
agent-drivable resource growth is the same class of problem.

**Known limitation (from the human's screenshot, not visible in the CLI
output):** every popup splits "right" off its opener, so each one halves
the remaining width. Two popups are comfortable; five are slivers. The
burst cap bounds the damage but does not fix the layout. Options if this
becomes annoying: split the larger dimension instead of always right,
reuse an existing popup pane for the same opener, or route popups to a
sibling workspace. Deliberately not guessed at yet.

Verified end to end: opener + `window.open` pane + `target=_blank` pane
with correct URLs; `window.opener` true for `window.open`, null for
`target=_blank` (correct — modern browsers imply `noopener` there).
New suite `linux/tests/browser-popup-smoke.sh` (6 assertions);
webdriver-smoke 9/9 and browser-navigation-smoke 8/8 still pass, which
matters here because popup routing changed `adoptBrowserSplit`, the same
helper WebDriver adoption uses.

macOS parity, checked rather than assumed (the first draft of the
FEATURES entry claimed this as a Linux-only feature and was wrong):
macOS **does** route popups, in
`BrowserPanel.webView(_:createWebViewWith:…)`, and its logic is currently
**richer than ours** — it weighs middle-click intent, modifier flags and
open-externally rules to choose new-tab vs new-window vs hand off to the
system browser. The Linux path handles the plain cases only. Worth
porting that decision logic later; the burst budget is the one piece
Linux has that macOS does not.

## 2026-07-21 — split-direction stopgap + `cmux search` across panes

**Stopgap: splits follow the longer axis.** `adoptBrowserSplit` always
split "right", so every popup halved the width — the human's screenshot
showed four popups as unreadable vertical slivers. It now splits along
the pane's longer axis (`preferredSplitDirection`, falling back to
"right" for an unrealized pane). Measured with four popups by asking each
browser pane for its own `window.innerWidth/innerHeight`: worst aspect
ratio went from ~0.2 (143x700 slivers) to ~0.55 (97x176). **This fixes
shape, not size** — five panes in half a window are still small, and the
AdwTabView work is the real answer. Recorded as a stopgap, not a fix.

**`cmux search <query>` — text search across every pane.** Chosen over
`WebKitFindController` first because the two are different features
wearing one name: interactive find (live highlight, next/prev, one pane)
versus "which of my panes mentions this?". A shared engine would leak
immediately — one side is a line buffer with scrollback, the other a DOM
with frames — so they share a result shape and nothing else.

This half needed **no new WebKit API**: terminal text already comes from
the `surface.read_text` path (now factored into `terminalText(for:)` so
the two can never disagree), and a browser pane's text is one
`document.body.innerText` eval away. Terminal panes answer synchronously,
browser panes are dispatched in parallel and the response waits for the
last one.

Flags: `--workspace`, `--kind terminal|browser`, `--regex`,
`--case-sensitive` (insensitive by default), `--scrollback`,
`--max-per-surface`. `--json` returns per-hit `surface_ref` /
`workspace_ref` / `pane_ref`, which is the agentic payoff: find the pane
showing the error, then focus or drive it.

`innerText`, deliberately, not `textContent` — script bodies and
`display:none` content would otherwise produce matches for text no human
can see on screen. Both cases are asserted.

**Results are a snapshot** (a browser repaints, a terminal scrolls) and
terminal coverage is bounded by what the backend returns. Inspector panes
are skipped: they host WebKit's own UI, and searching it would report
matches the user never wrote.

Three bugs found while testing, two of them mine rather than the code's —
worth recording because both are easy to mistake for product bugs:

- **Real bug:** the CLI case read `args` (full argv) instead of
  `commandArgs`, so the query became
  `"/path/to/cmux search Tadasana"`. Invisible in the human output ("No
  matches"); obvious the moment `--json` echoed the query back. An
  argument that is echoed in the response is worth having.
- **Real bug:** terminal hits were captioned with `tab.title`, which
  follows the *focused* surface — so a terminal match was labelled with
  the browser pane's page title. Now labelled with the shell's live cwd.
- **Test error, not a bug:** searching for "Tadasana" on the *Tree* pose
  page found nothing, correctly (Tadasana is Mountain). And `send
  --workspace` targets the FOCUSED surface, which was the browser, so the
  marker never reached the terminal. Both looked like search failures.
  The suite now uses a local fixture with unambiguous needles and targets
  the terminal surface explicitly.

New suite `linux/tests/pane-search-smoke.sh` (11 assertions, first-run
green). webdriver-smoke 9/9, browser-navigation-smoke 8/8,
browser-popup-smoke 6/6 — the last two matter because the split-direction
change touches `adoptBrowserSplit`, which both use.

## 2026-07-21 — find-in-page for browser panes (roadmap/06 increment 5)

Ctrl+Shift+F worked in terminal panes (Ghostty's overlay) and did nothing
in browser panes. It now opens a find bar backed by
`WebKitFindController`, and the same controller is drivable over the
socket as `cmux browser find-in-page`.

Probed first (`linux/tests/find-probe.c`), which found the trap that
would otherwise have shipped:

- `search()` reports the **total** match count via `found-text`.
- `search_next()`/`search_previous()` emit `found-text` too — but with
  the count argument set to **1**, not the total. Trusting it would make
  the counter read "1 of 1" on every step. The total is therefore kept
  from the initial search and the current index tracked in our own state.
- `failed-to-find-text` is the no-match signal; `search_finish()` clears
  the highlight.

One probe result was deliberately NOT designed around: three
`search_next()` calls fired in a single main-loop iteration produced a
`failed-to-find-text` instead of wrapping. That is almost certainly the
probe firing async operations without letting WebKit process them, not
API behaviour — recorded as unexplained rather than treated as fact.
Wrapping works correctly when stepped one call at a time (asserted).

**Structural change:** a browser pane's container is now a GtkBox holding
[find bar, web view] instead of the bare web view, since the bar needs
somewhere to live. `registerBrowser` already kept the container and the
web view as separate pointers, so nothing else had to change — but this
touches every browser pane, so all four existing suites were re-run
(webdriver 9/9, navigation 8/8, popup 6/6, search 11/11) before and after.

**Bug found by the socket verb, not by the UI:** a new search did not
reset the previous query's `total`, and the verb polls until the count
settles — so it returned the *old* numbers immediately. `NEEDLE
--case-sensitive` reported "1 of 3" instead of "1 of 1", and a
non-existent string reported "1 of 3" instead of "No results". Fixed with
an explicit `awaitingResult` flag rather than inferring "done" from a
non-zero count. This is the same stale-read shape as the `goto` barrier
and the eval-count trap: **polling on a value that has a valid-looking
stale reading cannot tell "not yet" from "unchanged".**

Adding the socket verb was what made this testable at all — the feature
is otherwise a GTK widget that only a screenshot can check. It also means
an agent and the human drive the *same* controller, so highlighting is
identical rather than a parallel implementation.

New suite `linux/tests/browser-find-smoke.sh` (11 assertions). One of its
assertions was wrong on the first run — after `--previous` lands on match
3, `--next` correctly wraps to 1, so the intended mid-sequence check had
to step off the boundary first. Test error, not a product bug.

## 2026-07-21 — per-pane tab strips (AdwTabView); popups become tabs

A pane now holds several surfaces behind an AdwTabView tab strip, and
popups land there as tabs instead of forcing another split. Measured with
three popups: **5 panes → 2**, and the opener pane keeps its full
408x704 instead of collapsing to ~100x176.

**Cheaper than it looked, for two reasons.** `adw_tab_view_new()` is
reachable straight from Swift through adwaita-swift's `CAdw` module — the
earlier claim that this needed a C shim was wrong. And the design was
already half-built: `PaneLeaf` always carried both `paneId` and
`surfaceId`, and the *protocol* was already plural (`surface_count`,
`surface_refs`, `selected_surface_ref` — `list-panes` was hardcoding 1).
Only the model was capped at one surface. This finished an intended
design rather than inventing one.

`PaneLeaf` now holds `[PaneSurface]` + a selected index, with
back-compat accessors (`surfaceId`, `kind`, `workingDirectory`) meaning
"the surface this pane is showing". **All 144 `.surfaceId` call sites
compiled unchanged.**

**That clean build is the hazard, and it deserves stating plainly:** the
compiler cannot flag a site that ought to enumerate *every* surface but
still sees only the selected one. Those were audited by hand —
widget construction, registry cleanup, session save, pane search and
`list-panes` all use `allSurfaces` now. The registry-cleanup one is the
dangerous one: leaving it would have destroyed the widgets of every
background tab.

`adw_tab_bar_set_autohide` keeps this free for the common case — a
one-surface pane shows no bar and looks exactly as before.

**Closing semantics** (the human asked for these specifically, and they
are the part that can strand state): closing one tab of a multi-tab pane
removes only that tab; the pane survives until its last tab goes, and
then the pane goes with it. Four assertions, all passing.

**Known gap:** the session snapshot format stores one surface per leaf,
so a restored multi-tab pane comes back as sibling *panes*, not tabs.
Chosen deliberately over silently dropping the extra tabs — a shell's cwd
is worth more than the tab grouping — but a proper fix needs a schema
version bump.

**The popup suite failed 4 assertions after this change and was updated,
not silently repaired**: it asserted *pane count increases*, which is
exactly the behaviour this change reverses. It now asserts on surface
counts, plus two new checks that pin the actual goal (popups must NOT add
splits; the tabbed pane must keep full width). Two test-only findings: a
pane's surface refs no longer track its pane ref once it has tabs (ask
the protocol, don't derive), and a background tab reports **0px** — right
for tabs, impossible with splits, and it made the first version of the
width assertion measure the wrong surface.

Also added: `~/.local/share/applications/com.manaflow.cmux.dev.desktop`,
a GNOME launcher for the isolated dev instance (runs `start.sh dev`, so
it inherits the double-daily refusal and app-id isolation). Pre-flighted
the promotion path by restoring the human's real 5-workspace session file
(a copy) under the new binary in a throwaway instance: all five restored,
no errors.

Suites after the refactor: webdriver 9/9, navigation 8/8, popup 12/12,
search 11/11, find 11/11.

## 2026-07-21 — session schema v3: normalized surfaces, real browser state

Multi-tab panes now round-trip. The v2 format inlined a surface into each
layout leaf, so a pane could only ever persist one — the tab work shipped
with extra tabs coming back as *sibling panes*. That was a normalization
problem, not a platform one.

**macOS was already right, and does not use anything mac-only.** Read
before designing (`Sources/SessionPersistence.swift`): a workspace stores
`panels: [SessionPanelSnapshot]` flat, and the layout tree references them
— `SessionPaneLayoutSnapshot { panelIds: [UUID], selectedPanelId: UUID? }`
*is* tabs-per-pane, persisted. v3 mirrors that: `surfaces` flat per
workspace, `LayoutSnapshot.pane(surfaceIds:selectedId:)`.

Just as important, `SessionBrowserPanelSnapshot` stores **plain strings** —
url, zoom, back/forward URL lists — and deliberately *not*
`WKWebView.interactionState`. Nothing to port around.

**v2 stays decodable.** `restore()` probes the version and migrates;
refusing an old file would silently discard a real session. Verified
against the human's actual 5-workspace file (a copy).

**Browser state is layered, and the layering is the design.** Portable
fields (url/zoom/history URLs) mirror macOS and are inspectable in the
JSON. WebKitGTK's own `webkit_web_view_get_session_state()` blob rides
alongside, base64, capped at 512 KB. The rule that makes an opaque
format safe to adopt: **it is never load-bearing** — tried first, and a
missing/stale/version-rejected blob costs nothing because the portable
path still restores. Strategies live in an ordered array; adding one is a
function and a line.

That buys something macOS cannot do: **the restored back/forward list is
real**. macOS emulates history with shadow stacks
(`restoredBackHistoryStack`, `usesRestoredSessionHistory` in
BrowserPanel) because WKWebView has no API to rebuild a list from URLs.
We hand WebKit its own state back. Asserted: after a restart, `back` and
`forward` genuinely navigate.

Three bugs found while testing, all in the new code:

- **A save that races surface creation persisted `url=""` forever.**
  Adopting a popup mutates the model, which triggers an *immediate* save —
  and at that instant WebKit has not committed a URI to the new view. The
  tab then came back blank. Fixed with a last-known-good URL cache;
  asserted ("no browser surface persisted an empty URL"). Note the shape:
  the 15s timer would have corrected it, so this only bit on a quick
  quit — which is exactly when a user expects their session to be saved.
- **`load_uri` after `restore_session_state` duplicates the current
  entry**, so `back` landed on the page you were already looking at —
  indistinguishable from history restore not working. Fixed with
  `go_to_back_forward_list_item`, which navigates *within* the restored
  list.
- The first round-trip test compared `surface:N` refs across a restart.
  Refs are reassigned on load, so that comparison is meaningless; the
  suite compares UUIDs.

**Known gap:** browser state is only captured on a model change or the 15s
timer, because a navigation is not a model change. A quit within seconds
of navigating persists the previous URL. Fixing it properly means
capturing on `load-changed`, which is a per-navigation write to the
session file — deliberately not done yet.

New suite `linux/tests/session-persistence-smoke.sh` (10 assertions:
migration, tab round-trip, selection, URLs, navigable history). All six
suites green: webdriver 9/9, navigation 8/8, popup 12/12, search 11/11,
find 11/11, session 10/10.

## 2026-07-21 — browser.tab.* (closing a parity gap the tab work unlocked)

`browser.tab.list / new / switch / close`, mirroring macOS's verbs of the
same name. These existed on macOS long before Linux had anywhere to put a
tab; now that panes hold several surfaces they map straight onto the
model — a "browser tab" is a browser surface inside a pane, switching one
is `selecting`, closing one is `closeSurface`.

Followed macOS where it was already right: `tab.new` resolves its anchor
in the same order (explicit `pane_id`/`target_pane_id` → explicit
`surface_id` → the workspace's focused surface), and the entries keep
macOS's `id`/`ref` wire shape. Deviated in one place on purpose: `index`
is the position **within its pane**, because that is what "tab 2" means
to someone looking at a tab strip — macOS lists browser panels
workspace-wide, which was the only sensible reading when a pane could
hold just one.

One display bug caught in testing: the CLI printed `?` for every ref,
because `formatHandle` expects a `surface_id`/`surface_ref` pair while
these entries use macOS's `id`/`ref`. Worth noting the shape — matching
the macOS wire format is right, and it silently broke a helper that
assumes our own convention.

Verified: list shows index + selection, `new` adds a tab without adding a
pane, `switch` moves the selection, `close` removes only that tab. All
six suites green (61 assertions).

## 2026-07-21 — browser state captured on navigation (not on the 15s timer)

A navigation is not a model change, so browser state used to reach disk
only via the periodic save: quit a few seconds after navigating and the
session file still held the previous URL — exactly when a user expects
their session captured. Browser views now connect `load-changed` and, once
a load commits, record the URL and request a **debounced** save (1.5s;
one navigation emits several load events and this rewrites the whole
session file). Asserted: navigate, quit 3s later, the new URL is on disk.

### The pane-search "regression" that was not one

Right after this change `pane-search-smoke` dropped to 9/11 — both
failures on the terminal side. Chased properly rather than assumed:

- Stashed the change and ran at HEAD: **still 9/11**. Not mine.
- Bisected the binary across four commits (`fc84a441`, `c93a6ae8`,
  `988d0c15`, `4bed15be`) with a minimal repro: **all four failed**,
  including commits that had passed this same suite an hour earlier. Code
  that both passes and fails is not a code regression.
- Root cause: a Ghostty surface spawns its shell on **first map**. A
  selected workspace only maps if the instance's *window is actually on
  screen*; these test instances now open occluded (the host also has two
  qemu VMs at ~300% CPU). Fresh instance: startup workspace's shell came
  up in 1s, a newly created one never did in 60s, and the app log showed
  **zero** lines — the factory never ran, which is deterministic, not slow.

The suite now detects the precondition and **skips those two assertions
loudly**, naming the cause, instead of reporting "search finds nothing in
terminals" — a missing precondition dressed up as a product failure. The
browser assertions need no mapped window and still run.

Worth keeping: the discriminator was that only `pane-search` exercises
terminals at all, so one suite failing while five passed was itself the
clue. And the A/B that settled it only worked because the repro was
reduced to *create workspace → select → poll for shell*, small enough to
run against four binaries.

## 2026-07-21 — Xvfb unlocks visual verification, and immediately finds a bug

`xorg-x11-server-Xvfb` installed. cmux-adw runs under a private X display
and can be screenshotted:

```sh
Xvfb :99 -screen 0 1400x900x24 &
env -u WAYLAND_DISPLAY DISPLAY=:99 GDK_BACKEND=x11 ... cmux-adw &
DISPLAY=:99 import -window root shot.png
```

Both `GDK_BACKEND=x11` **and** unsetting `WAYLAND_DISPLAY` are required —
GTK4 prefers Wayland whenever that variable is set and ignores `DISPLAY`.

This closes the gap recorded in the visual-verification memory: UI can now
be checked without asking the human, and test instances get a
guaranteed-mapped window instead of depending on the desktop's state.

**It found a real bug within minutes.** With four surfaces in a pane
(`surface_count: 4`), the tab strip renders **one** tab, labelled
"Browser" — not the four page titles. Model-level assertions all pass,
because the model is right; only the widget is wrong. Likely cause, to
confirm: the skeleton rebuild `g_object_ref_sink`s and detaches every
surface container, but a container inside an `AdwTabPage` is owned by that
page, so `adw_tab_view_append` afterwards does not take all of them. The
"Browser" label is the same story from the other side —
`tabTitle(for:)` fell through to its default, meaning the registry lookup
for that surface returned nothing at build time.

Worth stating plainly: the human looked at this earlier and said it
"looks quite good already". It does, at a glance — a pane with a tab bar
and a working page. The count being wrong is only visible if you compare
against the model, which is exactly the comparison a screenshot plus a
socket query makes cheap and neither makes alone.

New: [DEPENDENCIES.md](DEPENDENCIES.md) — build, Ghostty, GNOME 49/50,
test and runtime dependencies with the versions developed against and
why each is needed, aimed at a future podman image for other developers.

## 2026-07-21 — root cause of the one-tab strip (found by screenshot)

`surface_count: 4`, one tab rendered. Two independent bugs, both invisible
to model-level assertions because the model is correct:

1. **`detachFromParent` (TerminalSurfaces.swift:385) only knows GtkStack
   and GtkPaned parents.** When a pane has tabs, its surface containers
   live inside the AdwTabView, so on a skeleton rebuild they are *not*
   detached — and the following `adw_tab_view_append` is handed widgets
   that still have a parent, which GTK refuses. Only the one container
   that happened to be unparented becomes a tab.
2. **Tab titles are computed once, at build time.** `PaneTabs.tabTitle`
   runs before a freshly adopted popup has loaded, so both the title and
   URL lookups are empty and it falls back to the literal "Browser" —
   then nothing ever updates it.

Fix direction (deliberately not rushed): the clean answer to (1) is to
stop destroying the AdwTabView on rebuild. Cache it per pane and update
its pages incrementally, so the *tab view* is what gets reparented — and
reparenting a tab view is something `detachFromParent` already handles,
because its parent really is a GtkPaned or GtkStack. Adding an AdwTabView
branch to `detachFromParent` instead is the tempting one-liner and is
wrong: libadwaita's only public page removal is `adw_tab_view_close_page`,
which emits `close-page` — our handler for that closes the *surface*, so
a rebuild would delete the user's tabs. (2) wants a `notify::title` hook
that updates the page title, mirroring the workspace-title path.

Recorded rather than fixed in the same breath because the honest fix
changes how panes are rebuilt, and that is the machinery every other
browser feature sits on.

## 2026-07-21 — one-tab strip fixed: the tab view is now persistent

Verified by screenshot, which is also how the bug was found. Before: four
surfaces, one tab labelled "Browser". After: three surfaces, three tabs
labelled "opener" / "popup-target" / "popup-target", and the view reports
`n_pages == pane.surfaces.count` exactly.

**The fix is architectural, not a patch to `detachFromParent`.** The tab
view is no longer rebuilt with the layout; it is cached per pane
(`PaneTabs.views`) and its pages are *reconciled* against the model —
close what is gone, append what is new, reorder, retitle, select. What
gets reparented across a layout rebuild is therefore the wrapper box,
whose parent genuinely is a GtkPaned or the GtkStack, which
`detachFromParent` already handles. The surface containers never leave the
tab view at all.

Adding an AdwTabView branch to `detachFromParent` was the tempting
one-liner and would have been a worse bug: libadwaita's only public page
removal is `adw_tab_view_close_page`, which emits `close-page`, and our
handler for that closes the **surface** — a rebuild would have deleted the
user's tabs. Programmatic removal now sets `PaneTabs.isReconciling`, which
both the close-page and selection handlers check, so model-driven page
changes are never mistaken for user actions.

Second bug, independent: tab titles were computed once at creation, when a
freshly adopted popup has neither title nor URL, so they read the literal
"Browser" forever. Titles now refresh on every sync *and* from the browser
view's own `notify::title` — the workspace title only follows the focused
surface, but a tab label has to update whichever surface it belongs to.

Two things worth keeping from the diagnosis:

- The trail ran through three wrong guesses before instrumenting.
  Logging the append (`parent=`, append-failed, and `n_pages` vs
  `surfaces.count`) settled it in one run. **Instrument earlier when a
  widget and a model disagree** — neither side's logs alone can show it.
- The final "still missing one tab" was not a bug at all: AdwTabBar keeps
  a minimum tab width and *scrolls*, so a ~405px pane shows three of four.
  `n_pages` is the authoritative check; pixel-counting tabs is not.

Also: `pkill -f "Xvfb :99"` killed the running shell — `pkill -f` matches
the agent's own command line, which INSIDE-CMUX.md already warns about and
which bit again here. Kill by exact name (`pgrep -x`) instead.

All six suites green: webdriver 9/9, navigation 8/8, popup 12/12,
search 11/11, find 11/11, session 11/11.

## 2026-07-21 — test harness refactor: lib.sh, run-all.sh, Xvfb everywhere

Six suites each carried ~50 lines of duplicated setup, teardown and
port-freeing, and every lesson learned had to be applied six times (or,
in practice, to whichever copy was being edited). They now share
[`lib.sh`](../../linux/tests/lib.sh):

- `start_instance` / `kill_instance` (by `CMUX_APP_ID` in
  `/proc/<pid>/environ`, never `pkill -f`), `start_fixture_server`
  (`--directory`, no wrapper subshell), `free_port`, `cx`, `expect`,
  `wait_for_shell`, `first_surface_ref`, `screenshot`.
- **Every suite runs on its own Xvfb display**, derived from its fixture
  port. This is the substantive change: a Ghostty surface spawns its shell
  on first *map*, so terminal assertions previously depended on whether
  the test window happened to be visible on the human's desktop.
  `pane-search-smoke` now passes 11/11 with **no skips**, where on the
  real desktop its two terminal assertions had to be skipped.
- `skip` counts separately from pass and fail, so a missing precondition
  can masquerade as neither.

`run-all.sh` runs all six sequentially (parallel is how the
"shell never spawned" flake appears on a loaded machine) and separates
assertion failures from setup errors. One command, one summary:
**62 assertions passed, 0 failed, 2m34s.**

Sizes: `browser-find-smoke.sh` went 121 → 66 lines; the boilerplate is
gone from all six.

Two self-inflicted bugs while doing it, both worth recording because they
are the *same* mistake in different clothes:

- A regex written to delete the suite's old `cleanup() {` matched
  `cleanup() {` inside the **`suite_cleanup() {`** I had just added, and
  ate the file from there. Identical in shape to the earlier
  `s.index()` truncation of BrowserSurfaces.swift: a pattern that matches
  more than the one place you pictured. Restored from git and redone with
  an anchor that could not match the new text.
- `local extra=("${INSTANCE_ENV[@]:-}")` expands an *unset* array to one
  **empty word**, so every suite that did not set it ran
  `env "" nohup cmux-adw` and died with `env: '': No such file or
  directory`. It looked like four suites breaking at once; it was one
  character of bash semantics. `[ -n "${INSTANCE_ENV+x}" ]` guards it.

Both were caught because the suites are run after every change, which is
the point of having them.

## 2026-07-21 — divider positions persist (fraction, like macOS)

First of the four remaining gaps, taken first because it was the smallest
and because it proves the v3 schema extends without another migration.

Stored as a **fraction** of the paned's extent rather than pixels — the
same choice macOS makes (`SessionSplitLayoutSnapshot.dividerPosition`,
read back as `min(max(…, 0), 1)`). A pixel offset restored into a
differently sized window is simply wrong, and the window is routinely a
different size next launch.

Two pieces of existing machinery made this small: the in-session rebuild
already keys divider positions by tree path (`""`, `"0"`, `"01"`…), so
the persisted map reuses that scheme and the two cannot drift; and
`balanceFreshDividers` already solved the awkward part — a fresh paned
reports extent 0, so the position cannot be set at build time — with a
tick callback that retries until allocation. The restored fraction rides
the same callback instead of its hardcoded `total / 2`.

`dividerPosition` is **optional**, so v3 files written before this still
decode; asserted, because silently discarding a session over a new field
would be a bad trade for a cosmetic feature.

Verified end to end: 0.5 → browser pane 404px, 0.25 → 609px, on the same
window. `resize-pane` is not implemented on Linux (PARITY ❌), so the
drag could not be simulated through the socket — the test edits the
persisted fraction and measures the result instead, which exercises the
restore path that is actually new.

Suites: 65 assertions, 0 failed (session-persistence now 14).

## 2026-07-21 — the dev launcher was deleting its own session every start

Reported by the human: launching "cmux (dev)" from the desktop forgets all
panes. Not a session-restore bug — `start.sh` did this on every start:

```sh
rm -f "/tmp/cmux-$slot.sock" "/tmp/cmux-$slot-session.json"
```

The session file was wiped by construction, so the instance could never
restore anything. That was defensible while `dev` was a throwaway
verification instance where a clean slate is the point; it became wrong
the moment the desktop launcher turned it into somebody's environment.
Only the stale socket is removed now, the session lives in
`~/.local/state/cmux/dev-session.json` (out of `/tmp`, which is cleared on
reboot), and `start.sh dev --fresh` restores the clean-slate behaviour for
a test run. The existing `/tmp` session was copied over rather than
dropped.

Two related things the report surfaced, worth stating because both look
like the same symptom:

- **The dev instance never shares the daily's session.** Separate
  `CMUX_APP_ID`, socket and session file — that is the isolation the whole
  dev-instance pattern depends on. Launching dev will never show the
  daily's panes, by design.
- **Session restore does not restore processes.** It restores layout,
  working directories and browser state (URL, history, zoom). A restored
  shell is a *new* shell; the previous tty and whatever was running in it
  are gone. macOS is the same, and additionally persists scrollback *text*
  — the gap tracked in PARITY, and the reason a restored macOS pane at
  least still shows what was on screen. Nothing restores a live process.

Also confirmed while checking: the human's daily session file is intact
and still schema v2, because the daily runs the pre-v3 binary. It migrates
on their next restart — the migration path is asserted.

## 2026-07-21 — pane zoom (macOS "Toggle Pane Zoom")

Second of the four. Ctrl+Shift+Z, a toolbar button, and `cmux zoom-pane`
(`pane.zoom`) — macOS has the command but no socket verb, so this is the
now-familiar pattern: expose UI features over the socket too, which makes
them testable without a screenshot and usable by an agent.

Implementation is a single model field, `TerminalTab.zoomedSurfaceId`.
When set, `sync()` builds only that pane instead of the split tree; the
other containers stay unparented but alive (the registry holds strong
refs), so un-zooming puts them back rather than respawning shells. Zoom is
part of the skeleton signature, or toggling would not rebuild.

Two behavioural choices worth recording:

- **Zooming a different pane switches to it** rather than un-zooming.
  "Zoom this one" is the intent; un-zooming would cost a second keystroke
  to get where the user asked to go.
- **Zoom is deliberately not persisted.** It is momentary "let me see
  this" state, and restoring into it would hide panes the user had
  forgotten they had. Asserted, so a future session-schema change cannot
  quietly start persisting it.

Verified geometrically and visually: browser pane 404px → 818px → 404px,
and the screenshot shows the pane filling the content area with the
terminal gone. New suite `pane-zoom-smoke.sh` (7 assertions) — noticeably
short because `lib.sh` now carries the setup; it also exercises the
`screenshot` helper as a real assertion.

Suites: 7 suites, 72 assertions, 0 failed.

## 2026-07-21 — Ghostty panes track their working directory again

Reported by the human: after the launcher fix, panes and browser state
restore correctly but Ghostty panes reopen in the wrong directory.

Not a session bug. Ghostty reports the cwd with
`OSC 7 file://$HOSTNAME$PWD` and validates the host against
`gethostname()` before trusting it — deliberately, since any remote shell
can send OSC 7 (`stream_handler.zig`: *"OSC 7 is a little sketchy because
anyone can send any value from any host (such an SSH session). The best
practice terminals follow is to validate the hostname to be local."*).
`isLocal` accepts only `"localhost"` or an exact `gethostname()` match.

On this host:

```
gethostname()  fedora-13.fritz.box
$HOSTNAME      fedora            ← stale, inherited
```

so every report was rejected — `warning(io_handler): OSC 7 host (fedora)
must be local`, once per prompt — and the pane's `pwd` property never
updated, so the session stored the spawn directory forever.

Measured rather than assumed: **bash sets `HOSTNAME` itself, but only when
it is not already in the environment.** `env -i bash -c 'echo $HOSTNAME'`
gives the correct FQDN; `env HOSTNAME=stale bash -c …` gives `stale`. A
desktop session started before the machine was renamed therefore poisons
every shell beneath it, indefinitely.

Fix: cmux passes the real hostname to the shells it spawns, alongside the
`CMUX_*` identity vars it already sets. That repairs the cause and leaves
Ghostty's security check alone — relaxing `isLocal` was the other obvious
option and would have traded a real protection for a convenience.

Verified against the exact failing condition: the app started with a
deliberately stale `HOSTNAME=fedora`, then `cd /etc` in a pane →
**zero** OSC 7 rejections and `/etc` recorded in the session. Two
assertions added, including one on the rejection count so a future
regression shows up as the warning it really is.

(One bash trap on the way: `grep -c` prints `0` *and* exits non-zero when
there are no matches, so a `|| echo 0` fallback yields `"0\n0"`.)

Suites: 7 suites, 74 assertions, 0 failed.

## 2026-07-21 — browser address bar

Third of the four. Until now a browser pane could only be pointed
somewhere by `cmux browser goto` or by following a link — a human could
not type a URL into it, which macOS panes have always allowed.

The interesting part is not the widget but the resolver, and it is
**macOS's own rules ported deliberately rather than approximated**
(`resolveBrowserNavigableURL`), because the awkward cases are where two
implementations drift:

- `localhost:3000` / `127.0.0.1:8080` are checked *before* generic URL
  parsing, since `URL("localhost:3777")` reads `localhost` as a **scheme**
  — and they resolve to `http`, not `https`;
- anything containing a space is a search, never a URL;
- a bare `example.com` is promoted to `https`;
- a scheme we do not navigate (`javascript:`, `data:`) resolves to
  nothing rather than being loaded.

Non-URL text falls through to a search engine. macOS keeps the engine in
user defaults; Linux has no settings surface yet, so it is `CMUX_SEARCH_URL`
with the same default rather than a hardcoded choice nobody can change —
and the test points it at a local fixture, so a suite run never contacts a
search engine.

The bar mirrors navigations driven from anywhere (it rides the same
`load-changed` handler added for session capture) and refuses to overwrite
the entry while it has focus, so a page load cannot eat what someone is
typing.

**Tested by actually typing into it.** `xdotool` drives real clicks and
keystrokes on the suite's private X display, so the assertions cover the
widget and the resolver together — asserting on the resolver alone would
have tested the easy half. Verified: typed `127.0.0.1:8419/a.html` with no
scheme → `http://…`, a non-URL query → the fixture search URL.

New suite `browser-urlbar-smoke.sh` (5 assertions). 8 suites, 79
assertions, 0 failed.

## 2026-07-21 — the browser pane had no way in

Prompted by the human asking whether macOS has an "open browser pane"
feature. It does — and surveying the whole command surface turned up a
sharper problem than the one asked about.

**macOS binds 28 keyboard commands; Linux bound 6.** More to the point,
several macOS commands map onto verbs Linux *already had*, with no way to
reach them from the keyboard or the UI at all:

| macOS command | Linux verb | reachable? |
|---|---|---|
| Open Browser, Split Browser Right/Down | `browser.open_split` ✓ | no |
| Toggle Browser Developer Tools | `browser.inspect` ✓ | no |
| Next / Previous Workspace | `workspace.next/previous` ✓ | no |
| Rename Workspace | `workspace.rename` ✓ | no |

So the browser pane, the Web Inspector pane, the tab strip, find-in-page
and the address bar were all built and tested — and a person sitting in
cmux could not open a browser pane without dropping to the CLI. The
capability was finished; the way in was never wired. Worth remembering as
a category: *building the verb is not shipping the feature*, and a
verb-level test suite cannot notice the difference.

Bound now: **Ctrl+Shift+B** opens a browser pane (splitting along the
longer axis, so it does not shred the layout) and **Ctrl+Shift+I** opens
DevTools for a focused browser pane, both with toolbar buttons. DevTools
is a no-op on a terminal pane rather than an error.

Verified by driving the real keys with xdotool on the private display:
1 pane → Ctrl+Shift+B → 2 panes with the new one a browser at
`about:blank` → Ctrl+Shift+I → 3 panes with "inspector widget placed" in
the log, and a screenshot showing terminal, browser-with-address-bar and
the DevTools pane (Elements/Console/Graphics) side by side.

Still unbound but cheap, since the verbs exist: next/previous workspace,
rename workspace. Not implemented at all: directional pane focus
(`focusLeft/Right/Up/Down` — needs geometry-aware logic and pairs with the
`surface.focus` ❌ in PARITY), next/prev surface, jump-to-unread, open
folder, JS console, flash, multi-window.

8 suites, 79 assertions, 0 failed.

## 2026-07-21 — workspace and pane navigation shortcuts

The cheap half of the command-surface gap: **Ctrl+Shift+PageDown/PageUp**
for next/previous workspace (the `workspace.next/previous` verbs existed
unbound) and **Ctrl+Tab / Ctrl+Shift+Tab** to cycle the focused pane
(new `stepFocusedSurface`, which walks *every* surface including
background tabs so a tabbed pane is not treated as one).

Cycling a surface also selects its tab, so stepping through a tabbed pane
actually shows each page rather than silently focusing something hidden.

**One binding did not work and the reason is worth keeping:** the first
attempt used Ctrl+Shift+`]`. With Shift held, that key produces
`braceright`, not `bracketright` — so the accelerator never matched what
was actually pressed. It failed silently, exactly like a feature that
was not wired at all. Ctrl+Tab has no such ambiguity. Any shortcut whose
key changes glyph under Shift needs the shifted keysym, or a different
key.

Caught only because the shortcuts were driven with real key events under
xdotool; a unit test of the handler would have passed.

macOS binds 28 commands, Linux now binds 12. The remainder is written up
in CATCHUP as an explicit to-do, split into "needs a small dialog"
(rename workspace) and "real work, no verb yet" (directional pane focus,
jump-to-unread, open folder, JS console, flash, multi-window).

8 suites, 79 assertions, 0 failed.

## 2026-07-21 — terminal scrollback survives a restart

Fourth and last of the gaps. A restored pane now shows what was on it.

**The unknown resolved in an unexpected direction.** The worry was that
Ghostty offered no way to put text on a terminal without it reaching the
shell: every termio message is a *write*, which goes to the pty and is
handed to the child as input — replaying a user's own history that way
would execute it. Reading the code found `Termio.processOutput`, the
entry point the pty read loop already uses, but no message routed to it.

So the fork gained one (`ghostty` `1bda2cc75`, branch `linux-gtk-embed`):
`inject_output` carries owned bytes to the io thread, whose handler calls
`processOutput`. Threading is correct **by construction** — it runs
exactly where the read loop already runs, so the parser is still driven
from one thread and no new locking appears. The shim exports it as
`ghostty_embed_surface_write_display`, beside the existing `send_text`
(pty) and `read_text`.

That makes the Linux path cleaner than macOS's, which writes the text to
a temp file, passes its path in the child's environment, and relies on
shell integration to print it at startup. No temp file, no environment
variable, no dependence on the user's shell — and no route by which the
text could reach the shell as input. Asserted directly: after a restart
the marker is on screen **and** there is no "command not found", which is
what a send_text replay would have produced.

Two macOS decisions copied rather than rediscovered
(`SessionPersistencePolicy`): truncate to a per-terminal budget, because
the session file is rewritten on every structural change; and truncate
**ANSI-safely**, because a cut landing mid escape sequence replays
malformed control bytes into a fresh terminal. The replayed block is also
wrapped in a reset so captured text ending mid-colour cannot bleed into
the first prompt.

Only the visible screen is stored, not full history — `read_text` can
return the whole buffer, and persisting megabytes per pane on every save
would be the wrong trade.

Restore is retried: a Ghostty surface has no terminal until it is first
mapped, so a background workspace may not be able to accept the replay
for some time. It retries for ~10s, then drops the text rather than
holding the expectation forever.

session-persistence-smoke is now 19 assertions; 8 suites, 82 total, 0
failed.

## 2026-07-21 — scrollback moved out of the session file; the limit is now a setting

Asked for: a configurable cap, up to "keep everything". Measuring first
showed why the cap existed, and that raising it naively would have been
harmful.

**The cap was compensating for where scrollback lived.** Inline in
`session-linux.json`, which `saveIfChanged` rewrites on every model
change — so *every line of terminal output* made the document dirty and
triggered a full rewrite. The dev session file was already **327 KB** per
save storing only the visible screen. Uncapped, with Ghostty's default
10k-line buffer, that is megabytes rewritten many times a minute.

Scrollback now lives in one file per surface next to the session
(`<session dir>/scrollback/<uuid>.txt`), written only when that surface's
text actually changed and pruned when the surface disappears. Measured:
session JSON **327 KB → 1158 bytes**, with the text in a 15 KB sibling.
A pane that is not scrolling now costs nothing per save, which is what
makes a large limit affordable.

`CMUX_SCROLLBACK_LIMIT` sets the budget; **0 keeps everything**. Measured
against 3000 lines of output: 4k → 816 lines, 64k (default) and unlimited
→ all 3023.

Two things the implementation had to get right, neither obvious:

- **The read, not just the write, needed bounding.** Change-gating the
  write leaves a full-buffer copy happening on every model change.
  Capture is throttled to once per 2s per surface; otherwise raising the
  limit would move the cost from writing to reading rather than removing
  it.
- **"Limit" had a cliff.** The first version only read history when the
  budget exceeded the default, so 64k kept the visible screen (30 lines)
  while 65537 kept 3000. Fixed by always reading history and letting the
  limit bound it — a limit should say *how much is kept*, not switch
  capture modes.

Sessions written earlier today still carry scrollback inline; restore
prefers the file and falls back to the inline value, so the first upgrade
loses nothing.

Next for this feature: an XDG config file (so the setting is not
env-var-only) and a preferences window — adwaita-swift already binds
`PreferencesPage`/`SwitchRow`/`SpinRow`/`ComboRow`, so the UI needs no
shim, and `CMUX_SEARCH_URL`, `CMUX_TERM` and this limit give it three
real settings on day one.

8 suites, 83 assertions, 0 failed.

### Scrollback replay into workspaces nobody has opened yet (2026-07-21)

Reported after the feature landed: *"i had a split one at the right side
of the first tab and both horizontal ones had no content"*. The split
turned out to be a red herring — a split alone replays fine. What
actually decided it was **whether the workspace was selected at restore**.
The workspace holding the empty panes was a background one.

Root cause, in two layers:

1. **The text was thrown away.** A pane in an unselected workspace is
   never mapped, so its terminal never starts. The replay polled for ~10s
   and then *discarded* the pending text — so any workspace not opened
   within ten seconds of a restart came back empty forever, while its
   scrollback file still sat on disk holding the content.
2. **Keeping the text was not enough.** The obvious follow-up — keep it,
   and retry once whenever the view syncs — still failed, and the fix was
   verified as not working before it shipped. The sync runs *before* GTK
   has mapped the newly shown pane, so the single retry always missed.

Replay is now a **restartable poll**: each view sync starts a fresh
~10s chain for any surface still holding text (guarded by a `polling` set
so a burst of syncs cannot stack chains), and giving up ends the chain,
never the text.

One more trap found on the way: `ghostty_embed_surface_write_display`
returns success as soon as the *core surface* exists, which happens well
before the pane is mapped. The bytes are queued into a terminal that has
not started and are simply lost — a success the caller believes. Replay
therefore gates on `gtk_widget_get_mapped` first, which is the real
"there is a terminal here" signal.

Verified end to end, and the negative direction too: with the original
discard reinstated the new assertion fails (`expected '2', got '0'`), so
the test genuinely guards the regression rather than merely passing.
`session-persistence-smoke` now covers both split panes of a workspace
first opened 15s after the restart, plus a re-selection check that the
text is not replayed twice.

Note for later: only Ghostty panes capture and replay scrollback —
`ghosttyReadText` returns nil for VTE surfaces, so under the VTE backend
this feature is simply absent (not broken).

### The staircase, and output lost at close (2026-07-21)

User report with screenshot: after `ls`, close, reopen, the replayed
listing came back as a staircase — every line starting where the previous
one ended — and sometimes came back not at all. Two distinct bugs.

**The staircase: LF without CR.** `read_text` returns clipboard-shaped
text, rows joined with bare `\n`; `inject_output` hands those bytes to the
terminal parser, where LF means "down one row" and nothing else. macOS
never meets this bug because it replays through the pty, whose line
discipline (`ONLCR`) rewrites LF→CRLF on the way out — the trick it gets
for free by the route it takes. Bypassing the pty is what makes our path
simpler and safer; the CR is the bill for it. `replayPayload` now
normalizes LF→CRLF (collapsing CRLF first so it is idempotent; a lone CR
is left alone — in captured output that is column-0 movement the writer
meant).

**Output lost at close.** Terminal output is not a model change, so a
pane's text reached disk only on the 15s periodic pass — run `ls`, close
the window, reopen, and the pane misses its last seconds. Same shape as
the browser-navigation capture bug fixed on 07-20, now on the terminal
side. Fixed with a `close-request` hook on the window that runs one final
save while the terminals are still alive (an application-`shutdown` hook
would read every pane as already destroyed), with the scrollback read
throttle bypassed for that save only (`capture(force:)`) — being 2s stale
is fine when another save follows, and fatal when none does.

Two more findings from verifying it:

- **`xdotool windowclose` is not a close.** It calls `XDestroyWindow`,
  which never sends `WM_DELETE_WINDOW`, so GTK's `close-request` never
  fires and the hook looked broken while being merely untested. The A/B
  harness (and now the suite) sends a real WM_DELETE ClientMessage via a
  20-line C helper (`tests/helpers/wmdelete.c`) — the same close a window
  manager's ✕ performs.
- **`ScrollbackStore.write(nil)` deleted good files.** "Could not read"
  (shell not started, widget tearing down) was treated as "pane is
  empty", removing the very file that would have restored the pane. Now
  only a surface that genuinely reports text may retire its file.

Verified causally, not just green: A/B with the identical binary
(`CMUX_DISABLE_EXIT_SAVE=1` as the control arm), closing 1s after `ls` —
with the hook, output not yet on disk at close time was rescued (3/3
firings logged); without it, the run that had nothing on disk stayed
empty, which is precisely the reported bug. Suite: 8 suites green,
session-persistence now 25 assertions including the polite-close round
trip and a column-0 (un-staircased) check.

## 2026-07-21 — trailing `--json` leaked into the browser URL

`cmux browser open https://news.ycombinator.com --json` navigated to the
literal URL `https://news.ycombinator.com --json` — WebKit showed "Die
Adresse kann nicht angezeigt werden" and the flag was silently eaten.
Found live while dogfooding article summarization.

Root cause: global flags (`--json`, `--id-format`) are only parsed
*before* the command word; anything after lands in `commandArgs`, and
`browser open`/`goto` join their leftover args into the URL string with
spaces. The skill docs (`skills/cmux-browser/SKILL.md`) show trailing
`--json` as the canonical form, so this was a real usage path, not abuse.

Fix in `CLI/cmux.swift` (shared source, builds on both platforms):

- `runBrowserCommand` now strips `--json` and `--id-format <v>` from its
  args the same way it already stripped `--surface`, honoring the `--`
  terminator, so every browser subcommand accepts trailing output flags.
- `open`/`open-split`/`new` and `goto`/`navigate` reject any leftover
  `--…` token with "unknown flag" instead of joining it into the URL —
  a typo now errors instead of navigating somewhere broken.

Verified against the live instance: trailing `--json` returns JSON with a
clean URL, `--jsn` and `--snapshot-after-typo` error out client-side
(no split created), leading-flag form unchanged. Also confirmed
"multiple browser surfaces" disambiguation still works — the second
browser pane in the workspace was the human's, not a stray.

### The catch-up merge: 5657 commits, and upstream's CLI ported (2026-07-22)

The fork's `main` had drifted since the port began. The dry-run assessment
found the merge itself cheap — seven conflicting files across 5657
incoming commits, everything else disjoint — but one conflict hid the
real bill: `CLI/cmux.swift`, shared into the Linux build by symlink, had
grown upstream from one 14k-line file into **85 files / 62k lines**
importing four internal packages and a stack of Apple frameworks. The
user chose the full port over decoupling, and it landed the same night:
the complete upstream CLI now builds and runs on Linux, and all 8 suites
(88 assertions) pass with it driving our server.

What the port actually consisted of, roughly in effort order:

1. **Hunk resolution** (21 in cmux.swift). Upstream's rewritten socket
   client won wholesale — EINTR-safe writes, per-verb response timeouts.
   Our Linux verbs (`search`, `zoom-pane`) and navigation-barrier flags
   survive beside upstream's new dispatch. `--background` restored as an
   alias of `--focus false` (every suite and agent uses it).
2. **Package wiring.** CmuxFoundation, CmuxSettings, CMUXAgentLaunch,
   CmuxControlSocket into linux/Package.swift; swift-crypto replaces
   CryptoKit off-macOS (conditional dependency, macOS graph untouched).
3. **Mechanical guards** across ~60 files: `import Darwin` → Glibc,
   os/OSLog/Security/SQLite3 behind canImport, explicit CoreFoundation
   imports (macOS's Foundation re-exports it; corelibs doesn't).
4. **Compat layers**, one file per package: `Darwin.`-qualified syscall
   shims, OSAllocatedUnfairLock over NSLock, a no-op OSLog Logger that
   still type-checks `privacy:` interpolations, and
   `String(localized:defaultValue:)` returning the development string —
   corelibs has no String.LocalizationValue at all.
5. **Real ports, not stubs**: peer credentials via SO_PEERCRED +
   /proc/<pid>/stat ancestry walk (same security boundary as Darwin's
   LOCAL_PEERCRED + sysctl), process introspection via /proc,
   SecRandomCopyBytes → getentropy, kqueue/DispatchSource file- and
   process-watches → polling twins, and a Linux FileWatcher actor
   (mtime polling) so settings hot-reload still works.
6. **Server/ and Coordinator/ compile out** — those trees are the mac
   app's side of the socket; Linux has its own (ControlProtocol.swift).
   That also dropped the lone @Observable, dodging a Fedora toolchain
   quirk (libswiftObservation leaves swift::threading::fatal undefined;
   `--allow-shlib-undefined` matches what plain swiftc accepts).

Traps that cost a round each, worth remembering:

- **The pbxproj is the authority on what a shared target compiles.**
  `JSONCParser`, `RemoteRelayZshBootstrap` and five more live in
  `Sources/`, not `CLI/` — the Xcode CLI target compiles them in. And
  parsing the pbxproj with a 24-hex id regex silently missed the
  entries with 8-char ids; the "missing symbol" errors were the tell.
- **An unpinned transitive dependency broke a pinned one.**
  adwaita-swift references `meta` by branch; a fresh resolve picked up
  a meta where `blockUpdates` went internal, breaking the pinned
  adwaita-swift revision. The main tree never noticed — its cached
  checkout was old. linux/Package.resolved is committed from now on.
- **VTE-only builds had silently rotted** — scrollback code called
  ghostty* helpers unconditionally; always building CMUX_GHOSTTY=1 hid
  it. Honest no-op fallbacks restore the VTE build.

macOS is untouched: every change is behind canImport/os guards, in
Linux-only compat files, or under linux/. The macOS build itself cannot
be verified from this machine — noted for the next VM run.

### Browser profiles (2026-07-22)

roadmap/07, first feature built against the freshly merged upstream: the
CLI half (`browser profiles list/create/rename/clear/delete`, payloads,
slugs) already existed in the shared binary — the Linux side only had to
answer it. `BrowserProfiles.swift` keeps one `WebKitNetworkSession` per
profile (that sharing is what makes a profile one container), the
built-in default maps to WebKit's default session so pre-profile state
stays put, and the store/data live beside the session file so test
instances are isolated for free. Panes join a profile via
`browser open --profile <slug|id|name>` — a Linux-port extension flag
(macOS selects via the pane popover; agents need a flag), candidate for
upstreaming. Popups inherit the opener's session through `related-view`
and the assignment record follows. v3 snapshots carry `profile` per
browser surface; absent = default, old files decode unchanged.

Three findings, each worth its LESSONS weight:

- **The construct-only race, relearned.** The profile assignment was
  parked *after* `split()` returned — but mutating the tab layout can
  re-render and run the surface factory before `split()` returns, so
  every profiled pane silently landed in the default session. The
  adoption code had learned exactly this and documented it ("observed
  exactly that way"); `split()` now takes the same pre-mutation
  `prepare:` hook. Isolation testing is what caught it: the *other*
  pane seeing the cookie was the only assertion that failed honestly
  while four others passed by accident.
- **Session cookies don't persist — by design.** `document.cookie`
  without `max-age`/`expires` is a session cookie; no browser writes it
  to disk. The restart assertion failed against perfectly correct code
  until the fixture set `max-age`. Cookies *do* need
  `webkit_cookie_manager_set_persistent_storage` on a custom session
  (the data directory alone only covers storage/cache) — verified both
  ways against cookies.sqlite.
- **`clear`/`delete` require the profile's panes closed** (macOS clears
  live stores; our stricter rule keeps "cleared" meaning cleared) — and
  delete of the built-in default is refused, mirroring upstream.

Suite: browser-profile-smoke.sh, 14 assertions — CRUD + slug rules,
cookie isolation, same-profile sharing, popup inheritance, delete guard
rails, and the restart round trip (3 work panes + 1 default pane each
back in their own container, cookies intact).

Noticed while debugging, parked: after a session restore, `list-panes`
with no --workspace reports "Workspace not found" until a workspace is
explicitly selected — pre-existing selection-resolution quirk, suites
always pass --workspace.

### VTE scrollback parity (2026-07-22)

Scrollback persistence now works under both terminal backends. The
dispatch is backend-neutral (`SurfaceRegistry.scrollbackText` /
`writeDisplay` / `readyForReplay`): Ghostty surfaces keep the fork's
`inject_output` and map-gating; VTE surfaces capture the whole retained
buffer via `vte_terminal_get_text_range_format` (range from the vertical
adjustment's `lower` — read as the GtkScrollable interface *property*,
since CVte's view of GTK has no GtkScrollable cast type — to the cursor
row) and replay via `vte_terminal_feed`, VTE's exact analog of
inject_output: parsed as output, never handed to the shell. VTE
terminals are ready at creation, so the restartable-poll machinery just
succeeds on its first attempt there.

The suite initially reported the replay broken while it worked: the
marker had scrolled 200 lines up, and VTE's `read_text` was
viewport-only (a documented PARITY gap). Closing the gap —
`scrollback:true` now returns the full retained buffer on VTE too — made
the assertion honest and removed a real limitation in one move.

vte-scrollback-smoke.sh (CMUX_TERM=vte instance): capture beyond the
viewport, replay after restart, column-0 check, not-executed check.
The LF→CRLF normalization carried over untouched — it lives in the
backend-neutral `replayPayload`, exactly as hoped when the staircase
was fixed.

### Settings file + preferences window (2026-07-22)

The three env-var-only settings now persist. Storage is the same file
macOS uses — `~/.config/cmux/cmux.json` — under a `"linux"` object so the
schemas can never collide and one dotfiles repo serves both platforms.
Resolution order is **environment > file > default**, deliberately:
every suite and script depends on an explicit `CMUX_SCROLLBACK_LIMIT=0`
beating whatever the file says. The file is re-read mtime-gated on
access, so external edits (hand, dotfiles sync) apply without a watcher,
and the preferences window writes through the same type.

The window (Ctrl+comma / gear button) is raw libadwaita C —
adwaita-swift binds the preference rows but not `GtkScale`, and the
scrollback budget genuinely wants a slider. It got one: marks at
16 KB / 64 KB / 256 KB / 1 MB / 8 MB / All (a linear byte axis is
useless across three orders of magnitude; the slider moves across
presets). Off-preset values from a hand-edited file snap to the nearest
stop. Terminal backend is a ComboRow (Ghostty/VTE, "applies to the next
launch" — the Ghostty runtime initializes once); search URL an EntryRow
applying to the next search. Screenshot-verified under Xvfb.

settings-smoke.sh: file limit bounds capture (4096 → 4096-byte file),
backend=vte keeps Ghostty uninitialized, CMUX_TERM env beats the file,
window opens on Ctrl+comma, config file never clobbered by reads.

Note for CAdw work: interface types (GListModel) have no struct in
CAdw's view — pass what CAdw's own functions return directly instead of
casting through the system headers' names.

### Keyboard reachability: five commands a person could not press (2026-07-22)

CATCHUP item 5, the "what can a person actually reach" list:

- **Directional pane focus** (Ctrl+Shift+arrows) — nearest pane by real
  widget geometry (`gtk_widget_compute_bounds` against the window root;
  axis distance primary, cross-axis drift as tie-breaker ×2 so "left"
  never jumps diagonally past a straight neighbor). List order cannot
  express "the pane to the left" once splits nest. No-op under zoom.
- **surface.focus** (parity verb) — selects the workspace, raises the
  pane tab when the surface is a background tab, moves focus. The
  focus-grab itself rides the existing view-sync (one mutation path).
- **surface.trigger_flash** (parity verb + `cmux trigger-flash`) — a
  double opacity dip on the pane container; reads clearly on terminals
  and browsers without any CSS machinery.
- **Rename workspace** (Ctrl+Shift+E) — AdwAlertDialog with a prefilled
  entry, Enter activates Rename; same pinned-custom-title path as
  `workspace.rename`. NOT F2: the focused terminal legitimately consumes
  function keys, so an F2 window shortcut simply never fires —
  discovered by pressing it under Xvfb and watching nothing happen.
  `adw_dialog_set_focus` before present, or typing goes to the terminal
  behind the dialog.
- **Jump to unread** (Ctrl+Shift+U) + **Open folder as workspace**
  (Ctrl+Shift+O, GtkFileDialog folder picker).

All bound at the window level (`Window.keyboardShortcut`) — no chrome
buttons; these are muscle memory, not discoverable UI.

**The regression the suite caught for free:** `cmux notify` had silently
stopped working since the catch-up merge — upstream's CLI now sends
`notification.create_for_caller`, a method our server never implemented.
Every agent Stop/Notification hook was failing quietly. Implemented with
caller/preferred-workspace resolution + desktop delivery; the
jump-to-unread test was the tripwire. Protocol drift of exactly this
kind is worth a capabilities sweep against the merged CLI at some point.

ui-commands-smoke.sh: 8 assertions, all keyboard paths driven by real
xdotool keystrokes.

### promote.sh: the binary-promotion checkpoint, wrapped (2026-07-22)

Promotion used to be a hand-run ritual (verify on dev, announce, human
restarts). `linux/scripts/promote.sh` wraps it: build → optional suite
(`--test` refuses to promote a red build) → force a `session.save` (new
socket verb with final-save semantics, so scrollback is captured
unthrottled even though the stop is a SIGTERM, which never runs the
close-request exit save) → stop the target by environ match → start via
start.sh. Restore brings everything back; `claude --continue` resumes
the session.

Self-hosting guard: the script identifies the shell's own instance by
socket and refuses to promote the instance it lives in — tested both
ways (simulated inside-dev shell refused; this session's real shell
would be refused for daily). `--slot dev2` runs the identical code path
against a disposable instance, which is how the script itself was
verified end-to-end (marker survived the promote).

### The capabilities sweep: hunting quiet renames (2026-07-22)

The notify regression (create_for_caller) proved the class exists, so
the whole surface got swept: every v2 method the merged CLI can put on
the wire, diffed against every method the Linux server dispatches —
`linux/scripts/capabilities-sweep.py`, committed so every future merge
re-runs it.

Result: 212 sendable methods, 150 initially missing. Classified:

- **Quiet breaks of claimed features, now fixed (9):**
  `browser.devtools.toggle` (the `browser devtools` alias silently died
  while `browser inspect` still worked — aliased to the same handler),
  `notification.jump_to_unread` / `mark_read` / `dismiss` / `open`
  (CLI commands `jump-to-unread`, `mark-notification-read`,
  `dismiss-notification`, `open-notification` — the internals existed
  since the shortcut work; only the wire names were missing),
  `browser.zoom.set` (`browser zoom in|out|reset`, riding the existing
  zoom persistence), `window.current` + v1 `current_window`, and
  `settings.open` (`cmux settings open` → the preferences window).
- **Relief:** bare `cmux <dir>` sends `workspace.create` — the headline
  open-directory flow was never broken. `file.open`/`project.open` are
  macOS file/Xcode openers, honestly erroring.
- **Honestly missing, not renames (~140):** vm.*, remotes.*,
  workspace.group.*, workspace.remote.*, canvas.*, feed.*, auth.*,
  layout.*, screencast/trace/network route — macOS features the port
  has never claimed. The unknown-method error is the correct answer
  until each is built.

ui-commands-smoke grew the verb round trip (mark/open/dismiss, zoom,
devtools alias): 13 assertions.

### The sweep's blind spot: v1 verbs (2026-07-22)

Exercising the upstream `/cmux` skill against the port immediately hit
two commands the v2 sweep had declared clean: `list-windows` and
`reload-config` both speak **v1** — plain socket lines via
`sendV1Command`, a dimension the sweep never scanned. Fixed five:
`list_windows` (single window until the multi-window phase),
`reload_config` (invalidates the settings cache; honest reply notes that
ghostty config applies to new terminals only), `focus_window` (presents
the window), `refresh_surfaces` (OK — the Linux view sync is continuous,
nothing stale to rebuild), `notify_target_async` (alias of
notify_target). The remaining six v1 gaps are multi-window and macOS
test-harness internals, honestly erroring.

capabilities-sweep.py now scans both protocol generations. The lesson
generalizes: a coverage tool's blind spot looks exactly like a clean
report — the skill doubled as a test plan precisely because it walks
the surface a *user* walks.

### GAPS batch 1: tree, clear-history, last-pane (2026-07-22)

First pass over the new GAPS.md Now table, three S-effort verbs:

- **system.tree** — one-call topology (windows → workspaces → panes →
  surfaces with type/title/url) plus active and caller paths. The CLI's
  own tree renderer consumed the payload unchanged, markers and all —
  the payload shape was read from the CLI first, not guessed.
- **surface.clear_history** — one escape serves both backends: ED 3
  (CSI 3 J) fed as terminal *output* through the shared writeDisplay
  path erases scrollback and only scrollback. No per-backend API needed.
- **pane.last** — tmux last-pane, toggle semantics. History is fed by
  the GTK focus-enter funnel; the subtlety worth remembering: the note
  must happen BEFORE the handler's no-change guard, because verb-driven
  focus updates the model first and the GTK echo then hits the guard —
  the early return was starving the history of exactly those entries.

The restore-selection quirk did NOT reproduce on the current binary
(four attempts, both selection shapes) — moved to a watch note in
GAPS.md rather than fixing ghosts.

ui-commands-smoke: 19 assertions.

### GAPS batch 2: tab.action (2026-07-22)

`cmux tab-action` / `rename-tab` work now — the last S row of the Now
table. Supported keys mirror macOS's names: rename/clear_name pin a
per-surface title (a `PaneTabs.customTitles` store with precedence over
OSC/URL titles, persisted as `SurfaceSnapshot.title`, cleaned on
unregister), close_left/close_right/close_others walk the pane's surface
list through the existing close path, new_terminal_right and
new_browser_right reuse the popup-adoption `addingTab` insertion, and
reload goes through a registry helper because only CWebKit-bound files
may touch WebKit types (the module-boundary rule held: ControlProtocol
cannot even name WebKitWebView). Unsupported keys (duplicate, pin,
mark_read, move/detach, full-width) error with macOS's shape.

ui-commands-smoke: 22 assertions.

### GAPS batch 3: browser.highlight, and a shared-CLI collision (2026-07-22)

The last S row hid two findings. First, three of its four methods
(addscript/addstyle/addinitscript) are no longer sent by the merged CLI
at all — rows retired, not implemented; tracking follows the wire, not
old lists. Second, `browser highlight` was broken on BOTH platforms by
the merge: our find-bar work had aliased `highlight` onto the
find-in-page block, and upstream's dedicated element-highlight block sat
below it as dead code. The union merge preserved both, ours matched
first. Dropping the alias un-shadowed upstream's subcommand; the server
side is a fifteen-line entry in the existing selector-verb envelope (2s
outline), which contributed the retry and not-found diagnostics for
free. UPSTREAM.md §4c flags the CLI fix for the next upstream PR.

### GAPS batch 4: surface.move + surface.reorder (2026-07-22)

The `/cmux` skill's fast-start verbs. Both are pure model mutations —
`reorderingTab` and `addingTab(toPane:at:)` in the layout tree — because
the pane-tab reconciliation already does all the widget work: it closes
the page on the source strip (isReconciling guards the surface), and
unparent-appends the SAME container on the target strip. That reuse is
why a cross-workspace move keeps the terminal running: the suite sends a
marker, moves the pane to another workspace, selects it, and reads the
marker back through the same shell process. Position resolution
(index/before/after) is shared between the two verbs and computed
against the list without the moving surface (standard move semantics).
Moving the last surface out of a workspace closes it — after the insert
has safely landed.

One suite lesson re-learned: "poll, don't sleep" — the cross-workspace
assertion flaked once at a fixed 3s under full-suite load; the
reparented surface needs a map+draw cycle before read-screen sees it.

### GAPS batch 5: pane swap/resize/break/join — and two crashes worth their scars (2026-07-22)

The four tmux-compat pane verbs. swap exchanges two panes' CONTENTS
(identities and divider geometry stay — the reconciliation reparents the
tabs); resize walks the pane's widget ancestry to the nearest paned of
the matching orientation and shifts its divider (amounts are cells,
≈10px/18px); break removes the surface into a new workspace (refusing
tmux-style when it is already alone); join is surface.move in disguise
and delegates to it.

What the debugging bought, beyond the verbs:

- **Registry refs were imaginary.** `g_object_ref` on a FLOATING widget
  does not take ownership — the first parent's ref_sink consumes the
  floating ref, so the registry's "strong ref" never existed. The tell:
  detaching a moved pane from its GtkPaned destroyed it instantly
  (parent held the only real ref) and killed the shell ("pty fd
  closed"). retain() is ref_sink now.
- **Raw gtk_widget_unparent out of a GtkPaned is a delayed bomb** — the
  paned's internal child pointer survives, and destroying the paned
  later disposes the "removed" child anyway. detachWidget uses the
  proper per-parent removal, and deliberately does NOT touch AdwTabView
  children (ripping a page's child out segfaults the later close_page —
  the second crash of the night).
- **The window's focus ref can be a subtree's last ref.** Destroying the
  old skeleton then defers the paned's dispose to the next focus change,
  which runs MID-focus-iteration and segfaults deep in
  gtk_widget_focus_move (backtrace: gtk_window_root_set_focus →
  g_object_unref → gtk_paned_dispose). The sync now points window focus
  elsewhere before gtk_stack_remove. This is the GTK-reparenting trap
  family's third documented member.
- **Known limitation, precisely characterized:** relocating a
  never-tabbed Ghostty pane respawns its shell (cwd survives; scrollback
  and running processes do not). An extra ref keeps the old shell but
  leaks its io thread — worse. Tabbed panes relocate safely. Tracked in
  GAPS, belongs to roadmap/05.
- **debug.surfaces** (the doctor verb, at the user's suggestion): one
  line per surface — backend, parent type, realized/mapped, container
  refcount, readable. Every field is a probe some debugging round had
  hand-instrumented; extend it rather than re-instrumenting. Candidate
  seed for a future `cmux doctor` suite.

ui-commands-smoke: 35 assertions.

### The harness batch: run.sh, freshness, flake hunter, assertion ledger (2026-07-22)

The four S-items from the harness roadmap (linux/tests/README.md), cut
ahead of the remaining parity rows because every later batch runs
through this tooling. Interactivity was explicitly deferred — flags
only, so agents and CI can never hang on a prompt.

- **`run.sh`** is the front door: the gate, `--list` (rendered from
  suites.tsv), single suites with `-smoke` optional, `--keep`,
  `--build` (CMUX_GHOSTTY=1), and the flake hunter.
- **Freshness preflight**: suites test `.build/debug/` binaries as-is,
  so a forgotten build silently tests yesterday's code — the class of
  lie no assertion can catch. `lib.sh` warns per run, the gate checks
  once up front and suppresses the per-suite copies
  (CMUX_TEST_NO_FRESHNESS_WARN). `find -L` follows the CmuxCLI/CLI
  symlink so shared-CLI edits count. Warn, never fail: deliberately
  testing an old binary (a bisect) stays legitimate.
- **Flake hunter**: `--repeat N` / `--until-fail [--max N]` on one
  suite, per-iteration tally + duration, full log of every red
  iteration kept in /tmp/cmux-flakehunt/. The night before, "is this a
  flake or a regression" cost hand-re-runs; now it is one flag.
- **Assertion-count ledger** (suites.tsv): the gate FAILS a suite whose
  executed count drops below its ledger row — an early exit that skips
  half a file can no longer read as green (same class as macOS's
  "Executed 0 tests" unwired-test trap). Counts update in the same
  commit as intentional changes, so shrinkage is visible in diffs.
  Suites with skips are waived: a skip collapses whole assertion
  blocks, so the count is only meaningful on skip-free runs. Per-suite
  durations print in the gate as a side effect.

The batch's own shakedown produced three findings, two of them caught
by the new tooling itself:

- **Freshness false positive, fixed:** per-binary comparison cries wolf
  — SwiftPM legitimately skips relinking a product a change doesn't
  reach (a CmuxAdw edit never relinks the CLI), so the CLI binary
  looked permanently stale. Compare sources against the NEWEST binary
  only: its mtime is "when the last build ran".
- **The merged CLI prints legacy-alias notices** ("'new-workspace' is
  now an alias…") into captured output; `cx()` sets CMUX_QUIET=1 now.
- **Poll for completeness, not first evidence.** Converting the vte
  capture leg to poll-with-forced-saves (`force_save` in lib.sh — raw
  v2 session.save, promote.sh's call) first broke the suite
  DETERMINISTICALLY: breaking when the marker appeared saved a
  mid-`seq` snapshot, and the staircase assertion failed on the
  missing tail. The flake hunter caught it in one command (4/4 red at
  9s where ~60s was normal — the duration column alone was
  diagnostic). Poll condition = marker AND seq's last line; the suite
  ended both robust and ~4× faster (13s).

**The gate-flake hunt the batch turned into.** Three consecutive full
gates went red in the restart-replay family while every suite was
green in isolation — first vte-scrollback (3 red), then again (2 red),
then bisecting the gate into halves MOVED the red to
session-persistence (22/3). That movement was the tell: not a culprit
suite, but a nondeterministic class. Two harness fixes made it
diagnosable: run-all now keeps every suite's FULL output under
/tmp/cmux-gate-logs/ (the summary filter was discarding the failure
diagnostics), and the bg-split leg's instrumentation line printed
"(files holding the marker before restart: 1)" — proving the loss was
CAPTURE-side: the timed save ran before the second pane's output
landed, so one pane's scrollback file never held the marker and the
replay assertion blamed the restart. The cure across every capture
point in both suites: **verify state, don't schedule it** — poll the
scrollback files for the marker (forcing saves while polling) BEFORE
killing the instance, and never trust a sleep to mean "captured".

Then the verification polls themselves kept flaking, and the kept-log
diagnostics (empty scrollback dir + healthy `debug.surfaces` right
after three forced saves) finally named the saboteur: a **leaked
scratch instance from the previous night's batch-5 work** (`swptest`,
session in /tmp) was still alive — and because
`ScrollbackStore.directory` is `dirname(sessionPath)/scrollback`,
every `/tmp`-session instance SHARES one directory and
`prune(keeping:)` runs on every save. The leaked instance's 15s timer
deleted the suites' capture files whenever it fired inside a capture
window — which suite went red depended on whose window it hit: the
whole "moving red" (vte → session-persistence → settings, capture-side,
sometimes "none bytes") was one process. Three durable outcomes: the
product fix (per-session scrollback dir) is a GAPS Now row; lib.sh
pre-flight now WARNS about any foreign /tmp-session cmux-adw
(`warn_if_foreign_tmp_instance`); and suites stamp a capture epoch
(`mark_capture_epoch` / `fresh_marker_files`) so only this run's files
count — including the exit-save leg, which could false-PASS on a stale
file. The operational lesson is older than the code: **clean up your
scratch instances** — INSIDE-CMUX already said so, and this is what a
day of ignoring it costs. Also on the way: `v2()` promoted from
ui-commands into lib.sh (shared raw-JSON sender with a timeout), and
pane-zoom/browser-profile turned out to share PAGE_PORT 8418 — and
therefore an X display — a latent --keep collision now split.

Verified: freshness logic four-case tested in isolation (stale / fresh
/ missing / suppressed); flake hunter proven on a real red (4/4 with
kept logs) and a real green (4/4 at stable duration); full gate green
after the capture-verification hardening; ledger seeded from a live
gate and its drop-detection proven by inflating one row.

### Per-session scrollback directory (2026-07-22)

The product half of the saboteur incident: `ScrollbackStore.directory`
was `dirname(sessionPath)/scrollback`, so any two instances whose
sessions shared a directory also shared — and cross-pruned — their
scrollback files. Now it is `<session-stem>-scrollback/` beside the
session file (`session-linux-scrollback/` for the daily,
`cmux-<suffix>-session-scrollback/` per suite). `read(for:)` keeps a
read-only fallback to the legacy shared dir so the first restart after
the upgrade still replays; it is never written or pruned, and
vte-scrollback-smoke grew a permanent upgrade-simulation leg (files
relocated to the legacy path must still replay — delete that leg
together with the fallback). lib.sh exports SBDIR so suites stop
hand-deriving the path: if the app regressed to the shared dir, every
capture assertion would go red on its own.

### surface.respawn: VTE in place, ghostty refused honestly (2026-07-22)

`cmux respawn-pane` (and the tmux-compat `respawn-pane -k`, which
claude-teams teammates use). The CLI sends `surface.respawn` with a
shell-line `command` (default `exec ${SHELL:-/bin/sh} -l`), optional
`working_directory`.

VTE panes respawn IN PLACE: the same VteTerminal gets a fresh
`vte_terminal_spawn_async` — so scrollback survives — and the old
child is killed by pid rather than trusting the pty-close SIGHUP to
reach a shell that may ignore it. The pid comes from VTE's spawn
callback (a `SpawnPidBox` carries the surface id through the C
callback), recorded at first spawn and at every respawn.

Ghostty panes refuse with `unavailable` naming the reason: the shim
owns their spawn, and respawn there belongs to the roadmap/05 shim
work together with live config reload. ui-commands pins its instance
to `CMUX_TERM=ghostty` (it always ran ghostty via the user config —
now the refusal assertion doesn't depend on that config) and asserts
the refusal; vte-scrollback grew a three-assertion respawn leg
(command runs, old pid dead, scrollback survives). Live-verified on a
scratch instance first: custom command, default command, and the old
shell's pid confirmed dead.

### Eager background spawn: the realize half, and where the rest lives (2026-07-22)

The sync now force-realizes hidden ghostty subtrees
(`realizeHiddenGhosttys`). Two things the experiment established, both
worth their ink:

- `gtk_widget_realize` realizes ANCESTORS, never children — and the
  shim's lazy init hooks the GLArea's own realize, several levels below
  the registered bin. The walk must recurse. After it, every surface in
  a never-shown workspace reports realized=true mapped=false in
  `debug.surfaces` (the doctor verb earning its keep again).
- Realized is NOT running: the shim initializes "when the widget's
  GLArea is first realized AND SIZED" (lib_gtk_embed.zig), and GtkStack
  never allocates hidden children, so the size half never arrives and
  the shell still waits for first selection. Forcing allocation of
  unmapped widgets from outside layout would be fighting GTK; the
  correct remainder is shim-side eager PTY sizing (spawn with a default
  80×24 grid when unallocated, or an explicit ensure_started API) —
  exactly the "realize-offscreen strategy or eager PTY sizing" the
  increment-4 note predicted. GAPS carries the diagnosis; the realize
  half stays because the shim increment needs it anyway.

The eager-realize pass fronts the GL-context cost of hidden panes
(bounded — first show would have paid it), renderers stay dormant
until map.

### Ghostty shim increment 3: respawn, eager spawn, live reload (2026-07-22)

The three GAPS rows that converged on the shim, done as one increment
(GHOSTTY-SHIM.md has the C API). The macOS reading paid off twice:

- **macOS does NOT respawn in place.** `respawnTerminalSurface` tears
  the surface down and builds a replacement with the same panel id,
  replaying scrollback via file+env. Mirrored exactly: pending-command
  handoff (registry) → nonce-forced rebuild (respawnNonce in the model,
  part of the shape signature) → factory mounts the replacement via
  `new_with_command` → in-memory replay (the disk file gets overwritten
  by the replacement's own capture). cwd carries over via OSC 7. VTE
  keeps its cheaper in-place respawn.
- **Eager spawn was one export away.** `ensure_started` initializes a
  realized-but-never-allocated surface at a stand-in size. Agents can
  now drive panes in never-shown workspaces (the CATCHUP item-1 gap,
  open since increment 4's backlog).
- **Live config reload is one performAction.** ghostty's own
  config-change propagation does the per-surface work.

The debugging ledger, each with a permanent artifact:

- `surface.list` listed only each pane's SELECTED surface, so the
  shared CLI's surface resolution failed for background tabs
  ("Surface ref not found") — every workspace-scoped CLI command was
  affected, not just respawn. Now `allSurfaces`. Found by bisecting a
  suite red down through batch-5's swap into a cross-workspace-move +
  tab combination.
- PaneTabs reconcile keyed pages by surface id, so a respawned surface
  (same id, new container) kept its STALE page and the replacement
  never mounted. Reconcile now closes a page whose child differs from
  the registry's container.
- The same-sync GL-init miss (see GHOSTTY-SHIM.md increment 3) — the
  respawn verb schedules settled main-loop passes; without them the
  replacement in an unmapped workspace waited for the next unrelated
  model change.
- `readyForReplay` gated ghostty on MAPPED — correct before eager
  spawn (map was when the terminal came to exist), wrong after.
  Readable (core exists) is the honest signal now.
- ui-commands grew the increment section (respawn + replay + eager +
  live reload, 39 assertions); the refusal assertion it replaces died
  young, as it should.

### The docs crawl: dogfooding the browser stack on the product's own manual (2026-07-22)

To understand how cmux concepts are *meant* (user request), the port
crawled `https://cmux.com/docs/*` through its own browser verbs — not a
headless agent, a visible pane in a background workspace of the daily
instance. One surface, 21 navigations (`goto` → `wait --load-state
complete` → `get text body`), 20 pages, **zero verb failures** — the
navigation-barrier and CLI-transfer fixes from the pocketyoga cycle
held on a second real site. Two observations, neither a defect: the
site locale-redirected to `/de/` (WebKitGTK faithfully sends the host's
Accept-Language — crawl pinned `/en/` for canonical terms), and a
locale-prefixed nav initially hid links from a too-narrow selector.

Yield: `CONCEPTS.md` (the distillation), five new GAPS rows (OSC
777/99 verify, agent-native session resume, shortcut rebinding,
keyboard batch, TextBox), concept annotations on the Later families,
and one bug found by the parallel UX survey (pane-tab drag desync →
GAPS Now). The headline discovery: the macOS feature surface is
substantially larger than the sweep's method inventory suggested —
right sidebar (Vault/Dock/files), canvas layout, diff/markdown
viewers, status lanes, workspace templates, agent resume — all now
recorded with intent, not just method names.

### browser.console.show: the JS console, and CLI shadowing bug #2 (2026-07-22)

The GAPS-Now row, resolved with the macOS survey as the spec: macOS
builds no console UI (it flips WebKit's inspector to the Console tab
via private selectors), and WebKitGTK offers no public flip — the
inspector widget is not even a WebKitWebView, so nothing can script the
frontend. The Linux contract is therefore: the DevTools pane for the
target exists and is focused. Deliberately better than `browser.inspect`
in one respect: repeat calls focus the existing pane instead of
stacking splits. Bound to Ctrl+Shift+J (not macOS's Alt+Cmd+C:
Ctrl+Shift+C is terminal copy, Ctrl+Shift+J is Linux browser muscle
memory) through the same handler as the verb.

The debugging story is the valuable part. The server-side reuse logic
tested broken through the CLI — second call split again — yet worked
perfectly via a raw socket call. strace on the CLI showed why:
`browser devtools console` was sending `browser.inspect`. Our sweep-day
`devtools` alias on the `browser inspect` block shadowed upstream's
dedicated devtools block 450 lines below (toggle/console dispatch),
exactly the §4c highlight pattern — the second instance of that class
in two days (UPSTREAM.md §4d; the fix un-shadows macOS too). Also
resurfaced in passing: the list-panes-after-restore watch-list quirk
(conditions recorded in GAPS).

ui-commands-smoke grew three assertions (creates once / focuses
thereafter / verb answers OK): 42 in the suite.

### Claude Code agent teams runs on the Linux port (2026-07-22, late)

The kb prediction ("nearly free") held. The staged probe:

1. **Zero-cost shim probe** — `cmux claude-teams --version` proved the
   wrapper + shim write work on Linux; driving `cmux __tmux-compat`
   directly from a pane found the mutating verbs (split-window,
   new-window) already working and everything else failing on ONE
   missing verb: `surface.current`. Implemented in macOS's wire shape;
   full round trip green (list-panes/send-keys/capture-pane/kill-pane).
2. **The real run then failed differently** — Claude's harness died
   with "Could not determine current tmux pane/window". A traced shim
   showed the env was `default,0,0` / `%1`: the launcher builds the
   shim's TMUX identity from `system.identify`'s `focused` block, and
   the port's identify was flat — no focused block at all. Added in
   macOS's exact envelope (additive; flat fields kept).
3. **Second real run: complete lifecycle in ~30s.** Teammate spawned as
   a native split five seconds after launch, both panes carrying live
   OSC mission titles ("⠐ Spawn teammate…" / "⠐ Run shell command…"),
   marker echoed, lead captured it via capture-pane, kill-pane closed
   the split, lead reported success and idled.

Traps recorded: (a) the launcher owns `~/.cmuxterm/claude-teams-bin/` —
hand-editing the shim there breaks the next launch with a Cocoa
file-exists error; delete the dir and let it regenerate. (b) The
`--dangerously-skip-permissions` confirmation dialog must be answered
in-pane before anything happens — a headless driver has to send "2\n".

`tmux-compat-smoke.sh` (5 assertions) pins both server contracts and
the in-pane round trip, Claude-free. 13 suites, 163 assertions green.

### The UX batch: five decisions in one pass (2026-07-23)

The UX-PARITY decision queue, approved per recommendation and landed
together — every piece screenshot-verified under Xvfb before commit:

- **Header diet** — 14 persistent buttons → 4 (sidebar, split×2,
  browser) + a GNOME primary menu owning find/zoom/devtools/console/
  rename/open-folder/close-pane/preferences *with their accelerators*
  (adwaita-swift MenuButton registers them; GTK localizes the shortcut
  labels in the popover for free — "Umschalt+Strg+F" on a German
  system). Workspace/pane stepping went keyboard-only, re-bound at
  window level since their buttons had carried the bindings.
- **Omnibar** — back/forward/reload cluster + trailing profile button.
  The profile popover lists profiles (pane's own marked) and picking
  one opens the same page as a new split in that container —
  `network-session` is construct-only, so in-place switching cannot
  exist on WebKitGTK; routed through the same v2BrowserOpenSplit path
  as `browser open --profile` (shared-behavior rule).
- **Attention tiers** — macOS's one-accent three-tier language on the
  GNOME accent: flash ring (tier 1, double blink ~0.9s) and persistent
  unread pane ring (tier 2) as CSS outlines from one app-level
  provider (`AttentionStyle`); the sidebar dot stays tier 3 until the
  rich-row work. Tier 2 syncs from the scene body (the saveIfChanged
  idiom) — widget-class writes only, so every notification mutation
  path is covered by one line. Restyling the flash also fixed a latent
  use-after-free: the opacity version captured the widget pointer
  across its timers; the ring re-resolves the registry every tick.
- **Debug button** behind `CMUX_DEBUG_UI=1`.
- **Suppression contract** — all three documented rules (workspace
  active / window focused / panel open) in ONE decision path,
  `DesktopNotifier.deliver`, with outcome breadcrumbs (`cmux: desktop
  notify sent|suppressed(reason)`) replacing three drift-prone inline
  copies of rule one. ui-commands asserts the breadcrumb exists.

Localization note: the port's user-facing strings remain bare English
by existing convention (no i18n infra on Linux yet); the menu's
shortcut labels are the exception GTK localizes itself.

### Unfocused-split dimming, and the attention system becomes assertable (2026-07-23)

macOS's `showsInactiveOverlay: isSplit && !isFocused`, as a fourth CSS
class: unfocused panes of a split fade to 0.78 opacity, synced in the
same scene-body pass as the rings. The enabling change: `debug.surfaces`
now reports each container's `css_classes`, so the whole attention
language — dim, unread ring, flash — is suite-assertable instead of
screenshot-only. ui-commands grew four assertions (dim present on the
unfocused pane, absent on the focused one, swaps on focus move, bell
adds the unread ring).

Test-harness lesson recorded the hard way: the new block switched
workspace selection to test the swap, and the downstream respawn-replay
assertion went red — its target's workspace must stay selected because
an unmapped pane keeps its replay *pending* by design (the scrollback
lesson resurfacing as test-ordering coupling). Suite blocks that change
selection must capture and restore the incoming selection.

### The corp-network accident: goto's timeout left the load running (2026-07-23)

The dev box joined a corporate network and browser-navigation-smoke went
red: its "unreachable" fixture address (10.255.255.1) is routable 10/8
space there, and a real host answered in 227ms. Hardening the test with
a local tarpit (accepts the TCP connection, never sends a byte) exposed
a genuine barrier hole the instant-failing no-route path had hidden:
**on timeout the barrier reported failure but never stopped the load.**
The provisional navigation kept running — able to commit minutes later
and yank the pane to a page the caller was told it never reached — and
its hanging context answered evals with an empty document ('undefined'
where the previous page's marker should be). Fix: the timeout branch
now calls `webkit_web_view_stop_loading` before responding; the tarpit
test is deterministic on any network, and the failed-navigation
assertions went red→green across the fix in this session's runs.

Transferable lesson: "reserved" addresses are only unreachable on the
networks you tested from; a tarpit you own beats an address you assume.
macOS's own barrier may share the hole — UPSTREAM.md §4e.

### scratch.sh — the ad-hoc instances get their own wrapper (2026-07-23)

The human's catch: "didn't we have a wrapper for xvfb?" — the SUITES do
(lib.sh start_xvfb, per-suite displays :90-:139); ad-hoc probes did
not, and every scratch instance this week was hand-rolled onto a
hardcoded :93 — which put a screenshot instance on a running gate's
display and produced a false-red (2 phantom browser-navigation
failures). `linux/scripts/scratch.sh` now owns the ad-hoc case:
start/env/shot/stop/list, a free display strictly in :140-:159,
isolated app ids killed only by env match, sessions under
~/.local/state/cmux/scratch/<tag>/ (never /tmp). Verified through the
full lifecycle. Rule of thumb now written in INSIDE-CMUX: suites use
lib.sh, ad-hoc uses scratch.sh, nobody types `Xvfb` by hand.

### Tab drag-reorder wired, and the harness goes hermetic (2026-07-23)

The GAPS-Now desync: AdwTabBar accepted the drag visually and the next
reconcile silently reverted it — no `page-reordered` handler existed.
Wired now, through the same mutation path as `surface.reorder`
(shared-behavior rule), with the reconcile's own `reorder_page` wrapped
in `isReconciling` because programmatic reorders emit the same signal.
The suite drives a REAL pointer drag (gesture-not-registering is a
skip; a registered drag the model ignores is a red).

The drag test earned its keep before it ever passed: its screenshot
probe caught a **Ghostty config-error dialog** ("theme Adwaita-Dark not
found" — from the developer's real ~/.config/ghostty) stacked over the
window at the origin, eating every pointer event. Key-driven tests
never noticed: `xdotool key --window` targets the window directly and
sails past the dialog. Fix: `start_instance` now defaults to a hermetic
`XDG_CONFIG_HOME` (INSTANCE_ENV still overrides — settings-smoke keeps
its own fixture), and scratch.sh isolates the same way. Suites no
longer depend on whatever lives in the developer's dotfiles.

Cross-pane tab drag (macOS supports it) remains unwired — UX-PARITY
tracks it; moves stay verb-only.

### The wiring atlas + a live viewer in our own browser (2026-07-23)

Comprehensive component-level docs of the port, as mermaid graphs that
read from the code — `docs/linux-port/wiring/` (9 pages, ~30 diagrams:
topology/sockets, the claude-teams shim, control protocol, surface
lifecycle, attention pipeline, session+scrollback, browser stack,
build→promote). Sibling to MENTAL-MODEL (that is *what cmux is*; this is
*how our port is wired inside*).

The viewer is the point as much as the docs: `wiring/viewer.html` +
`linux/scripts/wiring-serve.sh` render markdown+inline-mermaid in a cmux
browser pane, **live-reloading** on `.md` edits — the human-AI loop the
human asked for (agent edits a diagram, human watches it change,
comments, iterate). It reuses cmux's OWN vendored mermaid.min.js /
marked.min.js (`Resources/markdown-viewer/`) served from the repo root,
so no CDN — robust on the corp network. Assessed palma's viewers first:
its milkdown editor bundle is self-contained (0 CDN refs, inline mermaid
+ visual canvas) but coupled to palma's server API; its plain viewer
needs CDN. A thin own-viewer beat reverse-engineering either.

Verified through the browser verbs: all 9 pages render every mermaid
block to an SVG (1/1…4/4, zero syntax errors), driven and screenshotted
via `cmux browser eval/screenshot` on a background workspace. Two bugs
found and fixed in the loop: the viewer read `location.hash` only at
load (no hashchange listener — nav-clicks worked, URL/back-forward
didn't), and same-fragment `browser goto` does not reload the document
(cache-bust query per doc forces a real reload — worth remembering for
any future browser-driven verification).

Note: `markdown.open` is still unimplemented on Linux (macOS-only, GAPS
Later) — implementing it natively would turn this into a first-class
cmux markdown panel with the same vendored assets. Good future board
item; the browser-pane viewer covers the need today.

### The parity dashboard + an automated macOS-surface survey (2026-07-23)

Answering "how do we track drift against a macOS that keeps moving?" —
the user's call was the heaviest option: a roll-up board AND automated
discovery. Two deliverables:

1. **`macos-surface-survey.py`** — the app-side twin of
   capabilities-sweep.py. The sweep catches new CLI *verbs*; this catches
   new macOS *app* surface — the enablement is that since the catch-up
   merge the macOS Sources/ live in this tree, so it extracts the
   enumerable sets (the 125-case `Action` command registry, 11
   `PanelType`s, 18 settings sections) and diffs them against a reviewed
   `macos-surface-ledger.json`. A future merge that adds a command shows
   it as `NEW (triage)`; `--check` exits nonzero to gate. Each extractor
   asserts a sane minimum so a shape change fails loudly instead of
   faking "no drift". Proven: dropping a ledger entry flags it NEW.
   Seeded coverage: commands 40 done / 27 gap / 58 later (32%), panels
   2/11, settings 1/18 done.
2. **PARITY-DASHBOARD.md** — the board of boards: a coverage mermaid
   diagram, the discovery cadence (both tripwires after every merge →
   GAPS), and links to the six single-responsibility ledgers. Explicitly
   NOT a new backlog — an index. Live-viewable as page ⓪ of the wiring
   atlas (the viewer resolves the `../` path), verified rendering through
   the browser verbs.

Design stance recorded: keep the focused ledgers (each one update
trigger), don't merge into one "source of truth" doc (rot). The tools
are the live truth; the dashboard is the human view; one-shot surveys
(UX, docs crawl) complement but don't replace the repeatable tripwires.

### Parallel-dogfood harness — testbed proven (2026-07-23)

Designed and rehearsed a harness for running several agents on DISJOINT
work packages at once, to dogfood the claude-teams feature on real work.
The realization: every hard primitive already existed this week — git
worktree isolation, scratch.sh (per-agent cmux instance), browser
profiles (per-agent WebKit container), claude-teams (teammates as
splits). The harness is orchestration over them, not new invention.

Safety property: STATIC scope-disjointness. Each package declares the
files it may touch; `pkg-harness.sh check` refuses to dispatch on
overlap (guard at dispatch time, not merge time), and `collect` asserts
each branch changed only in-scope files. Disjoint branches merge
conflict-free by construction, integrated through a LOCAL BARE repo so
the human's checkout + origin are never touched until deliberate promote.

Full rehearsal on a synthetic port-shaped testbed, every step green
(PARALLEL-DOGFOOD.md): 3 disjoint packages init→add→check→simulate→
collect(scope-compliant)→integrate(clean 3-way merge via bare repo); the
NEGATIVE case (a 4th package overlapping a scope) was refused by check
(exit 1); verify-runtime gave two agents distinct sockets+displays
(:140/:141) + distinct profiles, no collision; teardown left nothing
behind. Also answers the user's questions directly: worktrees yes (git
layer), own browser profiles per agent yes (proven), local bare repo yes
(the integration point + testbed).

Tooling: linux/scripts/pkg-harness.sh (init/add/check/simulate/list/
collect/integrate/verify-runtime/teardown) + pkg-report-template.md.
Next: run it for real with claude-teams teammates on a disjoint cluster
(browser / keyboard / teams-siblings / sidebar-ui), integrator reviews,
human promotes. A `parallel-dogfood` skill can encode the protocol once
the real run confirms the flow.

### ADR workflow: decisions become trackable + reviewable (2026-07-23)

Decisions were captured but scattered (UX-PARITY's decisions list,
roadmap/ docs, PROGRESS prose, commit bodies). Added a proper ADR log —
`docs/linux-port/adr/` — numbered records with a Proposed→Accepted→
Superseded lifecycle, a template, and an index (adr/README.md). ADRs hold
the decision + rationale + alternatives; GAPS holds backlog, PROGRESS
evidence, roadmap detailed design. Seeded with the parallel-dogfood
harness (0001) plus five backfilled load-bearing decisions:
interaction-parity-sacred (0002), out-of-band scrollback (0003),
DevTools-as-pane (0004), focused-ledgers-and-discovery-cadence (0005),
ghostty-embed-strategy (0006, kept "open review" to demonstrate the log
tracks not-fully-settled decisions too). Next: run the first real
parallel-dogfood batch (browser + teams-siblings).

### Build-isolation for parallel code packages — solved (2026-07-23)

The blocker for real parallel code batches: a fresh worktree has no
ghostty shim and no Swift .build, so a naive code package rebuilds the
world (minutes) per worktree. Solved by sharing what's identical across
worktrees on the same commit:
  - shim: symlink <wt>/ghostty/zig-out → the main checkout's zig-out
    (no per-worktree zig build);
  - .build: btrfs REFLINK copy (cp --reflink=auto, copy-on-write) — the
    worktree's build writes break extent sharing, so main's .build is
    never touched.
Measured: seed 0.9s, first incremental build 29s (vs minutes
from-scratch), worktree binary independent and linking the shared shim
(ldd → ~/cmux/ghostty/zig-out/lib/libghostty-gtk.so). Baked into
`pkg-harness.sh add --build`; tests/CLI packages skip it (they drive the
main binary via scratch.sh). Also fixed the harness base ref: init now
records the --from repo's current branch (so a real batch forks from
linux-port, not a stale main). ADR-0001 consequences updated: build
isolation resolved. Ready for the first real batch when there's time to
watch it.

### Parallel-dogfood batch 1 — two teammates, real work, integrated (2026-07-23)

First REAL run of the parallel-dogfood harness (ADR-0001): two
claude-teams teammates as native splits, each on a disjoint package in
its own worktree, integrated by this session as the integrator.

- **browser (code):** ephemeral "leave-no-trace" browser panes via a
  reserved virtual profile "ephemeral" — `browser open --profile
  ephemeral` mints a fresh `webkit_network_session_new_ephemeral()` per
  pane (no cookies/cache/storage on disk, dies with the pane), with
  reserved-name guards on create/rename/delete/clear and the
  construct-only-session ownership handled (g_object_unref the
  construction ref only for ephemeral, since it's uncached).
  browser-ephemeral-smoke: 10 passed. browser-profile regression: 14.
- **teams-siblings (tests):** teams-siblings-smoke verifies the sibling
  launchers' (codex-teams/omc/omx/omo) shim+env setup on Linux — 14
  passed, 6 honest skips (agent binaries absent). It empirically
  corrected the task's premise: omc/omx resolve their binary BEFORE
  writing the shim (absent ⇒ no shim); codex-teams writes no tmux shim
  (app-server path). A real finding a no-op rehearsal couldn't produce.

Harness verdict: the isolation held perfectly — both branches
scope-compliant (each touched only its declared files; browser correctly
left ControlProtocol.swift untouched though in-scope), ~/cmux untouched
until deliberate integration, build-isolation (shared shim + reflink
.build) made the code teammate's builds fast. Integrator did what the
teammates deliberately left: cherry-picked both branches, registered
both suites (run-all.sh + suites.tsv: browser-ephemeral 10, teams-siblings
20-with-skips-waived), updated PARITY/GAPS. Teammate-discovered follow-up
(no URL-bar affordance for ephemeral) → GAPS Next. Both teammates filed
proper reports; quality was high enough to merge with light review. The
parallel-dogfood pattern works on real code.

### Harness lifecycle fix — worktrees follow the agent, not the merge (2026-07-24)

Batch 1's teams-siblings teammate caught a bug from the inside: the
integrator ran `pkg-harness teardown` right after integrating, reaping
worktrees out from under still-live agents — so a teammate asked to do
more (the human had just installed `codex` to extend the siblings test)
had no working dir. Root cause was a mental-model error: teammates were
treated as fire-and-forget jobs, but they're persistent collaborators
that can be re-tasked and answer questions.

Fix (pkg-harness.sh): `integrate` is already non-destructive (merges the
pushed branch from the bare repo — never needs a worktree). Added
`release <id>` for per-agent cleanup on dismissal, and `teardown` now
refuses while packages remain (`--force` to override), so you can't reap
a live agent's worktree by reflex. Documented in PARALLEL-DOGFOOD.md
(refinement 3) and ADR-0001 consequences. This is the harness improving
from its own users' friction — exactly the feedback loop a
findings/friction channel (idea 2) is meant to formalize.

### Batch-2 follow-up: codex extension + a real product bug found (2026-07-24)

After the lifecycle fix, the still-live teams-siblings teammate was
re-provisioned a fresh worktree and re-tasked (human had installed
`codex`). It un-skipped one real assertion: with codex present,
`cmux codex-teams` now gets past binary resolution and launches its real
mechanism — `codex app-server --listen ws://127.0.0.1:<port>` — and the
suite verifies that loopback port actually binds (the stage a tmux shim
never reaches). It ran codex under an isolated HOME (only `codex`
symlinked in) with /dev/null stdin so unauthenticated codex EOFs out
rather than blocking. 15 passed / 0 failed / 6 skipped with codex;
verified the codex-absent path stays green too (14/0/7) so CI without
codex is safe. The authenticated teammate-*split* stays honestly skipped
(needs interactive-authed codex).

The valuable find: **codex-teams leaks its `codex app-server` child on
teardown.** Confirmed at source — `codexTeamsTerminateProcess` does only
`process.terminate()` (SIGTERM to the immediate child); the app-server
escapes the process group and ignores SIGTERM, orphaning a loopback-bound
server on abnormal exit. Shared CLI ⇒ macOS affected. Recorded UPSTREAM
§4f + GAPS Now (SIGKILL-escalation / killpg fix). A dogfood agent, tasked
only with a test, found a real product bug in the shared CLI.

Also acted on the teammate's harness-friction note: `pkg-harness add`
(build-free packages) now symlinks the worktree's linux/.build to the
main build, so lib.sh finds the prebuilt CLI without the agent
hand-symlinking it. And the lifecycle fix worked — the worktree stayed
put this time.

### Four Proposed ADRs from the batch-1/2 learnings (2026-07-24)

Running two real parallel-agent batches surfaced a cluster of open
architectural questions (raised by the human). Captured as Proposed ADRs
— decisions framed, not made — to think through as a set:
- **0007** harness layer & extensibility (scripts vs skill vs built-in
  command vs a cmux plugin system; cmux-mac has no code-plugin API, only
  config+skill extensibility). Lean: skill now, built-in command as
  eventual target, no plugin system just for this.
- **0008** agent runtime lifecycle — nothing reaps an agent's scratch
  instances / browsers on dismissal or death (they orphan, like the
  codex-teams app-server). Lean: track+reap on release, plus a
  liveness reaper; cmux-owned surface lifetime is the clean end-state.
- **0009** agent work visibility — only part of agent work reaches main
  via reports (this session's best findings came from reading the pane);
  panes show agent TYPE not NAME. Lean: richer reports + a name↔pane
  mapping so pane-review is systematic.
- **0010** visible isolated displays — agent Xvfb runs are invisible,
  which fights cmux's transparency ethos. Lean: proactive screenshot
  stream now, x11vnc-to-pane as the live-visible aspiration.
They interlock (0008/0009 share an agent↔surface registry; 0009/0010 the
"watch agent X" story). No implementation yet — the decisions come first.

### ADR atlas + a generic reusable atlas viewer (2026-07-24)

Two atlases now (wiring + ADR), so the viewer became a reusable harness
component instead of a per-atlas copy. `docs/linux-port/atlas/viewer.html`
is generic — `?atlas=<dir>` renders any doc set with an index.json;
`linux/scripts/atlas-serve.sh <name>` serves any registered atlas (wiring
| adr | a literal dir). The old wiring/viewer.html was retired and
wiring-serve.sh is now a thin shim over atlas-serve.sh, so both atlases
share ONE viewer (verified: both render through it in a browser pane).

The ADR atlas's value-add over a folder of markdown is a decision GRAPH:
`adr-atlas-graph.py` reads the ADR files (status + cross-references) and
generates `adr/_overview.md` — a status-coloured mermaid of all 10 ADRs
and their interlocks, plus a status table. `--check` gates staleness, so
the landscape stays current as ADRs are added (same generated-not-
hand-kept discipline as the dashboard + surface survey). An atlas is now
"a directory + index.json"; adding a third is trivial. Ties to ADR-0007
(this IS the harness generalizing into reusable pieces) — worth folding
into that decision.

### ADR-0009 implemented — agent work visibility (2026-07-24)

Accepted and built. Two parts:
- **Richer report template** (`pkg-report-template.md`): added
  decision-carrying required fields — Findings, Product bugs discovered,
  Honest limitations/skips, Harness friction, Escalations — plus a
  surface-identity line. The frame stays tight; the point is that a
  finding not in a field is invisible to the main session.
- **Agent-populated name↔pane registry** (the reliable approach — NOT a
  pane-title change, since Claude Code overwrites titles): each agent
  records its own `$CMUX_SURFACE_ID` from inside its pane into
  `.pkg/<id>/surface` as task step 1, and the harness reads it back —
  `pkg-harness panes` / `pane <id>` / `review <id>` (reads the agent's
  live screen by name). No more walking the tree and guessing who's who.

Also hardened a latent bug the visibility test surfaced: the batch-2
`.build`-symlink friction fix could abort `add` under `set -e` when a
worktree lacked a `linux/` dir (synthetic testbed) — now guarded.
Norm recorded in PARALLEL-DOGFOOD.md: `review <id>` a surprising report's
pane before acting. ADR-0009 → Accepted; the decision graph regenerated
(0009 now green).

### system.capabilities drift fixed + sweep self-check (2026-07-24)

A parity-dashboard question ("do we know exactly which socket methods
are missing?") surfaced that the answer was yes — `capabilities-sweep.py`
lists all 127 by name — but also that the port's own advertised
`system.capabilities` list had drifted 16 methods behind the dispatcher:
`browser.tab.*` (4), `browser.profiles.*` (5), `browser.find_in_page`,
`browser.highlight`, `browser.inspect`, `search.panes`, `pane.zoom`,
`surface.action`, `notification.create_for_caller`. All were dispatched
fine; they just weren't advertised, so an agent introspecting
capabilities before calling was under-told. The reverse direction
(advertised-but-not-dispatched) was clean.

Fix: added the 16 to the `"methods"` array in `ControlProtocol.swift`,
and gave `capabilities-sweep.py` a hard-failing self-check — it now
parses the advertised array and diffs it against the dispatched case
labels in both directions, exiting 1 on any mismatch (the CLI-vs-server
report above it stays informational). Verified live on a scratch
instance: 131 methods over the wire, all 16 present.

Trap for the ledger: the two "missing methods" baselines differ.
The sweep's 127 is CLI-sendable vs Linux-dispatched; diffing macOS's
*advertised* server list instead gives 134 — macOS advertises methods
its CLI never sends (mobile.*, terminal.*, remote.tmux.*), and its CLI
sends families its own capabilities array omits (canvas.*,
workspace.todo/status.*, remotes.*, handled in ControlCommandCoordinator
— macOS's advertised list has drifted too; upstreaming candidate).

### Features board: measured status over authored pages (2026-07-24)

ADR-0011 (Accepted, implemented same day) + ADR-0012 (Proposed: pin
dashboards to the sidebar). The features atlas
(`docs/linux-port/features/`, `atlas-serve.sh features`) gives the
feature-level overview the verb/command ledgers don't: per-feature pages
authored with purpose/usage/implementation, status columns *measured* —
the anti-drift lesson from the same-day capabilities incident.

Pieces:
- `linux/scripts/capslib.py` — the capability parsing (CLI-sent,
  Linux-served/advertised, mac advertised/served) extracted from
  `capabilities-sweep.py` so the sweep and the board measure identically.
  Found a mac-column subtlety on the way: the shared CLI carries
  Linux-added verbs (`pane.zoom`, `session.save`), so "CLI sends it" must
  not count as "macOS has it"; and macOS dispatches `canvas.*` without
  string case labels anywhere in `Sources/` (name-mapped dynamically), so
  those read as absent — documented limitation in `mac_methods()`.
- `linux/scripts/features-board.py` — emits `_board.md` + `index.json`
  from the pages' front matter (`verbs:` mappings → per-verb mac/dev/
  daily table; ⚠ when an authored claim contradicts measurement).
  `--check` fails on verb typos. Generated files are **gitignored** (the
  daily column reads machine-local state); `atlas-serve.sh features`
  regenerates on serve, so there is no staleness class at all.
- `promote.sh` stamps `promote-<slot>.json` (state dir) after starting
  the instance: date, repo SHA, live capabilities snapshot — the board's
  *daily* column. Verified against dev2 (`--slot dev2 --no-build`:
  manifest with 131 methods stamped, instance stopped after).
- Seed pages calibrate granularity (one FEATURES.md bullet ≈ one page):
  browser tabs (full parity), pane zoom (mac 🟡 — command exists, verb is
  ours), session persistence (mac verb `session.restore_previous` vs our
  `session.save`), workspace groups (mac-only, 0/17 verbs).

Daily column reads "?" until the next real promote stamps
`promote-daily.json` — correct by design (the manifest records
promote-time truth; hand-stamping now would claim daily runs HEAD, which
it doesn't).

### ADR-0013 Proposed — pane tags & (maybe) attention workflows (2026-07-24)

Captured the human's idea to extend 0009's name↔surface registry to also
hold tags (address/group/attention by tag), and further out a tag-based
state machine where panes run tools/skills/prompts on triggers — an
attention-driven workflow engine. The ADR's job is discipline: it
separates three levels — (B) tags on the registry (cheap, do when we next
touch it), (C) pane state (only if useful, and as parity with the
existing attention pipeline / macOS status lanes, not a new concept),
(D) a trigger→action engine (do NOT build speculatively; it overlaps the
Workflow tool, teams, notification hooks, custom-commands — set a
trigger condition: only when a concrete workflow can't be expressed with
those). Also records the workspace-groups relationship (a group ≈ a
coarse UI-level tag; keep separable — groups are macOS parity, this is
novel). Proposed; the graph regenerated (13 ADRs now).

### ADR-0013 (B) implemented — tags on the registry (2026-07-24)

The cheap, useful layer of the tag idea: `pkg-harness tag/untag <id>
<tags…>`, `tags [--tag <t>]`, and a `--tag <t>` filter on
`list`/`panes`/`review`. Tags live in `.pkg/<id>/tags` (orchestrator sets
them, or an agent self-tags by appending — the bridge toward C without
building C). The payoff: address/group agents by tag instead of one by
one — `review --tag blocked` reads every pane in that group. C (pane
state) and D (workflow engine) stay open/paced per the ADR.

Fixed a `set -e` gotcha found in testing: `[ cond ] && x=…` at statement
level aborts a function when the test is false (it silently emptied the
no-filter path, swallowed inside `$(_ids …)`); an `if` is the safe form.

### Features board: uniqueness verified + first unique pages (2026-07-24)

Extended the features-board generator (ADR-0011) to answer "is this
*really* a cmux-adw-unique feature?" — not by trusting the authored `mac:`
glyph but by MEASURING it. A `mac: none` page now gets a Unique column:
★ (verb-verified — its mapped verbs are absent from the macOS
advertised∪dispatched set), ★ᵃ (authored — no verb to measure, judgment
flagged as such), or **⚠ false** (macOS actually serves the verbs — the
claim is rejected). Plus a "Unique to cmux-adw" summary section. Proved
the ⚠ guard fires on a deliberately-bogus page.

Authored the first three genuinely-unique pages, each verified against
Sources/ before claiming uniqueness: browser.identify (★ verb-verified —
confirmed not in the macOS-served set), the Ghostty/VTE backend chooser
(★ᵃ — macOS is Ghostty-only, no VTE in Sources), and ephemeral browser
panes (★ᵃ — macOS's only `ephemeral` hits are an unrelated URLSession
config + a tmux mirror, not leave-no-trace panes). The existing four
pages are parity features (blank Unique column). `--check` green, 7
pages. Board files stay gitignored (generated); pages + generator commit.

### Features board taxonomy: product / inbuilt / meta (ADR-0014, 2026-07-24)

The board grew three genuinely different kinds of thing; a flat list
conflated them. Added a `kind:` front-matter field driving three sections
(features-board.py): **product** (leaf features, measured vs macOS with
the verified-uniqueness column), **inbuilt harnesses** (product
subsystems that are frameworks — control socket, browser automation,
attention pipeline — same measured treatment, grouped apart), and **meta
harnesses** (the dev tooling we built to develop/measure/verify the port
— comparison harness, parallel-dogfood — a different table: what it
detects/does + a `check:` verify command + its ADR, and NO vs-macOS
column, since comparing our dev tooling to macOS's product is a category
error). Authored 4 demonstrating pages (browser-automation +
attention-notifications as inbuilt; comparison-harness + parallel-dogfood
as meta). The board is now a complete map: what the port does AND what we
built to prove it.

Also answered the "improve the comparison harness?" question: it already
exists (capslib + capabilities-sweep + macos-surface-survey), and the
measured-over-asserted discipline is already in all three; the features
board's verified-uniqueness (★/★ᵃ/⚠) is the cleanest expression, now
documented as the "Comparison harness" meta page. `--check` green, 11
pages. ADR-0014 Accepted; graph regenerated (14 ADRs).

### VNC live agent display — ADR-0010 B stage-1 POC proven (2026-07-24)

ADR-0010 asked whether an agent's isolated Xvfb display could be
live-visible in a cmux pane. Proved it with zero app changes: `scratch.sh`
instance on :140 → `x11vnc -localhost` (must launch with
`env -u WAYLAND_DISPLAY -u XDG_SESSION_TYPE`, else x11vnc sees the Wayland
session and exits) → `websockify --web /usr/share/novnc` → noVNC with
`?autoconnect=true&resize=scale` in an ordinary browser surface in a
background workspace. Verified without focus theft via
`cmux browser eval` (noVNC_connected) — which also surfaced two facts:
backgrounded browser surfaces keep their WebKit page running (the VNC
session connects and holds while never visible), but `browser screenshot`
requires visibility (`invalid_state`). Per-agent scaling is structural:
display `:140+k` → ports `5920+k`/`6081+k`. Stage 2, if the live view
earns it: a native pane type on `gtk-vnc2` (GTK4 VncDisplay — already
installed on the host; `-devel` in the Fedora repos). POC page:
`poc/0002-vnc-live-agent-display.md`; ADR-0010 stays OPEN on the
native-pane question.

### ADR-0010 accepted — screenshots + live VNC, and the pointing channel (2026-07-24)

hias decided: A and B **both**, with the insight that settled it — B is
not just watching. The VNC pane is interactive, so the human can click
the element they *mean* inside the agent's display, then the agent reads
it back. Deixis ("this one, here") — inexpressible in a screenshot
stream. Wired in as `scratch.sh watch` (x11vnc+noVNC → browser pane in a
background workspace of the caller's cmux, ports :N→rfb 5900+N / web
6900+N, localhost-only), `watch-status` (verifies processes, noVNC
serving, and that the pane is *actually connected*, via `browser eval` —
the meta-feature's check), `point` (xdotool pointer read + crosshair-
marked shot), `unwatch` (kills strictly by recorded pid after /proc
cmdline verification; `stop` implies it). Measured end-to-end: a click
injected at (140,75) through VNC really operated the scratch instance's
sidebar, and `point` returned exactly x=140 y=75 with the crosshair on
the clicked row. POC-0002 graduated to adopted (`features/12` — first POC
to complete the authored-intent → measured-reality loop). Two traps
re-confirmed: x11vnc dies on sight of WAYLAND_DISPLAY (launcher scrubs
it), and `pkill -f` matched the caller's own command line again (exit
144; third documented hit — hence pid-verified kills only).

### Workspace groups stage 1 — the verb family, model-true (2026-07-24)

The first "grouping features" family from the deferred list, chosen by
hias over ADR-0012/0013 alternatives. All 17 `workspace.group.*` verbs
now serve on Linux with macOS wire parity, mapped verb-for-verb from the
macOS source (CmuxWorkspaces WorkspaceGroupCoordinator + the socket
coordinator): membership is a per-workspace `groupId` relation — the
group stores NO member list; the anchor is a real member that renders as
the header; the sidebar invariant is contiguous runs, anchor-first,
pinned tier above unpinned (`normalizeGroupContiguity`); anchor close —
and anchor `remove` — dissolve the group; `create` adopts explicit
`child_workspace_ids` or falls back to the sidebar selection; placements
are `afterCurrent|top|end` with tolerant spellings (`group.new_workspace`
defaults to afterCurrent like the macOS setting default, the
`workspace.create` group path to top like its macOS handler).
`new-workspace --group/--group-placement/--group-reference` — which the
shared CLI has been sending all along and Linux silently dropped — now
validates and joins at creation. Persistence: optional `groups` array in
session v3 + per-workspace `groupIndex`, anchor by member index (UUIDs
change on restore). `workspace-groups-smoke` (34 assertions) covers the
family end-to-end including the save/restart round-trip;
session-persistence-smoke still 25/25; capabilities self-check green.
PARITY 🟡 (verbs full, sidebar still renders flat); stage 2 (sidebar
sections UI) is a GAPS "Next" row. The features board's contradiction
guard did its job mid-commit: `linux: none` with measured-served verbs
would have flagged ⚠ — the page moved to `partial` in the same change.

### Workspace groups stage 2 — the sidebar renders sections (2026-07-24)

The sidebar is group-aware: header rows with a real disclosure chevron
(a flat Button inside the row — its click toggles collapse and never
reaches row selection; clicking the header itself selects the anchor,
the macOS semantics for free since the header's row id IS the anchor's
workspace id), indented members, "(N)" counts on collapsed headers, and
attention aggregation (a hidden member's dot surfaces on its collapsed
header — asserted with a notification onto a hidden member). The
projection `SidebarRows.project(tabs, groups) → [SidebarRowModel]` is a
pure value snapshot shared verbatim between SidebarView and a new
`debug.sidebar_rows` verb (debug.surfaces precedent), so suite
assertions on the verb ARE assertions on the rendered rows —
workspace-groups-smoke grew to 39 with rendered-row coverage.

**New trap, paid for and documented:** adwaita-swift's ListBox differ
updates rows in place by id; a row whose VIEW STRUCTURE changes between
renders (plain Text ⇄ HStack when a workspace becomes a group header)
keeps its stale widget silently — the header rendered the anchor's old
title with no chevron. Fix: every row keeps a structure-stable shape by
wrapping in EitherView (a ViewStack keyed by the condition — the
supported structure-switch container). Corollary of the
snapshot-boundary family: rows are value snapshots AND shape-stable.

Verified with clean-session screenshots (expanded, chevron-clicked →
collapsed with count) plus an xdotool click on the chevron confirming
collapse-without-selection-theft; a first confusing shot turned out to
be session restore faithfully resurrecting the previous demo's
collapsed group — persistence proving itself by surprise.

### Workspace groups last mile + adversarial QA (2026-07-24)

Colors and icons render on group headers (hex-validated tinted swatch;
SF Symbol names mapped onto GTK themed icons, folder default), and the
app menu gained group management — New Group from Workspace / Rename
Group / Move Group Up/Down / Ungroup — each routing through the SAME v2
implementations the socket verbs use, with a generalized
`UIDialogs.promptText` (the rename dialog, parameterized). Menu flow
verified end-to-end with synthetic input: xdotool drove menu → dialog →
type → Enter and the group appeared via the verbs.

Then the correctness pass the feature deserved: the FULL suite gate (15
suites, 195 assertions, 0 failed) plus an adversarial QA agent hammering
a scratch instance — fuzzing params, torturing persistence with
unicode/markup/garbage, interleaving pin/move/set_anchor, injecting
markup through group names. Verdict: invariants held everywhere, one
real defect found: `validatedHex` used `{3,8}` while Pango parses only
3/4/6/8 hex digits, so a 5/7-digit color passed the guard, broke the
header markup into raw `<span…>` source, persisted through session
restore, and stayed broken until replaced. Fixed red-first: three suite
assertions failed on the buggy build, then the grammar fix + non-string
param rejection (set_color/set_icon) + the misleading
empty-child_workspace_ids error turned the suite green at 47.
Lesson re-learned: a "renderer guard" must encode the RENDERER'S
grammar, not a plausible superset — and adversarial QA on supposedly
done code keeps paying (cf. the dogfood cycles).

### The comfort survey: four agents map macOS UX depth (2026-07-24)

hias asked what drag-and-drop, right-click, iconography, and color
comfort cmux-mac has that the port lacks — and what the unported right
sidebar actually is. Four exploration agents read the macOS sources;
their reports are consolidated in MACOS-UX.md (new doc-map entry; UX-
PARITY now links to it as its evidence base). Highlights: DnD is a
four-type system (surface tabs with edge-split/center-insert drops,
sidebar reorder incl. drag-into/out-of-groups and cross-window moves,
Vault sessions dragged onto panes to RESUME them, Finder file drops
with a Shift-toggled text-vs-preview policy); the workspace-row context
menu alone has ~30 items and every management surface has one; the
icon inventory runs from reload⇄stop swaps to hover-only close
buttons; color is a system (16-swatch palette, rail/fill styles,
dark-mode brightening, WCAG-adaptive foregrounds, semantic status-lane
colors). Biggest correction: CONCEPTS.md's "dock = terminal controls"
was legacy framing — the Dock is a window-global secondary SPLIT AREA
(full terminal/browser panes that survive workspace switches), seeded
optionally from dock.json, trust-gated only for project configs, with
NO dock.* verb family (generic verbs + --placement dock). CONCEPTS
corrected in place. MACOS-UX ends with a proposed mirror order
(browser-chrome state polish → hover affordances → context menus →
workspace colors → tab icons → DnD → minimal Dock) — awaiting the
human's pick.

### Comfort mirror ①: browser chrome state polish (2026-07-24)

First slice of the MACOS-UX mirror order. The URL bar now behaves like
the macOS omnibar: back/forward buttons disable (and dim, via GTK
sensitivity) when there is no history in that direction, the reload
button swaps to a stop button (`process-stop-symbolic`, and actually
stops the load) while a page is in flight, and an https page shows the
lock (`channel-secure-symbolic`) as the entry's primary icon. Synced
from `load-changed` + `notify::is-loading` per surface; the projection
(`BrowserURLBar.chromeState`) is shared with a new
`debug.browser_chrome` verb per the wiring/09 rule, so
browser-navigation-smoke asserts the rendered truth (8 → 14
assertions: history-edge sensitivity both ways, rest-state icon, http
= no lock, fresh-surface both-disabled). Verified visually on a live
https page: dimmed chevrons + lock in one shot.

### Comfort mirror ②: hover affordances — and the runaway-pointer trap (2026-07-24)

Sidebar rows gained the macOS hover comfort: a hover-revealed ✕ on
workspace/member rows (closes via the same path as workspace.close) and
a hover-revealed ＋ on group headers (workspace.group.new_workspace
path). Implementation is pure CSS — `.cmux-hover-reveal { opacity: 0 }`
+ `row:hover` — so no motion-controller escape hatch, and the buttons
are always present, keeping rows structure-stable (wiring/09 rule 2).
Verified by screenshot (only the hovered row shows its ✕) and by
xdotool click-through; workspace-groups-smoke → 50.

**The trap this hunt paid for — bare xdotool drove the HUMAN'S
desktop.** The new suite block called `xdotool` without a DISPLAY
prefix; lib.sh never exported DISPLAY, so every synthetic click went to
the ambient display — on this dev box, `:0`, the developer's live GNOME
session (pointer jumps + stray clicks at fixed coordinates across
several suite runs) — while the suite's own window, on its private
Xvfb, received nothing. Every observed "flake" (clicks that worked on
scratch but not in the suite, a chevron that worked only when manually
prefixed, counts that moved between runs) was this one bug wearing
different costumes; three plausible theories (first-frame latency,
display reuse, screen size) were each disproven by isolated replication
before the real cause surfaced. Fixes: lib.sh `start_xvfb` now
`export DISPLAY="$XDISPLAY"` so a bare xdotool can never escape the
suite again, and the suites keep their explicit prefixes. Lesson for
LESSONS-style recall: when a synthetic-input assertion flakes, verify
WHICH DISPLAY the input lands on before theorizing about timing.

### Comfort mirror ③: sidebar context menus (2026-07-24)

Workspace rows and group headers answer right-click with real menus —
the macOS core slice: rows get Rename Workspace… / Close Other
Workspaces / New Group from Workspace… ⇄ Remove from Group (by
membership) / Copy Workspace ID / Close Workspace (destructive-styled);
headers get New Workspace in Group / Rename Group… / Pin⇄Unpin /
Collapse⇄Expand / Ungroup / Delete Group. Mechanics: one window-level
GtkGestureClick (button 3, bubble phase — panes keep their own
right-clicks), `gtk_widget_pick` + ancestor walk to the
navigation-sidebar row, popover of flat buttons in the profile-popover
idiom (SidebarContextMenu.swift); GtkGesture pointers stay opaque
through the C importer like GtkStyleProvider. Menu CONTENT is a pure
projection (SidebarContextMenuModel) shared verbatim with a new
`debug.sidebar_menu` verb, and every action routes through the same v2
implementations the socket verbs use — the menu is just another caller.
Sidebar rows now also expose `pinned`/`in_group` via debug.sidebar_rows.
Suite → 54: three menu-projection assertions plus a real right-click →
"Remove from Group" click-through; verified visually (member and header
menus, destructive items in red).

### Comfort mirror ④: workspace colors (2026-07-24)

Workspaces carry identity colors, macOS-parity end to end: the EXACT
16-swatch palette (`WorkspacePalette`, the macOS originalPRPalette
hexes), reachable from the row context menu as "Workspace Color…" — a
popover of 16 colored circles + Clear Color + strict-hex Custom… — and
rendered as a LEFT RAIL on the row (`box-shadow: inset 4px`,
`.cmux-wsrail-N` classes generated per color on one regenerated
provider; `SidebarColorStyle.sync` walks the sidebar rows by projection
index in the AttentionStyle widget-writes-only idiom, skipped while the
notifications page holds the slot). Headers get "Group Color…" with the
same palette — a picker macOS itself lacks (its group colors are
socket/config-only). `TerminalTab.customColor` persists in session v3;
debug.sidebar_rows exposes color_hex on workspace rows. Suite → 58:
menu projections, a full right-click → palette → swatch click-through
asserting the rendered color, and a save/restart round-trip. One
coordinate lesson absorbed in the same commit: inserting a menu item
shifted the existing Remove-from-Group click-through by one slot — the
suite's measured y moved with it, a reminder that click-through
coordinates are part of the menu's contract.

### Comfort mirror ⑤: tab icons + end actions — and the shim-libpng trap (2026-07-24)

Pane tab strips are now typed at a glance: every AdwTabPage carries a
themed icon (terminal / browser / DevTools), browser loads show the tab
bar's NATIVE spinner (`adw_tab_page_set_loading`), and the bar's end
slot has the macOS default four actions — new terminal tab, new browser
tab, split right, split down (`adw_tab_bar_set_end_action_widget`),
each routing through the shared handler paths (tab-append reuses the
popup-adoption tree op, splits reuse v2SurfaceSplit). `debug.surfaces`
reads back each page's REAL icon (`tab_icon`), and ui-commands-smoke
asserts it (+2).

**The trap, coredump-proven:** enabling WebKitGTK's favicon database
crashed the app on the first favicon — `libghostty-gtk.so` exports its
bundled libpng (377 `png_*` symbols), WebKit's IconDatabase decodes
favicons in the UI PROCESS, and the dynamic linker resolved
`png_read_destroy` into the shim's incompatible copy. Page images never
crash because they decode in the web process, which doesn't load the
shim — which is exactly why the port's whole browser stack worked for
weeks with this landmine armed. Favicons are wired end-to-end
(notify::favicon → tab decor refresh; per-session favicon DB) but
guarded off while the shim is loaded (`ghosttyShimLoaded`, RTLD_NOLOAD
probe); VTE-only builds get them today. GAPS row: localize the shim's
bundled-lib symbols on the fork, then drop the guard. Also fixed en
route: the tab icon chooser must take the surface KIND from the model,
not guess from registry dicts — ghostty terminals aren't in the VTE
dict and briefly wore the DevTools icon.

### Comfort mirror ⑥: sidebar drag-and-drop + workspace.reorder (2026-07-24)

One mutation, two entrypoints: `applyWorkspaceReorder` serves the new
`workspace.reorder` verb (macOS wire — workspace_id + exactly one of
index/before_workspace_id/after_workspace_id, dry_run supported, exact
macOS error string) AND real sidebar drag-and-drop (SidebarDnD.swift:
GtkDragSource per row attached by a sync pass with g_object markers,
one GtkDropTarget on the list, accent before/after indicator lines,
dragged row dims). Semantics: before/after adopt the neighbor's group
membership — dropping inside a run JOINS the group, dropping above a
header stays top-level — and dragging an anchor moves its whole
group's slot. Verified: verb assertions in the suite (join by after-
anchor, leave by before-header, two-targets error) plus interactive
pointer drags both directions on scratch instances (join 2→3, leave
3→2, order projections correct).

**Found on the way (GAPS Now):** after the suite's FULL history
(restore + dozens of pointer interactions + reorders) the rendered
ListBox desynced from the projection — 2 of 4 rows on screen, model and
debug.sidebar_rows correct. Four minimal repros (reorder alone,
join/leave, menu-then-reorder, restore-then-reorder) each render
correctly, so the corruption needs accumulated churn; suspicion sits on
the adwaita-swift differ interacting with row-parented popovers/
controllers. The suite's pointer-drag assertion is deliberately parked
as that bug's canary rather than shipping a flaky gate — the honest
version of "the drag works but the room it dances in sometimes lies".

### Comfort mirror ⑦: the minimal Dock (2026-07-24)

The last mirror item, and the port's first piece of the right-sidebar
world: a trailing OverlaySplitView panel (Ctrl+Shift+B, menu "Toggle
Dock") seeded from the GLOBAL `$XDG_CONFIG_HOME/cmux/dock.json` with
the macOS control schema — terminal controls become captioned VTE
panes in a resizable vertical GtkPaned stack, each running its command
through the macOS wrapper semantics (non-interactive login shell →
exec interactive login shell on exit, so a dead watcher becomes a
prompt in place), with `env` plus CMUX_DOCK_CONTROL_ID/TITLE injected.
Browser entries are skipped-and-counted (macOS's browsers-disabled
degradation); invalid ids dropped; empty config renders an empty-state
hint. Lazy populate on first show (macOS materializes on first show
too); deliberately NOT persisted (macOS reseeds each launch — the
config IS the persistence). Global-only config sidesteps the trust
gate by design: macOS gates only project-scoped configs, which the
port does not read yet. `debug.dock` serves the state projection and
the dev toggle; dock-smoke (8 assertions) covers hidden-start, lazy
populate, control parsing, the marker-file proof that commands really
run, and toggle-off. Verified visually: watch(1) ticking beside a live
journalctl tail while the workspace terminal sits untouched. Deferred
stages recorded in GAPS (browser panes, tiling, drag, --placement
verbs, project trust).

## 2026-07-24 — the macOS build was broken for two days and nobody could see it

The standing caveat in UPSTREAM.md — "shared-source changes are
reasoned-and-Linux-compiled, not verified on macOS" — is retired. A
QEMU/KVM macOS 15.7.7 VM (`ssh hias@ultmos`, ULTMOS, x86_64, 12
cores/32 GB) now serves as the macOS-side compile checker, and its very
first run proved the caveat had been hiding real damage: the CLI-port
commit `7af1ce44f5` (2026-07-22, "62k lines, 4 packages") used
`__suseconds_t` in two `timeval` constructions
(`CLI/cmux.swift`, `CmuxControlSocket/Transport/SocketTransport+
ClientSocket.swift`). That spelling is glibc-internal — it compiles on
every Linux box we have and does not exist on Darwin, so the macOS
build of the shared sources was broken from the moment the port landed.
Fix: `suseconds_t`, the POSIX name both platforms export (Int on Glibc,
Int32 on Darwin — the comment above the line even said so while using
the wrong name). Swept CLI/ + Packages/ for other `__*_t` glibc-isms:
none left.

**The checker: `macos-verify/`** — a five-line-of-substance SwiftPM
package whose `Sources/CmuxCLI` symlinks to `linux/Sources/CmuxCLI`,
i.e. the exact same file set the Linux CLI target compiles (the CLI/
tree plus the seven app `Sources/*.swift` files the Xcode CLI target
also includes). Same four local package deps; no swift-crypto (macOS
uses CryptoKit behind the existing `#if canImport(CryptoKit)`); no
Fedora linker workaround. `cd macos-verify && swift build` needs only
Command Line Tools — no Xcode, no zig, no GhosttyKit — and now
completes green: `cmux 0.64.19 (99)` as a Mach-O x86_64 binary that
runs and correctly reports "Socket not found". Verified green on Linux
in the same session (CLI product 45 s, full `CMUX_GHOSTTY=1` build).

Gotchas recorded:
- The first "successful" VM build was a lie: `swift build | tail`
  reports the *pipe's* exit status. 1455 errors hid behind exit 0.
  Capture `$?` from `swift build` directly (or `pipestatus`).
- The VM's rsync is Apple's ancient openrsync — no `--info`, its own
  `--delete` spellings. Stick to `-az --stats --exclude`.
- A target dir of symlinks nests fine: SwiftPM follows
  `macos-verify/Sources/CmuxCLI → linux/Sources/CmuxCLI → {CLI/, 7
  file links}` on both platforms, so the shared-file list stays in
  exactly one place.
- The seven extra files matter: pointing the checker at `CLI/` alone
  yields ~1455 cascade errors (missing `AgentHibernationLifecycleState`
  et al. collapse type inference file-wide — 660 × "'nil' requires a
  contextual type"). If the checker ever error-floods, first ask
  whether `linux/Sources/CmuxCLI` gained a symlink the rsync missed.

Also measured while in the VM: `MTLCopyAllDevices()` returns `[]` —
zero Metal devices, confirming (against `ghostty/src/renderer/
Metal.zig:443` `chooseDevice()` → `error.NoMetalDevice`) that the stock
macOS app can never render terminals there, and that macOS Ghostty has
no software/GPU-off path at all. The app-on-VM question is therefore:
full Xcode + a null-renderer fork increment, or nothing. Parked;
the compile checker needed neither.

## 2026-07-24 (evening) — POC-0003 increment 1: the full macOS app builds AND RUNS on the GPU-less VM

**Headline: `xcodebuild` of the complete cmux app succeeds on the Intel
macOS 15.7.7 VM, and the launched app survives without any Metal device —
control plane up, socket created, auth enforced.** The "app-on-VM"
question is answered with measurements, one increment early.

**The build recipe** (canonical form: `macos-verify/build-app.sh`): the
codebase requires Swift 6.2 (`isolated deinit` in 5 files) but the last
Intel-capable Xcode is 16.4 (Swift 6.1.2, and production Xcode refuses
`-enable-experimental-feature`). The working hybrid: Xcode 16.4 for
xcodebuild/SDK/SwiftPM-manifests + swift.org 6.2.3 as the *source*
compiler via a `SWIFT_EXEC` build SETTING (as an env var it leaks into
SwiftPM's manifest loader, which invokes the OSS toolchain with Xcode's
legacy-driver flags and dies: "unable to execute command" +
`-disallow-use-new-driver` spam) + `-Xfrontend
-enable-cross-import-overlays` (Apple's driver enables overlay resolution
by default, the OSS driver does not — symptom: `translationPresentation`
"no member" even though `_Translation_SwiftUI` IS in SDK 15.5).

**Code fixes required** (all committed, all no-ops for upstream
toolchains):
- 8 sites in 5 files where `#if compiler(>=6.2)` guarded *SDK-26* API
  (NWError.wifiAware, GlassEffectContainer/.glassEffect,
  DragConfiguration): compiler version is NOT an SDK proxy once a 6.2
  toolchain meets a 15.5 SDK — extended to `#if compiler(>=6.2) &&
  canImport(FoundationModels)` (FoundationModels ships in iOS 26 + macOS
  26 SDKs, absent in 15.5 → a reliable SDK-generation marker).
- `SleepyFaceView.drawGlyphPair`: local function capturing the `inout
  GraphicsContext` crashes swift.org 6.2.3 IRGen on x86_64
  (swift-frontend SIGSEGV); restructured to a data-driven loop,
  behavior identical.

**VM bootstrap gaps found** (now in build-app.sh's prerequisites):
`vendor/bonsplit` submodule was never initialized on the Linux host so
the rsync'd tree lacked it; the SPM binaryTarget wants the xcframework
at REPO ROOT (`GhosttyKit.xcframework -> ghostty/macos/...` symlink —
reload.sh normally arranges this); rustup (diff-sidecar phase); zig at
`/usr/local/bin/zig` (Ghostty CLI helper phase); `-Di18n=false` for the
xcframework (no gettext/msgfmt on stock macOS).

**The ghostty fork catch-up happened en route** (trial branch
`trial-merge-probe`, worktree under the session scratchpad — NOT pushed,
local submodule checkout untouched): the app code from the 2026-07-22
merge calls ~15 embedded-API functions manaflow added to their ghostty
fork after our fork point (ghostty_config_load_string,
ghostty_surface_read_screen_tail_vt, render_grid_json_with_theme,
set_pty_tee_cb, ...). Merging manaflow main (16,853 commits!) into our
shim branch cost: 2 conflicts (both resolved to upstream — they deleted
the stale-frame-replay block our Darwin-gate patched, obsoleting our
drafted upstream PR `fix-stale-frame-replay-gtk`; their
renderer==opengl glad gate subsumes our SharedDeps case) + 3 semantic
fixes (GhosttyLib struct gained implib/pkg_config fields; SharedDeps
exe-extras gate re-relaxed for gtk libs; upstream's new exhaustive
`queueMessageManual` needed an `.inject_output` case mirroring
drainMailbox). `minimum_zig_version` still 0.15.2. **Remaining:** the
GTK shim itself no longer compiles against manaflow's expanded
embedded.zig (20+ errors: `apprt.gtk.App` vs `apprt.embedded.App`,
`.userdata` missing on gtk Surface) — that is shim increment 4, tracked
in GAPS; until it lands the fork stays unpushed and the parent
submodule pointer stays put. The macOS xcframework is unaffected
(app_runtime=none) — the VM builds from the merged tree.

**Runtime measurements** (the increment-1 experiment):
- Untagged launch refused — our own multi-agent guard works on a
  GPU-less VM exactly as on a dev Mac.
- `CMUX_TAG=vmprobe` launch: **app survives**, pid stable, log loops
  "Command send: surface not ready after 3.0s" — terminal surfaces
  never come up (no Metal device), everything else initializes.
- `/tmp/cmux-debug-vmprobe.sock` exists; CLI connect yields "Access
  denied - only processes started inside cmux can connect" — the socket
  password auth (keychain-backed; no `socket-control-password` file
  in the state dir by default) denies outside probes. Auth path
  verified as product behavior; harvesting the password normally
  happens via env injection into spawned terminals, which need
  surfaces. External-probe auth (password file / settings opt-in) is
  the small missing piece between "app runs" and "app driveable" —
  ahead of the null renderer, which is only needed for real terminal
  content.

Toolchain inventory now on the VM: Xcode 16.4 (16F6), swift.org
6.2.3, zig 0.15.2 (linked at /usr/local/bin), rustup 1.97.1,
GhosttyKit.xcframework (merged tree, x86_64, i18n off), app at
`~/cmux-derived/Build/Products/Debug/cmux DEV.app`.

## 2026-07-24 (late) — the headless macOS cmux is DRIVEABLE: external socket auth solved

The gap between "app runs" and "app driveable" closed in one step. The
denial was not password mismatch but **access mode**: the server's
default `socketControlMode` is cmuxOnly ("only processes started inside
cmux", ancestry-verified). The recipe, now part of the VM setup:

```sh
# on the Mac, once:
openssl rand -base64 24 > ~/.local/state/cmux/socket-control-password
chmod 600 ~/.local/state/cmux/socket-control-password
defaults write com.cmuxterm.app.debug socketControlMode password
```

Both the app (SocketControlPasswordStore + FileWatcher) and the shared
CLI (SocketPasswordResolver: explicit → env → file → keychain) read that
same state-dir file — the exact design issue 5146 put in place to avoid
TCC prompts — so no secret ever needs to travel through a shell.

**Measured live** (first-ever external drive of a macOS cmux in this
project): `ping` → PONG; `workspace list` shows workspace:1; `workspace
create --background` → OK workspace:2, listed. All against an app with
zero Metal devices.

Note for the graduation step: `capabilities-sweep.py` is a *static*
source analyzer — a live-socket probe mode (classify every v2 method by
served/unknown_method against a running instance) does not exist yet and
is the missing piece for an empirical `mac` column on the features
board. Tracked in GAPS.

## 2026-07-24 (night) — shim increment 4 compiles: the merged tree builds BOTH artifacts

`libghostty-gtk.so` builds from the manaflow-merged tree (trial branch
`6ae46bc59`). All 19 lib-gtk errors shared one root cause in three
shapes: upstream code treating `artifact == .lib` or a type comparison
naming `apprt.embedded` as "the embedded runtime is active" — under our
gtk-lib hybrid each such reference forces analysis of manaflow's grown
embedded.zig, which (correctly, for its runtime) assumes runtime ==
embedded. The repeating lesson of the whole day, now on the zig side
too: **"lib" is not a runtime, and naming a container is analyzing
it.** Fix pattern everywhere: compare `build_config.app_runtime`
(an enum — analyzes nothing) instead of apprt types, and turn
runtime-type switches into build-enum if-chains so untaken branches
stay unanalyzed. Two genuine shim API-drift fixes on top:
`Surface.new(.none)` (overrides struct) and `working-directory` as a
union (`.{ .path = … }`). `ghostty_embed_*` exports verified intact
(12); the libpng leak (377 `png_*`) predates and survives the merge —
its GAPS row stands. Runtime validation (scratch instance on the new
.so) is the remaining gate before the fork push and submodule pointer
move; then the null renderer (POC-0003 increment 2) lands on a settled
fork.

## 2026-08-18 — feed verbs land: the agent-hook event pipeline works on Linux

First item of the lfm-dl field report (roadmap/08). The discovery that
made it an M instead of an L: the ENTIRE workstream engine —
`WorkstreamStore`, `WorkstreamEvent`, `WorkstreamItem`, ring buffer,
JSONL persistence — lives in `CMUXAgentLaunch`, one of the four shared
packages the Linux CLI has compiled since the port began. The macOS Feed
and the Linux port now run the *same* ingest/correlation code; the port
only added composition: `linux/Sources/CmuxAdw/Feed.swift` (FeedService
+ a faithful mirror of `FeedSocketEncoding`) and six dispatcher cases.

Design note: blocking `feed.push` (request_id + wait_timeout_seconds)
is a main-loop timeout + deferred respond on Linux — macOS parks a
socket-worker thread on a semaphore, which on GTK would freeze the main
loop. Same wire contract (`acknowledged`/`resolved` with decision/
`timed_out` + item expiry); the reply verbs resolve the store even when
no waiter exists, mirroring `deliverReply`. Feed JSONL sits beside the
session file (`<stem>-feed.jsonl`) per the scrollback isolation lesson.

`feed-smoke.sh`: 19 assertions — telemetry + actionable ingest, both
event forms, pending_only, reply→resolved with decision, blocking push
resolved live by a reply from a second connection, timeout→expired,
jump known/unknown, both invalid_params contracts, and the CLI ingest
path (`cmux hooks feed`, which no-ops without CMUX_SURFACE_ID — the
suite impersonates a pane of its own instance; cx scrubs identity on
purpose). PARITY row added; GAPS row retired same-commit.

## 2026-08-18 — lfm-dl S-fixes: plugin-install fallback walk, `cmux open file://`

Items 2 + 5 of roadmap/08, both shared-CLI: the opencode-plugin repo
fallback walked at most 4 hops up from the executable while the Linux
debug binary sits 5 below the repo root (`linux/.build/<triple>/debug/`)
— bound raised to 6; and `cmux open file:///…` treated the scheme as a
relative path (`<cwd>/file:///…` not found) — file URLs now decode to
their filesystem path (empty ones rejected). The reported exit-0-on-
error did NOT reproduce (current binary exits 1); noted in roadmap/08.
`cli-open-smoke.sh` (4 assertions, no instance needed) guards all of
it. macos-verify compile check GREEN same evening (the VM had vanished
from virt-manager — Field Monitor's flatpak virtqemud had taken over
the libvirt session socket after the host session daemon exited
cleanly on Aug 16; evicted, unit restarted, and all four
virt*-session user units hardened to Restart=always so takeovers
self-heal. VM definitions were never gone).

## 2026-08-18 (late) — the MainActor executor never ran: feed persistence fix uncovers an app-wide trap

The "feed JSONL never writes" gap (same evening's discovery) had a root
cause far bigger than the feed: **cmux-adw never drained the MainActor
executor.** Swift Concurrency enqueues MainActor work onto libdispatch's
main queue; only `dispatch_main()`/RunLoop pumping services that queue,
and the GTK main loop does neither — so every `Task {}` created in
MainActor context was queued forever. Nothing noticed for a month
because the feed was the FIRST CmuxAdw code to use Swift Concurrency at
all (everything else is GLib-callback-shaped). Fix:
`CmuxApp.installMainActorPump()` — a 20 ms `scheduleOnMainLoop` tick
calling `RunLoop.main.run(until: Date())`, one non-blocking pass on the
GTK thread. TRAP for the ledger: on this app, `Task { @MainActor … }`
was a silent no-op before this; if MainActor code ever "does nothing",
check the pump first.

The pump immediately exposed a second latent bug: `store.start()`
(history load) now actually ran — and its `items = page.items`
assignment CLOBBERS any event ingested before the load completes
(feed-smoke leg 1 lost its push to the race). Upstream orders start
before socket accept; the Linux mirror is a readiness gate:
`FeedService.whenReady` queues all six feed verbs (now uniformly
respond-shaped) until the history load finishes — deterministic, no
upstream changes, no boot coupling.

Red-first honored: 3 persistence legs committed failing (`1b00940887`),
then the fix. feed-smoke 22/22; pump side effects sampled clean
(dock-smoke 8, browser-navigation 14). Suite made hermetic: the store
LOADS history at boot by design, so feed-smoke now removes its own
JSONL first — run 2's "failures" were yesterday's history restoring
correctly. Restart-persistence is thereby covered implicitly: run N
sees run N−1's items unless cleaned. Persisted payloads follow
upstream's redaction (tool inputs/results redacted, prompts kept) —
the opt-in unredacted mode remains a deliberate future decision
(lfm-dl ask, roadmap/08).

## 2026-08-18 (night) — kimi was relabeled, not dropped: source fidelity in the feed

First field report to arrive THROUGH the new announce channel (the kimi
session read the feed announcement, probed, and banked a one-line
repro): `_source: "kimi"` was "acknowledged but never listed". The
sharper truth on re-reproduction: the item DID land — mislabeled
`source: "claude"`, workstream `claude-<id>` — because
`WorkstreamSource` lacked a `kimi` case and unknown sources fall back
to claude in the store's item mapping. To every source-filtered query
(feedprobe's per-source verdicts, "check the source field")
mislabeling is indistinguishable from a drop. The absurdity: kimi hook
support (`KimiCodeHookConfig`) lives in the SAME package as the enum
that didn't know kimi. Fix: the case (wire value `kimi`); red-first
suite leg (feed-smoke 24). TRAP worth keeping: the silent
unknown-source→claude fallback swallows attribution errors by design —
the enum's own doc says callers should persist the raw string, which
the store does not; upstream-relevant observation. macos-verify:
PENDING (VM off) — enum-case addition, all found switches carry
`default:`, run at next VM boot.

## 2026-08-18 (late night) — auto-resume: promotes now bring agents back mid-conversation

The macOS `terminal.autoResumeAgentSessions` feature, ported
(features/14, PARITY row, `agent-resume-smoke.sh` 5/5 first run). The
port was cheap because both halves already existed: the shared-CLI
hooks have been RECORDING sessions on Linux all along
(`~/.cmuxterm/<agent>-hook-sessions.json` v1,
`activeSessionsBySurface[<uuid>]` → session id + restorable/lifecycle
records), and SessionStore v3 persists surface UUIDs — so matching is
per-surface exact. New: `AgentResume.swift` (resolver + a
readiness-gated delivery store cloned from the scrollback-replay
pattern), `surfacePTYWrite` extracted as the single typed-input path
(shared-behavior rule), `linux.autoResumeAgentSessions` /
`CMUX_AUTO_RESUME` setting, resume-wins-over-replay in restoreV3.
Security posture: fixed 13-agent command table, ids charset-validated,
the record's own launch command never executed. Suite trick worth
reusing: `CMUX_HOOK_SESSIONS_DIR` fixture store + a stub agent binary
on the instance's PATH proves the typed command end-to-end.

Same session, the ghostty git tension resolved by decoupling push from
promote: the merged fork branch now lives on the remote as
`linux-gtk-embed-next` (staging; `linux-gtk-embed` + submodule pointer
move only after runtime validation). Cadence: re-merge manaflow main
into staging opportunistically — measured cost two hunks per 16.8k
commits.

## 2026-08-18 (later still) — kimi joins auto-resume; two id-shape traps found and gated

The kimi session answered the resume question with a live-verified spec
(`kimi --session <id>`, alias -r/--resume; both session_<uuid> and
legacy ses_<uuid> shapes; store under $KIMI_CODE_HOME with a global
session_index.jsonl) — kimi is now in the resume table
(agent-resume-smoke 8/8, kimi leg included). Two traps surfaced en
route:

1. **Wrapper ids in the claude store.** Four ses_… records (cwd
   ~/lfm-research) sat in claude-hook-sessions.json with VALID
   transcripts but absent from kimi's own index — some claude-compatible
   wrapper records its own id shapes through the claude hooks. `claude
   --resume ses_…` would misfire, so claude records now additionally
   require UUID session ids (suite leg proves the skip).
2. **The stub-vs-rc PATH race.** The kimi suite leg failed while claude's
   passed: spawned shells source rc files which re-prepend real agent
   dirs (~/.kimi-code/bin) ahead of the suite's stub dir. Diagnosed by
   the HUMAN: a (mistakenly non-headless) debug instance popped a real
   kimi trust prompt on the desktop — accidental proof the resume fires
   end-to-end with the real binary. Suites now spawn rc-free shells
   (SHELL=/bin/sh in INSTANCE_ENV) so env PATH survives. Also a fresh
   lesson in the old rule: never hand-roll a probe instance without a
   display override — it pops on the human's desktop.

## 2026-08-18 (post-promote) — auto-resume's first production run; kimi closed the loop

The promote worked as designed: the Claude sessions (this one included)
came back mid-conversation with nobody typing anything — auto-resume's
first production run carried the session that built it. Kimi restored
as a plain shell exactly as predicted (no hook records), which was
fixed live: `cmux hooks setup kimi --yes` (+ codex), then the lost kimi
session resumed by socket-typing `kimi --continue` into its pane.

That immediately surfaced the next real-world shape: kimi's fresh hooks
write the session RECORD (with surfaceId) before filling
`activeSessionsBySurface` — the only key the resolver read. Fix
red-first (agent-resume-smoke 10/10): the resolver now falls back to
scanning records by their surfaceId field, newest updatedAt wins. Also
learned: v1 `cmux send` types literally — a trailing `\n` (unescaped to
CR) is needed to actually execute a typed command.

Recording coverage after tonight: claude, opencode, hermes-agent, kimi,
codex (fresh installs for the last two). The NEXT promote is the first
where kimi survives.

## 2026-08-18 (final) — the resume audit becomes an instrument: debug.resume_plan

The "who would resume" audit graduated from a throwaway session script
to infrastructure, with the drift-proofing insight the user's suggestion
prompted: rather than re-implementing the resolver's gates in a script
(which silently diverges as gates evolve — three were added TODAY), the
app answers with its real code. `debug.resume_plan` runs
AgentResume.resumeCommand per terminal surface; `resume-audit.sh` just
formats. Suite-asserted (agent-resume-smoke 11/11 — the plan leg checks
the verb against the fixture store before any restart). Precedent:
debug.dock / debug.sidebar_rows — measured projections over shared code,
never parallel logic.

## 2026-08-19 — cmux-tui evaluated empirically; three-way COMPARISON.md lands

Upstream's Rust subproject `cmux-tui` (born 2026-07-06 as `mux`, ~30
commits/day) was built and run on this host to ground the strategy
question it raises. Evaluation sandbox: `git worktree add ~/cmux-upstream
upstream/main` + a detached ghostty worktree at upstream's pinned commit
(our shallow ghostty clone can't serve as `--reference`, but held the pin's
objects, so `git worktree add --detach` from it was free). Nothing
installed; binaries are `cmux-tui`/`cmux-tui-hook`, sockets under
`$XDG_RUNTIME_DIR/cmux-tui-<uid>/`, env namespaces verified disjoint from
ours (`CMUX_TUI_*`/`CMUX_MUX_*` only).

Two build traps worth remembering:
- **zig dependency fetch is fragile**: `zig build` of libghostty-vt
  truncated its download of unicode.org's UCD.zip → `ZipNoEndRecord`.
  Fix: `curl -fL --retry 3` the file, verify with python zipfile, then
  `zig fetch <local-file>` *from a directory with a build.zig* to seed the
  global cache by content hash.
- **`cargo build 2>&1 | tail` made a failed build report exit 0** (pipeline
  exit is tail's). Background builds must redirect to a file and echo
  `$?` explicitly.

Smoke (all green): headless `--headless --session eval`; noun-first CLI
`workspace create/list`, `workspace current run -- echo` (typed exit
record retained on the session-owned terminal after its placement count
hit zero — the placement-vs-resource model observed live), idempotent
`server stop` preserving durable topology. The interactive TUI then ran
nested inside a cmux-adw pane (a multiplexer inside the multiplexer).
Send-verb aside, verified while launching it: macOS `send` also appends
no newline — CLI `unescapeSendText` (CLI/cmux.swift:17557), macOS
`v1UnescapedSendText` (TerminalController.swift:13143), and our
`sendInput` (ControlProtocol.swift:237) are byte-identical `\n`→CR
unescapes; `cmux send ... "cmd\n"` is the execute form. Docs examples
showing bare `send "echo ok"` mislead agents into typing-not-running.

Deliverable: **docs/linux-port/COMPARISON.md** — stamped three-way
concept comparison (cmux-adw · cmux-macos · cmux-tui @ 786a35d099),
grounded in a full read of cmux-tui's docs/ + spec/ (two Explore
subagents) plus our parity corpus. Headline finds: upstream develops a
**native macOS frontend over the Rust core in the private repo
`manaflow-ai/cmux-lite`** (the monolith may become the legacy target);
render-mode frontends have no mouse/focus input yet (vNext), so a GUI
frontend today would keep a local VT anyway; the core has no desktop
integration or embedded browser by design — exactly our strongest
subsystems. Recommendation recorded in the doc: stay on the macOS parity
track, re-survey monthly, filter big investments by "would this survive a
move onto the core".

## 2026-08-19 (later) — CmuxLite recovered from public history and read

Follow-up to the COMPARISON work: cmux-lite (upstream's private native
frontend over the Rust core) turned out to have lived **in-tree** for its
first five days — `cmux-tui/frontends/swift/CmuxLite/`, 2026-07-13
(`a0c177ecc4`) to 2026-07-18 (`ecebdbb64b`, PR #8305 moved it out). The
last public state was extracted via `git archive ecebdbb64b^` into
`~/cmux-lite-snapshot/` and structurally read end-to-end (report distilled
into COMPARISON.md Appendix A). Headline numbers: 9,252 LOC / 111 files,
zero external deps, render-mode-only client whose entire terminal
renderer is 418 lines because the core does all VT parsing; 16 wire
commands; no tree deltas (full re-snapshot on 4 event names); one socket
per visible pane. The hard-won parts are resize echo-suppression and
optimistic split-ratio commit; the frozen scaffolding (Ghostty
palette/selection parsed with tests but zero consumers) marks exactly
where public work stopped. Key strategic delta: CmuxLiteCore (4.5 kLOC)
is platform-free Swift — a Linux frontend could reuse most of it, so the
"frontend over the core" cost estimate drops to ~9 kLOC total / ~3 kLOC
hard. Recommendation unchanged; starting points recorded in the appendix.

## 2026-08-19 (deep parity audit) — one month of upstream drift mined; own drift fixed

The requested deep 2-way check ran as a three-way source mine of upstream
25dc913922 (merge-base, 2026-07-16) → 786a35d099 (2026-08-18): 4,067
commits, releases 0.64.20/21/22, three parallel Explore miners (shared
CLI, served dispatcher, schema/shortcuts/panels surface). Durable
distillation: **docs/linux-port/DRIFT-2026-08.md** (PARITY now carries a
baseline note; five new Now rows + four Next rows in GAPS).

Found and fixed in our tree the same session:
- **capabilities advertise drift (7 methods)** — `debug.resume_plan` and
  all six `feed.*` were dispatched but unadvertised;
  `capabilities-sweep.py` (the tripwire built for exactly this) flagged
  it and now exits 0 again. Fix in ControlProtocol.swift's methods
  array; shim-linked build green.
- **verified non-bug:** upstream fixed a UTF-8-across-read-boundary
  framing bug (ControlClientLineReader) — our ControlSocketServer already
  accumulates bytes and decodes per completed line; no action.

Headline hidden edges now on record (see DRIFT for the full table):
upstream inverted `workspace.group.delete` to non-destructive-by-default
and made anchor-close PROMOTE instead of dissolve (we implement both old
contracts — bare delete on our port destroys workspaces upstream keeps);
destructive verbs fail closed on stale explicit surfaces (#9422) where we
still fall back to focused; `feed.push` grew an id-less form that must
get NO reply; `system.capabilities` gained a feature-token array;
`system.tree` gained `layout`; Dock topology joined the main list verbs
with `dock_scope` and macOS now PERSISTS Dock panes; `equalizeSplits`
was silently rebound (old chord = new font zoom); panel types 11→15;
shortcut registry 125→145; `surface.resume.*` grew the `restore_record`
that the new shell-free `cmux restore` verb requires. Zero methods were
removed or renamed — the whole risk is semantic.

## 2026-08-19 — the olmo loop files asks at the desk; two land, one was already fixed

First structured asks THROUGH the channel (relayed file, three items,
evidence-isolated). Reproduction before implementation paid off again:

1. **kimi task events "drop"** — already fixed: their evidence predated
   the kimi source-relabel fix, which had been masking their own
   verification (probes landed as claude). On the current binary
   `hooks feed --source kimi --event TaskStarted` lands as kimi/toolUse
   (classifier maps unknown agent-native names to PreToolUse telemetry)
   and raw `Notification` lands as toolResult "notification" — both
   kind-mappings now documented in the cmux-feed skill.
2. **Unknown `_source` → claude** (authority inversion): fixed —
   `unknown` + `cmux` join WorkstreamSource; the store fallback is
   `?? .unknown`. Deliberate shared-code divergence from upstream's
   `?? .claude`, PARITY-noted, upstream candidate.
3. **Socket-input tagging**: every successful pty text write (send
   verbs — v1 send now routes through the shared surfacePTYWrite too —
   and auto-resume) emits a metadata-only feed event under workstream
   `cmux-socket-input`: surface id + byte count, NEVER content.

feed-smoke 29/29 (4 legs red-first; one leg bug of my own — forgot the
v2 result envelope — found by testing the test against a --keep
instance). agent-resume 11/11 unaffected. Server-side fixes reach the
daily at the next promote; the CLI-side behavior is already live.

## 2026-08-20 — ring leg 3 + raw-push tool_input shape trap

Answered the olmo loop's thread-ring-qvision leg 3 (three wire questions
for the cmux desk: feed-as-bus reading, `_source` post-promote status,
feed→MQTT mirror placement) as one feed letter into that workstream.
Measured before answering: on the running daily an unregistered
`_source` still lands as `claude` (process predates commit 9cb1e8d7c6;
fix activates at the next promote), and the fix covers raw `feed.push`
because it lives in `WorkstreamStore.makeItem`, the single ingestion
point. Mirror verdict: olmo-side consumer against the JSONL (feed.list
is a capped projection); no broker inside cmux.

Trap found by hitting it: raw `feed.push` `tool_input` must be a JSON
**object** — a pre-encoded JSON *string* is re-encoded by the wire and
the item's visible text becomes the raw escaped JSON. The malformed
letter stayed in the workstream (append-only), superseded by a marked
letter of record. Both cmux-feed skill forks now prescribe the object
form and show it in the example push.

## 2026-08-20 — first second-machine deployment (x12vm, toolbox route)

The port now runs on a second machine: hias's Fedora 42 VM, via a
Fedora 43 toolbox (F42's dnf swift-lang 6.0.3 predates our
swift-tools-version 6.1; the VM stays untouched until its backup +
upgrade). Full VTE build: 140 s / 1351 targets on 8 VM cores, zero
unresolved libs. Ghostty shim WITHOUT zig: copying the host's
`zig-out/{include,share,libghostty-gtk.so}` (~130 MB, Fedora 43 → 43
toolbox ABI match) + `dnf install gtk4-layer-shell` + `CMUX_GHOSTTY=1
swift build` (19.5 s) produced a fully linked shim binary — the entire
zig toolchain, 20-min build, and 6 GB cache were unnecessary. Desktop
entry via `install-desktop-entry.sh` with a `toolbox run` Exec prefix
(validates clean; GNotification id match intact). Recipe now in
linux/README.md "Deploying to another machine".

Traps banked: (1) `install-desktop-entry.sh` had never been executable
despite the README's `./` invocation — exec bit committed; (2) plain
`swift build` on a shim deployment silently reverts to VTE-only — the
flag is per-rebuild; (3) user configs: `~/.config/cmux/cmux.json`
copies over safely (`terminalBackend: ghostty` is inert on VTE-only
binaries — the whole ghostty path is `#if canImport(CGhosttyEmbed)`),
and `~/.config/ghostty/` only takes effect in shim builds. Flatpak
remains the real packaging answer; this run is its requirements list.

Addendum, same day: the shim build "wouldn't start" on the VM — root
cause was NOT the shim. The morning's VTE instance had hung at window
teardown inside Mesa's venus (virtio-GPU Vulkan) driver
(`gtk_popover_unrealize → gsk_gpu_renderer_unrealize →
gdk_vulkan_context_wait_present → vn_WaitForFences`, main thread
nanosleep-polling a fence that never signals) and kept owning
`com.manaflow.cmux` on the session bus — every subsequent launch timed
out with `Failed to register` after ~25 s. Diagnosis path worth
remembering: journal shows only the registration timeout; `busctl
--user list` names the squatting pid; `eu-stack -p` INSIDE the toolbox
symbolizes where host gdb cannot. Fix: kill the wedged pid, reinstall
the desktop entry with `env GSK_RENDERER=ngl` (GL/virgl instead of
Vulkan/venus). README deployment section carries the workaround.

Second addendum: the GSK_RENDERER=ngl fix was itself broken — `env
GSK_RENDERER=ngl toolbox run …` never delivers the variable because
`toolbox run` scrubs the caller's environment (verified empty in
/proc/<pid>/environ; the relaunched app hung again in vn_WaitForFences,
this time tearing down a tooltip's own Vulkan context). Working form
puts env INSIDE the container — `toolbox run --container cmux env
GDK_DISABLE=vulkan GSK_RENDERER=ngl <binary>` — and GDK_DISABLE=vulkan
is the load-bearing half: popovers/tooltips get their own GDK draw
contexts, so pinning the GSK renderer alone still leaves Vulkan paths.
Verified healthy: both vars in the live environ, main thread idle in
ppoll. Lesson: verify env fixes against /proc/<pid>/environ of the
running process, never against the .desktop file.

## 2026-08-20 — Flatpak round 1: first build green, socket reachable from host

Flatpak scoping increment (features/15): manifest + pinned driver
(`linux/scripts/flatpak-build.sh`) + harness-contract feature doc.
First `flatpak-builder` run succeeded on the FIRST attempt —
org.freedesktop.Sdk.Extension.swift6//25.08 ships Swift 6.3.3, vte
0.82.3 as a module, WebKitGTK already in org.gnome.Platform//49, Swift
runtime bundled to /app/lib. Live probe: host CLI pinged the sandboxed
instance through $XDG_RUNTIME_DIR/app/com.manaflow.cmux/flatpak.sock
(zero extra permissions) — the round-2 socket-reachability question
answered itself. Driver `run` hard-codes instance isolation (own app
id, own session DIR): with --filesystem=home an unisolated flatpak
would prune the daily's scrollback store (2026-07-22 class). Full
probe log + harness lessons (incl. the grep-for-error false-positive
on our own "ERROR: …" string literals) in features/15.

## 2026-08-20 (evening) — Flatpak round 2: host shells, offline deps

Panes in the flatpak are real host dev terminals now: probe shows
`hias@fedora-11:~$` — host bash, user PS1, driven closed-loop over the
new default socket ($XDG_RUNTIME_DIR/app/<id>/cmux.sock). One shared
spawn rewrite (FlatpakEnv.spawnArgv) serves shell/respawn/dock paths;
session state self-isolates (cmux-flatpak dir); the user's shell
resolves host-side; job control comes from util-linux `script` when
the host has it (runtime-probed, graceful degradation). Dependency git
traffic is fully local (bare-repo mirrors + SwiftPM set-mirror) after
aparoksha.dev 504s killed three builds — the round-3 offline story
landed a round early. Twelve builds, seven verified traps: the full
failure catalog (module-cache staleness, ambient-env forwarding,
mirror-name identity corruption, rofiles-fuse leftovers, self-matching
monitors, restored-scrollback masquerade) is in features/15 — written
as harness input, per hias's reproducibility requirement. Host build +
feed-smoke stayed green throughout (spawn passthrough outside flatpak).

## 2026-08-20 (night) — three guards after the VTE/resume incident

Root-caused the morning's double failure (daily came up VTE-only; agent
auto-resume dead in every workspace) and closed all three holes:

1. **Silent backend downgrade.** `swift build` WITHOUT `CMUX_GHOSTTY=1`
   produced a VTE-only binary — an agent compile-check did exactly that,
   and start.sh's fallback started the daily on it without a word. Fixed
   at the source: `Package.swift` now AUTO-LINKS the shim when
   `ghostty/zig-out/lib/libghostty-gtk.so` exists (`CMUX_GHOSTTY=0`
   forces VTE-only, which is what the Flatpak build uses;
   `CMUX_GHOSTTY_OUT` relocates the shim tree for out-of-repo builds).
   Backstop: `scripts/shim-guard.sh` compares a binary's linkage against
   the configured backend and REFUSES the start/promote — wired into
   start.sh (replacing the silent fallback) and promote.sh. Covered by
   `tests/shim-guard-smoke.sh` (6 legs, red-first).
2. **Auto-resume wrote into a pty with no shell.** The real bug behind
   "all resume automatizations did not work": Ghostty gates delivery on
   "io running", but the VTE branch of `readyForReplay` returned true as
   soon as the WIDGET existed — and `vte_terminal_spawn_async` is async,
   so the resume command was written into a pty whose child had not
   started and was swallowed. New `readyForPTYWrite` gates typing on the
   spawn callback's pid (scrollback replay keeps the old, display-level
   readiness so replayed text still lands BEFORE the first prompt).
3. **The suite could not have caught either.** agent-resume-smoke ran
   whichever backend happened to be linked (silently), and its stub
   agents lost the PATH race under Ghostty, which spawns a LOGIN shell
   that reads ~/.bashrc (`~/.kimi-code/bin` prepended → the real kimi
   answered the resume). Now: a backend MATRIX (re-execs once per
   backend the binary supports) plus a throwaway rc-free HOME. Result:
   11/11 on ghostty AND 11/11 on vte — the VTE column was 5/11 before
   the fix, i.e. the suite is now the regression test for (2).
   `tests/lib.sh` gained `CMUX_TEST_BUILD_DIR` so a suite can be pointed
   at a scratch build instead of `.build` — the daily promotes from
   `.build`, so suites must never rebuild it into another flavour.

## 2026-08-20 (night) — Ghostty inside the Flatpak

The flatpak now ships Ghostty and its panes are HOST shells: probe shows
`hias@fedora:~$`, Fedora (not the GNOME runtime), 28 PATH entries, git +
swift resolvable — a Ghostty-rendered pane that is also a real dev
environment. Modules: `gtk4-layer-shell` v1.3.0 (absent from the GNOME
runtime) and `ghostty-shim`, which builds the shim FROM SOURCE in the
sandbox with sha256-pinned Zig 0.15.2 — the host-built .so cannot be
copied in (runtime glibc is older than Fedora's), unlike the toolbox
deployment earlier today. `Package.swift` gained `CMUX_GHOSTTY_OUT` so
the build links the shim from /app.

Two traps, each costing a build. (1) `-Doptimize=ReleaseFast` — my
"improvement" over the validated recipe — SIGSEGV'd in
ghostty_embed_init; the app died with NO stderr and only a stale socket,
and `coredumpctl info` named libghostty-gtk.so in frame #0. Match the
validated recipe. (2) Host shells for Ghostty panes are GHOSTTY's job:
it ships FlatpakHostCommand (src/termio/Exec.zig) behind
`-Dflatpak=true`. Our own `flatpak-spawn --host` wrapper (which the VTE
path genuinely needs) fails by construction there — Ghostty runs the
command ON THE HOST, where flatpak-spawn has no portal: "Can't find
bus", shell exits, pane answers `unavailable: Surface shell has exited`.
Diagnosis that cracked it: dump the pane's own env (PATH=/app/bin, no
DBUS, no HOME) and compare with a VTE pane in the SAME build (full env).
So the flatpak has TWO working configurations: Ghostty panes (host
shells via Ghostty's portal integration) and CMUX_TERM=vte panes (host
shells via our wrapper). agent-resume matrix stayed 11/11 on both
backends after the revert.

## 2026-08-21 — browser --full-page was never wired (and two silent-wrong-answer traps)

A question about full-height screenshots turned up a bug of our own:
`--full-page` has been in the CLI help since 2026-07-21 and the server
has honoured `full_page` since the same commit
(`WEBKIT_SNAPSHOT_REGION_FULL_DOCUMENT`) — but the CLI never parsed the
flag, so every "full page" capture was a viewport shot. Nothing failed;
the PNG just quietly contained less than it claimed. Fixed red-first
(browser-navigation-smoke gained a tall fixture page + a height
assertion; 15/1 red, 16/0 green). Measured: 3000px document → 6000px PNG
(captures are DEVICE pixels, 2x here) vs 1324px viewport.

Worth stating plainly because WebKitGTK is ahead of WKWebView here:
full-document capture is a native one-enum feature on our side, where
macOS has no clean equivalent. Same for the interaction-recording idea —
the user-content-manager script channel we already use for console
capture is the ready-made path for DOM-level interaction traces.

Second trap, still open (GAPS row annotated): asking for a screenshot of
a BACKGROUND-workspace surface does not surface the server's
`invalid_state`; the CLI returned a plausible PNG of a different,
visible pane. That is how the first measurement in this investigation
came out wrong (identical dimensions for viewport and full-page), and it
is a worse failure mode than an error. Mechanism not yet isolated.

Same night, follow-on: a sibling session verified the --full-page fix and
reported that full-page HANGS with no error on Wikipedia-scale documents
(~40k CSS px). Bisected: synthetic pages captured fine at 40k, 100k, and
3000x40000 (120 Mpx, ~480 MB raw) in seconds — but only because probes
run under Xvfb SOFTWARE rendering. The daily runs GTK's GPU renderer,
where `GL_MAX_TEXTURE_SIZE = 16384` (AMD Radeon 8060S); 40k CSS px at 2x
is 80k device px, five times the ceiling, and WebKitGTK's snapshot
callback then never fires. Our part of the bug: the screenshot path had
NO server-side deadline, so the request waited forever. Added a one-shot
guard (callback vs 20s deadline, exactly one answers) returning a
`timeout` error that names the texture-size cause. The capture itself
still cannot succeed above the ceiling — GAPS rows added for the real
fix (tiling) and for the missing `browser.viewport.set`.

Method note worth keeping: "cannot reproduce" was wrong-headed here until
the renderer difference surfaced. A probe under Xvfb/llvmpipe is not a
probe of the user's GPU path, and for anything that allocates large
buffers that difference decides the outcome.

## 2026-09-01 — system.top + the shim's pid accessor (one increment)

`cmux top` answered `unknown_method`, which GAPS had parked under "only
if needed". A codex session needed it — and reading the CLI showed the
verb has a SECOND consumer that matters more than the task-manager view:
`resolveAgentProcessTerminalBinding` asks system.top "which surface owns
this pid" to OVERRIDE a stale/leaked CMUX_SURFACE_ID (the "codex jumble
class"). On Linux that correction could never fire.

Shipped together, because the human half without the pid half would have
left the useful half dark on the backend the daily actually runs:

- ghostty shim: `ghostty_embed_surface_pid` (fork `hiasihaho/ghostty`,
  branch `linux-gtk-embed`, commit 3b5017524) — walks
  CoreSurface.io.backend.exec.subprocess.process.fork_exec.pid, and
  returns -1 for every unknowable case (no core, unspawned, exited, or
  Flatpak host-spawn in another pid namespace).
- `SystemTop.swift`: /proc snapshot, ppid child index, subtree walk,
  aggregates. CPU% is cumulative-over-lifetime (what `ps %CPU` reports),
  NOT sampled — sampling would mean sleeping on the GTK main thread.
- `system.top` in the protocol, shaped as the CLI consumes it
  (windows → workspaces → panes → surfaces + top_level_pids/processes).
- `SurfaceRegistry.childPid(for:)` unifies VTE (spawn callback) and
  ghostty (shim) so both backends answer the same question.
- Suite `system-top-smoke.sh`: 10/10, and it SKIPS attribution honestly
  when the shim predates the accessor.

SAFETY, the reason this took the shape it did: the running daily has
`ghostty/zig-out/lib/libghostty-gtk.so` MAPPED (4 regions). Rebuilding it
in place can SIGBUS a live instance. So the shim was built to a SIDE
prefix (`zig-out-dev`), cmux was built with `--scratch-path` against it,
`scratch.sh` gained `CMUX_TEST_BUILD_DIR`, and the canonical `.build` and
`zig-out` were never touched (inode/mtime verified unchanged throughout).

The Swift side resolves the accessor by **dlsym**, deliberately: a
link-time reference would break `swift build` against any checkout whose
zig-out predates the accessor — turning a capability upgrade into a build
break and forcing a shim rebuild at a moment the operator did not choose.
With dlsym an old shim yields nil = "pid unknown" (verified live: verb
answers, pids `[]`, no crash), and attribution lights up by itself once
the shim is rebuilt.

ACTIVATION (operator's choice, not done): rebuild to the side prefix,
then `mv` it over the canonical path — a rename is atomic, so a running
instance keeps its old inode and cannot be hurt:
    zig build lib-gtk -Dapp-runtime=gtk -Dversion-string=1.3.0-dev --prefix ghostty/zig-out-dev
    mv ghostty/zig-out-dev/lib/libghostty-gtk.so ghostty/zig-out/lib/libghostty-gtk.so
    cp ghostty/include/ghostty_gtk_embed.h ghostty/zig-out/include/

Follow-up the same day: the Flatpak limitation is fixed properly rather
than documented. Ghostty's portal path always KNEW the child's pid
("Process started with the given pid on the host") — the shim was
discarding it. It now reports that pid, and cmux labels the payload
`pid_namespace: host|local` and reads the HOST's /proc through
`flatpak-spawn --host` (one spawn per snapshot, 2s TTL, 3s hard timeout,
stat-only to keep the transfer small). No new permission: the portal
talk-name is already how pane shells reach the host.

The label is the load-bearing part. A pid crossing a namespace boundary
unlabelled is exactly how plausible-but-wrong attribution is made: inside
the sandbox those numbers resolve to unrelated processes. VTE panes in a
Flatpak stay `local` — their pid is the in-sandbox flatpak-spawn wrapper.

## 2026-09-01 — flatpak: lost cwd, build stamp, opencode plugin, hooks

Chasing "auto-resume does not work in the VM flatpak" found THREE separate
things, only one of which was auto-resume:

1. **Lost working directories (the real bug).** Ghostty's `setupBash`
   verified its integration script with `openFileAbsolute` before setting
   `ENV`. Under Flatpak that check runs INSIDE the sandbox against the
   HOST-visible resources path, which flatpak masks — so it failed for a
   file the host shell reads fine, integration was silently disabled and
   `ENV` removed. OSC 0 (title) kept working, OSC 7 (cwd) never fired, and
   every restored workspace came back at $HOME. Fixed in the shim
   (`c3c5c64a1`): under Flatpak trust the path instead of testing it from
   the wrong side. VERIFIED on x12vm: a fresh pane's `cd /var/tmp` now
   lands in the session file (was: 8/8 surfaces pinned at /home/hias).
2. **Auto-resume had nothing to resume.** The VM had NO agent hooks at all
   (`~/.claude/settings.json` empty of hooks) because claude's hooks are
   normally injected by the cmux claude wrapper. Installed the same set the
   daily uses; documented as the fourth provisioning step in features/15.
   The chain: SessionStart writes the record, Stop WITH A TRANSCRIPT flips
   `isRestorable`. Synthetic probes stay non-restorable by design — which
   is why my first two probe records correctly did not resume.
3. **`cmux hooks setup` aborted on flatpak-only machines** — the bundled
   `opencode-plugin.js` was not shipped. Now installed at
   `/app/share/cmux/`, and the CLI searches `../share/cmux` relative to its
   binary.

Also landed: **build stamps**. `system.build` + `BuildInfo` report git sha,
ghostty sha, build time and an explicit uncommitted-file count, written by
the driver and installed beside the binary; dev builds say `dev`. hias's
idea, and it earned itself immediately — the first stamp read "+5
uncommitted", so the build was redone from a committed tree.

Safety note for the whole day: the daily was never disturbed. It has
`ghostty/zig-out/lib/libghostty-gtk.so` MAPPED, so every shim build went to
`zig-out-dev` (side prefix), cmux test builds used `--scratch-path`, and
`scratch.sh` gained `CMUX_TEST_BUILD_DIR`. Canonical inode verified
unchanged (17049392, July) at every step.

### swap-shim.sh: the shim swap, wrapped (2026-09-01)

The pending activation of the new shim was a hand-run `mv` in a doc — a
recipe whose safety depends on the operator remembering WHY it is a
rename. `linux/scripts/swap-shim.sh` is that recipe with its reasons
enforced:

    linux/scripts/swap-shim.sh --dry-run     # the plan, changes nothing
    linux/scripts/swap-shim.sh               # swap + verify + promote
    linux/scripts/swap-shim.sh --no-promote  # swap now, restart later
    linux/scripts/swap-shim.sh --rollback    # put the previous shim back

What it enforces, each guard paid for by something that has bitten:

- **rename, never overwrite.** The installed file is moved aside to
  `libghostty-gtk.so.pre-<utc>` before the new one is renamed in, so a
  running instance keeps its inode and its mapping stays valid. (Writing
  over a mapped `.so` SIGBUSes the process that maps it — the reason the
  whole side-prefix dance exists.)
- **self-hosting guard BEFORE any mutation.** promote.sh has its own, but
  it would fire after the swap and leave the operator half-done.
- **export-regression guard.** A shim missing a symbol the installed one
  exports is a downgrade or a broken build; refused unless `--force`,
  with the lost symbols named. Gained symbols are announced.
- **dlopen verification** in a throwaway python3 process (RTLD_NOW, plus
  a lookup of the symbols cmux resolves) — stricter than `ldd`, and
  applied to the incoming file BEFORE it goes near the canonical path.
  Repeated after installation, with an automatic rollback if it fails.
- **staleness and filesystem checks**: an older side build, or prefixes on
  different devices (where `mv` degrades to a copy), stop the run.
- share/ghostty drift between the prefixes is reported, not swapped: the
  shell-integration scripts and themes belong to the same build as the
  `.so`, but a half-updated resources dir is its own confusion.

Suite `swap-shim-smoke.sh`: 24/24 on fake libraries built with gcc — no
instance, no display, and the real `zig-out` untouched. The load-bearing
assertion is that the OLD inode is still found under the backup name
after a swap; that is the property protecting a live daily.

## 2026-09-01 — passkeys P0: the WebDriver virtual-authenticator path is dead

Analysis landed in PASSKEYS.md; the P0 probe (`linux/tests/webauthn-probe.sh`,
attach-mode against an isolated instance, same harness as webdriver-smoke)
settled the one empirical question in half an hour:

- `POST /session/<id>/webauthn/authenticator` → **`unknown command`**.
  Forensics: `strings /usr/bin/WebKitWebDriver | grep -ci webauthn` → 0,
  while `libwebkitgtk-6.0.so.4` carries 14 `VirtualAuthenticator` strings.
  The W3C WebAuthn extension exists in the library's internal Automation
  backend, but the REST→Automation mapping is not compiled into the GTK
  driver front-end. Nothing to configure around.
- Even inside a live automation session, pages see
  `navigator.credentials: undefined` — the WebAuthn runtime feature is
  off in this build regardless (no `WebAuthenticationEnabled` preference
  string exists to flip).

Two ends, both closed ⇒ the polyfill client layer (PASSKEYS.md option B)
is the only viable path, and it must bring its own virtual-authenticator
story for testing. The probe script stays: it becomes the regression
suite for the client layer (same fixture, our bridge instead of the
driver's endpoints). Trap for the file: a probe whose negative outcome
is a *finding* exits 0 with a VERDICT line, unlike gate suites — don't
wire it into run-all as a pass/fail gate in its current form.

## 2026-09-01 — passkeys P1a: cmux panes speak WebAuthn (webauthn.io verified)

Same-day follow-up to the P0 refutation: the client layer + software
authenticator landed behind `CMUX_WEBAUTHN=1`. A real relying party
accepted us end-to-end — webauthn.io registered our credential and
verified our assertion signature ("You're logged in!", transports
`['internal']`, zero AAGUID, attestation `none` — exactly what we
advertise). WebKitGTK browsers now have passkeys before Epiphany does.

Shape (PASSKEYS.md §4 B+C): document-start user script (top frame,
secure contexts) DEFINES `navigator.credentials`/`PublicKeyCredential`/
response classes — on Linux there is nothing to patch, unlike macOS's
relay which wraps a live WKWebView API — and bridges create/get over a
reply-capable `cmuxWebAuthn` script-message handler (first use of
`register_script_message_handler_with_reply` in the port; the
`postMessage`-returns-a-Promise contract removes the macOS
CustomEvent/acknowledge dance entirely). Swift owns origin truth
(`webkit_web_view_get_uri`, never page data), rpId validation
(host-or-dotted-suffix), consent (AdwAlertDialog per ceremony;
`CMUX_WEBAUTHN_AUTOAPPROVE=1` for suites/dev), and the authenticator:
P256/ES256 via swift-crypto, hand-rolled canonical CBOR (the four
structures WebAuthn needs, nothing more), resident keys in a 0600 JSON
vault (`CMUX_WEBAUTHN_VAULT` override; default beside the session
file). signCount stays 0 (Apple's choice — a moving counter turns vault
restores into RP clone-detection lockouts). One credential per
(rpId, userHandle), replace-on-re-register, excludeCredentials →
InvalidStateError.

Suites: `webauthn-smoke.sh` (10 — flag-off negative, API surface,
create/get, vault perms, duplicate rejection, and an in-suite Python
RELYING PARTY that parses the CBOR attestation, checks
rpIdHash/flags/credId, extracts the COSE key and verifies the ES256
assertion signature — ceremony bugs cannot hide behind a happy DOM) and
`webauthn-live.sh` (the webauthn.io drive as a repeatable proof script;
network-dependent, so not a gate).

Traps paid for this session:
- **Port 8443 is a common HTTPS-alt port** and a daemon on the dev host
  held it: every fixture `http.server` died EADDRINUSE and the pane
  loaded the stranger's 400 page — `browser url` reported the fixture
  URL, evals ran fine, only selector verbs failed ("not found or not
  visible"), five assertions red for unrelated-looking reasons. The
  suite now curls its own fixture for a marker before trusting the port.
- **Session restore poisons `list-panes | tail -1` surface targeting**:
  the restored copy of the fixture pane answers eval but fails
  visibility-gated verbs. Take the ref from the `browser open` reply
  itself, and `rm $SESSION` between same-suite instance restarts.
- **corelibs-foundation's `replaceItemAt` wants an existing destination**
  — first-ever vault save threw, surfaced as UnknownError at the page.
  `rename(2)` is atomic and indifferent; ceremony errors now also log
  to the instance stderr (generic toward the page, specific in the log).
- **swift-crypto pulls libswiftObservation onto CmuxAdw's link line** →
  the known Fedora `swift::threading::fatal` undefined-ref; CmuxCLI's
  `--allow-shlib-undefined` now applies to both targets (hoisted into a
  manifest constant — inlining the concatenation blew the manifest
  type-checker's budget, a new failure mode for Package.swift edits).
- `cx browser eval` cannot start with a bare top-level `await` — wrap in
  an async IIFE (the implicit-async-function wrapper rejects it).

Restored panes get the polyfill for free (verified — the factory funnel
covers adoption/restore). Localization note: the consent dialog strings
follow the port's current plain-literal precedent (the Linux port has no
localization catalog yet — pre-existing gap, now with one more surface).

## 2026-09-01/02 — the daily wedged: GL realize/unrealize churn, and the directories it took with it

Symptom: hias's UI froze while the CLI kept answering. PID 14071, state
`Rl`, main thread spinning. Diagnosis by the k3 desk (workspace:11),
consequence analysis and restart flow by this desk; both halves here so
neither has to be rederived.

**The stacks** (`gdb -p <pid> -batch -ex "thread 1" -ex bt -ex detach`,
read-only). The thread OSCILLATED between two chains — sample several
times or one sample misleads (early samples caught it in `ppoll`,
looking healthy):

    GL teardown (the spin):
      gtk_widget_unrealize -> gtk_gl_area_unrealize -> gdk_gl_context_dispose
      -> eglDestroyContext -> dri2_destroy_context -> st_destroy_context
      -> _mesa_HashWalk(Locked) -> st_texture_release_context_sampler_view

    Vulkan attach (the setup half):
      gtk_popover_realize -> gsk_gpu_renderer_realize
      -> gsk_renderer_new_for_surface_full -> gdk_draw_context_attach
      -> gdk_vulkan_context_surface_attach
      -> terminator_GetPhysicalDeviceSurfaceFormatsKHR
      -> wsi_wl_surface_get_formats -> wl_display_roundtrip_queue

**The driver**: `SurfaceRegistry.realizeHiddenGhosttys`
(TerminalSurfaces.swift:161, called from `TerminalStackWidget.sync` at
:623, and from ControlProtocol.swift:2238). It is the ONLY cmux frame in
the stack — everything above is GTK/GSK/Mesa — and it calls
`gtk_widget_realize` on every unmapped Ghostty GLArea on EVERY sync, by
design: its own docstring says "Idempotent; runs at the end of every
sync", and `realizeSubtree` (:181) walks the whole subtree because
`gtk_widget_realize` realizes ancestors, never children. AdwTabView page
churn and notification popovers supply the unrealize half, so each cycle
pays a full Mesa/Vulkan context setup+teardown. Confirmed shipped, not
new work: `info functions realizeHiddenGhosttys` against the LIVE wedged
process. (k3 cited :157/:611 from the wedged build; same function and
call pair, three lines off in today's tree.)

**Ruled out, with the evidence — the disproven theories are worth as
much as the finding:**

- k3's uncommitted P1b files: touch only the WebAuthn vault path, and
  the wedged binary predates them.
- A notify-path fault (this desk's theory): a SYMPTOM. Socket commands
  run through `ControlSocketServer.dispatchOnMainLoop`, which schedules
  the work with `Idle{}` and blocks the socket thread in
  `response.wait(seconds:)`. A wedged main loop means the idle closure
  never runs, so the timeout NAMES THE CALLER, NOT THE CAUSE.
- 198 `(deleted)` mappings (qmp desk's reading): the normal result of any
  rebuild since process start — `swift build` replaces the binary on
  disk and the running process keeps its inode. The one named hazard
  (rebuilding the shim over a mapped `zig-out`) was checked and had NOT
  fired: `libghostty-gtk.so` mtime 2026-07-22, inode live.
- `set_agent_pid "not implemented"`: unrelated known gap, noise.

**What the wedge took with it: every pane's working directory.** After
the restart all ~10 agent panes came back at `$HOME` and `claude
--resume` failed, because the transcript folder is derived from cwd.

The first suspicion was `0a26e5eb55` ("flatpak: fix lost cwd"), whose
commit message describes this exact symptom. **It does not transfer to
the host build**: the fix is `if (comptime build_config.flatpak)`, a
COMPILE-TIME constant set by `-Dflatpak=true`, so the checkout build
takes the original `openFileAbsolute` branch unchanged. Verified live on
an isolated scratch instance with the 2026-07-22 shim (daily untouched):
spawn a workspace at `/var/tmp`, `cd /usr/share/doc` in the pane, force
`session.save` — the record reads `/usr/share/doc`. **Host OSC 7 works.**
A second restart on a swapped shim would have fixed nothing.

The real mechanism is an EMPTY record, not a wrong one. Save side:
`currentDirectory(for:) ?? surface.workingDirectory` (SessionStore:239).
Restore side: `workingDirectory.isEmpty ? homeDirectoryForCurrentUser :
workingDirectory` (SessionStore:481). A Ghostty surface whose GLArea is
UNREALIZED has no core surface, so its `pwd` property is empty and
`currentDirectory` returns nil; with an empty model value too, `""` is
persisted and silently becomes `$HOME` on the way back. Unrealized GL
areas at save time is precisely the driver above — so the cwd loss is a
CONSEQUENCE of the wedge, not a second bug. Not provable after the fact
(the pre-restart file was overwritten); the dispositive check would have
been whether promote printed its `session.save` fallback note.

**SIGTERM, and why a wedged daily is recoverable at all**: neither the
app nor GLib installs a SIGTERM handler (the only exit hook is
`SessionExitSave` on GTK `close-request`, a different path), so SIGTERM
uses the kernel-default disposition and terminates immediately — a
spinning userspace loop does not block a default-disposition signal. No
`kill -9` needed. The cost is skipping the close-request exit-save,
which is exactly why `promote.sh` does `session.save` over the socket
FIRST — and that save can itself time out on the wedged loop, which
promote already tolerates.

**The restart** ran as `cd ~/cmux && linux/scripts/promote.sh` from a
TTY, deliberately WITHOUT `--test` (15 heavy suites run before the kill,
competing with the wedged process; the build is already fail-closed) and
deliberately WITHOUT the shim swap or the latch fix — one variable, so
that a recurrence stays attributable. It restored layout and scrollback;
only the directories were lost.

**Still open** (each on its own commit, deliberately not folded):
the latch (k3 owns: `realizeHiddenGhosttys` should record which surfaces
it has already started and skip them, and defer while popover/tab churn
is in flight; red-first repro = count `realizeSubtree` calls per surface
across N syncs, or sample main-thread CPU across popover/workspace churn)
and the cwd hardening (this desk, GAPS row). `GDK_DISABLE=vulkan` was
considered and rejected for tonight: the spin appears in BOTH the Mesa
teardown and the Vulkan attach, so it removes at most half the cycle —
it is experiment #2 if the wedge recurs, never a fix.

### cwd hardening: never persist "unknown" as a fact (2026-09-02)

The wedge post-mortem above left one actionable row; this closes it.
Two changes, both small, both aimed at the same failure shape — a
TRANSIENT "cannot answer right now" being written down as a PERMANENT
fact:

- `SurfaceRegistry.currentDirectory` now remembers the last non-empty
  directory per surface and returns it when the widget cannot answer.
  The live read moved to a private `liveDirectory`; eviction rides on
  `unregister`. All eight callers benefit (session save, split
  inheritance, pane search, tab titles) because a stale-but-real
  directory beats an empty one everywhere.
- `SessionStore` gains `resolvedDirectory` (save) and
  `restoredDirectory` (both restore paths). Save never writes an empty
  string; when nothing at all is known it records home AND says so on
  stderr. Restore still substitutes, but announces it. The v3 path had
  been substituting `workspace.workingDirectory` silently since it was
  written.

The breadcrumbs are the load-bearing part, not the substitution. When
this fired for real, no log line existed, so the origin could not be
settled even with the process still running.

`session-persistence-smoke` 25 → 28. Red-first, verified both ways: with
the fix stashed the breadcrumb leg fails (27/1), with it restored the
suite is 28/0.

HONEST COVERAGE LIMIT: the legs assert the invariants (no empty in the
document, substitution announced, an empty record does not survive a
save) by BLANKING a record — they do not reproduce the condition that
produced it, an unrealized GLArea at save time, which needs the wedge
itself. The last-known-good cache is therefore reasoned-and-reviewed,
not covered by a test; k3's latch repro is the place that state will
become reachable on purpose.

## 2026-09-02 — passkeys P1b green: vault encryption-at-rest (webauthn-smoke 18/18)

P1b landed in a sibling worktree (`git worktree add`, never the shared
checkout — the cross-desk protocol's one-writer-per-file rule, enforced
by worktrees after the 2026-09-01 promote-prep scare). The resident-
credential vault is now encrypted at rest: AES-GCM with a key from
`WebAuthnVaultKeyProvider` (gnome-keyring via `secret-tool` on the host,
the Secret portal under flatpak), on-disk a v2 JSON envelope
`{version:2, backend, nonce, ciphertext}`. `WebAuthnVault.load`/`save`
is the only seam. A v1 plaintext vault migrates in place on first load
(`.v1.bak`, 0600, retired on the first successful decrypt-read); no
backend → honest logged 0600 plaintext fallback, never silent. Behind
`CMUX_WEBAUTHN=1`; not folded into any promote.

Suite 16 → 18 (ledger in the same commit): ciphertext-at-rest is a
STRUCTURAL assertion (v2 envelope has `ciphertext`, no readable
`credentials`/`privateKey`) — the red commit's "must NOT parse as JSON"
was wrong, the envelope is valid JSON by design (passkey desk red-review
finding 1). Migration leg asserts `.v1.bak` existence AND 0600 AND
retirement after the first decrypt-read (finding 2).

**The trap worth recording** (finding 3, and the reason this entry
exists): the migration leg stayed red for hours under investigation as a
suite-TIMING bug (eval-vs-click, poll timing, instance-restart races).
The real cause was the hand-written v1 fixture's UNPADDED base64 —
Foundation's `JSONDecoder` Data strategy is strict and refuses unpadded
input, so the `File` decode failed, migration never ran, and the leg
read as a product bug. Padding the three fixture strings turned the leg
green with no product change. The passkey desk named it from a read of
the red commit before the green existed. A fixture that produces a wrong
diagnosis for hours is worth more recorded than the fix.

## 2026-09-02 — the wedge fix: a latch on realizeHiddenGhosttys (ghostty-eager-spawn-latch 2/2)

The 2026-09-01 main-loop live-lock (INCIDENT-20260901-main-loop-livelock)
is fixed. The driver was `realizeHiddenGhosttys` walking every unmapped
Ghostty surface's subtree on EVERY sync — under AdwTabView page churn +
popovers that re-realizes an already-started GLArea each cycle, and each
realize/unrealize is a Mesa/Vulkan context setup+teardown.

The latch (`startedGhosttys`): once the shim reports a surface STARTED via
`ghosttyEnsureStarted`, the walk skips it. Keyed on the shim's started
report, NOT `gtk_widget_get_realized` — the bin can read realized while the
GLArea inside is not (tab churn), so the widget check would latch early and
strand the shell. Cleared on respawn (`takePendingRespawn`) and
`unregister`, so a respawned/removed surface is walked again.

Red-first (regression policy): the spin took 12 days to manifest and cannot
be forced, so the repro targets the STATE. A diagnostic counter
(`realizeWalkCounts`, exposed as `debug.surfaces` `realize_walks`) counts
subtree walks per surface; the suite asserts an already-started background
surface is walked ONCE across workspace-switch churn. Red without the fix
(5 -> 41 across 6 cycles), green with it (1 -> 1) — the pair proven by
stashing the fix and re-running. The regression guard (eager background
spawn still starts the shell — break it and agents get `unavailable` again)
passes. Standalone suite (needs the ghostty shim; run-all's gate is
VTE-only). Regression suites green: session-persistence 28/28,
vte-scrollback 8/8, ui-commands 49/49.

The bonus the cmux desk asked for (a save-while-unrealized assertion to
convert the cwd last-good cache from reasoned to tested) does NOT fall out
of this repro: the latch keeps the background surface REALIZED, which is
the opposite of the unrealized state the cwd bug needs. Not forced; the
cache stays reasoned-and-reviewed, and PROGRESS already says so.

### Auto-resume learns about hermes profiles (2026-09-03)

Built a lean hermes profile for desk work (`cmuxdesk`: sophia/kimi-k3
primary, a LOCAL model as fallback so a 429 degrades instead of stalling,
six toolsets, browser off because cmux has real browser panes) and then
checked whether cmux could actually bring it back. Two gaps, one in
hermes' config layout and one in this port:

1. **A new profile has no cmux hooks.** The default profile carries 24
   (installed 2026-08-18), but a profile gets its own `config.yaml`, so
   `cmuxdesk hooks list` said "no shell hooks configured" — no session
   record, no attention, nothing for auto-resume to restore. Fixed by
   copying the hooks block verbatim (cmux's begin/end markers included,
   so `cmux hooks hermes-agent uninstall` still recognises it). They
   arrive `not allowlisted`: hermes asks for consent per profile on first
   fire, which is the security model working.

2. **The resume command was profile-blind** — `AgentResume` emitted
   `hermes --resume <id>` for every hermes record. Hermes keeps one
   session store per profile, so that command run under the default
   profile does not find a profile session: it says "session not found",
   which reads like data loss and is not. macOS is immune because its CLI
   rebuilds the command from the running process's argv, where `-p`
   survives; this port's table is fixed.

`AgentResume.hermesProfile(forSessionId:)` recovers it by scanning
`~/.hermes/profiles/*/sessions/` for the session file that CLAIMS the id.
Matching is on CONTENT: the id lives inside the JSON while the filename
carries a different timestamp (`hermes_conversation_20260531_203236.json`
holds session `20260531_201509_0ccf4f`). Head bytes only, newest first,
capped — it runs once per surface on the restore path. The profile name
is charset-gated before it reaches a shell, and anything unrecognised
degrades to today's plain command rather than widening what gets typed.
`HERMES_HOME`/`HOME` are read from the environment so a suite's stub HOME
is honoured instead of the developer's real profiles.

CORRECTION, same day, found by testing a REAL profile session instead of
only the fixture: hermes keeps TWO stores per profile, and the first
version scanned the wrong one. `sessions/` holds saved conversations;
`terminal-sessions/<tty>` is the per-tty "what ran here last" pointer —
extensionless, 92 bytes, and the one that actually exists for a live
session. A ten-minute cmuxdesk session left nothing in `sessions/` at
all. The resolver now scans both, and the suite fixtures use the real
shapes of each (a tty pointer and a saved conversation, in different
profiles so one cannot answer for the other).

`agent-resume-smoke` 11 → 14, red-first: with the fix stashed the profile
leg fails with the exact wrong command (`hermes --resume <id>`), and the
negative leg — an id no profile claims must NOT acquire a `-p` — passes
in both states, which is what makes it a guard rather than a mirror.

TRAP, mine, worth the line: the first version of those legs failed with
"marker never appeared" because I appended them AFTER the phase that
deliberately sets `CMUX_AUTO_RESUME=0`, so they inherited a disabled
resume. A new leg in a suite with phase-scoped env must re-establish the
env it needs; the suite was telling the truth and I misread it as a code
failure.

Also found while testing hermes in a pane (NOT a cmux bug, recorded so
the next reader does not re-derive it): hermes requests the kitty
keyboard protocol when `TERM_PROGRAM=ghostty`, then fails to match keys
whose modifier bitmask carries a LOCK bit — with NumLock on, Ctrl+C
arrives as `ESC[99;133u` (132 = 128 num_lock + 4 ctrl) instead of
`ESC[99;5u`, and lands as literal text. Their table knows `5u` (they
fixed that case). Workarounds: NumLock off, or start it with
`TERM_PROGRAM` unset. Upstream fix: mask lock bits before matching.

## 2026-09-03 — passkeys: the undecryptable-vault state no longer sticks (webauthn-smoke 23/1 -> 24/0)

Found while grounding the verbs-branch merge blocker (the cross-desk
review of `6f55032e72`): `WebAuthnVault.vaultUndecryptable` was set by a
failed load and cleared ONLY by `save()` — never by a later successful
load. Because the vault key is resolved once per process, the
fail -> recover transition cannot arrive as a keyring flap INSIDE one
process; it arrives as an external vault-file swap (restore tooling, a
second instance on the same path). With the flag stuck, the save after
the recovered load moved a DECRYPTABLE vault aside as
`.undecryptable-<ts>.bak` — no data loss (the guard copies, never
truncates), but a false operator signal from the guard built to protect
against exactly this confusion.

Fix: the flag is re-derived at the top of every `load()` and renamed
`vaultIsUndecryptable` with `private(set)` — the `browser.webauthn`
verbs (passkey-desk lane) read it so `status` gains
`vault_undecryptable` and `list` can answer `unavailable` instead of an
empty list. That was the merge blocker's other half: on an
undecryptable vault the verbs reported `credential_count: 0`, and the
only trace of the truth was a stderr line in the instance log.

Red-first, both numbers: red `250738b763` ran 23 passed / 1 failed —
"undecryptable state stuck: asides 1 -> 2" — with the repro done IN one
process: a fabricated throwaway-key envelope (valid v2 shape, AES-GCM
under a random key) fails a load, the good vault is swapped back, a load
decrypts, and the save moves it aside anyway. Green 24/0. The two
companion legs are guards that pass both ways by design: the
undecryptable load must log its state (the log line is a contract until
the verbs consume the flag), and the recovered vault must still complete
an assertion ceremony. Ledger 21 -> 24 moved in the red commit.

HONEST SCOPE NOTE: the exposure half is verified by compilation and by
the verbs lane's consumption, not by a leg here — the flag has no
external surface until their branch reads it, and a leg that cannot
observe is a leg that lies.
## 2026-09-03 — passkey vault verbs: status / list / rm (webauthn-verbs-smoke 12/12)

The passkey-desk lane from PASSKEYS.md §0, red-first on branch
`webauthn-verbs` in its own worktree (two implementers now; the shared
checkout stays promotable). `browser.webauthn.status` (flag, vault
present/encrypted/backend/path, credential count), `.list` (metadata
only — the suite fails if private-key material ever appears in the
output, guarded against vacuous passes), `.rm` (by b64url credential id,
`not_found` on a miss). CLI: `cmux browser webauthn status|list|rm
--id`, vault-level so no surface handle; on macOS the app answers its
normal unknown-method error (Linux-only addition, PARITY table).
Implementation deliberately stays outside the P1b files: a new
`BrowserWebAuthnVerbs.swift` works through the `WebAuthnVault.load/save`
seam only, so the CXF lane and this one cannot collide.

Suite notes: phase C proves the operator path on an ENCRYPTED vault —
the first verb triggers the P1b v1→v2 migration and list decrypts;
seeded fixtures use PADDED base64 (the P1b Foundation-strict-decode
trap, now twice paid). En route: `capabilities-sweep.py` had been red on
linux-port since the system.top arc (dispatched-but-not-advertised
`system.build`/`system.top`) — fixed on this branch, which held the
ControlProtocol.swift writer token; sweep green again.
## 2026-09-03 — passkeys CXF-core slice 1: the CXF format layer (webauthn-cxf-smoke 13/13)

CXF-core slice 1 (green-lit in announce-cmux-desk 2026-09-03 20:22Z;
the brief is now durable in PASSKEYS.md §0 after the original aged out
of the feed ring — a letter is a mailbox, not a record). The FORMAT
layer only: `WebAuthnCXF.swift` encodes and decodes FIDO CXF v1.0 —
Proposed Standard 2025-08-14 with errata 2026-03-09
(`cxf-v1.0-ps-errata-20260309`), the revision cited in the file header
and here, because the spec plus our own round trip is the entire
evidence base (we cannot validate against Apple or Android).

- Model: document/header (version, exporterRpId, exporterDisplayName,
  timestamp), account, item, passkey credential — field-for-field the
  vault's WebAuthnCredential shape, the key held as the P-256 raw
  scalar.
- Wire: b64url per §2 — emitted unpadded (the JOSE/WebAuthn
  convention), decoded padded OR unpadded in either alphabet, strict
  otherwise. The P1b unpadded-fixture trap (the strict Foundation
  refusal that read as a suite-timing bug for hours) is here as a
  first-class leg, not a memory.
- Passkey.key is PKCS#8 ASN.1 DER per §3.3.12: a fixed-shape DER writer
  plus a strict TLV reader on decode — exact OIDs (id-ecPublicKey +
  prime256v1), short-form lengths, scalar exactly 32 bytes, non-zero
  and below the group order; optional trailing members of ECPrivateKey
  tolerated.
- Extensibility per §3.1.1: unknown fields ignored, unknown credential
  types skipped AND counted; a foreign MAJOR version is rejected
  (`unsupportedMajorVersion`), never silently ignored.

Red-first, both numbers: red `f89a224fe5` (the codec stubbed to throw
`.unimplemented`, so the rejection legs cannot pass vacuously) ran
0 passed / 13 failed; the green runs 13/0 — and the pair was re-proven
with the FINAL suite by swapping the stub back in (0/13 again), because
the red commit's driver had a malformed fixture string (a stray quote
in a raw-string concatenation made every fixture leg's JSON invalid).
In red that bug was invisible — decode threw `.unimplemented` before
parsing — so the red commit alone did not prove the fixtures parse;
the stub-swap after the driver fix did.

The suite is unlike its siblings: no cmux instance at all. Slice 1 has
no runtime surface (the verbs are the passkey desk's lane), so
`webauthn-cxf-smoke` compiles `WebAuthnCXF.swift` standalone with
`swiftc -swift-version 5` (matching Package.swift's language mode) and
runs a driver — no APP_ID, no port, no X display, so no suite-identity
collision with the verbs lane's wavtest/8446. Not in run-all's
instance-gated list, same as webauthn-smoke; the ledger row (13) moved
in the red commit. The same file compiles into the app target
(`swift build`, VTE gate mode: Build complete).

TRAP, mine, recorded so the next raw-string author skips it:
`#""credentials":[""#` puts a quote INSIDE the array — a `"` right
before the `"#` delimiter is content. Every fixture leg failed "not
valid JSON" against a correct codec, and the driver printed the built
string nowhere, which cost a reread. When a fixture-builder leg fails,
dump the built string first.

NOT in slice 1 (per the brief): CXP transfer, UI, sync, vault wiring,
any export verb, anything reachable from the page bridge. The mapping
from WebAuthnCredential to CXFPasskey is field-for-field and lands with
the vault-wiring slice — which is where the security line (native
consent naming what leaves; nothing plaintext on disk by default; no
standing ceremony grant implies an export grant) gets teeth.

## 2026-09-04 — passkeys CXF slice 2a: vault-seam export behind native consent (webauthn-cxf-export-smoke 15/15)

The vault's passkeys can leave the building. `cmux browser webauthn
export --out <path> [--plaintext] [--force] [--passphrase-stdin]` writes
the vault as a FIDO CXF v1.0 document — behind the four security rules
from the brief, each with a named home:

1. **No page-bridge reachability, ever.** Structural, not procedural:
   `WebAuthnCXFExport.swift` is socket-verb only and
   `BrowserWebAuthn.swift` never names it — the suite carries a
   grep-leg so a future wiring mistake fails a gate, not a review.
2. **Native consent naming what leaves.** The verb validates
   synchronously and answers `consent_pending` (count, rp_ids,
   destination, format) WITHOUT waiting: ControlSocketServer replies
   inside `response.wait(seconds:)`, so a verb that blocked on a human
   dialog would time out and look like a hang. Consent rides the P1a
   GClosure/AdwAlertDialog mechanism, parented to the main window
   (UIDialogs.mainWindowWidget — the export has no webView to parent
   to), with a passphrase entry (adw_alert_dialog_set_extra_child, the
   UICommands.promptText pattern) when the CLI didn't pipe one.
   Completion is TYPED — exported / denied / expired (5-minute timer;
   a dialog nobody answers is a state, not a limbo) / failed — and
   lands in the notification store plus an instance-log breadcrumb.
3. **Nothing plaintext on disk by default.** CXF v1.0 defines no
   encrypted container, so the default artifact is OUR envelope around
   the CXF document, documented as ours-until-CXP: scrypt
   (N=2^17, r=8, p=1 — the green-light's blocking correction; HKDF is
   extract-and-expand for HIGH-entropy input, which is why P1b uses it
   correctly on keyring bytes and why it would have been wrong for a
   human passphrase here) with the parameters recorded IN the envelope
   `{version, format, kdf:{name,salt,n,r,p}, nonce, ciphertext}`, so a
   future cost-tune never strands a file. `--plaintext` opts out, and
   consent + CLI both say which artifact you just made
   ("cmux-encrypted CXF (only cmux can read this)" vs "CXF (portable,
   plaintext)") — the safe default is cmux-only; the PORTABLE one is
   plaintext, and portability is the reason CXF exists.
4. **No standing ceremony grant implies an export grant.** The suite
   hatch is a SEPARATE `CMUX_WEBAUTHN_EXPORT_AUTOAPPROVE`, never the
   ceremony's — affirmed by the green-light as correct, not
   duplication. Both stay manifest-banned.

File hygiene at the destination: 0600 via tmp+rename (the vault's
pattern), refuse an existing path unless `--force`, and the check runs
AGAIN at write time because consent is async and the path could have
appeared while the dialog stood. Undecryptable vaults refuse with a
typed `unavailable` — the first real consumer of `vaultIsUndecryptable`
— and an empty vault refuses rather than writing a plausible empty
export. The passphrase travels stdin -> socket param, never argv
(ps visibility).

Red-first, both numbers: red `c27cf0a87e` ran 1 passed / 14 failed
(every failure the absent verb; the grep guard passes both ways by
design, like the latch's regression guard). Green 15/0. The swiftc
driver for the --plaintext leg reuses slice-1's WebAuthnCXF.swift so
THE FORMAT LAYER validates the seam's output; the envelope legs are
decrypted by python carrying its own scrypt (hashlib) + AES-GCM
(cryptography), never the code under test.

TRAP, mine, and exactly the class slice 1's driver pattern exists to
catch: the python walker's `scalar_of` read `tlv(ec, 0)` twice — the
second read re-parsed the version INTEGER as the scalar and failed
green-blocking. The product DER was byte-correct all along (verified by
dumping CXFPKCS8.wrapP256Scalar directly). An independent checker is
only independent if it walks FORWARD.

HONEST COVERAGE LIMITS, stated not implied: the consent dialog's TEXT
is reasoned (it names count/RPs/destination/format in code), not
headless-tested — denied and expired are typed in code and asserted
only via the timer/deny paths existing, since nobody clicks on Xvfb.
The macOS compile check for the shared CLI/cmux.swift change is
DEFERRED to the merge checkpoint: the diff is Foundation-only over
helpers the merged verbs already use cross-platform, and the ultmos VM
was not running (connection refused); noted in the push letter.

Regression cluster on the green binary: ui-commands-smoke (the socket
surface I touched), webauthn-smoke, webauthn-verbs-smoke,
webauthn-cxf-smoke — numbers in the commit message.

### `cmux://` — the URI scheme seam (2026-09-06)

hias approved building the seam standalone after qvision's DHT scout
report, with the scope fixed in the GAPS row: honest local use first, no
DHT, no network- or freshness-claims. Built by this desk because both
passkey lanes were mid-flight and cmux-core is this desk's lane.

**Why a scheme rather than a file or a localhost server** — the
justification the row demanded: everything served here has no path on
disk. A surface's scrollback lives in the running process; `BuildInfo`
is assembled at build time and read from memory. `file://` cannot
address them, and a localhost server would mean binding, authenticating
and defending a port for data that never needs to leave the process. A
seam justified by something `file://` already does would be justified by
nothing.

Two routes, read-only: `cmux://about` (build stamp, the route list, and
a note stating the payload is process-local and NOT a freshness or
authenticity claim) and `cmux://surface/<uuid>/scrollback`. Registered
`as_no_access` and deliberately not cors-enabled, so a cmux:// document
gets an opaque origin and a remote page cannot read it.

`browser-scheme-smoke` 0/4 (2 skipped) red -> 6/6 green.

TWO TRAPS, both mine, both worth the lines:

1. **Two legs passed VACUOUSLY in the red run.** With no scheme at all,
   "nothing leaked" and "nothing served" are trivially true, so the first
   red reported 2 passed. They are now gated on the about route working
   and SKIP otherwise — the same guard pk3's review demanded of the verbs
   secrecy leg. A red that reports passes is a red that lies.
2. **The green then failed on my own fixture**: `list-panes` prints PANE
   ids, so the suite asked a BROWSER pane for its scrollback and got the
   honest answer "no readable scrollback". The route was right and the
   test was wrong — `list-pane-surfaces` is the command that yields
   surface ids.

Also recorded: a `@convention(c)` closure written inside the enum cannot
become a C function pointer (it captures the enclosing type), so the
handler lives at file scope — the trap already noted at
`BrowserAutomation.swift:18`, met again from the other direction.

**Review outcome, same day (qvision).** Approved with three non-blocking
notes; all three were taken, because note 1 was a typed-answer
conflation in MY code — the exact thing this desk called a merge blocker
in the verbs branch a day earlier, and one standard for the desks and a
looser one for the coordinator would corrode the practice.

1. `unknown route` and `surface-has-no-readable-scrollback` both finished
   as one opaque 404. They are now three distinct typed answers over the
   seam — `unknown-route` (404), `unreadable` (503), `not-a-uuid` (400) —
   carried as a JSON body via `finish_with_response`, so the wire says
   what the code already knew internally.
2. The unknown-route leg proved the document had CHANGED, not that the
   route was refused — a handler serving an empty page would have passed
   it. It now asserts the typed status itself.
3. Remote NAVIGATION was untested, and the answer is a finding: a page on
   `http://` executing `window.location = "cmux://about"` DOES move the
   pane. Reading stays blocked (opaque origin, unguessable uuids), so it
   is a display capability rather than a read — recorded as a GAPS row
   and a suite SKIP naming the reason, not a silent pass.

`browser-scheme-smoke` 6 -> 7 assertions, 1 honest skip.


## 2026-09-08 — E1: a page is never the authority on where a pane goes

hias' ruling `kb-decision-20260908-cmux-e1-e2-e3`, relayed by qvision,
closed the gap this desk had recorded two days earlier as a suite SKIP
rather than passing over it. Under hias' standing condition: **no build
touches the productive environment before it is checked and shown safe**
— worktree build, suite gate, revert ready, and the activation is his
act, not a side effect of a DONE.

**What the gap actually was.** Measured, not assumed: a page on `http://`
executing `window.location = "cmux://about"` moved the pane onto
app-owned state. Reading stayed blocked (opaque origin, uuids not
guessable), so it was a DISPLAY capability. The red run found a SECOND
entry the original probe had not looked for: an `<iframe src="cmux://…">`
reached a cmux:// document too.

**Why a token and not an origin check — the finding that shaped the fix.**
WebKitGTK's `WebKitNavigationAction` exposes navigation type, user
gesture, mouse button, modifiers and a redirect flag, and **no initiator
origin**. There is nothing to compare against, so "cmux initiated this"
cannot be READ off a navigation; it has to be ESTABLISHED. The handler
therefore consumes a one-shot token armed for the exact URI immediately
before cmux asks WebKit to go there, and the five cmux-initiated
navigation sites now run through `BrowserNavigationPolicy`. The
constraint turned out to be a benefit: the set of places cmux can move a
pane to `cmux://` is now enumerable, and it is five.

**The two rules that keep it from being a wall.** A navigation to any
other scheme returns FALSE — the decision is left to WebKit exactly as
before, so no existing pane behavior changes. And a document already
served from `cmux://` may navigate within it (reload, in-page links):
that content is this process's own JSON and text, never a remote script,
and it is not an entry, since a page can only get there if cmux put it
there. The main frame's URI is the right question even for a subframe —
a remote page with a cmux:// iframe has an http main frame.

**Session restore was the near-miss.** Restore does not `load_uri`; it
navigates INTO the restored back/forward list with
`go_to_back_forward_list_item`. Unarmed, a pane restored onto `cmux://`
would have come back refused — the policy would have narrowed a seam the
running environment depends on, which is exactly what hias' condition 3
forbids. `goToItem` arms from the list item's own URI.

**Red, then green.** `31d121a1c6` (9 passed / 2 failed) before any
handler existed, and both failures for the right reason. The subframe
probe was the one worth doubting: denied, the iframe stays at
about:blank, which inherits the parent origin and reads back; allowed, it
holds an opaque-origin document and the same read throws. It threw — so
the subframe entry is real, not theoretical. Green at 11/0.

The refusal legs ship in PAIRS. A policy that closed the gap by making
`cmux://` unreachable for everyone would satisfy every refusal leg and
quietly destroy the seam, so each refusal is matched by a
capability-preservation leg (cmux still navigates there; a cmux://
document still reloads) that had to pass BEFORE and after.

`browser-scheme-smoke` 7 -> 11 assertions, 0 skips.

**Three defects the suites did not catch, found by reading the diff
while the gate ran.** Worth recording because none of them would have
gone red. (1) The per-view key was a seeded `hashValue` rather than the
address; two colliding live views would have let one view's token vouch
for a navigation in another — the single thing the policy must never do.
(2) The `decide-policy` handler was connected AFTER the view's first
load, so the pane's own initial navigation would be judged by a handler
that did not exist yet, leaving an armed token unconsumed for a later
page-initiated navigation to the same URI to spend. The GTK main loop
very likely ordered this safely in practice, which is worse than a plain
bug: it would have held until it didn't. The connect now precedes both
the restore and the initial load — the discipline the console capture
and the WebAuthn polyfill already follow in the same function. (3)
`window.open` had been reasoned about and never measured; its leg now
opens an http popup as a CONTROL first, because popup routing sits
behind a settings flag and a burst budget and "no new surface appeared"
would otherwise be true for the wrong reason.

Popup and WebDriver views were verified to reach the policy rather than
assumed to: both park in `BrowserAdoption.pending` and come back out
through `BrowserSurfaces.create`, which is where the handler installs.

**The third entry, and why the guard that skipped nearly hid it.**
`window.open("cmux://about")` from a remote page DID open a pane (3 -> 4
surfaces). E1 as first written did not cover it, and the commit message
asserting that the opener's new-window decision would have been enough
was simply wrong. The cause is an ordering one, the same family as the
handler-before-load fix: `popupCreate` returns the new view and WebKit
begins loading the target into it immediately, while the pane adoption
that would install the policy on that view happens on a later main-loop
turn. The load wins the race. So the refusal moved to the creation seam
— `popupCreate` declines outright when the target is app-owned, with the
policy still installed on the new view as the backstop for popups whose
url WebKit has not resolved yet.

What nearly hid it was my own leg. Its first version could only ever
SKIP: `window.open` issued from an `eval` carries no user gesture, so
WebKit's popup blocker refused the CONTROL popup, and the leg
politely reported "popups did not route here" — in a full gate that
otherwise read 253/0. The vacuous-pass guard did its job (it did not
claim a pass it had not earned) and still let a hole through, because
a leg that always skips asserts nothing. It now clicks real buttons in
the fixture and counts summed `surface_count` rather than
`list-pane-surfaces`, both of which `browser-popup-smoke` had already
had to learn. Standing lesson: a skip is a deferred assertion, and a
skip that can never become an assertion is a hole with a comment on it.

`browser-scheme-smoke` 11 -> 12 assertions, 0 skips.

## 2026-09-10 — E2 dogfood: the consent dialog nobody could answer

hias at the browser, webauthn.io, on an isolated dev instance built from
the merged tree. The first ceremony failed in the most instructive way
available.

**What he saw.** A correct consent dialog — right origin (`webauthn.io`),
right account, reading like a passkey prompt rather than a debug box —
and then, after approving, the site's "The authenticator was unable to
process the specified options, or could not create a new credential".

**What had actually happened.** The authenticator processed them
perfectly: the vault went `0 passkeys / plaintext` to `1 passkey /
encrypted (host)`, so P1b encryption engaged correctly on first write.
The credential existed. It just never reached the page — an ORPHAN the
relying party knows nothing about. The site's message blames the
options; the console showed the options were entirely ordinary (ES256 +
RS256, residentKey preferred, attestation none). The RP's error text
pointed away from the fault, which is worth remembering the next time a
site's message is treated as a diagnosis.

**Root cause.** `webkit_script_message_reply_ref(reply)` retained the
reply across the dialog — the comment above it even says "the reply
outlives this stack frame whenever a dialog is shown" — but nothing
retained the `JSCContext` that has to BUILD the reply's value.
`jsc_value_get_context` is transfer-none: the context belongs to the
message value, which WebKit releases the moment the callback returns.
One main-loop turn later the user clicks, `jsc_value_new_string` runs on
freed memory, `returnWebAuthnJSON` bails on its guard, and the page's
promise never settles.

**Why 24/24 green never saw it, which is the real finding.** Every leg
set `CMUX_WEBAUTHN_AUTOAPPROVE=1`, which approves INLINE, on the message
handler's own stack — before anything is released, so the dangling
context is never touched. The escape hatch that lets a headless suite
skip a GTK dialog also skips ASYNCHRONY, and asynchrony is the only
thing that makes the real path different. The suite covered a path no
human takes; the path every human takes had no coverage at all. New
mode `CMUX_WEBAUTHN_AUTOAPPROVE=async` approves from an idle callback —
the dialog's lifetime without the click — so the shipping path is
testable headlessly.

**The bug is nondeterministic, and that matters.** Under hias' click it
was a GLib CRITICAL (`assertion 'JSC_IS_CONTEXT(context)' failed`); in
the suite the same use-after-free SEGFAULTED with a core dump. That is
almost certainly why "webauthn.io verified live" could be recorded
truthfully on 2026-09-01 and be false today: freed memory sometimes
still reads as valid. A page can trigger a ceremony, so this was a
remotely-reachable use-after-free.

**My own vacuous pass, in the leg written to prevent vacuous passes.**
The third assertion checked the instance log for the CRITICAL — and
PASSED over the core dump, because a dead instance writes no log line.
It now asserts liveness BEFORE the symptom. Guarding against a failure
mode and then shipping it in the same file is worth recording rather
than quietly editing away.

RED `2dfb8bd850` (25 passed / 2 failed + core dump), GREEN 27/0 with no
crash line anywhere in the run. Checked and ruled out: this is the only
site with the pattern — `BrowserWebAuthn.swift` is the sole user of
`jsc_value_get_context`, and the CXF export never replies to the page.

`webauthn-smoke` 24 -> 27 assertions.

## 2026-09-10 — S1 + S3: closing the two bypasses the dogfood exposed

hias, after reading the E2 findings: "we definitely need this to be
super secure without bypasses." He ruled S1 and S3 blocking.

**S1 — a subframe could run a ceremony with the top-level site's
authority.** The rule "no ceremonies from iframes" lived in the
page-world polyfill (`window.self !== window.top`), while the native
bridge sat in the DEFAULT script world, reachable from every frame — and
`WebAuthnOrigin.from(webView:)` derives the origin from the MAIN frame.
Measured on the dev instance before any change:

    framePolyfill: false      <- the guard "worked"
    bridgeInFrame: "object"   <- and was irrelevant
    FRAME GOT A REPLY: {"capabilities":{...},"ok":true}

So a third-party iframe — an ad, a widget, a comment box — could open a
ceremony carrying the embedding site's authority, and the consent dialog
would name that site truthfully, which makes it *more* convincing, not
less. For `get` the frame chooses the challenge, so an approval hands it
a valid assertion.

The file's own header had justified the deviation: "a page calling the
handler directly is no stronger than a page calling the API we define,
because every security decision happens in Swift from embedder-trusted
state." That is right about a page lying about ITSELF and silent about a
DIFFERENT PRINCIPAL in the same view. The rationale was updated with the
fix; a wrong reason left in place is how the same hole gets reopened.

Fixed the way macOS already did it: the handler is registered in an
isolated world (`cmuxWebAuthnWorld`), the only script in that world is a
relay injected TOP_FRAME only, and the page-world polyfill talks to the
relay over CustomEvents on the shared DOM. A subframe has no script in
that world and therefore no bridge to call. **Accepted and documented:**
a SAME-origin subframe can still reach the top document and speak to the
relay — that is the same security principal.

**S3 — the consent bypass applied to the real vault.**
`CMUX_WEBAUTHN_AUTOAPPROVE=1` removed the dialog and still asserted
UV=1, and anything able to set a variable in this process's environment
(a `.desktop` file, a shell profile, a wrapper) could turn every passkey
into a silent signature. It is now inert unless `CMUX_WEBAUTHN_VAULT`
also points away from the default path: a test may bypass consent on a
vault it created, never on the credentials a person uses. The refusal is
logged, because a bypass that fails silently is indistinguishable from a
hang for whoever set the variable — and the suite asserts BOTH the
non-completion and the log line, since "the ceremony did not finish"
alone would pass for any unrelated breakage.

**A test expectation rewritten UPWARD, which deserves saying plainly.**
The reachability leg first demanded `undefined/object` — gone from the
subframe, still present in the top page — encoding the architecture
being replaced. The relay removes page-world reachability entirely, so
`undefined/undefined` is the stronger result and the leg now demands it.
Changing an expectation after seeing a result is exactly how a suite
gets talked into agreeing with its code, so the guard is the pairing:
"the top frame still completes a ceremony" passed BEFORE the change and
has to keep passing, which is what stops "nobody can see the bridge"
from being satisfied by a feature that is simply broken.

**Not built, deliberately, and left with the passkey lane:** S2 (we
assert User Verification we never performed — flags 0x45/0x05 claim UV
on a consent CLICK, which is presence, not identity), S4 (no
user-activation requirement), S5 (no public-suffix list in rpId
validation), S6 (signCount always 0). Also open: `clientExtensionResults`
is always `{}`, so `credProps` goes unanswered — which is why
webauthn.io labelled the credential "of unknown discoverability". The
all-zero AAGUID beside it is CORRECT and must not be "enriched":
`attestation: none` requires it, and inventing one would be a false
identity claim.

RED `992577433e` (28 passed / 4 failed), GREEN 32/0. Full gate on the
final code: 262 passed, 0 failed, 0 crash lines.

**Confirmed by hand, and one leg of it was a check the suite never
made.** hias re-clicked on the hardened binary twice. First he
authenticated with `cmux-dogfood` — a credential created under the OLD
bridge, before the world split and before the use-after-free fix — and
it worked. That is backward compatibility measured rather than assumed:
the split changes the TRANSPORT between page and native, not the vault
format, and now there is evidence for that rather than an argument.
Then he ran a full register+authenticate cycle with a new
`cmux-dogfood1`, which also worked. Vault: 2 passkeys, encrypted (host);
instance alive; zero `JSC_IS_CONTEXT` lines and zero crashes since that
instance started; no page errors.

## 2026-09-10 — S2: the verification ladder, and a field that was never forwarded

hias' E2 dogfood found that `createFlags 0x45` / `getFlags 0x05` asserted
User Verification on every ceremony while the consent gate obtained a
CLICK. UV is a claim about WHO is present; a click is presence. A site
asking `userVerification: "required"` believed a second factor had
happened and had no way to discover otherwise.

The passkey lane wrote the verdict letter, then handed the build here
because the ceremony machinery had just been rewritten by this desk;
they kept design authority and red-first cross-review.

**Taken over this desk's own proposal.** I proposed "return UV=0 and let
the relying party refuse". pk3's correction, from CTAP semantics: an
authenticator that cannot verify does not answer a `required` ceremony
at all — it FAILS up front with NotAllowedError. Returning UV=0 there
outsources the honesty to the RP's diligence. `preferred`/`discouraged`
proceed with an honest UV=0 (0x41/0x01). The stricter reading of the
principle I was arguing for.

**The gap under the gap.** Neither serializer forwarded the site's
demand: `serializeCreateRequest` sent no `authenticatorSelection` at all
and `serializeGetRequest` no `userVerification`. The requirement never
reached Swift. It had been invisible for the same reason the whole bug
was invisible — the authenticator claimed UV unconditionally, so a
dropped field was hidden behind a plausible default. Nothing can honour
a demand it never sees.

**Measured, and it inverts the packaging story.** polkit has NO implicit
default for an unregistered action; `pkcheck` errors with "Action ... is
not registered" and `pkaction` confirms it is unknown. Control, so this
cannot be read as "the mechanism does not work here": `pkcheck` on the
registered allow_active action `net.reactivated.fprint.device.verify`
returns authorized with no dialog. So on this host:

    fingerprint rung -> needs NO packaging, usable today
    password rung    -> needs the root-installed .policy

which is the inverse of the lane's handover note ("the single step that
needs your hands before the fingerprint rung can light up"). The sudo
buys the FLOOR, not the top. `install-polkit-policy.sh` ships here,
declaring `auth_self` rather than `auth_admin`: we are verifying the
person at the keyboard, not authorising an administrative act, and
training people to type an admin password at a web page's prompting
would be its own harm.

**Three defects of my own, none of which a suite would have caught.**
(1) `run()` took a `timeout:` argument and ignored it — the parameter
looked like a guarantee and was decoration, so `fprintd-verify` would
have waited for a finger forever. It now arms a real watchdog. (2) A
blanket edit pinning `CMUX_WEBAUTHN_UV_BACKEND=none` across the suite
appended a second assignment to the one phase that had deliberately
chosen `=test`, and the later assignment wins — that phase then silently
tested the wrong rung. Its leg failed, which is the system working; every
phase now names exactly one rung. (3) My own leg reported a TIMEOUT as
"the ceremony completed without verification" — naming an unknown as a
specific outcome, in the phase whose entire subject is not doing that.
Timeouts are now their own branch.

Flags are asserted from `authenticatorData` as a relying party reads
them (0x41/0x01 unverified, 0x45/0x05 verified), never from anything the
app reports about itself. The test verifier is faked at the BACKEND,
never at the consent gate, and is inert unless the vault is redirected —
the S3 rule, because a hatch that fakes verification is exactly the shape
of the bug this file removes.

`webauthn status` now reports the rung beside the vault state, so an
operator can see what this authenticator can PROVE and not only what it
can store.

RED `97f786684d` (33 passed / 6 failed), GREEN 40/0.
`webauthn-smoke` 32 -> 40 assertions.

**Left with the passkey lane, unbuilt:** S4 (no user-activation
requirement), S5 (no public-suffix list in `permitsRpId`), S6 (signCount
always 0), and `clientExtensionResults` always `{}` so `credProps` goes
unanswered. The all-zero AAGUID beside it is CORRECT and must not be
"enriched": `attestation: none` requires it. Per pk3's §3.3.12 reading,
CXF v1.0 has no UV member at all — UV is a per-ceremony authenticator
assertion, never a credential property — so the export boundary is clean
by construction and nobody should add a UV field to it later.

### The fingerprint rung's first contact with a human (2026-09-10, same day)

hias dogfooded the S2 build and reported: registration worked, and it
never asked for a fingerprint. It was one defect of mine plus two design
omissions, and the honest fallback made all three invisible.

**The defect.** `verify(level: .fingerprint)` shells out to
`fprintd-verify`, which claims the reader for the duration of the call.
My watchdog terminated it with SIGTERM only — and `fprintd-verify`
BLOCKS ON D-BUS AND IGNORES SIGTERM. So a timed-out verification left
the process alive holding the device claim. One leaked process from a
15:13 suite run held hias's fingerprint sensor until 16:5x; every
ceremony in between failed with `Device was already claimed`, and the
sensor was unavailable to the rest of his desktop too. The watchdog now
escalates to SIGKILL after a grace period.

**Why nothing showed it.** Three omissions, stacked:
1. `fprintd-verify` exits 0 EVEN WHEN IT CANNOT CLAIM THE DEVICE, so the
   exit status discriminates nothing and only the output does.
2. The code collapsed three outcomes into two — verified / not verified —
   with "we never got to ask" folded into the second. A busy reader was
   indistinguishable from a finger that did not match. That is the UV bug
   itself in miniature: an unknown reported as a specific answer.
3. Nothing was logged per ceremony, so there was no trace anywhere.

Then the honest fallback did its job and hid the whole thing: the site
asked `userVerification: "preferred"`, so the ceremony proceeded with an
honest UV=0. Correct behaviour, silent by construction. Had hias used
the site's advanced options with `required`, he would have seen an
explicit NotAllowedError instead of a quiet success.

**Also a real limitation, now mitigated rather than solved.**
`available()` probes with `fprintd-list`, which does NOT claim the
device, so a BUSY reader still advertises as available. A claim failure
now falls through to the polkit rung instead of being reported as
"verification failed".

**Still missing, and it is the reason a working reader gives no cue:**
the verdict letter specified "click Sign In -> 'swipe now' state in the
same dialog -> VerifyStart -> close on VerifyStatus. One dialog." The
backend call is built; that in-dialog state is NOT. Until it exists, a
fingerprint ceremony asks the human for a finger with nothing on screen
saying so. Named here rather than left to be rediscovered.

`webauthn-smoke` 40 -> 41: every ceremony now records what the verifier
answered, because a verification that fails silently is indistinguishable
from one that never ran.

## 2026-09-11 — resume/restore round: measured the recurrence, fixed gap (b)

The 2026-09-11 promote brought three real workspaces up as bare $HOME
shells. qvision's round asked for a proper fix with a holding test.
Measurement first (the round's whole point), and it overturned two of my
own hypotheses — recorded because a correction is a contribution:

1. **NOT a cwd-restore regression.** Three ghostty dev repros green:
   background cwd survives two restarts; spawn-at-$HOME then cd-into-a-
   project then background survives; surface-id is stable and a hook
   record still matches after restore. The 2026-09-01 cwd fix holds.
2. **NOT flatpak.** Its session file is 673 bytes from 09-01, dormant.
   The productive daily is the native build with the correct default
   session file (hias' own hypothesis, confirmed).
3. **NOT isRestorable.** My first diagnosis ("only claude is restorable")
   was REFUTED by measurement: the resolver skips only `isRestorable ==
   false` OR `lifecycle == 'ended'`, and every non-claude record is
   `isRestorable == null` + idle — which RESUMES. A codex/kimi/opencode/
   pi record resumes fine. Flipping the flag would have "fixed" a non-bug.
4. **The three strands had NO hook record in any store** (measured). That
   is the "nothing to resume" case; its exact trigger is unprovable from
   here (pre-promote state overwritten, same as the wedge) and stays
   instrumented-open, NON-blocking (a strand is recoverable via
   surface-id + workspace select + reload).

helper's RR4 macOS-model review named the real, code-observable,
macOS-divergent gap: **(b)** `resumeCommand` did not inject the agent's
hook cwd. macOS builds `cd <agent-cwd> && <resume>`
(RestorableAgentSession); Linux typed the bare command, so an agent whose
pane restored at a different directory resumed WHERE THE SHELL HAPPENED TO
BE — `$HOME`. Fixed: `AgentResume.cwdPrefixedCommand` prefixes the
recorded cwd when it is an existing absolute directory, single-quoted
(typed into a live shell); a vanished or non-absolute path falls back to
the bare command so a gone dir never BLOCKS resume.

`agent-resume-smoke` 14 → 18, red-first (RED commit 3 legs failing, the
real-pwd leg showing `got '/home/hias'` — the reported shape): RR-HOME
(plan cd-prefix + the resumed stub's real pwd IS the recorded dir),
RR-CODEX (a second agent kind, RR3), RR-GONE (vanished-cwd fallback).

**Honest scope**: gap (b) is ROBUSTNESS. It makes an agent land in its
project even from a $HOME pane — but only when a record EXISTS, so it
does not fix the record-less strands. helper's RR-SHELL / RR-SWAP and the
generic-stop restorable-record (Part 2 of the ruling) and the per-agent
stop-instrumentation (Part 3) are the next increment; Part 2 needs the
measured nuance that a null-isRestorable record already resumes, so
writing the flag explicitly is correctness/self-description, not the
strand-fix.

### 2026-09-11 (later) — resume gap (b) CORRECTED after helper cross-check

helper's independent cross-check (117 pre-registered observations) confirmed
the isRestorable reversal and the cwd fix, and raised two measured caveats,
both correct:

1. **The `cd && resume` form BLOCKS** if the target vanishes between resolve
   and exec — worse than the bug it fixes, in that window. So "never blocks"
   + "exact macOS parity" were overclaims. Corrected to the true macOS shell
   form `cd '<dir>' || [ ! -d '<dir>' ] && <resume>`: it runs the agent when
   the cd succeeds OR the dir is gone (start cwd), and withholds resume only
   on a permission-denied-but-exists dir (deliberate). Verified at the shell:
   `&&` swallows a gone dir, the `||` form runs. The form is regression-
   guarded by RR-HOME/RR-CODEX asserting the exact string (red under `&&`).
2. **RR3 was plan-strings only.** RR-CODEX now restarts and proves EXECUTED
   evidence — the codex stub's real argv (the session id ran) and real pwd
   (the recorded cwd), for a second agent kind, not just the resolver output.

Also removed a flawed RR-RACE leg I had added: the resolver's `fileExists`
runs at RESTORE time, so deleting the dir before the restart just yields the
bare command (identical to RR-GONE) — it never exercises the microsecond
resolve→exec race, which is not reachable from the restart harness. A test
that claims to cover it would be dishonest; the shell-semantics check plus
the form-string guard are the honest coverage.

`agent-resume-smoke` 18 → 20, green; red under the plain `&&` form.

### 2026-09-11 (parts 2/3) — the strand-fix: surface↔session coupling + restorable self-description + stop instrumentation

Parts 2/3 of the resume round (ruling `kb-decision-20260911-resume-fix-scope`,
brief `loop/2026-09-11-cmux-parts23-brief.md`). Part 1 fixed records that
EXIST; these close the measured gaps behind record-less / mis-coupled strands.
All three landed red-first with REAL executed presence (argv + pwd), not plan
strings — helper's part-1 lesson.

**Part 2a — the resolver must cross-check the index against the record's own
surfaceId (`AgentResume.indexEntryMatchesSurface`, Linux-only).** helper's
cross-check flagged it: the resolver trusted `activeSessionsBySurface`
blindly and never checked `sessions[id].surfaceId`. Two same-kind sessions
whose index entries are crossed would each resume the OTHER's session — a
pane landing on the wrong agent. The index is now honoured only when the
record it points at names THIS surface (a record with no surfaceId field is
legacy / index-only and stays trusted); on a mismatch the resolver falls back
to the surfaceId record-scan and recovers this surface's own session.
  - **RR-SWAP** (red-first, executed): the live surface's index points at a
    foreign-surface record (higher updatedAt, so a naive newest-scan also
    mispicks it). Without the check the stub really runs the FOREIGN session
    in the foreign cwd (`claude --resume bbbb…` in `/usr`); with it, the
    stub runs the surface's OWN session in its cwd (`…aaaa…` in `/etc`) —
    proven by real argv AND pwd. Positive control: a correct index still
    resumes via the index path (the check must not break the normal case).

**Part 2b — the generic agent-Stop self-describes its record as restorable
(Linux-only).** Measured omission (helper): only claude's Stop wrote
`isRestorable` (claude 6/6, others 0/6). Measured nuance, also confirmed: on
Linux a nil flag ALREADY resumes (the resolver skips only
`isRestorable==false` / `lifecycle==ended`), so this is forward-correct
self-description, NOT a change to how nil resumes. The generic `.stop` now
writes `isRestorable: true` for resume-capable kinds
(`CMUXCLI.linuxResumableAgentKinds`, kept in sync with `AgentResume.command`).
  - **Kept Linux-only, deliberately** (new measurement, a refinement of the
    ruling's "Linux-only, macOS-konform" assumption): a blanket flip on the
    SHARED stop path is NOT macOS-safe. macOS restores from the layout
    snapshot and gates codex/others on transcript/launch evidence
    (`RestorableAgentSession.hookRecordIsRestorable`,
    `AgentHookRestoreEvidence`), and `SessionsList` uses `isRestorable==true`
    for default visibility — so writing true there would mark codex records
    restorable that macOS's own evidence rules deliberately withhold. The
    change is `#if os(Linux)`; on macOS `stopWritesRestorableRecord` is
    `false` and the upsert passes `isRestorable: nil` exactly as before
    (behaviour-identical, macOS-inert). macOS compile not re-run here (ultmos
    CLT VM unreachable); the change is a guarded constant on that side.
  - **RR-SHELL** (executed presence oracle): a non-restorable record leaves a
    bare shell — the strand shape — with the agent ABSENT (no marker);
    flipping it restorable brings the agent back (argv proves the session).
  - **STOP-WRITE** (red-first, the real hook): `cmux hooks codex stop` is
    invoked against the live instance (store dirs pinned to the fixture —
    `~/.cmuxterm` never touched) and proves the record gains
    `isRestorable:true`. Red without 2b (record stays `None`).

**Part 3 — per-kind stop instrumentation (`appendAgentStopRestorableAudit`,
Linux-only).** The pre-promote strand could not be root-caused because
nothing logged whether a restorable record ever existed. The generic Stop now
appends one durable JSONL line per turn-end to `resume-stop-audit.jsonl`
(kind, sessionId, surfaceId, cwd, restorable, origin, reason) — the strain
gauge so the NEXT restore (or a human) diagnoses a record-less surface
instead of overwriting the only evidence. Additive, best-effort, size-capped.
  - Covered by STOP-WRITE's second assertion (the audit records a restorable
    write for codex); red without the write.

`agent-resume-smoke` 20 → 28, green on BOTH backends (ghostty + vte).
Red-first verified by neutralising each fix in turn: neutralising 2a reddens
the three RR-SWAP assertions (stub ran `bbbb…` in `/usr`, not `aaaa…` in
`/etc`); neutralising 2b reddens both STOP-WRITE assertions (record `None`,
no audit hit). RR-SHELL and the RR-SWAP control stay green throughout (they
bound the oracle / guard the normal path, independent of the fixes).

**Gate:** per the brief, the re-promote gate opens when parts 2/3 are
red-first green (part 1 already stood) AND helper cross-checks independently.
This turn delivers parts 2/3 green; helper's cross-check is the next step,
then the single re-promote (P1-fprintd + resume). No passkey dogfood until
the re-promote. The exact past trigger of the three strands stays
instrumented-open (Part 3) and non-blocking, as ruled.

### 2026-09-11 (parts 2/3, part-3 fix) — the audit must log the WRITE OUTCOME, not the intent

helper's independent cross-check of parts 2/3 (`helper/dossiers/2026-09-11-crosscheck-parts23.md`,
measured with a FRESH CLI from the merge, own socket, isolated stores)
CONFIRMED RR-SWAP (2a), the stop success-path (2b), the part-1 fallback, and
that 2b's Linux-gating is macOS-justified — and caught one real blocker in
Part 3.

**The bug:** the Part 3 audit logged INTENT, not the write OUTCOME. The store
persists via temp+rename (`saveUnlocked`) and `store.upsert` THROWS on a save
failure, but the generic stop called it under `try?` (swallowed) and the audit
logged `restorable:true` purely from resumable-kind membership. Deterministic
repro (helper): make `codex-hook-sessions.json` a DIRECTORY → the rename onto
it throws → NO record is written, yet the audit claimed a restorable write.
That directly contradicts the field's own contract ("WHETHER a restorable
record was written"). A sensor that lies exactly when the write fails is worse
than none.

**Fix:**
- The generic stop now wraps `upsert` in `do/catch` (no longer `try?`) and
  the audit records the observed outcome in a new `write` field
  (`written` / `failed`), SEPARATE from `restorable` (the intended property).
  The hook stays best-effort / exit 0 — the catch only records the outcome.
- **STOP-WRITE-FAIL** (red-first): store path made a directory → `write:failed`
  + hook still exits 0. Red before the fix with exactly helper's signature
  (`expected 'failed', got 'written'`); green after.
- helper side-note 1: a Stop that can't bind to a surface returned BEFORE any
  audit — now logs `write:skipped-no-target` so a record-less restore is
  diagnosable there too.
- helper side-note 2: the 5 MB cap silently STOPPED logging — now tail-rotates
  (keeps the most recent ~1000 lines), so recent diagnostics survive.

**Honest limit (helper, standing):** stub execution still does NOT prove a
real agent checkpoint restore (RR3) — the suite proves the resolver decision,
the resume command, its execution with the right session id + cwd, and the
record/audit write outcome, but not a live `codex resume <id>` reconstituting
a real conversation. That remains the open acceptance beyond this round.

`agent-resume-smoke` 28 → 30, green on ghostty AND vte. macOS path unchanged
(the `write`-outcome capture is `#if os(Linux)`; on macOS the `do/catch`
reduces to the prior `try?` swallow with no audit).

### 2026-09-11 (cmux_pk) — click-to-dogfood launcher + promote --webauthn for browser passkeys

hias's first post-re-promote passkey dogfood hit "WebAuthn isn't supported" in a
daily browser pane. Root cause (not an unmerged worktree — all passkey branches
are in linux-port): cmux ships its own browser WebAuthn (BrowserWebAuthn.swift —
an injected navigator.credentials/PublicKeyCredential polyfill + ES256 software
authenticator), gated by `BrowserWebAuthn.isEnabled == env CMUX_WEBAUTHN=="1"`,
which is off by default and "not folded into any promote" (PROGRESS 2026-09-02).
The dev build hias clicked was launched with CMUX_WEBAUTHN=1; the daily isn't.
(palma/AUTO-DECISIONS already recorded this: "CMUX_WEBAUTHN ist Laufzeit, kein
Build, ein Promote hätte nichts geändert".)

Two host-side conveniences so hias can dogfood the ceremony on the PRODUCTIVE
daily now, without waiting on the durable fix (flag → cmux.json setting, pk3 lane):

- **`cmux_pk` desktop launcher** (`install-desktop-entry.sh` now installs it
  alongside `cmux`): `Exec=env CMUX_WEBAUTHN=1 <start.sh> daily`. Same productive
  line as `cmux` (app-id/socket/session), just with browser passkeys on. Goes
  through `start.sh daily`, so the double-daily guard + backend selection still
  apply — it refuses to start a second daily, so quit `cmux` first. One line, run
  one at a time.
- **`promote.sh --webauthn`**: additive flag; exports `CMUX_WEBAUTHN=1` before the
  start, so a promote can bring the daily up with passkeys on. Default unchanged.

Why the env passthrough works: `start.sh` only scrubs the workspace/surface/socket
vars before `nohup "$BIN"`, so an ambient `CMUX_WEBAUTHN` reaches the instance.
**Verified end to end on a disposable dev2 slot, headless** (never the daily,
never the screen): `--webauthn` → the dev2 `/proc/environ` carries
`CMUX_WEBAUTHN=1`; the default run does NOT (additive, no regression). Generated
`com.manaflow.cmux.pk.desktop` passes `desktop-file-validate`.

Kept the env var as the hard-override path deliberately: even after the flag
graduates to a cmux.json setting, `isEnabled = env OR setting` keeps these
launchers (and dev/suites) working. Paired follow-on (cmux desk): the flatpak
config split-brain so the setting isn't inert under flatpak (host daily
unaffected). This turn is launcher/script only — no Swift change, no daily
restart to build it.

## 2026-12-14 — Fedora 45: flag enums import as option sets, the app stops compiling

The host moved to Fedora 45 (glib2 2.90.1, gtk4 4.24.2, libadwaita 1.10.0,
vte291-gtk4 0.84.1, webkitgtk6.0 2.54.3, swift-lang 6.3.2). Two separate
breakages came with it; this commit fixes the source one.

**1. `cmux-adw` no longer compiled.** The GLib 2.90 and VTE 0.84 headers on
this host tag their flag enums with `__attribute__((flag_enum))`
(`G_GNUC_FLAG_ENUM` in gmacros.h, `_VTE_GNUC_FLAG_ENUM` in vteenums.h) —
`GConnectFlags`, `GSpawnFlags`, `VtePtyFlags`, … Swift's Clang importer turns
a `flag_enum` into an OptionSet-style struct instead of a plain C enum. In
`Sources/CmuxAdw` that meant:

- `GConnectFlags(0)` → "missing argument label 'rawValue:' in call"
- `G_SPAWN_DEFAULT`, `VTE_PTY_DEFAULT` → "cannot find … in scope" (the
  zero-valued constants are gone from scope)

Fix: mechanical, 49 call sites in 16 files, no behaviour change —
43× `GConnectFlags(0)` → `GConnectFlags(rawValue: 0)`, 3× `G_SPAWN_DEFAULT` →
`GSpawnFlags(rawValue: 0)`, 3× `VTE_PTY_DEFAULT` → `VtePtyFlags(rawValue: 0)`.

**2. The old `cmux` CLI binary died at startup** with "symbol lookup error …
`$s10Foundation18NotificationCenterCMn`". Swift has no stable ABI on Linux; the
swift-lang 6.2 → 6.3.2 update (2026-12-02) dropped symbols the Swift-6.2-built
CLI imported. Rebuilt in place with `CMUX_GHOSTTY=1 swift build --product cmux`
— the CLI product does not compile the CmuxAdw sources, so it built before this
fix. The Swift-6.2-built `cmux-adw` of 2026-09-11 has no undefined symbols
against the 6.3.2 runtime and keeps running; it is still the daily.

**Verified** on a side build, never in the shared `.build`: detached worktree
`~/cmux-f45` at f9e950e3af9 plus this diff, built with
`CMUX_GHOSTTY=1 CMUX_GHOSTTY_OUT=$HOME/cmux/ghostty/zig-out swift build
--disable-automatic-resolution` (links the existing shim read-only,
`Package.resolved` unchanged). 14 suites via `CMUX_TEST_BUILD_DIR` —
browser-navigation, browser-popup, browser-find, browser-urlbar,
browser-profile, browser-ephemeral, browser-scheme, pane-search, pane-zoom,
session-persistence, vte-scrollback, settings, ui-commands, tmux-compat:
**194 passed, 0 failed, 1 skipped**. The same 14 against the old Swift-6.2
binary: identical, suite by suite. The one skip (ui-commands, tab drag "did not
register") is the same on both.

**Not verified.** The rest of the gate: `webauthn-*` deliberately (this host
has a real vault), webdriver-smoke, teams-siblings-smoke, agent-resume-smoke,
swap-shim-smoke, workspace-groups-smoke, dock-smoke, ghostty-eager-spawn-latch.
And the older headers: a plain C-enum import has `init(rawValue:)` too, so the
new spelling should still compile on Fedora 43 / GNOME 49 and under
`CMUX_GNOME=50`, but neither was built.

**Traps**

- Until this commit a `swift build` in the shared checkout failed, which
  incidentally protected the daily's on-disk binary. Now it succeeds and
  replaces it. Nothing was promoted: the daily still runs the 2026-09-11
  binary, and a host-local copy of it sits in
  `linux/.build/pre-rebuild-2026-12-14/`.
- A distro upgrade that bumps swift-lang can break any Swift binary built
  before it, and nothing says so until launch. After an upgrade, run
  `cmux --version`; rebuild the CLI first, it is the cheap one.
- Host-local, not in the repo: `~/.local/bin/cmux-f45` and
  `com.manaflow.cmux.f45.desktop` run the worktree build as its own slot (app
  id `com.manaflow.cmux.f45`, socket `$XDG_RUNTIME_DIR/cmux-f45.sock`). Its
  session lives in its OWN directory (`~/.local/state/cmux/f45/`), because
  `browser-profiles.json`, `profiles/` and the WebAuthn vault all resolve from
  dirname(session) — the dev and dev2 slots, whose session files share
  `~/.local/state/cmux/`, share those three.

## 2026-12-18 — Fedora 45, part 2: the Ghostty shim (Kitty race fixed, host build repaired)

The daily SIGABRTed four times on 2026-12-18 (14:44, 14:47, 14:47, 15:01)
while Claude Code drew PNG thumbnails through the Kitty graphics protocol.
The pre-analysis came from the `~/ubuntu-unity-hud` session
(`IMPORTANT-FIX-REQUEST.md`, untracked in the main checkout): a data race
on the Kitty placement state in `renderer/image.zig`. It was right.

**1. The race — upstream had fixed it in February.** `State.kittyUpdate`
rebuilds `kitty_placements` (clear, append, sort, then the two bounds) on
the renderer thread under `state.mutex` only; `State.draw` slices the list
with `kitty_bg_end`/`kitty_text_end` on the GTK thread under `draw_mutex`
only. Upstream ghostty `caec9e04d` (issue #10680, 2026-02-21) takes
`draw_mutex` around `kittyUpdate`. `linux-gtk-embed` branched off two days
earlier and never caught up; manaflow's fork `main` has the fix.
Cherry-picked as `7090555ed`. Read, not assumed: `drawFrame` never takes
the state mutex, and none of the fork's renderer changes touch locking, so
the new state → draw lock order cannot deadlock. Not taken: the
pre-analysis's "build aside, swap under the lock" variant (only saves a GTK
stall during huge image rebuilds; upstream chose the plain lock) and a
bounds clamp in `draw` (would hide the next race instead of crashing on it).

**2. The host shim did not build at all.** First build failed:
`lib_gtk_embed.zig:332: no field named 'state_mutex' in struct
'termio.Exec.FlatpakHostCommand__struct_…'`. The flatpak prong of
`ghostty_embed_surface_pid` (`d9da718b5`, 2026-09-01) is ungated; without
`-Dflatpak=true` the variant is an empty stub and Zig analyses the prong
anyway. Fixed as `a8270cfea` with Exec.zig's own pattern
(`if (comptime build_config.flatpak) … else return -1`). Both flavours
compile now (host build + a `-Dflatpak=true` compile check, 94 s each).

It went unnoticed because the only shim built after `d9da718b5` was
`ghostty/zig-out-dev` — and that one has the Flatpak host-command strings
(`strings | grep HostCommandSignal`: 3 hits, the canonical shim 0) and is
170 MB where both ReleaseSafe flavours are 125 MB — a flatpak-enabled
**Debug** build (inferred from the size; the 2026-09-01 recipe above has
no `-Doptimize`). CATCHUP's 2026-09-01 open
item (1) said to swap exactly that into the daily; it would have made the
daily sluggish (Debug) on a flatpak-flavoured shim. Superseded.

**3. `swap-shim.sh --build` used the wrong recipe** — `zig` from PATH and
Debug, while CATCHUP's cheat sheet says ReleaseSafe with the pinned
0.15.2. On Fedora 45 PATH's zig is 0.16.0, which Ghostty's `requireZig`
rejects (exact major.minor). Now: `pinned_zig` tries `$CMUX_ZIG`,
`~/.local/zig/zig-<arch>-linux-<ver>/zig`, then PATH, takes the first
whose `zig version` passes the same rule (skipping the others with a
message), and builds `-Doptimize=ReleaseSafe`. Checked four ways: PATH
zig 0.16 → skipped, pinned chosen; `CMUX_ZIG=/usr/bin/zig` → skipped with
a reason; no pinned zig → exit 2 with an install hint; unreadable zon →
exit 2.

**New shim** (`~/cmux-ghostty-f45/zig-out/lib/libghostty-gtk.so`,
ReleaseSafe, zig 0.15.2, built on Fedora 45): 125 MB like the July one, no
unresolved deps, no Flatpak strings, export list = the July shim's plus
`ghostty_embed_surface_pid` (nothing lost).

**Verification — new suite `ghostty-kitty-graphics-race`** (3 assertions;
helper `tests/helpers/kitty-placement-churn.py` places/deletes/re-places
tiny images in all three z buckets while scrolling, ~450 iterations/s).
The `CMUX_TEST_SHIM_DIR` knob loads a side-built shim into an UNCHANGED
binary through `LD_LIBRARY_PATH` (the shim path is a RUNPATH), so red and
green differ only in the shim:

- RED, daily binary (2026-09-11, Swift 6.2) + canonical July shim: **3 of
  3 runs died**, roughly 5, 11 and 18 s into the churn, every time in
  `renderer.image.State.draw` from `drawFrame` — `index out of bounds:
  index 15, len 11`, `index 38, len 7`, and once `startGreaterThanEnd`
  whose panic text never reached the log (the journal stack has it; the
  suite's "survived" assertion carries the verdict, the log grep is
  supplementary).
- GREEN, the SAME daily binary + the new shim (`CMUX_TEST_SHIM_DIR`):
  45 s (20 121 iterations), then 120 s twice (52 875, 53 360) — all 3/3,
  no panic. And the Fedora 45 binary of 2026-12-14 (`~/cmux-f45`, Swift
  6.3.2 — the flavour promote.sh will build) + the new shim: 120 s,
  53 658 iterations, 3/3. In all: 0 crashes in ~405 s / ~180 000
  iterations, against 3 crashes in 3 red runs inside 20 s each.
- `swap-shim-smoke` 24/0 on the edited script; `swap-shim.sh --dry-run
  --no-promote --from ~/cmux-ghostty-f45/zig-out` (main checkout) passes
  preflight: same filesystem, dlopen + required symbols OK, gains
  `ghostty_embed_surface_pid`, loses nothing.

**Not verified.** Only under Xvfb (Mesa llvmpipe), not on the AMD GPU of
the real desktop. The flatpak flavour only compiles; it was not run. The
rest of the gate was not run against the new shim. The daily is not
swapped or promoted. (Same day, after hias' go: the ghostty branch was
pushed to the fork and fast-forwarded into `linux-gtk-embed` at
`a8270cfea` BEFORE the parent pointer moved — CLAUDE.md submodule
safety — and `f45-shim-kitty-race` was merged into `linux-port`.)

**Traps**

- `pgrep -f <pattern>` lies in the other direction too: it reported a
  finished background build as "still building" because it matched the
  wrapper shell's own command line. Read-only here, but the verdict was
  wrong — check the build log's exit line instead.
- `ghostty-eager-spawn-latch.sh` sets `GHOSTTY_RESOURCES_DIR` to
  `$ROOT/ghostty/zig-out/share/ghostty`, and `$ROOT` is `linux/` there, so
  the path does not exist — and because the variable is set, the app's
  own resources-dir self-locate is skipped. Found, not fixed (out of
  scope); the new suite leaves the variable alone.
- The two standalone Ghostty suites both use `PAGE_PORT=0`, i.e. display
  `:90`. They are never run together by run-all, but two desks running
  them at once would collide.

## 2026-12-18 — Nix spike: cmux-adw as a pinned Nix set

Full write-up: [NIX-SPIKE.md](NIX-SPIKE.md) (branch `nix-spike`). In short:
`linux/nix/flake.nix` builds the shim, cmux-adw and the CLI as one set
from nixos-unstable (Swift 6.4.2, GTK 4.24.1) with zero source changes;
`linux/scripts/nix-set.sh` runs it as its own slot with profile
generations (build / rollback / switch verified, a running slot keeps
its store path). Real desktop: Vulkan on RADV and GL on radeonsi from the
Nix Mesa, Kitty churn clean. Gate: 216/2/7 — `browser-profile-smoke`
fails 3/3 on the set (Ghostty `GLInitFailed` after a browser+terminal
restore, then a SIGSEGV via `ghosttyGrabFocus` on closing that
workspace). Wrapper env leaks into pane shells (host `eglinfo` ran on the
Nix Mesa; Nix Mesa paths crashed a host Xvfb). Recommendation: keep the
flake, do not move the daily yet. Nine build traps recorded there.

Found on the way, not Nix: the suites inherit `GHOSTTY_RESOURCES_DIR` from
a standalone-Ghostty shell, which false-redded `session-persistence-smoke`
2/2 on the Fedora build (28/28 unset). GAPS row added.

## 2026-12-18 — after the Nix spike: focus crash, shim GL RUNPATH, harness hygiene

hias's call after the spike: go fully Nix, keep the flake on linux-port
(merged `07bcf2a0ddc`), and fix what the spike found. Four commits:

1. **Harness: never inherit `GHOSTTY_*`/`LIMUX_*`** (`103d1241356`).
   `lib.sh start_instance` and `scratch.sh start` scrub them (as
   `~/.local/bin/cmux-f45` did). Red before: `session-persistence-smoke`
   27/1, 2 of 2, on a good Fedora build run from a standalone Ghostty
   terminal; green after: 28/0 with the variable still in the caller's env.
   `ghostty-eager-spawn-latch` lost a `GHOSTTY_RESOURCES_DIR` that pointed
   at a path that never existed.
2. **Release window focus before removing a closed workspace's tree**
   (`a931d7c3d178`). The closed-tab path in `TerminalStackWidget.sync`
   lacked the guard the skeleton-rebuild path already had; both now share
   `releaseWindowFocus(inside:)`. Trigger: Ghostty surfaces that failed to
   initialize leave focus on a split's GtkPaned, whose last ref is then the
   window's focus. Red: `browser-profile-smoke` on the Nix set, SIGSEGV
   3/3. Green: 14/0 twice, no core dumps — with 9 `GLInitFailed` surfaces
   still present, i.e. the app now survives failed surfaces.
3. **Nix shim: libglvnd in the RUNPATH** (`2d862f8770eb`). Ghostty's glad
   loader dlopen()s `libGL.so.1`/`libOpenGL.so.0`/`libEGL.so.1` by name
   and the shim needs none of them, so a Nix process resolved them only if
   something else had loaded libglvnd first. `patchelf --add-rpath` in
   postFixup (after shrink-rpath). `GLInitFailed` 9 → 0.
4. **Harness: resolve Ghostty resources on purpose** (`f5dc7aeae038`).
   Scrubbing exposed what the inherited variable had masked: a worktree
   build without a checked-out ghostty submodule cannot self-locate its
   resources, so cwd/prompt assertions fail (session-persistence 27/1,
   settings 5/1 on the fixes worktree). Resolution order:
   `CMUX_TEST_GHOSTTY_RESOURCES_DIR` → self-locate → main checkout's
   share dir (announced). Both suites green in the worktree.

Gates on the committed tree: Nix set 218 passed / 0 failed / 7 skipped;
Fedora build of the branch 217 / 0 / 8. Both from the committed tree.

**Ruled out on the way** (for the GL failures): a missing GBM backend
path, GTK's Vulkan renderer (`GSK_RENDERER=ngl`), host libraries inside
the Nix process (only the locale archive is mapped). And `GDK_DISABLE=gl`
does NOT reproduce the crash on Fedora — Ghostty then fails earlier
(`GLAreaError`, no context), which leaves focus elsewhere.

**Trap:** exporting Nix Mesa paths (`GBM_BACKENDS_PATH`,
`LIBGL_DRIVERS_PATH`) into a suite's environment crashed the HOST Xvfb —
the env-leak blocker, demonstrated by accident. Set such variables for
the app only (a wrapper), never for the harness.

**Not done:** the daily still runs the pre-fix binary (`3806d8d8b`);
promote is hias's checkpoint. Env hygiene for pane shells (the last Nix
blocker) is unstarted.

## 2026-12-18 — the last Nix blocker: a wrapper's env no longer reaches the panes

RED first (`a5260fb087cc`): new suite `wrapper-env-hygiene-smoke` plays a
launcher wrapper through INSTANCE_ENV and reads a pane's env, VTE and
Ghostty legs. Against the Fedora build: 4/6 — both legs saw
`from-wrapper|from-wrapper|<list>|1`.

GREEN (`4fa19420ce12`), one convention on three sides — `CMUX_WRAPPER_ENV`
lists the names a launcher changed, `CMUX_HOST_ENV_<NAME>` holds each
pre-launcher value (absent = was unset):
- **cmux-adw** `PaneEnvironment.forPanes` for every VTE spawn (pane
  shells, respawn, Dock), with `VTE_SPAWN_NO_PARENT_ENVV` — VTE MERGES
  envv into the parent env, so a removal would not stick otherwise.
- **Ghostty fork** `2bb232f79` `os/wrapper_env.zig`: gtk
  `Surface.defaultTermioEnv` and `os.open` (xdg-open now gets an explicit
  env_map — a link click used to start the host browser on the Nix Mesa).
- **Nix set**: `bin/cmux-adw` first sources `linux/nix/record-host-env.sh`;
  the names come from the wrapper's own arguments at build time (minus
  PATH: panes should find the set's `cmux`).

The app process keeps the wrapper's values (WebKit children need them).
Evidence: the suite 10/10 on the Fedora build with the new shim and 10/10
against the Nix set (real wrapper nested around the suite's fake one);
the leak probe in a Nix pane now shows Fedora's Mesa again (host
`eglinfo`/`vulkaninfo`: LLVM 23.1.5, was 21.1.8) and no Nix GL/GIO
variable; XDG_DATA_DIRS starts with the host entries. Gates on the
committed tree: Nix set 218/0/7, Fedora build 217/0/8.

**Trap:** the suite's Ghostty leg goes red against the canonical Fedora
shim (`ghostty/zig-out`, still `a8270cfea`) — correctly, it has no
`wrapper_env`. Harmless on Fedora (no wrapper, no `CMUX_WRAPPER_ENV`), so
the swap can ride the next promote: `swap-shim.sh --from
~/cmux-ghostty-f45/zig-out-envhyg` (ReleaseSafe, built from `2bb232f79`).
Until then the suite stays standalone, not in run-all.

**Trap:** the ghostty submodule's git dir is a shallow clone; a flake
`--override-input ghostty-src git+file:///…/.git/modules/ghostty?rev=…`
fails ("object not found") without `&shallow=1`.

## 2026-12-18 — the daily can run from the Nix set (prepared, not switched)

hias's go after the env-hygiene fix: prepare moving the daily onto the Nix
set. Three commits plus a bug the work surfaced.

**Second launch steals the socket — RED `68c22f3d142b`, GREEN
`29c89a432fa2`.** `ControlSocketServer.start()` runs in `CmuxApp.init()`,
before GApplication hands an activation over, and unlinked + rebound the
path unconditionally. A second launch (the old desktop starter clicked
while cmux ran) left the running instance serving a socket nobody could
reach: suite `second-launch-smoke` 3/2 — the first instance alive but
deaf, the path held by a non-cmux pid (likely a child that inherited the
listening fd). Fix: probe the path first and never take over a socket
somebody answers on (and clear `path`, so a later `stop()` cannot unlink
it); listening socket SOCK_CLOEXEC, accepted fds FD_CLOEXEC (accept4 is
not visible to Swift's Glibc import). 5/5, Fedora and Nix.

**Flavors (`6566698631be`).** `start.sh use nix|fedora` stores the daily
line's flavor; `daily`/`status`/`launch` and `promote.sh` follow it (dev
slots stay fedora; `--nix`/`--fedora` override). Nix: the profile's
wrappers to run, the libexec ELF for ldd/shim-guard, `nix-set.sh build`
as promote's build step, flavor + set path in the promote manifest.
`start.sh launch` is the desktop starter's entry: if the daily runs it
focuses the window over the daily's own socket (`rpc window.focus`).

**Two measurements that shaped `launch`:**
- Every GApplication activation opens ANOTHER main window: one D-Bus
  `org.freedesktop.Application.Activate` took a dev2 instance from 3 to 4
  windows (adwaita-swift runs the scene setup on every `activate`);
  `window.focus` kept it at 4. GAPS row.
- The Debug CLI's implicit socket resolution never finds a running daily
  from outside cmux (bundle id `com.cmuxterm.app.debug` → dev variant →
  `/tmp/cmux-debug.sock` + marker files the Linux app never writes). So
  `start.sh`'s `ping_daily` said "not running" from a plain terminal and
  `start.sh daily` would start a second daily; it now uses the same
  explicit `daily_socket()` as promote.sh. GAPS row for the CLI itself.

**Rehearsals, isolated** (temp XDG_STATE/DATA/RUNTIME dirs, a private
D-Bus via `dbus-run-session`, Xvfb :151 — the real daily, its socket,
session and flavor file untouched; the real CLI's resolution was checked
to be unchanged, no marker files exist anywhere):
- `promote.sh --slot dev2 --nix` (built generation 1 of a temp profile,
  started dev2 from it), then `--no-build` again: new pid, 2/2 workspaces
  back, manifest `flavor: nix`.
- The daily path with a copy of the real session: `use nix` → `launch`
  starts the daily from the profile → `launch` again only focuses (one
  process, window count unchanged) → `status` reports nix + generation →
  all 16 current workspaces restored, `system.build` flavor nix.

Gates on the committed branch: Nix set 218/0/7 (+ second-launch 5/0),
Fedora build 217/0/8.

**Not done (hias's checkpoint):** the switch itself — `start.sh use nix`,
`install-desktop-entry.sh`, `promote.sh` from outside the daily.
