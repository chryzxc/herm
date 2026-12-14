import PDFKit
import Testing

@testable import Herm

@MainActor
struct DesignExportTests {
    @Test func exportKeepsCreationOrderPageSizesAndSearchableText() throws {
        let data = Data(
            ##"""
            {"revision":3,"nodes":[
                {"id":"a","kind":"board","x":800,"y":0,"width":800,"height":500,"text":"Cover","fill":"#eeeedd"},
                {"id":"b","kind":"board","x":0,"y":0,"width":320,"height":630,"text":"Page","fill":"#334455"},
                {"id":"t","kind":"text","board":"a","x":20,"y":20,"text":"Daylight","fill":"#213244"}
            ]}
            """##.utf8)
        let scene = try DesignScene.decode(data)
        let pdf = try #require(PDFDocument(data: DesignArtwork.pdf(scene)))
        #expect(pdf.pageCount == 2)
        #expect(pdf.page(at: 0)?.bounds(for: .mediaBox).size == CGSize(width: 800, height: 500))
        #expect(pdf.page(at: 1)?.bounds(for: .mediaBox).size == CGSize(width: 320, height: 630))
        #expect(pdf.page(at: 0)?.string?.contains("Daylight") == true)
        #expect(pdf.page(at: 1)?.string?.contains("Daylight") != true)
    }
}
