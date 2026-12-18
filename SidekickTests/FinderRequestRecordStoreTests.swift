import Foundation
import XCTest

final class FinderRequestRecordStoreTests: XCTestCase {
    func testCleanupRemovesOrphanClaimsAndKeepsPendingRecordsWithinLimit() throws {
        let directory = try makeProjectTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let requestDirectoryURL = directory.appendingPathComponent("requests", isDirectory: true)
        let imageURLs = (0...FinderRequestRecordStore.maximumPendingRequestCount).map {
            URL(fileURLWithPath: "/images/image-\($0).png")
        }

        for imageURL in imageURLs {
            XCTAssertNotNil(FinderRequestRecordStore.createRequest(
                for: [imageURL],
                requestDirectoryURL: requestDirectoryURL
            ))
        }
        for index in 0..<32 {
            let claimURL = requestDirectoryURL
                .appendingPathComponent("orphan-\(index)-\(UUID().uuidString)")
                .appendingPathExtension("claim")
            try Data("abandoned claim".utf8).write(to: claimURL)
        }

        FinderRequestRecordStore.cleanupStaleRequests(requestDirectoryURL: requestDirectoryURL)

        let entries = try FileManager.default.contentsOfDirectory(
            at: requestDirectoryURL,
            includingPropertiesForKeys: nil
        )
        XCTAssertEqual(entries.filter { $0.pathExtension == "claim" }.count, 0)
        XCTAssertEqual(
            entries.filter { $0.pathExtension == "json" }.count,
            FinderRequestRecordStore.maximumPendingRequestCount
        )
    }

    func testLegacyImagePathRecordsDecodeAsTaggedImagePayload() throws {
        let directory = try makeProjectTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let requestDirectoryURL = directory.appendingPathComponent("requests", isDirectory: true)
        let imageURL = directory.appendingPathComponent("legacy-image.png")
        let requestID = UUID().uuidString.lowercased()
        try FileManager.default.createDirectory(
            at: requestDirectoryURL,
            withIntermediateDirectories: true
        )
        let legacyRecord = try JSONSerialization.data(withJSONObject: ["imagePaths": [imageURL.path]])
        try legacyRecord.write(
            to: requestDirectoryURL.appendingPathComponent(requestID).appendingPathExtension("json")
        )
        var components = URLComponents()
        components.scheme = FinderImageBackgroundRemovalRequestURL.scheme
        components.host = "remove-background"
        components.queryItems = [URLQueryItem(name: "request", value: requestID)]
        let requestURL = try XCTUnwrap(components.url)

        let request = try XCTUnwrap(FinderImageBackgroundRemovalRequestURL.request(
            from: requestURL,
            requestDirectoryURL: requestDirectoryURL
        ))

        XCTAssertEqual(request.imageURLs, [imageURL.standardizedFileURL])
        XCTAssertNil(FinderImageBackgroundRemovalRequestURL.request(
            from: requestURL,
            requestDirectoryURL: requestDirectoryURL
        ))
    }

    private func makeProjectTemporaryDirectory() throws -> URL {
        let repositoryRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let testRoot = repositoryRoot.appendingPathComponent("build/test-tmp", isDirectory: true)
        let directory = testRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}
