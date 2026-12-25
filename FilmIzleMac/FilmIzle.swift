import Cocoa
import WebKit
import AVFoundation
import QuartzCore
import Darwin
import CommonCrypto

// MARK: - Constants & Helpers

private let kHomeURL = "https://hdfilmkedisi.com/"
private let kBaseURL = "https://hdfilmkedisi.com"
private let kUserAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36"
private let kMaxWidth = 2560
private let kMaxHeight = 1600
private let kDiziLastNumKey = "FilmIzle.DiziLastDomainNum"
private let kDiziLastURLKey = "FilmIzle.DiziLastDomainURL"

struct RemoteSitesConfig {
    var hdfilmkedisi: String
    var ddizibox: String
    var dizibox: String
    var dizilife: String
    var dizipal: String
    var dizipalorj: String

    static let fallback = RemoteSitesConfig(
        hdfilmkedisi: "https://hdfilmkedisi.com",
        ddizibox: "https://ddizibox.live",
        dizibox: "https://www.dizibox.live",
        dizilife: "https://dizi91.life",
        dizipal: "https://dizipal2169.com",
        dizipalorj: "https://dizipalorjinal35.com"
    )
}

final class RemoteConfigManager {
    static let shared = RemoteConfigManager()
    private let remoteURL = URL(string: "https://raw.githubusercontent.com/Reckol17/FilmIzle/main/FilmIzleIOS/sites.json")!
    private let lock = NSLock()
    private var cachedSites = RemoteSitesConfig.fallback
    private var lastFetch: TimeInterval = 0

    var hdFilmKedisiBase: String { currentSites().hdfilmkedisi }
    var ddiziBoxBase: String { currentSites().ddizibox }

    private func pickHigherNumberedDomain(_ candidate: String, fallback: String, pattern: String) -> String {
        let candNum = Int(firstRegexMatch(pattern, in: candidate) ?? "") ?? 0
        let fbNum = Int(firstRegexMatch(pattern, in: fallback) ?? "") ?? 0
        return (candNum >= fbNum && !candidate.isEmpty) ? candidate : fallback
    }

    func currentSites(forceRefresh: Bool = false) -> RemoteSitesConfig {
        let now = Date().timeIntervalSince1970
        lock.lock()
        let copy = cachedSites
        let fresh = !forceRefresh && (now - lastFetch < 600) && lastFetch > 0
        lock.unlock()
        if fresh { return copy }

        var safe = RemoteSitesConfig.fallback
        var req = URLRequest(url: remoteURL)
        req.setValue(kUserAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.cachePolicy = .reloadIgnoringLocalCacheData
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 4
        cfg.timeoutIntervalForResource = 5
        let sess = URLSession(configuration: cfg)
        let sem = DispatchSemaphore(value: 0)
        sess.dataTask(with: req) { data, resp, _ in
            defer { sem.signal() }
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let d = data,
                  let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                  let sites = obj["sites"] as? [String: Any] else { return }
            let fb = RemoteSitesConfig.fallback
            if let v = (sites["hdfilmkedisi"] as? String)?.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")), v.hasPrefix("http") {
                safe.hdfilmkedisi = v
            }
            if let v = (sites["ddizibox"] as? String)?.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")), v.hasPrefix("http"), !v.hasSuffix("ddizibox.icu") {
                safe.ddizibox = v
            }
            if let v = (sites["dizibox"] as? String)?.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")), v.hasPrefix("http") {
                safe.dizibox = v
            }
            if let v = (sites["dizilife"] as? String)?.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")) {
                safe.dizilife = self.pickHigherNumberedDomain(v, fallback: fb.dizilife, pattern: "dizi(\\d+)\\.life")
            }
            if let v = (sites["dizipal"] as? String)?.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")) {
                safe.dizipal = self.pickHigherNumberedDomain(v, fallback: fb.dizipal, pattern: "dizipal(\\d+)\\.com")
            }
            if let v = (sites["dizipalorj"] as? String)?.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")) {
                safe.dizipalorj = self.pickHigherNumberedDomain(v, fallback: fb.dizipalorj, pattern: "dizipalorjinal(\\d+)\\.com")
            }
        }.resume()
        _ = sem.wait(timeout: .now() + 4.5)
        sess.invalidateAndCancel()

        lock.lock()
        cachedSites = safe
        lastFetch = now
        lock.unlock()
        return safe
    }
}

private func base64URLEncode(_ text: String) -> String {
    return Data(text.utf8).base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
}

private func base64URLDecode(_ encoded: String) -> String? {
    var s = encoded
        .replacingOccurrences(of: "-", with: "+")
        .replacingOccurrences(of: "_", with: "/")
    let rem = s.count % 4
    if rem != 0 {
        s.append(String(repeating: "=", count: 4 - rem))
    }
    guard let data = Data(base64Encoded: s) else { return nil }
    return String(data: data, encoding: .utf8)
}

private func slugifyTurkish(_ text: String, fallback: String = "item") -> String {
    let map: [Character: String] = [
        "ı": "i", "İ": "I", "ş": "s", "Ş": "S",
        "ğ": "g", "Ğ": "G", "ü": "u", "Ü": "U",
        "ö": "o", "Ö": "O", "ç": "c", "Ç": "C"
    ]
    var replaced = ""
    for ch in text {
        replaced.append(map[ch] ?? String(ch))
    }
    let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-"))
    let folded = replaced.folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US_POSIX"))
    var out = ""
    var prevUnderscore = false
    for scalar in folded.unicodeScalars {
        if allowed.contains(scalar) {
            out.append(Character(scalar))
            prevUnderscore = false
        } else if !prevUnderscore {
            out.append("_")
            prevUnderscore = true
        }
    }
    let trimmed = out.trimmingCharacters(in: CharacterSet(charactersIn: "_"))
    return trimmed.isEmpty ? fallback : String(trimmed.prefix(40))
}

private func unescapeRSC(_ text: String) -> String {
    return text
        .replacingOccurrences(of: "\\\"", with: "\"")
        .replacingOccurrences(of: "\\\\", with: "\\")
}

private func htmlUnescapeBasic(_ text: String) -> String {
    return text
        .replacingOccurrences(of: "&amp;", with: "&")
        .replacingOccurrences(of: "&lt;", with: "<")
        .replacingOccurrences(of: "&gt;", with: ">")
        .replacingOccurrences(of: "&quot;", with: "\"")
        .replacingOccurrences(of: "&#39;", with: "'")
        .replacingOccurrences(of: "&#x27;", with: "'")
}

private func cleanVTT(_ raw: String) -> String {
    var text = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    if text.hasPrefix("\u{FEFF}") {
        text.removeFirst()
    }
    if let fontOpen = try? NSRegularExpression(pattern: "<font\\b[^>]*>", options: [.caseInsensitive]) {
        text = fontOpen.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
    }
    if let fontClose = try? NSRegularExpression(pattern: "</font>", options: [.caseInsensitive]) {
        text = fontClose.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
    }
    let lines = text.components(separatedBy: "\n")
    if let first = lines.first, first.uppercased().hasPrefix("WEBVTT") {
        let rest = lines.dropFirst().joined(separator: "\n")
        if rest.contains("X-TIMESTAMP-MAP") {
            return text
        }
        return first + "\nX-TIMESTAMP-MAP=MPEGTS:0,LOCAL:00:00:00.000\n" + rest
    }
    return "WEBVTT\nX-TIMESTAMP-MAP=MPEGTS:0,LOCAL:00:00:00.000\n\n" + text
}

private func firstRegexMatch(_ pattern: String, in text: String, group: Int = 1, options: NSRegularExpression.Options = []) -> String? {
    guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return nil }
    let range = NSRange(text.startIndex..., in: text)
    guard let match = regex.firstMatch(in: text, range: range), group < match.numberOfRanges else { return nil }
    guard let swiftRange = Range(match.range(at: group), in: text) else { return nil }
    return String(text[swiftRange])
}

private func allRegexMatches(_ pattern: String, in text: String, options: NSRegularExpression.Options = []) -> [NSTextCheckingResult] {
    guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return [] }
    return regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
}

private func formatDuration(_ seconds: Double) -> String {
    guard seconds.isFinite && seconds >= 0 else { return "00:00" }
    let total = Int(seconds)
    let h = total / 3600
    let m = (total % 3600) / 60
    let s = total % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
}

private func normalizeTurkishLower(_ text: String) -> String {
    let map: [Character: String] = [
        "ı": "i", "İ": "i", "ş": "s", "Ş": "s",
        "ğ": "g", "Ğ": "g", "ü": "u", "Ü": "u",
        "ö": "o", "Ö": "o", "ç": "c", "Ç": "c"
    ]
    var out = ""
    for ch in text {
        out.append(map[ch] ?? String(ch).lowercased())
    }
    return out
}

private func normalizeCatalogKey(_ title: String) -> String {
    var s = normalizeTurkishLower(title)
        .folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US_POSIX"))
    for word in ["dizi", "film", "izle", "hd", "turkce", "dublaj", "altyazili"] {
        if let r = try? NSRegularExpression(pattern: "\\b\(word)\\b") {
            s = r.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: " ")
        }
    }
    return s.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
}

private func cryptojsAESDecrypt(b64Cipher: String, passphrase: String) -> String? {
    guard let raw = Data(base64Encoded: b64Cipher), raw.count > 16 else { return nil }
    let header = String(data: raw.subdata(in: 0..<8), encoding: .ascii)
    guard header == "Salted__" else { return nil }
    let salt = raw.subdata(in: 8..<16)
    let ct = raw.subdata(in: 16..<raw.count)
    let pwData = Data(passphrase.utf8)

    var derived = Data()
    var prev = Data()
    while derived.count < 48 {
        var input = Data()
        input.append(prev)
        input.append(pwData)
        input.append(salt)
        var digest = [UInt8](repeating: 0, count: Int(CC_MD5_DIGEST_LENGTH))
        input.withUnsafeBytes { buf in
            _ = CC_MD5(buf.baseAddress, CC_LONG(input.count), &digest)
        }
        prev = Data(digest)
        derived.append(prev)
    }

    let key = derived.subdata(in: 0..<32)
    let iv = derived.subdata(in: 32..<48)
    let outCapacity = ct.count + kCCBlockSizeAES128
    var outData = Data(count: outCapacity)
    var numBytesDecrypted: size_t = 0

    let status = key.withUnsafeBytes { keyPtr in
        iv.withUnsafeBytes { ivPtr in
            ct.withUnsafeBytes { ctPtr in
                outData.withUnsafeMutableBytes { outPtr in
                    CCCrypt(
                        CCOperation(kCCDecrypt),
                        CCAlgorithm(kCCAlgorithmAES),
                        CCOptions(kCCOptionPKCS7Padding),
                        keyPtr.baseAddress, 32,
                        ivPtr.baseAddress,
                        ctPtr.baseAddress, ct.count,
                        outPtr.baseAddress, outCapacity,
                        &numBytesDecrypted
                    )
                }
            }
        }
    }
    guard status == kCCSuccess else { return nil }
    outData.count = numBytesDecrypted
    return String(data: outData, encoding: .utf8)
}

// MARK: - Persistent Watch History Store

final class WatchHistoryStore {
    static let shared = WatchHistoryStore()
    private let defaultsKey = "FilmIzle.WatchHistory.v1"
    private let favsKey = "FilmIzle.Favorites.v1"
    private let syncKeyName = "FilmIzle.SyncKey.v1"
    private let lock = NSLock()
    private var lastSyncPush: TimeInterval = 0
    private var lastSyncPull: TimeInterval = 0
    private let syncSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 8
        cfg.timeoutIntervalForResource = 10
        return URLSession(configuration: cfg)
    }()

    func makeWatchKey(urls: [String], title: String = "", season: Int? = nil, episode: Int? = nil) -> String {
        let first = urls.first ?? ""
        let path = (URL(string: first)?.path ?? first).lowercased()
        for epPat in [
            "/dizi/([^/]+)/sezon[-/](\\d+)/bolum[-/](\\d+)",
            "/bolum/([^/]+?)-(\\d+)-sezon-(\\d+)-bolum",
            "/bolumler/([^/]+?)-s(\\d+)b(\\d+)"
        ] {
            if let m = allRegexMatches(epPat, in: path).first,
               let r1 = Range(m.range(at: 1), in: path),
               let r2 = Range(m.range(at: 2), in: path),
               let r3 = Range(m.range(at: 3), in: path) {
                let slug = normalizeCatalogKey(String(path[r1]))
                let s = Int(path[r2]) ?? 0
                let e = Int(path[r3]) ?? 0
                return "ep:\(slug):s\(s)e\(e)"
            }
        }
        if let s = season, let e = episode, !title.isEmpty {
            return "ep:\(normalizeCatalogKey(title)):s\(s)e\(e)"
        }
        if let slug = firstRegexMatch("/film/([^/]+)", in: path) {
            return "film:\(normalizeCatalogKey(slug))"
        }
        let norm = normalizeCatalogKey(title.isEmpty ? path : title)
        return "item:\(norm.isEmpty ? "unknown" : norm)"
    }

    func allHistory() -> [String: [String: Any]] {
        lock.lock()
        defer { lock.unlock() }
        return (UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: [String: Any]]) ?? [:]
    }

    func saveProgress(key: String, position: Int, duration: Int, meta: [String: Any]? = nil) {
        guard !key.isEmpty, position >= 5 else { return }
        lock.lock()
        var hist = (UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: [String: Any]]) ?? [:]
        if let prev = hist[key], (prev["status"] as? String) == "completed", position < max(60, duration / 2) {
            lock.unlock()
            return
        }
        let completed = duration > 60 && (Double(position) / Double(duration) >= 0.90 || (duration - position) <= 60)
        var entry = hist[key] ?? [:]
        entry["position"] = position
        entry["duration"] = duration
        entry["status"] = completed ? "completed" : "in_progress"
        entry["updated_at"] = Int(Date().timeIntervalSince1970)
        if let m = meta {
            for k in ["title", "url", "urls", "kind", "poster"] {
                if let val = m[k] { entry[k] = val }
            }
        }
        hist[key] = entry
        UserDefaults.standard.set(hist, forKey: defaultsKey)
        lock.unlock()
        syncPushAsync(force: completed)
    }

    func dismissProgress(key: String) -> [String: [String: Any]] {
        guard !key.isEmpty else { return allHistory() }
        lock.lock()
        var hist = (UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: [String: Any]]) ?? [:]
        var entry = hist[key] ?? [:]
        entry["status"] = "dismissed"
        entry["position"] = 0
        entry["updated_at"] = Int(Date().timeIntervalSince1970)
        hist[key] = entry
        UserDefaults.standard.set(hist, forKey: defaultsKey)
        lock.unlock()
        syncPushAsync(force: true)
        return hist
    }

    func allFavorites() -> [[String: Any]] {
        lock.lock()
        defer { lock.unlock() }
        return (UserDefaults.standard.array(forKey: favsKey) as? [[String: Any]]) ?? []
    }

    func toggleFavorite(item: [String: Any]) -> [[String: Any]] {
        guard let url = item["url"] as? String, !url.isEmpty else { return allFavorites() }
        lock.lock()
        var favs = (UserDefaults.standard.array(forKey: favsKey) as? [[String: Any]]) ?? []
        let targetKey = normalizeCatalogKey((item["title"] as? String) ?? url)
        if let idx = favs.firstIndex(where: { normalizeCatalogKey(($0["title"] as? String) ?? ($0["url"] as? String) ?? "") == targetKey }) {
            favs.remove(at: idx)
        } else {
            favs.insert([
                "title": (item["title"] as? String) ?? "",
                "url": url,
                "urls": (item["urls"] as? [String]) ?? [url],
                "kind": (item["kind"] as? String) ?? "dizi",
                "poster": (item["poster"] as? String) ?? "",
                "meta": "Favori",
                "watch_key": (item["watch_key"] as? String) ?? ""
            ], at: 0)
        }
        UserDefaults.standard.set(favs, forKey: favsKey)
        lock.unlock()
        syncPushAsync(force: true)
        return favs
    }

    func getSyncKey() -> String {
        return (UserDefaults.standard.string(forKey: syncKeyName) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func setSyncKey(_ key: String) -> String {
        let clean = key.trimmingCharacters(in: .whitespacesAndNewlines)
        UserDefaults.standard.set(clean, forKey: syncKeyName)
        return clean
    }

    private func syncTopic(for key: String) -> String {
        let data = Data(key.utf8)
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        data.withUnsafeBytes { raw in
            _ = CC_SHA256(raw.baseAddress, CC_LONG(data.count), &digest)
        }
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return "fz_sync_\(String(hex.prefix(24)))"
    }

    private func mergeHistoryDicts(_ local: [String: [String: Any]], _ remote: [String: [String: Any]]) -> [String: [String: Any]] {
        var merged = local
        for (k, rVal) in remote {
            guard let lVal = merged[k] else {
                merged[k] = rVal
                continue
            }
            let lStatus = (lVal["status"] as? String) ?? ""
            let rStatus = (rVal["status"] as? String) ?? ""
            let lPos = (lVal["position"] as? Int) ?? 0
            let rPos = (rVal["position"] as? Int) ?? 0
            let lUpd = (lVal["updated_at"] as? Int) ?? 0
            let rUpd = (rVal["updated_at"] as? Int) ?? 0

            var takeRemote = false
            if rStatus == "dismissed" || lStatus == "dismissed" {
                takeRemote = (rUpd != lUpd) ? (rUpd > lUpd) : (rStatus == "dismissed")
            } else if rStatus == "completed" && lStatus != "completed" {
                takeRemote = true
            } else if lStatus == "completed" && rStatus != "completed" {
                takeRemote = false
            } else if rPos > lPos || (rPos == lPos && rUpd > lUpd) {
                takeRemote = true
            }

            if takeRemote {
                var combined = lVal
                for (rk, rv) in rVal { combined[rk] = rv }
                for mk in ["title", "url", "urls", "kind", "poster"] {
                    if combined[mk] == nil, let lv = lVal[mk] { combined[mk] = lv }
                }
                merged[k] = combined
            }
        }
        return merged
    }

    private func mergeFavoritesLists(_ local: [[String: Any]], _ remote: [[String: Any]]) -> [[String: Any]] {
        var out = local
        var seen = Set(out.map { normalizeCatalogKey(($0["title"] as? String) ?? ($0["url"] as? String) ?? "") })
        for f in remote {
            let k = normalizeCatalogKey((f["title"] as? String) ?? (f["url"] as? String) ?? "")
            if !k.isEmpty && !seen.contains(k) {
                seen.insert(k)
                out.append(f)
            }
        }
        return out
    }

    private func buildCompactPayload(hist: [String: [String: Any]], favs: [[String: Any]]) -> Data? {
        let sortedItems = hist.sorted {
            (($0.value["updated_at"] as? Int) ?? 0) > (($1.value["updated_at"] as? Int) ?? 0)
        }
        let compactFavs: [[String: Any]] = favs.prefix(15).map { f in
            [
                "title": (f["title"] as? String) ?? "",
                "url": (f["url"] as? String) ?? "",
                "kind": (f["kind"] as? String) ?? "dizi",
                "poster": (f["poster"] as? String) ?? "",
                "watch_key": (f["watch_key"] as? String) ?? ""
            ]
        }
        for limit in [25, 15, 8, 4] {
            var subHist: [String: [String: Any]] = [:]
            for (k, v) in sortedItems.prefix(limit) {
                subHist[k] = [
                    "position": (v["position"] as? Int) ?? 0,
                    "duration": (v["duration"] as? Int) ?? 0,
                    "status": (v["status"] as? String) ?? "in_progress",
                    "updated_at": (v["updated_at"] as? Int) ?? 0,
                    "title": (v["title"] as? String) ?? "",
                    "url": (v["url"] as? String) ?? "",
                    "kind": (v["kind"] as? String) ?? "dizi",
                    "poster": (v["poster"] as? String) ?? ""
                ]
            }
            if let data = try? JSONSerialization.data(withJSONObject: ["h": subHist, "f": compactFavs]),
               data.count <= 3800 {
                return data
            }
        }
        return try? JSONSerialization.data(withJSONObject: ["h": [:], "f": []])
    }

    func syncPullIfNeeded(minInterval: TimeInterval = 20.0) {
        let key = getSyncKey()
        guard !key.isEmpty else { return }
        let now = Date().timeIntervalSince1970
        lock.lock()
        if (now - lastSyncPull) < minInterval {
            lock.unlock()
            return
        }
        lastSyncPull = now
        lock.unlock()
        _ = syncPullAndMerge()
    }

    @discardableResult
    func syncPullAndMerge() -> [String: Any] {
        let key = getSyncKey()
        guard !key.isEmpty else {
            return ["ok": false, "message": "Sync kodu ayarlı değil."]
        }
        let topic = syncTopic(for: key)
        guard let url = URL(string: "https://ntfy.sh/\(topic)/json?since=12h&poll=1") else {
            return ["ok": false, "message": "Geçersiz sync adresi."]
        }
        var req = URLRequest(url: url)
        req.setValue(kUserAgent, forHTTPHeaderField: "User-Agent")
        let sem = DispatchSemaphore(value: 0)
        var rawData: Data?
        var reqErr: Error?
        let task = syncSession.dataTask(with: req) { data, _, err in
            rawData = data
            reqErr = err
            sem.signal()
        }
        task.resume()
        _ = sem.wait(timeout: .now() + 9)
        if let err = reqErr {
            return ["ok": false, "message": "Sync bağlantı hatası: \(err.localizedDescription)"]
        }

        var remoteHist: [String: [String: Any]] = [:]
        var remoteFavs: [[String: Any]] = []
        if let d = rawData, let text = String(data: d, encoding: .utf8) {
            for ln in text.components(separatedBy: CharacterSet.newlines) {
                let t = ln.trimmingCharacters(in: .whitespacesAndNewlines)
                if t.isEmpty { continue }
                guard let ld = t.data(using: .utf8),
                      let ev = try? JSONSerialization.jsonObject(with: ld) as? [String: Any],
                      (ev["event"] as? String) == "message",
                      let msgStr = ev["message"] as? String,
                      let md = msgStr.data(using: .utf8),
                      let msg = try? JSONSerialization.jsonObject(with: md) as? [String: Any] else { continue }
                if let rh = msg["h"] as? [String: [String: Any]] {
                    remoteHist = mergeHistoryDicts(remoteHist, rh)
                }
                if let rf = msg["f"] as? [[String: Any]] {
                    remoteFavs = mergeFavoritesLists(remoteFavs, rf)
                }
            }
        }

        lock.lock()
        let localHist = (UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: [String: Any]]) ?? [:]
        let localFavs = (UserDefaults.standard.array(forKey: favsKey) as? [[String: Any]]) ?? []
        let mergedHist = mergeHistoryDicts(localHist, remoteHist)
        let mergedFavs = mergeFavoritesLists(localFavs, remoteFavs)
        UserDefaults.standard.set(mergedHist, forKey: defaultsKey)
        UserDefaults.standard.set(mergedFavs, forKey: favsKey)
        lock.unlock()
        return ["ok": true, "history": mergedHist, "favorites": mergedFavs, "message": "Eşitlendi."]
    }

    func syncPushAsync(force: Bool = false) {
        let key = getSyncKey()
        guard !key.isEmpty else { return }
        let now = Date().timeIntervalSince1970
        lock.lock()
        if !force && (now - lastSyncPush) < 15.0 {
            lock.unlock()
            return
        }
        lastSyncPush = now
        let hist = (UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: [String: Any]]) ?? [:]
        let favs = (UserDefaults.standard.array(forKey: favsKey) as? [[String: Any]]) ?? []
        lock.unlock()

        DispatchQueue.global(qos: .utility).async {
            guard let payload = self.buildCompactPayload(hist: hist, favs: favs),
                  let url = URL(string: "https://ntfy.sh/\(self.syncTopic(for: key))") else { return }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.httpBody = payload
            req.setValue(kUserAgent, forHTTPHeaderField: "User-Agent")
            req.setValue("yes", forHTTPHeaderField: "X-Cache")
            let sem = DispatchSemaphore(value: 0)
            let task = self.syncSession.dataTask(with: req) { _, _, _ in sem.signal() }
            task.resume()
            _ = sem.wait(timeout: .now() + 9)
        }
    }

    func getResumeSeconds(key: String) -> Int {
        guard !key.isEmpty else { return 0 }
        let hist = allHistory()
        guard let entry = hist[key],
              (entry["status"] as? String) == "in_progress",
              let pos = entry["position"] as? Int,
              pos >= 10 else {
            return 0
        }
        return max(0, pos - 3)
    }
}

// MARK: - Google DoH Resolver & Direct SNI HTTPS Fallback (for ISP/DNS-blocked domains)

final class DoHClient {
    static let shared = DoHClient()
    private let lock = NSLock()
    private var cache: [String: String] = [:]
    private var dohRequiredHosts: Set<String> = []
    private let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 6
        cfg.timeoutIntervalForResource = 8
        return URLSession(configuration: cfg)
    }()

    func clearCache() {
        lock.lock()
        cache.removeAll()
        dohRequiredHosts.removeAll()
        lock.unlock()
    }

    func markNeedsDoH(_ host: String) {
        let h = host.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !h.isEmpty else { return }
        lock.lock()
        dohRequiredHosts.insert(h)
        lock.unlock()
    }

    func shouldUseDoHFirst(for host: String) -> Bool {
        let h = host.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !h.isEmpty, h != "127.0.0.1", h != "localhost", h != "dns.google", h != "1.1.1.1" else { return false }
        lock.lock()
        let known = dohRequiredHosts.contains(h)
        lock.unlock()
        if known { return true }
        if isSystemDNSPoisoned(h) {
            markNeedsDoH(h)
            return true
        }
        return false
    }

    private func isSystemDNSPoisoned(_ host: String) -> Bool {
        var hints = addrinfo()
        hints.ai_family = AF_INET
        hints.ai_socktype = SOCK_STREAM
        var res: UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo(host, nil, &hints, &res)
        defer { if let r = res { freeaddrinfo(r) } }
        guard status == 0 else { return true }
        var cur = res
        while let ptr = cur {
            if ptr.pointee.ai_family == AF_INET, let sa = ptr.pointee.ai_addr {
                var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                var addr = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                if inet_ntop(AF_INET, &addr, &buf, socklen_t(INET_ADDRSTRLEN)) != nil {
                    let ip = String(cString: buf)
                    if ip.hasPrefix("146.112.61.") || ip == "0.0.0.0" {
                        return true
                    }
                }
            }
            cur = ptr.pointee.ai_next
        }
        return false
    }

    func resolveIP(for host: String) -> String? {
        let h = host.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !h.isEmpty, h != "127.0.0.1", h != "localhost", h != "dns.google", h != "1.1.1.1" else { return nil }
        lock.lock()
        if let hit = cache[h] {
            lock.unlock()
            return hit
        }
        lock.unlock()

        guard let enc = h.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else { return nil }
        for dohBase in [
            "https://1.1.1.1/dns-query?name=\(enc)&type=A",
            "https://dns.google/resolve?name=\(enc)&type=A"
        ] {
            guard let url = URL(string: dohBase) else { continue }
            var req = URLRequest(url: url)
            req.setValue("application/dns-json", forHTTPHeaderField: "Accept")
            req.setValue(kUserAgent, forHTTPHeaderField: "User-Agent")
            let sem = DispatchSemaphore(value: 0)
            var found: String? = nil
            session.dataTask(with: req) { data, _, _ in
                if let d = data,
                   let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                   let answers = obj["Answer"] as? [[String: Any]] {
                    for ans in answers {
                        if (ans["type"] as? Int) == 1, let ip = ans["data"] as? String, !ip.isEmpty {
                            found = ip.trimmingCharacters(in: .whitespacesAndNewlines)
                            break
                        }
                    }
                }
                sem.signal()
            }.resume()
            _ = sem.wait(timeout: .now() + 6)
            if let ip = found {
                lock.lock()
                cache[h] = ip
                lock.unlock()
                return ip
            }
        }
        return nil
    }

    func fetch(
        url: URL,
        referer: String,
        depth: Int = 0,
        cookies: [HTTPCookie] = [],
        extraHeaders: [String: String] = [:],
        method: String = "GET",
        isMedia: Bool = false
    ) -> (Data, Int, String, URL)? {
        guard depth < 4, let host = url.host, let ip = resolveIP(for: host) else { return nil }
        let port = url.port ?? (url.scheme?.lowercased() == "http" ? 80 : 443)
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        var args: [String] = [
            "-sS", "-L", "--max-time", "10",
            "--resolve", "\(host):\(port):\(ip)",
            "-A", kUserAgent
        ]
        if method.uppercased() == "HEAD" {
            args.append("-I")
        } else if !isMedia {
            args.append("--compressed")
        }
        if !referer.isEmpty {
            args.append(contentsOf: ["-e", referer])
        }
        let hasAccept = extraHeaders.keys.contains { $0.lowercased() == "accept" }
        if !hasAccept {
            args.append(contentsOf: ["-H", isMedia ? "Accept: */*" : "Accept: text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8"])
        }
        if !isMedia {
            args.append(contentsOf: ["-H", "Accept-Language: tr-TR,tr;q=0.9,en-US;q=0.8,en;q=0.7"])
            let refHost = URL(string: referer)?.host?.lowercased() ?? ""
            let secSite = (!refHost.isEmpty && refHost == host.lowercased()) ? "same-origin" : "cross-site"
            if !extraHeaders.keys.contains(where: { $0.lowercased() == "sec-fetch-dest" }) {
                args.append(contentsOf: ["-H", "Sec-Fetch-Dest: document"])
            }
            if !extraHeaders.keys.contains(where: { $0.lowercased() == "sec-fetch-mode" }) {
                args.append(contentsOf: ["-H", "Sec-Fetch-Mode: navigate"])
            }
            if !extraHeaders.keys.contains(where: { $0.lowercased() == "sec-fetch-site" }) {
                args.append(contentsOf: ["-H", "Sec-Fetch-Site: \(secSite)"])
            }
        }
        let hl = host.lowercased()
        if !cookies.isEmpty && !extraHeaders.keys.contains(where: { $0.lowercased() == "cookie" }) {
            let matching = cookies.filter { hl.contains($0.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()) }
            if !matching.isEmpty, let cVal = HTTPCookie.requestHeaderFields(with: matching)["Cookie"], !cVal.isEmpty {
                args.append(contentsOf: ["-H", "Cookie: \(cVal)"])
            }
        }
        for (k, v) in extraHeaders {
            if isMedia && k.lowercased() == "origin" { continue }
            args.append(contentsOf: ["-H", "\(k): \(v)"])
        }
        args.append(contentsOf: [
            "-w", "\n__FI_CURL_META__:%{http_code}\t%{content_type}\t%{url_effective}",
            url.absoluteString
        ])
        proc.arguments = args
        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = Pipe()
        do {
            try proc.run()
        } catch {
            return nil
        }
        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0, !data.isEmpty else { return nil }

        markNeedsDoH(host)
        let marker = Data("\n__FI_CURL_META__:".utf8)
        guard let r = data.range(of: marker, options: .backwards) else {
            return (data, 200, "", url)
        }
        let body = data.subdata(in: 0..<r.lowerBound)
        let metaStr = String(data: data.subdata(in: r.upperBound..<data.count), encoding: .utf8) ?? ""
        let parts = metaStr.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\t")
        let code = parts.count > 0 ? (Int(parts[0]) ?? 200) : 200
        let ct = parts.count > 1 ? parts[1] : ""
        let effURL = (parts.count > 2 ? URL(string: parts[2]) : nil) ?? url
        return (body, code, ct, effURL)
    }

    private func decodeChunked(_ data: Data) -> Data {
        var out = Data()
        var idx = 0
        let crlf = Data([13, 10])
        while idx < data.count {
            guard let lineEnd = data.range(of: crlf, options: [], in: idx..<data.count) else { break }
            let hexStr = String(data: data.subdata(in: idx..<lineEnd.lowerBound), encoding: .ascii)?
                .components(separatedBy: ";").first?.trimmingCharacters(in: .whitespaces) ?? ""
            guard let size = Int(hexStr, radix: 16), size > 0 else { break }
            let chunkStart = lineEnd.upperBound
            let chunkEnd = min(data.count, chunkStart + size)
            out.append(data.subdata(in: chunkStart..<chunkEnd))
            idx = chunkEnd + 2
        }
        return out
    }
}

// MARK: - DiziXX.life Automatic Domain Finder

final class DiziDomainFinder {
    private static var memCache: (String, TimeInterval)? = nil
    private static let memLock = NSLock()
    private let session: URLSession

