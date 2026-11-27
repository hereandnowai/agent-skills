# Troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| `cannot find symbol: method options(GoogleGenAiChatOptions)` | 1.x style on 2.0: `.options(...)` takes a `ChatOptions.Builder` | Pass `GoogleGenAiChatOptions.builder()...` without `.build()` |
| `package com.fasterxml.jackson.databind does not exist` | Boot 4 uses Jackson 3 | Import `tools.jackson.databind.ObjectMapper` |
| App starts but the provider says "API key not valid" or the key is blank | `.env` not imported, or the name is wrong | `spring.config.import=optional:file:./.env[.properties],...` and `spring.ai.google.genai.api-key=${GOOGLE_API_KEY:}`, plus a startup check |
| A property has no effect | Wrong key (silently ignored) | `scripts/verify-spring-ai.sh props <prefix>` |
| A chat turn takes minutes and then fails | Default retry (10 attempts, 2 s × 5 backoff) plus no HTTP timeout | Cap `spring.ai.retry.*`, set the SDK client timeout, add stream deadlines |
| Tokens arrive all at once at the end | Proxy or compression buffering, or the client reads `res.text()` | `X-Accel-Buffering: no` or `proxy_buffering off`, exclude SSE from compression, use a body reader |
| Text in the UI loses line breaks or events break | Raw text in `data:` | JSON-encode token payloads |
| 406 Not Acceptable on error responses | `Accept: text/event-stream` with a JSON error body | Set `contentType(APPLICATION_JSON)` explicitly in the exception handler |
| Stream cut at about 30 s | Servlet async timeout | `spring.mvc.async.request-timeout` greater than the reply deadline |
| Thought text shows up inside the answer | `.content()` with `includeThoughts=true` | `.chatResponse()` and route by `isThought` metadata |
| Answer fragments missing with thinking on | `.content()` reads only `getResult()` | Iterate `getResults()` |
| Model "remembers" its own reasoning, or prompts grow fast | `MessageChatMemoryAdvisor` saved thought generations | Remove the advisor and write memory manually with the answer only |
| Retry produces duplicate user messages in history | Memory written before a failure | Write on success only, or snapshot and restore |
| Two users see each other's history | Memory key lacks the user dimension, or no ownership check | UUID conversation IDs plus an ownership table (404 for others) |
| `value too long for type character varying(36)` | Composite memory key in `SPRING_AI_CHAT_MEMORY.conversation_id` | Use the UUID only; enforce ownership separately |
| Table `SPRING_AI_CHAT_MEMORY` already exists, or a Flyway checksum mismatch | Both Spring AI init and Flyway create it | `spring.ai.chat.memory.repository.jdbc.initialize-schema=never` |
| Flyway does not run on Boot 4 | Only `flyway-core` on the classpath | Add `spring-boot-starter-flyway` and `flyway-database-postgresql` |
| `ThinkingLevel.X is not supported for model` | Level used on a model that needs a budget | Use `thinking-budget` or remove thinking config |
| 400 from provider with Gemma | Unsupported feature (system instruction, thinking, tools, schema) | Live-test each feature and fall back (providers.md) |
| `SecurityContext` is null in the stream | Read inside a Reactor operator | Capture the user ID in the controller before returning the `Flux` |
| 403 on `POST /api/chat` after adding Security | Missing CSRF header | Send `X-XSRF-TOKEN` from the `XSRF-TOKEN` cookie |
| Generated security password in logs | Default `UserDetailsService` | Define your own user service or exclude the auto-configuration |
| Testcontainers: "Could not find a valid Docker environment" | Docker not running | Start Docker. Live and container tests document this. |
| `NoSuchBeanDefinitionException: ChatClient.Builder` | No chat model starter, or `spring.ai.model.chat=none` | Add a provider starter and select it |
| Two `ChatModel` beans conflict | Multiple provider starters | `spring.ai.model.chat=<id>`, or `@Qualifier` on the injection point |
| Literal `{` in a prompt causes a template error | StringTemplate rendering | Escape it, change delimiters, or pass the text as a variable value |

## Debug checklist

1. Reproduce with `curl -N` to separate backend from frontend problems.
2. Temporarily set `logging.level.org.springframework.ai=DEBUG` on a dev machine only. Never commit it.
3. Inspect the real API with `scripts/verify-spring-ai.sh class <fqcn>`.
4. Check `mvn -B dependency:tree | grep spring-ai`. All artifacts must have the same version.
5. Run the narrowest failing test: `mvn -B test -Dtest=ClassName#method`.
