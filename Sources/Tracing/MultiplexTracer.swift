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
    private let tracers: [any Tracer]

    /// Creates a `MultiplexTracer` from `tracers`.
    ///
    /// - Parameter tracers: The tracers, in the order in which they run.
    public init(_ tracers: [any Tracer]) {
        self.tracers = tracers
    }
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
    ) -> MultiplexSpan {
        let instant = instant()
        var accumulated = context()
        var spans: [any Tracing.Span] = []
        spans.reserveCapacity(self.tracers.count)

        for tracer in self.tracers {
            let span = tracer.startAnySpan(
                operationName,
                context: accumulated,
                ofKind: kind,
                at: instant,
                function: function,
                file: fileID,
                line: line
            )
            accumulated.merge(span.context)
            spans.append(span)
        }
        return MultiplexSpan(context: accumulated, spans: spans)
    }

    /// Returns the active spans identified by `context` in every tracer, bundled into one ``MultiplexSpan``, or `nil`
    /// if none of them have one. The result wraps only the spans that the tracers found, and its context is `context`.
    public func activeSpan(identifiedBy context: InstrumentationContext) -> MultiplexSpan? {
        var spans: [any Tracing.Span] = []
        for tracer in self.tracers {
            if let span = tracer.activeSpan(identifiedBy: context) {
                spans.append(span)
            }
        }
        guard !spans.isEmpty else { return nil }
        return MultiplexSpan(context: context, spans: spans)
    }

    /// Forwards `forceFlush()` to every tracer, one after the other in list order.
    public func forceFlush() {
        for tracer in self.tracers {
            tracer.forceFlush()
        }
    }

    /// Injects into `carrier` using every tracer, in list order.
    public func inject<Carrier, Inject>(
        _ context: InstrumentationContext,
        into carrier: inout Carrier,
        using injector: Inject
    )
    where Inject: Injector, Carrier == Inject.Carrier {
        for tracer in self.tracers {
            tracer.inject(context, into: &carrier, using: injector)
        }
    }

    /// Extracts values from `carrier` using every tracer, in list order.
    ///
    /// Each tracer extracts into `context` merged with what the tracers before it extracted. A tracer can add or
    /// replace an entry, but it can't remove one.
    public func extract<Carrier, Extract>(
        _ carrier: Carrier,
        into context: inout InstrumentationContext,
        using extractor: Extract
    )
    where Extract: Extractor, Carrier == Extract.Carrier {
        var accumulated = context
        for tracer in self.tracers {
            var extracted = accumulated
            tracer.extract(carrier, into: &extracted, using: extractor)
            accumulated.merge(extracted)
        }
        context = accumulated
    }
}