    init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 4
        cfg.timeoutIntervalForResource = 5
        cfg.urlCache = nil
        self.session = URLSession(configuration: cfg)
    }

    private func probe(num: Int) -> (Int, String)? {
        guard let url = URL(string: "https://dizi\(num).life/") else { return nil }
        let host = url.host?.lowercased() ?? "dizi\(num).life"
        if DoHClient.shared.shouldUseDoHFirst(for: host) {
            if let (d, code, _, finalURL) = DoHClient.shared.fetch(url: url, referer: url.absoluteString),
               code == 200,
               let body = String(data: d.prefix(25000), encoding: .utf8)?.lowercased(),
               (body.contains("dizi.life") || body.contains("diziler ve filmler")) {
                let hostStr = finalURL.host?.lowercased() ?? host
                let realNum = Int(firstRegexMatch("dizi(\\d+)\\.life", in: hostStr) ?? "") ?? num
                return (realNum, "\(finalURL.scheme ?? "https")://\(hostStr)/")
            }
            return nil
        }

        var req = URLRequest(url: url)
        req.setValue(kUserAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")

        let sem = DispatchSemaphore(value: 0)
        var found: (Int, String)? = nil
        let task = session.dataTask(with: req) { data, resp, _ in
            defer { sem.signal() }
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200, let d = data else { return }
            let snippet = String(data: d.prefix(25000), encoding: .utf8)?.lowercased() ?? ""
            if snippet.contains("dizi.life") || snippet.contains("diziler ve filmler") {
                if let finalURL = http.url, let scheme = finalURL.scheme, let fHost = finalURL.host {
                    let realNum = Int(firstRegexMatch("dizi(\\d+)\\.life", in: fHost.lowercased()) ?? "") ?? num
                    found = (realNum, "\(scheme)://\(fHost)/")
                } else {
                    found = (num, "https://dizi\(num).life/")
                }
            }
        }
        task.resume()
        if sem.wait(timeout: .now() + 4.5) == .timedOut {
            task.cancel()
        }
        if let hit = found {
            return hit
        }
        if let (d, code, _, finalURL) = DoHClient.shared.fetch(url: url, referer: url.absoluteString),
           code == 200,
           let body = String(data: d.prefix(25000), encoding: .utf8)?.lowercased(),
           (body.contains("dizi.life") || body.contains("diziler ve filmler")) {
            let hostStr = finalURL.host?.lowercased() ?? host
            let realNum = Int(firstRegexMatch("dizi(\\d+)\\.life", in: hostStr) ?? "") ?? num
            return (realNum, "\(finalURL.scheme ?? "https")://\(hostStr)/")
        }
        return nil
    }

    func resolveLatestURL() -> String {
        Self.memLock.lock()
        if let c = Self.memCache, Date().timeIntervalSince1970 - c.1 < 600 {
            Self.memLock.unlock()
            return c.0
        }
        Self.memLock.unlock()

        let remoteStr = RemoteConfigManager.shared.currentSites().dizilife
        let remoteNum = Int(firstRegexMatch("dizi(\\d+)\\.life", in: remoteStr) ?? "") ?? 91
        let defaults = UserDefaults.standard
        let savedNum = defaults.integer(forKey: kDiziLastNumKey)
        let base = max(savedNum, remoteNum)

        if let hit = probe(num: base) {
            defaults.set(hit.0, forKey: kDiziLastNumKey)
            defaults.set(hit.1, forKey: kDiziLastURLKey)
            Self.memLock.lock(); Self.memCache = (hit.1, Date().timeIntervalSince1970); Self.memLock.unlock()
            return hit.1
        }

        var candidates: [Int] = []
        for i in 1...10 { candidates.append(base + i) }
        for i in 1...3 where base - i > 0 { candidates.append(base - i) }

        let group = DispatchGroup()
        let lock = NSLock()
        var winner: (Int, String)? = nil

        for num in candidates {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                defer { group.leave() }
                lock.lock()
                let alreadyFound = (winner != nil)
                lock.unlock()
                if alreadyFound { return }
                if let hit = self.probe(num: num) {
                    lock.lock()
                    if winner == nil { winner = hit }
                    lock.unlock()
                }
            }
        }
        _ = group.wait(timeout: .now() + 9)

        if let w = winner {
            defaults.set(w.0, forKey: kDiziLastNumKey)
            defaults.set(w.1, forKey: kDiziLastURLKey)
            Self.memLock.lock(); Self.memCache = (w.1, Date().timeIntervalSince1970); Self.memLock.unlock()
            return w.1
        }
        return defaults.string(forKey: kDiziLastURLKey) ?? (remoteStr.hasSuffix("/") ? remoteStr : "\(remoteStr)/")
    }
}

final class DDiziBoxDomainFinder {
    private static var memCache: (String, TimeInterval)? = nil
    private static let memLock = NSLock()
    private let session: URLSession

    init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 4
        cfg.timeoutIntervalForResource = 5
        cfg.urlCache = nil
        self.session = URLSession(configuration: cfg)
    }

    func resolveLatestURL() -> String {
        Self.memLock.lock()
        if let c = Self.memCache, Date().timeIntervalSince1970 - c.1 < 600 {
            Self.memLock.unlock()
            return c.0
        }
        Self.memLock.unlock()

        let configured = RemoteConfigManager.shared.ddiziBoxBase
        var unique: [String] = []
        for c in [configured, "https://ddizibox.live", "https://ddizibox.icu"] {
            let trimmed = c.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if !trimmed.isEmpty && !unique.contains(trimmed) { unique.append(trimmed) }
        }

        for cand in unique {
            guard let url = URL(string: cand + "/") else { continue }
            let host = url.host?.lowercased() ?? ""
            if DoHClient.shared.shouldUseDoHFirst(for: host) {
                if let (d, code, _, finalURL) = DoHClient.shared.fetch(url: url, referer: url.absoluteString),
                   (200...399).contains(code) {
                    let body = String(decoding: d.prefix(25000), as: UTF8.self).lowercased()
                    if body.contains("ddizibox") || body.contains("dizibox") || body.contains("/dizi/") {
                        let resolved = "\(finalURL.scheme ?? "https")://\(finalURL.host ?? host)/"
                        Self.memLock.lock(); Self.memCache = (resolved, Date().timeIntervalSince1970); Self.memLock.unlock()
                        return resolved
                    }
                }
                continue
            }

            var req = URLRequest(url: url)
            req.setValue(kUserAgent, forHTTPHeaderField: "User-Agent")
            req.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
            let sem = DispatchSemaphore(value: 0)
            var hitURL: String? = nil
            let task = session.dataTask(with: req) { data, resp, _ in
                defer { sem.signal() }
                guard let http = resp as? HTTPURLResponse, (200...399).contains(http.statusCode), let d = data else { return }
                let body = String(decoding: d.prefix(25000), as: UTF8.self).lowercased()
                if body.contains("ddizibox") || body.contains("dizibox") || body.contains("/dizi/") {
                    let f = http.url ?? url
                    hitURL = "\(f.scheme ?? "https")://\(f.host ?? host)/"
                }
            }
            task.resume()
            if sem.wait(timeout: .now() + 4.5) == .timedOut { task.cancel() }
            if let resolved = hitURL {
                Self.memLock.lock(); Self.memCache = (resolved, Date().timeIntervalSince1970); Self.memLock.unlock()
                return resolved
            }
            if let (d, code, _, finalURL) = DoHClient.shared.fetch(url: url, referer: url.absoluteString),
               (200...399).contains(code) {
                let body = String(decoding: d.prefix(25000), as: UTF8.self).lowercased()
                if body.contains("ddizibox") || body.contains("dizibox") || body.contains("/dizi/") {
                    let resolved = "\(finalURL.scheme ?? "https")://\(finalURL.host ?? host)/"
                    Self.memLock.lock(); Self.memCache = (resolved, Date().timeIntervalSince1970); Self.memLock.unlock()
                    return resolved
                }
            }
        }
        return (configured.hasSuffix("/") ? configured : "\(configured)/")
    }
}

// MARK: - DiziPAL Automatic Domain Finder

final class DizipalDomainFinder {
    private let lastNumKey = "FilmIzle.DizipalLastNum"
    private let lastURLKey = "FilmIzle.DizipalLastURL"
    private let session: URLSession

    init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 2.5
        cfg.timeoutIntervalForResource = 3.0
        self.session = URLSession(configuration: cfg)
    }

    private func probe(num: Int) -> (Int, String)? {
        guard let url = URL(string: "https://dizipal\(num).com/") else { return nil }
        let host = url.host?.lowercased() ?? "dizipal\(num).com"
        if DoHClient.shared.shouldUseDoHFirst(for: host) {
            if let (d, code, _, finalURL) = DoHClient.shared.fetch(url: url, referer: url.absoluteString),
               (200...399).contains(code) {
                let body = String(decoding: d.prefix(25000), as: UTF8.self).lowercased()
                if body.contains("dizipal") {
                    let hostStr = finalURL.host?.lowercased() ?? host
                    let realNum = Int(firstRegexMatch("dizipal(\\d+)\\.com", in: hostStr) ?? "") ?? num
                    return (realNum, "\(finalURL.scheme ?? "https")://\(hostStr)/")
                }
            }
            return nil
        }
        var req = URLRequest(url: url)
        req.setValue(kUserAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        let sem = DispatchSemaphore(value: 0)
        var found: (Int, String)? = nil
        let task = session.dataTask(with: req) { data, resp, _ in
            if let http = resp as? HTTPURLResponse, (200...399).contains(http.statusCode),
               let d = data {
                let body = String(decoding: d.prefix(25000), as: UTF8.self).lowercased()
                if body.contains("dizipal") {
                    let finalURL = http.url ?? url
                    let hostStr = finalURL.host?.lowercased() ?? host
                    let realNum = Int(firstRegexMatch("dizipal(\\d+)\\.com", in: hostStr) ?? "") ?? num
                    found = (realNum, "\(finalURL.scheme ?? "https")://\(hostStr)/")
                }
            }
            sem.signal()
        }
        task.resume()
        if sem.wait(timeout: .now() + 3.0) == .timedOut {
            task.cancel()
        }
        if let hit = found { return hit }
        if let (d, code, _, finalURL) = DoHClient.shared.fetch(url: url, referer: url.absoluteString),
           (200...399).contains(code) {
            let body = String(decoding: d.prefix(25000), as: UTF8.self).lowercased()
            if body.contains("dizipal") {
                let hostStr = finalURL.host?.lowercased() ?? host
                let realNum = Int(firstRegexMatch("dizipal(\\d+)\\.com", in: hostStr) ?? "") ?? num
                return (realNum, "\(finalURL.scheme ?? "https")://\(hostStr)/")
            }
        }
        return nil
    }

    private static var memCache: (String, TimeInterval)? = nil
    private static let memLock = NSLock()

    func resolveLatestURL() -> String {
        Self.memLock.lock()
        if let c = Self.memCache, Date().timeIntervalSince1970 - c.1 < 600 {
            Self.memLock.unlock()
            return c.0
        }
        Self.memLock.unlock()

        let remoteStr = RemoteConfigManager.shared.currentSites().dizipal
        let remoteNum = Int(firstRegexMatch("dizipal(\\d+)\\.com", in: remoteStr) ?? "") ?? 2169
        let defaults = UserDefaults.standard
        let saved = defaults.integer(forKey: lastNumKey)
        let base = max(saved >= 2100 ? saved : 2169, remoteNum)
        if let hit = probe(num: base) {
            defaults.set(hit.0, forKey: lastNumKey)
            defaults.set(hit.1, forKey: lastURLKey)
            Self.memLock.lock(); Self.memCache = (hit.1, Date().timeIntervalSince1970); Self.memLock.unlock()
            return hit.1
        }
        var candidates: [Int] = []
        for i in 1...10 { candidates.append(base + i) }
        for i in 1...3 where base - i > 0 { candidates.append(base - i) }
        let grp = DispatchGroup()
        let lock = NSLock()
        var winner: (Int, String)? = nil
        for num in candidates {
            grp.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                defer { grp.leave() }
                lock.lock()
                let done = (winner != nil)
                lock.unlock()
                if done { return }
                if let hit = self.probe(num: num) {
                    lock.lock()
                    if winner == nil { winner = hit }
                    lock.unlock()
                }
            }
        }
        _ = grp.wait(timeout: .now() + 10)
        if let w = winner {
            defaults.set(w.0, forKey: lastNumKey)
            defaults.set(w.1, forKey: lastURLKey)
            Self.memLock.lock(); Self.memCache = (w.1, Date().timeIntervalSince1970); Self.memLock.unlock()
            return w.1
        }
        return defaults.string(forKey: lastURLKey) ?? "https://dizipal\(base).com/"
    }
}

final class DizipalOrjDomainFinder {
    private let lastNumKey = "FilmIzle.DizipalOrjLastNum"
    private let lastURLKey = "FilmIzle.DizipalOrjLastURL"
    private let defaults = UserDefaults.standard
    private let session: URLSession

    init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 2.5
        cfg.timeoutIntervalForResource = 3.0
        self.session = URLSession(configuration: cfg)
    }

    private func extractBestOrjNum(_ body: String, fallback: Int) -> Int {
        var best = fallback
        for m in allRegexMatches("https?://dizipalorjinal(\\d+)\\.com", in: body, options: [.caseInsensitive]) {
            if let r = Range(m.range(at: 1), in: body), let n = Int(body[r]), n > best {
                best = n
            }
        }
        return best
    }

    private func probeDomain(_ num: Int) -> (Int, String)? {
        guard let url = URL(string: "https://dizipalorjinal\(num).com/") else { return nil }
        let host = url.host?.lowercased() ?? "dizipalorjinal\(num).com"
        if DoHClient.shared.shouldUseDoHFirst(for: host) {
            if let (d, code, _, finalURL) = DoHClient.shared.fetch(url: url, referer: url.absoluteString),
               (200...399).contains(code) {
                let body = String(decoding: d.prefix(32000), as: UTF8.self).lowercased()
                if body.contains("dizipal") || body.contains("diziler") {
                    let hostStr = finalURL.host?.lowercased() ?? host
                    let hostNum = Int(firstRegexMatch("dizipalorjinal(\\d+)\\.com", in: hostStr) ?? "") ?? num
                    let realNum = extractBestOrjNum(body, fallback: hostNum)
                    return (realNum, "https://dizipalorjinal\(realNum).com/")
                }
            }
            return nil
        }
        var req = URLRequest(url: url)
        req.setValue(kUserAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("text/html,application/xhtml+xml,*/*;q=0.8", forHTTPHeaderField: "Accept")
        let sem = DispatchSemaphore(value: 0)
        var out: (Int, String)?
        let task = session.dataTask(with: req) { data, resp, _ in
            if let http = resp as? HTTPURLResponse,
               (200...399).contains(http.statusCode),
               let d = data {
                let body = String(decoding: d.prefix(32000), as: UTF8.self).lowercased()
                if body.contains("dizipal") || body.contains("diziler") {
                    let finalURL = http.url ?? url
                    let hostStr = finalURL.host?.lowercased() ?? host
                    let hostNum = Int(firstRegexMatch("dizipalorjinal(\\d+)\\.com", in: hostStr) ?? "") ?? num
                    let realNum = self.extractBestOrjNum(body, fallback: hostNum)
                    out = (realNum, "https://dizipalorjinal\(realNum).com/")
                }
            }
            sem.signal()
        }
        task.resume()
        if sem.wait(timeout: .now() + 3.0) == .timedOut {
            task.cancel()
        }
        if let hit = out { return hit }
        if let (d, code, _, finalURL) = DoHClient.shared.fetch(url: url, referer: url.absoluteString),
           (200...399).contains(code) {
            let body = String(decoding: d.prefix(32000), as: UTF8.self).lowercased()
            if body.contains("dizipal") || body.contains("diziler") {
                let hostStr = finalURL.host?.lowercased() ?? host
                let hostNum = Int(firstRegexMatch("dizipalorjinal(\\d+)\\.com", in: hostStr) ?? "") ?? num
                let realNum = extractBestOrjNum(body, fallback: hostNum)
                return (realNum, "https://dizipalorjinal\(realNum).com/")
            }
        }
        return nil
    }

    private static var memCache: (String, TimeInterval)? = nil
    private static let memLock = NSLock()

    func resolveLatestURL() -> String {
        Self.memLock.lock()
        if let c = Self.memCache, Date().timeIntervalSince1970 - c.1 < 600 {
            Self.memLock.unlock()
            return c.0
        }
        Self.memLock.unlock()

        let remoteStr = RemoteConfigManager.shared.currentSites().dizipalorj
        let remoteNum = Int(firstRegexMatch("dizipalorjinal(\\d+)\\.com", in: remoteStr) ?? "") ?? 35
        let saved = defaults.integer(forKey: lastNumKey)
        let base = max(saved >= 34 ? saved : 35, remoteNum)
        if let hit = probeDomain(base) {
            defaults.set(hit.0, forKey: lastNumKey)
            defaults.set(hit.1, forKey: lastURLKey)
            Self.memLock.lock(); Self.memCache = (hit.1, Date().timeIntervalSince1970); Self.memLock.unlock()
            return hit.1
        }
        var candidates: [Int] = []
        for i in 1...10 { candidates.append(base + i) }
        for i in 1...3 where base - i > 0 { candidates.append(base - i) }
        let grp = DispatchGroup()
        let lock = NSLock()
        var winner: (Int, String)?
        for n in candidates {
            grp.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                defer { grp.leave() }
                if let hit = self.probeDomain(n) {
                    lock.lock()
                    if winner == nil { winner = hit }
                    lock.unlock()
                }
            }
        }
        _ = grp.wait(timeout: .now() + 10)
        if let w = winner {
            defaults.set(w.0, forKey: lastNumKey)
            defaults.set(w.1, forKey: lastURLKey)
            Self.memLock.lock(); Self.memCache = (w.1, Date().timeIntervalSince1970); Self.memLock.unlock()
            return w.1
        }
        return defaults.string(forKey: lastURLKey) ?? "https://dizipalorjinal\(base).com/"
    }
}

// MARK: - Local HTTP Proxy Server (playlists + .jpg TS & fMP4 /api/stream auth proxy)

final class LocalProxyServer {
    let rootDir: URL
    private let stateLock = NSLock()
    private(set) var port: UInt16 = 0
    private var listenFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private var running = false
    private let acceptQueue = DispatchQueue(label: "com.local.filmizle.proxy.accept", qos: .userInitiated)
    private let workerQueue = DispatchQueue(label: "com.local.filmizle.proxy.worker", qos: .userInitiated, attributes: .concurrent)
    private let urlSession: URLSession

    private let authLock = NSLock()
    private var upstreamCookieHeader = ""
    private var upstreamReferer = ""
    private var sessionAuth: [String: (cookieHeader: String, referer: String)] = [:]

    var allowLoopbackUpstream = false

    init() {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("FilmIzleMac", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        self.rootDir = base

        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpMaximumConnectionsPerHost = 16
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 30
        cfg.waitsForConnectivity = true
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.urlSession = URLSession(configuration: cfg)
    }

    func setUpstreamAuth(sessionID: String? = nil, cookieHeader: String, referer: String) {
        authLock.lock()
        if let sid = sessionID, !sid.isEmpty {
            sessionAuth[sid] = (cookieHeader, referer)
        } else {
            upstreamCookieHeader = cookieHeader
            upstreamReferer = referer
        }
        authLock.unlock()
    }

    private func getUpstreamAuth(for sessionID: String?) -> (String, String) {
        authLock.lock()
        let pair: (String, String)
        if let sid = sessionID, !sid.isEmpty, let scoped = sessionAuth[sid] {
            pair = scoped
        } else {
            pair = (upstreamCookieHeader, upstreamReferer)
        }
        authLock.unlock()
        return pair
    }

    var isRunning: Bool {
        stateLock.lock()
        let ok = running && port > 0 && listenFD >= 0 && acceptSource != nil
        stateLock.unlock()
        return ok
    }

    @discardableResult
    func ensureRunning() -> Bool {
        try? FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
        if isRunning { return true }
        return start()
    }

    @discardableResult
    func start() -> Bool {
        stateLock.lock()
        if running && port > 0 && listenFD >= 0 && acceptSource != nil {
            stateLock.unlock()
            try? FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
            return true
        }
        stateLock.unlock()

        try? FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
        signal(SIGPIPE, SIG_IGN)

        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }

        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))

        let flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(0).bigEndian
        addr.sin_addr = in_addr(s_addr: UInt32(0x7f000001).bigEndian)

        let bindResult = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.bind(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            Darwin.close(fd)
            return false
        }

        var actualAddr = sockaddr_in()
        var actualLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameResult = withUnsafeMutablePointer(to: &actualAddr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.getsockname(fd, sa, &actualLen)
            }
        }
        let boundPort = UInt16(bigEndian: actualAddr.sin_port)
        guard nameResult == 0, boundPort > 0, Darwin.listen(fd, 128) == 0 else {
            Darwin.close(fd)
            return false
        }

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: acceptQueue)
        source.setEventHandler { [weak self] in
            self?.acceptPendingConnections(on: fd)
        }
        source.setCancelHandler {
            Darwin.shutdown(fd, SHUT_RDWR)
            Darwin.close(fd)
        }

        stateLock.lock()
        if running && port > 0 && listenFD >= 0 && acceptSource != nil {
            stateLock.unlock()
            source.cancel()
            return true
        }
        self.listenFD = fd
        self.port = boundPort
        self.acceptSource = source
        self.running = true
        stateLock.unlock()

        source.resume()
        return true
    }

    func stop() {
        stateLock.lock()
        let src = acceptSource
        let fd = listenFD
        running = false
        port = 0
        listenFD = -1
        acceptSource = nil
        stateLock.unlock()

        if let src = src {
            src.cancel()
        } else if fd >= 0 {
            Darwin.shutdown(fd, SHUT_RDWR)
            Darwin.close(fd)
        }
    }

    func shutdownAndCleanup() {
        stop()
        authLock.lock()
        upstreamCookieHeader = ""
        upstreamReferer = ""
        sessionAuth.removeAll()
        authLock.unlock()
        try? FileManager.default.removeItem(at: rootDir)
    }

    func cleanupOld(keeping sessionID: String) {
        authLock.lock()
        sessionAuth = sessionAuth.filter { $0.key == sessionID }
        authLock.unlock()
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: rootDir, includingPropertiesForKeys: [.isDirectoryKey]) else { return }
        for item in items where item.lastPathComponent != sessionID {
            let isDir = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDir {
                try? fm.removeItem(at: item)
            }
        }
    }

    func appURL() -> URL {
        return URL(string: "http://127.0.0.1:\(port)/app.html")!
    }

    func masterURL(for sessionID: String) -> URL {
        return URL(string: "http://127.0.0.1:\(port)/\(sessionID)/master.m3u8")!
    }

    func proxySegmentURL(for remoteURL: String, route: String = "seg.ts", sessionID: String? = nil) -> String {
        if let sid = sessionID, !sid.isEmpty {
            let encSid = sid.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? sid
            return "http://127.0.0.1:\(port)/\(route)?s=\(encSid)&u=\(base64URLEncode(remoteURL))"
        }
        return "http://127.0.0.1:\(port)/\(route)?u=\(base64URLEncode(remoteURL))"
    }

    private func acceptPendingConnections(on fd: Int32) {
        while true {
            stateLock.lock()
            let active = running && listenFD == fd
            stateLock.unlock()
            guard active else { break }

            var clientAddr = sockaddr_in()
            var clientLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr -> Int32 in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    Darwin.accept(fd, sa, &clientLen)
                }
            }
            if clientFD < 0 {
                if errno == EWOULDBLOCK || errno == EAGAIN || errno == EINTR { break }
                break
            }
            var one: Int32 = 1
            setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            var tv = timeval(tv_sec: 15, tv_usec: 0)
            setsockopt(clientFD, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            setsockopt(clientFD, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            let cFlags = fcntl(clientFD, F_GETFL, 0)
            if cFlags >= 0 && (cFlags & O_NONBLOCK) != 0 {
                _ = fcntl(clientFD, F_SETFL, cFlags & ~O_NONBLOCK)
            }
            workerQueue.async { [weak self] in
                self?.handleClient(fd: clientFD)
            }
        }
    }

    private func readRequestHeader(fd: Int32) -> String? {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        let terminator = Data([13, 10, 13, 10])
        while buffer.count < 32768 {
            let n = Darwin.read(fd, &chunk, chunk.count)
            if n <= 0 { break }
            buffer.append(chunk, count: n)
            if buffer.range(of: terminator) != nil { break }
        }
        return String(data: buffer, encoding: .utf8)
    }

    private func writeAll(fd: Int32, data: Data) -> Bool {
        return data.withUnsafeBytes { rawBuf -> Bool in
            guard let base = rawBuf.baseAddress else { return true }
            var totalSent = 0
            while totalSent < data.count {
                let sent = Darwin.write(fd, base.advanced(by: totalSent), data.count - totalSent)
                if sent <= 0 { return false }
                totalSent += sent
            }
            return true
        }
    }

    private func sendResponse(fd: Int32, status: Int, reason: String, headers: [String: String], body: Data, isHead: Bool) {
        var head = "HTTP/1.1 \(status) \(reason)\r\n"
        var allHeaders = headers
        if allHeaders["Content-Length"] == nil {
            allHeaders["Content-Length"] = "\(body.count)"
        }
        allHeaders["Connection"] = "close"
        for (k, v) in allHeaders {
            head += "\(k): \(v)\r\n"
        }
        head += "\r\n"
        guard let headData = head.data(using: .utf8) else { return }
        if !writeAll(fd: fd, data: headData) { return }
        if !isHead && !body.isEmpty {
            _ = writeAll(fd: fd, data: body)
        }
    }

    private func handleClient(fd: Int32) {
        defer { Darwin.close(fd) }
        guard let rawReq = readRequestHeader(fd: fd) else { return }
        let lines = rawReq.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return }
        let parts = requestLine.components(separatedBy: " ")
        guard parts.count >= 2 else { return }

        let method = parts[0].uppercased()
        let isHead = (method == "HEAD")
        guard method == "GET" || method == "HEAD" else {
            sendResponse(fd: fd, status: 405, reason: "Method Not Allowed", headers: [:], body: Data(), isHead: true)
            return
        }

        let target = parts[1]
        var rangeHeader: String? = nil
        for line in lines.dropFirst() {
            if line.lowercased().hasPrefix("range:") {
                rangeHeader = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
            }
        }

        let pathAndQuery = target.components(separatedBy: "?")
        let path = pathAndQuery[0]
        let query = pathAndQuery.count > 1 ? pathAndQuery[1] : ""

        if path == "/seg.ts" || path == "/seg.mp4" || path == "/seg.key" {
            handleSegmentProxy(fd: fd, route: path, query: query, rangeHeader: rangeHeader, isHead: isHead)
        } else {
            handleLocalFile(fd: fd, path: path, rangeHeader: rangeHeader, isHead: isHead)
        }
    }

    private func handleLocalFile(fd: Int32, path: String, rangeHeader: String?, isHead: Bool) {
        let trimmed = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if trimmed.isEmpty || trimmed.contains("..") {
            sendResponse(fd: fd, status: 404, reason: "Not Found", headers: [:], body: Data(), isHead: isHead)
            return
        }
        let fileURL = rootDir.appendingPathComponent(trimmed).standardizedFileURL
        guard fileURL.path.hasPrefix(rootDir.standardizedFileURL.path + "/"),
              let fullData = try? Data(contentsOf: fileURL) else {
            sendResponse(fd: fd, status: 404, reason: "Not Found", headers: [:], body: Data(), isHead: isHead)
            return
        }

        let ext = fileURL.pathExtension.lowercased()
        let contentType = ext == "html" ? "text/html; charset=utf-8"
            : (ext == "m3u8" ? "application/vnd.apple.mpegurl"
            : (ext == "vtt" ? "text/vtt; charset=utf-8" : "application/octet-stream"))
        var headers = [
            "Content-Type": contentType,
            "Accept-Ranges": "bytes",
            "Cache-Control": "no-store"
        ]

        if let rng = rangeHeader, rng.lowercased().hasPrefix("bytes="), !fullData.isEmpty {
            let spec = rng.dropFirst(6).components(separatedBy: ",")[0]
            let bounds = spec.components(separatedBy: "-")
            if bounds.count == 2 {
                let total = fullData.count
                let start = Int(bounds[0]) ?? 0
                let endReq = bounds[1].isEmpty ? (total - 1) : (Int(bounds[1]) ?? (total - 1))
                let clampedStart = max(0, min(start, total - 1))
                let clampedEnd = max(clampedStart, min(endReq, total - 1))
                let slice = fullData.subdata(in: clampedStart..<(clampedEnd + 1))
                headers["Content-Range"] = "bytes \(clampedStart)-\(clampedEnd)/\(total)"
                sendResponse(fd: fd, status: 206, reason: "Partial Content", headers: headers, body: slice, isHead: isHead)
                return
            }
        }

        sendResponse(fd: fd, status: 200, reason: "OK", headers: headers, body: fullData, isHead: isHead)
    }

    private func handleSegmentProxy(fd: Int32, route: String, query: String, rangeHeader: String?, isHead: Bool) {
        var encoded: String? = nil
        var sessionID: String? = nil
        for pair in query.components(separatedBy: "&") {
            let kv = pair.components(separatedBy: "=")
            if kv.count == 2 {
                if kv[0] == "u" { encoded = kv[1] }
                else if kv[0] == "s" { sessionID = kv[1].removingPercentEncoding ?? kv[1] }
            }
        }
        guard let enc = encoded,
              let remoteStr = base64URLDecode(enc),
              let remoteURL = URL(string: remoteStr),
              let scheme = remoteURL.scheme?.lowercased(),
              (scheme == "https" || scheme == "http"),
              let host = remoteURL.host?.lowercased() else {
            sendResponse(fd: fd, status: 400, reason: "Bad Request", headers: [:], body: Data(), isHead: isHead)
            return
        }

        let isLoopback = (host == "127.0.0.1" || host == "localhost" || host == "::1")
        if isLoopback {
            guard allowLoopbackUpstream, remoteURL.port != Int(self.port) else {
                sendResponse(fd: fd, status: 400, reason: "Bad Request", headers: [:], body: Data(), isHead: isHead)
                return
            }
        }

        var upstreamHeaders: [String: String] = ["User-Agent": kUserAgent, "Accept": "*/*"]
        let (cookieHdr, ref) = getUpstreamAuth(for: sessionID)
        if host.contains("hdfilmkedisi") && !cookieHdr.isEmpty {
            upstreamHeaders["Cookie"] = cookieHdr
        }
        if !ref.isEmpty {
            upstreamHeaders["Referer"] = ref
        }
        if let rng = rangeHeader {
            upstreamHeaders["Range"] = rng
        }

        let methodStr = isHead ? "HEAD" : "GET"
        var fetchedData: Data? = nil
        var fetchedStatus: Int? = nil
        var upCT = ""
        var fetchedCR: String? = nil
        var fetchedCL: String? = nil

        let useDoHFirst = (!isLoopback && scheme == "https" && DoHClient.shared.shouldUseDoHFirst(for: host))
        if useDoHFirst {
            for attempt in 0...2 {
                if let (d, code, ct, _) = DoHClient.shared.fetch(url: remoteURL, referer: ref, extraHeaders: upstreamHeaders, method: methodStr, isMedia: true) {
                    fetchedStatus = code
                    fetchedData = d
                    upCT = ct.lowercased()
                    if code < 500 { break }
                }
                if attempt < 2 { Thread.sleep(forTimeInterval: 0.15) }
            }
        } else {
            var req = URLRequest(url: remoteURL)
            req.httpMethod = methodStr
            for (k, v) in upstreamHeaders { req.setValue(v, forHTTPHeaderField: k) }

            var hadNetworkFailure = false
            for attempt in 0...2 {
                let sem = DispatchSemaphore(value: 0)
                var tryData: Data? = nil
                var tryResp: HTTPURLResponse? = nil
                var tryErr: Error? = nil
                let task = urlSession.dataTask(with: req) { data, resp, err in
                    tryData = data
                    tryResp = resp as? HTTPURLResponse
                    tryErr = err
                    sem.signal()
                }
                task.resume()
                if sem.wait(timeout: .now() + 9) == .timedOut {
                    task.cancel()
                    hadNetworkFailure = true
                    if attempt < 2 { Thread.sleep(forTimeInterval: 0.15); continue }
                    break
                }
                if tryErr != nil || tryResp == nil {
                    hadNetworkFailure = true
                    if attempt < 2 { Thread.sleep(forTimeInterval: 0.15); continue }
                    break
                }
                if let r = tryResp {
                    fetchedStatus = r.statusCode
                    fetchedData = tryData
                    upCT = (r.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
                    fetchedCR = r.value(forHTTPHeaderField: "Content-Range")
                    fetchedCL = r.value(forHTTPHeaderField: "Content-Length")
                    if r.statusCode < 500 { break }
                }
                if attempt < 2 { Thread.sleep(forTimeInterval: 0.15) }
            }

            if fetchedStatus == nil && hadNetworkFailure && !isLoopback && scheme == "https" {
                if let (d, code, ct, _) = DoHClient.shared.fetch(url: remoteURL, referer: ref, extraHeaders: upstreamHeaders, method: methodStr, isMedia: true) {
                    fetchedStatus = code
                    fetchedData = d
                    upCT = ct.lowercased()
                }
            }
        }

        guard let status = fetchedStatus else {
            sendResponse(fd: fd, status: 502, reason: "Bad Gateway", headers: [:], body: Data(), isHead: isHead)
            return
        }

        let contentType: String
        if route == "/seg.key" {
            contentType = "application/octet-stream"
        } else if route == "/seg.mp4" || upCT.contains("mp4") {
            contentType = "video/mp4"
        } else if route == "/seg.ts" || upCT.contains("image/") || upCT.contains("text/") || remoteStr.lowercased().hasSuffix(".jpg") {
            contentType = "video/mp2t"
        } else {
            contentType = upCT.isEmpty ? "video/mp2t" : upCT
        }

        var headers: [String: String] = [
            "Content-Type": contentType,
            "Accept-Ranges": "bytes",
            "Cache-Control": "public, max-age=3600"
        ]
        if let cr = fetchedCR {
            headers["Content-Range"] = cr
        }
        if isHead, let cl = fetchedCL {
            headers["Content-Length"] = cl
        }
        let body = isHead ? Data() : (fetchedData ?? Data())
        let reason = HTTPURLResponse.localizedString(forStatusCode: status).capitalized
        sendResponse(fd: fd, status: status, reason: reason, headers: headers, body: body, isHead: isHead)
    }
}

// MARK: - Extractor

struct MovieStreamResult {
    let sessionID: String
    let title: String
    let resolutionLabel: String
    let sourceLabel: String
    let masterURL: URL
    let audioCount: Int
    let subtitleCount: Int
    let watchKey: String
    let resumeSeconds: Int
    let comparedCount: Int
}

final class ExtractionError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { return message }
}

final class StreamExtractor {
    private let session: URLSession
    private let cookieStorage: HTTPCookieStorage

    init(cookies: [HTTPCookie]) {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 25
        cfg.httpShouldSetCookies = true
        let storage = cfg.httpCookieStorage ?? HTTPCookieStorage.shared
        for cookie in cookies {
            storage.setCookie(cookie)
        }
        cfg.httpCookieStorage = storage
        self.cookieStorage = storage
        self.session = URLSession(configuration: cfg)
    }

