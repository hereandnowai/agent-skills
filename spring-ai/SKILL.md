---
name: spring-ai
description: Build production-grade LLM features in Java with Spring AI 2.0.x on Spring Boot 4 - ChatClient and ChatModel, streaming replies over SSE, multi-turn chat memory (in-memory and JDBC/PostgreSQL), advisors, tools/function calling, structured output, thinking/reasoning output, provider setup for Google GenAI (Gemini, Gemma via AI Studio or Vertex), OpenAI and OpenAI-compatible endpoints, Anthropic and Ollama, error mapping, timeouts, security integration, testing and observability. Use when adding or changing any Spring AI chat endpoint, ChatClient configuration, system prompt, memory, advisor, tool, provider property or Spring AI test; for RAG, document ingestion, chunking, embeddings and vector stores use the companion skill spring-ai-rag.
license: MIT
metadata:
  version: "1.0.0"
  spring-ai: "2.0.x"
  spring-boot: "4.x"
  java: "21+"
---

# Spring AI (core)

A working guide for building chat features with Spring AI 2.0.x on Spring Boot 4.x and Java 21. The signatures in this skill were checked against the Spring AI 2.0.1 jars. Anything marked "(verify with scripts/verify-spring-ai.sh)" was not checked against a jar. Run the script before you rely on it.

Companion skill: `spring-ai-rag` (ETL, chunking, embeddings, vector stores, retrieval advisors, RAG evaluation).

## Golden rules (read before writing code)

1. **Verify, don't guess.** Spring AI changes between minor versions. Before you use a class, builder method or property key you are not sure of, run:
   - `scripts/verify-spring-ai.sh class org.springframework.ai.chat.client.ChatClient` (public API of a class)
   - `scripts/verify-spring-ai.sh props spring.ai.google.genai` (real property keys)
   - `scripts/verify-spring-ai.sh find RetrievalAugmentationAdvisor` (which jar holds it)
   - `scripts/verify-spring-ai.sh cat org/springframework/ai/chat/memory/repository/jdbc/schema-postgresql.sql` (bundled DDL)

   The script lives in this skill's folder. Pass `-p <dir-with-pom.xml>` when the POM is not in the current directory. It reads `~/.m2` only. Run `... resolve` once after you add dependencies.

   If the script is unavailable, read the jar with `javap` or the reference docs for the exact version in the POM. Never invent a property name. An unknown key is silently ignored, so the mistake shows up only at runtime.
2. **Import the BOM and never write a version on a Spring AI artifact.** Import `org.springframework.ai:spring-ai-bom:${spring-ai.version}` once. Never mix 1.x and 2.x artifacts.
3. **Detect the project first.** Read `pom.xml` for the Boot version, Java version, starters, persistence and test setup. Match the existing package layout and code style. Do not upgrade Boot, Java or Spring AI unless the task asks you to.
4. **Secrets stay on the server.** API keys come from the environment or `.env` and are injected into the backend only. Never return them, log them, put them in the frontend, or commit them. `.env` is git-ignored, and `.env.example` holds placeholders.
5. **Keep the layers separate.**
   - Controller: HTTP/SSE only.
   - Service: ChatClient orchestration, memory, and turn rules.
   - Config: beans and properties.
   - Controllers never call `ChatModel` or `ChatClient` directly.
   - The service receives a plain `userId` string and does not import Spring Security.
6. **Model names and tuning live in properties**, not in code (`spring.ai.<provider>.chat.model=...`).
7. **Every provider call has a timeout.** You need all three:
   - an HTTP-level timeout on the provider client
   - a first-token timeout and an overall deadline on the stream
   - a capped retry count (the default `spring.ai.retry.max-attempts` is 10, with backoff starting at 2000 ms and multiplier 5, far too slow for chat)
8. **Map provider failures to fixed, friendly error codes.** Never send provider error text, stack traces or prompts to the client, and never log them.
9. **If thinking/reasoning is enabled, never use `.stream().content()` or `.call().content()`.** Use `.chatResponse()` and route each `Generation` by its `isThought` metadata. Write chat memory yourself, with the answer text only. See `references/reasoning-thinking.md`.
10. **Memory must not record failed turns.** Either write memory only after a turn completes, or snapshot it and restore it on error or cancel. A retry must not duplicate the user message.
11. **Tests are part of the task.** Use a mocked `ChatModel` for unit and slice tests, Testcontainers for the database, and live tests gated on the API key env var. See `references/testing.md`.
12. **Prompts are code.** Keep the system prompt in `src/main/resources/prompts/*.st`. Persona and guardrails belong there, never in the UI.

