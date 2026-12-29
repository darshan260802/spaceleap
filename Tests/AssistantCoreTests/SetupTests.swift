import Foundation
import Testing
@testable import AssistantCore

struct SetupTests {
    private let steps = SetupStep.all(canUpdate: true)

    /// Saved settings as the app reads them: a value that is missing or can't be read keeps its usual one.
    private func saved(_ json: String) throws -> SetupProgress {
        struct Settings: Decodable { var setup: SetupProgress? }
        return try JSONDecoder().decode(Settings.self, from: Data(json.utf8)).setup ?? SetupProgress()
    }

    @Test func isShownOnAFreshInstall() {
        #expect(SetupProgress().isDue && SetupProgress().start(in: steps) == .model)
    }

    @Test func isShownAfterUpdatingFromAVersionWithoutIt() throws {
        for json in [#"{"hasFinishedWelcome":true,"shortcut":"optionSpace"}"#, #"{"hasFinishedWelcome":false}"#] { #expect(try saved(json).isDue) }
    }

    @Test func staysAwayOnceFinishedOrSkipped() throws {
        var progress = SetupProgress()
        progress.reach(.memory)
        progress.end()
        #expect(!progress.isDue)
        let reopened = try JSONDecoder().decode(SetupProgress.self, from: JSONEncoder().encode(progress))
        #expect(reopened == progress && !reopened.isDue)
    }

    @Test func goesOnWhereItWasAfterQuitting() throws {
        var progress = SetupProgress()
        progress.reach(.permissions)
        let reopened = try JSONDecoder().decode(SetupProgress.self, from: JSONEncoder().encode(progress))
        #expect(reopened.isDue && reopened.start(in: steps) == .permissions)
    }

    @Test func startingAgainByHandBeginsAtTheTopAndNeverMakesItDue() {
        var progress = SetupProgress()
        progress.end()
        #expect(progress.start(in: steps) == .model)
        progress.reach(.talking)
        #expect(!progress.isDue && progress.step == nil && progress.start(in: steps) == .model)
    }

    @Test func aStepItDoesNotKnowIsNoReasonToComeBack() throws {
        #expect(try !saved(#"{"setup":{"isOver":true,"step":"holograms"}}"#).isDue)
        let unfinished = try saved(#"{"setup":{"isOver":false,"step":"holograms"}}"#)
        #expect(unfinished.isDue && unfinished.start(in: steps) == .model)
    }

    @Test func beginsWithModelVoiceAndMemoryAndEndsWithTheLastScreen() {
        #expect(steps.first == .model && steps.last == .done && steps.count == SetupStep.allCases.count)
        let voice: [SetupStep] = [.talking, .hearing, .people, .handsFree, .replies]
        #expect(Array(steps[1...5]) == voice && steps[6] == .memory)
    }

    @Test func leavesOutUpdatesWhereThereAreNone() {
        let fewer = SetupStep.all(canUpdate: false)
        #expect(!fewer.contains(.updates) && fewer.count == steps.count - 1)
        var progress = SetupProgress()
        progress.reach(.updates)
        #expect(progress.start(in: fewer) == .model)
    }
}
