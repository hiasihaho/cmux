# 02 — "cmux v2": Upstreams Rust-Core `cmux-tui` (Refresh 2026-10-26)

"cmux v2" meint hier Upstreams zweite Architektur: ein autoritativer
Rust-Backend-Core (`cmux-tui-core`) mit Protokoll-Frontends (TUI, Web,
privates macOS-Frontend `cmux-lite`), öffentlich adressiert als
`cmux.protocol/2`. Das Grundlagen-Dokument ist
[`docs/linux-port/COMPARISON.md`](../docs/linux-port/COMPARISON.md)
(Stamp 2026-08-21). Dieses Kapitel misst nur, **was sich seitdem bewegt
hat** und was das für einen Rust-Rewrite bedeutet.

## 1. Delta seit dem Stamp

| Messgröße | 2026-08-21 (COMPARISON) | 2026-10-26 (`42c27fab6a5`) |
|---|---|---|
| Upstream-Commits gesamt seit Worktree-Stand `786a35d099` | — | **10.073** |
| davon in `cmux-tui/` | — | **1.586** (~25/Tag, Tempo unverändert) |
| `cmux-tui-core` LOC (Rust) | ~140.000 | **~171.000** (+22 %) |
| alle `cmux-tui/crates/*` LOC | ~359.000 | **~464.000** (+29 %) |
| Workspace-Crates | 14 | **17** — neu: `cmux-cloud-cli`, `chatmux-relay`, `cmux-wg` (In-Process-WireGuard: boringtun + Userspace-TCP) |
| Öffentliches Protokoll | `cmux.protocol/2` | `cmux.protocol/2` (unverändert; "may receive backward-compatible optional additions") |
| Privates Control-Protokoll / Remote | 12 / 5 | **12 / 5 (unverändert)** |
| `send-mouse` / `send-focus` (Render-Mode-Input) | "required vNext primitives" | **unverändert vNext** (`spec/frontends.md:145`) |
| Native Frontends in-tree | nur `web` | **nur `web`**; macOS-Frontend weiter privat in `manaflow-ai/cmux-lite` |
| Linux-GUI-Frontend von Upstream | keins | **keins** (kein Treffer für gtk/linux-frontend in docs/spec) |
| Journal-Restoration | "Pending" | **weiter pending**: "Verified root ownership leases and live application of a restored model remain pending" (`spec/session-journal.md:15`) |
| ACP (Agent Client Protocol) | — | **kein Treffer** in README/docs/spec/crates |
| MCP | — | nur erwähnt in `docs/agent-hooks.md` (Hook-Kontext), kein eigener Server/Client |
| Browser-Panes | attach-only CDP | unverändert: "cmux-tui does not discover or launch an isolated Chrome process"; benötigt `cmux-browser`-Provider; Rendering als Kitty-Graphics-Screencast |

**Lesart:** Die Investition fließt weiter in **Remote/Cloud/Transport**
(WireGuard-Crate, Cloud-CLI, zweiter Relay) — nicht in Frontend-Input,
nicht in ein Linux-GUI, nicht in Agent-Protokolle. Jeder der fünf
"Resolve"-Punkte aus COMPARISON ist nach neun Wochen offen.

## 2. Was ein Rust-Rewrite von `cmux-tui` **als Crates** nehmen könnte

Das ist der eigentliche neue Blickwinkel gegenüber COMPARISON: dort ging
es um "Frontend über den *Daemon*". Mit einem Rust-Host stellt sich die
Frage zusätzlich **auf Crate-Ebene** — Code teilen statt Prozesse.

