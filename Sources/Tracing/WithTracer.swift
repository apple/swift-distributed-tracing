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

/// Makes the tracer the active instrument for the current task and any child tasks it spawns, for the
/// duration of a synchronous closure.
///
/// The task-local tracer exists for the duration of `operation`. Takes priority over the bootstrapped
/// instrument for both span creation and propagation, since a `Tracer` is an `Instrument`.
///
/// ```swift
/// @Test func spansAreCaptured() async {
///     let tracer = InMemoryTracer()
///     await withTracer(tracer) {
///         await withSpan("op") { _ in }   // emits into `tracer`
///     }
///     #expect(tracer.finishedSpans.count == 1)
/// }
/// ```
///
/// See <doc:TraceYourApplication#Scope-a-tracer-using-withTracer> for task inheritance, nesting, and
/// multi-instrument scoping.
///
/// - Parameters:
///   - tracer: The tracer to make active for the duration of `operation`.
///   - operation: The closure to run with `tracer` active.
/// - Returns: The value returned by the closure.
@available(macOS 10.15, iOS 13.0, tvOS 13.0, watchOS 6.0, *)
public func withTracer<Result, Failure: Error>(
    _ tracer: any Tracer,
    _ operation: () throws(Failure) -> Result
) throws(Failure) -> Result {
    try withTracer(tracer, extraRecording: [], operation)
}

/// Makes the tracer the active instrument for the current task and any child tasks it spawns, for the
/// duration of an asynchronous closure that inherits the caller's isolation.
///
/// The task-local tracer exists for the duration of `operation`. Takes priority over the bootstrapped
/// instrument for both span creation and propagation, since a `Tracer` is an `Instrument`.
///
/// ```swift
/// @Test func spansAreCaptured() async {
///     let tracer = InMemoryTracer()
///     await withTracer(tracer) {
///         await withSpan("op") { _ in }   // emits into `tracer`
///     }
///     #expect(tracer.finishedSpans.count == 1)
/// }
/// ```
///
/// See <doc:TraceYourApplication#Scope-a-tracer-using-withTracer> for task inheritance, nesting, and
/// multi-instrument scoping.
///
/// - Parameters:
///   - tracer: The tracer to make active for the duration of `operation`.
///   - operation: The async closure to run with `tracer` active.
/// - Returns: The value returned by the closure.
@available(macOS 10.15, iOS 13.0, tvOS 13.0, watchOS 6.0, *)
public nonisolated(nonsending) func withTracer<Result, Failure: Error>(
    _ tracer: any Tracer,
    _ operation: nonisolated(nonsending) () async throws(Failure) -> Result
) async throws(Failure) -> Result {
    try await withTracer(tracer, extraRecording: [], operation)
}

/// Records spans in more tracers for the duration of a synchronous closure, and replaces the active instrument with
/// `tracer`.
///
/// `tracer` injects, extracts and records. Each tracer in `tracers` only records. Without `tracers`, this is
/// `withTracer(_:_:)`. To keep the active instrument, use `withTracer(extraRecording:_:)`.
///
/// ```swift
/// withTracer(otelTracer, extraRecording: [fileTracer]) {
///     withSpan("operation") { _ in }   // emits into `otelTracer` and into `fileTracer`
/// }
/// ```
///
/// - Parameters:
///   - tracer: The tracer that injects, extracts and records.
///   - tracers: The tracers that record in addition to `tracer`. A class instance that is `tracer`, or that is listed
///     twice, is ignored. A value type is never ignored.
///   - operation: The closure to run with the tracers recording.
/// - Returns: The value returned by the closure.
@available(macOS 10.15, iOS 13.0, tvOS 13.0, watchOS 6.0, *)
public func withTracer<Result, Failure: Error>(
    _ tracer: any Tracer,
    extraRecording tracers: [any Tracer],
    _ operation: () throws(Failure) -> Result
) throws(Failure) -> Result {
    try withScopedInstrument(
        tracers.isEmpty ? tracer : MultiplexTracer(propagating: tracer, recording: tracers),
        operation
    )
}

