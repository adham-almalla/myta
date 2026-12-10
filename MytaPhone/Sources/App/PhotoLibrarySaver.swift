import Develop
import Foundation
import Photos

/// Saves finished photos, Live Photos, and videos to the iOS Photos library with add-only permission.
public enum PhotoLibrarySaver {
    public enum SaveError: Error, LocalizedError {
        case permissionDenied
        case saveFailed(String)

        public var errorDescription: String? {
            switch self {
            case .permissionDenied:
                return "Photos access is required to save imported media. Allow Add Photos Only in Settings."
            case .saveFailed(let msg):
                return msg
            }
        }
    }

    public static func ensurePermission() async throws {
        let current = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        if current == .authorized || current == .limited { return }
        if current == .notDetermined {
            let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            if status == .authorized || status == .limited { return }
        }
        throw SaveError.permissionDenied
    }

    public static func save(_ media: DevelopedMedia) async throws {
        try await ensurePermission()
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            PHPhotoLibrary.shared().performChanges({
                switch media {
                case .photo(let url):
                    PHAssetCreationRequest.forAsset().addResource(with: .photo, fileURL: url, options: nil)
                case .video(let url):
                    PHAssetCreationRequest.forAsset().addResource(with: .video, fileURL: url, options: nil)
                case .livePhoto(let photoURL, let videoURL):
                    let request = PHAssetCreationRequest.forAsset()
                    request.addResource(with: .photo, fileURL: photoURL, options: nil)
                    request.addResource(with: .pairedVideo, fileURL: videoURL, options: nil)
                }
            }) { success, error in
                if success {
                    cont.resume()
                } else {
                    cont.resume(throwing: SaveError.saveFailed(error?.localizedDescription ?? "Could not save to Photos"))
                }
            }
        }
    }
}
