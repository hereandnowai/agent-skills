# Migrating Spring AI 1.0/1.1 code (and blog snippets) to 2.0

Most tutorials online target 1.0 or 1.1. Translate them with this table before you paste.

| Area | 1.0 / 1.1 | 2.0.x |
|---|---|---|
| Platform | Boot 3.4/3.5, Framework 6, Jackson 2 | Boot 4.x, Framework 7, Jackson 3 |
| Per-request options | `.options(OpenAiChatOptions.builder().model("x").build())` | `.options(OpenAiChatOptions.builder().model("x"))`, a builder (verified: `options(B extends ChatOptions.Builder)`) |
| Default options | `defaultOptions(ChatOptions)` | `defaultOptions(ChatOptions.Builder)` (verified) |
| JSON library | `com.fasterxml.jackson.databind.ObjectMapper` | `tools.jackson.databind.ObjectMapper` / `JsonMapper`. `BeanOutputConverter` takes `tools.jackson...JsonMapper` (verified). |
| Web starter | `spring-boot-starter-web` | `spring-boot-starter-webmvc` (and `-webmvc-test` for tests) |
| Flyway | `flyway-core` triggers autoconfig | Add `spring-boot-starter-flyway` (Boot 4 modularization) |
| Testcontainers | 1.x: `org.testcontainers:postgresql`, `org.testcontainers.containers.PostgreSQLContainer<?>` | 2.x: `org.testcontainers:testcontainers-postgresql`. Class moved to the `org.testcontainers.postgresql` package (class location not checked against a jar; verify) |
| Mock beans in tests | `@MockBean` | `@MockitoBean` (`org.springframework.test.context.bean.override.mockito`) |
| MVC test slice | `org.springframework.boot.test.autoconfigure.web.servlet.WebMvcTest` | `org.springframework.boot.webmvc.test.autoconfigure.WebMvcTest` (and `AutoConfigureMockMvc` in the same package) |
| Google GenAI props | `spring.ai.google.genai.chat.options.*` | Both `spring.ai.google.genai.chat.*` and `...chat.options.*` exist in 2.0.1 (verified). Prefer the form your project already uses, and be consistent. |
| Chat memory | `MessageWindowChatMemory` and `MessageChatMemoryAdvisor` with builders | Same API (verified). `PromptChatMemoryAdvisor` is not in 2.0.1 `spring-ai-client-chat` (verified absent). |
| Advisors | `CallAdvisor`, `StreamAdvisor`, `BaseAdvisor`, `ChatClientRequest`/`ChatClientResponse` | Same names (verified). Old 1.0-M `AroundAdvisor` / `AdvisedRequest` APIs are gone. |
| Thinking | Provider-specific, limited | `GoogleGenAiChatOptions.includeThoughts/thinkingBudget/thinkingLevel`, with `isThought` metadata per generation (verified) |
| Tool calling | `@Tool`, `ToolCallbacks.from`, `.tools(...)` | Same (`org.springframework.ai.support.ToolCallbacks`, verified). `ToolCallingAdvisor`/`ToolCallAdvisor` exist. |
| Retry | `spring.ai.retry.*` | Same keys (verified), with the defaults max-attempts 10, initial-interval 2000 ms and multiplier 5 |

## Procedure

1. Upgrade Boot to 4.x first and fix compile errors (Jackson 3 imports, starter names, `@MockitoBean`).
2. Change `spring-ai.version` to 2.0.x in the BOM import, and remove every explicit Spring AI artifact version.
3. Replace `.options(x.build())` with `.options(x)`, and the same for `defaultOptions`.
4. Run `scripts/verify-spring-ai.sh props spring.ai` and compare it with your `application.properties`. Remove keys that no longer exist.
5. Run the whole test suite, then the live smoke test.

## Pitfalls

- Mixed BOMs (a 1.1 milestone repository left in the POM).
- Copying `AdvisedRequest`-based custom advisors from 1.0 milestones.
- Assuming a 1.x property still exists. Unknown keys are ignored silently.
