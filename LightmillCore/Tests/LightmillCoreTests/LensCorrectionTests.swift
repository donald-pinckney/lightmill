import XCTest
@testable import LightmillCore

/// Lens correction, with made-up profiles in lensfun's XML format (none of lensfun's data
/// is in Lightmill's repository).
final class LensCorrectionTests: XCTestCase {
    static let xml = """
    <lensdatabase version="2">
        <mount><name>Test M</name><compat>Test F</compat></mount>
        <mount><name>Test F</name></mount>
        <camera>
            <maker>Testco</maker>
            <model>Testco Mirrorless 1</model>
            <model lang="en">Mirrorless 1</model>
            <mount>Test M</mount>
            <cropfactor>1.5</cropfactor>
        </camera>
        <lens>
            <maker>Testco</maker>
            <model>Testco TM 20-60mm F4 Zoom</model>
            <mount>Test M</mount>
            <cropfactor>1.5</cropfactor>
            <calibration>
                <distortion model="ptlens" focal="20" a="0.01" b="-0.05" c="0.02"/>
                <distortion model="poly3" focal="35" k1="-0.01"/>
                <distortion model="ptlens" focal="60" a="0" b="0.01" c="0"/>
                <tca model="linear" focal="20" kr="1.001" kb="0.999"/>
                <tca model="poly3" focal="60" vr="1.0005" cr="0" br="0.0002" vb="0.9995" cb="0" bb="-0.0002"/>
                <vignetting model="pa" focal="20" aperture="4" distance="1000" k1="-0.4" k2="0.1" k3="0"/>
                <vignetting model="pa" focal="20" aperture="8" distance="1000" k1="-0.2" k2="0.05" k3="0"/>
                <vignetting model="pa" focal="20" aperture="4" distance="1" k1="-0.3" k2="0.1" k3="0"/>
                <vignetting model="pa" focal="20" aperture="8" distance="1" k1="-0.1" k2="0.05" k3="0"/>
                <vignetting model="pa" focal="60" aperture="4" distance="1000" k1="-0.1" k2="0" k3="0"/>
                <distortion model="acm" focal="40" k1="0.1"/>
            </calibration>
        </lens>
        <lens>
            <maker>Other</maker>
            <model>Other 50mm f/1.8 Adapted</model>
            <mount>Test F</mount>
            <cropfactor>1</cropfactor>
            <aspect-ratio>4:3</aspect-ratio>
            <calibration><distortion model="poly5" focal="50" k1="0.02" k2="-0.01"/></calibration>
        </lens>
    </lensdatabase>
    """

    func database() throws -> LensDatabase { try LensDatabase(xml: [Data(Self.xml.utf8)]) }

    func testParsesLensfunXML() throws {
        let db = try database()
        XCTAssertEqual(db.cameras.count, 1)
        XCTAssertEqual(db.cameras[0].model, "Testco Mirrorless 1")
        XCTAssertEqual(db.cameras[0].cropFactor, 1.5)
        XCTAssertEqual(db.lenses.count, 2)
        let zoom = db.lenses[0]
        XCTAssertEqual(zoom.distortion.count, 3, "the acm entry is left out")
        XCTAssertEqual(zoom.distortion[0].factor, [1 - 0.01 - (-0.05) - 0.02, 0.02, -0.05, 0.01, 0], "ptlens: 1−a−b−c, c, b, a")
        XCTAssertEqual(zoom.distortion[1].factor, [1.01, 0, -0.01, 0, 0], "poly3: 1−k1, 0, k1")
        XCTAssertEqual(zoom.tca[0].red, [1.001, 0, 0])
        XCTAssertEqual(zoom.vignetting.count, 5)
        XCTAssertEqual(db.lenses[1].aspectRatio, 4.0 / 3, accuracy: 1e-12)
        XCTAssertEqual(db.lenses[1].distortion[0].factor, [1, 0, 0.02, 0, -0.01], "poly5")
        XCTAssertEqual(zoom.namedFocalRange, 20...60)
    }

