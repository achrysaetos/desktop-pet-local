import Foundation
import XCTest
@testable import DesktopPet

final class CharacterRuntimeAssetSchemeTests: XCTestCase {
    func testResolverAllowsOnlyReadableVRMAndVRMAFilesUnderCanonicalRoot() throws {
        let fixture = try AssetSchemeFixture()
        defer { fixture.remove() }
        let resolver = CharacterRuntimeAssetResolver(rootURL: fixture.rootURL)

        XCTAssertEqual(
            resolver.fileURL(for: try url("desktop-pet-asset://runtime/models/female.vrm")),
            fixture.modelURL.resolvingSymlinksInPath()
        )
        XCTAssertEqual(
            resolver.fileURL(for: try url("desktop-pet-asset://runtime/motions-v2/Standard%20Idle.vrma")),
            fixture.motionURL.resolvingSymlinksInPath()
        )
    }

    func testResolverRejectsMalformedOrBroadenedRequests() throws {
        let fixture = try AssetSchemeFixture()
        defer { fixture.remove() }
        let resolver = CharacterRuntimeAssetResolver(rootURL: fixture.rootURL)
        let invalidURLs = [
            "https://runtime/models/female.vrm",
            "desktop-pet-asset://other/models/female.vrm",
            "desktop-pet-asset://user:pass@runtime/models/female.vrm",
            "desktop-pet-asset://runtime:443/models/female.vrm",
            "desktop-pet-asset://runtime/models/female.vrm?version=1",
            "desktop-pet-asset://runtime/models/female.vrm#avatar",
            "desktop-pet-asset://runtime/",
            "desktop-pet-asset://runtime//models/female.vrm",
            "desktop-pet-asset://runtime/models/",
            "desktop-pet-asset://runtime/models/./female.vrm",
            "desktop-pet-asset://runtime/models/../models/female.vrm",
            "desktop-pet-asset://runtime/models/%2e/female.vrm",
            "desktop-pet-asset://runtime/%2e%2e/outside.vrm",
            "desktop-pet-asset://runtime/models/%2e%2e/outside.vrm",
            "desktop-pet-asset://runtime/models%5Cfemale.vrm",
        ]

        for value in invalidURLs {
            XCTAssertNil(resolver.fileURL(for: try url(value)), value)
        }
    }

    func testResolverRejectsEscapesUnsupportedFilesMissingFilesAndDirectories() throws {
        let fixture = try AssetSchemeFixture()
        defer { fixture.remove() }
        let resolver = CharacterRuntimeAssetResolver(rootURL: fixture.rootURL)
        let invalidURLs = [
            "desktop-pet-asset://runtime/models/escape.vrm",
            "desktop-pet-asset://runtime/production.html",
            "desktop-pet-asset://runtime/assets/character.js",
            "desktop-pet-asset://runtime/models/notes.txt",
            "desktop-pet-asset://runtime/models/uppercase.VRM",
            "desktop-pet-asset://runtime/models/missing.vrm",
            "desktop-pet-asset://runtime/models/directory.vrm",
        ]

        for value in invalidURLs {
            XCTAssertNil(resolver.fileURL(for: try url(value)), value)
        }
    }

    private func url(_ value: String) throws -> URL {
        try XCTUnwrap(URL(string: value))
    }
}

private struct AssetSchemeFixture {
    let containerURL: URL
    let rootURL: URL
    let modelURL: URL
    let motionURL: URL

    init() throws {
        containerURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("CharacterAssetSchemeTests-\(UUID().uuidString)")
        rootURL = containerURL.appendingPathComponent("Character")
        let modelsURL = rootURL.appendingPathComponent("models")
        let motionsV2URL = rootURL.appendingPathComponent("motions-v2")
        let assetsURL = rootURL.appendingPathComponent("assets")
        try FileManager.default.createDirectory(
            at: modelsURL,
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: motionsV2URL,
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: assetsURL,
            withIntermediateDirectories: true
        )
        modelURL = modelsURL.appendingPathComponent("female.vrm")
        motionURL = motionsV2URL.appendingPathComponent("Standard Idle.vrma")
        try Data([0x01, 0x02, 0x03]).write(to: modelURL)
        try Data([0x04, 0x05]).write(to: motionURL)
        try Data("html".utf8).write(to: rootURL.appendingPathComponent("production.html"))
        try Data("script".utf8).write(to: assetsURL.appendingPathComponent("character.js"))
        try Data("notes".utf8).write(to: modelsURL.appendingPathComponent("notes.txt"))
        try Data([0x07]).write(to: modelsURL.appendingPathComponent("uppercase.VRM"))
        try FileManager.default.createDirectory(
            at: modelsURL.appendingPathComponent("directory.vrm"),
            withIntermediateDirectories: false
        )

        let outsideURL = containerURL.appendingPathComponent("outside.vrm")
        try Data([0x06]).write(to: outsideURL)
        try FileManager.default.createSymbolicLink(
            at: modelsURL.appendingPathComponent("escape.vrm"),
            withDestinationURL: outsideURL
        )
    }

    func remove() {
        try? FileManager.default.removeItem(at: containerURL)
    }
}
