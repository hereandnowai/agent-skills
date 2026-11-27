<div align="center">
  <img src="https://raw.githubusercontent.com/hereandnowai/images/refs/heads/main/logos/logo-of-here-and-now-ai.png" alt="HERE AND NOW AI Logo" width="400"/>

  <h1>Agent Skills by HERE AND NOW AI — For All AI Coding Agents</h1>

  <p><em>"AI is Good"</em></p>

  <p>
    <img src="https://img.shields.io/badge/Angular-21-DD0031?style=for-the-badge&logo=angular&logoColor=white" alt="Angular 21"/>
    <img src="https://img.shields.io/badge/Spring_AI-2.0-6DB33F?style=for-the-badge&logo=spring&logoColor=white" alt="Spring AI 2.0"/>
    <img src="https://img.shields.io/badge/Java-21-004040?style=for-the-badge&logo=openjdk&logoColor=white" alt="Java 21"/>
    <img src="https://img.shields.io/badge/GitHub_Copilot-Supported-FFDF00?style=for-the-badge&logo=github&logoColor=004040" alt="GitHub Copilot"/>
    <img src="https://img.shields.io/badge/Claude_Code-Supported-FFDF00?style=for-the-badge&logo=anthropic&logoColor=004040" alt="Claude Code"/>
    <img src="https://img.shields.io/badge/Cursor-Supported-FFDF00?style=for-the-badge&logoColor=004040" alt="Cursor"/>
    <img src="https://img.shields.io/badge/Any_AI_Agent-Compatible-004040?style=for-the-badge" alt="Any AI Agent"/>
    <img src="https://img.shields.io/badge/TypeScript-Signals--First-3178C6?style=for-the-badge&logo=typescript&logoColor=white" alt="TypeScript"/>
    <img src="https://img.shields.io/badge/Zoneless-by_Default-004040?style=for-the-badge" alt="Zoneless"/>
  </p>
</div>

---

## Skills in this repository

