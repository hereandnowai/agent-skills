# Architecture and decisions

Pick one retrieval style per feature and record the choice (ADR, research.md, or the plan). Mixing styles without a reason makes evaluation results impossible to interpret.

## The three styles

| Style | What it is | Use when | Avoid when |
|---|---|---|---|
| `QuestionAnswerAdvisor` | One advisor: similarity search on the user text, results pasted into the user message through a template. Package `org.springframework.ai.chat.client.advisor.vectorstore`, artifact `spring-ai-vector-store-advisor`. | Prototype, single-turn Q&A, you want the fewest moving parts. | Follow-up questions ("and what about streaming?") because it searches the raw user text. |
| `RetrievalAugmentationAdvisor` | Modular pipeline from `spring-ai-rag`: query transformers, expander, retriever, joiner, post-processors, augmenter. | Production chatbots, multi-turn, filters per request, re-ranking, measurable stages. **Default choice.** | Never wrong, only more configuration. |
| Tool-based (agentic) RAG | Expose `searchDocs(query, filters)` as a `@Tool`; the model decides when and what to search. | Many corpora, the model must pick a corpus, or retrieval is only needed for some turns. | Small models that call tools unreliably; strict latency targets (adds a round trip); when you need guaranteed citations every turn. |

## Decision checklist

Answer each question and write the answer down.

1. **Multi-turn?** If yes, use `RetrievalAugmentationAdvisor` with `CompressionQueryTransformer` (only when history is non-empty, see query-transformation.md).
2. **Access control on documents?** If documents differ per tenant, product, or user role, every retrieval needs a filter expression. Use `VectorStoreDocumentRetriever.builder().filterExpression(Supplier<Filter.Expression>)` or the per-request context key `VectorStoreDocumentRetriever.FILTER_EXPRESSION` (`"vector_store_filter_expression"`, verified).
3. **Must every answer cite?** If yes, retrieval must run on every turn (advisor style, not tool style) and the UI must render a `sources` event.
4. **What happens with no hits?** `ContextualQueryAugmenter.allowEmptyContext(true)` lets the model answer from general knowledge under the system prompt's rules. `false` (default) replaces the query with a fixed "cannot answer" instruction. Support bots that also answer general how-to questions usually want `true` plus strong system-prompt guardrails; strict compliance bots want `false`.
5. **Latency budget?** Embedding the query plus HNSW search is typically tens to a few hundred milliseconds. Each LLM-based transformer or expander adds a full model call. Budget them explicitly.
6. **Corpus size?** Under about 10k chunks, pgvector with HNSW on a laptop is fine. Over 1M chunks, read production-checklist.md (index build time, memory, partitioning by filter key).
7. **Keyword-heavy queries?** Error codes, SKU names, flag names: plan for hybrid search (hybrid-search-and-reranking.md) and measure it.

## Store choice

PostgreSQL with pgvector is the default because the same database usually already holds users and conversations, migrations are plain SQL (Flyway), and Testcontainers has a ready image (`pgvector/pgvector:pg17`). Choose a dedicated vector database only when a measured requirement (scale, managed hosting, built-in hybrid search) needs it. The comparison table is in vector-stores.md.

## Layering (keep these separate)

- `ingest` package: readers, splitter, enrichers, `IngestionService`, bookkeeping repository. Never called from a controller on the hot path.
- `rag` package (or `config`): the `RetrievalAugmentationAdvisor` bean, prompt templates, post-processors.
- `chat` service: adds the advisor to the `ChatClient`, reads sources from the response context. It does not know how chunks are produced.
- Controller: HTTP/SSE only. Never calls `VectorStore` directly.

## Anti-patterns

- Building the advisor inside the request method (rebuilds transformers every call). Build once as a bean; pass per-request data through advisor params.
- Letting `PgVectorStore` create the schema in production (`initialize-schema=true`). Fine for a spike, not for a migrated database.
- Storing secrets, personal data, or internal-only text in the corpus "because it is only embeddings". Retrieved chunks are shown to the model and often to the user.
- Using the chat model's provider default embedding without fixing `dimensions`. A later default change breaks every stored vector.
