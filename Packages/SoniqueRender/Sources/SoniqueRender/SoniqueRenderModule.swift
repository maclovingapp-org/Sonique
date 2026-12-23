import Foundation
import os

/// Module marker for SoniqueRender.
public enum SoniqueRenderModule {
    public static let name = "SoniqueRender"
}

/// Shared logging and signposting for the render module.
enum RenderLog {
    static let logger = Logger(subsystem: "com.macloving.sonique", category: "Render")
    static let signposter = OSSignposter(subsystem: "com.macloving.sonique", category: "Render")
}
