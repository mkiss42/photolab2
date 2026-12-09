// main.swift - Deliver plugin (alpha.60)
// PhotoLab starts this program when Deliver is opened from the Plugins grid or menu. Pictures dropped
// on its window (or PhotoLab's selection) are exported in the chosen format: Photoshop (raws through
// Camera Raw, with their adjustments) or Adobe DNG Converter writes each new file into the output
// folder. Deliver itself changes no file; a file it replaces goes to the Trash through PhotoLab.

import AppKit

let version = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1"
PluginApp.run(name: "Deliver", version: version, onRun: { _ in DLWindow.show() },
              selfTest: { DLSelfTest.run(CommandLine.arguments.last ?? "") }, photoLabLook: true)