## Router: task to reference

| Task | Read |
|---|---|
| New project, dependencies, BOM, Boot 4 starters, `.env` loading | `references/setup-and-versions.md` |
| Calling a model: `ChatClient` fluent API, options, system/user messages, `Prompt` | `references/chat-client.md` |
| Streaming replies to a browser over Server-Sent Events | `references/streaming-sse.md` |
| Multi-turn memory, window size, JDBC/PostgreSQL memory, per-user keys, restore on failure | `references/chat-memory.md` |
| Showing model "thinking" separately from the answer (Gemini/Gemma thoughts, tag fallback) | `references/reasoning-thinking.md` |
| Picking or configuring a provider: Google GenAI, OpenAI-compatible, Anthropic, Ollama | `references/providers.md` |
| System prompts, `PromptTemplate`, guardrails, prompt-injection defense | `references/prompts-and-templates.md` |
| Getting a Java record or list back from the model | `references/structured-output.md` |
| Letting the model call Java methods (function calling) | `references/tools.md` |
| Cross-cutting behavior: logging, guardrails, PII redaction, custom advisors, ordering | `references/advisors.md` |
| Timeouts, retries, mapping provider errors to user-safe codes | `references/error-handling-resilience.md` |
| Spring Security, per-user ownership, CSRF with SSE, per-user rate limits | `references/security-integration.md` |
| Metrics, traces, token usage, actuator exposure | `references/observability.md` |
| Unit, slice, Testcontainers and live tests; evaluators | `references/testing.md` |
| Something fails at runtime | `references/troubleshooting.md` |
| Porting 1.0/1.1 code or docs to 2.0 | `references/migration-1x-to-2x.md` |
| RAG, embeddings, vector store, ingestion, chunking | companion skill `spring-ai-rag` |

## Minimal end-to-end streaming chatbot (Boot 4, Spring AI 2.0.x, Google GenAI)

Steps. Each one should compile before you start the next.

1. `pom.xml`: import `spring-ai-bom`, add `spring-ai-starter-model-google-genai`, `spring-boot-starter-webmvc`, `spring-boot-starter-validation`. For tests, add `spring-boot-starter-test`, `spring-boot-starter-webmvc-test` and `reactor-test`.
2. `src/main/resources/application.properties`:
   ```properties
   spring.config.import=optional:file:./.env[.properties],optional:file:../.env[.properties]
   spring.ai.google.genai.api-key=${GOOGLE_API_KEY:}
   spring.ai.google.genai.chat.model=gemini-2.5-flash
   spring.ai.google.genai.chat.temperature=0.3
   spring.ai.google.genai.chat.max-output-tokens=1024
   spring.ai.retry.max-attempts=2
   spring.ai.retry.backoff.initial-interval=500ms
   spring.ai.retry.on-client-errors=false
   spring.mvc.async.request-timeout=75s
   ```
3. `src/main/resources/prompts/system.st`: persona, scope and refusal rules (see `references/prompts-and-templates.md`).
4. Config class. Build the `ChatClient` bean from the auto-configured `ChatClient.Builder`:
   ```java
   package com.example.chat.config;

   import org.springframework.ai.chat.client.ChatClient;
   import org.springframework.ai.chat.client.advisor.MessageChatMemoryAdvisor;
   import org.springframework.ai.chat.memory.ChatMemory;
   import org.springframework.ai.chat.memory.MessageWindowChatMemory;
   import org.springframework.beans.factory.annotation.Value;
   import org.springframework.context.annotation.Bean;
   import org.springframework.context.annotation.Configuration;
   import org.springframework.core.io.Resource;

   @Configuration(proxyBeanMethods = false)
   class ChatConfig {

       @Bean
       ChatMemory chatMemory() {
           return MessageWindowChatMemory.builder().maxMessages(40).build();
       }

       @Bean
       ChatClient chatClient(ChatClient.Builder builder, ChatMemory chatMemory,
                             @Value("classpath:prompts/system.st") Resource systemPrompt) {
           return builder
                   .defaultSystem(systemPrompt)
                   .defaultAdvisors(MessageChatMemoryAdvisor.builder(chatMemory).build())
                   .build();
       }
   }
   ```