    private func cookieHeaderForHDFilmKedisi() -> String {
        let list = cookieStorage.cookies ?? []
        var pairs: [String] = []
        for c in list where c.domain.contains("hdfilmkedisi") {
            pairs.append("\(c.name)=\(c.value)")
        }
        return pairs.joined(separator: "; ")
    }

    private func absURL(_ uri: String, baseURL: String = kBaseURL) -> URL? {
        if uri.hasPrefix("http://") || uri.hasPrefix("https://") {
            return URL(string: uri)
        }
        if let base = URL(string: baseURL), let resolved = URL(string: uri, relativeTo: base)?.absoluteURL {
            return resolved
        }
        if uri.hasPrefix("/") {
            return URL(string: kBaseURL + uri)
        }
        return URL(string: kBaseURL + "/" + uri)
    }

    private func syncGet(url: URL, referer: String, retries: Int = 1, extraHeaders: [String: String] = [:]) throws -> (Data, String) {
        let host = url.host?.lowercased() ?? ""
        let refHost = URL(string: referer)?.host?.lowercased() ?? ""
        let secSite = (!host.isEmpty && host == refHost) ? "same-origin" : "cross-site"
        let useDoHFirst = (url.scheme?.lowercased() == "https" && DoHClient.shared.shouldUseDoHFirst(for: host))
        var lastError: Error? = nil
        for attempt in 0...retries {
            if useDoHFirst {
                if let (d, code, ct, _) = DoHClient.shared.fetch(url: url, referer: referer, cookies: self.cookieStorage.cookies ?? [], extraHeaders: extraHeaders) {
                    if code >= 500 && attempt < retries {
                        Thread.sleep(forTimeInterval: 0.4)
                        continue
                    }
                    guard (200...299).contains(code) else {
                        throw ExtractionError("HTTP \(code) hatası.")
                    }
                    return (d, ct)
                }
                lastError = ExtractionError("Bağlantı zaman aşımına uğradı.")
                if attempt < retries {
                    Thread.sleep(forTimeInterval: 0.4)
                    continue
                }
                throw lastError!
            }

            var req = URLRequest(url: url)
            req.httpMethod = "GET"
            req.setValue(kUserAgent, forHTTPHeaderField: "User-Agent")
            req.setValue(referer, forHTTPHeaderField: "Referer")
            req.setValue("*/*", forHTTPHeaderField: "Accept")
            req.setValue("tr-TR,tr;q=0.9,en-US;q=0.8,en;q=0.7", forHTTPHeaderField: "Accept-Language")
            req.setValue("empty", forHTTPHeaderField: "Sec-Fetch-Dest")
            req.setValue("cors", forHTTPHeaderField: "Sec-Fetch-Mode")
            req.setValue(secSite, forHTTPHeaderField: "Sec-Fetch-Site")
            for (k, v) in extraHeaders {
                req.setValue(v, forHTTPHeaderField: k)
            }

            let sem = DispatchSemaphore(value: 0)
            var outData: Data?
            var outResp: HTTPURLResponse?
            var outErr: Error?

            let task = session.dataTask(with: req) { data, resp, err in
                outData = data
                outResp = resp as? HTTPURLResponse
                outErr = err
                sem.signal()
            }
            task.resume()
            if sem.wait(timeout: .now() + 12) == .timedOut {
                task.cancel()
                if let (d, code, ct, _) = DoHClient.shared.fetch(url: url, referer: referer, cookies: self.cookieStorage.cookies ?? [], extraHeaders: extraHeaders),
                   (200...299).contains(code) {
                    return (d, ct)
                }
                lastError = ExtractionError("Bağlantı zaman aşımına uğradı.")
                if attempt < retries {
                    Thread.sleep(forTimeInterval: 0.4)
                    continue
                }
                throw lastError!
            }

            if let err = outErr {
                if let (d, code, ct, _) = DoHClient.shared.fetch(url: url, referer: referer, cookies: self.cookieStorage.cookies ?? [], extraHeaders: extraHeaders),
                   (200...299).contains(code) {
                    return (d, ct)
                }
                lastError = ExtractionError("Bağlantı hatası: \(err.localizedDescription)")
                if attempt < retries {
                    Thread.sleep(forTimeInterval: 0.4)
                    continue
                }
                throw lastError!
            }
            guard let http = outResp, let data = outData else {
                lastError = ExtractionError("Sunucudan yanıt alınamadı.")
                if attempt < retries {
                    Thread.sleep(forTimeInterval: 0.4)
                    continue
                }
                throw lastError!
            }
            if http.statusCode >= 500 && attempt < retries {
                Thread.sleep(forTimeInterval: 0.4)
                continue
            }
            guard (200...299).contains(http.statusCode) else {
                throw ExtractionError("HTTP \(http.statusCode) hatası.")
            }
            let ct = http.value(forHTTPHeaderField: "Content-Type") ?? ""
            return (data, ct)
        }
        throw lastError ?? ExtractionError("Bilinmeyen bağlantı hatası.")
    }

