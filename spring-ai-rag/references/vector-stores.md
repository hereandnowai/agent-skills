# Vector stores

## The VectorStore API (verified, 2.0.1, `org.springframework.ai.vectorstore`)

```java
void add(List<Document> documents);           // embeds, then writes
void delete(List<String> ids);
void delete(Filter.Expression filter);
void delete(String filterExpression);         // default; parses the text filter
List<Document> similaritySearch(SearchRequest request);
List<Document> similaritySearch(String query); // default: topK 4, threshold 0.0
<T> Optional<T> getNativeClient();             // e.g. JdbcTemplate for pgvector (verify type)
```
`VectorStore` also implements `DocumentWriter` (`accept(List<Document>)`), so it can be the last stage of an ETL chain.

### SearchRequest (verified)

```java
import org.springframework.ai.vectorstore.SearchRequest;

SearchRequest request = SearchRequest.builder()
        .query("How do I raise my rate limit?")
        .topK(5)                        // default SearchRequest.DEFAULT_TOP_K = 4
        .similarityThreshold(0.55)      // 0.0 = accept all (SIMILARITY_THRESHOLD_ACCEPT_ALL)
        .filterExpression("product == 'inference-api' && visibility in ['public', 'customer']")
        .build();
```
Also: `similarityThresholdAll()`, `filterExpression(Filter.Expression)`, `SearchRequest.from(existing)` to copy and modify (verified). Returned `Document.getScore()` is the similarity (for cosine distance, similarity = 1 - distance; verify on your store by checking a known identical text scores about 1.0).

### Filters

Text form (portable across stores): `==`, `!=`, `>`, `>=`, `<`, `<=`, `in [..]`, `nin [..]`, `&&` / `AND`, `||` / `OR`, `NOT`, parentheses. String literals in single quotes.

Builder form (verified methods: `eq, ne, gt, gte, lt, lte, and, or, in, nin, isNull, isNotNull, group, not`; `Op.build()` returns `Filter.Expression`):

```java
import org.springframework.ai.vectorstore.filter.Filter;
import org.springframework.ai.vectorstore.filter.FilterExpressionBuilder;

FilterExpressionBuilder b = new FilterExpressionBuilder();
Filter.Expression filter = b.and(
        b.eq("product", "inference-api"),
        b.in("visibility", "public", "customer")).build();
```
Never build filter text by concatenating raw user input. Use the builder, or validate values against an allow-list first.

Delete all chunks of one source:
```java
vectorStore.delete(new FilterExpressionBuilder().eq("source", "docs/errors.md").build());
```

## PgVectorStore

### Auto-configuration properties (verified, 2.1.0 metadata; same keys expected in 2.0.x - verify)

| Property | Default | Set to |
|---|---|---|
| `spring.ai.vectorstore.pgvector.dimensions` | (from model) | your embedding size, e.g. `768` |
| `spring.ai.vectorstore.pgvector.distance-type` | `cosine-distance` | keep; values `cosine-distance`, `euclidean-distance`, `negative-inner-product` |
| `spring.ai.vectorstore.pgvector.index-type` | `hnsw` | keep; values `hnsw`, `ivfflat`, `none` |
| `spring.ai.vectorstore.pgvector.initialize-schema` | false (verify) | `false` (Flyway owns the schema) |
| `spring.ai.vectorstore.pgvector.schema-name` | `public` | your schema |
| `spring.ai.vectorstore.pgvector.table-name` | `vector_store` | keep, or versioned name for re-embeds |
| `spring.ai.vectorstore.pgvector.schema-validation` | false | `true` in prod to fail fast on a wrong table |
| `spring.ai.vectorstore.pgvector.max-document-batch-size` | 10000 | lower (e.g. 500) for low embedding quotas |
| `spring.ai.vectorstore.pgvector.id-type` | `uuid` | keep; deterministic UUID ids (chunking.md) |
| `spring.ai.vectorstore.pgvector.remove-existing-vector-store-table` | false | never true outside throwaway dev |
| `spring.ai.vectorstore.pgvector.content-field-name` / `metadata-field-name` / `embedding-field-name` | `content` / `metadata` / `embedding` | keep |

Class constants (verified): `DEFAULT_TABLE_NAME = "vector_store"`, `DEFAULT_SCHEMA_NAME = "public"`, `DEFAULT_VECTOR_INDEX_NAME = "spring_ai_vector_index"`, `MAX_DOCUMENT_BATCH_SIZE = 10000`, `OPENAI_EMBEDDING_DIMENSION_SIZE = 1536`, `DEFAULT_SCHEMA_VALIDATION = false`.

### Manual bean (when you need two stores or custom names)

`PgVectorStore.builder(JdbcTemplate, EmbeddingModel)` with `schemaName, vectorTableName, idType, vectorTableValidationsEnabled, dimensions, distanceType, removeExistingVectorStoreTable, indexType, initializeSchema, maxDocumentBatchSize, contentFieldName, metadataFieldName, embeddingFieldName` (verified on 2.1.0). Enums: `PgDistanceType { EUCLIDEAN_DISTANCE, NEGATIVE_INNER_PRODUCT, COSINE_DISTANCE }`, `PgIndexType { NONE, IVFFLAT, HNSW }`, `PgIdType { UUID, TEXT, INTEGER, SERIAL, BIGSERIAL }` (verified).

