# 07 — Empfehlung

Stand 2026-10-26. Nach der Konvention dieses Repos: Empfehlung, dann
Entscheidung durch hias. Keine Arbeitspakete entstehen hier.

## Die Antwort auf die gestellte Frage

> „Angenommen wir würden cmux Linux in Rust nachbauen, dann hätten wir
> evtl. die Option auf cmux v2 umzusteigen …"

**Nein — die Option besteht unabhängig von Rust, und sie ist heute nicht
reifer als im August.** Ein Rust-Host hat gegenüber dem Swift-Host keinen
zusätzlichen Zugang zu `cmux-tui-core`: der Daemon wird über ein Socket-
Protokoll angesprochen, und nichts in dessen 17 Crates ist als Library
für fremde Hosts veröffentlicht (`publish = false`, 02 §2). Die fünf
Blocker aus COMPARISON (Render-Mode-Input, Restoration, prelaunch-
Protokoll, privates cmux-lite, Browser-Philosophie) sind nach 1.586
Upstream-Commits alle noch offen. **Wer v2 will, kann es morgen in Swift
versuchen (Option D) — und sollte es aus denselben Gründen nicht.**

> „… oder evtl. auch andere Kombinationen in Betracht ziehen …"

Die Harness-Projekte des Pastes sind **keine Alternativen zu cmux und
keine Bausteine für cmux-adw** — sie sind Agents bzw. Agent-Clients,
also das, was *in* cmux-Panes läuft (03 §5). Die eine tragfähige
Kombination ist **cmux als ACP-Client** (06 G): typisierte Permission-/
Tool-/Diff-Events von ~50 Agents über *einen* Kanal, in Swift so groß
wie in Rust (~2–3 kLOC JSON-RPC). cc-code ist dabei nur einer von vielen
ACP-Agents (6 ★, pinnt eine veraltete ACP-Crate), Martty die Referenz-
Implementierung eines Clients, Tree Ring eine Konzeptquelle für den
Memory-Dienst *neben* cmux (05 §4, 06 H).

## Was ich empfehle

**1. Jetzt: Option A + G.** Swift bleibt; die adwaita-swift-Abhängigkeit
wird gegen den Codeberg-Umzug gepinnt/vendort (GAPS 2026-09-10); ein
ACP-Client-Pane-Typ wird als abgegrenztes Feature mit eigener Suite
gebaut (`feed.*` bekommt typisierte ACP-Events; `terminal/*` für den
Agent kommt aus dem, was cmux ohnehin hat). Das ist das einzige Stück
des Pastes, das heute Produktwert hat.

**2. Rust-Rewrite (B) nur bei einem konkreten Trigger**, nicht als
Sprachpräferenz. Trigger, jeder für sich hinreichend:
- adwaita-swift bricht bei GNOME 50/51 und wird nicht innerhalb eines
  Release-Zyklus nachgezogen (der GNOME-49/50-Doppelbuild ist das
  Frühwarnzeichen).
- Flatpak-Packaging scheitert an der Swift-Toolchain im GNOME-SDK
  (es gibt keine `org.freedesktop.Sdk.Extension.swift`-Pflege auf dem
  Niveau von `rust-stable`).
- limux erreicht Browser-Bridge-Parität und `CMUX_*`-Env-Kompatibilität
  von sich aus — dann wird C′ (Beitrag statt Fork) billiger als B.

Wenn B kommt: **1:1-Transkription, gleiche Protokolle, Swift-CLI bleibt**,
Invarianten aus 01 §6 als Abnahmekriterium, limux als Pflichtlektüre für
GLArea/Reparenting, `webkit6` für die Browser-Transkription (04 §4 zeigt
volle Deckung). Entwicklung im Dev-Slot neben dem Swift-Daily; Promote
erst, wenn alle 36 Suiten gegen den Rust-Binary grün sind.

**3. Daemon-Achse (C/D/E): weiter beobachten, nicht bauen.** Monatlicher
Refresh nach 02 §5. Der Signalwechsel wäre: `send-mouse` landet,
Restoration wird "verified", cmux-lite wird öffentlich, oder Upstream
erklärt `cmux.protocol/2` für stabil. Bis dahin gilt der COMPARISON-
Filter: jede große Port-Investition fragt *„überlebt das einen Umzug auf
den Core?"* — Browser, GNOME-Citizenship, Dogfood-Loop, ACP-Client: ja.

**4. „Alles auf Rust" (die 3-Zeilen-Notiz im Repo-Root) als Ziel
streichen, als Pfad behalten.** Die CLI (36 kLOC Swift, geteilt mit
macOS) ist der Teil, der in Rust nie wirtschaftlich wird, solange die
macOS-Grammatik gelten soll; „alles" ist deshalb entweder „App in Rust +
CLI in Swift" oder ein Grammatikwechsel, den keine Seite will.

## Erster Schritt, falls A + G gewählt wird

1. GAPS-Zeile „ACP-Client-Pane (G)" mit Effort L, Quelle `crust/06`;
   Spezifikation: ein ACP-Agent als Subprozess, `session/new`,
   `prompt`, `request_permission` → feed-Event + Notification,
   `terminal/*` → bestehende Surface-Verben; Suite `acp-smoke.sh` gegen
   einen Fake-Agent (das ACP-Repo liefert Beispiel-Agents).
2. adwaita-swift-Pin: Codeberg-Remote eintragen, Rev vendoren, Build-
   Beweis im Container (GAPS-Zeile existiert, DEFERRED by hias —
   Entscheidung erneut vorlegen).
3. `crust/02 §5` als monatlichen Refresh in CATCHUP verankern.

## Erster Schritt, falls B gewählt wird

1. Worktree `linux-rust/` mit Cargo-Workspace: `cmux-adw-core` (Model,
   Session v3 Reader, Control-Protokoll-Typen), `cmux-adw-host` (GTK),
   `cmux-ghostty-sys` (bindgen über den Shim-Header, limux-Muster).
2. Meilenstein 0 (2 Wochen): leeres Fenster + Shim-Terminal in GLArea +
   `system.ping`/`workspace.list` über denselben Socket-Pfad → die
   bestehende Swift-CLI spricht mit dem Rust-Binary. Ab hier laufen
   die Suiten als Fortschrittsmesser.
3. Reihenfolge danach nach Suite-Abdeckung: Control-Plane → Terminals →
   Session → Browser-Verben → WebAuthn → Sidebar/Groups/Dock → GNOME-
   Delivery. Browser *vor* Sidebar, weil Browser die Suiten mit den
   meisten Assertions hat.
