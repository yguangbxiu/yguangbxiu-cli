import AppKit
import YgbxKit

// Before anything reads either state path: carry over what the product
// renames left behind (`kooky` support dir, `~/.ygbx` settings home).
YgbxLegacyMigration.runIfNeeded()
CrashForensics.install()
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
