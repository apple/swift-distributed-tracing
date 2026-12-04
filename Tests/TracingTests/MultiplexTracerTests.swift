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

@testable import Instrumentation
@testable import Tracing

extension Tracer {
    /// Test helper: this tracer propagates and `tracers` record.
    fileprivate func adding(_ tracers: [any Tracer]) -> MultiplexTracer {
        MultiplexTracer(propagating: self, recording: tracers)
    }
}

@Suite("MultiplexTracer")
struct MultiplexTracerTests {

    @Test("startSpan creates a span in the propagating tracer and in every recording tracer")
    func startSpanCreatesASpanInEveryTracer() {
        let main = TestTracer()
        let additionalA = TestTracer()
        let additionalB = TestTracer()
        let multiplex = main.adding([additionalA]).adding([additionalB])

        let span = multiplex.startSpan("op")
        span.end()

        for tracer in [main, additionalA, additionalB] {
            #expect(tracer.spans.count == 1)
            #expect(tracer.spans.first?.operationName == "op")
        }
    }

    @Test("The propagating tracer starts from the incoming context, and only its keys reach the span context")
    func mainTracerUsesTheIncomingContext() {
        let main = ChainingTracer<MainContextKey>(value: "main-value")
        let additional = ChainingTracer<AdditionalContextKey>(value: "additional-value")
        let multiplex = main.adding([additional])

        var incoming = ServiceContext.topLevel
        incoming[PreexistingKey.self] = "pre-existing"
        let span = multiplex.startSpan("op", context: incoming)

        #expect(span.context[PreexistingKey.self] == "pre-existing")
        #expect(span.context[MainContextKey.self] == "main-value")
        #expect(span.context[AdditionalContextKey.self] == nil)
    }

    @Test("A recording tracer starts from an empty context, not from the incoming or the propagating tracer's context")
    func additionalTracerStartsFromAnEmptyContext() {
        let main = ChainingTracer<MainContextKey>(value: "main-value")
        let additional = ContextRecordingTracer()
        let multiplex = main.adding([additional])

        var incoming = ServiceContext.topLevel
        incoming[PreexistingKey.self] = "pre-existing"
        _ = multiplex.startSpan("op", context: incoming)

        #expect(additional.receivedContexts.first?.isEmpty == true)
    }

    @Test("A nested span gives a recording tracer the context its own parent span produced")
    func additionalTracerContinuesFromItsOwnContext() {
        let main = ChainingTracer<MainContextKey>(value: "main-value")
        let additional = ContextRecordingTracer()
        let multiplex = main.adding([additional])

        let parent = multiplex.startSpan("parent")
        _ = multiplex.startSpan("child", context: parent.context)

        #expect(additional.receivedContexts.count == 2)
        #expect(additional.receivedContexts[1][ContextRecordingTracer.MarkerKey.self] == 1)
    }

    @Test("Every span of a recording tracer links to the propagating tracer's span")
    func additionalSpanLinksToMainSpan() {
        let main = ChainingTracer<MainContextKey>(value: "main-value")
        let additional = LinkRecordingTracer()
        let multiplex = main.adding([additional])

        _ = multiplex.startSpan("op")

        let links = additional.spans.first?.links ?? []
        #expect(links.count == 1)
        #expect(links.first?.context[MainContextKey.self] == "main-value")
        // The link holds the main span's context only, without the recording tracers' contexts.
        #expect(links.first?.context.count == 1)
    }

    @Test("The propagating tracer never receives the recording tracers' contexts")
    func mainTracerDoesNotSeeAdditionalTracers() {
        let main = ContextRecordingTracer()
        let multiplex = main.adding([ContextRecordingTracer()])

        let parent = multiplex.startSpan("parent")
        _ = multiplex.startSpan("child", context: parent.context)
        var carrier = DummyCarrier()
        multiplex.inject(parent.context, into: &carrier, using: AppendingInjector())
        _ = multiplex.activeSpan(identifiedBy: parent.context)

        // The only entry the propagating tracer sees is its own marker.
        #expect(main.receivedContexts[1].count == 1)
        #expect(main.injectedContexts.first?.count == 1)
        #expect(main.activeSpanLookups.first?.count == 1)
    }

