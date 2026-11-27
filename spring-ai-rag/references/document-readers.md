# Document readers

Every reader implements `org.springframework.ai.document.DocumentReader` (a `Supplier<List<Document>>`): call `get()` to obtain `List<Document>`. A `Document` has `getId()`, `getText()`, `getMetadata()`, `getScore()` and is built with `Document.builder().id(..).text(..).metadata(key, value).metadata(map).build()` (all verified, 2.0.1).

Rule: whatever the reader returns, normalise metadata before splitting. Always set `source` (stable relative path or URL) and `title`. Readers use different keys for the same idea.

## Verified readers (in `spring-ai-commons`, no extra dependency)

### TextReader

```java
import org.springframework.ai.document.Document;
import org.springframework.ai.reader.TextReader;
import org.springframework.core.io.Resource;
import java.nio.charset.StandardCharsets;
import java.util.List;

List<Document> readText(Resource resource, String source) {
    TextReader reader = new TextReader(resource);         // also: new TextReader(String resourceUrl)
    reader.setCharset(StandardCharsets.UTF_8);
    reader.getCustomMetadata().put("source", source);     // added to every Document
    return reader.get();
}
```
`TextReader.SOURCE_METADATA` and `TextReader.CHARSET_METADATA` are public constants for the keys it sets itself (verified; read the values with `javap -constants`).

### JsonReader

Constructors (verified): `JsonReader(Resource)`, `JsonReader(Resource, String... jsonKeysToUse)`, `JsonReader(Resource, JsonMetadataGenerator, String... jsonKeysToUse)`. Each JSON object (or array element) becomes one Document; `jsonKeysToUse` selects which fields form the text.

```java
import org.springframework.ai.reader.JsonReader;

JsonReader reader = new JsonReader(resource,
        item -> java.util.Map.of("source", "faq.json", "title", String.valueOf(item.get("question"))),
        "question", "answer");
List<Document> docs = reader.get();
```
`JsonMetadataGenerator` is a functional interface taking the parsed map (verify the exact parameter type with `javap`).

## Readers in extra artifacts (signatures not verified on 2.0.x - run javap first)

### Markdown: `spring-ai-markdown-document-reader`

Classes (verify): `org.springframework.ai.reader.markdown.MarkdownDocumentReader`, `org.springframework.ai.reader.markdown.config.MarkdownDocumentReaderConfig`.

```java
import org.springframework.ai.reader.markdown.MarkdownDocumentReader;
import org.springframework.ai.reader.markdown.config.MarkdownDocumentReaderConfig;

MarkdownDocumentReaderConfig config = MarkdownDocumentReaderConfig.builder()
        .withHorizontalRuleCreateDocument(true)   // (verify) split at ---
        .withIncludeCodeBlock(true)               // (verify) keep code blocks inside the text
        .withIncludeBlockquote(true)              // (verify)
        .withAdditionalMetadata("source", "docs/errors.md")
        .build();
List<Document> docs = new MarkdownDocumentReader(resource, config).get();
```
The Markdown reader emits one Document per section and tends to put the heading in metadata (key name: verify, commonly `title`). Check one document's metadata in a test before relying on it.

Verify command:
```bash
J=$(ls ~/.m2/repository/org/springframework/ai/spring-ai-markdown-document-reader/*/spring-ai-markdown-document-reader-*.jar | grep -v sources | tail -1)
javap -cp "$J" 'org.springframework.ai.reader.markdown.config.MarkdownDocumentReaderConfig$Builder'
```

### PDF: `spring-ai-pdf-document-reader`

Classes (verify): `org.springframework.ai.reader.pdf.PagePdfDocumentReader` (one Document per page or per N pages) and `org.springframework.ai.reader.pdf.ParagraphPdfDocumentReader` (uses the PDF outline/TOC; fails on PDFs without one).

