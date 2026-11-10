# 06 — Der Kombinationsraum

Sieben Architektur-Optionen, jede mit: was wird **geerbt** (nicht selbst
gebaut), was **bleibt** (aus dem heutigen Port), was **stirbt**, Aufwand,
Risiko, und was sie an die Protokoll-/CLI-Frage (01 §5) bindet. Zwei
orthogonale Add-ons (ACP-Client-Layer, Memory-Dienst) am Ende, weil sie
mit *jeder* Option kombinierbar sind — und keine davon Rust erfordert.

Lesehilfe: die Optionen unterscheiden sich entlang **drei unabhängiger
Achsen**, die der Paste vermischt:

| Achse | Pole |
|---|---|
| **Sprache des Hosts** | Swift (heute) ↔ Rust |
| **Session-Owner** | der GUI-Prozess (heute, wie macOS) ↔ ein Daemon (`cmux-tui-core`, Forgetty-artig, SynapsCLI-artig) |
| **Agent-Kanal** | PTY + Hooks + Feed (heute) ↔ zusätzlich ACP als typisierter Kanal |

"Rust" entscheidet nur Achse 1. "cmux v2" entscheidet Achse 2. Die
Harnesses aus 03 liegen auf Achse 3. Das ist der Grund, warum "wenn wir in
Rust nachbauen, *dann* hätten wir evtl. die Option auf v2" nicht stimmt:
die Option auf v2 besteht heute schon (Swift kann JSON über einen Socket),
und ein Rust-Host hat sie nicht mehr als ein Swift-Host.

---

## A — Status quo plus: Swift bleibt, gezielt entschärfen

- **Geerbt:** nichts Neues.
- **Bleibt:** alles (01 §4).
- **Stirbt:** nichts.
- **Was man tun würde:** die adwaita-swift-Abhängigkeit pinnen/vendoren
  (Codeberg-Umzug, GAPS 2026-09-10), GNOME-50-Container-Build
  beibehalten, GAPS "Now" abarbeiten, Flatpak.
- **Aufwand:** 0 für Architektur. **Risiko:** adwaita-swift bleibt ein
  Ein-Personen-Binding mit GNOME-Versions-Pin; jede GNOME-Major-Version
  ist ein Wartungsereignis. Swift auf Linux bleibt Nische (swiftly
  unterstützt Fedora nicht; DEPENDENCIES.md).
- **Bindet an:** nichts. CLI-Option A (Swift-CLI behalten) automatisch.

## B — Rust-Rewrite 1:1 (gleiche Architektur, gleiche Protokolle)

GUI-Prozess bleibt Session-Owner; gtk4-rs + libadwaita + vte4 + webkit6 +
unser Ghostty-Shim per bindgen; Session v3 lesen; dasselbe v2-Socket-
Protokoll; `CLI/cmux.swift` **unverändert** (CLI-Option A).

- **Geerbt:** gtk4-rs-Ökosystem (löst adwaita-swift), `libghostty-vt`-
  Erfahrung/limux-Referenzcode für GLArea-Lebenszyklus, Flatpak-Tooling.
- **Bleibt:** Shim (Zig), Test-Harness (36 Suiten, sprachneutral),
  Doku-Korpus, Dogfood-Loop, Promote-Protokoll, Session-Format,
  Skills/Harnesses/Memos (gleiche Verben), CLI.
- **Stirbt:** 22 kLOC Swift; das Wissen in `ControlProtocol.swift` und
  `BrowserAutomation.swift` muss *transkribiert* werden, nicht
  neu-entworfen.
- **Aufwand:** 22–28 kLOC Rust, **3–5 Monate** bis Parität (04 §10);
  Browser/WebAuthn ~7 kLOC Transkription mit voller API-Deckung (04 §4).
- **Risiko:** Mittel. Stiller Verhaltensverlust in der Control-Plane
  (nur durch die Suiten + capabilities-sweep abgefangen); Zig-Drift der
  Forks; **Neustart des Dogfood-Zyklus** (der Port entwickelt sich in
  sich selbst — während des Rewrites läuft der Swift-Daily weiter, der
  Rust-Dev-Slot wird promoted, sobald die Invarianten aus 01 §6 grün sind).
