# crust — Rust-Rewrite des cmux-Linux-Ports: Tiefenvergleich und Kombinationsraum

**Frage (hias, 2026-10-26):** Angenommen, wir bauen cmux-adw in Rust nach.
Dann hätten wir evtl. die Option, auf "cmux v2" (Upstreams Rust-Core
`cmux-tui-core` + `cmux.protocol/2`) umzusteigen — oder Kombinationen aus
bestehenden Rust-Agent-Projekten (cc-code, Martty, SynapsCLI, VT Code,
Forge, orbit-cli, Tree Ring Memory) in Betracht zu ziehen. Dieses
Verzeichnis zieht den Vergleich und spannt den Kombinationsraum auf.

**Was es nicht ist:** keine Entscheidung. Die Doku-Konvention des Ports
(COMPARISON.md: "Strategy instrument, not a tracker") gilt: nichts hier
erzeugt Arbeitspakete; Arbeitspakete entstehen erst in GAPS.md, nachdem
hias entschieden hat.

## Dateien

| Datei | Inhalt |
|---|---|
| [01-ist-zustand-cmux-adw.md](01-ist-zustand-cmux-adw.md) | Inventur des Swift-Ports: LOC, Subsysteme, Erhaltungsliste, die 36-kLOC-CLI-Frage, messbare Invarianten für jeden Rewrite |
| [02-cmux-v2-cmux-tui.md](02-cmux-v2-cmux-tui.md) | "cmux v2" = Upstreams `cmux-tui`: Refresh des COMPARISON-Stamps (2026-08-21 → 2026-10-26), Crate-Layout, was ein Rust-Frontend erben könnte, offene Blocker |
| [03-agent-harnesses-rust.md](03-agent-harnesses-rust.md) | Steckbriefe cc-code, Martty, SynapsCLI, VT Code, Forge, orbit-cli, dirge; ACP-Stand; Feature-Matrix |
| [04-rust-gtk-stack.md](04-rust-gtk-stack.md) | gtk4-rs/libadwaita-rs/relm4, vte4, webkit6, Ghostty-aus-Rust, reine Rust-Terminal-Engines, Flatpak; Abdeckungs-Check gegen die Browser-/WebAuthn-Features des Ports; **limux** (existierender cmux-inspirierter Rust/GTK-Port) vermessen |
| [05-memory-tree-ring.md](05-memory-tree-ring.md) | Tree Ring Memory und der Agent-Memory-Markt; welche Konzepte in eine Hypercore+verschlüsselt-Umsetzung übertragbar sind |
| [06-kombinationen.md](06-kombinationen.md) | Der Kombinationsraum: 6 Architektur-Optionen mit Was-wird-geerbt / Was-bleibt / Was-stirbt, Aufwand, Risiko |
| [07-empfehlung.md](07-empfehlung.md) | Empfehlung, Entscheidungs-Trigger, erster Schritt |
| [08-first-class-harness.md](08-first-class-harness.md) | Nachtrag nach hias' Klärung (Port bleibt Swift): der First-Class-Harness-Vertrag (V1–V9), dirge vs. VT Code vs. Forge dagegen, GPL-Frage, Fork-Plan |

## Methode

- Lokale Fakten (Port, Upstream-Worktree `~/cmux-upstream`, CmuxLite-
  Snapshot) wurden gemessen, nicht erinnert.
- Externe Projekte wurden am 2026-10-26 per Web-Recherche erhoben; jede
  Zahl trägt ihre Quelle. Nicht Ermittelbares steht als solches da.
- "Rot in Tagen": cmux-tui bewegt sich mit ~30 Commits/Tag. Jede Zelle
  über cmux-tui gilt "zum Stamp"; Refresh-Anleitung in 02.
