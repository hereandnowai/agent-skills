# Chat memory

Model APIs are stateless. Chat memory holds the previous turns of a conversation and sends them with every request.

## 1. Types (Spring AI 2.0.1, verified)

| Type | Package | Notes |
|---|---|---|
| `ChatMemory` | `org.springframework.ai.chat.memory` | `add(String id, Message)`, `add(String id, List<Message>)`, `get(String id)`, `clear(String id)`. The constant `ChatMemory.CONVERSATION_ID` is `"chat_memory_conversation_id"`. |
| `MessageWindowChatMemory` | same | Keeps the last N messages (system messages are kept). `builder().chatMemoryRepository(repo).maxMessages(n).build()`. Without a repository it uses `InMemoryChatMemoryRepository`. |
| `ChatMemoryRepository` | same | Storage SPI: `findConversationIds()`, `findByConversationId(id)`, `saveAll(id, messages)` (replaces all stored messages), `deleteByConversationId(id)`. |
| `InMemoryChatMemoryRepository` | same | `ConcurrentHashMap`-backed. Lost on restart. |
| `JdbcChatMemoryRepository` | `org.springframework.ai.chat.memory.repository.jdbc` | `builder().jdbcTemplate(..).dialect(..).dataSource(..).transactionManager(..).build()`. Dialects: Postgres, MySQL, MariaDB (`MysqlChatMemoryRepositoryDialect`), SQL Server, Oracle, H2, HSQLDB, SQLite. |
| `MessageChatMemoryAdvisor` | `org.springframework.ai.chat.client.advisor` | `MessageChatMemoryAdvisor.builder(chatMemory).order(int).scheduler(Scheduler).build()`. Before the call it adds history to the prompt. After the call it saves the user message and the aggregated assistant message. |
| `VectorStoreChatMemoryAdvisor` | `org.springframework.ai.chat.client.advisor.vectorstore` (artifact `spring-ai-vector-store-advisor`) | Semantic long-term memory. See spring-ai-rag. |

Important: `MessageWindowChatMemory.add` reads the stored list, appends, trims to the window, then calls `saveAll`, which **replaces** what is stored. Messages that fall outside the window are deleted from the repository. **Chat memory is therefore not a transcript.** If users must see their full history, store the transcript in your own table (see section 6).

## 2. In-memory (default, single instance)

```java
@Bean
ChatMemory chatMemory(AppProperties props) {
    return MessageWindowChatMemory.builder()
            .maxMessages(props.memory().maxMessages())   // e.g. 40 = 20 turns
            .build();
}

@Bean
ChatClient chatClient(ChatClient.Builder builder, ChatMemory chatMemory, @Value("classpath:prompts/system.st") Resource system) {
    return builder
            .defaultSystem(system)
            .defaultAdvisors(MessageChatMemoryAdvisor.builder(chatMemory).build())
            .build();
}
```

Per request:

```java
chatClient.prompt()
        .user(message)
        .advisors(a -> a.param(ChatMemory.CONVERSATION_ID, conversationId))
        .stream().content();
```

Add an idle-expiry job (`@Scheduled`) that calls `chatMemory.clear(id)` for conversations idle longer than a TTL. Otherwise memory grows without bound on a public endpoint.

## 3. JDBC / PostgreSQL memory (survives restarts)

### 3.1 Dependencies

```xml
<dependency>
    <groupId>org.springframework.ai</groupId>
    <artifactId>spring-ai-starter-model-chat-memory-repository-jdbc</artifactId>
</dependency>
<dependency>
    <groupId>org.springframework.boot</groupId>
    <artifactId>spring-boot-starter-flyway</artifactId>
</dependency>
<dependency>
    <groupId>org.flywaydb</groupId>
    <artifactId>flyway-database-postgresql</artifactId>
</dependency>
<dependency>
    <groupId>org.postgresql</groupId>
    <artifactId>postgresql</artifactId>
    <scope>runtime</scope>
</dependency>
```

### 3.2 Own the schema with Flyway

Do not let Spring AI create tables in production. Copy the official DDL from the jar into a migration:

```bash
unzip -p ~/.m2/repository/org/springframework/ai/spring-ai-model-chat-memory-repository-jdbc/<ver>/spring-ai-model-chat-memory-repository-jdbc-<ver>.jar \
  org/springframework/ai/chat/memory/repository/jdbc/schema-postgresql.sql
```

For 2.0.1 it is:

```sql
-- src/main/resources/db/migration/V3__spring_ai_chat_memory.sql
CREATE TABLE IF NOT EXISTS SPRING_AI_CHAT_MEMORY (
    conversation_id VARCHAR(36) NOT NULL,
    content TEXT NOT NULL,
    type VARCHAR(10) NOT NULL CHECK (type IN ('USER', 'ASSISTANT', 'SYSTEM', 'TOOL')),
    "timestamp" TIMESTAMP NOT NULL,
    sequence_id BIGINT NOT NULL
);
CREATE INDEX IF NOT EXISTS SPRING_AI_CHAT_MEMORY_CONVERSATION_ID_TIMESTAMP_IDX
    ON SPRING_AI_CHAT_MEMORY(conversation_id, "timestamp");
CREATE INDEX IF NOT EXISTS SPRING_AI_CHAT_MEMORY_CONVERSATION_ID_SEQUENCE_ID_IDX
    ON SPRING_AI_CHAT_MEMORY(conversation_id, sequence_id);
```

