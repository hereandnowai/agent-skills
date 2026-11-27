# Streaming replies over Server-Sent Events (SSE)

Goal: the first token is visible within about 2 seconds, the reply renders token by token, and errors arrive as typed events the UI can show with a Retry button.

## 1. Wire contract (recommended)

`POST /api/chat`, with `Content-Type: application/json` and `Accept: text/event-stream`, and body `{ "conversationId": "<uuid>", "message": "..." }`.

| SSE `event:` | `data:` | Meaning |
|---|---|---|
| `thinking` | JSON string, for example `"Considering the 429..."` | Optional reasoning chunk (see reasoning-thinking.md) |
| `token` | JSON string, for example `"Hello\nworld"` | Answer chunk, in order |
| `sources` | JSON array, for example `[{"title":"Rate limits","uri":"docs/rate-limits.md"}]` | Optional RAG citations (see spring-ai-rag) |
| `done` | `{}` | Normal end. Nothing follows. |
| `error` | `{"code":"TIMEOUT","message":"The reply took too long."}` | Abnormal end. No `done` follows. |

Rules:

- **JSON-encode every text payload.** A raw newline inside `data:` splits the event, and the client loses text.
- Failures **before the first byte** (validation 400, rate limit 429, busy 409, provider down 503) are normal HTTP errors with a JSON body. Failures **after streaming starts** are `error` events.
- The client must ignore unknown event names. That lets you add events (`thinking`, `sources`) without breaking old clients.

## 2. Event model (service layer, framework-free)

```java
package com.example.chat;

public sealed interface ChatEvent {
    record Thinking(String text) implements ChatEvent {}
    record Token(String text) implements ChatEvent {}
    record Done() implements ChatEvent {}
    record Failed(ChatFailure failure) implements ChatEvent {}
}
```

`ChatFailure` is `record ChatFailure(ChatErrorCode code, Integer retryAfterSeconds)`. See `error-handling-resilience.md` for `ChatErrorCode` and `ChatErrorMapper`.

## 3. Service: deadlines, terminal events, cancel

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
    private final ChatErrorMapper errorMapper;
    private final Duration firstTokenTimeout = Duration.ofSeconds(30); // bind from @ConfigurationProperties in real code
    private final Duration deadline = Duration.ofSeconds(60);

    public ChatService(ChatClient chatClient, ChatErrorMapper errorMapper) {
        this.chatClient = chatClient;
        this.errorMapper = errorMapper;
    }

    public Flux<ChatEvent> stream(String conversationId, String message) {
        Flux<ChatEvent> tokens = chatClient.prompt()
                .user(message)
                .advisors(a -> a.param(ChatMemory.CONVERSATION_ID, conversationId))
                .stream()
                .content()                       // with thinking enabled use chatResponse(), see reasoning-thinking.md
                .filter(t -> !t.isEmpty())
                .<ChatEvent>map(ChatEvent.Token::new)
                // First item must arrive within firstTokenTimeout; later items have no per-item limit.
                .timeout(Mono.delay(firstTokenTimeout), ignored -> Mono.never())
                // Whole reply must finish before the deadline.
                .takeUntilOther(Mono.delay(deadline)
                        .then(Mono.error(() -> new ChatFailureException(ChatErrorCode.TIMEOUT))));

        return tokens
                .concatWith(Flux.just(new ChatEvent.Done()))
                .onErrorResume(e -> Flux.just(new ChatEvent.Failed(errorMapper.map(e))));
    }
}
```

Notes:

- `Flux.timeout(Publisher firstTimeout, Function nextTimeoutFactory)` with `Mono.never()` gives a first-token-only timeout.
- `onErrorResume` turns every failure into exactly one terminal `Failed` event. The UI never sees a half-closed stream without a reason.
- To enforce one in-flight turn per conversation, keep a `ConcurrentHashMap<String, AtomicBoolean>`. Throw a `ConversationBusyException` **synchronously**, before returning the `Flux`, so the controller can answer 409. Clear the flag in `doOnTerminate` and `doOnCancel`, not `doFinally`. `doFinally` runs after the terminal signal reaches the subscriber, so an immediate next turn could still see the old turn as busy.
- When the client disconnects, Spring cancels the subscription, and the provider call is cancelled too. Use `doOnCancel` to restore memory or record an "interrupted" state.

## 4. Controller (Spring MVC, servlet stack)

```java
package com.example.web;

import com.example.chat.ChatErrorCode;
import com.example.chat.ChatEvent;
import com.example.chat.ChatFailureException;
import com.example.chat.ChatService;
import jakarta.validation.Valid;
import java.util.EnumSet;
import java.util.Set;
import org.springframework.http.MediaType;
import org.springframework.http.codec.ServerSentEvent;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RestController;
import reactor.core.publisher.Flux;
import tools.jackson.databind.ObjectMapper;   // Jackson 3 on Boot 4

@RestController
@RequestMapping("/api/chat")
public class ChatController {

    private static final Set<ChatErrorCode> PRE_STREAM =
            EnumSet.of(ChatErrorCode.PROVIDER_UNAVAILABLE, ChatErrorCode.PROVIDER_RATE_LIMITED);

    private final ChatService chatService;
    private final ObjectMapper json;

    public ChatController(ChatService chatService, ObjectMapper json) {
        this.chatService = chatService;
        this.json = json;
    }

