// Approved plugin (alpha.132): the Approved app (1.1.7) as a PhotoLab plugin. The app's own page in a window;
// every change to a file goes through PhotoLab (backups, metadata, renames, Final Files, copies, Trash).

import AppKit

PluginApp.run(name: "Approved",
              version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?",
              onRun: { _ in APWindow.show() },
              selfTest: {
                  let a = CommandLine.arguments
                  guard let i = a.firstIndex(of: "--selftest"), i + 1 < a.count else { print("usage: --selftest <fixture>"); return 2 }
                  return APSelfTest.run(a[i + 1])
              }, photoLabLook: true)
