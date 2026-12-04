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
import Testing

@testable import Tracing

/// Tests for the two uses of `MultiplexTracer`: several tracers for the whole application, and one more tracer
/// for the duration of a scope. All tracers are `InMemoryTracer` values, so they share one context key.
@Suite("MultiplexTracer scoping")
struct MultiplexTracerScopingTests {

    // MARK: - Use case 1: several tracers in the application

    @Test("A MultiplexTracer records the same operations in all of its tracers")
    func applicationWideTracers() {
        let a = InMemoryTracer.prefixed("a")
        let b = InMemoryTracer.prefixed("b")
        let c = InMemoryTracer.prefixed("c")
        let multiplex = a.adding([b]).adding([c])

        withTracer(multiplex) {
            withSpan("request") { _ in
                withSpan("database") { _ in }
            }
        }

        for (prefix, tracer) in [("a", a), ("b", b), ("c", c)] {
            let request = tracer.finishedSpan(named: "request")
            let database = tracer.finishedSpan(named: "database")
            #expect(request.spanID.hasPrefix(prefix))
            #expect(request.parentSpanID == nil)
            #expect(database.parentSpanID == request.spanID)
        }
    }

    // MARK: - Use case 2: one more tracer for a scope

    @Test("withTracer(extraRecording:) in a scope records the scope's spans in the recording tracer too")
    func scopedTracerAddedToActiveTracer() {
        let app = InMemoryTracer.prefixed("app")
        let library = InMemoryTracer.prefixed("lib")

        withTracer(app) {
            withSpan("handler") { _ in
                withTracer(extraRecording: [library]) {
                    withSpan("library-operation") { _ in
                        withSpan("library-step") { _ in }
                    }
                }
                withSpan("after-library") { _ in }
            }
        }

        // The application's tracer keeps one hierarchy through the scope.
        let handler = app.finishedSpan(named: "handler")
        let operation = app.finishedSpan(named: "library-operation")
        #expect(operation.parentSpanID == handler.spanID)
        #expect(app.finishedSpan(named: "library-step").parentSpanID == operation.spanID)
        #expect(app.finishedSpan(named: "after-library").parentSpanID == handler.spanID)

        // The recording tracer starts a trace at the scope and keeps its own hierarchy inside it.
        let libraryOperation = library.finishedSpan(named: "library-operation")
        #expect(libraryOperation.parentSpanID == nil)
        #expect(libraryOperation.spanID.hasPrefix("lib-"))
        #expect(library.finishedSpan(named: "library-step").parentSpanID == libraryOperation.spanID)
        #expect(library.finishedSpans.count == 2)
    }

    @Test("withTracer(_:extraRecording: []) is withTracer(_:_:)")
    func propagatingWithoutRecordingTracersEqualsPlainWithTracer() {
        func run(
            _ scope: (InMemoryTracer, () -> Void) -> Void
        ) -> (spans: [String], parents: [String?], injected: [String], tracerIsTheTracer: Bool) {
            let tracer = InMemoryTracer.prefixed("t")
            var injected: [String: String] = [:]
            nonisolated(unsafe) var tracerIsTheTracer = false
            scope(tracer) {
                tracerIsTheTracer = InstrumentationSystem.tracer is InMemoryTracer
                withSpan("outer") { _ in
                    withSpan("inner") { _ in }
                    InstrumentationSystem.instrument.inject(
                        ServiceContext.current ?? .topLevel,
                        into: &injected,
                        using: MultiplexTestInjector()
                    )
                }
            }
            let finished = tracer.finishedSpans
            return (
                finished.map(\.operationName),
                finished.map(\.parentSpanID),
                injected.keys.sorted(),
                tracerIsTheTracer
            )
        }

        let plain = run { tracer, body in withTracer(tracer, body) }
        let multiplex = run { tracer, body in withTracer(tracer, extraRecording: [], body) }

        #expect(plain.tracerIsTheTracer)
        #expect(multiplex.tracerIsTheTracer)
        #expect(plain.spans == multiplex.spans)
        #expect(plain.parents == multiplex.parents)
        #expect(plain.injected == multiplex.injected)
        #expect(!plain.injected.isEmpty)
    }

