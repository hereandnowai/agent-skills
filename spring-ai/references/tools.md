# Tools (function calling)

Tools let the model call your Java methods: lookups, calculators, status checks. Spring AI runs the tool-call loop for you.

## 1. Declaring tools (verified annotations)

`org.springframework.ai.tool.annotation.Tool` has the attributes `name`, `description`, `returnDirect` and `resultConverter`. `@ToolParam` has `description` and `required`.

```java
package com.example.chat.tools;

import org.springframework.ai.chat.model.ToolContext;
import org.springframework.ai.tool.annotation.Tool;
import org.springframework.ai.tool.annotation.ToolParam;
import org.springframework.stereotype.Component;

@Component
public class StatusTools {

    private final StatusClient statusClient;   // your own read-only client

    public StatusTools(StatusClient statusClient) { this.statusClient = statusClient; }

    @Tool(name = "get_service_status",
          description = "Current public status of an API region. Use when the user reports outages or errors.")
    public ServiceStatus getServiceStatus(
            @ToolParam(description = "Region code, for example us-east or eu-west") String region,
            ToolContext context) {
        String userId = (String) context.getContext().get("userId");   // never from the model
        return statusClient.status(region, userId);
    }

    public record ServiceStatus(String region, String state, String updatedAt) {}
}
```

- The description is the prompt for the tool. Say what the tool does, when to use it and when not to.
- Return small records. They are serialized to JSON and sent back to the model.
- A `ToolContext` parameter is injected by Spring AI and not shown to the model (verified class: `org.springframework.ai.chat.model.ToolContext`, `getContext()`).

## 2. Registering tools

Per request:

```java
chatClient.prompt()
        .user(message)
        .tools(statusTools)                                  // @Tool objects
        .toolContext(Map.of("userId", userId))               // server-side values only
        .call().content();
```

By default on the client:

```java
builder.defaultTools(statusTools).defaultToolContext(Map.of("tenant", "public"));
```

Lower level:

- `ToolCallback[] callbacks = ToolCallbacks.from(statusTools);` (class `org.springframework.ai.support.ToolCallbacks`, verified)
- Then `.toolCallbacks(callbacks)`.
- `MethodToolCallbackProvider` (`org.springframework.ai.tool.method`) exposes beans as tool providers.

Disable automatic tool calling globally with `spring.ai.chat.client.tool-calling.enabled=false` (verified key). Use this when you run the loop yourself, for example with `ToolCallingManager`.

## 3. returnDirect

`@Tool(returnDirect = true)` returns the tool result straight to the caller, with no second model pass. Use it for "fetch this record" tools where the model adds nothing.

## 4. Safety rules (mandatory)

1. Tools are **read-only** unless the feature explicitly requires writes. Write tools need confirmation flows and audit logs.
2. **Never trust tool arguments for authorization.** Take the user's identity from `ToolContext`, which your server sets, never from a model-provided parameter.
3. Validate every argument: enums, lengths, formats. The model can be prompt-injected into passing anything.
4. Set timeouts on downstream calls inside tools, and return a short error record instead of throwing raw exceptions.
5. Do not expose secrets or internal URLs in tool results. Results go to the model and may be repeated to the user.
6. Limit the tool set per request to what the feature needs. Fewer tools means better selection by small models.
7. Gemma and other small models may not support tools reliably. Test with a live IT before you depend on it.

## 5. Tools and streaming

Tool calls also work with `.stream()`. Spring AI resolves the tool calls, then streams the final answer. Thought signatures (Gemini) are carried in message metadata across tool rounds, so don't rebuild messages by hand between rounds.

## Pitfalls

- Vague tool descriptions, which make the model call the wrong tool or no tool.
- Returning huge objects, which burns tokens and slows the first token.
- Reading `SecurityContextHolder` inside a tool. It may run on another thread. Use `ToolContext`.
- Leaving `spring.ai.chat.client.tool-calling.enabled=true` while running your own loop, so tools are called twice.

## Verify

- Unit test: call the tool method directly with a fake `ToolContext`.
- Integration: a mocked `ChatModel` returning an `AssistantMessage` with `toolCalls(...)`, then the final text. Assert that the tool ran once with the server-side userId.
- `scripts/verify-spring-ai.sh class org.springframework.ai.tool.annotation.Tool`
