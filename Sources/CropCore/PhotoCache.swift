import Foundation
import ImageIO
import CryptoKit
import UniformTypeIdentifiers

/// Working copies of photographs, kept on the Mac's own disk. A photograph is read from where it lives once; after
/// that its page, its sidebar picture, crop detection and the preview are all made from the copy. Books are often
/// photographed onto an external disk, and a disk that has gone to sleep takes seconds to answer.
///
/// A copy is the photograph at the size a page is shown at, already turned upright. Export never uses it: the
/// exported page is always made from the original.
public final class PhotoCache {
    /// The cache in use, or nil when working copies are turned off.
    public static var shared: PhotoCache?
    /// The longer side of a copy, which is the size the page on screen is read at.
    public static let pixels = 3200
    public let folder: URL
    public let limit: Int
    private let writing=DispatchQueue(label:"local.kettlestitch.photocache",qos:.utility)
    private let lock=NSLock()
    /// What each copy was made from: the original's size and date, kept beside it.
    private struct Origin: Codable, Equatable {
        var size: UInt64;var modified: Double
        /// The photograph's own size in pixels, so that it need not be asked of its disk again.
        var width: Double?;var height: Double?
        var same: [Double] {[Double(size),modified]}
    }
    public init(folder: URL, limit: Int) {
        self.folder=folder;self.limit=limit
        try? FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
    }
    private func name(_ path: String) -> String {SHA256.hash(data:Data(path.utf8)).map{String(format:"%02x",$0)}.joined()}
    func file(_ path: String) -> URL {folder.appendingPathComponent(name(path)+".jpg")}
    private func note(_ path: String) -> URL {folder.appendingPathComponent(name(path)+".json")}
    private static func origin(_ path: String) -> Origin? {
        guard let attributes=try? FileManager.default.attributesOfItem(atPath:path),let size=(attributes[.size] as? NSNumber)?.uint64Value else {return nil}
        return Origin(size:size,modified:(attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)
    }
    public func holds(_ path: String) -> Bool {FileManager.default.fileExists(atPath:file(path).path)}
    /// The copy of a photograph, reduced to `maxPixel` if that is smaller; nil if there is none.
    public func image(for path: String, maxPixel: Int) -> CGImage? {
        guard maxPixel<=PhotoCache.pixels,let source=CGImageSourceCreateWithURL(file(path) as CFURL,[kCGImageSourceShouldCache:false] as CFDictionary) else {return nil}
        return CGImageSourceCreateThumbnailAtIndex(source,0,[kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceThumbnailMaxPixelSize:maxPixel,kCGImageSourceShouldCacheImmediately:true] as CFDictionary)
    }
    /// Keeps a copy of a photograph just read at working size. The writing is done after the caller has its picture.
    func store(_ image: CGImage, for path: String) {
        guard var origin=PhotoCache.origin(path) else {return}
        writing.async{[self] in
            if let whole=Imaging.pixelSize(URL(fileURLWithPath:path)) {origin.width=Double(whole.width);origin.height=Double(whole.height)}
            let data=NSMutableData()
            guard let destination=CGImageDestinationCreateWithData(data,UTType.jpeg.identifier as CFString,1,nil) else {return}
            CGImageDestinationAddImage(destination,image,[kCGImageDestinationLossyCompressionQuality:0.92] as CFDictionary)
            guard CGImageDestinationFinalize(destination),let noted=try? JSONEncoder().encode(origin) else {return}
            lock.lock();defer {lock.unlock()}
            guard (try? (data as Data).write(to:file(path),options:.atomic)) != nil else {return}
            try? noted.write(to:note(path),options:.atomic)
        }
    }
    /// Waits for copies being written, for tests.
    public func waitUntilWritten() {writing.sync{}}
    /// False, with the copy removed, when the photograph is there and is no longer the one the copy was made from.
    /// A photograph that cannot be reached leaves its copy alone. This reads the photograph's disk, so it is done
    /// in the background, never while a page waits.
    @discardableResult public func validate(_ path: String) -> Bool {
        guard holds(path),let now=PhotoCache.origin(path) else {return true}
        let made=(try? Data(contentsOf:note(path))).flatMap{try? JSONDecoder().decode(Origin.self,from:$0)}
        if made?.same == now.same {return true}
        remove(path);return false
    }
    /// The photograph's own size in pixels, as noted when its copy was made.
    public func originalSize(_ path: String) -> CGSize? {
        guard let made=(try? Data(contentsOf:note(path))).flatMap({try? JSONDecoder().decode(Origin.self,from:$0)}),let width=made.width,let height=made.height else {return nil}
        return CGSize(width:width,height:height)
    }
    public func remove(_ path: String) {lock.lock();try? FileManager.default.removeItem(at:file(path));try? FileManager.default.removeItem(at:note(path));lock.unlock()}
    private var files: [(url: URL, size: Int, date: Date)] {
        ((try? FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:[.fileSizeKey,.contentModificationDateKey])) ?? []).compactMap{url in
            guard let values=try? url.resourceValues(forKeys:[.fileSizeKey,.contentModificationDateKey]) else {return nil}
            return (url,values.fileSize ?? 0,values.contentModificationDate ?? .distantPast)
        }
    }
    /// How much room the copies take, in bytes.
    public var size: Int {files.reduce(0){$0+$1.size}}
    /// Removes the oldest copies until the rest are within the limit.
    public func trim() {
        var all=files.sorted{$0.date<$1.date},total=all.reduce(0){$0+$1.size}
        lock.lock();defer {lock.unlock()}
        while total>limit,!all.isEmpty {let oldest=all.removeFirst();try? FileManager.default.removeItem(at:oldest.url);total-=oldest.size}
    }
    public func clear() {lock.lock();for file in files {try? FileManager.default.removeItem(at:file.url)};lock.unlock()}
}
