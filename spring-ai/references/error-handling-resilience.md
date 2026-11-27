# Error handling and resilience

Principle: the user sees a fixed, friendly message and a Retry option where retrying can help. Operators see an error code and the exception class name. Nobody sees provider error text.

## 1. Error codes (owned by the backend, mirrored in the UI)

```java
package com.example.chat;

public enum ChatErrorCode {
    INVALID_REQUEST("Your message can't be sent. Check that it isn't empty and is 4,000 characters or fewer.", false),
    UNAUTHENTICATED("Please sign in again to continue.", false),
    RATE_LIMITED("You're sending messages too quickly. Please wait a moment and try again.", true),
    CONVERSATION_BUSY("A reply is still in progress. Please wait for it to finish.", true),
    PROVIDER_UNAVAILABLE("The assistant is temporarily unavailable. Please try again shortly.", true),
    PROVIDER_RATE_LIMITED("The assistant is busy right now. Please try again shortly.", true),
    TIMEOUT("The reply took too long. Please try again.", true),
    INTERNAL_ERROR("Something went wrong. Please try again.", true);

    private final String userMessage;
    private final boolean retryable;

    ChatErrorCode(String userMessage, boolean retryable) { this.userMessage = userMessage; this.retryable = retryable; }
    public String userMessage() { return userMessage; }
    public boolean retryable() { return retryable; }
}

public record ChatFailure(ChatErrorCode code, Integer retryAfterSeconds) {
    public static ChatFailure of(ChatErrorCode c) { return new ChatFailure(c, null); }
    public String message() { return code.userMessage(); }
}

/** Carries a known code through Reactor pipelines; no stack trace, no provider text. */
public class ChatFailureException extends RuntimeException {
    private final ChatErrorCode code;
    public ChatFailureException(ChatErrorCode code) { super(code.name(), null, false, false); this.code = code; }
    public ChatErrorCode code() { return code; }
}
```

## 2. Mapping provider exceptions (Google GenAI, walk the cause chain)

Spring AI and the retry template wrap provider exceptions, so walk the cause chain.

```java
package com.example.chat;

import com.google.genai.errors.ClientException;
import com.google.genai.errors.GenAiIOException;
import com.google.genai.errors.ServerException;
import java.io.IOException;
import java.util.concurrent.TimeoutException;
import org.springframework.stereotype.Component;

@Component
public class ChatErrorMapper {

    private static final int MAX_DEPTH = 10;

    public ChatFailure map(Throwable error) {
        Throwable t = error;
        for (int i = 0; t != null && i < MAX_DEPTH; i++, t = t.getCause()) {
            if (t instanceof ChatFailureException f) return ChatFailure.of(f.code());
            if (t instanceof TimeoutException) return ChatFailure.of(ChatErrorCode.TIMEOUT);
            if (t instanceof ClientException c) {
                return ChatFailure.of(c.code() == 429 ? ChatErrorCode.PROVIDER_RATE_LIMITED : ChatErrorCode.INTERNAL_ERROR);
            }
            if (t instanceof ServerException || t instanceof GenAiIOException || t instanceof IOException) {
                return ChatFailure.of(ChatErrorCode.PROVIDER_UNAVAILABLE);
            }
        }
        return ChatFailure.of(ChatErrorCode.INTERNAL_ERROR);
    }
}
```

For HTTP-based providers (OpenAI, Anthropic, Ollama), also map these (verify with scripts/verify-spring-ai.sh find TransientAiException):

- `org.springframework.ai.retry.TransientAiException`: unavailable
- `NonTransientAiException`: internal, or rate limited when the message or status is 429
- `org.springframework.web.client.RestClientResponseException` / `WebClientResponseException`: map by `getStatusCode().value()`

## 3. HTTP mapping before the stream starts

| Code | HTTP |
|---|---|
| INVALID_REQUEST | 400 |
| UNAUTHENTICATED | 401 |
| RATE_LIMITED | 429 plus a `Retry-After` header |
| CONVERSATION_BUSY | 409 |
| PROVIDER_UNAVAILABLE, PROVIDER_RATE_LIMITED | 503 |
| TIMEOUT | 504 |
| INTERNAL_ERROR | 500 |