    private func syncPostJSON(url: URL, payload: [String: Any], referer: String) throws -> [String: Any] {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue(kUserAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(referer, forHTTPHeaderField: "Referer")
        req.setValue(kBaseURL, forHTTPHeaderField: "Origin")
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let sem = DispatchSemaphore(value: 0)
        var outData: Data?
        var outResp: HTTPURLResponse?
        var outErr: Error?

        let task = session.dataTask(with: req) { data, resp, err in
            outData = data
            outResp = resp as? HTTPURLResponse
            outErr = err
            sem.signal()
        }
        task.resume()
        if sem.wait(timeout: .now() + 20) == .timedOut {
            task.cancel()
            throw ExtractionError("Oynatma API zaman aşımına uğradı.")
        }
        if let err = outErr {
            throw ExtractionError("Oynatma API hatası: \(err.localizedDescription)")
        }
        guard let http = outResp, let data = outData else {
            throw ExtractionError("Oynatma API yanıt vermedi.")
        }
        guard (200...299).contains(http.statusCode) else {
            throw ExtractionError("Oynatma API hatası (HTTP \(http.statusCode)).")
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ExtractionError("Oynatma API JSON okunamadı.")
        }
        return obj
    }

    private func rewritePlaylistSegments(_ text: String, proxy: LocalProxyServer, baseURL: String = kBaseURL, forceProxy: Bool = false, sessionID: String? = nil) -> (String, Bool) {
        let usesFMP4 = text.contains("#EXT-X-MAP:")
        let route = usesFMP4 ? "seg.mp4" : "seg.ts"
        let lines = text.components(separatedBy: CharacterSet.newlines)
        var out: [String] = []

        for rawLine in lines {
            var line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if line.hasPrefix("#EXT-X-KEY:") {
                if let uri = firstRegexMatch("URI=\"([^\"]+)\"", in: line), let abs = absURL(uri, baseURL: baseURL) {
                    let proxied = proxy.proxySegmentURL(for: abs.absoluteString, route: "seg.key", sessionID: sessionID)
                    line = line.replacingOccurrences(of: "URI=\"\(uri)\"", with: "URI=\"\(proxied)\"")
                }
                out.append(line)
            } else if line.hasPrefix("#EXT-X-MAP:") {
                if let uri = firstRegexMatch("URI=\"([^\"]+)\"", in: line), let abs = absURL(uri, baseURL: baseURL) {
                    let proxied = proxy.proxySegmentURL(for: abs.absoluteString, route: "seg.mp4", sessionID: sessionID)
                    line = line.replacingOccurrences(of: "URI=\"\(uri)\"", with: "URI=\"\(proxied)\"")
                }
                out.append(line)
            } else if !line.hasPrefix("#") {
                let isRel = !line.hasPrefix("http://") && !line.hasPrefix("https://")
                if let abs = absURL(line, baseURL: baseURL) {
                    if forceProxy || isRel {
                        out.append(proxy.proxySegmentURL(for: abs.absoluteString, route: route, sessionID: sessionID))
                    } else {
                        out.append(abs.absoluteString)
                    }
                } else {
                    out.append(line)
                }
            } else {
                out.append(line)
            }
        }
        return (out.joined(separator: "\n") + "\n", usesFMP4)
    }

    private func decryptDiziPlayerHTML(_ embedHTML: String) -> String {
        guard let fnName = firstRegexMatch(
            "var\\s+([A-Za-z0-9_$]+)\\s*=\\s*function\\s*\\(\\w+\\)\\s*\\{\\s*return\\s+atob\\(\\w+\\.split\\(['\"]{2}\\)\\.reverse\\(\\)\\.join\\(['\"]{2}\\)",
            in: embedHTML
        ) else {
            return embedHTML
        }
        let escapedFn = NSRegularExpression.escapedPattern(for: fnName)
        var decoded: [String] = []
        for match in allRegexMatches("\(escapedFn)\\(\\s*[\"']([^\"']*)[\"']\\s*\\)", in: embedHTML) {
            if let r = Range(match.range(at: 1), in: embedHTML) {
                let rev = String(String(embedHTML[r]).reversed())
                if let d = Data(base64Encoded: rev), let s = String(data: d, encoding: .utf8) {
                    decoded.append(s)
                } else {
                    decoded.append("")
                }
            }
        }
        guard decoded.count >= 2, decoded[0].hasPrefix("U2FsdGVkX1"),
              var plain = cryptojsAESDecrypt(b64Cipher: decoded[0], passphrase: decoded[1]) else {
            return embedHTML
        }
        if let arrBody = firstRegexMatch("=\\s*\\[((?:\\s*[\"'][^\"']*[\"']\\s*,?)+)\\]\\.join\\(['\"]{2}\\)", in: embedHTML) {
            var token = ""
            for pm in allRegexMatches("[\"']([^\"']*)[\"']", in: arrBody) {
                if let r = Range(pm.range(at: 1), in: arrBody) {
                    token += String(arrBody[r])
                }
            }
            let repl = decoded.count > 2 ? decoded[2] : ""
            if !token.isEmpty {
                plain = plain.replacingOccurrences(of: token, with: repl)
            }
        }
        return plain
    }

    private func syncPostForm(url: URL, params: [String: String], referer: String, extraHeaders: [String: String] = [:]) throws -> [String: Any] {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue(kUserAgent, forHTTPHeaderField: "User-Agent")
        req.setValue(referer, forHTTPHeaderField: "Referer")
        req.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json, text/javascript, */*; q=0.01", forHTTPHeaderField: "Accept")
        req.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        for (k, v) in extraHeaders {
            req.setValue(v, forHTTPHeaderField: k)
        }
        let bodyStr = params.map { k, v in
            let ek = k.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? k
            let ev = v.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? v
            return "\(ek)=\(ev)"
        }.joined(separator: "&")
        req.httpBody = bodyStr.data(using: .utf8)

        let sem = DispatchSemaphore(value: 0)
        var outData: Data?
        var outResp: HTTPURLResponse?
        var outErr: Error?
        let task = session.dataTask(with: req) { data, resp, err in
            outData = data
            outResp = resp as? HTTPURLResponse
            outErr = err
            sem.signal()
        }
        task.resume()
        if sem.wait(timeout: .now() + 15) == .timedOut {
            task.cancel()
            throw ExtractionError("POST zaman aşımına uğradı.")
        }
        if let err = outErr { throw ExtractionError("Bağlantı hatası: \(err.localizedDescription)") }
        guard let http = outResp, (200...299).contains(http.statusCode), let data = outData,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ExtractionError("Form yanıtı okunamadı.")
        }
        return json
    }

    private func measureBundleBitrateKbps(sessionID: String, proxy: LocalProxyServer) -> Int {
        let vFile = proxy.rootDir.appendingPathComponent(sessionID, isDirectory: true).appendingPathComponent("video.m3u8")
        guard let text = try? String(contentsOf: vFile, encoding: .utf8) else { return 0 }
        let lines = text.components(separatedBy: CharacterSet.newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        var segs: [(Double, String)] = []
        for i in 0..<lines.count {
            if lines[i].hasPrefix("#EXTINF:") && i + 1 < lines.count && !lines[i + 1].hasPrefix("#") {
                if let dStr = firstRegexMatch("#EXTINF:([\\d.]+)", in: lines[i]), let d = Double(dStr), d > 0 {
                    segs.append((d, lines[i + 1]))
                }
            }
        }
        guard !segs.isEmpty else { return 0 }
        let sampleIdx = min(10, segs.count / 4)
        let (dur, segStr) = segs[sampleIdx]
        guard let segURL = URL(string: segStr) else { return 0 }

        var req = URLRequest(url: segURL)
        req.httpMethod = "HEAD"
        req.setValue(kUserAgent, forHTTPHeaderField: "User-Agent")
        let sem = DispatchSemaphore(value: 0)
        var kbps = 0
        let task = session.dataTask(with: req) { _, resp, _ in
            if let http = resp as? HTTPURLResponse,
               let clStr = http.value(forHTTPHeaderField: "Content-Length"),
               let cl = Double(clStr), cl > 0 {
                kbps = Int((cl * 8.0) / dur / 1000.0)
            }
            sem.signal()
        }
        task.resume()
        _ = sem.wait(timeout: .now() + 6)
        if kbps > 0 { return kbps }

        // Some CDNs omit Content-Length on HEAD; fetch 1 mid-stream segment to measure.
        var getReq = URLRequest(url: segURL)
        getReq.httpMethod = "GET"
        getReq.setValue(kUserAgent, forHTTPHeaderField: "User-Agent")
        let sem2 = DispatchSemaphore(value: 0)
        let task2 = session.dataTask(with: getReq) { data, _, _ in
            if let d = data, !d.isEmpty {
                kbps = Int((Double(d.count) * 8.0) / dur / 1000.0)
            }
            sem2.signal()
        }
        task2.resume()
        _ = sem2.wait(timeout: .now() + 8)
        return kbps
    }

    func listStreamSources(urls: [String], proxy: LocalProxyServer) -> [[String: Any]] {
        let clean = urls.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !clean.isEmpty else { return [] }

        func sourceName(_ u: String) -> String {
            let ul = u.lowercased()
            if ul.contains("hdfilmkedisi") { return "HDFilmKedisi" }
            if ul.contains("dizipalorjinal") { return "DiziPAL Orj" }
            if ul.contains("dizipal") { return "DiziPAL" }
            if ul.contains("ddizibox.") { return "DDiziBOX" }
            if ul.contains("dizibox.") { return "DiziBOX" }
            return "Dizi.life"
        }

        let grp = DispatchGroup()
        let lock = NSLock()
        var items: [[String: Any]] = []

        for u in clean {
            grp.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                defer { grp.leave() }
                let sName = sourceName(u)
                var entry: [String: Any]
                do {
                    let res = try self.extractMovie(pageURLString: u, proxy: proxy)
                    let healthy = self.verifyFirstSegment(sessionID: res.sessionID, proxy: proxy)
                    let kbps = healthy ? self.measureBundleBitrateKbps(sessionID: res.sessionID, proxy: proxy) : 0
                    let parts = res.resolutionLabel.components(separatedBy: "×")
                    let w = parts.count == 2 ? (Int(parts[0]) ?? 0) : 0
                    let h = parts.count == 2 ? (Int(parts[1]) ?? 0) : 0
                    if !healthy {
                        let sessDir = proxy.rootDir.appendingPathComponent(res.sessionID, isDirectory: true)
                        try? FileManager.default.removeItem(at: sessDir)
                    }
                    entry = [
                        "url": u,
                        "source": res.sourceLabel.isEmpty ? sName : res.sourceLabel,
                        "resolution": res.resolutionLabel,
                        "width": w,
                        "height": h,
                        "bitrate_kbps": kbps,
                        "subtitles": res.subtitleCount,
                        "healthy": healthy,
                        "error": healthy ? "" : "Sunucu yanıt vermiyor (502)",
                        "session_id": healthy ? res.sessionID : "",
                        "title": res.title,
                        "master_url": res.masterURL.absoluteString,
                        "audio_count": res.audioCount
                    ]
                } catch {
                    entry = [
                        "url": u,
                        "source": sName,
                        "resolution": "-",
                        "width": 0,
                        "height": 0,
                        "bitrate_kbps": 0,
                        "subtitles": 0,
                        "healthy": false,
                        "error": error.localizedDescription
                    ]
                }
                lock.lock()
                items.append(entry)
                lock.unlock()
            }
        }
        _ = grp.wait(timeout: .now() + 20)

        func perceptualScore(_ r: [String: Any]) -> Double {
            guard (r["healthy"] as? Bool) == true else { return 0.0 }
            let w = Double((r["width"] as? Int) ?? 0)
            let h = Double((r["height"] as? Int) ?? 0)
            let pixels = max(1.0, w * h)
            let kbps = Double((r["bitrate_kbps"] as? Int) ?? 0)
            if kbps <= 0 { return pixels / 1000.0 }
            let bppRatio = min(1.0, kbps / max(1.0, pixels * 0.0012))
            let resBonus = 0.35 * min(pixels / (1920.0 * 1080.0), 1.0) * bppRatio
            return kbps * (1.0 + resBonus)
        }

        return items.sorted { a, b in
            let ha = (a["healthy"] as? Bool) == true ? 1 : 0
            let hb = (b["healthy"] as? Bool) == true ? 1 : 0
            if ha != hb { return ha > hb }
            let sa = perceptualScore(a)
            let sb = perceptualScore(b)
            if sa != sb { return sa > sb }
            let ka = (a["bitrate_kbps"] as? Int) ?? 0
            let kb = (b["bitrate_kbps"] as? Int) ?? 0
            if ka != kb { return ka > kb }
            let areaA = ((a["width"] as? Int) ?? 0) * ((a["height"] as? Int) ?? 0)
            let areaB = ((b["width"] as? Int) ?? 0) * ((b["height"] as? Int) ?? 0)
            return areaA > areaB
        }
    }

    private func verifyFirstSegment(sessionID: String, proxy: LocalProxyServer) -> Bool {
        let vFile = proxy.rootDir.appendingPathComponent(sessionID, isDirectory: true).appendingPathComponent("video.m3u8")
        guard let text = try? String(contentsOf: vFile, encoding: .utf8) else { return true }
        let firstSeg = text.components(separatedBy: CharacterSet.newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty && !$0.hasPrefix("#") }
        guard let segStr = firstSeg, let segURL = URL(string: segStr) else { return true }
        var req = URLRequest(url: segURL)
        req.setValue(kUserAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("bytes=0-1023", forHTTPHeaderField: "Range")
        let sem = DispatchSemaphore(value: 0)
        var ok = false
        let task = session.dataTask(with: req) { _, resp, _ in
            if let http = resp as? HTTPURLResponse, (200...399).contains(http.statusCode) {
                ok = true
            }
            sem.signal()
        }
        task.resume()
        if sem.wait(timeout: .now() + 8) == .timedOut {
            task.cancel()
        }
        return ok
    }

    func extractBestMovie(urls: [String], proxy: LocalProxyServer) throws -> MovieStreamResult {
        let clean = urls.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !clean.isEmpty else { throw ExtractionError("Oynatılacak adres bulunamadı.") }
        if clean.count == 1 {
            let res = try extractMovie(pageURLString: clean[0], proxy: proxy)
            if !verifyFirstSegment(sessionID: res.sessionID, proxy: proxy) {
                throw ExtractionError("\(res.sourceLabel) video sunucusu şu an hata veriyor (502/donma).")
            }
            let wk = WatchHistoryStore.shared.makeWatchKey(urls: clean, title: res.title)
            return MovieStreamResult(
                sessionID: res.sessionID,
                title: res.title,
                resolutionLabel: res.resolutionLabel,
                sourceLabel: res.sourceLabel,
                masterURL: res.masterURL,
                audioCount: res.audioCount,
                subtitleCount: res.subtitleCount,
                watchKey: wk,
                resumeSeconds: WatchHistoryStore.shared.getResumeSeconds(key: wk),
                comparedCount: 1
            )
        }

        let group = DispatchGroup()
        let lock = NSLock()
        var probed: [(url: String, area: Int, height: Int)] = []
        for u in clean {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                defer { group.leave() }
                let (w, h) = self.probeRealResolution(pageURLString: u)
                lock.lock()
                probed.append((u, w * h, h))
                lock.unlock()
            }
        }
        _ = group.wait(timeout: .now() + 14)

        let sorted = probed.sorted {
            if $0.area != $1.area { return $0.area > $1.area }
            return $0.height > $1.height
        }
        var lastErr: Error? = nil
        for item in (sorted.isEmpty ? clean.map { ($0, 0, 0) } : sorted) {
            do {
                let res = try extractMovie(pageURLString: item.url, proxy: proxy)
                if !verifyFirstSegment(sessionID: res.sessionID, proxy: proxy) {
                    lastErr = ExtractionError("\(res.sourceLabel) video sunucusu şu an hata veriyor.")
                    continue
                }
                let wk = WatchHistoryStore.shared.makeWatchKey(urls: clean, title: res.title)
                return MovieStreamResult(
                    sessionID: res.sessionID,
                    title: res.title,
                    resolutionLabel: res.resolutionLabel,
                    sourceLabel: res.sourceLabel,
                    masterURL: res.masterURL,
                    audioCount: res.audioCount,
                    subtitleCount: res.subtitleCount,
                    watchKey: wk,
                    resumeSeconds: WatchHistoryStore.shared.getResumeSeconds(key: wk),
                    comparedCount: clean.count
                )
            } catch {
                lastErr = error
            }
        }
        throw lastErr ?? ExtractionError("Hiçbir kaynaktan akış alınamadı.")
    }

    private func parseMaxResolution(masterText: String) -> (Int, Int) {
        var dims: [(Int, Int)] = []
        for m in allRegexMatches("RESOLUTION=(\\d+)x(\\d+)", in: masterText) {
            if let wr = Range(m.range(at: 1), in: masterText),
               let hr = Range(m.range(at: 2), in: masterText),
               let w = Int(masterText[wr]), let h = Int(masterText[hr]) {
                dims.append((w, h))
            }
        }
        guard !dims.isEmpty else { return (0, 0) }
        let allowed = dims.filter { $0.0 <= kMaxWidth && $0.1 <= kMaxHeight }
        let pool = allowed.isEmpty ? dims : allowed
        return pool.sorted { ($0.0 * $0.1, $0.1) > ($1.0 * $1.1, $1.1) }[0]
    }

    private func probeRealResolution(pageURLString: String) -> (Int, Int) {
        guard let url = URL(string: pageURLString), let host = url.host?.lowercased() else { return (0, 0) }
        if host.contains("hdfilmkedisi") {
            let parts = url.pathComponents.filter { $0 != "/" }
            guard parts.count >= 2 && parts[0] == "film" else { return (0, 0) }
            let slug = parts[1]
            let cleanStr = "\(kBaseURL)/film/\(slug)"
            guard let cleanURL = URL(string: cleanStr),
                  let (pb, _) = try? syncGet(url: cleanURL, referer: kHomeURL, retries: 0),
                  let pageHTML = String(data: pb, encoding: .utf8) else { return (0, 0) }
            let normPage = unescapeRSC(pageHTML)
            var movieID: String? = nil
            for pat in [
                "\"id\"\\s*:\\s*(\\d+)\\s*,\\s*\"slug\"\\s*:\\s*\"\(NSRegularExpression.escapedPattern(for: slug))\"",
                "\"movieId\"\\s*:\\s*(\\d+)",
                "/api/movies/(\\d+)/progress",
                "\"id\"\\s*:\\s*(\\d+)\\s*,\\s*\"tmdbId\"\\s*:"
            ] {
                if let m = firstRegexMatch(pat, in: normPage) { movieID = m; break }
            }
            guard let validID = movieID,
                  let srcJSON = firstRegexMatch("\"sources\"\\s*:\\s*(\\[(?:\\{.*?\\}(?:,\\s*\\{.*?\\})*)?\\])", in: normPage),
                  let srcData = srcJSON.data(using: .utf8),
                  var sources = try? JSONSerialization.jsonObject(with: srcData) as? [[String: Any]],
                  !sources.isEmpty else { return (0, 0) }
            sources.sort {
                let la = "\(($0["label"] as? String) ?? "") \(($0["provider"] as? String) ?? "")".lowercased()
                let lb = "\(($1["label"] as? String) ?? "") \(($1["provider"] as? String) ?? "")".lowercased()
                return (la.contains("yedek") ? 1 : 0) < (lb.contains("yedek") ? 1 : 0)
            }
            guard let sourceID = sources[0]["id"] as? String,
                  let playURL = URL(string: "\(kBaseURL)/api/movies/\(validID)/play"),
                  let playResp = try? syncPostJSON(url: playURL, payload: ["sourceId": sourceID], referer: cleanStr),
                  (playResp["ok"] as? Bool) == true,
                  let embedRel = playResp["src"] as? String,
                  let embedURL = absURL(embedRel),
                  let (eb, _) = try? syncGet(url: embedURL, referer: cleanStr, retries: 0),
                  let eHTML = String(data: eb, encoding: .utf8) else { return (0, 0) }
            let normE = unescapeRSC(eHTML)
            guard let masterRel = firstRegexMatch("\"masterUrl\"\\s*:\\s*\"(/api/stream/[A-Za-z0-9_-]+)\"", in: normE),
                  let mURL = absURL(masterRel),
                  let (mb, _) = try? syncGet(url: mURL, referer: embedURL.absoluteString, retries: 0),
                  let mTxt = String(data: mb, encoding: .utf8) else { return (0, 0) }
            return parseMaxResolution(masterText: mTxt)
        }
        if firstRegexMatch("dizi\\d*\\.life$", in: host, group: 0) != nil {
            guard let (pb, _) = try? syncGet(url: url, referer: pageURLString, retries: 0),
                  let html = String(data: pb, encoding: .utf8) else { return (0, 0) }
            let iframes = allRegexMatches("<iframe[^>]+src=[\"']([^\"']+)[\"']", in: html, options: [.caseInsensitive]).compactMap { m -> String? in
                guard let r = Range(m.range(at: 1), in: html) else { return nil }
                return htmlUnescapeBasic(String(html[r]))
            }
            guard let rawP = iframes.first(where: { $0.contains("/player/") }) ?? iframes.first,
                  let pURL = absURL(rawP, baseURL: pageURLString),
                  let (eb, _) = try? syncGet(url: pURL, referer: pageURLString, retries: 0),
                  let eHTML = String(data: eb, encoding: .utf8) else { return (0, 0) }
            let plain = decryptDiziPlayerHTML(eHTML)
            guard let mFile = firstRegexMatch("file\\s*:\\s*[\"']([^\"']+\\.m3u8[^\"']*)[\"']", in: plain),
                  let mURL = URL(string: htmlUnescapeBasic(mFile)),
                  let (mb, _) = try? syncGet(url: mURL, referer: pURL.absoluteString, retries: 0),
                  let mTxt = String(data: mb, encoding: .utf8) else { return (0, 0) }
            return parseMaxResolution(masterText: mTxt)
        }
        if host.contains("ddizibox.") {
            let origin = "\(url.scheme ?? "https")://\(url.host ?? "ddizibox.live")/"
            guard let (pb, _) = try? syncGet(url: url, referer: origin, retries: 0),
                  let pHTML = String(data: pb, encoding: .utf8),
                  let pv = firstRegexMatch("data-pv=[\"']([^\"']+)[\"']", in: pHTML) else { return (0, 0) }
            let pBase = firstRegexMatch("<script[^>]+src=[\"'](https?://[^\"']+?)/(?:assets/js/core|e/c)\\.js", in: pHTML, options: [.caseInsensitive]) ?? "https://pilavyerplay.top"
            let encSlug = pv.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? pv
            guard let pURL = URL(string: "\(pBase)/assets/js/s.php?s=\(encSlug)"),
                  let (eb, _) = try? syncGet(url: pURL, referer: origin, retries: 0),
                  let eHTML = String(data: eb, encoding: .utf8),
                  let rawStream = firstRegexMatch("\"stream\"\\s*:\\s*\"([^\"]+)\"", in: eHTML) else { return (0, 0) }
            let streamStr = rawStream.replacingOccurrences(of: "\\u0026", with: "&").replacingOccurrences(of: "\\/", with: "/")
            guard let sURL = URL(string: streamStr),
                  let (mb, _) = try? syncGet(url: sURL, referer: pURL.absoluteString, retries: 0),
                  let mTxt = String(data: mb, encoding: .utf8) else { return (0, 0) }
            return parseMaxResolution(masterText: mTxt)
        }
        if host.contains("dizipalorjinal") {
            let origin = "\(url.scheme ?? "https")://\(url.host ?? "dizipalorjinal33.com")/"
            guard let (pb, _) = try? syncGet(url: url, referer: origin, retries: 0),
                  let pHTML = String(data: pb, encoding: .utf8) else { return (0, 0) }
            let (mURL, pRef, _) = resolveDizipalOrjinalStream(pageURL: url, pageHTML: pHTML)
            guard let validM = mURL,
                  let (mb, _) = try? syncGet(url: validM, referer: pRef, retries: 0),
                  let mTxt = String(data: mb, encoding: .utf8) else { return (0, 0) }
            return parseMaxResolution(masterText: mTxt)
        }
        if host.contains("dizipal") {
            let origin = "\(url.scheme ?? "https")://\(url.host ?? "dizipal2168.com")/"
            let dpHeaders = [
                "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,*/*;q=0.8",
                "Sec-Fetch-Dest": "document",
                "Sec-Fetch-Mode": "navigate",
                "Sec-Fetch-Site": "same-origin"
            ]
            guard let (pb, _) = try? syncGet(url: url, referer: origin, retries: 0, extraHeaders: dpHeaders),
                  let pHTML = String(data: pb, encoding: .utf8) else { return (0, 0) }
            if pHTML.contains("Doğrulama · DiziPAL") || pHTML.contains("/_bcs?t=") || pHTML.contains("İnsan olduğunuzu doğruluyoruz") {
                return (0, 0)
            }
            let (mURL, pRef) = resolveDizipalStream(pageURL: url, pageHTML: pHTML)
            guard let validM = mURL,
                  let (mb, _) = try? syncGet(url: validM, referer: pRef, retries: 0),
                  let mTxt = String(data: mb, encoding: .utf8) else { return (0, 0) }
            return parseMaxResolution(masterText: mTxt)
        }
        return (0, 0)
    }

    func extractMovie(pageURLString: String, proxy: LocalProxyServer) throws -> MovieStreamResult {
        guard let parsed = URL(string: pageURLString.trimmingCharacters(in: .whitespacesAndNewlines)),
              let host = parsed.host?.lowercased() else {
            throw ExtractionError("Geçersiz sayfa adresi.")
        }

        if firstRegexMatch("(?:^|\\.)dizi\\d*\\.life$", in: host, group: 0) != nil {
            return try extractDiziLife(pageURL: parsed, proxy: proxy)
        }
        if host.contains("ddizibox.") {
            return try extractDDiziBOX(pageURL: parsed, proxy: proxy)
        }
        if host.contains("dizibox.") {
            return try extractDiziBOX(pageURL: parsed, proxy: proxy)
        }
        if host.contains("dizipalorjinal") {
            return try extractDizipalOrjinal(pageURL: parsed, proxy: proxy)
        }
        if host.contains("dizipal") {
            return try extractDizipal(pageURL: parsed, proxy: proxy)
        }
        guard host.contains("hdfilmkedisi") else {
            throw ExtractionError("Bu site harici oynatıcıya aktarılamıyor. HDFilmKedisi, Dizi.life, DiziBOX veya DiziPAL sayfalarını seç.")
        }

        let parts = parsed.pathComponents.filter { $0 != "/" }
        guard parts.count >= 2 && parts[0] == "film" else {
            throw ExtractionError("Önce bir filme tıklayıp film sayfasına gir.")
        }
        let slug = parts[1]
        let cleanURLString = "\(kBaseURL)/film/\(slug)"
        guard let cleanURL = URL(string: cleanURLString) else {
            throw ExtractionError("Geçersiz film adresi.")
        }

        // 1) Movie page HTML (also refreshes fc_view cookie)
        let (pageData, _) = try syncGet(url: cleanURL, referer: kHomeURL)
        let pageHTML = String(data: pageData, encoding: .utf8) ?? ""

        var title = slug.replacingOccurrences(of: "-", with: " ").capitalized
        if let rawTitle = firstRegexMatch("<title[^>]*>(.*?)</title>", in: pageHTML, options: [.caseInsensitive, .dotMatchesLineSeparators]) {
            var cleaned = htmlUnescapeBasic(rawTitle).trimmingCharacters(in: .whitespacesAndNewlines)
            if let range = cleaned.range(of: "| HD Film Kedisi", options: .caseInsensitive) {
                cleaned = String(cleaned[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
            }
            cleaned = cleaned.replacingOccurrences(of: " Türkçe İzle", with: "", options: .caseInsensitive).trimmingCharacters(in: .whitespaces)
            if !cleaned.isEmpty { title = cleaned }
        }

        let normPage = unescapeRSC(pageHTML)
        let idPatterns = [
            "\"id\"\\s*:\\s*(\\d+)\\s*,\\s*\"slug\"\\s*:\\s*\"\(NSRegularExpression.escapedPattern(for: slug))\"",
            "\"movieId\"\\s*:\\s*(\\d+)",
            "/api/movies/(\\d+)/progress",
            "\"id\"\\s*:\\s*(\\d+)\\s*,\\s*\"tmdbId\"\\s*:"
        ]
        var movieID: String? = nil
        for pat in idPatterns {
            if let m = firstRegexMatch(pat, in: normPage) {
                movieID = m
                break
            }
        }
        guard let validMovieID = movieID else {
            throw ExtractionError("Film kimliği bulunamadı.")
        }

        guard let sourcesJSON = firstRegexMatch("\"sources\"\\s*:\\s*(\\[(?:\\{.*?\\}(?:,\\s*\\{.*?\\})*)?\\])", in: normPage),
              let sourcesData = sourcesJSON.data(using: .utf8),
              var sources = try? JSONSerialization.jsonObject(with: sourcesData) as? [[String: Any]],
              !sources.isEmpty else {
            throw ExtractionError("Bu filmde oynatılabilir kaynak bulunamadı.")
        }

        // Prefer main H.264 Kedi Player over Kedi Yedek (often HEVC fMP4)
        sources.sort { a, b in
            let la = "\((a["label"] as? String) ?? "") \((a["provider"] as? String) ?? "")".lowercased()
            let lb = "\((b["label"] as? String) ?? "") \((b["provider"] as? String) ?? "")".lowercased()
            let ra = la.contains("yedek") ? 1 : 0
            let rb = lb.contains("yedek") ? 1 : 0
            return ra < rb
        }
        guard let sourceID = sources[0]["id"] as? String else {
            throw ExtractionError("Geçerli kaynak ID bulunamadı.")
        }

        // 2) POST /api/movies/<id>/play
        guard let playURL = URL(string: "\(kBaseURL)/api/movies/\(validMovieID)/play") else {
            throw ExtractionError("Oynatma adresi oluşturulamadı.")
        }
        let playResp = try syncPostJSON(url: playURL, payload: ["sourceId": sourceID], referer: cleanURLString)
        guard (playResp["ok"] as? Bool) == true, let embedRel = playResp["src"] as? String,
              let embedURL = absURL(embedRel) else {
            let errMsg = (playResp["error"] as? String) ?? "Yayın başlatılamadı."
            throw ExtractionError(errMsg)
        }

        // 3) Fetch /embed/<token> HTML
        let (embedData, _) = try syncGet(url: embedURL, referer: cleanURLString)
        let embedHTML = String(data: embedData, encoding: .utf8) ?? ""
        let normEmbed = unescapeRSC(embedHTML)
        let hfkCookieHeader = cookieHeaderForHDFilmKedisi()

        let masterRel = firstRegexMatch("\"masterUrl\"\\s*:\\s*\"(/api/stream/[A-Za-z0-9_-]+)\"", in: normEmbed)
        var textTracks: [[String: Any]] = []
        var seenTracks = Set<String>()

        if let tracksJSON = firstRegexMatch("\"textTracks\"\\s*:\\s*(\\[.*?\\])", in: normEmbed),
           let tData = tracksJSON.data(using: .utf8),
           let parsedTracks = try? JSONSerialization.jsonObject(with: tData) as? [[String: Any]] {
            for tr in parsedTracks {
                let rel = (tr["file"] as? String) ?? (tr["src"] as? String) ?? ""
                if (rel.hasPrefix("/api/stream/") || rel.hasPrefix("/api/subtitle")) && !seenTracks.contains(rel) {
                    seenTracks.insert(rel)
                    textTracks.append([
                        "url": rel,
                        "label": (tr["label"] as? String) ?? "Altyazı",
                        "lang": (tr["language"] as? String) ?? (tr["srclang"] as? String) ?? "",
                        "default": (tr["default"] as? Bool) ?? false
                    ])
                }
            }
        }

        for match in allRegexMatches("<track\\b[^>]*>", in: embedHTML, options: [.caseInsensitive]) {
            guard let range = Range(match.range, in: embedHTML) else { continue }
            let tag = String(embedHTML[range])
            guard let rawSrc = firstRegexMatch("src=\"(/api/(?:stream/|subtitle)[^\"]*)\"", in: tag) else { continue }
            let src = htmlUnescapeBasic(rawSrc)
            guard !seenTracks.contains(src) else { continue }
            seenTracks.insert(src)
            let label = htmlUnescapeBasic(firstRegexMatch("label=\"([^\"]*)\"", in: tag) ?? "Altyazı")
            let lang = firstRegexMatch("srcLang=\"([^\"]*)\"", in: tag, options: [.caseInsensitive]) ?? ""
            textTracks.append(["url": src, "label": label, "lang": lang, "default": tag.lowercased().contains("default")])
        }

        var masterText: String? = nil
        if let mr = masterRel, let mURL = absURL(mr) {
            let (mData, mCT) = try syncGet(url: mURL, referer: embedURL.absoluteString)
            let txt = String(data: mData, encoding: .utf8) ?? ""
            if mCT.lowercased().contains("mpegurl") || txt.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("#EXTM3U") {
                masterText = txt
            }
        }
        if masterText == nil {
            var candidates = Set<String>()
            for match in allRegexMatches("/api/stream/[A-Za-z0-9_-]+", in: embedHTML) {
                if let r = Range(match.range, in: embedHTML) {
                    candidates.insert(String(embedHTML[r]))
                }
            }
            for rel in candidates.sorted() where !seenTracks.contains(rel) {
                guard let u = absURL(rel), let (d, ct) = try? syncGet(url: u, referer: embedURL.absoluteString) else { continue }
                let txt = String(data: d, encoding: .utf8) ?? ""
                if ct.lowercased().contains("mpegurl") || txt.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("#EXTM3U") {
                    masterText = txt
                    break
                }
            }
        }
        guard let validMaster = masterText else {
            throw ExtractionError("HLS (.m3u8) akış listesi bulunamadı.")
        }

        return try buildHLSBundle(
            validMaster: validMaster,
            masterBaseURL: kBaseURL,
            embedReferer: embedURL.absoluteString,
            cookieHeader: hfkCookieHeader,
            slug: slug,
            title: title,
            sourceLabel: "Kedi Player",
            initialTracks: textTracks,
            pageURLString: cleanURLString,
            proxy: proxy,
            forceProxy: true
        )
    }

    private func unpackDeanEdwards(_ html: String) -> String {
        guard let regex = try? NSRegularExpression(
            pattern: "eval\\(function\\(p,a,c,k,e,[dr]\\)\\{.*?\\}\\('(.*?)',(\\d+),(\\d+),'(.*?)'\\.split\\('\\|'\\)",
            options: [.dotMatchesLineSeparators]
        ),
        let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
        let rP = Range(match.range(at: 1), in: html),
        let rA = Range(match.range(at: 2), in: html),
        let rC = Range(match.range(at: 3), in: html),
        let rK = Range(match.range(at: 4), in: html),
        let a = Int(html[rA]),
        let c = Int(html[rC]), a > 1 else {
            return html
        }
        let payload = String(html[rP])
        let k = String(html[rK]).components(separatedBy: "|")
        let chars = Array("0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ")

        func baseN(_ num: Int) -> String {
            if num == 0 { return "0" }
            var n = num
            var out = ""
            while n > 0 {
                out.insert(chars[n % a], at: out.startIndex)
                n /= a
            }
            return out
        }

        var lookup: [String: String] = [:]
        for i in 0..<c {
            let key = baseN(i)
            let val = (i < k.count && !k[i].isEmpty) ? k[i] : key
            lookup[key] = val
        }

        guard let wordRegex = try? NSRegularExpression(pattern: "\\b\\w+\\b") else { return payload }
        let ns = payload as NSString
        let matches = wordRegex.matches(in: payload, range: NSRange(location: 0, length: ns.length))
        var result = ""
        var lastLoc = 0
        for m in matches {
            if m.range.location > lastLoc {
                result += ns.substring(with: NSRange(location: lastLoc, length: m.range.location - lastLoc))
            }
            let w = ns.substring(with: m.range)
            result += lookup[w] ?? w
            lastLoc = m.range.location + m.range.length
        }
        if lastLoc < ns.length {
            result += ns.substring(from: lastLoc)
        }
        return result
    }

    private func resolveDizipalStream(pageURL: URL, pageHTML: String) -> (URL?, String) {
        let pageStr = pageURL.absoluteString
        let origin = "\(pageURL.scheme ?? "https")://\(pageURL.host ?? "dizipal2168.com")/"
        var embedCandidates: [URL] = []

        if let cfg = firstRegexMatch("data-cfg=[\"']([^\"']+)[\"']", in: pageHTML),
           let cfgURL = URL(string: "\(origin)ajax-player-config") {
            let extra = [
                "Origin": String(origin.dropLast()),
                "Sec-Fetch-Dest": "empty",
                "Sec-Fetch-Mode": "cors",
                "Sec-Fetch-Site": "same-origin"
            ]
            if let resp = try? syncPostForm(url: cfgURL, params: ["cfg": htmlUnescapeBasic(cfg)], referer: pageStr, extraHeaders: extra),
               let cfgObj = resp["config"] as? [String: Any],
               let vRaw = (cfgObj["v"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !vRaw.isEmpty {
                let tVal = ((cfgObj["t"] as? String) ?? "").lowercased()
                if tVal == "m3u8" || tVal == "mp4" || vRaw.lowercased().contains(".m3u8") {
                    return (absURL(vRaw, baseURL: pageStr), pageStr)
                }
                let iframeSrc = firstRegexMatch("<iframe[^>]+src=[\"']([^\"']+)[\"']", in: vRaw, options: [.caseInsensitive]) ?? vRaw
                if let eu = absURL(iframeSrc, baseURL: pageStr) {
                    embedCandidates.append(eu)
                }
            }
        }

        for m in allRegexMatches("<iframe[^>]+(?:data-src|src)=[\"']([^\"']+)[\"']", in: pageHTML, options: [.caseInsensitive]) {
            if let r = Range(m.range(at: 1), in: pageHTML) {
                let raw = htmlUnescapeBasic(String(pageHTML[r]))
                let low = raw.lowercased()
                if low.contains("googletagmanager") || low.contains("google") || low.contains("facebook") || low.contains("ads") {
                    continue
                }
                if let u = absURL(raw, baseURL: pageStr), !embedCandidates.contains(u) {
                    embedCandidates.append(u)
                }
            }
        }

        let dpHeaders = [
            "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,*/*;q=0.8",
            "Sec-Fetch-Dest": "document",
            "Sec-Fetch-Mode": "navigate",
            "Sec-Fetch-Site": "same-origin"
        ]
        for playerURL in embedCandidates {
            if playerURL.absoluteString.lowercased().contains(".m3u8") {
                return (playerURL, pageStr)
            }
            guard let (eb, _) = try? syncGet(url: playerURL, referer: origin, retries: 1, extraHeaders: dpHeaders),
                  let eHTML = String(data: eb, encoding: .utf8) else { continue }
            let unpacked = unpackDeanEdwards(eHTML)
            for srcText in [unpacked, eHTML] {
                if let vidHash = firstRegexMatch("FirePlayer\\(\\s*[\"']([a-f0-9]+)[\"']", in: srcText, options: [.caseInsensitive]),
                   let epHost = playerURL.host {
                    let epOrigin = "\(playerURL.scheme ?? "https")://\(epHost)"
                    if let fpURL = URL(string: "\(epOrigin)/player/index.php?data=\(vidHash)&do=getVideo"),
                       let fpResp = try? syncPostForm(url: fpURL, params: ["hash": vidHash, "r": origin], referer: playerURL.absoluteString, extraHeaders: ["Origin": epOrigin]),
                       let link = ((fpResp["securedLink"] as? String) ?? (fpResp["videoSource"] as? String))?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !link.isEmpty,
                       let u = absURL(link, baseURL: playerURL.absoluteString) {
                        return (u, playerURL.absoluteString)
                    }
                }
                if let m = firstRegexMatch("(?:file|src)\\s*:\\s*[\"']([^\"']+\\.m3u8[^\"']*)[\"']", in: srcText)
                    ?? firstRegexMatch("https?://[^\\s\"'<>]+\\.m3u8[^\\s\"'<>]*", in: srcText, group: 0),
                   let u = absURL(htmlUnescapeBasic(m), baseURL: playerURL.absoluteString) {
                    return (u, playerURL.absoluteString)
                }
            }
        }

        if let direct = firstRegexMatch("(?:file|src)\\s*:\\s*[\"']([^\"']+\\.m3u8[^\"']*)[\"']", in: pageHTML)
            ?? firstRegexMatch("https?://[^\\s\"'<>]+\\.m3u8[^\\s\"'<>]*", in: pageHTML, group: 0) {
            return (absURL(htmlUnescapeBasic(direct), baseURL: pageStr), pageStr)
        }
        return (nil, pageStr)
    }

    private func resolveDizipalOrjinalStream(pageURL: URL, pageHTML: String) -> (URL?, String, [[String: Any]]) {
        let pageStr = pageURL.absoluteString
        let curHost = pageURL.host?.lowercased() ?? "dizipalorjinal34.com"
        var bestNum = Int(firstRegexMatch("dizipalorjinal(\\d+)\\.com", in: curHost) ?? "") ?? 34
        for m in allRegexMatches("https?://dizipalorjinal(\\d+)\\.com", in: pageHTML, options: [.caseInsensitive]) {
            if let r = Range(m.range(at: 1), in: pageHTML), let n = Int(pageHTML[r]), n > bestNum {
                bestNum = n
            }
        }
        let origin = "https://dizipalorjinal\(bestNum).com/"
        var embedURL: URL? = nil
        if let rawIf = firstRegexMatch("<iframe[^>]+src=[\"']([^\"']+)[\"']", in: pageHTML, options: [.caseInsensitive]) {
            embedURL = absURL(htmlUnescapeBasic(rawIf), baseURL: pageStr)
        }
        if embedURL == nil {
            let unesc = pageHTML.replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\/", with: "/")
            if let rawEu = firstRegexMatch("\"embed_?url\"\\s*:\\s*\"(https?://[^\"]+)\"", in: unesc, options: [.caseInsensitive]) {
                embedURL = URL(string: rawEu)
            }
        }
        guard let validEmbed = embedURL else { return (nil, pageStr, []) }

        if let comps = URLComponents(url: validEmbed, resolvingAgainstBaseURL: false),
           let vid = comps.queryItems?.first(where: { $0.name == "video" })?.value, !vid.isEmpty,
           let epHost = validEmbed.host {
            let epOrigin = "\(validEmbed.scheme ?? "https")://\(epHost)"
            var subs: [[String: Any]] = []
            if let metaURL = URL(string: "\(epOrigin)/api/videos/\(vid)"),
               let (mb, _) = try? syncGet(url: metaURL, referer: validEmbed.absoluteString, retries: 1),
               let mj = try? JSONSerialization.jsonObject(with: mb) as? [String: Any],
               let arr = mj["subtitles"] as? [[String: Any]] {
                for st in arr {
                    if let su = st["url"] as? String, !su.isEmpty {
                        subs.append(["label": (st["lang"] as? String) ?? "Altyazı", "url": su])
                    }
                }
            }
            let encRef = origin.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? origin
            if let tokURL = URL(string: "\(epOrigin)/api/videos/\(vid)/token?embed_referrer=\(encRef)"),
               let (tb, _) = try? syncGet(url: tokURL, referer: validEmbed.absoluteString, retries: 1),
               let tj = try? JSONSerialization.jsonObject(with: tb) as? [String: Any],
               let pl = tj["playlist_url"] as? String, !pl.isEmpty,
               let plURL = absURL(pl, baseURL: validEmbed.absoluteString) {
                return (plURL, validEmbed.absoluteString, subs)
            }
        }

        if let (eb, _) = try? syncGet(url: validEmbed, referer: origin, retries: 1),
           let rawEH = String(data: eb, encoding: .utf8) {
            let eh = rawEH.replacingOccurrences(of: "\\/", with: "/").replacingOccurrences(of: "\\u0026", with: "&")
            if let m = firstRegexMatch("(?:file|src)\\s*:\\s*[\"']([^\"']+\\.m3u8[^\"']*)[\"']", in: eh)
                ?? firstRegexMatch("https?://[^\\s\"'<>]+\\.m3u8[^\\s\"'<>]*", in: eh, group: 0),
               let u = absURL(htmlUnescapeBasic(m), baseURL: validEmbed.absoluteString) {
                return (u, validEmbed.absoluteString, [])
            }
        }
        return (nil, validEmbed.absoluteString, [])
    }

    private func extractDizipalOrjinal(pageURL: URL, proxy: LocalProxyServer) throws -> MovieStreamResult {
        let pageStr = pageURL.absoluteString
        let origin = "\(pageURL.scheme ?? "https")://\(pageURL.host ?? "dizipalorjinal33.com")/"
        let (pageData, _) = try syncGet(url: pageURL, referer: origin)
        let pageHTML = String(data: pageData, encoding: .utf8) ?? ""

        let (masterURL, embedRef, subs) = resolveDizipalOrjinalStream(pageURL: pageURL, pageHTML: pageHTML)
        guard let validMasterURL = masterURL else {
            throw ExtractionError("DiziPAL Orj akış (.m3u8) adresi bulunamadı.")
        }

        var title = "DiziPAL Orj"
        if let rawTitle = firstRegexMatch("<title[^>]*>(.*?)</title>", in: pageHTML, options: [.caseInsensitive, .dotMatchesLineSeparators]) {
            var t = htmlUnescapeBasic(rawTitle).trimmingCharacters(in: .whitespacesAndNewlines)
            if let r = t.range(of: "| Dizipal", options: .caseInsensitive) {
                t = String(t[..<r.lowerBound]).trimmingCharacters(in: .whitespaces)
            }
            if !t.isEmpty { title = t }
        }

        let (mData, _) = try syncGet(url: validMasterURL, referer: embedRef)
        let masterText = String(data: mData, encoding: .utf8) ?? ""
        guard masterText.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("#EXTM3U") else {
            throw ExtractionError("DiziPAL Orj HLS (.m3u8) master listesi okunamadı.")
        }

        let slug = pageURL.pathComponents.last ?? "dizipalorj"
        return try buildHLSBundle(
            validMaster: masterText,
            masterBaseURL: validMasterURL.absoluteString,
            embedReferer: embedRef,
            cookieHeader: "",
            slug: slug,
            title: title,
            sourceLabel: "DiziPAL Orj",
            initialTracks: subs,
            pageURLString: pageStr,
            proxy: proxy,
            forceProxy: true
        )
    }

    private func extractDizipal(pageURL: URL, proxy: LocalProxyServer) throws -> MovieStreamResult {
        let pageStr = pageURL.absoluteString
        let origin = "\(pageURL.scheme ?? "https")://\(pageURL.host ?? "dizipal2168.com")/"
        let dpHeaders = [
            "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,*/*;q=0.8",
            "Sec-Fetch-Dest": "document",
            "Sec-Fetch-Mode": "navigate",
            "Sec-Fetch-Site": "same-origin"
        ]
        let (pageData, _) = try syncGet(url: pageURL, referer: origin, retries: 1, extraHeaders: dpHeaders)
        let pageHTML = String(data: pageData, encoding: .utf8) ?? ""

        if pageHTML.contains("Doğrulama · DiziPAL") || pageHTML.contains("/_bcs?t=") || pageHTML.contains("İnsan olduğunuzu doğruluyoruz") {
            throw ExtractionError("DiziPAL insan doğrulaması gerekiyor: Üst bardan 'Siteler' -> 'DiziPAL' üzerinden doğrulamayı geçtikten sonra tekrar '▶ İzle'ye bas.")
        }

        let (masterURL, embedRef) = resolveDizipalStream(pageURL: pageURL, pageHTML: pageHTML)
        guard let validMasterURL = masterURL else {
            throw ExtractionError("DiziPAL akış (.m3u8) adresi bulunamadı.")
        }

        var title = "DiziPAL"
        if let rawTitle = firstRegexMatch("<title[^>]*>(.*?)</title>", in: pageHTML, options: [.caseInsensitive, .dotMatchesLineSeparators]) {
            var t = htmlUnescapeBasic(rawTitle).trimmingCharacters(in: .whitespacesAndNewlines)
            if let r = t.range(of: "| DiziPAL", options: .caseInsensitive) {
                t = String(t[..<r.lowerBound]).trimmingCharacters(in: .whitespaces)
            }
            if !t.isEmpty { title = t }
        }

        let (mData, _) = try syncGet(url: validMasterURL, referer: embedRef)
        let masterText = String(data: mData, encoding: .utf8) ?? ""
        guard masterText.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("#EXTM3U") else {
            throw ExtractionError("DiziPAL HLS (.m3u8) master listesi okunamadı.")
        }

        let slug = pageURL.pathComponents.last ?? "dizipal"
        return try buildHLSBundle(
            validMaster: masterText,
            masterBaseURL: validMasterURL.absoluteString,
            embedReferer: embedRef,
            cookieHeader: "",
            slug: slug,
            title: title,
            sourceLabel: "DiziPAL",
            initialTracks: [],
            pageURLString: pageStr,
            proxy: proxy,
            forceProxy: true
        )
    }

    private func extractDiziLife(pageURL: URL, proxy: LocalProxyServer) throws -> MovieStreamResult {
        let pageStr = pageURL.absoluteString
        let (pageData, _) = try syncGet(url: pageURL, referer: pageStr)
        let pageHTML = String(data: pageData, encoding: .utf8) ?? ""

        let iframes = allRegexMatches("<iframe[^>]+src=[\"']([^\"']+)[\"']", in: pageHTML, options: [.caseInsensitive]).compactMap { m -> String? in
            guard let r = Range(m.range(at: 1), in: pageHTML) else { return nil }
            return htmlUnescapeBasic(String(pageHTML[r]))
        }
        guard let rawPlayer = iframes.first(where: { $0.contains("/player/") }) ?? iframes.first,
              let playerURL = absURL(rawPlayer, baseURL: pageStr) else {
            throw ExtractionError("Önce bir dizi bölümü veya film sayfasına tıkla.")
        }

        let (eData, _) = try syncGet(url: playerURL, referer: pageStr)
        let plainHTML = decryptDiziPlayerHTML(String(data: eData, encoding: .utf8) ?? "")

        guard let rawFile = firstRegexMatch("file\\s*:\\s*[\"']([^\"']+\\.m3u8[^\"']*)[\"']", in: plainHTML)
            ?? firstRegexMatch("https?://[^\\s\"'<>]+\\.m3u8[^\\s\"'<>]*", in: plainHTML, group: 0),
              let masterURL = absURL(htmlUnescapeBasic(rawFile), baseURL: playerURL.absoluteString) else {
            throw ExtractionError("Dizi.life akış (.m3u8) adresi bulunamadı.")
        }

        var title = "Dizi.life"
        if let rawTitle = firstRegexMatch("<title[^>]*>(.*?)</title>", in: pageHTML, options: [.caseInsensitive, .dotMatchesLineSeparators]) {
            var t = htmlUnescapeBasic(rawTitle).trimmingCharacters(in: .whitespacesAndNewlines)
            t = t.replacingOccurrences(of: " İzle", with: "", options: .caseInsensitive).trimmingCharacters(in: .whitespaces)
            if !t.isEmpty { title = t }
        }

        let (mData, _) = try syncGet(url: masterURL, referer: playerURL.absoluteString)
        let masterText = String(data: mData, encoding: .utf8) ?? ""
        guard masterText.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("#EXTM3U") else {
            throw ExtractionError("Dizi.life HLS (.m3u8) listesi okunamadı.")
        }

        let slug = pageURL.pathComponents.last ?? "dizilife"
        return try buildHLSBundle(
            validMaster: masterText,
            masterBaseURL: masterURL.absoluteString,
            embedReferer: playerURL.absoluteString,
            cookieHeader: "",
            slug: slug,
            title: title,
            sourceLabel: "Dizi.life",
            initialTracks: [],
            pageURLString: pageStr,
            proxy: proxy,
            forceProxy: true
        )
    }

    private func extractDiziBOX(pageURL: URL, proxy: LocalProxyServer) throws -> MovieStreamResult {
        let pageStr = pageURL.absoluteString
        let (pageData, _) = try syncGet(url: pageURL, referer: pageStr)
        let pageHTML = String(data: pageData, encoding: .utf8) ?? ""

        let iframes = allRegexMatches("<iframe[^>]+src=[\"']([^\"']+)[\"']", in: pageHTML, options: [.caseInsensitive]).compactMap { m -> String? in
            guard let r = Range(m.range(at: 1), in: pageHTML) else { return nil }
            return htmlUnescapeBasic(String(pageHTML[r]))
        }
        guard let rawKing = iframes.first(where: { $0.contains("king.php") || $0.contains("molystream") || $0.contains("/player/") }),
              let kingURL = absURL(rawKing, baseURL: pageStr) else {
            throw ExtractionError("Önce bir DiziBOX bölüm sayfasına tıkla.")
        }

        var embedURL = kingURL
        if !kingURL.absoluteString.contains("molystream") {
            let (kData, _) = try syncGet(url: kingURL, referer: pageStr)
            let kHTML = String(data: kData, encoding: .utf8) ?? ""
            let kIframes = allRegexMatches("<iframe[^>]+src=[\"']([^\"']+)[\"']", in: kHTML, options: [.caseInsensitive]).compactMap { m -> String? in
                guard let r = Range(m.range(at: 1), in: kHTML) else { return nil }
                return htmlUnescapeBasic(String(kHTML[r]))
            }
            guard let rawMoly = kIframes.first(where: { $0.contains("molystream") || $0.contains("embed") }) ?? kIframes.first,
                  let resolved = absURL(rawMoly, baseURL: kingURL.absoluteString) else {
                throw ExtractionError("DiziBOX oynatıcı kaynağı bulunamadı.")
            }
            embedURL = resolved
        }

        let (eData, _) = try syncGet(url: embedURL, referer: kingURL.absoluteString)
        let eHTML = String(data: eData, encoding: .utf8) ?? ""
        var plainHTML = eHTML
        if let m = allRegexMatches("CryptoJS\\.AES\\.decrypt\\(\\s*\"([^\"]+)\"\\s*,\\s*\"([^\"]+)\"\\s*\\)", in: eHTML).first,
           let r1 = Range(m.range(at: 1), in: eHTML),
           let r2 = Range(m.range(at: 2), in: eHTML),
           let dec = cryptojsAESDecrypt(b64Cipher: String(eHTML[r1]), passphrase: String(eHTML[r2])) {
            plainHTML = dec
        }

        guard let rawFile = firstRegexMatch("file\\s*:\\s*['\"]([^'\"]+(?:\\.m3u8|/embed/sheila/[^'\"]+))['\"]", in: plainHTML),
              let masterURL = absURL(htmlUnescapeBasic(rawFile), baseURL: embedURL.absoluteString) else {
            throw ExtractionError("DiziBOX akış adresi bulunamadı.")
        }

        var textTracks: [[String: Any]] = []
        if let trJSON = firstRegexMatch("\"tracks\"\\s*:\\s*(\\[[^\\]]*\\])", in: plainHTML, options: [.dotMatchesLineSeparators]),
           let trData = trJSON.data(using: .utf8),
           let parsed = try? JSONSerialization.jsonObject(with: trData) as? [[String: Any]] {
            for tr in parsed {
                if let f = tr["file"] as? String, !f.isEmpty {
                    textTracks.append([
                        "url": absURL(f, baseURL: embedURL.absoluteString)?.absoluteString ?? f,
                        "label": (tr["label"] as? String) ?? "Altyazı",
                        "lang": (tr["language"] as? String) ?? "",
                        "default": (tr["default"] as? Bool) ?? false
                    ])
                }
            }
        }

        var title = "DiziBOX"
        if let rawTitle = firstRegexMatch("<title[^>]*>(.*?)</title>", in: pageHTML, options: [.caseInsensitive, .dotMatchesLineSeparators]) {
            var t = htmlUnescapeBasic(rawTitle).trimmingCharacters(in: .whitespacesAndNewlines)
            if let r = t.range(of: "DiziBOX", options: .caseInsensitive) {
                t = String(t[..<r.lowerBound]).trimmingCharacters(in: CharacterSet(charactersIn: " |-–"))
            }
            t = t.replacingOccurrences(of: " izle", with: "", options: .caseInsensitive).trimmingCharacters(in: .whitespaces)
            if !t.isEmpty { title = t }
        }

        let (mData, _) = try syncGet(url: masterURL, referer: embedURL.absoluteString)
        let masterText = String(data: mData, encoding: .utf8) ?? ""
        guard masterText.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("#EXTM3U") else {
            throw ExtractionError("DiziBOX HLS (.m3u8) listesi okunamadı.")
        }

        let slug = pageURL.pathComponents.last ?? "dizibox"
        return try buildHLSBundle(
            validMaster: masterText,
            masterBaseURL: masterURL.absoluteString,
            embedReferer: embedURL.absoluteString,
            cookieHeader: "",
            slug: slug,
            title: title,
            sourceLabel: "DiziBOX",
            initialTracks: textTracks,
            pageURLString: pageStr,
            proxy: proxy,
            forceProxy: true
        )
    }

    private func extractDDiziBOX(pageURL: URL, proxy: LocalProxyServer) throws -> MovieStreamResult {
        let pageStr = pageURL.absoluteString
        let origin = "\(pageURL.scheme ?? "https")://\(pageURL.host ?? "ddizibox.live")/"
        let (pageData, _) = try syncGet(url: pageURL, referer: origin)
        let pageHTML = String(data: pageData, encoding: .utf8) ?? ""

        guard let pvSlug = firstRegexMatch("data-pv=[\"']([^\"']+)[\"']", in: pageHTML) else {
            throw ExtractionError("Önce bir DDiziBOX bölüm sayfasına tıkla.")
        }
        let pBase = firstRegexMatch("<script[^>]+src=[\"'](https?://[^\"']+?)/(?:assets/js/core|e/c)\\.js", in: pageHTML, options: [.caseInsensitive]) ?? "https://pilavyerplay.top"
        let encSlug = pvSlug.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? pvSlug
        guard let playerURL = URL(string: "\(pBase)/assets/js/s.php?s=\(encSlug)") else {
            throw ExtractionError("DDiziBOX oynatıcı adresi oluşturulamadı.")
        }

        let (pData, _) = try syncGet(url: playerURL, referer: origin)
        let pHTML = String(data: pData, encoding: .utf8) ?? ""
        guard let rawStream = firstRegexMatch("\"stream\"\\s*:\\s*\"([^\"]+)\"", in: pHTML) else {
            throw ExtractionError("DDiziBOX akış adresi bulunamadı.")
        }
        let streamStr = rawStream.replacingOccurrences(of: "\\u0026", with: "&").replacingOccurrences(of: "\\/", with: "/")
        guard let streamURL = URL(string: streamStr) else {
            throw ExtractionError("DDiziBOX akış URL geçersiz.")
        }

        var textTracks: [[String: Any]] = []
        if let subsJSON = firstRegexMatch("\"subs\"\\s*:\\s*(\\[[^\\]]*\\])", in: pHTML, options: [.dotMatchesLineSeparators]),
           let sData = subsJSON.data(using: .utf8),
           let parsed = try? JSONSerialization.jsonObject(with: sData) as? [[String: Any]] {
            for tr in parsed {
                if let src = tr["src"] as? String, !src.isEmpty {
                    textTracks.append([
                        "url": src,
                        "label": (tr["label"] as? String) ?? "Altyazı",
                        "lang": (tr["lang"] as? String) ?? "",
                        "default": (tr["default"] as? Bool) ?? false
                    ])
                }
            }
        }

        var title = "DDiziBOX"
        if let rawTitle = firstRegexMatch("<title[^>]*>(.*?)</title>", in: pageHTML, options: [.caseInsensitive, .dotMatchesLineSeparators]) {
            var t = htmlUnescapeBasic(rawTitle).trimmingCharacters(in: .whitespacesAndNewlines)
            if let r = t.range(of: "DiziBox", options: .caseInsensitive) {
                t = String(t[..<r.lowerBound]).trimmingCharacters(in: CharacterSet(charactersIn: " |-–"))
            }
            t = t.replacingOccurrences(of: " izle", with: "", options: .caseInsensitive).trimmingCharacters(in: .whitespaces)
            if !t.isEmpty { title = t }
        }

        let (mData, _) = try syncGet(url: streamURL, referer: playerURL.absoluteString)
        let masterText = String(data: mData, encoding: .utf8) ?? ""
        guard masterText.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("#EXTM3U") else {
            throw ExtractionError("DDiziBOX HLS (.m3u8) listesi okunamadı.")
        }

        let slug = pageURL.pathComponents.filter { $0 != "/" }.joined(separator: "_")
        return try buildHLSBundle(
            validMaster: masterText,
            masterBaseURL: streamURL.absoluteString,
            embedReferer: playerURL.absoluteString,
            cookieHeader: "",
            slug: slug.isEmpty ? "ddizibox" : slug,
            title: title,
            sourceLabel: "DDiziBOX",
            initialTracks: textTracks,
            pageURLString: pageStr,
            proxy: proxy,
            forceProxy: true
        )
    }

    private func buildHLSBundle(
        validMaster: String,
        masterBaseURL: String,
        embedReferer: String,
        cookieHeader: String,
        slug: String,
        title: String,
        sourceLabel: String,
        initialTracks: [[String: Any]],
        pageURLString: String,
        proxy: LocalProxyServer,
        forceProxy: Bool
    ) throws -> MovieStreamResult {
        let sessionID = "\(slugifyTurkish(slug))_\(Int(Date().timeIntervalSince1970))_\(UUID().uuidString.prefix(6))"
        proxy.setUpstreamAuth(sessionID: sessionID, cookieHeader: cookieHeader, referer: embedReferer)
        let sessionDir = proxy.rootDir.appendingPathComponent(sessionID, isDirectory: true)
        try FileManager.default.createDirectory(at: sessionDir, withIntermediateDirectories: true)

        let lines = validMaster.components(separatedBy: CharacterSet.newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        var audioLines: [String] = []
        var textTracks = initialTracks
        var seenSubURLs = Set(textTracks.compactMap { $0["url"] as? String })
        var usesFMP4 = false
        struct Variant {
            let inf: String
            let uri: String
            let width: Int
            let height: Int
        }
        var variants: [Variant] = []

        var i = 0
        while i < lines.count {
            let line = lines[i]
            if line.hasPrefix("#EXT-X-MEDIA:TYPE=AUDIO") {
                if let uri = firstRegexMatch("URI=\"([^\"]+)\"", in: line),
                   let aURL = absURL(uri, baseURL: masterBaseURL) {
                    let (aData, _) = try syncGet(url: aURL, referer: embedReferer)
                    let aText = String(data: aData, encoding: .utf8) ?? ""
                    let (rewrittenAudio, aFMP4) = rewritePlaylistSegments(aText, proxy: proxy, baseURL: aURL.absoluteString, forceProxy: forceProxy, sessionID: sessionID)
                    usesFMP4 = usesFMP4 || aFMP4
                    let localName = "audio_\(audioLines.count).m3u8"
                    try rewrittenAudio.write(to: sessionDir.appendingPathComponent(localName), atomically: true, encoding: .utf8)
                    let updatedLine = line.replacingOccurrences(of: "URI=\"\(uri)\"", with: "URI=\"\(localName)\"")
                    audioLines.append(updatedLine)
                }
            } else if line.hasPrefix("#EXT-X-MEDIA:TYPE=SUBTITLES") {
                if let uri = firstRegexMatch("URI=\"([^\"]+)\"", in: line),
                   let subAbs = absURL(uri, baseURL: masterBaseURL)?.absoluteString,
                   !seenSubURLs.contains(subAbs) {
                    seenSubURLs.insert(subAbs)
                    let lbl = firstRegexMatch("NAME=\"([^\"]+)\"", in: line) ?? "Altyazı \(textTracks.count + 1)"
                    let lang = firstRegexMatch("LANGUAGE=\"([^\"]+)\"", in: line) ?? ""
                    textTracks.append([
                        "url": subAbs,
                        "label": lbl,
                        "lang": lang,
                        "default": line.uppercased().contains("DEFAULT=YES")
                    ])
                }
            } else if line.hasPrefix("#EXT-X-STREAM-INF:") && i + 1 < lines.count {
                let nextURI = lines[i + 1]
                if !nextURI.isEmpty && !nextURI.hasPrefix("#") {
                    var w = 0
                    var h = 0
                    if let resMatch = allRegexMatches("RESOLUTION=(\\d+)x(\\d+)", in: line).first,
                       let wr = Range(resMatch.range(at: 1), in: line),
                       let hr = Range(resMatch.range(at: 2), in: line) {
                        w = Int(line[wr]) ?? 0
                        h = Int(line[hr]) ?? 0
                    }
                    variants.append(Variant(inf: line, uri: nextURI, width: w, height: h))
                    i += 1
                }
            }
            i += 1
        }

        var streamInf = "#EXT-X-STREAM-INF:BANDWIDTH=6000000"
        var bestW = 0
        var bestH = 0

        if variants.isEmpty {
            guard validMaster.contains("#EXTINF:") else {
                throw ExtractionError("Video kalitesi bulunamadı.")
            }
            let (rewrittenVideo, vFMP4) = rewritePlaylistSegments(validMaster, proxy: proxy, baseURL: masterBaseURL, forceProxy: forceProxy, sessionID: sessionID)
            usesFMP4 = usesFMP4 || vFMP4
            try rewrittenVideo.write(to: sessionDir.appendingPathComponent("video.m3u8"), atomically: true, encoding: .utf8)
        } else {
            let allowed = variants.filter { ($0.width == 0 && $0.height == 0) || ($0.width <= kMaxWidth && $0.height <= kMaxHeight) }
            let pool = allowed.isEmpty ? variants : allowed
            let best = pool.sorted {
                let areaA = $0.width * $0.height
                let areaB = $1.width * $1.height
                if areaA != areaB { return areaA > areaB }
                return $0.height > $1.height
            }[0]
            bestW = best.width
            bestH = best.height
            guard let bestVideoURL = absURL(best.uri, baseURL: masterBaseURL) else {
                throw ExtractionError("Video akış adresi geçersiz.")
            }
            let (vData, _) = try syncGet(url: bestVideoURL, referer: embedReferer)
            let vText = String(data: vData, encoding: .utf8) ?? ""
            let (rewrittenVideo, vFMP4) = rewritePlaylistSegments(vText, proxy: proxy, baseURL: bestVideoURL.absoluteString, forceProxy: forceProxy, sessionID: sessionID)
            usesFMP4 = usesFMP4 || vFMP4
            try rewrittenVideo.write(to: sessionDir.appendingPathComponent("video.m3u8"), atomically: true, encoding: .utf8)
            streamInf = best.inf
            if let bwRegex = try? NSRegularExpression(pattern: "BANDWIDTH=\\d+") {
                streamInf = bwRegex.stringByReplacingMatches(in: streamInf, range: NSRange(streamInf.startIndex..., in: streamInf), withTemplate: "BANDWIDTH=6000000")
            }
            if let subAttrRegex = try? NSRegularExpression(pattern: ",?SUBTITLES=\"[^\"]*\"") {
                streamInf = subAttrRegex.stringByReplacingMatches(in: streamInf, range: NSRange(streamInf.startIndex..., in: streamInf), withTemplate: "")
            }
        }

        // Download subtitles in parallel with retry (supporting .m3u8 subtitle playlists -> .vtt)
        var subResults = [String?](repeating: nil, count: textTracks.count)
        let subGroup = DispatchGroup()
        let subLock = NSLock()
        for (idx, tr) in textTracks.enumerated() {
            guard let rel = tr["url"] as? String, let sURL = absURL(rel, baseURL: masterBaseURL) else { continue }
            subGroup.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                defer { subGroup.leave() }
                guard let initialSub = try? self.syncGet(url: sURL, referer: embedReferer, retries: 1) else { return }
                var sData = initialSub.0
                var sCT = initialSub.1
                var rawVTT = String(data: sData, encoding: .utf8) ?? ""
                if rawVTT.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("#EXTM3U") || sURL.path.lowercased().hasSuffix(".m3u8") {
                    let vttRel = rawVTT.components(separatedBy: CharacterSet.newlines)
                        .map { $0.trimmingCharacters(in: .whitespaces) }
                        .first { !$0.isEmpty && !$0.hasPrefix("#") }
                    guard let vr = vttRel, let vURL = self.absURL(vr, baseURL: sURL.absoluteString),
                          let (vData, vCT) = try? self.syncGet(url: vURL, referer: embedReferer, retries: 1) else { return }
                    sData = vData
                    sCT = vCT
                    rawVTT = String(data: sData, encoding: .utf8) ?? ""
                }
                if !sCT.lowercased().contains("vtt") && !rawVTT.trimmingCharacters(in: .whitespacesAndNewlines).uppercased().hasPrefix("WEBVTT") {
                    return
                }
                let cleanedVTT = cleanVTT(rawVTT)
                let vttName = "sub_\(idx).vtt"
                let m3u8Name = "sub_\(idx).m3u8"
                let subPlaylist = [
                    "#EXTM3U",
                    "#EXT-X-TARGETDURATION:14400",
                    "#EXT-X-VERSION:3",
                    "#EXT-X-PLAYLIST-TYPE:VOD",
                    "#EXT-X-MEDIA-SEQUENCE:1",
                    "#EXTINF:14400.000,",
                    vttName,
                    "#EXT-X-ENDLIST",
                    ""
                ].joined(separator: "\n")
                do {
                    try cleanedVTT.write(to: sessionDir.appendingPathComponent(vttName), atomically: true, encoding: .utf8)
                    try subPlaylist.write(to: sessionDir.appendingPathComponent(m3u8Name), atomically: true, encoding: .utf8)
                } catch {
                    return
                }
                let rawLabel = ((tr["label"] as? String) ?? "Altyazı \(idx + 1)").replacingOccurrences(of: "\"", with: "")
                let givenLang = (tr["lang"] as? String) ?? ""
                let lang: String
                if !givenLang.isEmpty {
                    lang = givenLang
                } else if rawLabel.lowercased().contains("ing") || rawLabel.lowercased().contains("eng") {
                    lang = "en"
                } else {
                    lang = "tr"
                }
                let entry = "#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID=\"subs0\",NAME=\"\(rawLabel)\",LANGUAGE=\"\(lang)\",DEFAULT=NO,AUTOSELECT=NO,FORCED=NO,URI=\"\(m3u8Name)\""
                subLock.lock()
                subResults[idx] = entry
                subLock.unlock()
            }
        }
        _ = subGroup.wait(timeout: .now() + 25)
        let subLines = subResults.compactMap { $0 }

        if !subLines.isEmpty && !streamInf.contains("SUBTITLES=") {
            streamInf += ",SUBTITLES=\"subs0\""
        }

        let hlsVersion = usesFMP4 ? "#EXT-X-VERSION:7" : (audioLines.isEmpty ? "#EXT-X-VERSION:3" : "#EXT-X-VERSION:6")
        var masterOut = ["#EXTM3U", hlsVersion]
        masterOut.append(contentsOf: audioLines)
        masterOut.append(contentsOf: subLines)
        masterOut.append(streamInf)
        masterOut.append("video.m3u8")
        try (masterOut.joined(separator: "\n") + "\n").write(to: sessionDir.appendingPathComponent("master.m3u8"), atomically: true, encoding: .utf8)

        let resLabel = (bestW > 0 && bestH > 0) ? "\(bestW)×\(bestH)" : "Oto"
        let wk = WatchHistoryStore.shared.makeWatchKey(urls: [pageURLString], title: title)
        return MovieStreamResult(
            sessionID: sessionID,
            title: title,
            resolutionLabel: resLabel,
            sourceLabel: sourceLabel,
            masterURL: proxy.masterURL(for: sessionID),
            audioCount: audioLines.count,
            subtitleCount: subLines.count,
            watchKey: wk,
            resumeSeconds: WatchHistoryStore.shared.getResumeSeconds(key: wk),
            comparedCount: 1
        )
    }
}

// MARK: - WebView HTML/JSON Fallback (shares cookies & passes JS bot checks)

final class WebViewHTMLFetcher: NSObject, WKNavigationDelegate {
    static let shared = WebViewHTMLFetcher()
    private let serialQueue = DispatchQueue(label: "FilmIzle.WebViewHTMLFetcher")
    private var webView: WKWebView?
    private var pendingSem: DispatchSemaphore?
    private var didFinishPage = false

    private func ensureWebView() -> WKWebView {
        if let wv = webView { return wv }
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .default()
        let wv = WKWebView(frame: NSRect(x: 0, y: 0, width: 900, height: 600), configuration: cfg)
        wv.customUserAgent = kUserAgent
        wv.navigationDelegate = self
        webView = wv
        return wv
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        didFinishPage = true
        pendingSem?.signal()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        didFinishPage = true
        pendingSem?.signal()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        didFinishPage = true
        pendingSem?.signal()
    }

    func fetch(urlString: String, asText: Bool = false) -> String? {
        guard let url = URL(string: urlString) else { return nil }
        return serialQueue.sync {
            let loadSem = DispatchSemaphore(value: 0)
            DispatchQueue.main.async {
                let wv = self.ensureWebView()
                self.didFinishPage = false
                self.pendingSem = loadSem
                var req = URLRequest(url: url)
                req.setValue(kUserAgent, forHTTPHeaderField: "User-Agent")
                wv.load(req)
            }
            _ = loadSem.wait(timeout: .now() + 9)

            let js = asText ? "document.body ? document.body.innerText : ''" : "document.documentElement ? document.documentElement.outerHTML : ''"
            var resultText: String? = nil
            let deadline = Date().addingTimeInterval(6.0)
            while Date() < deadline {
                let evalSem = DispatchSemaphore(value: 0)
                var snap: String? = nil
                DispatchQueue.main.async {
                    self.webView?.evaluateJavaScript(js) { val, _ in
                        snap = val as? String
                        evalSem.signal()
                    }
                }
                _ = evalSem.wait(timeout: .now() + 2)
                if let s = snap, !s.isEmpty {
                    let isChallenge = s.contains("Doğrulama · DiziPAL") || s.contains("/_bcs?t=") || s.contains("İnsan olduğunuzu doğruluyoruz") || s.contains("Just a moment")
                    if !isChallenge {
                        resultText = s
                        break
                    }
                }
                Thread.sleep(forTimeInterval: 0.45)
            }
            DispatchQueue.main.async {
                self.pendingSem = nil
            }
            return resultText
        }
    }
}

// MARK: - Standalone Catalog & Series Service (Dizi.life + DDiziBOX)

final class CatalogService {
    private let diziFinder = DiziDomainFinder()
    private let ddiziFinder = DDiziBoxDomainFinder()
    private let dizipalFinder = DizipalDomainFinder()
    private let dizipalOrjFinder = DizipalOrjDomainFinder()

    private func absURL(_ uri: String, baseURL: String) -> String {
        guard let base = URL(string: baseURL),
              let resolved = URL(string: uri, relativeTo: base)?.absoluteURL else {
            return uri
        }
        return resolved.absoluteString
    }
    private let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 12
        cfg.timeoutIntervalForResource = 15
        cfg.httpShouldSetCookies = true
        return URLSession(configuration: cfg)
    }()

    private func fetchHTML(_ urlString: String, referer: String, cookies: [HTTPCookie] = []) -> String? {
        guard let url = URL(string: urlString) else { return nil }
        let host = url.host?.lowercased() ?? ""
        if url.scheme?.lowercased() == "https", DoHClient.shared.shouldUseDoHFirst(for: host) {
            if let (d, code, _, _) = DoHClient.shared.fetch(url: url, referer: referer, cookies: cookies), (200...299).contains(code) {
                return String(decoding: d, as: UTF8.self)
            }
        }
        var req = URLRequest(url: url)
        req.setValue(kUserAgent, forHTTPHeaderField: "User-Agent")
        req.setValue(referer, forHTTPHeaderField: "Referer")
        req.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        req.setValue("tr-TR,tr;q=0.9,en-US;q=0.8,en;q=0.7", forHTTPHeaderField: "Accept-Language")
        req.setValue("document", forHTTPHeaderField: "Sec-Fetch-Dest")
        req.setValue("navigate", forHTTPHeaderField: "Sec-Fetch-Mode")
        req.setValue("same-origin", forHTTPHeaderField: "Sec-Fetch-Site")
        if let host = url.host?.lowercased(), !cookies.isEmpty {
            let matching = cookies.filter { host.contains($0.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()) }
            if !matching.isEmpty {
                let hdr = HTTPCookie.requestHeaderFields(with: matching)
                if let cVal = hdr["Cookie"] { req.setValue(cVal, forHTTPHeaderField: "Cookie") }
            }
        }
        let sem = DispatchSemaphore(value: 0)
        var out: String? = nil
        session.dataTask(with: req) { data, resp, _ in
            if let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode), let d = data {
                out = String(decoding: d, as: UTF8.self)
            }
            sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + 14)
        if out == nil, let (d, code, _, _) = DoHClient.shared.fetch(url: url, referer: referer, cookies: cookies), (200...299).contains(code) {
            out = String(decoding: d, as: UTF8.self)
        }
        return out
    }

    private func isChallengeHTML(_ html: String?) -> Bool {
        guard let h = html, !h.isEmpty else { return true }
        return h.contains("Doğrulama · DiziPAL") || h.contains("/_bcs?t=") || h.contains("İnsan olduğunuzu doğruluyoruz") || h.contains("Just a moment")
    }

    private func fetchDizipalContent(_ urlString: String, referer: String, cookies: [HTTPCookie], asText: Bool = false) -> String? {
        if let url = URL(string: urlString) {
            let hdrs: [String: String] = asText ? ["Accept": "application/json, text/plain, */*"] : [:]
            if let (d, code, _, _) = DoHClient.shared.fetch(url: url, referer: referer, cookies: cookies, extraHeaders: hdrs),
               (200...299).contains(code) {
                let s = String(decoding: d, as: UTF8.self)
                if !isChallengeHTML(s) {
                    return s
                }
            }
        }
        let direct = fetchHTML(urlString, referer: referer, cookies: cookies)
        if let d = direct, !isChallengeHTML(d) {
            return d
        }
        return WebViewHTMLFetcher.shared.fetch(urlString: urlString, asText: asText) ?? direct
    }

    private func interleaveCatalogLists(_ lists: [[[String: Any]]]) -> [[String: Any]] {
        var out: [[String: Any]] = []
        let maxCount = lists.map { $0.count }.max() ?? 0
        for idx in 0..<maxCount {
            for list in lists where idx < list.count {
                out.append(list[idx])
            }
        }
        return out
    }

    private func parseCards(_ html: String, domainURL: String, searchOnly: Bool) -> [[String: Any]] {
        var items: [[String: Any]] = []
        var seen = Set<String>()
        let pattern = "<a\\b[^>]*href=[\"']((?:https?://[^\"']+)?/(dizi|film)/([^/\"'\\?#]+))[\"'][^>]*>(.*?)</a>"
        for m in allRegexMatches(pattern, in: html, options: [.caseInsensitive, .dotMatchesLineSeparators]) {
            guard let rHref = Range(m.range(at: 1), in: html),
                  let rKind = Range(m.range(at: 2), in: html),
                  let rSlug = Range(m.range(at: 3), in: html),
                  let rInner = Range(m.range(at: 4), in: html) else { continue }
            let rawHref = String(html[rHref])
            let kind = String(html[rKind]).lowercased()
            let slug = String(html[rSlug])
            let inner = String(html[rInner])
            if searchOnly && !inner.contains("chevron_right") { continue }

            let fullURL: String
            if rawHref.hasPrefix("http://") || rawHref.hasPrefix("https://") {
                fullURL = rawHref
            } else if let base = URL(string: domainURL), let res = URL(string: rawHref, relativeTo: base)?.absoluteString {
                fullURL = res
            } else {
                continue
            }
            guard !seen.contains(fullURL) else { continue }
            seen.insert(fullURL)

            var poster = ""
            if let imgSrc = firstRegexMatch("<img[^>]+(?:data-src|src)=[\"']([^\"']+)[\"']", in: inner, options: [.caseInsensitive]),
               let base = URL(string: domainURL),
               let pURL = URL(string: htmlUnescapeBasic(imgSrc), relativeTo: base)?.absoluteString {
                poster = pURL
            }
            let altTitle = htmlUnescapeBasic(firstRegexMatch("<img[^>]+alt=[\"']([^\"']+)[\"']", in: inner, options: [.caseInsensitive]) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

            var cleaned = inner
            if let spanRx = try? NSRegularExpression(pattern: "<span[^>]*material[^>]*>.*?</span>", options: [.caseInsensitive, .dotMatchesLineSeparators]) {
                cleaned = spanRx.stringByReplacingMatches(in: cleaned, range: NSRange(cleaned.startIndex..., in: cleaned), withTemplate: " ")
            }
            if let tagRx = try? NSRegularExpression(pattern: "<[^>]+>") {
                cleaned = tagRx.stringByReplacingMatches(in: cleaned, range: NSRange(cleaned.startIndex..., in: cleaned), withTemplate: " ")
            }
            cleaned = htmlUnescapeBasic(cleaned)
                .replacingOccurrences(of: "chevron_right", with: " ")
                .replacingOccurrences(of: "star", with: " ")
                .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            for prefix in ["DİZİ ", "FİLM "] {
                if cleaned.hasPrefix(prefix) {
                    cleaned = String(cleaned.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                }
            }

            let normC = normalizeTurkishLower(cleaned).trimmingCharacters(in: .whitespaces)
            if ["izle", "hemen izle", "devam et", "detay", "tumunu gor"].contains(normC) {
                if poster.isEmpty && altTitle.isEmpty { continue }
                cleaned = !altTitle.isEmpty ? altTitle : slug.replacingOccurrences(of: "-", with: " ").capitalized
            }

            var title = cleaned.isEmpty ? slug.replacingOccurrences(of: "-", with: " ").capitalized : cleaned
            var meta = ""
            let numericCheck = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: "0123456789. "))
            if !altTitle.isEmpty && (!searchOnly || numericCheck.isEmpty) {
                title = altTitle
                if numericCheck.isEmpty && !cleaned.isEmpty {
                    meta = "IMDb \(cleaned)"
                }
            } else if let mMeta = firstRegexMatch("\\b((?:Dizi|Film)\\s+\\d{4}(?:\\s*·\\s*[\\d.]+)?|\\d+\\.\\d+\\s+\\d{4}|\\d{4})$", in: title) {
                meta = mMeta
                title = title.replacingOccurrences(of: mMeta, with: "").trimmingCharacters(in: .whitespaces)
                if title.isEmpty { title = altTitle.isEmpty ? slug : altTitle }
            }

            items.append([
                "title": title,
                "url": fullURL,
                "kind": kind,
                "poster": poster,
                "meta": meta
            ])
        }
        return items
    }

    private func mergeCatalogItems(_ items: [[String: Any]]) -> [[String: Any]] {
        var merged: [String: [String: Any]] = [:]
        var order: [String] = []
        for it in items {
            let title = (it["title"] as? String) ?? ""
            let kind = (it["kind"] as? String) ?? "dizi"
            let url = (it["url"] as? String) ?? ""
            let norm = normalizeCatalogKey(title)
            let key = "\(norm.isEmpty ? url : norm)|\(kind)"
            let srcName = url.contains("hdfilmkedisi") ? "HDFilmKedisi"
                : (url.contains("dizipalorjinal") ? "DiziPAL Orj"
                : (url.contains("dizipal") ? "DiziPAL"
                : (url.contains("ddizibox.") ? "DDiziBOX"
                : (url.contains("dizibox.") ? "DiziBOX" : "Dizi.life"))))

            if merged[key] == nil {
                var entry = it
                entry["urls"] = [url]
                entry["sources"] = [srcName]
                var cleanT = title
                if let rx = try? NSRegularExpression(pattern: "\\s+(?:Dizi|Film)\\s+izle\\s*$", options: [.caseInsensitive]) {
                    cleanT = rx.stringByReplacingMatches(in: cleanT, range: NSRange(cleanT.startIndex..., in: cleanT), withTemplate: "").trimmingCharacters(in: .whitespaces)
                }
                entry["title"] = cleanT.isEmpty ? title : cleanT
                merged[key] = entry
                order.append(key)
            } else if var existing = merged[key] {
                var urls = (existing["urls"] as? [String]) ?? []
                if !urls.contains(url) { urls.append(url) }
                existing["urls"] = urls
                var srcs = (existing["sources"] as? [String]) ?? []
                if !srcs.contains(srcName) { srcs.append(srcName) }
                existing["sources"] = srcs
                if ((existing["poster"] as? String) ?? "").isEmpty, let p = it["poster"] as? String, !p.isEmpty {
                    existing["poster"] = p
                }
                if srcName == "Dizi.life" {
                    var cleanT = title
                    if let rx = try? NSRegularExpression(pattern: "\\s+(?:Dizi|Film)\\s+izle\\s*$", options: [.caseInsensitive]) {
                        cleanT = rx.stringByReplacingMatches(in: cleanT, range: NSRange(cleanT.startIndex..., in: cleanT), withTemplate: "").trimmingCharacters(in: .whitespaces)
                    }
                    if !cleanT.isEmpty { existing["title"] = cleanT }
                }
                merged[key] = existing
            }
        }
        return order.compactMap { k in
            guard var e = merged[k] else { return nil }
            let srcs = (e["sources"] as? [String]) ?? []
            if srcs.count > 1 {
                let yr = firstRegexMatch("\\b(19\\d{2}|20\\d{2})\\b", in: (e["meta"] as? String) ?? "")
                let yrPrefix = yr != nil ? "\(yr!) · " : ""
                e["meta"] = "\(yrPrefix)\(srcs.count) Kaynak (Oto En Yüksek)"
            }
            if (e["kind"] as? String) == "film" {
                let urls = (e["urls"] as? [String]) ?? []
                e["watch_key"] = WatchHistoryStore.shared.makeWatchKey(urls: urls, title: (e["title"] as? String) ?? "")
            }
            return e
        }
    }

    private func parseHFKCards(_ html: String) -> [[String: Any]] {
        var items: [[String: Any]] = []
        var seen = Set<String>()
        let pat = "<a\\b[^>]*href=[\"'](/film/([^/\"'\\?#]+))[\"'][^>]*>(.*?)</a>"
        for m in allRegexMatches(pat, in: html, options: [.caseInsensitive, .dotMatchesLineSeparators]) {
            guard let rHref = Range(m.range(at: 1), in: html),
                  let rSlug = Range(m.range(at: 2), in: html),
                  let rInner = Range(m.range(at: 3), in: html) else { continue }
            let fullURL = kBaseURL + String(html[rHref])
            let slug = String(html[rSlug])
            let inner = String(html[rInner])
            guard !seen.contains(fullURL) else { continue }
            seen.insert(fullURL)
            let alt = htmlUnescapeBasic(firstRegexMatch("<img[^>]+alt=[\"']([^\"']+)[\"']", in: inner, options: [.caseInsensitive]) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            var poster = ""
            if let imgSrc = firstRegexMatch("<img[^>]+(?:data-src|src)=[\"']([^\"']+)[\"']", in: inner, options: [.caseInsensitive]),
               let base = URL(string: kHomeURL),
               let pURL = URL(string: htmlUnescapeBasic(imgSrc), relativeTo: base)?.absoluteString {
                poster = pURL
            }
            if poster.isEmpty && alt.isEmpty { continue }
            var cleanedTxt = inner
            if let tagRx = try? NSRegularExpression(pattern: "<[^>]+>") {
                cleanedTxt = tagRx.stringByReplacingMatches(in: cleanedTxt, range: NSRange(cleanedTxt.startIndex..., in: cleanedTxt), withTemplate: " ")
            }
            cleanedTxt = htmlUnescapeBasic(cleanedTxt)
            let yr = firstRegexMatch("\\b(19\\d{2}|20\\d{2})\\b", in: cleanedTxt)
            let meta = yr != nil ? "\(yr!) · HDFilmKedisi" : "HDFilmKedisi"
            items.append([
                "title": alt.isEmpty ? slug.replacingOccurrences(of: "-", with: " ").capitalized : alt,
                "url": fullURL,
                "kind": "film",
                "poster": poster,
                "meta": meta
            ])
        }
        return items
    }

    func getHomeCatalog(cookies: [HTTPCookie] = []) -> [[String: Any]] {
        let grp = DispatchGroup()
        var hfkItems: [[String: Any]] = []
        var dbItems: [[String: Any]] = []
        var dlItems: [[String: Any]] = []
        var dpItems: [[String: Any]] = []
        var dpoItems: [[String: Any]] = []

        grp.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            defer { grp.leave() }
            if let hHTML = self.fetchHTML(kHomeURL, referer: kHomeURL) {
                hfkItems = Array(self.parseHFKCards(hHTML).prefix(12))
            }
        }

        grp.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            defer { grp.leave() }
            let ddURL = self.ddiziFinder.resolveLatestURL()
            if let dbHTML = self.fetchHTML(ddURL, referer: ddURL) {
                var parsed = Array(self.parseCards(dbHTML, domainURL: ddURL, searchOnly: false).prefix(18))
                for i in parsed.indices {
                    let m = (parsed[i]["meta"] as? String) ?? ""
                    parsed[i]["meta"] = m.isEmpty ? "DDiziBOX" : "\(m) · DDiziBOX"
                }
                dbItems = parsed
            }
        }

        grp.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            defer { grp.leave() }
            let dURL = self.diziFinder.resolveLatestURL()
            if let dlHTML = self.fetchHTML(dURL, referer: dURL) ?? self.fetchHTML(dURL, referer: dURL) {
                var parsed = Array(self.parseCards(dlHTML, domainURL: dURL, searchOnly: false).prefix(16))
                for i in parsed.indices {
                    let m = (parsed[i]["meta"] as? String) ?? ""
                    parsed[i]["meta"] = m.isEmpty ? "Dizi.life" : "\(m) · Dizi.life"
                }
                dlItems = parsed
            }
        }

        grp.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            defer { grp.leave() }
            let dpURL = self.dizipalFinder.resolveLatestURL()
            if let dpHTML = self.fetchDizipalContent(dpURL, referer: dpURL, cookies: cookies) {
                var parsed = Array(self.parseCards(dpHTML, domainURL: dpURL, searchOnly: false).prefix(14))
                for i in parsed.indices {
                    let m = (parsed[i]["meta"] as? String) ?? ""
                    parsed[i]["meta"] = m.isEmpty ? "DiziPAL" : "\(m) · DiziPAL"
                }
                dpItems = parsed
            }
        }

        grp.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            defer { grp.leave() }
            let dpoURL = self.dizipalOrjFinder.resolveLatestURL()
            let base = dpoURL.hasSuffix("/") ? String(dpoURL.dropLast()) : dpoURL
            if let dpoHTML = self.fetchDizipalContent("\(base)/diziler", referer: dpoURL, cookies: cookies) {
                var parsed: [[String: Any]] = []
                var seen = Set<String>()
                for m in allRegexMatches("<a[^>]+href=[\"'](/(?:diziler|filmler)/[^\"'?#]+)[\"'][^>]*>(.*?)</a>", in: dpoHTML, options: [.caseInsensitive, .dotMatchesLineSeparators]) {
                    guard let rHref = Range(m.range(at: 1), in: dpoHTML),
                          let rInner = Range(m.range(at: 2), in: dpoHTML) else { continue }
                    let href = String(dpoHTML[rHref])
                    let inner = String(dpoHTML[rInner])
                    let fullU = self.absURL(href, baseURL: dpoURL)
                    if seen.contains(fullU) { continue }
                    guard let titleRaw = firstRegexMatch("<img[^>]+alt=[\"']([^\"']+)[\"']", in: inner, options: [.caseInsensitive]),
                          !titleRaw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                    seen.insert(fullU)
                    let posterRaw = firstRegexMatch("<img[^>]+(?:src|data-src)=[\"']([^\"']+)[\"']", in: inner, options: [.caseInsensitive]) ?? ""
                    let poster = posterRaw.isEmpty ? "" : self.absURL(htmlUnescapeBasic(posterRaw), baseURL: dpoURL)
                    let kind = href.hasPrefix("/filmler/") ? "film" : "dizi"
                    parsed.append([
                        "title": htmlUnescapeBasic(titleRaw).trimmingCharacters(in: .whitespacesAndNewlines),
                        "url": fullU,
                        "poster": poster,
                        "kind": kind,
                        "meta": "DiziPAL Orj"
                    ])
                    if parsed.count >= 14 { break }
                }
                dpoItems = parsed
            }
        }

        _ = grp.wait(timeout: .now() + 20)
        return Array(mergeCatalogItems(interleaveCatalogLists([hfkItems, dlItems, dbItems, dpItems, dpoItems])).prefix(40))
    }

    func searchCatalog(query: String, cookies: [HTTPCookie] = []) -> [[String: Any]] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty { return getHomeCatalog(cookies: cookies) }
        let encQ = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? q

        let group = DispatchGroup()
        var hfkItems: [[String: Any]] = []
        var dbItems: [[String: Any]] = []
        var dlItems: [[String: Any]] = []
        var dpItems: [[String: Any]] = []
        var dpoItems: [[String: Any]] = []

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            defer { group.leave() }
            if let html = self.fetchHTML("\(kBaseURL)/aranan?q=\(encQ)", referer: kHomeURL) {
                hfkItems = Array(self.parseHFKCards(html).prefix(20))
            }
        }

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            defer { group.leave() }
            let ddURL = self.ddiziFinder.resolveLatestURL()
            let ddBase = ddURL.hasSuffix("/") ? String(ddURL.dropLast()) : ddURL
            if let html = self.fetchHTML("\(ddBase)/ara?q=\(encQ)", referer: ddURL) {
                var parsed = Array(self.parseCards(html, domainURL: ddURL, searchOnly: false).prefix(25))
                for i in parsed.indices {
                    let m = (parsed[i]["meta"] as? String) ?? ""
                    parsed[i]["meta"] = m.isEmpty ? "DDiziBOX" : "\(m) · DDiziBOX"
                }
                dbItems = parsed
            }
        }

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            defer { group.leave() }
            let dURL = self.diziFinder.resolveLatestURL()
            let base = dURL.hasSuffix("/") ? String(dURL.dropLast()) : dURL
            if let html = self.fetchHTML("\(base)/ara?q=\(encQ)", referer: dURL) {
                var parsed = self.parseCards(html, domainURL: dURL, searchOnly: true)
                if parsed.isEmpty { parsed = self.parseCards(html, domainURL: dURL, searchOnly: false) }
                parsed = Array(parsed.prefix(25))
                for i in parsed.indices {
                    let m = (parsed[i]["meta"] as? String) ?? ""
                    parsed[i]["meta"] = m.isEmpty ? "Dizi.life" : "\(m) · Dizi.life"
                }
                dlItems = parsed
            }
        }

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            defer { group.leave() }
            let dpURL = self.dizipalFinder.resolveLatestURL()
            let base = dpURL.hasSuffix("/") ? String(dpURL.dropLast()) : dpURL
            if let html = self.fetchDizipalContent("\(base)/arama?q=\(encQ)", referer: dpURL, cookies: cookies) {
                var parsed = Array(self.parseCards(html, domainURL: dpURL, searchOnly: false).prefix(25))
                for i in parsed.indices {
                    let m = (parsed[i]["meta"] as? String) ?? ""
                    parsed[i]["meta"] = m.isEmpty ? "DiziPAL" : "\(m) · DiziPAL"
                }
                dpItems = parsed
            }
        }

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            defer { group.leave() }
            let dpoURL = self.dizipalOrjFinder.resolveLatestURL()
            let base = dpoURL.hasSuffix("/") ? String(dpoURL.dropLast()) : dpoURL
            if let jsonText = self.fetchDizipalContent("\(base)/api/v1/search?q=\(encQ)&per_page=15", referer: dpoURL, cookies: cookies, asText: true),
               let jsonData = jsonText.data(using: .utf8),
               let payload = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
               let rows = payload["data"] as? [[String: Any]] {
                var parsed: [[String: Any]] = []
                for row in rows {
                    let slug = ((row["slug"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let title = ((row["title"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    if slug.isEmpty || title.isEmpty { continue }
                    let kind = ((row["type"] as? String) ?? "").lowercased() == "movie" ? "film" : "dizi"
                    let prefix = kind == "film" ? "filmler" : "diziler"
                    var poster = (row["poster_url"] as? String) ?? ""
                    if !poster.isEmpty && !poster.hasPrefix("http") {
                        poster = self.absURL(poster, baseURL: dpoURL)
                    }
                    let year = row["year"] != nil ? "\(row["year"]!)" : ""
                    let meta = year.isEmpty ? "DiziPAL Orj" : "\(year) · DiziPAL Orj"
                    parsed.append([
                        "title": title,
                        "url": "\(base)/\(prefix)/\(slug)",
                        "poster": poster,
                        "kind": kind,
                        "meta": meta
                    ])
                }
                dpoItems = Array(parsed.prefix(25))
            }
        }

        _ = group.wait(timeout: .now() + 20)
        return Array(mergeCatalogItems(interleaveCatalogLists([hfkItems, dlItems, dbItems, dpItems, dpoItems])).prefix(40))
    }

    private func extractDDiziBOXEpisodeNames(_ html: String, slug: String) -> [String: (String, String)] {
        var names: [String: (String, String)] = [:]
        let escSlug = NSRegularExpression.escapedPattern(for: slug)
        let pat = "<a\\b[^>]*href=[\"'][^\"']*/dizi/\(escSlug)/sezon-(\\d+)/bolum-(\\d+)[\"'][^>]*>(.*?)</a>"
        for m in allRegexMatches(pat, in: html, options: [.caseInsensitive, .dotMatchesLineSeparators]) {
            guard let rS = Range(m.range(at: 1), in: html),
                  let rE = Range(m.range(at: 2), in: html),
                  let rIn = Range(m.range(at: 3), in: html) else { continue }
            let sNum = Int(html[rS]) ?? 0
            let eNum = Int(html[rE]) ?? 0
            var txt = String(html[rIn])
            if let tagRx = try? NSRegularExpression(pattern: "<[^>]+>") {
                txt = tagRx.stringByReplacingMatches(in: txt, range: NSRange(txt.startIndex..., in: txt), withTemplate: " ")
            }
            txt = htmlUnescapeBasic(txt).replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
            if txt.isEmpty || txt.lowercased().contains("ilk bölüm") { continue }
            var epDate = ""
            if let dMatch = firstRegexMatch("\\b(\\d{1,2}\\s+(?:Oca|Şub|Mar|Nis|May|Haz|Tem|Ağu|Eyl|Eki|Kas|Ara)\\s+\\d{4})\\s*$", in: txt, options: [.caseInsensitive]) {
                epDate = dMatch
                if let r = txt.range(of: dMatch) {
                    txt = String(txt[..<r.lowerBound]).trimmingCharacters(in: .whitespaces)
                }
            }
            if let rx1 = try? NSRegularExpression(pattern: "\\b\(sNum)\\.\\s*Sezon\\s*\(eNum)\\.\\s*Bölüm\\b.*$", options: [.caseInsensitive]) {
                txt = rx1.stringByReplacingMatches(in: txt, range: NSRange(txt.startIndex..., in: txt), withTemplate: "").trimmingCharacters(in: .whitespaces)
            }
            let k = "\(sNum):\(eNum)"
            if (!txt.isEmpty || !epDate.isEmpty) && names[k] == nil {
                names[k] = (txt, epDate)
            }
        }
        return names
    }

    private func fetchSingleSeries(_ seriesURL: String, cookies: [HTTPCookie] = []) -> [String: Any]? {
        guard let parsed = URL(string: seriesURL), let host = parsed.host?.lowercased() else { return nil }
        let base = "\(parsed.scheme ?? "https")://\(parsed.host ?? "")"
        let htmlOpt: String? = (host.contains("dizipal"))
            ? fetchDizipalContent(seriesURL, referer: base + "/", cookies: cookies)
            : fetchHTML(seriesURL, referer: base + "/", cookies: cookies)
        guard let html = htmlOpt else { return nil }

        var title = "Dizi"
        if var rawH1 = firstRegexMatch("<h1[^>]*>(.*?)</h1>", in: html, options: [.caseInsensitive, .dotMatchesLineSeparators]) {
            if let tagRx = try? NSRegularExpression(pattern: "<[^>]+>") {
                rawH1 = tagRx.stringByReplacingMatches(in: rawH1, range: NSRange(rawH1.startIndex..., in: rawH1), withTemplate: "")
            }
            let t = htmlUnescapeBasic(rawH1).trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { title = t }
        }
        var poster = ""
        if let og = firstRegexMatch("<meta[^>]+property=[\"']og:image[\"'][^>]+content=[\"']([^\"']+)[\"']", in: html, options: [.caseInsensitive]),
           let pURL = URL(string: htmlUnescapeBasic(og), relativeTo: URL(string: base + "/"))?.absoluteString {
            poster = pURL
        }
        let slug = parsed.pathComponents.last ?? "dizi"
        let escSlug = NSRegularExpression.escapedPattern(for: slug)
        let isDD = host.contains("ddizibox.")
        let isDPO = host.contains("dizipalorjinal")
        let isDP = !isDPO && host.contains("dizipal")

        var pairSet = Set<String>()
        var pairURLs: [String: String] = [:]
        var epNames: [String: (String, String)] = isDD ? extractDDiziBOXEpisodeNames(html, slug: slug) : [:]
        let epPat = isDP
            ? "/bolum/\(escSlug)-(\\d+)-sezon-(\\d+)-bolum"
            : (isDD ? "/dizi/\(escSlug)/sezon-(\\d+)/bolum-(\\d+)" : "/dizi/\(escSlug)/sezon/(\\d+)/bolum/(\\d+)")
        if isDPO {
            for m in allRegexMatches("href=[\"']([^\"']*?/bolumler/[^\"']*?-s(\\d+)b(\\d+)[^\"']*)[\"']", in: html, options: [.caseInsensitive]) {
                if let rU = Range(m.range(at: 1), in: html),
                   let rs = Range(m.range(at: 2), in: html),
                   let re = Range(m.range(at: 3), in: html) {
                    let key = "\(html[rs]):\(html[re])"
                    pairSet.insert(key)
                    if pairURLs[key] == nil {
                        pairURLs[key] = absURL(htmlUnescapeBasic(String(html[rU])), baseURL: base)
                    }
                }
            }
        } else {
            for m in allRegexMatches(epPat, in: html) {
                if let rs = Range(m.range(at: 1), in: html), let re = Range(m.range(at: 2), in: html) {
                    pairSet.insert("\(html[rs]):\(html[re])")
                }
            }
            if isDP && pairSet.isEmpty {
                for m in allRegexMatches("/bolum/[^/\"']+-(\\d+)-sezon-(\\d+)-bolum", in: html) {
                    if let rs = Range(m.range(at: 1), in: html), let re = Range(m.range(at: 2), in: html) {
                        pairSet.insert("\(html[rs]):\(html[re])")
                    }
                }
            }
        }

        if isDD {
            var seasonNums = Set<Int>()
            for m in allRegexMatches("sezon[-=](\\d+)", in: html, options: [.caseInsensitive]) {
                if let r = Range(m.range(at: 1), in: html), let n = Int(html[r]) { seasonNums.insert(n) }
            }
            let present = Set(pairSet.compactMap { Int($0.split(separator: ":")[0]) })
            let missing = seasonNums.subtracting(present).sorted()
            if !missing.isEmpty {
                let grp = DispatchGroup()
                let lck = NSLock()
                for sn in missing {
                    grp.enter()
                    DispatchQueue.global(qos: .userInitiated).async {
                        defer { grp.leave() }
                        if let sHTML = self.fetchHTML("\(base)/dizi/\(slug)?sezon=\(sn)", referer: seriesURL) {
                            var localPairs: [String] = []
                            for m in allRegexMatches(epPat, in: sHTML) {
                                if let rs = Range(m.range(at: 1), in: sHTML), let re = Range(m.range(at: 2), in: sHTML) {
                                    localPairs.append("\(sHTML[rs]):\(sHTML[re])")
                                }
                            }
                            let localNames = self.extractDDiziBOXEpisodeNames(sHTML, slug: slug)
                            lck.lock()
                            for p in localPairs { pairSet.insert(p) }
                            for (k, v) in localNames { epNames[k] = v }
                            lck.unlock()
                        }
                    }
                }
                _ = grp.wait(timeout: .now() + 14)
            }
        }

        let sortedPairs: [(Int, Int)] = pairSet.compactMap { k in
            let parts = k.split(separator: ":")
            guard parts.count == 2, let s = Int(parts[0]), let e = Int(parts[1]) else { return nil }
            return (s, e)
        }.sorted { ($0.0, $0.1) < ($1.0, $1.1) }

        var seasons: [String: [[String: Any]]] = [:]
        for (s, e) in sortedPairs {
            let epURL = isDPO
                ? (pairURLs["\(s):\(e)"] ?? "\(base)/bolumler/\(slug)-s\(s)b\(e)")
                : (isDP
                    ? "\(base)/bolum/\(slug)-\(s)-sezon-\(e)-bolum"
                    : (isDD ? "\(base)/dizi/\(slug)/sezon-\(s)/bolum-\(e)" : "\(base)/dizi/\(slug)/sezon/\(s)/bolum/\(e)"))
            let info = epNames["\(s):\(e)"] ?? ("", "")
            let epName = info.0
            let epDate = info.1
            let epTitle = epName.isEmpty ? "\(e). Bölüm" : "\(e). Bölüm — \(epName)"
            let wk = WatchHistoryStore.shared.makeWatchKey(urls: [epURL], title: title, season: s, episode: e)
            seasons["\(s)", default: []].append([
                "season": s,
                "episode": e,
                "name": epName,
                "date": epDate,
                "title": epTitle,
                "url": epURL,
                "urls": [epURL],
                "watch_key": wk
            ])
        }
        return ["ok": true, "title": title, "poster": poster, "url": seriesURL, "seasons": seasons]
    }

    func getSeriesEpisodes(urls: [String], cookies: [HTTPCookie] = []) -> [String: Any] {
        guard !urls.isEmpty else { return ["ok": false, "message": "Geçersiz dizi adresi."] }
        if urls.count == 1 {
            return fetchSingleSeries(urls[0], cookies: cookies) ?? ["ok": false, "message": "Dizi bölümleri alınamadı."]
        }
        let grp = DispatchGroup()
        let lck = NSLock()
        var results: [[String: Any]] = []
        for u in urls {
            grp.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                defer { grp.leave() }
                if let r = self.fetchSingleSeries(u, cookies: cookies) {
                    lck.lock()
                    results.append(r)
                    lck.unlock()
                }
            }
        }
        _ = grp.wait(timeout: .now() + 16)
        guard let first = results.first else {
            return ["ok": false, "message": "Dizi bölümleri alınamadı."]
        }

        var mergedSeasons: [String: [Int: [String: Any]]] = [:]
        let title = (first["title"] as? String) ?? "Dizi"
        let poster = results.compactMap { $0["poster"] as? String }.first { !$0.isEmpty } ?? ""

        for r in results {
            let sDict = (r["seasons"] as? [String: [[String: Any]]]) ?? [:]
            for (sKey, eps) in sDict {
                var epMap = mergedSeasons[sKey] ?? [:]
                for ep in eps {
                    guard let eNum = ep["episode"] as? Int else { continue }
                    if var existing = epMap[eNum] {
                        var uList = (existing["urls"] as? [String]) ?? []
                        if let u = ep["url"] as? String, !uList.contains(u) { uList.append(u) }
                        existing["urls"] = uList
                        if ((existing["name"] as? String) ?? "").isEmpty, let n = ep["name"] as? String, !n.isEmpty {
                            existing["name"] = n
                            existing["title"] = ep["title"]
                        }
                        if ((existing["date"] as? String) ?? "").isEmpty, let d = ep["date"] as? String, !d.isEmpty {
                            existing["date"] = d
                        }
                        epMap[eNum] = existing
                    } else {
                        epMap[eNum] = ep
                    }
                }
                mergedSeasons[sKey] = epMap
            }
        }

        var finalSeasons: [String: [[String: Any]]] = [:]
        for sKey in mergedSeasons.keys.sorted(by: { (Int($0) ?? 0) < (Int($1) ?? 0) }) {
            if let m = mergedSeasons[sKey] {
                finalSeasons[sKey] = m.keys.sorted().compactMap { m[$0] }
            }
        }
        return ["ok": true, "title": title, "poster": poster, "url": urls[0], "seasons": finalSeasons]
    }
}

// MARK: - Custom Minimal Cinema Player View (AVPlayer + VideoToolbox)

final class PlayerCanvasView: NSView {
    var onMouseActivity: (() -> Void)?
    var onDoubleClick: (() -> Void)?
    weak var videoLayer: AVPlayerLayer?

    private var trackingAreaRef: NSTrackingArea?

    override func layout() {
        super.layout()
        if let vl = videoLayer {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            vl.frame = bounds
            CATransaction.commit()
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseMoved(with event: NSEvent) { onMouseActivity?() }
    override func mouseDown(with event: NSEvent) {
        onMouseActivity?()
        if event.clickCount == 2 { onDoubleClick?() }
    }
}

final class CinemaPlayerViewController: NSViewController {
    var onBack: (() -> Void)?
    var onNextEpisode: (() -> Void)?

    private var canvasView: PlayerCanvasView!
    private var playerLayer: AVPlayerLayer!
    private var player: AVPlayer?
    private var timeObserver: Any?
    private var statusObservation: NSKeyValueObservation?

    private var topOverlay: NSView!
    private var bottomOverlay: NSView!
    private var titleLabel: NSTextField!
    private var qualityBadge: NSTextField!
    private var errorLabel: NSTextField!
    private var playPauseBtn: NSButton!
    private var seekSlider: NSSlider!
    private var timeLabel: NSTextField!
    private var muteBtn: NSButton!
    private var volumeSlider: NSSlider!
    private var audioPopup: NSPopUpButton!
    private var subtitlePopup: NSPopUpButton!
    private var audioOptions: [AVMediaSelectionOption] = []
    private var subtitleOptions: [AVMediaSelectionOption] = []
    private var isSeeking = false
    private var hideTimer: Timer?
    private var lastVolume: Float = 1.0
    private var keyMonitor: Any?
    private var currentWatchKey = ""
    private var currentWatchMeta: [String: Any]? = nil
    private var pendingResumeSeconds = 0
    private var lastSavedTick = 0
    private var sleepActivity: NSObjectProtocol?
    private var stallObserver: NSObjectProtocol?
    private var nextEpBtn: NSButton!
    private var hasNextEpisode = false

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 1180, height: 760))
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor.black.cgColor
        view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        setupPlayerUI()
    }

    private func setupPlayerUI() {
        canvasView = PlayerCanvasView()
        canvasView.translatesAutoresizingMaskIntoConstraints = false
        canvasView.wantsLayer = true
        canvasView.layer?.backgroundColor = NSColor.black.cgColor
        canvasView.onMouseActivity = { [weak self] in self?.showControls() }
        canvasView.onDoubleClick = { [weak self] in self?.toggleFullscreen() }

        playerLayer = AVPlayerLayer()
        playerLayer.videoGravity = .resizeAspect
        playerLayer.frame = canvasView.bounds
        canvasView.layer?.addSublayer(playerLayer)
        canvasView.videoLayer = playerLayer

        errorLabel = NSTextField(wrappingLabelWithString: "")
        errorLabel.translatesAutoresizingMaskIntoConstraints = false
        errorLabel.textColor = NSColor(calibratedRed: 1.0, green: 0.45, blue: 0.5, alpha: 1.0)
        errorLabel.font = NSFont.systemFont(ofSize: 14, weight: .medium)
        errorLabel.alignment = .center
        errorLabel.isHidden = true

        topOverlay = makeBarView()
        let backBtn = makeOverlayButton("← Geri", action: #selector(backTapped))
        titleLabel = NSTextField(labelWithString: "")
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = NSFont.systemFont(ofSize: 15, weight: .semibold)
        titleLabel.textColor = .white
        titleLabel.lineBreakMode = .byTruncatingTail

        let pillView = NSView()
        pillView.translatesAutoresizingMaskIntoConstraints = false
        pillView.wantsLayer = true
        pillView.layer?.backgroundColor = NSColor(white: 1.0, alpha: 0.14).cgColor
        pillView.layer?.cornerRadius = 5

        qualityBadge = NSTextField(labelWithString: "")
        qualityBadge.translatesAutoresizingMaskIntoConstraints = false
        qualityBadge.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        qualityBadge.textColor = NSColor(white: 0.9, alpha: 0.95)
        qualityBadge.alignment = .center
        pillView.addSubview(qualityBadge)

        let fsBtn = makeOverlayButton("Tam Ekran", action: #selector(toggleFullscreen))
        nextEpBtn = makeOverlayButton("Sonraki Bölüm →", action: #selector(nextEpisodeTapped))
        nextEpBtn.isHidden = true
        nextEpBtn.wantsLayer = true
        nextEpBtn.layer?.backgroundColor = NSColor(calibratedRed: 0.88, green: 0.11, blue: 0.28, alpha: 1.0).cgColor
        nextEpBtn.layer?.cornerRadius = 6

        bottomOverlay = makeBarView()
        seekSlider = NSSlider(value: 0, minValue: 0, maxValue: 1, target: self, action: #selector(sliderChanged(_:)))
        seekSlider.translatesAutoresizingMaskIntoConstraints = false
        seekSlider.isContinuous = true

        playPauseBtn = makeOverlayButton("⏸ Duraklat", action: #selector(togglePlayPause))
        let back10Btn = makeOverlayButton("-10 sn", action: #selector(skipBack))
        let fwd10Btn = makeOverlayButton("+10 sn", action: #selector(skipForward))

        timeLabel = NSTextField(labelWithString: "00:00 / 00:00")
        timeLabel.translatesAutoresizingMaskIntoConstraints = false
        timeLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        timeLabel.textColor = NSColor(white: 0.92, alpha: 1.0)

        muteBtn = makeOverlayButton("Ses", action: #selector(toggleMute))
        volumeSlider = NSSlider(value: 1.0, minValue: 0.0, maxValue: 1.0, target: self, action: #selector(volumeChanged(_:)))
        volumeSlider.translatesAutoresizingMaskIntoConstraints = false

        audioPopup = NSPopUpButton(frame: .zero, pullsDown: false)
        audioPopup.translatesAutoresizingMaskIntoConstraints = false
        audioPopup.target = self
        audioPopup.action = #selector(audioSelected)
        audioPopup.isHidden = true

        subtitlePopup = NSPopUpButton(frame: .zero, pullsDown: false)
        subtitlePopup.translatesAutoresizingMaskIntoConstraints = false
        subtitlePopup.target = self
        subtitlePopup.action = #selector(subtitleSelected)
        subtitlePopup.isHidden = true

        view.addSubview(canvasView)
        view.addSubview(errorLabel)
        view.addSubview(topOverlay)
        view.addSubview(bottomOverlay)
        view.addSubview(nextEpBtn)

        topOverlay.addSubview(backBtn)
        topOverlay.addSubview(titleLabel)
        topOverlay.addSubview(pillView)
        topOverlay.addSubview(fsBtn)

        bottomOverlay.addSubview(seekSlider)
        bottomOverlay.addSubview(playPauseBtn)
        bottomOverlay.addSubview(back10Btn)
        bottomOverlay.addSubview(fwd10Btn)
        bottomOverlay.addSubview(timeLabel)
        bottomOverlay.addSubview(muteBtn)
        bottomOverlay.addSubview(volumeSlider)
        bottomOverlay.addSubview(audioPopup)
        bottomOverlay.addSubview(subtitlePopup)

        NSLayoutConstraint.activate([
            canvasView.topAnchor.constraint(equalTo: view.topAnchor),
            canvasView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            canvasView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            canvasView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            errorLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            errorLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            errorLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 620),

            topOverlay.topAnchor.constraint(equalTo: view.topAnchor),
            topOverlay.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topOverlay.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            topOverlay.heightAnchor.constraint(equalToConstant: 52),

            backBtn.leadingAnchor.constraint(equalTo: topOverlay.leadingAnchor, constant: 14),
            backBtn.centerYAnchor.constraint(equalTo: topOverlay.centerYAnchor),

            titleLabel.leadingAnchor.constraint(equalTo: backBtn.trailingAnchor, constant: 14),
            titleLabel.centerYAnchor.constraint(equalTo: topOverlay.centerYAnchor),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: pillView.leadingAnchor, constant: -12),

            pillView.trailingAnchor.constraint(equalTo: fsBtn.leadingAnchor, constant: -12),
            pillView.centerYAnchor.constraint(equalTo: topOverlay.centerYAnchor),
            pillView.heightAnchor.constraint(equalToConstant: 24),

            qualityBadge.leadingAnchor.constraint(equalTo: pillView.leadingAnchor, constant: 10),
            qualityBadge.trailingAnchor.constraint(equalTo: pillView.trailingAnchor, constant: -10),
            qualityBadge.centerYAnchor.constraint(equalTo: pillView.centerYAnchor),

            fsBtn.trailingAnchor.constraint(equalTo: topOverlay.trailingAnchor, constant: -14),
            fsBtn.centerYAnchor.constraint(equalTo: topOverlay.centerYAnchor),

            nextEpBtn.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -18),
            nextEpBtn.bottomAnchor.constraint(equalTo: bottomOverlay.topAnchor, constant: -14),
            nextEpBtn.heightAnchor.constraint(equalToConstant: 32),

            bottomOverlay.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            bottomOverlay.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bottomOverlay.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bottomOverlay.heightAnchor.constraint(equalToConstant: 82),

            seekSlider.topAnchor.constraint(equalTo: bottomOverlay.topAnchor, constant: 10),
            seekSlider.leadingAnchor.constraint(equalTo: bottomOverlay.leadingAnchor, constant: 16),
            seekSlider.trailingAnchor.constraint(equalTo: bottomOverlay.trailingAnchor, constant: -16),

            playPauseBtn.leadingAnchor.constraint(equalTo: bottomOverlay.leadingAnchor, constant: 16),
            playPauseBtn.bottomAnchor.constraint(equalTo: bottomOverlay.bottomAnchor, constant: -14),

            back10Btn.leadingAnchor.constraint(equalTo: playPauseBtn.trailingAnchor, constant: 6),
            back10Btn.centerYAnchor.constraint(equalTo: playPauseBtn.centerYAnchor),

            fwd10Btn.leadingAnchor.constraint(equalTo: back10Btn.trailingAnchor, constant: 6),
            fwd10Btn.centerYAnchor.constraint(equalTo: playPauseBtn.centerYAnchor),

            timeLabel.leadingAnchor.constraint(equalTo: fwd10Btn.trailingAnchor, constant: 14),
            timeLabel.centerYAnchor.constraint(equalTo: playPauseBtn.centerYAnchor),

            subtitlePopup.trailingAnchor.constraint(equalTo: bottomOverlay.trailingAnchor, constant: -16),
            subtitlePopup.centerYAnchor.constraint(equalTo: playPauseBtn.centerYAnchor),

            audioPopup.trailingAnchor.constraint(equalTo: subtitlePopup.leadingAnchor, constant: -8),
            audioPopup.centerYAnchor.constraint(equalTo: playPauseBtn.centerYAnchor),

            volumeSlider.trailingAnchor.constraint(equalTo: audioPopup.leadingAnchor, constant: -14),
            volumeSlider.centerYAnchor.constraint(equalTo: playPauseBtn.centerYAnchor),
            volumeSlider.widthAnchor.constraint(equalToConstant: 88),

            muteBtn.trailingAnchor.constraint(equalTo: volumeSlider.leadingAnchor, constant: -6),
            muteBtn.centerYAnchor.constraint(equalTo: playPauseBtn.centerYAnchor),
        ])
    }

    private func makeBarView() -> NSView {
        let v = NSView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.wantsLayer = true
        v.layer?.backgroundColor = NSColor(calibratedWhite: 0.04, alpha: 0.84).cgColor
        return v
    }

    private func makeOverlayButton(_ title: String, action: Selector) -> NSButton {
        let btn = NSButton(title: title, target: self, action: action)
        btn.translatesAutoresizingMaskIntoConstraints = false
        btn.bezelStyle = .rounded
        btn.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        return btn
    }

    func setHasNextEpisode(_ flag: Bool) {
        hasNextEpisode = flag
        if !flag {
            nextEpBtn?.isHidden = true
        }
    }

    @objc private func nextEpisodeTapped() {
        nextEpBtn.isHidden = true
        onNextEpisode?()
    }

    func play(stream: MovieStreamResult, meta: [String: Any]? = nil) {
        stopPlayback()
        errorLabel.isHidden = true
        nextEpBtn.isHidden = true
        titleLabel.stringValue = stream.title
        qualityBadge.stringValue = "\(stream.resolutionLabel) • \(stream.sourceLabel) • Sabit"
        currentWatchKey = stream.watchKey
        currentWatchMeta = meta
        pendingResumeSeconds = stream.resumeSeconds
        lastSavedTick = 0
        playPauseBtn.title = "⏸ Duraklat"
        audioPopup.isHidden = true
        subtitlePopup.isHidden = true
        audioOptions = []
        subtitleOptions = []
        seekSlider.doubleValue = 0
        timeLabel.stringValue = "Yükleniyor..."

        let asset = AVURLAsset(url: stream.masterURL)
        let item = AVPlayerItem(asset: asset)
        item.preferredPeakBitRate = 0
        item.preferredForwardBufferDuration = 30
        item.canUseNetworkResourcesForLiveStreamingWhilePaused = true

        beginSleepPrevention()

        let newPlayer = AVPlayer(playerItem: item)
        newPlayer.volume = Float(volumeSlider.doubleValue)
        newPlayer.automaticallyWaitsToMinimizeStalling = true
        self.player = newPlayer
        playerLayer.player = newPlayer

        statusObservation = item.observe(\.status, options: [.new, .initial]) { [weak self] observed, _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch observed.status {
                case .readyToPlay:
                    self.errorLabel.isHidden = true
                    self.populateMediaMenus(for: asset, item: observed)
                    let dur = CMTimeGetSeconds(observed.duration)
                    if dur.isFinite && dur > 0 { self.seekSlider.maxValue = dur }
                    if self.pendingResumeSeconds > 0 {
                        let sec = Double(self.pendingResumeSeconds)
                        self.pendingResumeSeconds = 0
                        newPlayer.seek(to: CMTime(seconds: sec, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
                    }
                case .failed:
                    let msg = observed.error?.localizedDescription ?? "Bilinmeyen oynatma hatası."
                    self.errorLabel.stringValue = "Oynatma başlatılamadı:\n\(msg)"
                    self.errorLabel.isHidden = false
                    self.showControls()
                default:
                    break
                }
            }
        }

        let interval = CMTime(seconds: 0.5, preferredTimescale: 600)
        timeObserver = newPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            guard let self = self, !self.isSeeking, let currentItem = self.player?.currentItem else { return }
            let cur = CMTimeGetSeconds(time)
            let dur = CMTimeGetSeconds(currentItem.duration)
            if dur.isFinite && dur > 0 {
                self.seekSlider.maxValue = dur
                self.seekSlider.doubleValue = max(0, min(cur, dur))
                self.timeLabel.stringValue = "\(formatDuration(cur)) / \(formatDuration(dur))"
                let curInt = Int(cur)
                if curInt >= 5 && abs(curInt - self.lastSavedTick) >= 2 && !self.currentWatchKey.isEmpty {
                    self.lastSavedTick = curInt
                    WatchHistoryStore.shared.saveProgress(key: self.currentWatchKey, position: curInt, duration: Int(dur), meta: self.currentWatchMeta)
                }
                if self.hasNextEpisode && (dur - cur) <= 45 {
                    self.nextEpBtn.isHidden = false
                }
            } else {
                self.timeLabel.stringValue = formatDuration(cur)
            }
        }

        installKeyMonitor()
        if let oldStall = stallObserver {
            NotificationCenter.default.removeObserver(oldStall)
        }
        stallObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemPlaybackStalled,
            object: item,
            queue: .main
        ) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                self?.player?.play()
            }
        }
        newPlayer.play()
        showControls()
    }

    private func populateMediaMenus(for asset: AVAsset, item: AVPlayerItem) {
        if let audioGroup = asset.mediaSelectionGroup(forMediaCharacteristic: .audible), audioGroup.options.count > 1 {
            audioOptions = audioGroup.options
            audioPopup.removeAllItems()
            var defaultIdx = 0
            for (idx, opt) in audioOptions.enumerated() {
                let name = opt.displayName
                audioPopup.addItem(withTitle: "Ses: \(name)")
                if name.lowercased().contains("türk") || opt.extendedLanguageTag?.lowercased().hasPrefix("tr") == true {
                    defaultIdx = idx
                }
            }
            audioPopup.selectItem(at: defaultIdx)
            item.select(audioOptions[defaultIdx], in: audioGroup)
            audioPopup.isHidden = false
        } else {
            audioPopup.isHidden = true
        }

        if let subGroup = asset.mediaSelectionGroup(forMediaCharacteristic: .legible), !subGroup.options.isEmpty {
            subtitleOptions = subGroup.options
            subtitlePopup.removeAllItems()
            subtitlePopup.addItem(withTitle: "Altyazı: Kapalı")
            for opt in subtitleOptions {
                subtitlePopup.addItem(withTitle: "Altyazı: \(opt.displayName)")
            }
            subtitlePopup.selectItem(at: 0)
            item.select(nil, in: subGroup)
            subtitlePopup.isHidden = false
        } else {
            subtitlePopup.isHidden = true
        }
    }

    func stopPlayback() {
        if let p = player, let item = p.currentItem, !currentWatchKey.isEmpty {
            let cur = CMTimeGetSeconds(p.currentTime())
            let dur = CMTimeGetSeconds(item.duration)
            if cur.isFinite && cur >= 5 {
                let durInt = (dur.isFinite && dur > 0) ? Int(dur) : 0
                WatchHistoryStore.shared.saveProgress(key: currentWatchKey, position: Int(cur), duration: durInt, meta: currentWatchMeta)
                WatchHistoryStore.shared.syncPushAsync(force: true)
            }
        }
        endSleepPrevention()
        NSCursor.setHiddenUntilMouseMoves(false)
        hideTimer?.invalidate()
        hideTimer = nil
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
        statusObservation?.invalidate()
        statusObservation = nil
        if let obs = timeObserver, let p = player {
            p.removeTimeObserver(obs)
        }
        timeObserver = nil
        if let oldStall = stallObserver {
            NotificationCenter.default.removeObserver(oldStall)
            stallObserver = nil
        }
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        playerLayer.player = nil
        player = nil
        currentWatchKey = ""
        currentWatchMeta = nil
    }

    private func installKeyMonitor() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self = self, !self.view.isHidden else { return event }
            switch event.keyCode {
            case 49: self.togglePlayPause(); return nil
            case 123: self.skipBack(); return nil
            case 124: self.skipForward(); return nil
            case 126: self.adjustVolume(delta: 0.1); return nil
            case 125: self.adjustVolume(delta: -0.1); return nil
            case 46: self.toggleMute(); return nil
            case 3: self.toggleFullscreen(); return nil
            default: return event
            }
        }
    }

    private func beginSleepPrevention() {
        if sleepActivity == nil {
            sleepActivity = ProcessInfo.processInfo.beginActivity(
                options: [.idleDisplaySleepDisabled, .idleSystemSleepDisabled, .userInitiated],
                reason: "FilmIzle video oynatiliyor"
            )
        }
    }

    private func endSleepPrevention() {
        if let act = sleepActivity {
            ProcessInfo.processInfo.endActivity(act)
            sleepActivity = nil
        }
    }

    private func showControls() {
        NSCursor.setHiddenUntilMouseMoves(false)
        topOverlay.isHidden = false
        bottomOverlay.isHidden = false
        topOverlay.alphaValue = 1.0
        bottomOverlay.alphaValue = 1.0
        hideTimer?.invalidate()
        hideTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: false) { [weak self] _ in
            guard let self = self, let p = self.player, p.rate > 0 else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.25
                self.topOverlay.animator().alphaValue = 0.0
                self.bottomOverlay.animator().alphaValue = 0.0
            }, completionHandler: {
                if self.topOverlay.alphaValue == 0.0 {
                    self.topOverlay.isHidden = true
                    self.bottomOverlay.isHidden = true
                    NSCursor.setHiddenUntilMouseMoves(true)
                }
            })
        }
    }

    @objc private func backTapped() {
        stopPlayback()
        if let win = view.window, win.styleMask.contains(.fullScreen) {
            win.toggleFullScreen(nil)
        }
        onBack?()
    }

    @objc private func togglePlayPause() {
        guard let p = player else { return }
        if p.rate > 0 {
            p.pause()
            endSleepPrevention()
            NSCursor.setHiddenUntilMouseMoves(false)
            playPauseBtn.title = "▶ Oynat"
            hideTimer?.invalidate()
            topOverlay.isHidden = false
            bottomOverlay.isHidden = false
            topOverlay.alphaValue = 1.0
            bottomOverlay.alphaValue = 1.0
        } else {
            beginSleepPrevention()
            p.play()
            playPauseBtn.title = "⏸ Duraklat"
            showControls()
        }
    }

    @objc private func skipBack() { seekBy(seconds: -10) }
    @objc private func skipForward() { seekBy(seconds: 10) }

    private func seekBy(seconds: Double) {
        guard let p = player else { return }
        let target = max(0, CMTimeGetSeconds(p.currentTime()) + seconds)
        p.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        showControls()
    }

    @objc private func sliderChanged(_ sender: NSSlider) {
        guard let p = player else { return }
        let ev = NSApp.currentEvent
        if ev?.type == .leftMouseUp || ev?.type == nil {
            isSeeking = false
            p.seek(to: CMTime(seconds: sender.doubleValue, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
            showControls()
        } else {
            isSeeking = true
            let dur = CMTimeGetSeconds(p.currentItem?.duration ?? .zero)
            timeLabel.stringValue = "\(formatDuration(sender.doubleValue)) / \(formatDuration(dur))"
            showControls()
        }
    }

    @objc private func toggleMute() {
        guard let p = player else { return }
        if p.volume > 0 {
            lastVolume = p.volume
            p.volume = 0
            volumeSlider.doubleValue = 0
            muteBtn.title = "Sessiz"
        } else {
            p.volume = max(0.2, lastVolume)
            volumeSlider.doubleValue = Double(p.volume)
            muteBtn.title = "Ses"
        }
        showControls()
    }

    private func adjustVolume(delta: Float) {
        guard let p = player else { return }
        let next = max(0, min(1, p.volume + delta))
        p.volume = next
        volumeSlider.doubleValue = Double(next)
        muteBtn.title = next == 0 ? "Sessiz" : "Ses"
        showControls()
    }

    @objc private func volumeChanged(_ sender: NSSlider) {
        guard let p = player else { return }
        p.volume = Float(sender.doubleValue)
        muteBtn.title = sender.doubleValue == 0 ? "Sessiz" : "Ses"
        showControls()
    }

    @objc private func audioSelected() {
        guard let item = player?.currentItem,
              let group = item.asset.mediaSelectionGroup(forMediaCharacteristic: .audible) else { return }
        let idx = audioPopup.indexOfSelectedItem
        if idx >= 0 && idx < audioOptions.count {
            item.select(audioOptions[idx], in: group)
        }
        showControls()
    }

    @objc private func subtitleSelected() {
        guard let item = player?.currentItem,
              let group = item.asset.mediaSelectionGroup(forMediaCharacteristic: .legible) else { return }
        let idx = subtitlePopup.indexOfSelectedItem
        if idx <= 0 {
            item.select(nil, in: group)
        } else if idx - 1 < subtitleOptions.count {
            item.select(subtitleOptions[idx - 1], in: group)
        }
        showControls()
    }

    @objc private func toggleFullscreen() {
        view.window?.toggleFullScreen(nil)
        showControls()
    }
}

// MARK: - Main Browser View Controller (Standalone Library + Multi-Site Ad-Blocked WebView)

private let kMacPopupBlockJS = """
(() => {
    if (location.hostname === '127.0.0.1' || location.hostname === 'localhost') return;
    if (window.__filmIzlePopupBlocked) return;
    window.__filmIzlePopupBlocked = true;
    window.open = function() { return null; };
    const isAllowed = (h) => {
        if (!h) return true;
        h = h.toLowerCase();
        return h === '127.0.0.1' || h === 'localhost' ||
            h.endsWith('hdfilmkedisi.com') ||
            /(?:^|\\.)dizi\\d*\\.life$/.test(h) ||
            /(?:^|\\.)dizipal\\d*\\.com$/.test(h) ||
            /(?:^|\\.)dizipalorjinal\\d*\\.com$/.test(h) ||
            h.endsWith('dizibox.live') ||
            /(?:^|\\.)ddizibox\\.(?:live|icu|com|net|org|tv)$/.test(h);
    };
    const handler = (e) => {
        const a = e.target && e.target.closest ? e.target.closest('a') : null;
        if (!a) return;
        const href = a.getAttribute('href') || '';
        if (a.getAttribute('target') === '_blank') a.removeAttribute('target');
        if (/^https?:\\/\\//i.test(href)) {
            try {
                if (!isAllowed(new URL(href).hostname)) {
                    e.preventDefault(); e.stopPropagation(); e.stopImmediatePropagation();
                    return false;
                }
            } catch (_) {}
        }
    };
    document.addEventListener('click', handler, true);
    document.addEventListener('auxclick', handler, true);
})();
"""

private let kMacContentRulesJSON = """
[
  {"trigger":{"url-filter":".*(doubleclick\\\\.net|googlesyndication\\\\.com|popads\\\\.net|propellerads|adsterra|exoclick|juicyads|inkvm\\\\.com|shortlink\\\\.life|analytic4a9dfee9).*"},"action":{"type":"block"}},
  {"trigger":{"url-filter":".*"},"action":{"type":"css-display-none","selector":"ins.adsbygoogle, [id^='ad-'], [class*='ad-banner'], .vast-blocker"}}
]
"""

private let kStandaloneMacHTML = """
<!doctype html>
<html lang="tr">
<head>
<meta charset="utf-8" />
<meta name="viewport" content="width=device-width, initial-scale=1" />
<title>FilmIzle</title>
<style>
  :root {
    --bg: #090d16; --panel: #111827; --card: #161f30;
    --border: rgba(255,255,255,0.10); --text: #f1f5f9;
    --muted: #94a3b8; --accent: #e11d48;
  }
  * { box-sizing: border-box; }
  body { margin: 0; background: var(--bg); color: var(--text); font-family: -apple-system, BlinkMacSystemFont, sans-serif; }
  header {
    position: sticky; top: 0; z-index: 20; display: flex; align-items: center; gap: 10px;
    padding: 12px 18px; background: rgba(9, 13, 22, 0.94); backdrop-filter: blur(12px);
    border-bottom: 1px solid var(--border);
  }
  .brand { font-weight: 800; font-size: 17px; color: #fff; cursor: pointer; white-space: nowrap; }
  .brand span { color: var(--accent); }
  .search-wrap { flex: 1; display: flex; gap: 6px; max-width: 560px; }
  input[type="text"] {
    flex: 1; padding: 8px 12px; border-radius: 8px; border: 1px solid var(--border);
    background: #0f172a; color: #fff; font-size: 13px; outline: none;
  }
  input[type="text"]:focus { border-color: var(--accent); }
  button {
    border: 1px solid var(--border); background: #1e293b; color: #f8fafc;
    border-radius: 8px; padding: 8px 13px; font-size: 12.5px; font-weight: 600; cursor: pointer;
  }
  button:hover { background: #273549; }
  button.primary { background: var(--accent); border-color: var(--accent); color: #fff; }
  button:disabled { opacity: 0.55; cursor: wait; }
  .status-bar {
    padding: 9px 18px; font-size: 12.5px; color: var(--muted);
    background: #0d1320; border-bottom: 1px solid var(--border);
    display: flex; justify-content: space-between; align-items: center;
  }
  .status-bar.err { color: #fb7185; }
  .status-bar.ok { color: #34d399; }
  main { padding: 18px; max-width: 1280px; margin: 0 auto; }
  .section-title { font-size: 15px; font-weight: 700; margin: 0 0 14px; color: #e2e8f0; }
  .grid { display: grid; grid-template-columns: repeat(auto-fill, minmax(165px, 1fr)); gap: 14px; }
  .card {
    background: var(--card); border: 1px solid var(--border); border-radius: 10px;
    overflow: hidden; cursor: pointer; transition: transform .12s ease, border-color .12s ease;
    display: flex; flex-direction: column; position: relative;
  }
  .fav-btn {
    position: absolute; top: 8px; right: 8px; z-index: 3; width: 28px; height: 28px; padding: 0;
    border-radius: 50%; background: rgba(9,13,22,0.82); color: #94a3b8;
    border: 1px solid var(--border); font-size: 14px; line-height: 26px; text-align: center;
  }
  .fav-btn.on { color: #fbbf24; border-color: rgba(251,191,36,0.6); }
  .continue-row { display: grid; grid-template-columns: repeat(auto-fill, minmax(210px, 1fr)); gap: 12px; margin-bottom: 22px; }
  .cont-card {
    position: relative; display: flex; gap: 10px; align-items: center; padding: 9px 28px 9px 9px;
    background: var(--panel); border: 1px solid rgba(245,158,11,0.35); border-radius: 10px; cursor: pointer;
  }
  .cont-card:hover { border-color: var(--accent); }
  .cont-card img { width: 46px; height: 68px; object-fit: cover; border-radius: 6px; background: #0f172a; flex-shrink: 0; }
  .cont-del {
    position: absolute; top: 6px; right: 6px; width: 20px; height: 20px; padding: 0;
    border-radius: 50%; border: none; background: rgba(15,23,42,0.85); color: #94a3b8;
    font-size: 11px; line-height: 20px; text-align: center; cursor: pointer;
  }
  .cont-del:hover { color: #fb7185; background: rgba(225,29,72,0.22); }
  .modal-bg { position: fixed; inset: 0; z-index: 50; background: rgba(0,0,0,0.72); display: none; align-items: center; justify-content: center; padding: 18px; }
  .modal-bg.open { display: flex; }
  .modal-box { width: 100%; max-width: 520px; background: var(--panel); border: 1px solid var(--border); border-radius: 12px; padding: 16px; box-shadow: 0 24px 60px rgba(0,0,0,0.6); }
  .src-row { display: flex; justify-content: space-between; align-items: center; gap: 10px; padding: 10px 12px; border: 1px solid var(--border); border-radius: 9px; background: var(--card); margin-top: 8px; cursor: pointer; }
  .src-row:hover { border-color: var(--accent); }
  .src-row.bad { opacity: 0.55; }
  .card:hover { transform: translateY(-2px); border-color: rgba(225,29,72,0.6); }
  .poster-box { position: relative; width: 100%; aspect-ratio: 2/3; background: #0f172a; overflow: hidden; }
  .poster-box img { width: 100%; height: 100%; object-fit: cover; display: block; }
  .badge {
    position: absolute; top: 8px; left: 8px; padding: 3px 7px; border-radius: 5px;
    font-size: 10.5px; font-weight: 700; background: rgba(9,13,22,0.85); color: #fff;
    border: 1px solid var(--border);
  }
  .badge.dizi { background: rgba(225,29,72,0.9); border-color: transparent; }
  .card-body { padding: 9px 10px; }
  .card-title {
    font-size: 13px; font-weight: 600; color: #f8fafc;
    display: -webkit-box; -webkit-line-clamp: 2; -webkit-box-orient: vertical; overflow: hidden; line-height: 1.3;
  }
  .card-meta { font-size: 11px; color: var(--muted); margin-top: 4px; }
  .card-progress { margin-top: 5px; font-size: 11px; font-weight: 600; }
  .card-progress.completed { color: #34d399; }
  .card-progress.partial { color: #fbbf24; }
  .detail-head {
    display: flex; gap: 18px; align-items: flex-start;
    background: var(--panel); border: 1px solid var(--border); border-radius: 12px; padding: 16px; margin-bottom: 18px;
  }
  .detail-head img { width: 130px; border-radius: 8px; object-fit: cover; background: #0f172a; }
  .seasons { display: flex; flex-wrap: wrap; gap: 8px; margin-bottom: 16px; }
  .season-btn.active { background: var(--accent); border-color: var(--accent); color: #fff; }
  .ep-grid { display: grid; grid-template-columns: repeat(auto-fill, minmax(175px, 1fr)); gap: 10px; }
  .ep-btn {
    text-align: left; padding: 11px 12px; background: var(--card); border: 1px solid var(--border);
    border-radius: 9px; display: flex; flex-direction: column; gap: 4px;
  }
  .ep-btn:hover { border-color: var(--accent); background: #1e293b; }
  .ep-btn.completed { background: rgba(16, 185, 129, 0.16); border-color: #10b981; color: #6ee7b7; }
  .ep-btn.partial { background: rgba(245, 158, 11, 0.16); border-color: #f59e0b; color: #fcd34d; }
  .ep-sub { font-size: 11px; opacity: 0.85; font-weight: 500; }
</style>
</head>
<body>
<header>
  <div class="brand" id="btnHome">Film<span>Izle</span></div>
  <div class="search-wrap">
    <input id="qInput" type="text" placeholder="Dizi veya film ara (örn. Gibi, Breaking Bad, Dune)..." />
    <button id="btnSearch" class="primary">Ara</button>
  </div>
  <button id="btnShowcase">Vitrin</button>
  <button id="btnListem">★ Listem</button>
  <button id="btnSync" title="Mac / Windows Eşitle">🔄 Sync</button>
</header>
<div id="statusBar" class="status-bar">
  <span id="statusText">Siteden bağımsız oynatıcı — Bir dizi veya film seçip doğrudan oynat.</span>
  <span>Max 2K Sabit • VideoToolbox</span>
</div>
<main id="appRoot"></main>
<div id="srcModal" class="modal-bg">
  <div class="modal-box">
    <div style="display:flex;justify-content:space-between;align-items:center;margin-bottom:8px;">
      <strong id="srcModalTitle" style="font-size:14px;">Kaynak Seçimi (En Kaliteliden En Düşüğe)</strong>
      <button id="srcModalClose" style="padding:4px 10px;">Kapat</button>
    </div>
    <div id="srcModalBody"></div>
  </div>
</div>

<script>
const root = document.getElementById('appRoot');
const statusBar = document.getElementById('statusBar');
const statusText = document.getElementById('statusText');
const qInput = document.getElementById('qInput');

let currentSeries = null;
let currentSeason = null;
let currentItems = null;
let currentHeading = '';
let watchHistory = {};
let favorites = [];
let showContinueRow = false;
let reqSeq = 0;
const pending = {};

function callSwift(action, payload) {
  return new Promise((resolve, reject) => {
    const id = String(++reqSeq);
    pending[id] = { resolve, reject };
    window.webkit.messageHandlers.filmizle.postMessage({ id, action, payload: payload || {} });
  });
}

window.__filmIzleCallback = (id, res) => {
  const p = pending[id];
  if (!p) return;
  delete pending[id];
  p.resolve(res);
};

function fmtTime(sec) {
  sec = Math.max(0, Math.floor(Number(sec) || 0));
  const h = Math.floor(sec / 3600), m = Math.floor((sec % 3600) / 60), s = sec % 60;
  const pad = n => String(n).padStart(2, '0');
  return h > 0 ? `${h}:${pad(m)}:${pad(s)}` : `${m}:${pad(s)}`;
}

function setStatus(msg, mode) {
  statusText.textContent = msg;
  statusBar.className = 'status-bar' + (mode ? ' ' + mode : '');
}

function esc(s) {
  return String(s || '').replace(/[&<>"']/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
}

async function refreshWatchHistory() {
  try {
    const r = await callSwift('watchState');
    if (r && r.ok) watchHistory = r.history || {};
    const f = await callSwift('favorites');
    if (f && f.ok) favorites = f.items || [];
  } catch (_) {}
}

function isFav(title) {
  const norm = String(title || '').toLowerCase().trim();
  return favorites.some(f => String(f.title || '').toLowerCase().trim() === norm);
}

async function onToggleFav(it, ev) {
  if (ev) { ev.stopPropagation(); ev.preventDefault(); }
  const res = await callSwift('toggleFav', { item: it });
  if (res && res.ok) {
    favorites = res.items || [];
    if (currentSeries) renderSeries();
    else if (currentItems) renderCatalog(currentItems, currentHeading, showContinueRow);
  }
}

function renderCatalog(items, heading, withContinue) {
  currentSeries = null;
  currentItems = items;
  currentHeading = heading;
  showContinueRow = !!withContinue;

  let contHtml = '';
  const contEntries = [];
  if (showContinueRow) {
    Object.keys(watchHistory).forEach(wk => {
      const st = watchHistory[wk];
      if (st && st.status === 'in_progress' && st.position >= 10 && (st.url || (st.urls && st.urls.length))) {
        contEntries.push({ wk, st });
      }
    });
    contEntries.sort((a, b) => (b.st.updated_at || 0) - (a.st.updated_at || 0));
    if (contEntries.length) {
      contHtml = `<h2 class="section-title">Kaldığın Yerden Devam Et</h2><div class="continue-row">${
        contEntries.slice(0, 8).map((c, ci) => `
          <div class="cont-card" data-ci="${ci}">
            <button class="cont-del" data-ci="${ci}" title="Devam Et'ten Kaldır">✕</button>
            ${c.st.poster ? `<img src="${esc(c.st.poster)}" alt="">` : ''}
            <div style="min-width:0;">
              <div style="font-size:13px;font-weight:600;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;">${esc(c.st.title || 'Devam Et')}</div>
              <div style="font-size:11.5px;color:#fbbf24;margin-top:4px;">⏸ ${fmtTime(c.st.position)}'de kaldı</div>
            </div>
          </div>`).join('')
      }</div>`;
    }
  }

  if (!items || !items.length) {
    root.innerHTML = contHtml + `<h2 class="section-title">${esc(heading)}</h2><p style="color:#94a3b8;">Sonuç bulunamadı.</p>`;
  } else {
    root.innerHTML = contHtml + `<h2 class="section-title">${esc(heading)} (${items.length})</h2><div class="grid">${
      items.map((it, idx) => {
        const st = it.watch_key ? watchHistory[it.watch_key] : null;
        let prog = '';
        if (st && st.status === 'completed') prog = '<div class="card-progress completed">✓ İzlendi</div>';
        else if (st && st.status === 'in_progress' && st.position >= 10) prog = `<div class="card-progress partial">⏸ ${fmtTime(st.position)}'de kaldı</div>`;
        const favOn = isFav(it.title);
        return `
        <div class="card" data-idx="${idx}">
          <button class="fav-btn ${favOn ? 'on' : ''}" data-fidx="${idx}" title="Listeme Ekle/Çıkar">${favOn ? '★' : '☆'}</button>
          <div class="poster-box">
            ${it.poster ? `<img src="${esc(it.poster)}" loading="lazy" alt="">` : ''}
            <span class="badge ${it.kind === 'dizi' ? 'dizi' : ''}">${it.kind === 'dizi' ? 'DİZİ' : 'FİLM'}</span>
          </div>
          <div class="card-body">
            <div class="card-title">${esc(it.title)}</div>
            ${it.meta ? `<div class="card-meta">${esc(it.meta)}</div>` : ''}
            ${prog}
          </div>
        </div>`;
      }).join('')
    }</div>`;
  }
  root.querySelectorAll('.cont-del').forEach(b => {
    b.onclick = async (e) => {
      e.stopPropagation();
      const wk = contEntries[Number(b.dataset.ci)].wk;
      const res = await callSwift('deleteWatch', { watchKey: wk });
      if (res && res.history) {
        watchHistory = res.history;
        renderCatalog(currentItems, currentHeading, showContinueRow);
      }
    };
  });
  root.querySelectorAll('.cont-card').forEach(el => {
    el.onclick = () => {
      const c = contEntries[Number(el.dataset.ci)].st;
      playUrls((c.urls && c.urls.length) ? c.urls : [c.url], c.title || 'Devam Et', null, c, false);
    };
  });
  root.querySelectorAll('.fav-btn').forEach(b => { b.onclick = (e) => onToggleFav(items[Number(b.dataset.fidx)], e); });
  root.querySelectorAll('.card').forEach(el => { el.onclick = () => openItem(items[Number(el.dataset.idx)]); });
}

async function openItem(it) {
  const urls = (it.urls && it.urls.length) ? it.urls : [it.url];
  if (it.kind === 'dizi') {
    setStatus(`"${it.title}" bölümleri yükleniyor...`, '');
    const data = await callSwift('series', { urls });
    if (!data || !data.ok) { setStatus((data && data.message) || 'Bölümler alınamadı.', 'err'); return; }
    currentSeries = data;
    const keys = Object.keys(data.seasons || {}).sort((a,b) => Number(a) - Number(b));
    currentSeason = keys[0] || null;
    renderSeries();
    setStatus(`${data.title} — İzlemek istediğin bölüme tıkla.`, '');
  } else {
    playUrls(urls, it.title, null, it, false);
  }
}

function renderSeries() {
  const s = currentSeries;
  const keys = Object.keys(s.seasons || {}).sort((a,b) => Number(a) - Number(b));
  const eps = (currentSeason && s.seasons[currentSeason]) || [];
  const favOn = isFav(s.title);
  root.innerHTML = `
    <div style="margin-bottom:12px; display:flex; gap:8px; align-items:center;">
      <button id="btnBackHome">◀ Listeye Dön</button>
      <button id="btnSeriesFav">${favOn ? '★ Listemde' : '☆ Listeme Ekle'}</button>
    </div>
    <div class="detail-head">
      ${s.poster ? `<img src="${esc(s.poster)}" alt="">` : ''}
      <div><h2 style="margin:0 0 8px;">${esc(s.title)}</h2><div style="color:#94a3b8; font-size:13px;">${keys.length} Sezon</div></div>
    </div>
    <div class="seasons">${keys.map(k => `<button class="season-btn ${k === currentSeason ? 'active' : ''}" data-s="${k}">${k}. Sezon</button>`).join('')}</div>
    <div class="ep-grid">${
      eps.map((ep, i) => {
        const st = ep.watch_key ? watchHistory[ep.watch_key] : null;
        let cls = 'ep-btn', sub = ep.date ? `<span class="ep-sub" style="color:#94a3b8;">${esc(ep.date)}</span>` : '';
        if (st && st.status === 'completed') { cls += ' completed'; sub = `<span class="ep-sub">✓ İzlendi${ep.date ? ' · ' + esc(ep.date) : ''}</span>`; }
        else if (st && st.status === 'in_progress' && st.position >= 10) { cls += ' partial'; sub = `<span class="ep-sub">⏸ ${fmtTime(st.position)}'de kaldı${ep.date ? ' · ' + esc(ep.date) : ''}</span>`; }
        return `<button class="${cls}" data-ei="${i}"><span>▶ ${esc(ep.title)}</span>${sub}</button>`;
      }).join('')
    }</div>`;
  document.getElementById('btnBackHome').onclick = loadHome;
  document.getElementById('btnSeriesFav').onclick = () => onToggleFav({ title: s.title, url: s.url, kind: 'dizi', poster: s.poster });
  root.querySelectorAll('.season-btn').forEach(b => { b.onclick = () => { currentSeason = b.dataset.s; renderSeries(); }; });
  root.querySelectorAll('.ep-btn').forEach(b => {
    b.onclick = () => {
      const idx = Number(b.dataset.ei);
      const ep = eps[idx];
      const epUrls = (ep.urls && ep.urls.length) ? ep.urls : [ep.url];
      const meta = { title: `${s.title} - ${currentSeason}. Sezon ${ep.title}`, url: epUrls[0], urls: epUrls, kind: 'dizi', poster: s.poster, watch_key: ep.watch_key };
      const hasNext = idx + 1 < eps.length;
      window.__filmIzlePlayNext = hasNext ? () => {
        const btns = root.querySelectorAll('.ep-btn');
        if (btns[idx + 1]) btns[idx + 1].click();
      } : null;
      playUrls(epUrls, meta.title, b, meta, hasNext);
    };
  });
}

async function playUrls(urls, label, btnEl, meta, hasNext) {
  if (urls.length > 1) {
    if (btnEl) btnEl.disabled = true;
    setStatus(`"${label}" için ${urls.length} sitede gerçek çözünürlük ve bitrate ölçülüyor...`, '');
    try {
      const pRes = await callSwift('probeSources', { urls });
      if (pRes && pRes.ok && pRes.sources && pRes.sources.length) {
        if (btnEl) btnEl.disabled = false;
        showSourcePicker(pRes.sources, label, btnEl, meta, hasNext);
        return;
      }
    } catch (_) {}
  }
  await launchDirect(urls, label, btnEl, meta, hasNext);
}

function showSourcePicker(sources, label, btnEl, meta, hasNext) {
  const modal = document.getElementById('srcModal');
  const body = document.getElementById('srcModalBody');
  document.getElementById('srcModalTitle').textContent = `${label} — Kaynak Seç`;
  body.innerHTML = sources.map((s, i) => {
    const mbps = s.bitrate_kbps > 0 ? ` • ${(s.bitrate_kbps / 1000).toFixed(1)} Mbps` : '';
    const subTxt = s.subtitles > 0 ? ` • ${s.subtitles} altyazı` : '';
    const info = s.healthy ? `${s.resolution}${mbps}${subTxt}` : (s.error || 'Erişilemiyor');
    const tag = (i === 0 && s.healthy) ? '<span style="color:#34d399;font-size:11px;margin-left:6px;">★ En Kaliteli</span>' : '';
    const needsVerify = !s.healthy && /dizipal/i.test(s.source || s.url || '');
    const btnTxt = needsVerify ? '🔐 Doğrula' : '▶ Aç';
    return `<div class="src-row ${s.healthy ? '' : 'bad'}" data-si="${i}">
      <div>
        <div style="font-size:13px;font-weight:700;">${esc(s.source)}${tag}</div>
        <div style="font-size:11.5px;color:#94a3b8;margin-top:3px;">${esc(info)}</div>
      </div>
      <button class="${i === 0 && s.healthy ? 'primary' : ''}" style="padding:6px 12px;">${btnTxt}</button>
    </div>`;
  }).join('');
  modal.classList.add('open');
  setStatus('Kalite sıralaması hazır — İstediğin kaynağı seç.', '');
  body.querySelectorAll('.src-row').forEach(row => {
    row.onclick = () => {
      const picked = sources[Number(row.dataset.si)];
      modal.classList.remove('open');
      if (!picked.healthy && /dizipal/i.test(picked.source || picked.url || '') && picked.url) {
        location.href = picked.url;
        return;
      }
      launchDirect([picked.url], label, btnEl, meta, hasNext, picked);
    };
  });
  document.getElementById('srcModalClose').onclick = () => {
    modal.classList.remove('open');
    setStatus('Hazır — Bir dizi veya film seç.', '');
  };
}

async function launchDirect(urls, label, btnEl, meta, hasNext, preProbed) {
  if (btnEl) btnEl.disabled = true;
  setStatus(`"${label}" için akış hazırlanıyor...`, '');
  try {
    const res = await callSwift('play', { urls, meta: meta || null, hasNext: !!hasNext, preProbed: preProbed || null });
    setStatus((res && res.message) || 'Hata.', (res && res.ok) ? 'ok' : 'err');
  } finally {
    if (btnEl) btnEl.disabled = false;
  }
}

async function loadHome() {
  setStatus('Vitrin yükleniyor...', '');
  await refreshWatchHistory();
  const res = await callSwift('home');
  if (!res || !res.ok) { setStatus((res && res.message) || 'Vitrin yüklenemedi.', 'err'); return; }
  renderCatalog(res.items, 'Öne Çıkan Dizi ve Filmler', true);
  setStatus('Hazır — Bir dizi veya film seç.', '');
}

async function loadFavorites() {
  await refreshWatchHistory();
  renderCatalog(favorites, 'Takip Listem', false);
  setStatus(`${favorites.length} favori listelendi.`, '');
}

async function doSearch() {
  const q = qInput.value.trim();
  if (!q) { loadHome(); return; }
  setStatus(`"${q}" aranıyor...`, '');
  await refreshWatchHistory();
  const res = await callSwift('search', { query: q });
  if (!res || !res.ok) { setStatus((res && res.message) || 'Arama hatası.', 'err'); return; }
  renderCatalog(res.items, `"${q}" Arama Sonuçları`, false);
  setStatus(`${res.items.length} sonuç bulundu.`, '');
}

document.getElementById('btnSearch').onclick = doSearch;
document.getElementById('btnShowcase').onclick = loadHome;
document.getElementById('btnListem').onclick = loadFavorites;
document.getElementById('btnListem').onclick = loadFavorites;
document.getElementById('btnSync').onclick = async () => {
  const modal = document.getElementById('srcModal');
  const body = document.getElementById('srcModalBody');
  document.getElementById('srcModalTitle').textContent = 'Mac <-> Windows Eşitleme (Sync)';
  let curKey = '';
  try {
    const st = await callSwift('syncStatus');
    curKey = (st && st.sync_key) || '';
  } catch (_) {}
  body.innerHTML = `
    <div style="font-size:12.5px;color:#cbd5e1;margin-bottom:10px;line-height:1.5;">
      İki cihazda da <b>aynı gizli kodu</b> gir (örneğin <code>benim-sinema-2026</code>).<br>
      Cihazlardan biri kapalıyken bile kaldığın en ileri yer otomatik eşitlenir.
    </div>
    <div style="display:flex;gap:8px;margin-bottom:8px;">
      <input id="syncKeyInput" type="text" value="${esc(curKey)}" placeholder="Gizli sync kodunu yaz..." style="flex:1;padding:8px 10px;border-radius:8px;border:1px solid #334155;background:#0f172a;color:#f8fafc;outline:none;" />
      <button id="btnSaveSync" class="primary" style="padding:8px 14px;">Kaydet & Eşitle</button>
    </div>
    <div id="syncModalMsg" style="font-size:12px;color:#94a3b8;"></div>
  `;
  modal.classList.add('open');
  document.getElementById('srcModalClose').onclick = () => {
    modal.classList.remove('open');
    setStatus('Hazır — Bir dizi veya film seç.', '');
  };
  document.getElementById('btnSaveSync').onclick = async () => {
    const val = (document.getElementById('syncKeyInput').value || '').trim();
    const msgEl = document.getElementById('syncModalMsg');
    if (!val) { msgEl.style.color = '#fb7185'; msgEl.textContent = 'Lütfen bir kod gir.'; return; }
    msgEl.style.color = '#cbd5e1';
    msgEl.textContent = 'Eşitleniyor...';
    const r = await callSwift('configureSync', { key: val });
    if (r && r.ok) {
      if (r.history) watchHistory = r.history;
      msgEl.style.color = '#34d399';
      msgEl.textContent = 'Sync aktif ve eşitlendi!';
      if (currentSeries) renderSeries();
      else if (currentItems) renderCatalog(currentItems, currentHeading, showContinueRow);
    } else {
      msgEl.style.color = '#fb7185';
      msgEl.textContent = (r && r.message) || 'Sync hatası.';
    }
  };
};
document.getElementById('btnHome').onclick = loadHome;
qInput.addEventListener('keydown', e => { if (e.key === 'Enter') doSearch(); });
document.addEventListener('keydown', e => {
  if ((e.key === '/' && document.activeElement !== qInput) || ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === 'f')) {
    e.preventDefault(); qInput.focus(); qInput.select();
  } else if (e.key === 'Escape' && currentSeries) {
    loadHome();
  }
});
setInterval(async () => {
  const prev = JSON.stringify(watchHistory);
  await refreshWatchHistory();
  if (JSON.stringify(watchHistory) !== prev) {
    if (currentSeries) renderSeries();
    else if (currentItems) renderCatalog(currentItems, currentHeading, showContinueRow);
  }
}, 4000);

loadHome();
</script>
</body>
</html>
"""

final class BrowserViewController: NSViewController, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
    var onPlayStream: ((MovieStreamResult, Bool, [String: Any]?) -> Void)?

    private let proxy: LocalProxyServer
    private let diziFinder = DiziDomainFinder()
    private let ddiziFinder = DDiziBoxDomainFinder()
    private let dizipalFinder = DizipalDomainFinder()
    private let dizipalOrjFinder = DizipalOrjDomainFinder()
    private let catalog = CatalogService()
    private var webView: WKWebView!
    private var libButton: NSButton!
    private var backButton: NSButton!
    private var forwardButton: NSButton!
    private var reloadButton: NSButton!
    private var sitesPopup: NSPopUpButton!
    private var playButton: NSButton!
    private var statusLabel: NSTextField!

    init(proxy: LocalProxyServer) {
        self.proxy = proxy
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 1180, height: 760))
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        try? kStandaloneMacHTML.write(to: proxy.rootDir.appendingPathComponent("app.html"), atomically: true, encoding: .utf8)
        setupUI()
        loadURL(proxy.appURL().absoluteString)
    }

    private func setupUI() {
        let toolbar = NSView()
        toolbar.translatesAutoresizingMaskIntoConstraints = false
        toolbar.wantsLayer = true
        toolbar.layer?.backgroundColor = NSColor(calibratedRed: 0.06, green: 0.07, blue: 0.11, alpha: 1.0).cgColor

        libButton = makeButton("Kütüphane", action: #selector(openLibrary))
        backButton = makeButton("◀", action: #selector(goBack))
        forwardButton = makeButton("▶", action: #selector(goForward))
        reloadButton = makeButton("⟳", action: #selector(reloadPage))

        sitesPopup = NSPopUpButton(frame: .zero, pullsDown: true)
        sitesPopup.translatesAutoresizingMaskIntoConstraints = false
        sitesPopup.addItems(withTitles: [
            "Siteler",
            "HDFilmKedisi",
            "Dizi.life",
            "DiziPAL",
            "DiziPAL Orj",
            "DiziBOX",
            "DDiziBOX"
        ])
        sitesPopup.target = self
        sitesPopup.action = #selector(openSiteFromPopup(_:))

        statusLabel = NSTextField(labelWithString: "Max 2K sabit kalite — Bir film veya bölüm seç.")
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = NSFont.systemFont(ofSize: 12)
        statusLabel.textColor = NSColor(white: 0.78, alpha: 1.0)
        statusLabel.lineBreakMode = .byTruncatingTail

        playButton = NSButton(title: "▶ İzle", target: self, action: #selector(openCustomPlayer))
        playButton.translatesAutoresizingMaskIntoConstraints = false
        playButton.isBordered = false
        playButton.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        if #available(macOS 10.14, *) {
            playButton.contentTintColor = .white
        }
        playButton.wantsLayer = true
        playButton.layer?.backgroundColor = NSColor(calibratedRed: 0.88, green: 0.11, blue: 0.28, alpha: 1.0).cgColor
        playButton.layer?.cornerRadius = 6

        let config = WKWebViewConfiguration()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        let ucc = WKUserContentController()
        ucc.add(self, name: "filmizle")
        ucc.addUserScript(WKUserScript(source: kMacPopupBlockJS, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        config.userContentController = ucc

        webView = WKWebView(frame: .zero, configuration: config)
        webView.translatesAutoresizingMaskIntoConstraints = false
        webView.customUserAgent = kUserAgent
        webView.navigationDelegate = self
        webView.uiDelegate = self

        if #available(macOS 10.15, *) {
            WKContentRuleListStore.default().compileContentRuleList(
                forIdentifier: "FilmIzleAdBlock",
                encodedContentRuleList: kMacContentRulesJSON
            ) { [weak self] list, _ in
                if let ruleList = list {
                    DispatchQueue.main.async {
                        self?.webView.configuration.userContentController.add(ruleList)
                    }
                }
            }
        }

        view.addSubview(toolbar)
        view.addSubview(webView)

        if !WatchHistoryStore.shared.getSyncKey().isEmpty {
            DispatchQueue.global(qos: .utility).async {
                _ = WatchHistoryStore.shared.syncPullAndMerge()
                WatchHistoryStore.shared.syncPushAsync(force: true)
            }
        }

        toolbar.addSubview(libButton)
        toolbar.addSubview(backButton)
        toolbar.addSubview(forwardButton)
        toolbar.addSubview(reloadButton)
        toolbar.addSubview(sitesPopup)
        toolbar.addSubview(statusLabel)
        toolbar.addSubview(playButton)

        NSLayoutConstraint.activate([
            toolbar.topAnchor.constraint(equalTo: view.topAnchor),
            toolbar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            toolbar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            toolbar.heightAnchor.constraint(equalToConstant: 46),

            libButton.leadingAnchor.constraint(equalTo: toolbar.leadingAnchor, constant: 10),
            libButton.centerYAnchor.constraint(equalTo: toolbar.centerYAnchor),

            backButton.leadingAnchor.constraint(equalTo: libButton.trailingAnchor, constant: 4),
            backButton.centerYAnchor.constraint(equalTo: toolbar.centerYAnchor),
            backButton.widthAnchor.constraint(equalToConstant: 30),

            forwardButton.leadingAnchor.constraint(equalTo: backButton.trailingAnchor, constant: 3),
            forwardButton.centerYAnchor.constraint(equalTo: toolbar.centerYAnchor),
            forwardButton.widthAnchor.constraint(equalToConstant: 30),

            reloadButton.leadingAnchor.constraint(equalTo: forwardButton.trailingAnchor, constant: 3),
            reloadButton.centerYAnchor.constraint(equalTo: toolbar.centerYAnchor),
            reloadButton.widthAnchor.constraint(equalToConstant: 30),

            sitesPopup.leadingAnchor.constraint(equalTo: reloadButton.trailingAnchor, constant: 6),
            sitesPopup.centerYAnchor.constraint(equalTo: toolbar.centerYAnchor),

            statusLabel.leadingAnchor.constraint(equalTo: sitesPopup.trailingAnchor, constant: 10),
            statusLabel.centerYAnchor.constraint(equalTo: toolbar.centerYAnchor),
            statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: playButton.leadingAnchor, constant: -10),

            playButton.trailingAnchor.constraint(equalTo: toolbar.trailingAnchor, constant: -12),
            playButton.centerYAnchor.constraint(equalTo: toolbar.centerYAnchor),
            playButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 86),
            playButton.heightAnchor.constraint(equalToConstant: 30),

            webView.topAnchor.constraint(equalTo: toolbar.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    private func makeButton(_ title: String, action: Selector) -> NSButton {
        let btn = NSButton(title: title, target: self, action: action)
        btn.translatesAutoresizingMaskIntoConstraints = false
        btn.bezelStyle = .rounded
        btn.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        return btn
    }

    private func loadURL(_ str: String) {
        guard let url = URL(string: str) else { return }
        webView.load(URLRequest(url: url))
    }

    @objc private func openLibrary() {
        setStatus("Kütüphane açılıyor...")
        loadURL(proxy.appURL().absoluteString)
    }

    @objc private func goBack() { if webView.canGoBack { webView.goBack() } }
    @objc private func goForward() { if webView.canGoForward { webView.goForward() } }
    @objc private func reloadPage() { webView.reload() }

    @objc private func openSiteFromPopup(_ sender: NSPopUpButton) {
        let idx = sender.indexOfSelectedItem
        sender.selectItem(at: 0)
        switch idx {
        case 1: openHDFilmKedisi()
        case 2: openDiziLife()
        case 3: openDiziPAL()
        case 4: openDiziPALOrj()
        case 5: openDiziBOX()
        case 6: openDDiziBOX()
        default: break
        }
    }

    @objc private func openHDFilmKedisi() {
        setStatus("HDFilmKedisi açılıyor (max 2K sabit kalite)...")
        loadURL(kHomeURL)
    }

    @objc private func openDiziBOX() {
        setStatus("DiziBOX açılıyor (reklam engelli)...")
        loadURL("https://www.dizibox.live/")
    }

    @objc private func openDDiziBOX() {
        sitesPopup.isEnabled = false
        setStatus("Güncel DDiziBOX adresi otomatik aranıyor...")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            let target = self.ddiziFinder.resolveLatestURL()
            DispatchQueue.main.async {
                self.sitesPopup.isEnabled = true
                self.setStatus("Açılıyor: \(target) (pop-up engelli)")
                self.loadURL(target)
            }
        }
    }

    @objc private func openDiziPAL() {
        sitesPopup.isEnabled = false
        setStatus("Güncel dizipal adresi otomatik aranıyor...")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            let target = self.dizipalFinder.resolveLatestURL()
            DispatchQueue.main.async {
                self.sitesPopup.isEnabled = true
                self.setStatus("Açılıyor: \(target) (pop-up engelli)")
                self.loadURL(target)
            }
        }
    }

    @objc private func openDiziPALOrj() {
        sitesPopup.isEnabled = false
        setStatus("Güncel dizipalorjinal adresi otomatik aranıyor...")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            let target = self.dizipalOrjFinder.resolveLatestURL()
            DispatchQueue.main.async {
                self.sitesPopup.isEnabled = true
                self.setStatus("Açılıyor: \(target) (pop-up engelli)")
                self.loadURL(target)
            }
        }
    }

    @objc private func openDiziLife() {
        sitesPopup.isEnabled = false
        setStatus("Güncel diziXX.life adresi otomatik aranıyor...")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            let target = self.diziFinder.resolveLatestURL()
            DispatchQueue.main.async {
                self.sitesPopup.isEnabled = true
                self.setStatus("Açılıyor: \(target) (pop-up engelli)")
                self.loadURL(target)
            }
        }
    }

    private func sendJSResult(id: String, object: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: object),
              let json = String(data: data, encoding: .utf8) else { return }
        DispatchQueue.main.async {
            self.webView.evaluateJavaScript("window.__filmIzleCallback('\(id)', \(json));", completionHandler: nil)
        }
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "filmizle",
              let body = message.body as? [String: Any],
              let id = body["id"] as? String,
              let action = body["action"] as? String else { return }
        let payload = (body["payload"] as? [String: Any]) ?? [:]

        switch action {
        case "watchState":
            DispatchQueue.global(qos: .utility).async { [weak self] in
                WatchHistoryStore.shared.syncPullIfNeeded(minInterval: 20.0)
                self?.sendJSResult(id: id, object: ["ok": true, "history": WatchHistoryStore.shared.allHistory()])
            }
        case "deleteWatch":
            let wk = (payload["watchKey"] as? String) ?? ""
            let hist = WatchHistoryStore.shared.dismissProgress(key: wk)
            sendJSResult(id: id, object: ["ok": true, "history": hist])
        case "syncStatus":
            sendJSResult(id: id, object: ["ok": true, "sync_key": WatchHistoryStore.shared.getSyncKey()])
        case "configureSync":
            let sk = (payload["key"] as? String) ?? ""
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let clean = WatchHistoryStore.shared.setSyncKey(sk)
                if clean.isEmpty {
                    self?.sendJSResult(id: id, object: ["ok": false, "message": "Sync kodu boş olamaz."])
                    return
                }
                var res = WatchHistoryStore.shared.syncPullAndMerge()
                WatchHistoryStore.shared.syncPushAsync(force: true)
                res["sync_key"] = clean
                self?.sendJSResult(id: id, object: res)
            }
        case "favorites":
            sendJSResult(id: id, object: ["ok": true, "items": WatchHistoryStore.shared.allFavorites()])
        case "toggleFav":
            let item = (payload["item"] as? [String: Any]) ?? [:]
            let updated = WatchHistoryStore.shared.toggleFavorite(item: item)
            sendJSResult(id: id, object: ["ok": true, "items": updated])
        case "home":
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
                guard let self = self else { return }
                DispatchQueue.global(qos: .userInitiated).async {
                    let items = self.catalog.getHomeCatalog(cookies: cookies)
                    self.sendJSResult(id: id, object: ["ok": true, "items": items])
                }
            }
        case "search":
            let q = (payload["query"] as? String) ?? ""
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
                guard let self = self else { return }
                DispatchQueue.global(qos: .userInitiated).async {
                    let items = self.catalog.searchCatalog(query: q, cookies: cookies)
                    self.sendJSResult(id: id, object: ["ok": true, "items": items])
                }
            }
        case "series":
            let urls = (payload["urls"] as? [String]) ?? []
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
                guard let self = self else { return }
                DispatchQueue.global(qos: .userInitiated).async {
                    let detail = self.catalog.getSeriesEpisodes(urls: urls, cookies: cookies)
                    self.sendJSResult(id: id, object: detail)
                }
            }
        case "probeSources":
            let urls = (payload["urls"] as? [String]) ?? []
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
                guard let self = self else { return }
                DispatchQueue.global(qos: .userInitiated).async {
                    let extractor = StreamExtractor(cookies: cookies)
                    let sources = extractor.listStreamSources(urls: urls, proxy: self.proxy)
                    self.sendJSResult(id: id, object: ["ok": true, "sources": sources])
                }
            }
        case "play":
            let urls = (payload["urls"] as? [String]) ?? []
            let meta = payload["meta"] as? [String: Any]
            let hasNext = (payload["hasNext"] as? Bool) ?? false
            let pre = payload["preProbed"] as? [String: Any]
            if let sid = pre?["session_id"] as? String, !sid.isEmpty,
               let mStr = pre?["master_url"] as? String, let mURL = URL(string: mStr) {
                let mFile = self.proxy.rootDir.appendingPathComponent(sid, isDirectory: true).appendingPathComponent("master.m3u8")
                if FileManager.default.fileExists(atPath: mFile.path) {
                    let resTitle = (pre?["title"] as? String) ?? "Video"
                    let resLabel = (pre?["resolution"] as? String) ?? "Oto"
                    let srcLabel = (pre?["source"] as? String) ?? "Kaynak"
                    let aCnt = (pre?["audio_count"] as? Int) ?? 0
                    let sCnt = (pre?["subtitles"] as? Int) ?? 0
                    let givenWK = (meta?["watch_key"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let wk = givenWK.isEmpty ? WatchHistoryStore.shared.makeWatchKey(urls: urls, title: resTitle) : givenWK
                    let result = MovieStreamResult(
                        sessionID: sid,
                        title: resTitle,
                        resolutionLabel: resLabel,
                        sourceLabel: srcLabel,
                        masterURL: mURL,
                        audioCount: aCnt,
                        subtitleCount: sCnt,
                        watchKey: wk,
                        resumeSeconds: WatchHistoryStore.shared.getResumeSeconds(key: wk),
                        comparedCount: 1
                    )
                    self.proxy.cleanupOld(keeping: sid)
                    self.setStatus("Oynatılıyor: \(result.title) (\(result.resolutionLabel) • \(result.sourceLabel))")
                    self.sendJSResult(id: id, object: ["ok": true, "message": "Oynatıcı açıldı: \(result.title) — Gerçek: \(result.resolutionLabel) (\(result.sourceLabel))"])
                    self.onPlayStream?(result, hasNext, meta)
                    return
                }
            }
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
                guard let self = self else { return }
                DispatchQueue.global(qos: .userInitiated).async {
                    do {
                        let extractor = StreamExtractor(cookies: cookies)
                        var result = try extractor.extractBestMovie(urls: urls, proxy: self.proxy)
                        if let givenWK = (meta?["watch_key"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !givenWK.isEmpty, givenWK != result.watchKey {
                            result = MovieStreamResult(
                                sessionID: result.sessionID,
                                title: result.title,
                                resolutionLabel: result.resolutionLabel,
                                sourceLabel: result.sourceLabel,
                                masterURL: result.masterURL,
                                audioCount: result.audioCount,
                                subtitleCount: result.subtitleCount,
                                watchKey: givenWK,
                                resumeSeconds: WatchHistoryStore.shared.getResumeSeconds(key: givenWK),
                                comparedCount: result.comparedCount
                            )
                        }
                        self.proxy.cleanupOld(keeping: result.sessionID)
                        let cmpNote = result.comparedCount > 1 ? ", \(result.comparedCount) kaynak karşılaştırıldı" : ""
                        DispatchQueue.main.async {
                            self.setStatus("Oynatılıyor: \(result.title) (\(result.resolutionLabel) • \(result.sourceLabel)\(cmpNote))")
                            self.sendJSResult(id: id, object: ["ok": true, "message": "Oynatıcı açıldı: \(result.title) — Gerçek: \(result.resolutionLabel) (\(result.sourceLabel)\(cmpNote))"])
                            self.onPlayStream?(result, hasNext, meta)
                        }
                    } catch let err as ExtractionError {
                        self.sendJSResult(id: id, object: ["ok": false, "message": err.message])
                    } catch {
                        self.sendJSResult(id: id, object: ["ok": false, "message": "Hata: \(error.localizedDescription)"])
                    }
                }
            }
        default:
            sendJSResult(id: id, object: ["ok": false, "message": "Bilinmeyen istek."])
        }
    }

    // Block popup ad tabs & non-allowlisted main-frame redirects
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        return nil
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        if navigationAction.targetFrame?.isMainFrame == true,
           let host = navigationAction.request.url?.host?.lowercased() {
            let allowed = host == "127.0.0.1" || host == "localhost"
                || host.hasSuffix("hdfilmkedisi.com")
                || firstRegexMatch("(?:^|\\.)dizi\\d*\\.life$", in: host, group: 0) != nil
                || firstRegexMatch("(?:^|\\.)dizipal\\d*\\.com$", in: host, group: 0) != nil
                || firstRegexMatch("(?:^|\\.)dizipalorjinal\\d*\\.com$", in: host, group: 0) != nil
                || host.hasSuffix("dizibox.live")
                || firstRegexMatch("(?:^|\\.)ddizibox\\.(?:live|icu|com|net|org|tv)$", in: host, group: 0) != nil
            if !allowed {
                decisionHandler(.cancel)
                return
            }
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        backButton.isEnabled = webView.canGoBack
        forwardButton.isEnabled = webView.canGoForward
    }

    private func setStatus(_ text: String, isError: Bool = false) {
        DispatchQueue.main.async {
            self.statusLabel.stringValue = text
            self.statusLabel.textColor = isError
                ? NSColor(calibratedRed: 1.0, green: 0.45, blue: 0.5, alpha: 1.0)
                : NSColor(white: 0.82, alpha: 1.0)
        }
    }

    @objc private func openCustomPlayer() {
        guard let pageURL = webView.url?.absoluteString, !pageURL.isEmpty else {
            setStatus("Geçerli bir sayfa açık değil.", isError: true)
            return
        }

        playButton.isEnabled = false
        setStatus("Akış hazırlanıyor (max 2K sabit kalite)...")

        webView.evaluateJavaScript("document.querySelectorAll('video').forEach(v => { try { v.pause(); } catch(e) {} });", completionHandler: nil)

        webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] allCookies in
            guard let self = self else { return }
            let hfkCookies = allCookies.filter { $0.domain.contains("hdfilmkedisi") }

            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let extractor = StreamExtractor(cookies: hfkCookies)
                    let result = try extractor.extractBestMovie(urls: [pageURL], proxy: self.proxy)
                    self.proxy.cleanupOld(keeping: result.sessionID)
                    DispatchQueue.main.async {
                        self.playButton.isEnabled = true
                        self.setStatus("Oynatılıyor: \(result.title) (\(result.resolutionLabel) • \(result.sourceLabel))")
                        self.onPlayStream?(result, false, nil)
                    }
                } catch let err as ExtractionError {
                    DispatchQueue.main.async {
                        self.playButton.isEnabled = true
                        self.setStatus(err.message, isError: true)
                    }
                } catch {
                    DispatchQueue.main.async {
                        self.playButton.isEnabled = true
                        self.setStatus("Hata: \(error.localizedDescription)", isError: true)
                    }
                }
            }
        }
    }
    func triggerNextEpisode() {
        webView.evaluateJavaScript("if (window.__filmIzlePlayNext) { window.__filmIzlePlayNext(); }", completionHandler: nil)
    }
    func notifyPlayerClosed() {
        setStatus("Oynatıcı kapatıldı — Kaldığın dakika kaydedildi.")
        webView.evaluateJavaScript(
            "if (typeof setStatus === 'function') { setStatus('Oynatıcı kapatıldı — Kaldığın dakika kaydedildi.', ''); } " +
            "if (typeof refreshWatchHistory === 'function') { refreshWatchHistory().then(() => { if (currentSeries) renderSeries(); else if (currentItems) renderCatalog(currentItems, currentHeading, showContinueRow); }); }",
            completionHandler: nil
        )
    }
}