    func testFindsLensesByDatabaseOrCameraName() throws {
        let db = try database()
        let cam = try XCTUnwrap(db.camera(maker: "TESTCO", model: "testco mirrorless 1"))
        // As LibRaw names it, without the maker.
        XCTAssertEqual(db.camera(maker: "Testco", model: "Mirrorless 1")?.cropFactor, 1.5)
        XCTAssertEqual(db.lens(named: "Testco TM 20-60mm F4 Zoom", camera: cam)?.model, "Testco TM 20-60mm F4 Zoom")
        // As a camera writes it: no maker, words run together.
        XCTAssertEqual(db.lens(named: "TM20-60mm F4 Zoom", camera: cam, focal: 35)?.model, "Testco TM 20-60mm F4 Zoom")
        XCTAssertNil(db.lens(named: "TM20-60mm F4 Zoom", camera: cam, focal: 100), "focal length out of its range")
        // An adapted lens: its mount is compatible with the camera's.
        XCTAssertEqual(db.lens(named: "Other 50mm f/1.8 Adapted", camera: cam)?.maker, "Other")
        XCTAssertNil(db.lens(named: "Something Else 85mm", camera: cam))
    }

    /// Lenses the camera can't name, and cameras with a fixed one (#74). Made-up entries,
    /// laid out as lensfun's are.
    func describedLenses() throws -> LensDatabase {
        func camera(_ maker: String, _ model: String, _ mount: String, _ crop: String = "1.5") -> String {
            "<camera><maker>\(maker)</maker><model>\(model)</model><mount>\(mount)</mount><cropfactor>\(crop)</cropfactor></camera>"
        }
        func lens(_ maker: String, _ model: String, _ mount: String, crop: String = "1.5", focals: [Int]) -> String {
            let points = focals.map { "<distortion model=\"poly3\" focal=\"\($0)\" k1=\"-0.01\"/>" }.joined()
            return "<lens><maker>\(maker)</maker><model>\(model)</model><mount>\(mount)</mount><cropfactor>\(crop)</cropfactor>"
                + "<calibration>\(points)</calibration></lens>"
        }
        let xml = "<lensdatabase version=\"2\">"
            + "<mount><name>Test F</name><compat>Generic</compat></mount>"
            + "<mount><name>Generic</name><compat>Test F</compat><compat>Rival</compat></mount>"
            + camera("Testco Corporation", "Testco D1", "Test F") + camera("Rival", "R1", "Rival")
            + camera("Compacta", "C-1", "compactaC1", "2.7") + camera("Compacta", "C-2", "compactaC2", "2.7")
            + lens("Testco", "Testco AF-S DX 18-140mm f/3.5-5.6G ED VR", "Test F", focals: [18, 140])
            + lens("Testco", "Testco AF-S 50mm f/1.4G", "Test F", focals: [50])
            + lens("Thirdly", "Thirdly 50mm f/1.4 EX", "Test F", focals: [50])
            + lens("Testco", "Testco AF-S 24mm f/1.8G", "Test F", focals: [24])
            + lens("Thirdly", "Thirdly 24mm f/1.8 EX", "Rival", focals: [24])
            + lens("Testco", "Testco AF-S 17-55mm f/2.8G", "Test F", focals: [17, 55])
            + lens("Rival", "Rival 17-55mm f/2.8 IS", "Rival", focals: [17, 55])
            + lens("Testco", "Testco AF-S 35mm f/2D", "Test F", focals: [35])
            + lens("Zeta", "Zeta Distagon 2/35 ZF", "Test F", focals: [35])
            + lens("Testco", "Testco AF-S 18-55mm f/3.5-5.6G II", "Test F", focals: [18, 55])
            + lens("Panorama", "Lumo G Vario 12-32mm f/3.5-5.6 Asph.", "Micro", crop: "2", focals: [12, 32])
            + lens("Odd", "28mm f/2", "Generic", focals: [28])
            + lens("Compacta", "C-1 &amp; compatibles", "compactaC1", crop: "2.7", focals: [9, 72])
            + lens("Compacta", "C-1 &amp; compatibles, with a converter", "compactaC1", crop: "2.7", focals: [9, 72])
            + lens("Compacta", "C-2 &amp; compatibles, with a wide converter", "compactaC2", crop: "2.7", focals: [9])
            + lens("Compacta", "C-2 &amp; compatibles, with a tele converter", "compactaC2", crop: "2.7", focals: [9])
            + "</lensdatabase>"
        return try LensDatabase(xml: [Data(xml.utf8)])
    }

