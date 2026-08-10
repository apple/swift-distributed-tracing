//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift Distributed Tracing open source project
//
// Copyright (c) 2020-2023 Apple Inc. and the Swift Distributed Tracing project authors
// Licensed under Apache License v2.0
//
// See LICENSE.txt for license information
// See CONTRIBUTORS.txt for the list of Swift Distributed Tracing project authors
//
// SPDX-License-Identifier: Apache-2.0
//
//===----------------------------------------------------------------------===//

@_documentation(visibility: internal) @_exported import Instrumentation

@available(macOS 10.15, iOS 13, tvOS 13, watchOS 6, *)
extension InstrumentationSystem {
    /// Returns the active ``Tracer``: the one bound by the innermost enclosing ``withTracer(_:_:)-mixl`` scope
    /// if any, otherwise the one bootstrapped as part of the `InstrumentationSystem`.
    ///
    /// If the active instrument is a `MultiplexInstrument`, this looks for the first tracing instrument in it.
    ///
    /// - Returns: A ``Tracer`` if one is active, and ``NoOpTracer`` otherwise.
    public static var tracer: any Tracer {
        Self.multiplexInstrumentDiagnostic.warnOnceIfNeeded(activeInstrument: self.instrument)
        let found: (any Tracer)? =
            (self._findInstrument(where: { $0 is (any Tracer) }) as? (any Tracer))
        return found ?? NoOpTracer()
    }

    /// Returns the active ``Tracer``: the one bound by the innermost enclosing ``withTracer(_:_:)-mixl`` scope
    /// if any, otherwise the one bootstrapped as part of the `InstrumentationSystem`.
    ///
    /// If the active instrument is a `MultiplexInstrument`, this looks for the first tracing instrument in it.
    ///
    /// - Returns: A ``Tracer`` if one is active, and ``NoOpTracer`` otherwise.
    @available(*, deprecated, message: "prefer tracer")
    public static var legacyTracer: any LegacyTracer {
        Self.multiplexInstrumentDiagnostic.warnOnceIfNeeded(activeInstrument: self.instrument)
        let found: (any LegacyTracer)? =
            (self._findInstrument(where: { $0 is (any LegacyTracer) }) as? (any LegacyTracer))
        return found ?? NoOpTracer()
    }

    private static let multiplexInstrumentDiagnostic = MultiplexInstrumentDiagnostic()
}

/// Warns once per process when the active instrument is a `MultiplexInstrument` holding more than one
/// `Tracer` — only the first is ever used for span creation. Points at ``MultiplexTracer`` instead.
@available(macOS 10.15, iOS 13, tvOS 13, watchOS 6, *)
private final class MultiplexInstrumentDiagnostic: @unchecked Sendable {
    private let lock = ReadWriteLock()
    private var hasWarned = false

    func warnOnceIfNeeded(activeInstrument: Instrument) {
        guard let multiplex = activeInstrument as? MultiplexInstrument else { return }
        let tracerCount = multiplex.count { $0 is (any Tracer) }
        guard tracerCount > 1 else { return }
        self.lock.withWriterLock {
            guard !self.hasWarned else { return }
            self.hasWarned = true
            print(
                "[swift-distributed-tracing] warning: the bootstrapped MultiplexInstrument holds "
                    + "\(tracerCount) tracers; InstrumentationSystem.tracer only resolves the first of them, "
                    + "so the rest never create spans through withSpan/startSpan. "
                    + "Use MultiplexTracer instead to combine multiple tracers correctly."
            )
        }
    }
}
