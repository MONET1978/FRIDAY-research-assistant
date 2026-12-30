import AppKit
import Foundation

let arguments = CommandLine.arguments
if arguments.contains("--build-kb") {
    SelfTest.runKnowledgeBuild()
} else if let index = arguments.firstIndex(of: "--kb-search"), index + 1 < arguments.count {
    SelfTest.runKnowledgeSearch(arguments[index + 1])
} else if arguments.contains("--selftest") {
    SelfTest.run()
} else {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