    /// A lens known by its focal lengths and apertures only is found when it can be one
    /// lens, and not when it could be another.
    func testFindsALensByItsRangeOnlyWhenItsTheOnlyOne() throws {
        let db = try describedLenses()
        let camera = try XCTUnwrap(db.camera(maker: "Testco", model: "D1"), "the database's maker is \"Testco Corporation\"")
        XCTAssertEqual(camera.cropFactor, 1.5)
        func found(_ name: String, _ focal: Double, _ camera: CameraProfile?) -> String? {
            db.lens(named: name, camera: camera, focal: focal)?.model
        }
        let zoom = "Testco AF-S DX 18-140mm f/3.5-5.6G ED VR"
        XCTAssertEqual(found("18-140mm f/3.5-5.6", 56, camera), zoom)
        XCTAssertEqual(found("18.0-140.0 mm f/3.5-5.6", 56, camera), zoom, "as some cameras write it")
        XCTAssertEqual(found("18-140mm f/3.5-5.6G VR", 56, camera), zoom)
        XCTAssertNil(found("18-140mm f/3.5-6.3", 56, camera), "another aperture")
        XCTAssertNil(found("18-105mm f/3.5-5.6", 56, camera))
        XCTAssertNil(found("18-140mm f/3.5-5.6", 56, nil), "a camera the database doesn't know")

        XCTAssertNil(found("50mm f/1.4", 50, camera), "two makers' lenses")
        XCTAssertNil(found("50mm f/1.4G", 50, camera), "a G lens can be any maker's")
        XCTAssertNil(found("24mm f/1.8", 24, camera), "Thirdly makes lenses for this mount, though this one is listed for another")
        XCTAssertNil(found("35mm f/2", 35, camera), "\"2/35\" is a 35mm f/2 too")
        XCTAssertNil(found("18-55mm f/3.5-5.6", 35, camera), "it may be the first version, which isn't listed")
        XCTAssertEqual(found("17-55mm f/2.8", 20, camera), "Testco AF-S 17-55mm f/2.8G", "a rival camera maker's lens doesn't fit")
        // The names stored in an edit are still found as they are.
        XCTAssertEqual(db.lens(named: "Testco AF-S 50mm f/1.4G", camera: camera)?.model, "Testco AF-S 50mm f/1.4G")
        XCTAssertEqual(db.lens(named: "28mm f/2", camera: camera)?.maker, "Odd")
    }

    /// Words narrow it down as well, for a camera that isn't in the database too. The crop
    /// factor is then the one the lens was measured at.
    func testFindsALensByItsWordsAndRange() throws {
        let db = try describedLenses()
        let photo = CameraInfo(make: "Panorama", model: "GM1S", lens: "LUMO G VARIO 12-32/F3.5-5.6", focalLength: 12, aperture: 3.5)
        let module = try XCTUnwrap(LensModule(camera: photo, width: 1500, height: 1000, database: db))
        XCTAssertEqual(module.lens, "Lumo G Vario 12-32mm f/3.5-5.6 Asph.")
        XCTAssertEqual(module.cropFactor, 2)
        XCTAssertNotNil(module.correction(in: db))
        XCTAssertNil(db.lens(named: "LUMO G VARIO 12-32/F3.5-5.6 II", focal: 12), "a version that isn't listed")
        XCTAssertNil(db.lens(named: "OTHER G VARIO 12-32/F3.5-5.6", focal: 12))
    }

