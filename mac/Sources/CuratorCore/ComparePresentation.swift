import Foundation

// M15c: how Compare (Survey) presents a moment. Presentation only: which frame is shown large, which chips are
// worth showing, and the plain-language reason. The choice itself stays in `SurveySession` and the engine.

/// The two ways Compare lays out a moment.
public enum CompareLayout: String, CaseIterable, Sendable {
    /// One frame large (the suggested best first), every frame in a strip below. The default.
    case large
    /// Every frame side by side at equal height (M14c).
    case sideBySide

    public var textKey: String { self == .large ? "compareLayoutLarge" : "compareLayoutSide" }
    public var symbol: String { self == .large ? "rectangle.split.1x2" : "rectangle.split.3x1" }
}

/// Only the chips that tell frames apart: a chip every frame has ("Sharp face" on all four) says nothing about
/// which one to keep, so it is dropped everywhere. One frame alone keeps its chips.
public func distinctChips(_ perFrame: [[SurveyChip]]) -> [[SurveyChip]] {
    guard perFrame.count > 1 else { return perFrame }
    let shared = perFrame.dropFirst().reduce(Set(perFrame[0])) { $0.intersection($1) }
    return perFrame.map { chips in chips.filter { !shared.contains($0) } }
}

/// The plain-language reason for the suggested frame. `knownCodes` are the engine's reason codes the app has words
/// for (`why_<code>`; codes without a translation are left out, never shown as "Other reason"); `distinct` are the
/// suggested frame's chips that the other frames do not all have.
public enum CompareReason: Equatable, Sendable {
    /// "Frame 3 is the best: sharpest frame, eyes open on all faces" (engine reason codes).
    case engine(frame: Int, codes: [String])
    /// "Frame 2 is the best: Eyes open" (the frame's own telling chips).
    case chips(frame: Int, chips: [SurveyChip])
    /// Nothing tells the frames apart: "The frames are very similar; frame 3 looks best overall."
    case similar(frame: Int)

    /// Engine codes that only say "the score was highest": no help to the owner on their own.
    public static let genericCodes: Set<String> = ["best overall look", "best balance of the criteria"]

    public static func make(frame: Int, knownCodes: [String], distinct: [SurveyChip]) -> CompareReason {
        let specific = knownCodes.filter { !genericCodes.contains($0) }
        if !specific.isEmpty { return .engine(frame: frame, codes: specific) }
        let positive = distinct.filter(\.positive)
        if !positive.isEmpty { return .chips(frame: frame, chips: positive) }
        return .similar(frame: frame)
    }
}
