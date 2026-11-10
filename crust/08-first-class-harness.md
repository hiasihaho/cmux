# 08 — Ein First-Class-Harness für cmux-adw: Vertrag, Kandidaten, Fork-Plan

Stand 2026-10-26. Kontext (hias, nach `crust/07`): Der Linux-Port bleibt
Swift und rückt näher an Upstream; macOS-cmux und limux sind Sparring-
Partner. Gesucht ist **ein Harness aus dem Rust-Ökosystem, evtl. ein
eigener, als First-Class-Agent** neben pi, Codex, Claude Code. Dieses
Kapitel definiert, was „first-class" in cmux-Begriffen messbar heißt,
bewertet die Kandidaten dagegen und skizziert den Fork-Pfad.

## 1. Was „first-class" in cmux bedeutet — der Vertrag

Abgeleitet aus dem, was macOS-cmux für Claude Code tut (Hooks, Feed-
Bridge, Auto-Resume, Vault, TextBox; CONCEPTS.md) und was der Linux-Port
heute implementiert (`AgentResume.swift`, `Feed.swift`, Dogfood-Harness).

| # | Anforderung | Warum | Wie cmux es nutzt |
|---|---|---|---|
| V1 | **Session-Identität + Resume per CLI** (`--session <id>` o. ä.) | Restore relauncht den Agent mit seiner Session | `AgentResume.swift` Resume-Tabelle, `debug.resume_plan` |
| V2 | **Typisierte Ereignisse nach außen**: Session-Start, Prompt, Tool-Call vor/nach, Permission-Anfrage, Turn-Ende, Fertig/Eingabe-nötig | Attention-Pipeline, Sidebar-Dots, Desktop-Notification, feed.* | `cmux hooks setup <agent>`, `feed.push`, Stop/Notification-Hooks |
| V3 | **Transkript lesbar auf Platte** (Pfad oder dokumentiertes Format) | Vault-Index, Hypercore-Memory-Dienst (05), `cmux search` | Vault (macOS), später Memory-Checkpoints |
| V4 | **Headless-/RPC-Modus** mit Abbruchkriterium | Dogfood-Harness, teams, CI-Lauf im Scratch-Display | `linux/scripts/dogfood.sh`, teams-siblings-smoke |
| V5 | **OpenAI-kompatible Endpoints + lokale Modelle** | lemond-Proxy, Ollama/LM Studio, Kostenkontrolle | Provider-Config |
| V6 | **Permission-Entscheidungen extern beantwortbar** (Hook-Exit-Code oder ACP `request_permission`) | cmux als Approve/Reject-Oberfläche (`cmux-feed`-Skill: Decision-Flows) | feed approve/reject |
| V7 | **Identitäts-Env durchreichen** (`CMUX_WORKSPACE_ID`/`CMUX_SURFACE_ID`/`CMUX_SOCKET_PATH`) an Subprozesse und Hooks | bare `cmux …` aus dem Agent zielt auf die eigene Pane | heute via PTY-Env; muss in Subagent-Spawns erhalten bleiben |
| V8 | **Skills/Agents aus `.claude/`-Layout** lesen | das Repo hat Skills in `skills/` + `.claude/`; nichts doppelt pflegen | Skill-Loader |
| V9 | **Besitzbar**: Größe, Lizenz, Bus-Faktor erlauben einen Fork, den ein Desk pflegt | „evtl. sogar eine eigene" | — |

V1, V2, V4 sind hart (ohne sie ist der Agent eine normale PTY-Pane).
V3, V6, V7, V8 machen den Unterschied zu „läuft halt". V5 und V9 sind
Projektpräferenzen.

## 2. Kandidaten gegen den Vertrag

Daten aus `crust/03` (dirge-Nachtrag dort).