    /// Lenses with several versions, some of which the database doesn't have. The names are as
    /// lensfun and the cameras write them.
    func versions() throws -> LensDatabase {
        func lens(_ maker: String, _ model: String, _ focals: ClosedRange<Int>) -> String {
            let points = Set([focals.lowerBound, focals.upperBound]).map { "<distortion model=\"poly3\" focal=\"\($0)\" k1=\"-0.01\"/>" }.joined()
            return "<lens><maker>\(maker)</maker><model>\(model)</model><mount>Test E</mount><cropfactor>1</cropfactor>"
                + "<calibration>\(points)</calibration></lens>"
        }
        let xml = "<lensdatabase version=\"2\">"
            + "<camera><maker>Testco</maker><model>One</model><mount>Test E</mount><cropfactor>1</cropfactor></camera>"
            + lens("Sony", "FE 70-200mm f/2.8 GM OSS", 70...200)
            + lens("Sony", "FE 24-70mm f/2.8 GM", 24...70) + lens("Sony", "FE 24-70mm f/2.8 GM II", 24...70)
            + lens("Canon", "Canon EF 50mm f/1.8", 50...50) + lens("Canon", "Canon EF 50mm f/1.8 MkII", 50...50)
            + lens("Canon", "Canon EF 70-200mm f/2.8L IS USM", 70...200) + lens("Canon", "Canon EF 70-200mm f/2.8L IS II USM", 70...200)
            + lens("Fujifilm", "XC16-50mmF3.5-5.6 OIS", 16...50)
            + lens("Panasonic", "Lumix G Vario 14-140mm f/3.5-5.6", 14...140)
            + lens("Tamron", "Tamron SP 24-70mm f/2.8 Di VC USD", 24...70) + lens("Tamron", "Tamron SP 24-70mm F/2.8 Di VC USD G2 (A032)", 24...70)
            + lens("Tamron", "Tamron SP 90mm f/2.8 Di VC USD", 90...90)
            + lens("Tamron", "Tamron 16-300mm f/3.5-6.3 Di II VC PZD Macro B016", 16...300)
            + lens("Tamron", "E 20-40mm F2.8 Di III VXD", 20...40)
            + lens("7Artisans", "7Artisans 18mm f/6.3 II", 18...18)
            + "</lensdatabase>"
        return try LensDatabase(xml: [Data(xml.utf8)])
    }

    /// Another version of a lens is another lens: it gets its own profile, or none (#109).
    func testAnotherVersionOfALensIsAnotherLens() throws {
        let db = try versions(), camera = try XCTUnwrap(db.camera(maker: "Testco", model: "One"))
        for (name, focal, model) in [
            ("FE 70-200mm F2.8 GM OSS", 133, "FE 70-200mm f/2.8 GM OSS"),
            ("FE 70-200mm F2.8 GM OSS II", 133, nil),
            ("FE 24-70mm F2.8 GM", 35, "FE 24-70mm f/2.8 GM"),
            ("FE 24-70mm F2.8 GM II", 35, "FE 24-70mm f/2.8 GM II"),
            // The same version, written another way.
            ("EF50mm f/1.8", 50, "Canon EF 50mm f/1.8"),
            ("EF50mm f/1.8 II", 50, "Canon EF 50mm f/1.8 MkII"),
            ("EF50mm f/1.8 Mark II", 50, "Canon EF 50mm f/1.8 MkII"),
            ("EF50mm f/1.8 III", 50, nil),
            // After a "+" it's the converter's.
            ("EF70-200mm f/2.8L IS USM +2x II", 200, "Canon EF 70-200mm f/2.8L IS USM"),
            ("EF70-200mm f/2.8L IS II USM +1.4x III", 200, "Canon EF 70-200mm f/2.8L IS II USM"),
            ("EF70-200mm f/2.8L IS III USM", 200, nil),
            // Run together with what's before it.
            ("XC16-50mmF3.5-5.6 OIS II", 16, nil),
            ("LUMIX G VARIO 14-140/F3.5-5.6", 14, "Lumix G Vario 14-140mm f/3.5-5.6"),
            ("LUMIX G VARIO 14-140/F3.5-5.6II", 14, nil),
            // Tamron's second versions are G2. Di II and Di III aren't versions.
            ("TAMRON SP 24-70mm F/2.8 Di VC USD", 35, "Tamron SP 24-70mm f/2.8 Di VC USD"),
            ("TAMRON SP 24-70mm F/2.8 Di VC USD G2", 35, "Tamron SP 24-70mm F/2.8 Di VC USD G2 (A032)"),
            ("TAMRON SP 90mm F/2.8 Di VC USD G2", 90, nil),
            ("16-300mm F/3.5-6.3 Di II VC PZD Macro", 100, "Tamron 16-300mm f/3.5-6.3 Di II VC PZD Macro B016"),
            ("E 20-40mm F2.8 Di III VXD", 30, "E 20-40mm F2.8 Di III VXD"),
            // A zoom isn't a prime that has the same numbers in its name (#173).
            ("18-200mm F3.5-6.3 II DC OS HSM", 18, nil),
        ] as [(String, Double, String?)] {
            XCTAssertEqual(db.lens(named: name, camera: camera, focal: focal)?.model, model, name)
        }
    }