    @Test("A tracer that reads the current context sees its own context, not the ambient one")
    func tracersReadingTheCurrentContextSeeTheirOwnContext() {
        let main = ContextRecordingTracer()
        let additional = ContextRecordingTracer()
        let multiplex = main.adding([additional])

        var ambient = ServiceContext.topLevel
        ambient[PreexistingKey.self] = "pre-existing"
        let parent = ServiceContext.withValue(ambient) {
            multiplex.startSpan("parent", context: ambient)
        }
        ServiceContext.withValue(parent.context) {
            _ = multiplex.startSpan("child", context: parent.context)
            _ = multiplex.activeSpan(identifiedBy: parent.context)
        }

        // The recording tracer's first span sees an empty context. Its second span sees what its first span returned.
        #expect(additional.currentContextsInStartSpan[0]?.isEmpty == true)
        #expect(additional.currentContextsInStartSpan[1]?[ContextRecordingTracer.MarkerKey.self] == 1)
        #expect(additional.currentContextsInStartSpan[1]?[PreexistingKey.self] == nil)
        #expect(additional.currentContextsInActiveSpan.first??[ContextRecordingTracer.MarkerKey.self] == 1)
        // The propagating tracer sees the same context it receives, without the recording tracers' contexts.
        #expect(main.currentContextsInStartSpan[1]?.count == 2)
        #expect(main.currentContextsInActiveSpan.first??.count == 2)
    }

    @Test("contexts(in:) returns every tracer with the context it uses, the propagating tracer first")
    func contextsReturnsEveryTracersContext() {
        let main = ContextRecordingTracer()
        let additional = ContextRecordingTracer()
        let multiplex = main.adding([additional])

        let before = multiplex.contexts(in: .topLevel)
        #expect(before.count == 2)
        #expect(before[1].context.isEmpty)

        let span = multiplex.startSpan("op")
        let after = multiplex.contexts(in: span.context)

        #expect(after.count == 2)
        #expect((after[0].tracer as AnyObject) === main)
        #expect((after[1].tracer as AnyObject) === additional)
        // Each tracer's context holds its own marker. The propagating tracer's context has no additional contexts.
        #expect(after[0].context[ContextRecordingTracer.MarkerKey.self] == 1)
        #expect(after[0].context.count == 1)
        #expect(after[1].context[ContextRecordingTracer.MarkerKey.self] == 1)
        #expect(after[1].context.count == 1)
    }

    @Test("adding to a NoOpTracer returns a MultiplexTracer that has only the recording tracer")
    func addingToNoOpTracer() {
        let added = TestTracer()

        let span = NoOpTracer().adding([added]).startSpan("op")
        span.end()

        #expect(added.spans.count == 1)
    }

    @Test("adding to a MultiplexTracer keeps its tracers and leaves it unchanged")
    func addingToMultiplexTracer() {
        let main = TestTracer()
        let additional = TestTracer()
        let added = TestTracer()
        let base = main.adding([additional])

        _ = base.adding([added])
        _ = base.startSpan("op")

        #expect(added.spans.isEmpty)
        #expect(main.spans.count == 1)
        #expect(additional.spans.count == 1)

        _ = base.adding([added]).startSpan("op")

        #expect(main.spans.count == 2)
        #expect(additional.spans.count == 2)
        #expect(added.spans.count == 1)
    }

    @Test("activeSpan(identifiedBy:) forwards to every wrapped tracer, bundling any found")
    func activeSpanForwards() {
        let main = RecordingTracer()
        let additional = RecordingTracer()
        let context = ServiceContext.topLevel
        main.activeSpanToReturn = NoOpTracer.NoOpSpan(context: context)
        let multiplex = main.adding([additional])

        let span = multiplex.activeSpan(identifiedBy: context)

        #expect(span != nil)
        #expect(main.activeSpanLookups.count == 1)
        #expect(additional.activeSpanLookups.count == 1)
    }

    @Test("activeSpan(identifiedBy:) returns nil when no wrapped tracer has one")
    func activeSpanReturnsNilWhenNoneFound() {
        let multiplex = RecordingTracer().adding([RecordingTracer()])

        #expect(multiplex.activeSpan(identifiedBy: .topLevel) == nil)
    }

    @Test("forceFlush() forwards to every wrapped tracer")
    func forceFlushForwardsToEveryTracer() {
        let main = RecordingTracer()
        let additional = RecordingTracer()

        main.adding([additional]).forceFlush()

        #expect(main.forceFlushCallCount == 1)
        #expect(additional.forceFlushCallCount == 1)
    }

