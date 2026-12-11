// SPDX-License-Identifier: MPL-2.0
import Foundation

/// The code on a driver's car label: `AXT-<event id>-<entry id>-<check>`, e.g. `AXT-12-345-0A7QK`
/// is entry 345 of event 12. RM prints it as a QR code; the camera or a USB/Bluetooth scanner
/// (which types it like a keyboard and presses Enter) reads it. The check is five letters or
/// digits, so a label for a removed entry doesn't find whoever got its id next.
///
/// Reading is lenient, as RM's is: any case, and `-`, `:`, `_`, `/` or a space between the parts
/// (scanners on another keyboard layout swap the `-`; Caps Lock flips the case).
struct EntryCode: Equatable, Hashable, Sendable {
    let eventId: Int
    let entryId: Int
    /// Five capital letters or digits.
    let check: String

    /// The code as RM prints it, for the lookup and for comparing with `Entry.entryCode`.
    var text: String { "AXT-\(eventId)-\(entryId)-\(check)" }

    /// Anything longer than this isn't a code (a pasted paragraph, a URL).
    private static let maxLength = 40
    private static let separators: Set<Character> = ["-", ":", "_", "/", " "]

    /// Reads a whole code, or nil when the text isn't one.
    static func parse(_ raw: String) -> EntryCode? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count <= maxLength, text.count >= 3,
              text.prefix(3).uppercased() == "AXT" else { return nil }
        var rest = Substring(text.dropFirst(3))
        // The separator after "AXT" may be missing: "AXT12-345-0A7QK".
        if let first = rest.first, separators.contains(first) { rest = rest.dropFirst() }
        let parts = rest.split(omittingEmptySubsequences: false) { separators.contains($0) }
        guard parts.count == 3,
              let eventId = number(parts[0]), let entryId = number(parts[1]),
              parts[2].count == 5, parts[2].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) })
        else { return nil }
        return EntryCode(eventId: eventId, entryId: entryId, check: parts[2].uppercased())
    }

    /// 1 to 9 ASCII digits, not zero.
    private static func number(_ part: Substring) -> Int? {
        guard (1...9).contains(part.count), part.allSatisfy({ $0.isASCII && $0.isNumber }),
              let n = Int(part), n > 0 else { return nil }
        return n
    }

    /// The part of typed text that is a scan, or nil when it's an ordinary search. A wedge
    /// scanner types after whatever was already in the field ("12AXT-12-…"), so this is the text
    /// from the last "AXT" on, when that starts like a code ("AXT", maybe a separator, a digit).
    static func scanned(in text: String) -> String? {
        guard let at = text.range(of: "axt", options: [.caseInsensitive, .backwards]) else { return nil }
        let tail = String(text[at.lowerBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        var after = tail.dropFirst(3)
        if let first = after.first, separators.contains(first) { after = after.dropFirst() }
        guard let digit = after.first, digit.isASCII, digit.isNumber else { return nil }
        return tail
    }

    /// The entry in `entries` that carries this code.
    func match(in entries: [Entry]) -> Entry? {
        entries.first { $0.entryCode.flatMap(EntryCode.parse) == self }
    }
}

/// RM's answer to `GET /events/:id/entry-code?code=`.
struct EntryCodeAnswer: Decodable, Sendable, Equatable {
    let code: String
    /// True when `entry` is the full entry (check-in and tech roles), false for the public view.
    let full: Bool
    let entry: Entry
    /// The driver's run waiting in line or on course: don't queue them again.
    let queuedRunId: Int?
}

/// Looks a code up on RM. `RMClient` does it for real; tests use a fake.
protocol EntryCodeLookup: Sendable {
    func entryCode(eventId: Int, code: String) async throws -> EntryCodeAnswer
}

/// What a scan (camera, wedge scanner or typed code) found.
enum ScanResult: Equatable, Sendable {
    /// The driver, and their queued run if RM said they have one.
    case found(Entry, queuedRunId: Int?)
    /// Why not, ready to show.
    case refused(String)
}

enum EntryScan {
    static let unreadable = "That isn’t an AXti.me entry code. Try again, or type the car number."
    static let otherEvent = "That label is from another event."
    static let notHere = "No driver with that code in this event."
    static let offline = "Can’t reach the timing computer to look up that code. Try again, or type the car number."

    /// Finds the driver a scan names. A code from another event is refused here, without asking
    /// RM. With `askRM` the answer comes from RM (the Car Queuer needs its `queuedRunId`), falling
    /// back to `entries` when RM can't be reached; otherwise `entries` is asked first and RM only
    /// when the driver isn't there (registered since the list loaded). `lookup` is nil on an RM
    /// without entry codes.
    static func resolve(
        _ text: String, eventId: Int, entries: [Entry], lookup: EntryCodeLookup?, askRM: Bool
    ) async -> ScanResult {
        guard let code = EntryCode.parse(EntryCode.scanned(in: text) ?? text) else {
            return .refused(unreadable)
        }
        guard code.eventId == eventId else { return .refused(otherEvent) }
        let local = code.match(in: entries)
        if let local, !askRM || lookup == nil { return .found(local, queuedRunId: nil) }
        guard let lookup else { return .refused(notHere) }
        do {
            let answer = try await lookup.entryCode(eventId: eventId, code: code.text)
            return .found(answer.entry, queuedRunId: answer.queuedRunId)
        } catch let error as RMError where !error.isTransient {
            // RM's refusals (400 not a code, 409 another event, 404 not registered) are ready to show.
            return .refused(error.errorDescription ?? notHere)
        } catch {
            // No answer: the Wi-Fi dropped. The list on screen is the next best thing.
            if let local { return .found(local, queuedRunId: nil) }
            return .refused(offline)
        }
    }
}

/// A line under the search after a scan: who it found and what happened, or why not.
struct ScanNotice: Equatable, Sendable {
    let text: String
    let ok: Bool
}
