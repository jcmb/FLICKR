import XCTest
@testable import FlickrKit
import CoreGraphics

final class DuplicateDetectorTests: XCTestCase {
    func testCandidateKeyUsesDateTakenAndNormalizedTitle() {
        let taken = Date(timeIntervalSince1970: 1_700_000_000)
        let a = FlickrPhoto(id: "1", title: "  Café ", dateTaken: taken)
        let b = FlickrPhoto(id: "2", title: "cafe", dateTaken: taken)
        XCTAssertEqual(
            DuplicateDetector.candidateKey(for: a),
            DuplicateDetector.candidateKey(for: b)
        )
    }

    func testCandidateKeyNilWithoutDateTakenAndEmptyTitle() {
        let photo = FlickrPhoto(id: "1", title: "  ", dateUpload: Date())
        XCTAssertNil(DuplicateDetector.candidateKey(for: photo))
    }

    func testCandidateGroupsRequireTwoOrMore() {
        let taken = Date(timeIntervalSince1970: 100)
        let photos = [
            FlickrPhoto(id: "a", title: "x", dateTaken: taken, dateUpload: Date(timeIntervalSince1970: 200)),
            FlickrPhoto(id: "b", title: "x", dateTaken: taken, dateUpload: Date(timeIntervalSince1970: 300)),
            FlickrPhoto(id: "c", title: "solo", dateTaken: Date(timeIntervalSince1970: 999))
        ]
        let groups = DuplicateDetector.candidateGroups(from: photos)
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0].map(\.id), ["b", "a"])
    }

    func testHammingDistance() {
        XCTAssertEqual(ImageFingerprint.hammingDistance(0, 0), 0)
        XCTAssertEqual(ImageFingerprint.hammingDistance(0b1111, 0b0000), 4)
        XCTAssertEqual(ImageFingerprint.hammingDistance(0b1010, 0b1000), 1)
    }

    func testConfirmedClustersByFingerprint() {
        let taken = Date(timeIntervalSince1970: 50)
        let photos = [
            FlickrPhoto(id: "keep", title: "shot", dateTaken: taken, dateUpload: Date(timeIntervalSince1970: 90)),
            FlickrPhoto(id: "dup", title: "shot", dateTaken: taken, dateUpload: Date(timeIntervalSince1970: 80)),
            FlickrPhoto(id: "other", title: "shot", dateTaken: taken, dateUpload: Date(timeIntervalSince1970: 70))
        ]
        let groups = DuplicateDetector.candidateGroups(from: photos)
        // keep≈dup (distance 1), other far away
        let fingerprints: [String: UInt64] = [
            "keep": 0b0000_1111,
            "dup": 0b0000_1110,
            "other": 0b1111_0000
        ]
        let clusters = DuplicateDetector.confirmedClusters(
            candidateGroups: groups,
            fingerprints: fingerprints,
            maxHamming: 2
        )
        XCTAssertEqual(clusters.count, 1)
        XCTAssertEqual(clusters[0].keepID, "keep")
        XCTAssertEqual(clusters[0].removeIDs, ["dup"])
    }

    func testDHashStableOnSyntheticImage() throws {
        let data = try makeGrayJPEG(width: 64, height: 48, leftDark: true)
        let hash1 = try ImageFingerprint.dHash(from: data)
        let hash2 = try ImageFingerprint.dHash(from: data)
        XCTAssertEqual(hash1, hash2)

        let flipped = try makeGrayJPEG(width: 64, height: 48, leftDark: false)
        let hash3 = try ImageFingerprint.dHash(from: flipped)
        XCTAssertGreaterThan(ImageFingerprint.hammingDistance(hash1, hash3), 5)
    }

    private func makeGrayJPEG(width: Int, height: Int, leftDark: Bool) throws -> Data {
        var pixels = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let dark = leftDark ? x < width / 2 : x >= width / 2
                pixels[y * width + x] = dark ? 20 : 220
            }
        }
        let colorSpace = CGColorSpaceCreateDeviceGray()
        guard let context = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ), let image = context.makeImage() else {
            throw FlickrError.decoding("test image")
        }
        let mutable = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            mutable, "public.jpeg" as CFString, 1, nil
        ) else {
            throw FlickrError.decoding("jpeg dest")
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw FlickrError.decoding("jpeg finalize")
        }
        return mutable as Data
    }
}
