import AVFoundation
import SwiftUI
import UIKit

let documentsURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
let supportURL: URL = {
    let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    try? FileManager.default.createDirectory(at: url.appendingPathComponent("Art"),
                                             withIntermediateDirectories: true)
    return url
}()
let audioExtensions: Set<String> = ["mp3", "m4a", "aac", "wav", "aif", "aiff", "flac", "caf"]
private let artCache = NSCache<NSString, UIImage>()

struct Track: Codable, Identifiable, Equatable {
    var path: String          // relative to the app's Documents folder
    var title: String
    var artist: String
    var album: String
    var duration: Double
    var added: Date
    var art: String?

    var id: String { path }
    var url: URL { documentsURL.appendingPathComponent(path) }

    static func == (a: Track, b: Track) -> Bool { a.path == b.path }

    var image: UIImage? {
        guard let art else { return nil }
        if let hit = artCache.object(forKey: art as NSString) { return hit }
        let file = supportURL.appendingPathComponent("Art/\(art)")
        guard let img = UIImage(contentsOfFile: file.path) else { return nil }
        artCache.setObject(img, forKey: art as NSString)
        return img
    }

    var searchText: String {
        Self.normalize("\(title) \(artist) \(album) \((path as NSString).lastPathComponent)")
    }

    static func normalize(_ s: String) -> String {
        let folded = s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        return String(folded.map { $0.isLetter || $0.isNumber ? $0 : " " })
    }

    func matches(_ query: String) -> Bool {
        let words = Self.normalize(query).split(separator: " ")
        let text = searchText
        let squashed = text.replacingOccurrences(of: " ", with: "")
        return words.allSatisfy { text.contains($0) || squashed.contains($0) }
    }
}

enum SortMode: String, CaseIterable, Identifiable {
    case newest = "Newest"
    case oldest = "Oldest"
    case titleAZ = "Title A-Z"
    case titleZA = "Title Z-A"
    case artist = "Artist"
    case album = "Album"
    case longest = "Longest"
    var id: String { rawValue }

    func sort(_ tracks: [Track]) -> [Track] {
        func az(_ a: String, _ b: String) -> Bool { a.localizedStandardCompare(b) == .orderedAscending }
        return tracks.sorted { a, b in
            switch self {
            case .newest: return a.added != b.added ? a.added > b.added : az(a.title, b.title)
            case .oldest: return a.added != b.added ? a.added < b.added : az(a.title, b.title)
            case .titleAZ: return az(a.title, b.title)
            case .titleZA: return az(b.title, a.title)
            case .artist: return a.artist != b.artist ? az(a.artist, b.artist) : az(a.title, b.title)
            case .album: return a.album != b.album ? az(a.album, b.album) : az(a.title, b.title)
            case .longest: return a.duration > b.duration
            }
        }
    }
}

@MainActor
final class Library: ObservableObject {
    @Published var tracks: [Track] = []
    @Published var busy = false
    private var needsRescan = false
    private let indexURL = supportURL.appendingPathComponent("index.json")

