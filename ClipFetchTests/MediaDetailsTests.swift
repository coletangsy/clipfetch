import Foundation
import XCTest
@testable import ClipFetch

final class MediaDetailsTests: XCTestCase {
    func testIncompleteTrackSizesFallBackToWholeFileMetadata() throws {
        let tracks = #""requested_formats":[{"filesize":1000},{"ext":"m4a"}]"#
        for (fields, expected) in [
            (tracks, nil as Int64?),
            (tracks + #","filesize_approx":9000"#, 9000),
            (tracks + #","filesize":8000,"filesize_approx":9000"#, 8000),
            (#""filesize":1234"#, 1234),
        ] {
            let json = #"{"title":"Demo",\#(fields)}"#
            XCTAssertEqual(try MediaDetails.decode(Data(json.utf8)).estimatedSize, expected)
        }
    }

    func testDecodesSelectedBestMP4Details() throws {
        let output = """
        {
          "title": "A public clip",
          "thumbnail": "https://example.com/thumbnail.jpg",
          "duration": 125.5,
          "requested_formats": [
            { "width": 1920, "height": 1080, "filesize": 25000000 },
            { "filesize_approx": 4000000 }
          ]
        }
        """

        let details = try MediaDetails.decode(Data(output.utf8))

        XCTAssertEqual(details.title, "A public clip")
        XCTAssertEqual(details.thumbnailURL, URL(string: "https://example.com/thumbnail.jpg"))
        XCTAssertEqual(details.duration, 125.5)
        XCTAssertEqual(details.estimatedSize, 29000000)
        XCTAssertEqual(details.resolution, "1920 × 1080")
        XCTAssertEqual(details.qualityOptions, [.best])
    }

    func testDecodesAvailableQualityOptionsInDescendingResolutionOrder() throws {
        let output = """
        {
          "title": "A public clip",
          "formats": [
            { "width": 1280, "height": 720, "ext": "mp4", "vcodec": "avc1" },
            { "width": 1920, "height": 1080, "ext": "mp4", "vcodec": "avc1" },
            { "width": 1920, "height": 1080, "ext": "mp4", "vcodec": "avc1" },
            { "width": 1920, "height": 1080, "ext": "webm", "vcodec": "vp9" },
            { "ext": "m4a", "vcodec": "none" }
          ]
        }
        """

        let details = try MediaDetails.decode(Data(output.utf8))

        XCTAssertEqual(
            details.qualityOptions,
            [
                .best,
                .resolution(width: 1920, height: 1080),
                .resolution(width: 1280, height: 720),
            ]
        )
    }
}
