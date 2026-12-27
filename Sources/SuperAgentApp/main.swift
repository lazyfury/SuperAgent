import AppKit
import Darwin

// A CLI client can time out and close its socket before a long IPC reply
// (e.g. OCR or capture data) is written. Never let SIGPIPE terminate the app.
signal(SIGPIPE, SIG_IGN)

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
