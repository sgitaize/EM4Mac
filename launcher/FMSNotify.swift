// FMSNotify.swift - Ereignisse des FMS (neuer Einsatz, Status ...) als JSON per POST an einen Webhook (z. B. Home Assistant).
// Alles asynchron auf einer eigenen Warteschlange; Fehler werden nur gezaehlt/geloggt, nichts wird wiederholt.
import Foundation

enum FMSEventKind {
    static let all = ["einsatz_neu", "einsatz_ende", "status", "sprechwunsch", "partie", "lage"]
    static let defaults = ["einsatz_neu", "einsatz_ende", "sprechwunsch", "lage"]
    static let labels = ["einsatz_neu": "Einsatz neu", "einsatz_ende": "Einsatz Ende", "status": "Fahrzeugstatus",
                         "sprechwunsch": "Sprechwunsch (Status 5)", "partie": "Partie Start/Ende", "lage": "Lagebild (alle 30 s, solange das Spiel läuft)"]

    /// Kategorie nach dem Praefix des Stichworts ("FEU-M", "FEU 1", "#POL-DEMO", "KT", "RD 2" ...)
    static let categoryPrefixes: [(prefix: String, category: String)] = [
        ("FEU", "feuer"), ("RD", "rettung"), ("KT", "rettung"), ("POL", "polizei"), ("TH", "technik"), ("GSG", "gefahrgut"),
    ]
    static func category(forKeyword k: String) -> String {
        var t = k.trimmingCharacters(in: .whitespaces)
        while t.hasPrefix("#") { t = String(t.dropFirst()) }
        t = t.uppercased()
        for (p, c) in categoryPrefixes where t.hasPrefix(p) { return c }
        return "sonst"
    }
}

final class FMSNotifier {
    let url: URL?
    let enabledEvents: Set<String>
    private let queue = DispatchQueue(label: "fms.notify")
    private let session: URLSession
    private let lock = NSLock()
    private var pending = 0
    private let maxPending = 20
    /// letzte Rueckmeldung ("HTTP 200" / Fehlertext), auf beliebigem Thread
    var onResult: ((String) -> Void)?

    init(urlString: String, events: Set<String>) {
        let s = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        url = (s.hasPrefix("http://") || s.hasPrefix("https://")) ? URL(string: s) : nil
        enabledEvents = events
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 3; c.timeoutIntervalForResource = 5
        c.waitsForConnectivity = false
        session = URLSession(configuration: c)
    }
    var active: Bool { url != nil }

    /// ereignis steht in obj["ereignis"]; gefiltert, dann in Reihenfolge gesendet. Blockiert nie.
    func emit(_ obj: [String: Any], force: Bool = false) {
        guard let url = url, let name = obj["ereignis"] as? String, force || enabledEvents.contains(name),
              let body = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]) else { return }
        lock.lock()
        if pending >= maxPending { lock.unlock(); report("verworfen (Warteschlange voll)"); return }
        pending += 1; lock.unlock()
        queue.async { [self] in
            var r = URLRequest(url: url)
            r.httpMethod = "POST"
            r.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            r.httpBody = body
            let sem = DispatchSemaphore(value: 0)
            session.dataTask(with: r) { [self] _, resp, err in
                if let e = err { report("Fehler: \((e as NSError).localizedDescription)") }
                else if let h = resp as? HTTPURLResponse { report("HTTP \(h.statusCode) (\(name))") }
                sem.signal()
            }.resume()
            _ = sem.wait(timeout: .now() + 6)
            lock.lock(); pending -= 1; lock.unlock()
        }
    }
    private func report(_ s: String) {
        // bewusst ohne URL (die Webhook-ID ist das Geheimnis)
        FileHandle.standardError.write(Data("launcher: Webhook \(s)\n".utf8))
        onResult?(s)
    }

    static func testPayload() -> [String: Any] {
        ["ereignis": "einsatz_neu", "id": 0, "stichwort": "FEU-M", "meldung": "Test aus dem Launcher", "kategorie": "feuer",
         "zeit": Int(Date().timeIntervalSince1970), "test": true]
    }
}
