# pgvector schema with Docker Compose and Flyway

## 1. Local database: `compose.yaml` at the project root

Copy [../assets/compose.yaml](../assets/compose.yaml). It runs `pgvector/pgvector:pg17` (PostgreSQL 17 with the pgvector extension preinstalled), a health check, and a named volume.

With `spring-boot-docker-compose` on the classpath, `mvn spring-boot:run` starts the container and wires `spring.datasource.*` automatically (Boot's service connection for the `postgres` image family; the pgvector image is detected as PostgreSQL by its image name - if not, add the label `org.springframework.boot.service-connection: postgres` to the service, as the asset does).

Without docker-compose support, set:
```properties
spring.datasource.url=jdbc:postgresql://localhost:5432/app
spring.datasource.username=${DB_USER:app}
spring.datasource.password=${DB_PASSWORD:}
```
Never commit a real password. Put it in `.env` (git-ignored) and a placeholder in `.env.example`.

Gate: `docker compose ps` shows `healthy`.

## 2. Flyway migration

Location: `src/main/resources/db/migration/`. Name: `V<n>__pgvector_store.sql`, where `<n>` is the next free number. Copy [../assets/V1__pgvector_store.sql](../assets/V1__pgvector_store.sql) and replace the dimension.

```sql
CREATE EXTENSION IF NOT EXISTS vector;
CREATE EXTENSION IF NOT EXISTS hstore;
CREATE EXTENSION IF NOT EXISTS "uuid-ossp";

-- 768 MUST equal spring.ai.vectorstore.pgvector.dimensions and the embedding model output size.
CREATE TABLE IF NOT EXISTS vector_store (
    id        uuid DEFAULT uuid_generate_v4() PRIMARY KEY,
    content   text,
    metadata  json,
    embedding vector(768)
);

CREATE INDEX IF NOT EXISTS spring_ai_vector_index
    ON vector_store USING hnsw (embedding vector_cosine_ops);
```
- This mirrors what `PgVectorStore` creates when `initialize-schema=true`: the three extensions and a `CREATE TABLE IF NOT EXISTS ... vector(N)` are verified from the 2.1.0 class; the exact column types (`metadata json` vs `jsonb`) are **(verify against PgVectorStore source for your version)**. The store inserts metadata with `?::jsonb`, which works for both `json` and `jsonb` columns. `jsonb` is a reasonable choice if you also want a GIN index on metadata (verify that filtered search still works in your integration test).
- Index operator class must match the distance type:

| `distance-type` | operator | index ops |
|---|---|---|
| `cosine-distance` | `<=>` | `vector_cosine_ops` |
| `euclidean-distance` | `<->` | `vector_l2_ops` |
| `negative-inner-product` | `<#>` | `vector_ip_ops` |

- Optional metadata index for frequent filters (source deletes, tenant filters):
```sql
CREATE INDEX IF NOT EXISTS vector_store_source_idx ON vector_store ((metadata->>'source'));
```

Then set:
```properties
spring.ai.vectorstore.pgvector.initialize-schema=false
spring.ai.vectorstore.pgvector.schema-validation=true
```
`schema-validation=true` makes the store check the table on startup (verify the exact checks; at least it fails if the table is missing).

### `CREATE EXTENSION` permissions

The extension needs a superuser or a role with `CREATE` on the database. The compose image's default user is a superuser. On managed PostgreSQL (RDS, Cloud SQL, Azure), enable `vector` through the provider (allow-list) and run the migration as the owner role. If Flyway cannot create the extension, create it once by hand and keep `IF NOT EXISTS` in the migration.

## 3. Ingestion bookkeeping table (app-owned)

```sql
CREATE TABLE IF NOT EXISTS ingested_document (
    source          text PRIMARY KEY,            -- stable relative path or URL
    sha256          char(64)     NOT NULL,       -- hash of the raw source bytes
    chunk_count     integer      NOT NULL,
    embedding_model text         NOT NULL,       -- e.g. gemini-embedding-001@768
    ingested_at     timestamptz  NOT NULL DEFAULT now()
);
```
Used by the ingestion runner to skip unchanged sources and to detect deleted ones (ingestion-pipeline.md).

## 4. Tests

Integration tests use the same image with Testcontainers so the migration is tested for real:

```java
import org.springframework.boot.test.context.TestConfiguration;
import org.springframework.boot.testcontainers.service.connection.ServiceConnection;
import org.springframework.context.annotation.Bean;
import org.testcontainers.postgresql.PostgreSQLContainer;   // Testcontainers 2.x package (verify)
import org.testcontainers.utility.DockerImageName;

@TestConfiguration(proxyBeanMethods = false)
public class PgvectorContainerConfig {

    @Bean
    @ServiceConnection
    PostgreSQLContainer pgvector() {
        return new PostgreSQLContainer(DockerImageName.parse("pgvector/pgvector:pg17")
                .asCompatibleSubstituteFor("postgres"));
    }
}
```
In Testcontainers 1.x the class was generic, `org.testcontainers.containers.PostgreSQLContainer<?>`; Spring Boot 4.1.1 manages Testcontainers 2.0.5 (verified), where the module is `testcontainers-postgresql` (verified) and the package moved (verify with `javap` after the first build downloads it).

## Gates

1. `mvn -q -B test -Dtest=FlywayMigrationIT` (your test) applies all migrations on a fresh container.
2. `docker compose exec db psql -U app -d app -c "\d vector_store"` shows `embedding | vector(768)`.
3. `docker compose exec db psql -U app -d app -c "\di spring_ai_vector_index"` shows the index with `hnsw`.
