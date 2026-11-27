# Citations with streaming (SSE)

## Where the retrieved documents are

- `RetrievalAugmentationAdvisor` puts the documents it used into the `ChatClientResponse` context under `RetrievalAugmentationAdvisor.DOCUMENT_CONTEXT`, value `"rag_document_context"` (verified constant).
- `QuestionAnswerAdvisor` uses `QuestionAnswerAdvisor.RETRIEVED_DOCUMENTS`, value `"qa_retrieved_documents"` (verified constant).
- `ChatClientResponse` has `chatResponse()` and `context()` (verified). With streaming, use `.stream().chatClientResponse()` (verified) to get `Flux<ChatClientResponse>`; `.content()` drops the context.

The context is attached to the streamed responses after the advisor runs `after(...)`; for streaming, it is typically present on every element or only on some (verify in a test: log `context().keySet()` per element once). Read it defensively: take the first element whose context contains the key.

## Emit one `sources` event per answer

```java
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.atomic.AtomicBoolean;
import org.springframework.ai.chat.client.ChatClient;
import org.springframework.ai.chat.client.ChatClientResponse;
import org.springframework.ai.document.Document;
import org.springframework.ai.rag.advisor.RetrievalAugmentationAdvisor;
import reactor.core.publisher.Flux;

public sealed interface AnswerEvent {
    record Token(String text) implements AnswerEvent {}
    record Sources(List<SourceRef> sources) implements AnswerEvent {}
    record Done() implements AnswerEvent {}
}

public record SourceRef(String source, String title, String section, String url) {}

Flux<AnswerEvent> answer(ChatClient chatClient, String message) {
    AtomicBoolean sourcesSent = new AtomicBoolean(false);
    return chatClient.prompt()
            .user(message)
            .stream()
            .chatClientResponse()
            .concatMap(response -> {
                List<AnswerEvent> out = new ArrayList<>(2);
                if (!sourcesSent.get()) {
                    List<SourceRef> refs = sourcesFrom(response);
                    if (!refs.isEmpty() && sourcesSent.compareAndSet(false, true)) {
                        out.add(new AnswerEvent.Sources(refs));
                    }
                }
                String text = textOf(response);
                if (text != null && !text.isEmpty()) {
                    out.add(new AnswerEvent.Token(text));
                }
                return Flux.fromIterable(out);
            })
            .concatWith(Flux.just(new AnswerEvent.Done()));
}

@SuppressWarnings("unchecked")
static List<SourceRef> sourcesFrom(ChatClientResponse response) {
    Object raw = response.context().get(RetrievalAugmentationAdvisor.DOCUMENT_CONTEXT);
    if (!(raw instanceof List<?> list)) return List.of();
    Map<String, SourceRef> bySource = new LinkedHashMap<>();
    for (Object o : list) {
        if (o instanceof Document d) {
            Map<String, Object> md = d.getMetadata();
            String source = String.valueOf(md.getOrDefault("source", "unknown"));
            bySource.putIfAbsent(source, new SourceRef(source,
                    str(md.get("title")), str(md.get("section")), str(md.get("url"))));
        }
    }
    return List.copyOf(bySource.values());
}

static String textOf(ChatClientResponse response) {
    var chat = response.chatResponse();
    if (chat == null || chat.getResult() == null || chat.getResult().getOutput() == null) return null;
    return chat.getResult().getOutput().getText();
}

static String str(Object o) { return o == null ? null : o.toString(); }
```
Notes:
- If your chat model streams "thought" parts as separate generations (Gemini thinking), do not use `getResult()` blindly; iterate `getResults()` and skip generations whose metadata marks them as thoughts. The companion `spring-ai` skill covers this.
- Send `sources` before the first token if possible (the documents are known before generation). If the context only appears on a later element, sending it mid-stream is fine; the UI should render it under the answer regardless of arrival order.
- Deduplicate by `source` (several chunks of one page are one citation). Keep the best `section` if you prefer.

## SSE encoding (Spring MVC)

```java
import org.springframework.http.codec.ServerSentEvent;

ServerSentEvent<String> toSse(AnswerEvent event, tools.jackson.databind.ObjectMapper json) {
    return switch (event) {
        case AnswerEvent.Token t -> ServerSentEvent.<String>builder(json.writeValueAsString(t.text())).event("token").build();
        case AnswerEvent.Sources s -> ServerSentEvent.<String>builder(json.writeValueAsString(s.sources())).event("sources").build();
        case AnswerEvent.Done d -> ServerSentEvent.<String>builder("{}").event("done").build();
    };
}
```
Spring Boot 4 uses Jackson 3 (`tools.jackson.databind.ObjectMapper`); on Boot 3 use `com.fasterxml.jackson.databind.ObjectMapper` and handle its checked exception. Encode token text as a JSON string so newlines cannot break SSE framing.

Event contract to document for the frontend:

| event | data | count |
|---|---|---|
| `sources` | JSON array of `{source, title, section, url}` | 0 or 1 per answer |
| `token` | JSON string | 0..n |
| `done` | `{}` | exactly 1 on success |
| `error` | `{code, message}` | at most 1, replaces `done` |

Old clients that ignore unknown events keep working.

## Persisting sources

If conversations are stored, save the `SourceRef` list with the assistant message (a `jsonb` column such as `sources`), so a reloaded conversation shows the same citations. Store references only (source, title, section, url), never the chunk text.

## Showing citations

- Render sources as a compact list under the answer bubble: title (linked if `url`), section in muted text.
- Do not ask the model to emit `[1]`-style markers unless you also validate them; small models often hallucinate marker numbers. The `sources` list is ground truth; markers are decoration.

## Gates

- Controller test with a stubbed service: exactly one `sources` event, before `done`, with deduplicated sources.
- Service test with `SimpleVectorStore` + fake embeddings + a fake streaming `ChatModel`: the `sources` list matches the documents the retriever returned.
- When retrieval returns nothing, no `sources` event is sent (and the UI shows none).
