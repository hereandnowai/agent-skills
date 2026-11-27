# Advisors

Advisors are interceptors around a `ChatClient` call. They can change the request (add history, RAG context or guardrails) and inspect or replace the response.

## 1. Interfaces (2.0.1, verified)

| Interface | Methods |
|---|---|
| `Advisor` (extends `Ordered`) | `getName()`. The constant `DEFAULT_CHAT_MEMORY_PRECEDENCE_ORDER = Ordered.HIGHEST_PRECEDENCE + 200` (-2147483448). |
| `CallAdvisor` | `ChatClientResponse adviseCall(ChatClientRequest, CallAdvisorChain)` |
| `StreamAdvisor` | `Flux<ChatClientResponse> adviseStream(ChatClientRequest, StreamAdvisorChain)` |
| `BaseAdvisor` (both) | Implement `before(ChatClientRequest, AdvisorChain)` and `after(ChatClientResponse, AdvisorChain)`. Default `adviseCall`/`adviseStream` call them. `getScheduler()` defaults to `DEFAULT_SCHEDULER`. |

Request and response carriers:

- `ChatClientRequest(Prompt prompt, Map<String,Object> context)` has `mutate()`.
- `ChatClientResponse(ChatResponse chatResponse, Map<String,Object> context)` has `mutate()`.

These are all in `org.springframework.ai.chat.client` and `...chat.client.advisor.api`.

## 2. Built-in advisors (2.0.1)

| Advisor | Package | Use |
|---|---|---|
| `MessageChatMemoryAdvisor` | `chat.client.advisor` | History in, turn out (see chat-memory.md) |
| `SimpleLoggerAdvisor` | `chat.client.advisor` | Debug logging at DEBUG level of its logger. `builder().requestToString(..).responseToString(..).order(..)` |
| `SafeGuardAdvisor` | `chat.client.advisor` | Blocks sensitive words. `builder().sensitiveWords(..).failureResponse(..).order(..)` |
| `StructuredOutputValidationAdvisor` | `chat.client.advisor` | Schema validation with retry |
| `ToolCallingAdvisor` (and its subclass `ToolCallAdvisor`) | `chat.client.advisor` | The tool-call loop as an advisor, with a static `builder()` (verified). Builder options were not checked against a jar (verify with scripts/verify-spring-ai.sh class). |
| `QuestionAnswerAdvisor` | `chat.client.advisor.vectorstore` (`spring-ai-vector-store-advisor`) | Simple RAG |
| `VectorStoreChatMemoryAdvisor` | same | Semantic memory |
| `RetrievalAugmentationAdvisor` | `rag.advisor` (`spring-ai-rag`) | Modular RAG (see spring-ai-rag) |

## 3. Ordering

- Lower `getOrder()` runs earlier on the request path and later on the response path, like nested interceptors.
- Typical order:
  1. guardrail / safeguard (`HIGHEST_PRECEDENCE`)
  2. memory (`DEFAULT_CHAT_MEMORY_PRECEDENCE_ORDER`)
  3. RAG (default 0)
  4. logging (`LOWEST_PRECEDENCE - 1`), last before the model, so it logs the final prompt
- Memory before RAG means the RAG query transformers can see the history.

## 4. Custom advisor: redact PII before the model sees it

```java
package com.example.chat.advisor;

import java.util.regex.Pattern;
import org.springframework.ai.chat.client.ChatClientRequest;
import org.springframework.ai.chat.client.ChatClientResponse;
import org.springframework.ai.chat.client.advisor.api.AdvisorChain;
import org.springframework.ai.chat.client.advisor.api.BaseAdvisor;
import org.springframework.core.Ordered;

public final class PiiRedactionAdvisor implements BaseAdvisor {

    private static final Pattern EMAIL = Pattern.compile("[\\w.+-]+@[\\w-]+\\.[\\w.]+");
    private static final Pattern API_KEY = Pattern.compile("\\b(sk|key|AIza)[A-Za-z0-9_\\-]{16,}\\b");

    @Override
    public ChatClientRequest before(ChatClientRequest request, AdvisorChain chain) {
        return request.mutate()
                .prompt(request.prompt().augmentUserMessage(u -> u.mutate()
                        .text(redact(u.getText()))
                        .build()))
                .build();
    }

    @Override
    public ChatClientResponse after(ChatClientResponse response, AdvisorChain chain) {
        return response;
    }

    @Override
    public int getOrder() { return Ordered.HIGHEST_PRECEDENCE + 100; }

    private static String redact(String text) {
        String t = EMAIL.matcher(text).replaceAll("[email]");
        return API_KEY.matcher(t).replaceAll("[secret]");
    }
}
```

These methods are verified: `Prompt.augmentUserMessage(Function<UserMessage,UserMessage>)`, `UserMessage.mutate()`, and `ChatClientRequest.Builder` with `prompt(Prompt)`, `context(Map)`, `context(String, Object)` and `build()`. `UserMessage.mutate()` returns a `UserMessage.Builder` with `text(..)`, `media(..)`, `metadata(..)` and `build()`.

## 5. Passing data between advisors and the caller

- In: `.advisors(a -> a.param("key", value))` puts values into `ChatClientRequest.context()`.
- Out: read `ChatClientResponse.context()` through `.stream().chatClientResponse()` or `.call().chatClientResponse()`. This is how RAG documents (`"rag_document_context"`) reach the controller for citations.

## 6. Streaming caveats

- `BaseAdvisor.after(...)` in streaming mode runs on aggregated or per-chunk responses, depending on the advisor. Built-in memory aggregation uses `getResult()` only (see reasoning-thinking.md).
- An advisor's blocking work (a JDBC or vector store call) runs on `getScheduler()`. Keep the default bounded-elastic scheduler for blocking I/O.

## Pitfalls

- Two advisors with the same order, which gives nondeterministic ordering.
- Logging advisors at INFO in production, which leaks prompts and PII. Keep `SimpleLoggerAdvisor` at DEBUG and disable it in prod.
- Mutating shared state inside an advisor. Advisors are singletons, so keep per-request state in the context.

## Verify

```bash
scripts/verify-spring-ai.sh class org.springframework.ai.chat.client.advisor.api.BaseAdvisor
scripts/verify-spring-ai.sh class 'org.springframework.ai.chat.client.ChatClientRequest$Builder'
```

Unit test: build a `ChatClient` over a mocked `ChatModel`, capture the `Prompt` the model received, and assert the redaction.
