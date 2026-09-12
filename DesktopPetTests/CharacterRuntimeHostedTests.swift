import AppKit
import WebKit
import XCTest
@testable import DesktopPet

@MainActor
final class CharacterRuntimeHostedTests: XCTestCase {
    func testBundledRuntimeLoadsModelsAndRecoversLatestSnapshot() async throws {
        let host = try XCTUnwrap(
            CharacterWebViewHost(
                frame: NSRect(x: 0, y: 0, width: 240, height: 360),
                bundle: .main
            )
        )
        let window = NSWindow(
            contentRect: host.view.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.contentView = host.view
        window.orderFrontRegardless()
        defer { host.dispose() }
        defer { window.orderOut(nil) }

        host.replaceSnapshot(snapshot(revision: 1, avatar: .female))

        let initiallyReady = await waitUntil {
            host.status == .ready && !host.hasPendingBridgeTask
        }
        guard initiallyReady else {
            XCTFail("The bundled female character did not become ready.")
            return
        }
        let initialRuntimeIsUsable = await runtimeIsUsable(in: host.webView)
        XCTAssertTrue(initialRuntimeIsUsable)
        try await assertTexturedCharacterOnTransparentBackground(
            in: host.webView,
            avatar: .female
        )

        let originalWebView = host.webView
        host.replaceSnapshot(snapshot(revision: 2, avatar: .male, dancing: true))

        let maleSnapshotApplied = await waitUntil {
            host.status == .ready && !host.hasPendingBridgeTask
        }
        XCTAssertTrue(maleSnapshotApplied)
        XCTAssertTrue(host.webView === originalWebView)
        try await assertTexturedCharacterOnTransparentBackground(
            in: host.webView,
            avatar: .male
        )

        host.webViewWebContentProcessDidTerminate(originalWebView)

        let recovered = await waitUntil {
            host.webView !== originalWebView
                && host.status == .ready
                && !host.hasPendingBridgeTask
        }
        guard recovered else {
            XCTFail("The replacement WebView did not replay the latest snapshot.")
            return
        }
        let recoveredRuntimeIsUsable = await runtimeIsUsable(in: host.webView)
        XCTAssertTrue(recoveredRuntimeIsUsable)
        XCTAssertEqual(host.webView.value(forKey: "drawsBackground") as? Bool, false)
        try await assertTexturedCharacterOnTransparentBackground(
            in: host.webView,
            avatar: .male
        )
    }

    private func runtimeIsUsable(in webView: WKWebView) async -> Bool {
        let result = try? await webView.callAsyncJavaScript(
            """
            return typeof globalThis.desktopPetCharacter?.setSnapshot === "function"
              && document.querySelectorAll("canvas").length === 1;
            """,
            arguments: [:],
            in: nil,
            contentWorld: .page
        )
        return CharacterBridgeResult.isAccepted(result)
    }

    private func waitUntil(
        timeoutIterations: Int = 1_500,
        _ condition: @escaping @MainActor () async -> Bool
    ) async -> Bool {
        for _ in 0..<timeoutIterations {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    private func snapshot(
        revision: UInt64,
        avatar: CharacterAvatar,
        dancing: Bool = false
    ) -> CharacterSnapshot {
        CharacterSnapshot(
            revision: revision,
            contextEpoch: 1,
            mode: .ready,
            isStreaming: false,
            hasActiveTool: false,
            reducedMotion: false,
            renderPolicy: .active,
            avatar: avatar,
            scale: .medium,
            dancing: dancing
        )
    }

    private func assertTexturedCharacterOnTransparentBackground(
        in webView: WKWebView,
        avatar: CharacterAvatar,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        let configuration = WKSnapshotConfiguration()
        configuration.rect = webView.bounds
        let image = try await webView.takeSnapshot(configuration: configuration)
        let statistics = try XCTUnwrap(
            RenderedPixelStatistics(image: image),
            "Could not inspect the rendered \(avatar.rawValue) character.",
            file: file,
            line: line
        )

        XCTAssertGreaterThan(
            statistics.transparentFraction,
            0.25,
            "The \(avatar.rawValue) WebView background is not transparent.",
            file: file,
            line: line
        )
        XCTAssertGreaterThan(
            statistics.chromaticPixelCount,
            max(statistics.sampleCount / 1_000, 20),
            "The \(avatar.rawValue) character has no meaningful colored or textured pixels.",
            file: file,
            line: line
        )
    }
}

private struct RenderedPixelStatistics {
    let sampleCount: Int
    let transparentPixelCount: Int
    let chromaticPixelCount: Int

    var transparentFraction: Double {
        Double(transparentPixelCount) / Double(sampleCount)
    }

    init?(image: NSImage) {
        guard
            let data = image.tiffRepresentation,
            let bitmap = NSBitmapImageRep(data: data),
            bitmap.pixelsWide > 0,
            bitmap.pixelsHigh > 0
        else { return nil }

        var samples = 0
        var transparent = 0
        var chromatic = 0
        for y in stride(from: 0, to: bitmap.pixelsHigh, by: 2) {
            for x in stride(from: 0, to: bitmap.pixelsWide, by: 2) {
                guard
                    let source = bitmap.colorAt(x: x, y: y),
                    let color = source.usingColorSpace(.deviceRGB)
                else { continue }
                samples += 1
                if color.alphaComponent <= 0.05 {
                    transparent += 1
                    continue
                }
                let minimum = min(
                    color.redComponent,
                    color.greenComponent,
                    color.blueComponent
                )
                let maximum = max(
                    color.redComponent,
                    color.greenComponent,
                    color.blueComponent
                )
                if maximum - minimum >= 0.08, maximum >= 0.12 {
                    chromatic += 1
                }
            }
        }
        guard samples > 0 else { return nil }
        sampleCount = samples
        transparentPixelCount = transparent
        chromaticPixelCount = chromatic
    }
}
