import Foundation

/// Noughts and crosses on a drawn 3x3 board. The user is X. Played here rather than by the model, so moves are instant
/// and the rules are always right.
public enum Noughts {
    private static let lines = [[1, 2, 3], [4, 5, 6], [7, 8, 9], [1, 4, 7], [2, 5, 8], [3, 6, 9], [1, 5, 9], [3, 5, 7]]
    private static let numbers = ["one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9]

    /// The user's move and the reply to it, if the words clearly name an empty square of a board that is up.
    public static func plan(for request: String, on drawings: [Drawing]) -> LocalPlan? {
        guard let board = drawings.last(where: { $0.columns == 3 && $0.rows == 3 }), board.cells.values.allSatisfy({ ["X", "O"].contains($0.uppercased()) }) else { return nil }
        let words = Instant.normal(request).split(separator: " ").map(String.init)
        if ["again", "play again", "new game", "one more", "another game", "another round", "restart", "start again", "start over", "rematch"].contains(words.joined(separator: " ")) {
            return LocalPlan(steps: [Step("erase \(board.id)"), Step("grid 3x3")], summary: "You’re X. Where do you want it?")
        }
        var cells = board.cells.mapValues { $0.uppercased() }
        guard winner(cells) == nil, cells.count < 9, let square = square(in: words) else { return nil }
        if let taken = cells[square] { return LocalPlan(steps: [], summary: "\(taken) is already there. Pick another square.") }

        cells[square] = "X"
        var steps = [Step("write \(board.id).\(square) \"X\"")]
        if winner(cells) == "X" { return LocalPlan(steps: steps, summary: "You win! Say “again” for another game.") }
        guard cells.count < 9, let mine = best(cells) else { return LocalPlan(steps: steps, summary: "It’s a draw. Say “again” for another game.") }
        cells[mine] = "O"
        steps.append(Step("write \(board.id).\(mine) \"O\""))
        let summary = winner(cells) == "O" ? "I win this one. Say “again” for another game." : cells.count == 9 ? "It’s a draw. Say “again” for another game." : "Your turn."
        return LocalPlan(steps: steps, summary: summary)
    }

    /// Words such as "X in the top left", "put it in the centre" or "square 7". Anything longer is left to the model.
    static func square(in words: [String]) -> Int? {
        let filler: Set<String> = ["x", "ex", "put", "place", "draw", "write", "mark", "it", "my", "an", "a", "in", "on", "at", "the", "to", "of", "one", "square", "box", "cell", "spot", "position", "number",
                                   "corner", "side", "row", "column", "and", "go", "cross", "i", "want", "i'll", "take", "for", "me", "there", "place", "edge", "board", "play", "choose", "pick", "please"]
        var row: Int?, column: Int?, isMiddle = false, number: Int?
        for word in words {
            switch word {
            case "top", "upper", "above", "first": row = 0
            case "bottom", "lower", "down", "last": row = 2
            case "left": column = 0
            case "right": column = 2
            case "middle", "center", "centre", "mid": isMiddle = true
            default:
                if let found = Int(word) ?? (word == "one" ? nil : numbers[word]) { guard number == nil else { return nil }; number = found }
                else if !filler.contains(word) { return nil }
            }
        }
        if let number { return row == nil && column == nil && !isMiddle && (1...9).contains(number) ? number : nil }
        guard isMiddle || (row != nil && column != nil) else { return nil }
        return (row ?? 1) * 3 + (column ?? 1) + 1
    }

    static func winner(_ cells: [Int: String]) -> String? {
        for line in lines { if let mark = cells[line[0]], line.allSatisfy({ cells[$0] == mark }) { return mark } }
        return nil
    }

    /// Looks through every way the game can go. There are few enough for that.
    static func best(_ cells: [Int: String]) -> Int? {
        let empty = [5, 1, 3, 7, 9, 2, 4, 6, 8].filter { cells[$0] == nil }
        if cells.count == 1 { return empty.first }
        return empty.map { square -> (Int, Int) in
            var next = cells
            next[square] = "O"
            return (square, worth(next, isMine: false, depth: 1))
        }.max { $0.1 < $1.1 }?.0
    }

    private static func worth(_ cells: [Int: String], isMine: Bool, depth: Int) -> Int {
        if let winner = winner(cells) { return winner == "O" ? 20 - depth : depth - 20 }
        let empty = (1...9).filter { cells[$0] == nil }
        if empty.isEmpty { return 0 }
        let results = empty.map { square -> Int in
            var next = cells
            next[square] = isMine ? "O" : "X"
            return worth(next, isMine: !isMine, depth: depth + 1)
        }
        return isMine ? results.max()! : results.min()!
    }
}
