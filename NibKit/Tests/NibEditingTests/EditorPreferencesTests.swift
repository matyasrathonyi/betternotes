import Foundation
import Testing
import NibEditing

@Suite struct EditorPreferencesTests {
    @Test func defaultsMatchTheReference() {
        let p = EditorPreferences()
        #expect(p.automaticScreenLock && p.showsStatusBar && p.pullToAddPage && p.showsPageNumber)
        #expect(p.scrollDirection == .vertical && p.showsHoverPreview)
        #expect(p.toolPosition == .top && p.undoRedoPosition == .left)
        #expect(p.zoomWindowAutoAdvance && p.openImportedDocuments && p.openDocumentsAsNewTabs)
        #expect(p.smartStylus == .none && !p.singleFingerPanning && !p.fingerPans)
        #expect(p.defaultRecognitionLanguage == RecognitionLanguage.autoDetect)
        #expect(p.toolbar.tools == ToolbarTool.defaultVisible && p.toolbar.accessories.isEmpty)
    }

    @Test func roundTripsThroughStorage() {
        let store = TestDefaults()
        var p = EditorPreferences()
        p.pullToAddPage = false
        p.scrollDirection = .horizontal
        p.toolPosition = .bottom
        p.smartStylus = .applePencil
        p.singleFingerPanning = true
        p.addCustomWord("Mitochondria")
        p.toolbar.hide(.text)
        p.save(to: store)
        let back = EditorPreferences.load(from: store)
        #expect(back == p)
        #expect(back.fingerPans)
    }

    @Test func missingAndUnknownValuesKeepDefaults() throws {
        let json = #"{"pullToAddPage":false,"scrollDirection":"diagonal","futureKey":1,"toolbar":{"tools":["eraser","hologram"]}}"#
        let p = try JSONDecoder().decode(EditorPreferences.self, from: Data(json.utf8))
        #expect(p.pullToAddPage == false)
        #expect(p.scrollDirection == .vertical)
        #expect(p.showsPageNumber)
        #expect(p.toolbar.tools == [.eraser])
        #expect(p.toolbar.writingTools == WritingTool.defaultVisible)
    }

    @Test func unreadableValueGivesDefaults() {
        let store = TestDefaults()
        store.set(Data("not json".utf8), forKey: EditorPreferences.defaultsKey)
        #expect(EditorPreferences.load(from: store) == EditorPreferences())
    }

    @Test func toolbarKeepsAtLeastOneTool() {
        var t = ToolbarLayout(tools: [.eraser], writingTools: [.pen], accessories: [])
        t.hide(.eraser)
        t.hide(.pen)
        #expect(t.tools == [.eraser] && t.writingTools == [.pen])
        #expect(!t.canHideTool && !t.canHideWritingTool)
        t.show(.text)
        #expect(t.tools == [.eraser, .text] && t.hiddenTools.count == ToolbarTool.customizable.count - 2)
        t.show(.ruler)
        t.show(.ruler)
        #expect(t.accessories == [.ruler])
        t.resetAccessories()
        t.resetWritingTools()
        #expect(t.accessories.isEmpty && t.writingTools == WritingTool.defaultVisible)
        let damaged = ToolbarLayout(tools: [], writingTools: [.pen, .pen], accessories: [.ruler, .ruler]).normalized()
        #expect(damaged.tools == ToolbarTool.defaultVisible && damaged.writingTools == [.pen] && damaged.accessories == [.ruler])
    }

    @Test func customWordsAreUniqueAndSorted() {
        var p = EditorPreferences()
        let added = [p.addCustomWord("  zygote "), p.addCustomWord("Axon"), p.addCustomWord("axon"),
                     p.addCustomWord("   ")]
        #expect(added == [true, true, false, false])
        #expect(p.customWords == ["Axon", "zygote"])
        p.removeCustomWords(["Axon"])
        #expect(p.customWords == ["zygote"])
    }

    @Test func languageTitles() {
        #expect(RecognitionLanguage.title("auto") == "Auto Detect")
        #expect(!RecognitionLanguage.title("de-DE").isEmpty)
        // Short names, in this order.
        #expect(RecognitionLanguage.title("de-DE") == "Deutsch")
        #expect(RecognitionLanguage.title("en-US") == "English (US)")
        #expect(RecognitionLanguage.title("en-GB") == "English (UK)")
        #expect(RecognitionLanguage.title("pt-BR") == "Português (Brasil)")
        #expect(RecognitionLanguage.sorted(["cs-CZ", "fr-FR", "en-US", "de-DE", "da-DK"])
            == ["de-DE", "en-US", "fr-FR", "cs-CZ", "da-DK"])
    }
}
