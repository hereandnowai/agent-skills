# Testing Spring AI code

Test pyramid for AI features:

1. Unit tests with a **mocked `ChatModel`**. They are fast and deterministic, and should be most of your tests.
2. Slice and integration tests: MockMvc for SSE, Testcontainers for PostgreSQL/pgvector.
3. **Live tests** against the real provider. These are smoke tests, evals and spikes, gated on the API key env var and excluded from the default run, or skipped automatically.

## 1. Test dependencies (Boot 4.1.1 manages the versions)

```xml
<dependency><groupId>org.springframework.boot</groupId><artifactId>spring-boot-starter-test</artifactId><scope>test</scope></dependency>
<dependency><groupId>org.springframework.boot</groupId><artifactId>spring-boot-starter-webmvc-test</artifactId><scope>test</scope></dependency>
<dependency><groupId>io.projectreactor</groupId><artifactId>reactor-test</artifactId><scope>test</scope></dependency>
<!-- database tests -->
<dependency><groupId>org.springframework.boot</groupId><artifactId>spring-boot-testcontainers</artifactId><scope>test</scope></dependency>
<dependency><groupId>org.testcontainers</groupId><artifactId>testcontainers-junit-jupiter</artifactId><scope>test</scope></dependency>
<dependency><groupId>org.testcontainers</groupId><artifactId>testcontainers-postgresql</artifactId><scope>test</scope></dependency>
<!-- security tests -->
<dependency><groupId>org.springframework.boot</groupId><artifactId>spring-boot-starter-security-test</artifactId><scope>test</scope></dependency>
```

Testcontainers 2.0.5 is managed by Boot 4.1.1, and the module artifacts are `testcontainers-*`. Docker must be running for container tests.

## 2. A mock ChatModel that streams thoughts and answer

```java
package com.example.chat;

import static org.mockito.ArgumentMatchers.any;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.when;

import java.util.Arrays;
import java.util.List;
import java.util.Map;
import org.springframework.ai.chat.messages.AssistantMessage;
import org.springframework.ai.chat.model.ChatModel;
import org.springframework.ai.chat.model.ChatResponse;
import org.springframework.ai.chat.model.Generation;
import org.springframework.ai.chat.prompt.Prompt;
import reactor.core.publisher.Flux;

final class FakeChatModels {

    static Generation answer(String text) {
        return new Generation(AssistantMessage.builder().content(text).properties(Map.of("isThought", false)).build());
    }

    static Generation thought(String text) {
        return new Generation(AssistantMessage.builder().content(text).properties(Map.of("isThought", true)).build());
    }

    /** Each argument is one streamed chunk (one ChatResponse) that may hold several generations. */
    static ChatModel streaming(List<Generation>... chunks) {
        ChatModel model = mock(ChatModel.class);
        when(model.stream(any(Prompt.class))).thenAnswer(inv ->
                Flux.fromIterable(Arrays.asList(chunks)).map(ChatResponse::new));
        return model;
    }

    static ChatModel failing(RuntimeException error) {
        ChatModel model = mock(ChatModel.class);
        when(model.stream(any(Prompt.class))).thenReturn(Flux.error(error));
        return model;
    }
}
```

Build a real `ChatClient` over it, so advisors and options run:

```java
ChatModel model = FakeChatModels.streaming(
        List.of(FakeChatModels.thought("The user hit 429... ")),
        List.of(FakeChatModels.thought("check limits."), FakeChatModels.answer("You are being rate limited.")),
        List.of(FakeChatModels.answer(" Retry after the Retry-After header.")));
ChatClient client = ChatClient.builder(model).defaultSystem("test").build();
ChatMemory memory = MessageWindowChatMemory.builder().maxMessages(20).build();
ThinkingChatService service = new ThinkingChatService(client, memory, new ChatErrorMapper());
```

`ChatClient.builder(ChatModel)` is verified. When the code under test calls `ChatModel.call`, also stub `call(any(Prompt.class))`.

## 3. StepVerifier assertions

```java
@Test
void streamsThinkingThenAnswerAndStoresAnswerOnly() {
    StepVerifier.create(service.stream("c1", "Why 429?"))
            .expectNext(new ChatEvent.Thinking("The user hit 429... "))
            .expectNext(new ChatEvent.Thinking("check limits."))
            .expectNext(new ChatEvent.Token("You are being rate limited."))
            .expectNext(new ChatEvent.Token(" Retry after the Retry-After header."))
            .expectNext(new ChatEvent.Done())
            .verifyComplete();

    List<Message> stored = memory.get("c1");
    assertThat(stored).hasSize(2);
    assertThat(stored.get(1).getText())
            .isEqualTo("You are being rate limited. Retry after the Retry-After header.")
            .doesNotContain("check limits");
}

@Test
void failureLeavesMemoryUnchanged() {
    // service built over FakeChatModels.failing(new RuntimeException("boom"))
    StepVerifier.create(failingService.stream("c1", "hi"))
            .expectNextMatches(e -> e instanceof ChatEvent.Failed)
            .verifyComplete();
    assertThat(memory.get("c1")).isEmpty();
}
```

For timeouts, use `StepVerifier.withVirtualTime(() -> service.stream(...))` with a model that returns `Flux.never()`, then `.thenAwait(Duration.ofSeconds(31))` and expect `Failed(TIMEOUT)`. With virtual time, create the `Flux` inside the supplier.

## 4. SSE controller tests (MockMvc async)

Boot 4 imports (verified in a Boot 4.1.1 project): `org.springframework.boot.webmvc.test.autoconfigure.WebMvcTest`, `org.springframework.boot.webmvc.test.autoconfigure.AutoConfigureMockMvc` and `org.springframework.test.context.bean.override.mockito.MockitoBean`. Boot 3 used `org.springframework.boot.test.autoconfigure.web.servlet.*` and `@MockBean`.

