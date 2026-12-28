import Foundation
import Darwin
import DiskArbitration

/// Identity and nature of the storage drive backing a file.
///
/// `driveID` identifies the whole physical/logical disk (not just one volume
/// or partition), so two files on different partitions of the same external
/// drive are still recognized as sharing a drive.
public struct VolumeInfo: Equatable, Sendable {
    public let driveID: String
    public let isExternal: Bool
}

public enum VolumeInspector {
    /// Default volume inspection used when a file is opened.
    public static func info(for url: URL) -> VolumeInfo {
        let path = url.path
        let bsdName = wholeDiskBSDName(forPath: path)
        let resources = try? url.resourceValues(forKeys: [
            .volumeIsInternalKey,
            .volumeIsRemovableKey,
            .volumeIsLocalKey
        ])

        var description: [String: Any] = [:]
        if let bsdName = bsdName,
           let session = DASessionCreate(kCFAllocatorDefault),
           let disk = DADiskCreateFromBSDName(kCFAllocatorDefault, session, bsdName) {
            description = (DADiskCopyDescription(disk) as? [String: Any]) ?? [:]
        }

        let isNetwork = (description["DAVolumeNetwork"] as? Bool) == true || resources?.volumeIsLocal == false
        if isNetwork {
            return VolumeInfo(driveID: bsdName ?? "network:\(path)", isExternal: false)
        }

        let isExternal: Bool
        if let isInternal = resources?.volumeIsInternal {
            isExternal = !isInternal
        } else if let isInternal = description["DADeviceInternal"] as? Bool {
            isExternal = !isInternal
        } else if resources?.volumeIsRemovable == true
                    || (description["DAMediaRemovable"] as? Bool) == true
                    || (description["DAMediaEjectable"] as? Bool) == true {
            // Disk images, USB/Thunderbolt drives and other removable media
            // often omit DADeviceInternal. Treat them as external so two
            // streams do not thrash a single mechanism.
            isExternal = true
        } else if let transport = description["DADeviceProtocol"] as? String,
                  transport.contains("Virtual") || transport.contains("USB") || transport.contains("Thunderbolt") {
            isExternal = true
        } else if let model = description["DADeviceModel"] as? String,
                  model.contains("Disk Image") {
            isExternal = true
        } else {
            // Unknown local volume: assume it may be external. Alternating
            // 64 MiB chunks is safe; parallel reads on a mechanical external
            // drive are the expensive failure mode.
            isExternal = true
        }

        let driveID: String
        if let bsdName = bsdName {
            driveID = bsdName
        } else if let identifier = resources?.volumeIdentifier {
            driveID = "volume:\(identifier)"
        } else {
            driveID = "path:\(path)"
        }
        return VolumeInfo(driveID: driveID, isExternal: isExternal)
    }

    /// Strips a partition/snapshot suffix from a BSD device name:
    /// "disk3s5" -> "disk3", "rdisk2s1" -> "disk2", "disk11" -> "disk11".
    public static func wholeDiskName(_ bsdName: String) -> String {
        var name = bsdName
        if name.hasPrefix("rdisk") {
            name.removeFirst()
        }
        guard name.hasPrefix("disk") else { return bsdName }
        while let range = name.range(of: #"s\d+$"#, options: .regularExpression) {
            name.removeSubrange(range)
        }
        return name
    }

    /// Returns the whole-disk BSD name (e.g. "disk11") for the filesystem
    /// mounted at `path`, or nil if the source is not a /dev device.
    private static func wholeDiskBSDName(forPath path: String) -> String? {
        var fs = statfs()
        guard statfs(path, &fs) == 0 else { return nil }
        var nameField = fs.f_mntfromname
        let nameCapacity = MemoryLayout.size(ofValue: nameField)
        let source: String = withUnsafePointer(to: &nameField) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: nameCapacity) {
                String(cString: $0)
            }
        }
        guard source.hasPrefix("/dev/") else { return nil }
        let device = (source as NSString).lastPathComponent
        return wholeDiskName(device)
    }
}
