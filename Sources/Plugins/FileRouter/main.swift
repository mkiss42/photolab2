// File Router plugin (alpha.55): the File Router app as a PhotoLab plugin. Same page, same settings files
// and Elvis login as the app; reading metadata, copying and saving go through PhotoLab.

import AppKit

PluginApp.run(name: "File Router",
              version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?",
              onRun: { _ in
                  FRWindow.show()
                  // alpha.164: a drop that stopped (crash, forced quit, Stop) can go on where it was
                  DispatchQueue.main.asyncAfter(deadline: .now() + 1) { FRWindow.shared?.offerToContinue() }
              },
              selfTest: {
                  let a = CommandLine.arguments
                  guard let i = a.firstIndex(of: "--selftest"), i + 1 < a.count else { print("usage: --selftest <fixture>"); return 2 }
                  return FRSelfTest.run(a[i + 1])
              }, photoLabLook: true)
