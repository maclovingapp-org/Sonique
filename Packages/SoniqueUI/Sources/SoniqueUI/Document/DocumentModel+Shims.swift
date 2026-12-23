import AppKit
import SoniqueDSP
import SwiftUI
import SoniqueCore


public enum ImportKind: String, Sendable { case audio, labels, raw, sampleData, audacityProject }
