import Foundation
import Darwin

/// Ein früheres Spiel, das beim Beenden festhängt (STATUS.md 08.12.: em4 38 Tage als Zombie, hielt die Sperre
/// „… using SDL_DisableScreenSaver“, der Mac schlief nie). Das Spiel gibt die Sperre inzwischen vor dem Beenden selbst frei
/// (screen.c hle_screen_close); hängt trotzdem eins, sagt der Launcher es beim Start: nur ein Neustart des Macs hilft.
enum HungGame {
    struct Proc { let pid: Int32; let started: Date; let zombie: Bool }

    /// em4-Prozesse im Zustand Zombie oder „beendet sich“ (P_WEXIT), über alle Benutzer
    static func find() -> [Proc] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var size = 0
        guard sysctl(&mib, 4, nil, &size, nil, 0) == 0, size > 0 else { return [] }
        let stride = MemoryLayout<kinfo_proc>.stride
        var procs = [kinfo_proc](repeating: kinfo_proc(), count: size / stride + 32)
        size = procs.count * stride
        guard sysctl(&mib, 4, &procs, &size, nil, 0) == 0 else { return [] }
        var out: [Proc] = []
        for var p in procs.prefix(size / stride) {
            let name = withUnsafeBytes(of: &p.kp_proc.p_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            guard name == "em4" else { continue }
            let zombie = Int32(p.kp_proc.p_stat) == SZOMB
            guard zombie || (p.kp_proc.p_flag & P_WEXIT) != 0 else { continue }
            let tv = p.kp_proc.p_starttime
            out.append(Proc(pid: p.kp_proc.p_pid, started: Date(timeIntervalSince1970: Double(tv.tv_sec) + Double(tv.tv_usec) / 1e6), zombie: zombie))
        }
        return out
    }

    /// Zweimal im Abstand von `recheck` Sekunden: ein gerade endendes Spiel ist kurz auch Zombie, bis es abgeholt wird
    static func findStuck(recheck: Double = 5) async -> [Proc] {
        let first = find()
        guard !first.isEmpty else { return [] }
        try? await Task.sleep(nanoseconds: UInt64(recheck * 1e9))
        let again = Set(find().map(\.pid))
        return first.filter { again.contains($0.pid) }
    }

    static func message(_ list: [Proc]) -> String {
        let f = DateFormatter(); f.dateFormat = "dd.MM. HH:mm"
        let which = list.map { "PID \($0.pid), gestartet \(f.string(from: $0.started))" }.joined(separator: "; ")
        return "Ein früheres Spiel hängt beim Beenden fest (\(which)) und kann den Mac wach halten. Nur ein Neustart des Macs behebt das."
    }

    /// Testhilfe: launcher --hung-test [recheck_s] – gefundene Prozesse + Meldung auf stdout, Exit 1 wenn welche hängen
    static func cli(_ args: [String]) -> Never {
        var recheck = 0.0
        if let i = args.firstIndex(of: "--hung-test"), i + 1 < args.count, let r = Double(args[i + 1]) { recheck = r }
        let sem = DispatchSemaphore(value: 0)
        var list: [Proc] = []
        Task.detached { list = recheck > 0 ? await findStuck(recheck: recheck) : find(); sem.signal() }
        sem.wait()
        for p in list { print("hung \(p.pid) \(p.zombie ? "Z" : "E") \(Int(p.started.timeIntervalSince1970))") }
        print(list.isEmpty ? "keins" : message(list))
        exit(list.isEmpty ? 0 : 1)
    }
}
