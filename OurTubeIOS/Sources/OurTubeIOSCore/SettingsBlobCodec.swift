import Foundation
import os

/// Why a blob could not be encoded or decoded.
public enum SettingsBlobError: Error, Equatable, Sendable {
    /// The encoded blob is over `SettingsBlob.maxBytes` (carries the size seen).
    case tooLarge(bytes: Int)
    /// Not a settings blob (bad JSON, or `schema` is missing or below 1).
    case invalid
}

/// The result of encoding a blob for upload.
public struct SettingsEncodedBlob: Equatable, Sendable {
    public var data: Data
    /// Keys dropped to fit the size cap (empty normally).
    public var droppedKeys: [String]
}

private let codecLog = Logger(subsystem: appSubsystem, category: "SettingsBlobCodec")

/// Encodes and decodes `SettingsBlob` with the 64 KB cap.
public enum SettingsBlobCodec {
    /// Sorted-key JSON, so equal blobs give identical bytes. Throws `.tooLarge` over the cap.
    public static func encode(_ blob: SettingsBlob) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data: Data
        do { data = try encoder.encode(blob) } catch { throw SettingsBlobError.invalid }
        guard data.count <= SettingsBlob.maxBytes else { throw SettingsBlobError.tooLarge(bytes: data.count) }
        return data
    }

    /// Like `encode`, but when the blob is over the cap drops the two growable channel dictionaries
    /// (`SettingsSyncPolicy.droppableOnOverflow`) from the upload and logs how many were dropped.
    /// Still throws `.tooLarge` if the blob does not fit after that.
    public static func encodeForUpload(_ blob: SettingsBlob) throws -> SettingsEncodedBlob {
        do { return SettingsEncodedBlob(data: try encode(blob), droppedKeys: []) } catch SettingsBlobError.tooLarge {
            var reduced = blob
            var dropped: [String] = []
            for key in SettingsSyncPolicy.droppableOnOverflow where reduced.entries[key] != nil {
                reduced.entries[key] = nil
                dropped.append(key)
            }
            let data = try encode(reduced)
            codecLog.notice("settings blob over cap; dropped \(dropped.count) keys from the upload")
            return SettingsEncodedBlob(data: data, droppedKeys: dropped)
        }
    }

    /// Decodes a blob. Newer schemas and unknown keys are kept. Oversize input is rejected before parsing.
    public static func decode(_ data: Data) throws -> SettingsBlob {
        guard data.count <= SettingsBlob.maxBytes else { throw SettingsBlobError.tooLarge(bytes: data.count) }
        guard let blob = try? JSONDecoder().decode(SettingsBlob.self, from: data), blob.schema >= 1 else {
            throw SettingsBlobError.invalid
        }
        return blob
    }
}
