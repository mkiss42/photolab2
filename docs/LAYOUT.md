# Layout rework: Thumbnails, docked Contact Sheets, a pane tree, drag-and-dock for everything

Agreed with the user on 2026-12-03. Built in four releases (below; 1 in alpha.100, 2-4 in alpha.101). Until the
last one is on main, anyone changing `BrowserWindowController`, `BrowserPane`, `BrowserPhoto`,
`WindowDocking`, `PathAndTabBars` (tabs), `AppDelegate.openContactSheet` or the saved-window format
(`SavedWindow` / `SavedPane`) should pull first, read this file and the newest CHANGES section, and
keep their change small there: these files are being rewritten.

## 1. Names

- "Photo Mode" is now **Thumbnails** in every user-visible text (View > as Thumbnails, the view
  button's tooltip, the status menu, Settings > Thumbnails, log lines). Internal names stay
  (`viewMode "photo"`, `BrowserPhoto`, `photoMode` keys), as with earlier renames.
- **Contact Sheet** stays the name of the sheet: floating (its own window) or docked (a pane in
  Contact Sheet mode).

## 2. Three view modes per pane

A pane has three buttons (Cmd-1 / Cmd-2 / Cmd-3): **List**, **Thumbnails**, **Contact Sheet**.

- Contact Sheet mode is the floating sheet's behaviour moved from the window to the pane: tabs always
  shown, no folders, no Back / Forward / Up, no path bar or search (the read-only path field instead),
  Subfolders per tab, the Include menu without Folders. A docked sheet also shows the three view
  buttons and the close-pane button; the floating sheet window does not show the view buttons.
- Switching modes keeps **every tab** (alpha.105, user; alpha.100-104 kept only the front one). A pane
  has one set of tabs; the mode only changes how they behave.
  - Each tab keeps its Back / Forward while it is a sheet tab (unused there, back in List).
  - Each tab keeps its Subfolders switch in List (unused: the list shows its top folder plainly, with the
    usual triangles); back in the Contact Sheet it is on again.
  - Thumbnails' "Include subfolders" and the front tab's Subfolders carry across both ways.
- Internally: `BrowserPane.isContactSheet` becomes the pane's own state (viewMode "sheet"), no longer
  asked of the window. A floating contact sheet window is a window whose one pane is fixed in sheet
  mode. The combo window is left as it is for now (no docking into or out of it).

## 3. Where "Open in Contact Sheet" goes

Space on a folder, Shift-Space on a file, right-click Open in Contact Sheet (and with All Subfolders,
Enclosing Folder), the crumb menu:

1. The request comes from a pane that is itself a Contact Sheet: a new tab in that pane.
2. The source pane's window has docked sheets: a new tab in the best one, by position on screen -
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

| Dragged | Onto an edge | Onto a tab bar / top bar | Outside every window |
|---|---|---|---|
| A floating sheet (title bar) | docked as a sheet pane, all its tabs | its tabs join that pane (sheet -> sheet; another floating sheet: tabs join, the dragged one closes) | stays where it is dropped |
| A normal window (title bar) | its panes, with their modes and tabs | its tabs join | - |
| A docked pane (its top bar) | moved there (same or another window) | its tabs join | undocked: a sheet becomes a floating sheet, a List / Thumbnails pane a new window (as Move Pane to New Window) |
| A tab | a new pane with that tab, **in the mode of the pane it came from** | joins that pane in that pane's mode (a Subfolders sheet tab into a list: rule of section 2); same bar = reorder | a sheet tab: a new floating sheet; a List / Thumbnails tab: a new window (as Move Tab to New Window) |

Undocking a sheet while a floating sheet is already open makes a second floating sheet (the user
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