| | dirge | VT Code | Forge | SynapsCLI | cc-code |
|---|---|---|---|---|---|
| V1 Session/Resume | ✅ `--session <id>`, `-c`, `/fork`, `/tree`, SQLite, `origin_id`-Lineage | ✅ `--resume/--continue`, JSONL + manifest | ✅ `conversation resume <id>`, SQLite | ✅ daemon-resident, `--continue` | ✅ SQLite + FS, rewind/fork |
| V2 Events | ✅ **Claude-Code-kompatible Hooks** (PreToolUse/PostToolUse/SessionStart/UserPromptSubmit/Stop/SubagentStop, `session_id` im Payload) + ACP; ❌ kein `Notification` | 🟡 Shell-Hooks in `vtcode.toml` (pre/post_tool_use, user_prompt_submit, session_start) + ACP | 🟡 Lifecycle-Events im Code; user-skriptbar nicht belegt | ✅ 7 Extension-Hooks (Prozess, JSON-RPC) | ✅ 14 Hook-Events + ACP |
| V3 Transkript | 🟡 SQLite, `transcript_path: null` → Export/DB-Reader nötig | ✅ `events.jsonl` dokumentiert | 🟡 SQLite (diesel), HTML-Export | 🟡 JSON-Snapshot + Delta-Journal | 🟡 SQLite |
| V4 Headless | ✅ `-p`, **`--goal` mit Richter-Modell**, `dirge mcp` (delegate/new_session) | ✅ `exec`, desktop-server, ACP | ✅ CLI | ✅ `synaps rpc`, attach | ✅ ACP-stdio |
| V5 Endpoints/lokal | ✅ OpenAI-kompatibel, Ollama, OpenRouter-Default; **auf schwache Modelle optimiert** | ✅ Ollama, LM Studio, OpenAI-kompatibel | 🟡 `openai_compatible` | ✅ Ollama | 🟡 OpenAI-kompatibel, Ollama unbelegt |
| V6 Permission extern | ✅ Hook-Exit-Codes + `updatedInput` + ACP `request_permission` | ✅ ACP `request_permission`; Hooks | 🟡 Policy-Engine intern | ✅ `before_tool_call` kann blocken/bestätigen | ✅ HITL + ACP |
| V7 Env-Durchreichung | ✅ Hooks laufen als Subprozess mit `cwd`; Subagent-Shells erben Env (zu verifizieren) | ✅ (zu verifizieren) | ✅ (zu verifizieren) | ⚠️ MCP-Kinder mit *bereinigtem* Env — prüfen, ob `CMUX_*` überlebt | ✅ (zu verifizieren) |
| V8 `.claude/`-Layout | ✅ Skills aus `.claude/skills/`, `.opencode/`, `.agents/`, `.dirge/`; Hooks aus `.claude/settings.json` | ✅ Agents kompatibel mit `.claude`/`.codex` | 🟡 eigene `.forge/` | 🟡 eigene | ✅ Kernversprechen |
| V9 Besitzbar | 🟡 **ein Crate**, klein; **GPL-3.0-only**; Bus-Faktor 1 (yogthos 1.814 vs 66) | ❌ 896k Zeilen, 988 Commits/Monat; MIT/Apache | 🟡 134k Zeilen, 24 Crates, ruhig; Apache; posthog raus | ❌ 446k Zeilen, Bus-Faktor 1 | 🟡 klein, aber 6 ★/2 Leute |
| Kontext zu den Memory-Plänen (05) | eigene SQLite-Memory (FTS5, Salienz, Tombstones) — **Überschneidung**, abgrenzen | Memory-Crate | Semantic Search | Memory + Sidecar | MEMORY.md |

**Lesart:** dirge erfüllt V1, V2, V4, V5, V6, V8 am vollständigsten und ist
das einzige Projekt, dessen Hook-Schema **dasselbe ist, das cmux heute
für Claude Code spricht**. Die beiden Lücken (V3 Transkript, fehlendes
`Notification`-Event) sind klein und im Fork lösbar. VT Code ist der
beste *zweite* Agent (ACP, JSONL, permissive Lizenz), aber nicht besitzbar.
Forge ist der beste Fork-Kandidat, *falls* GPL ausgeschlossen wird.

## 3. Die GPL-Frage (vor allem anderen zu entscheiden)

dirge ist GPL-3.0-only. Drei Konstellationen:

