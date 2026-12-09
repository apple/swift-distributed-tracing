//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift Distributed Tracing open source project
//
// Copyright (c) 2025 Apple Inc. and the Swift Distributed Tracing project authors
// Licensed under Apache License v2.0
//
// See LICENSE.txt for license information
// See CONTRIBUTORS.txt for the list of Swift Distributed Tracing project authors
//
// SPDX-License-Identifier: Apache-2.0
//
//===----------------------------------------------------------------------===//

import Benchmark
import InMemoryTracing
import Tracing

private enum EntryKey<Index: Sendable>: InstrumentationContextKey {
    typealias Value = String
}

private struct DictionaryExtractor: Extractor {
    func extract(key: String, from carrier: [String: String]) -> String? { carrier[key] }
}

/// Benchmarks of `MultiplexTracer` and `MultiplexSpan`.
func multiplexBenchmarks() {
    let configuration: Benchmark.Configuration = .init(
        metrics: [.mallocCountTotal, .instructions],
        timeUnits: .nanoseconds,
        scalingFactor: .kilo
    )

    for count in [1, 2, 4] {
        Benchmark("Multiplex.withSpan.\(count) NoOpTracers", configuration: configuration) { benchmark in
            let tracer = MultiplexTracer((0..<count).map { _ in NoOpTracer() })
            withTracer(tracer) {
                benchmark.startMeasurement()
                for _ in benchmark.scaledIterations {
                    withSpan("name") { span in
                        blackHole(span)
                    }
                }
                benchmark.stopMeasurement()
            }
        }

        Benchmark("Multiplex.startSpan_end.\(count) NoOpTracers", configuration: configuration) { benchmark in
            let tracer = MultiplexTracer((0..<count).map { _ in NoOpTracer() })
            benchmark.startMeasurement()
            for _ in benchmark.scaledIterations {
                let span = tracer.startSpan("name")
                blackHole(span)
                span.end()
            }
            benchmark.stopMeasurement()
        }

        Benchmark("Multiplex.extract.\(count) NoOpTracers, context of 8 entries", configuration: configuration) {
            benchmark in
            let tracer = MultiplexTracer((0..<count).map { _ in NoOpTracer() })
            var context = ServiceContext.topLevel
            context[EntryKey<Int>.self] = "a"
            context[EntryKey<String>.self] = "b"
            context[EntryKey<Double>.self] = "c"
            context[EntryKey<Bool>.self] = "d"
            context[EntryKey<UInt>.self] = "e"
            context[EntryKey<Int8>.self] = "f"
            context[EntryKey<Int16>.self] = "g"
            context[EntryKey<Int32>.self] = "h"
            benchmark.startMeasurement()
            for _ in benchmark.scaledIterations {
                var copy = context
                tracer.extract([:], into: &copy, using: DictionaryExtractor())
                blackHole(copy)
            }
            benchmark.stopMeasurement()
        }

        Benchmark("Multiplex.setAttribute.\(count) InMemoryTracers, 8 attributes", configuration: configuration) {
            benchmark in
            let tracers = (0..<count).map { _ in InMemoryTracer() }
            let span = MultiplexTracer(tracers).startSpan("name")
            for index in 0..<8 {
                span.attributes["attribute-\(index)"] = "value"
            }
            benchmark.startMeasurement()
            for iteration in benchmark.scaledIterations {
                span.attributes["changing"] = iteration % 2 == 0 ? "even" : "odd"
            }
            benchmark.stopMeasurement()
            span.end()
        }
    }

    for count in [2, 4] {
        Benchmark("Multiplex.readAttributes.\(count) InMemoryTracers, 8 attributes", configuration: configuration) {
            benchmark in
            let tracers = (0..<count).map { _ in InMemoryTracer() }
            let span = MultiplexTracer(tracers).startSpan("name")
            for index in 0..<8 {
                span.attributes["attribute-\(index)"] = "value"
            }
            benchmark.startMeasurement()
            for _ in benchmark.scaledIterations {
                blackHole(span.attributes)
            }
            benchmark.stopMeasurement()
            span.end()
        }
    }

    Benchmark("Multiplex.setAttribute.plain InMemoryTracer span, 8 attributes", configuration: configuration) {
        benchmark in
        let span = InMemoryTracer().startSpan("name")
        for index in 0..<8 {
            span.attributes["attribute-\(index)"] = "value"
        }
        benchmark.startMeasurement()
        for iteration in benchmark.scaledIterations {
            span.attributes["changing"] = iteration % 2 == 0 ? "even" : "odd"
        }
        benchmark.stopMeasurement()
        span.end()
    }
}
