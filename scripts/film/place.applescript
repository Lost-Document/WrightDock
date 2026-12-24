-- place.applescript App x y w h … : puts each app's front window there, the last one in front.
on run args
	with timeout of 10 seconds
		tell application "System Events"
			repeat with i from 1 to (count of args) by 5
				set p to process (item i of args)
				set visible of p to true
				tell window 1 of p
					set position to {(item (i + 1) of args) as integer, (item (i + 2) of args) as integer}
					try
						set size to {(item (i + 3) of args) as integer, (item (i + 4) of args) as integer}
					end try
				end tell
				set frontmost of p to true
				delay 0.25
			end repeat
		end tell
	end timeout
end run