- **Bindet an:** nichts Neues. Hält jede spätere Option (D, E, ACP) offen.
- **Zwei Toolchains im Flatpak** (Rust-App + Swift-CLI) — oder die CLI
  bleibt Host-seitig außerhalb des Sandbox (ist heute schon so, GAPS
  "Flatpak reads a config file nobody edits").

## C — Rust-Rewrite als Frontend über `cmux-tui-core` (Daemon)

Der Rust-GTK-Host wird ein Protokoll-Frontend: `cmux-tui-core` besitzt
Sessions/Terminals/Journal/Remote; das GUI attached per `cmux.protocol/2`
bzw. privatem Frontend-Protokoll v12 (CmuxLite-Vorbild, COMPARISON
Anhang A: ~9 kLOC, davon ~3 kLOC harte Logik).

- **Geerbt:** detach/attach, Placement/Resource-Modell, Screens,
  Remote-Stack (Noise, Iroh, Relays, **WireGuard** seit 2026-10), SDKs,
  Journal-Durability (sobald Restoration landet), Windows-Reichweite.
- **Bleibt:** Browser-Subsystem (außerhalb des Daemon-Modells als
  eigener Pane-Typ — der Daemon kennt nur CDP-Browser), GNOME-Citizenship,
  Dogfood-Loop.
- **Stirbt:** unser Session-Format, unsere Terminal-Hosting-Schicht
  (Shim bleibt nur für Rendering in bytes-mode), unsere Control-Plane-
  Semantik (Daemon ist autoritativ), **die macOS-CLI-Grammatik** (Daemon
  spricht noun-first; CLI-Option B oder ein Adapter), feed.* (Daemon hat
  sein Journal-Agent-Modell).
- **Aufwand:** Frontend ~10–15 kLOC + Browser-Transkription ~7 kLOC +
  Adapter für unsere Verben; **plus Protokoll-Jagd** bei ~25 Commits/Tag.
- **Risiko:** **Hoch, und seit 2026-08 nicht gesunken** (02 §1): Render-
  Mode-Input (`send-mouse`) weiterhin vNext → bytes-mode mit eigenem VT
  → man behält ohnehin den Terminal-Stack; Restoration pending; Protokoll
  prelaunch; cmux-lite privat; kein ACP im Core. Alle fünf "Resolve"-
  Punkte aus COMPARISON offen.
- **Bindet an:** Upstreams Roadmap. Die Skills/Harnesses dieses Repos
  müssten auf noun-first umgeschrieben oder über einen Adapter bedient
  werden.

## C′ — limux als Startpunkt (Fork oder Beitrag)

Variante von B mit vorhandener Codebasis: limux (04 §7) hat 46 kLOC GTK-
Host, GLArea-Ghostty-Embedding, webkit6-Browser, Sidebar/Groups/DnD,
Packaging (.deb/AppImage/AUR), 25 Contributors, MIT — und spricht 35 cmux-
v2-Methoden.

- **Geerbt:** die ganze GUI-Schale, Reparenting-Lösungen, Packaging,
  Community.
- **Bleibt (nach Portierung):** Test-Harness, Doku, Skills — **nur wenn
  limux auf unsere Protokoll-Vollständigkeit gebracht wird** (92 Browser-
  Methoden, feed.*, Session v3, `CMUX_*`-Env statt `LIMUX_*`).
- **Stirbt:** unsere GTK-Schale (ersetzt), ggf. unsere CLI-Bindung (limux
  hat eine eigene `limux`-CLI, 6,9 kLOC).
- **Aufwand:** Browser-Automation + WebAuthn + Control-Plane-Rest
  ~10–12 kLOC *in fremder Codebasis*; Env-Namespace-Verhandlung; Upstream-
  Beziehung zu am-will. Realistisch **2–4 Monate**, aber mit sozialem
  Koordinationsaufwand.
