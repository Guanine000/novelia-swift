import Foundation

/// Why a chapter was not laid out. Layout refuses a chapter with no body, and one whose
/// CSS frontend, injected for evaluation, reports declarations it could not map: what
/// admission reports (`BrowserLayoutCapabilityReport.unsupportedFeatures`) is laid out
/// with less than its CSS asks, every character kept.
public enum BrowserLayoutFailure: Error {
    case emptyBody
    /// An injected CSS frontend reported gaps; the package's own frontend reports none.
    case unsupportedFrontendCapabilities
    /// No longer thrown: a ruby the layout cannot set is laid out inline.
    case unsupportedRubySubset
    /// No longer thrown: a text-indent outside the subset indents nothing.
    case unsupportedTextIndentSubset
}
