
-- ==========================================
-- SNXSR | SHARED LOGIN MODULE
-- ==========================================

local LOGIN = {}

LOGIN.PASTEBIN_URL = "https://pastebin.com/raw/RY3WsPyA"

local enteredKey = ""
local verifying = false

local function trim(value)
    return tostring(value or ""):match("^%s*(.-)%s*$")
end

local function jsonString(text, field)
    return text:match('"' .. field .. '"%s*:%s*"([^"]*)"')
end

function LOGIN.validate(key)
    key = trim(key)

    if key == "" then
        return false, "invalid"
    end

    if type(fetch) ~= "function" then
        return nil, "fetch_unavailable"
    end

    local ok, response, err = pcall(fetch, LOGIN.PASTEBIN_URL)

    if not ok or not response or tostring(response) == "" then
        return nil, "network"
    end

    if err then
        return nil, "network"
    end

    local body = tostring(response)
    local section = body:match('"keys"%s*:%s*%[(.*)%]') or body

    for object in section:gmatch("{(.-)}") do
        local stored = jsonString(object, "key")

        if stored == key then
            local status = trim(jsonString(object, "status") or ""):lower()
            local expires = trim(jsonString(object, "expires") or ""):lower()

            if status == "banned" then return false, "banned" end
            if status == "paused" then return false, "paused" end
            if status ~= "active" then return false, "inactive" end

            if expires ~= "never" then
                local y, m, d = expires:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)$")
                if not y then return false, "bad_expiration" end

                local okDate, expiry = pcall(os.time, {
                    year = tonumber(y),
                    month = tonumber(m),
                    day = tonumber(d),
                    hour = 12
                })

                if not okDate or not expiry then
                    return false, "bad_expiration"
                end

                local _, normalized = pcall(os.date, "%Y-%m-%d", expiry)
                local _, today = pcall(os.date, "%Y-%m-%d")

                if normalized ~= expires then
                    return false, "bad_expiration"
                end

                if type(today) ~= "string" then
                    return nil, "date_unavailable"
                end

                if today > expires then
                    return false, "expired"
                end
            end

            return true, "valid"
        end
    end

    return false, "invalid"
end

function LOGIN.start(mainScriptURL)
    local prefs

    pcall(function()
        prefs = require("preferences")
        prefs:new("snxsr_license.json")
        prefs:load()
    end)

    local savedKey = ""

    if prefs then
        savedKey = tostring(prefs:get("last_confirmed_key", "") or "")
    end

    local function loadMain()
        sendNotification("SNXSR: Loading script...")

        local ok, source = pcall(fetch, mainScriptURL)

        if not ok or type(source) ~= "string" or source == "" then
            sendNotification("SNXSR: Main script download failed!")
            return
        end

        local chunk, compileError = load(source)

        if not chunk then
            log(tostring(compileError))
            sendNotification("SNXSR: Script compile error!")
            return
        end

        local runOK, runError = pcall(chunk)

        if not runOK then
            log(tostring(runError))
            sendNotification("SNXSR: Script execution failed!")
        end
    end

    -- Always revalidate remembered key online.
    if savedKey ~= "" then
        local ok, valid = pcall(LOGIN.validate, savedKey)

        if ok and valid == true then
            loadMain()
            return
        end
    end

    sendNotification("Enter your license key to get access")

    local ui = UserInterface.new("SNXSR AUTHENTICATION", "Key")
    ui:addLabelApp("SNXSR AUTHENTICATION", "Key")
    ui:addLabel("Enter your license key")
    ui:addInputString(
        "License Key",
        savedKey,
        "Enter license key",
        "",
        "Key",
        "snxsr_shared_key"
    )
    ui:addButton("VERIFY KEY", "snxsr_shared_verify")

    addIntoModule(ui:generateJSON(), "SNXSR")

    addHook(function(evType, name, value)
        if name == "snxsr_shared_key" then
            enteredKey = tostring(value or "")
            return
        end

        if name == "snxsr_shared_verify" then
            if verifying then return end

            enteredKey = trim(enteredKey)

            if enteredKey == "" then
                growtopia.notify("`4Please enter your license key.")
                return
            end

            verifying = true
            growtopia.notify("`9Checking license key...")

            local function verify()
                local callOK, valid, reason =
                    pcall(LOGIN.validate, enteredKey)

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

                    growtopia.notify(
                        "`4" .. (messages[reason] or "Verification failed.")
                    )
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
                loadMain()
            end

            if type(runThread) == "function" then
                runThread(verify)
            else
                verify()
            end
        end
    end, "onValue")
end

return LOGIN
