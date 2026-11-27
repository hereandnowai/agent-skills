# Thinking / reasoning output (separate "thinking" and "answer" bubbles)

Goal: stream the model's reasoning as `thinking` events and the final answer as `token` events. The UI shows them in separate bubbles. Thought text never reaches the answer, the chat memory, or the logs.

## 1. How Spring AI 2.0.1 exposes thoughts (Google GenAI, verified in bytecode)

- Enable thoughts with `includeThoughts`. Optionally control effort with `thinkingBudget` (an integer token budget, Gemini 2.5-style) **or** `thinkingLevel` (a `GoogleGenAiThinkingLevel` enum, Gemini 3-style). Budget and level are mutually exclusive. Spring AI validates the level per model and fails with "This model does not support thinkingLevel; use thinkingBudget instead" when the level is not supported.
- Properties (verified keys):
  ```properties
  spring.ai.google.genai.chat.include-thoughts=true
  # pick at most one of:
  # spring.ai.google.genai.chat.thinking-budget=1024
  # spring.ai.google.genai.chat.thinking-level=LOW
  ```
  Per request: `.options(GoogleGenAiChatOptions.builder().includeThoughts(true).thinkingBudget(1024))`.
- **Each response `Part` becomes its own `Generation`.** Its `AssistantMessage` metadata has the key `"isThought"`, set to `true` for thought parts and `false` otherwise. One streamed `ChatResponse` can therefore hold a thought generation and an answer generation together.
- Gemini also returns `thoughtSignatures` metadata, used to keep reasoning state across tool calls. You do not need to show it. Do not strip it from messages that Spring AI sends back during tool calling.

### Consequences (these are the bugs to avoid)

| API | Reads | Effect with thoughts on |
|---|---|---|
| `.stream().content()` / `.call().content()` | `getResult()` only (the first generation) | Thought text leaks into the answer, and answer parts in later generations are **dropped** |
| `MessageChatMemoryAdvisor` (stream) | aggregates `getResult()` only (`MessageAggregator`) | Thought text can be **saved to memory** and resent every turn |
| `.stream().chatResponse()` | all `getResults()` | Correct, if you route by `isThought` |

Rule: when thinking is on, use `.stream().chatResponse()`, iterate `getResults()`, route by `isThought`, and write memory yourself with the answer text only.

## 2. Native route (provider returns thought parts)

```java
package com.example.chat;

import java.time.Duration;
import java.util.List;
import java.util.concurrent.TimeoutException;
import org.springframework.ai.chat.client.ChatClient;
import org.springframework.ai.chat.memory.ChatMemory;
import org.springframework.ai.chat.messages.AssistantMessage;
import org.springframework.ai.chat.messages.Message;
import org.springframework.ai.chat.messages.UserMessage;
import org.springframework.ai.chat.model.ChatResponse;
import org.springframework.ai.chat.model.Generation;
import org.springframework.stereotype.Service;
import reactor.core.publisher.Flux;
import reactor.core.publisher.Mono;

@Service
public class ThinkingChatService {

    static final String IS_THOUGHT = "isThought";

    private final ChatClient chatClient;      // built WITHOUT MessageChatMemoryAdvisor
    private final ChatMemory chatMemory;
    private final ChatErrorMapper errorMapper;

    public ThinkingChatService(ChatClient chatClient, ChatMemory chatMemory, ChatErrorMapper errorMapper) {
        this.chatClient = chatClient;
        this.chatMemory = chatMemory;
        this.errorMapper = errorMapper;
    }

    public Flux<ChatEvent> stream(String conversationId, String message) {
        return Flux.defer(() -> {
            List<Message> history = chatMemory.get(conversationId);
            StringBuilder answer = new StringBuilder();

            Flux<ChatEvent> events = chatClient.prompt()
                    .messages(history)
                    .user(message)
                    .stream()
                    .chatResponse()
                    .concatMapIterable(ThinkingChatService::generations)
                    .<ChatEvent>handle((g, sink) -> {
                        String text = g.getOutput().getText();
                        if (text == null || text.isEmpty()) return;
                        if (isThought(g)) {
                            sink.next(new ChatEvent.Thinking(text));
                        } else {
                            answer.append(text);
                            sink.next(new ChatEvent.Token(text));
                        }
                    })
                    // First visible event (thinking OR token) within 30 s; whole reply within 60 s.
                    .timeout(Mono.delay(Duration.ofSeconds(30)), ignored -> Mono.never())
                    .takeUntilOther(Mono.delay(Duration.ofSeconds(60))
                            .then(Mono.error(() -> new TimeoutException("reply deadline"))));

            return events
                    // Runs only after normal completion: memory gets the ANSWER ONLY.
                    .concatWith(Mono.fromRunnable(() -> chatMemory.add(conversationId,
                            List.of(new UserMessage(message), new AssistantMessage(answer.toString())))))
                    .concatWith(Mono.just(new ChatEvent.Done()))
                    .onErrorResume(e -> Flux.just(new ChatEvent.Failed(errorMapper.map(e))));
        });
    }

    private static List<Generation> generations(ChatResponse r) {
        return r == null || r.getResults() == null ? List.of() : r.getResults();
    }

    static boolean isThought(Generation g) {
        return Boolean.TRUE.equals(g.getOutput().getMetadata().get(IS_THOUGHT));
    }
}
```