```properties
spring.ai.chat.memory.repository.jdbc.initialize-schema=never
# other keys (verified): ...jdbc.platform, ...jdbc.schema, ...jdbc.continue-on-error
```

### 3.3 Wire it

With the starter, a `JdbcChatMemoryRepository` bean is auto-configured from the `DataSource`. Plug it into the window:

```java
@Bean
ChatMemory chatMemory(ChatMemoryRepository repository, AppProperties props) {
    return MessageWindowChatMemory.builder()
            .chatMemoryRepository(repository)          // JdbcChatMemoryRepository
            .maxMessages(props.memory().maxMessages())
            .build();
}
```

Manual construction, when you need an explicit dialect:

```java
JdbcChatMemoryRepository repo = JdbcChatMemoryRepository.builder()
        .jdbcTemplate(jdbcTemplate)
        .dialect(new PostgresChatMemoryRepositoryDialect())
        .build();
```

### 3.4 Key size: `conversation_id VARCHAR(36)`

The column fits exactly one UUID. **Do not** build keys like `userId + ":" + conversationId`, because they overflow. Two safe options:

1. **(Recommended)** Use the UUID conversation ID as the memory key, and enforce ownership in your own `conversation` table (`id UUID PK, user_id FK, title, created_at, updated_at`). Check ownership before every read, write or delete, and answer 404 for a foreign ID.
2. Derive a UUID from the pair, for example `UUID.nameUUIDFromBytes((userId + ":" + conversationId).getBytes(UTF_8))`. This keeps it to 36 characters, but you lose the plain link to the client's ID.

Widening the column in your own migration is possible because you own the schema, but then you drift from the official DDL. Avoid it.

## 4. Never record failed turns

Choose one strategy and test it.

A. **Snapshot and restore** (works with `MessageChatMemoryAdvisor`):

```java
List<Message> before = List.copyOf(chatMemory.get(id));
return reply
    .onErrorResume(e -> { restore(id, before); return Flux.just(failed(e)); })
    .doOnCancel(() -> restore(id, before));

private void restore(String id, List<Message> before) {
    chatMemory.clear(id);
    if (!before.isEmpty()) chatMemory.add(id, before);
}
```

B. **Write only on success** (recommended with thinking or RAG, and simplest with JDBC). Do not register `MessageChatMemoryAdvisor`. Instead:

```java
List<Message> history = chatMemory.get(id);
StringBuilder answer = new StringBuilder();
return chatClient.prompt()
        .messages(history)
        .user(message)
        .stream().chatResponse()
        // ...route thoughts/answer, append answer text to `answer`...
        .concatWith(Mono.fromRunnable(() ->
                chatMemory.add(id, List.of(new UserMessage(message), new AssistantMessage(answer.toString())))))
        ...;
```

Writing in `concatWith` after the stream means the write runs only on normal completion. Wrap it so that a database failure becomes a `Failed` event rather than an unhandled error. JDBC calls block, so on a reactive path either run them on `Schedulers.boundedElastic()` or keep the MVC servlet stack, where this is acceptable.

## 5. One turn at a time per conversation

Two concurrent turns on the same conversation interleave their memory writes. Reject the second one with 409 `CONVERSATION_BUSY` (see streaming-sse.md, section 3).

## 6. Transcript vs. memory (when users can reopen old chats)

| Concern | Store | Why |
|---|---|---|
| What the model sees | `ChatMemory` (window, JDBC) | Bounded tokens and cost |
| What the user sees (history sidebar, reload) | Your own `chat_message` table: id, conversation_id, role, content, thinking (nullable), sources jsonb (nullable), status, created_at | Full history, extra UI fields, never trimmed |
| Who owns a conversation | Your own `conversation` table | Authorization (404 for others) |

Write both in one service method. The transcript row is written on success (and optionally on failure with `status=FAILED`). Memory is written on success only.

## Pitfalls

- Using memory as the history API. The window deletes old rows.
- A composite key longer than 36 characters with JDBC memory. The insert fails at runtime.
- `initialize-schema=always` in production, or Flyway and Spring AI both creating the same table.
- Registering `MessageChatMemoryAdvisor` **and** writing memory manually. Every turn is then saved twice.
- `MessageChatMemoryAdvisor` with thinking enabled. Its stream aggregation reads only `getResult()`, so thought text can be saved and answer parts dropped. Use strategy B.
- Forgetting `ChatMemory.CONVERSATION_ID`. Every user then shares the default conversation.

## Verify

- Test: two conversation IDs never see each other's messages (isolation).
- Test: a failed or cancelled turn leaves `chatMemory.get(id)` unchanged.
- Test: a window of N keeps the last N messages.
- With JDBC: a Testcontainers PostgreSQL test restarts the context (or builds a new `ChatMemory` on the same database) and checks that history survives.
- `scripts/verify-spring-ai.sh props spring.ai.chat.memory`
