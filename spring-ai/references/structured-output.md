# Structured output

Get typed Java objects back from the model, for classification, extraction, routing, or generating eval data.

## 1. ChatClient entity API (verified on `CallResponseSpec`)

```java
public record TicketTriage(Category category, int urgency, String summary) {
    public enum Category { API_USAGE, ERRORS, RATE_LIMITS, LATENCY, BILLING, INTEGRATION, OFF_TOPIC }
}

TicketTriage triage = chatClient.prompt()
        .system("Classify the customer's message.")
        .user(message)
        .call()
        .entity(TicketTriage.class);
```

Generic types:

```java
List<String> keywords = chatClient.prompt()
        .user("List 5 search keywords for: " + question)
        .call()
        .entity(new ParameterizedTypeReference<List<String>>() {});
```

To get both the object and metadata (usage):

```java
ResponseEntity<ChatResponse, TicketTriage> r = chatClient.prompt().user(message).call()
        .responseEntity(TicketTriage.class);
TicketTriage triage = r.entity();
Integer tokens = r.response().getMetadata().getUsage().getTotalTokens();
```

`org.springframework.ai.chat.client.ResponseEntity<R, E>` is a record with `response()` and `entity()` (verified). It is not Spring's `ResponseEntity`, so watch your imports.

## 2. Converters (verified constructors)

```java
BeanOutputConverter<TicketTriage> converter = new BeanOutputConverter<>(TicketTriage.class);
String format = converter.getFormat();          // instructions + JSON schema to append to the prompt
String schema = converter.getJsonSchema();
TicketTriage t = converter.convert(modelText);
```

- In 2.0 the constructors take Jackson 3 `tools.jackson.databind.json.JsonMapper` when you customize the mapper.
- Other converters: `MapOutputConverter` and `ListOutputConverter` (verify with scripts/verify-spring-ai.sh find ListOutputConverter).

## 3. Native JSON schema mode (Gemini)

For providers with native schema support, set `responseMimeType("application/json")` plus `responseSchema(...)` or `outputSchema(...)` on `GoogleGenAiChatOptions.builder()` (both builder methods are verified). This is more reliable than format instructions. Gemma models may not support it, so test.

`StructuredOutputValidationAdvisor` (`org.springframework.ai.chat.client.advisor`, 2.0.1) validates the output against a JSON schema and asks the model again on failure. Verified builder methods: `outputType(Class/Type | ParameterizedTypeReference | tools.jackson TypeReference)`, `outputJsonSchema(String)`, `maxRepeatAttempts(int)`, `advisorOrder(int)` and `jsonMapper(JsonMapper)`.

```java
chatClient.prompt().user(message)
        .advisors(StructuredOutputValidationAdvisor.builder().outputType(TicketTriage.class).maxRepeatAttempts(2).build())
        .call().entity(TicketTriage.class);
```

## Rules

1. Use `temperature` 0 to 0.2 for extraction and classification.
2. Keep records flat, and use enums for closed sets.
3. Never stream structured output to the UI. Use `.call()`.
4. Validate the result (Bean Validation, or an enum check) and have a fallback when conversion throws.
5. With thinking enabled, `.entity()` parses `getResult()` (the first generation), which may be a thought. Disable thoughts for structured calls: `.options(GoogleGenAiChatOptions.builder().includeThoughts(false))`.

## Pitfalls

- Records with no-arg-unfriendly types or deep nesting cause conversion failures on smaller models.
- Markdown fences around the JSON. The default `ResponseTextCleaner` handles common cases, so do not hand-parse.
- Using structured output on the streaming path.

## Verify

- Unit test with a mocked `ChatModel` that returns JSON text. Assert that the conversion and the fallback both work.
- `scripts/verify-spring-ai.sh class 'org.springframework.ai.chat.client.ChatClient$CallResponseSpec'`