    @Test("withTracer(extraRecording:) adds every tracer of nested scopes and keeps the active tracer")
    func nestedAddingScopesStack() {
        let app = InMemoryTracer.prefixed("app")
        let first = InMemoryTracer.prefixed("first")
        let second = InMemoryTracer.prefixed("second")

        withTracer(app) {
            withTracer(extraRecording: [first]) {
                withTracer(extraRecording: [second]) {
                    withSpan("operation") { _ in }
                }
                withSpan("only-first") { _ in }
            }
        }

        #expect(app.finishedSpans.map(\.operationName).sorted() == ["only-first", "operation"])
        #expect(first.finishedSpans.map(\.operationName).sorted() == ["only-first", "operation"])
        #expect(second.finishedSpans.map(\.operationName) == ["operation"])
        #expect(first.finishedSpan(named: "operation").parentSpanID == nil)
        #expect(second.finishedSpan(named: "operation").parentSpanID == nil)
    }

    @Test("withTracer(extraRecording:) works with an asynchronous closure")
    func addingInAsyncScope() async {
        let app = InMemoryTracer.prefixed("app")
        let library = InMemoryTracer.prefixed("lib")

        await withTracer(app) {
            await withTracer(extraRecording: [library]) {
                await withSpan("operation") { _ in
                    await withSpan("step") { _ in }
                }
            }
        }

        for tracer in [app, library] {
            let operation = tracer.finishedSpan(named: "operation")
            #expect(tracer.finishedSpan(named: "step").parentSpanID == operation.spanID)
        }
    }

    @Test("withTracer(extraRecording:) makes the recording tracer the active tracer when no tracer is active")
    func addingWithoutActiveTracer() {
        let library = InMemoryTracer.prefixed("lib")

        withTracer(extraRecording: [library]) {
            withSpan("outer") { _ in
                withSpan("inner") { _ in }
            }
        }

        #expect(library.finishedSpan(named: "inner").parentSpanID == library.finishedSpan(named: "outer").spanID)
    }

    @Test("Two scopes that add the same tracer start two separate traces in it")
    func siblingScopesStartSeparateTraces() {
        let app = InMemoryTracer.prefixed("app")
        let library = InMemoryTracer.prefixed("lib")

        withTracer(app) {
            withSpan("handler") { _ in
                for _ in 0..<2 {
                    withTracer(extraRecording: [library]) {
                        withSpan("library-operation") { _ in }
                    }
                }
            }
        }

        let operations = library.finishedSpans.filter { $0.operationName == "library-operation" }
        #expect(operations.count == 2)
        #expect(operations.allSatisfy { $0.parentSpanID == nil })
        #expect(Set(operations.map(\.traceID)).count == 2)
    }

    @Test("A scope outside any tracer records in the recording tracer only")
    func addingToNoOpTracerRecordsInAddedTracerOnly() {
        let library = InMemoryTracer.prefixed("lib")

        withTracer(NoOpTracer().adding([library])) {
            withSpan("outer") { _ in
                withSpan("inner") { _ in }
            }
        }

        #expect(library.finishedSpan(named: "inner").parentSpanID == library.finishedSpan(named: "outer").spanID)
    }

