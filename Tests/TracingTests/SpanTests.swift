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

import Instrumentation
import Testing
import Tracing

@testable import Instrumentation

@Suite("Span Tests")
struct SpanTests {
    @Test("SpanEvent is ExpressibleByStringLiteral")
    func spanEventIsExpressibleByStringLiteral() {
        let event: SpanEvent = "test"

        #expect(event.name == "test")
    }

    @Test("SpanEvent uses nanoseconds from clock")
    func spanEventUsesNanosecondsFromClock() {
        let clock = MockClock()
        clock.setTime(42_000_000)

        let event = SpanEvent(name: "test", at: clock.now)

        #expect(event.name == "test")
        #expect(event.nanosecondsSinceEpoch == 42_000_000)
        #expect(event.millisecondsSinceEpoch == 42)
    }

    @Test("SpanAttribute is ExpressibleByStringLiteral")
    func spanAttributeIsExpressibleByStringLiteral() {
        let stringAttribute: SpanAttribute = "test"
        guard case .string(let stringValue) = stringAttribute else {
            Issue.record("Expected string attribute, got \(stringAttribute).")
            return
        }
        #expect(stringValue == "test")
    }

    @Test("SpanAttribute is ExpressibleByStringInterpolation")
    func spanAttributeIsExpressibleByStringInterpolation() {
        let stringAttribute: SpanAttribute = "test \(true) \(42) \(3.14)"
        guard case .string(let stringValue) = stringAttribute else {
            Issue.record("Expected string attribute, got \(stringAttribute).")
            return
        }
        #expect(stringValue == "test true 42 3.14")
    }

    @Test("SpanAttribute is ExpressibleByIntegerLiteral")
    func spanAttributeIsExpressibleByIntegerLiteral() {
        let intAttribute: SpanAttribute = 42
        guard case .int64(let intValue) = intAttribute else {
            Issue.record("Expected int attribute, got \(intAttribute).")
            return
        }
        #expect(intValue == 42)
    }

    @Test("SpanAttribute is ExpressibleByFloatLiteral")
    func spanAttributeIsExpressibleByFloatLiteral() {
        let doubleAttribute: SpanAttribute = 42.0
        guard case .double(let doubleValue) = doubleAttribute else {
            Issue.record("Expected float attribute, got \(doubleAttribute).")
            return
        }
        #expect(doubleValue == 42.0)
    }

    @Test("SpanAttribute is ExpressibleByBooleanLiteral")
    func spanAttributeIsExpressibleByBooleanLiteral() {
        let boolAttribute: SpanAttribute = false
        guard case .bool(let boolValue) = boolAttribute else {
            Issue.record("Expected bool attribute, got \(boolAttribute).")
            return
        }
        #expect(boolValue == false)
    }

    @Test("SpanAttribute is ExpressibleByArrayLiteral")
    func spanAttributeIsExpressibleByArrayLiteral() {
        let tracer = TestTracer()
        let s = tracer.startAnySpan("", context: .topLevel)
        s.attributes["hi"] = [42, 21]
        s.attributes["hi"] = [42.10, 21.0]
        s.attributes["hi"] = [true, false]
        s.attributes["hi"] = ["one", "two"]
        s.attributes["hi"] = [1, 2, 34]
    }

    @Test("SpanAttribute set entire collection")
    func spanAttributeSetEntireCollection() {
        let tracer = TestTracer()
        let s = tracer.startAnySpan("", context: .topLevel)
        var attrs = s.attributes
        attrs["one"] = 42
        attrs["two"] = [1, 2, 34]
        s.attributes = attrs
        #expect(s.attributes["one"]?.toSpanAttribute() == SpanAttribute.int(42))
    }