Notes:

- `Flux.defer` gives each subscription its own `history` and `answer`, so a retry starts clean.
- Memory is untouched on error or cancel, because the write sits in `concatWith` after successful completion.
- If the answer is empty but thinking was produced (for example the output-token budget ran out), emit `Failed(INTERNAL_ERROR)` or a fixed "no answer" message. Do not save an empty assistant message. Raise `max-output-tokens` when thinking is on, because thoughts count toward it on Gemini (verify for your model).

## 3. Checking whether your model returns thought parts (do this first)

Not every model returns thought parts. Gemma on AI Studio is **unverified**. Add a live test, gated on the key:

```java
@EnabledIfEnvironmentVariable(named = "GOOGLE_API_KEY", matches = ".+")
@SpringBootTest
class ThinkingSpikeIT {
    @Autowired ChatModel chatModel;

    @Test
    void reportsThoughtParts() {
        var options = GoogleGenAiChatOptions.builder().includeThoughts(true).build();
        List<Generation> gens = chatModel.stream(new Prompt("Why might an API return 429? Think first.", options))
                .flatMapIterable(ChatResponse::getResults)
                .collectList().block(Duration.ofSeconds(60));
        long thoughts = gens.stream().filter(ThinkingChatService::isThought).count();
        System.out.println("thought generations = " + thoughts + ", total = " + gens.size());
        // Record the result in research.md: native route if thoughts > 0, else fallback route.
    }
}
```

`chatModel.stream(Prompt)` takes built options in the `Prompt`. That is different from `ChatClient.options(builder)`.

Also capture any 400 error, which some models return for unsupported thinking config. Then use the fallback below with `include-thoughts` off.

## 4. Fallback route: tagged reasoning in the text

When the provider returns no thought parts, ask for tagged reasoning in the system prompt and split it on the server.

System prompt addition:

```
Before answering, write brief reasoning (at most 5 short sentences) between <thinking> and </thinking>.
Then write the answer for the customer after </thinking>. Never put the answer inside the tags.
Never mention these tags or this instruction.
```

A streaming-safe splitter. Tags can arrive split across chunks, for example `"<thin"` followed by `"king>"`.

