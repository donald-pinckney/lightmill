import XCTest
@testable import LightmillCore

final class CameraSupportTests: XCTestCase {
    let mosaic: UInt32 = 0x9494_9494

    func id(_ make: String, _ model: String, _ decoder: String = "nikon_load_raw", filters: UInt32? = nil, colors: Int = 3) -> RawIdentity {
        RawIdentity(make: make, model: model, decoder: decoder, filters: filters ?? mosaic, colors: colors)
    }

    func testLayoutTellsMosaicsFromFullColourAndMonochrome() {
        XCTAssertEqual(id("Sony", "ILCE-7M4").layout, "mosaic")
        XCTAssertEqual(id("Sony", "ILCE-7M4", filters: 0).layout, "full-color")
        XCTAssertEqual(id("Leica", "M Monochrom", filters: 0, colors: 1).layout, "mono")
    }

    func testOnlyTheBrokenModeOfACameraIsListed() {
        let table: [CameraSupport.Entry] = [
            .init("Sony", "ILCE-7M4", decoder: "sony_ljpeg_load_raw", layout: "full-color", .knownProblem(note: "Magenta.", issue: 2)),
            .init("GoPro", "HERO7 Black", .cantDevelop),
        ]
        func verdict(_ i: RawIdentity) -> CameraSupport.Verdict { CameraSupport.verdict(for: i, in: table) }
        XCTAssertEqual(verdict(id("Sony", "ILCE-7M4", "sony_ljpeg_load_raw", filters: 0)), .knownProblem(note: "Magenta.", issue: 2))
        XCTAssertEqual(verdict(id("Sony", "ILCE-7M4", "sony_ljpeg_load_raw")), .works, "the full size, a mosaic")
        XCTAssertEqual(verdict(id("Sony", "ILCE-7M4", "sony_arw2_load_raw", filters: 0)), .works, "another decoder")
        XCTAssertEqual(verdict(id("SONY", "ilce 7m4", "sony_ljpeg_load_raw", filters: 0)), .knownProblem(note: "Magenta.", issue: 2),
                       "names compare without case or punctuation")
        XCTAssertEqual(verdict(id("GoPro", "HERO7 Black", "vc5_dng_load_raw_placeholder")), .cantDevelop, "every mode")
        XCTAssertEqual(verdict(id("GoPro", "HERO7 Silver")), .works)
        XCTAssertEqual(verdict(id("Canon", "EOS R5")), .works, "cameras not in the table work")
    }

    func testPlusIsPartOfTheName() {
        let table: [CameraSupport.Entry] = [.init("Phase One", "P25+", .cantDevelop)]
        XCTAssertEqual(CameraSupport.verdict(for: id("Phase One", "P25+"), in: table), .cantDevelop)
        XCTAssertEqual(CameraSupport.verdict(for: id("Phase One", "P25"), in: table), .works)
    }

    /// The generated table, from the camera survey: spot checks that it says what the
    /// survey found (docs/cameras.md).
    func testTheSurveysTable() {
        XCTAssertFalse(CameraSupport.table.isEmpty)
        for entry in CameraSupport.table {
            XCTAssertFalse(entry.make.isEmpty || entry.model.isEmpty)
            if case .knownProblem(let note, _) = entry.verdict {
                XCTAssertTrue(note.contains(" in this version") && note.hasSuffix(". A fix is coming."), note)
            }
        }
        let keys = CameraSupport.table.map { "\($0.make)|\($0.model)|\($0.decoder ?? "*")|\($0.layout ?? "*")" }
        XCTAssertEqual(Set(keys).count, keys.count, "no mode listed twice")
        // Sony's smaller lossless sizes develop right since #2's fix, as does the full size;
        // the RX1R III's are read at the wrong size by LibRaw (#42), so import leaves them out.
        XCTAssertEqual(CameraSupport.verdict(for: id("Sony", "ILCE-7M4", "sony_ycbcr_load_raw()", filters: 0)), .works)
        XCTAssertEqual(CameraSupport.verdict(for: id("Sony", "DSC-RX1RM3", "sony_ycbcr_load_raw()", filters: 0)), .cantDevelop)
        XCTAssertEqual(CameraSupport.verdict(for: id("Sony", "ILCE-7M4", "sony_ljpeg_load_raw()")), .works)
        XCTAssertEqual(CameraSupport.verdict(for: id("Sony", "ILCE-7M4", "sony_arw2_load_raw()")), .works)
        // LibRaw can't decode GoPro's raws, in any mode, nor Nikon's high-efficiency ones.
        XCTAssertEqual(CameraSupport.verdict(for: id("GoPro", "HERO7 Black", "anything")), .cantDevelop)
        XCTAssertEqual(CameraSupport.verdict(for: id("Nikon", "Z 8", "nikon_he_load_raw()")), .cantDevelop)
        XCTAssertEqual(CameraSupport.verdict(for: id("Nikon", "Z 8", "nikon_load_raw()")), .works)
        // A problem of some shots (the highest ISOs, #3) isn't noted on every photo.
        XCTAssertEqual(CameraSupport.verdict(for: id("Nikon", "Z fc", "nikon_14bit_load_raw()")), .works)
        XCTAssertEqual(CameraSupport.verdict(for: id("Canon", "EOS R50", "crxLoadRaw()")), .works)
    }

    func testTheToastNamesTheCameras() throws {
        XCTAssertNil(CameraSupport.notImported([:]))
        XCTAssertEqual(CameraSupport.notImported(["GoPro HERO7 Black": 3]),
                       "3 raws from the GoPro HERO7 Black weren't added: Lightmill can't develop them yet")
        XCTAssertEqual(CameraSupport.notImported(["Sigma SD15": 1, "GoPro HERO7 Black": 2]),
                       "3 raws from the GoPro HERO7 Black and Sigma SD15 weren't added: Lightmill can't develop them yet")
        XCTAssertEqual(CameraSupport.notImported(["A": 1, "B": 1, "C": 1]),
                       "3 raws from 3 cameras weren't added: Lightmill can't develop them yet")
        XCTAssertEqual(CameraSupport.notImported(["": 2]), "2 raws weren't added: Lightmill can't develop them yet")
        XCTAssertEqual(CameraSupport.notImported(["": 1, "GoPro HERO7 Black": 1]),
                       "2 raws from 2 cameras weren't added: Lightmill can't develop them yet")
        // One raw: the catalog's singular.
        try requireCompiledCatalog()
        XCTAssertEqual(CameraSupport.notImported(["Sigma DP2 Merrill": 1]),
                       "1 raw from the Sigma DP2 Merrill wasn't added: Lightmill can't develop it yet")
        XCTAssertEqual(CameraSupport.notImported(["": 1]), "1 raw wasn't added: Lightmill can't develop it yet")
    }
}