    @Test("SpanAttributes UX")
    func spanAttributesUX() {
        var attributes: SpanAttributes = [:]

        // normally we can use just the span attribute values, and it is not type safe or guided in any way:
        attributes["thing.name"] = "hello"
        attributes["meaning.of.life"] = 42
        attributes["integers"] = [1, 2, 3, 4]
        attributes["names"] = ["alpha", "beta"]
        attributes["bools"] = [true, false, true]
        attributes["alive"] = false

        #expect(attributes["thing.name"]?.toSpanAttribute() == SpanAttribute.string("hello"))
        #expect(attributes["meaning.of.life"]?.toSpanAttribute() == SpanAttribute.int(42))
        #expect(attributes["alive"]?.toSpanAttribute() == SpanAttribute.bool(false))

        // An import like: `import TracingOpenTelemetrySupport` can enable type-safe well defined attributes
        attributes.name = "kappa"
        attributes.sampleHttp.statusCode = 200
        attributes.sampleHttp.codesArray = [1, 2, 3]

        #expect(attributes.name == SpanAttribute.string("kappa"))
        #expect(attributes.name == "kappa")
        print("attributes", attributes)
        #expect(attributes.sampleHttp.statusCode == 200)
        #expect(attributes.sampleHttp.codesArray == [1, 2, 3])
    }

    @Test("SpanAttributes stores [Int] and [Float] as numeric arrays")
    func spanAttributesStoresIntAndFloatArraysAsNumericArrays() {
        var attributes: SpanAttributes = [:]
        let integers = [1, Int.max, Int.min]

        attributes["integers"] = integers
        attributes["floats"] = [Float(0.1), Float(2.5)]
        #expect(attributes.get("integers") == integers.toSpanAttribute())
        #expect(attributes.get("floats") == .doubleArray([Double(Float(0.1)), 2.5]))
        #expect(([1, 2, 3] as any SpanAttributeConvertible).toSpanAttribute() == [1, 2, 3].toSpanAttribute())

        attributes.sampleHttp.codesArray = integers
        attributes.sampleHttp.floatsArray = [0.1, 2.5]
        #expect(attributes.get("http.codes_array") == integers.toSpanAttribute())
        #expect(attributes.get("http.floats_array") == .doubleArray([Double(Float(0.1)), 2.5]))
        #expect(attributes.sampleHttp.codesArray == integers)
        #expect(attributes.sampleHttp.floatsArray == [0.1, 2.5])

        attributes.set("http.codes_array", value: .int32Array([1, 2, 3]))
        #expect(attributes.sampleHttp.codesArray == [1, 2, 3])
        attributes.set("http.floats_array", value: .doubleArray([1e300]))
        #expect(attributes.sampleHttp.floatsArray == nil)

        attributes.sampleHttp.floatsArray = [1, .nan, .infinity]
        let floats = attributes.sampleHttp.floatsArray
        #expect(floats?.count == 3)
        #expect(floats?[0] == 1)
        #expect(floats?[1].isNaN == true)
        #expect(floats?[2] == .infinity)
    }

    @Test("SpanAttributes stores empty arrays by their element type")
    func spanAttributesStoresEmptyArraysByElementType() {
        var attributes: SpanAttributes = [:]

        attributes["integers"] = [Int]()
        attributes["floats"] = [Float]()
        attributes["doubles"] = [Double]()
        attributes["bools"] = [Bool]()
        attributes["strings"] = [String]()
        #expect(attributes.get("integers") == [Int]().toSpanAttribute())
        #expect(attributes.get("floats") == .doubleArray([]))
        #expect(attributes.get("doubles") == .doubleArray([]))
        #expect(attributes.get("bools") == .boolArray([]))
        #expect(attributes.get("strings") == .stringArray([]))

        attributes.sampleHttp.codesArray = []
        attributes.sampleHttp.floatsArray = []
        #expect(attributes.sampleHttp.codesArray == [])
        #expect(attributes.sampleHttp.floatsArray == [])
    }

