import Foundation

/// A closed set of published, unversioned browser dependencies used by embedded
/// pages. The app serves their local distributions, never an arbitrary URL or path.
public enum StoryTavernFrameLibrary {
    public static let host = "builtin"
    private static let prefix = StoryTavernBundleMount.scheme + "://" + host + "/v1/"
    private static let origins = ["https://testingcf.jsdelivr.net/", "https://cdn.jsdelivr.net/"]
    private static let aliases = [
        "npm/@fortawesome/fontawesome-free/css/all.min.css": "fontawesome.css",
        "npm/jquery/dist/jquery.min.js": "jquery.js",
        "npm/jquery-ui/dist/jquery-ui.min.js": "jquery-ui.js",
        "npm/jquery-ui/themes/base/theme.min.css": "jquery-ui.css",
        "npm/jquery-ui-touch-punch": "touch.js",
        "npm/vue/dist/vue.runtime.global.prod.min.js": "vue.js",
        "npm/vue-router/dist/vue-router.global.prod.min.js": "vue-router.js",
        "gh/N0VI028/JS-Slash-Runner/src/iframe/node_modules/log.js": "frame-console.js"
    ]
    public static let names = Set(aliases.values)

    /// Dynamic loaders assign script.src instead of including an HTML tag.
    /// The aliases use the same immutable manifest as the static projection.
    public static let scriptAddresses: [String: String] = {
        var result: [String: String] = [:]
        for origin in origins {
            for (path, name) in aliases where name.hasSuffix(".js") {
                result[origin + path] = prefix + name
            }
        }
        return result
    }()

    static func address(for reference: String, script: Bool) -> URL? {
        for cdn in origins {
            guard reference.hasPrefix(cdn) else { continue }
            let key = String(reference.dropFirst(cdn.count))
            guard let file = aliases[key], file.hasSuffix(script ? ".js" : ".css") else { return nil }
            return URL(string: prefix + file)
        }
        return nil
    }

    public static func name(for url: URL) -> String? {
        let file = url.lastPathComponent
        guard names.contains(file), url.absoluteString == prefix + file else { return nil }
        return file
    }
}
