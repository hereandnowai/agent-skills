# Observability

Spring AI instruments `ChatClient`, `ChatModel`, `EmbeddingModel`, vector stores and advisors with Micrometer Observations. With `spring-boot-starter-actuator` (and a tracing bridge, if you want traces), you get metrics and spans for free.

## 1. Setup

```xml
<dependency>
    <groupId>org.springframework.boot</groupId>
    <artifactId>spring-boot-starter-actuator</artifactId>
</dependency>
<!-- optional: Prometheus scrape endpoint -->
<dependency>
    <groupId>io.micrometer</groupId>
    <artifactId>micrometer-registry-prometheus</artifactId>
</dependency>
```

```properties
# Expose only what you need; never expose env/configprops/heapdump publicly.
management.endpoints.web.exposure.include=health,info,metrics,prometheus
management.endpoint.health.probes.enabled=true

# Content logging is OFF by default; keep it off in production (verified keys and defaults):
spring.ai.chat.observations.log-prompt=false
spring.ai.chat.observations.log-completion=false
spring.ai.chat.observations.include-error-logging=false
spring.ai.chat.client.observations.log-prompt=false
spring.ai.chat.client.observations.log-completion=false
```

Secure the actuator endpoints with Spring Security: `health` is public, everything else needs auth or a separate management port.

## 2. Useful metrics (names may vary by version; check `/actuator/metrics`)

- `gen_ai.client.operation`: chat and embedding call latency, tagged with the model and provider.
- `gen_ai.client.token.usage`: input and output tokens. Use it for cost dashboards.
- `spring.ai.chat.client`: ChatClient-level timing, including advisors.
- `db.vector.client.operation`: vector store latency (RAG).

These names come from the Spring AI docs and were not checked against the 2.0.1 jars (verify with `curl localhost:8080/actuator/metrics | jq`).

## 3. Custom metrics worth adding

```java
package com.example.chat;

import io.micrometer.core.instrument.Counter;
import io.micrometer.core.instrument.MeterRegistry;
import io.micrometer.core.instrument.Timer;
import java.util.concurrent.atomic.AtomicBoolean;
import org.springframework.stereotype.Component;
import reactor.core.publisher.Flux;

@Component
public class ChatMetrics {

    private final MeterRegistry registry;
    private final Timer firstToken;

    public ChatMetrics(MeterRegistry registry) {
        this.registry = registry;
        this.firstToken = Timer.builder("chat.first_token")
                .description("Time from request to first visible event")
                .publishPercentiles(0.5, 0.95)
                .register(registry);
    }

    /** Wraps a reply stream: records time-to-first-event and counts failures by code. */
    public Flux<ChatEvent> instrument(Flux<ChatEvent> events) {
        return Flux.defer(() -> {
            Timer.Sample sample = Timer.start(registry);
            AtomicBoolean first = new AtomicBoolean(true);
            return events.doOnNext(e -> {
                if (first.compareAndSet(true, false)) {
                    sample.stop(firstToken);
                }
                if (e instanceof ChatEvent.Failed f) {
                    Counter.builder("chat.failures").tag("code", f.failure().code().name())
                            .register(registry).increment();   // low-cardinality tag: enum only
                }
            });
        });
    }
}
```

Use it in the service as `return metrics.instrument(events);`. Also record RAG retrieval hit counts, using a counter tagged `hit` or `miss`.

Token usage per reply: `chatResponse.getMetadata().getUsage()` gives `getPromptTokens()`, `getCompletionTokens()` and `getTotalTokens()` (verified). In streaming, usage usually arrives on the last chunk.

## 4. Logs

- Use structured logging (`logging.structured.format.console=ecs` on Boot 3.4 and later). Log event names and codes, never content.
- Use a correlation ID per request (tracing gives you `traceId`). Log `conversationId` and `userId` only if your privacy policy allows it.

## Pitfalls

- Turning on `log-prompt`/`log-completion` in production, which leaks PII and secrets into logs.
- `management.endpoints.web.exposure.include=*`.
- High-cardinality tags (conversation ID, user ID) on metrics.

## Verify

- `curl -s localhost:8080/actuator/health` returns `UP`.
- After one chat, `/actuator/metrics` lists the `gen_ai.*` meters.
- `scripts/verify-spring-ai.sh props spring.ai.chat.observations`
