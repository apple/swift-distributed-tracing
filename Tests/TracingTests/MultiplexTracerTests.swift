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

    // MARK: - Starting spans

    @Test("startSpan creates a span in every tracer")
    func startSpanCreatesASpanInEveryTracer() {
        let first = TestTracer()
        let second = TestTracer()
        let third = TestTracer()

        let span = MultiplexTracer([first, second, third]).startSpan("op")
        span.end()

        for tracer in [first, second, third] {
            #expect(tracer.spans.count == 1)
            #expect(tracer.spans.first?.operationName == "op")
        }
    }

    @Test("A tracer receives the contexts of the tracers before it, and not the ones after it")
    func tracerReceivesContextsOfEarlierTracers() {
        let first = ContextRecordingTracer()
        let second = ContextRecordingTracer()
        let multiplex = MultiplexTracer([
            ChainingTracer<FirstKey>(value: "first"), first, ChainingTracer<SecondKey>(value: "second"), second,
        ])

        _ = multiplex.startSpan("op")

        #expect(first.receivedContexts[0][FirstKey.self] == "first")
        #expect(first.receivedContexts[0][SecondKey.self] == nil)
        #expect(second.receivedContexts[0][FirstKey.self] == "first")
        #expect(second.receivedContexts[0][SecondKey.self] == "second")
    }

    @Test("The span's context has the entries of every tracer and of the incoming context")
    func spanContextHasEveryEntry() {
        let multiplex = MultiplexTracer([
            ChainingTracer<FirstKey>(value: "first"),
            ChainingTracer<SecondKey>(value: "second"),
        ])

        var incoming = ServiceContext.topLevel
        incoming[IncomingKey.self] = "incoming"
        let span = multiplex.startSpan("op", context: incoming)

        #expect(span.context[IncomingKey.self] == "incoming")
        #expect(span.context[FirstKey.self] == "first")
        #expect(span.context[SecondKey.self] == "second")
    }

    @Test("A tracer that returns a context without the entries it received doesn't remove them")
    func tracerThatDropsEntriesDoesNotRemoveThem() {
        let multiplex = MultiplexTracer([
            ChainingTracer<FirstKey>(value: "first"),
            ReplacingTracer<SecondKey>(value: "second"),
        ])

        var incoming = ServiceContext.topLevel
        incoming[IncomingKey.self] = "incoming"
        let span = multiplex.startSpan("op", context: incoming)

        #expect(span.context[IncomingKey.self] == "incoming")
        #expect(span.context[FirstKey.self] == "first")
        #expect(span.context[SecondKey.self] == "second")
    }

    @Test("On a shared key the later tracer wins")
    func laterTracerWinsOnSharedKey() {
        let earlierFirst = MultiplexTracer([
            ChainingTracer<FirstKey>(value: "early"),
            ChainingTracer<FirstKey>(value: "late"),
        ])
        let laterFirst = MultiplexTracer([
            ChainingTracer<FirstKey>(value: "late"),
            ChainingTracer<FirstKey>(value: "early"),
        ])

        #expect(earlierFirst.startSpan("op").context[FirstKey.self] == "late")
        #expect(laterFirst.startSpan("op").context[FirstKey.self] == "early")
    }

    @Test("A nested MultiplexTracer works as one tracer in the list")
    func nestedMultiplexTracer() {
        let first = TestTracer()
        let second = TestTracer()
        let third = TestTracer()
        let inner = MultiplexTracer([ChainingTracer<SecondKey>(value: "second"), second])
        let multiplex = MultiplexTracer([ChainingTracer<FirstKey>(value: "first"), first, inner, third])

        let span = multiplex.startSpan("op")

        #expect(first.spans.count == 1)
        #expect(second.spans.count == 1)
        #expect(third.spans.count == 1)
        #expect(span.context[FirstKey.self] == "first")
        #expect(span.context[SecondKey.self] == "second")
    }

    @Test("A MultiplexTracer without tracers creates no spans and keeps the context")
    func emptyMultiplexTracer() {
        var incoming = ServiceContext.topLevel
        incoming[IncomingKey.self] = "incoming"

        let span = MultiplexTracer([]).startSpan("op", context: incoming)

        #expect(span.context[IncomingKey.self] == "incoming")
        #expect(span.isRecording == false)
    }

    // MARK: - Other Tracer requirements

    @Test("activeSpan(identifiedBy:) bundles the spans that the tracers find")
    func activeSpanBundlesFoundSpans() {
        let finding = RecordingTracer()
        finding.activeSpanToReturn = NoOpTracer.NoOpSpan(context: .topLevel)
        let silent = RecordingTracer()

        let span = MultiplexTracer([finding, silent]).activeSpan(identifiedBy: .topLevel)

        #expect(span != nil)
        #expect(finding.activeSpanLookups.count == 1)
        #expect(silent.activeSpanLookups.count == 1)
    }

    @Test("activeSpan(identifiedBy:) returns nil when no tracer has one")
    func activeSpanReturnsNilWhenNoneFound() {
        let multiplex = MultiplexTracer([RecordingTracer(), RecordingTracer()])

        #expect(multiplex.activeSpan(identifiedBy: .topLevel) == nil)
    }

    @Test("forceFlush() forwards to every tracer")
    func forceFlushForwardsToEveryTracer() {
        let first = RecordingTracer()
        let second = RecordingTracer()

        MultiplexTracer([first, second]).forceFlush()

        #expect(first.forceFlushCallCount == 1)
        #expect(second.forceFlushCallCount == 1)
    }

    // MARK: - Propagation

    @Test("inject runs on every tracer, in list order")
    func injectRunsOnEveryTracer() {
        let multiplex = MultiplexTracer([KeyWriterTracer(value: "first"), KeyWriterTracer(value: "second")])

        var carrier = DummyCarrier()
        multiplex.inject(.topLevel, into: &carrier, using: AppendingInjector())

        #expect(carrier.values == ["first", "second"])
    }

    @Test("extract runs on every tracer, in list order, and keeps what the earlier tracers extracted")
    func extractRunsOnEveryTracer() {
        let multiplex = MultiplexTracer([
            KeyWriterTracer(value: "first"),
            ContextReplacingExtractTracer(),
            KeyWriterTracer(value: "third"),
        ])

        var context = ServiceContext.topLevel
        context[IncomingKey.self] = "incoming"
        multiplex.extract(DummyCarrier(), into: &context, using: NoOpExtractor())

        #expect(context[WrittenOrderKey.self] == ["first", "third"])
        #expect(context[IncomingKey.self] == "incoming")
    }

    @Test("Tracers that use different headers extract and inject their own header")
    func tracersUseTheirOwnHeaders() {
        let w3c = HeaderTracer<TraceparentKey>(header: "traceparent")
        let xray = HeaderTracer<AmazonTraceKey>(header: "x-amzn-trace-id")
        let multiplex = MultiplexTracer([w3c, xray])

        var context = ServiceContext.topLevel
        multiplex.extract(
            ["traceparent": "00-aaa", "x-amzn-trace-id": "Root=1-bbb"],
            into: &context,
            using: DictionaryCarrier()
        )
        #expect(context[TraceparentKey.self] == "00-aaa")
        #expect(context[AmazonTraceKey.self] == "Root=1-bbb")

        var both: [String: String] = [:]
        multiplex.inject(context, into: &both, using: DictionaryCarrier())
        #expect(both == ["traceparent": "00-aaa", "x-amzn-trace-id": "Root=1-bbb"])

        var onlyW3C: [String: String] = [:]
        MultiplexTracer([w3c]).inject(context, into: &onlyW3C, using: DictionaryCarrier())
        #expect(onlyW3C == ["traceparent": "00-aaa"])
    }

    @Test("A tracer that clears an entry in extract does not remove it, because merging only adds and replaces")
    func extractCannotRemoveAnEntry() {
        let multiplex = MultiplexTracer([ContextReplacingExtractTracer()])

        var context = ServiceContext.topLevel
        context[IncomingKey.self] = "incoming"
        multiplex.extract(DummyCarrier(), into: &context, using: NoOpExtractor())

        #expect(context[IncomingKey.self] == "incoming")
    }

    // MARK: - Using it

    @Test("withTracer(_:_:) can scope a MultiplexTracer")
    func scopedWithTracer() {
        let first = TestTracer()
        let second = TestTracer()

        withTracer(MultiplexTracer([first, second])) {
            withSpan("op") { _ in }
        }

        #expect(first.spans.count == 1)
        #expect(second.spans.count == 1)
    }

    @Test("A MultiplexTracer can add a tracer to the active tracer")
    func addsToTheActiveTracer() {
        let active = TestTracer()
        let added = TestTracer()

        withTracer(active) {
            withTracer(MultiplexTracer([InstrumentationSystem.tracer, added])) {
                withSpan("op") { _ in }
            }
        }

        #expect(active.spans.count == 1)
        #expect(added.spans.count == 1)
    }

    @Test("A child task uses the scoped MultiplexTracer")
    func childTaskUsesTheScopedTracer() async {
        let first = TestTracer()
        let second = TestTracer()

        await withTracer(MultiplexTracer([first, second])) {
            async let child: Void = withSpan("child") { _ in }
            await child
        }

        #expect(first.spans.count == 1)
        #expect(second.spans.count == 1)
    }

    @Test("The span from activeSpan has the context that was passed in, and not the contexts of the found spans")
    func activeSpanHasTheLookupContext() {
        let recording = RecordingTracer()
        var spanContext = ServiceContext.topLevel
        spanContext[FirstKey.self] = "from the span"
        recording.activeSpanToReturn = NoOpTracer.NoOpSpan(context: spanContext)
        var lookup = ServiceContext.topLevel
        lookup[IncomingKey.self] = "incoming"

        let span = MultiplexTracer([recording]).activeSpan(identifiedBy: lookup)

        #expect(span?.context[IncomingKey.self] == "incoming")
        #expect(span?.context[FirstKey.self] == nil)
    }

    @Test("An empty MultiplexTracer makes a span that does not record")
    func emptyMultiplexTracerSpanDoesNotRecord() {
        let span = MultiplexTracer([]).startSpan("op")

        #expect(!span.isRecording)
        #expect(span.operationName == "")
        #expect(span.attributes.get("a") == nil)
    }
}