| Konstellation | Lizenzfolge | Bewertung |
|---|---|---|
| **dirge als Prozess** (PTY-Pane, Hooks, ACP, MCP) | keine — cmux ruft ein GPL-Programm auf | sauber, heute sofort möglich |
| **eigener Fork als separates Binary** (`cmux-agent`/eigener Name) | der Fork ist GPL-3.0; cmux bleibt dual-lizenziert | sauber, solange nichts aus dem Fork in cmux-Code wandert; Repo getrennt halten |
| **als Crate in einen Rust-Prozess einbetten** | der Prozess wird GPL | nur relevant, falls je ein Rust-Host käme (06 B) — dann Forge/VT Code |

Da der Port Swift bleibt, ist die dritte Zeile hypothetisch. **Empfehlung:
Zeile 2** — eigener Fork in eigenem Repo, GPL akzeptieren, Beiträge nach
oben zu dirge zurückgeben (die Sparring-Partner-Haltung, die hias für
macOS/limux beschreibt, gilt hier genauso).

## 4. Fork-Plan (falls dirge)

**Phase 0 — ohne Fork, 1–2 Sessions:** dirge als weiterer Eintrag in der
Resume-Tabelle und in `cmux hooks setup`. Verifizieren: V7 (Env in
Subagent-Shells und Hooks), ob `Stop` ohne `Notification` für die
Attention-Pipeline reicht, ob `claude_hooks: true` unsere bestehenden
Claude-Hooks ohne Doppel-Feuern übernimmt. Suite `dirge-hooks-smoke.sh`
gegen einen Fake-Endpoint (lemond oder `linux/tests/helpers/fake-endpoint`).
Ergebnis in PARITY/GAPS.

**Phase 1 — Fork, cmux-native Integrationsschicht (ein Desk, ~1 Monat):**
- `Notification`-Hook-Event (Eingabe nötig, Permission wartet) — der
  Teil des Claude-Schemas, der fehlt.
- `transcript_path`: JSONL-Export pro Turn oder dokumentierter SQLite-
  Reader für Vault/Memory. Format mit 05 §4 (Event-Envelope) abstimmen,
  damit der Memory-Dienst es direkt konsumieren kann.
- `CMUX_*`-Env-Garantie für Subagent-Spawns und Hooks, plus
  `harness: "dirge"` → cmux-Hook-Katalog (`CMUXCLI+AgentHookCatalog`).
- Memory-Abgrenzung: dirge-Memory auf Session-Scope beschränken, Projekt-
  und Global-Scope an den externen Dienst delegieren (per MCP-Client —
  dirge hat ihn).
- Build ohne Janet (`no-plugin`) als Default für den Fork, bis Plugins
  gebraucht werden; spart C/libclang im Flatpak-SDK.

**Phase 2 — Produktseite in cmux (parallel möglich):** Permission-Anfragen
als feed-Decision-Flow (V6), Sidebar-Status aus `Stop`/`SubagentStop`,
`--goal`-Läufe als Dogfood-Modus, TextBox-Composer an `UserPromptSubmit`.

**Was der Fork nicht tun sollte:** Edit-Strategie, Tool-Call-Reparatur,
Eskalation, Compaction anfassen — das ist dirges Kern und der Grund, es
zu nehmen. Upstream-Delta klein halten; monatlich rebasen (58 Commits/
Monat sind handhabbar, VT Codes 988 wären es nicht).

## 5. Entscheidungs-Trigger für einen Wechsel

- dirge-Entwicklung stoppt >3 Monate (Bus-Faktor) → Fork trägt sich
  selbst oder Umstieg auf Forge.
- GPL wird für das Gesamtprodukt zum Problem → Forge-Fork (Apache), ACP
  nachrüsten, posthog entfernen.
- ACP v2 stabilisiert und Claude Code/Codex sprechen es nativ → der
  ACP-Client-Layer (06 G) wird wichtiger als jeder einzelne Harness; dann
  ist VT Code als zweiter Agent bereits im Test.

## Quellen

`crust/03` (Steckbriefe, Quellenliste dort) · dirge: README, `docs/hooks.md`,
`docs/features.md`, `Cargo.toml` (v0.26.0), Blogpost
https://yogthos.net/posts/2026-06-08-dirge-code.html · cmux: CONCEPTS.md
(Agent-Supervision-Loop), `linux/Sources/CmuxAdw/{AgentResume,Feed}.swift`,
`skills/cmux-feed`, LICENSE (dual-licensed, Manaflow)
