# SDT-0002: multiplexing tracers

`MultiplexTracer` and `MultiplexSpan`, letting a single task-local or bootstrapped `Tracer` genuinely combine
several tracers — each keeping its own independent hierarchy — plus propagation-only instruments.

## Overview

- Proposal: SDT-0002
- Author(s): [Vladimir Kukushkin](https://github.com/kukushechkin)
- Status: **In Review**
- Issue: _TBD — to be filed alongside opening this proposal for community discussion._
- Implementation: on the `SDT-0001-task-local-instrument-implementation` branch
- Depends on: [SDT-0001](SDT-0001-task-local-instrument.md) (`withTracer(_:_:)`)

### Introduction

This proposal adds ``MultiplexTracer`` and ``MultiplexSpan``. `MultiplexTracer` wraps any number of tracers,
plus optional propagation-only instruments, as a single ``Tracer`` — usable with SDT-0001's `withTracer(_:_:)`
task-locally, or with ``InstrumentationSystem/bootstrap(_:)`` process-wide, since it's itself an ``Instrument``.
Each wrapped tracer keeps its own independent span/trace IDs and hierarchy; the "same" logical operation is
recorded correctly in every backend at once.

### Motivation

SDT-0001's `withTracer(_:_:)` only accepts a ``Tracer``, not an arbitrary ``Instrument`` — deliberately, since
scoping a propagation-only `Instrument` on its own was never useful (span creation would silently resolve to
``NoOpTracer``). But ``MultiplexInstrument`` is not a `Tracer`, so it can't be scoped with `withTracer(_:_:)`
either, leaving no task-local way to combine a tracer with extra propagators, or several tracers, in one scope.

Bootstrapping a `MultiplexInstrument` doesn't close this gap process-wide either, because `MultiplexInstrument`
doesn't really support multiple *tracers* today: ``InstrumentationSystem/tracer`` resolves it by finding the
**first** `Tracer` among its members (`_findInstrument` → `MultiplexInstrument.firstInstrument(where:)`) and
using only that one for span creation. `MultiplexInstrument([otelTracer, appleSignposter])` bootstrapped
expecting spans in both only ever produces spans through `otelTracer` — `appleSignposter`'s `extract`/`inject`
still run, but it never creates a span through `withSpan`/`startSpan`.

### Proposed solution

``MultiplexTracer`` wraps any number of real tracers plus optional propagation-only instruments, and fans span
creation out to all of them:

```swift
try await withTracer(MultiplexTracer(tracers: [otelTracer, appleSignposter])) {
    try await subsystem.run()
}
// or, process-wide, since MultiplexTracer is itself an Instrument:
InstrumentationSystem.bootstrap(MultiplexTracer(tracers: [otelTracer, appleSignposter]))
```

`startSpan` returns a ``MultiplexSpan`` holding one real span per wrapped tracer; every mutating operation —
`setStatus`, `addEvent`, `addLink`, `recordError`, `end`, renaming, setting attributes — fans out to all of
them. `inject`/`extract` fan out to every wrapped tracer and every member of `otherInstruments`.

Each tracer mints its own span/trace IDs independently — there is no way to force two unrelated `Tracer`
implementations to agree on one ID, and this proposal doesn't try to. What it does guarantee is that every
tracer's own identifying information reaches every span this operation creates, in every backend, correctly —
see Detailed design for how.

### Detailed design

````swift
/// A ``Tracer`` that creates spans through every tracer it wraps — bundled into one ``MultiplexSpan`` — while
/// also fanning propagation (`inject` / `extract`) out to additional instruments.
///
/// ``withTracer(_:_:)`` only accepts a ``Tracer``, so a plain ``MultiplexInstrument`` can't be scoped with it
/// directly. `MultiplexTracer` closes that gap and, unlike wrapping one tracer, genuinely supports several —
/// each keeps its own span/trace IDs and hierarchy, so the "same" operation is recorded correctly in every
/// backend.
///
/// ```swift
/// try await withTracer(MultiplexTracer(tracers: [otelTracer, appleSignposter])) {
///     try await subsystem.run()
/// }
/// ```
///
/// `inject` and `extract` fan out to every wrapped tracer and every member of `otherInstruments`. `forceFlush()`
/// forwards to every wrapped tracer; `otherInstruments` aren't flushed, since `Instrument` has no `forceFlush`
/// requirement.
@available(macOS 10.15, iOS 13, tvOS 13, watchOS 6, *)  // for TaskLocal ServiceContext
public struct MultiplexTracer {
    /// Wraps `tracers` for span creation and propagation, plus `otherInstruments` for propagation only.
    ///
    /// - Parameters:
    ///   - tracers: The tracers used for span creation, and the first instruments `inject` / `extract` run on.
    ///   - otherInstruments: Additional instruments that only participate in propagation.
    public init(tracers: [any Tracer], otherInstruments: [any Instrument] = [])
}

@available(macOS 10.15, iOS 13, tvOS 13, watchOS 6, *)
extension MultiplexTracer: Tracer {
    /// The type of span produced by fanning out to every wrapped tracer.
    public typealias Span = MultiplexSpan

    /// Starts a span through every tracer, threading each one's resulting context into the next as its parent.
    public func startSpan<Instant: TracerInstant>(
        _ operationName: String,
        context: @autoclosure () -> ServiceContext,
        ofKind kind: SpanKind,
        at instant: @autoclosure () -> Instant,
        function: String,
        file fileID: String,
        line: UInt
    ) -> MultiplexSpan

    /// Returns the active spans identified by `context` across every member of `tracers`, bundled into one
    /// ``MultiplexSpan``, or `nil` if none of them have one.
    public func activeSpan(identifiedBy context: ServiceContext) -> MultiplexSpan?

    /// Forwards `forceFlush()` to every member of `tracers`. `otherInstruments` aren't flushed: `Instrument`
    /// has no `forceFlush` requirement.
    public func forceFlush()

    /// Injects `context` into `carrier` using every tracer, then every other instrument, in order.
    public func inject<Carrier, Inject>(_ context: ServiceContext, into carrier: inout Carrier, using injector: Inject)
    where Inject: Injector, Carrier == Inject.Carrier

    /// Extracts values from `carrier` into `context` using every tracer, then every other instrument, in order.
    public func extract<Carrier, Extract>(
        _ carrier: Carrier,
        into context: inout ServiceContext,
        using extractor: Extract
    )
    where Extract: Extractor, Carrier == Extract.Carrier
}
````

`startSpan` doesn't hand every tracer the same flat input context — it **chains**: tracer `i`'s own resulting
context becomes tracer `i+1`'s parent context. A well-behaved tracer's `startSpan` is additive (returns the
incoming context plus its own key, never erasing what's already there — already required for correct
single-tracer nested spans), and a tracer only ever reads and writes its own ``ServiceContextKey``s, so handing
tracer `i+1` a context that already carries tracer `i`'s key is indistinguishable, from tracer `i+1`'s point of
view, from handing it the plain original context. The only observable effect is that the final accumulated
value carries every tracer's own identifying data forward for children — a real merge, with zero coupling
between tracer implementations and no generic `ServiceContext` merge operation required (there isn't one: its
storage is a private, type-keyed dictionary, with no public way to copy an unknown key from one context into
another):

````swift
/// A ``Span`` that fans every operation out to the concrete span of every tracer a ``MultiplexTracer`` wraps.
///
/// Reads (`operationName`, `attributes`, `isRecording`) reflect the first wrapped span; every mutating
/// operation fans out to all of them. `context` comes from threading each tracer's own resulting context
/// into the next tracer's call as its parent — since a tracer only reads and writes its own
/// ``ServiceContextKey``s, this carries every tracer's own identifying data forward for children, with no
/// generic `ServiceContext` merge needed.
@available(macOS 10.15, iOS 13, tvOS 13, watchOS 6, *)  // for TaskLocal ServiceContext
public struct MultiplexSpan {
    /// The context produced by threading every wrapped tracer's own `startSpan` call through the next.
    public let context: ServiceContext
}

@available(macOS 10.15, iOS 13, tvOS 13, watchOS 6, *)
extension MultiplexSpan: Tracing.Span {
    public var operationName: String {
        get
        nonmutating set
    }

    public var attributes: SpanAttributes {
        get
        nonmutating set
    }

    public var isRecording: Bool { get }

    public func setStatus(_ status: SpanStatus)

    public func addEvent(_ event: SpanEvent)

    public func addLink(_ link: SpanLink)

    public func recordError<Instant: TracerInstant>(
        _ error: Error,
        attributes: SpanAttributes,
        at instant: @autoclosure () -> Instant
    )

    public func end<Instant: TracerInstant>(at instant: @autoclosure () -> Instant)
}
````

Both live in the Tracing module (`Sources/Tracing/MultiplexTracer.swift`, `Sources/Tracing/MultiplexSpan.swift`),
not next to ``MultiplexInstrument`` in Instrumentation, for the same module-boundary reason as `withTracer(_:_:)`:
they need to know about ``Tracer`` and `Span`, which Instrumentation has no dependency on. `startSpan` dispatches
through `startAnySpan` — the non-deprecated shim `extension Tracer` provides — rather than calling `startSpan`
directly on an `any Tracer` value, mirroring how the free-function
`startSpan(_:context:ofKind:at:function:file:line:)` already resolves through `InstrumentationSystem.tracer`.
`inject`/`extract` delegate entirely to an internal ``MultiplexInstrument`` built from `tracers + otherInstruments`
— no propagation logic is duplicated.

#### A diagnostic for `MultiplexInstrument` holding multiple tracers

Rather than changing `MultiplexInstrument`'s own discovery behavior (see Alternatives considered),
``InstrumentationSystem/tracer`` and `.legacyTracer` now print a one-time, process-wide diagnostic when the
active instrument is a `MultiplexInstrument` holding more than one `Tracer` — nudging toward `MultiplexTracer`
instead of leaving the "only the first ever gets spans" behavior silent:

```swift
extension MultiplexInstrument {
    /// The number of direct members satisfying `predicate`. Lets the Tracing module detect a
    /// `MultiplexInstrument` holding more than one `Tracer`.
    package func count(where predicate: (Instrument) -> Bool) -> Int
}
```

`count(where:)` lives in the Instrumentation module (`Sources/Instrumentation/MultiplexInstrument.swift`), next
to the existing `firstInstrument(where:)` it mirrors, and is `package`-visible so the Tracing-module diagnostic
can call it without `MultiplexInstrument` itself ever needing to know what a `Tracer` is — only the *caller* of
`count(where:)` supplies a `Tracer`-aware predicate. The diagnostic itself is a private, lock-protected,
warn-once-per-process helper in `Sources/Tracing/InstrumentationSystem+Tracing.swift`, printed via plain
`print(...)` (no Foundation dependency, keeping the Tracing module's WASI compatibility).

### API stability

- Purely additive: two new types (`MultiplexTracer`, `MultiplexSpan`) and one new `package`-visible method on
  `MultiplexInstrument`. Existing signatures are unchanged.
- Behavioral change, opt-in by construction: `InstrumentationSystem.tracer`/`.legacyTracer` now print a
  one-time diagnostic to standard output when the active instrument is a `MultiplexInstrument` holding more
  than one `Tracer`. Return values are unaffected — this is observable only as console output, and only for
  applications already relying on the previously-undocumented "first tracer wins" behavior.
- `MultiplexTracer.startSpan` chains through every wrapped tracer sequentially — no additional task-local
  reads beyond what `MultiplexTracer` itself is already handling; cost scales with the number of wrapped
  tracers, same as calling each of them directly would.

### Future directions

- **Merging with whatever is already active.** `MultiplexTracer` requires the caller to explicitly hold every
  tracer they want combined; there's no helper yet for "augment whatever is currently active" — reading
  ``InstrumentationSystem/instrument``, checking whether it's already a `Tracer`, and wrapping it into a new
  `MultiplexTracer` alongside an additional tracer, in one step. Callers who want that today have to spell out
  the `InstrumentationSystem.instrument`-then-wrap sequence by hand.
- **Caller control over chaining order.** Today, `tracers`' array order is chaining order, and thus determines
  which tracer's context contribution "arrived first." No use case has required more control than that so far.
- **Partial `activeSpan` results.** `MultiplexTracer.activeSpan(identifiedBy:)` bundles whichever wrapped
  tracers return non-nil, silently dropping ones that don't implement it (most don't; it has a `nil`-returning
  default). Whether partial results should be surfaced differently is open.

### Alternatives considered

**Changing `MultiplexInstrument`'s own discovery to fan out.** Have ``InstrumentationSystem/tracer`` construct
a `MultiplexTracer` on the fly whenever it finds a bootstrapped `MultiplexInstrument` with more than one
`Tracer` member, instead of resolving only the first. Rejected: it's a behavior change with real compatibility
risk (anyone depending, even accidentally, on "only the first tracer gets spans, the rest just propagate")
for a gap that already has a purpose-built fix — bootstrapping a `MultiplexTracer` directly already works
today, since it's itself an `Instrument`.

**Fixing `MultiplexInstrument` itself to support fan-out span creation.** Give `MultiplexInstrument` the same
chaining/`MultiplexSpan` treatment directly. Rejected — not a complexity tradeoff but a hard module boundary:
`MultiplexInstrument` lives in the Instrumentation module, which has no dependency on Tracing, and `Instrument`
as a protocol has no concept of `Span`/`startSpan` at all. There is nothing to fan span creation out *to* from
where `MultiplexInstrument` lives. The only ways around that are moving `MultiplexInstrument` into Tracing
(breaking pure-propagation consumers who depend on Instrumentation alone) or duplicating it — both worse than
today's split, where `MultiplexTracer` already delegates all of its propagation logic to an internal
`MultiplexInstrument`.

**Generic over one concrete tracer, type-erasing nothing.** An earlier shape of this proposal made
`MultiplexTracer<Underlying: Tracer>` generic over exactly one tracer (`Span = Underlying.Span`, no type
erasure) plus `otherInstruments` for propagation-only extras. Rejected/superseded: it didn't actually support
multiple *real* tracers — the same limitation `MultiplexInstrument` already has — which is the actual problem
this proposal exists to solve. Containing the necessary type erasure inside `MultiplexSpan` (an array of
`any Tracing.Span`) instead of at the `Tracer.Span` associated-type level gets genuine multi-tracer support
without paying for it at every call site.

**Merging contexts via a positional array or an identity-keyed dictionary.** Before settling on chaining,
two designs were considered for producing `MultiplexSpan.context`: storing `[ServiceContext]` under a new
`ServiceContextKey`, indexed by tracer position; and storing a dictionary keyed by a token identifying either
the tracer or the specific `MultiplexTracer` configuration. Both were rejected. The positional array breaks
when the wrapped tracer list changes between a parent scope and a nested one (e.g. adding one tracer for an
inner `withTracer` invalidates continuity for tracers that didn't change, since their old entries no longer
align by index). A dictionary keyed by tracer identity is fragile — value-type tracers have no stable
identity, and two tracers of the same concrete type collide on a type-based key; keyed by multiplex identity
instead, it's too coarse — any change to the tracer list creates a new identity, so *every* wrapped tracer
loses continuity, not just the one that changed. Chaining sidesteps identity entirely: it relies only on each
tracer already being additive, a property required for correctness even without multiplexing.
