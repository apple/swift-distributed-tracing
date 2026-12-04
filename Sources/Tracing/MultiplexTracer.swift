//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift Distributed Tracing open source project
//
// Copyright (c) 2020-2025 Apple Inc. and the Swift Distributed Tracing project authors
// Licensed under Apache License v2.0
//
// See LICENSE.txt for license information
// See CONTRIBUTORS.txt for the list of Swift Distributed Tracing project authors
//
// SPDX-License-Identifier: Apache-2.0
//
//===----------------------------------------------------------------------===//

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
    fileprivate let propagating: any Instrument
    fileprivate let propagatingTracer: (any Tracer)?
    fileprivate let recording: [Recording]

    /// Creates a `MultiplexTracer` with `propagating` as the propagating instrument and `tracers` as recording
    /// tracers. If `propagating` is a `MultiplexTracer`, the result keeps its recording tracers.
    ///
    /// A class instance that already records, or that is the propagating tracer, is ignored. A value type has no
    /// identity, so it is never ignored.
    init(propagating: any Instrument, recording tracers: [any Tracer]) {
        let propagatingTracer: (any Tracer)?
        let existing: [Recording]
        if let multiplex = propagating as? MultiplexTracer {
            self.propagating = multiplex.propagating
            propagatingTracer = multiplex.propagatingTracer
            existing = multiplex.recording
        } else {
            self.propagating = propagating
            propagatingTracer = Self.tracer(in: propagating)
            existing = []
        }
        var seen = Set((existing.map(\.tracer) + [propagatingTracer].compactMap { $0 }).compactMap(Self.objectID))
        var added: [Recording] = []
        for tracer in tracers {
            if let id = Self.objectID(tracer), !seen.insert(id).inserted { continue }
            added.append(Recording(id: RecordingID(), tracer: tracer))
        }
        self.propagatingTracer = propagatingTracer
        self.recording = existing + added
    }

    /// The identity of `tracer` if it is a class instance, and `nil` for a value type.
    private static func objectID(_ tracer: any Tracer) -> ObjectIdentifier? {
        Swift.type(of: tracer) is AnyClass ? ObjectIdentifier(tracer as AnyObject) : nil
    }

    /// The first tracer inside `instrument`, found the way `InstrumentationSystem.tracer` finds it. A ``NoOpTracer``
    /// creates no spans, so it counts as no tracer.
    private static func tracer(in instrument: any Instrument) -> (any Tracer)? {
        let found = InstrumentationSystem.firstInstrument(in: instrument, where: { $0 is any Tracer }) as? any Tracer
        return found is NoOpTracer ? nil : found
    }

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
    ) -> [(tracer: any Tracer, context: InstrumentationContext)] {
        let stored = context[RecordingContextsKey.self]
        var result: [(tracer: any Tracer, context: InstrumentationContext)] = []
        if let tracer = self.propagatingTracer {
            result.append((tracer: tracer, context: context.withoutRecordingContexts))
        }
        for recording in self.recording {
            result.append((tracer: recording.tracer, context: stored?.contexts[recording.id] ?? .topLevel))
        }
        return result
    }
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
    ) -> MultiplexSpan {
        let instant = instant()
        let incoming = context()
        let incomingContexts = incoming[RecordingContextsKey.self]
        var resulting = incoming.withoutRecordingContexts
        var linkTarget: InstrumentationContext?
        var updatedContexts = incomingContexts ?? RecordingContexts()
        var spans: [any Tracing.Span] = []
        spans.reserveCapacity(self.recording.count + 1)

        if let tracer = self.propagatingTracer {
            // A combined tracer needs the recording contexts to continue its own recording tracers.
            let propagatingContext = tracer is MultiplexTracer ? incoming : resulting
            let span = InstrumentationContext.withValue(propagatingContext) {
                tracer.startAnySpan(
                    operationName,
                    context: propagatingContext,
                    ofKind: kind,
                    at: instant,
                    function: function,
                    file: fileID,
                    line: line
                )
            }
            if tracer is MultiplexTracer, let inner = span.context[RecordingContextsKey.self] {
                updatedContexts = inner
            }
            resulting = span.context
            linkTarget = span.context.withoutRecordingContexts
            spans.append(span)
        }

        for recording in self.recording {
            let recordingContext = incomingContexts?.contexts[recording.id] ?? .topLevel
            let span = InstrumentationContext.withValue(recordingContext) {
                recording.tracer.startAnySpan(
                    operationName,
                    context: recordingContext,
                    ofKind: kind,
                    at: instant,
                    function: function,
                    file: fileID,
                    line: line
                )
            }
            if let linkTarget {
                span.addLink(SpanLink(context: linkTarget, attributes: [:]))
            }
            updatedContexts.contexts[recording.id] = span.context
            spans.append(span)
        }

        if !updatedContexts.contexts.isEmpty {
            resulting[RecordingContextsKey.self] = updatedContexts
        }
        return MultiplexSpan(context: resulting, spans: spans)
    }

    /// Returns the active spans identified by `context` in every tracer, bundled into one ``MultiplexSpan``, or
    /// `nil` if none of them have one.
    public func activeSpan(identifiedBy context: InstrumentationContext) -> MultiplexSpan? {
        let contexts = context[RecordingContextsKey.self]
        var spans: [any Tracing.Span] = []
        if let tracer = self.propagatingTracer {
            let propagatingContext = tracer is MultiplexTracer ? context : context.withoutRecordingContexts
            if let span = InstrumentationContext.withValue(
                propagatingContext,
                operation: {
                    tracer.activeSpan(identifiedBy: propagatingContext)
                }
            ) {
                spans.append(span)
            }
        }
        for recording in self.recording {
            let recordingContext = contexts?.contexts[recording.id] ?? .topLevel
            if let span = InstrumentationContext.withValue(
                recordingContext,
                operation: {
                    recording.tracer.activeSpan(identifiedBy: recordingContext)
                }
            ) {
                spans.append(span)
            }
        }
        guard !spans.isEmpty else { return nil }
        return MultiplexSpan(context: context, spans: spans)
    }

    /// Forwards `forceFlush()` to every tracer.
    public func forceFlush() {
        self.propagatingTracer?.forceFlush()
        for recording in self.recording {
            recording.tracer.forceFlush()
        }
    }

    /// Injects into `carrier` using the propagating instrument. The recording tracers don't inject.
    public func inject<Carrier, Inject>(
        _ context: InstrumentationContext,
        into carrier: inout Carrier,
        using injector: Inject
    )
    where Inject: Injector, Carrier == Inject.Carrier {
        self.propagating.inject(context.withoutRecordingContexts, into: &carrier, using: injector)
    }

    /// Extracts values from `carrier` using the propagating instrument. The recording tracers don't extract.
    public func extract<Carrier, Extract>(
        _ carrier: Carrier,
        into context: inout InstrumentationContext,
        using extractor: Extract
    )
    where Extract: Extractor, Carrier == Extract.Carrier {
        self.propagating.extract(carrier, into: &context, using: extractor)
    }
}

