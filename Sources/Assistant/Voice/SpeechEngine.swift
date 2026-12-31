import AVFoundation
import AssistantCore
import os
import Speech

/// What was said up to a pause long enough to act on.
struct SpokenWords: Sendable {
    /// Empty when nothing was understood.
    var text: String
    /// The whole request so far, read again in one piece. Only when these words may belong to an earlier request.
    var whole: String?
    /// The moment the speaker went quiet.
    var quietSince: ContinuousClock.Instant
    var verdict: SpeakerCheck.Verdict
    /// How much the speaker sounded finished rather than thinking, 0 to 1. Nil when it couldn't be told.
    var finished: Double?
    /// Only a thinking sound such as "umm", so more is probably on its way.
    var isHesitation = false
    /// Might be the user, but sounded too little like them to act on by itself.
    var isDoubtful = false
    /// Some of it was said close to the microphone, louder than everything around.
    var isClose = false
}

enum SpeechSignal: Sendable {
    case began
    /// Everything heard so far in this turn.
    case words(String)
    case turn(SpokenWords)
    /// Whose voice the phrase being said sounds like, about a second at a time.
    case voice(SpeakerCheck.Verdict)
    /// Somebody speaks close to the microphone, and it is the user as far as that can be told: true from the first word, and again while it goes on.
    /// False when more of the voice shows that it was somebody else.
    case close(Bool)
    /// Whoever is speaking now isn't the user, so nobody has to wait for them.
    case other
    case failed(String)
}

