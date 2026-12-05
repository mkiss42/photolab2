// main.swift - InstaBinder plugin (alpha.110, docs/INSTABINDER.md)
// PhotoLab starts this program when InstaBinder is opened from the Plugins grid or menu. Pictures dropped
// on its window become binder pages (as they will print, with captions); pages are arranged, combined into
// 2-, 3- and 4-up pages and left out; each binder saves itself as an .instabinder working file through
// PhotoLab. InstaBinder itself changes no file. (Export through InDesign: the next release.)

import AppKit

let version = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1"
PluginApp.run(name: "InstaBinder", version: version, onRun: { inputs in
    IBWindowController.shared.show()
    // alpha.118: an .instabinder double-clicked in PhotoLab or Finder
    if let open = inputs["open"] as? [String], !open.isEmpty { IBWindowController.shared.openFromHost(open) }
},
              selfTest: { IBSelfTest.run(CommandLine.arguments.last ?? "") })
