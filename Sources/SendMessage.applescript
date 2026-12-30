use framework "Foundation"
use scripting additions
set submitted to false
try
    set packet to current application's NSFileHandle's fileHandleWithStandardInput()'s readDataToEndOfFile()
    set fields to current application's NSJSONSerialization's JSONObjectWithData:packet options:0 |error|:(missing value)
    set destination to (fields's objectForKey:"handle") as text
    set modeName to (fields's objectForKey:"mode") as text
    set messageBody to (fields's objectForKey:"text") as text
    set photoPaths to (fields's objectForKey:"photos") as list
    set photoFiles to {}
    repeat with photoPath in photoPaths
        set end of photoFiles to (POSIX file (photoPath as text)) as alias
    end repeat
    tell application id "com.apple.MobileSMS"
        with timeout of 20 seconds
            set imAccount to first account whose service type is iMessage
            set recipientRef to participant destination of imAccount
            if (handle of recipientRef) is not destination then return "mismatch"
            if modeName is "check" then return "verified"
            if modeName is not "send" then return "unavailable"
            if messageBody is "" and (count of photoFiles) is 0 then return "unavailable"
            set submitted to true
            repeat with photoFile in photoFiles
                send (contents of photoFile) to recipientRef
            end repeat
            if messageBody is not "" then send messageBody to recipientRef
        end timeout
    end tell
    return "accepted"
on error errText number errCode
    if submitted then return "unknown"
    if errCode is -1743 then return "denied"
    return "unavailable"
end try