5. Service that streams one turn (no thinking enabled here; with thinking, use the recipe in `references/reasoning-thinking.md`):
   ```java
   package com.example.chat;

   import java.time.Duration;
   import org.springframework.ai.chat.client.ChatClient;
   import org.springframework.ai.chat.memory.ChatMemory;
   import org.springframework.stereotype.Service;
   import reactor.core.publisher.Flux;
   import reactor.core.publisher.Mono;

   @Service
   public class ChatService {
       private final ChatClient chatClient;

       public ChatService(ChatClient chatClient) { this.chatClient = chatClient; }

       public Flux<String> stream(String conversationId, String message) {
           return chatClient.prompt()
                   .user(message)
                   .advisors(a -> a.param(ChatMemory.CONVERSATION_ID, conversationId))
                   .stream()
                   .content()
                   .filter(t -> !t.isEmpty())
                   // First-token deadline: only the first element must arrive within 30 s.
                   .timeout(Mono.delay(Duration.ofSeconds(30)), ignored -> Mono.never())
                   // Overall deadline: fail (not silently complete) after 60 s.
                   .takeUntilOther(Mono.delay(Duration.ofSeconds(60))
                           .then(Mono.error(() -> new java.util.concurrent.TimeoutException("reply deadline"))));
       }
   }
   ```
6. Controller that returns `Flux<ServerSentEvent<String>>` with JSON-encoded token data (see `references/streaming-sse.md` for the full controller with `token`/`done`/`error` events).
7. Error mapping: see `references/error-handling-resilience.md`. Provider timeouts: see `references/providers.md` (custom `com.google.genai.Client` bean).
8. Tests: a mocked `ChatModel` streaming test, an SSE controller test and a live smoke test gated on `GOOGLE_API_KEY`. See `references/testing.md`.

## Do / Don't quick list

| Do | Don't |
|---|---|
| Inject `ChatClient.Builder` and build one `ChatClient` bean per persona | `new` a `ChatModel` by hand when a starter exists |
| Put `ChatMemory.CONVERSATION_ID` in `.advisors(a -> a.param(...))` | Rely on a single shared memory key |
| Pass `GoogleGenAiChatOptions.builder()...` (a builder) to `.options(...)` in 2.0 | Pass a built `ChatOptions` to `.options(...)` (1.x style, does not compile in 2.0) |
| Use `.stream().chatResponse()` when you need metadata, thoughts or usage | Use `.content()` with thinking enabled |
| Send each SSE token as a JSON string | Send raw text (a newline in the model output breaks SSE framing) |
| Capture `userId` on the request thread, then pass it as a parameter | Read `SecurityContextHolder` inside a Reactor operator |
| Keep provider error text out of responses and logs | `log.error("...", e)` with the provider exception message |
| Cap retries and set timeouts | Accept the defaults of 10 retries and no HTTP timeout |
| Keep memory schemas under Flyway when the app owns the database | Let `initialize-schema=always` create tables in production |

## Definition of done (check every item before you mark a task complete)

- [ ] `mvn -q -B -DskipTests package` succeeds, and `mvn -q -B test` is green.
- [ ] No secret appears in code, logs, responses, the frontend bundle or git. `.env.example` is updated.
- [ ] Model name and tuning are properties. No hardcoded model IDs.
- [ ] There is an HTTP timeout, a first-token timeout, an overall deadline and capped retries.
- [ ] Provider errors map to fixed codes, and the UI receives only those codes and messages.
- [ ] Memory is keyed correctly (per conversation, and per user when auth exists). Failed or cancelled turns leave memory unchanged.
- [ ] If thinking is enabled: thought text never reaches the answer stream or memory (a test proves it).
- [ ] The controller holds no model logic, and the service holds no Spring Security imports.
- [ ] Tests cover streaming, errors, memory isolation and the new behavior. Live tests skip without a key.
- [ ] Docs (README/CLAUDE.md/PRD) are updated with new properties, commands and contracts.
