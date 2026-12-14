import Foundation
import Testing
@testable import NibEditing

@Suite struct InkSettingsTests {
    let on = InkInputPolicy(allowsInk: true)
    let off = InkInputPolicy(allowsInk: false)

    @Test func inkSettingsShowOnlyWithInk() {
        for s in InkInputPolicy.InkSetting.allCases {
            #expect(on.shows(s), "\(s)")
            #expect(!off.shows(s), "\(s)")
        }
        // The iPhone and the Mac resolve to no ink, so both hide them.
        for device in [InkInputPolicy.Device.phone, .mac] {
            #expect(!InkInputPolicy.resolve(device: device, arguments: []).shows(.pencilOnly))
        }
        #expect(InkInputPolicy.resolve(device: .pad, arguments: []).shows(.pencilOnly))
    }

    @Test func customizationListsWhatTheToolbarCanShow() {
        for tool in ToolbarTool.customizable {
            #expect(on.lists(tool))
            #expect(off.lists(tool) == (tool != .writing && tool != .eraser), "\(tool)")
        }
        for a in ToolbarAccessory.allCases {
            #expect(on.lists(a))
            #expect(off.lists(a) == (a != .zoomWindow && a != .ruler), "\(a)")
        }
    }

    @Test func moveWithEveryRowShownIsThePlainMove() {
        let all = ["a", "b", "c", "d"]
        #expect(InkInputPolicy.move(in: all, shown: { _ in true }, fromOffsets: [0], toOffset: 3) == ["b", "c", "a", "d"])
        #expect(InkInputPolicy.move(in: all, shown: { _ in true }, fromOffsets: [3], toOffset: 0) == ["d", "a", "b", "c"])
        #expect(InkInputPolicy.move(in: all, shown: { _ in true }, fromOffsets: [1, 2], toOffset: 4) == ["a", "d", "b", "c"])
    }

    @Test func moveKeepsHiddenRowsInTheirPlaces() {
        // The iPad order with Writing and Eraser first; the phone's list shows text, image, shapes.
        let all: [ToolbarTool] = [.writing, .eraser, .text, .image, .shapes]
        let moved = InkInputPolicy.move(in: all, shown: { off.lists($0) }, fromOffsets: [2], toOffset: 0)
        #expect(moved == [.writing, .eraser, .shapes, .text, .image])
        let back = InkInputPolicy.move(in: moved, shown: { off.lists($0) }, fromOffsets: [0], toOffset: 3)
        #expect(back == all)
    }

    @Test func moveOutOfRangeChangesNothing() {
        let all = ["a", "b"]
        #expect(InkInputPolicy.move(in: all, shown: { _ in true }, fromOffsets: [5], toOffset: 0) == all)
        #expect(InkInputPolicy.move(in: all, shown: { _ in true }, fromOffsets: [0], toOffset: 9) == all)
        #expect(InkInputPolicy.move(in: all, shown: { _ in true }, fromOffsets: [], toOffset: 1) == all)
    }

    @Test func theLastShownToolStays() {
        let tools: [ToolbarTool] = [.writing, .eraser, .text]
        #expect(on.canHide(.text, in: tools))
        #expect(!off.canHide(.text, in: tools))
        #expect(off.canHide(.text, in: tools + [.image]))
        #expect(!off.canHide(.laser, in: tools + [.image]))
    }

    @Test func introSkipsTheWritingPageWithoutInk() {
        let pages = ["write", "kinds", "find"]
        #expect(on.introPages(pages, writing: "write") == pages)
        #expect(off.introPages(pages, writing: "write") == ["kinds", "find"])
    }
}
