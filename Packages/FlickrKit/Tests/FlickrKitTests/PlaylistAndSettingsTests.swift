import XCTest
@testable import FlickrKit

final class PlaylistAndSettingsTests: XCTestCase {
    func testDwellFloor() {
        var settings = AppSettings(dwellSeconds: 5, testMode: false)
        settings.normalizeDwell()
        XCTAssertEqual(settings.dwellSeconds, 15)
        XCTAssertEqual(settings.effectiveDwellSeconds, 15)
    }

    func testTestModeAllowsShortDwell() {
        var settings = AppSettings(dwellSeconds: 2, testMode: true)
        settings.normalizeDwell()
        XCTAssertEqual(settings.dwellSeconds, 2)
        XCTAssertEqual(settings.effectiveDwellSeconds, 2)
    }

    func testCacheMinimumAgeDefault() {
        let settings = AppSettings()
        XCTAssertEqual(settings.cacheMinimumAgeDays, 3)
        XCTAssertEqual(settings.cacheMinimumRetention, 3 * 24 * 60 * 60)
        XCTAssertEqual(settings.cacheFreeSpacePercent, 80)
    }

    func testCacheFreeSpacePercentClamped() {
        var settings = AppSettings(cacheFreeSpacePercent: 5)
        XCTAssertEqual(settings.cacheFreeSpacePercent, 10)
        settings.cacheFreeSpacePercent = 95
        settings.normalizeDwell()
        XCTAssertEqual(settings.cacheFreeSpacePercent, 80)
        let budget = AppSettings.suggestedCacheBudgetBytes(
            volumeAvailableBytes: 10_000_000_000,
            freeSpacePercent: 50
        )
        XCTAssertEqual(budget, 5_000_000_000)
    }

    func testPercentTowardTwoGigabyteTarget() {
        // 40 GB free → 5% ≈ 2 GB (clamped into 10…80, so minimum 10%).
        let percent = AppSettings.percentTowardTargetBudget(
            volumeAvailableBytes: 40_000_000_000,
            targetBytes: AppSettings.targetDefaultCacheBudgetBytes
        )
        XCTAssertEqual(percent, 10)
        let largeDisk = AppSettings.percentTowardTargetBudget(
            volumeAvailableBytes: 10_000_000_000,
            targetBytes: AppSettings.targetDefaultCacheBudgetBytes
        )
        XCTAssertEqual(largeDisk, 22)
    }

    func testNewestFirstOrder() {
        let older = FlickrPhoto(id: "a", dateTaken: Date(timeIntervalSince1970: 100))
        let newer = FlickrPhoto(id: "b", dateTaken: Date(timeIntervalSince1970: 200))
        let list = PlaylistBuilder.build(photos: [older, newer], order: .newestFirst)
        XCTAssertEqual(list.map(\.id), ["b", "a"])
    }

    func testAlbumOrderStartsAtLowestIndex() {
        let mid = FlickrPhoto(id: "mid", albumId: "alb", albumIndex: 5, albumTitle: "Trip")
        let first = FlickrPhoto(id: "first", albumId: "alb", albumIndex: 0, albumTitle: "Trip")
        let second = FlickrPhoto(id: "second", albumId: "alb", albumIndex: 1, albumTitle: "Trip")
        let list = PlaylistBuilder.build(photos: [mid, first, second], order: .albumOrder, albumID: "alb")
        XCTAssertEqual(list.map(\.id), ["first", "second", "mid"])
    }

    func testAlbumOrderUsesPerAlbumPositions() {
        // Shared legacy albumIndex would put these wrong for album "alb".
        var a = FlickrPhoto(id: "a", albumId: "other", albumIndex: 0, albumTitle: "Other")
        var b = FlickrPhoto(id: "b", albumId: "other", albumIndex: 1, albumTitle: "Other")
        var c = FlickrPhoto(id: "c", albumId: "other", albumIndex: 2, albumTitle: "Other")
        a.setAlbumPosition(2, for: "alb", title: "Trip")
        b.setAlbumPosition(0, for: "alb", title: "Trip")
        c.setAlbumPosition(1, for: "alb", title: "Trip")
        let list = PlaylistBuilder.build(photos: [a, b, c], order: .albumOrder, albumID: "alb")
        XCTAssertEqual(list.map(\.id), ["b", "c", "a"])
    }