```java
import org.springframework.ai.reader.ExtractedTextFormatter;
import org.springframework.ai.reader.pdf.PagePdfDocumentReader;
import org.springframework.ai.reader.pdf.config.PdfDocumentReaderConfig;

PdfDocumentReaderConfig config = PdfDocumentReaderConfig.builder()
        .withPageTopMargin(0)                                       // (verify)
        .withPageExtractedTextFormatter(ExtractedTextFormatter.builder()
                .withNumberOfTopTextLinesToDelete(0)                // (verify) drop running headers
                .build())
        .withPagesPerDocument(1)                                    // (verify)
        .build();
List<Document> pages = new PagePdfDocumentReader(resource, config).get();
```
`ExtractedTextFormatter` itself is verified to exist in `spring-ai-commons` 2.0.1 (`org.springframework.ai.reader.ExtractedTextFormatter`); its builder methods are (verify). Page readers usually add a page-number metadata key (verify the name) - keep it for citations ("errors.pdf, page 4").

Use `ParagraphPdfDocumentReader` only when every PDF has a TOC; otherwise catch the failure and fall back to `PagePdfDocumentReader`.

### Tika (Office, HTML, RTF, EPUB...): `spring-ai-tika-document-reader`

```java
import org.springframework.ai.reader.tika.TikaDocumentReader;   // (verify)

List<Document> docs = new TikaDocumentReader(resource).get();   // one Document per file (verify)
```
Tika returns the whole file as one Document; always split afterwards.

### HTML: `spring-ai-jsoup-document-reader`

```java
import org.springframework.ai.reader.jsoup.JsoupDocumentReader;                 // (verify)
import org.springframework.ai.reader.jsoup.config.JsoupDocumentReaderConfig;    // (verify)

JsoupDocumentReaderConfig config = JsoupDocumentReaderConfig.builder()
        .selector("main article")      // (verify) only the main content
        .includeLinkUrls(true)         // (verify)
        .build();
List<Document> docs = new JsoupDocumentReader(resource, config).get();
```

## Choosing a reader by file extension

```java
import org.springframework.ai.document.DocumentReader;
import org.springframework.core.io.Resource;

DocumentReader readerFor(Resource resource, String source) {
    String name = source.toLowerCase(java.util.Locale.ROOT);
    if (name.endsWith(".md")) return markdownReader(resource, source);
    if (name.endsWith(".pdf")) return pdfReader(resource, source);
    if (name.endsWith(".txt")) return textReader(resource, source);
    if (name.endsWith(".json")) return jsonReader(resource, source);
    throw new IllegalArgumentException("Unsupported document type: " + source);
}
```
Reject unknown types loudly rather than skipping them silently; log the source name (not the content).

## Cleaning (before splitting)

Write a small `DocumentTransformer` (`Function<List<Document>, List<Document>>`, verified) that:

1. Normalises line endings and collapses three or more blank lines into two.
2. Removes navigation boilerplate (cookie banners, "Edit this page", repeated footers).
3. Drops Documents whose trimmed text is shorter than about 20 characters.
4. Copies metadata unchanged and sets `source`/`title` if the reader did not.

```java
import org.springframework.ai.document.Document;
import org.springframework.ai.document.DocumentTransformer;
import java.util.List;

final class CleanTextTransformer implements DocumentTransformer {
    @Override
    public List<Document> apply(List<Document> documents) {
        return documents.stream()
                .map(d -> Document.builder()
                        .text(clean(d.getText()))
                        .metadata(d.getMetadata())
                        .build())
                .filter(d -> d.getText() != null && d.getText().strip().length() >= 20)
                .toList();
    }

    private static String clean(String text) {
        if (text == null) return "";
        return text.replace("\r\n", "\n").replaceAll("\n{3,}", "\n\n").strip();
    }
}
```
Do not copy the reader's `id` into the cleaned Document; let the splitter create chunk ids, or set deterministic ids yourself (see ingestion-pipeline.md).
