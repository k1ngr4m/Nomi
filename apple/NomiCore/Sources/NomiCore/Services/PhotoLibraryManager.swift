import Foundation
import CoreGraphics
#if os(iOS)
import Photos
import UIKit
#endif

public enum PhotoLibraryServiceError: LocalizedError, Sendable {
    case unavailableOnDevice
    case permissionDenied
    case assetNotFound
    case exportFailed(String)
    case saveFailed(String)

    public var errorDescription: String? {
        switch self {
        case .unavailableOnDevice:
            return "Photos 仅支持在 iPhone 上连接与访问，Mac 暂不支持。"
        case .permissionDenied:
            return "尚未获得照片图库访问权限，请在系统设置中允许 Nomi 访问照片。"
        case .assetNotFound:
            return "未找到对应的照片，可能已被删除或移除授权范围。"
        case let .exportFailed(msg):
            return "读取照片失败：\(msg)"
        case let .saveFailed(msg):
            return "保存照片到相册失败：\(msg)"
        }
    }
}

private final class PhotoContinuationGuard: @unchecked Sendable {
    private let lock = NSLock()
    private var hasResumed = false

    func tryClaim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !hasResumed else { return false }
        hasResumed = true
        return true
    }
}

#if os(iOS)
private final class PhotoLibraryChangeProxy: NSObject, PHPhotoLibraryChangeObserver, @unchecked Sendable {
    private let onChanged: @Sendable () async -> Void

    init(onChanged: @escaping @Sendable () async -> Void) {
        self.onChanged = onChanged
        super.init()
    }

    func photoLibraryDidChange(_ changeInstance: PHChange) {
        Task {
            await onChanged()
        }
    }
}
#endif