    @Test("SpanAttributes stores arrays of custom types by the attributes of their elements")
    func spanAttributesStoresCustomArraysByElementAttribute() {
        var attributes: SpanAttributes = [:]

        attributes["methods"] = [HTTPMethod.get, .post]
        #expect(attributes.get("methods") == .stringArray(["GET", "POST"]))

        attributes["strings"] = [SpanAttribute.string("a"), .string("b")]
        attributes["int64s"] = [SpanAttribute.int64(1), .int64(2)]
        attributes["int32s"] = [SpanAttribute.int32(1), .int32(2)]
        attributes["doubles"] = [SpanAttribute.double(1), .double(2.5)]
        attributes["bools"] = [SpanAttribute.bool(true), .bool(false)]
        #expect(attributes.get("strings") == .stringArray(["a", "b"]))
        #expect(attributes.get("int64s") == .int64Array([1, 2]))
        #expect(attributes.get("int32s") == .int32Array([1, 2]))
        #expect(attributes.get("doubles") == .doubleArray([1, 2.5]))
        #expect(attributes.get("bools") == .boolArray([true, false]))

        // Attribute arrays are homogeneous, so mixed values are stored as string-convertible values.
        attributes["mixed"] = [SpanAttribute.string("a"), .int64(1)]
        #expect(attributes.get("mixed") == .stringConvertibleArray(["a", Int64(1)]))
    }

    @Test("SpanAttributes reads back a Float stored with a typed key")
    func spanAttributesReadsBackTypedFloat() {
        var attributes: SpanAttributes = [:]

        attributes.sampleHttp.ratio = 0.1
        #expect(attributes.get("http.ratio") == .double(Double(Float(0.1))))
        #expect(attributes.sampleHttp.ratio == 0.1)

        attributes.sampleHttp.ratio = .nan
        #expect(attributes.sampleHttp.ratio?.isNaN == true)

        // A Double that a Float can't hold reads back as nil.
        attributes.set("http.ratio", value: .double(1e300))
        #expect(attributes.sampleHttp.ratio == nil)
    }

    @Test("SpanAttributes custom value")
    func spanAttributesCustomValue() {
        var attributes: SpanAttributes = [:]

        // normally we can use just the span attribute values, and it is not type safe or guided in any way:
        attributes.sampleHttp.customType = CustomAttributeValue()

        #expect(
            attributes["http.custom_value"]?.toSpanAttribute()
                == SpanAttribute.stringConvertible(CustomAttributeValue())
        )
        #expect(String(reflecting: attributes.sampleHttp.customType) == "Optional(CustomAttributeValue())")
        #expect(attributes.sampleHttp.customType == CustomAttributeValue())
    }

    @Test("SpanAttributes are iterable")
    func spanAttributesAreIterable() {
        let attributes: SpanAttributes = [
            "0": 0,
            "1": true,
            "2": "test",
        ]

        var dictionary = [String: SpanAttribute]()

        // swift-format-ignore: ReplaceForEachWithForLoop
        attributes.forEach { name, attribute in
            dictionary[name] = attribute
        }

        guard case .some(.int64) = dictionary["0"], case .some(.bool) = dictionary["1"],
            case .some(.string) = dictionary["2"]
        else {
            Issue.record("Expected all attributes to be copied to the dictionary.")
            return
        }
    }

    @Test("SpanAttributes merge")
    func spanAttributesMerge() {
        var attributes: SpanAttributes = [
            "0": 0,
            "1": true,
            "2": "test",
        ]
        let other: SpanAttributes = [
            "0": 1,
            "1": false,
            "3": "new",
        ]

        attributes.merge(other)

        #expect(attributes["0"]?.toSpanAttribute() == 1)
        #expect(attributes["1"]?.toSpanAttribute() == false)
        #expect(attributes["2"]?.toSpanAttribute() == "test")
        #expect(attributes["3"]?.toSpanAttribute() == "new")
    }

    @Test("Span parent convenience")
    func spanParentConvenience() {
        var parentBaggage = InstrumentationContext.topLevel
        parentBaggage[TestBaggageContextKey.self] = "test"

        let parent = TestSpan(
            operationName: "client",
            startTime: DefaultTracerClock.now,
            context: parentBaggage,
            kind: .client,
            onEnd: { _ in }
        )
        let childBaggage = InstrumentationContext.topLevel
        let child = TestSpan(
            operationName: "server",
            startTime: DefaultTracerClock.now,
            context: childBaggage,
            kind: .server,
            onEnd: { _ in }
        )

        var attributes = SpanAttributes()
        attributes.sampleHttp.statusCode = 418
        child.addLink(parent, attributes: attributes)

        #expect(child.links.count == 1)
        #expect(child.links[0].context[TestBaggageContextKey.self] == "test")
        #expect(child.links[0].attributes.sampleHttp.statusCode == 418)
        guard case .some(.int64(let statusCode)) = child.links[0].attributes["http.status_code"]?.toSpanAttribute()
        else {
            Issue.record("Expected int value for http.status_code")
            return
        }
        #expect(statusCode == 418)
    }

    @Test("SpanAttribute setter/getter")
    func spanAttributeSetterGetter() {
        var parentBaggage = InstrumentationContext.topLevel
        parentBaggage[TestBaggageContextKey.self] = "test"

        let parent = TestSpan(
            operationName: "client",
            startTime: DefaultTracerClock.now,
            context: parentBaggage,
            kind: .client,
            onEnd: { _ in }
        )
        let childBaggage = InstrumentationContext.topLevel
        let child = TestSpan(
            operationName: "server",
            startTime: DefaultTracerClock.now,
            context: childBaggage,
            kind: .server,
            onEnd: { _ in }
        )

        var attributes = SpanAttributes()
        attributes.set("http.status_code", value: .int32(418))
        child.addLink(parent, attributes: attributes)

        #expect(child.links.count == 1)
        #expect(child.links[0].context[TestBaggageContextKey.self] == "test")
        #expect(child.links[0].attributes.sampleHttp.statusCode == 418)
        guard case .some(.int32(let statusCode)) = child.links[0].attributes["http.status_code"]?.toSpanAttribute()
        else {
            Issue.record("Expected int value for http.status_code")
            return
        }
        #expect(statusCode == 418)
        #expect(attributes.get("http.status_code") == SpanAttribute.int32(418))
    }

    @Test("Span update attributes")
    func spanUpdateAttributes() {
        let span = TestSpan(
            operationName: "client",
            startTime: DefaultTracerClock.now,
            context: InstrumentationContext.topLevel,
            kind: .client,
            onEnd: { _ in }
        )
        span.updateAttributes { attributes in
            attributes.set("http.status_code", value: .int32(200))
            attributes.set("http.method", value: .string("GET"))
        }

        #expect(span.attributes.get("http.status_code") == .int32(200))
        #expect(span.attributes.get("http.method") == .string("GET"))
    }
}