// MARK: - LAN Update Receiver (receives FilmIzleMac.zip from Windows over local Wi-Fi)

final class LANUpdateReceiver {
    private let udpPort: UInt16 = 45678
    private let tcpPort: UInt16 = 45679
    private var udpFD: Int32 = -1
    private var tcpFD: Int32 = -1
    private var running = false
    private let queue = DispatchQueue(label: "com.local.filmizle.lanupdate", qos: .utility, attributes: .concurrent)

    func start() {
        if running { return }
        running = true
        queue.async { [weak self] in self?.runUDP() }
        queue.async { [weak self] in self?.runTCP() }
    }

    func stop() {
        running = false
        if udpFD >= 0 { Darwin.close(udpFD); udpFD = -1 }
        if tcpFD >= 0 { Darwin.close(tcpFD); tcpFD = -1 }
    }

    private func runUDP() {
        let fd = Darwin.socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &yes, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = udpPort.bigEndian
        addr.sin_addr = in_addr(s_addr: INADDR_ANY.bigEndian)

        let bound = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0 else { Darwin.close(fd); return }
        udpFD = fd

        var buf = [UInt8](repeating: 0, count: 512)
        while running {
            var src = sockaddr_in()
            var srcLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &src) { ptr -> ssize_t in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.recvfrom(fd, &buf, buf.count, 0, $0, &srcLen) }
            }
            if n <= 0 { if !running { break }; continue }
            let msg = String(bytes: buf[0..<n], encoding: .utf8) ?? ""
            if msg.contains("FILMIZLE_DISCOVER") {
                let reply = Array("FILMIZLE_MAC:\(tcpPort)".utf8)
                _ = withUnsafePointer(to: &src) { ptr -> ssize_t in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        Darwin.sendto(fd, reply, reply.count, 0, $0, srcLen)
                    }
                }
            }
        }
    }

    private func runTCP() {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = tcpPort.bigEndian
        addr.sin_addr = in_addr(s_addr: INADDR_ANY.bigEndian)

        let bound = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0, Darwin.listen(fd, 8) == 0 else { Darwin.close(fd); return }
        tcpFD = fd

        while running {
            var cAddr = sockaddr_in()
            var cLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let cfd = withUnsafeMutablePointer(to: &cAddr) { ptr -> Int32 in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.accept(fd, $0, &cLen) }
            }
            if cfd < 0 { if !running { break }; continue }
            var one: Int32 = 1
            setsockopt(cfd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            queue.async { [weak self] in self?.handleClient(fd: cfd) }
        }
    }

    private func handleClient(fd: Int32) {
        defer { Darwin.close(fd) }
        var raw = Data()
        var buf = [UInt8](repeating: 0, count: 16384)
        let sep = Data([13, 10, 13, 10])
        var sepRange: Range<Data.Index>? = nil

        while raw.count < 65536 {
            let n = Darwin.read(fd, &buf, buf.count)
            if n <= 0 { break }
            raw.append(buf, count: n)
            if let r = raw.range(of: sep) { sepRange = r; break }
        }
        guard let sr = sepRange,
              let headStr = String(data: raw.subdata(in: 0..<sr.lowerBound), encoding: .utf8) else { return }
        let lines = headStr.components(separatedBy: "\r\n")
        let reqLine = lines.first ?? ""
        if !reqLine.hasPrefix("POST /update") {
            let resp = "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            _ = resp.withCString { Darwin.write(fd, $0, strlen($0)) }
            return
        }
        var contentLen = 0
        for ln in lines.dropFirst() {
            if ln.lowercased().hasPrefix("content-length:") {
                contentLen = Int(ln.dropFirst(15).trimmingCharacters(in: .whitespaces)) ?? 0
            }
        }
        guard contentLen > 100, contentLen < 20_000_000 else {
            let resp = "HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            _ = resp.withCString { Darwin.write(fd, $0, strlen($0)) }
            return
        }

        var body = Data(raw.subdata(in: sr.upperBound..<raw.count))
        while body.count < contentLen {
            let n = Darwin.read(fd, &buf, min(buf.count, contentLen - body.count))
            if n <= 0 { break }
            body.append(buf, count: n)
        }
        guard body.count == contentLen, body.prefix(2) == Data([0x50, 0x4B]) else {
            let resp = "HTTP/1.1 400 Invalid Zip\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            _ = resp.withCString { Darwin.write(fd, $0, strlen($0)) }
            return
        }

        let tmpZip = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("FilmIzleMac_lan_update.zip")
        let tmpDir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("FilmIzleMac_lan_src")
        do {
            try? FileManager.default.removeItem(at: tmpDir)
            try body.write(to: tmpZip)
            let okMsg = "{\"ok\":true,\"message\":\"Guncelleme alindi, kuruluyor...\"}"
            let resp = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(okMsg.utf8.count)\r\nConnection: close\r\n\r\n\(okMsg)"
            _ = resp.withCString { Darwin.write(fd, $0, strlen($0)) }

            DispatchQueue.global(qos: .userInitiated).async {
                let unzipProc = Process()
                unzipProc.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
                unzipProc.arguments = ["-o", "-q", tmpZip.path, "-d", tmpDir.path]
                try? unzipProc.run()
                unzipProc.waitUntilExit()

                let scriptPath = tmpDir.appendingPathComponent("FilmIzleMac/kurulum.command").path
                if FileManager.default.fileExists(atPath: scriptPath) {
                    let buildProc = Process()
                    buildProc.executableURL = URL(fileURLWithPath: "/bin/bash")
                    buildProc.arguments = [scriptPath]
                    try? buildProc.run()
                    buildProc.waitUntilExit()
                    if buildProc.terminationStatus == 0 {
                        let relaunch = Process()
                        relaunch.executableURL = URL(fileURLWithPath: "/bin/sh")
                        relaunch.arguments = ["-c", "sleep 1.5 && open -n \"$HOME/Desktop/FilmIzle.app\""]
                        try? relaunch.run()
                    }
                    DispatchQueue.main.async {
                        NSApp.terminate(nil)
                    }
                }
            }
        } catch {
            let resp = "HTTP/1.1 500 Error\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            _ = resp.withCString { Darwin.write(fd, $0, strlen($0)) }
        }
    }
}

