import Testing

/// `#expect` can't capture mutating calls; this evaluates the condition first and still reports the call site.
func check(_ condition: Bool, _ comment: Comment? = nil, sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(condition, comment, sourceLocation: sourceLocation)
}
