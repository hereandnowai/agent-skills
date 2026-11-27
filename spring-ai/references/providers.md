# Providers

Pick one provider starter for chat. If several starters are on the classpath, select the active one with `spring.ai.model.chat=<id>`. The IDs below were checked in the `SpringAIModels` constants for 2.0.1: `google-genai`, `openai`, `openai-sdk`, `azure-openai`, `anthropic` and `ollama`. Set `spring.ai.model.chat=none` to disable chat auto-configuration (verify with scripts/verify-spring-ai.sh). Embeddings use `spring.ai.model.embedding.text=<id>`.

## 1. Google GenAI (Gemini and Gemma): `spring-ai-starter-model-google-genai`

Two backends use the same starter:

| Mode | When it is used | Properties |
|---|---|---|
| Gemini Developer API (AI Studio) | `api-key` set | `spring.ai.google.genai.api-key=${GOOGLE_API_KEY:}` |
| Vertex AI | `project-id` and `location` set, no API key | `spring.ai.google.genai.project-id=...`, `spring.ai.google.genai.location=us-central1`, optional `spring.ai.google.genai.credentials-uri=...` (otherwise Application Default Credentials) |

Chat properties (verified keys under `spring.ai.google.genai.chat.`; `chat.options.` aliases also exist in 2.0.1):

`model`, `temperature`, `max-output-tokens`, `top-p`, `top-k`, `candidate-count`, `stop-sequences`, `frequency-penalty`, `presence-penalty`, `response-mime-type`, `response-schema`, `include-thoughts`, `thinking-budget`, `thinking-level`, `include-extended-usage-metadata`, `google-search-retrieval`, `service-tier`, `labels`, `auto-cache-threshold`, `auto-cache-ttl`, `tool-choice.mode`, `tool-choice.allowed-function-names`

```properties
spring.ai.google.genai.api-key=${GOOGLE_API_KEY:}
spring.ai.google.genai.chat.model=${CHAT_MODEL:gemini-2.5-flash}
spring.ai.google.genai.chat.temperature=0.3
spring.ai.google.genai.chat.max-output-tokens=1024
```

### Timeouts: replace the SDK client bean

The starter exposes no HTTP timeout property. The auto-configured `com.google.genai.Client` bean is `@ConditionalOnMissingBean`, so define your own. The following is verified against `google-genai` 1.65.0 (`Client.Builder`: `apiKey`, `project`, `location`, `credentials`, `httpOptions`, `vertexAI`, `clientOptions`):

```java
package com.example.chat.config;

import com.google.genai.Client;
import com.google.genai.types.HttpOptions;
import com.google.genai.types.HttpRetryOptions;
import java.time.Duration;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;

@Configuration(proxyBeanMethods = false)
class GenAiClientConfig {

    @Bean
    Client googleGenAiClient(ApiKeyStartupCheck key,
                             @Value("${app.provider.timeout:55s}") Duration timeout) {
        return Client.builder()
                .apiKey(key.apiKey())
                .httpOptions(HttpOptions.builder()
                        .timeout(Math.toIntExact(timeout.toMillis()))                 // milliseconds
                        .retryOptions(HttpRetryOptions.builder().attempts(1).build())  // Spring AI retry is the only retry
                        .build())
                .build();
    }
}
```

For Vertex, use `.vertexAI(true).project(projectId).location(location)` instead of `.apiKey(...)`. Verify the credential wiring with scripts/verify-spring-ai.sh.

### Gemma models (for example `gemma-4-26b-a4b-it`) via AI Studio

- They go through the same starter by model name. Treat acceptance as **unverified** until a live smoke test passes for your key.
- Gemma may not support every Gemini feature: system instructions, thinking config, tools, JSON response schema or safety settings. Test each one you rely on with a live test. If a feature is rejected, fall back as follows:
  - system role: prepend the instructions to the first user message
  - thinking: use the tag fallback in reasoning-thinking.md
  - structured output: use format instructions instead of `response-schema`
- Fallback transport: the OpenAI-compatible endpoint of AI Studio through the OpenAI starter (see section 2).

### Errors from this SDK (used in error mapping)

These classes are in `com.google.genai.errors`:

