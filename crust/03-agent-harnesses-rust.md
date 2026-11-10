# 03 — Rust-Agent-Harnesses: cc-code, Martty, SynapsCLI, VT Code, Forge, orbit-cli, dirge — und ACP

Recherche 2026-10-26 (GitHub-API, Shallow-Clones, Cargo.toml- und
Quellcode-Lektüre). Alle Zahlen Stichtag 2026-10-26; Binary-Größen und
Startzeiten sind Eigenangaben der Projekte, nicht nachgemessen.

**Vorab die Einordnung, die der Pasted-Text nicht macht:** Keines dieser
Projekte ist ein Terminal-Multiplexer oder ein Agent-*Cockpit*. Es sind
Agent-*Harnesses* (der Agent-Loop selbst) oder Agent-*Clients* (die
Oberfläche davor). cmux ist die dritte Kategorie — der Host, in dem solche
Harnesses *laufen*. Die Frage ist deshalb nie "cmux durch X ersetzen",
sondern "welches X könnte cmux als Baustein *eingebettet* oder als
*Prozess* sprechen" — und ob cmux dafür Rust sein muss (Antwort: nein,
siehe 06).

## 1. Namensauflösung

| Name im Paste | Aufgelöst zu | Abgrenzung |
|---|---|---|
| cc-code | https://github.com/cc-claws/cc-code (npm `@cc-claw/code`) | nicht `claude-code-rust` (Ratatui-Frontend für das echte Claude Code), nicht `claude-code-acp-rs` (ACP-Adapter), nicht `claurst`. Fork von **Peri** (KonghaYao); ACP-Doku nennt den Vorgängernamen "perihelion" |
| Martty | https://github.com/openma-ai/Martty (Crate `deepseek-harness-tui`, npm `martty`) | `odellus/Martty`, `zcode-acp-martty` sind Forks |
| SynapsCLI | https://github.com/HaseebKhalid1507/SynapsCLI | `telysia-com/SynapsCLI` ist ein Fork (2026-10-14) |
| VT Code | https://github.com/vinhnx/vtcode | `oiwn/vtcode` ist ein Fork |
| Forge | https://github.com/tailcallhq/forgecode (Redirect von antinomyhq) | — |
| orbit-cli | https://github.com/dwaddle/orbit-cli (einziger exakter Namenstreffer) | `linyisu/orbit` (chin. Agent mit GPUI-Desktop, unlizenziert, 1★) wäre inhaltlich interessanter; `charlzyx/orbit` = GPUI-GUI für den pi-Agent; `Recusive/Orbit-Code` = Codex-Fork |

## 2. Steckbriefe

