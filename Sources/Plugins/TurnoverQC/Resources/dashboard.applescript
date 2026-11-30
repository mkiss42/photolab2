-- Arguments: probe, open, check, fill, retry and diag page scripts, the board's address ("" if not
-- known), "" (was the login file) and the ready page script.
-- Answers "OK|<json>" or "ERR|<code>|<detail>".
on run argv
	set probeJS to item 1 of argv
	set openJS to item 2 of argv
	set checkJS to item 3 of argv
	set fillJS to item 4 of argv
	set retryJS to item 5 of argv
	set diagJS to item 6 of argv
	set boardURL to item 7 of argv
	set readyJS to item 9 of argv
	-- PhotoLab's plugin puts the login script here (the script reaches osascript on its input, so the
	-- login is never in a file or on a command line); "" when no login is saved
	set loginJS to __LOGIN_JS__

	-- Chrome closed: open it (only when we know where the board is)
	if application "Google Chrome" is not running then
		if boardURL is "" then return "ERR|nochrome|"
		tell application "Google Chrome" to activate
		repeat 80 times
			delay 0.25
			set n to 0
			try
				tell application "Google Chrome" to set n to count of windows
			end try
			if n > 0 then exit repeat
		end repeat
		delay 1
	end if

	tell application "Google Chrome"
		set winId to missing value
		set tabId to missing value
		set tabIdx to 0
		set weakWin to missing value
		set weakTab to missing value
		set weakIdx to 0
		-- true when the board's page is (re)loading now: a fresh board takes a while before ADD NEW works
		set freshPage to false

		-- 1. the board's address: found without asking the page anything, so it works even when
		--    Chrome has put the tab to sleep
		if boardURL is not "" then
			repeat with w in windows
				set i to 0
				repeat with t in tabs of w
					set i to i + 1
					set u to ""
					try
						set u to URL of t
					end try
					if u starts with boardURL then
						set winId to id of w
						set tabId to id of t
						set tabIdx to i
						exit repeat
					end if
				end repeat
				if winId is not missing value then exit repeat
			end repeat
		end if

		-- 2. the tab showing in each window, front window first
		if winId is missing value then
			repeat with w in windows
				set r to missing value
				try
					with timeout of 3 seconds
						set r to execute (active tab of w) javascript probeJS
					end timeout
				on error errMsg
					if errMsg contains "JavaScript" then return "ERR|jsoff|" & errMsg
				end try
				if r is "strong" then
					set winId to id of w
					set tabId to id of (active tab of w)
					set tabIdx to active tab index of w
					exit repeat
				end if
				if r is "weak" and weakWin is missing value then
					set weakWin to id of w
					set weakTab to id of (active tab of w)
					set weakIdx to active tab index of w
				end if
			end repeat
		end if

		-- 3. every tab; a sleeping tab doesn't answer, so each one gets 2 seconds
		if winId is missing value then
			repeat with w in windows
				set i to 0
				repeat with t in tabs of w
					set i to i + 1
					set r to missing value
					try
						with timeout of 2 seconds
							set r to execute t javascript probeJS
						end timeout
					on error errMsg
						if errMsg contains "JavaScript" then return "ERR|jsoff|" & errMsg
					end try
					if r is "strong" then
						set winId to id of w
						set tabId to id of t
						set tabIdx to i
						exit repeat
					end if
					if r is "weak" and weakWin is missing value then
						set weakWin to id of w
						set weakTab to id of t
						set weakIdx to i
					end if
				end repeat
				if winId is not missing value then exit repeat
			end repeat
		end if
		if winId is missing value and weakWin is not missing value then
			set winId to weakWin
			set tabId to weakTab
			set tabIdx to weakIdx
		end if

		-- 4. not open anywhere: open the board's address in a new tab (or a new window)
		if winId is missing value then
			if boardURL is "" then return "ERR|nodash|"
			set freshPage to true
			if (count of windows) is 0 then
				set nw to make new window
				set winId to id of nw
				set URL of active tab of nw to boardURL
				set tabId to id of (active tab of nw)
				set tabIdx to active tab index of nw
			else
				set fw to front window
				set nt to make new tab at end of tabs of fw with properties {URL:boardURL}
				set winId to id of fw
				set tabId to id of nt
				set tabIdx to count of tabs of fw
			end if
		end if

		-- show the tab (this also wakes it), bring its window forward, let it finish loading
		set dw to window id winId
		try
			set active tab index of dw to tabIdx
			set index of dw to 1
		end try
		activate
		if my waitLoad(winId, tabId) then set freshPage to true
		set r to my runJS(winId, tabId, probeJS, 10)
		if r is "JSOFF" then return "ERR|jsoff|"
		if r is "NOANSWER" then return "ERR|asleep|"

		-- 5. a login page: log in with the saved login
		if r is "login" then
			if loginJS is "" then return "ERR|needlogin|"
			set lr to my runJS(winId, tabId, loginJS, 10)
			if lr is not "submitted" then return "ERR|loginform|" & lr
			set freshPage to true
			delay 1.5
			my waitLoad(winId, tabId)
			delay 0.5
			my waitLoad(winId, tabId)
			set r to my runJS(winId, tabId, probeJS, 10)
			if r is "login" then return "ERR|loginfail|"
		end if

		-- 6. somewhere else (e.g. the suite's start page after logging in): go to the board
		if r is not "strong" and r is not "weak" then
			if boardURL is "" then return "ERR|nodash|"
			set URL of (tab id tabId of dw) to boardURL
			set freshPage to true
			delay 1
			my waitLoad(winId, tabId)
			set r to my runJS(winId, tabId, probeJS, 10)
			if r is "login" then return "ERR|loginfail|"
			if r is not "strong" and r is not "weak" then return "ERR|notboard|"
		end if

		-- 7. wait (up to 45 s) until the board has finished starting up: a board that has just
		--    loaded is busy for a while and ignores ADD NEW until it is done
		set waitNote to ""
		set t0 to my nowDate()
		repeat
			set readyAns to my runJS(winId, tabId, readyJS, 3)
			if readyAns is "ready" then exit repeat
			if readyAns is not missing value then set waitNote to readyAns
			if ((my nowDate()) - t0) > 45 then exit repeat
			delay 0.5
		end repeat
		if readyAns is "ready" and waitNote is not "" then delay 0.8

		-- 8. click ADD NEW. A board that has just loaded can ignore the click until it has fetched all
		--    its data (15 s or more), so keep clicking every 4 s - for up to 60 s on a fresh page,
		--    15 s on a board that was already open - alternating the two ways of clicking
		set o to my runJS(winId, tabId, openJS, 10)
		if o is "nobutton" then return "ERR|nobutton|"
		if o is "NOANSWER" then return "ERR|asleep|"
		if o is "clicked" then
			set opened to false
			set clicks to 1
			set limitSecs to 15
			if freshPage then set limitSecs to 60
			set nextClick to 4
			set t1 to my nowDate()
			repeat
				delay 0.25
				if (my runJS(winId, tabId, checkJS, 3)) is "open" then
					set opened to true
					exit repeat
				end if
				set el to (my nowDate()) - t1
				if el > limitSecs then exit repeat
				if el >= nextClick then
					set clicks to clicks + 1
					if (clicks mod 2) is 0 then
						my runJS(winId, tabId, retryJS, 3)
					else
						my runJS(winId, tabId, openJS, 3)
					end if
					set nextClick to el + 4
				end if
			end repeat
			if not opened then
				set d to my runJS(winId, tabId, diagJS, 5)
				if d is missing value or d is "NOANSWER" then set d to "page not answering"
				set d to d & "; clicked " & clicks & " times over " & limitSecs & " s"
				if freshPage then set d to d & " (fresh page)"
				if readyAns is not "ready" then set d to d & "; never ready (" & waitNote & ")"
				return "ERR|noopen|" & d
			end if
			delay 0.4
		end if
		set res to my runJS(winId, tabId, fillJS, 10)
		if res is missing value or res is "NOANSWER" then return "ERR|error|no answer from the page"
		return "OK|" & res
	end tell
end run

-- runs a page script; "NOANSWER" when the tab doesn't answer in time, "JSOFF" when Chrome refuses
on runJS(winId, tabId, js, secs)
	tell application "Google Chrome"
		try
			with timeout of secs seconds
				return execute (tab id tabId of window id winId) javascript js
			end timeout
		on error errMsg
			if errMsg contains "JavaScript" then return "JSOFF"
			return "NOANSWER"
		end try
	end tell
end runJS

-- waits (up to 30 s) for the tab to finish loading; true if it was loading
on waitLoad(winId, tabId)
	set sawLoading to false
	tell application "Google Chrome"
		delay 0.5
		repeat 120 times
			set busy to false
			try
				set busy to loading of (tab id tabId of window id winId)
			end try
			if not busy then exit repeat
			set sawLoading to true
			delay 0.25
		end repeat
	end tell
	return sawLoading
end waitLoad

-- the clock (kept outside the Chrome block)
on nowDate()
	return current date
end nowDate