    @PostMapping(produces = MediaType.TEXT_EVENT_STREAM_VALUE)
    public Flux<ServerSentEvent<String>> chat(@Valid @RequestBody ChatRequest request) {
        return chatService.stream(request.conversationId(), request.message())
                // If the very first event is a provider failure, no bytes were sent yet:
                // turn it into an HTTP 503 with a JSON body via @ExceptionHandler.
                .switchOnFirst((first, events) -> {
                    if (first.hasValue() && first.get() instanceof ChatEvent.Failed f
                            && PRE_STREAM.contains(f.failure().code())) {
                        return Flux.error(new ChatFailureException(f.failure().code()));
                    }
                    return events.map(this::toSse);
                });
    }

    private ServerSentEvent<String> toSse(ChatEvent event) {
        return switch (event) {
            case ChatEvent.Thinking t -> sse("thinking", json.writeValueAsString(t.text()));
            case ChatEvent.Token t -> sse("token", json.writeValueAsString(t.text()));
            case ChatEvent.Done d -> sse("done", "{}");
            case ChatEvent.Failed f -> sse("error", json.writeValueAsString(ApiError.from(f.failure())));
        };
    }

    private static ServerSentEvent<String> sse(String name, String data) {
        return ServerSentEvent.<String>builder(data).event(name).build();
    }
}
```

Required properties:

```properties
# Servlet async timeout must exceed the reply deadline, or the container cuts the stream.
spring.mvc.async.request-timeout=75s
```

The `@ExceptionHandler` that returns the JSON error must set `contentType(MediaType.APPLICATION_JSON)` explicitly. The request asked for `text/event-stream`, and without the explicit type content negotiation returns 406 instead of your error body.

## 5. Browser client (fetch, not EventSource)

`EventSource` supports only GET, so use `fetch` with a streaming body reader and an incremental parser.

```ts
export type ChatEvent =
  | { type: 'thinking'; text: string }
  | { type: 'token'; text: string }
  | { type: 'done' }
  | { type: 'error'; code: string; message: string };

export class SseParser {
  private buffer = '';
  push(chunk: string): ChatEvent[] {
    this.buffer = (this.buffer + chunk).replace(/\r\n/g, '\n');
    const out: ChatEvent[] = [];
    let i = this.buffer.indexOf('\n\n');
    while (i !== -1) {
      const raw = this.buffer.slice(0, i);
      this.buffer = this.buffer.slice(i + 2);
      const ev = parse(raw);
      if (ev) out.push(ev);
      i = this.buffer.indexOf('\n\n');
    }
    return out;
  }
}

function parse(raw: string): ChatEvent | null {
  let name = 'message';
  const data: string[] = [];
  for (const line of raw.split('\n')) {
    if (line === '' || line.startsWith(':')) continue;          // comments / keep-alives
    const c = line.indexOf(':');
    const field = c === -1 ? line : line.slice(0, c);
    let value = c === -1 ? '' : line.slice(c + 1);
    if (value.startsWith(' ')) value = value.slice(1);
    if (field === 'event') name = value;
    else if (field === 'data') data.push(value);
  }
  const payload = data.join('\n');
  try {
    switch (name) {
      case 'thinking': return { type: 'thinking', text: JSON.parse(payload) };
      case 'token': return { type: 'token', text: JSON.parse(payload) };
      case 'done': return { type: 'done' };
      case 'error': { const b = JSON.parse(payload); return { type: 'error', code: b.code ?? 'INTERNAL_ERROR', message: b.message ?? '' }; }
      default: return null;                                       // ignore unknown events
    }
  } catch { return name === 'error' ? { type: 'error', code: 'INTERNAL_ERROR', message: '' } : null; }
}

export async function streamChat(body: { conversationId: string; message: string },
                                 onEvent: (e: ChatEvent) => void, signal?: AbortSignal) {
  const res = await fetch('/api/chat', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Accept: 'text/event-stream' },
    body: JSON.stringify(body),
    credentials: 'same-origin',
    signal,
  });
  if (!res.ok) throw new Error(`HTTP ${res.status}`);  // read the JSON ApiError body in real code
  const reader = res.body!.getReader();
  const decoder = new TextDecoder();
  const parser = new SseParser();
  for (;;) {
    const { value, done } = await reader.read();
    if (done) break;
    parser.push(decoder.decode(value, { stream: true })).forEach(onEvent);
  }
}
```

If the body ends without `done` or `error`, treat the reply as interrupted and offer Retry.

## 6. Dev proxy and buffering

- Vite: `server.proxy['/api'] = 'http://localhost:8080'` (no CORS needed in dev).
- Behind nginx or another reverse proxy: disable response buffering for the SSE route (`proxy_buffering off;`), or send the header `X-Accel-Buffering: no`. Otherwise tokens arrive in one burst at the end.
- Compression filters can also buffer. Exclude `text/event-stream` from them.

## Pitfalls

- Using `SseEmitter` and a hand-rolled thread when you already have a `Flux`. Returning `Flux<ServerSentEvent<String>>` from an MVC controller is supported and simpler.
- Sending raw token text in `data:`.
- Forgetting `spring.mvc.async.request-timeout`. The default container timeout can be shorter than your reply deadline.
- Letting a provider error escape as an exception mid-stream. The client then sees a broken connection instead of an `error` event.
- Reading the security context or request attributes inside Reactor operators. Capture values before returning the `Flux`.

## Verify

- Unit: `StepVerifier.create(service.stream(...))` expects `Token...`, then `Done`. With a failing mock it expects exactly one `Failed`.
- Controller: MockMvc `asyncDispatch` test that asserts `event:token` lines and JSON-encoded newlines (see testing.md).
- Manual: `curl -N -H 'Content-Type: application/json' -H 'Accept: text/event-stream' -d '{"conversationId":"<uuid>","message":"hi"}' localhost:8080/api/chat`. Tokens must appear incrementally.
