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

/// A ``Span`` that fans every operation out to the concrete span of every tracer a ``MultiplexTracer`` wraps.
///
/// Reads (`operationName`, `attributes`, `isRecording`) reflect the first wrapped span; every mutating
/// operation fans out to all of them. `context` comes from threading each tracer's own resulting context
/// into the next tracer's call as its parent — since a tracer only reads and writes its own
/// ``ServiceContextKey``s, this carries every tracer's own identifying data forward for children, with no
/// generic `ServiceContext` merge needed.
@available(macOS 10.15, iOS 13, tvOS 13, watchOS 6, *)  // for TaskLocal ServiceContext
public struct MultiplexSpan {
    let spans: [any Tracing.Span]

    /// The context produced by threading every wrapped tracer's own `startSpan` call through the next.
    public let context: ServiceContext

    init(context: ServiceContext, spans: [any Tracing.Span]) {
        self.context = context
        self.spans = spans
    }
}

@available(macOS 10.15, iOS 13, tvOS 13, watchOS 6, *)
extension MultiplexSpan: Tracing.Span {
    /// The first wrapped span's operation name. Setting it renames every wrapped span.
    public var operationName: String {
        get { self.spans.first?.operationName ?? "" }
        nonmutating set {
            for span in self.spans {
                span.operationName = newValue
            }
        }
    }

    /// The first wrapped span's attributes. Setting it replaces every wrapped span's attributes.
    public var attributes: SpanAttributes {
        get { self.spans.first?.attributes ?? [:] }
        nonmutating set {
            for span in self.spans {
                span.attributes = newValue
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

    /// Records `error` on every wrapped span, evaluating `instant` once and sharing it across all of them.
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

    /// Ends every wrapped span, evaluating `instant` once and sharing it across all of them.
    public func end<Instant: TracerInstant>(at instant: @autoclosure () -> Instant) {
        let instant = instant()
        for span in self.spans {
            span.end(at: instant)
        }
    }
}
