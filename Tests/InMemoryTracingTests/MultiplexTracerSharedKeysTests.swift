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

@testable import Tracing

/// Tests for `MultiplexTracer` with tracers that store their state under the same `ServiceContextKey`.
///
/// Two `InMemoryTracer` values store their span context under one type-level key. They are the worst case
/// for a multiplexer. Each test gives the tracers different ID prefixes, so a span that reads the wrong
/// tracer's context shows up as a foreign ID.
@Suite("MultiplexTracer with tracers that share context keys")
struct MultiplexTracerSharedKeysTests {

    // MARK: - Attributes

    @Test("Setting an attribute on a MultiplexSpan keeps the attributes each wrapped span has on its own")
    func attributeWriteKeepsOwnAttributes() {
        let a = InMemoryTracer.prefixed("a")
        let b = InMemoryTracer.prefixed("b")
        let span = a.adding([b]).startSpan("op")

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

    @Test("Concurrent attribute changes leave every wrapped span with the same value")
    func concurrentAttributeChangesStayConsistent() async {
        for _ in 0..<300 {
            let a = InMemoryTracer.prefixed("a")
            let b = InMemoryTracer.prefixed("b")
            let span = a.adding([b]).startSpan("op")

            await withTaskGroup(of: Void.self) { group in
                for value in ["1", "2", "3", "4", "5", "6", "7", "8"] {
                    group.addTask {
                        for _ in 0..<300 {
                            span.attributes["key"] = value
                        }
                    }
                }
            }
            span.end()

            #expect(a.finishedSpans[0].attributes.get("key") == b.finishedSpans[0].attributes.get("key"))
        }
    }

    @Test("Removing an attribute on a MultiplexSpan removes only that attribute from every wrapped span")
    func attributeRemovalKeepsOwnAttributes() {
        let a = InMemoryTracer.prefixed("a")
        let b = InMemoryTracer.prefixed("b")
        let span = a.adding([b]).startSpan("op")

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

    @Test("updateAttributes on a MultiplexSpan keeps the attributes each wrapped span has on its own")
    func updateAttributesKeepsOwnAttributes() {
        let a = InMemoryTracer.prefixed("a")
        let b = InMemoryTracer.prefixed("b")
        let span = a.adding([b]).startSpan("op")

        b.activeSpans[0].attributes["only.b"] = "B"
        span.updateAttributes { $0["shared"] = "S" }
        span.end()

        #expect(a.finishedSpans[0].attributes.get("shared") == "S")
        #expect(b.finishedSpans[0].attributes.get("shared") == "S")
        #expect(b.finishedSpans[0].attributes.get("only.b") == "B")
        #expect(a.finishedSpans[0].attributes.get("only.b") == nil)
    }

    // MARK: - Hierarchy

    @Test("Each tracer keeps its own hierarchy when the tracers share a context key")
    func sameTypeTracersKeepOwnHierarchy() {
        let a = InMemoryTracer.prefixed("a")
        let b = InMemoryTracer.prefixed("b")

        withTracer(a.adding([b])) {
            withSpan("root") { _ in
                withSpan("child") { _ in }
            }
        }

        for tracer in [a, b] {
            let root = tracer.finishedSpan(named: "root")
            let child = tracer.finishedSpan(named: "child")
            #expect(root.parentSpanID == nil)
            #expect(child.parentSpanID == root.spanID)
            #expect(child.traceID == root.traceID)
        }
        #expect(a.finishedSpan(named: "root").spanID.hasPrefix("a-"))
        #expect(b.finishedSpan(named: "root").spanID.hasPrefix("b-"))
    }

    @Test("Siblings under one parent get that parent in every tracer")
    func siblingsShareTheirParentInEveryTracer() {
        let a = InMemoryTracer.prefixed("a")
        let b = InMemoryTracer.prefixed("b")

        withTracer(a.adding([b])) {
            withSpan("root") { _ in
                withSpan("first") { _ in }
                withSpan("second") { _ in }
            }
        }

        for tracer in [a, b] {
            let root = tracer.finishedSpan(named: "root")
            #expect(tracer.finishedSpan(named: "first").parentSpanID == root.spanID)
            #expect(tracer.finishedSpan(named: "second").parentSpanID == root.spanID)
        }
    }

    @Test("A tracer does not read the span of an earlier tracer that uses the same context key as its parent")
    func secondTracerStartsItsOwnTrace() {
        let a = InMemoryTracer.prefixed("a")
        let b = InMemoryTracer.prefixed("b")

        let span = a.adding([b]).startSpan("root")
        span.end()

        #expect(b.finishedSpan(named: "root").parentSpanID == nil)
        #expect(b.finishedSpan(named: "root").traceID.hasPrefix("b-"))
    }

    // MARK: - Propagation

    @Test("extract gives the propagating tracer the remote parent and leaves the recording tracers out")
    func extractUsesMainTracerOnly() {
        let a = InMemoryTracer.prefixed("a")
        let b = InMemoryTracer.prefixed("b")
        let multiplex = a.adding([b])
        let carrier = [
            InMemoryTracer.traceIDKey: "remote-trace",
            InMemoryTracer.spanIDKey: "remote-span",
        ]

        var context = ServiceContext.topLevel
        multiplex.extract(carrier, into: &context, using: MultiplexTestExtractor())
        let span = multiplex.startSpan("server", context: context)
        span.end()

        let server = a.finishedSpan(named: "server")
        #expect(server.parentSpanID == "remote-span")
        #expect(server.traceID == "remote-trace")
        #expect(b.finishedSpan(named: "server").parentSpanID == nil)
    }

    @Test("inject writes the propagating tracer's own span and leaves the other tracers out of the carrier")
    func injectUsesFirstTracerOnly() {
        let a = InMemoryTracer.prefixed("a")
        let b = InMemoryTracer.prefixed("b")
        let multiplex = a.adding([b])

        let span = multiplex.startSpan("client")
        var carrier = [String: String]()
        multiplex.inject(span.context, into: &carrier, using: MultiplexTestInjector())
        span.end()

        #expect(carrier[InMemoryTracer.spanIDKey]?.hasPrefix("a-") == true)
        #expect(a.performedContextInjections.first?.values[InMemoryTracer.spanIDKey]?.hasPrefix("a-") == true)
        #expect(b.performedContextInjections.isEmpty)
    }

    @Test("activeSpan(identifiedBy:) finds the span of every tracer")
    func activeSpanFindsEveryTracersSpan() {
        let a = InMemoryTracer.prefixed("a")
        let b = InMemoryTracer.prefixed("b")
        let multiplex = a.adding([b])

        let span = multiplex.startSpan("op")
        let found = multiplex.activeSpan(identifiedBy: span.context)
        found?.attributes["found"] = "yes"
        span.end()

        #expect(found != nil)
        #expect(a.finishedSpans[0].attributes.get("found") == "yes")
        #expect(b.finishedSpans[0].attributes.get("found") == "yes")
    }
}

// MARK: - Fixtures

extension Tracer {
    /// Test helper: this tracer propagates and `tracers` record.
    func adding(_ tracers: [any Tracer]) -> MultiplexTracer {
        MultiplexTracer(propagating: self, recording: tracers)
    }
}

extension InMemoryTracer {
    /// A tracer whose trace and span IDs start with `prefix`, so a span that reads the wrong tracer's
    /// context is visible in the test output.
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

struct MultiplexTestExtractor: Extractor {
    func extract(key: String, from carrier: [String: String]) -> String? {
        carrier[key]
    }
}

struct MultiplexTestInjector: Injector {
    func inject(_ value: String, forKey key: String, into carrier: inout [String: String]) {
        carrier[key] = value
    }
}
