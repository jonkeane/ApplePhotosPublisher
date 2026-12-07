-- Run from the repository root. These tests never access Lightroom or Photos.
local modules = {}
function import(name) return assert(modules[name], name) end
_PLUGIN = { path = '/plugin' }

local albumName = '-Été & "Pens" <2026> $(touch never-run)'
local capturedArguments
local stubs = {
    ['lib/Shell'] = { executeAppWithOutput = function(_, arguments)
        capturedArguments = arguments
        return 0, '<success/>', '', { state = 'exited', exitCode = 0, rawStatus = 0 }
    end },
    ['lib/XML'] = { parseBatchImportResult = function() return { status = 'success', results = {} } end },
    ['lib/Logger'] = { info = function() end, error = function() end },
}
package.loaded.PluginModuleLoader = function(name) return assert(stubs[name], name) end
modules.LrFileUtils = { delete = function(path) os.remove(path) end }
modules.LrPathUtils = {
    child = function(parent, child) return parent .. '/' .. child end,
    getStandardFilePath = function() return '/tmp' end,
}
modules.LrDate = { currentTime = function() return 'album-test-' .. tostring(os.time()) end }
modules.LrXml = { createXmlBuilder = function()
    return {
        beginBlock = function() end, endBlock = function() end, tag = function() end,
        serialize = function() return '<manifest><photos/></manifest>' end,
    }
end }
local Importer = dofile('ApplePhotosPublisher.lrplugin/lib/Importer.lua')
assert(Importer.importPhotos({ { path = '/tmp/a.jpg' } }, albumName).status == 'success')
assert(capturedArguments[1] == 'import' and capturedArguments[2] == '--manifest')
assert(capturedArguments[4] == '--album-name=' .. albumName and #capturedArguments == 4)
assert(io.open(capturedArguments[3], 'r') == nil)
Importer.importPhotos({ { path = '/tmp/a.jpg' } })
assert(#capturedArguments == 3)
print('PASS: optional album argument preserves the exact name and cleans up the manifest')

local requestedAlbum
local importedPhotos
local deletedIdentifiers
local batchResult
stubs['lib/Importer'] = {
    STATUS_SUCCESS = 'success',
    importPhotos = function(photos, name)
        importedPhotos = photos
        requestedAlbum = name
        return batchResult
    end,
    deletePhotos = function(identifiers)
        deletedIdentifiers = identifiers
        return { status = 'success', deletedCount = #identifiers }
    end,
    isAuthorizationError = function() return false end,
}
stubs['lib/Time'] = { nowISO8601 = function() return 'now' end }
local catalog = { withWriteAccessDo = function(_, _, fn) fn() end }
modules.LrApplication = { activeCatalog = function() return catalog end }
modules.LrDialogs = { message = function() error('Unexpected dialog') end }
modules.LrErrors = { throwUserError = function(message) error(message) end }
modules.LrView = { bind = function(key) return key end }
local provider = dofile('ApplePhotosPublisher.lrplugin/PhotosServiceProvider.lua')
assert(provider.exportPresetFields[1].key == 'useCollectionAlbum')
assert(provider.exportPresetFields[1].default == false)

local function publish(enabled, name, results, isDefaultCollection)
    requestedAlbum, importedPhotos, deletedIdentifiers = nil, nil, nil
    batchResult = results or { status = 'success', results = {
        ['/tmp/render.jpg'] = { status = 'success', localIdentifier = 'new-id', url = 'photos://asset' },
    } }
    local properties = {}
    local rendition = {
        publishedPhotoId = 'old-id',
        photo = { setPropertyForPlugin = function(_, _, key, value) properties[key] = value end },
        waitForRender = function() return true, '/tmp/render.jpg' end,
        recordPublishedPhotoId = function(self, id) self.recordedId = id end,
        recordPublishedPhotoUrl = function(self, url) self.recordedUrl = url end,
        uploadFailed = function(self, message) self.failure = message end,
    }
    local progress = {
        isCanceled = function() return false end, setPortionComplete = function() end,
        setCaption = function() end, done = function() end,
    }
    local context = {
        propertyTable = { useCollectionAlbum = enabled },
        publishedCollectionInfo = { isDefaultCollection = isDefaultCollection or false },
        publishedCollection = name and { getName = function() return name end },
        exportSession = { countRenditions = function() return 1 end },
        configureProgress = function() return progress end,
        renditions = function() return ipairs({ rendition }) end,
    }
    provider.processRenderedPhotos(nil, context)
    return rendition, properties
end

local rendition, properties = publish(true, albumName)
assert(requestedAlbum == albumName)
assert(importedPhotos[1].previousIdentifier == 'old-id')
assert(rendition.recordedId == 'new-id' and properties.photosLocalIdentifier == 'new-id')
assert(deletedIdentifiers[1] == 'old-id')
rendition, properties = publish(true, 'Apple Photos', nil, true)
assert(requestedAlbum == nil and importedPhotos[1].path == '/tmp/render.jpg')
assert(rendition.recordedId == 'new-id' and properties.photosLocalIdentifier == 'new-id')
assert(deletedIdentifiers[1] == 'old-id')
publish(true, 'Renamed Default Collection', nil, true)
assert(requestedAlbum == nil and importedPhotos)
publish(true, nil, nil, true)
assert(requestedAlbum == nil and importedPhotos)
-- A user-created collection with the default name still targets its own album.
publish(true, 'Apple Photos')
assert(requestedAlbum == 'Apple Photos')
publish(false, 'Pens')
assert(requestedAlbum == nil)
publish(nil, 'Pens')
assert(requestedAlbum == nil)
print('PASS: collection albums, default collection exception after rename, saved option off, and replacement cleanup')

rendition, properties = publish(true, 'Pens', {
    status = 'error', errorCode = 'ALBUM_SETUP_FAILED', errorMessage = 'Multiple albums have this name',
})
assert(rendition.failure == 'Multiple albums have this name')
assert(not rendition.recordedId and not properties.photosLocalIdentifier and not deletedIdentifiers)
rendition = publish(true, 'Pens', { status = 'success', results = {
    ['/tmp/render.jpg'] = { status = 'error', errorCode = 'ALBUM_NOT_FOUND', errorMessage = 'Album disappeared' },
} })
assert(rendition.failure == 'Album disappeared')
assert(not rendition.recordedId and not deletedIdentifiers)
for _, name in ipairs({ '', '   ' }) do
    assert(not pcall(publish, true, name))
    assert(not importedPhotos and not deletedIdentifiers)
end
assert(not pcall(publish, true, nil))
assert(not importedPhotos and not deletedIdentifiers)
print('PASS: album setup, membership, and collection-name failures keep the previous published asset')
