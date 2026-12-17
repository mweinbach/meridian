import XCTest
import Foundation
@testable import Meridian

/// Properties of generated panoramas that hold whatever the recipe.
final class EnvironmentGeneratorTests: XCTestCase {
    static func recipe(_ json: String) throws -> EnvironmentRecipe {
        try JSONDecoder().decode(EnvironmentRecipe.self, from: Data(json.utf8))
    }

    /// Radiance × solid angle summed over the image, per channel.
    static func energy(_ image: HDRFrame) -> V3 {
        var total = D3.zero
        for j in 0..<image.height {
            let omega = EnvironmentColor.pixelSolidAngle(row: j, width: image.width, height: image.height)
            for i in 0..<image.width {
                let p = image.pixels[j * image.width + i]
                total += D3(Double(p.x), Double(p.y), Double(p.z)) * omega
            }
        }
        return V3(Float(total.x), Float(total.y), Float(total.z))
    }

    func testSameRecipeGivesTheSameBytesAndTheSeedChangesThem() throws {
        let json = #"{"width":256,"seed":7,"sky":{"turbidity":3},"sun":{"elevation":20,"azimuth":-40},"clouds":{"coverage":0.5},"stars":{"density":0.2},"ground":{"mirror":0.3}}"#
        let a = try Self.recipe(json).generate(), b = try Self.recipe(json).generate()
        XCTAssertEqual(try EnvironmentRecipe.encode(a.image, exr: false), try EnvironmentRecipe.encode(b.image, exr: false))
        XCTAssertEqual(try EnvironmentRecipe.encode(a.image, exr: true), try EnvironmentRecipe.encode(b.image, exr: true))
        XCTAssertEqual(a.report, b.report)
        var other = try Self.recipe(json)
        other.seed = 8
        XCTAssertNotEqual(try other.generate().image.pixels, a.image.pixels)
    }