// MARK: - Fixtures

private enum IncomingKey: ServiceContextKey {
    typealias Value = String
}

private enum FirstKey: ServiceContextKey {
    typealias Value = String
}

private enum SecondKey: ServiceContextKey {
    typealias Value = String
}

private enum WrittenOrderKey: ServiceContextKey {
    typealias Value = [String]
}

private enum TraceparentKey: ServiceContextKey {
    typealias Value = String
}

private enum AmazonTraceKey: ServiceContextKey {
    typealias Value = String
}

private struct DictionaryCarrier: Extractor, Injector {
    func extract(key: String, from carrier: [String: String]) -> String? {
        carrier[key]
    }

    func inject(_ value: String, forKey key: String, into carrier: inout [String: String]) {
        carrier[key] = value
    }
}

/// A `Tracer` that extracts `header` into `Key`, and injects the value of `Key` as `header`.
private struct HeaderTracer<Key: ServiceContextKey>: Tracer, Sendable where Key.Value == String {
    let header: String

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
        if let value = extractor.extract(key: self.header, from: carrier) {
            context[Key.self] = value
        }
    }

    func inject<Carrier, Inject>(_ context: ServiceContext, into carrier: inout Carrier, using injector: Inject)
    where Inject: Injector, Inject.Carrier == Carrier {
        if let value = context[Key.self] {
            injector.inject(value, forKey: self.header, into: &carrier)
        }
    }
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

