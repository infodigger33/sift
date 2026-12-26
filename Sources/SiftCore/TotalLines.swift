/// What can stand under "16.6 MB" on the first page. Lightly funny, and true of copies as well as accidental shots.
public enum TotalLines {
    /// The plain one, shown the very first time so it's clear what the number means.
    public static let plain = "you could clear"

    public static let all = [
        plain,
        "of déjà vu",
        "of seeing double",
        "of the same thing, but again",
        "you probably won’t miss",
        "living rent free in your library",
        "your storage would love back",
        "of “one more, just in case”",
        "of “I’ll sort that out later”",
        "of oops and encores",
        "looking suspiciously familiar",
        "nobody would ask about",
        "of been there, snapped that",
        "overstaying its welcome",
        "of extra baggage",
        "ready for early retirement",
        "of “wait, didn’t I just see that?”",
        "that could be room for new ones",
        "just taking up space, politely",
        "of blurs, blinks and repeats",
    ]

    /// Takes the next line off a shuffled deck, so every line comes up once before any comes back.
    /// `deck` holds the ones still to come and `last` the one showing now; both are kept between launches.
    public static func next(deck: inout [Int], last: Int?) -> Int {
        guard let last, all.indices.contains(last) else { deck = []; return 0 }
        deck.removeAll { !all.indices.contains($0) || $0 == last }
        if deck.isEmpty { deck = all.indices.filter { $0 != last }.shuffled() }
        return deck.removeFirst()
    }
}
