// Utviklerverktøy: viser lydprosesser, eller tar opp én app uten mikrofon.
//   referat-probe
//   referat-probe <sti til .app> <sekunder> <mappe>
//   referat-probe finalize <mappe>
import Foundation
import ReferatCore

let args = CommandLine.arguments
if args.count == 3, args[1] == "finalize" {
    let store = RecordingStore(root: URL(fileURLWithPath: args[2]))
    for i in store.list() where i.state != .ready { print(try store.finalize(i)) }
} else if args.count < 4 {
    for p in AudioProcess.all() { print(p.isPlaying ? "▶" : " ", p.pid, p.bundleID, p.ownerPaths, p.path) }
} else {
    let store = RecordingStore(root: URL(fileURLWithPath: args[3]))
    let app = TargetApp(name: "probe", bundleID: "probe", path: args[1])
    let info = try store.create(app: app)
    let engine = try RecordingEngine(app: app, directory: store.directory(info.id), recordMic: false) { s in
        if let m = s.app.message { print(m) }
    }
    engine.start()
    Thread.sleep(forTimeInterval: Double(args[2])!)
    engine.stop()
    print(try String(contentsOf: store.directory(info.id).appending(path: "timeline.jsonl"), encoding: .utf8))
    var done = info
    done.state = .recorded
    print("Varighet:", try store.finalize(done).duration ?? 0, store.directory(info.id).path)
}
