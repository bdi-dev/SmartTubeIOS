import Foundation
import Testing

@testable import OurTubeIOSCore

@Suite("JSONValue")
struct JSONValueTests {
    @Test("Round trips every case, including nested objects and arrays")
    func roundTrip() throws {
        let value: JSONValue = .object([
            "a": .null, "b": .bool(true), "c": .number(1.5), "d": .string("x"),
            "e": .array([.number(1), .string("two"), .object(["k": .bool(false)])]),
        ])
        let data = try JSONEncoder().encode(value)
        #expect(try JSONDecoder().decode(JSONValue.self, from: data) == value)
    }

    @Test("A bool is not confused with a number")
    func boolVersusNumber() throws {
        #expect(try JSONValue(jsonData: Data("true".utf8)) == .bool(true))
        #expect(try JSONValue(jsonData: Data("1".utf8)) == .number(1))
        #expect(try JSONValue(jsonData: Data("null".utf8)) == .null)
    }

    @Test("Enums, dictionaries and URL strings keep their Codable encoding")
    func codableValues() throws {
        struct Sample: Codable, Equatable {
            enum Mode: String, Codable { case fit, fill }
            var mode: Mode
            var names: [String: String]
            var url: URL?
        }
        let sample = Sample(mode: .fill, names: ["UC1": "One"], url: URL(string: "https://nas.example.com:8443/x"))
        let value = try JSONValue(encoding: sample)
        guard case .object(let object) = value else {
            Issue.record("not an object")
            return
        }
        #expect(object["mode"] == .string("fill"))
        #expect(object["url"] == .string("https://nas.example.com:8443/x"))
        #expect(try value.decoded(as: Sample.self) == sample)
    }

    @Test("Canonical string sorts keys and is stable")
    func canonical() {
        let value: JSONValue = .object(["b": .number(1), "a": .object(["z": .null, "y": .string("/")])])
        #expect(value.canonicalString == #"{"a":{"y":"/","z":null},"b":1}"#)
    }

    @Test("Garbage is rejected")
    func garbage() {
        #expect(throws: (any Error).self) { try JSONValue(jsonData: Data("{".utf8)) }
    }
}