| Crate | Was es ist | Nutzbar für cmux-adw-in-Rust? |
|---|---|---|
| `ghostty-vt-sys` / `ghostty-vt` | bindgen-FFI + sichere Hülle um **libghostty-vt** (Ghosttys VT-Parser als C-Lib, per Zig aus dem vendored Submodule gebaut; `links = "ghostty-vt"`) | **Ja, direkt.** Ein reiner Parser, kein Renderer. Für "parse-once, render-selbst" (eigener GTK-Renderer) die beste verfügbare Rust-Terminal-Engine der Ghostty-Linie. Zig bleibt Build-Abhängigkeit — wie heute beim Shim |
| `cmux-pty` | PTY-Spawn/Resize (portable-pty) | Ja, klein und klar |
| `cmux-tui-core` | Topologie, Terminal-Runtime, SQLite-Journal, Control-Socket, Remote-Hooks — 171 kLOC | **Als Ganzes nein** (es *ist* der Daemon; `publish = false`, alle Crates 0.1.0 unveröffentlicht). Als Lesevorlage für Journal- und Placement-Modell: ja |
| `bindings/rust` (`cmux` SDK) | blocking Client für `cmux.protocol/2` | Ja — für Strategie "Frontend über Daemon" (06, Option D/E) |
| `cmux-tui-cdp` | CDP-Client für `cmux-browser` | Nein — wir haben WebKitGTK; CDP wäre der Engine-Tausch, den roadmap/06 verworfen hat |
| `cmux-remote*`, `cmux-relay`, `cmux-wg`, `cmux-cloud-cli`, machine-protocols | Remote-Stack | Nur über Strategie D/E (Daemon) sinnvoll; in-process einbetten wäre Fork-Pflege von 200+ kLOC |

**Konsequenz:** Die Crate-Wiederverwendung ist **punktuell** (VT-Parser,
PTY, SDK), nicht architektonisch. Nichts in `cmux-tui` ist als Library
für fremde Hosts veröffentlicht; die Workspace-Policy ist
`publish = false`. Ein Rust-Host, der `ghostty-vt` zieht, zieht es per
`git`-Dependency auf ein Monorepo mit ~25 Commits/Tag — oder vendort.

## 3. Was sich an der Frontend-Frage geändert hat: nichts, und das ist die Antwort

Die COMPARISON-Empfehlung ("kein Frontend-Rewrite, solange Render-Mode-
Input fehlt und das Protokoll prelaunch ist") stand unter der Annahme,
dass sich beides in Wochen bewegt. Neun Wochen und 1.586 Commits später
hat sich beides *nicht* bewegt. Das verschiebt die Einschätzung:

- **Render-Mode ist für ein GUI-Frontend nicht die Zukunft, sondern ein
  TUI-Feature.** Ein GTK-Frontend würde ohnehin "bytes mode" fahren und
  seinen eigenen VT halten — und genau dafür liefert Upstream mit
  `ghostty-vt` jetzt die Rust-Engine. Das macht *Rust-Host + ghostty-vt +
  eigener Renderer* zu einer Option, die 2026-08 noch nicht sichtbar war.
- **Der Daemon als Session-Owner** (detach/attach, Placement-Modell,
  Remote) bleibt der einzige Grund, überhaupt gegen `cmux.protocol/2` zu
  bauen. Wer das nicht braucht, braucht v2 nicht.
- **Restoration pending** heißt weiterhin: unser JSON-v3-Restore ist das
  einzige, das heute *funktioniert*. Ein Umstieg auf das Journal wäre ein
  Rückschritt im Nutzererlebnis bis Upstream liefert.

## 4. Kohabitation (praktisch, unverändert)

CLI-Namenskollision (`npx cmux`), gleiche Config-Dir (`~/.config/cmux/`,
disjunkte Dateien), disjunkte Env-Namespaces (`CMUX_TUI_*`/`CMUX_MUX_*`
vs `CMUX_SOCKET_PATH`/`CMUX_*_ID`), disjunkte Sockets. Siehe COMPARISON
§13. Für Strategie D/E (06) käme dazu: unsere Skills/Harnesses sprechen
verb-first; ein Adapter müsste beide Grammatiken auf einen Daemon mappen.

## 5. Refresh-Anleitung

```sh
cd ~/cmux-upstream && git fetch upstream && git checkout --detach upstream/main
cd cmux-tui
git rev-list --count 42c27fab6a5..HEAD -- .            # Tempo
grep -n "send-mouse" spec/frontends.md                  # Render-Input
sed -n '/^members/,/^]/p' Cargo.toml                    # Crates
ls frontends; grep -rln -i "gtk\|linux" docs spec       # Linux-Frontend?
grep -n "pending" spec/session-journal.md               # Restoration
grep -rli "agent client protocol" docs spec crates      # ACP
```
