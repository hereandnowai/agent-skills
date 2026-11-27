# ChatClient

`ChatClient` is the fluent, high-level API on top of `ChatModel`. Use it for almost everything. Drop to `ChatModel` only for low-level tests or provider-specific work.

## 1. Core types (Spring AI 2.0.1, verified)

| Type | Package | Role |
|---|---|---|
| `ChatModel` | `org.springframework.ai.chat.model` | Provider interface. `call(Prompt)` returns `ChatResponse`. `stream(Prompt)` returns `Flux<ChatResponse>`. |
| `ChatClient` | `org.springframework.ai.chat.client` | Fluent API. `prompt()`, `prompt(String)`, `prompt(Prompt)`, `mutate()`. |
| `ChatClient.Builder` | same | Auto-configured, prototype-scoped. `defaultSystem`, `defaultUser`, `defaultOptions(ChatOptions.Builder)`, `defaultAdvisors`, `defaultTools`, `defaultToolCallbacks`, `defaultToolContext`, `defaultTemplateRenderer`. |
| `Prompt` | `org.springframework.ai.chat.prompt` | A list of `Message`s plus optional `ChatOptions`. |
| `ChatResponse` | `org.springframework.ai.chat.model` | `getResults()` returns `List<Generation>`. `getResult()` returns the first generation. `getMetadata()` returns `ChatResponseMetadata` (id, model, usage, rate limit). |
| `Generation` | same | `getOutput()` returns `AssistantMessage`. `getMetadata()` returns `ChatGenerationMetadata` (finish reason). |
| `AssistantMessage` | `org.springframework.ai.chat.messages` | `getText()`, `getMetadata()`, `getToolCalls()`. `AssistantMessage.builder().content(..).properties(..).build()`. |
| `UserMessage`, `SystemMessage` | same | `new UserMessage(text)`, `UserMessage.builder().text(..).media(..).metadata(..).build()`. |
| `ChatClientResponse` | `org.springframework.ai.chat.client` | `chatResponse()` plus the advisor `context()` map. RAG documents are stored there. |

## 2. Building the bean

```java
package com.example.chat.config;

import org.springframework.ai.chat.client.ChatClient;
import org.springframework.ai.chat.client.advisor.SimpleLoggerAdvisor;
import org.springframework.ai.google.genai.GoogleGenAiChatOptions;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.core.io.Resource;

@Configuration(proxyBeanMethods = false)
class ChatClientConfig {

    @Bean
    ChatClient supportChatClient(ChatClient.Builder builder,
                                 @Value("classpath:prompts/system.st") Resource systemPrompt) {
        return builder
                .defaultSystem(systemPrompt)
                // 2.0: defaultOptions takes a ChatOptions.Builder, not a built ChatOptions.
                .defaultOptions(GoogleGenAiChatOptions.builder().temperature(0.3))
                .build();
    }
}
```

Several personas or models: inject `ChatClient.Builder` into each `@Bean` method. The builder is a prototype, so each call gets a fresh builder. Alternatively, call `chatClient.mutate()` to derive a variant from an existing client.

## 3. The request spec (all methods verified on `ChatClient.ChatClientRequestSpec`)

```java
chatClient.prompt()
    .system("Extra system text for this call")          // or .system(Resource) / .system(s -> s.text(..).param(..))
    .user("How do I set a timeout?")                       // or .user(u -> u.text("Hi {name}").param("name", n))
    .messages(history)                                     // List<Message>, prior turns you load yourself
    .options(GoogleGenAiChatOptions.builder().maxOutputTokens(512)) // a builder
    .advisors(a -> a.param(ChatMemory.CONVERSATION_ID, conversationId))
    .advisors(myAdvisor)                                   // Advisor... or List<Advisor>
    .tools(new WeatherTools())                             // @Tool-annotated objects
    .toolContext(Map.of("userId", userId))
    .call()   // or .stream()
    .content();
```

Responses:

| Call | Methods |
|---|---|
| `.call()` | `content()` returns `String`. `chatResponse()` returns `ChatResponse`. `chatClientResponse()` returns `ChatClientResponse`. `entity(Class<T>)`, `entity(ParameterizedTypeReference<T>)`, `entity(StructuredOutputConverter<T>)`. `responseEntity(...)` returns `ResponseEntity<ChatResponse, T>`. |
| `.stream()` | `content()` returns `Flux<String>`. `chatResponse()` returns `Flux<ChatResponse>`. `chatClientResponse()` returns `Flux<ChatClientResponse>`. |

Which one to use:

- **Plain text, no thinking, no metadata needed:** `content()`.
- **Need token usage, finish reason, thoughts, or more than one generation:** `chatResponse()`.
- **Need advisor context (for example RAG documents under `RetrievalAugmentationAdvisor.DOCUMENT_CONTEXT`, value `"rag_document_context"`):** `chatClientResponse()`.

## 4. Option precedence

- With `ChatClient`, options passed per request are merged on top of `defaultOptions`, which are merged on top of the properties (`spring.ai.<provider>.chat.*`).
- With raw `ChatModel.call(new Prompt(messages, options))`, the prompt options are merged with the model defaults. Pass `null` options to use the defaults (verify for your provider).
- Portable options are on `ChatOptions.builder()`: `model`, `temperature`, `maxTokens`, `topP`, `topK`, `stopSequences`, `frequencyPenalty`, `presencePenalty`. Provider-specific ones (thinking, safety settings, response schema) need the provider builder, for example `GoogleGenAiChatOptions.builder()`.

## 5. Using ChatModel directly (tests, batch jobs)

```java
Prompt prompt = new Prompt(List.of(new SystemMessage(system), new UserMessage(question)));
ChatResponse response = chatModel.call(prompt);
String text = response.getResult().getOutput().getText();
Integer total = response.getMetadata().getUsage().getTotalTokens();
```

## 6. Message history you manage yourself

```java
List<Message> history = chatMemory.get(conversationId);   // previous turns
String answer = chatClient.prompt()
        .messages(history)
        .user(question)
        .call()
        .content();
chatMemory.add(conversationId, List.of(new UserMessage(question), new AssistantMessage(answer)));
```

Use this pattern instead of `MessageChatMemoryAdvisor` when you need full control over what is written. Examples: answer only (no thoughts), only on success, or with extra metadata.

## Pitfalls

- `.options(ChatOptions)` with a built object compiles only on 1.x. In 2.0, pass the builder.
- Calling `.content()` when the provider returns several generations per chunk (thought parts, candidates). It reads `getResult()` only, the first generation.
- Building `ChatClient` inside a request handler. Build it once, as a bean.
- Putting user-controlled text into `.system(...)`. User text goes in `.user(...)` only.
- Template braces: `.user("Explain {topic}")` is rendered as a template. Literal braces (JSON examples) need escaping, or pass the text through `UserMessage` in `.messages(...)` (verify the renderer behavior for your version).

## Verify

```bash
scripts/verify-spring-ai.sh class 'org.springframework.ai.chat.client.ChatClient$ChatClientRequestSpec'
scripts/verify-spring-ai.sh class 'org.springframework.ai.chat.client.ChatClient$StreamResponseSpec'
scripts/verify-spring-ai.sh class 'org.springframework.ai.chat.client.ChatClient$Builder'
```
