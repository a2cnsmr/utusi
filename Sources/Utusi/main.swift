import AppKit

let app = NSApplication.shared
app.setActivationPolicy(.accessory)

#if DEBUG
if let i = CommandLine.arguments.firstIndex(of: "--snapshot"), CommandLine.arguments.indices.contains(i + 1) {
    try DebugSnapshot.run(to: URL(fileURLWithPath: CommandLine.arguments[i + 1]))
    exit(0)
}
#endif

let delegate = AppDelegate()
app.delegate = delegate
app.run()