// MARK: - Recording tracers

/// A recording tracer with the identity of its context.
@available(macOS 10.15, iOS 13, tvOS 13, watchOS 6, *)
private struct Recording: Sendable {
    let id: RecordingID
    let tracer: any Tracer
}

/// The identity of a recording tracer's context.
///
/// A `MultiplexTracer` creates one identity for each recording tracer. Adding a tracer keeps the identities of the
/// tracers that were already there. A position in the list or the type of a tracer can't identify a context,
/// because two tracers can have the same type and the list can grow.
private struct RecordingID: Hashable, Sendable {
    private final class Token: Sendable {}
    private let token = Token()

    static func == (lhs: RecordingID, rhs: RecordingID) -> Bool {
        lhs.token === rhs.token
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(ObjectIdentifier(self.token))
    }
}

/// The contexts of all recording tracers, stored in the ambient context.
private struct RecordingContexts: Sendable {
    var contexts: [RecordingID: InstrumentationContext] = [:]
}

private enum RecordingContextsKey: InstrumentationContextKey {
    typealias Value = RecordingContexts
    static var nameOverride: String? { "swift-distributed-tracing.multiplex-recording-contexts" }
}

extension InstrumentationContext {
    /// This context without the recording tracers' contexts, which the propagating instrument must not see.
    fileprivate var withoutRecordingContexts: InstrumentationContext {
        var copy = self
        copy[RecordingContextsKey.self] = nil
        return copy
    }
}
