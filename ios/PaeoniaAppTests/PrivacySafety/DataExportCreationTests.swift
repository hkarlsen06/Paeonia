import Foundation
import Testing
@testable import PaeoniaApp

nonisolated struct DataExportCreationTests {
    typealias Row = DataExportFixture.Row

    @Test func storyIncludesMyOwnLineAndRefusesANonRedactedPartnerLine() throws {
        let fixture = DataExportFixture()
        let workspace = try DataExportWorkspace()
        let reader = fixture.reader(workspace: workspace)
        let story = UUID().encryptionID
        let line = UUID().encryptionID
        let revision = UUID().encryptionID
        func wire(_ kind: String, object: String, clear: String) throws -> String {
            let binding = ContentBinding(kind, object: object, revision: revision)
            return try fixture.encryption.sealEphemeral(Data(clear.utf8), for: binding)
        }
        let mine: Row = [
            "id": line, "author_user_id": fixture.userID, "revision": revision,
            "text": try wire("story_line", object: story + ":" + line, clear: "a line   "),
            "dare_word": try wire("story_dare", object: story + ":" + line, clear: "muffin   ")
        ]
        var other: Row = [
            "id": UUID().encryptionID, "number": 2,
            "author_user_id": fixture.pair.bob.id.encryptionID, "text_included": false
        ]
        var row: Row = [
            "id": story, "couple_id": fixture.pair.couple.encryptionID, "starter_user_id": fixture.userID,
            "opening_revision": revision, "opening_text": try wire("story_opening", object: story, clear: "Once   "),
            "lines": [mine, other]
        ]
        let output = try reader.readable(row, table: "story_chain_stories") { _ in Issue.record("Missing data") }
        let lines = try #require(output["lines"] as? [Row])
        #expect(lines.first?["text"] as? String == "a line   ")
        #expect(lines.first?["dare_word"] as? String == "muffin")
        #expect(lines.last?["text"] == nil)
        #expect(output["opening_text"] as? String == "Once")
        other["text"] = mine["text"]
        row["lines"] = [mine, other]
        #expect(throws: DataExportServiceError.integrity) {
            try reader.readable(row, table: "story_chain_stories") { _ in }
        }
    }

    @Test func creatureIdeaIsBoundToFigurePartAndDrawer() throws {
        let fixture = DataExportFixture()
        let workspace = try DataExportWorkspace()
        let reader = fixture.reader(workspace: workspace)
        let part = UUID().encryptionID
        let figure = UUID().encryptionID
        let revision = fixture.revision.encryptionID
        let binding = ContentBinding(
            "creature_idea", object: "\(figure):\(part):1", revision: revision, audience: .gated
        )
        var row: Row = [
            "id": part, "couple_id": fixture.pair.couple.encryptionID, "figure_id": figure, "part_index": 1,
            "drawer_user_id": fixture.userID, "idea_revision": revision,
            "idea_text": try fixture.encryption.sealEphemeral(Data("spider   ".utf8), for: binding)
        ]
        let result = try reader.readable(row, table: "exquisite_corpse_parts") { _ in Issue.record("Missing idea") }
        #expect(result["idea_text"] as? String == "spider")
        row["part_index"] = 2
        #expect(throws: DataExportServiceError.integrity) {
            try reader.readable(row, table: "exquisite_corpse_parts") { _ in }
        }
    }

    @Test func signedGeometryAndIndependentAltText() throws {
        let fixture = DataExportFixture()
        let workspace = try DataExportWorkspace()
        let reader = fixture.reader(workspace: workspace)
        let asset = UUID().encryptionID
        let drawing = UUID().encryptionID
        let geometry = ContentBinding("widget_bounds", object: asset, revision: asset)
        let alt = ContentBinding(
            "media_description", object: drawing, revision: fixture.revision.encryptionID, audience: .gated
        )
        let values = #"{"x":42,"y":10,"width":100,"height":100,"canvasSide":140,"pointCount":50,"strokeCount":7}"#
        let bounds = [
            "sealed": try fixture.encryption.sealEphemeral(Data(values.utf8), for: geometry),
            "accessibilityText": try fixture.encryption.sealEphemeral(Data(fixture.marker.utf8), for: alt)
        ]
        let row: Row = [
            "id": drawing, "author_user_id": fixture.userID, "payload_media_asset_id": asset, "bounds": bounds
        ]
        let result = try reader.readable(row, table: "widget_drawing_revisions") { _ in Issue.record("Missing field") }
        #expect((result["bounds"] as? Row)?["x"] as? Int == 42)
        #expect((result["bounds"] as? Row)?["accessibilityText"] as? String == fixture.marker)
        #expect(result["point_count"] as? Int == 50)
        #expect(result["stroke_count"] as? Int == 7)
    }
}