/// A `Tracer` that does nothing with a span but stores `value` under `Key` in the context it returns.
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

/// A `Tracer` that ignores the context it receives, and returns a new context with only `Key`.
private struct ReplacingTracer<Key: ServiceContextKey>: Tracer, Sendable where Key.Value == String {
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
        var fresh = ServiceContext.topLevel
        fresh[Key.self] = self.value
        return NoOpTracer.NoOpSpan(context: fresh)
    }

    func forceFlush() {}

    func extract<Carrier, Extract>(_ carrier: Carrier, into context: inout ServiceContext, using extractor: Extract)
    where Extract: Extractor, Extract.Carrier == Carrier {}

    func inject<Carrier, Inject>(_ context: ServiceContext, into carrier: inout Carrier, using injector: Inject)
    where Inject: Injector, Inject.Carrier == Carrier {}
}

/// A `Tracer` that appends `value` to ``WrittenOrderKey`` on `extract` and to the carrier's `values` on `inject`.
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

/// A `Tracer` whose `extract` replaces the whole context, instead of adding to it.
private struct ContextReplacingExtractTracer: Tracer, Sendable {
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
        context = .topLevel
    }

    func inject<Carrier, Inject>(_ context: ServiceContext, into carrier: inout Carrier, using injector: Inject)
    where Inject: Injector, Inject.Carrier == Carrier {}
}

/// A `Tracer` that records the context of every `startSpan` call.
private final class ContextRecordingTracer: Tracer, @unchecked Sendable {
    private(set) var receivedContexts: [ServiceContext] = []

    func startSpan<Instant: TracerInstant>(
        _ operationName: String,
        context: @autoclosure () -> ServiceContext,
        ofKind kind: SpanKind,
        at instant: @autoclosure () -> Instant,
        function: String,
        file fileID: String,
        line: UInt
    ) -> NoOpTracer.NoOpSpan {
        let received = context()
        self.receivedContexts.append(received)
        return NoOpTracer.NoOpSpan(context: received)
    }

    func forceFlush() {}

    func extract<Carrier, Extract>(_ carrier: Carrier, into context: inout ServiceContext, using extractor: Extract)
    where Extract: Extractor, Extract.Carrier == Carrier {}

    func inject<Carrier, Inject>(_ context: ServiceContext, into carrier: inout Carrier, using injector: Inject)
    where Inject: Injector, Inject.Carrier == Carrier {}
}

/// A `Tracer` that records `activeSpan(identifiedBy:)` lookups and `forceFlush()` calls.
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
