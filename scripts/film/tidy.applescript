-- Hides what's personal in Safari (its sidebar and favourites bar) and bars
-- that are only in the way, and says which, one "App|Menu item" a line. Given
-- those lines with Show for Hide, it shows them again.
on pick(app_, item_)
	tell application "System Events" to tell process app_
		set frontmost to true
		delay 0.4
		tell menu 1 of menu bar item "View" of menu bar 1
			if exists menu item item_ then
				click menu item item_
				return app_ & "|" & item_ & linefeed
			end if
		end tell
	end tell
	return ""
end pick
on run args
	with timeout of 20 seconds
		if (count of args) > 0 then
			set text item delimiters to "|"
			repeat with a in args
				pick(text item 1 of a, text item 2 of a)
			end repeat
			return
		end if
		set hid to ""
		repeat with i in {"Hide Sidebar", "Hide Favourites Bar", "Hide Favorites Bar"}
			set hid to hid & pick("Safari", i as text)
		end repeat
		repeat with i in {"Hide Markup Toolbar", "Hide Tab Bar", "Hide Toolbar"}
			set hid to hid & pick("Preview", i as text)
		end repeat
		tell application "System Events"
			set frontmost of process "TextEdit" to true
			delay 0.4
			keystroke "r" using command down -- its ruler
			-- A sum of our own, not your last one.
			set frontmost of process "Calculator" to true
			delay 0.5
			key code 53
			keystroke "28*3="
		end tell
		return hid
	end timeout
end run
