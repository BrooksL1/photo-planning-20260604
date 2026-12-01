-- Called after Lua checks the reviewed selection and membership.
-- "check" reads readiness only. Lua revalidates before the separate click.
on run argv
    set commandName to "Group into Stack"
    if (count of argv) > 0 then set commandName to item 1 of argv
    set checkOnly to false
    if (count of argv) > 1 then
        if item 2 of argv is not "check" then error "Unsupported Stack Helper mode."
        set checkOnly to true
    end if
    if commandName is not in {"Group into Stack", "Unstack", "Expand Stack", "Collapse Stack", "Move to Top of Stack"} then error "Unsupported Stack Helper command."
    tell application "System Events"
        set candidates to application processes whose bundle identifier is "com.adobe.LightroomClassicCC7"
        if (count of candidates) is not 1 then error "Lightroom Classic is not running."
        set lr to item 1 of candidates
        if not (frontmost of lr) then error "Keep Lightroom Classic in the foreground."
        tell lr
            try
                set stackCommand to menu item commandName of menu 1 of menu item "Stacking" of menu 1 of menu bar item "Photo" of menu bar 1
                set available to enabled of stackCommand
            on error errorText number errorNumber
                if checkOnly and errorNumber is -1728 then error "PAIR_STACK_NOT_READY: " & commandName & " menu is not yet available: " & errorText
                error errorText number errorNumber
            end try
            if not available then
                if checkOnly then error "PAIR_STACK_NOT_READY: " & commandName & " is disabled for the current selection."
                error commandName & " is unavailable. Use Library Grid with All Photographs or a folder source."
            end if
            if not checkOnly then click stackCommand
        end tell
    end tell
end run
