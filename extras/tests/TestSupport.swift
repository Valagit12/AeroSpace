// Shared by the Swift tests: checks, waiting for the app's background work,
// and rendering views to PNGs to look over.
import AppKit
import SwiftUI

var failures = 0
/// Where render() saves pictures; nil skips them.
var imageDir: URL?

func check(_ condition: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
    if !condition() {
        failures += 1
        print("FAIL line \(line): \(message)")
    }
}

/// Runs the main run loop, where the app's background work reports back, until
/// `condition` holds or `timeout` passes.
func wait(until condition: () -> Bool, timeout: TimeInterval = 30) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition(), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    return condition()
}

func render<V: View>(_ view: V, _ name: String, size: NSSize = NSSize(width: 780, height: 620)) {
    guard let imageDir else { return }
    let hosting = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
    hosting.frame = NSRect(origin: .zero, size: size)
    let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = hosting
    // SwiftUI lays out and fills tables over a few run loop turns.
    for _ in 0..<4 {
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
    }
    guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
        return check(false, "could not render \(name)")
    }
    hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
    let url = imageDir.appendingPathComponent("\(name).png")
    check((try? bitmap.representation(using: .png, properties: [:])?.write(to: url)) != nil, "could not write \(url.path)")
}

/// A file in the extras folder the test runs against.
func kitFile(_ name: String) -> String {
    (try? String(contentsOfFile: kitDir + "/" + name, encoding: .utf8)) ?? ""
}

func finishTests(_ name: String) -> Never {
    print(failures == 0 ? "\(name): all checks passed" : "\(name): \(failures) check(s) failed")
    exit(failures == 0 ? 0 : 1)
}
