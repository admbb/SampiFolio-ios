import Foundation
import SFModel

// MARK: - 工厂

/// Builds the default assistant implementation for the current build environment.
///
/// With the FoundationModels SDK (Xcode 17+) the real on-device implementation is used on
/// iPadOS 26+; older OS versions and older SDKs fall back to `UnsupportedLocalAssistantService`,
/// which always reports `.unsupportedSystem` and never crashes.
public enum SFLocalAssistantFactory {
    public static func makeDefault() -> LocalAssistantService {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            return SystemModelLocalAssistantService()
        }
        return UnsupportedLocalAssistantService()
        #else
        return UnsupportedLocalAssistantService()
        #endif
    }
}
