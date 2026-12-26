// coverage:ignore-file
//
//  DebugWeb.swift
//
//  Made-up media and page responses for the debug windows.
//

#if DEBUG
    import Foundation

    nonisolated enum DebugWeb {
        static func answer(_ url: URL) async throws -> RemoteMediaFetchResult? {
            guard url.absoluteString.contains("debug-screens") else {
                // The debug windows never go online. The tests of the real thing do their own.
                if AppLaunchConfiguration.isDebugScreens { throw URLError(.cannotConnectToHost) }
                return nil
            }
            let data: Data
            let type: String
            if url.host == "pictures.invalid", url.path.hasPrefix("/debug-screens/"),
                let scene = DebugPictures.Scene(rawValue: url.deletingPathExtension().lastPathComponent)
            {
                data = DebugPictures.jpeg(scene, width: 480, height: 360)
                type = "image/jpeg"
            } else if url.absoluteString == "https://walks.invalid/debug-screens/lake" {
                data = Data(
                    """
                    <head><title>Walking around the lake</title>
                    <meta property="og:image" content="https://walks.invalid/debug-screens/lake.jpg"></head>
                    """.utf8)
                type = "text/html"
            } else if url.absoluteString == "https://walks.invalid/debug-screens/lake.jpg" {
                try await hold()
            } else if url.host == "api.giphy.com", url.path == "/v1/gifs/search" {
                let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                guard items.contains(where: { $0.name == "api_key" && $0.value == "debug-screens" }) else { return nil }
                let words = items.first { $0.name == "q" }?.value
                if words == "slow" { try await hold() }
                if words == "broken" { throw URLError(.cannotConnectToHost) }
                var results: [[String: Any]] = []
                if words != "nothing" {
                    for (index, scene) in DebugPictures.Scene.allCases.enumerated() {
                        let name = scene.rawValue
                        let id = words == "weather" && index < 3 ? ["waiting", "failed", "unsupported"][index] : name
                        let image = [
                            "width": "240", "height": "160", "size": "120000",
                            "url": "https://media.giphy.com/media/debug-screens/\(id).gif",
                        ]
                        results.append(["id": id, "title": name.capitalized, "images": ["original": image]])
                    }
                }
                data = try JSONSerialization.data(withJSONObject: ["data": results])
                type = "application/json"
            } else if url.host == "media.giphy.com", url.path.hasPrefix("/media/debug-screens/") {
                let name = url.deletingPathExtension().lastPathComponent
                if name == "waiting" { try await hold() }
                if name == "unsupported" {
                    data = Data("GIF89a".utf8)
                } else if let scene = DebugPictures.Scene(rawValue: name) {
                    data = DebugPictures.gif(scene, width: 240, height: 160)
                } else {
                    throw URLError(.cannotConnectToHost)
                }
                type = "image/gif"
            } else {
                return nil
            }
            return RemoteMediaFetchResult(
                url: url, body: data,
                head: RemoteMediaHTTPResponseHead(
                    statusCode: 200, minorVersion: 1, fields: [.init(name: "content-type", value: type)]))
        }

        private static func hold() async throws -> Never {
            while true { try await Task.sleep(for: .seconds(60)) }
        }
    }
#endif
