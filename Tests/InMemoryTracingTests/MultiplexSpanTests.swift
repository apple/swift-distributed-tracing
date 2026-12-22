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

import InMemoryTracing
@_spi(Locking) import Instrumentation
import Testing
import Tracing

@Suite("MultiplexSpan")
struct MultiplexSpanTests {

    // MARK: - Attributes

    @Test("Setting an attribute keeps the attributes each wrapped span has on its own")
    func attributeWriteKeepsOwnAttributes() {
        let a = InMemoryTracer.prefixed("a")
        let b = InMemoryTracer.prefixed("b")
        let span = MultiplexTracer([a, b]).startSpan("op")

        a.activeSpans[0].attributes["only.a"] = "A"
        b.activeSpans[0].attributes["only.b"] = "B"
        span.attributes["shared"] = "S"
        span.end()

        let finishedA = a.finishedSpans[0].attributes
        let finishedB = b.finishedSpans[0].attributes
        #expect(finishedA.get("only.a") == "A")
        #expect(finishedA.get("only.b") == nil)
        #expect(finishedA.get("shared") == "S")
        #expect(finishedB.get("only.b") == "B")
        #expect(finishedB.get("only.a") == nil)
        #expect(finishedB.get("shared") == "S")
    }

    @Test("Removing an attribute removes only that attribute from every wrapped span")
    func attributeRemovalKeepsOwnAttributes() {
        let a = InMemoryTracer.prefixed("a")
        let b = InMemoryTracer.prefixed("b")
        let span = MultiplexTracer([a, b]).startSpan("op")

        span.attributes["shared"] = "S"
        a.activeSpans[0].attributes["only.a"] = "A"
        b.activeSpans[0].attributes["only.b"] = "B"
        span.attributes["shared"] = nil
        span.end()

        #expect(a.finishedSpans[0].attributes.get("shared") == nil)
        #expect(a.finishedSpans[0].attributes.get("only.a") == "A")
        #expect(b.finishedSpans[0].attributes.get("shared") == nil)
        #expect(b.finishedSpans[0].attributes.get("only.b") == "B")
    }

    @Test("updateAttributes keeps the attributes each wrapped span has on its own")
    func updateAttributesKeepsOwnAttributes() {
        let a = InMemoryTracer.prefixed("a")
        let b = InMemoryTracer.prefixed("b")
        let span = MultiplexTracer([a, b]).startSpan("op")

        b.activeSpans[0].attributes["only.b"] = "B"
        span.updateAttributes { $0["shared"] = "S" }
        span.end()

        #expect(a.finishedSpans[0].attributes.get("shared") == "S")
        #expect(b.finishedSpans[0].attributes.get("shared") == "S")
        #expect(b.finishedSpans[0].attributes.get("only.b") == "B")
        #expect(a.finishedSpans[0].attributes.get("only.b") == nil)
    }

    @Test("Removing an attribute works when the first wrapped span records no attributes")
    func attributeRemovalBehindNonRecordingTracer() {
        let recorder = InMemoryTracer.prefixed("r")
        let span = MultiplexTracer([NoOpTracer(), recorder]).startSpan("op")

        span.attributes["x"] = "1"
        #expect(recorder.activeSpans[0].attributes.get("x") == "1")
        span.attributes["x"] = nil
        #expect(recorder.activeSpans[0].attributes.get("x") == nil)
        span.end()
    }

    @Test("Reading attributes gives the attributes of every wrapped span, and the later span wins")
    func attributesAreReadFromEverySpan() {
        let a = InMemoryTracer.prefixed("a")
        let b = InMemoryTracer.prefixed("b")
        let span = MultiplexTracer([a, b]).startSpan("op")

        a.activeSpans[0].attributes["only.a"] = "A"
        b.activeSpans[0].attributes["only.b"] = "B"
        a.activeSpans[0].attributes["both"] = "from a"
        b.activeSpans[0].attributes["both"] = "from b"

        #expect(span.attributes.get("only.a") == "A")
        #expect(span.attributes.get("only.b") == "B")
        #expect(span.attributes.get("both") == "from b")
        span.end()
    }

