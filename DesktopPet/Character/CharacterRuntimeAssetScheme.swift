import Foundation
import WebKit

struct CharacterRuntimeAssetResolver {
    static let scheme = "desktop-pet-asset"
    static let host = "runtime"

    private let rootURL: URL

    init(rootURL: URL) {
        self.rootURL = rootURL.standardizedFileURL.resolvingSymlinksInPath()
    }

    func fileURL(for requestURL: URL) -> URL? {
        guard
            requestURL.scheme == Self.scheme,
            requestURL.host == Self.host,
            requestURL.user == nil,
            requestURL.password == nil,
            requestURL.port == nil,
            requestURL.query == nil,
            requestURL.fragment == nil,
            let percentEncodedPath = URLComponents(
                url: requestURL,
                resolvingAgainstBaseURL: false
            )?.percentEncodedPath,
            let decodedPath = percentEncodedPath.removingPercentEncoding
        else { return nil }

        let components = decodedPath.split(
            separator: "/",
            omittingEmptySubsequences: false
        )
        guard
            components.count > 1,
            components.first?.isEmpty == true,
            components.dropFirst().allSatisfy({ component in
                !component.isEmpty
                    && component != "."
                    && component != ".."
                    && !component.contains("\\")
                    && !component.contains("\0")
            })
        else { return nil }

        let relativePath = components.dropFirst().map(String.init).joined(separator: "/")
        let candidate = rootURL
            .appendingPathComponent(relativePath, isDirectory: false)
            .standardizedFileURL
            .resolvingSymlinksInPath()
        guard
            candidate.path.hasPrefix(rootURL.path + "/"),
            ["vrm", "vrma"].contains(candidate.pathExtension)
        else { return nil }

        var isDirectory: ObjCBool = false
        guard
            FileManager.default.fileExists(
                atPath: candidate.path,
                isDirectory: &isDirectory
            ),
            !isDirectory.boolValue,
            FileManager.default.isReadableFile(atPath: candidate.path)
        else { return nil }
        return candidate
    }
}

final class CharacterRuntimeAssetSchemeHandler: NSObject, WKURLSchemeHandler {
    private let resolver: CharacterRuntimeAssetResolver

    init(rootURL: URL) {
        resolver = CharacterRuntimeAssetResolver(rootURL: rootURL)
        super.init()
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard
            let requestURL = urlSchemeTask.request.url,
            let fileURL = resolver.fileURL(for: requestURL)
        else {
            urlSchemeTask.didFailWithError(Self.invalidAssetError)
            return
        }

        do {
            let data = try Data(contentsOf: fileURL, options: .mappedIfSafe)
            guard let response = HTTPURLResponse(
                url: requestURL,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Access-Control-Allow-Origin": "*",
                    "Cache-Control": "no-store",
                    "Content-Length": String(data.count),
                    "Content-Type": "model/gltf-binary",
                ]
            ) else {
                urlSchemeTask.didFailWithError(Self.unreadableAssetError)
                return
            }
            urlSchemeTask.didReceive(response)
            urlSchemeTask.didReceive(data)
            urlSchemeTask.didFinish()
        } catch {
            urlSchemeTask.didFailWithError(Self.unreadableAssetError)
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {}

    private static let invalidAssetError = NSError(
        domain: "DesktopPet.CharacterRuntimeAsset",
        code: 1,
        userInfo: [NSLocalizedDescriptionKey: "Invalid character asset request"]
    )

    private static let unreadableAssetError = NSError(
        domain: "DesktopPet.CharacterRuntimeAsset",
        code: 2,
        userInfo: [NSLocalizedDescriptionKey: "Character asset is unavailable"]
    )
}
