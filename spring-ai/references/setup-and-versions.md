# Setup and versions

Applies to Spring AI 2.0.x, Spring Boot 4.x and Java 21+. Spring AI 2.0 requires Spring Boot 4 (Spring Framework 7, Jackson 3). Spring AI 1.0/1.1 targets Boot 3.x.

## 1. Version matrix

| Spring AI | Spring Boot | Jackson | Notes |
|---|---|---|---|
| 1.0.x / 1.1.x | 3.4 / 3.5 | 2 (`com.fasterxml.jackson`) | `.options(ChatOptions)` takes a built options object |
| 2.0.x | 4.0 / 4.1 | 3 (`tools.jackson`) | `.options(ChatOptions.Builder)` takes a builder |

Versions managed by Spring Boot 4.1.1 (verified in `spring-boot-dependencies-4.1.1.pom`):

- Flyway 12.4.0
- Testcontainers 2.0.5
- PostgreSQL JDBC 42.7.13

Do not override these.

## 2. pom.xml skeleton (Maven)

```xml
<parent>
    <groupId>org.springframework.boot</groupId>
    <artifactId>spring-boot-starter-parent</artifactId>
    <version>4.1.1</version>
    <relativePath/>
</parent>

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

<dependencies>
    <!-- Chat model provider: pick one (or more, see providers.md) -->
    <dependency>
        <groupId>org.springframework.ai</groupId>
        <artifactId>spring-ai-starter-model-google-genai</artifactId>
    </dependency>

    <!-- Boot 4 split the web starter: servlet MVC is spring-boot-starter-webmvc -->
    <dependency>
        <groupId>org.springframework.boot</groupId>
        <artifactId>spring-boot-starter-webmvc</artifactId>
    </dependency>
    <dependency>
        <groupId>org.springframework.boot</groupId>
        <artifactId>spring-boot-starter-validation</artifactId>
    </dependency>

    <dependency>
        <groupId>org.springframework.boot</groupId>
        <artifactId>spring-boot-starter-test</artifactId>
        <scope>test</scope>
    </dependency>
    <dependency>
        <groupId>org.springframework.boot</groupId>
        <artifactId>spring-boot-starter-webmvc-test</artifactId>
        <scope>test</scope>
    </dependency>
    <dependency>
        <groupId>io.projectreactor</groupId>
        <artifactId>reactor-test</artifactId>
        <scope>test</scope>
    </dependency>
</dependencies>
```

## 3. Spring AI 2.0.x starter artifactIds (from `spring-ai-bom-2.0.1.pom`)

Chat and embedding models:

- `spring-ai-starter-model-google-genai`: Gemini/Gemma chat, AI Studio key or Vertex
- `spring-ai-starter-model-google-genai-embedding`: Gemini text embeddings
- `spring-ai-starter-model-google-genai-image`
- `spring-ai-starter-model-openai`: OpenAI and OpenAI-compatible endpoints
- `spring-ai-starter-model-anthropic`
- `spring-ai-starter-model-ollama`
- `spring-ai-starter-model-mistral-ai`, `spring-ai-starter-model-deepseek`
- `spring-ai-starter-model-bedrock`, `spring-ai-starter-model-bedrock-converse`
- `spring-ai-starter-model-vertex-ai-embedding`, `spring-ai-starter-model-transformers` (local ONNX embeddings), `spring-ai-starter-model-postgresml-embedding`

Chat memory:

- `spring-ai-starter-model-chat-memory`
- `spring-ai-starter-model-chat-memory-repository-jdbc` (PostgreSQL, MySQL, MariaDB, SQL Server, Oracle, H2, HSQLDB, SQLite dialects)
- `spring-ai-starter-model-chat-memory-repository-redis`, `-mongodb`, `-cassandra`, `-neo4j`

RAG and vector stores (see the `spring-ai-rag` skill):

- `spring-ai-rag`
- `spring-ai-vector-store-advisor`
- `spring-ai-starter-vector-store-pgvector` (plus about 20 other stores)
- Document readers: `spring-ai-pdf-document-reader`, `spring-ai-markdown-document-reader`, `spring-ai-tika-document-reader`, `spring-ai-jsoup-document-reader`

Other:

- `spring-ai-starter-mcp-client`, `spring-ai-starter-mcp-server-webmvc`
- `spring-ai-test`
- `spring-ai-spring-boot-testcontainers`

Check the exact list for your version with `scripts/verify-spring-ai.sh artifacts`.

## 4. Spring Boot 4 module notes

