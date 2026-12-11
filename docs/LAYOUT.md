# Layout rework: the Contact Sheet view, a pane tree, drag-and-dock for everything

Agreed with the user on 2026-12-03. Built in four releases (below; 1 in alpha.100, 2-4 in alpha.101). Until the
last one is on main, anyone changing `BrowserWindowController`, `BrowserPane`, `BrowserPhoto`,
`WindowDocking`, `PathAndTabBars` (tabs), `AppDelegate.openContactSheet` or the saved-window format
(`SavedWindow` / `SavedPane`) should pull first, read this file and the newest CHANGES section, and
keep their change small there: these files are being rewritten.

## 1. Names and views (alpha.106: one thumbnail view again)

History, because this went back and forth: alpha.51 had one thumbnail view called Contact Sheet; alpha.93
called it Photo Mode; alpha.97 split "Contact Sheet" (the window) from "Photo Mode"; alpha.100 renamed Photo
Mode to Thumbnails and made Contact Sheet a third per-pane mode. Users were confused by Thumbnails vs
Contact Sheet, so **alpha.106 merges them again**: two views per pane, **List** and **Contact Sheet**
(Cmd-1 / Cmd-2). Internal names stay (`viewMode "photo"`, `BrowserPhoto`, `photoMode` keys). Saved "sheet"
and "grid" modes read as "photo".

## 2. The Contact Sheet view (alpha.106)

- It is the thumbnail view with everything it had: folders (double-click goes in), Back / Forward / Up, path
  bar, search, view buttons. From the old Contact Sheet mode it keeps: the tab bar is always shown,
  **Subfolders is per tab** (BrowserTab.recursive; going into another folder turns it off for that tab), and
  it takes "Open in Contact Sheet" (section 3). `BrowserPane.isContactSheet` = viewMode "photo" (not FTP).
- What it shows by default: everything (folders, pictures, every other type - `SheetInclude.defaultShown`
  true; the Include menu per pane). A RAW, its JPEG and its .xmp sidecar are one tile (Settings > Contact
  Sheet, `Prefs.hideJPEGTwins`, on by default).
- Drops on the thumbnails copy / move like the list (the alpha.88 Copy / Move - Open question is gone; only
  the empty combo sheet still opens what is dropped). Drops on a pane's bar open tabs (5b).
- Switching List <-> Contact Sheet keeps every tab (alpha.105): Back / Forward and Subfolders are kept per tab;
  in List a Subfolders tab shows its top folder plainly, back in the Contact Sheet Subfolders applies again.
- **Floating Contact Sheet window** (`BrowserWindowController.isFloatingSheet`): an ordinary window (full
  bar, view buttons, splits, docking) whose sidebar is always hidden (not remembered); its frame is
  remembered; Esc hides it (tabs kept); not reopened at launch. It counts as a floating sheet only while one
  of its panes shows a Contact Sheet (`sheetPane`: the focused one if it does, else the first).
- The combo window's middle column is the same Contact Sheet pane (full bar); the combo window still takes
  no docking.
- **Empty tabs** (alpha.107, user): in a Contact Sheet, + / Cmd-T open an empty tab (BrowserPane.emptySheet,
  a virtual place: nothing read or watched, no path shown); closing the last tab leaves one; closing that
  closes the pane or window. An empty tab in front takes the first folder given to it (showContactSheet,
  openAsTabs, the grid's Open-only drop); after that, grid drops copy / move.

## 3. Where "Open in Contact Sheet" goes

Space on a folder, Shift-Space on a file, right-click Open in Contact Sheet (and with All Subfolders,
Enclosing Folder), the crumb menu:

1. The request comes from a pane that is itself a Contact Sheet (Space on a folder tile in it too): a new
   tab in that pane.
2. The source pane's window has panes showing a Contact Sheet: a new tab in the best one, by position on screen -
   first a sheet to the right of the source pane that overlaps it vertically (nearest first), then any
   sheet to its right (nearest), then the nearest sheet anywhere.
3. Otherwise (and for requests with no source pane: the Dock icon, Find a Person, other apps): a
   floating sheet - the last active one, unless it is minimized or on another desktop
   (`!isOnActiveSpace`); then a visible one; a sheet hidden with Esc counts as available; if none
   qualifies, a new floating sheet on this desktop (a minimized one is not pulled back).

A folder already open in a tab of the receiving sheet goes to that tab (as before).

## 4. The pane tree (release 2)

- A window's panes form a tree of nested `NSSplitView`s (each split: vertical or horizontal, two or
  more children; leaves are panes). Closing a pane removes it; a split left with one child is replaced
  by that child.
