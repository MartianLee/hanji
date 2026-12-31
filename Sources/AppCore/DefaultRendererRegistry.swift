import Foundation
import ExtensionSDK

public final class DefaultRendererRegistry: RendererRegistry {
    private var byLanguage: [String: CodeBlockRenderer] = [:]
    public init() {}

    public func register(_ renderer: CodeBlockRenderer) {
        let key = renderer.language.lowercased()
        guard !key.isEmpty, byLanguage[key] == nil else { return }
        byLanguage[key] = renderer
        NotificationCenter.default.post(name: .hanjiWidgetDidResize, object: self)
    }

    func remove(_ languages: Set<String>) {
        guard !languages.isEmpty else { return }
        for language in languages { byLanguage.removeValue(forKey: language) }
        NotificationCenter.default.post(name: .hanjiWidgetDidResize, object: self)
    }

    public func renderer(for language: String) -> CodeBlockRenderer? { byLanguage[language.lowercased()] }
}