    /// An edit that was given the first version's profile keeps it: it's stored by its name.
    /// One that leaves the lens to the photo isn't corrected any more.
    func testEditsThatHaveAProfileKeepIt() throws {
        let db = try versions()
        var given = LensModule()
        (given.camera, given.lens, given.cropFactor, given.focalLength) = ("One", "FE 70-200mm f/2.8 GM OSS", 1, 133)
        XCTAssertNotNil(given.correction(in: db))
        let photo = CameraInfo(make: "Testco", model: "One", lens: "FE 70-200mm F2.8 GM OSS II", focalLength: 133, aperture: 4)
        XCTAssertNil(LensModule(camera: photo, width: 1500, height: 1000, database: db), "nothing to turn on")
        XCTAssertEqual(given.forPhoto(photo, database: db).lens, "")
        XCTAssertNil(given.forPhoto(photo, database: db).correction(in: db))
    }

    /// A camera with a fixed lens finds it by the camera, whatever the raw calls the lens.
    func testFixedLensIsFoundByTheCamera() throws {
        let db = try describedLenses()
        for name in ["", "24-200mm f/2.8-4.5", "28mm f/2"] {
            let photo = CameraInfo(make: "Compacta", model: "C-1", lens: name, focalLength: 28.5, aperture: 4.5)
            let module = try XCTUnwrap(LensModule(camera: photo, width: 1500, height: 1000, database: db), name)
            XCTAssertEqual(module.lens, "C-1 & compatibles", "without the converter")
            XCTAssertEqual(module.cropFactor, 2.7)
            XCTAssertNotNil(module.correction(in: db))
        }
        func module(_ model: String, _ focal: Float) -> LensModule? {
            LensModule(camera: CameraInfo(make: "Compacta", model: model, lens: "", focalLength: focal, aperture: 4),
                       width: 1500, height: 1000, database: db)
        }
        XCTAssertNil(module("C-1", 2), "a focal length the lens doesn't have: a phone's other camera")
        XCTAssertNil(module("C-1", 0), "no focal length")
        XCTAssertNil(module("C-2", 9), "two profiles, neither the plain lens")
        XCTAssertNil(module("C-3", 9))
    }

    /// darktable's settings left unset (has_been_set 0) come from the photo itself, with
    /// the camera named as LibRaw names it.
    func testUnsetSettingsComeFromThePhoto() throws {
        let db = try database()
        var unset = LensModule()
        unset.tail.replaceSubrange(28..<32, with: Data(repeating: 0, count: 4))
        XCTAssertFalse(unset.hasBeenSet)
        XCTAssertTrue(LensModule().hasBeenSet)
        let photo = CameraInfo(make: "Testco", model: "Mirrorless 1", lens: "TM20-60mm F4 Zoom", focalLength: 35, aperture: 8)
        let m = unset.forPhoto(photo, database: db)
        XCTAssertEqual(m.camera, "Testco Mirrorless 1")
        XCTAssertEqual(m.cropFactor, 1.5)
        XCTAssertEqual(m.lens, "Testco TM 20-60mm F4 Zoom")
        XCTAssertEqual(m.focalLength, 35)
        XCTAssertEqual(m.aperture, 8)
        XCTAssertTrue(m.fitsFrame, "the stored zoom was for another lens")
        XCTAssertFalse(LensModule().fitsFrame)
    }

    func testInterpolatesBetweenCalibrations() throws {
        let zoom = try database().lenses[0]
        func c(_ f: Double, _ a: Double = 4, _ d: Double = 1000) -> LensCorrection {
            LensCorrection(profile: zoom, cameraCrop: 1.5, focal: f, aperture: a, distance: d)
        }
        // At a calibration: exactly it; outside the range: the nearest.
        XCTAssertEqual(c(20).distortion!, zoom.distortion[0].factor)
        XCTAssertEqual(c(35).distortion!, zoom.distortion[1].factor)
        XCTAssertEqual(c(10).distortion!, zoom.distortion[0].factor)
        XCTAssertEqual(c(200).distortion!, zoom.distortion[2].factor)
        // In between: between its neighbours (here b runs −0.05 → −0.01).
        let b = c(26).distortion![2]
        XCTAssertGreaterThan(b, -0.05); XCTAssertLessThan(b, -0.01)
        // TCA: a linear entry and a poly3 one mix.
        XCTAssertEqual(c(60).tca!.red, [1.0005, 0, 0.0002])
        // Vignetting: aperture in stops, distance as 1/distance, then focal.
        XCTAssertEqual(c(20, 4, 1000).vignetting!, [-0.4, 0.1, 0])
        XCTAssertEqual(c(20, 5.6568542, 1000).vignetting![0], -0.3, accuracy: 1e-6, "half a stop between f/4 and f/8")
        let near = c(20, 4, 2).vignetting![0]   // 1/2 is halfway between 1/1 and 1/1000
        let halfway: Double = -0.3 + (-0.4 + 0.3) * (1 - 0.5) / (1 - 0.001)
        XCTAssertEqual(near, halfway, accuracy: 1e-6)
        XCTAssertEqual(c(60, 8, 1000).vignetting!, [-0.1, 0, 0], "only f/4 at 60 mm")
    }

