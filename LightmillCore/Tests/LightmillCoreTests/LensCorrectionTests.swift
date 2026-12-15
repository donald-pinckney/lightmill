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

    /// A flat grey shot through the lens's vignetting comes out flat again.
    func testFlatFieldComesOutFlat() throws {
        let db = try database()
        var m = try XCTUnwrap(LensModule(camera: CameraInfo(make: "Testco", model: "Testco Mirrorless 1",
                                                            lens: "TM20-60mm F4 Zoom", focalLength: 20, aperture: 4), database: db))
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
