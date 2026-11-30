// BinderDrop plugin (alpha.56): BinderDrop 1.4.3 as a PhotoLab plugin. Same page, settings, page list and
// binders as the app; InDesign makes the pages; PhotoLab does every other change. It keeps watching with
// its window closed, while PhotoLab is open.

import AppKit

PluginApp.run(name: "BinderDrop",
              version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?",
              onRun: { _ in BDWindow.show() },
              selfTest: {
                  let a = CommandLine.arguments
                  guard let i = a.firstIndex(of: "--selftest"), i + 1 < a.count else { print("usage: --selftest <fixture>"); return 2 }
                  return BDSelfTest.run(a[i + 1])
              },
              keepRunningWithoutWindows: true)