    func testAlbumOrderFollowsExplicitPhotosetSequence() {
        let photos = [
            FlickrPhoto(id: "a", albumId: "alb", albumIndex: 0),
            FlickrPhoto(id: "b", albumId: "alb", albumIndex: 1),
            FlickrPhoto(id: "c", albumId: "alb", albumIndex: 2)
        ]
        let list = PlaylistBuilder.build(
            photos: photos,
            order: .albumOrder,
            albumID: "alb",
            albumPhotoOrder: ["c", "a", "b"]
        )
        XCTAssertEqual(list.map(\.id), ["c", "a", "b"])
    }

    func testImageSizePrefersH() {
        let photo = FlickrPhoto(
            id: "x",
            urlH: "https://example.com/h.jpg",
            urlB: "https://example.com/b.jpg"
        )
        XCTAssertEqual(ImageSizePicker.preferredURL(for: photo)?.absoluteString, "https://example.com/h.jpg")
        XCTAssertEqual(ImageSizePicker.sizeLabel(for: photo), "h")
    }

    func testPhotosWithout1080SizesAreNotPreferred() {
        let tiny = FlickrPhoto(id: "tiny")
        XCTAssertFalse(ImageSizePicker.hasPreferredSize(tiny))
        XCTAssertNil(ImageSizePicker.preferredURL(for: tiny))
    }

    func testRandomPlaylistWeightsByFrequency() {
        let rare = FlickrPhoto(id: "rare", playbackFrequency: .lessOften)
        let normal = FlickrPhoto(id: "normal", playbackFrequency: .normal)
        let hot = FlickrPhoto(id: "hot", playbackFrequency: .more3)
        let list = PlaylistBuilder.build(photos: [rare, normal, hot], order: .random, shuffleSeed: 42)
        let counts = Dictionary(grouping: list, by: \.id).mapValues(\.count)
        XCTAssertEqual(counts["rare"], PlaybackFrequency.lessOften.weight)
        XCTAssertEqual(counts["normal"], PlaybackFrequency.normal.weight)
        XCTAssertEqual(counts["hot"], PlaybackFrequency.more3.weight)
    }

    func testFrequencyDecreaseHidesFromLessOften() {
        XCTAssertEqual(PlaybackFrequency.lessOften.decreased(), .hide)
        XCTAssertEqual(PlaybackFrequency.normal.decreased(), .frequency(.lessOften))
        XCTAssertEqual(PlaybackFrequency.more.increased(), .more2)
        XCTAssertNil(PlaybackFrequency.more3.increased())
    }

    func testMetadataRowsOmitExcludedFields() {
        let photo = FlickrPhoto(
            id: "p",
            title: "T",
            dateUpload: Date(),
            license: 0,
            media: "photo",
            lastUpdate: Date(),
            camera: "X"
        )
        let labels = photo.metadataRows().map(\.label)
        XCTAssertFalse(labels.contains("Media"))
        XCTAssertFalse(labels.contains("Photo ID"))
        XCTAssertFalse(labels.contains("Uploaded"))
        XCTAssertFalse(labels.contains("Updated"))
        XCTAssertFalse(labels.contains("License"))
        XCTAssertFalse(labels.contains("Cached size"))
        XCTAssertFalse(labels.contains("Latitude"))
        XCTAssertFalse(labels.contains("Longitude"))
        XCTAssertTrue(labels.contains("Camera"))
        XCTAssertTrue(labels.contains("Playback"))
    }

    func testLocationDMSFormat() {
        let text = LocationFormat.dms(latitude: 39.739236, longitude: -104.990251)
        XCTAssertTrue(text.contains("N"))
        XCTAssertTrue(text.contains("W"))
        XCTAssertTrue(text.contains("°"))
    }