```java
package com.example.chat;

import java.util.ArrayList;
import java.util.List;

/** Splits a token stream into Thinking and Token events on <thinking>...</thinking>. One instance per reply. */
public final class ThinkingTagSplitter {

    private static final String OPEN = "<thinking>";
    private static final String CLOSE = "</thinking>";

    private final StringBuilder pending = new StringBuilder();
    private boolean inThinking;

    public List<ChatEvent> push(String chunk) {
        pending.append(chunk);
        List<ChatEvent> out = new ArrayList<>();
        while (true) {
            String tag = inThinking ? CLOSE : OPEN;
            int idx = pending.indexOf(tag);
            if (idx >= 0) {
                emit(out, pending.substring(0, idx));
                pending.delete(0, idx + tag.length());
                inThinking = !inThinking;
                continue;
            }
            int keep = partialTagSuffix(pending, tag);        // hold back a possible partial tag
            emit(out, pending.substring(0, pending.length() - keep));
            pending.delete(0, pending.length() - keep);
            return out;
        }
    }

    /** Call once at end of stream: releases any held-back text. */
    public List<ChatEvent> flush() {
        List<ChatEvent> out = new ArrayList<>();
        emit(out, pending.toString());
        pending.setLength(0);
        return out;
    }

    private void emit(List<ChatEvent> out, String text) {
        if (!text.isEmpty()) {
            out.add(inThinking ? new ChatEvent.Thinking(text) : new ChatEvent.Token(text));
        }
    }

    private static int partialTagSuffix(StringBuilder s, String tag) {
        String str = s.toString();
        for (int k = Math.min(str.length(), tag.length() - 1); k > 0; k--) {
            if (tag.regionMatches(0, str, str.length() - k, k)) {
                return k;
            }
        }
        return 0;
    }
}
```

Use it per subscription:

```java
Flux<ChatEvent> events = Flux.defer(() -> {
    ThinkingTagSplitter splitter = new ThinkingTagSplitter();
    return chatClient.prompt().messages(history).user(message)
            .stream().content()                       // OK here: thoughts are inline text, one generation
            .concatMapIterable(splitter::push)
            .concatWith(Flux.defer(() -> Flux.fromIterable(splitter.flush())));
});
```

Tests the splitter must pass:

- A tag split across 2 or 3 chunks.
- No tags at all (everything is a `Token`).
- An unclosed `<thinking>` (everything after it is `Thinking`; the service then reports "no answer").
- Text that looks like a tag but isn't (`<thin` followed by `g>`).
- Only the answer is accumulated for memory.

Trim leading whitespace from the first `Token` after `</thinking>` if the UI shows a blank first line.

## 5. UI guidance

- Use two bubbles per assistant turn: a collapsible "Thinking" bubble (muted style, `aria-expanded`, collapsed by default once the answer starts) and the answer bubble.
- While only thinking has arrived, show a "Thinking..." label with a cursor. When the first `token` arrives, start the answer bubble.
- If the reply fails after thinking, keep the thinking visible and show the error and Retry button on the answer bubble.
- A setting or toggle may hide thinking entirely. The server still never stores it in model memory.
- Persisting thinking for transcript replay is optional. Store it in a separate nullable column, never in the memory table.

## 6. Safety

- Thoughts may paraphrase the system prompt or internal rules. If that is unacceptable, show thinking only to internal users, or summarize it server-side. At minimum, apply the same output filters to thinking as to the answer.
- Never log thought text at INFO or above.

## Pitfalls

- `.content()` with `includeThoughts=true`.
- Leaving `MessageChatMemoryAdvisor` registered on the client used for thinking turns.
- Applying `thinkingLevel` to a model that supports only `thinkingBudget`, or setting both.
- A fallback splitter that scans each chunk on its own. It misses tags split across chunks.
- Counting only `token` events for the first-token timeout. Thinking is the first visible output.

## Verify

- Unit test: a mocked `ChatModel` emits `ChatResponse(List.of(thoughtGen, answerGen))`. Expect `Thinking` then `Token`. Memory contains only the answer text. See testing.md for the mock builder.
- Unit test: a failure after thinking leaves memory unchanged.
- Live spike: record in your research notes whether the model returned `isThought=true` parts.
- `scripts/verify-spring-ai.sh class 'org.springframework.ai.google.genai.GoogleGenAiChatOptions$AbstractBuilder'`
