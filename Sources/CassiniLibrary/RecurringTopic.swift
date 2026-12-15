// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// D-1528 cold start. No meeting history, model, or summary required.
public enum RecurringTopic {
    // Both languages are boundaries even within a code-switched turn.
    private static let stop = Set("""
    a an the and or but so for on of in at to by from with it this that these those about
    i we they he she you our your my their us is was were be are am have has had do did
    can may could will would should need want not now just today yes no yeah okay ok
    hello hi thanks thank um uh like really going discuss discussed talking talk
    meeting call sync agreed agree decide decided approve approved reject rejected
    confirm confirmed cancel cancelled canceled chose voted signed committed
    me mine myself yours yourself yourselves him his himself her hers herself its itself
    ours ourselves them theirs themselves who whom whose which what when where why how
    here there then if as than because while though although until unless since whether
    nor either neither both each every any some all more most much many few other another
    only same such too very also even still already again ever never always sometimes
    into out up down over under off through before after between during around against
    without across above below beyond near away back further once yet well quite rather
    been being having does doing done might must shall cannot ought let lets think thinking
    thought know knows mean means see saw say says said saying tell told guess suppose
    feel believe understand remember sorry please sure right actually basically probably
    maybe perhaps exactly obviously definitely simply pretty kind sort something anything
    nothing everything someone anyone everyone somebody anybody everybody nobody else
    go goes gone went get gets got getting make makes made making take taking look looking
    come coming give put try trying use using way thing things good great fine cool nice
    alright yep yup oh ah hmm mhm umm uhm er hey bye gonna wanna one two own
    don doesn isn won didn wasn wouldn shouldn couldn aren haven hasn weren hadn ain
    il la lo gli le un una uno e o ma per su di da in con tra fra che al alla del della
    dei delle degli nel nella sul sulla questo questa io noi voi loro nostro nostra
    è sono era siamo abbiamo hanno ha si sì non anche quindi allora oggi ciao grazie
    bene cioè come facciamo possiamo dobbiamo parliamo parlare riunione chiamata
    deciso decisa decidiamo approvato approvata approviamo confermato confermata
    scelto scelta rifiutato annullato
    allo ai agli alle dal dallo dalla dai dagli dalle dello nei negli nelle nello
    sullo sui sugli sulle col coi ed od oppure però perché perchè perche se quando
    mentre dove chi cui cosa quale quali quanto quanta quanti quante mai senza
    ancora già gia poi prima dopo sempre solo più piu meno molto molta molti molte
    tanto tanta tanti tante poco poca pochi poche tutto tutti tutta tutte ogni qualche
    qualcosa qualcuno niente nessuno nulla altro altra altri altre stesso stessa stessi stesse
    questi queste quello quella quelli quelle quel quei quegli qui qua lì là ci ne mi ti
    vi me te tu lui lei mio mia miei mie tuo tua tuoi tue suo sua suoi sue nostri nostre
    vostro vostra vostri vostre così cosi pure proprio infatti invece comunque
    sei siete ero erano stato stata stati state essere sia siano sarà sarebbe ho hai avete
    avere aveva fare fa fai fanno fatto posso può puoi potete possono devo deve
    dire dico dici dice detto diciamo penso credo sembra so sai sa sappiamo vedere vediamo
    visto andare va vai andiamo voglio vuole vogliamo serve bisogna capire capito tipo
    magari insomma ecco praticamente veramente certo giusto esatto beh eh boh mh
    dunque vabbè vabbé vabbene adesso sto stai sta stiamo stanno vado faccio dell nell dall sull
    """.split(whereSeparator: \.isWhitespace).map(String.init))
    private static let elisions: Set<String> = [
        "l", "d", "all", "dall", "dell", "nell", "sull", "c", "un", "quest", "quell", "anch", "cos", "com"
    ]

    private struct Pair: Hashable {
        let left: String
        let right: String
        func overlaps(_ other: Pair) -> Bool {
            left == other.left || left == other.right || right == other.left || right == other.right
        }
    }

    public static func draft(items: [LibraryTranscriptItem], excluding hidden: Set<String> = [],
                             room: String? = nil, day: String?) -> String? {
        var counts: [Pair: Int] = [:]
        var ordered: [(pair: Pair, spelling: String)] = []
        var previous: (key: String, spelling: String)?
        // ASR already separates speaker IDs. Coalesce only contiguous words
        // from the same speaker, then handle labels embedded in pasted turns.
        var lines: [String] = []
        var run: [String] = []
        var speaker: String?
        for item in items {
            let visible = item.endMs > item.startMs && !hidden.contains(item.speaker)
            if !visible || item.speaker != speaker {
                if !run.isEmpty { lines.append(run.joined(separator: " ")); run.removeAll(keepingCapacity: true) }
                speaker = item.speaker
            }
            if visible { run.append(item.text) }
        }
        if !run.isEmpty { lines.append(run.joined(separator: " ")) }
        let prefix = /^(?:\[[^\]\n]*\]\s*)*(?:\d{1,2}:\d\d(?::\d\d)?\s+)?(?:[^:\n]{1,80}:\s+)?/
        let token = /\p{L}+(?:[-'’]\p{L}+)*|\S/
        let locale = Locale(identifier: "en_US_POSIX")
        for line in lines.lazy.flatMap({ $0.split(whereSeparator: \.isNewline) }) {
            previous = nil
            let body = line.trimmingCharacters(in: .whitespaces).replacing(prefix, with: "")
            for match in body.matches(of: token) {
                var word = match.output
                if let quote = word.firstIndex(where: { $0 == "'" || $0 == "’" }),
                   elisions.contains(word[..<quote].lowercased()) {
                    previous = nil
                    word = word[word.index(after: quote)...]
                }
                let key = word.folding(options: .caseInsensitive, locale: locale)
                guard word.first?.isLetter == true, word.unicodeScalars.count <= 40,
                      !word.contains("'"), !word.contains("’"),
                      word.unicodeScalars.count >= 3 || word.uppercased() == word,
                      word == "AI" || !stop.contains(key) else {
                    previous = nil
                    continue
                }
                if let previous, previous.key != key {
                    let pair = Pair(left: previous.key, right: key)
                    if counts[pair] == nil { ordered.append((pair, previous.spelling + " " + String(word))) }
                    counts[pair, default: 0] += 1
                }
                previous = (key, String(word))
            }
        }

        // Two linear scans, with ties broken by first mention.
        func best(disjointFrom used: Pair? = nil) -> (pair: Pair, spelling: String)? {
            var winner: (pair: Pair, spelling: String)?
            var high = 1
            for entry in ordered {
                guard let count = counts[entry.pair], count > high,
                      used?.overlaps(entry.pair) != true else { continue }
                winner = entry
                high = count
            }
            return winner
        }
        if let first = best() {
            return [first.spelling, best(disjointFrom: first.pair)?.spelling].compactMap { $0 }.joined(separator: " · ")
        }
        guard let day else { return nil }
        let name = room?.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return MeetingRename.normalized([name, day].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
    }

    static func recordingDay(_ meeting: LibraryMeeting) -> String? {
        guard let start = meeting.start else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: (meeting.recordingUtcOffsetMinutes ?? 0) * 60)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: start)
    }
}
