import Foundation
import Testing
@testable import NibFormat

@Suite struct TemplateFileTests {
    let png = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3])

    @Test func roundTrips() throws {
        let f = NibTemplateFile(name: "Lab Report", group: "Science", groupID: "custom-1", kind: .image, ext: "png",
                                pageSize: nil, data: png)
        let bytes = try f.encoded()
        #expect(String(decoding: bytes, as: UTF8.self).contains("\"format\":\"nib.template\""))
        #expect(try NibTemplateFile.decode(bytes) == f)
    }

    @Test func refusesOtherFilesNewerVersionsAndUnsafeTypes() throws {
        #expect(throws: NibTemplateFile.ReadError.notATemplate) { try NibTemplateFile.decode(Data("{}".utf8)) }
        var f = NibTemplateFile(name: "x", group: nil, groupID: nil, kind: .image, ext: "png", pageSize: nil, data: png)
        f.version = 2
        #expect(throws: NibTemplateFile.ReadError.newerVersion(2)) { try NibTemplateFile.decode(try f.encoded()) }
        f.version = 1
        f.ext = "sh"
        #expect(throws: NibTemplateFile.ReadError.unsafeExtension) { try NibTemplateFile.decode(try f.encoded()) }
        f.ext = "pdf"
        #expect(throws: NibTemplateFile.ReadError.unsafeExtension) { try NibTemplateFile.decode(try f.encoded()) }
        f.kind = .pdf
        f.pageSize = Size(w: 595, h: 842)
        #expect(try NibTemplateFile.decode(try f.encoded()).pageSize == Size(w: 595, h: 842))
    }
}