    func testSeamColumnMatchesItsNeighbourAndThePolesDoNotPinch() throws {
        let cloudy = try Self.recipe(#"{"width":512,"sky":{},"sun":{"elevation":35,"azimuth":178},"clouds":{"coverage":0.6,"scale":0.5}}"#).generate().image
        let w = cloudy.width, h = cloudy.height
        var seam: Float = 0, inner: Float = 0
        for j in 0..<h {
            let first = cloudy.pixels[j * w], last = cloudy.pixels[j * w + w - 1], next = cloudy.pixels[j * w + 1]
            seam += length(first - last)
            inner += length(first - next)
        }
        // Wrapping round is one more step between neighbouring columns.
        XCTAssertLessThan(seam, inner * 1.25 + 1e-3)
        // A clear sky and a round light straight overhead: every pixel of a
        // row near a pole looks the same way, and the light stays round.
        let clear = try Self.recipe(#"{"width":512,"sky":{},"sun":{"elevation":35,"azimuth":178},"lights":[{"shape":"disc","elevation":90,"width":12,"radiance":4,"softness":0.5}]}"#).generate().image
        for row in [0, 1, 2, 5, h - 3, h - 2, h - 1] {
            let values = (0..<w).map { EnvironmentColor.luminance(clear.pixels[row * w + $0]) }
            let mean = values.reduce(0, +) / Float(w)
            XCTAssertGreaterThan(mean, 0)
            XCTAssertLessThan((values.max()! - values.min()!) / mean, 0.01, "row \(row)")
        }
        // The soft edge of the overhead light falls off by row, not by column.
        let edge = (0..<w).map { EnvironmentColor.luminance(clear.pixels[6 * w + $0]) }
        XCTAssertLessThan((edge.max()! - edge.min()!) / edge.max()!, 0.01)
    }

    func testSunEnergyIsConservedAtAnySizeAndWidenedBelowTheHalfFloatLimit() throws {
        let sky = #""sky":{"model":"gradient","zenith":[0.1,0.1,0.1],"horizon":[0.1,0.1,0.1],"nadir":[0.1,0.1,0.1]}"#
        for (width, irradiance) in [(256, 3), (1024, 3), (1024, 40)] {
            let dark = try Self.recipe(#"{"width":\#(width),\#(sky)}"#).generate()
            let lit = try Self.recipe(#"{"width":\#(width),\#(sky),"sun":{"elevation":40,"azimuth":75,"color":[\#(irradiance),\#(irradiance),\#(irradiance)]}}"#).generate()
            let added = Self.energy(lit.image) - Self.energy(dark.image)
            let sun = try XCTUnwrap(lit.report.sun)
            for c in [added.x, added.y, added.z] { XCTAssertEqual(c / Float(irradiance), 1, accuracy: 0.01, "width \(width)") }
            XCTAssertEqual(sun.irradiance.x, Float(irradiance), accuracy: Float(irradiance) * 0.001)
            XCTAssertLessThanOrEqual(lit.report.peakRadiance, 65504)
            XCTAssertLessThan(abs(dot(lit.report.peakDirection, sun.direction) - 1), 1e-3)
            XCTAssertGreaterThan(dot(lit.report.dominantDirection, sun.direction), 0.95)
            if irradiance == 40 {
                XCTAssertEqual(sun.requestedSize, 0.53)
                XCTAssertGreaterThan(sun.size, 0.53)
            } else {
                XCTAssertNil(sun.requestedSize)
            }
        }
    }

    func testUniformSkyGivesPiTimesRadianceOnAnUpwardPlane() throws {
        let radiance = V3(1.5, 0.75, 0.25)
        let gray = #"[1.5,0.75,0.25]"#
        let generated = try Self.recipe(#"{"width":256,"sky":{"model":"gradient","zenith":\#(gray),"horizon":\#(gray),"nadir":\#(gray)}}"#).generate()
        XCTAssertTrue(generated.image.pixels.allSatisfy { $0 == radiance })
        XCTAssertLessThan(length(generated.report.upwardIrradiance - radiance * .pi), 0.002)
        XCTAssertLessThan(length(generated.report.meanRadiance - radiance), 1e-5)
        XCTAssertLessThan(generated.report.directionality, 0.01)
        let lighting = try EnvironmentLightingTests.lighting(generated.image)
        // ImageLighting stores irradiance already divided by pi, the factor a Lambert surface applies.
        XCTAssertLessThan(length(lighting.irradiance(V3(0, 1, 0)) - radiance), 0.01)
    }

    func testFilesRoundTripThroughTheEnvironmentLoader() throws {
        let image = try Self.recipe(#"{"width":256,"sky":{},"sun":{"elevation":50,"azimuth":10}}"#).generate().image
        for (exr, pixelType, tolerance) in [(true, EXRPixelType.float, Float(0)), (true, .half, 1e-3), (false, nil, 0.01)] {
            let data = try EnvironmentRecipe.encode(image, exr: exr, pixelType: pixelType)
            let level = try EnvironmentProbe(file: data).panorama.levels[0]
            XCTAssertEqual(level.width, 256)
            XCTAssertEqual(level.height, 128)
            for (i, p) in image.pixels.enumerated() {
                let q = level[i]
                for (a, b) in [(p.x, q.x), (p.y, q.y), (p.z, q.z)] where abs(a - b) > tolerance * max(1, a) {
                    return XCTFail("pixel \(i): \(a) vs \(b), exr \(exr) \(String(describing: pixelType))")
                }
            }
        }
    }

    func testVeryWideRadianceFilesLoadAtHalfSize() throws {
        let width = 8194
        let pixels = (0..<(width * 4)).map { i in V3(Float(i % width % 4), 1, 0.5) }
        let level = try Texture2D(radiance: HDRFrame(width: width, height: 4, pixels: pixels).radiance()).levels[0]
        XCTAssertEqual(level.width, 4097)
        XCTAssertEqual(level.height, 2)
        XCTAssertEqual(level[0].x, 0.5, accuracy: 0.01)
        XCTAssertEqual(level[1].x, 2.5, accuracy: 0.02)
        XCTAssertEqual(level[0].y, 1, accuracy: 0.01)
        let small = try Texture2D(radiance: HDRFrame(width: 8, height: 4, pixels: Array(pixels.prefix(32))).radiance()).levels[0]
        XCTAssertEqual(small.width, 8)
    }

    func testRecipesAreValidatedFieldByField() throws {
        let bad = [
            #"{"width":100}"#, #"{"width":257}"#, #"{"width":32768}"#,
            #"{"sky":{},"backdrop":{}}"#,
            #"{"sky":{"model":"physical","zenith":[1,1,1]}}"#,
            #"{"sky":{"model":"gradient","turbidity":3}}"#,
            #"{"sky":{"elevation":20},"sun":{}}"#,
            #"{"sun":{"irradiance":3,"radiance":4}}"#,
            #"{"sun":{"color":[1,1,1],"temperature":5000}}"#,
            #"{"lights":[{"shape":"rect","inner":0.5}]}"#,
            #"{"lights":[{"shape":"disc","height":10}]}"#,
            #"{"clouds":{"coverage":2}}"#,
            #"{"ground":{"mirror":-1}}"#,
            #"{"sun":{"elevation":120}}"#,
        ]
        for entry in bad {
            let json = entry.hasPrefix(#"{"width""#) ? entry : #"{"width":256,"# + entry.dropFirst()
            XCTAssertThrowsError(try Self.recipe(json).validate(), json) { error in
                XCTAssertTrue(String(describing: error).contains("Environment recipe"), "\(json): \(error)")
            }
        }
        XCTAssertNoThrow(try Self.recipe(#"{"width":256,"backdrop":{},"lights":[{"shape":"ring"},{"shape":"strip"}],"ground":{}}"#).validate())
    }

    func testStudioLightsAndTheMirrorFloorKeepTheirEnergy() throws {
        let base = #""width":512,"backdrop":{"top":[0,0,0],"bottom":[0,0,0]}"#
        let empty = try Self.recipe("{\(base)}").generate()
        XCTAssertEqual(Self.energy(empty.image).x, 0, accuracy: 1e-6)
        let lit = try Self.recipe(#"{\#(base),"lights":[{"shape":"disc","azimuth":90,"elevation":30,"width":20,"radiance":5,"softness":0}]}"#).generate()
        // A 20° disc of radiance 5 subtends 2π(1 - cos 10°) sr.
        let expected = 5 * 2 * Float.pi * (1 - cosf(10 * .pi / 180))
        XCTAssertEqual(Self.energy(lit.image).x, expected, accuracy: expected * 0.03)
        XCTAssertGreaterThan(dot(lit.report.dominantDirection, EnvironmentColor.direction(azimuth: 90, elevation: 30)), 0.99)
        let mirrored = try Self.recipe(#"{\#(base),"lights":[{"shape":"disc","azimuth":90,"elevation":30,"width":20,"radiance":5,"softness":0}],"ground":{"color":[0,0,0],"mirror":1,"haze":0}}"#).generate()
        let w = 512, h = 256, row = Int((0.5 - 30.0 / 180) * Double(h))
        let above = mirrored.image.pixels[row * w + 384], below = mirrored.image.pixels[(h - 1 - row) * w + 384]
        XCTAssertGreaterThan(above.x, 4.5)
        XCTAssertEqual(below.x, above.x, accuracy: 0.05)
    }
}
