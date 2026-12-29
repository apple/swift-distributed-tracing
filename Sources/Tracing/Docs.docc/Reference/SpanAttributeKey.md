# ``Tracing/SpanAttributeKey``

## Overview

Define a computed property on ``SpanAttribute`` to access a named attribute using dot syntax on ``SpanAttributes``.
For example, the following key maps the Swift property `httpMethod` to the attribute name `http.request.method`.

```swift
import Tracing

extension SpanAttribute {
    var httpMethod: SpanAttributeKey<String> { "http.request.method" }
}

func setMethod(_ method: String, on span: any Span) {
    span.attributes.httpMethod = .string(method)
}
```

The dynamic member on ``SpanAttributes`` accepts a ``SpanAttribute`` value.
A string literal such as `"GET"` works directly because ``SpanAttribute`` conforms to `ExpressibleByStringLiteral`.
For a `String` variable, use `.string(method)` as shown above.

## Topics

### Creating span attribute keys

- ``init(name:)``
- ``init(stringLiteral:)``

### Inspecting span attribute keys

- ``name``