```java
import org.springframework.ai.embedding.EmbeddingModel;
import org.springframework.ai.vectorstore.VectorStore;
import org.springframework.ai.vectorstore.pgvector.PgVectorStore;
import org.springframework.ai.vectorstore.pgvector.PgVectorStore.PgDistanceType;
import org.springframework.ai.vectorstore.pgvector.PgVectorStore.PgIdType;
import org.springframework.ai.vectorstore.pgvector.PgVectorStore.PgIndexType;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.jdbc.core.JdbcTemplate;

@Configuration(proxyBeanMethods = false)
class VectorStoreConfig {

    @Bean
    VectorStore vectorStore(JdbcTemplate jdbcTemplate, EmbeddingModel embeddingModel) {
        return PgVectorStore.builder(jdbcTemplate, embeddingModel)
                .schemaName("public")
                .vectorTableName("vector_store")
                .idType(PgIdType.UUID)
                .dimensions(768)
                .distanceType(PgDistanceType.COSINE_DISTANCE)
                .indexType(PgIndexType.HNSW)
                .initializeSchema(false)
                .vectorTableValidationsEnabled(true)
                .maxDocumentBatchSize(500)
                .build();
    }
}
```
Defining your own `VectorStore` bean makes the auto-configured one back off (`@ConditionalOnMissingBean`, verify).

What the store does (from SQL strings in the 2.1.0 class, verified): with `initializeSchema(true)` it runs `CREATE EXTENSION IF NOT EXISTS vector`, `hstore`, `"uuid-ossp"`, `CREATE SCHEMA IF NOT EXISTS`, `CREATE TABLE IF NOT EXISTS ... vector(N)`, `CREATE INDEX IF NOT EXISTS ... USING <hnsw|ivfflat> (embedding <ops>)`. Inserts use `INSERT ... (id, content, metadata, embedding) VALUES (?, ?, ?::jsonb, ?) ON CONFLICT (id) DO UPDATE`.

## Other Spring AI vector stores (starters in the 2.0.1 BOM, verified names)

| Store | Starter artifactId | Pick when |
|---|---|---|
| PostgreSQL pgvector | `spring-ai-starter-vector-store-pgvector` | Default. Same DB as the app, SQL migrations, cheap. |
| Redis | `spring-ai-starter-vector-store-redis` | Redis already in the stack, low-latency, small-medium corpus. |
| Elasticsearch | `spring-ai-starter-vector-store-elasticsearch` | You already run ES; want built-in BM25 for hybrid. |
| OpenSearch / AWS OpenSearch | `spring-ai-starter-vector-store-opensearch` / `-aws-opensearch` | AWS-managed search. |
| MongoDB Atlas | `spring-ai-starter-vector-store-mongodb-atlas` | Mongo-based app. |
| Qdrant | `spring-ai-starter-vector-store-qdrant` | Dedicated vector DB, rich payload filtering. |
| Milvus | `spring-ai-starter-vector-store-milvus` | Very large corpora (100M+). |
| Weaviate | `spring-ai-starter-vector-store-weaviate` | Managed vector DB with hybrid search. |
| Pinecone | `spring-ai-starter-vector-store-pinecone` | Fully managed SaaS. |
| Chroma | `spring-ai-starter-vector-store-chroma` | Local prototyping with Python tooling around. |
| Neo4j | `spring-ai-starter-vector-store-neo4j` | Graph + vector (GraphRAG style). |
| Cassandra | `spring-ai-starter-vector-store-cassandra` | Cassandra shops, high write volume. |
| Oracle | `spring-ai-starter-vector-store-oracle` | Oracle 23ai. |
| MariaDB | `spring-ai-starter-vector-store-mariadb` | MariaDB 11.7+. |
| Azure AI Search | `spring-ai-starter-vector-store-azure` | Azure-managed. |
| Couchbase | `spring-ai-starter-vector-store-couchbase` | Couchbase shops. |
| GemFire | `spring-ai-starter-vector-store-gemfire` | VMware GemFire. |
| Typesense | `spring-ai-starter-vector-store-typesense` | Typesense search. |
| S3 Vectors | `spring-ai-starter-vector-store-s3` | AWS S3 vector buckets. |
| Bedrock Knowledge Base | `spring-ai-starter-vector-store-bedrock-knowledgebase` | Retrieval managed by AWS Bedrock. |
| In-memory | `SimpleVectorStore` (in `spring-ai-vector-store`, no starter) | Unit tests and demos only. `SimpleVectorStore.builder(embeddingModel).build()` (verified). |

Because all of them implement `VectorStore`, the ingestion and retrieval code in this skill is unchanged; only properties and the schema step differ. Filter-expression support varies slightly per store (verify `in`/`nin` and nested groups for non-pgvector stores).
