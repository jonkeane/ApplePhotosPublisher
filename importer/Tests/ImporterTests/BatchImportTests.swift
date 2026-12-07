import Foundation
import Testing
@testable import lrphotosimporter

/// Tests for the batch import workflow in ``ImportCommand/executeBatchImport(photoKit:photos:)``.
@Suite("BatchImport")
struct BatchImportTests {

    /// Parses an XML result string and returns the root element.
    private func parseResult(_ xml: String) throws -> XMLElement {
        let doc = try XMLDocument(xmlString: xml)
        return try #require(doc.rootElement())
    }

    @Test func emptyPhotos() async throws {
        let mock = MockPhotoLibrary()
        let cmd = ImportCommand()
        let xml = await cmd.executeBatchImport(photoKit: mock, photos: [], albumName: "Pens")
        let root = try parseResult(xml)
        #expect(root.name == "batchImportResult")
        #expect(root.elements(forName: "status").first?.stringValue == "success")
        let results = try #require(root.elements(forName: "results").first)
        #expect(results.elements(forName: "result").isEmpty)
        #expect(!mock.ensureWriteAccessCalled)
        #expect(mock.findOrCreateAlbumCalls.isEmpty)
    }

    @Test func authFailurePhotoKitError() async throws {
        let mock = MockPhotoLibrary()
        mock.ensureWriteAccessError = PhotoKitError.writeAuthorizationDenied

        let cmd = ImportCommand()
        let photos = [ManifestPhoto(path: "/tmp/a.jpg", previousIdentifier: nil)]
        let xml = await cmd.executeBatchImport(photoKit: mock, photos: photos, albumName: "Pens")
        let root = try parseResult(xml)
        #expect(root.elements(forName: "status").first?.stringValue == "error")
        #expect(root.elements(forName: "errorCode").first?.stringValue == "WRITE_AUTH_DENIED")
        #expect(mock.importPhotoCalls.isEmpty)
        #expect(mock.findOrCreateAlbumCalls.isEmpty)
    }

    @Test func authFailureLimitedAccess() async throws {
        let mock = MockPhotoLibrary()
        mock.ensureWriteAccessError = PhotoKitError.writeAuthorizationLimited

        let cmd = ImportCommand()
        let photos = [ManifestPhoto(path: "/tmp/a.jpg", previousIdentifier: nil)]
        let xml = await cmd.executeBatchImport(photoKit: mock, photos: photos)
        let root = try parseResult(xml)
        #expect(root.elements(forName: "status").first?.stringValue == "error")
        #expect(root.elements(forName: "errorCode").first?.stringValue == "WRITE_AUTH_LIMITED")
        let message = try #require(root.elements(forName: "errorMessage").first?.stringValue)
        #expect(message.contains("Full Access"))
        #expect(mock.importPhotoCalls.isEmpty)
    }

    @Test func authFailureGenericError() async throws {
        let mock = MockPhotoLibrary()
        mock.ensureWriteAccessError = NSError(domain: "test", code: 42, userInfo: [
            NSLocalizedDescriptionKey: "something went wrong"
        ])

        let cmd = ImportCommand()
        let photos = [ManifestPhoto(path: "/tmp/a.jpg", previousIdentifier: nil)]
        let xml = await cmd.executeBatchImport(photoKit: mock, photos: photos)
        let root = try parseResult(xml)
        #expect(root.elements(forName: "status").first?.stringValue == "error")
        #expect(root.elements(forName: "errorCode").first?.stringValue == "AUTH_ERROR")
        #expect(mock.importPhotoCalls.isEmpty)
    }

