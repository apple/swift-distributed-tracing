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

import Testing
import Tracing

@testable import Instrumentation

@Suite("MultiplexTracer")
struct MultiplexTracerTests {

    @Test("startSpan delegates to the underlying tracer")
    func startSpanDelegates() {
        let tracer = TestTracer()
        let multiplex = MultiplexTracer(tracers: [tracer])

        let span = multiplex.startSpan("op")
        span.end()

        #expect(tracer.spans.count == 1)
        #expect(tracer.spans.first?.operationName == "op")
    }

    @Test("startSpan creates a real span through every wrapped tracer")
    func startSpanFansOutToEveryTracer() {
        let tracerA = TestTracer()
        let tracerB = TestTracer()
        let multiplex = MultiplexTracer(tracers: [tracerA, tracerB])

        let span = multiplex.startSpan("op")
        span.end()

        #expect(tracerA.spans.count == 1)
        #expect(tracerB.spans.count == 1)
        #expect(tracerA.spans.first?.operationName == "op")
        #expect(tracerB.spans.first?.operationName == "op")
    }

    @Test("startSpan threads each tracer's own resulting context into the next, preserving both")
    func startSpanChainsContexts() {
        let tracerA = ChainingTracer<TracerAContextKey>(value: "a-value")
        let tracerB = ChainingTracer<TracerBContextKey>(value: "b-value")
        let multiplex = MultiplexTracer(tracers: [tracerA, tracerB])

        let span = multiplex.startSpan("op")

        #expect(span.context[TracerAContextKey.self] == "a-value")
        #expect(span.context[TracerBContextKey.self] == "b-value")
    }

    @Test("startSpan preserves data already present in the incoming context through every tracer")
    func startSpanPreservesIncomingContext() {
        let tracerA = ChainingTracer<TracerAContextKey>(value: "a-value")
        let tracerB = ChainingTracer<TracerBContextKey>(value: "b-value")
        let multiplex = MultiplexTracer(tracers: [tracerA, tracerB])

        var incoming = ServiceContext.topLevel
        incoming[PreexistingKey.self] = "pre-existing"

        let span = multiplex.startSpan("op", context: incoming)

        #expect(span.context[PreexistingKey.self] == "pre-existing")
        #expect(span.context[TracerAContextKey.self] == "a-value")
        #expect(span.context[TracerBContextKey.self] == "b-value")
    }

    @Test("activeSpan(identifiedBy:) forwards to every wrapped tracer, bundling any found")
    func activeSpanForwards() {
        let recorder = RecordingTracer()
        let context = ServiceContext.topLevel
        recorder.activeSpanToReturn = NoOpTracer.NoOpSpan(context: context)
        let multiplex = MultiplexTracer(tracers: [recorder])

        let span = multiplex.activeSpan(identifiedBy: context)

        #expect(span != nil)
        #expect(recorder.activeSpanLookups.count == 1)
    }

    @Test("activeSpan(identifiedBy:) returns nil when no wrapped tracer has one")
    func activeSpanReturnsNilWhenNoneFound() {
        let recorder = RecordingTracer()
        let multiplex = MultiplexTracer(tracers: [recorder])

        let span = multiplex.activeSpan(identifiedBy: .topLevel)

        #expect(span == nil)
    }

    @Test("forceFlush() forwards to every wrapped tracer")
    func forceFlushForwardsToEveryTracer() {
        let recorderA = RecordingTracer()
        let recorderB = RecordingTracer()
        let multiplex = MultiplexTracer(tracers: [recorderA, recorderB])

        multiplex.forceFlush()

        #expect(recorderA.forceFlushCallCount == 1)
        #expect(recorderB.forceFlushCallCount == 1)
    }

    @Test("extract runs on every wrapped tracer, then every other instrument, in order")
    func extractFansOutTracersFirst() {
        let tracer = KeyWriterTracer(value: "tracer")
        let other = KeyWriterInstrument(value: "other")
        let multiplex = MultiplexTracer(tracers: [tracer], otherInstruments: [other])

        var context = ServiceContext.topLevel
        multiplex.extract(DummyCarrier(), into: &context, using: NoOpExtractor())

        #expect(context[WrittenOrderKey.self] == ["tracer", "other"])
    }

    @Test("inject runs on every wrapped tracer, then every other instrument, in order")
    func injectFansOutTracersFirst() {
        let tracer = KeyWriterTracer(value: "tracer")
        let other = KeyWriterInstrument(value: "other")
        let multiplex = MultiplexTracer(tracers: [tracer], otherInstruments: [other])

        var carrier = DummyCarrier()
        multiplex.inject(ServiceContext.topLevel, into: &carrier, using: AppendingInjector())

        #expect(carrier.values == ["tracer", "other"])
    }

    @Test("withTracer(_:_:) can scope a MultiplexTracer, combining a tracer with an extra propagator")
    func combinesWithWithTracer() {
        let tracer = KeyWriterTracer(value: "tracer")
        let propagator = KeyWriterInstrument(value: "propagator")

        var context = ServiceContext.topLevel
        withTracer(MultiplexTracer(tracers: [tracer], otherInstruments: [propagator])) {
            InstrumentationSystem.instrument.extract(DummyCarrier(), into: &context, using: NoOpExtractor())
        }

        #expect(context[WrittenOrderKey.self] == ["tracer", "propagator"])
    }
}

// MARK: - Fixtures

private enum WrittenOrderKey: ServiceContextKey {
    typealias Value = [String]
}

