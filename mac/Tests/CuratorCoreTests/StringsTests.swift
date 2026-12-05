import Foundation
import Testing
@testable import CuratorCore

@Test func everyKeyHasBothLanguages() {
    for (key, pair) in Strings.table {
        #expect(!pair.0.isEmpty && !pair.1.isEmpty, "empty text for \(key)")
    }
}

/// Every string the app asks for exists: literal keys in the sources plus the dynamic families.
@Test func everyUsedKeyExists() throws {
    let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Sources")
    var keys = Set<String>()
    let regex = try Regex(#"(?:tr|text|row|pill)\("([A-Za-z_]+)""#)
    let quoted = try Regex(#"(?:tr|pill)\([^\n]*?\?\s*"([A-Za-z_]+)"\s*:\s*"([A-Za-z_]+)""#)
    for case let url as URL in FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil)! where url.pathExtension == "swift" {
        let src = try String(contentsOf: url, encoding: .utf8)
        for m in src.matches(of: regex) { keys.insert(String(m.output[1].substring!)) }
        for m in src.matches(of: quoted) { keys.insert(String(m.output[1].substring!)); keys.insert(String(m.output[2].substring!)) }
    }
    keys.subtract(["phase_", "sort_", "tier_", "w_", "key", "ownerFrom_", "step_", "stepTitle_", "action_", "nextText_",
                   "funnel_", "funnelHelp_", "exportKind_", "exportKindText_", "folders_", "names_", "review_", "why2_",
                   "strict_", "strictText_", "tray_", "trayEmpty_", "trayHint_", "trayShort_", "stagePhase_", "toast_"])
    keys.formUnion(SortVerdict.allCases.filter { $0 != .album }.flatMap { v in ["tray_", "trayEmpty_", "trayHint_", "trayShort_"].map { $0 + v.rawValue } })
    keys.formUnion(["reading", "quality", "faces", "other", "reveal", "moments"].map { "stagePhase_" + $0 })
    keys.formUnion(["putBack", "leaveOut", "keptInAlbum"].map { "toast_" + $0 })
    keys.formUnion(EngineSettings.strictnessLevels.flatMap { ["strict_" + $0, "strictText_" + $0] })
    keys.formUnion(["inAlbum", "extraFrames", "blurry", "leftOut"].flatMap { ["funnel_" + $0, "funnelHelp_" + $0] })
    keys.formUnion(ExportKind.allCases.flatMap { ["exportKind_" + $0.rawValue, "exportKindText_" + $0.rawValue] })
    keys.formUnion(["day", "event", "date", "place", "flat"].map { "folders_" + $0 })
    keys.formUnion(["default", "place", "trip", "original"].map { "names_" + $0 })
    keys.subtract(["review_", "why2_"])
    keys.formUnion(ReviewFilter.allCases.map { "review_" + $0.rawValue })
    keys.formUnion(["ownerFrom_remembered", "ownerFrom_exif", "ownerFrom_folder"])
    keys.formUnion(ActivityPhase.allCases.map { "phase_" + $0.rawValue })
    keys.formUnion(PhotoSort.allCases.map { "sort_" + $0.rawValue })
    keys.formUnion(["tier_sharp", "tier_soft", "tier_blurry", "w_faces", "w_focus", "w_look", "w_resolution"])
    let missing = keys.filter { Strings.table[$0] == nil }.sorted()
    #expect(missing.isEmpty, "missing strings: \(missing)")
    #expect(keys.count > 80)
}

@Test func photoCountPlurals() {
    #expect(Strings.photos(1, .en) == "1 photo" && Strings.photos(5, .en) == "5 photos")
    #expect(Strings.photos(1, .sl) == "1 fotografija")
    #expect(Strings.photos(2, .sl) == "2 fotografiji")
    #expect(Strings.photos(3, .sl) == "3 fotografije" && Strings.photos(4, .sl) == "4 fotografije")
    #expect(Strings.photos(5, .sl) == "5 fotografij" && Strings.photos(11, .sl) == "11 fotografij")
    #expect(Strings.photos(101, .sl) == "101 fotografija" && Strings.photos(102, .sl) == "102 fotografiji")
    #expect(Strings.photos(0, .sl) == "0 fotografij")
}

/// A key written twice would crash the app when the table loads.
@Test func noDuplicateKeys() throws {
    let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Sources/CuratorCore/Strings.swift")
    let src = try String(contentsOf: file, encoding: .utf8)
    let keys = src.matches(of: try Regex(#"(?m)^\s+"([^"]+)": \("#)).map { String($0.output[1].substring!) }
    let dupes = Dictionary(grouping: keys, by: { $0 }).filter { $0.value.count > 1 }.keys.sorted()
    #expect(dupes.isEmpty, "duplicate keys: \(dupes)")
    #expect(keys.count > 150)
}

@Test func countedWords() {
    #expect(Strings.count(1, .moment, .en) == "1 moment" && Strings.count(3, .moment, .en) == "3 moments")
    #expect(Strings.count(1, .moment, .sl) == "1 trenutek" && Strings.count(2, .moment, .sl) == "2 trenutka")
    #expect(Strings.count(4, .moment, .sl) == "4 trenutki" && Strings.count(5, .moment, .sl) == "5 trenutkov")
    #expect(Strings.count(2, .person, .sl) == "2 osebi" && Strings.count(3, .person, .sl) == "3 osebe")
    #expect(Strings.count(1, .day, .sl) == "1 dan" && Strings.count(2, .day, .sl) == "2 dneva" && Strings.count(5, .day, .sl) == "5 dni")
    #expect(Strings.count(2, .event, .sl) == "2 dogodka" && Strings.count(1, .video, .en) == "1 video")
}

// M12g (audit #28): an engine code without a translation shows a generic text, never the raw code.
@Test func codeTextFallsBackToGenericText() {
    let known = Strings.codeText(prefix: "why2_", code: "movement_blur", otherKey: "reason_other", .en)
    #expect(known.known && known.text == "Blurred by movement")
    let unknown = Strings.codeText(prefix: "why2_", code: "brand_new_code", otherKey: "reason_other", .en)
    #expect(!unknown.known && unknown.text == "Other reason")
    #expect(Strings.codeText(prefix: "why2_", code: "brand_new_code", otherKey: "reason_other", .sl).text == "Drug razlog")
    #expect(Strings.codeText(prefix: "warn_", code: "x", otherKey: "warn_other", .en).text == "Other note")
}

@Test func m12gKeysExistInBothLanguages() {
    for key in ["eyes_closed", "eyes_unsure", "eyes_open", "eyes_away", "reason_other", "warn_other", "problem_other",
                "chipProgress", "chipWaiting", "thumbUnreadable", "thumbNoPreview", "thumbLoading"] {
        #expect(Strings.table[key] != nil, "missing \(key)")
    }
    #expect(String(format: Strings.text("chipProgress", .en), 3, 10) == "3 of 10 photos read")
}

// Polish pass (a11y-copy audit §2–3): export counts use the plural helper, never "1 files" or "2 datotek".
@Test func fileAndFolderCounts() {
    #expect(Strings.count(1, .file, .en) == "1 file" && Strings.count(3, .file, .en) == "3 files")
    #expect(Strings.count(1, .file, .sl) == "1 datoteka" && Strings.count(2, .file, .sl) == "2 datoteki")
    #expect(Strings.count(3, .file, .sl) == "3 datoteke" && Strings.count(5, .file, .sl) == "5 datotek")
    #expect(Strings.count(1, .folder, .en) == "1 folder" && Strings.count(2, .folder, .sl) == "2 mapi")
    #expect(Strings.count(4, .folder, .sl) == "4 mape" && Strings.count(11, .folder, .sl) == "11 map")
    #expect(String(format: Strings.text("pairedFiles", .sl), Strings.count(2, .file, .sl)) == "+2 datoteki v paru (Live Photo, RAW)")
}

/// Slovenian never assumes the owner's gender ("izbral si", "izpustil ti"): the app speaks in neutral forms.
@Test func slovenianIsGenderNeutral() throws {
    let gendered = try Regex(#"(?i)\b\w+(al|il|el)a? (si|ti)\b"#)
    for (key, pair) in Strings.table {
        #expect(pair.1.firstMatch(of: gendered) == nil, "gendered Slovenian in \(key): \(pair.1)")
    }
}

/// Engine and developer jargon stays out of what the owner reads (Details and the log may still show it).
@Test func noEngineJargonInUserText() {
    for (key, pair) in Strings.table {
        for text in [pair.0, pair.1] {
            for word in ["manifest.json", "uv sync", "Background Service", "background service", "storitev v ozadju", "Storitev v ozadju"] {
                #expect(!text.contains(word), "\(key) says \(word)")
            }
        }
    }
}

/// One word per concept (glossary): "Survey" is Compare, "Have a look" is Questions.
@Test func glossaryTerms() {
    #expect(Strings.text("compare", .en) == "Compare" && Strings.text("compare", .sl) == "Primerjava")
    #expect(Strings.text("tray_check", .en) == "Questions" && Strings.text("tray_check", .sl) == "Vprašanja")
    #expect(Strings.text("itsFine", .en) == "Keep" && Strings.text("replay", .sl) != Strings.text("redo", .sl))
}