    @Test func multiplePhotos() async throws {
        let tmpDir = FileManager.default.temporaryDirectory
        let file1 = tmpDir.appendingPathComponent("batch-\(UUID()).jpg")
        let file2 = tmpDir.appendingPathComponent("batch-\(UUID()).jpg")
        try Data([0xFF, 0xD8]).write(to: file1)
        try Data([0xFF, 0xD8]).write(to: file2)
        defer {
            try? FileManager.default.removeItem(at: file1)
            try? FileManager.default.removeItem(at: file2)
        }

        let mock = MockPhotoLibrary()
        mock.importPhotoReturn = "new-id"

        let cmd = ImportCommand()
        let photos = [
            ManifestPhoto(path: file1.path, previousIdentifier: nil),
            ManifestPhoto(path: file2.path, previousIdentifier: nil)
        ]
        let xml = await cmd.executeBatchImport(photoKit: mock, photos: photos)
        let root = try parseResult(xml)
        #expect(root.elements(forName: "status").first?.stringValue == "success")
        let results = try #require(root.elements(forName: "results").first)
        let resultElements = results.elements(forName: "result")
        #expect(resultElements.count == 2)
        #expect(resultElements[0].attribute(forName: "path")?.stringValue == file1.path)
        #expect(resultElements[1].attribute(forName: "path")?.stringValue == file2.path)
        #expect(mock.ensureWriteAccessCalled)
        #expect(mock.importPhotoCalls.count == 2)
        #expect(mock.findOrCreateAlbumCalls.isEmpty)
        #expect(mock.importAlbumIdentifiers.allSatisfy { $0 == nil })
    }

    @Test func mixOfSuccessAndFailure() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("batch-\(UUID()).jpg")
        try Data([0xFF, 0xD8]).write(to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let mock = MockPhotoLibrary()
        mock.importPhotoReturn = "new-id"

        let cmd = ImportCommand()
        let photos = [
            ManifestPhoto(path: tmp.path, previousIdentifier: nil),
            ManifestPhoto(path: "/nonexistent/missing.jpg", previousIdentifier: nil)
        ]
        let xml = await cmd.executeBatchImport(photoKit: mock, photos: photos)
        let root = try parseResult(xml)
        #expect(root.elements(forName: "status").first?.stringValue == "success")
        let results = try #require(root.elements(forName: "results").first)
        let resultElements = results.elements(forName: "result")
        #expect(resultElements.count == 2)
        #expect(resultElements[0].elements(forName: "status").first?.stringValue == "success")
        #expect(resultElements[1].elements(forName: "status").first?.stringValue == "error")
        #expect(resultElements[1].elements(forName: "errorCode").first?.stringValue == "FILE_NOT_FOUND")
    }

    @Test func withPreviousIdentifiers() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("batch-\(UUID()).jpg")
        try Data([0xFF, 0xD8]).write(to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let mock = MockPhotoLibrary()
        mock.importPhotoReturn = "new-id"
        mock.isFavoriteReturn = true
        mock.albumsToReturn = [AlbumMembership(uuid: "alb-1", title: "Vacation")]

        let cmd = ImportCommand()
        let photos = [ManifestPhoto(path: tmp.path, previousIdentifier: "prev-id")]
        let xml = await cmd.executeBatchImport(photoKit: mock, photos: photos)
        let root = try parseResult(xml)
        let results = try #require(root.elements(forName: "results").first)
        let resultElements = results.elements(forName: "result")
        #expect(resultElements.count == 1)
        #expect(resultElements[0].elements(forName: "status").first?.stringValue == "success")
        #expect(resultElements[0].elements(forName: "localIdentifier").first?.stringValue == "new-id")
        #expect(resultElements[0].elements(forName: "favoriteRestored").first?.stringValue == "true")
        let albumsRestored = try #require(resultElements[0].elements(forName: "albumsRestored").first)
        let albums = albumsRestored.elements(forName: "album")
        #expect(albums.count == 1)
        #expect(albums[0].elements(forName: "identifier").first?.stringValue == "alb-1")
    }

