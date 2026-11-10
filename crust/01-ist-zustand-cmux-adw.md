# 01 — Ist-Zustand: was ein Rust-Rewrite ersetzen müsste

Stand 2026-10-26, gemessen am Branch `linux-port` (`3355b02918`). Dieses
Dokument ist die **Inventur**: was der Swift-Port heute kann, wie groß er
ist, und welche Teile davon in einem Rewrite *erhalten*, *ersetzt* oder
*geerbt* werden könnten. Die Bewertung der Kandidaten steht in 02–05, die
Kombinationen in 06, die Empfehlung in 07.

## 1. Größe — die Zahl, die alles kalibriert

| Komponente | LOC | Sprache | Bemerkung |
|---|---:|---|---|
| `linux/Sources/CmuxAdw` (App) | ~19.000 | Swift | 46 Dateien, GTK4/libadwaita via adwaita-swift |
| `linux/Sources/CmuxCLI` + C-Module | ~3.000 | Swift/C | Linux-Hälfte der CLI, JSONC-Parser, Modulmaps |
| **`CLI/cmux.swift` (geteilt mit macOS)** | **36.160** | Swift | eine Datei; baut unverändert auf Linux; definiert die gesamte Verb-Grammatik, Agent-Hooks (9+ Agents), feed, teams, omx, Sentry-Scrubbing |
| Ghostty-GTK-Shim | n/a | Zig | Fork `hiasihaho/ghostty`, Branch `linux-gtk-embed`; `libghostty-gtk.so` |
| Tests | 44 Einträge, 36 Suites | Bash/Python/C | Xvfb-basiert, Display-Registry :90–:159 |
| Doku | ~40 Dateien | Markdown | PARITY/GAPS/PROGRESS/features-Atlas/ADRs |

Zum Vergleich der "cmux v2"-Seite (Upstream `cmux-tui`, Stand des
Worktrees `~/cmux-upstream` 2026-08-18, Refresh in 02):

| Crate | LOC |
|---|---:|
| `cmux-tui-core` allein | ~140.000 Rust |
| alle `cmux-tui/crates/*` | ~359.000 Rust |

**Lesart:** Der Linux-Port ist mit ~22 kLOC App-Code klein. Die
versteckte Masse ist die geteilte CLI (36 kLOC) — die ist auf Linux kein
"Port", sondern wird *geerbt*. Jede Rust-Strategie muss sagen, was mit
dieser Datei passiert (siehe §5).

## 2. Die vier Subsysteme und ihre Bindungen

### 2.1 Terminal-Hosting
- **Standard: eingebettetes Ghostty** über den eigenen GTK-Embedding-Shim
  (`CMUX_GHOSTTY=1` Build, `CMUX_TERM=ghostty` Runtime). Liefert Shell-
  Integration, Scrollback, OSC-Titel/pwd, Bell→Attention, Find-Overlay.
- **Fallback: VTE** (`vte-2.91-gtk4`).
- Bekannte Kosten: der Shim exportiert gebündelte libpng-Symbole (killt
  WebKit-Favicons, GAPS "Now"), Fast-Churn-Leak (roadmap/05), Shell-Spawn
  erst beim ersten Map (Xvfb-Pflicht in Suites), Shim-Swap nur per
  `swap-shim.sh` (SIGBUS-Gefahr bei Overwrite).
- **Rewrite-Relevanz:** Der Shim ist Zig und sprachneutral (C-ABI). Ein
  Rust-Host bindet ihn per `bindgen` genauso wie Swift per Modulmap. VTE
  hat gepflegte Rust-Bindings (`vte4`). Nichts hier ist Swift-spezifisch.

### 2.2 Browser-Panes (das stärkste Subsystem)
- WebKitGTK 6.0, ~92 geteilte v2-Methoden implementiert, plus Linux-only:
  Konsolen-Capture ab Page-Load auf strict-CSP-Sites (User-Script +
  Script-Message-Handler), isolierte Welt `cmuxAutomation`, W3C-WebDriver-
  Opt-in mit trusted input (`CMUX_WEBDRIVER=1`), Inspector als Pane,
  Full-Page-Screenshots, Navigations-Barriere, native Session-State-Blobs
  (echte Back/Forward-Liste nach Restart), Popups-als-Tabs mit Burst-Budget,
  `cmux search` über alle Panes, ephemere Profile.
- **Passkeys/WebAuthn** (P1a/P1b gemergt, 2026-09): Document-Start-Polyfill
  + `cmuxWebAuthn`-Bridge in eigener Script-World, ES256-Software-
  Authenticator, AES-GCM-Vault (v2-Envelope, Keyring/Portal-Key-Provider),
  CXF-Export (scrypt). ~3.000 LOC allein für WebAuthn/CXF.
- **Rewrite-Relevanz:** Dies ist das Subsystem, das **jede** Strategie
  behalten muss — cmux-tui (v2) hat es bewusst *nicht* (attach-only CDP).
  Rust-Bindings: `webkit6` (gtk-rs). Die Frage, ob `webkit6` UserScript,
  ScriptWorld, ScriptMessageHandler-with-reply, WebsiteDataManager,
  Inspector und den Automation-Handshake abdeckt, entscheidet, ob dieses
  Subsystem in Rust 1:1 geht (Antwort in 04).

### 2.3 Control-Plane
- Unix-Socket, JSON-lines, **macOS-kompatibles v2-Protokoll** (plus v1-
  Aliase), `ControlProtocol.swift` 3.5 kLOC + `BrowserAutomation.swift`
  2.9 kLOC = die beiden größten Dateien des Ports.
- PARITY-Zählung: 73 ✅ · 10 🟡 · 16 ❌ Zeilen; GAPS: 52 Zeilen in
  Now/Next/Later/Not-planned.
