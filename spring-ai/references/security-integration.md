# Security integration (Spring Security 7 on Boot 4 with Spring AI)

Scope: how to combine authentication with chat endpoints. This file does not cover how to build a full auth system. It covers the Spring AI-specific concerns.

## 1. Layering rule

```
Controller: reads the authenticated user ID on the request thread
   -> ChatService.stream(String userId, String conversationId, String message)
      (no Spring Security imports in the chat package; enforce with an ArchUnit or import-scan test)
```

```java
@PostMapping(produces = MediaType.TEXT_EVENT_STREAM_VALUE)
public Flux<ServerSentEvent<String>> chat(@AuthenticationPrincipal AppUser user,
                                          @Valid @RequestBody ChatRequest request) {
    String userId = user.id().toString();          // captured BEFORE the Flux is returned
    return chatService.stream(userId, request.conversationId(), request.message())
            .map(this::toSse);
}
```

Never call `SecurityContextHolder.getContext()` inside a Reactor operator. The stream runs on other threads, and the context may be gone or belong to another request.

## 2. Async dispatch and SSE

Spring Security 6 and later authorizes async dispatches too. Streaming MVC responses use async dispatch, so:

- Keep the session valid for the whole stream (no mid-stream rotation).
- If you use `authorizeHttpRequests`, make sure the async dispatch of an authenticated request is permitted. By default the `SecurityContext` is propagated, so test it with a long stream.
- Test that signing out in another tab does not crash a stream already in progress. It ends on the next request instead.

## 3. CSRF with fetch-based SSE

Cookie sessions require CSRF protection on `POST` and `DELETE`. For a SPA:

```java
http.csrf(csrf -> csrf
        .csrfTokenRepository(CookieCsrfTokenRepository.withHttpOnlyFalse())
        .csrfTokenRequestHandler(new SpaCsrfTokenRequestHandler()));   // see the Spring Security SPA docs
```

The client reads the `XSRF-TOKEN` cookie and sends `X-XSRF-TOKEN` on `POST /api/chat` and `DELETE /api/chat/{id}`. EventSource cannot set headers, which is one more reason to use fetch.

The `SpaCsrfTokenRequestHandler` recipe has changed between Security versions. Check the current reference docs, and verify that a missing token returns 403.

## 4. Ownership and 404

- Bind a conversation to the first user who uses its ID (in memory or in a `conversation` table).
- Any other user's read, continue or delete answers **404**, not 403, so the response does not reveal that the ID exists.
- Check ownership **before** loading memory or calling the model.

## 5. Rate limits

| Endpoint | Key | Why |
|---|---|---|
| `POST /api/chat` | authenticated user ID | Users behind a shared NAT don't block each other |
| `POST /api/auth/login`, `/register` | client IP **and** account email | Stops brute force and enumeration |

Implement the limiter as a filter **after** the security filter chain, so the user ID is available. Return 429 with `Retry-After` and the `RATE_LIMITED` body. Keep `DELETE` (new chat) unlimited, so users can always reset.

## 6. 401 during a chat

If the session expired, answer 401 `UNAUTHENTICATED` before streaming. The UI keeps the unsent draft, shows sign-in, and lets the user resend after signing in. Never drop the user's text.

## 7. Secrets and data

- Passwords are hashed with `PasswordEncoder` (Argon2id or bcrypt), never logged, never returned.
- Session IDs, CSRF tokens and reset tokens never appear in logs or bodies.
- Don't send user emails or IDs to the model unless the feature needs them. If you pass the user ID to tools, use `ToolContext`.

## Pitfalls

- Per-IP chat limits after adding auth.
- Returning 403 for a foreign conversation ID, which leaks that it exists.
- Disabling CSRF "because it's an API" while using cookie sessions.
- Spring Security's generated default password logged at startup. Define a `UserDetailsService` or exclude the auto-configuration.

## Verify

Required tests:

- 401 on both chat endpoints without a session.
- 404 for cross-user read, continue and delete.
- 403 without a CSRF token.
- The session cookie is `HttpOnly`.
- Passwords are stored as hashes only.
- The chat package has no `org.springframework.security` import (import-scan test).