    /// The conventions measured against darktable: unit radius from the
    /// half-diagonal and the calibration's aspect ratio, scaled by the crop factors.
    func testFrameConventions() {
        let same = LensCorrection(calibrationCrop: 1.5, cameraCrop: 1.5, aspectRatio: 1.5)
        let f = same.frame(width: 3001, height: 2001)
        XCTAssertEqual(f.cx, 1500); XCTAssertEqual(f.cy, 1000)
        XCTAssertEqual(f.distortionUnit, 1000, accuracy: 1e-9, "half the shorter side when aspects match")
        XCTAssertEqual(f.vignettingUnit, hypot(3000, 2000) / 2, accuracy: 1e-9, "half the diagonal")
        // A full-frame calibration on a 1.613 crop camera: radii are 1.613× larger.
        let ff = LensCorrection(calibrationCrop: 1, cameraCrop: 1.613, aspectRatio: 1.5).frame(width: 3001, height: 2001)
        XCTAssertEqual(ff.distortionUnit, 1613, accuracy: 1e-6)
        // A 4:3 photo with a 3:2 calibration: the diagonal decides, not the shorter side.
        let q = same.frame(width: 2001, height: 1501)
        XCTAssertEqual(q.distortionUnit, hypot(2000, 1500) / 2 / hypot(1.5, 1), accuracy: 1e-9)
    }

    func testCorrectsDistortionTCAAndVignetting() {
        // ptlens a=0, b=0.1, c=0: r_d = r_u (1 − 0.1 + 0.1 r²) (pincushion pulled in).
        let c = LensCorrection(distortion: [0.9, 0, 0.1, 0, 0], tca: ([1.01, 0, 0], [0.99, 0, 0]), vignetting: [-0.5, 0, 0],
                               calibrationCrop: 1, cameraCrop: 1, aspectRatio: 1.5)
        let f = c.frame(width: 301, height: 201)
        // A point at r_u = 0.5 (50 px right of centre): source at 0.5 · (0.9 + 0.025) = 0.4625.
        let s = c.sample(x: 150 + 50, y: 100, frame: f)
        XCTAssertEqual(s.green.x, 150 + 46.25, accuracy: 1e-9)
        XCTAssertEqual(s.green.y, 100, accuracy: 1e-9)
        XCTAssertEqual(s.red.x, 150 + 46.25 * 1.01, accuracy: 1e-9)
        XCTAssertEqual(s.blue.x, 150 + 46.25 * 0.99, accuracy: 1e-9)
        // Vignetting at the source point: r_v = 46.25 / half-diagonal.
        let rv = 46.25 / (hypot(300, 200) / 2)
        XCTAssertEqual(Double(s.gain), 1 / (1 - 0.5 * rv * rv), accuracy: 1e-5)
        // The centre stays put.
        let c0 = c.sample(x: 150, y: 100, frame: f)
        XCTAssertEqual(c0.green.x, 150); XCTAssertEqual(c0.gain, 1)
    }

