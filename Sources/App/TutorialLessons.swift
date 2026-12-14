// TutorialLessons.swift
// alpha.168 (user): the tutorial's lessons. Plain words for someone new to PhotoLab (and to computers): one small
// thing per step, the button to press named, a check that it happened. Everything happens in the practice folder
// (TutorialPractice); the checks only read.

import AppKit

enum TutorialLessons {
    static func all() -> [TutorialLesson] {
        let T = Tutorial.shared
        let P = TutorialPractice.self
        func join(_ a: String, _ b: String) -> String { return Paths.join(a, b) }
        // the files one step works on, remembered when it starts
        var baseline = 0
        var startNames: Set<String> = []

        var lessons: [TutorialLesson] = []

        // 1
        lessons.append(TutorialLesson(id: "way", title: "Finding your way", minutes: 5,
            blurb: "The window, the sidebar, opening folders, going back, tabs, copying a folder's path.", steps: [
            TutorialStep("Welcome! This is a PhotoLab window. Like Finder, it shows folders and files - with extra tools for photos.\n\nDon't worry about breaking anything: while the tutorial runs, PhotoLab only changes files in its practice folder.",
                         prepare: { T.go(P.share, sheet: false) }),
            TutorialStep("This is the sidebar: your shortcuts. Click \u{201C}Practice Share\u{201D}.", anchor: .sidebarPath(P.share),
                         hint: "No sidebar? Press Option-Cmd-S to show it.", prepare: { T.go(P.root) }, check: { T.at(P.share) }),
            TutorialStep("Double-click the folder \u{201C}2026-01-15 Gala\u{201D} to open it.", anchor: .file("2026-01-15 Gala"),
                         hint: "Point at the folder's name and click twice quickly.", check: { T.at(P.gala) }),
            TutorialStep("This is the path bar: it shows where you are. Click \u{201C}Practice Share\u{201D} in it to go back up.", anchor: .pathBar,
                         hint: "You can also press Cmd-Up arrow to go up one folder.", check: { T.at(P.share) }),
            TutorialStep("Go back to where you were: press Cmd-[ (or Go > Back in the menu bar).", anchor: .menu("Go"), check: { T.at(P.gala) }),
            TutorialStep("Tabs work like in a web browser. Open a new tab: press Cmd-T.", anchor: .menu("File"),
                         check: { (T.pane?.tabs.count ?? 1) >= 2 }),
            TutorialStep("Close that tab again: press Cmd-W.", check: { (T.pane?.tabs.count ?? 2) == 1 }),
            TutorialStep("Handy: copy where a file is, to paste in an email or a chat. Click \u{201C}Notes.txt\u{201D} once, then press Option-Cmd-C (Edit > Copy Path).",
                         anchor: .file("Notes.txt"), prepare: { T.go(P.gala, sheet: false) },
                         check: { (NSPasteboard.general.string(forType: .string) ?? "").hasSuffix("/Notes.txt") }),
            TutorialStep("Done! Now you can find your way around PhotoLab."),
        ]))

        // 2
        lessons.append(TutorialLesson(id: "look", title: "Looking at files", minutes: 5,
            blurb: "List or Contact Sheet, the preview (Space), zooming, several pictures at once.", steps: [
            TutorialStep("These two buttons switch the view. Click the right one: the Contact Sheet shows pictures as thumbnails.",
                         anchor: .viewButtons, prepare: { T.go(P.raw, sheet: false) }, check: { T.inSheet }),
            TutorialStep("Drag this slider to make the thumbnails bigger or smaller. Then click Next.", anchor: .toolTip("Thumbnail size")),
            TutorialStep("Click the picture \u{201C}Gala_0003\u{201D} (the cake) and press the Space bar.", anchor: .file("Gala_0003.JPG"),
                         hint: "One click on the picture, then the long key at the bottom of the keyboard.", check: { T.previewOpen }),
            TutorialStep("This is the preview. Press Z to zoom in, Z again to zoom out. Press the right arrow key for the next picture. Press Space to close it.",
                         anchor: .preview, check: { !T.previewOpen }),
            TutorialStep("Back to the list: click the left button.", anchor: .viewButtons, check: { !T.inSheet }),
            TutorialStep("Now several at once: click \u{201C}Gala_0005\u{201D}, hold Shift and click \u{201C}Gala_0008\u{201D}. Then press Space.",
                         anchor: .files, hint: "Shift-click selects everything from the first click to the second.",
                         prepare: { T.go(P.raw, sheet: false) }, check: { T.previewGrid }),
            TutorialStep("All of them together! The arrow keys move the frame around a picture. Return shows one big, Escape goes back to all. Press Space when you're done.",
                         anchor: .preview, check: { !T.previewOpen }),
            TutorialStep("Done! Space is your best friend: it shows whatever is selected."),
        ]))

        // 3
        lessons.append(TutorialLesson(id: "basics", title: "File basics", minutes: 6,
            blurb: "New folder, renaming, moving and copying by dragging, the Trash and Undo.", steps: [
            TutorialStep("Make a new folder: click this button, type Rejects and press Return.", anchor: .toolTip("New Folder"),
                         hint: "Or press Shift-Cmd-N. If the folder is called \u{201C}untitled folder\u{201D}: click it, press Return, type Rejects, press Return.",
                         prepare: { T.go(P.gala, sheet: false) }, check: { T.exists(join(P.gala, "Rejects")) }),
            TutorialStep("\u{201C}IMG_0042\u{201D} has the camera's name. Rename it: click it once, press Return, type Gala_0042 and press Return.",
                         anchor: .file("IMG_0042.JPG"), hint: "Return starts renaming; the .JPG at the end stays.",
                         check: { T.exists(join(P.gala, "Gala_0042.JPG")) }),
            TutorialStep("Move it into a folder: drag \u{201C}Gala_0042\u{201D} onto the folder \u{201C}02 Selects\u{201D} and let go.", anchor: .file("Gala_0042.JPG"),
                         hint: "Press on the file, keep the mouse button down, move onto 02 Selects until it lights up, then let go.",
                         check: { T.exists(join(P.selects, "Gala_0042.JPG")) }),
            TutorialStep("Copy instead of move: hold the Option key while you drag \u{201C}Notes.txt\u{201D} onto \u{201C}02 Selects\u{201D}. A green + means it is a copy.",
                         anchor: .file("Notes.txt"), hint: "Start dragging, then press Option (alt) and keep it down until you let go.",
                         check: { T.exists(join(P.selects, "Notes.txt")) && T.exists(join(P.gala, "Notes.txt")) }),
            TutorialStep("Oops: put the folder \u{201C}Rejects\u{201D} in the Trash. Click it and press Cmd-Delete.", anchor: .file("Rejects"),
                         check: { !T.exists(join(P.gala, "Rejects")) }),
            TutorialStep("Changed your mind? Press Cmd-Z (Edit > Undo): it comes back from the Trash.", anchor: .menu("Edit"),
                         check: { T.exists(join(P.gala, "Rejects")) }),
            TutorialStep("Done! PhotoLab never deletes for good and never writes over a file: the Trash and Undo always have your back."),
        ]))

        // 4
        lessons.append(TutorialLesson(id: "pairs", title: "RAW + JPEG pairs", minutes: 4,
            blurb: "Why a RAW and its JPEG are one row, and how they stay together.", steps: [
            TutorialStep("Cameras often save each picture twice: a RAW file (.NEF) and a JPEG. PhotoLab shows a pair as ONE row - look at Gala_0001 to Gala_0004.",
                         anchor: .file("Gala_0001.JPG"), prepare: { T.go(P.raw, sheet: false) }),
            TutorialStep("Rename the pair: click \u{201C}Gala_0001\u{201D}, press Return, type Gala_Opening_0001 and press Return. Both files get the new name.",
                         anchor: .file("Gala_0001.JPG"),
                         check: { T.exists(join(P.raw, "Gala_Opening_0001.NEF")) && T.exists(join(P.raw, "Gala_Opening_0001.JPG")) }),
            TutorialStep("Put the pair \u{201C}Gala_0002\u{201D} in the Trash: click it and press Cmd-Delete. Both files go.", anchor: .file("Gala_0002.JPG"),
                         check: { !T.exists(join(P.raw, "Gala_0002.NEF")) && !T.exists(join(P.raw, "Gala_0002.JPG")) }),
            TutorialStep("And back: press Cmd-Z. Both return together.", anchor: .menu("Edit"),
                         check: { T.exists(join(P.raw, "Gala_0002.NEF")) && T.exists(join(P.raw, "Gala_0002.JPG")) }),
            TutorialStep("Done! Pairs are renamed, moved, copied and put in the Trash together - nothing gets separated."),
        ]))

        // 5
        lessons.append(TutorialLesson(id: "rate", title: "Stars and colour classes", minutes: 5,
            blurb: "Rating pictures with the number keys, colour classes, taking them off again.", steps: [
            TutorialStep("Click \u{201C}Portrait_001\u{201D} and press 5 on the keyboard: it gets five stars.", anchor: .file("Portrait_001.JPG"),
                         hint: "The 5 above the letters works; so does the 5 on a number pad.",
                         prepare: { T.go(P.portraits, sheet: true) }, check: { T.facts(join(P.portraits, "Portrait_001.JPG"))?.rating == 5 }),
            TutorialStep("Give \u{201C}Portrait_002\u{201D} three stars: click it, press 3.", anchor: .file("Portrait_002.JPG"),
                         check: { T.facts(join(P.portraits, "Portrait_002.JPG"))?.rating == 3 }),
            TutorialStep("Colour classes mark pictures for a job (for example Red = select). Click \u{201C}Portrait_003\u{201D} and press Cmd-1.",
                         anchor: .file("Portrait_003.JPG"), check: { T.facts(join(P.portraits, "Portrait_003.JPG"))?.shownColorClass == 1 }),
            TutorialStep("Take the stars off \u{201C}Portrait_002\u{201D} again: click it, press 0.", anchor: .file("Portrait_002.JPG"),
                         check: { (T.facts(join(P.portraits, "Portrait_002.JPG"))?.rating ?? 0) == 0 }),
            TutorialStep("This menu also sets stars and colours, for several selected pictures at once.", anchor: .toolTip("Star rating")),
            TutorialStep("Done! Stars and colours are written into the pictures, so Photo Mechanic and Bridge see them too."),
        ]))

        // 6
        lessons.append(TutorialLesson(id: "meta", title: "Captions and metadata", minutes: 5,
            blurb: "Edit Metadata (key I), writing a caption, File Info beside the preview.", steps: [
            TutorialStep("Click \u{201C}Portrait_004\u{201D} and press I: Edit Metadata opens.", anchor: .file("Portrait_004.JPG"),
                         hint: "I like Ice-cream - the letter, no other key.", prepare: { T.go(P.portraits, sheet: true) },
                         check: { T.windowOpen("Edit Metadata") }),
            TutorialStep("Type a caption, for example: A practice portrait. Then click Apply (or Apply + Next).", anchor: .window("Edit Metadata"),
                         prepare: { baseline = Int(Tutorial.modified(join(P.portraits, "Portrait_004.JPG"))) },
                         check: { Int(Tutorial.modified(join(P.portraits, "Portrait_004.JPG"))) != baseline || T.exists(join(P.portraits, "Portrait_004.xmp")) }),
            TutorialStep("Close Edit Metadata (the red button at its top left).", check: { !T.windowOpen("Edit Metadata") }),
            TutorialStep("Metadata > File Info in Preview shows a picture's details beside the preview. Turn it on, select a picture and press Space to see. Then click Next.",
                         anchor: .menu("Metadata")),
            TutorialStep("Done! Captions, keywords and credits travel with the picture wherever it goes."),
        ]))

        // 7
        lessons.append(TutorialLesson(id: "batch", title: "Many files at once", minutes: 5,
            blurb: "Selecting all, renaming a whole folder with a pattern, Find and Replace.", steps: [
            TutorialStep("Select everything here: press Cmd-A.", anchor: .files, prepare: { T.go(P.raw, sheet: false) },
                         check: { T.selectedNames.count >= 8 }),
            TutorialStep("Rename them all at once: choose File > Rename in the menu bar.", anchor: .menu("File"),
                         prepare: { startNames = Set(T.files(in: P.raw)) }, check: { T.sheetOpen || T.chose("Rename") }),
            TutorialStep("Type the new name with a counter: Gala_Night_{seqn} - the {seqn} becomes 001, 002, 003... Check the preview list, then click Rename.",
                         hint: "{seqn} with curly brackets. The window shows the new names before anything changes.",
                         check: { !T.sheetOpen && Set(T.files(in: P.raw)).subtracting(startNames).count >= 3 }),
            TutorialStep("Find and Replace (File menu, Option-Cmd-F) changes just a part of many names - for example Night into Party. Try it if you like, then click Next.",
                         anchor: .menu("File"), optional: true),
            TutorialStep("Done! A whole shoot renamed in seconds - and Cmd-Z undoes it in one go."),
        ]))

        // 8
        lessons.append(TutorialLesson(id: "search", title: "Finding things", minutes: 4,
            blurb: "Searching by name, filtering a folder, AI Search by what is in a picture.", steps: [
            TutorialStep("Search: press Shift-Cmd-F, type Notes and press Return. PhotoLab looks in this folder and every folder inside it.",
                         anchor: .menu("File"), prepare: { T.go(P.share, sheet: false) }, check: { T.pane?.lastSummary != nil || T.pane?.searchEngine != nil }),
            TutorialStep("Go back to the Gala folder with the sidebar or Cmd-[. There, Cmd-F filters: type 00 and only names with 00 stay. Click Next.",
                         anchor: .sidebarPath(P.share)),
            TutorialStep("AI Search (File > AI Search) finds pictures by what is in them - try \u{201C}cake\u{201D}. It needs the AI models on this Mac; if it says they are missing, just click Next.",
                         anchor: .menu("File"), optional: true, check: { T.chose("AI Search") }),
            TutorialStep("Done! Name, contents, or what's in the picture - PhotoLab finds it."),
        ]))

        // 9
        lessons.append(TutorialLesson(id: "ingest", title: "Ingest a card", minutes: 6,
            blurb: "Copying a memory card into a job folder, with a backup copy at the same time.", steps: [
            TutorialStep("Ingest copies a memory card into a job folder - checked, with a backup. Open it: press Cmd-G (File > Ingest).",
                         anchor: .menu("File"), prepare: { T.go(P.share, sheet: false) }, check: { T.windowOpen("Ingest") }),
            TutorialStep("Source: the card - choose \u{201C}Practice Card\u{201D} (in PhotoLab Practice). Destination: \u{201C}Practice Share\u{201D}. Backup: \u{201C}Backup Drive\u{201D}. Then start the ingest.",
                         anchor: .window("Ingest"),
                         hint: "Every folder is in PhotoLab Practice, in your home folder. Leave the other settings as they are.",
                         prepare: { baseline = T.allFiles(under: P.share) },
                         check: { T.allFiles(under: P.share) >= baseline + 4 }),
            TutorialStep("Look: the card's pictures are in Practice Share (and a second copy in Backup Drive). Close the Ingest window, then click Next.",
                         anchor: .sidebarPath(P.share)),
            TutorialStep("Done! Ingest never wipes a card unless you ask, and only after every copy is checked."),
        ]))

        // 10
        lessons.append(TutorialLesson(id: "faces", title: "Faces", minutes: 3,
            blurb: "What the Faces menu does: naming people once, finding them everywhere.", steps: [
            TutorialStep("The Faces menu finds people in pictures. You name a person once; PhotoLab then recognises them in other pictures and can write their name into the picture.",
                         anchor: .menu("Faces")),
            TutorialStep("The practice pictures are drawings, so the face tools won't find anyone here. On a real job: select pictures, then Faces > Identify Faces in Selected Pictures.",
                         anchor: .menu("Faces")),
            TutorialStep("Done! Faces need the AI models on the Mac; your admin sets them up."),
        ]))

        // 11
        lessons.append(TutorialLesson(id: "elvis", title: "Archives and Elvis", minutes: 4,
            blurb: "Old drives you can browse without plugging them in, and Elvis inside PhotoLab.", steps: [
            TutorialStep("Archives: every old drive indexed by Find Anything. Browse and search them even when the drive isn't plugged in. Read-only - nothing can change there. Click Archives.",
                         anchor: .sidebarPath(ArchiveCatalog.root), optional: true, check: { T.here.hasPrefix(ArchiveCatalog.root) }),
            TutorialStep("Elvis, the department's picture library, is in PhotoLab too: click Elvis in the sidebar (or Go > Elvis). It may ask for your Elvis login - or click Next to skip.\n\nWhile the tutorial runs, PhotoLab changes nothing in Elvis.",
                         anchor: .sidebarPath(ElvisCatalog.root), optional: true, check: { T.here.hasPrefix(ElvisCatalog.root) }),
            TutorialStep("Done! Elvis pictures open like any folder: thumbnails, previews and metadata, without downloading anything."),
        ]))

        // 12
        lessons.append(TutorialLesson(id: "plugins", title: "Plugins", minutes: 4,
            blurb: "The department's tools: Turnover, File Router, Export, InstaBinder and more.", steps: [
            TutorialStep("This button (bottom left) opens the Plugins: the department's own tools. Click it to see them, then click Next.",
                         anchor: .toolTip("Plugins"), prepare: { T.go(P.share, sheet: false) }),
            TutorialStep("Turnover checks a job before it is handed in (names, captions, selects) and walks you through the turnover. File Router sends jobs to Elvis. Export makes JPEGs and other formats. InstaBinder lays out binders.",
                         anchor: .toolTip("Plugins")),
            TutorialStep("Try Turnover on the practice job \u{201C}2026-01-15 Gala\u{201D} if you like. Sending to Elvis is switched off during the tutorial. Click Next when you're ready.",
                         optional: true),
            TutorialStep("Done! Your admin decides which plugins each Mac has."),
        ]))

        // 13: Settings, very simply
        lessons.append(TutorialLesson(id: "settings", title: "Settings, simply", minutes: 4,
            blurb: "The few settings worth knowing - and which ones to leave alone.", steps: [
            TutorialStep("Open Settings: press Cmd-, (Cmd and comma) - or PhotoLab > Settings.", anchor: .menu("PhotoLab"),
                         check: { (NSApp.delegate as? AppDelegate)?.settingsController?.window?.isVisible == true }),
            TutorialStep("Appearance = how PhotoLab looks: colours and text size. Click Appearance.", anchor: .settingsSection("appearance"),
                         check: { (NSApp.delegate as? AppDelegate)?.settingsController?.currentSectionID == "appearance" }),
            TutorialStep("Pick a colour theme you like - it changes right away. Then click Next.", anchor: .settingsPage),
            TutorialStep("Sidebar = which shortcuts are on the left. Click Sidebar.", anchor: .settingsSection("sidebar"),
                         check: { (NSApp.delegate as? AppDelegate)?.settingsController?.currentSectionID == "sidebar" }),
            TutorialStep("Contact Sheet = what is written under the thumbnails, and the names of the colour classes. Click Contact Sheet.",
                         anchor: .settingsSection("photo"), check: { (NSApp.delegate as? AppDelegate)?.settingsController?.currentSectionID == "photo" }),
            TutorialStep("Elvis = where Elvis is and your login. Ask your admin before changing it. Click Next.", anchor: .settingsSection("elvis")),
            TutorialStep("Everything else (General, Open With, Keys, Search Index, Storage, Network, Lockdown, Updates, Advanced) is for admins. You can leave it alone.\n\nTip: the search box at the top finds any setting by name.",
                         anchor: .settingsSection("advanced")),
            TutorialStep("Close Settings (the red button at its top left).", check: { (NSApp.delegate as? AppDelegate)?.settingsController?.window?.isVisible != true }),
            TutorialStep("Done! When in doubt, leave a setting as it is."),
        ]))

        // 14: on your own
        let finalFolder = join(P.share, "2026-03-01 Final")
        lessons.append(TutorialLesson(id: "final", title: "On your own", minutes: 10,
            blurb: "A small job from card to selects, without the bubbles telling you where to click.", steps: [
            TutorialStep("Your own job, no help this time:\n1. Make a folder \u{201C}2026-03-01 Final\u{201D} in Practice Share.\n2. Ingest the Practice Card into it.\n3. Give your 3 favourites 5 stars.\n4. Make a folder \u{201C}02 Selects\u{201D} inside it and move the 3 favourites there.\n\nPhotoLab checks as you go.",
                         prepare: { T.go(P.share, sheet: false) }, check: { T.exists(finalFolder) }),
            TutorialStep("Step 1 done. Now ingest the Practice Card into \u{201C}2026-03-01 Final\u{201D} (Cmd-G).",
                         check: { T.allFiles(under: finalFolder) >= 4 }),
            TutorialStep("Step 2 done. Now the 3 favourites: 5 stars, then a folder \u{201C}02 Selects\u{201D} inside \u{201C}2026-03-01 Final\u{201D}, and move them in.",
                         hint: "Contact Sheet (right view button), click a picture, press 5. New folder: Shift-Cmd-N. Then drag the pictures onto it.",
                         check: { T.files(in: join(finalFolder, "02 Selects")).filter { PhotoFormats.isImage($0) }.count >= 3 }),
            TutorialStep("That's a whole job, done by you. Congratulations - you're ready for the real thing!"),
        ]))
        return lessons
    }
}

extension Tutorial {
    /// The file's modification time (0: not there).
    static func modified(_ path: String) -> Double {
        let a = try? FileManager.default.attributesOfItem(atPath: path)
        return (a?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
    }
}
