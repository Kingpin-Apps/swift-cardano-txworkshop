import Foundation

/// How much work reading one value against a blueprint may take. Types can
/// refer to themselves and data can be tried against several forms at every
/// level, so a hostile blueprint could otherwise recurse without end.
final class BlueprintBudget {
    /// How deep types and data are followed, and how deep a blueprint may nest.
    static let maxDepth = 128
    static let maxSteps = 100_000

    private var steps: Int
    private let start: Int

    init(steps: Int = BlueprintBudget.maxSteps) {
        self.steps = steps
        start = steps
    }

    var left: Int { steps }
    var spent: Int { start - steps }

    /// Accounts for looking at one value `depth` levels down.
    func take(_ count: Int = 1, depth: Int) throws(BlueprintError) {
        guard depth < Self.maxDepth, steps >= count else {
            // Nothing after this is worth trying either.
            if depth < Self.maxDepth { steps = 0 }
            throw .tooComplex
        }
        steps -= count
    }
}