- **Risiko:** Mittel. Zwei Produkte, ein Name-Space; limux' `cmux-
  parity-plan.md` zeigt eine Zwei-Server-Architektur (Standalone-Dispatcher
  + Embedded-Bridge-Teilmenge), die unsere Suiten vermutlich nicht
  bestehen würde, bevor die Bridge vollständig ist. Fork ⇒ Pflege von 46
  kLOC fremdem Code; Beitrag ⇒ Abhängigkeit vom Maintainer-Tempo.
- **Bindet an:** limux' Roadmap, oder einen Fork. **Mindestens aber:
  limux ist Pflichtlektüre für B** (`split_tree.rs`, `limux-ghostty-sys`,
  `pane.rs`).

## D — Swift bleibt, Daemon-Umstieg (Frontend über `cmux-tui-core`, ohne Rewrite)

Dieselbe Daemon-Achse wie C, aber im heutigen Swift-Host: der Terminal-
Pane-Typ attached an den Daemon statt selbst zu spawnen. CmuxLiteCore
(4,5 kLOC Swift, plattformfrei) wäre wiederverwendbar (COMPARISON Anh. A).

- **Geerbt/Bleibt/Stirbt:** wie C, minus Sprachwechsel.
- **Aufwand:** ~5–8 kLOC Swift. **Risiko:** wie C (alle Daemon-Blocker
  gelten unverändert) — und zeigt, dass **die v2-Option von Rust
  unabhängig ist**.
- **Bindet an:** Upstream-Roadmap.

## E — Hybrid: eigener Rust-Daemon, Swift-GUI bleibt

Ein Rust-Daemon (`cmux-pty` + `ghostty-vt` aus Upstream oder
`libghostty-vt` von crates.io, SQLite-Journal nach eigener Spezifikation)
besitzt Terminals; die Swift-GUI attached. Forgetty-/SynapsCLI-Architektur.

- **Geerbt:** `ghostty-vt`, `cmux-pty`, Journal-Spezifikation als Lektüre.
- **Bleibt:** GUI, Browser, CLI.
- **Stirbt:** Shim-Rendering (der Daemon parst, die GUI rendert selbst →
  eigener Renderer, Forgetty-Falle) **oder** Doppel-VT (Daemon + Shim).
- **Aufwand:** Daemon 10–20 kLOC + Renderer; **Risiko: Hoch** — baut
  genau das nach, was `cmux-tui-core` in 171 kLOC mit Spec-Disziplin
  schon ist, ohne dessen Remote-Stack. Nur sinnvoll, wenn detach/attach
  *ohne* Upstream-Bindung gewollt ist.
- **Bindet an:** nichts — aber duplizierte Investition.

## F — cmux wird selbst Agent (Harness-Core einbetten)

`forge_api` / `vtcode-core` / `cc-agent` als Crate in einen Rust-Host —
cmux hätte einen eigenen Agent-Loop mit Tools, Permissions, Sessions.

- **Geerbt:** ein kompletter Harness (03 §2).
- **Stirbt:** die Produktidentität: cmux ist ein Cockpit *für* Agents
  (CONCEPTS.md "agent supervision cockpit"), nicht ein Agent. Jeder
  Harness-Wechsel würde zum cmux-Release.
- **Risiko:** Hoch, strategisch. **Nicht empfohlen** — aber als Pane-Typ
  "eingebauter Agent" (Option G + Prozess-Grenze) legitim.

## G — Add-on, sprachunabhängig: ACP-Client-Layer

cmux spricht ACP-Agents als Subprozesse (`agent-client-protocol`-JSON-RPC
über stdio): Permission-Requests, Tool-Calls, Diffs, Session-Fork als
typisierte Events in feed.*/Sidebar/Notifications; cmux stellt dem Agent
`fs/*` und **`terminal/*`** (das hat cmux ohnehin — Marttys `acp_term.rs`-
Muster). Claude Code/Codex via Adapter, ~50 Agents nativ.

- **Geerbt:** ein Kanal für ~50 Agents statt 9 handgeschriebener Feed-
  Bridges (macOS).
- **Bleibt:** alles; PTY-Panes bleiben der Default.
- **Aufwand:** Swift: JSON-RPC-Client ~2–3 kLOC (kein Crate nötig, Schema
  ist JSON); Rust: `agent-client-protocol 3.x` (Major-Bumps alle paar
  Wochen — pinnen).
- **Risiko:** Niedrig–Mittel; ACP v2 Draft, v1 stabil.
- **Bindet an:** nichts. Kombinierbar mit A–E. **Das ist die
  Kombination, die der Paste eigentlich meint** ("spricht euer Protokoll
  ACP"): nicht cc-code *in* cmux, sondern cmux als Client *von* cc-code,
  Claude Code, Gemini CLI, OpenCode …

## H — Add-on, außerhalb von cmux: Memory-Dienst (Tree-Ring-Konzepte)

Hypercore-Log + Verschlüsselung mit Tree-Ring-Vokabular (05 §4). Schnitt-
stelle zu cmux: Hook-/Feed-Events als Checkpoint-Quelle, CLI/MCP für
Agents. **Kein Subsystem von cmux-adw.** Unabhängig von A–G.

---

## Vergleichstabelle

| | A Status quo | B Rust 1:1 | C Rust+Daemon | C′ limux | D Swift+Daemon | E Hybrid-Daemon | G ACP (Add-on) |
|---|---|---|---|---|---|---|---|
| Sprache Host | Swift | Rust | Rust | Rust | Swift | Swift+Rust | — |
| Session-Owner | GUI | GUI | cmux-tui-core | GUI | cmux-tui-core | eigener Daemon | — |
| adwaita-swift-Risiko gelöst | ❌ | ✅ | ✅ | ✅ | ❌ | ❌ | — |
| Browser + WebAuthn erhalten | ✅ | ✅ (Transkription) | ✅ (außerhalb Daemon) | ⚠️ muss hinein | ✅ | ✅ | — |
| macOS-CLI-Grammatik erhalten | ✅ | ✅ | ❌/Adapter | ⚠️ (`limux`-CLI) | ❌/Adapter | ✅ | — |
| Suiten laufen unverändert | ✅ | ✅ (Ziel) | ❌ | ❌ bis Bridge voll | ❌ | ⚠️ | ✅ |
| detach/attach, Remote | ❌ | ❌ | ✅ | ❌ | ✅ | ✅ (selbst) | — |
| Upstream-Bindung | keine | keine | **hoch** (prelaunch, 25 c/d) | limux | **hoch** | keine | ACP-Crate |
| Aufwand | 0 | 3–5 Mon | 4–6 Mon + Jagd | 2–4 Mon + sozial | 2–3 Mon + Jagd | 4–6 Mon | 2–4 Wo |
| Risiko | niedrig (schleichend) | mittel | hoch | mittel | hoch | hoch | niedrig |
| Hält spätere Optionen offen | ja | **ja (alle)** | — | teils | — | nein | ja |

## Was der Vergleich zeigt

1. **Die Rust-Frage und die v2-Frage sind entkoppelt.** B hält C offen;
   D zeigt, dass C auch ohne Rust ginge. Rust kauft *Ökosystem*, nicht
   *Optionen*.
2. **Das einzige technische Argument, das heute für Rust zieht, ist
   adwaita-swift** (01 §2.4). Alles andere (Shim, Browser, Protokoll,
   Tests) ist sprachneutral oder in Rust lediglich gleichwertig.
3. **Die Daemon-Achse (C/D) ist seit August nicht reifer geworden** und
   bleibt der riskanteste Zug. Ihr Wert (detach/attach, Remote) liegt
   außerhalb des heutigen Scopes (CONCEPTS.md: Remote "out of scope").
4. **Die Harnesses aus dem Paste gehören auf Achse 3** (G), und G ist in
   Swift wie in Rust gleich groß.
5. **limux verändert die Kosten von B**, nicht seine Natur: Referenzcode
   für die teuren Stellen, Packaging gelöst, ein möglicher Partner — und
   ein Beleg, dass ~60 kLOC in 7 Monaten mit Agenten machbar sind.