    /// Auto scale: the least zoom that leaves no empty edge, in any channel.
    func testAutoScaleFillsTheFrame() {
        let c = LensCorrection(distortion: [0.9, 0, 0.1, 0, 0], tca: ([1.01, 0, 0], [0.99, 0, 0]), vignetting: nil,
                               calibrationCrop: 1, cameraCrop: 1, aspectRatio: 1.5)
        let (w, h) = (301, 201)
        let s = c.autoScale(width: w, height: h)
        XCTAssertGreaterThan(s, 1)
        func inside(_ scale: Double) -> Bool {
            let f = c.frame(width: w, height: h, scale: scale)
            return [(0.0, 0.0), (300, 0), (0, 200), (300, 200), (150, 0), (0, 100)].allSatisfy { x, y in
                let p = c.sample(x: x, y: y, frame: f)
                return [p.red, p.green, p.blue].allSatisfy { $0.x >= -0.5 && $0.x <= 300.5 && $0.y >= -0.5 && $0.y <= 200.5 }
            }
        }
        XCTAssertTrue(inside(s))
        XCTAssertFalse(inside(s * 0.995), "and no more than that")
        // Barrel correction pushes the edges out: nothing to fill.
        let barrel = LensCorrection(distortion: [1.1, 0, -0.1, 0, 0], tca: nil, vignetting: nil,
                                    calibrationCrop: 1, cameraCrop: 1, aspectRatio: 1.5)
        XCTAssertEqual(barrel.autoScale(width: w, height: h), 1)
    }

    /// Turning Lens Correction on zooms just enough to fill the frame (#116), and stores
    /// the zoom: pincushion, whose corrected corners come inward; barrel, whose corners go
    /// outward and need none; and "moustache", which is widest between the two.
    func testTurningItOnFillsTheFrame() throws {
        func lens(_ name: String, _ k1: Double, _ k2: Double) -> String {
            "<lens><maker>Testco</maker><model>\(name) 35mm F2</model><mount>Test M</mount><cropfactor>1.5</cropfactor><calibration>"
                + "<distortion model=\"poly5\" focal=\"35\" k1=\"\(k1)\" k2=\"\(k2)\"/>"
                + "<tca model=\"linear\" focal=\"35\" kr=\"1.0008\" kb=\"0.9995\"/></calibration></lens>"
        }
        let xml = "<lensdatabase version=\"2\"><camera><maker>Testco</maker><model>One</model><mount>Test M</mount><cropfactor>1.5</cropfactor></camera>"
            + lens("Pincushion", 0.03, 0) + lens("Barrel", -0.03, 0) + lens("Moustache", 0.05, -0.02) + "</lensdatabase>"
        let db = try LensDatabase(xml: [Data(xml.utf8)])
        LensProfiles.shared.database = db
        defer { LensProfiles.shared.database = nil }
        /// Edge samples (a channel of a pixel) that come from outside the photo.
        func empty(_ m: LensModule, _ w: Int, _ h: Int) -> Int {
            var image = ImageBuffer(width: w, height: h)
            image.mapRGB { _ in SIMD3(repeating: 1) }
            m.process(&image, context: RenderContext())
            let edge = (0..<w).flatMap { [($0, 0), ($0, h - 1)] } + (0..<h).flatMap { [(0, $0), (w - 1, $0)] }
            return edge.reduce(0) { n, p in let v = image.rgb(p.0, p.1); return n + [v.x, v.y, v.z].filter { $0 < 0.5 }.count }
        }
        for (name, zooms) in [("Pincushion", true), ("Barrel", false), ("Moustache", true)] {
            for (w, h) in [(1500, 1000), (1000, 1500)] {
                let what = "\(name) \(w)×\(h)"
                let photo = CameraInfo(make: "Testco", model: "One", lens: "\(name) 35mm F2", focalLength: 35, aperture: 4)
                let m = try XCTUnwrap(LensModule(camera: photo, width: w, height: h, database: db), what)
                // As it's stored, in a sidecar or the library.
                let stored = try LensModule(darktable: m.darktableBlob(), version: LensModule.version)
                XCTAssertEqual(stored.scale, m.scale, what)
                XCTAssertEqual(empty(stored, w, h), 0, what)
                XCTAssertEqual(empty(stored, w / 10, h / 10), 0, "\(what), a preview")
                var less = stored
                less.scale *= 0.998
                if zooms {
                    XCTAssertGreaterThan(m.scale, 1.01, what)
                    XCTAssertGreaterThan(empty(less, w, h), 0, "\(what): no more zoom than needed")
                } else {
                    XCTAssertEqual(m.scale, 1, what)
                }
            }
        }
    }