private enum TracerAContextKey: ServiceContextKey {
    typealias Value = String
}

private enum TracerBContextKey: ServiceContextKey {
    typealias Value = String
}

private enum PreexistingKey: ServiceContextKey {
    typealias Value = String
}

private struct DummyCarrier: Sendable {
    var values: [String] = []
}

private struct NoOpExtractor: Extractor {
    func extract(key: String, from carrier: DummyCarrier) -> String? {
        nil
    }
}

private struct AppendingInjector: Injector {
    func inject(_ value: String, forKey key: String, into carrier: inout DummyCarrier) {
        carrier.values.append(value)
    }
}

/// `Tracer` that appends `value` to ``WrittenOrderKey`` on `extract` and to the carrier's `values` on
/// `inject`, to make fan-out order observable.
private struct KeyWriterTracer: Tracer, Sendable {
    let value: String

    func startSpan<Instant: TracerInstant>(
        _ operationName: String,
        context: @autoclosure () -> ServiceContext,
        ofKind kind: SpanKind,
        at instant: @autoclosure () -> Instant,
        function: String,
        file fileID: String,
        line: UInt
    ) -> NoOpTracer.NoOpSpan {
        NoOpTracer.NoOpSpan(context: context())
    }

    func forceFlush() {}

    func extract<Carrier, Extract>(_ carrier: Carrier, into context: inout ServiceContext, using extractor: Extract)
    where Extract: Extractor, Extract.Carrier == Carrier {
        var order = context[WrittenOrderKey.self] ?? []
        order.append(self.value)
        context[WrittenOrderKey.self] = order
    }

    func inject<Carrier, Inject>(_ context: ServiceContext, into carrier: inout Carrier, using injector: Inject)
    where Inject: Injector, Inject.Carrier == Carrier {
        injector.inject(self.value, forKey: "order", into: &carrier)
    }
}

/// `Instrument` (not a `Tracer`) that appends `value` the same way ``KeyWriterTracer`` does, standing in for
/// a propagation-only tool passed as one of `MultiplexTracer`'s `otherInstruments`.
private struct KeyWriterInstrument: Instrument {
    let value: String

    func extract<Carrier, Extract>(_ carrier: Carrier, into context: inout ServiceContext, using extractor: Extract)
    where Extract: Extractor, Extract.Carrier == Carrier {
        var order = context[WrittenOrderKey.self] ?? []
        order.append(self.value)
        context[WrittenOrderKey.self] = order
    }

    func inject<Carrier, Inject>(_ context: ServiceContext, into carrier: inout Carrier, using injector: Inject)
    where Inject: Injector, Inject.Carrier == Carrier {
        injector.inject(self.value, forKey: "order", into: &carrier)
    }
}

/// `Tracer` that simulates a well-behaved, additive `startSpan`: it returns the incoming context plus its own
/// `Key`, never erasing what was already there — the property `MultiplexTracer`'s context-chaining relies on.
private struct ChainingTracer<Key: ServiceContextKey>: Tracer, Sendable where Key.Value == String {
    let value: String

    func startSpan<Instant: TracerInstant>(
        _ operationName: String,
        context: @autoclosure () -> ServiceContext,
        ofKind kind: SpanKind,
        at instant: @autoclosure () -> Instant,
        function: String,
        file fileID: String,
        line: UInt
    ) -> NoOpTracer.NoOpSpan {
        var newContext = context()
        newContext[Key.self] = self.value
        return NoOpTracer.NoOpSpan(context: newContext)
    }

    func forceFlush() {}

    func extract<Carrier, Extract>(_ carrier: Carrier, into context: inout ServiceContext, using extractor: Extract)
    where Extract: Extractor, Extract.Carrier == Carrier {}

    func inject<Carrier, Inject>(_ context: ServiceContext, into carrier: inout Carrier, using injector: Inject)
    where Inject: Injector, Inject.Carrier == Carrier {}
}

/// `Tracer` that records `activeSpan(identifiedBy:)` lookups and `forceFlush()` calls, and can be configured
/// to return a specific span from `activeSpan`, to verify `MultiplexTracer` forwards both to every wrapped
/// tracer.
private final class RecordingTracer: Tracer, @unchecked Sendable {
    private(set) var activeSpanLookups: [ServiceContext] = []
    private(set) var forceFlushCallCount = 0
    var activeSpanToReturn: NoOpTracer.NoOpSpan?

    func startSpan<Instant: TracerInstant>(
        _ operationName: String,
        context: @autoclosure () -> ServiceContext,
        ofKind kind: SpanKind,
        at instant: @autoclosure () -> Instant,
        function: String,
        file fileID: String,
        line: UInt
    ) -> NoOpTracer.NoOpSpan {
        NoOpTracer.NoOpSpan(context: context())
    }

    func activeSpan(identifiedBy context: ServiceContext) -> NoOpTracer.NoOpSpan? {
        self.activeSpanLookups.append(context)
        return self.activeSpanToReturn
    }

    func forceFlush() {
        self.forceFlushCallCount += 1
    }

    func extract<Carrier, Extract>(_ carrier: Carrier, into context: inout ServiceContext, using extractor: Extract)
    where Extract: Extractor, Extract.Carrier == Carrier {}

    func inject<Carrier, Inject>(_ context: ServiceContext, into carrier: inout Carrier, using injector: Inject)
    where Inject: Injector, Inject.Carrier == Carrier {}
}