- `ClientException`: 4xx. Use `code()` to get the status, and treat 429 as rate limited.
- `ServerException`: 5xx.
- `GenAiIOException`: transport failures.

## 2. OpenAI and OpenAI-compatible: `spring-ai-starter-model-openai`

```properties
spring.ai.openai.api-key=${OPENAI_API_KEY:}
spring.ai.openai.chat.options.model=gpt-4o-mini
spring.ai.openai.chat.options.temperature=0.3
# OpenAI-compatible servers (vLLM, LM Studio, Groq, OpenRouter, Gemini's OpenAI endpoint):
# spring.ai.openai.base-url=https://generativelanguage.googleapis.com/v1beta/openai
# spring.ai.openai.chat.completions-path=/chat/completions
```

The OpenAI 2.0.x property keys and the completions-path key were not checked against a jar. Run `scripts/verify-spring-ai.sh props spring.ai.openai` before relying on them.

- An `openai-sdk` model ID also exists in 2.0 (the official OpenAI Java SDK integration). Its starter artifactId was not verified (verify with scripts/verify-spring-ai.sh artifacts).
- Errors: Spring AI's HTTP-based clients throw `org.springframework.ai.retry.NonTransientAiException` / `TransientAiException`, often wrapping `WebClientResponseException` / `RestClientResponseException`. Verify for your version and map by status code.

## 3. Anthropic: `spring-ai-starter-model-anthropic`

```properties
spring.ai.anthropic.api-key=${ANTHROPIC_API_KEY:}
spring.ai.anthropic.chat.options.model=claude-sonnet-5-5
spring.ai.anthropic.chat.options.max-tokens=1024
```

Keys and the extended-thinking options were not checked against a jar (verify with scripts/verify-spring-ai.sh props spring.ai.anthropic). Anthropic requires `max-tokens`. Extended-thinking output arrives as separate content; check how 2.0 surfaces it in `AssistantMessage` metadata before building a thinking UI on it.

## 4. Ollama (local models): `spring-ai-starter-model-ollama`

```properties
spring.ai.ollama.base-url=http://localhost:11434
spring.ai.ollama.chat.options.model=llama3.2
spring.ai.ollama.chat.options.temperature=0.3
# spring.ai.ollama.init.pull-model-strategy=when_missing
```

These keys were not checked against a 2.0.x jar (verify with scripts/verify-spring-ai.sh props spring.ai.ollama). Ollama is good for offline tests, and Testcontainers ships an Ollama module.

## 5. Switching providers without code changes

1. Keep business code on `ChatClient` and portable `ChatOptions`. Use provider builders only in config classes.
2. Put the provider starter behind a Maven profile, or include several and select one with `spring.ai.model.chat`.
3. Keep provider-specific options (thinking, safety) in a provider-specific `@Configuration` that is active only for that provider (`@ConditionalOnProperty(name = "spring.ai.model.chat", havingValue = "google-genai")`).

## 6. Retries (all providers)

```properties
# defaults (verified): max-attempts=10, backoff.initial-interval=2000ms, multiplier=5, on-client-errors=false
spring.ai.retry.max-attempts=2
spring.ai.retry.backoff.initial-interval=500ms
spring.ai.retry.backoff.max-interval=2s
spring.ai.retry.on-client-errors=false
# spring.ai.retry.on-http-codes=429,503
# spring.ai.retry.exclude-on-http-codes=400,401,403
```

Use exactly one retry layer. If Spring AI retries, set SDK retries to 1 attempt, and the UI retries only when the user asks.

## Pitfalls

- Setting both `api-key` and Vertex properties, which leaves the backend mode ambiguous. Pick one.
- Leaving the default retry policy in place. Ten attempts with exponential backoff can block a chat turn for minutes.
- Assuming Gemma supports every Gemini option.
- Hardcoding model IDs. Use `${CHAT_MODEL:default}` in properties.
- Logging the full provider exception. The message may echo request details.

## Verify

```bash
scripts/verify-spring-ai.sh props spring.ai.google.genai
scripts/verify-spring-ai.sh props spring.ai.retry
scripts/verify-spring-ai.sh class com.google.genai.types.HttpOptions\$Builder
```

Plus a live smoke test per provider and model, gated on its key env var (see testing.md).