/// Records spans in more tracers for the duration of an asynchronous closure that inherits the caller's isolation,
/// and replaces the active instrument with `tracer`.
///
/// `tracer` injects, extracts and records. Each tracer in `tracers` only records. Without `tracers`, this is
/// `withTracer(_:_:)`. To keep the active instrument, use `withTracer(extraRecording:_:)`.
///
/// ```swift
/// await withTracer(otelTracer, extraRecording: [fileTracer]) {
///     await withSpan("operation") { _ in }   // emits into `otelTracer` and into `fileTracer`
/// }
/// ```
///
/// - Parameters:
///   - tracer: The tracer that injects, extracts and records.
///   - tracers: The tracers that record in addition to `tracer`. A class instance that is `tracer`, or that is listed
///     twice, is ignored. A value type is never ignored.
///   - operation: The async closure to run with the tracers recording.
/// - Returns: The value returned by the closure.
@available(macOS 10.15, iOS 13.0, tvOS 13.0, watchOS 6.0, *)
public nonisolated(nonsending) func withTracer<Result, Failure: Error>(
    _ tracer: any Tracer,
    extraRecording tracers: [any Tracer],
    _ operation: nonisolated(nonsending) () async throws(Failure) -> Result
) async throws(Failure) -> Result {
    try await withScopedInstrument(
        tracers.isEmpty ? tracer : MultiplexTracer(propagating: tracer, recording: tracers),
        operation
    )
}

/// Records spans in more tracers for the duration of a synchronous closure, and keeps the active instrument.
///
/// The active instrument keeps injecting and extracting, and the tracers that already record keep recording. Each
/// tracer in `tracers` only records.
///
/// ```swift
/// withTracer(extraRecording: [frameworkTracer]) {
///     withSpan("framework-operation") { _ in }   // emits into the active tracer and into `frameworkTracer`
/// }
/// ```
///
/// - Parameters:
///   - tracers: The tracers to add to the recording tracers for the duration of `operation`. A class instance that
///     already records is ignored.
///   - operation: The closure to run with the tracers added.
/// - Returns: The value returned by the closure.
@available(macOS 10.15, iOS 13.0, tvOS 13.0, watchOS 6.0, *)
public func withTracer<Result, Failure: Error>(
    extraRecording tracers: [any Tracer],
    _ operation: () throws(Failure) -> Result
) throws(Failure) -> Result {
    let active = InstrumentationSystem.instrument
    return try withScopedInstrument(
        tracers.isEmpty ? active : MultiplexTracer(propagating: active, recording: tracers),
        operation
    )
}

/// Records spans in more tracers for the duration of an asynchronous closure that inherits the caller's isolation,
/// and keeps the active instrument.
///
/// The active instrument keeps injecting and extracting, and the tracers that already record keep recording. Each
/// tracer in `tracers` only records.
///
/// ```swift
/// await withTracer(extraRecording: [frameworkTracer]) {
///     await withSpan("framework-operation") { _ in }   // emits into the active tracer and into `frameworkTracer`
/// }
/// ```
///
/// - Parameters:
///   - tracers: The tracers to add to the recording tracers for the duration of `operation`. A class instance that
///     already records is ignored.
///   - operation: The async closure to run with the tracers added.
/// - Returns: The value returned by the closure.
@available(macOS 10.15, iOS 13.0, tvOS 13.0, watchOS 6.0, *)
public nonisolated(nonsending) func withTracer<Result, Failure: Error>(
    extraRecording tracers: [any Tracer],
    _ operation: nonisolated(nonsending) () async throws(Failure) -> Result
) async throws(Failure) -> Result {
    let active = InstrumentationSystem.instrument
    return try await withScopedInstrument(
        tracers.isEmpty ? active : MultiplexTracer(propagating: active, recording: tracers),
        operation
    )
}

/// Runs `operation` with `instrument` as the task-local instrument.
@available(macOS 10.15, iOS 13.0, tvOS 13.0, watchOS 6.0, *)
private func withScopedInstrument<Result, Failure: Error>(
    _ instrument: any Instrument,
    _ operation: () throws(Failure) -> Result
) throws(Failure) -> Result {
    do {
        return try InstrumentationSystem.withTaskLocalInstrument(instrument, operation: operation)
    } catch {
        // FIXME: remove when `TaskLocal.withValue` gains typed-throws support.
        // Safe today: `operation` has typed throws `throws(Failure)`, and `TaskLocal.withValue` is `rethrows`.
        // It introduces no errors of its own, so every error reaching this catch originated from `operation`
        // and is therefore of type `Failure`.
        throw error as! Failure
    }
}

/// Runs the asynchronous `operation` with `instrument` as the task-local instrument.
@available(macOS 10.15, iOS 13.0, tvOS 13.0, watchOS 6.0, *)
private nonisolated(nonsending) func withScopedInstrument<Result, Failure: Error>(
    _ instrument: any Instrument,
    _ operation: nonisolated(nonsending) () async throws(Failure) -> Result
) async throws(Failure) -> Result {
    do {
        return try await InstrumentationSystem.withTaskLocalInstrument(instrument, operation: operation)
    } catch {
        // FIXME: remove when `TaskLocal.withValue` gains typed-throws support. Safe for the same reason as the
        // synchronous variant above.
        throw error as! Failure
    }
}