    /// Switching a correction off or on keeps the frame filled, without losing a zoom that
    /// was chosen; nothing but that changes a stored zoom.
    func testSwitchingCorrectionsKeepsTheFrameFilled() {
        let xml = "<lensdatabase version=\"2\"><lens><maker>Testco</maker><model>Pincushion 35mm F2</model><mount>Test M</mount>"
            + "<cropfactor>1</cropfactor><calibration><distortion model=\"poly5\" focal=\"35\" k1=\"0.03\" k2=\"0\"/></calibration></lens></lensdatabase>"
        guard let db = try? LensDatabase(xml: [Data(xml.utf8)]),
              let all = LensModule(camera: CameraInfo(make: "", model: "", lens: "Pincushion 35mm F2", focalLength: 35, aperture: 4),
                                   width: 1500, height: 1000, database: db) else { return XCTFail("no profile") }
        func correcting(_ m: LensModule, _ corrections: Int32) -> Float {
            m.correcting(corrections, width: 1500, height: 1000, database: db).scale
        }
        XCTAssertGreaterThan(all.scale, 1.05)
        let undistorted = all.correcting(3, width: 1500, height: 1000, database: db)
        XCTAssertEqual(undistorted.scale, 1, "nothing to fill without distortion")
        XCTAssertEqual(undistorted.corrections, 3)
        XCTAssertEqual(correcting(undistorted, 7), all.scale)
        var chosen = all
        chosen.scale = 1.5
        XCTAssertEqual(correcting(chosen, 3), 1.5)
        chosen.scale = 0.9
        XCTAssertEqual(correcting(chosen, 3), 0.9)
        chosen.scale = all.scale * 1.002
        XCTAssertEqual(correcting(chosen, 3), 1, "darktable's automatic scale")
    }

    /// A flat grey shot through the lens's vignetting comes out flat again.
    func testFlatFieldComesOutFlat() throws {
        let db = try database()
        var m = try XCTUnwrap(LensModule(camera: CameraInfo(make: "Testco", model: "Testco Mirrorless 1",
                                                            lens: "TM20-60mm F4 Zoom", focalLength: 20, aperture: 4),
                                              width: 120, height: 80, database: db))
        m.corrections = 2   // vignetting only
        XCTAssertEqual(m.lens, "Testco TM 20-60mm F4 Zoom")
        XCTAssertEqual(m.cropFactor, 1.5)
        let corr = try XCTUnwrap(m.correction(in: db))
        let w = 120, h = 80
        let frame = corr.frame(width: w, height: h)
        var img = ImageBuffer(width: w, height: h)
        for y in 0..<h { for x in 0..<w {
            let dx = Double(x) - frame.cx, dy = Double(y) - frame.cy
            let r2 = (dx * dx + dy * dy) / (frame.vignettingUnit * frame.vignettingUnit)
            let k = corr.vignetting!
            let v = Float(0.3 * (1 + r2 * (k[0] + r2 * (k[1] + r2 * k[2]))))
            img.setRGB(x, y, SIMD3(repeating: v))
        } }
        LensProfiles.shared.database = db
        defer { LensProfiles.shared.database = nil }
        m.process(&img, context: RenderContext())
        for (x, y) in [(0, 0), (60, 40), (119, 79), (0, 40)] {
            XCTAssertEqual(img.rgb(x, y).y, 0.3, accuracy: 1e-4, "\(x),\(y)")
        }
    }

    func testDarktableParamsRoundTrip() throws {
        var m = LensModule()
        m.camera = "Testco Mirrorless 1"; m.lens = "Testco TM 20-60mm F4 Zoom"; m.focalLength = 35; m.aperture = 5.6
        m.cropFactor = 1.5; m.scale = 1.001; m.tcaOverride = true; m.tcaRed = 1.0002
        let blob = m.darktableBlob()
        XCTAssertEqual(blob.count, 356)
        XCTAssertEqual(try LensModule(darktable: blob, version: 10), m)
        // Notes: no database yet, then no profile for an unknown lens.
        XCTAssertEqual(m.unsupportedFeatures, ["lens profiles haven't been downloaded yet"])
        LensProfiles.shared.database = try database()
        defer { LensProfiles.shared.database = nil }
        XCTAssertEqual(m.unsupportedFeatures, [])
        var unknown = m; unknown.lens = "Mystery 12mm"
        XCTAssertEqual(unknown.unsupportedFeatures, ["no lens profile for Mystery 12mm"])
        var embedded = m; embedded.method = 0
        XCTAssertEqual(embedded.unsupportedFeatures, ["lens correction from the file's own metadata isn't read yet"])
    }
}
