import Foundation
import XCTest
@testable import DesktopPet

final class VoiceBuildConfigurationTests: XCTestCase {
    private static let microphoneUsageDescription =
        "Desktop Pet uses your microphone only during a Live Voice session you start."

    func testDesktopPetBuildConfigurationsDeclareOnlyTheExactMicrophonePolicy() throws {
        let project = try String(
            contentsOf: sourceRoot.appendingPathComponent(
                "DesktopPet.xcodeproj/project.pbxproj"
            ),
            encoding: .utf8
        )

        let expectedSetting =
            "INFOPLIST_KEY_NSMicrophoneUsageDescription = \"\(Self.microphoneUsageDescription)\";"
        XCTAssertEqual(project.components(separatedBy: expectedSetting).count - 1, 2)

        let targetConfigurationLines = project.split(separator: "\n").filter {
            $0.contains(expectedSetting)
        }
        XCTAssertEqual(targetConfigurationLines.count, 2)
        XCTAssertEqual(
            Set(targetConfigurationLines.compactMap { line in
                if line.contains("/* Debug */") { return "Debug" }
                if line.contains("/* Release */") { return "Release" }
                return nil
            }),
            ["Debug", "Release"]
        )
        for line in targetConfigurationLines {
            XCTAssertTrue(line.contains(expectedSetting))
            XCTAssertTrue(line.contains("ENABLE_APP_SANDBOX = NO;"))
            XCTAssertTrue(line.contains("ENABLE_USER_SCRIPT_SANDBOXING = YES;"))
            XCTAssertFalse(line.contains("ENABLE_HARDENED_RUNTIME = YES;"))
            XCTAssertFalse(line.contains("CODE_SIGN_ENTITLEMENTS"))
        }

        XCTAssertFalse(project.contains("NSCameraUsageDescription"))
        XCTAssertFalse(project.contains("com.apple.security.device.audio-input"))
    }

    func testVoiceResourcesAreCopiedDirectlyWithoutNodeGeneration() throws {
        let project = try String(
            contentsOf: sourceRoot.appendingPathComponent(
                "DesktopPet.xcodeproj/project.pbxproj"
            ),
            encoding: .utf8
        )

        XCTAssertFalse(
            project.contains("Generate Voice " + "Resources")
        )
        XCTAssertFalse(
            project.contains("generate-voice-" + "html.mjs")
        )
        XCTAssertFalse(project.contains("/usr/bin/env node"))
        XCTAssertTrue(project.contains("voice.html"))
        XCTAssertTrue(project.contains("voice-runtime.mjs"))
        XCTAssertTrue(project.contains("dstPath = Voice;"))
    }

    func testBuiltTestHostAppContainsVoiceResourcesAndMicrophonePolicy() throws {
        let bundle = Bundle(for: VoiceWebViewHost.self)
        XCTAssertEqual(
            bundle.object(
                forInfoDictionaryKey: "NSMicrophoneUsageDescription"
            ) as? String,
            Self.microphoneUsageDescription
        )

        let htmlURL = try XCTUnwrap(
            bundle.url(
                forResource: "voice",
                withExtension: "html",
                subdirectory: "Voice"
            )
        )
        let voiceDirectory = htmlURL.deletingLastPathComponent()
        let resourceNames = try Set(
            FileManager.default.contentsOfDirectory(
                at: voiceDirectory,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ).map(\.lastPathComponent)
        )
        XCTAssertEqual(
            resourceNames,
            ["voice-runtime.mjs", "voice.html"]
        )

        let html = try String(contentsOf: htmlURL, encoding: .utf8)
        XCTAssertTrue(html.contains("Content-Security-Policy"))
        XCTAssertTrue(
            html.contains(
                #"<script src="voice-runtime.mjs"></script>"#
            )
        )
    }

    private var sourceRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

}
