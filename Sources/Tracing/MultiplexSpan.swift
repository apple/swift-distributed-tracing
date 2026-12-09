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

/// A ``Span`` that applies every operation to the span of every tracer a ``MultiplexTracer`` wraps.
///
/// Every wrapped span is treated the same. A change goes to each wrapped span in list order. The change is not atomic
/// across the wrapped spans. If tasks change one `MultiplexSpan` at the same time, the wrapped spans can end with
/// different values. A `MultiplexSpan` is as safe to use from several tasks as the wrapped spans are.
///
/// Reading `attributes` gives the attributes of all wrapped spans. Reading `operationName` gives the name of the first
/// span.
@available(macOS 10.15, iOS 13, tvOS 13, watchOS 6, *)  // for TaskLocal InstrumentationContext
public struct MultiplexSpan {
    let spans: [any Tracing.Span]

    /// The context of the span, which merges the contexts that the tracers returned.
    public let context: InstrumentationContext

    init(context: InstrumentationContext, spans: [any Tracing.Span]) {
        self.context = context
        self.spans = spans
    }
}

@available(macOS 10.15, iOS 13, tvOS 13, watchOS 6, *)
extension MultiplexSpan: Tracing.Span {
    /// The operation name of the first wrapped span. Setting it renames every span.
    public var operationName: String {
        get { self.spans.first?.operationName ?? "" }
        nonmutating set {
            for span in self.spans {
                span.operationName = newValue
            }
        }
    }

    /// The attributes of all wrapped spans. When two spans have the same name, the value of the later span is used.
    ///
    /// Setting `attributes` writes only the changes, to every wrapped span. The setter compares the new value with the
    /// attributes of all wrapped spans at the time it runs. It does not write a name whose value equals the value in
    /// that comparison. A span that holds another value for that name, or no value, keeps its state. As with any span,
    /// setting one attribute reads and writes the whole value, so concurrent changes to different attributes can lose
    /// one.
    public var attributes: SpanAttributes {
        get {
            guard var merged = self.spans.first?.attributes else { return [:] }
            for span in self.spans.dropFirst() {
                // `SpanAttributes` is not a `Sequence`, so `for ... in` isn't available.
                // swift-format-ignore: ReplaceForEachWithForLoop
                span.attributes.forEach { name, attribute in
                    merged.set(name, value: attribute)
                }
            }
            return merged
        }
        nonmutating set {
            if self.spans.count == 1 {
                self.spans[0].attributes = newValue
                return
            }
            let previous = self.attributes
            // Nothing changed, so no wrapped span needs a write.
            guard newValue != previous else { return }
            var changes: [(name: String, value: SpanAttribute?)] = []
            var kept = 0
            // `SpanAttributes` is not a `Sequence`, so `for ... in` isn't available.
            // swift-format-ignore: ReplaceForEachWithForLoop
            newValue.forEach { name, attribute in
                guard let old = previous.get(name) else {
                    changes.append((name, attribute))
                    return
                }
                kept += 1
                // An equal value is no change.
                if old != attribute {
                    changes.append((name, attribute))
                }
            }
            // Every previous name is still present, so there is nothing to remove.
            if kept < previous.count {
                // swift-format-ignore: ReplaceForEachWithForLoop
                previous.forEach { name, _ in
                    if newValue.get(name) == nil {
                        changes.append((name, nil))
                    }
                }
            }
            for span in self.spans {
                var attributes = span.attributes
                for change in changes {
                    attributes.set(change.name, value: change.value)
                }
                span.attributes = attributes
            }
        }
    }

    /// `true` if any wrapped span is recording.
    public var isRecording: Bool {
        self.spans.contains { $0.isRecording }
    }

    /// Sets `status` on every wrapped span.
    public func setStatus(_ status: SpanStatus) {
        for span in self.spans {
            span.setStatus(status)
        }
    }

    /// Adds `event` to every wrapped span.
    public func addEvent(_ event: SpanEvent) {
        for span in self.spans {
            span.addEvent(event)
        }
    }

    /// Adds `link` to every wrapped span.
    public func addLink(_ link: SpanLink) {
        for span in self.spans {
            span.addLink(link)
        }
    }

    /// Records `error` on every wrapped span.
    public func recordError<Instant: TracerInstant>(
        _ error: Error,
        attributes: SpanAttributes,
        at instant: @autoclosure () -> Instant
    ) {
        let instant = instant()
        for span in self.spans {
            span.recordError(error, attributes: attributes, at: instant)
        }
    }

    /// Ends every wrapped span.
    public func end<Instant: TracerInstant>(at instant: @autoclosure () -> Instant) {
        let instant = instant()
        for span in self.spans {
            span.end(at: instant)
        }
    }
}