public actor PhotoLibraryManager {
    #if os(iOS)
    private var changeProxy: PhotoLibraryChangeProxy?
    #endif

    public init() {}

    public func startChangeObserver(onChanged: @escaping @Sendable () async -> Void) {
        #if os(iOS)
        guard changeProxy == nil else { return }
        let auth = Self.mapStatus(PHPhotoLibrary.authorizationStatus(for: .readWrite))
        guard auth.isConnected else { return }
        let proxy = PhotoLibraryChangeProxy(onChanged: onChanged)
        changeProxy = proxy
        PHPhotoLibrary.shared().register(proxy)
        #endif
    }

    public func stopChangeObserver() {
        #if os(iOS)
        if let proxy = changeProxy {
            PHPhotoLibrary.shared().unregisterChangeObserver(proxy)
            changeProxy = nil
        }
        #endif
    }

    public nonisolated var isAvailable: Bool {
        #if os(iOS)
        return true
        #else
        return false
        #endif
    }

    public nonisolated func currentAuthorizationState() -> PhotosAuthorizationState {
        #if os(iOS)
        return Self.mapStatus(PHPhotoLibrary.authorizationStatus(for: .readWrite))
        #else
        return .unsupported
        #endif
    }

    public func requestReadWriteAuthorization() async -> PhotosAuthorizationState {
        #if os(iOS)
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        return Self.mapStatus(status)
        #else
        return .unsupported
        #endif
    }

    public func fetchLibrarySnapshot(
        deviceID: String,
        deviceName: String,
        osVersion: String
    ) async throws -> PhotosSyncDraft {
        #if os(iOS)
        let auth = Self.mapStatus(PHPhotoLibrary.authorizationStatus(for: .readWrite))
        guard auth.isConnected else {
            throw PhotoLibraryServiceError.permissionDenied
        }

        let imageOptions = PHFetchOptions()
        imageOptions.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
        let images = PHAsset.fetchAssets(with: imageOptions)

        let videoOptions = PHFetchOptions()
        videoOptions.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.video.rawValue)
        let videos = PHAsset.fetchAssets(with: videoOptions)

        let favOptions = PHFetchOptions()
        favOptions.predicate = NSPredicate(format: "isFavorite == YES")
        let favorites = PHAsset.fetchAssets(with: favOptions)

        let shotOptions = PHFetchOptions()
        shotOptions.predicate = NSPredicate(
            format: "(mediaSubtypes & %d) != 0",
            PHAssetMediaSubtype.photoScreenshot.rawValue
        )
        let screenshots = PHAsset.fetchAssets(with: shotOptions)

        let earliestOptions = PHFetchOptions()
        earliestOptions.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        earliestOptions.fetchLimit = 1
        let earliestDate = PHAsset.fetchAssets(with: earliestOptions).firstObject?.creationDate

        let latestOptions = PHFetchOptions()
        latestOptions.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        latestOptions.fetchLimit = 1
        let latestDate = PHAsset.fetchAssets(with: latestOptions).firstObject?.creationDate

        var albums: [PhotoAlbumSummary] = []
        var seenTitles: Set<String> = []

        // User-created albums first
        let userAlbums = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
        userAlbums.enumerateObjects { collection, _, _ in
            let title = (collection.localizedTitle ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { return }
            let count = PHAsset.fetchAssets(in: collection, options: nil).count
            guard count > 0 else { return }
            if seenTitles.insert(title.lowercased()).inserted {
                albums.append(
                    PhotoAlbumSummary(
                        id: collection.localIdentifier,
                        title: title,
                        assetCount: count,
                        albumType: "user"
                    )
                )
            }
        }

        // Useful smart albums
        let smartSubtypes: [PHAssetCollectionSubtype] = [
            .smartAlbumFavorites,
            .smartAlbumScreenshots,
            .smartAlbumSelfPortraits,
            .smartAlbumDepthEffect,
            .smartAlbumLivePhotos,
            .smartAlbumVideos,
            .smartAlbumPanoramas,
        ]
        for subtype in smartSubtypes {
            let smart = PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: subtype, options: nil)
            smart.enumerateObjects { collection, _, _ in
                let title = (collection.localizedTitle ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !title.isEmpty else { return }
                let count = PHAsset.fetchAssets(in: collection, options: nil).count
                guard count > 0 else { return }
                if seenTitles.insert(title.lowercased()).inserted {
                    albums.append(
                        PhotoAlbumSummary(
                            id: collection.localIdentifier,
                            title: title,
                            assetCount: count,
                            albumType: "smart"
                        )
                    )
                }
            }
        }

        albums.sort { lhs, rhs in
            if lhs.albumType != rhs.albumType {
                return lhs.albumType == "user"
            }
            return lhs.assetCount > rhs.assetCount
        }

        return PhotosSyncDraft(
            deviceID: deviceID,
            deviceName: deviceName,
            osVersion: osVersion,
            authorizationScope: auth == .limited ? "limited" : "full",
            totalPhotos: images.count,
            totalVideos: videos.count,
            favoritesCount: favorites.count,
            screenshotsCount: screenshots.count,
            albums: Array(albums.prefix(50)),
            earliestDate: earliestDate,
            latestDate: latestDate,
            syncedAt: Date()
        )
        #else
        throw PhotoLibraryServiceError.unavailableOnDevice
        #endif
    }

    public func searchAssets(action: NomiClientAction) async throws -> [LocalPhotoAssetSummary] {
        #if os(iOS)
        let auth = Self.mapStatus(PHPhotoLibrary.authorizationStatus(for: .readWrite))
        guard auth.isConnected else {
            throw PhotoLibraryServiceError.permissionDenied
        }

        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]

        var predicates: [NSPredicate] = []
        let mediaKind = (action.mediaType ?? "all").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if mediaKind == "image" || mediaKind == "photo" || mediaKind == "photos" {
            predicates.append(NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue))
        } else if mediaKind == "video" || mediaKind == "videos" {
            predicates.append(NSPredicate(format: "mediaType == %d", PHAssetMediaType.video.rawValue))
        }

        if let startDate = Self.parseFlexibleDate(action.startAt, isEnd: false) {
            predicates.append(NSPredicate(format: "creationDate >= %@", startDate as NSDate))
        }
        if let endDate = Self.parseFlexibleDate(action.endAt, isEnd: true) {
            predicates.append(NSPredicate(format: "creationDate <= %@", endDate as NSDate))
        }
        if action.favoritesOnly == true {
            predicates.append(NSPredicate(format: "isFavorite == YES"))
        }
        if action.screenshotsOnly == true {
            predicates.append(
                NSPredicate(format: "(mediaSubtypes & %d) != 0", PHAssetMediaSubtype.photoScreenshot.rawValue)
            )
        }

        if !predicates.isEmpty {
            options.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
        }

        let limit = max(1, min(30, action.limit ?? 12))
        options.fetchLimit = limit

        let fetchResult: PHFetchResult<PHAsset>
        if let albumQuery = action.album?.trimmingCharacters(in: .whitespacesAndNewlines),
           !albumQuery.isEmpty,
           let matchedCollection = Self.findCollection(matching: albumQuery)
        {
            fetchResult = PHAsset.fetchAssets(in: matchedCollection, options: options)
        } else {
            fetchResult = PHAsset.fetchAssets(with: options)
        }

        var items: [LocalPhotoAssetSummary] = []
        items.reserveCapacity(min(limit, fetchResult.count))
        fetchResult.enumerateObjects { asset, _, stop in
            let kind: LocalPhotoMediaType = asset.mediaType == .video ? .video : .image
            items.append(
                LocalPhotoAssetSummary(
                    id: asset.localIdentifier,
                    mediaType: kind,
                    creationDate: asset.creationDate,
                    duration: asset.duration,
                    pixelWidth: asset.pixelWidth,
                    pixelHeight: asset.pixelHeight,
                    isFavorite: asset.isFavorite
                )
            )
            if items.count >= limit {
                stop.pointee = true
            }
        }
        return items
        #else
        throw PhotoLibraryServiceError.unavailableOnDevice
        #endif
    }

    public func loadThumbnailData(localIdentifier: String, targetSize: CGSize) async -> Data? {
        #if os(iOS)
        let fetch = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil)
        guard let asset = fetch.firstObject else { return nil }

        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true
        options.isSynchronous = false

        let pixelSize = CGSize(
            width: max(60, targetSize.width * 2),
            height: max(60, targetSize.height * 2)
        )
        let guardBox = PhotoContinuationGuard()
        final class RequestIDBox: @unchecked Sendable {
            private let lock = NSLock()
            private var id: PHImageRequestID = PHInvalidImageRequestID
            func set(_ newID: PHImageRequestID) {
                lock.lock(); id = newID; lock.unlock()
            }
            func cancel() {
                lock.lock(); let current = id; id = PHInvalidImageRequestID; lock.unlock()
                if current != PHInvalidImageRequestID {
                    PHImageManager.default().cancelImageRequest(current)
                }
            }
        }
        let reqBox = RequestIDBox()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let reqID = PHImageManager.default().requestImage(
                    for: asset,
                    targetSize: pixelSize,
                    contentMode: .aspectFill,
                    options: options
                ) { image, info in
                    let isDegraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                    let isCancelled = (info?[PHImageCancelledKey] as? Bool) ?? false
                    if isDegraded && !isCancelled { return }
                    guard guardBox.tryClaim() else { return }
                    let jpeg = isCancelled ? nil : image?.jpegData(compressionQuality: 0.78)
                    continuation.resume(returning: jpeg)
                }
                reqBox.set(reqID)
            }
        } onCancel: {
            reqBox.cancel()
        }
        #else
        return nil
        #endif
    }

    public func loadImageAttachment(
        localIdentifier: String,
        maxDimension: CGFloat = 1600
    ) async throws -> StreamAttachmentInput {
        #if os(iOS)
        let fetch = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil)
        guard let asset = fetch.firstObject else {
            throw PhotoLibraryServiceError.assetNotFound
        }

        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .exact
        options.isNetworkAccessAllowed = true
        options.isSynchronous = false

        let targetSize = CGSize(width: maxDimension, height: maxDimension)
        let guardBox = PhotoContinuationGuard()
        final class AttachmentReqIDBox: @unchecked Sendable {
            private let lock = NSLock()
            private var id: PHImageRequestID = PHInvalidImageRequestID
            func set(_ newID: PHImageRequestID) {
                lock.lock(); id = newID; lock.unlock()
            }
            func cancel() {
                lock.lock(); let current = id; id = PHInvalidImageRequestID; lock.unlock()
                if current != PHInvalidImageRequestID {
                    PHImageManager.default().cancelImageRequest(current)
                }
            }
        }
        let reqBox = AttachmentReqIDBox()

        let jpegData: Data = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let reqID = PHImageManager.default().requestImage(
                    for: asset,
                    targetSize: targetSize,
                    contentMode: .aspectFit,
                    options: options
                ) { image, info in
                    let isDegraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                    let isCancelled = (info?[PHImageCancelledKey] as? Bool) ?? false
                    if isDegraded && !isCancelled { return }
                    guard guardBox.tryClaim() else { return }
                    if isCancelled {
                        continuation.resume(throwing: CancellationError())
                    } else if let image, let data = image.jpegData(compressionQuality: 0.82) {
                        continuation.resume(returning: data)
                    } else {
                        let errMsg = (info?[PHImageErrorKey] as? Error)?.localizedDescription ?? "无法导出照片数据"
                        continuation.resume(throwing: PhotoLibraryServiceError.exportFailed(errMsg))
                    }
                }
                reqBox.set(reqID)
            }
        } onCancel: {
            reqBox.cancel()
        }

        let dateStamp = Self.formatFilenameStamp(asset.creationDate ?? Date())
        let filename = "IMG-\(dateStamp).jpg"

        return StreamAttachmentInput(
            kind: .image,
            filename: filename,
            mimeType: "image/jpeg",
            dataBase64: jpegData.base64EncodedString(),
            sizeBytes: jpegData.count,
            previewData: jpegData
        )
        #else
        throw PhotoLibraryServiceError.unavailableOnDevice
        #endif
    }

    public func saveImageDataToLibrary(_ data: Data) async throws {
        #if os(iOS)
        var status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        if status == .notDetermined {
            status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        }
        guard status == .authorized || status == .limited else {
            throw PhotoLibraryServiceError.permissionDenied
        }
        try await PHPhotoLibrary.shared().performChanges {
            let req = PHAssetCreationRequest.forAsset()
            req.addResource(with: .photo, data: data, options: nil)
        }
        #else
        throw PhotoLibraryServiceError.unavailableOnDevice
        #endif
    }

    #if os(iOS)
    private static func mapStatus(_ status: PHAuthorizationStatus) -> PhotosAuthorizationState {
        switch status {
        case .authorized:
            return .authorized
        case .limited:
            return .limited
        case .denied:
            return .denied
        case .restricted:
            return .restricted
        case .notDetermined:
            return .notDetermined
        @unknown default:
            return .notDetermined
        }
    }

    private static func formatFilenameStamp(_ date: Date) -> String {
        let key = "com.nomi.PhotoLibraryManager.filenameDF"
        let dict = Thread.current.threadDictionary
        let df: DateFormatter
        if let cached = dict[key] as? DateFormatter {
            df = cached
        } else {
            let created = DateFormatter()
            created.locale = Locale(identifier: "en_US_POSIX")
            created.dateFormat = "yyyyMMdd-HHmmss"
            dict[key] = created
            df = created
        }
        return df.string(from: date)
    }

    private static func findCollection(matching query: String) -> PHAssetCollection? {
        let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return nil }

        // 1. Check user albums (exact then contains)
        let userAlbums = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
        var partialMatch: PHAssetCollection?
        var exactMatch: PHAssetCollection?
        userAlbums.enumerateObjects { collection, _, stop in
            let title = (collection.localizedTitle ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if title == normalized {
                exactMatch = collection
                stop.pointee = true
            } else if partialMatch == nil, !title.isEmpty, (title.contains(normalized) || normalized.contains(title)) {
                partialMatch = collection
            }
        }
        if let exactMatch { return exactMatch }

        // 2. Check smart album aliases
        let aliasMap: [(keywords: [String], subtype: PHAssetCollectionSubtype)] = [
            (["收藏", "个人收藏", "favorite", "favorites"], .smartAlbumFavorites),
            (["截屏", "截图", "screenshot", "screenshots"], .smartAlbumScreenshots),
            (["自拍", "selfie", "selfies"], .smartAlbumSelfPortraits),
            (["人像", "portrait", "portraits"], .smartAlbumDepthEffect),
            (["实况", "live photo", "live photos"], .smartAlbumLivePhotos),
            (["视频", "video", "videos"], .smartAlbumVideos),
            (["全景", "panorama", "panoramas"], .smartAlbumPanoramas),
            (["最近", "最近项目", "recents", "recent"], .smartAlbumUserLibrary),
        ]
        for entry in aliasMap {
            if entry.keywords.contains(where: { normalized.contains($0) }) {
                if let found = PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: entry.subtype, options: nil).firstObject {
                    return found
                }
            }
        }

        // 3. Fallback to smart album localizedTitle match
        let smartAlbums = PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: .any, options: nil)
        smartAlbums.enumerateObjects { collection, _, stop in
            let title = (collection.localizedTitle ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if title == normalized {
                exactMatch = collection
                stop.pointee = true
            } else if partialMatch == nil, !title.isEmpty, (title.contains(normalized) || normalized.contains(title)) {
                partialMatch = collection
            }
        }
        return exactMatch ?? partialMatch
    }

    private static func parseFlexibleDate(_ raw: String?, isEnd: Bool) -> Date? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.lowercased() != "null" else { return nil }

        let isoFrac = ISO8601DateFormatter()
        isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = isoFrac.date(from: trimmed) { return d }

        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        if let d = iso.date(from: trimmed) { return d }

        let ymd = DateFormatter()
        ymd.locale = Locale(identifier: "en_US_POSIX")
        ymd.timeZone = TimeZone.current
        ymd.dateFormat = "yyyy-MM-dd"
        if let d = ymd.date(from: trimmed) {
            if isEnd {
                return Calendar.current.date(byAdding: DateComponents(day: 1, second: -1), to: d) ?? d
            }
            return d
        }
        return nil
    }
    #endif
}
