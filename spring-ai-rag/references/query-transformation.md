# Query transformation and expansion

All classes are in `spring-ai-rag` (verified, 2.0.1). Each one calls the chat model, so each adds one full model round trip before retrieval. Use a fast, cheap model for them if your provider has one, and keep `temperature` low.

## The Query record (verified)

`org.springframework.ai.rag.Query(String text, List<Message> history, Map<String, Object> context)`, also `new Query(String)`, `Query.builder().text(..).history(..).context(..).build()`, and `query.mutate()`.

## CompressionQueryTransformer: follow-up questions

Turns "and what about streaming?" plus history into "How do I enable streaming responses in the API?". Builder (verified): `chatClientBuilder(ChatClient.Builder)`, `promptTemplate(PromptTemplate)`, `build()`. Default template placeholders: `{history}` and `{query}` (verified strings).

```java
import org.springframework.ai.chat.client.ChatClient;
import org.springframework.ai.rag.preretrieval.query.transformation.CompressionQueryTransformer;

CompressionQueryTransformer compress = CompressionQueryTransformer.builder()
        .chatClientBuilder(chatClientBuilder) // a builder WITHOUT the RAG/memory advisors, to avoid recursion
        .build();
```
Important: pass a clean `ChatClient.Builder` - `ChatClient.builder(chatModel)` (verified static factory) or `existingBuilder.clone()` (verified) taken before adding advisors - not one that already has the RAG advisor as a default advisor.

### Skip it when there is no history

A transformer wrapper that only compresses when history exists saves a model call on every first turn:

```java
import org.springframework.ai.rag.Query;
import org.springframework.ai.rag.preretrieval.query.transformation.QueryTransformer;

final class CompressWhenHistory implements QueryTransformer {
    private final QueryTransformer delegate;
    CompressWhenHistory(QueryTransformer delegate) { this.delegate = delegate; }

    @Override
    public Query transform(Query query) {
        return query.history() == null || query.history().isEmpty() ? query : delegate.transform(query);
    }
}
```
`QueryTransformer` has one abstract method `Query transform(Query)` and extends `Function<Query, Query>` (verified). `QueryExpander` has `List<Query> expand(Query)` (verified).

## RewriteQueryTransformer: verbose or noisy questions

Builder (verified): `chatClientBuilder`, `promptTemplate`, `targetSearchSystem(String)`. Default prompt: "Given a user query, rewrite it to provide better results when querying a {target}." (verified string). Use for long, chatty user messages ("Hi! So we are building X and since yesterday sometimes..."). Measure: on clean, short questions it can hurt.

## TranslationQueryTransformer: multilingual users, single-language docs

Builder (verified): `chatClientBuilder`, `promptTemplate`, `targetLanguage(String)`. Use when the corpus is in one language and users ask in others. Embedding models with good multilingual support may make this unnecessary - measure.

## MultiQueryExpander: recall boost

Builder (verified): `chatClientBuilder`, `promptTemplate`, `includeOriginal(Boolean)`, `numberOfQueries(Integer)`. Default prompt asks for `{number}` variants of `{query}` (verified). Results from all variants are merged by the `DocumentJoiner` (default `ConcatenationDocumentJoiner`, which de-duplicates - verify) and can run in parallel with `RetrievalAugmentationAdvisor.builder().taskExecutor(...)`.

```java
import org.springframework.ai.rag.preretrieval.query.expansion.MultiQueryExpander;

MultiQueryExpander expander = MultiQueryExpander.builder()
        .chatClientBuilder(chatClientBuilder)
        .numberOfQueries(3)
        .includeOriginal(true)
        .build();
// RetrievalAugmentationAdvisor.builder().queryExpander(expander)...
```
Cost: 1 model call + N embedding calls + N searches. Use only if hit-rate@k improves by a meaningful margin (for example 5 points or more).

## Latency budget example (target: first token within about 2 s)

| Stage | Typical |
|---|---|
| Query embedding | 50 - 300 ms |
| HNSW search (10k chunks) | under 20 ms |
| CompressionQueryTransformer | 300 - 1500 ms (one model call) |
| MultiQueryExpander (3) | one model call + 3 x embedding |
| Main model time to first token | provider dependent |

Rule: at most one LLM-based pre-retrieval step on the hot path, and only when history exists or evaluation demands it.

## Gates

- A unit test with a stub `ChatClient.Builder` (or a fake `ChatModel`) proves the wrapper skips compression on the first turn.
- A live evaluation compares hit-rate@k with and without each transformer; keep only those that help.
