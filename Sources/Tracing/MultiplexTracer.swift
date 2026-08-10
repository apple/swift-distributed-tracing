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
    private var tracers: [any Tracer]
    private var propagation: MultiplexInstrument

    /// Wraps `tracers` for span creation and propagation, plus `otherInstruments` for propagation only.
    ///
    /// - Parameters:
    ///   - tracers: The tracers used for span creation, and the first instruments `inject` / `extract` run on.
    ///   - otherInstruments: Additional instruments that only participate in propagation.
    public init(tracers: [any Tracer], otherInstruments: [any Instrument] = []) {
        self.tracers = tracers
        self.propagation = MultiplexInstrument(tracers.map { $0 as any Instrument } + otherInstruments)
    }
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
    ) -> MultiplexSpan {
        let instant = instant()
        var accumulatedContext = context()
        var spans: [any Tracing.Span] = []
        spans.reserveCapacity(self.tracers.count)
        for tracer in self.tracers {
            let span = tracer.startAnySpan(
                operationName,
                context: accumulatedContext,
                ofKind: kind,
                at: instant,
                function: function,
                file: fileID,
                line: line
            )
            accumulatedContext = span.context
            spans.append(span)
        }
        return MultiplexSpan(context: accumulatedContext, spans: spans)
    }

    /// Returns the active spans identified by `context` across every member of `tracers`, bundled into one
    /// ``MultiplexSpan``, or `nil` if none of them have one.
    public func activeSpan(identifiedBy context: ServiceContext) -> MultiplexSpan? {
        let spans = self.tracers.compactMap { $0.activeSpan(identifiedBy: context) }
        guard !spans.isEmpty else { return nil }
        return MultiplexSpan(context: context, spans: spans)
    }

    /// Forwards `forceFlush()` to every member of `tracers`. `otherInstruments` aren't flushed: `Instrument`
    /// has no `forceFlush` requirement.
    public func forceFlush() {
        for tracer in self.tracers {
            tracer.forceFlush()
        }
    }

    /// Injects `context` into `carrier` using every tracer, then every other instrument, in order.
    ///
    /// - Parameters:
    ///   - context: The `ServiceContext` from which relevant information is extracted.
    ///   - carrier: The `Carrier` into which this information is injected.
    ///   - injector: The ``Injector`` to use to inject extracted `ServiceContext` into the given `Carrier`.
    public func inject<Carrier, Inject>(_ context: ServiceContext, into carrier: inout Carrier, using injector: Inject)
    where Inject: Injector, Carrier == Inject.Carrier {
        self.propagation.inject(context, into: &carrier, using: injector)
    }

    /// Extracts values from `carrier` into `context` using every tracer, then every other instrument, in order.
    ///
    /// - Parameters:
    ///   - carrier: The `Carrier` that was used to propagate values across boundaries.
    ///   - context: The `ServiceContext` into which these values should be injected.
    ///   - extractor: The ``Extractor`` that extracts values from the given `Carrier`.
    public func extract<Carrier, Extract>(
        _ carrier: Carrier,
        into context: inout ServiceContext,
        using extractor: Extract
    )
    where Extract: Extractor, Carrier == Extract.Carrier {
        self.propagation.extract(carrier, into: &context, using: extractor)
    }
}
