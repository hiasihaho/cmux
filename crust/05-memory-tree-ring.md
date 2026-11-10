# 05 — Tree Ring Memory und der Agent-Memory-Markt

Recherche 2026-10-26 (Web + Quellcode-Lektüre auf Commit `31d7aaf5`).
Zweck: Welche *Konzepte* sind in eine eigene Umsetzung (Hypercore-Log +
Verschlüsselung, laut Aufgabenstellung) übertragbar — nicht, ob man das
Projekt einbaut.

## 1. Steckbrief

| | |
|---|---|
| Repo | https://github.com/TerminallyLazy/Tree-Ring-Memory (MIT) |
| Autor | GitHub-User „TerminallyLazy" (Einzelautor; 348 öffentliche Repos; Klarname nicht ermittelbar) |
| Alter / Aktivität | erstellt 2026-07-04; letzter Push 2026-09-17; v0.15.8–v0.15.13 alle am 2026-09-15 (6 Patch-Releases an einem Tag); **seit 5 Wochen keine Aktivität** |
| Reichweite | 21 ★, 4 Forks, 3 offene Issues; 73 PRs/Issues, praktisch alle Self-Merges |
| Selbstlabel | „protocol-preview" (README) |
| Crates | `tree-ring-memory-core` (reine Logik, **keine DB-Dependency**), `tree-ring-memory-sqlite` (rusqlite 0.32 bundled, FTS5), `tree-ring-memory-cli` (Binary `tree-ring`, clap 4, ratatui 0.30.2) — **nicht auf crates.io**, Library-API nicht als stabil dokumentiert |
| Embeddings/Vektoren | **nein** — Recall ist rein lexikalisch (FTS5 + Regex-Term-Matching) plus Heuristik-Scoring |
| Schnittstellen | nur CLI (JSON-Ausgabe) und TUI; **kein MCP, kein HTTP** |
| Agent-Anbindung | „instruction-only" Plugins/Skills für Claude Code und Codex: Session-Start-Hook ruft `recall` und injiziert Kontext; Stop-Hook lässt den Agent 0–3 Kandidaten per `tree-ring capture` einreichen. **Explizit kein Transkript-Scraping** |
| Verschlüsselung / Sync | **keine** (at rest, in transit); „sync" meint nur AGENTS.md-Import (`dox sync`) und Experiment-Import (`revolve sync`) |
| Tests/CI | `cargo test --locked`, Acceptance-Tests (8-Worker-Multi-Agent, Harness-Activation), Perf-Smoke (~2.500 Imports/s, 10k-Memory-Recall ~3,5 ms laut README), CI + Release-Workflow |
| Risiken | Einzelautor, Stillstand, drei Schema-Brüche (v1→v2→v3) in zwei Monaten, Doku stark plan-/marketinglastig (`docs/launch`, `docs/press-kit.md`) |

## 2. Das Modell im Detail