- The web starter is split. Servlet MVC uses `spring-boot-starter-webmvc`, and its test slice uses `spring-boot-starter-webmvc-test`. WebFlux uses `spring-boot-starter-webflux`.
- Flyway needs `spring-boot-starter-flyway` (or `spring-boot-flyway`) plus `org.flywaydb:flyway-database-postgresql` for PostgreSQL. `flyway-core` alone does not trigger auto-configuration in Boot 4.
- JDBC: `spring-boot-starter-jdbc`. Spring Data JDBC: `spring-boot-starter-data-jdbc`.
- Security: `spring-boot-starter-security`. Tests use `spring-boot-starter-security-test`.
- Docker Compose dev services: `spring-boot-docker-compose` (scope `runtime`, `optional`). It starts `compose.yaml` on `spring-boot:run`.
- Testcontainers: `spring-boot-testcontainers` plus `org.testcontainers:testcontainers-postgresql` (Testcontainers 2.x renamed its modules with a `testcontainers-` prefix). Also add `org.testcontainers:testcontainers-junit-jupiter`.
- Jackson 3: the package is `tools.jackson.databind.ObjectMapper` (not `com.fasterxml.jackson.databind`). Annotations still live in `com.fasterxml.jackson.annotation`. Spring AI 2.0 APIs such as `BeanOutputConverter(Class, tools.jackson.databind.json.JsonMapper)` use Jackson 3 types. In Jackson 3, `ObjectMapper.writeValueAsString` throws an unchecked exception, so no `try/catch` for `JsonProcessingException` is needed.

## 5. Loading secrets from `.env`

Spring Boot does not read `.env` files by default. Import the file as a properties file. It must contain plain `KEY=value` lines.

```properties
# application.properties
spring.config.import=optional:file:./.env[.properties],optional:file:../.env[.properties]
spring.ai.google.genai.api-key=${GOOGLE_API_KEY:}
```

- Real environment variables take precedence over the file.
- Run the app from either the project root or `backend/`. The two paths cover both cases.
- Fail fast when the key is missing (Boot will not do it for you):

```java
package com.example.chat.config;

import org.springframework.beans.factory.annotation.Value;
import org.springframework.stereotype.Component;

@Component
public class ApiKeyStartupCheck {
    private final String apiKey;

    public ApiKeyStartupCheck(@Value("${spring.ai.google.genai.api-key:}") String apiKey) {
        if (apiKey == null || apiKey.isBlank()) {
            // Name the variable, never print the value.
            throw new IllegalStateException("GOOGLE_API_KEY is not set. Add it to .env or the environment.");
        }
        this.apiKey = apiKey;
    }

    public String apiKey() { return apiKey; }
}
```

`.gitignore` must contain `.env` and `.env.*` with `!.env.example`. Commit `.env.example` with an empty value or a placeholder for every secret.

## 6. Recommended package layout

```
com.example.app
├── config/      ChatClient, ChatMemory, provider client, properties records
├── chat/        ChatService, events, error codes, error mapper (no Spring Security imports)
├── web/         controllers, request/response records, exception handler, filters
├── auth/        security config, user service, auth controller (if auth exists)
└── persistence/ repositories (JdbcClient / Spring Data)
```

Use a `@ConfigurationProperties` record with `@Validated` and `@DefaultValue` for app-level settings such as timeouts, memory size and rate limits. Add `@ConfigurationPropertiesScan` on the application class.

## Pitfalls

- Copying 1.x snippets that use `ChatOptions` objects in `.options(...)`, or `com.fasterxml.jackson.databind.ObjectMapper`. Neither compiles on 2.0/Boot 4.
- Mixing `spring-boot-starter-web` and `spring-boot-starter-webmvc`. Boot 4 still manages `spring-boot-starter-web`, but the Boot 4 name for servlet MVC is `spring-boot-starter-webmvc`, and its test slice is `spring-boot-starter-webmvc-test`. Pick the one the project already uses.
- Writing `<version>` on Spring AI artifacts. The BOM manages them.
- Importing two BOM versions (for example a 1.1 milestone BOM left in `<repositories>` examples).
- Expecting `.env` to load without `spring.config.import`.

## Verify

```bash
mvn -q -B -DskipTests package            # compiles with the BOM
mvn -B dependency:tree | grep spring-ai  # every spring-ai artifact has the same version
scripts/verify-spring-ai.sh artifacts    # starter names for your exact version
scripts/verify-spring-ai.sh props spring.ai.google.genai.chat
```