### cc-code — "Claude-Code-Alternative mit ACP"
| | |
|---|---|
| Lizenz / Alter / Aktivität | Apache-2.0 · erstellt 2026-06-25 · letzter Push 2026-10-26 · 1.114 Commits, **786 in 30 Tagen**, bis zu 5 npm-Releases pro Tag |
| Reichweite | **6 ★**, 2 Forks, 2 Contributors, 43 offene Issues |
| Selbstbeschreibung | "Nobody Coding" — Code von DeepSeek-V4-Pro, Mimo-2.5Pro, GLM-5.1 geschrieben, Menschen geben Richtung (Eigenangabe) |
| Stack | edition 2021, ratatui ≥0.30, tokio, `rmcp 3.5` (MCP), **`agent-client-protocol 0.11`** (veraltet; aktuell 3.5.0), sqlx/SQLite, reqwest, lsp-types, fluent, langfuse (Telemetrie) |
| Crates | `cc-agent` (ReAct-Loop, Tool-Trait, ThreadStore, LLM-Adapter — **ohne TUI**), `cc-middlewares` (FS/Terminal/MCP/Hooks/Memory/Plugin/Subagent/Skills/Cron/HITL/Compact), `cc-acp` (Sessions, Event→ACP-Mapping, Transports MPSC in-process + stdio), `cc-tui` (Binary), `cc-widgets`, `cc-lsp` |
| Edit-Strategie | **str_replace** mit Whitespace/CRLF-Diagnose; Write = ganze Datei. Kein Diff/Patch |
| Permission | "Auto" fail-closed: deterministische Regeln + Hard-Deny + **LLM-Judge "JEV Semantic Gate"** (`openrouter/typesafe/jev-1.13`); Shift+Tab = Bypass; HITL-Middleware |
| Sandbox | **keine** |
| ACP | **als Agent/Server** (stdio, für Zed/IDEs) und intern als Transport TUI↔cc-acp. Implementiert session/new·load·resume·close·list·fork·prompt·cancel·set_mode·set_model, request_permission, Elicitation. **Nicht** fs/*, terminal/*. ACP-*Client* für externe Agents nicht belegt |
| MCP | Client (rmcp), `.mcp.json`, OAuth-Flow, Reconnect |
| Modelle | Anthropic (Prompt-Cache), OpenAI-kompatibel (DeepSeek, GLM, MiMo, Kimi). Ollama: 0 Treffer |
| Features | Subagents (`.claude/agents/*.md`, fork/background, 4 Built-ins), Plugins/Marketplace, Hooks (14 Events, Exit 0/1/2, Circuit-Breaker), Sessions SQLite + FS (rewind/resume/fork), Memory (MEMORY.md-Index), Slash-Commands, Skills, Compact 70 %/85 %. **`.claude/`-Kompatibilität ist das Kernversprechen** |
| Einbettbar | **sauber**: `cc-agent`/`cc-acp` sind Lib-Crates; eigener Transport an cc-acp hängbar, oder als ACP-stdio-Agent spawnen. Nicht auf crates.io; API in sehr schnellem Fluss |
| Reife | CI (clippy -D warnings, OS-Matrix inkl. Windows), ~360 Testdateien, viel interne Doku. Release ~10 MB tar.gz |

### Martty — der ACP-Client-Layer
| | |
|---|---|
| Lizenz / Alter / Aktivität | MIT · erstellt 2026-08-13 · letzter Push 2026-10-17 (v0.3.3) · 498 Commits · **80 ★**, 7 Contributors (viele Devin-Bot-Commits) |
| Stack | **ein Binary-Crate, kein Workspace, keine lib**; ratatui 0.30.2, crossterm 0.29, tokio; **`agent-client-protocol 2.0.0`** (unstable_auth_methods, elicitation, end_turn_token_usage, session_fork); musl-statisch, ~3,5 MB |
| Architektur | **Zwei Prozesse**: DSH-Host (Node/Cordis-Plugin-Tree = ACP-Agent) und Martty-Client (Node/Cordis-Client-Tree). Der **Rust-Teil ist ein "Painter"** (TTY, Input, Keymap, Clipboard, Rendering), vom Node-Client über fd 3/4 mit Snapshots gefüttert. **Die Agent-Logik ist nicht in Rust** |
| Agent-Loop / Tools / Edit / Permission | **keine eigenen** — alles vom angebundenen ACP-Agent; Martty zeigt `/permission`-Modi an, die der Agent advertised |
| ACP | **reiner Client** (stdio): session/new·load·**resume·fork**, prompt, cancel, set_mode/model/config, authenticate, elicitation, additionalDirectories; implementiert fs- und terminal-Client-Seite (`acp_fs.rs`, `acp_term.rs`). Beliebiger Agent via `--agent`; **ACP-Registry**-Integration (`martty harness find/add/use`, Download mit SHA-256) |
| "durable sessions" | = Listing des Agents (session/list) mit Fallback auf lokale **JSONL**-Records; Speicherort nicht dokumentiert; kein SQLite. **Weniger, als der Paste suggeriert** |
| Plugins | Cordis-Plugins (code.host/code.client), 6 Slots, Themes, Overlays; Agent kann Plugins generieren/ausführen/zurückrollen |
| Einbettbar | **schlecht als Crate** (kein lib-Target, Painter hängt an Node ≥22.19 und dem fd-3/4-Protokoll). Wert: **Referenz, wie ein ACP-Client aussieht** (`src/acp*.rs`), nicht Dependency |
| Reife | CI nur im Release-Workflow; 55 Testdateien; gute Doku (zh/en). Offene Issues: ACP-Auth-Race (#168), "stop reaching into dsh internals" (#159) |

### SynapsCLI — Daemon + Thin-Client
| | |
|---|---|
| Lizenz / Alter / Aktivität | Apache-2.0 · erstellt 2026-04-10 · letzter Commit 2026-10-26 · ~3.259 Commits, **767 in 30 Tagen** · **52 ★**, 4 Contributors · v0.11.0 auf crates.io/Homebrew/AUR/.deb · ~446k Zeilen Rust inkl. Tests · Linux + macOS |
| **Der "15 MB, 2 ms"-Claim** | **nicht belegbar**: README/BENCHMARKS nennen **~32 MB Binary, ~10 ms bis zum ersten Frame bei warmem Daemon, 90–160 ms Kaltstart** |
| Stack | ratatui 0.30, crossterm 0.29, tokio, reqwest, axum (Server/WS), portable-pty, jemalloc. Kein tree-sitter |
| Architektur | Workspace `synaps-core` (Session/Journal/Config), `synaps-engine` (Provider, Runtime, **Daemon**, Tools, MCP, Skills, Extensions), `synaps-tui`. **Daemon-Modell**: Hintergrund-Daemon hält `EngineHost` + `SessionActor` pro Session; TUI/`synaps attach`/headless Clients über Unix-Socket; `synaps rpc` = line-JSON-RPC über stdio (`docs/rpc-protocol.md`) |
| Tools / Edit | `trait Tool { name, description, schema, execute }`, `ToolRegistry::register`; Edit = **str_replace** (unique match) |
| Permission / Sandbox | **kein Sandbox** ("not a sandbox"); Feature `command-exec` kompiliert bash heraus; Budget-Caps pro Turn; Confirm-Prompts nur via Extensions + `tools.activation_confirm` |
| ACP / MCP / Modelle | **ACP: nein**. MCP-Client (stdio). Anthropic, OpenAI Responses/Chat, Gemini, Copilot, xAI, Kimi, Azure/Bedrock/Vertex, OpenAI-kompatibel, **Ollama** |
| Features | Subagents ("crew", `/watch`), **Extensions = separate Prozesse, JSON-RPC 2.0/stdio, jede Sprache**, Manifest mit Permissions, 7 Hooks; Skills/Marketplace; Sessions = JSON-Snapshot + Delta-Journal, daemon-resident; Memory + Sidecar; `/auto`-Driver; `synaps watcher` (Fleet-Supervision) |
| Einbettbar | **gut** — TUI ist Thin-Client; Engine über Unix-Socket/RPC oder als Crate |
| Reife | ~6.500 `#[test]`, CI, 36 Wiki-Seiten; 12 offene Issues; **Einzelmaintainer, extreme Änderungsrate** |

### VT Code — der breiteste Workspace
| | |
|---|---|
| Lizenz / Alter / Aktivität | MIT OR Apache-2.0 · erstellt 2025-08-29 · letzter Commit 2026-10-26 · ~9.341 Commits, **988 in 30 Tagen** · **890 ★**, 96 Forks, **33 Contributors** · v0.180.6 · ~896k Zeilen Rust · KI-gestützte Entwicklung (Codex, laut README) |
| Stack | ratatui =0.30.2 (gepatchtes crossterm), tokio, rmcp 3.4, **`agent-client-protocol =2.0.0`**, **tree-sitter 0.27** (8 Sprachen), ast-grep, similar, rusqlite (optional); edition 2024 |
| Crates (25) | `vtcode-core`, `-ui`, `-llm`, `-mcp`, `-acp`, `-a2a`, `-safety`, `-memory`, `-skills`, `-config`, `-indexer`, `-eval`, `-agent-plugins`, **`-desktop(-protocol)`** (GPUI-Kit-macOS-Client gegen `vtcode desktop-server`) |
| Tools / Edit | `trait Tool { execute, execute_dual }` ("dual channel": LLM-Summary vs UI-Output); **`apply_patch` im Codex-Format** mit Fuzzy-Matcher + **AST-Refactors via ast-grep**; Diff-Preview |
| Permission / Sandbox | mehrschichtig (`SECURITY_MODEL.md`): Command-Allowlist mit Per-Flag-Validatoren (`execpolicy`), Pfad-Policy, Session-Allow-Prompts, **optionale Sandbox-Integration** (Anthropic-Sandbox-Runtime, Netzwerk-Allowlist) |
| ACP / MCP / Modelle | **ACP: ja, als Agent** (stdio, Zed). MCP-Client (stdio/HTTP) + WebMCP; A2A-Crate. OpenAI, Anthropic, Gemini, xAI, DeepSeek, OpenRouter, Z.AI, Moonshot, MiniMax, HF, **Ollama, LM Studio** |
| Features | Subagents (eigene Threads, Tool-Restriktion, `.vtcode/agents/*.md` kompatibel mit `.claude`/`.codex`); Plugins = Agent-Plugins-Format (`plugin.json` + `SKILL.md` + `mcp.json`); Hooks = Shell-Commands in `vtcode.toml`; Sessions `.vtcode/sessions/<id>/events.jsonl` + manifest, `--resume/--continue`; Memory-Crate; Compaction; Scheduled Tasks |
| Einbettbar | **gut**: `vtcode-core` ohne TUI (feature-gated), plus **desktop-server-Protokoll** und ACP-stdio als Prozessgrenze |
| Reife | ~14.100 Test-Annotationen, Fuzz, CI (Linux/Windows/macOS), umfangreiche Doku; 2 offene Issues. **Sehr hohe Churn** |

### Forge — das reifste
| | |
|---|---|
| Lizenz / Alter / Aktivität | Apache-2.0 · erstellt **2024-12-08** (ältestes) · letzter Commit 2026-10-26 · ~3.173 Commits, 104 in 30 Tagen · **7.633 ★**, 1.455 Forks, **78 Contributors** · v2.14.0 · ~134k Zeilen Rust · Nix-Flake |
| Stack | **keine TUI-Lib** (rustyline + termimad/syntect), tokio, rmcp 1.0, diesel + SQLite, Bedrock-SDK, tonic (gRPC), posthog-Telemetrie, insta |
| Crates (24) | `forge_domain` (Typen, Tools, Policies, Hooks, Compact), `forge_app`, `forge_services`, `forge_infra`, `forge_repo` (SQLite), **`forge_api` (öffentliche Einbettungs-Fassade)**, `forge_main` (CLI). Klare Layer |
| Tools / Edit | Tools = **typisierte Structs** mit `#[derive(JsonSchema, ToolDescription)]`; Edit = str_replace + Ops (Prepend/Append/Replace/ReplaceAll/Swap); Pre-Edit-Snapshots |
| Permission / Sandbox | Policy-Engine `Permission { Allow, Deny, Confirm }` pro Operation; kein OS-Sandbox; `--sandbox <name>` = **git-worktree + Branch** |
| ACP / MCP / Modelle | **ACP: nein**. MCP-Client (stdio + HTTP, Claude-`.mcp.json`-Format). OpenAI, Anthropic, Vertex, Bedrock, OpenRouter, `openai_compatible`, `openai_responses_compatible` |
| Features | Multi-Agent (`forge`/`muse`/`sage` + Custom `.md`), Skills, Hooks als Lifecycle-Events im Code (user-skriptbar: nicht ermittelbar), Sessions = **SQLite**, HTML-Export, Git-Integration (Commit-Message, PR-Text), ZSH-Plugin, Semantic Search. Kein Plugin-Mechanismus jenseits Skills + MCP |
| Einbettbar | **gut**: `forge_api` ist explizit die Fassade ohne TUI; Telemetrie (posthog) beachten |
| Reife | ~2.700 Tests, Snapshot-Tests, 7 CI-Workflows; 36 offene Issues. **Stabilste Release-Kadenz** |

### orbit-cli — Prototyp
MIT · erstellt **2026-10-13** · 30 Commits · **0 ★**, 1 Person · ~11k
Zeilen · ein Binary-Crate (`main.rs` >1.000 Zeilen), hartkodierte Tools als
Text-Fences, **Aider-Style SEARCH/REPLACE-Blöcke** + Compile-Guard
(`cargo check`, `tsc`) + `/undo`-Checkpoints · keine Bestätigungen, nur
Blocklist · **nur OpenRouter** (hartkodiert) · MCP-Client (2024-11-05) ·
Subagents mit DAG-Orchestrierung, Adversarial-Review, TDD-Loop, BM25 ·
**keine Sessions, Hooks, Skills, Extensions** · **nicht einbettbar**.
Als Vergleichs-Kandidat für Edit-Strategien lesbar (eine Datei), sonst
irrelevant.

### dirge — Nachtrag 2026-10-26 (auf Nachfrage von hias)
| | |
|---|---|
| Repo | https://github.com/dirge-code/dirge · crates.io `dirge-agent` (Binary `dirge`) · Homebrew, Nix, Prebuilts (Linux glibc+musl, macOS, Windows) |
| Autor | **Dmitri Sotnikov (yogthos)**; Org `dirge-code`; 28 Contributors, aber yogthos 1.814 Commits, Nächster 66 → **Bus-Faktor 1** |
| Lizenz | **GPL-3.0-only** (cmux ist dual-lizenziert; Prozess-Kopplung unproblematisch, Crate-Einbettung/Fork → GPL) |
| Alter / Aktivität | erstellt 2026-05-18 · v0.26.0 am 2026-10-26 · 58 Commits/30 Tage · **376 ★**, 41 Forks, 27 offene Issues |
| Lineage | Fork von zerostack (Della Vedova); Skills/Permissions/Memory/Task-Tool aus maki; Einflüsse pi, Hermes, opencode, vix, MiMo-Code |
| Form | **ein Crate**, lib-Target (rlib + cdylib) + Binary; edition 2024, MSRV 1.89; ~36 MB Binary, ~8 MB RAM idle (Eigenangabe); Default-Features: loop, git-worktree, mcp, mcp-server, lsp, acp, plugin (Janet, braucht C + libclang; `no-plugin` existiert), tree-sitter für 15 Sprachen |
| Zielgruppe | **günstige/offene Modelle**: Tool-Call-Reparatur, Tree-sitter-Syntaxprüfung vor `write`/`edit`/`apply_patch`, Eskalation an `escalation_provider` (max. 3/Session), Circuit-Breaker (reflect-then-pivot), rollenbasiertes Routing (`review_`/`summarization_`/`subagent_`/`critic_provider`) |
| Edit-Strategie | `edit` (exakter String), **`edit_lines` (hash-gesicherte Zeilenbereiche, braucht `read(line_hashes=true)`)**, `apply_patch`, `write`, `edit_minified`/`read_minified` (Tree-sitter-Skelett); Read-before-edit-Gate, atomares Schreiben |
| Permission | Policy Decision Point mit 4 Modi, Regeln pro Operation (read/edit/execute/network/mcp), Bash per Tree-sitter zerlegt, `/why` zeigt den Entscheidungspfad; Sandbox via **bubblewrap** (`--sandbox`) + `dirge-microvm-runner` (Feature `sandbox-microvm`) |
| **Hooks** | **Claude-Code-kompatibel** (`docs/hooks.md`): `PreToolUse`, `PostToolUse`, `SessionStart` (source startup/resume), `UserPromptSubmit`, `Stop`, `SubagentStop`; Payload `hook_event_name`, `session_id`, `cwd`, `harness: "dirge"`, **`transcript_path: null`**; `"claude_hooks": true` liest `~/.claude/settings.json` und `<project>/.claude/settings.json` direkt. **Kein `Notification`-Event** |
| ACP / MCP | ACP-**Server** (Editor-Integration; `--prompt` beim Start fixiert; `session/set_config_option` für Modell); MCP-Client + **MCP-Server** (`dirge mcp` mit `delegate`, `new_session`) |
| Modelle | OpenRouter (Default), OpenAI, Anthropic, Gemini, DeepSeek, GLM, Cerebras, OpenCode, Requesty, Opper, **Ollama, beliebige OpenAI-kompatible Endpoints** |
| Sessions | SQLite `.dirge/sessions/state.db` (Schema v10: sessions, checkpoints, memories, issues); `-c`, `-r`, `--session <id>`, `/fork`, `/tree`, `/clone`; Lineage über `origin_id` nach Compaction; inkrementelle Checkpoints |
| Headless | `dirge -p "…"` (One-Shot), **`--goal` mit unabhängigem Richter-Modell**, `dirge mcp`, Shell-Plugin (`:`-Präfix) |
| Subagents / Skills / Memory | `task`/`task_status`, Profile `.dirge/agents/<name>.md`, bis 4 parallel, 8 Background-Shells; Skills aus `.claude/skills/`, `.opencode/skills/`, `.agents/skills/`, `.dirge/skills/`; Memory in SQLite (FTS5, Salienz, Tombstones, hot/cold, `memory.confirm_writes`), **bewusst keine Embeddings** |
| Kompaktierung | Tool-Output-Trimming ohne LLM, dann strukturierte Summary; `compaction_fold_threshold`; `context_target` 250k Default |
| Einbettbar | als Prozess (PTY/Hooks/ACP/MCP) ideal; als Crate technisch ja (rlib), lizenzrechtlich GPL |
| Reife | 5 Monate, Schema bereits v10, Benchmarks-Verzeichnis (Python-Harness), kein unabhängiger Qualitäts-Benchmark; der Autor nennt offene Probleme ehrlich (Blogpost: Open-Modelle und strukturierte Ausgaben, lange Sessions, Auto-Modus "für Mutige") |

Bewertung gegen den First-Class-Vertrag: [08-first-class-harness.md](08-first-class-harness.md).

## 3. Vergleichsmatrix

| | cc-code | Martty | SynapsCLI | VT Code | Forge | orbit-cli | **dirge** |
|---|---|---|---|---|---|---|---|
| Kategorie | Harness + TUI | **ACP-Client** (Painter) | Harness + Daemon + TUI | Harness + TUI + Desktop-Server | Harness + REPL | Harness + TUI | Harness + TUI |
| Lizenz | Apache-2.0 | MIT | Apache-2.0 | MIT/Apache-2.0 | Apache-2.0 | MIT | **GPL-3.0** |
| Stars / Contributors | 6 / 2 | 80 / 7 | 52 / 4 | 890 / 33 | **7.633 / 78** | 0 / 1 | 376 / 28 (1 Hauptautor) |
| Commits / 30 Tage | 786 | ~? (v0.3.3 am 10-17) | 767 | 988 | 104 | 30 gesamt | 58 |
| ACP | Agent (0.11!) | **Client (2.0)** | nein | Agent (2.0) | nein | nein | Agent |
| MCP | Client | — (Agent-Sache) | Client | Client + WebMCP | Client | Client | Client + **Server** |
| Edit-Strategie | str_replace | — | str_replace | **Codex apply_patch + ast-grep** | str_replace + Ops | Aider S/R | str_replace + **hash-gesicherte Zeilen** + apply_patch + Tree-sitter-Check |
| Extensions | Plugins (Skills/Hooks/MCP) | Cordis-Plugins (Node) | **Prozess, JSON-RPC, jede Sprache** | Agent-Plugins-Format | Skills + Custom-Agents | keine | **Janet-Plugins** + Claude-Hooks |
| Subagents | ja | Anzeige | ja (crew) | ja | ja | ja (DAG) | ja (task, 4 parallel) |
| Sessions | SQLite + FS | JSONL (Agent-Listing) | JSON + Delta-Journal, daemon-resident | JSONL + manifest | **SQLite** | keine | **SQLite** + fork/tree, `--session <id>` |
| Sandbox | nein | Agent-Sache | nein | **optional** | worktree | nein | **bubblewrap + microVM** |
| Ollama / lokal | unbelegt | Agent-Sache | **ja** | **ja** | via openai_compatible | nein | **ja** (Kernzielgruppe) |
| Einbettbar als Crate | ja (cc-agent/cc-acp) | nein | ja (engine) + Socket | ja (core) + ACP | **ja (forge_api)** | nein | ja (rlib, GPL) |
| Core/UI-Trennung | sauber | Painter/Node | Daemon/Thin-Client | Crates + desktop-server | Layer | verwoben | ein Crate |

## 4. ACP — Stand 2026-10

- **Spec:** https://github.com/agentclientprotocol/agent-client-protocol
  (4.516 ★, Apache-2.0, seit 2025-06). **v1 stabil** (Spec v1.12.0 /
  schema-v1.26.0 am 2026-10-16); 2026 stabilisiert: Session Config
  Options, session/list, session notices, session compaction (1.11.0).
  **v2 ist Draft/Alpha** (`schema-v2.0.0-alpha.9`, opt-in): Session-
  State/Foreground-Lifecycle, Replay-IDs, Subagent-RFD, MCP-over-ACP.
  Governance Zed + JetBrains (JetBrains-Mitarbeiter Lead Maintainer seit
  02/2026), RFD-Prozess. Remote-Agents (HTTP/WS) "work in progress".
- **Rust-Crate `agent-client-protocol`:** **3.5.0** (2026-10-22),
  edition 2024, 5,6 Mio. Downloads, 228 abhängige Crates, 85 Releases;
  **Major-Bumps 2.x→3.x binnen Wochen** (3.0.0 am 10-06 bis 3.5.0 am
  10-22) — API bewegt sich schnell; Begleit-Crates `-schema`, `-tokio`,
  `-rmcp`, HTTP/WS-Transports, `acpx`-CLI. Stabil für v1, viele
  `unstable_*`-Flags. Beachte: cc-code pinnt 0.11, Martty und VT Code 2.0.
- **Agents:** Claude Code **nur via Adapter** (`claude-agent-acp`), Codex
  via `codex-acp`, Pi via `pi-acp`; ohne Adapter-Vermerk gelistet (also
  wohl nativ): Gemini CLI, OpenCode, Goose, Kimi CLI, Qwen Code, Cline,
  Cursor, Mistral Vibe, Kiro, Junie, Copilot (preview), OpenHands, Hermes
  u. v. m. (~50).
- **Clients (>150):** Zed, JetBrains (built-in), Neovim (4 Plugins),
  Emacs, VS Code, Qt Creator, Sublime, Obsidian, Jupyter; CLI/TUI: acpx,
  Martty, Toad, Raven; **Rust-Desktop-Clients existieren** (necoder/GPUI,
  oxi/egui, Superlite, Vibex).

## 5. Was das für cmux bedeutet

1. **cmux spricht heute mit Agents über PTY + Hooks + Feed.** Das ist
   protokollagnostisch und funktioniert mit jedem Agent, der ein Terminal
   hat — inklusive aller sechs hier. Nichts davon erfordert Rust.
2. **ACP wäre ein zweiter, strukturierter Kanal** neben dem PTY: Permission-
   Requests, Tool-Calls, Diffs, Session-Fork als *typisierte Events* statt
   Screen-Scraping. Das macOS-cmux hat dafür Feed-Bridges pro Agent (9
   Agents, jede handgeschrieben); ACP wäre *eine* Bridge für ~50 Agents.
   Für Claude Code und Codex nur via Adapter — genau die beiden Agents,
   mit denen dieser Port entwickelt wird.
3. **Martty ist das Vorbild für "cmux als ACP-Client"** — aber als Node-
   Architektur mit Rust-Painter das Gegenteil dessen, was ein GTK-Host
   braucht. Übernehmbar ist das *Muster* (`acp_fs.rs`/`acp_term.rs`: der
   Client stellt dem Agent FS und Terminal; cmux *hat* Terminals).
4. **Als einbettbarer Harness-Core** kommen nur Forge (`forge_api`,
   reif, aber ohne ACP, mit Telemetrie), VT Code (`vtcode-core`, breit,
   ACP-Agent, sehr hohe Churn) und cc-code (`.claude/`-kompatibel, aber
   6 ★, 2 Leute, 786 Commits/Monat) in Frage. **Ein Harness-Core in cmux
   einzubetten wäre aber ein Produktwechsel** — cmux würde selbst zum
   Agent. Das ist nicht die Frage dieses Verzeichnisses; siehe 06, Option F.
5. **Der robuste Weg** (Einschätzung, in 06 ausgearbeitet): cmux bleibt
   Host; ein optionaler ACP-Client-Layer spricht Agents als Subprozesse
   (`agent-client-protocol 3.x`) — das ist Marttys Modell ohne Node, und
   er ist in Swift genauso baubar wie in Rust (JSON-RPC über stdio).

## Quellen

cc-code: https://github.com/cc-claws/cc-code (Cargo.toml, cc-agent/README,
cc-acp/README, spec/global/domains/tools.md, docs/acp/acp-implementation-report.md) ·
Martty: https://github.com/openma-ai/Martty (Cargo.toml, README.en.md,
docs/architecture.en.md, docs/sessions.en.md) · SynapsCLI:
https://github.com/HaseebKhalid1507/SynapsCLI (README, BENCHMARKS.md,
docs/rpc-protocol.md, docs/mcp.md, docs/confirm-prompts.md) · VT Code:
https://github.com/vinhnx/vtcode (docs/security/SECURITY_MODEL.md,
docs/guides/zed-acp.md, docs/development/compaction.md) · Forge:
https://github.com/tailcallhq/forgecode, https://forgecode.dev · orbit-cli:
https://github.com/dwaddle/orbit-cli · ACP: https://agentclientprotocol.com,
https://github.com/agentclientprotocol/rust-sdk, crates.io
`agent-client-protocol` · Rust-Desktop-ACP-Clients: necoder, oxi, Superlite, Vibex (Listing agentclientprotocol.com/get-started/clients)
