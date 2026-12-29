//    OpenFetch
//    Copyright (C) 2026 Saurabh Kumar Yadav
//
//    This program is free software: you can redistribute it and/or modify
//    it under the terms of the GNU General Public License as published by
//    the Free Software Foundation, either version 3 of the License, or
//    (at your option) any later version.
//
//    This program is distributed in the hope that it will be useful,
//    but WITHOUT ANY WARRANTY; without even the implied warranty of
//    MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
//    GNU General Public License for more details.
//
//    You should have received a copy of the GNU General Public License
//    along with this program.  If not, see <https://www.gnu.org/licenses/>.

import Cocoa
import FlutterMacOS
import UniformTypeIdentifiers

@main
class AppDelegate: FlutterAppDelegate {
  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return true
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }

  // magnet links and torrent files that the system hands to us, at the start or while running
  override func application(_ application: NSApplication, open urls: [URL]) {
    Links.shared.take(urls.map { $0.isFileURL ? $0.path : $0.absoluteString })
  }
}

/// What was opened with the app waits here until the Dart side asks for it, and goes straight
/// through after that.
class Links {
  static let shared = Links()
  private var channel: FlutterMethodChannel?
  private var waiting: [String] = []
  private var asked = false
  private let magnet = URL(string: "magnet:?xt=urn:btih:0000000000000000000000000000000000000000")!

  func attach(_ messenger: FlutterBinaryMessenger) {
    let c = FlutterMethodChannel(name: "openfetch", binaryMessenger: messenger)
    c.setMethodCallHandler { call, result in
      switch call.method {
      case "links":
        self.asked = true
        result(self.waiting)
        self.waiting = []
      case "opensMagnets":
        result(NSWorkspace.shared.urlForApplication(toOpen: self.magnet)?.standardizedFileURL == Bundle.main.bundleURL.standardizedFileURL)
      case "openMagnets":
        self.beTheOne(result)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    channel = c
  }

  func take(_ what: [String]) {
    if asked {
      for w in what { channel?.invokeMethod("link", arguments: w) }
    } else {
      waiting.append(contentsOf: what)
    }
  }

  private func beTheOne(_ result: @escaping FlutterResult) {
    let here = Bundle.main.bundleURL
    if #available(macOS 12.0, *) {
      NSWorkspace.shared.setDefaultApplication(at: here, toOpenURLsWithScheme: "magnet") { problem in
        if let t = UTType(filenameExtension: "torrent") {
          NSWorkspace.shared.setDefaultApplication(at: here, toOpen: t) { _ in }
        }
        DispatchQueue.main.async { result(problem?.localizedDescription) }
      }
    } else {
      let id = (Bundle.main.bundleIdentifier ?? "") as CFString
      let status = LSSetDefaultHandlerForURLScheme("magnet" as CFString, id)
      result(status == noErr ? nil : "The system said no (\(status))")
    }
  }
}