| Skill | What it teaches your agent | Install |
|---|---|---|
| [`spring-ai`](spring-ai/SKILL.md) | Spring AI 2.0 on Spring Boot 4 (Java 21): ChatClient, streaming over SSE, chat memory (in-memory and JDBC), thinking/reasoning output, tools, structured output, advisors, error handling, security, observability, testing, providers (Google GenAI / Gemini / Gemma, OpenAI, Anthropic, Ollama) | `npx skills add hereandnowai/agent-skills --skill spring-ai` |
| [`spring-ai-rag`](spring-ai-rag/SKILL.md) | RAG in Java with Spring AI: document readers, chunking, embeddings, pgvector and other vector stores, Flyway-owned schemas, idempotent ingestion, retrieval advisors, query rewriting, citations, hybrid search, grounding, evaluation | `npx skills add hereandnowai/agent-skills --skill spring-ai-rag` |
| [`deepagents`](deepagents/SKILL.md) | Python apps with LangChain `deepagents`: planning, sub-agents, virtual filesystem, human-in-the-loop, MCP | `npx skills add hereandnowai/agent-skills --skill deepagents` |
| [`angular21`](angular21/skills.md) | Angular 21: zoneless, standalone, signals-first, Signal Forms, Vitest | see [Angular 21 skill](#angular-21-skill) |

Install everything at once with `npx skills add hereandnowai/agent-skills`, or list what is available with `npx skills add hereandnowai/agent-skills --list`. Without the CLI, copy a skill folder into your agent's skills directory (for Claude Code: `.claude/skills/<skill-name>/`).

Developed by **[HERE AND NOW AI](https://hereandnowai.com)**. People learn by building, not by being shown, so every skill is written to get an agent to working code on the first try.

---

## Spring AI skills (Java)

`spring-ai` and `spring-ai-rag` let a coding agent, including small fast models such as Claude Haiku, build production-grade Java AI applications with [Spring AI](https://docs.spring.io/spring-ai/reference/). They target **Spring AI 2.0.x, Spring Boot 4.x and Java 21**, and call out 1.1.x differences where they matter. Install both for RAG work: `spring-ai-rag` builds on the chat, streaming and testing patterns in `spring-ai`, and uses its verification script.

### Verify, don't guess

Spring AI changes quickly, and an agent's training data mixes versions. So:

- Signatures and property keys marked as verified were checked with `javap` and with `META-INF/spring-configuration-metadata.json` in the Spring AI 2.0.1 jars (pgvector store and vector-store advisor at 2.1.0).
- Anything that could not be checked that way is marked **(verify)**.
- `spring-ai/scripts/verify-spring-ai.sh` answers the question against *your* project's jars:

```bash
bash .claude/skills/spring-ai/scripts/verify-spring-ai.sh artifacts                 # artifactIds in your Spring AI BOM
bash .claude/skills/spring-ai/scripts/verify-spring-ai.sh props spring.ai.vectorstore.pgvector
bash .claude/skills/spring-ai/scripts/verify-spring-ai.sh class org.springframework.ai.rag.advisor.RetrievalAugmentationAdvisor
bash .claude/skills/spring-ai/scripts/verify-spring-ai.sh find TokenTextSplitter
```

### Traps these skills prevent

- With Google GenAI thinking on, every response part is its own `Generation`, and thoughts carry `isThought=true`. `stream().content()` and the streaming memory aggregator read only `getResult()`, so reasoning leaks into the answer and into memory. The skill shows how to stream `chatResponse()` and route parts yourself.
- `ChatClientRequestSpec.options(...)` takes a `ChatOptions.Builder` in 2.0, not a built `ChatOptions`.
- Spring AI's JDBC chat-memory table declares `conversation_id VARCHAR(36)`, so a composite key such as `userId:conversationId` fails on insert.
- pgvector's HNSW and IVFFlat indexes on `vector` stop at 2,000 dimensions. A 3,072-dimension embedding needs a smaller output size or `halfvec`.
- On Boot 4, Flyway auto-configuration requires `spring-boot-starter-flyway`. `flyway-core` alone does nothing.
- `RetrievalAugmentationAdvisor` augments the user message. If you write memory yourself, store the original question, not the augmented prompt.

### Layout

```text
spring-ai/
  SKILL.md            golden rules, router, minimal streaming recipe, definition of done
  references/         16 focused topics, loaded only when needed
  scripts/            verify-spring-ai.sh
spring-ai-rag/
  SKILL.md            pipeline, router, end-to-end recipe, measurable gates
  references/         18 focused topics
  assets/             compose.yaml (pgvector), Flyway migration template, properties template, golden dataset example
  scripts/            ingest-check.sh
```

---

## Angular 21 skill

The `angular21/` folder contains the **Angular 21 Agent Skill** — a curated, production-grade instruction set compatible with all major AI coding agents. It teaches any AI to generate idiomatic Angular 21 code using the latest framework defaults: **zoneless change detection**, **standalone components**, **signals-first reactivity**, **Signal Forms**, and **Vitest** as the default test runner.

Developed by **[HERE AND NOW AI](https://hereandnowai.com)**, this skill is designed to be **agent-agnostic** — one skill file, works everywhere. Whether you're using GitHub Copilot, Claude Code, Cursor, Antigravity, or any other AI coding assistant, drop this skill in and your agent will produce modern Angular 21 code — not outdated patterns.

---

### Why This Skill?

Angular 21 (released November 2025) marks a complete paradigm shift:

- **Zone.js is gone by default** — reactivity is now entirely signal-based
- **NgModules are obsolete** — all components are standalone
- **Signal Forms replace RxJS-based Reactive Forms** for new projects
- **Vitest** replaces Karma as the default test runner
- **`inject()`** is the only supported DI pattern — no constructor injection

Without this skill, any AI coding agent may fall back to outdated Angular patterns (NgModules, Zone.js, Karma, constructor DI). This skill corrects that — across all agents.

---

### What's Inside

```
agent-skills/
└── angular21/
    └── skills.md     # Core Angular 21 instruction set — works with any AI coding agent
```

### Skill Highlights

| Capability | Coverage |
|---|---|
| Zoneless change detection | `provideZonelessChangeDetection()` |
| Standalone components | Full anatomy with signals |
| Signal Forms (experimental) | `FormField`, `FormGroup`, validators |
| New control flow | `@if`, `@for`, `@switch` |
| `inject()`-based DI | Services, HTTP, Router |
| Vitest testing | Zoneless async patterns |
| `linkedSignal` & `resource` API | Advanced signal patterns |
| Angular ARIA | Accessibility helpers |
| SSR / `afterRenderEffect` | Server-side rendering patterns |

---

### How to Use

This skill file is plain Markdown — load it into whichever AI coding agent you use.

### GitHub Copilot (VS Code)

```json
// .vscode/settings.json
{
  "github.copilot.chat.agent.skills": [
    "./agent-skills/angular21/skills.md"
  ]
}
```

### Claude Code

Reference the skill file in your project's `CLAUDE.md` or pass it as context:

```markdown
<!-- CLAUDE.md -->
@./agent-skills/angular21/skills.md
```

### Cursor

Add the skill to your `.cursor/rules` or reference it in a `.cursorrules` file:

```
# .cursorrules
See ./agent-skills/angular21/skills.md for all Angular 21 coding conventions.
```

### Antigravity & Other Agents

Paste or import `skills.md` as a system prompt / context document in your agent's configuration. The file is self-contained and agent-agnostic.

---

### Trigger Phrases

The skill activates when you use phrases like:

- *"Create an Angular component..."*
- *"Build an Angular 21 app..."*
- *"Write a signal form for..."*
- *"Add a zoneless Angular service..."*
- *"Generate Angular ARIA components..."*

### Example Prompt

```
Build an Angular 21 standalone component for a user profile card with 
signal-based state, a reactive computed display name, and zoneless change detection.
```

---

### Skill Metadata

```yaml
name: angular21
description: >
  Build Angular 21 frontend applications using modern Angular patterns.
  Triggers on: Angular 21, signal forms, zoneless, Angular ARIA, Vitest,
  MCP server, Angular component/service/directive/pipe/route requests.
```

---

### Tech Stack

| Tool | Version / Notes |
|---|---|
| Angular | `^21.0.0` |
| TypeScript | `^5.7` |
| Vitest | Default test runner |
| Signal Forms | `@angular/forms/experimental` |
| Change Detection | Zoneless (no Zone.js) |
| Components | Standalone only |

---

### Compatible AI Coding Agents

| Agent | Integration Method |
|---|---|
| **GitHub Copilot** | `.vscode/settings.json` skill config |
| **Claude Code** | `CLAUDE.md` context reference |
| **Cursor** | `.cursorrules` or `.cursor/rules` |
| **Antigravity** | System prompt / context document |
| **Any MCP-compatible agent** | MCP tool context |
| **Any LLM agent** | Paste as system prompt or context |

---

## Contributing

Contributions are welcome. Please open a pull request with:

1. The skill and the framework version the change targets (for Spring AI: the version you verified against, and how: `javap` output, configuration metadata, or a passing test)
2. A before/after example of AI agent output
3. The updated skill snippet

---

## Connect with Us

<div align="center">

Built with ❤️ by **[HERE AND NOW AI](https://hereandnowai.com)**

| Channel | Link |
|---|---|
| 🌐 Website | [hereandnowai.com](https://hereandnowai.com) |
| 💼 LinkedIn | [linkedin.com/company/hereandnowai](https://www.linkedin.com/company/hereandnowai/) |
| 𝕏 X (Twitter) | [@hereandnow_ai](https://x.com/hereandnow_ai) |
| 📸 Instagram | [@hereandnow_ai](https://instagram.com/hereandnow_ai) |
| ▶️ YouTube | [@hereandnow_ai](https://youtube.com/@hereandnow_ai) |
| 🐙 GitHub | [github.com/hereandnowai](https://github.com/hereandnowai) |
| 📧 Email | [info@hereandnowai.com](mailto:info@hereandnowai.com) |
| 📞 Phone | +91 996 296 1000 |

*"AI is Good"*

</div>