    init() {
        if let data = try? Data(contentsOf: indexURL),
           let saved = try? JSONDecoder().decode([Track].self, from: data) {
            tracks = saved
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(tracks) {
            try? data.write(to: indexURL, options: .atomic)
        }
    }

    /// Picks up files added or removed in the app's folder.
    func refresh() async {
        if busy { needsRescan = true; return }
        busy = true
        repeat {
            needsRescan = false
            var found: [String] = []
            if let walker = FileManager.default.enumerator(atPath: documentsURL.path) {
                while let path = walker.nextObject() as? String {
                    if path.hasPrefix(".") { continue }
                    if audioExtensions.contains((path as NSString).pathExtension.lowercased()) {
                        found.append(path)
                    }
                }
            }
            let onDisk = Set(found)
            tracks.removeAll { !onDisk.contains($0.path) }
            let known = Set(tracks.map(\.path))
            for path in found where !known.contains(path) {
                let track = await Self.read(path)
                tracks.append(track)
            }
            save()
        } while needsRescan
        busy = false
    }

    func importFiles(_ urls: [URL]) async {
        let fm = FileManager.default
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            if url.standardizedFileURL.path.hasPrefix(documentsURL.standardizedFileURL.path) { continue }
            var isFolder: ObjCBool = false
            fm.fileExists(atPath: url.path, isDirectory: &isFolder)
            var sources = [url]
            if isFolder.boolValue {
                sources = (fm.enumerator(at: url, includingPropertiesForKeys: nil)?.allObjects as? [URL]) ?? []
            }
            for source in sources where audioExtensions.contains(source.pathExtension.lowercased()) {
                var target = documentsURL.appendingPathComponent(source.lastPathComponent)
                var n = 2
                while fm.fileExists(atPath: target.path) {
                    let name = "\(source.deletingPathExtension().lastPathComponent) \(n).\(source.pathExtension)"
                    target = documentsURL.appendingPathComponent(name)
                    n += 1
                }
                try? fm.copyItem(at: source, to: target)
            }
        }
        await refresh()
    }

    func update(_ track: Track) {
        guard let i = tracks.firstIndex(of: track) else { return }
        tracks[i] = track
        save()
    }

    func delete(_ track: Track) {
        try? FileManager.default.removeItem(at: track.url)
        if let art = track.art {
            try? FileManager.default.removeItem(at: supportURL.appendingPathComponent("Art/\(art)"))
        }
        tracks.removeAll { $0 == track }
        save()
    }

    // MARK: Metadata

    private static func read(_ path: String) async -> Track {
        let url = documentsURL.appendingPathComponent(path)
        let asset = AVURLAsset(url: url)
        var title = "", artist = "", album = ""
        var art: String?
        var duration = 0.0

        if let time = try? await asset.load(.duration), time.seconds.isFinite {
            duration = time.seconds
        }
        for item in (try? await asset.load(.commonMetadata)) ?? [] {
            guard let key = item.commonKey else { continue }
            switch key {
            case .commonKeyTitle: title = (try? await item.load(.stringValue)) ?? title
            case .commonKeyArtist: artist = (try? await item.load(.stringValue)) ?? artist
            case .commonKeyAlbumName: album = (try? await item.load(.stringValue)) ?? album
            case .commonKeyArtwork:
                if let data = try? await item.load(.dataValue),
                   let small = UIImage(data: data)?.preparingThumbnail(of: CGSize(width: 600, height: 600)),
                   let jpg = small.jpegData(compressionQuality: 0.85) {
                    let name = UUID().uuidString + ".jpg"
                    try? jpg.write(to: supportURL.appendingPathComponent("Art/\(name)"))
                    art = name
                }
            default: break
            }
        }

        // No tags? Work it out from "Artist - Title.mp3".
        let fileName = clean(url.deletingPathExtension().lastPathComponent)
        let parts = fileName.components(separatedBy: " - ")
        title = clean(title)
        if title.isEmpty {
            title = parts.count > 1 ? parts.dropFirst().joined(separator: " - ") : fileName
        }
        if artist.isEmpty { artist = parts.count > 1 ? parts[0] : "Unknown Artist" }
        if album.isEmpty { album = "Singles" }

        return Track(path: path, title: title, artist: artist, album: album,
                     duration: duration, added: Date(), art: art)
    }

    /// Removes download-site junk. Keeps things like (prod. x) and (feat. x).
    private static func clean(_ s: String) -> String {
        var out = s.replacingOccurrences(of: "_", with: " ")
        let junk = [
            "(?i)\\s*[\\(\\[][^\\)\\]]*(official|lyrics?|audio|video|visualizer|kbps|download|\\.com|\\.net)[^\\)\\]]*[\\)\\]]",
            "(?i)\\s*-?\\s*(www\\.)?[a-z0-9]+\\.(com|net|org)\\s*$",
            "^\\d{1,3}\\s*[\\.\\-]\\s+"
        ]
        for pattern in junk {
            out = out.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