/// Turns audio into requests, on this Mac. Each phrase is read by the downloaded model when it is in use and ready, and
/// otherwise by Apple's recogniser.
actor SpeechEngine {
    private static let pause = 0.28
    /// Quiet this long starts the final reading. If speech resumes, that reading is dropped.
    private static let settling = 0.09

    private let locale: Locale
    private let vocabulary: [String]
    private let usesModel: Bool
    /// What it is called, which people say along with "stop".
    private let names: [String]
    /// Another language for names, and how to put its reading into the English one.
    private let second: Locale?
    private let mix: @Sendable (String, String) async -> String
    private let continues: @Sendable () async -> Bool
    private let onSignal: @Sendable (SpeechSignal) -> Void

    private var setup: ApplePhrase.Setup?
    /// Nil when it can't be used. Loudness then decides what is speech.
    private var detector: SpeechDetector?
    private var gate = SpeechGate(pause: SpeechEngine.pause)
    private var loudness = VoiceGate(pause: SpeechEngine.pause)
    private var isOpen = false
    private var turn = PhraseBook()
    private let voice: VoiceGuard?
    /// Whether other people's words are left out, or only reported as theirs.
    private let dropsStrangers: Bool
    /// The spoken parts of the current phrase, for telling who is speaking.
    private var sound: [Float] = []
    /// The current phrase from its very start, and where in it somebody speaks.
    private var recording: [Int16] = []
    private var spoken: [Int] = []
    /// A phrase in which somebody else is speaking right now, so its words aren't shown.
    private var muted = 0
    /// The user has spoken in the current phrase.
    private var hasUser = false
    /// How much speech there was when it was last checked who is speaking.
    private var checkedAt = 0
    /// The same for telling early on that it is the user, who may be talking over a reply.
    private var matchedAt = 0
    /// Tells close speech from the room, and the close speech itself with what its voice was taken for.
    private var foreground = Foreground()
    private var near: [Float] = []
    private var early = EarlyVoice()
    private var lookedAt = 0.0
    /// The best it did, for the log.
    private var closest = -1.0
    private static let log = Logger(subsystem: "app.spaceleap", category: "voice")
    /// The phrase being said has close speech in it.
    private var hasClose = false
    /// Somebody else was speaking when the last phrase was cut off, and most likely still is.
    private var isOthersTurn = false
    /// A finished request that waits, because somebody went on speaking.
    private var held: SpokenWords?
    /// How sure it is that the user said all of this request.
    private var certainty = SpeakerCheck.Verdict.sure
    private var pending: [Int16] = []
    /// Phrases that have ended but haven't been passed on yet.
    private var unfinished = 0
    /// The user let go of the talk key, so there is nothing more to wait for.
    private var isFlushed = false
    /// The start of a word is too quiet to notice, so a little earlier audio is kept.
    private var lead: [Int16] = []
    /// The audio of the request so far, to read it in one piece when the speaker carries on after a pause.
    private var carried: [Int16] = []
    /// False when a part of the request is missing from `carried`, such as one Apple's recogniser heard.
    private var carriesAll = false
    private var current: (any PhraseReader)?
    /// Prepared ahead of time, so the first word of a phrase never waits.
    private var spare: Task<ApplePhrase, any Error>?
    private var phrase = 0
    /// Words of phrases up to this one no longer count.
    private var forgotten = 0
    private var secondReader: SecondReader?
    /// What the second reader heard of the request so far, along with `carried`.
    private var carriedSecond = ""
    /// Seconds of actual speech in the current phrase.
    private var spokenFor = 0.0
    /// The last seconds of the request, for hearing from the tone whether it is over.
    private var tone: [Float] = []
    private let turns: TurnDetector?
    /// Samples heard since the start.
    private var fed = 0
    private var began: Int?
    /// The sample at which the words now being said began, or the last ones if nobody is speaking.
    private(set) var turnStart = 0
    /// Whether a phrase waits for a model that is still being loaded.
    private let waitsForModel: Bool

    /// `continues` tells whether words said now would still belong to the request before them.
    init(locale: Locale, vocabulary: [String], names: [String] = [], voice: VoiceGuard? = nil, dropsStrangers: Bool = true, turns: TurnDetector? = nil, usesModel: Bool = false, waitsForModel: Bool = true, second: Locale? = nil,
         mix: @escaping @Sendable (String, String) async -> String = { first, _ in first },
         continues: @escaping @Sendable () async -> Bool = { false }, onSignal: @escaping @Sendable (SpeechSignal) -> Void) {
        self.locale = locale
        self.vocabulary = vocabulary
        self.names = names
        self.voice = voice
        self.dropsStrangers = dropsStrangers
        self.turns = turns
        self.usesModel = usesModel
        self.waitsForModel = waitsForModel
        self.second = second
        self.mix = mix
        self.continues = continues
        self.onSignal = onSignal
    }

    static func languages() async -> [Locale] {
        await SpeechTranscriber.supportedLocales.sorted { name(of: $0) < name(of: $1) }
    }

    static func name(of locale: Locale) -> String {
        Locale.current.localizedString(forIdentifier: locale.identifier) ?? locale.identifier
    }

    /// Returns the sample rate audio must arrive in. `onDownload` runs if the language has to be fetched first.
    func start(onDownload: @Sendable () async -> Void) async throws -> Double {
        guard let setup = try await ApplePhrase.setup(for: locale, names: vocabulary, onDownload: onDownload) else {
            throw CommandError("This Mac can't recognise that language. Choose another in Settings.")
        }
        self.setup = setup
        if let second { Task { await addSecond(second) } }
        let format = setup.format
        if format.sampleRate == SpeechDetector.rate { detector = SpeechDetector() }
        prepareSpare()
        _ = try await spare?.value
        return format.sampleRate
    }

    func stop() {
        setup = nil
        detector = nil
        phrase += 1
        current?.cancel()
        current = nil
        let unused = spare
        spare = nil
        let second = secondReader
        secondReader = nil
        Task {
            try? await unused?.value.cancel()
            await second?.stop()
        }
    }

    /// Joins in when it is ready. Its language may have to be fetched first, and listening doesn't wait for that.
    private func addSecond(_ locale: Locale) async {
        guard let found = try? await ApplePhrase.setup(for: locale), found.format.sampleRate == setup?.format.sampleRate else { return }
        let reader = SecondReader(found)
        await reader.prepare()
        if setup != nil { secondReader = reader } else { await reader.stop() }
    }

    /// Forgets what was heard and stays ready, so the next time it can listen at once.
    func rest() {
        phrase += 1
        forgotten = phrase
        current?.cancel()
        current = nil
        isOpen = false
        gate = SpeechGate(pause: Self.pause)
        loudness = VoiceGate(pause: Self.pause)
        turn = PhraseBook()
        pending = []
        lead = []
        sound = []
        recording = []
        spoken = []
        muted = 0
        held = nil
        isOthersTurn = false
        carried = []
        carriesAll = false
        carriedSecond = ""
        tone = []
        certainty = .sure
        isFlushed = false
    }

    /// Ends what is being said now, without waiting for quiet. False when there is nothing left to come.
    func flush() async -> Bool {
        isFlushed = true
        if isOpen {
            isOpen = false
            gate = SpeechGate(pause: Self.pause)
            loudness = VoiceGate(pause: Self.pause)
            finishPhrase(await secondReader?.end(phrase))
        }
        return unfinished > 0
    }

    private var onWords: PhraseReader.OnWords {
        { [weak self] words, isFinal, id in await self?.heard(words, isFinal: isFinal, phrase: id) }
    }

    private func prepareSpare() {
        guard let setup else { return }
        let onWords = onWords
        spare = Task { try await ApplePhrase(setup, onWords: onWords) }
    }

    /// The downloaded model for this phrase, or Apple's recogniser while that isn't ready.
    private func reader(for id: Int) async throws -> (any PhraseReader)? {
        if usesModel, setup?.format.sampleRate == 16_000, await waitsForModel ? Transcriber.shared.isComing : Transcriber.shared.isReady { return ModelPhrase(phrase: id, onWords: onWords) }
        let ready = spare
        prepareSpare()
        let apple = try await ready?.value
        apple?.phrase.withLock { $0 = id }
        return apple
    }

    // MARK: Audio in

    func feed(_ samples: [Int16]) async {
        guard let rate = setup?.format.sampleRate else { return }
        pending += samples
        // Waiting for a recogniser lets more audio in, so always work from the front of what is pending.
        while setup != nil {
            let size = detector == nil ? Int(rate * 0.02) : SpeechDetector.frame
            guard pending.count >= size else { return }
            let next = Array(pending.prefix(size))
            pending.removeFirst(size)
            await step(next, rate)
        }
    }

    private func step(_ samples: [Int16], _ rate: Double) async {
        let heard = ModelPhrase.sound(samples), seconds = Double(samples.count) / rate
        let (event, isSpeech, quietFor) = judge(heard, seconds)
        fed += samples.count
        listenClosely(heard, isSpeech, seconds)
        if event == .began {
            if began == nil {
                turnStart = fed - samples.count - lead.count
                began = turnStart
            }
            isOpen = true
            hasClose = false
            isFlushed = false
            phrase += 1
            // After a cut the other person usually goes on. Nobody is told until it turns out to be the user.
            if isOthersTurn { muted = phrase } else { onSignal(.began) }
            isOthersTurn = false
            if turns != nil {
                if !(await continues()) { tone = [] }
                tone += ModelPhrase.sound(lead)
            }
            do { current = try await reader(for: phrase) }
            catch { onSignal(.failed(error.localizedDescription)) }
            await secondReader?.begin(phrase)
            await current?.send(lead, isSpeech: true)
            await secondReader?.send(lead)
            recording = lead
            spoken = []
            hasUser = false
            checkedAt = 0
            matchedAt = 0
            lead = []
            sound = []
            // The gate opened on the two frames before this one counted.
            spokenFor = 0.03
        }
        if voice != nil, isOpen {
            if isSpeech {
                spoken.append(recording.count)
                sound += heard
            }
            recording += samples
            if isSpeech, dropsStrangers {
                followSpeaker()
                matchSpeaker()
            }
        }
        if isOpen {
            if isSpeech { spokenFor += seconds }
            if turns != nil {
                tone += heard
                if tone.count > TurnDetector.span + 16_000 { tone.removeFirst(tone.count - TurnDetector.span) }
            }
            await current?.send(samples, isSpeech: quietFor == 0)
            await secondReader?.send(samples)
            if quietFor >= Self.settling { await current?.settle() }
        } else {
            lead += samples
            let keep = Int(rate * 0.45)
            if lead.count > keep { lead.removeFirst(lead.count - keep) }
        }
        // The user has stopped and somebody else goes on. The request is over, however long the other person talks.
        let isCut = event != .ended && isOpen && hasUser && muted == phrase
        if isCut {
            gate = SpeechGate(pause: Self.pause)
            loudness = VoiceGate(pause: Self.pause)
            isOthersTurn = true
        }
        if event == .ended || isCut {
            isOpen = false
            if event == .ended { isOthersTurn = false }
            finishPhrase(await secondReader?.end(phrase), isCut: isCut)
        }
    }

    /// Looks for the user in the first moments of close speech, for a reply that has to go silent when they talk. Unlike everything else here it
    /// doesn't wait for a phrase or for words.
    private func listenClosely(_ heard: [Float], _ isSpeech: Bool, _ seconds: Double) {
        guard dropsStrangers else { return }
        let level = Double((heard.reduce(0) { $0 + $1 * $1 } / Float(max(heard.count, 1))).squareRoot())
        let isClose = foreground.hear(level: level, isSpeech: isSpeech, seconds: seconds)
        if foreground.voiced == 0, lookedAt > 0 || !near.isEmpty {
            // Numbers only. They tell a deaf microphone from a voice that wasn't close enough to the user's.
            if voice != nil, lookedAt >= 0.4 { Self.log.notice("Close speech for \(self.lookedAt, format: .fixed(precision: 1)) s, user: \(self.early.isUser), best match \(self.closest, format: .fixed(precision: 2)) above the limit") }
            (near, early, lookedAt, closest) = ([], EarlyVoice(), 0, -1)
        }
        guard isClose else {
            // Said, and nothing after it for a tenth of a second.
            guard lookedAt > 0, foreground.quiet >= 0.1, foreground.quiet - seconds < 0.1, let voice, let (likeness, limit) = voice.compareShort(near) else { return }
            if early.ended(likeness: likeness, limit: limit, seconds: foreground.voiced) == .user { onSignal(.close(true)) }
            return
        }
        near += heard
        let window = Int(VoicePieces.window * VoicePrint.rate)
        if near.count > window { near.removeFirst(near.count - window) }
        guard foreground.voiced >= EarlyVoice.first, lookedAt == 0 || foreground.voiced - lookedAt >= EarlyVoice.step else { return }
        lookedAt = foreground.voiced
        hasClose = true
        // Without a learned voice, whoever is close may be the user. The words then decide.
        guard let voice else { return onSignal(.close(true)) }
        guard let (likeness, limit) = voice.compareShort(near) else { return }
        closest = max(closest, likeness - limit)
        switch early.look(likeness: likeness, limit: limit, seconds: foreground.voiced) {
        case .undecided: break
        case .user: onSignal(.close(true))
        case .other: onSignal(.close(false))
        }
    }

    /// Checks every 0.7 seconds of speech who is talking, so that others neither show up on the bar nor keep the user waiting.
    private func followSpeaker() {
        let span = Int(VoicePieces.window * VoicePrint.rate) - 1600
        guard sound.count >= span, sound.count - checkedAt >= Int(0.7 * VoicePrint.rate) || checkedAt == 0, let voice else { return }
        checkedAt = sound.count
        guard let (likeness, limit) = voice.compare(Array(sound.suffix(span))) else { return }
        switch VoicePieces.owner(likeness: likeness, limit: limit) {
        case .user:
            hasUser = true
            if muted == phrase {
                muted = 0
                onSignal(.began)
            }
        case .doubtful: break
        case .other:
            guard muted != phrase else { return }
            muted = phrase
            // Their words go from the bar, the user's stay.
            if !hasUser { onSignal(.words(Self.presentable(turn.text(except: phrase)))) }
            onSignal(.other)
            passOn()
        }
    }

    /// Says whose voice it is from 0.8 seconds of speech on, long before the phrase is over. Only the last moments count, since a phrase may begin
    /// with the reply being read or with somebody else.
    private func matchSpeaker() {
        let first = Int(0.8 * VoicePrint.rate), next = Int(0.4 * VoicePrint.rate)
        guard sound.count >= first, matchedAt == 0 || sound.count - matchedAt >= next, let voice else { return }
        matchedAt = sound.count
        onSignal(.voice(voice.judge(Array(sound.suffix(Int(VoicePieces.window * VoicePrint.rate))))))
    }

    /// A request that was finished before somebody else began to speak doesn't wait for them.
    private func passOn() {
        guard let words = held, muted == phrase else { return }
        held = nil
        _ = turn.take(except: phrase)
        onSignal(.turn(words))
        certainty = .sure
    }

    private func judge(_ heard: [Float], _ seconds: Double) -> (event: VoiceGate.Event?, isSpeech: Bool, quietFor: Double) {
        if let detector {
            if let probability = detector.listen(heard) {
                let event = gate.hear(probability: probability, seconds: seconds)
                return (event, SpeechGate.isSpeech(probability), gate.quietFor)
            }
            // It stopped working. End what is open and go on by loudness.
            self.detector = nil
            if isOpen { return (.ended, false, Self.pause) }
        }
        let level = Double((heard.reduce(0) { $0 + $1 * $1 } / Float(heard.count)).squareRoot())
        let event = loudness.hear(level: level, seconds: seconds)
        let isSpeech = level > loudness.quietLevel
        return (event, isSpeech, isSpeech ? 0 : 0.02)
    }

    // MARK: Words out

    private func heard(_ words: String, isFinal: Bool, phrase id: Int) {
        guard setup != nil else { return }
        // A late result from the last phrase must not overwrite what is being said now.
        guard isFinal || id == phrase, id > forgotten else { return }
        turn.update(words, isFinal: isFinal, phrase: id)
        if id != muted { onSignal(.words(Self.presentable(turn.text))) }
    }

    private static func presentable(_ text: String) -> String { SpokenTidy.wantsExactWords(text) ? text : SpokenTidy.tidy(text) }

    private func finishPhrase(_ other: Task<String, Never>?, isCut: Bool = false) {
        guard let finished = current else { return }
        current = nil
        let id = phrase, quietSince = ContinuousClock.now - .seconds(Self.pause), hasClose = hasClose, recording = recording, spoken = spoken, frame = detector == nil ? 320 : SpeechDetector.frame
        // A click or a cough. Small models make up words for those.
        let isTooShort = detector != nil && spokenFor < 0.12
        sound = []
        self.recording = []
        self.spoken = []
        let isHesitation = spokenFor > 0.15 && !isFlushed
        // On its own, next to the reading of the words, so it adds no wait.
        let sounded = Task.detached(priority: .userInitiated) { [turns, tone] in turns?.finished(tone) }
        unfinished += 1
        Task {
            defer { unfinished -= 1 }
            await finish(finished, id)
            if isTooShort { turn.remove(id) }
            let sorted = await Task.detached(priority: .userInitiated) { [voice, dropsStrangers] in
                let sound = ModelPhrase.sound(recording)
                if dropsStrangers { return voice?.sort(sound, spoken: spoken, frame: frame, endsWithOther: isCut) }
                return voice.map { .init(verdict: $0.judge(spoken.prefix(80_000 / frame).flatMap { sound[$0..<min($0 + frame, sound.count)] })) }
            }.value ?? .init(verdict: .sure)
            let verdict = sorted.verdict
            let isStop = VoiceIntent.isStop(turn.words(of: id), names: self.names)
            // "Stop" waits for nothing: no second reading, no pause in which more might come, and no other phrase, since people shout it several times.
            // Whose voice it is goes along with it, and whether that counts is decided by `Stopping`.
            if isStop, turn.text(before: id).isEmpty, setup != nil {
                let words = SpokenWords(text: Self.presentable(turn.words(of: id)), quietSince: quietSince, verdict: verdict, isDoubtful: sorted.isDoubtful, isClose: hasClose)
                turn.remove(id)
                if id == phrase { (held, began) = (nil, nil) }
                return onSignal(.turn(words))
            }
            var own: [Int16]?, doubted = ""
            if dropsStrangers {
                if sorted.isDoubtful { doubted = turn.words(of: id) }
                // Doubtful words still count when they go on with something the user has begun.
                if verdict == .stranger, !sorted.isDoubtful || turn.text(except: id).isEmpty { turn.remove(id) }
                else if verdict == .stranger { certainty = .unclear }
                if !isStop, let kept = sorted.kept {
                    let audio = Self.join(kept, of: recording)
                    own = audio
                    if let words = await reread(audio, by: finished) { words.isEmpty ? turn.remove(id) : turn.replace(words, phrase: id) }
                }
            }
            if verdict == .stranger, !dropsStrangers { certainty = .stranger }
            if (verdict == .unclear && certainty != .stranger) || (verdict == .user && certainty == .sure) { certainty = verdict }
            var names = ""
            if !isStop, own == nil, let other {
                names = await other.value
                let words = turn.words(of: id)
                if !names.isEmpty, !words.isEmpty { turn.replace(await mix(words, names), phrase: id) }
            }
            let joins = await continues()
            let whole = isStop ? nil : await wholeRequest(with: finished, id, joins: joins, names: names, own: own)
            // Speech that resumed in the meantime joins the same request.
            guard setup != nil else { return }
            let ended = await sounded.value
            // Kept in case whoever speaks next turns out to be somebody else.
            func words(_ text: String) -> SpokenWords {
                SpokenWords(text: !joins && whole != nil ? whole! : text, whole: joins ? whole : nil, quietSince: quietSince,
                            verdict: text.isEmpty && verdict == .stranger ? .stranger : certainty,
                            finished: ended, isHesitation: text.isEmpty && isHesitation && verdict != .stranger, isClose: hasClose)
            }
            func hold() {
                let text = Self.presentable(turn.text(except: phrase))
                guard !text.isEmpty else { return }
                held = words(text)
                passOn()
            }
            guard id == phrase else { return hold() }
            let patience = isFlushed ? 0 : turn.patience
            if patience > 0 { try? await Task.sleep(for: .seconds(patience)) }
            guard setup != nil else { return }
            guard id == phrase else { return hold() }
            held = nil
            began = nil
            var result = words(Self.presentable(turn.take()))
            if result.text.isEmpty, !doubted.isEmpty {
                result.text = Self.presentable(doubted)
                result.verdict = .unclear
                result.isDoubtful = true
            }
            onSignal(.turn(result))
            certainty = .sure
        }
    }

    /// If the downloaded model fails, Apple's recogniser hears the same audio, so nothing said is lost.
    private func finish(_ reader: any PhraseReader, _ id: Int) async {
        do { try await reader.finish() } catch {
            guard let cohere = reader as? ModelPhrase, let setup, let apple = try? await ApplePhrase(setup, onWords: onWords) else { return }
            apple.phrase.withLock { $0 = id }
            apple.send(await cohere.samples, isSpeech: true)
            try? await apple.finish()
        }
    }

    /// The kept parts of a recording, with a short silence where something was taken out.
    private static func join(_ parts: [Range<Int>], of recording: [Int16]) -> [Int16] {
        parts.reduce(into: []) { $0 += ($0.isEmpty ? [] : [Int16](repeating: 0, count: 3200)) + recording[$1.clamped(to: recording.indices)] }
    }

    /// Reads the user's part of a phrase again without the others. Nil when that fails.
    private func reread(_ audio: [Int16], by reader: any PhraseReader) async -> String? {
        if reader is ModelPhrase, let words = try? await Transcriber.shared.request(ModelPhrase.sound(audio)) { return words }
        let heard = OSAllocatedUnfairLock(initialState: SpokenTurn())
        guard let setup, let apple = try? await ApplePhrase(setup, onWords: { words, isFinal, _ in heard.withLock { $0.update(words, isFinal: isFinal) } }) else { return nil }
        apple.send(audio, isSpeech: true)
        guard (try? await apple.finish()) != nil else { return nil }
        return heard.withLock { $0.text }
    }

    /// Pieces of a sentence are understood better together, so what came before a pause is read again with what came after.
    private func wholeRequest(with reader: any PhraseReader, _ id: Int, joins: Bool, names: String, own: [Int16]?) async -> String? {
        let words = turn.words(of: id)
        // Nothing of it belongs to the request: noise, or somebody else.
        guard !words.isEmpty else { return nil }
        guard let cohere = reader as? ModelPhrase else {
            carried = []
            carriesAll = false
            return nil
        }
        let audio: [Int16]
        if let own { audio = own } else { audio = await cohere.samples }
        let startsRequest = turn.text == words && !joins
        if startsRequest {
            carried = []
            carriedSecond = ""
            carriesAll = true
        } else if carried.isEmpty { carriesAll = false }
        carried += audio
        carriedSecond += (carriedSecond.isEmpty ? "" : " ") + (names.isEmpty ? words : names)
        guard !startsRequest, carriesAll, carried.count <= Transcriber.longest else { return nil }
        let second = carriedSecond
        guard let whole = try? await Transcriber.shared.request(ModelPhrase.sound(carried)) else { return nil }
        return secondReader == nil ? whole : await mix(whole, second)
    }
}