```java
@WebMvcTest(ChatController.class)
class ChatControllerStreamTest {

    @Autowired MockMvc mvc;
    @MockitoBean ChatService chatService;   // org.springframework.test.context.bean.override.mockito.MockitoBean

    @Test
    void streamsJsonEncodedTokens() throws Exception {
        when(chatService.stream(any(), any())).thenReturn(Flux.just(
                new ChatEvent.Token("line1\nline2"), new ChatEvent.Done()));

        MvcResult started = mvc.perform(post("/api/chat")
                        .contentType(MediaType.APPLICATION_JSON)
                        .accept(MediaType.TEXT_EVENT_STREAM)
                        .content("{\"conversationId\":\"3f1c2b9e-1d2a-4b5c-8d9e-0a1b2c3d4e5f\",\"message\":\"hi\"}"))
                .andExpect(request().asyncStarted())
                .andReturn();

        mvc.perform(asyncDispatch(started))
                .andExpect(status().isOk())
                .andExpect(content().string(containsString("event:token")))
                .andExpect(content().string(containsString("data:\"line1\\nline2\"")))
                .andExpect(content().string(containsString("event:done")));
    }
}
```

With Spring Security on the classpath, add `.with(user("u1"))` and `.with(csrf())` (from `SecurityMockMvcRequestPostProcessors`), and write the 401/403 tests without them.

## 5. Testcontainers PostgreSQL (Boot 4, Testcontainers 2.x)

```java
package com.example;

import org.springframework.boot.test.context.TestConfiguration;
import org.springframework.boot.testcontainers.service.connection.ServiceConnection;
import org.springframework.context.annotation.Bean;
import org.testcontainers.postgresql.PostgreSQLContainer;
import org.testcontainers.utility.DockerImageName;

@TestConfiguration(proxyBeanMethods = false)
public class TestcontainersConfig {

    @Bean
    @ServiceConnection
    PostgreSQLContainer postgres() {
        // pgvector image works for plain Postgres tests too, so one image serves memory + RAG tests.
        return new PostgreSQLContainer(DockerImageName.parse("pgvector/pgvector:pg17")
                .asCompatibleSubstituteFor("postgres"));
    }
}
```

Use it with `@SpringBootTest @Import(TestcontainersConfig.class)`. Flyway migrations run against the container automatically.

In Testcontainers 2.x the PostgreSQL class moved to the `org.testcontainers.postgresql` package and is no longer generic. In 1.x it was `org.testcontainers.containers.PostgreSQLContainer<?>`. This was not checked against a jar (verify with `unzip -l ~/.m2/repository/org/testcontainers/testcontainers-postgresql/2.0.5/*.jar | grep PostgreSQLContainer`).

Local dev server reuse: run `TestcontainersConfig` from a `TestApplication` main with `SpringApplication.from(App::main).with(TestcontainersConfig.class).run(args)`. Alternatively use `spring-boot-docker-compose` with a `compose.yaml`.

## 6. Live tests (real provider)

```java
@EnabledIfEnvironmentVariable(named = "GOOGLE_API_KEY", matches = ".+")
@SpringBootTest
class ProviderSmokeIT {
    @Autowired ChatClient chatClient;

    @Test
    void answersWithinBudget() {
        long start = System.nanoTime();
        String first = chatClient.prompt().user("Say OK").stream().content().blockFirst(Duration.ofSeconds(30));
        assertThat(first).isNotBlank();
        assertThat(Duration.ofNanos(System.nanoTime() - start)).isLessThan(Duration.ofSeconds(5));
    }
}
```

- Name live classes `*IT`, and exclude them from Surefire (or let the env gate skip them). Run them explicitly with `mvn -B test -Dtest=ProviderSmokeIT`.
- With `.env` loaded by `spring.config.import`, the env var may be absent while the property is set. Gate on a custom `@EnabledIf` that checks either one, or document `export GOOGLE_API_KEY=...`.
- Write live outputs to `target/eval-report/` for human review, and hard-assert only stable properties.

## 7. Evaluators (LLM-as-judge)

These are verified in 2.0.1, in the `org.springframework.ai.chat.evaluation` package:

- `RelevancyEvaluator(ChatClient.Builder)`, also `RelevancyEvaluator.builder()`
- `FactCheckingEvaluator.builder(ChatClient.Builder)`, also `FactCheckingEvaluator.forBespokeMinicheck(ChatClient.Builder)`
- `EvaluationRequest(String userText, List<Document> context, String responseContent)`
- `EvaluationResponse`: `isPass()`, `getScore()`, `getFeedback()`, `getMetadata()`

```java
var evaluator = new RelevancyEvaluator(ChatClient.builder(judgeModel));
EvaluationResponse r = evaluator.evaluate(new EvaluationRequest(question, retrievedDocs, answer));
assertThat(r.isPass()).isTrue();
```

Use a judge model that is at least as strong as the model under test when possible. With only one provider key, the same model works as judge, but expect noise, so use thresholds over a dataset rather than per-case asserts.

## Pitfalls

- Mocking `ChatClient` itself. Its fluent API makes mocks brittle. Mock `ChatModel` and build a real client.
- Forgetting `asyncDispatch` for SSE, so the test sees an empty body.
- Live tests in the default build, which makes CI flaky and costly.
- Asserting exact model wording in live tests.
- Testcontainers tests without Docker running. They fail with a confusing error. Mention the requirement in the README.

## Verify

```bash
mvn -q -B test                              # unit + slice + container tests
mvn -B test -Dtest='*IT'                    # live, needs key
scripts/verify-spring-ai.sh class org.springframework.ai.chat.evaluation.RelevancyEvaluator
```