    @Test func collectionAlbumAppliesToEveryPhotoAndPreservesOtherAlbums() async throws {
        let file1 = FileManager.default.temporaryDirectory.appendingPathComponent("batch-\(UUID()).jpg")
        let file2 = FileManager.default.temporaryDirectory.appendingPathComponent("batch-\(UUID()).jpg")
        try Data([0xFF, 0xD8]).write(to: file1)
        try Data([0xFF, 0xD8]).write(to: file2)
        defer {
            try? FileManager.default.removeItem(at: file1)
            try? FileManager.default.removeItem(at: file2)
        }

        let mock = MockPhotoLibrary()
        mock.isFavoriteReturn = true
        mock.albumsToReturn = [
            AlbumMembership(uuid: mock.findOrCreateAlbumReturn, title: "Pens"),
            AlbumMembership(uuid: "other-album", title: "Favorites from Lightroom")
        ]
        let photos = [
            ManifestPhoto(path: file1.path, previousIdentifier: "previous-id"),
            ManifestPhoto(path: file2.path, previousIdentifier: nil)
        ]
        let xml = await ImportCommand().executeBatchImport(photoKit: mock, photos: photos, albumName: "Pens")
        let root = try parseResult(xml)
        let results = try #require(root.elements(forName: "results").first)
        let entries = results.elements(forName: "result")
        #expect(entries.count == 2)
        #expect(entries.allSatisfy { $0.elements(forName: "status").first?.stringValue == "success" })
        #expect(mock.findOrCreateAlbumCalls == ["Pens"])
        #expect(mock.importAlbumIdentifiers == [mock.findOrCreateAlbumReturn, mock.findOrCreateAlbumReturn])
        // The target album is already part of asset creation, so it isn't added twice.
        #expect(mock.addAssetCalls.count == 1)
        #expect(mock.addAssetCalls.first?.1 == "other-album")
        #expect(mock.setFavoriteCalls.count == 1)
        #expect(entries[0].elements(forName: "favoriteRestored").first?.stringValue == "true")
        let restored = try #require(entries[0].elements(forName: "albumsRestored").first)
        #expect(restored.elements(forName: "album").count == 2)
        #expect(entries[1].elements(forName: "url").first?.stringValue?.contains("albumUuid=collection-album") == true)
    }

    @Test(arguments: [
        PhotoKitError.albumSetupFailed(title: "Pens", reason: "Multiple albums have this name"),
        NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "Photos is unavailable"]) as Error
    ])
    func albumSetupFailureDoesNotImportOrReplacePhotos(error: Error) async throws {
        let mock = MockPhotoLibrary()
        mock.findOrCreateAlbumError = error
        let photos = [ManifestPhoto(path: "/tmp/a.jpg", previousIdentifier: "keep-this-id")]
        let xml = await ImportCommand().executeBatchImport(photoKit: mock, photos: photos, albumName: "Pens")
        let root = try parseResult(xml)
        #expect(root.elements(forName: "status").first?.stringValue == "error")
        #expect(root.elements(forName: "errorCode").first?.stringValue == "ALBUM_SETUP_FAILED")
        #expect(mock.ensureWriteAccessCalled)
        #expect(mock.findOrCreateAlbumCalls == ["Pens"])
        #expect(mock.importPhotoCalls.isEmpty)
        #expect(mock.fetchAlbumsCalls.isEmpty)
    }

    @Test func targetAlbumImportFailureIsReportedPerPhoto() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("batch-\(UUID()).jpg")
        try Data([0xFF, 0xD8]).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let mock = MockPhotoLibrary()
        mock.importPhotoError = PhotoKitError.albumNotFound(identifier: mock.findOrCreateAlbumReturn)
        let photos = [ManifestPhoto(path: file.path, previousIdentifier: "keep-this-id")]
        let xml = await ImportCommand().executeBatchImport(photoKit: mock, photos: photos, albumName: "Pens")
        let root = try parseResult(xml)
        let results = try #require(root.elements(forName: "results").first)
        let entry = try #require(results.elements(forName: "result").first)
        #expect(entry.elements(forName: "status").first?.stringValue == "error")
        #expect(entry.elements(forName: "errorCode").first?.stringValue == "ALBUM_NOT_FOUND")
        #expect(entry.elements(forName: "localIdentifier").isEmpty)
        #expect(mock.addAssetCalls.isEmpty)
    }

    @Test(arguments: ["Pens", "Été & \"Pens\" <2026>", "-Pens = $(touch never-run)"])
    func parsesAlbumNameOption(name: String) throws {
        let command = try ImportCommand.parse(["--manifest", "/tmp/photos.xml", "--album-name=\(name)"])
        #expect(command.albumName == name)
    }
}
