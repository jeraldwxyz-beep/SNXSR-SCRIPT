-- ==========================================
-- SNXSR | LOADER + LICENSE LOGIN
-- Login and main UI share the same module identity:
-- UserInterface.new("SNXSR AUTO SCIENCE", ...)
-- addIntoModule(..., "SNXSR")
-- ==========================================

local MAIN_SCRIPT_URL = "https://raw.githubusercontent.com/jeraldwxyz-beep/SNXSR-SCRIPT/refs/heads/main/snxsr_SCI.lua"
local PASTEBIN_URL = "https://pastebin.com/raw/RY3WsPyA"

local enteredKey = ""
local verifying = false
local prefs = nil
local savedKey = ""

local function trim(value)
    return tostring(value or ""):match("^%s*(.-)%s*$")
end

local function jsonString(objectText, field)
    return objectText:match('"' .. field .. '"%s*:%s*"([^"]*)"')
end

local function validateKey(key)
    key = trim(key)
    if key == "" then return false, "invalid" end
    if type(fetch) ~= "function" then return nil, "fetch_unavailable" end

    local ok, response, err = pcall(fetch, PASTEBIN_URL)
    if not ok or not response or tostring(response) == "" or err then
        return nil, "network"
    end

    local body = tostring(response)
    local section = body:match('"keys"%s*:%s*%[(.*)%]') or body

    for object in section:gmatch("{(.-)}") do
        if jsonString(object, "key") == key then
            local status = trim(jsonString(object, "status") or ""):lower()
            local expires = trim(jsonString(object, "expires") or ""):lower()

            if status == "banned" then return false, "banned" end
            if status == "paused" then return false, "paused" end
            if status ~= "active" then return false, "inactive" end

            if expires ~= "never" then
                local y, m, d = expires:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)$")
                if not y then return false, "bad_expiration" end

                local okDate, expiry = pcall(os.time, {
                    year = tonumber(y), month = tonumber(m),
                    day = tonumber(d), hour = 12
                })
                if not okDate or not expiry then return false, "bad_expiration" end

                local okNorm, normalized = pcall(os.date, "%Y-%m-%d", expiry)
                local okToday, today = pcall(os.date, "%Y-%m-%d")
                if not okNorm or normalized ~= expires then return false, "bad_expiration" end
                if not okToday or type(today) ~= "string" then return nil, "date_unavailable" end
                if today > expires then return false, "expired" end
            end
            return true, "valid"
        end
    end
    return false, "invalid"
end

local function loadMain()
    sendNotification("SNXSR: Loading Auto Science...")

    local ok, source, err = pcall(fetch, MAIN_SCRIPT_URL)
    if not ok or type(source) ~= "string" or source == "" or err then
        sendNotification("SNXSR: Main script download failed!")
        return
    end

    local chunk, compileError = load(source)
    if not chunk then
        log(tostring(compileError))
        sendNotification("SNXSR: Main script compile error!")
        return
    end

    local runOK, runError = pcall(chunk)
    if not runOK then
        log(tostring(runError))
        sendNotification("SNXSR: Main script execution failed!")
    end
end

pcall(function()
    prefs = require("preferences")
    prefs:new("snxsr_license.json")
    prefs:load()
    savedKey = tostring(prefs:get("last_confirmed_key", "") or "")
end)

if type(addCategory) == "function" then
    pcall(addCategory, "SNXSR", "<FileUser />")
end

-- Revalidate remembered key before loading the main script.
if savedKey ~= "" then
    local ok, valid = pcall(validateKey, savedKey)
    if ok and valid == true then
        sendNotification("SNXSR: License accepted!")
        loadMain()
        return
    end
end

sendNotification("Enter your license key to get access")

-- IMPORTANT: same UI identity and category as the Auto Science UI.
local loginUI = UserInterface.new("SNXSR AUTO SCIENCE", "Key")
loginUI:addLabelApp("SNXSR AUTHENTICATION", "Key")
loginUI:addLabel("Enter your license key")
loginUI:addInputString(
    "License Key", savedKey, "Enter license key", "", "Key", "snxsr_license"
)
loginUI:addButton("VERIFY KEY", "snxsr_verify")
addIntoModule(loginUI:generateJSON(), "SNXSR")

addHook(function(evType, name, value)
    if name == "snxsr_license" then
        enteredKey = tostring(value or "")
        return
    end

    if name == "snxsr_verify" then
        if verifying then return end

        enteredKey = trim(enteredKey)
        if enteredKey == "" then
            growtopia.notify("`4Please enter your license key.")
            return
        end

        verifying = true
        growtopia.notify("`9Checking license key...")

        local function verify()
            local callOK, valid, reason = pcall(validateKey, enteredKey)
            verifying = false

            if not callOK or valid == nil then
                growtopia.notify("`4Unable to connect to key server.")
                return
            end

            if valid ~= true then
                local messages = {
                    invalid = "Invalid license key.",
                    banned = "This license key has been banned.",
                    paused = "This license key is paused.",
                    expired = "This license key has expired.",
                    inactive = "This license key is inactive.",
                    bad_expiration = "Invalid expiration date."
                }
                growtopia.notify("`4" .. (messages[reason] or "Verification failed."))
                return
            end

            if prefs then
                pcall(function()
                    prefs:set("last_confirmed_key", enteredKey)
                    prefs:save()
                end)
            end

            growtopia.notify("`2License accepted!")
            Sleep(500)
            -- Main script registers a UI with the SAME identity/category,
            -- replacing the login screen in the SNXSR module.
            loadMain()
        end

        if type(runThread) == "function" then
            runThread(verify)
        else
            verify()
        end
    end
end, "onValue")
