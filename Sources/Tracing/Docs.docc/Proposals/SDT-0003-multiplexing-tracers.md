# SDT-0003: multiplexing tracers

Record spans in more than one tracer.

## Overview

- Proposal: SDT-0003
- Author(s): [Vladimir Kukushkin](https://github.com/kukushechkin)
- Status: **Awaiting Review**
- Issue: [swft-distributed-tracing#232](https://github.com/apple/swift-distributed-tracing/issues/232)
- Implementation: TBA

### Introduction

We propose to generalize `withTracer(_:_:)` so that a scope can record spans in more than one tracer.
`withTracer(_:extraRecording:_:)` replaces the active instrument with a tracer and adds recording tracers.
`withTracer(extraRecording:_:)` keeps the active instrument and adds recording tracers.

### Motivation

Two situations need more than one tracer:

1. An application sends its spans to several destinations, such as a remote backend and a local file.
2. A framework adds one more tracer for one scope. The tracer that is already active keeps working, and the
   framework's spans lead back to it.

Neither works today. `withTracer(_:_:)` replaces the active tracer, and ``MultiplexInstrument`` creates spans only
through its first `Tracer` member. Giving every tracer one shared ``InstrumentationContext`` doesn't work either,
because tracers that use the same ``InstrumentationContextKey`` overwrite each other.

Some tracers already support more than one destination. Use that where it exists. This proposal is for the cases where
it doesn't, such as destinations of different types.

### Proposed solution

A request carries one trace identity, so one tracer propagates and the others only record.

- The tracer you pass to `withTracer(_:extraRecording:_:)`, or the active instrument for
  `withTracer(extraRecording:_:)`, injects, extracts and records.
- A tracer in `extraRecording` only records. It has its own `InstrumentationContext`, so tracers that use the same keys
  keep separate hierarchies. Each of its spans links to the propagating tracer's span for the same operation.

#### Use case 1: several tracers in the application

Different destinations get different views of one instrumentation, for example every attribute for an internal backend,
and sensitive data removed or hashed for an external one. The code that creates spans doesn't change.

```swift
try await withTracer(otelTracer, extraRecording: [fileTracer]) {
    try await app.run()
}
```

`withTracer(_:extraRecording:_:)` replaces the active instrument. To keep it, use `withTracer(extraRecording:_:)`. To
cover the whole process, bootstrap `MultiplexTracer(otelTracer, extraRecording: [fileTracer])`.

#### Use case 2: one more tracer for a scope

Libraries are instrumented as is. A framework that owns the request lifecycle can add its own tracer for a scope, and
the application's tracer keeps working:

```swift
func handle(_ request: Request) async throws {
    try await withTracer(extraRecording: [frameworkTracer]) {
        try await withSpan("handle") { _ in
            try await withSpan("step-1") { _ in /* ... */ }
            try await withSpan("step-2") { _ in /* ... */ }
        }
    }
}
```

### Detailed design

````swift
/// Records spans in more tracers for the duration of a synchronous closure, and replaces the active instrument with
/// `tracer`.
///
/// `tracer` injects, extracts and records. Each tracer in `tracers` only records. Without `tracers`, this is
/// `withTracer(_:_:)`. To keep the active instrument, use `withTracer(extraRecording:_:)`.
///
/// ```swift
/// withTracer(otelTracer, extraRecording: [fileTracer]) {
///     withSpan("operation") { _ in }   // emits into `otelTracer` and into `fileTracer`
/// }
/// ```
///
/// - Parameters:
///   - tracer: The tracer that injects, extracts and records.
///   - tracers: The tracers that record in addition to `tracer`. A class instance that is `tracer`, or that is listed
///     twice, is ignored. A value type is never ignored.
///   - operation: The closure to run with the tracers recording.
/// - Returns: The value returned by the closure.
@available(macOS 10.15, iOS 13.0, tvOS 13.0, watchOS 6.0, *)
public func withTracer<Result, Failure: Error>(
    _ tracer: any Tracer,
    extraRecording tracers: [any Tracer],
    _ operation: () throws(Failure) -> Result
) throws(Failure) -> Result

/// Records spans in more tracers for the duration of an asynchronous closure that inherits the caller's isolation,
/// and replaces the active instrument with `tracer`.
///
/// `tracer` injects, extracts and records. Each tracer in `tracers` only records. Without `tracers`, this is
/// `withTracer(_:_:)`. To keep the active instrument, use `withTracer(extraRecording:_:)`.
///
/// ```swift
/// await withTracer(otelTracer, extraRecording: [fileTracer]) {
///     await withSpan("operation") { _ in }   // emits into `otelTracer` and into `fileTracer`
/// }
/// ```
///
/// - Parameters:
///   - tracer: The tracer that injects, extracts and records.
///   - tracers: The tracers that record in addition to `tracer`. A class instance that is `tracer`, or that is listed
///     twice, is ignored. A value type is never ignored.
///   - operation: The async closure to run with the tracers recording.
/// - Returns: The value returned by the closure.
@available(macOS 10.15, iOS 13.0, tvOS 13.0, watchOS 6.0, *)
public nonisolated(nonsending) func withTracer<Result, Failure: Error>(
    _ tracer: any Tracer,
    extraRecording tracers: [any Tracer],
    _ operation: nonisolated(nonsending) () async throws(Failure) -> Result
) async throws(Failure) -> Result

/// Records spans in more tracers for the duration of a synchronous closure, and keeps the active instrument.
///
/// The active instrument keeps injecting and extracting, and the tracers that already record keep recording. Each
/// tracer in `tracers` only records.
///
/// ```swift
/// withTracer(extraRecording: [frameworkTracer]) {
///     withSpan("framework-operation") { _ in }   // emits into the active tracer and into `frameworkTracer`
/// }
/// ```
///
/// - Parameters:
///   - tracers: The tracers to add to the recording tracers for the duration of `operation`. A class instance that
///     already records is ignored.
///   - operation: The closure to run with the tracers added.
/// - Returns: The value returned by the closure.
@available(macOS 10.15, iOS 13.0, tvOS 13.0, watchOS 6.0, *)
public func withTracer<Result, Failure: Error>(
    extraRecording tracers: [any Tracer],
    _ operation: () throws(Failure) -> Result
) throws(Failure) -> Result

/// Records spans in more tracers for the duration of an asynchronous closure that inherits the caller's isolation,
/// and keeps the active instrument.
///
/// The active instrument keeps injecting and extracting, and the tracers that already record keep recording. Each
/// tracer in `tracers` only records.
///
/// ```swift
/// await withTracer(extraRecording: [frameworkTracer]) {
///     await withSpan("framework-operation") { _ in }   // emits into the active tracer and into `frameworkTracer`
/// }
/// ```
///
/// - Parameters:
///   - tracers: The tracers to add to the recording tracers for the duration of `operation`. A class instance that
///     already records is ignored.
///   - operation: The async closure to run with the tracers added.
/// - Returns: The value returned by the closure.
@available(macOS 10.15, iOS 13.0, tvOS 13.0, watchOS 6.0, *)
public nonisolated(nonsending) func withTracer<Result, Failure: Error>(
    extraRecording tracers: [any Tracer],
    _ operation: nonisolated(nonsending) () async throws(Failure) -> Result
) async throws(Failure) -> Result

/// A ``Tracer`` that creates spans in the propagating instrument's tracer and in recording tracers.
///
/// The propagating instrument works as if it were the only instrument. It injects and extracts, and the first tracer
/// inside it creates the spans whose context is the ambient ``InstrumentationContext``. That tracer records spans
/// too.
///
/// Each recording tracer has its own context, so tracers that share an ``InstrumentationContextKey`` keep separate
/// hierarchies. A recording tracer only records spans. Each of its spans has a link to the propagating tracer's span
/// for the same operation. The propagating instrument doesn't know about the recording tracers.
///
/// A recording tracer starts from an empty context, so it doesn't see the remote parent or baggage. Its links hold the
/// propagating tracer's context, and it can export them only if it understands that tracer's context keys.
///
/// `withTracer(_:extraRecording:_:)` and `withTracer(extraRecording:_:)` create a `MultiplexTracer` for a scope. You
/// can also create one with ``init(_:extraRecording:)``, for example to bootstrap it. Use ``contexts(in:)`` to read
/// the context of every tracer.
@available(macOS 10.15, iOS 13, tvOS 13, watchOS 6, *)  // for TaskLocal InstrumentationContext
public struct MultiplexTracer {
    /// Creates a `MultiplexTracer` that records spans in `tracer` and in `tracers`.
    ///
    /// `tracer` injects, extracts and records. Each tracer in `tracers` only records.
    ///
    /// ```swift
    /// InstrumentationSystem.bootstrap(MultiplexTracer(otelTracer, extraRecording: [fileTracer]))
    /// ```
    ///
    /// - Parameters:
    ///   - tracer: The tracer that injects, extracts and records.
    ///   - tracers: The tracers that record in addition to `tracer`. A class instance that is `tracer`, or that is
    ///     listed twice, is ignored. A value type is never ignored.
    public init(_ tracer: any Tracer, extraRecording tracers: [any Tracer]) {
        self.init(propagating: tracer, recording: tracers)
    }

    /// Returns every tracer with the context it uses in `context`, the propagating tracer first.
    ///
    /// `context` is the ambient context, for example `InstrumentationContext.current` inside a scope. A tracer that
    /// has not started a span in `context` has an empty context.
    ///
    /// A log metadata provider can use this to read the context of one tracer:
    ///
    /// ```swift
    /// let entry = (InstrumentationSystem.tracer as? MultiplexTracer)?
    ///     .contexts(in: InstrumentationContext.current ?? .topLevel)
    ///     .first(where: { $0.tracer is FrameworkTracer })
    /// ```
    public func contexts(
        in context: InstrumentationContext
    ) -> [(tracer: any Tracer, context: InstrumentationContext)]
}

@available(macOS 10.15, iOS 13, tvOS 13, watchOS 6, *)
extension MultiplexTracer: Tracer {
    /// A span that wraps the span of every tracer.
    public typealias Span = MultiplexSpan

    /// Starts a span in the propagating tracer and in every recording tracer.
    ///
    /// The propagating tracer starts from `context`. Each recording tracer starts from its own context, which is
    /// empty for its first span. While a tracer runs, `InstrumentationContext.current` is the context it starts from.
    public func startSpan<Instant: TracerInstant>(
        _ operationName: String,
        context: @autoclosure () -> InstrumentationContext,
        ofKind kind: SpanKind,
        at instant: @autoclosure () -> Instant,
        function: String,
        file fileID: String,
        line: UInt
    ) -> MultiplexSpan

    /// Returns the active spans identified by `context` in every tracer, bundled into one ``MultiplexSpan``, or
    /// `nil` if none of them have one.
    public func activeSpan(identifiedBy context: InstrumentationContext) -> MultiplexSpan?

    /// Forwards `forceFlush()` to every tracer.
    public func forceFlush()

    /// Injects into `carrier` using the propagating instrument. The recording tracers don't inject.
    public func inject<Carrier, Inject>(
        _ context: InstrumentationContext,
        into carrier: inout Carrier,
        using injector: Inject
    )
    where Inject: Injector, Carrier == Inject.Carrier

    /// Extracts values from `carrier` using the propagating instrument. The recording tracers don't extract.
    public func extract<Carrier, Extract>(
        _ carrier: Carrier,
        into context: inout InstrumentationContext,
        using extractor: Extract
    )
    where Extract: Extractor, Carrier == Extract.Carrier
}

/// A ``Span`` that applies every operation to the span of every tracer a ``MultiplexTracer`` wraps.
///
/// Reads of `operationName` and `attributes` come from the propagating tracer's span, or from the first recording
/// tracer's span if there is no propagating tracer. A change applies to all wrapped spans as one step, so concurrent
/// changes can't leave the wrapped spans different. A wrapped span must not call back into the `MultiplexSpan` during
/// a change. A `MultiplexSpan` from `activeSpan(identifiedBy:)` has its own lock.
@available(macOS 10.15, iOS 13, tvOS 13, watchOS 6, *)  // for TaskLocal InstrumentationContext
public struct MultiplexSpan {
    /// The propagating tracer's context, which also carries the contexts of the recording tracers.
    public let context: InstrumentationContext
}

@available(macOS 10.15, iOS 13, tvOS 13, watchOS 6, *)
extension MultiplexSpan: Tracing.Span {
    /// The first span's operation name. Setting it renames every span.
    public var operationName: String { get nonmutating set }

    /// The first span's attributes. Setting it applies only the changes, to every span. As with any span, setting one
    /// attribute reads and writes the whole value, so concurrent changes to different attributes can lose one.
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

The change is additive. `withTracer(_:_:)` keeps its behavior.

### Future directions

- A recording tracer could also inject and extract with its own context, for tracers that use different header names.
- A narrower protocol for tracers that only record spans could drop the `inject` and `extract` requirements.

### Alternatives considered

**One function with an instrument as the first argument, which defaults to the active instrument.** It would accept a
propagator-only instrument, and a scope around such an instrument creates no spans. `SDT-0001` rejected the same
thing for `withInstrument(_:_:)`.

**Share one context among all tracers.** Tracers that share a key overwrite each other.

**Every tracer injects.** Tracers that use the same header overwrite each other, and downstream services receive an
ambiguous identity.