    @Test("extraRecording on a MultiplexTracer keeps the tracers it already has")
    func addingKeepsExistingTracers() {
        let a = InMemoryTracer.prefixed("a")
        let b = InMemoryTracer.prefixed("b")
        let c = InMemoryTracer.prefixed("c")
        let base = a.adding([b])

        withTracer(base) {
            withSpan("outer") { _ in
                withTracer(base.adding([c])) {
                    withSpan("inner") { _ in }
                }
            }
        }

        for tracer in [a, b] {
            #expect(
                tracer.finishedSpan(named: "inner").parentSpanID == tracer.finishedSpan(named: "outer").spanID
            )
        }
        #expect(c.finishedSpan(named: "inner").parentSpanID == nil)
    }

    @Test("withTracer(extraRecording:) through the active tracer keeps the tracers of a scoped MultiplexTracer")
    func addingToActiveMultiplexTracer() {
        let a = InMemoryTracer.prefixed("a")
        let b = InMemoryTracer.prefixed("b")
        let c = InMemoryTracer.prefixed("c")

        withTracer(a.adding([b])) {
            withSpan("outer") { _ in
                withTracer(extraRecording: [c]) {
                    withSpan("inner") { _ in }
                }
            }
        }

        for tracer in [a, b] {
            #expect(
                tracer.finishedSpan(named: "inner").parentSpanID == tracer.finishedSpan(named: "outer").spanID
            )
        }
        #expect(c.finishedSpan(named: "inner").parentSpanID == nil)
    }

    @Test("extraRecording leaves the tracer it is called on unchanged")
    func addingLeavesOriginalUnchanged() {
        let a = InMemoryTracer.prefixed("a")
        let b = InMemoryTracer.prefixed("b")
        let c = InMemoryTracer.prefixed("c")
        let base = a.adding([b])
        _ = base.adding([c])

        withTracer(base) {
            withSpan("op") { _ in }
        }

        #expect(c.finishedSpans.isEmpty)
        #expect(a.finishedSpans.count == 1)
        #expect(b.finishedSpans.count == 1)
    }

    @Test("Two different additions to one MultiplexTracer don't share a context")
    func siblingAdditionsDoNotShareContexts() {
        let a = InMemoryTracer.prefixed("a")
        let c = InMemoryTracer.prefixed("c")
        let d = InMemoryTracer.prefixed("d")
        let base = a

        withTracer(base.adding([c])) {
            withSpan("outer") { _ in
                withTracer(base.adding([d])) {
                    withSpan("inner") { _ in }
                }
            }
        }

        #expect(d.finishedSpan(named: "inner").parentSpanID == nil)
        #expect(c.finishedSpans.map(\.operationName) == ["outer"])
    }

    @Test("A MultiplexTracer built later doesn't pick up the contexts of an unrelated one")
    func unrelatedMultiplexTracerStartsFresh() {
        let a = InMemoryTracer.prefixed("a")
        let b = InMemoryTracer.prefixed("b")
        let x = InMemoryTracer.prefixed("x")
        let y = InMemoryTracer.prefixed("y")

        withTracer(a.adding([b])) {
            withSpan("outer") { _ in
                withTracer(x.adding([y])) {
                    withSpan("inner") { _ in }
                }
            }
        }

        #expect(y.finishedSpan(named: "inner").parentSpanID == nil)
        #expect(b.finishedSpans.map(\.operationName) == ["outer"])
    }

    // MARK: - Links

    @Test("Every span of a recording tracer links to the propagating tracer's span for the same operation")
    func additionalSpansLinkToMainSpans() {
        let app = InMemoryTracer.prefixed("app")
        let library = InMemoryTracer.prefixed("lib")

        withTracer(app) {
            withSpan("handler") { _ in
                withTracer(extraRecording: [library]) {
                    withSpan("library-operation") { _ in
                        withSpan("library-step") { _ in }
                    }
                }
            }
        }

        // Each library span links to the application span of the same operation, not to the span the scope
        // started in.
        for name in ["library-operation", "library-step"] {
            let links = library.finishedSpan(named: name).links
            #expect(links.count == 1)
            #expect(links.first?.context.inMemorySpanContext?.spanID == app.finishedSpan(named: name).spanID)
        }
        #expect(app.finishedSpans.allSatisfy { $0.links.isEmpty })
    }

    // MARK: - Child tasks

    @Test("Child tasks each continue the hierarchy of every tracer")
    func childTasksContinueEveryHierarchy() async {
        let app = InMemoryTracer.prefixed("app")
        let library = InMemoryTracer.prefixed("lib")

        await withTracer(app) {
            await withTracer(extraRecording: [library]) {
                await withSpan("parent") { _ in
                    await withTaskGroup(of: Void.self) { group in
                        for index in 0..<5 {
                            group.addTask {
                                await withSpan("child-\(index)") { _ in }
                            }
                        }
                    }
                }
            }
        }

        for tracer in [app, library] {
            let parent = tracer.finishedSpan(named: "parent")
            for index in 0..<5 {
                #expect(tracer.finishedSpan(named: "child-\(index)").parentSpanID == parent.spanID)
            }
        }
    }

    // MARK: - Nested combined tracers

    @Test("A combined tracer inside the propagating instrument keeps every hierarchy")
    func combinedTracerInsidePropagatingInstrument() {
        let a = InMemoryTracer.prefixed("a")
        let b = InMemoryTracer.prefixed("b")
        let c = InMemoryTracer.prefixed("c")
        // The active instrument is a combined tracer `a` + `b`, wrapped together with a propagator.
        let inner = a.adding([b])
        let instrument = MultiplexInstrument([inner, ScopingTestPropagator()])
        let outer = MultiplexTracer(propagating: instrument, recording: [c])

        withTracer(outer) {
            withSpan("root") { _ in
                withSpan("child") { _ in }
            }
        }

        for tracer in [a, b, c] {
            let root = tracer.finishedSpan(named: "root")
            #expect(root.parentSpanID == nil)
            #expect(tracer.finishedSpan(named: "child").parentSpanID == root.spanID)
        }
    }

    // MARK: - Logs

    @Test("A log metadata provider can read the context of a recording tracer")
    func providerReadsAddedTracerContext() {
        let app = InMemoryTracer.prefixed("app")
        let library = InMemoryTracer.prefixed("lib")

        withTracer(app) {
            withTracer(extraRecording: [library]) {
                withSpan("operation") { _ in
                    // What a metadata provider does: find the active MultiplexTracer, then each tracer's context.
                    let multiplex = InstrumentationSystem.tracer as? MultiplexTracer
                    let contexts = multiplex?.contexts(in: ServiceContext.current ?? .topLevel) ?? []

                    #expect(contexts.count == 2)
                    #expect(contexts.first?.context.inMemorySpanContext?.spanID.hasPrefix("app-") == true)
                    #expect(contexts.last?.context.inMemorySpanContext?.spanID.hasPrefix("lib-") == true)
                    #expect(contexts.last?.tracer is InMemoryTracer)
                }
            }
        }
    }

    // MARK: - Ambient context

    @Test("The ambient context holds the propagating tracer's span context")
    func ambientContextHoldsMainTracerContext() {
        let a = InMemoryTracer.prefixed("a")
        let b = InMemoryTracer.prefixed("b")

        withTracer(a.adding([b])) {
            withSpan("root") { _ in
                withSpan("child") { _ in
                    let ambient = ServiceContext.current?.inMemorySpanContext
                    #expect(ambient?.spanID == a.activeSpans.first { $0.operationName == "child" }?.spanID)
                    #expect(ambient?.spanID.hasPrefix("a-") == true)
                }
            }
        }
    }

    @Test("extract puts the propagating tracer's remote parent into the ambient context")
    func extractPutsRemoteParentIntoAmbientContext() {
        let a = InMemoryTracer.prefixed("a")
        let b = InMemoryTracer.prefixed("b")
        let carrier = [
            InMemoryTracer.traceIDKey: "remote-trace",
            InMemoryTracer.spanIDKey: "remote-span",
        ]

        var context = ServiceContext.topLevel
        a.adding([b]).extract(carrier, into: &context, using: MultiplexTestExtractor())

        #expect(context.inMemorySpanContext?.spanID == "remote-span")
    }

    @Test("A tracer added to the active tracer leaves the active tracer's span in the ambient context")
    func addingKeepsActiveTracerInAmbientContext() {
        let app = InMemoryTracer.prefixed("app")
        let library = InMemoryTracer.prefixed("lib")

        withTracer(app) {
            withSpan("handler") { _ in
                withTracer(extraRecording: [library]) {
                    withSpan("operation") { _ in
                        let ambient = ServiceContext.current?.inMemorySpanContext
                        #expect(ambient?.spanID == app.activeSpans.first { $0.operationName == "operation" }?.spanID)
                    }
                }
            }
        }
    }

    // MARK: - Replacing the active tracer

    @Test("withTracer with a single tracer inside a MultiplexTracer scope replaces all of its tracers")
    func singleTracerReplacesMultiplexTracer() {
        let a = InMemoryTracer.prefixed("a")
        let b = InMemoryTracer.prefixed("b")
        let single = InMemoryTracer.prefixed("single")

        withTracer(a.adding([b])) {
            withSpan("outer") { _ in
                withTracer(single) {
                    withSpan("inner") { _ in }
                }
                withSpan("after") { _ in }
            }
        }

        #expect(single.finishedSpans.map(\.operationName) == ["inner"])
        for tracer in [a, b] {
            #expect(tracer.finishedSpans.map(\.operationName).sorted() == ["after", "outer"])
            #expect(
                tracer.finishedSpan(named: "after").parentSpanID == tracer.finishedSpan(named: "outer").spanID
            )
        }
    }

    @Test("withTracer with a MultiplexTracer inside a single tracer's scope replaces that tracer")
    func multiplexTracerReplacesSingleTracer() {
        let single = InMemoryTracer.prefixed("single")
        let b = InMemoryTracer.prefixed("b")
        let c = InMemoryTracer.prefixed("c")

        withTracer(single) {
            withSpan("outer") { _ in
                withTracer(b.adding([c])) {
                    withSpan("inner") { _ in }
                }
                withSpan("after") { _ in }
            }
        }

        #expect(single.finishedSpans.map(\.operationName).sorted() == ["after", "outer"])
        #expect(
            single.finishedSpan(named: "after").parentSpanID == single.finishedSpan(named: "outer").spanID
        )
        for tracer in [b, c] {
            #expect(tracer.finishedSpans.map(\.operationName) == ["inner"])
        }
        // The propagating tracer continues from the ambient context, like any tracer scoped with `withTracer`. It
        // uses the same context keys as the tracer that was active, so it reads that tracer's span as its parent.
        // The recording tracer starts a new trace.
        #expect(b.finishedSpan(named: "inner").parentSpanID == single.finishedSpan(named: "outer").spanID)
        #expect(c.finishedSpan(named: "inner").parentSpanID == nil)
    }

    // MARK: - Nesting

    @Test("A MultiplexTracer as a recording tracer of another keeps every hierarchy")
    func multiplexTracerAsAdditionalTracer() {
        let a = InMemoryTracer.prefixed("a")
        let b = InMemoryTracer.prefixed("b")
        let c = InMemoryTracer.prefixed("c")
        let inner = b.adding([c])

        withTracer(a.adding([inner])) {
            withSpan("root") { _ in
                withSpan("child") { _ in }
            }
        }

        for tracer in [a, b, c] {
            let root = tracer.finishedSpan(named: "root")
            #expect(root.parentSpanID == nil)
            #expect(tracer.finishedSpan(named: "child").parentSpanID == root.spanID)
        }
    }

    // MARK: - Adding several tracers

    @Test("withTracer(extraRecording:) adds several tracers in one call")
    func addingSeveralTracers() {
        let app = InMemoryTracer.prefixed("app")
        let first = InMemoryTracer.prefixed("first")
        let second = InMemoryTracer.prefixed("second")

        withTracer(app) {
            withTracer(extraRecording: [first, second]) {
                withSpan("operation") { _ in
                    withSpan("step") { _ in }
                }
            }
        }

        for tracer in [app, first, second] {
            let operation = tracer.finishedSpan(named: "operation")
            #expect(tracer.finishedSpan(named: "step").parentSpanID == operation.spanID)
        }
        #expect(first.finishedSpan(named: "operation").parentSpanID == nil)
        #expect(second.finishedSpan(named: "operation").parentSpanID == nil)
    }

    @Test(
        "withTracer(_:extraRecording:) replaces the active tracer with the propagating tracer you pass"
    )
    func explicitMainTracerReplacesActiveTracer() {
        let active = InMemoryTracer.prefixed("active")
        let main = InMemoryTracer.prefixed("main")
        let additional = InMemoryTracer.prefixed("additional")

        withTracer(active) {
            withTracer(main, extraRecording: [additional]) {
                withSpan("operation") { _ in }
            }
        }

        #expect(active.finishedSpans.isEmpty)
        #expect(main.finishedSpans.map(\.operationName) == ["operation"])
        #expect(additional.finishedSpans.map(\.operationName) == ["operation"])
        #expect(additional.finishedSpan(named: "operation").links.count == 1)
    }

    @Test("withTracer(extraRecording:) with a propagating tracer and no active tracer needs no bootstrap")
    func explicitMainTracerWithoutActiveTracer() {
        let main = InMemoryTracer.prefixed("main")
        let additional = InMemoryTracer.prefixed("additional")

        withTracer(main, extraRecording: [additional]) {
            withSpan("operation") { _ in }
        }

        #expect(main.finishedSpans.count == 1)
        #expect(additional.finishedSpans.count == 1)
    }

    // MARK: - Propagation

    @Test("A tracer added for a scope doesn't change what the application tracer injects")
    func addedTracerDoesNotInject() {
        let app = InMemoryTracer.prefixed("app")
        let library = InMemoryTracer.prefixed("lib")
        let multiplex = app.adding([library])

        let span = multiplex.startSpan("client")
        var carrier = [String: String]()
        multiplex.inject(span.context, into: &carrier, using: ScopingTestInjector())
        span.end()

        #expect(carrier[InMemoryTracer.spanIDKey]?.hasPrefix("app-") == true)
        #expect(library.performedContextInjections.isEmpty)
    }
}

private struct ScopingTestInjector: Injector {
    func inject(_ value: String, forKey key: String, into carrier: inout [String: String]) {
        carrier[key] = value
    }
}

private struct ScopingTestPropagator: Instrument {
    func extract<Carrier, Extract>(
        _ carrier: Carrier,
        into context: inout InstrumentationContext,
        using extractor: Extract
    )
    where Extract: Extractor, Extract.Carrier == Carrier {}

    func inject<Carrier, Inject>(_ context: InstrumentationContext, into carrier: inout Carrier, using injector: Inject)
    where Inject: Injector, Inject.Carrier == Carrier {}
}
