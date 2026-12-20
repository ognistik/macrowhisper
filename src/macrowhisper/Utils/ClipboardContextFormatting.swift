/// Formats eligible text in capture order, including a single stacked item.
func formatClipboardContextStack(_ candidates: [String]) -> String {
    candidates.enumerated().map { index, content in
        let tagNumber = index + 1
        return "<clipboard-context-\(tagNumber)>\n\(content)\n</clipboard-context-\(tagNumber)>"
    }.joined(separator: "\n\n")
}

/// Stacked values are already numbered by the monitor. A non-stacked
/// value is always raw text, regardless of the source or recording timing.
func formatSelectedClipboardContext(_ value: String, stacking: Bool, contextMarkers: Bool) -> String {
    guard contextMarkers, !stacking, !value.isEmpty else { return value }
    return formatClipboardContextStack([value])
}