    @Test("extract runs on the propagating tracer only")
    func extractUsesMainTracerOnly() {
        let multiplex = KeyWriterTracer(value: "main").adding([KeyWriterTracer(value: "additional")])

        var context = ServiceContext.topLevel
        multiplex.extract(DummyCarrier(), into: &context, using: NoOpExtractor())

        #expect(context[WrittenOrderKey.self] == ["main"])
    }

    @Test("inject runs on the propagating tracer only")
    func injectUsesMainTracerOnly() {
        let multiplex = KeyWriterTracer(value: "main").adding([KeyWriterTracer(value: "additional")])

        var carrier = DummyCarrier()
        multiplex.inject(ServiceContext.topLevel, into: &carrier, using: AppendingInjector())

        #expect(carrier.values == ["main"])
    }

    @Test("The propagating instrument injects and extracts with all its members, and its first tracer records")
    func propagatingInstrumentKeepsItsPropagators() {
        let instrument = MultiplexInstrument([
            KeyWriterTracer(value: "tracer"), KeyWriterInstrument(value: "propagator"),
        ])
        let multiplex = MultiplexTracer(propagating: instrument, recording: [KeyWriterTracer(value: "recorder")])

        var carrier = DummyCarrier()
        multiplex.inject(ServiceContext.topLevel, into: &carrier, using: AppendingInjector())
        var context = ServiceContext.topLevel
        multiplex.extract(DummyCarrier(), into: &context, using: NoOpExtractor())

        #expect(carrier.values == ["tracer", "propagator"])
        #expect(context[WrittenOrderKey.self] == ["tracer", "propagator"])
        #expect(multiplex.contexts(in: .topLevel).count == 2)
    }

    @Test("A propagating instrument without a tracer lets the recording tracers record, without links")
    func propagatingInstrumentWithoutTracer() {
        let recorder = LinkRecordingTracer()
        let multiplex = MultiplexTracer(propagating: KeyWriterInstrument(value: "propagator"), recording: [recorder])

        let span = multiplex.startSpan("op")

        #expect(recorder.spans.count == 1)
        #expect(recorder.spans.first?.links.isEmpty == true)
        #expect(span.context[MainContextKey.self] == nil)
        #expect(multiplex.contexts(in: span.context).count == 1)
    }

    @Test("A class instance that is the propagating tracer is not also a recording tracer")
    func propagatingTracerListedAsRecordingTracer() {
        let tracer = TestTracer()

        _ = MultiplexTracer(propagating: tracer, recording: [tracer]).startSpan("op")

        #expect(tracer.spans.count == 1)
    }

    @Test("A class instance listed twice records once")
    func recordingTracerListedTwice() {
        let propagating = TestTracer()
        let tracer = TestTracer()

        _ = MultiplexTracer(propagating: propagating, recording: [tracer, tracer]).startSpan("op")

        #expect(tracer.spans.count == 1)
    }

    @Test("withTracer(extraRecording:) ignores a tracer that already records, so nested scopes are safe")
    func nestedExtraRecordingOfTheSameTracer() {
        let active = TestTracer()
        let library = TestTracer()

        withTracer(active, extraRecording: [library]) {
            withTracer(extraRecording: [library]) {
                withSpan("op") { _ in }
            }
        }

        #expect(active.spans.count == 1)
        #expect(library.spans.count == 1)
    }

    @Test("Different instances of one class are different tracers")
    func differentInstancesBothRecord() {
        let first = TestTracer()
        let second = TestTracer()

        _ = MultiplexTracer(propagating: TestTracer(), recording: [first, second]).startSpan("op")

        #expect(first.spans.count == 1)
        #expect(second.spans.count == 1)
    }

    @Test("A NoOpTracer found first inside the propagating instrument counts as no tracer, as in the system lookup")
    func noOpTracerFirstInsidePropagatingInstrument() {
        let real = TestTracer()
        let instrument = MultiplexInstrument([NoOpTracer(), real])

        _ = MultiplexTracer(propagating: instrument, recording: []).startSpan("op")

        // `InstrumentationSystem.tracer` also resolves to the first tracer, the NoOpTracer, and not to `real`.
        #expect(real.spans.isEmpty)
    }

    @Test("withTracer(_:_:) can scope a MultiplexTracer")
    func combinesWithWithTracer() {
        let main = TestTracer()
        let additional = TestTracer()

        withTracer(main.adding([additional])) {
            withSpan("op") { _ in }
        }

        #expect(main.spans.count == 1)
        #expect(additional.spans.count == 1)
    }
}