    @Test("Setting a read attribute value back does not copy the attributes of one span to another")
    func readingAndSettingDoesNotLeakAttributes() {
        let a = InMemoryTracer.prefixed("a")
        let b = InMemoryTracer.prefixed("b")
        let span = MultiplexTracer([a, b]).startSpan("op")

        a.activeSpans[0].attributes["only.a"] = "A"
        span.attributes["shared"] = "S"
        span.end()

        #expect(b.finishedSpans[0].attributes.get("only.a") == nil)
        #expect(b.finishedSpans[0].attributes.get("shared") == "S")
    }

    @Test("Setting a value that equals the value that was read does not change a span that holds another value")
    func settingTheReadValueIsNoChange() {
        let a = InMemoryTracer.prefixed("a")
        let b = InMemoryTracer.prefixed("b")
        let span = MultiplexTracer([a, b]).startSpan("op")

        a.activeSpans[0].attributes["x"] = "1"
        b.activeSpans[0].attributes["x"] = "2"
        span.attributes["x"] = "2"
        span.end()

        #expect(a.finishedSpans[0].attributes.get("x") == "1")
        #expect(b.finishedSpans[0].attributes.get("x") == "2")
    }

    @Test("Setting a value that equals the compared value does not write it to a span that has no value")
    func settingTheComparedValueDoesNotWriteToASpanWithoutIt() {
        let a = InMemoryTracer.prefixed("a")
        let b = InMemoryTracer.prefixed("b")
        let span = MultiplexTracer([a, b]).startSpan("op")

        a.activeSpans[0].attributes["http.method"] = "GET"
        span.attributes["http.method"] = "GET"
        span.end()

        #expect(a.finishedSpans[0].attributes.get("http.method") == "GET")
        #expect(b.finishedSpans[0].attributes.get("http.method") == nil)
    }

    // MARK: - Concurrency

    @Test("Changes from several tasks at the same time reach every wrapped span exactly once")
    func concurrentChangesReachEverySpan() async {
        let firstLog = CallLog()
        let secondLog = CallLog()
        let span = MultiplexTracer([LoggingTracer(log: firstLog), LoggingTracer(log: secondLog)]).startSpan("op")

        await withTaskGroup(of: Void.self) { group in
            for task in 0..<4 {
                group.addTask {
                    for index in 0..<50 {
                        span.addEvent(SpanEvent(name: "event-\(task)-\(index)"))
                        span.setStatus(.init(code: .ok, message: "status-\(task)-\(index)"))
                    }
                }
            }
        }

        let expected = (0..<4).flatMap { task in
            (0..<50).flatMap { index in ["event-\(task)-\(index)", "status-\(task)-\(index)"] }
        }.sorted()
        #expect(firstLog.calls.sorted() == expected)
        #expect(secondLog.calls.sorted() == expected)
    }

    // MARK: - Other operations

    @Test("Status, events, links, errors and end reach every wrapped span")
    func operationsReachEverySpan() {
        let a = InMemoryTracer.prefixed("a")
        let b = InMemoryTracer.prefixed("b")
        let multiplex = MultiplexTracer([a, b])
        let other = multiplex.startSpan("other")
        let span = multiplex.startSpan("op")

        span.operationName = "renamed"
        span.setStatus(.init(code: .error, message: "failed"))
        span.addEvent(SpanEvent(name: "event"))
        span.addLink(SpanLink(context: other.context, attributes: [:]))
        span.recordError(ExampleError(), attributes: [:])
        span.end()

        for tracer in [a, b] {
            let finished = tracer.finishedSpan(named: "renamed")
            #expect(finished.status?.message == "failed")
            #expect(finished.events.map(\.name) == ["event"])
            #expect(finished.links.count == 1)
            #expect(finished.errors.count == 1)
        }
    }

    // MARK: - Hierarchy

    @Test("Spans keep their hierarchy in a tracer when other tracers write other keys")
    func hierarchyWithTracersThatUseOtherKeys() {
        let inMemory = InMemoryTracer.prefixed("a")
        let marker = MarkerTracer()

        withTracer(MultiplexTracer([inMemory, marker])) {
            withSpan("root") { _ in
                withSpan("child") { _ in }
            }
        }

        let root = inMemory.finishedSpan(named: "root")
        #expect(root.parentSpanID == nil)
        #expect(inMemory.finishedSpan(named: "child").parentSpanID == root.spanID)
        // The second tracer sees the first tracer's context, and its own context from the parent span.
        #expect(marker.receivedContexts.count == 2)
        #expect(marker.receivedContexts[1].inMemorySpanContext != nil)
        #expect(marker.receivedContexts[1][MarkerTracer.MarkerKey.self] == 1)
    }
}

