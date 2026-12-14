import Foundation
import Testing
@testable import NibFormat

/// The Nib-format export with Include Comments off strips every object's comment.
struct CommentExportTests {
    private func page() throws -> PageObjects {
        try NibJSON.decode(PageObjects.self, from: Data(objectsExample.utf8))
    }

    @Test func pageWithoutCommentsIsLeftAlone() throws {
        #expect(try page().removingComments() == nil)
    }

    @Test func commentsAndResolvedFlagsAreRemovedOtherMetaKept() throws {
        var objects = try page()
        var commented = 0
        for i in objects.layers[0].items.indices {
            switch objects.layers[0].items[i] {
            case .text(var t):
                t.header.comment = "Ask about this"
                t.header.commentResolved = true
                t.header.meta?["keep"] = .string("x")
                objects.layers[0].items[i] = .text(t)
                commented += 1
            case .image(var im):
                im.header.comment = "Source?"
                objects.layers[0].items[i] = .image(im)
                commented += 1
            default: break
            }
        }
        #expect(commented == 2)
        let stripped = try #require(objects.removingComments())
        for item in stripped.layers[0].items {
            switch item {
            case .text(let t):
                #expect(t.header.comment == nil)
                #expect(!t.header.commentResolved)
                #expect(t.header.meta?["keep"] == .string("x"))
            case .image(let im):
                #expect(im.header.comment == nil)
                #expect(im.header.meta == nil)
            default: break
            }
        }
        // Everything else survives a round trip unchanged.
        let again = try NibJSON.decode(PageObjects.self, from: NibJSON.encode(stripped))
        #expect(again == stripped)
        #expect(again.layers[0].items.map(\.id) == objects.layers[0].items.map(\.id))
    }

    @Test func unknownItemsLoseTheirCommentToo() throws {
        let raw: JSONObject = ["id": .string("u1"), "type": .string("future"), "z": .string("a5"),
                               "meta": .object(["comment": .string("hi"), "commentResolved": .bool(true)])]
        var objects = try page()
        objects.layers[0].items.append(.unknown(UnknownItem(raw: raw)))
        let stripped = try #require(objects.removingComments())
        guard case .unknown(let u)? = stripped.layers[0].items.last else { Issue.record("not unknown"); return }
        #expect(u.raw["meta"] == nil)
        #expect(u.raw["type"] == .string("future"))
    }
}