// MARK: - Fixtures

private enum WrittenOrderKey: ServiceContextKey {
    typealias Value = [String]
}

private enum MainContextKey: ServiceContextKey {
    typealias Value = String
}

private enum AdditionalContextKey: ServiceContextKey {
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

/// `Tracer` that appends `value` to ``WrittenOrderKey`` on `extract` and to the carrier's `values` on `inject`.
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

/// `Instrument` that appends `value` the same way ``KeyWriterTracer`` does, as a propagation-only instrument.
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
/// `Key`, never erasing what was already there.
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

/// `Tracer` that records the context of every `startSpan` call. Each span's context carries a counter under
/// ``MarkerKey``, so a test can see which earlier span a later call continues from.
private final class ContextRecordingTracer: Tracer, @unchecked Sendable {
    enum MarkerKey: ServiceContextKey {
        typealias Value = Int
    }

    private(set) var receivedContexts: [ServiceContext] = []
    private(set) var injectedContexts: [ServiceContext] = []
    private(set) var activeSpanLookups: [ServiceContext] = []
    /// The task-local context that was current during each `startSpan` call.
    private(set) var currentContextsInStartSpan: [ServiceContext?] = []
    /// The task-local context that was current during each `activeSpan` call.
    private(set) var currentContextsInActiveSpan: [ServiceContext?] = []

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
        self.currentContextsInStartSpan.append(ServiceContext.current)
        self.receivedContexts.append(newContext)
        newContext[MarkerKey.self] = self.receivedContexts.count
        return NoOpTracer.NoOpSpan(context: newContext)
    }

    func activeSpan(identifiedBy context: ServiceContext) -> NoOpTracer.NoOpSpan? {
        self.activeSpanLookups.append(context)
        self.currentContextsInActiveSpan.append(ServiceContext.current)
        return nil
    }

    func forceFlush() {}

    func extract<Carrier, Extract>(_ carrier: Carrier, into context: inout ServiceContext, using extractor: Extract)
    where Extract: Extractor, Extract.Carrier == Carrier {}

    func inject<Carrier, Inject>(_ context: ServiceContext, into carrier: inout Carrier, using injector: Inject)
    where Inject: Injector, Inject.Carrier == Carrier {
        self.injectedContexts.append(context)
    }
}

/// `Tracer` that records `activeSpan(identifiedBy:)` lookups and `forceFlush()` calls, and can be configured
/// to return a specific span from `activeSpan`.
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

/// `Tracer` whose spans record the links that are added to them.
private final class LinkRecordingTracer: Tracer, @unchecked Sendable {
    final class RecordingSpan: Tracing.Span, @unchecked Sendable {
        let context: ServiceContext
        var operationName: String
        var attributes: SpanAttributes = [:]
        private(set) var links: [SpanLink] = []
        var isRecording: Bool { true }

        init(operationName: String, context: ServiceContext) {
            self.operationName = operationName
            self.context = context
        }

        func setStatus(_ status: SpanStatus) {}
        func addEvent(_ event: SpanEvent) {}
        func addLink(_ link: SpanLink) { self.links.append(link) }
        func recordError<Instant: TracerInstant>(
            _ error: Error,
            attributes: SpanAttributes,
            at instant: @autoclosure () -> Instant
        ) {}
        func end<Instant: TracerInstant>(at instant: @autoclosure () -> Instant) {}
    }

    private(set) var spans: [RecordingSpan] = []

    func startSpan<Instant: TracerInstant>(
        _ operationName: String,
        context: @autoclosure () -> ServiceContext,
        ofKind kind: SpanKind,
        at instant: @autoclosure () -> Instant,
        function: String,
        file fileID: String,
        line: UInt
    ) -> RecordingSpan {
        let span = RecordingSpan(operationName: operationName, context: context())
        self.spans.append(span)
        return span
    }

    func forceFlush() {}

    func extract<Carrier, Extract>(_ carrier: Carrier, into context: inout ServiceContext, using extractor: Extract)
    where Extract: Extractor, Extract.Carrier == Carrier {}

    func inject<Carrier, Inject>(_ context: ServiceContext, into carrier: inout Carrier, using injector: Inject)
    where Inject: Injector, Inject.Carrier == Carrier {}
}
