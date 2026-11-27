# RAG evaluation

Two layers, measured separately:
1. **Retrieval**: did the right chunks come back? Deterministic, cheap, run on every build (with fake or cached embeddings) and in a live job (with real embeddings).
2. **Generation**: is the answer relevant, grounded, and does it abstain when it should? Uses an LLM judge; run in a live job, not on every unit-test run.

## Golden dataset

File: `src/test/resources/rag-eval/golden.jsonl`, one JSON object per line. Start with 20 - 50 items written by someone who knows the docs. See [../assets/golden-dataset.example.jsonl](../assets/golden-dataset.example.jsonl).

| Field | Type | Meaning |
|---|---|---|
| `id` | string | stable id, e.g. `q07` |
| `question` | string | as a real user would ask it |
| `history` | array of `{role, content}` (optional) | earlier turns, for follow-up questions |
| `answerable` | boolean | false = the corpus does not contain the answer |
| `expected_sources` | array of `source` values | any of these in topK counts as a hit |
| `must_include` | array of strings (optional) | key facts the answer must contain (case-insensitive) |
| `must_not_include` | array of strings (optional) | things that must never appear (invented prices, competitor names) |

Coverage checklist: every important page has at least one question; 20% follow-up questions; 15% unanswerable; 10% exact-token questions (error codes, header names); a few paraphrases of the same question.

## Retrieval metrics

- **hit-rate@k**: fraction of answerable questions with at least one expected source in the top k.
- **MRR**: mean over answerable questions of 1 / rank of the first expected source (0 if absent).
- **context precision@k** (optional): fraction of the top k chunks whose source is expected.
- **empty-result rate on unanswerable questions**: with a threshold set, how often retrieval correctly returns nothing.

### JUnit retrieval test

```java
import static org.assertj.core.api.Assertions.assertThat;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import org.junit.jupiter.api.Test;
import org.springframework.ai.document.Document;
import org.springframework.ai.vectorstore.SearchRequest;
import org.springframework.ai.vectorstore.VectorStore;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.context.annotation.Import;
import org.springframework.core.io.ClassPathResource;
import tools.jackson.databind.json.JsonMapper;

@SpringBootTest(properties = "app.rag.ingestion.enabled=true")
@Import(PgvectorContainerConfig.class) // testing.md
class RetrievalEvalIT {

    record Golden(String id, String question, boolean answerable, List<String> expected_sources) {}

    private static final int K = 5;
    private final JsonMapper json = JsonMapper.builder().build();

    @Autowired VectorStore vectorStore;

    @Test
    void retrievalMeetsTargets() throws IOException {
        List<Golden> golden = new ArrayList<>();
        for (String line : new ClassPathResource("rag-eval/golden.jsonl").getContentAsString(StandardCharsets.UTF_8).split("\n")) {
            if (!line.isBlank()) golden.add(json.readValue(line, Golden.class));
        }

        int answerable = 0, hits = 0;
        double reciprocalRankSum = 0;
        List<Map<String, Object>> rows = new ArrayList<>();
        for (Golden g : golden) {
            if (!g.answerable()) continue;
            answerable++;
            List<Document> results = vectorStore.similaritySearch(
                    SearchRequest.builder().query(g.question()).topK(K).build());
            int rank = 0;
            for (int i = 0; i < results.size(); i++) {
                if (g.expected_sources().contains(String.valueOf(results.get(i).getMetadata().get("source")))) {
                    rank = i + 1;
                    break;
                }
            }
            if (rank > 0) { hits++; reciprocalRankSum += 1.0 / rank; }
            Map<String, Object> row = new LinkedHashMap<>();
            row.put("id", g.id());
            row.put("rank", rank);
            row.put("top_sources", results.stream().map(d -> d.getMetadata().get("source")).toList());
            row.put("top_scores", results.stream().map(Document::getScore).toList());
            rows.add(row);
        }

        double hitRate = (double) hits / answerable;
        double mrr = reciprocalRankSum / answerable;
        Path out = Path.of("target/rag-eval/report.json");
        Files.createDirectories(out.getParent());
        Files.writeString(out, json.writerWithDefaultPrettyPrinter().writeValueAsString(
                Map.of("k", K, "hit_rate", hitRate, "mrr", mrr, "questions", rows)));

        assertThat(hitRate).as("hit-rate@%d", K).isGreaterThanOrEqualTo(0.85);
        assertThat(mrr).as("MRR").isGreaterThanOrEqualTo(0.60);
    }
}
```
- Jackson 3 (`tools.jackson.*`) on Boot 4; record field names match the JSON keys here (`expected_sources`). Use `@JsonProperty` if you prefer camelCase.
- With the fake embedding model (testing.md) the numbers measure keyword overlap only; use it to catch pipeline regressions (missing metadata, broken ingestion). Real targets are enforced in the live run with the real embedding model (`@EnabledIfEnvironmentVariable(named = "GOOGLE_API_KEY", matches = ".+")`).