// ==== ----------------------------------------------------------------------------------------------------------------
// MARK: Example Span attributes

extension SpanAttribute {
    var name: Key<String> {
        "name"
    }
}

extension SpanAttributes {
    package var sampleHttp: HTTPAttributes {
        get {
            .init(attributes: self)
        }
        set {
            self = newValue.attributes
        }
    }
}

@dynamicMemberLookup
package struct HTTPAttributes: SpanAttributeNamespace {
    package var attributes: SpanAttributes
    package init(attributes: SpanAttributes) {
        self.attributes = attributes
    }

    package struct NestedSpanAttributes: NestedSpanAttributesProtocol {
        package init() {}

        package var statusCode: Key<Int> {
            "http.status_code"
        }

        package var codesArray: Key<[Int]> {
            "http.codes_array"
        }

        package var floatsArray: Key<[Float]> {
            "http.floats_array"
        }

        package var ratio: Key<Float> {
            "http.ratio"
        }

        package var customType: Key<CustomAttributeValue> {
            "http.custom_value"
        }
    }
}

private enum HTTPMethod: String, SpanAttributeConvertible {
    case get = "GET"
    case post = "POST"

    func toSpanAttribute() -> SpanAttribute {
        .string(self.rawValue)
    }
}

package struct CustomAttributeValue: Equatable, Sendable, CustomStringConvertible, SpanAttributeConvertible {
    package func toSpanAttribute() -> SpanAttribute {
        .stringConvertible(self)
    }

    package var description: String {
        "CustomAttributeValue()"
    }
}

private struct TestBaggageContextKey: InstrumentationContextKey {
    typealias Value = String
}
