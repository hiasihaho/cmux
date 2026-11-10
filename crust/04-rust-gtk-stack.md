# 04 — Der Rust/GTK-Stack: Trägt er den Port? (und: limux existiert schon)

Recherche 2026-10-26 (crates.io, docs.rs, GitHub, Shallow-Clones mit
LOC-Zählung in `scratchpad/loc/`). Versionen sind Stichtag.

**Kurzfazit:** Jeder Baustein des Swift-Ports hat ein gepflegtes Rust-
Gegenstück, und zwar überwiegend von denselben GNOME-World-Maintainern
(gtk4, libadwaita, vte4, webkit6). Die harten Punkte sind **nicht die
Bindings**, sondern (a) das Ghostty-Embedding (Upstream bleibt macOS/iOS;
Linux lebt in Forks — unabhängig von der Sprache), (b) WebAuthn (fehlt in
WebKitGTK selbst; der Polyfill zieht mit) und (c) der Umfang. Und: **es
gibt bereits einen cmux-inspirierten Rust-Port auf genau diesem Stack —
limux** (§7), 58 kLOC, 559 ★, der das cmux-v2-Socket-Vokabular teilweise
spricht.

## 1. Basis: gtk4-rs / libadwaita-rs

| Crate | Version | Abdeckung | Quelle |
|---|---|---|---|
| `gtk4` | **0.11.5** (2026-09-20) | Features bis `v4_24` (GTK 4.24, 2026-09-11); `gnome_42…gnome_50` | crates.io, docs.rs |
| `libadwaita` | **0.9.2** (2026-07-07) | `v1_7`, `v1_8` (GNOME 49), **`v1_9`** (GNOME 50) | crates.io |
| gtk-rs-core | 0.22 | Unix-APIs nach `glib-unix`/`gio-unix` verschoben (Migrationsstolperstein) | gtk-rs |

- GNOME listet Rust offiziell als App-Sprache; Fractal, Loupe (Default-
  Bildbetrachter seit GNOME 45), Shortwave sind Produktionsapps.
- **Das löst das adwaita-swift-Problem** (01 §2.4): ein Crate, GNOME 49
  *und* 50 über Feature-Flags, kein Container-Doppelbuild, kein Hosting-
  Umzug.
- Subclassing: `glib::wrapper!` + `#[glib::object_subclass]`,
  `#[derive(Properties)]`, Composite Templates/Blueprint. Schmerzpunkte
  (belegt): zwei Structs pro Subclass, `Rc<RefCell>`-State, alles
  `!Send`, Main-Loop-Disziplin via `MainContext::spawn_local`, längere
  Compile-Zeiten. **Die GTK-Reparenting-Fallen aus PROGRESS.md bleiben
  sprachunabhängig.**

## 2. relm4 — die Notiz "relm4 statt swift" geprüft

relm4 **0.11.0** (2026-04-08), MSRV 1.93, `gtk4 ^0.11.2`, `libadwaita
^0.9.1`; docs.rs-Build von 0.11.0 fehlgeschlagen (kleines Reifezeichen).
Elm-Modell: `Component`/`AsyncComponent`, `FactoryVecDeque` für
Collections, `view!`-Makro mit `#[watch]`.

**Eignung für unseren Pane-Tree (Einschätzung):** Factories modellieren
*flache, geordnete* Listen — Sidebar-Zeilen und AdwTabView-Tabs passen.
Rekursive `GtkPaned`-Bäume mit Reparenting bei Split/Close sind in relm4
unnatürlich; man landet bei dynamisch erzeugten `Controller<T>` mit
manuellem `set_start_child`, also beim imperativen gtk4-rs-Code mit
Nachrichtenkanälen drumherum. **Weder limux noch Forgetty nutzen relm4**
(Cargo.toml geprüft). Version-Lag hinter gtk4-rs (2 Monate).
**Empfehlung:** plain gtk4-rs + eigenes kleines Modell/Command-Bus — das
ist die Architektur, die der Port heute in Swift hat (`Model.swift`,
`UICommands.swift`).

## 3. VTE: `vte4`

