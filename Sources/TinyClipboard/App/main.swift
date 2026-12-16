import AppKit

MainActor.assumeIsolated {
    let app = NSApplication.shared
    #if DEBUG
    if let idx = CommandLine.arguments.firstIndex(of: "--demo-screenshots"),
       idx + 1 < CommandLine.arguments.count {
        app.setActivationPolicy(.prohibited)
        DemoScreenshotRenderer.run(outputDirectory: CommandLine.arguments[idx + 1])
        exit(0)
    }
    #endif
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
