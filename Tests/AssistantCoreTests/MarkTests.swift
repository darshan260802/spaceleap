import CoreGraphics
import Testing
@testable import AssistantCore

@Suite struct MarkTests {
    let screen = CGRect(x: 0, y: 0, width: 1440, height: 900), label = CGSize(width: 110, height: 36)

    @Test(arguments: [CGPoint(x: 700, y: 450), CGPoint(x: 6, y: 6), CGPoint(x: 1434, y: 6), CGPoint(x: 6, y: 894), CGPoint(x: 1434, y: 894), CGPoint(x: 720, y: 890)])
    func labelsStayOnScreenAndOffTheTarget(_ at: CGPoint) {
        let target = CGRect(x: at.x - 30, y: at.y - 12, width: 60, height: 24).intersection(screen)
        let layout = MarkLayout.place(label: label, at: target, in: screen)
        #expect(screen.contains(layout.label))
        #expect(!layout.label.intersects(target))
        // The arrow ends just outside the target, and starts on the label's side.
        #expect(!target.contains(layout.end) && target.insetBy(dx: -12, dy: -12).contains(layout.end))
        #expect(!target.insetBy(dx: -12, dy: -12).contains(layout.start))
    }

    @Test func labelsAvoidWhatIsInTheWay() {
        let target = CGRect(x: 700, y: 440, width: 60, height: 24), first = MarkLayout.place(label: label, at: target, in: screen)
        #expect(!MarkLayout.place(label: label, at: target, in: screen, avoiding: [first.label]).label.intersects(first.label))
    }

    @Test func labelsForCirclesSitClose() {
        let target = CGRect(x: 700, y: 440, width: 60, height: 24), close = MarkLayout.place(label: label, at: target, in: screen, reach: MarkLayout.besideReach)
        #expect(!close.label.intersects(target) && abs(close.label.minY - target.maxY) < 16)
    }

    @Test func aTargetFillingTheScreenStillWorks() {
        let layout = MarkLayout.place(label: label, at: screen, in: screen)
        #expect(screen.contains(layout.label) && layout.end.x.isFinite && layout.bend.y.isFinite)
    }

    @Test(arguments: [("Where is the export button?", "point e0 \"This one\"", "export button"), ("circle the logo", "circle e0 \"This one\"", "logo"),
                      ("which one is save", "point e0 \"This one\"", "save"), ("Highlight the total.", "box e0 \"This one\"", "total")])
    func askingWhereDraws(_ request: String, _ line: String, _ name: String) throws {
        let plan = try #require(Instant.plan(for: request, app: { _ in nil }))
        #expect(plan.steps == [Step(line, target: .named(name))])
    }

    @Test func theFirstLimitsFitTheMeasurements() {
        #expect(SpeakerCheck.judge(likeness: 0.6, seconds: 2) == .sure)
        #expect(SpeakerCheck.judge(likeness: 0.5, seconds: 2) == .user)
        #expect(SpeakerCheck.judge(likeness: 0.1, seconds: 2) == .stranger)
        // Too short to tell, so it passes but never counts as sure.
        #expect(SpeakerCheck.judge(likeness: -0.5, seconds: 0.3) == .unclear)
        #expect(SpeakerCheck.judge(likeness: 0.9, seconds: 0.6) == .user)
        #expect(stride(from: 0.6, to: 6, by: 0.1).map(SpeakerCheck.limit).adjacentPairsRise)
    }

    @Test func aStrangersPhraseCanBeTakenOut() {
        var book = PhraseBook()
        book.update("Open Notes.", isFinal: true, phrase: 1)
        book.update("and buy milk", isFinal: false, phrase: 2)
        #expect(book.text == "Open Notes and buy milk" && book.words(of: 2) == "and buy milk")
        book.remove(2)
        book.update("And write hello.", isFinal: true, phrase: 3)
        #expect(book.take() == "Open Notes and write hello." && book.text.isEmpty)
    }
}

private extension Array where Element == Double {
    var adjacentPairsRise: Bool { zip(self, dropFirst()).allSatisfy { $0 <= $1 } }
}
