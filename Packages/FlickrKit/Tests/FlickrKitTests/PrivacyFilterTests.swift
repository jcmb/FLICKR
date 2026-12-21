import XCTest
@testable import FlickrKit

final class PrivacyFilterTests: XCTestCase {
    func testPublicAlwaysAllowedWhenCeilingAtLeastPublic() {
        let photo = FlickrPhoto(id: "1", isPublic: true)
        XCTAssertTrue(photo.passes(.publicOnly))
        XCTAssertTrue(photo.passes(.friendsAndFamily))
        XCTAssertTrue(photo.passes(.completelyPrivate))
    }

    func testCompletelyPrivateOnlyAtLevel5() {
        let photo = FlickrPhoto(id: "2", isPublic: false, isFriend: false, isFamily: false)
        XCTAssertFalse(photo.passes(.publicOnly))
        XCTAssertFalse(photo.passes(.friends))
        XCTAssertFalse(photo.passes(.family))
        XCTAssertFalse(photo.passes(.friendsAndFamily))
        XCTAssertTrue(photo.passes(.completelyPrivate))
    }

    func testFriendsAndFamilyCeiling() {
        let ff = FlickrPhoto(id: "3", isPublic: false, isFriend: true, isFamily: true)
        XCTAssertTrue(ff.passes(.friendsAndFamily))
        XCTAssertFalse(ff.passes(.friends))
        XCTAssertFalse(ff.passes(.family))
    }

    func testDefaultIsFour() {
        XCTAssertEqual(PrivacyLevel.default, .friendsAndFamily)
        XCTAssertEqual(PrivacyLevel.default.rawValue, 4)
        XCTAssertEqual(PrivacyLevel.inferredFromAlbumTitle("Family"), .family)
        XCTAssertEqual(PrivacyLevel.inferredFromAlbumTitle("friends"), .friendsAndFamily)
        XCTAssertEqual(PrivacyLevel.inferredFromAlbumTitle(" Private "), .completelyPrivate)
        XCTAssertEqual(PrivacyLevel.inferredFromAlbumTitle("Work Private Backup"), .completelyPrivate)
        XCTAssertEqual(PrivacyLevel.inferredFromAlbumTitle("Vacation"), .publicOnly)
        XCTAssertNil(PrivacyLevel.inferredFromAlbumTitle(FlickrAlbum.uploadInboxTitle))
    }

    func testExactPrivacyMatch() {
        let friends = FlickrPhoto(id: "f", isPublic: false, isFriend: true, isFamily: false)
        XCTAssertTrue(friends.matchesExactly(.friends))
        XCTAssertFalse(friends.matchesExactly(.friendsAndFamily))
        XCTAssertFalse(friends.passes(.friendsAndFamily, exact: true))
        XCTAssertTrue(friends.passes(.friendsAndFamily, exact: false))

        let pub = FlickrPhoto(id: "p", isPublic: true)
        XCTAssertTrue(pub.matchesExactly(.publicOnly))
        XCTAssertFalse(pub.matchesExactly(.completelyPrivate))
    }

    func testNotInAlbumFlag() {
        var bare = FlickrPhoto(id: "bare")
        XCTAssertFalse(bare.isInAnyAlbum)
        bare.albumId = "set1"
        XCTAssertTrue(bare.isInAnyAlbum)
        bare.replaceAlbumMemberships([])
        XCTAssertFalse(bare.isInAnyAlbum)
        XCTAssertTrue(bare.albumContextsFetched)
    }
}