## Generation metrics with Spring AI evaluators (verified, 2.0.1)

Package `org.springframework.ai.chat.evaluation`:
- `RelevancyEvaluator`: constructor `RelevancyEvaluator(ChatClient.Builder)` or `RelevancyEvaluator.builder().chatClientBuilder(..).promptTemplate(..).build()`. Judges whether the answer is relevant to the question given the context.
- `FactCheckingEvaluator`: `FactCheckingEvaluator.builder(ChatClient.Builder)...build()` (builder verified; `build()` assumed) and `FactCheckingEvaluator.forBespokeMinicheck(ChatClient.Builder)` for the Bespoke MiniCheck model on Ollama. Judges whether the answer is supported by the documents.

Package `org.springframework.ai.evaluation`: `EvaluationRequest(String userText, List<Document> dataList, String responseContent)` (also 2-arg variants) and `EvaluationResponse` with `isPass()`, `getScore()`, `getFeedback()`, `getMetadata()` (verified).

```java
import org.springframework.ai.chat.client.ChatClient;
import org.springframework.ai.chat.client.ChatClientResponse;
import org.springframework.ai.chat.evaluation.FactCheckingEvaluator;
import org.springframework.ai.chat.evaluation.RelevancyEvaluator;
import org.springframework.ai.chat.model.ChatModel;
import org.springframework.ai.document.Document;
import org.springframework.ai.evaluation.EvaluationRequest;
import org.springframework.ai.evaluation.EvaluationResponse;
import org.springframework.ai.rag.advisor.RetrievalAugmentationAdvisor;

record Judged(boolean relevant, boolean grounded, String answer) {}

Judged judge(ChatClient ragChatClient, ChatModel judgeModel, String question) {
    ChatClientResponse response = ragChatClient.prompt().user(question).call().chatClientResponse();
    String answer = response.chatResponse().getResult().getOutput().getText();
    @SuppressWarnings("unchecked")
    List<Document> docs = (List<Document>) response.context()
            .getOrDefault(RetrievalAugmentationAdvisor.DOCUMENT_CONTEXT, List.of());

    EvaluationRequest request = new EvaluationRequest(question, docs, answer);
    EvaluationResponse relevancy = new RelevancyEvaluator(ChatClient.builder(judgeModel)).evaluate(request);
    EvaluationResponse facts = FactCheckingEvaluator.builder(ChatClient.builder(judgeModel)).build().evaluate(request);
    return new Judged(relevancy.isPass(), facts.isPass(), answer);
}
```
- The judge sees `docs`; with an empty list, relevancy judgments become unreliable. Evaluate unanswerable questions with rule checks (abstention phrases, `must_not_include`) instead.
- An LLM judge from the same model family as the generator is biased toward its own answers. Use a stronger or different judge model when available; record which one in the report.
- Run each question 2 - 3 times when the generator temperature is above 0, and report the pass rate.

### Rule checks (no LLM)

For every answer: all `must_include` strings present (case-insensitive); no `must_not_include` string present; for `answerable: false`, at least one abstention phrase present and no currency amounts.

## Quality gates (suggested defaults - write your own into the plan)

| Metric | Gate |
|---|---|
| hit-rate@5 (live embeddings) | >= 0.85 |
| MRR (live embeddings) | >= 0.60 |
| RelevancyEvaluator pass rate (answerable) | >= 0.90 |
| FactCheckingEvaluator pass rate (answerable) | >= 0.85 |
| Abstention rate (unanswerable) | >= 0.90 |
| `must_not_include` violations | 0 |

Write all results to `target/rag-eval/` (`report.json` plus a readable `report.md` with each question, the sources retrieved, the answer, and pass/fail) so a human can review regressions. Never commit generated reports containing customer data.

## Using the results

- Low hit-rate, relevant docs exist -> chunking (chunk text missing the key words? add section prefix), threshold too high, or a hybrid gap (exact tokens).
- Good hit-rate, bad answers -> augmenter template, too many/too long chunks, or the model ignores context (lower temperature, put the question after the context).
- Bad abstention -> `allowEmptyContext`, threshold too low (irrelevant chunks always returned), system prompt rule missing.