`vte4` **0.10.0** (2026-03-08), GNOME-World, Features `v0_66…v0_84`,
`gtk4 ^0.11`. Abgedeckt: `set_scrollback_lines`, `search_set_regex`/
`find_next/previous`, `feed`/`feed_child`, `set_pty`/`pty_new_sync`,
`write_contents_sync`, `text_selected`/`text_range_format`, **Termprops**
(`termprop_*`, `connect_termprop_changed`, v0_78+ — ersetzen die
deprecated `window_title_changed`/`current_directory_uri_changed`),
`connect_child_exited`, `connect_bell`, `connect_contents_changed`.
`spawn_async` in der Trait-Übersicht nicht sichtbar — **verifizieren**,
sonst `Pty::spawn_async` + `set_pty` (ivyterm macht es so, 6,7 kLOC
Referenz). Alles, was `TerminalSurfaces.swift` an VTE nutzt, ist da.

## 4. WebKitGTK 6.0: `webkit6` — Abdeckungs-Check gegen unsere Browser-Features

`webkit6` **0.6.1** (2026-03-11), gir-generiert (Abdeckung ≈ C-API),
`gtk4 ^0.11`, GNOME-World. Releases ~2×/Jahr.

| Port-Feature (Swift-Datei) | Benötigte API | in `webkit6` |
|---|---|---|
| Konsolen-Capture v2, WebAuthn-Polyfill (`BrowserAutomation`, `BrowserWebAuthn`) | `UserScript::new` / **`UserScript::for_world`** (Document-Start, isolierte Welt) | ✅ |
| Script-Message-Handler mit Reply (WebAuthn-Bridge) | `register_script_message_handler(name, world)`, `…_with_reply`, `ScriptMessageReply` | ✅ |
| `browser.eval` main-world → isolated retry (CSP) | `evaluate_javascript(script, world_name, …)`, `call_async_javascript_function(…, world_name, …)` + `_future` | ✅ (Welten sind in 6.0 namensbasiert, kein `ScriptWorld`-Typ nötig) |
| Inspector als Pane (`InspectorSurfaces`) | `WebInspector` via `inspector()` | ✅ |
| Profile, ephemer, Session-State (`BrowserProfiles`, `BrowserSessionState`) | `WebsiteDataManager`, `NetworkSession`, `session_state` | ✅ |
| WebDriver-Opt-in (`BrowserWebDriver`) | `AutomationSession`, `AutomationBrowsingContextPresentation` | ✅ |
| Find-in-page (`BrowserFind`) | `FindController` | ✅ (limux nutzt es) |
| Content-Filter, Favicons | `UserContentFilter(Store)`, FaviconDatabase | ✅ |
| **WebAuthn nativ** | — | **❌, weil WebKitGTK es nicht hat**: Bug 205350 seit 2019 NEW; Catanzaro 12/2025: niemand arbeitet daran. Unser Polyfill-Weg bleibt auch in Rust der Weg (1:1 übertragbar) |

Praxisbeleg: limux (`rust/limux-host-linux/src/pane.rs`) nutzt
`webkit6 0.6` inkl. FindController und Inspector. wry/Tauri sind noch auf
GTK3/webkit2gtk-4.1 (GTK4-PR #1767 offen seit 2026-07) — wir wären mit
`webkit6` *vor* dem Tauri-Ökosystem.

**Fazit Browser:** Das stärkste Subsystem des Ports (01 §2.2) ist in Rust
**vollständig abbildbar**; der Aufwand ist Transkription von ~7 kLOC
Swift (BrowserAutomation + WebAuthn + Profiles + Find + URLBar +
NavigationPolicy + CXF), keine Neuerfindung.

## 5. Ghostty aus Rust

- **Upstream:** v1.3.1 (Tags-API 2026-10-26); 1.4.0-Milestone 98 %,
  fällig 2026-10-31, darunter libghostty-Bug #14245 (`ghostty_surface_free`-
  Deadlock). libghostty seit 1.3.0 eigenständiges Zig-Modul mit WIP-C-API.
- **GTK-Embedding upstream: abgelehnt.** Discussion #11722 (2026-03-21):
  Maintainer pluiedev — embedded-apprt für Linux "not what we'll go for",
  "libghostty-gtk4 … within our consideration" aber nicht jetzt; Linux-
  Shim bitte im Fork pflegen. **Unser Shim bleibt Fork-Arbeit, in jeder
  Sprache.**