**Rings sind Bedeutungs-/Verdichtungsschichten, keine Zeitschichten:**
`cambium` (frisch, Default) · `outer` (jüngere Zusammenfassung) · `inner`
(ältere, stärker komprimiert) · `heartwood` (dauerhafte Wahrheiten:
Regeln, Präferenzen, Entscheidungen) · `scar` (wichtige negative Lektion,
bleibt sichtbar) · `seed` (unerledigte Hypothese). **Es gibt keinen
automatischen Ring-Übergang nach Alter** — der Ring wird beim Schreiben
gesetzt, bei Consolidation für die Summary gewählt, beim Import gemappt.
Druck-/altersgetriebene Policies sind offenes Design (Issue #55).

**Schema (v3, WAL):** `memories` (id, Zeitstempel, project, agent_profile,
workflow_id, session_id, operation_id, scope, ring, event_type, summary,
details, source_json, tags_json, salience, confidence, sensitivity,
retention, expires_at, supersedes_json, superseded_by, links_json,
review_json, raw_json), `memory_fts` (FTS5), `consolidations`,
`operation_claims` (SHA-256-Namespace-Hash → Idempotenz),
`redaction_tombstones`, `store_policy`, `authorization_audit`. Trigger
erzwingen eine registrierte SQLite-Scalar-Funktion
`tree_ring_writer_protocol()` — fremde Clients können nicht schreiben
(ein Hack, nicht übernehmen).

**Consolidation** ist deterministisch, **ohne LLM**: Perioden
daily/weekly/monthly/yearly/manual, Gruppierung nach (project, scope,
Partition, ring, event_type, sensitivity_bucket), pro Gruppe eine Summary-
Memory mit `source`-Links auf die Quell-IDs; Ziel-Ring daily→`outer`,
weekly+→`inner`; idempotent über (period_key, Quell-Set); `--dry-run`.

**Recall-Scoring**, explizit und erklärbar (`explain_ranking`):

```
score = 0.25·textual + 0.25·salience + 0.25·confidence
      + 0.20·recency + 0.05·source_authority + ring_boost
recency = exp(-age_days / 30)
source_authority: user 1.0 · contract 0.9 · eval 0.8 · file 0.7 · tool 0.6 · summary 0.5 · manual 0.4
ring_boost: scar +0.2 (Failure-Begriffe in der Query) · heartwood +0.15 · seed +0.12
```

**Forgetting** ist kein statistischer Decay-Löscher: `expires_at`+
`retention` → `maintain --apply-expired` (Plan, dann explizites Apply);
`forget --mode delete` mit Grund; Redaction mit Tombstone; Supersession
als Soft-Verdrängung (superseded standardmäßig aus Recall ausgeschlossen).

**Audit** (nicht-mutierend): stale / sensitive / low_confidence /
supersession / contradictions (konservative Gegensatzpaare wie
use/avoid), Severity-Stufen. `authorization_audit` loggt erlaubte und
verweigerte geschützte Writes. **Es gibt keinen Append-only-Log aller
Mutationen** — Provenance läuft über `source{type,ref,quote}`, `links`,
`supersedes` und die `consolidations`-Tabelle (Issue #56 will Lifecycle-
Receipts nachreichen).

**Multi-Agent:** Scopes `agent|workflow|session|project|global` sind
Routing-/Consolidation-Partitionen, **keine Lese-ACL** (Doku wörtlich).
„Coordinated mode": Worker schreiben nur nicht-heartwood `agent`-Scope
ihres Profils; heartwood, shared writes, Imports, Consolidation-Persist,
Ring-Änderungen und Maintenance-Apply brauchen einen Coordinator-Token
(nur Hash gespeichert). Ein Host, lokales FS; Cross-Host explizit nicht
beansprucht.

## 3. Markt-Kurzvergleich

| Projekt | Ansatz | Sprache | Schnittstelle | Was Tree Ring anders macht |
|---|---|---|---|---|
| mem0 (67,8k★, Apache-2.0) | LLM-extrahierte Fakten in Vektor-DB (+Graph), Cloud/self-hosted, OpenMemory-MCP | Python | SDK, REST, MCP | keine LLM-Extraktion, kein Vektorstore; Rings/Scars statt flacher Faktenliste |
| Letta/MemGPT (25,3k★, Apache-2.0) | Agent-Runtime; Agent editiert eigene Memory-Blocks, Postgres/SQLite | Python | REST, SDK, UI | TR ist framework-agnostische Datei, kein Runtime |
| Basic Memory (4,4k★, AGPL-3.0) | Markdown-Dateien als Wissensgraph, SQLite-Index, ab v0.19 Hybrid-Suche (FastEmbed), optionaler Cloud-Sync | Python | MCP, CLI | DB statt Dateien, kein MCP, kein Graph; dafür Lifecycle + Write-Policy |
| claude-mem (103k★, Apache-2.0) | Claude-Code-Plugin, erfasst Tool-Use via Hooks, KI-komprimiert, SQLite FTS5 + Chroma | TypeScript/Bun | Hooks + MCP | TR schneidet nichts automatisch mit; Multi-Harness (Codex, Agent Zero) |
| erinra-mcp (crates.io 0.3.0, MIT, 1★) | Rust-Single-Binary, SQLite FTS5 + sqlite-vec + fastembed, RRF-Fusion, Supersedes-Links, kein Decay | Rust | MCP stdio (11 Tools) | **nächster Rust-Verwandter**: erinra hat MCP + Embeddings, TR hat Rings/Consolidation/Audit/Policy/TUI |
| rustmem (crates.io 0.3.0) | „leichtes Rust-mem0", SQLite, „MCP ready" | Rust | Library/MCP (nicht verifiziert) | nicht tiefer geprüft |

## 4. Übertragbar in eine Hypercore + Verschlüsselung-Umsetzung

Die Aufgabenstellung sagt: eigene Umsetzung bleibt Hypercore+verschlüsselt,
nur Konzepte übernehmen. Was sich **gut auf einen Append-only-Log abbildet**:

1. **`memory_event`-Envelope** (JSONL-Export-Format existiert bereits):
   `source{type,ref,quote}`, `salience`, `confidence`,
   `supersedes/superseded_by`, `expires_at/retention`,
   `review{needs_review,…}`. Ein Hypercore-Block pro Event ist genau das.
2. **Rings als semantische Schichten + deterministische Perioden-
   Consolidation**: eine Summary ist ein *neues* Event mit Links auf die
   Quellen — append-tauglich, keine In-Place-Mutation nötig.
3. **`operation_id`-Idempotenz** im Namespace `(project, workflow, agent)`
   — bei Replikation über mehrere Writer der wichtigste Baustein.
4. **Tombstones statt Delete** (Redaction, Forget) — auf einem Log ohnehin
   die einzige Option; Tree Ring liefert das Vokabular.
5. **Explizites, erklärbares Scoring** (feste Gewichte, 30-Tage-
   Exponential-Recency, Source-Authority-Tabelle) statt Black-Box-
   Embeddings — passt zu lokal-first ohne Embedding-Modell; Embeddings
   lassen sich später als zusätzlicher Term addieren (erinra zeigt RRF).

**Nicht übernehmen:** den FTS5-Trigger-Writer-Hack, die fehlende Lese-ACL
(auf einem verschlüsselten Log ist die ACL der Schlüssel — das muss von
Anfang an entworfen sein), den fehlenden Mutations-Log (ein Hypercore
*ist* der Mutations-Log, also ist das dort gelöst).

**Was Tree Ring nicht liefert und die eigene Umsetzung braucht:** Multi-
Writer-Merge (Hypercore ist single-writer pro Feed; Multi-Agent heißt
Feed pro Agent + Materialisierung — Autobase-artig), Konflikt-Semantik
für `supersedes` über Feeds hinweg, Schlüsselverteilung.

## 5. Bezug zu cmux

Ein Agent-Memory ist **kein** Subsystem von cmux-adw und sollte es nicht
werden — es ist ein Dienst neben dem Cockpit, den Agents per CLI/MCP
benutzen. Die Schnittstelle zu cmux ist dünn und existiert schon: die
Hook-/Feed-Pipeline (`feed.push`, Stop/Notification-Hooks) liefert
genau die Ereignisse, die Tree Rings „Checkpoint bei Stop" einsammelt.
Der Rewrite-Pfad von cmux (06) ist davon unabhängig; roadmap/01–03
(Towel) beschreibt dieselbe Trennung für Command-History.

## Quellen

Repo/README https://github.com/TerminallyLazy/Tree-Ring-Memory ·
Protokoll `docs/protocol/memory-event.md`, `docs/protocol/harness-activation.md`,
`docs/architecture/rust-core-status.md` · Code
`crates/tree-ring-memory-core/src/{models,recall,consolidation,maintenance,audit}.rs`,
`crates/tree-ring-memory-sqlite/src/{lib,schema,policy}.rs` · GitHub-API
(Stars/Daten) · https://github.com/alphaleonis/erinra-mcp ·
https://crates.io/crates/rustmem · https://docs.basicmemory.com/technical/technical-information