// MARK: - AppDelegate

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var window: NSWindow!
    private var proxy: LocalProxyServer!
    private var lanReceiver: LANUpdateReceiver!
    private var browserVC: BrowserViewController!
    private var playerVC: CinemaPlayerViewController!

    func applicationDidFinishLaunching(_ notification: Notification) {
        signal(SIGPIPE, SIG_IGN)
        if #available(macOS 10.14, *) {
            NSApp.appearance = NSAppearance(named: .darkAqua)
        }
        setupMenuBar()

        proxy = LocalProxyServer()
        _ = proxy.start()
        lanReceiver = LANUpdateReceiver()
        lanReceiver.start()

        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let w = min(1180, screen.width * 0.88)
        let h = min(760, screen.height * 0.88)
        let rect = NSRect(x: screen.midX - w / 2, y: screen.midY - h / 2, width: w, height: h)

        window = NSWindow(
            contentRect: rect,
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "FilmIzle"
        window.backgroundColor = .black
        window.acceptsMouseMovedEvents = true
        window.collectionBehavior = [.fullScreenPrimary]
        window.delegate = self

        let container = NSView(frame: NSRect(x: 0, y: 0, width: w, height: h))
        container.autoresizingMask = [.width, .height]
        window.contentView = container

        browserVC = BrowserViewController(proxy: proxy)
        playerVC = CinemaPlayerViewController()

        browserVC.onPlayStream = { [weak self] stream, hasNext, meta in
            guard let self = self else { return }
            self.browserVC.view.isHidden = true
            self.playerVC.view.isHidden = false
            self.window.title = "\(stream.title) — \(stream.resolutionLabel) Sabit"
            self.playerVC.setHasNextEpisode(hasNext)
            self.playerVC.play(stream: stream, meta: meta)
        }

        playerVC.onNextEpisode = { [weak self] in
            self?.browserVC.triggerNextEpisode()
        }

        playerVC.onBack = { [weak self] in
            guard let self = self else { return }
            self.playerVC.stopPlayback()
            self.playerVC.view.isHidden = true
            self.browserVC.view.isHidden = false
            self.window.title = "FilmIzle"
            self.browserVC.notifyPlayerClosed()
        }

        for vc in [browserVC!, playerVC!] {
            vc.view.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(vc.view)
            NSLayoutConstraint.activate([
                vc.view.topAnchor.constraint(equalTo: container.topAnchor),
                vc.view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                vc.view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                vc.view.bottomAnchor.constraint(equalTo: container.bottomAnchor)
            ])
        }
        playerVC.view.isHidden = true

        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func setupMenuBar() {
        let mainMenu = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "FilmIzle'yi Kapat", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Düzenle")
        editMenu.addItem(withTitle: "Kes", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Kopyala", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Yapıştır", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Tümünü Seç", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)

        NSApp.mainMenu = mainMenu
    }

    func applicationWillTerminate(_ notification: Notification) {
        playerVC?.stopPlayback()
        proxy?.stop()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return true
    }
}

private func runFilmIzleMacSelfTests() -> Int32 {
    print("=== FilmIzleMac Self-Tests (Proxy Restart, Parallel 200/206 Range, Session Isolation, No-Origin) ===")
    let proxy = LocalProxyServer()
    proxy.allowLoopbackUpstream = true

    // 1. Proxy start -> stop -> ensureRunning restart test
    guard proxy.start(), proxy.isRunning, proxy.port > 0 else {
        print("FAIL [1/4]: Proxy initial start failed")
        return 1
    }
    let firstPort = proxy.port
    proxy.stop()
    Thread.sleep(forTimeInterval: 0.15)
    guard !proxy.isRunning else {
        print("FAIL [1/4]: Proxy still running after stop")
        return 1
    }
    guard proxy.ensureRunning(), proxy.isRunning, proxy.port > 0 else {
        print("FAIL [1/4]: Proxy restart via ensureRunning failed")
        return 1
    }
    print("PASS [1/4]: Proxy restart (port \(firstPort) -> \(proxy.port))")

    // 2. Spin up local mock upstream server to verify Referer/Cookie session isolation, 200/206 Range, image/jpeg->video/mp2t, and NO Origin header
    let upFD = Darwin.socket(AF_INET, SOCK_STREAM, 0)
    guard upFD >= 0 else {
        print("FAIL [2/4]: Could not create mock upstream socket")
        return 1
    }
    var yes: Int32 = 1
    setsockopt(upFD, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
    var addr = sockaddr_in()
    addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_port = in_port_t(0).bigEndian
    addr.sin_addr = in_addr(s_addr: UInt32(0x7f000001).bigEndian)
    let bRes = withUnsafePointer(to: &addr) { ptr -> Int32 in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(upFD, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
    }
    guard bRes == 0, Darwin.listen(upFD, 64) == 0 else {
        Darwin.close(upFD)
        print("FAIL [2/4]: Mock upstream bind/listen failed")
        return 1
    }
    var actual = sockaddr_in()
    var actualLen = socklen_t(MemoryLayout<sockaddr_in>.size)
    _ = withUnsafeMutablePointer(to: &actual) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.getsockname(upFD, $0, &actualLen) }
    }
    let upPort = UInt16(bigEndian: actual.sin_port)
    var upRunning = true
    DispatchQueue.global(qos: .userInitiated).async {
        while upRunning {
            var ca = sockaddr_in()
            var cl = socklen_t(MemoryLayout<sockaddr_in>.size)
            let cfd = withUnsafeMutablePointer(to: &ca) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.accept(upFD, $0, &cl) }
            }
            if cfd < 0 { break }
            DispatchQueue.global(qos: .userInitiated).async {
                defer { Darwin.close(cfd) }
                var buf = [UInt8](repeating: 0, count: 8192)
                let n = Darwin.read(cfd, &buf, buf.count)
                guard n > 0, let reqStr = String(bytes: buf[0..<n], encoding: .utf8) else { return }
                var ref = ""
                var orig = ""
                var hasRange = false
                for line in reqStr.components(separatedBy: "\r\n") {
                    let low = line.lowercased()
                    if low.hasPrefix("referer:") { ref = line.dropFirst(8).trimmingCharacters(in: .whitespaces) }
                    else if low.hasPrefix("origin:") { orig = line.dropFirst(7).trimmingCharacters(in: .whitespaces) }
                    else if low.hasPrefix("range:") { hasRange = true }
                }
                let payload = "REF=\(ref)|ORIG=\(orig)|RNG=\(hasRange ? 1 : 0)".data(using: .utf8)!
                let statusLine = hasRange ? "HTTP/1.1 206 Partial Content" : "HTTP/1.1 200 OK"
                let crLine = hasRange ? "Content-Range: bytes 0-\(payload.count - 1)/\(payload.count)\r\n" : ""
                let respHead = "\(statusLine)\r\nContent-Type: image/jpeg\r\n\(crLine)Content-Length: \(payload.count)\r\nConnection: close\r\n\r\n"
                let full = respHead.data(using: .utf8)! + payload
                full.withUnsafeBytes { raw in
                    if let base = raw.baseAddress { _ = Darwin.write(cfd, base, full.count) }
                }
            }
        }
    }

    let sidA = "sess_alpha_\(UUID().uuidString.prefix(6))"
    let sidB = "sess_beta_\(UUID().uuidString.prefix(6))"
    proxy.setUpstreamAuth(sessionID: sidA, cookieHeader: "ck=A", referer: "https://ref-a.example/embed/1")
    proxy.setUpstreamAuth(sessionID: sidB, cookieHeader: "ck=B", referer: "https://ref-b.example/embed/2")

    let urlA = proxy.proxySegmentURL(for: "http://127.0.0.1:\(upPort)/segA.jpg", route: "seg.ts", sessionID: sidA)
    let urlB = proxy.proxySegmentURL(for: "http://127.0.0.1:\(upPort)/segB.jpg", route: "seg.ts", sessionID: sidB)

    let cfg = URLSessionConfiguration.ephemeral
    cfg.urlCache = nil
    let testSess = URLSession(configuration: cfg)
    let grp = DispatchGroup()
    let errLock = NSLock()
    var failures: [String] = []

    for i in 0..<12 {
        grp.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            defer { grp.leave() }
            let isA = (i % 2 == 0)
            let useRange = (i % 3 != 0)
            let targetStr = isA ? urlA : urlB
            let expectedRef = isA ? "https://ref-a.example/embed/1" : "https://ref-b.example/embed/2"
            guard let u = URL(string: targetStr) else { return }
            var req = URLRequest(url: u)
            if useRange { req.setValue("bytes=0-63", forHTTPHeaderField: "Range") }
            let sem = DispatchSemaphore(value: 0)
            testSess.dataTask(with: req) { data, resp, err in
                defer { sem.signal() }
                guard err == nil, let http = resp as? HTTPURLResponse, let d = data else {
                    errLock.lock(); failures.append("req \(i) failed: \(err?.localizedDescription ?? "nil")"); errLock.unlock()
                    return
                }
                let expectedStatus = useRange ? 206 : 200
                let ct = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
                let body = String(data: d, encoding: .utf8) ?? ""
                if http.statusCode != expectedStatus {
                    errLock.lock(); failures.append("req \(i) status \(http.statusCode) != \(expectedStatus)"); errLock.unlock()
                }
                if ct != "video/mp2t" {
                    errLock.lock(); failures.append("req \(i) CT '\(ct)' != video/mp2t"); errLock.unlock()
                }
                if !body.contains("REF=\(expectedRef)") {
                    errLock.lock(); failures.append("req \(i) isolation leak: \(body)"); errLock.unlock()
                }
                if !body.contains("ORIG=|") {
                    errLock.lock(); failures.append("req \(i) unexpected Origin header: \(body)"); errLock.unlock()
                }
            }.resume()
            _ = sem.wait(timeout: .now() + 10)
        }
    }
    _ = grp.wait(timeout: .now() + 15)
    upRunning = false
    Darwin.close(upFD)

    if !failures.isEmpty {
        print("FAIL [2/4]: \(failures.joined(separator: "; "))")
        proxy.shutdownAndCleanup()
        return 1
    }
    print("PASS [2/4]: 12 parallel 200/206 Range + image/jpeg->video/mp2t + session isolation + zero Origin")

    // 3. RemoteConfig stale domain protection
    let sites = RemoteConfigManager.shared.currentSites()
    let dNum = Int(firstRegexMatch("dizi(\\d+)\\.life", in: sites.dizilife) ?? "") ?? 0
    let dpNum = Int(firstRegexMatch("dizipal(\\d+)\\.com", in: sites.dizipal) ?? "") ?? 0
    let dpoNum = Int(firstRegexMatch("dizipalorjinal(\\d+)\\.com", in: sites.dizipalorj) ?? "") ?? 0
    guard dNum >= 91, dpNum >= 2169, dpoNum >= 35, !sites.ddizibox.hasSuffix("ddizibox.icu") else {
        print("FAIL [3/4]: Stale RemoteConfig sites: \(sites)")
        proxy.shutdownAndCleanup()
        return 1
    }
    print("PASS [3/4]: RemoteConfig safe domains (dizi\(dNum).life, \(sites.ddizibox), dizipalorjinal\(dpoNum).com)")

    // 4. Local cleanup & proxy shutdown
    proxy.cleanupOld(keeping: sidA)
    proxy.shutdownAndCleanup()
    print("PASS [4/4]: Proxy cleanup & shutdown")
    print("MAC_SELF_TEST: ALL PASS (4/4)")
    return 0
}

if CommandLine.arguments.contains("--self-test") {
    exit(runFilmIzleMacSelfTests())
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