```java
@RestControllerAdvice
public class GlobalExceptionHandler {
    private static final Logger log = LoggerFactory.getLogger(GlobalExceptionHandler.class);

    @ExceptionHandler({MethodArgumentNotValidException.class, HandlerMethodValidationException.class,
            ConstraintViolationException.class, HttpMessageNotReadableException.class})
    ResponseEntity<ApiError> invalid() { return error(HttpStatus.BAD_REQUEST, ChatErrorCode.INVALID_REQUEST); }

    @ExceptionHandler(ChatFailureException.class)
    ResponseEntity<ApiError> failure(ChatFailureException ex) { return error(statusFor(ex.code()), ex.code()); }

    @ExceptionHandler(Exception.class)
    ResponseEntity<ApiError> unexpected(Exception ex) {
        log.warn("Unhandled request failure: {}", ex.getClass().getSimpleName());   // class name only
        return error(HttpStatus.INTERNAL_SERVER_ERROR, ChatErrorCode.INTERNAL_ERROR);
    }

    private static ResponseEntity<ApiError> error(HttpStatus status, ChatErrorCode code) {
        return ResponseEntity.status(status).contentType(MediaType.APPLICATION_JSON).body(ApiError.of(code));
    }
}
```

`ApiError` is `record ApiError(ChatErrorCode code, String message, Integer retryAfterSeconds)`. The explicit content type matters, because SSE requests send `Accept: text/event-stream`.

## 4. Timeouts: three layers

1. Transport: the provider client HTTP timeout (see providers.md). Keep it a bit below the reply deadline.
2. Stream: a first-token timeout with `Flux.timeout(Mono.delay(first), x -> Mono.never())`, plus an overall deadline with `takeUntilOther(Mono.delay(deadline).then(Mono.error(...)))`.
3. Container: `spring.mvc.async.request-timeout` must be greater than the deadline.

## 5. Retries

- Spring AI retry (`spring.ai.retry.*`): cap it at 1 or 2 attempts with short backoff. Never retry client errors (`on-client-errors=false`).
- SDK retry: off (`HttpRetryOptions.attempts(1)`), because exactly one layer should retry.
- Do not auto-retry a stream that already sent tokens, or the user sees duplicate text. Retry is a user action in the UI.
- A retry must not duplicate memory. See chat-memory.md, section 4.

## 6. Degradation

- If RAG retrieval fails (the vector store is down), continue without context, mark the reply as "answered without documentation", and log a warning with the class name only.
- If memory storage fails after the stream, emit `Failed(INTERNAL_ERROR)`, or log and continue. Decide which, and test it.
- Authentication must not depend on the model provider.

## 7. Logging hygiene

- Never log prompts, completions, thoughts or provider exception messages at INFO or above.
- Spring AI can log provider failures with full messages. If credential echo is a risk, silence the specific logger. In 2.0.1 that is `logging.level.org.springframework.ai.chat.model.MessageAggregator=OFF`, which logs streaming errors. Document the trade-off.
- Keep observation prompt and completion logging off (the default, see observability.md).

## Pitfalls

- `onErrorResume` that swallows the error without a terminal event.
- Mapping every exception to 500, which leaves the UI no basis for a sensible retry.
- `e.getMessage()` in a response body.
- Infinite retry loops in the frontend on 429. Respect `retryAfterSeconds`.

## Verify

- Unit tests per mapping: `ClientException(429)` maps to PROVIDER_RATE_LIMITED, `ServerException` to PROVIDER_UNAVAILABLE, `TimeoutException` to TIMEOUT, and a wrapped cause maps the same as the cause.
- A controller test asserts the 503 JSON body for a pre-stream failure and an `error` event for a mid-stream failure.
- A log-capture test (`OutputCaptureExtension`) asserts that no API key or provider text appears.