// MARK: - Fixtures

private struct ExampleError: Error {}

/// A `Tracer` that stores a counter under its own key, and records the contexts it receives.
private final class MarkerTracer: Tracer, @unchecked Sendable {
    enum MarkerKey: ServiceContextKey {
        typealias Value = Int
    }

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
        var newContext = context()
        self.receivedContexts.append(newContext)
        newContext[MarkerKey.self] = self.receivedContexts.count
        return NoOpTracer.NoOpSpan(context: newContext)
    }

    func forceFlush() {}

    func extract<Carrier, Extract>(_ carrier: Carrier, into context: inout ServiceContext, using extractor: Extract)
    where Extract: Extractor, Extract.Carrier == Carrier {}

    func inject<Carrier, Inject>(_ context: ServiceContext, into carrier: inout Carrier, using injector: Inject)
    where Inject: Injector, Inject.Carrier == Carrier {}
}

/// Records the calls that a ``LoggingSpan`` receives. The log has its own lock, so a failure shows a lost or doubled
/// call and not a data race in the log.
private final class CallLog: Sendable {
    private let storage = LockedValueBox<[String]>([])

    var calls: [String] { self.storage.withValue { $0 } }

    func record(_ call: String) {
        self.storage.withValue { $0.append(call) }
    }
}

private struct LoggingTracer: Tracer {
    let log: CallLog

    func startSpan<Instant: TracerInstant>(
        _ operationName: String,
        context: @autoclosure () -> ServiceContext,
        ofKind kind: SpanKind,
        at instant: @autoclosure () -> Instant,
        function: String,
        file fileID: String,
        line: UInt
    ) -> LoggingSpan {
        LoggingSpan(log: self.log, context: context())
    }

    func forceFlush() {}

    func extract<Carrier, Extract>(_ carrier: Carrier, into context: inout ServiceContext, using extractor: Extract)
    where Extract: Extractor, Extract.Carrier == Carrier {}

    func inject<Carrier, Inject>(_ context: ServiceContext, into carrier: inout Carrier, using injector: Inject)
    where Inject: Injector, Inject.Carrier == Carrier {}
}

private struct LoggingSpan: Tracing.Span {
    let log: CallLog
    let context: ServiceContext
    var operationName: String {
        get { "op" }
        nonmutating set {}
    }
    var attributes: SpanAttributes {
        get { [:] }
        nonmutating set {}
    }
    var isRecording: Bool { true }

    func setStatus(_ status: SpanStatus) { self.log.record(status.message ?? "") }
    func addEvent(_ event: SpanEvent) { self.log.record(event.name) }
    func addLink(_ link: SpanLink) {}
    func recordError<Instant: TracerInstant>(
        _ error: Error,
        attributes: SpanAttributes,
        at instant: @autoclosure () -> Instant
    ) {}
    func end<Instant: TracerInstant>(at instant: @autoclosure () -> Instant) {}
}

extension InMemoryTracer {
    /// A tracer whose trace and span IDs start with `prefix`.
    static func prefixed(_ prefix: String) -> InMemoryTracer {
        let traces = LockedValueBox<Int>(0)
        let spans = LockedValueBox<Int>(0)
        @Sendable func next(_ counter: LockedValueBox<Int>) -> Int {
            counter.withValue { value in
                value += 1
                return value
            }
        }
        return InMemoryTracer(
            idGenerator: .init(
                nextTraceID: { "\(prefix)-trace-\(next(traces))" },
                nextSpanID: { "\(prefix)-span-\(next(spans))" }
            )
        )
    }

    func finishedSpan(named name: String) -> FinishedInMemorySpan {
        guard let span = self.finishedSpans.first(where: { $0.operationName == name }) else {
            Issue.record("No finished span named \(name)")
            return self.finishedSpans[0]
        }
        return span
    }
}
