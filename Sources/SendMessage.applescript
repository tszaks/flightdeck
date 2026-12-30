use framework "Foundation"
use scripting additions
set submitted to false
try
    set packet to current application's NSFileHandle's fileHandleWithStandardInput()'s readDataToEndOfFile()
    set fields to current application's NSJSONSerialization's JSONObjectWithData:packet options:0 |error|:(missing value)
    set destination to (fields's objectForKey:"handle") as text
    set modeName to (fields's objectForKey:"mode") as text
    set messageBody to (fields's objectForKey:"text") as text
    tell application id "com.apple.MobileSMS"
        with timeout of 20 seconds
            set imAccount to first account whose service type is iMessage
            set recipientRef to participant destination of imAccount
            if (handle of recipientRef) is not destination then return "mismatch"
            if modeName is "check" then return "verified"
            if modeName is not "send" or messageBody is "" then return "unavailable"
            set submitted to true
            send messageBody to recipientRef
        end timeout
    end tell
    return "accepted"
on error errText number errCode
    if errCode is -1743 then return "denied"
    if submitted then return "unknown"
    return "unavailable"
end try
