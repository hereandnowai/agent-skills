# Dependencies

All Spring AI artifactIds below are listed in the `spring-ai-bom` 2.0.1 POM (verified). Spring Boot artifactIds are listed in `spring-boot-dependencies` 4.1.1 (verified). Do not write versions for any of them.

## BOM (once)

```xml
<properties>
  <java.version>21</java.version>
  <spring-ai.version>2.0.1</spring-ai.version>
</properties>

<dependencyManagement>
  <dependencies>
    <dependency>
      <groupId>org.springframework.ai</groupId>
      <artifactId>spring-ai-bom</artifactId>
      <version>${spring-ai.version}</version>
      <type>pom</type>
      <scope>import</scope>
    </dependency>
  </dependencies>
</dependencyManagement>
```

## Pick what you need

| Need | groupId : artifactId | Notes |
|---|---|---|
| pgvector store + autoconfig | `org.springframework.ai:spring-ai-starter-vector-store-pgvector` | Provides `PgVectorStore` bean. Needs a `DataSource` and an `EmbeddingModel` bean. |
| JDBC / DataSource | `org.springframework.boot:spring-boot-starter-jdbc` | Add explicitly even if the pgvector starter pulls JDBC transitively (verify). |
| PostgreSQL driver | `org.postgresql:postgresql` (scope `runtime`) | Boot 4.1.1 manages 42.7.13. |
| Modular RAG (`RetrievalAugmentationAdvisor`, transformers, retriever, augmenter) | `org.springframework.ai:spring-ai-rag` | Verified classes in 2.0.1. |
| `QuestionAnswerAdvisor` | `org.springframework.ai:spring-ai-vector-store-advisor` | In the 2.0.1 BOM; class verified in 2.1.0 jar (verify on 2.0.1). |
| Markdown reader | `org.springframework.ai:spring-ai-markdown-document-reader` | (verify class names, see document-readers.md) |
| PDF readers | `org.springframework.ai:spring-ai-pdf-document-reader` | Apache PDFBox based. (verify on 2.0.x) |
| Tika reader (docx, pptx, html, many more) | `org.springframework.ai:spring-ai-tika-document-reader` | Heavy dependency tree. Add only if you need Office formats. |
| HTML reader | `org.springframework.ai:spring-ai-jsoup-document-reader` | (verify) |
| Google GenAI embeddings | `org.springframework.ai:spring-ai-starter-model-google-genai-embedding` | Properties under `spring.ai.google.genai.embedding.*` (verified). |
| Other embedding providers | `spring-ai-starter-model-openai`, `spring-ai-starter-model-ollama`, `spring-ai-starter-model-transformers` (local ONNX) | Pick one `EmbeddingModel`. If several are on the classpath, set `spring.ai.model.embedding=<provider>` (key verified in chat-client autoconfig metadata). |
| Flyway | `org.springframework.boot:spring-boot-starter-flyway` and `org.flywaydb:flyway-database-postgresql` | Boot 4 has a dedicated Flyway starter (verified). Flyway 12.4.0 is managed. |
| Dev database auto-start | `org.springframework.boot:spring-boot-docker-compose` (scope `runtime`, `optional` true) | Starts `compose.yaml` on `spring-boot:run` and wires the `DataSource`. |
| Test containers | `org.springframework.boot:spring-boot-testcontainers` (test) and `org.testcontainers:testcontainers-postgresql` (test) | Testcontainers 2.0.5 is managed. In 2.x the module artifact is `testcontainers-postgresql` (verified in BOM) and the class is `org.testcontainers.postgresql.PostgreSQLContainer` (verify). Also add `org.testcontainers:testcontainers-junit-jupiter` (verify name). |
| Spring AI Testcontainers helpers | `org.springframework.ai:spring-ai-spring-boot-testcontainers` (test) | Optional. |
| Evaluators | none extra | `RelevancyEvaluator` and `FactCheckingEvaluator` are in `spring-ai-client-chat` (verified), already present with any model starter. |

## Copy-paste block (pgvector + Markdown + Google embeddings + Flyway + tests)

```xml
<dependency>
  <groupId>org.springframework.ai</groupId>
  <artifactId>spring-ai-starter-vector-store-pgvector</artifactId>
</dependency>
<dependency>
  <groupId>org.springframework.ai</groupId>
  <artifactId>spring-ai-rag</artifactId>
</dependency>
<dependency>
  <groupId>org.springframework.ai</groupId>
  <artifactId>spring-ai-markdown-document-reader</artifactId>
</dependency>
<dependency>
  <groupId>org.springframework.ai</groupId>
  <artifactId>spring-ai-pdf-document-reader</artifactId>
</dependency>
<dependency>
  <groupId>org.springframework.ai</groupId>
  <artifactId>spring-ai-starter-model-google-genai-embedding</artifactId>
</dependency>
<dependency>
  <groupId>org.springframework.boot</groupId>
  <artifactId>spring-boot-starter-jdbc</artifactId>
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
<dependency>
  <groupId>org.springframework.boot</groupId>
  <artifactId>spring-boot-docker-compose</artifactId>
  <scope>runtime</scope>
  <optional>true</optional>
</dependency>

<dependency>
  <groupId>org.springframework.boot</groupId>
  <artifactId>spring-boot-testcontainers</artifactId>
  <scope>test</scope>
</dependency>
<dependency>
  <groupId>org.testcontainers</groupId>
  <artifactId>testcontainers-postgresql</artifactId>
  <scope>test</scope>
</dependency>
<dependency>
  <groupId>org.testcontainers</groupId>
  <artifactId>testcontainers-junit-jupiter</artifactId>
  <scope>test</scope>
</dependency>
```

## Gates

1. `mvn -q -B dependency:tree -Dincludes=org.springframework.ai` shows one Spring AI version only.
2. `mvn -q -B -DskipTests package` succeeds.
3. If the build cannot resolve an artifact, check the BOM for the exact name: `unzip -p` is not needed; open `~/.m2/repository/org/springframework/ai/spring-ai-bom/<version>/spring-ai-bom-<version>.pom` and search for the artifactId. Do not invent alternative names.

## Embedding provider and the chat provider share a key

With Google GenAI, the chat starter and the embedding starter have separate API key properties: `spring.ai.google.genai.api-key` (chat) and `spring.ai.google.genai.embedding.api-key` (embedding). Both are verified keys. Set both from the same environment variable. If the project defines its own `com.google.genai.Client` bean (for timeouts), check whether the embedding autoconfiguration uses that bean or builds its own (verify); set the timeout on whichever it uses.