- feed.* (Hook-Events, `feed.push`/`feed.list`), hooks für Claude/Codex/
  OpenCode/Pi/…, Agent-Auto-Resume (14-Agent-Tabelle,
  `debug.resume_plan`), `system.top`, teams/tmux-compat-Shim.
- **Rewrite-Relevanz:** Protokoll ist sprachneutral; die *Semantik*
  (Fokus-Erhalt, Hintergrund-Workspaces, Caller-Target-Auflösung,
  Timeout-Replies mit `id: null`) steckt in 3.5 kLOC Swift und in 36
  Suites. Das ist der Teil, bei dem ein Rewrite am leichtesten still
  Verhalten verliert.

### 2.4 Shell, Sidebar, Sessions, GNOME-Integration
- libadwaita-Shell (AdwTabView pro Pane, GtkPaned-Bäume, Sidebar mit
  Workspace-Groups, Dock-Panel, Preferences, DnD), GNotification-Delivery
  mit Suppression-Contract, Session-Schema v3 (XDG JSON, Out-of-band-
  Scrollback-Dateien, WebKit-Session-Blobs), Live-Reload von `cmux.json`.
- Bekannte Schmerzen: adwaita-swift-Pin (GNOME 49 vs 50 Doppelbuild im
  Container), ListBox-Render-Desync unter Churn, Hoster-Repo der
  Bindings nach Codeberg umgezogen (GAPS, 2026-09-10).
- **Rewrite-Relevanz:** **adwaita-swift ist der schwächste Baustein des
  Stacks** — ein Ein-Personen-Projekt mit GNOME-Versions-Pin, dessen
  Hosting schon einmal umgezogen ist. gtk4-rs/libadwaita-rs sind dagegen
  das meistgenutzte GNOME-Binding außerhalb von C/Vala. Das ist das
  stärkste *technische* Argument für Rust, unabhängig von cmux v2.

## 3. Was nicht im Port ist (und was ein Rewrite nicht mit-erfinden darf)

Bewusst nicht (CONCEPTS.md): SSH/Remote, iOS, Cloud-VMs, Multi-Window,
Canvas. Offen (GAPS "Next"/"Later"): Command-Palette, Shortcut-Rebinding,
Sidebar-Pills, Vault/Diff/Markdown-Viewer, TextBox, Flatpak, Download-
Handling, Tab-DnD, Multi-Window.

Ein Rewrite, der diese Lücken "nebenbei" schließen will, scheitert am
Umfang. Sie gehören in die Feature-Roadmap *nach* dem Parity-Punkt.

## 4. Was den Port heute wertvoll macht (Erhaltungs-Liste)

1. **Self-Hosting-Loop**: Entwicklung im Port selbst, Promote-Protokoll,
   Dogfood-Harness mit stehender Einwilligung, Scratch-Displays.
2. **Browser + Automation + Passkeys** (2.2) — ohne Gegenstück in v2.
3. **macOS-kompatible Verb-Oberfläche** — alle Skills, Harnesses, Memos
   und Agent-Konventionen dieses Repos sind darauf geeicht.
4. **Test-Harness** (36 Suites, Display-Registry, Freshness-Preflight,
   Flake-Hunter) — sprachneutral, weil Bash gegen den Socket.
5. **Doku-Korpus** (PARITY/GAPS/PROGRESS/ADRs/features-Atlas).

Punkte 1, 4, 5 überleben jeden Rewrite unverändert, *solange das
Socket-Protokoll bleibt*. Das ist die wichtigste Design-Invariante für 06.

## 5. Die CLI-Frage (36 kLOC, die niemand portieren will)

Drei Optionen, jede mit Konsequenz:

| Option | Was passiert | Kosten | Risiko |
|---|---|---|---|
| **A. Swift-CLI behalten** | Rust-App + unveränderte `CLI/cmux.swift` | 0 | Zwei Toolchains im Flatpak; Upstream-Merges der CLI bleiben wie heute |
| **B. cmux-tui-CLI übernehmen** | noun-first-Grammatik (`workspace create`), `cmux.protocol/2` | Rewrite aller Skills/Harnesses/Memos; Bruch mit macOS-Grammatik | Protokoll "prelaunch" (COMPARISON §7, §13) |
| **C. Rust-CLI mit macOS-Grammatik** | Neuschreiben der verb-first-Grammatik gegen das v2-JSON-Protokoll | sehr hoch (36 kLOC Vorlage, Agent-Hook-Kataloge für 9+ Agents) | langsame Drift gegenüber macOS |

**Einschätzung:** A ist die einzige Option, die einen Rewrite nicht auf
Jahre streckt. "Alles auf Rust" (die 3-Zeilen-Notiz im Repo-Root) wäre
für die *App* vertretbar, für die CLI nicht — es sei denn, die CLI-
Entscheidung fällt mit der Protokoll-Entscheidung zusammen (Strategie
"Frontend über cmux-tui-core", siehe 06).

## 6. Messbare Invarianten für jeden Rewrite-Pfad

Damit ein Rewrite nicht "fertig" heißt, bevor er es ist:

- `linux/scripts/capabilities-sweep.py` grün gegen beide Protokoll-
  Generationen.
- Alle 36 Suiten in `linux/tests/` laufen unverändert gegen den neuen
  Binary (sie sprechen nur Socket + Xvfb).
- `webauthn-smoke`, `verbs`, `keyisolation`, `cxf-*` auf dem Stand
  CATCHUP 2026-09-10 (32/0, 17/0, 5/0, 13/0, 15/0).
- Session-Datei v3 wird *gelesen* (Migration), nicht neu erfunden.
- Promote-Protokoll (`promote.sh`, `session.save` final-save-Semantik)
  funktioniert gegen den neuen Binary.
