import Foundation
import Testing
@testable import CuratorCore

// M15 fix: a folder that gave no photos says why (engine `read_state.reason`), in both languages.

@Test func folderChipSaysWhyItHasNoPhotos() throws {
    let json = #"{"sources": [{"id": 3, "owner": "Toskana 2026", "path": "/t/Toskana 2026", "assets": 0, "devices": [], "chip": "Toskana 2026", "read_state": {"state": "failed", "done": 0, "total": 0, "reason": "no_access"}}, {"id": 4, "owner": "Cloud", "path": "/t/Cloud", "assets": 0, "read_state": {"state": "failed", "done": 0, "total": 0, "reason": "icloud_only", "count": 12}}, {"id": 5, "owner": "Gif", "path": "/t/Gif", "assets": 0, "read_state": {"state": "failed", "done": 0, "total": 0, "reason": "unsupported", "types": [".gif", ".psd"]}}, {"id": 6, "owner": "Bad", "path": "/t/Bad", "assets": 0, "read_state": {"state": "failed", "done": 0, "total": 0, "reason": "failed", "detail": "Input/output error"}}]}"#
    struct Wrap: Decodable { let sources: [SourceInfo] }
    let src = try JSONDecoder().decode(Wrap.self, from: Data(json.utf8)).sources
    #expect(src[1].readState?.count == 12 && src[2].readState?.types == [".gif", ".psd"])
    #expect(sourceChipDetail(src[0], arrived: 0, shown: 0, .en) == "Couldn't read: no permission, see System Settings › Privacy & Security")
    #expect(sourceChipDetail(src[0], arrived: 0, shown: 0, .sl) == "Ni prebrano: ni dovoljenja, glej Zasebnost in varnost")
    #expect(sourceChipDetail(src[1], arrived: 0, shown: 0, .en) == "Couldn't read: only in iCloud: 12")
    #expect(sourceChipDetail(src[2], arrived: 0, shown: 0, .en) == "Couldn't read: no supported files (.gif, .psd)")
    #expect(sourceChipDetail(src[3], arrived: 0, shown: 0, .en) == "Couldn't read: Input/output error")
    // An older engine (no reason fields) still decodes.
    let old = try JSONDecoder().decode(SourceReadState.self, from: Data(#"{"state": "empty"}"#.utf8))
    #expect(old.count == nil && old.types == nil && old.detail == nil)
}
