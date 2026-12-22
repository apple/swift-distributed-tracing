# SDT-0003: multiplexing tracers

Use several tracers at once, each one propagating its own context.

## Overview

- Proposal: SDT-0003
- Author(s): [Vladimir Kukushkin](https://github.com/kukushechkin)
- Status: **Awaiting Review**
- Issue: [swft-distributed-tracing#232](https://github.com/apple/swift-distributed-tracing/issues/232)
- Implementation: TBA

### Introduction

We propose `MultiplexTracer`, a tracer that wraps a list of tracers. You install it with the existing
`withTracer(_:_:)` or `InstrumentationSystem.bootstrap(_:)`.

### Motivation

Two situations need more than one tracer:

1. A service calls other services that expect different tracing systems. It sends one system's context to the first
   service, another system's context to the second, and both to the third.
2. A framework adds one more tracer for a scope. The tracer that is already active keeps working.

Neither works today. `withTracer(_:_:)` takes one tracer.

`MultiplexInstrument` is related. It does not handle several tracers correctly, because it creates spans only through
its first tracer. This proposal does not change that behavior. The change could break existing applications.

Several destinations for one tracer are not a goal. Use the tracer's own support for them where it exists.

### Proposed solution

`MultiplexTracer` takes a list of tracers and acts as one tracer.

- A span starts in every tracer, in list order. Each tracer receives the context that the tracers before it produced.
  The context it returns is merged into that context, and the merged context goes to the next tracer.
- `inject` and `extract` run on every tracer, in list order. Every tracer writes its own context into the carrier.
- A tracer can add or replace an entry of the context, but it can't remove one.

> Tracers are expected to store their context under keys of their own, and to write their own carrier keys. If two
tracers share a key, the later tracer wins. Avoiding that is up to the user.

#### Use case 1: propagating to different services

```swift
InstrumentationSystem.bootstrap(MultiplexTracer([otelTracer, xrayTracer]))   // every span goes to both tracers
```

For an outgoing call, inject with the tracers that the other service understands: `MultiplexTracer([otelTracer])` for
one service, `MultiplexTracer([xrayTracer])` for another, and the active tracer for a service that understands both.

#### Use case 2: one more tracer for a scope

Libraries are instrumented and not expected to have opinion about tracers. A framework that owns the request lifecycle
can add its own tracer for a scope, and the application's tracer keeps working. If the application bootstraps
a `MultiplexInstrument`, the tracer that keeps working is the first tracer of that instrument. The other members, such
as a propagator, are not part of the scope:

```swift
func handle(_ request: Request) async throws {
    try await withTracer(MultiplexTracer([InstrumentationSystem.tracer, frameworkTracer])) {
        try await withSpan("handle") { _ in
            try await withSpan("step-1") { _ in /* ... */ }
            try await withSpan("step-2") { _ in /* ... */ }
        }
    }
}
```

### Detailed design

````swift
/// A ``Tracer`` that creates a span in every tracer of a list, and propagates through every tracer of the list.
///
/// Each tracer is expected to keep its own context under its own `InstrumentationContextKey` types. The tracers run
/// in list order. A tracer receives the context that the tracers before it produced, and the context it returns is
/// merged into that context. A tracer can add or replace an entry, but it can't remove one. If two tracers use the same
/// key, the value of the later tracer wins.
///
/// `inject` and `extract` run on every tracer in list order. If two tracers write the same carrier key, the later
/// tracer wins. A tracer that is in the list twice, directly or inside another `MultiplexTracer`, creates two spans for
/// each operation.
///
/// ```swift
/// withTracer(MultiplexTracer([InstrumentationSystem.tracer, frameworkTracer])) {
///     withSpan("operation") { _ in }   // emits into both tracers
/// }
/// ```
@available(macOS 10.15, iOS 13, tvOS 13, watchOS 6, *)  // for TaskLocal InstrumentationContext
public struct MultiplexTracer {
    /// Creates a `MultiplexTracer` from `tracers`.
    ///
    /// - Parameter tracers: The tracers, in the order in which they run.
    public init(_ tracers: [any Tracer])
}

@available(macOS 10.15, iOS 13, tvOS 13, watchOS 6, *)
extension MultiplexTracer: Tracer {
    /// A span that wraps the span of every tracer.
    public typealias Span = MultiplexSpan

    /// Starts a span in every tracer, in list order.
    ///
    /// Each tracer starts from `context` merged with the contexts that the tracers before it returned. The span's
    /// context is the result of merging the contexts of all tracers.
    public func startSpan<Instant: TracerInstant>(
        _ operationName: String,
        context: @autoclosure () -> InstrumentationContext,
        ofKind kind: SpanKind,
        at instant: @autoclosure () -> Instant,
        function: String,
        file fileID: String,
        line: UInt
    ) -> MultiplexSpan

    /// Returns the active spans identified by `context` in every tracer, bundled into one ``MultiplexSpan``, or `nil`
    /// if none of them have one. The result wraps only the spans that the tracers found, and its context is `context`.
    public func activeSpan(identifiedBy context: InstrumentationContext) -> MultiplexSpan?

    /// Forwards `forceFlush()` to every tracer, one after the other in list order.
    public func forceFlush()

    /// Injects into `carrier` using every tracer, in list order.
    public func inject<Carrier, Inject>(
        _ context: InstrumentationContext,
        into carrier: inout Carrier,
        using injector: Inject
    )
    where Inject: Injector, Carrier == Inject.Carrier

    /// Extracts values from `carrier` using every tracer, in list order.
    ///
    /// Each tracer extracts into `context` merged with what the tracers before it extracted. A tracer can add or
    /// replace an entry, but it can't remove one.
    public func extract<Carrier, Extract>(
        _ carrier: Carrier,
        into context: inout InstrumentationContext,
        using extractor: Extract
    )
    where Extract: Extractor, Carrier == Extract.Carrier
}

/// A ``Span`` that applies every operation to the span of every tracer a ``MultiplexTracer`` wraps.
///
/// Every wrapped span is treated the same. A change goes to each wrapped span in list order. The change is not atomic
/// across the wrapped spans. If tasks change one `MultiplexSpan` at the same time, the wrapped spans can end with
/// different values. A `MultiplexSpan` is as safe to use from several tasks as the wrapped spans are.
///
/// Reading `attributes` gives the attributes of all wrapped spans. Reading `operationName` gives the name of the first
/// span.
@available(macOS 10.15, iOS 13, tvOS 13, watchOS 6, *)  // for TaskLocal InstrumentationContext
public struct MultiplexSpan {
    /// The context of the span, which merges the contexts that the tracers returned.
    public let context: InstrumentationContext
}

@available(macOS 10.15, iOS 13, tvOS 13, watchOS 6, *)
extension MultiplexSpan: Tracing.Span {
    /// The operation name of the first wrapped span. Setting it renames every span.
    public var operationName: String { get nonmutating set }

    /// The attributes of all wrapped spans. When two spans have the same name, the value of the later span is used.
    ///
    /// Setting `attributes` writes only the changes, to every wrapped span. The setter compares the new value with the
    /// attributes of all wrapped spans at the time it runs. It does not write a name whose value equals the value in
    /// that comparison. A span that holds another value for that name, or no value, keeps its state. As with any span,
    /// setting one attribute reads and writes the whole value, so concurrent changes to different attributes can lose
    /// one.
    public var attributes: SpanAttributes { get nonmutating set }

    /// `true` if any wrapped span is recording.
    public var isRecording: Bool { get }

    /// Sets `status` on every wrapped span.
    public func setStatus(_ status: SpanStatus)

    /// Adds `event` to every wrapped span.
    public func addEvent(_ event: SpanEvent)

    /// Adds `link` to every wrapped span.
    public func addLink(_ link: SpanLink)

    /// Records `error` on every wrapped span.
    public func recordError<Instant: TracerInstant>(
        _ error: Error,
        attributes: SpanAttributes,
        at instant: @autoclosure () -> Instant
    )

    /// Ends every wrapped span.
    public func end<Instant: TracerInstant>(at instant: @autoclosure () -> Instant)
}
````

### API stability

The change is additive.

### Alternatives considered

**Make `MultiplexInstrument` create spans in every tracer.** It would fix the same problem. It also changes the behavior
of applications that bootstrap a `MultiplexInstrument` with several tracers today.

**An `adding:` variant of `withTracer`.** It needs a rule for an active tracer that is already a multiplexer. An
explicit list needs none.

**One tracer propagates and the others only record, each in a context of its own.** It protects tracers that share a
key, but only one tracer's context reaches the carrier, so it can't propagate to several systems.