- The automatic flip between side by side and stacked (when the window is narrow) goes away: every
  split keeps the direction it was made with.
- Two split buttons in each pane's bar: **Split Right** and **Split Down** (each opens a pane beside /
  under the focused one). Window > Arrange Side by Side / Stacked flips the split around the focused
  pane. At most 6 panes per window, docked sheets included.
- Tab / F5 / F6 go through the panes in reading order (top-left first).
- (alpha.156) Where dividers meet at right angles (T or cross) a dot handle moves them together
  (PaneCrossHandles.swift, a layer over the pane area; only the dots take clicks).
- Saved windows store the tree; windows saved before it (a flat list + stacked flag) are read as one
  split, so nobody loses a layout. Docked sheets are saved and reopened with their window (tabs and
  Subfolders flags); floating sheets are still not reopened.

## 5. Drag and dock (releases 3 and 4)

One drop engine for everything dragged. Drop targets inside a PhotoLab window (not the combo window):

- **the four edges of every pane** - a new pane beside / above / below it;
- **the four edges of the window's pane area** - a new pane across that whole side;
- **a tab bar** (or a window's top bar) - join as tabs.

A window dragged by its title bar must hold over a target a moment (0.35 s, as window docking before);
pane and tab drags light their target at once (Esc cancels). The lit area shows where the pane will go. What can be dragged:

| Dragged | Onto an edge | Onto a tab bar / top bar | Anywhere but a PhotoLab window on this desktop (alpha.140) |
|---|---|---|---|
| A floating sheet (title bar) | docked as a sheet pane, all its tabs | its tabs join that pane (sheet -> sheet; another floating sheet: tabs join, the dragged one closes) | stays where it is dropped |
| A normal window (title bar) | its panes, with their modes and tabs | its tabs join | - |
| A docked pane (its top bar) | moved there (same or another window) | its tabs join | undocked: a sheet becomes a floating sheet, a List / Thumbnails pane a new window (as Move Pane to New Window) |
| A tab | a new pane with that tab, **in the mode of the pane it came from** | joins that pane in that pane's mode (a Subfolders sheet tab into a list: rule of section 2); same bar = reorder | a sheet tab: a new floating sheet; a List / Thumbnails tab: a new window (as Move Tab to New Window) |

Only windows on the desktop (Space) in front take part: windows on other desktops are never lit or docked into
(alpha.140). Undocking a sheet while a floating sheet is already open makes a second floating sheet (the user
joins them by dragging one onto the other). The last tab dragged out of a pane closes the pane (or the
window, if it was its only pane). Esc in a docked sheet does nothing (Esc hides only a floating sheet).

## 5b. Files dropped on a pane's bar (alpha.105, user)

Files and folders dragged from anywhere (Finder, PhotoLab, other apps) onto a pane's tab bar or the
empty part of its bar open as tabs, in the pane's view: a folder a tab each, files their folder (one tab per
folder, the files selected). A folder already open in a tab: that tab. At most 20 tabs per drop. Never a
copy or a move (the drop answers "generic"/"link"). The path bar's folders keep their own drop (copy /
move into that folder). Folder or file is taken from the dragged URLs (folders end with "/"); only paths
without a URL (a big drag's names list) are looked at, off the main thread. Not the window title bar.

## 6. Releases

1. (alpha.100) Thumbnails rename; the third view button with the per-pane sheet mode; routing (section 3) with
   several floating sheets.
2. (alpha.101) The pane tree (section 4), Split Right / Split Down buttons, saved layouts converted.
3. (alpha.101) Drop targets for windows, floating sheets and panes (section 5, first three rows); joining sheets.
4. (alpha.101) Dragging tabs (section 5, last row).

All four are in (alpha.101): the files named at the top can be changed normally again once the user has
tested alpha.101 - check docs/CHANGES.md for fixes after it first.
