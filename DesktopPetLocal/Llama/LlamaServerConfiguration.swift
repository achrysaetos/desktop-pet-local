import Foundation

struct LlamaServerConfiguration: Equatable, Sendable {
    var executableURL: URL
    var modelURL: URL
    var port: Int
    var contextLength: Int
    var host: String = "127.0.0.1"
    var gpuLayers: Int = 99
    var extraArguments: [String] = []

    var arguments: [String] {
        [
            "-m", modelURL.path,
            "--host", host,
            "--port", String(port),
            "-c", String(contextLength),
            "-ngl", String(gpuLayers),
            "--no-webui"
        ] + extraArguments
    }

    static func bundledExecutable(in bundle: Bundle = .main) -> URL? {
        bundle.url(forResource: "llama-server", withExtension: nil, subdirectory: "Llama")
    }
}