- **Rust-Bindings:**
  - `libghostty-vt` **0.2.2** (2026-09-28, ~146k Downloads/90 Tage),
    safe Wrapper über `libghostty-vt-sys` (bindgen aus `vt.h`), baut
    Ghostty am gepinnten Commit mit **Zig 0.17.x** statisch; `!Send`;
    API instabil. Von Mitchell Hashimoto öffentlich gelobt.
  - `ghostty-vt-rs-sys` 0.1.1 (2026-10-19) mit **prebuilt static libs**
    (kein Zig nötig).
  - Upstream cmux-tui hat seine *eigenen* `ghostty-vt-sys`/`ghostty-vt`
    (02 §2) — drei Bindings für dieselbe Lib: Ökosystem-Fragmentierung.
  - **libghostty-vt = nur Parser/State/Input-Encoding/RenderState — kein
    Renderer, kein PTY, kein Widget.** Wer darauf baut, schreibt den
    Renderer selbst (Forgetty: Pango/FreeType, nachdem wgpu-Text "native
    Qualität" verfehlte; 35,8 kLOC, ~7 Monate Solo, v0.1.0-beta).
- **Unseren `libghostty-gtk.so` aus Rust anbinden** = das limux-Muster:
  `limux-ghostty-sys` (727 LOC) mit `build.rs`
  (`rustc-link-search=…/zig-out/lib`, `rustc-link-lib=dylib=ghostty-internal`,
  `dylib=epoxy`), Rendering in `gtk::GLArea`, bindgen einmalig über den
  Shim-Header und einchecken. limux baut Ghostty aus `bvolpato/ghostty`,
  einem Fork von **manaflow-ai/ghostty** — unserem Upstream-Fork — mit
  Zig 0.16. **Swift→Rust ändert am Shim nichts**; der Zig-0.15/0.16/0.17-
  Drift der Forks ist das reale Risiko.

## 6. Reine Rust-Terminal-Engines (Alternative zum Shim)

| Engine | Version | Nutzer | GTK-Eignung |
|---|---|---|---|
| `alacritty_terminal` | 0.26.0 (2026-04), 1,33 M DL/90 T | Zed (Fork, Git-Rev-Pin), cosmic-term (iced/wgpu), gpui-terminal | **kein belegtes GTK-Projekt**; galacritty archiviert ("USE WEZTERM") |
| `termwiz` / `wezterm-term` | 0.23.3 (2025-03, 11+ Monate Stillstand) / nicht auf crates.io | wezterm | — |
| Rio `sugarloaf` 0.5.28 / `teletypewriter` 2.0.1 | 2026-09 | Rio (winit/wgpu) | eigener Renderer, nicht GTK-integrierbar ohne Eigenarbeit |
| `libghostty-vt` | 0.2.2 | Forgetty (GTK, Pango) | ja, mit eigenem Renderer (Monate) |

GTK-Rust-Terminals, die existieren: **limux** (libghostty-Fork, GLArea),
**Forgetty** (libghostty-vt + Pango/FreeType, Daemon-Architektur),
ivyterm und Lios (vte4). **Fazit:** Für Ghostty-Fidelität bleibt nur
GLArea + Ghostty-Renderer (unser Shim) oder libghostty-vt + eigener
Renderer. alacritty_terminal + Cairo/Snapshot wäre der schnellste Eigenweg,
verliert aber Kitty-Graphics/Shell-Integration/Ghostty-Theming.

## 7. limux — der Beweis, dass es geht (und was er nicht beweist)

| | |
|---|---|
| Repo | https://github.com/am-will/limux · MIT · erstellt 2026-03-17 · letzter Push 2026-10-25 |
| Reichweite | **559 ★**, 82 Forks, **25 Contributors**, 6 offene Issues; Releases als .deb, AppImage, Tarball, AUR (`limux`, `limux-bin`) |
| Selbstbeschreibung | "GPU-accelerated terminal workspace manager for Linux, powered by Ghostty's rendering engine. A special thanks to the cmux contributors who inspired this build." |
| Stack | gtk4-rs + libadwaita + **webkit6 0.6** + eigener Ghostty-Fork (`bvolpato/ghostty` ← manaflow-ai/ghostty), Zig 0.16, GLArea; **kein relm4** |
| Crates (LOC) | `limux-host-linux` 46.290 · `limux-core` 7.113 · `limux-cli` 6.867 · `limux-control` 1.436 · `limux-ghostty-sys` 727 · `limux-protocol` 206 — **~62 kLOC** |
| Features (README) | GPU-Terminals, Workspaces mit Ordner-Naming/Persistenz/Autostart, Splits, Tabs pro Pane, eingebetteter Browser, Kontextmenü, DnD-Sidebar mit Favoriten, animierte Sidebar; `docs/ssh.md`, Hooks für Claude/Codex/Gemini (`hooks/`), Skill `limux-a2a` |
| **Control-Protokoll** | spricht **cmux-v2-Methodennamen**: `system.ping/identify/capabilities`, `workspace.{current,list,create,select,rename,set_color,set_group,group_*,close}`, `pane.{list,surfaces,create,focus}`, `surface.{list,health,read_text,send_text,send_key,create,close,focus}`, `tab.action`, `notification.create`, `gui_hook.*` — **35 Methoden im Live-Bridge** (unser Port: 73 ✅-Zeilen + 92 Browser-Methoden) |
| Zwei Control-Server | Standalone `limux-control-server` (voller Dispatcher, für Tests/ohne GUI) und **Embedded Bridge** mit Teilmenge; `docs/cmux-parity-plan.md`: "still does NOT support browser commands" — Browser-Bridge-Parität ist dort offen |
| Env-Namespace | **`LIMUX_WORKSPACE_ID` / `LIMUX_SURFACE_ID` / `LIMUX_SOCKET`** — nicht `CMUX_*` (ein Treffer `CMUX_SOCKET_MODE` als Fallback) |
| Browser-Automation | 3 `browser.*`-Treffer im Bridge; kein eval/snapshot/find-Grammatik, **kein WebAuthn** (0 Treffer) |
| Was limux *nicht* hat (gegen 01) | unsere 92 Browser-Verben, Passkeys/CXF, WebDriver-Opt-in, Konsolen-Capture, Session-v3-Format, feed.*, Agent-Auto-Resume-Tabelle, Dogfood-Harness, Test-Suiten gegen den Socket, die macOS-CLI-Grammatik (eigene `limux`-CLI) |

**Was limux beweist:** Ein Einzelner mit Agenten hat in ~7 Monaten einen
funktionierenden cmux-artigen Rust/GTK4/WebKitGTK/Ghostty-Multiplexer
gebaut — die Bindings tragen, der GLArea/Reparenting-Lebenszyklus ist
lösbar (`split_tree.rs` dokumentiert exakt unsere Fallen), Flatpak/
AppImage/AUR-Packaging ist gelöst. **Was er nicht beweist:** dass das
*unser* Port ist. Protokoll-Teilmenge, eigener Env-Namespace, kein
Browser-Automation-Grammar, kein WebAuthn. limux ist ein **Startpunkt
oder ein Partner**, kein Drop-in (06, Option C′).

## 8. Flatpak für Rust/GTK

Standard-Tooling: `org.gnome.Platform`/`Sdk` +
`org.freedesktop.Sdk.Extension.rust-stable`, `flatpak-cargo-generator.py
Cargo.lock -o cargo-sources.json`, `cargo build --offline`. Stolperfallen:
`CARGO_HOME` muss `/run/build/<module>/cargo` sein (sonst Git-Deps
offline-Fehler); Sources-JSON pro Release neu generieren. **Für uns
unverändert:** die Zig-gebaute libghostty bleibt ein eigenes Flatpak-Modul
(Zig-SDK oder prebuilt `.so`), Socket-/Hook-Rechte bleiben gleich, der
GAPS-Eintrag "Flatpak reads a config file nobody edits" (XDG_CONFIG_HOME)
bleibt ein Rust-Problem genauso wie ein Swift-Problem.

## 9. Alternativ-GUI-Stacks (kurz, alle verworfen)

| Stack | Version | Adwaita/GNOME | Terminal | WebView |
|---|---|---|---|---|
| iced | 0.14 | nein (wgpu/winit); Portale nur via ashpd | cosmic-term beweist alacritty_terminal | nein |
| egui | 0.37 | nein | eigene Widgets | nein |
| Slint | 1.18 (GPLv3/kommerziell) | nein | nein | nein |
| gpui (Zed) | 0.2.2 | nein; Wayland-only-Build bricht (#65783) | ja | nein |
| Tauri/wry | 0.57.1 | **GTK3**; GTK4/webkit6-PR offen | nein | ja (dieselbe WebKitGTK) |

Keiner liefert Adwaita-Look, GNotification, Portale, Flatpak-Citizenship.
Nur gtk4-rs hält den heutigen Status.

## 10. Aufwand — Referenz-LOC (selbst gezählt, nicht-leere `.rs`-Zeilen)

| Projekt | Rust-LOC | Kontext |
|---|---:|---|
| **limux** | 58.132 | 508 Commits, 7 Monate, inkl. CLI/Socket/Parity-Plan |
| Forgetty | 35.796 | libghostty-vt + eigener Renderer + Daemon, Solo, ~7 Monate, beta |
| Fractal | 77.358 | Rewrite GTK3→GTK4/adw: **2,5 Jahre** |
| Loupe | 12.468 | GNOME-Bildbetrachter |
| ivyterm | 6.742 | vte4-Hobby |
| **cmux-adw heute (Swift)** | **20.539** (nicht-leer) / 21.963 (brutto) | `linux/Sources` |

Swift→Rust-GTK-Rewrites mit Zahlen: **keine gefunden**. GNOME Commander
2.0 (C++→Rust+GTK4, 05/2026) ist der nächste Beleg.

**Einschätzung (nicht belegt):** Rust-GTK ist etwa 1,0–1,3× so lang wie
Swift-GTK (Subclass-Boilerplate, `Rc<RefCell>`): Zielgröße **~22–28 kLOC
Rust für Funktionsparität**, plus die CLI-Frage (01 §5). Mit bestehendem
Shim (kein Renderer nötig), toolkit-agnostischer Test-Harness und dem
geklärten Verhalten als Spezifikation: **3–5 Monate für Parität**, mit den
Risiken (1) GLArea/Reparenting-Lebenszyklus neu durchleiden, (2) Browser-
Automation + WebAuthn 1:1 portieren (API-Deckung ist da), (3) Zig-Drift
der Ghostty-Forks. **Keine Komponente ist in Swift blockiert, die in Rust
frei wäre.** Der Gewinn liegt im Ökosystem (gtk4-rs statt adwaita-swift,
Crates für PTY/serde/Flatpak, Referenzcode wie limux) — der Preis ist ein
vollständiger Neustart des Dogfood-Zyklus.

## Quellen

crates.io/docs.rs: gtk4, libadwaita, relm4, vte4, webkit6, libghostty-vt,
ghostty-vt-rs-sys, alacritty_terminal, termwiz, sugarloaf, teletypewriter,
iced, egui, slint, gpui, wry · https://gtk-rs.org · https://github.com/Relm4/Relm4
(CHANGES.md) · https://bugs.webkit.org/show_bug.cgi?id=205350 ·
https://github.com/ghostty-org/ghostty/discussions/11722 ·
https://github.com/ghostty-org/ghostty/milestone/12 · https://github.com/Uzaaft/libghostty-rs ·
https://github.com/nklmilojevic/ghostty-vt-rs · https://github.com/am-will/limux
(README, docs/cmux-parity-plan.md, rust/*/Cargo.toml, control_bridge.rs) ·
https://github.com/vikgmdev/forgetty · https://github.com/Tomiyou/ivyterm ·
https://github.com/pop-os/cosmic-term · https://github.com/myfreeweb/galacritty ·
https://github.com/tauri-apps/wry/pull/1767 ·
https://github.com/flatpak/flatpak-builder-tools/tree/master/cargo ·
https://discourse.gnome.org/t/fractal-5-released/18188 ·
https://www.phoronix.com/news/GNOME-Commander-2.0 · LOC-Rohdaten:
`scratchpad/loc/` dieser Session (limux, forgetty, ivyterm, fractal, loupe)