    func testHybridLocationRows() {
        let photo = FlickrPhoto(
            id: "g",
            latitude: 39.739236,
            longitude: -104.990251,
            placeName: "Denver, Colorado, United States"
        )
        let labels = photo.metadataRows().map(\.label)
        XCTAssertTrue(labels.contains("Location"))
        XCTAssertTrue(labels.contains("Coordinates"))
        XCTAssertFalse(labels.contains("Latitude"))
        XCTAssertEqual(
            photo.metadataRows().first(where: { $0.label == "Location" })?.value,
            "Denver, Colorado, United States"
        )
    }

    func testAlbumNamesInMetadataRows() {
        var photo = FlickrPhoto(id: "a", albumId: "1", albumTitle: "Trip")
        photo.mergeAlbumMemberships([
            PhotoAlbumMembership(id: "1", title: "Trip"),
            PhotoAlbumMembership(id: "2", title: "Favorites")
        ])
        let rows = photo.metadataRows()
        XCTAssertEqual(rows.first(where: { $0.label == "Albums" })?.value, "Favorites, Trip")
        XCTAssertFalse(rows.contains(where: { $0.label == "Album" && $0.value == "1" }))
    }

    func testListSyncMergeDoesNotMarkContextsFetched() {
        var photo = FlickrPhoto(id: "a")
        XCTAssertFalse(photo.albumContextsFetched)
        photo.mergeAlbumMemberships([
            PhotoAlbumMembership(id: "upload", title: FlickrAlbum.uploadInboxTitle)
        ])
        XCTAssertFalse(photo.albumContextsFetched)
        photo.replaceAlbumMemberships([])
        XCTAssertTrue(photo.albumContextsFetched)
        XCTAssertTrue(photo.albumMemberships.isEmpty)
    }

    func testRemoveAlbumMembershipKeepsOtherAlbumsAndDoesNotMarkFetched() {
        var photo = FlickrPhoto(id: "a", albumId: "upload", albumTitle: FlickrAlbum.uploadInboxTitle)
        photo.mergeAlbumMemberships([
            PhotoAlbumMembership(id: "upload", title: FlickrAlbum.uploadInboxTitle),
            PhotoAlbumMembership(id: "trip", title: "Trip")
        ])
        XCTAssertFalse(photo.albumContextsFetched)
        photo.removeAlbumMembership(id: "upload")
        XCTAssertFalse(photo.albumContextsFetched)
        XCTAssertFalse(photo.belongsToAlbum(id: "upload"))
        XCTAssertTrue(photo.belongsToAlbum(id: "trip"))
        XCTAssertEqual(photo.albumId, "trip")
        XCTAssertEqual(photo.albumTitle, "Trip")
    }

    func testNotInAlbumForcesOrderedPlayback() {
        var settings = AppSettings(order: .random, notInAlbumOnly: true)
        XCTAssertEqual(settings.effectivePlaybackOrder, .newestFirst)
        settings.order = .oldestFirst
        XCTAssertEqual(settings.effectivePlaybackOrder, .oldestFirst)
    }

    func testNotInAlbumOnlyRequiresPhotostream() {
        var settings = AppSettings(
            source: .album(id: "1", title: "Trip"),
            notInAlbumOnly: true
        )
        XCTAssertFalse(settings.notInAlbumOnly)
        XCTAssertFalse(settings.effectiveNotInAlbumOnly)

        settings.source = .photostream
        settings.notInAlbumOnly = true
        settings.normalizeDwell()
        XCTAssertTrue(settings.effectiveNotInAlbumOnly)
    }

    func testFormatTagsForAPIQuotesMultiWord() {
        let formatted = PhotoSyncService.formatTagsForAPI(["sunset", "red rocks", "trail"])
        XCTAssertEqual(formatted, "sunset \"red rocks\" trail")
    }

    func testApplyTagDetailsSyncsStringLists() {
        var photo = FlickrPhoto(id: "t", tags: ["old"])
        photo.applyTagDetails([
            PhotoTag(id: "1", raw: "new", isMachineTag: false),
            PhotoTag(id: "2", raw: "geo:lat=1", isMachineTag: true)
        ])
        XCTAssertEqual(photo.tags, ["new"])
        XCTAssertEqual(photo.machineTags, ["geo:lat=1"])
        XCTAssertEqual(photo.tagDetails.count, 2)
    }
}
