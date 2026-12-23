@testable import LightmillCore
import XCTest

final class ToolSettingsTests: XCTestCase {
    func roundTrip(_ s: ToolSettings) throws -> ToolSettings {
        try JSONDecoder().decode(ToolSettings.self, from: JSONEncoder().encode(s))
    }

    func testSettingsAreReadableJSON() throws {
        let s = ToolSettings(version: 1, values: ["exposure": SettingValue(Float(0.7)), "on": .bool(true), "black": SettingValue(Float(0))])
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        XCTAssertEqual(String(decoding: try e.encode(s), as: UTF8.self), #"{"black":0,"exposure":0.7,"on":true,"version":1}"#)
        XCTAssertEqual(try roundTrip(s), s)
    }

    func testFloatsComeBackExactly() throws {
        var state: UInt64 = 7
        var values: [Float] = [0, 0.1, -0.7, 1 / 3, .leastNormalMagnitude, .leastNonzeroMagnitude, .greatestFiniteMagnitude, 16_777_216, 1e-7]
        while values.count < 20_000 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            let f = Float(bitPattern: UInt32(truncatingIfNeeded: state >> 32))
            if f.isFinite { values.append(f) }
        }
        let back = try JSONDecoder().decode([SettingValue].self, from: JSONEncoder().encode(values.map { SettingValue($0) }))
        XCTAssertEqual(back.map(\.float), values)
    }

    func testValuesFromANewerVersionAreKept() throws {
        let json = #"{"version":9,"a":null,"b":[1,"x",false,{"c":[]}],"d":{"e":{"f":-2.5}}}"#
        let s = try JSONDecoder().decode(ToolSettings.self, from: Data(json.utf8))
        XCTAssertEqual(s.version, 9)
        XCTAssertEqual(s.values["b"], .list([.number(1), .text("x"), .bool(false), .object(["c": .list([])])]))
        XCTAssertEqual(try roundTrip(s), s)
    }

    func testSettingsNeedAVersion() {
        for json in [#"{"exposure":1}"#, #"{"version":"1"}"#, #"{"version":1.5}"#, #"{"version":0}"#, "[]"] {
            XCTAssertThrowsError(try JSONDecoder().decode(ToolSettings.self, from: Data(json.utf8)), json)
        }
    }

    func testAToolIsStoredAsItsName() throws {
        XCTAssertEqual(String(decoding: try JSONEncoder().encode([ToolID.toneMapping]), as: UTF8.self), #"["tone_mapping"]"#)
        XCTAssertEqual(try JSONDecoder().decode([ToolID].self, from: Data(#"["from_the_future"]"#.utf8)), [ToolID(rawValue: "from_the_future")])
    }
}
