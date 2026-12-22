/// The tool's result for one exit (row 0), from what the run logged and what a new process found.
/// Nil: not measured.
///
/// `seenAtStart`: our client or tap was found when the run began; otherwise "gone" proves nothing.
/// `endedOtherwise`: the run ended for a reason that is no exit, such as a lost keyboard.
/// `stillThere`: the process, or a client or tap of it, is left.
public func exitResult(
    expected: Exit, fired: Exit?, endedOtherwise: Bool, seenAtStart: Bool, stillThere: Bool
) -> Bool? {
    guard seenAtStart, !endedOtherwise else { return nil }
    return fired == expected && !stillThere
}
