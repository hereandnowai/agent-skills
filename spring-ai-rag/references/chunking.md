# Chunking

## TokenTextSplitter (verified, 2.0.1)

Package `org.springframework.ai.transformer.splitter`. It is a `TextSplitter`, which is a `DocumentTransformer`: `apply(List<Document>)`, `split(List<Document>)`, `split(Document)` (verified).

Builder methods (verified): `withChunkSize(int)`, `withMinChunkSizeChars(int)`, `withMinChunkLengthToEmbed(int)`, `withMaxNumChunks(int)`, `withKeepSeparator(boolean)`, `withPunctuationMarks(List<Character>)`, `withEncodingType(com.knuddels.jtokkit.api.EncodingType)`. Constructors also exist: `TokenTextSplitter()`, `TokenTextSplitter(boolean keepSeparator)`, `TokenTextSplitter(EncodingType)`, `TokenTextSplitter(EncodingType, boolean)`, `TokenTextSplitter(int, int, int, int, boolean, List<Character>)` (verified).

```java
import org.springframework.ai.document.Document;
import org.springframework.ai.transformer.splitter.TokenTextSplitter;
import java.util.List;

TokenTextSplitter splitter = TokenTextSplitter.builder()
        .withChunkSize(400)            // target tokens per chunk
        .withMinChunkSizeChars(200)    // try to end on punctuation after this many chars
        .withMinChunkLengthToEmbed(20) // drop fragments shorter than this
        .withMaxNumChunks(10_000)      // safety cap per document
        .withKeepSeparator(true)       // keep newlines; helps code and lists
        .build();

List<Document> chunks = splitter.apply(cleanedDocuments);
```

How it works: it encodes text with the tokenizer (cl100k-style by default, via jtokkit), cuts every `chunkSize` tokens, then moves the cut back to the last punctuation mark if that is past `minChunkSizeChars`. It has **no overlap**. Token counts are approximate for non-OpenAI models; that is fine for sizing.

Metadata: the splitter copies the parent Document's metadata to each chunk (verify for your version in a test: assert `chunk.getMetadata().get("source")` is present).

## Chunk size guidance

Start here, then tune with the golden set (evaluation.md). Change one variable at a time.

| Content | chunkSize (tokens) | Notes |
|---|---|---|
| FAQ entries, one Q&A each | do not split; one entry = one chunk | Use `JsonReader` or a heading splitter. |
| Product docs, how-to pages | 300 - 500 | Heading-aware split first, then token split long sections. |
| API reference (endpoints, params) | 200 - 400 | Keep each endpoint together; include the endpoint path in the chunk text. |
| Error code catalogue | one code per chunk | Exact-match queries; consider hybrid search. |
| Long-form policy / legal | 500 - 800 | Add 10 - 15% overlap. |
| Code samples | keep whole block | Use `withKeepSeparator(true)`; never cut inside a fenced block (use the heading splitter below). |

Rules of thumb:
- topK x chunkSize should fit comfortably in your context budget for retrieved text (for example 5 x 400 = 2000 tokens).
- Smaller chunks raise precision and lower recall of surrounding context; compensate with a slightly larger topK or with neighbour expansion (fetch chunk_index - 1 and + 1 of the same source in a post-processor).

## Overlap (custom TextSplitter)

`TextSplitter` is abstract; subclasses implement a protected `splitText(String)` method (verify the exact signature with `javap -p -cp <spring-ai-commons jar> org.springframework.ai.transformer.splitter.TextSplitter`). A simple overlap wrapper that works without subclassing:

```java
import org.springframework.ai.document.Document;
import org.springframework.ai.document.DocumentTransformer;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

/** Prepends the tail of the previous chunk (same source) to each chunk. */
final class OverlapTransformer implements DocumentTransformer {
    private final int overlapChars;

    OverlapTransformer(int overlapChars) { this.overlapChars = overlapChars; }

    @Override
    public List<Document> apply(List<Document> chunks) {
        List<Document> out = new ArrayList<>(chunks.size());
        String previousSource = null;
        String previousText = "";
        for (Document chunk : chunks) {
            String source = String.valueOf(chunk.getMetadata().get("source"));
            String prefix = source.equals(previousSource)
                    ? previousText.substring(Math.max(0, previousText.length() - overlapChars))
                    : "";
            Map<String, Object> metadata = new HashMap<>(chunk.getMetadata());
            out.add(Document.builder().text(prefix.isEmpty() ? chunk.getText() : prefix + "\n" + chunk.getText())
                    .metadata(metadata).build());
            previousSource = source;
            previousText = chunk.getText();
        }
        return out;
    }
}
```
Apply it after `TokenTextSplitter` and before the chunk-index enricher.

## Heading-aware Markdown chunking

Goal: never mix two sections in one chunk, and carry the heading path into the chunk text and metadata.

1. Split the Markdown on lines matching `^#{1,3} ` outside fenced code blocks (track ``` toggles).
2. For each section, build `section = "H1 > H2 > H3"`.
3. Prefix the section path to the chunk text (`"Errors > 429 Too Many Requests\n\n..."`). This improves retrieval for short sections a lot.
4. If a section is longer than chunkSize, run `TokenTextSplitter` on that section only.

```java
import org.springframework.ai.document.Document;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;

final class MarkdownSectionSplitter {

    List<Document> split(String markdown, Map<String, Object> baseMetadata) {
        List<Document> sections = new ArrayList<>();
        String[] path = new String[3];
        StringBuilder body = new StringBuilder();
        boolean inFence = false;
        for (String line : markdown.split("\n", -1)) {
            if (line.strip().startsWith("```")) inFence = !inFence;
            int level = inFence ? 0 : headingLevel(line);
            if (level > 0) {
                flush(sections, path, body, baseMetadata);
                path[level - 1] = line.substring(level).strip();
                for (int i = level; i < path.length; i++) path[i] = null;
            } else {
                body.append(line).append('\n');
            }
        }
        flush(sections, path, body, baseMetadata);
        return sections;
    }

    private static int headingLevel(String line) {
        if (line.startsWith("### ")) return 3;
        if (line.startsWith("## ")) return 2;
        if (line.startsWith("# ")) return 1;
        return 0;
    }

    private static void flush(List<Document> out, String[] path, StringBuilder body, Map<String, Object> base) {
        String text = body.toString().strip();
        body.setLength(0);
        if (text.isEmpty()) return;
        String section = String.join(" > ", java.util.Arrays.stream(path).filter(p -> p != null).toList());
        out.add(Document.builder()
                .text(section.isEmpty() ? text : section + "\n\n" + text)
                .metadata(base)
                .metadata("section", section)
                .build());
    }
}
```

## Chunk index and ids

After splitting, add `chunk_index` (0-based per source) and a deterministic id so re-ingestion upserts instead of duplicating. With `id-type=uuid` (default, verified) the id must be a UUID string:

```java
import java.nio.charset.StandardCharsets;
import java.util.UUID;

String chunkId(String source, int chunkIndex, String contentSha256) {
    return UUID.nameUUIDFromBytes((source + "#" + chunkIndex + "#" + contentSha256)
            .getBytes(StandardCharsets.UTF_8)).toString();
}
```
`PgVectorStore` inserts with `ON CONFLICT (id) DO UPDATE` (verified from the SQL string in the 2.1.0 class), so the same id overwrites the row.

## Gates

- A unit test splits a fixture and asserts: no chunk is empty, no chunk exceeds about 1.3 x chunkSize tokens, every chunk has `source`, `section` (Markdown), `chunk_index`.
- A test asserts that a fenced code block in the fixture appears intact in exactly one chunk.
