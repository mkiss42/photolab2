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
        func settingsSection(_ id: String) -> Bool { return (NSApp.delegate as? AppDelegate)?.settingsController?.currentSectionID == id }
        var settingsOpen: Bool { return (NSApp.delegate as? AppDelegate)?.settingsController?.window?.isVisible == true }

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
            TutorialStep("Go back to where you were: press Cmd-[ (or choose Back in the Go menu, up in the menu bar).", anchor: .menu("Go"), check: { T.at(P.gala) }),
            TutorialStep("Tabs work like in a web browser. Open a new tab: press Cmd-T (File menu > New Tab).", anchor: .menu("File"),
                         check: { (T.pane?.tabs.count ?? 1) >= 2 }),
            TutorialStep("Close that tab again: press Cmd-W.", check: { (T.pane?.tabs.count ?? 2) == 1 }),
            TutorialStep("Handy: copy where a file is, to paste in an email or a chat. Click \u{201C}Notes.txt\u{201D} once, then press Option-Cmd-C (Edit > Copy Path).",
                         anchor: .file("Notes.txt"), prepare: { T.go(P.gala, sheet: false) },
                         check: { (NSPasteboard.general.string(forType: .string) ?? "").hasSuffix("/Notes.txt") }),
            TutorialStep("Done! Now you can find your way around PhotoLab."),
        ]))

        // 2 (alpha.169, user): panes - side by side and stacked
        let splitsOff = !Prefs.allowSideBySide || !Prefs.allowStacked
        lessons.append(TutorialLesson(id: "panes", title: "Working with panes", minutes: 6,
            blurb: "Two or more folders in one window: side by side, one above the other, moving files between them.", steps: [
            TutorialStep("Panes show several folders in one window - handy for moving files between a job and a backup, or comparing two folders." + (splitsOff ? "\n\n(Splitting is switched off in this Mac's Settings, so some steps may not work - Skip them.)" : ""),
                         prepare: { T.go(P.gala, sheet: false) }),
            TutorialStep("Click Split Right (this button above the files): a second pane opens beside the first.", anchor: .toolTip("Split Right"),
                         optional: !Prefs.allowSideBySide, check: { T.hasSideBySide }),
            TutorialStep("Each pane shows its own folder. Click in the right-hand pane, then click \u{201C}Backup Drive\u{201D} in the sidebar.",
                         anchor: .sidebarPath(P.backup), hint: "The pane you clicked last is the one the sidebar opens folders in.",
                         check: { T.anyPane(at: P.backup) && T.anyPane(at: P.gala) }),
            TutorialStep("Copy between panes: hold Option and drag \u{201C}Notes.txt\u{201D} from the Gala pane onto the Backup Drive pane. (Without Option it would be moved instead.)",
                         hint: "Start dragging Notes.txt, press Option (alt), let go over the other pane.",
                         check: { T.exists(join(P.backup, "Notes.txt")) }),
            TutorialStep("Now one above the other: click Split Down (the button next to Split Right) in a pane: a new pane opens underneath.",
                         anchor: .toolTip("Split Down"), optional: !Prefs.allowStacked, check: { T.hasStacked }),
            TutorialStep("Drag the line between two panes to give one more room. Where lines meet, the round dot moves both at once. Click Next when you've tried it."),
            TutorialStep("Close the extra panes: click the \u{00D7} in a pane's bar (or Window > Close Pane, Control-Cmd-W) until one pane is left.",
                         anchor: .toolTip("Close this pane"), check: { (T.window?.panes.count ?? 2) == 1 }),
            TutorialStep("Done! Split Right for side by side, Split Down for one above the other - mix them as you like (up to 6 panes)."),
        ]))

        // 3
        lessons.append(TutorialLesson(id: "look", title: "Looking at files", minutes: 5,
            blurb: "List or Contact Sheet, the preview (Space), zooming, several pictures at once.", steps: [
            TutorialStep("These two buttons switch the view. Click the right one: the Contact Sheet shows pictures as thumbnails.",
                         anchor: .viewButtons, prepare: { T.go(P.raw, sheet: false) }, check: { T.inSheet }),
            TutorialStep("Drag this slider to make the thumbnails bigger or smaller. Then click Next.", anchor: .toolTip("Thumbnail size")),
            TutorialStep("Click the picture \u{201C}Gala_0003\u{201D} (the cake) and press the Space bar.", anchor: .file("Gala_0003.NEF"),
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

        // 4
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
            TutorialStep("Copy instead of move: hold the Option key while you drag \u{201C}Notes.txt\u{201D} onto the folder \u{201C}03 Paperwork\u{201D}. A green + means it is a copy.",
                         anchor: .file("Notes.txt"), hint: "Start dragging, then press Option (alt) and keep it down until you let go.",
                         check: { T.exists(join(P.paperwork, "Notes.txt")) && T.exists(join(P.gala, "Notes.txt")) }),
            TutorialStep("Oops: put the folder \u{201C}Rejects\u{201D} in the Trash. Click it and press Cmd-Delete.", anchor: .file("Rejects"),
                         check: { !T.exists(join(P.gala, "Rejects")) }),
            TutorialStep("Changed your mind? Press Cmd-Z (Edit menu > Undo): it comes back from the Trash.", anchor: .menu("Edit"),
                         check: { T.exists(join(P.gala, "Rejects")) }),
            TutorialStep("Done! PhotoLab never deletes for good and never writes over a file: the Trash and Undo always have your back."),
        ]))

        // 5 (alpha.169, user: works whether "one row" is on or off on this Mac - on for the lesson, put back after)
        lessons.append(TutorialLesson(id: "pairs", title: "RAW + JPEG pairs", minutes: 4,
            blurb: "Why a RAW, its JPEG and its sidecar are one row, and how they stay together.", steps: [
            TutorialStep("Cameras often save each picture twice: a RAW file (.NEF) and a JPEG; the metadata goes in a sidecar (.xmp). PhotoLab can show the three as ONE row - see the Ext column.\n\n(If that is switched off on your Mac, it is on for this lesson and goes back as it was at the end: Settings > Metadata.)",
                         anchor: .file("Gala_0001.NEF"), prepare: { T.go(P.raw, sheet: false) }),
            TutorialStep("Rename the pair: click \u{201C}Gala_0001\u{201D}, press Return, type Gala_Opening_0001 and press Return. All its files get the new name.",
                         anchor: .file("Gala_0001.NEF"),
                         check: { T.exists(join(P.raw, "Gala_Opening_0001.NEF")) && T.exists(join(P.raw, "Gala_Opening_0001.JPG")) }),
            TutorialStep("Put the pair \u{201C}Gala_0002\u{201D} in the Trash: click it and press Cmd-Delete. Its files go together.", anchor: .file("Gala_0002.NEF"),
                         check: { !T.exists(join(P.raw, "Gala_0002.NEF")) && !T.exists(join(P.raw, "Gala_0002.JPG")) }),
            TutorialStep("And back: press Cmd-Z. They return together.", anchor: .menu("Edit"),
                         check: { T.exists(join(P.raw, "Gala_0002.NEF")) && T.exists(join(P.raw, "Gala_0002.JPG")) }),
            TutorialStep("Done! Pairs are renamed, moved, copied and put in the Trash together - nothing gets separated."),
        ], onEnter: { Tutorial.setsOnForLesson() }, onLeave: { Tutorial.setsBack() }))

        // 6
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

        // 7
        lessons.append(TutorialLesson(id: "meta", title: "Captions and metadata", minutes: 5,
            blurb: "Edit Metadata (key I), writing a caption, File Info beside the preview.", steps: [
            TutorialStep("Click \u{201C}Portrait_004\u{201D} and press I: Edit Metadata opens.", anchor: .file("Portrait_004.JPG"),
                         hint: "I like Ice-cream - the letter, no other key.", prepare: { T.go(P.portraits, sheet: true) },
                         check: { T.windowOpen("Edit Metadata") }),
            TutorialStep("Change the caption, for example to: A practice portrait in the studio. Then click Apply.", anchor: .window("Edit Metadata"),
                         prepare: { baseline = Int(Tutorial.modified(join(P.portraits, "Portrait_004.JPG"))) },
                         check: { Int(Tutorial.modified(join(P.portraits, "Portrait_004.JPG"))) != baseline }),
            TutorialStep("Close the Edit Metadata window: press Cmd-W (or its close button, top left of that window).", check: { !T.windowOpen("Edit Metadata") }),
            TutorialStep("Metadata menu > File Info in Preview shows a picture's details beside the preview. Turn it on, select a picture and press Space to see. Then click Next.",
                         anchor: .menu("Metadata")),
            TutorialStep("Done! Captions, keywords and credits travel with the picture wherever it goes."),
        ]))

        // 8 (alpha.169, user: the Rename window opens on Replace Text - Format is chosen first)
        lessons.append(TutorialLesson(id: "batch", title: "Many files at once", minutes: 5,
            blurb: "Selecting all, renaming a whole folder with a name and a number, replacing part of names.", steps: [
            TutorialStep("Select everything here: press Cmd-A.", anchor: .files, prepare: { T.go(P.raw, sheet: false) },
                         check: { T.selectedNames.count >= 8 }),
            TutorialStep("Rename them all at once: choose Rename in the File menu.", anchor: .menu("File"),
                         prepare: { startNames = Set(T.files(in: P.raw)) }, check: { T.sheetOpen || T.chose("Rename") }),
            TutorialStep("At the top, \u{201C}Rename by:\u{201D} says Replace Text. Click it and choose \u{201C}Format (name + number)\u{201D}.\n\nThen type Gala_Night_ as the name: PhotoLab adds 001, 002, 003... The list shows the new names before anything changes. Click Rename.",
                         hint: "Rename by: is the first menu in the Rename window.",
                         check: { !T.sheetOpen && Set(T.files(in: P.raw)).subtracting(startNames).count >= 3 }),
            TutorialStep("The same window changes just a part of many names: Rename by \u{201C}Replace Text\u{201D}, for example Night into Party. Try it if you like, then click Next.",
                         optional: true),
            TutorialStep("Done! A whole shoot renamed in seconds - and Cmd-Z undoes it in one go."),
        ]))

        // 9
        lessons.append(TutorialLesson(id: "search", title: "Finding things", minutes: 4,
            blurb: "Searching by name, filtering a folder, AI Search by what is in a picture.", steps: [
            TutorialStep("Search: press Shift-Cmd-F, type Notes and press Return. PhotoLab looks in this folder and every folder inside it.",
                         anchor: .menu("File"), prepare: { T.go(P.share, sheet: false) }, check: { T.pane?.lastSummary != nil || T.pane?.searchEngine != nil }),
            TutorialStep("Go back to the Gala folder with the sidebar or Cmd-[. There, Cmd-F filters: type 00 and only names with 00 stay. Click Next.",
                         anchor: .sidebarPath(P.share)),
            TutorialStep("AI Search (File menu > AI Search) finds pictures by what is in them - try \u{201C}cake\u{201D}. It needs the AI models on this Mac; if it says they are missing, just click Next.",
                         anchor: .menu("File"), optional: true, check: { T.chose("AI Search") }),
            TutorialStep("Done! Name, contents, or what's in the picture - PhotoLab finds it."),
        ]))

        // 10 (alpha.169, user: the Metadata Template is part of an ingest; the backup copy spelled out)
        func ingestedWithCaption() -> Bool {
            guard let e = FileManager.default.enumerator(atPath: P.share) else { return false }
            while let f = e.nextObject() as? String {
                guard Paths.lastComponent(f).hasPrefix("DSC_"), f.uppercased().hasSuffix(".JPG") else { continue }
                if !Tutorial.xmpText(join(P.share, f), "dc:description").isEmpty || !Tutorial.xmpText(join(P.share, f), "dc:description[1]").isEmpty { return true }
            }
            return false
        }
        lessons.append(TutorialLesson(id: "ingest", title: "Ingest a card", minutes: 8,
            blurb: "Filling in the job's IPTC template, then copying a memory card into the job with a backup copy.", steps: [
            TutorialStep("A real ingest starts with the job's IPTC template - the captions and credits every picture gets. Open it: press Shift-Cmd-I (Metadata menu > Metadata Template).",
                         anchor: .menu("Metadata"), prepare: { T.go(P.share, sheet: false) }, check: { T.windowOpen("Metadata Template") }),
            TutorialStep("At the top, \u{201C}Preset:\u{201D} - choose \u{201C}\(Tutorial.practicePreset)\u{201D}. It fills in the department's standard fields (photographer, contact, location...).",
                         anchor: .window("Metadata Template"), hint: "The Preset menu is at the top of the Metadata Template window.",
                         check: { Prefs.metadataTemplate.values["creator"] == "Practice Photographer" }),
            TutorialStep("Now the parts that change with every job:\n\u{2022} Supplemental Categories: Event, then Practice Gala\n\u{2022} Headline: Practice Gala\n\u{2022} Description / Caption: Guests at the practice gala.\nMake sure their boxes are ticked, then close the window (Cmd-W) - it keeps what you typed.",
                         anchor: .window("Metadata Template"),
                         check: {
                             let v = Prefs.metadataTemplate.values
                             return !T.windowOpen("Metadata Template") && !(v["caption"] ?? "").isEmpty && !(v["headline"] ?? "").isEmpty && !(v["suppCategories"] ?? "").isEmpty
                         }),
            TutorialStep("Now Ingest: press Cmd-G (File menu > Ingest).", anchor: .menu("File"), check: { T.windowOpen("Ingest") }),
            TutorialStep("Fill in Ingest, top to bottom:\n\u{2022} Copy from: tick \u{201C}Practice Card\u{201D}\n\u{2022} Copy to: Choose\u{2026} > PhotoLab Practice > Practice Share\n\u{2022} Tick \u{201C}Also copy to:\u{201D}, then its Choose\u{2026} > Backup Drive - the backup copy\n\u{2022} Metadata: \u{201C}Metadata Template\u{201D} - the template you just filled in\nThen click Ingest.",
                         anchor: .window("Ingest"),
                         hint: "Every folder is in PhotoLab Practice, in your home folder (Backup Drive is also in the sidebar). Leave the other settings as they are.",
                         prepare: { baseline = T.allFiles(under: P.share) },
                         check: { T.allFiles(under: P.share) >= baseline + 4 && T.allFiles(under: P.backup) >= 4 }),
            TutorialStep("Check the result: the card's pictures are in Practice Share, with a second copy on Backup Drive - and each one has your caption. Close Ingest, then click Next.",
                         anchor: .sidebarPath(P.backup), optional: true, check: { ingestedWithCaption() }),
            TutorialStep("Done! Template first, then Ingest. Ingest never wipes a card unless you ask, and only after every copy is checked."),
        ], onEnter: { Tutorial.templateAside() }, onLeave: { Tutorial.templateBack() }))

        // 11
        lessons.append(TutorialLesson(id: "elvis", title: "Archives and Elvis", minutes: 4,
            blurb: "Old drives you can browse without plugging them in, and Elvis inside PhotoLab.", steps: [
            TutorialStep("Archives: every old drive indexed by Find Anything. Browse and search them even when the drive isn't plugged in. Read-only - nothing can change there. Click Archives.",
                         anchor: .sidebarPath(ArchiveCatalog.root), optional: true, check: { T.here.hasPrefix(ArchiveCatalog.root) }),
            TutorialStep("Elvis, the department's picture library, is in PhotoLab too: click Elvis in the sidebar (or Go > Elvis). It may ask for your Elvis login - or click Next to skip.\n\nWhile the tutorial runs, PhotoLab changes nothing in Elvis.",
                         anchor: .sidebarPath(ElvisCatalog.root), optional: true, check: { T.here.hasPrefix(ElvisCatalog.root) }),
            TutorialStep("Done! Elvis pictures open like any folder: thumbnails, previews and metadata, without downloading anything."),
        ]))

        // 12 (alpha.169, user: Turnover's check on the practice job finds the one empty Headline; fixed in PhotoLab)
        let flagged = join(P.selects, P.emptyHeadlinePicture)
        lessons.append(TutorialLesson(id: "plugins", title: "Plugins and Turnover", minutes: 7,
            blurb: "The department's tools; Turnover's check on a job, and fixing what it finds.", steps: [
            TutorialStep("This button (bottom left) opens the Plugins: the department's own tools. Click it, then click Turnover.",
                         anchor: .toolTip("Plugins"), prepare: { T.go(P.share, sheet: false) }, check: { T.appWindowOpen("Turnover") }),
            TutorialStep("Turnover checks a job before it is handed in. Give it the practice job: drag the folder \u{201C}2026-01-15 Gala\u{201D} from the PhotoLab window onto Turnover, and let it check. Click Next when you see what it found.",
                         anchor: .file("2026-01-15 Gala")),
            TutorialStep("It found one thing: the Headline is empty in 02 Selects \u{203A} \(P.emptyHeadlinePicture). Fix it in PhotoLab: click that picture, press I, type Practice Gala as the Headline and click Apply.",
                         anchor: .file(P.emptyHeadlinePicture), hint: "Edit Metadata opens with the I key; the Headline is near the top.",
                         prepare: { T.go(P.selects, sheet: false) }, check: { !Tutorial.xmpText(flagged, "photoshop:Headline").isEmpty }),
            TutorialStep("Back in Turnover, check again (Rescan): nothing left to fix. (Sending the job to Elvis is switched off during the tutorial - stop here.) Click Next.",
                         optional: true),
            TutorialStep("Other plugins: File Router sends jobs to Elvis, Export makes JPEGs and other formats, InstaBinder lays out binders (next lesson)."),
            TutorialStep("Done! Your admin decides which plugins each Mac has."),
        ]))

        // 13 (alpha.169, user): InstaBinder
        lessons.append(TutorialLesson(id: "instabinder", title: "InstaBinder", minutes: 6,
            blurb: "Laying out binder pages: pictures as pages, two or more on a page, order, Outs.", steps: [
            TutorialStep("InstaBinder lays out binder pages. Open it: the Plugins button, then InstaBinder.", anchor: .toolTip("Plugins"),
                         prepare: { T.go(P.selects, sheet: true) }, check: { T.appWindowOpen("InstaBinder") }),
            TutorialStep("Drag three pictures from 02 Selects (in the PhotoLab window) into InstaBinder's pages: each picture becomes a page. Click Next.",
                         anchor: .files),
            TutorialStep("Two on a page: drag one more picture onto the left or right half of a page - it lands beside the picture there. Onto the top or bottom half: one above the other. Click Next."),
            TutorialStep("Drag a page to change the order (a line shows where it lands). Press Delete to move a page to Outs - nothing is deleted, drag it back any time. Space shows a page big. Click Next."),
            TutorialStep("Export makes the binder: the InDesign file, IDML and PDFs. It needs InDesign on the Mac - keep that for a real job. Click Next."),
            TutorialStep("Done! The page you see in InstaBinder is exactly the page that prints."),
        ]))

        // 14: Settings, very simply (alpha.169, user: the bubbles on the left, pointing right - not over the page)
        lessons.append(TutorialLesson(id: "settings", title: "Settings, simply", minutes: 4,
            blurb: "The few settings worth knowing - and which ones to leave alone.", steps: [
            TutorialStep("Open Settings: press Cmd-, (Cmd and comma) - or the PhotoLab menu > Settings.", anchor: .menu("PhotoLab"), check: { settingsOpen }),
            TutorialStep("Appearance = how PhotoLab looks: colours and text size. Click Appearance.", anchor: .settingsSection("appearance"), side: .left,
                         check: { settingsSection("appearance") }),
            TutorialStep("Pick a colour theme you like - it changes right away. Then click Next.", anchor: .settingsSection("appearance"), side: .left),
            TutorialStep("Sidebar = which shortcuts are on the left. Click Sidebar.", anchor: .settingsSection("sidebar"), side: .left,
                         check: { settingsSection("sidebar") }),
            TutorialStep("Contact Sheet = what is written under the thumbnails, and the names of the colour classes. Click Contact Sheet.",
                         anchor: .settingsSection("photo"), side: .left, check: { settingsSection("photo") }),
            TutorialStep("Elvis = where Elvis is and your login. Ask your admin before changing it. Click Next.", anchor: .settingsSection("elvis"), side: .left),
            TutorialStep("Everything else (General, Open With, Keys, Search Index, Storage, Network, Lockdown, Updates, Advanced) is for admins. You can leave it alone.\n\nTip: the search box at the top finds any setting by name.",
                         anchor: .settingsSection("advanced"), side: .left),
            TutorialStep("Close Settings: press Cmd-W (or its close button, top left of the Settings window).", check: { !settingsOpen }),
            TutorialStep("Done! When in doubt, leave a setting as it is."),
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
