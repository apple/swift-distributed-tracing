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

@_spi(Locking) import Instrumentation

/// A ``Span`` that applies every operation to the span of every tracer a ``MultiplexTracer`` wraps.
///
/// Reads of `operationName` and `attributes` come from the propagating tracer's span, or from the first recording
/// tracer's span if there is no propagating tracer. A change applies to all wrapped spans as one step, so concurrent
/// changes can't leave the wrapped spans different. A wrapped span must not call back into the `MultiplexSpan` during
/// a change. A `MultiplexSpan` from `activeSpan(identifiedBy:)` has its own lock.
@available(macOS 10.15, iOS 13, tvOS 13, watchOS 6, *)  // for TaskLocal InstrumentationContext
public struct MultiplexSpan {
    let spans: [any Tracing.Span]

    /// The propagating tracer's context, which also carries the contexts of the recording tracers.
    public let context: InstrumentationContext

    /// Makes a change to all wrapped spans one step. One span needs no lock.
    private let lock: ReadWriteLock?

    init(context: InstrumentationContext, spans: [any Tracing.Span]) {
        self.context = context
        self.spans = spans
        self.lock = spans.count > 1 ? ReadWriteLock() : nil
    }

    private func applyToAll(_ change: () -> Void) {
        if let lock = self.lock {
            lock.withWriterLock(change)
        } else {
            change()
        }
    }
}

@available(macOS 10.15, iOS 13, tvOS 13, watchOS 6, *)
extension MultiplexSpan: Tracing.Span {
    /// The first span's operation name. Setting it renames every span.
    public var operationName: String {
        get { self.spans.first?.operationName ?? "" }
        nonmutating set {
            self.applyToAll {
                for span in self.spans {
                    span.operationName = newValue
                }
            }
        }
    }

    /// The first span's attributes. Setting it applies only the changes, to every span. As with any span, setting one
    /// attribute reads and writes the whole value, so concurrent changes to different attributes can lose one.
    public var attributes: SpanAttributes {
        get { self.spans.first?.attributes ?? [:] }
        nonmutating set {
            self.applyToAll {
                let previous = self.attributes
                // `SpanAttributes` is not a `Sequence`, so `for ... in` isn't available.
                // swift-format-ignore: ReplaceForEachWithForLoop
                newValue.forEach { name, attribute in
                    guard previous.get(name) != attribute else { return }
                    for span in self.spans {
                        span.attributes.set(name, value: attribute)
                    }
                }
                // swift-format-ignore: ReplaceForEachWithForLoop
                previous.forEach { name, _ in
                    guard newValue.get(name) == nil else { return }
                    for span in self.spans {
                        span.attributes.set(name, value: nil)
                    }
                }
            }
        }
    }

    /// `true` if any wrapped span is recording.
    public var isRecording: Bool {
        self.spans.contains { $0.isRecording }
    }

    /// Sets `status` on every wrapped span.
    public func setStatus(_ status: SpanStatus) {
        self.applyToAll {
            for span in self.spans {
                span.setStatus(status)
            }
        }
    }

    /// Adds `event` to every wrapped span.
    public func addEvent(_ event: SpanEvent) {
        self.applyToAll {
            for span in self.spans {
                span.addEvent(event)
            }
        }
    }

    /// Adds `link` to every wrapped span.
    public func addLink(_ link: SpanLink) {
        self.applyToAll {
            for span in self.spans {
                span.addLink(link)
            }
        }
    }

    /// Records `error` on every wrapped span.
    public func recordError<Instant: TracerInstant>(
        _ error: Error,
        attributes: SpanAttributes,
        at instant: @autoclosure () -> Instant
    ) {
        let instant = instant()
        self.applyToAll {
            for span in self.spans {
                span.recordError(error, attributes: attributes, at: instant)
            }
        }
    }

    /// Ends every wrapped span.
    public func end<Instant: TracerInstant>(at instant: @autoclosure () -> Instant) {
        let instant = instant()
        self.applyToAll {
            for span in self.spans {
                span.end(at: instant)
            }
        }
    }
}
