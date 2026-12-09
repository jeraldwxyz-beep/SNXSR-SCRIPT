-- SNXSR AUTO SCIENCE MAKER - SCI ONLY
-- Other embedded modules and the multi-module proxy loader have been removed.
-- This file contains only the Auto Science Maker module.
-- Pastebin license database (use the RAW URL, not the normal paste page URL).
-- Pastebin JSON format: { "keys": [ {"key":"...","status":"active","expires":"YYYY-MM-DD"} ] }

sendNotification("Fetching...")
sleep(3000)

sendNotification("Enter you license key to get access")

local SNXSR_PASTEBIN_RAW_URL = "https://pastebin.com/raw/RY3WsPyA"
local SNXSR_LOGIN_OK = false
local SNXSR_ENTERED_KEY = ""
local SNXSR_VERIFYING = false

local function SNXSR_trim(value)
    return (tostring(value or ""):match("^%s*(.-)%s*$"))
end

local function SNXSR_jsonString(objectText, fieldName)
    local pattern = '"' .. fieldName .. '"%s*:%s*"([^"]*)"'
    return objectText:match(pattern)
end

-- Returns true for a valid key, false for a rejected key, or nil for network/config errors.
local function SNXSR_validatePastebinKey(inputKey)
    inputKey = SNXSR_trim(inputKey)
    if inputKey == "" then return false, "invalid" end
    if SNXSR_PASTEBIN_RAW_URL == "PASTE_YOUR_PASTEBIN_RAW_URL_HERE" or SNXSR_PASTEBIN_RAW_URL == "" then
        return nil, "url_missing"
    end
    if type(fetch) ~= "function" then return nil, "fetch_unavailable" end

    local fetchOK, response, fetchError = pcall(fetch, SNXSR_PASTEBIN_RAW_URL)
    if not fetchOK or response == nil or tostring(response) == "" then
        return nil, "network"
    end
    if fetchError ~= nil and tostring(fetchError) ~= "" then
        return nil, "network"
    end

    local body = tostring(response)
    local keysSection = body:match('"keys"%s*:%s*%[(.*)%]') or body
    for objectText in keysSection:gmatch("{(.-)}") do
        local storedKey = SNXSR_jsonString(objectText, "key")
        if storedKey and storedKey == inputKey then
            local status = SNXSR_trim(SNXSR_jsonString(objectText, "status") or ""):lower()
            local expires = SNXSR_trim(SNXSR_jsonString(objectText, "expires") or ""):lower()

            if status == "banned" then return false, "banned" end
            if status == "paused" then return false, "paused" end
            if status ~= "active" then return false, "inactive" end

            if expires ~= "never" then
                local year, month, day = expires:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)$")
                if not year then return false, "bad_expiration" end
                local dateOK, expiryTime = pcall(os.time, {
                    year = tonumber(year), month = tonumber(month), day = tonumber(day),
                    hour = 12, min = 0, sec = 0
                })
                if not dateOK or not expiryTime then return false, "bad_expiration" end
                local normalizedOK, normalizedDate = pcall(os.date, "%Y-%m-%d", expiryTime)
                local todayOK, today = pcall(os.date, "%Y-%m-%d")
                if not normalizedOK or normalizedDate ~= expires then return false, "bad_expiration" end
                if not todayOK or type(today) ~= "string" then return nil, "date_unavailable" end
                if today > expires then return false, "expired" end
            end
            return true, "valid"
        end
    end
    return false, "invalid"
end

-- Remember the last confirmed key, but ALWAYS revalidate it online at startup.
local SNXSR_PREFS = nil
local SNXSR_SAVED_KEY = ""
pcall(function()
    local prefs = require("preferences")
    prefs:new("snxsr_license.json")
    prefs:load()
    SNXSR_PREFS = prefs
    SNXSR_SAVED_KEY = tostring(prefs:get("last_confirmed_key", "") or "")
end)

sendNotification("Fetching...")
Sleep(3000)

if SNXSR_SAVED_KEY ~= "" then
    local startupOK, isValid = pcall(SNXSR_validatePastebinKey, SNXSR_SAVED_KEY)
    if startupOK and isValid == true then
        SNXSR_LOGIN_OK = true
    end
end

if SNXSR_LOGIN_OK then
    sendNotification("SNXSR Auto Science loaded!")
else
    sendNotification("Enter your license key to get access")
end

if type(addCategory) == "function" then
    pcall(addCategory, "SNXSR", "<FileUser />")
end

local function SNXSR_thread(fn)
    if type(runThread) == "function" then
        runThread(fn)
    else
        fn()
    end
end

local function SNXSR_label(ui, text, ...)
    text = tostring(text or "")
    local width = 30
    local lines, current = {}, ""
    for word in text:gmatch("%S+") do
        if current == "" then
            current = word
        elseif #current + #word + 1 <= width then
            current = current .. " " .. word
        else
            lines[#lines + 1] = current
            current = word
        end
    end
    if current ~= "" then lines[#lines + 1] = current end
    if #lines == 0 then lines[1] = text end
    for _, line in ipairs(lines) do ui:addLabel(line, ...) end
end

-- ==========================================================
--                 AUTO SCIENCE! MAKER
--   Collects chemicals (Science Station harvest + drops),
--   goes to the Laboratory, drops the chemicals in, punches
--   and collects the result. Supports multiple worlds.
--   Runs until you press STOP.
-- ==========================================================

-- ModFly is enabled only while this automation is actively running.

-- SETTINGS
local delayf = 75    -- fast pickup step delay (ms)
local delayp = 110   -- fast punch/drop delay (ms)

local running = false
local stopRun = false
local updatingRecipeToggles = false
local currentWorldIndex = 1

local dropPos = nil   -- { world = "NAME", x = tileX, y = tileY } set with the SET DROP POSITION button

local hudVisible = false
local hud = { mode = "-", status = "Ready", world = "-", count = 0, drop = "not set" }

-- every notify also updates the HUD status line
do
    local _notify = growtopia.notify
    pcall(function()
        growtopia.notify = function(msg)
            hud.status = (tostring(msg):gsub("\n", " "))
            return _notify(msg)
        end
    end)
end

-- ==========================================================
--                         CONFIG
-- ==========================================================
local SCIENCE_STATION_ID = 928          -- from the Provider script
local LAB_NAME = "Laboratory"
local CHEM_TARGET = 200            -- collect each needed chemical up to this amount before going to the lab
local DROP_THRESHOLD = 200         -- when the result item reaches this, go to the drop position
local LAB_PUNCHES = 2                -- punches on the lab
local LAB_PUNCH_GAP = 1200           -- ms between punches (do not go too fast, or the lab breaks)

-- Recipes (name -> amount). Verify once in the Laboratory
-- that these amounts match.
local MC_NAME = "Mysterious Chemical"
local MC_RECIPE = { ["Chemical Y"] = 20, ["Chemical B"] = 10, ["Chemical P"] = 5 } -- => makes 1

local RECIPES = {
    -- Forcefield: 1x Mysterious Chemical + 20x Chemical G (wiki)
    forcefield = { label = "Forcefield", result = "Forcefield", yield = 1,
        ingredients = { [MC_NAME] = 1, ["Chemical G"] = 20 } },
    -- Fuelpack: => makes 5
    fuelpack = { label = "Fuelpack", result = "Fuel Pack", yield = 5,
        ingredients = { [MC_NAME] = 1, ["Chemical G"] = 10, ["Chemical B"] = 2 } },
    -- Mystery Chemical => makes 1
    mystery = { label = "Mystery Chemical", result = "Mysterious Chemical", yield = 1, ingredients = MC_RECIPE },
}

-- More recipes (Growtopia wiki). Verify once in the Laboratory.
local function chem(c) return "Chemical " .. c end
RECIPES.intellect   = { label = "Enhanced Intellect", result = "Enhanced Intellect", yield = 1,
    ingredients = { [MC_NAME] = 3, [chem("B")] = 3, [chem("Y")] = 3 } }
RECIPES.shockhair   = { label = "Shocking Hair", result = "Shocking Hair", yield = 1,
    ingredients = { [chem("B")] = 1, [chem("G")] = 30, [chem("R")] = 4 } }
RECIPES.slime       = { label = "Slime", result = "Slime", yield = 4,
    ingredients = { [chem("B")] = 4, [chem("G")] = 15, [chem("P")] = 2 } }
RECIPES.steeltable  = { label = "Steel Table", result = "Steel Table", yield = 5,
    ingredients = { [chem("B")] = 2, [chem("G")] = 5, [chem("Y")] = 4 } }
RECIPES.zegoggles   = { label = "Ze Goggles", result = "Ze Goggles", yield = 1,
    ingredients = { [chem("B")] = 4, [chem("P")] = 3, [chem("R")] = 2 } }
RECIPES.combover    = { label = "Combover", result = "Combover", yield = 1,
    ingredients = { [chem("Y")] = 10, [chem("R")] = 5, [chem("G")] = 5 } }
RECIPES.shockinator = { label = "Shockinator", result = "Shockinator", yield = 1,
    ingredients = { [chem("G")] = 10, [chem("R")] = 5, [chem("P")] = 1 } }
RECIPES.labcoat     = { label = "Lab Coat", result = "Lab Coat", yield = 1,
    ingredients = { [chem("R")] = 20, [chem("P")] = 20, [chem("Y")] = 5 } }
RECIPES.dragontail  = { label = "Dragon Tail", result = "Dragon Tail", yield = 1,
    ingredients = { [chem("G")] = 6, [chem("P")] = 2, [chem("Y")] = 3 } }

-- button order + icons
local ORDER = { "forcefield", "fuelpack", "mystery", "intellect", "shockhair", "slime", "steeltable",
                "zegoggles", "combover", "shockinator", "labcoat", "dragontail" }
local ICON = { forcefield = "", fuelpack = "", mystery = "", intellect = "", shockhair = "",
               slime = "", steeltable = "", zegoggles = "", combover = "", shockinator = "",
               labcoat = "", dragontail = "" }

-- short formula text, e.g. "M = 20Y + 10B + 5P -> 1"
local ABBR = { [MC_NAME] = "M", ["Chemical Y"] = "Y", ["Chemical G"] = "G",
               ["Chemical B"] = "B", ["Chemical P"] = "P", ["Chemical R"] = "R" }
local ABBR_ORDER = { MC_NAME, "Chemical Y", "Chemical G", "Chemical B", "Chemical P", "Chemical R" }
local function formula(key)
    local r = RECIPES[key]
    local parts = {}

    for _, name in ipairs(ABBR_ORDER) do
        local a = r.ingredients[name]
        if a then
            table.insert(parts, a .. ABBR[name])
        end
    end

    return table.concat(parts, " + ") .. "  ->  " .. (r.yield or 1)
end

-- ==========================================================
--                         HELPERS
-- ==========================================================
local function trim(s)
    return (tostring(s or ""):match("^%s*(.-)%s*$"))
end

local function parseWorlds(input)
    local worlds = {}
    if type(input) ~= "string" then return worlds end
    for world in input:gmatch("[^,]+") do
        world = trim(world)
        if world ~= "" then table.insert(worlds, world:upper()) end
    end
    return worlds
end

local function waitForWorld(worldName, timeout)
    local waited = 0
    while waited < timeout and not stopRun do
        if GetWorldName():upper() == worldName:upper() then return true end
        Sleep(250)
        waited = waited + 250
    end
    return GetWorldName():upper() == worldName:upper()
end

local function isNear(tx, ty)
    local player = GetLocal()
    if not player then return false end
    return math.abs(player.posX / 32 - tx) <= 2 and math.abs(player.posY / 32 - ty) <= 2
end

local function punch(x, y)
    local player = GetLocal()
    SendPacketRaw(false, {
        x = player.posX, y = player.posY,
        px = x, py = y,
        type = 3, value = 18
    })
end

local function count(id)
    return growtopia.checkInventoryCount(id) or 0
end

local function sortLeftToRight(list)
    table.sort(list, function(a, b)
        if a.x == b.x then return a.y < b.y end
        return a.x < b.x
    end)
end

-- names -> IDs, returns nil if a name is not found
local idName = {}  -- item ID -> name (for status messages)

local function resolveRecipe(ingredients)
    local need = {}
    for name, amount in pairs(ingredients) do
        local id = growtopia.getItemID(name)
        if type(id) ~= "number" or id <= 0 then
            growtopia.notify("Unknown item: " .. name)
            return nil
        end
        need[id] = amount
        idName[id] = name
    end
    return need
end

local function missing(need)
    local m, any = {}, false
    for id, amount in pairs(need) do
        local have = count(id)
        if have < amount then m[id] = amount - have; any = true end
    end
    return m, any
end

-- Item ID of a world object (field name differs between APIs)
local function objItemId(obj)
    return tonumber(obj.itemid or obj.id or obj.itemID or obj.itemId or obj.item)
end

local function objPixelPosition(obj)
    if not obj then return nil, nil end
    local pos = obj.pos or obj.position
    local ox = (pos and (pos.x or pos.posX)) or obj.x or obj.posX
    local oy = (pos and (pos.y or pos.posY)) or obj.y or obj.posY
    return tonumber(ox), tonumber(oy)
end

-- Declare before collectDrops so the local function is visible inside it.
local sortRows

-- Picks up drops on the ground (walks over them).
-- With a filter table {itemID = amount} it ONLY goes for those items,
-- so it does not wander around the whole world for unrelated drops.
local function collectDrops(filter)
    Sleep(80)
    local tiles, seen = {}, {}
    for _, obj in pairs(GetObjectList()) do
        if stopRun then return end
        local id = objItemId(obj)
        local wanted = (not filter) or (id ~= nil and filter[id])
        local ox, oy = objPixelPosition(obj)
        if wanted and ox and oy then
            local tx, ty = math.floor(ox / 32), math.floor(oy / 32)
            local key = tx .. ':' .. ty
            if not seen[key] then
                seen[key] = true
                tiles[#tiles + 1] = { x = tx, y = ty }
            end
        end
    end
    sortRows(tiles)
    for _, tile in ipairs(tiles) do
        if stopRun then return end
        local before = {}
        if filter then
            for id in pairs(filter) do before[id] = count(id) end
        end

        -- First aim at the exact tile holding the drop. FindPath may stop
        -- beside an occupied tile, so allow time for pickup before retrying.
        FindPath(tile.x, tile.y)
        for _ = 1, 8 do
            if stopRun then return end
            Sleep(180)
            local pickedUp = false
            if filter then
                for id in pairs(filter) do
                    if count(id) > (before[id] or 0) then pickedUp = true; break end
                end
            end
            if pickedUp then break end
        end
    end
end
-- top to bottom, then left to right (row by row)
sortRows = function(list)
    table.sort(list, function(a, b)
        if a.y == b.y then return a.x < b.x end
        return a.y < b.y
    end)
end

-- Picks up needed drops lying within 2 tiles of (cx, cy), row by row.
local function collectNear(cx, cy, filter)
    Sleep(60)
    local list, seen = {}, {}
    for _, obj in pairs(GetObjectList()) do
        local ox, oy = objPixelPosition(obj)
        if ox and oy then
            local tx, ty = math.floor(ox / 32), math.floor(oy / 32)
            local id = objItemId(obj)
            local wanted = (not filter) or (id ~= nil and filter[id])
            local key = tx .. ':' .. ty
            if wanted and math.abs(tx - cx) <= 2 and math.abs(ty - cy) <= 2 and not seen[key] then
                seen[key] = true
                list[#list + 1] = { x = tx, y = ty }
            end
        end
    end
    sortLeftToRight(list)
    for _, o in ipairs(list) do
        if stopRun then return end
        FindPath(o.x, o.y)
        Sleep(math.max(delayf, 90))
    end
end
-- Forward declaration: gatherInWorld uses this to stop at the required amount.
local canMake

-- Science Collect follows Provider Auto Collect's pickup cycle:
-- scan tracked drops -> walk to drop -> wait delayf -> check pickup range
-- -> wait delayp -> verify the drop disappeared -> rescan/retry.
-- The tracked set is restricted to the selected recipe's required chemicals.
local function gatherInWorld(filter, harvestStations, recipeKey)
    local function worldObjects()
        local objects
        if type(GetObjects) == "function" then
            local ok, result = pcall(GetObjects)
            if ok and type(result) == "table" then objects = result end
        end
        if not objects and type(GetObjectList) == "function" then
            local ok, result = pcall(GetObjectList)
            if ok and type(result) == "table" then objects = result end
        end
        return objects or {}
    end

    local function dropStillThere(itemID, tileX, tileY)
        for _, obj in pairs(worldObjects()) do
            if objItemId(obj) == itemID then
                local ox, oy = objPixelPosition(obj)
                if ox and oy and math.floor(ox / 32) == tileX and math.floor(oy / 32) == tileY then
                    return true
                end
            end
        end
        return false
    end

    local function playerNearDrop(tileX, tileY)
        local player = GetLocal()
        if not player then return false end
        local px = player.posX or (player.pos and player.pos.x)
        local py = player.posY or (player.pos and player.pos.y)
        if not px or not py then return false end
        return math.abs(px / 32 - tileX) <= 1 and math.abs(py / 32 - tileY) <= 1
    end

    local visited, attempts = {}, {}
    while true do
        if stopRun then return false end
        if recipeKey and canMake(recipeKey) then return true end

        local objects = {}
        for _, obj in pairs(worldObjects()) do
            if stopRun then return false end
            local id = objItemId(obj)
            -- Only recipe chemicals are eligible; ignore every other drop.
            if id and filter and filter[id] and count(id) < filter[id] then
                local ox, oy = objPixelPosition(obj)
                if ox and oy then
                    objects[#objects + 1] = { id = id, x = math.floor(ox / 32),
                        y = math.floor(oy / 32), px = math.floor(ox), py = math.floor(oy) }
                end
            end
        end

        table.sort(objects, function(a, b)
            if a.y ~= b.y then return a.y < b.y end
            if a.x ~= b.x then return a.x < b.x end
            return a.id < b.id
        end)

        local foundNewTarget = false
        for _, obj in ipairs(objects) do
            if stopRun then return false end
            if recipeKey and canMake(recipeKey) then return true end

            local key = tostring(obj.id) .. ":" .. tostring(obj.px) .. ":" .. tostring(obj.py)
            if not visited[key] then
                attempts[key] = (attempts[key] or 0) + 1
                if attempts[key] >= 3 then visited[key] = true end

                -- Removed undefined getInventory() call. The script does not
                -- define that function; per-item count checks below remain active.
                
                if count(obj.id) >= (filter[obj.id] or 0) then
                    visited[key] = true
                else
                    FindPath(obj.x, obj.y)
                    Sleep(delayf)
                end
                if stopRun then return false end

                -- Provider's same proximity-check and pickup wait sequence.
                if playerNearDrop(obj.x, obj.y) then
                    Sleep(delayp)
                    if not dropStillThere(obj.id, obj.x, obj.y) then
                        visited[key] = true
                    end
                end

                foundNewTarget = true
                if recipeKey and canMake(recipeKey) then return true end
            end
        end

        -- Re-scan after each pass so missed drops are retried, just like Provider.
        if not foundNewTarget then break end
        Sleep(250)
    end

    return recipeKey and canMake(recipeKey) or false
end

-- Sends a text packet (tries different API names)
local function sendText(text)
    -- Use the same packet API order as the working Provider drop routine.
    local tries = {
        function() sendPacket(2, text) end,
        function() SendPacket(2, text) end,
        function() growtopia.sendPacket(2, text) end,
        function() growtopia.SendPacket(2, text) end,
    }
    for _, f in ipairs(tries) do
        if pcall(f) then return true end
    end
    return false
end

    AddHook(function(var)
        if not var then return false end
    
        if var.v1 == "OnDialogRequest" then
            local dialog = tostring(var.v2 or "")
    
            if running and dialog:find("drop_item", 1, true) then
                LogToConsole("`2[Auto Science] Drop dialog intercepted!")
                return true
            end
        end
    
        return false
    end, "onvariant")

-- Drops the requested quantity reliably, one ingredient at a time.
-- Always open a fresh native drop dialog for each ingredient, then verify
-- the exact inventory decrease. If that path fails, retry with the API.
local function dropItem(id, amount)
    local name = idName[id] or tostring(id)
    local initial = count(id)

    if initial < amount then
        growtopia.notify("Not enough " .. name .. " (" .. initial .. "/" .. amount .. ")")
        return false
    end

    local remaining = amount
    local noProgress = 0

    while remaining > 0 and noProgress < 4 do
        if stopRun then return false end

        local before = count(id)
        if before <= 0 then break end

        local requested = math.min(remaining, before)

        local ok = pcall(function()
            SendPacket(2, "action|drop\n|itemID|" .. id)
            Sleep(delayp)

            SendPacket(2,
                "action|dialog_return\n" ..
                "dialog_name|drop_item\n" ..
                "itemID|" .. id .. "|\n" ..
                "count|" .. requested
            )
        end)

        if not ok then
            noProgress = noProgress + 1
            Sleep(500)
        else
            local dropped = 0

            for i = 1, 32 do
                Sleep(250)

                local after = count(id)
                if after < before then
                    dropped = math.min(before - after, remaining)
                    break
                end
            end

            if dropped > 0 then
                remaining = remaining - dropped
                noProgress = 0
            else
                noProgress = noProgress + 1
                Sleep(500)
            end
        end
    end

    if remaining <= 0 then
        growtopia.notify("Dropped " .. name .. " x" .. amount)
        return true
    end

    growtopia.notify("Drop incomplete: " .. name ..
        " (" .. (amount - remaining) .. "/" .. amount .. ")")

    return false
end

-- ==========================================================
--                  2) LABORATORY (COMBINE)
-- ==========================================================
local function findLab()
    local labID = growtopia.getItemID(LAB_NAME)
    if type(labID) ~= "number" or labID <= 0 then return nil end
    local best, bestD = nil, math.huge
    local p = GetLocal()
    local px, py = p.posX / 32, p.posY / 32
    for _, tile in pairs(GetTiles()) do
        if tile.fg == labID then
            local d = math.abs(tile.x - px) + math.abs(tile.y - py)
            if d < bestD then best, bestD = tile, d end
        end
    end
    return best
end

-- Walks ONTO the lab (picks up what lies there). If the lab is solid,
-- stands on the tile directly above it instead.
local function stepOnLab(lab)
    FindPath(lab.x, lab.y)
    Sleep(delayf + 300)

    local p = GetLocal()
    local onLab = p and math.abs(p.posX / 32 - lab.x) < 1 and math.abs(p.posY / 32 - lab.y) < 1
    if not onLab then
        FindPath(lab.x, lab.y - 1)
        Sleep(delayf + 300)
    end
    Sleep(500) -- let the pickup happen
end

-- k = how many batches to put in at once (bulk). Returns ok, producedCount.
local function combine(need, resultName, k)
    k = k or 1
    local lab = findLab()
    if not lab then
        growtopia.notify("Laboratory not found in this world.")
        return false
    end

    -- result item (for verification)
    local resultID = resultName and growtopia.getItemID(resultName)
    if type(resultID) ~= "number" or resultID <= 0 then resultID = nil end
    local resultBefore = resultID and count(resultID) or 0

    -- walk next to the lab so that we FACE it (drops land in front of us):
    -- stand 2 tiles away, then step 1 tile toward the lab
    local approaches = {
        { {lab.x - 2, lab.y}, {lab.x - 1, lab.y} },  -- from the left, facing right
        { {lab.x + 2, lab.y}, {lab.x + 1, lab.y} },  -- from the right, facing left
    }
    local arrived = false
    for _, ap in ipairs(approaches) do
        FindPath(ap[1][1], ap[1][2])
        Sleep(delayf + 150)
        FindPath(ap[2][1], ap[2][2])
        Sleep(delayf + 250)
        if isNear(lab.x, lab.y) then arrived = true break end
    end
    if not arrived then
        growtopia.notify("Could not reach the Laboratory.")
        return false
    end

    -- 1) DROP EVERY ingredient required by this recipe (verified).
    -- Build an ordered list instead of relying on pairs(), so all recipe
    -- ingredients are handled predictably and none are silently skipped.
    local ingredients = {}
    for id, amount in pairs(need) do
        ingredients[#ingredients + 1] = { id = id, amount = amount }
    end
    table.sort(ingredients, function(a, b)
        local an = tostring(idName[a.id] or a.id)
        local bn = tostring(idName[b.id] or b.id)
        return an < bn
    end)

    for index, ingredient in ipairs(ingredients) do
        if stopRun then return false end
        local id, amount = ingredient.id, ingredient.amount * k
        local have = count(id)
        local name = idName[id] or ("Chemical/item " .. tostring(id))
        if have < amount then
            growtopia.notify("Missing recipe ingredient " .. index .. "/" .. #ingredients .. ": " .. name .. " (" .. have .. "/" .. amount .. ").")
            stepOnLab(lab)
            return false
        end
        growtopia.notify("Lab drop " .. index .. "/" .. #ingredients .. ": " .. name .. " x" .. amount)
        if not dropItem(id, amount) then
            -- Pick up any ingredients already dropped and stop; never punch
            -- the Laboratory with an incomplete recipe.
            stepOnLab(lab)
            return false
        end
        -- Confirm this exact ingredient left the inventory before moving on.
        local left = count(id)
        if left > have - amount then
            growtopia.notify("Ingredient drop not fully confirmed: " .. name .. ". Stopping before Lab punch.")
            stepOnLab(lab)
            return false
        end
        Sleep(350)
    end
    Sleep(delayp + 300)

    -- 2) PUNCH (slowly, so it does not break)
    for i = 1, LAB_PUNCHES do
        if stopRun then return false end
        if not GetTile(lab.x, lab.y) or GetTile(lab.x, lab.y).fg ~= lab.fg then
            growtopia.notify("Laboratory disappeared! Stopping.")
            return false
        end
        punch(lab.x, lab.y)
        Sleep(LAB_PUNCH_GAP)
    end
    Sleep(600)

    -- 3) STEP ONTO the lab and pick up what it made (nothing else)
    stepOnLab(lab)

    -- verify that the result arrived
    if resultID and count(resultID) <= resultBefore then
        growtopia.notify("Combine gave no result. Stopping (check the recipe/drop).")
        return false
    end
    local produced = resultID and (count(resultID) - resultBefore) or 0
    return true, produced
end


-- ==========================================================
--                           UI
-- ==========================================================

-- ==========================================================
--                    TEST LICENSE LOGIN
-- ==========================================================
if not SNXSR_LOGIN_OK then
    local loginUI = UserInterface.new("SNXSR AUTO SCIENCE", "Key")
    loginUI:addLabelApp("SNXSR AUTHENTICATION", "Key")
    loginUI:addLabel("Enter your license key")
    loginUI:addInputString("License Key", SNXSR_SAVED_KEY, "Enter license key", "", "Key", "snxsr_license")
    loginUI:addButton("VERIFY KEY", "snxsr_verify")
    local loginJSON = loginUI:generateJSON()
    addIntoModule(loginJSON, "SNXSR")
end

local function SNXSR_registerMainUI()
local ui = UserInterface.new("SNXSR AUTO SCIENCE", "Science")

ui:addLabelApp("SNXSR AutoScience", "Science")

ui:addTooltip(
    "AUTO SCIENCE",
    "Automatically collect chemicals and process Science Stations. Configure your delay, drop coordinates, and automation settings for a smoother experience.",
    "Info",
    true
)

--SNXSR_label(ui, "1. WORLDS")

--ui:addInputString("Collect", "", "Collect worlds", "", "World", "sci_world_list")
--ui:addInputString("Lab", "", "Lab world", "", "World", "sci_lab_world")
ui:addLabel(" ")
ui:addToggleButton("Start AutoScience", false, "sci_run")

-- SETTINGS
local settings = ui:addDialog(
    "⚙ SETTINGS",
    "Configure Auto Science settings",
    {}
)

ui:addChildSlider(
    settings.menu,
    "Delay",
    300,
    500,
    300,
    10,
    false,
    "sci_delay"
)

ui:addChildInputString(
    settings.menu,
    "Drop X",
    "0",
    "X Coordinate",
    "Enter X",
    "World",
    "sci_drop_x"
)

ui:addChildInputString(
    settings.menu,
    "Drop Y",
    "0",
    "Y Coordinate",
    "Enter Y",
    "World",
    "sci_drop_y"
)

ui:addChildButton(
    settings.menu,
    "SET DROP POSITION",
    "sci_setdrop"
)
ui:addLabel(" ")
ui:addTooltip(
    "SELECT ITEMS",
    "Select recipes to process.",
    "Science",
    false
)

for i, key in ipairs(ORDER) do
    ui:addToggle(
        ICON[key] .. " " .. RECIPES[key].label,
        false,
        "sci_select_" .. key,
        true
    )

    SNXSR_label(ui, formula(key))

    if i < #ORDER then
        ui:addDivider()
    end
end

local json = ui:generateJSON()

json = json:gsub(
    '"sub_name"',
    '"description":"Automates Science Stations.","sub_name"',
    1
)

addIntoModule(json, "SNXSR")

end

-- Pink floating status box removed. Status is shown through game notifications.

-- ==========================================================
--                         MAIN RUN
-- ==========================================================
-- Targets to collect: one recipe batch of only the raw chemicals needed
-- by the selected item (including Mysterious Chemical base ingredients).
local function buildTargets(recipe)
    -- Calculate only the raw chemicals required for ONE batch of this
    -- selected recipe. Once this minimum is collected, labPhase uses every
    -- available matching ingredient in inventory to craft in bulk.
    -- If the recipe needs Mysterious Chemical, include its base ingredients
    -- in the correct recipe ratio instead of collecting unrelated chemicals.
    local requiredPerBatch = {}

    local function addRaw(name, amount)
        requiredPerBatch[name] = (requiredPerBatch[name] or 0) + amount
    end

    for name, amount in pairs(recipe.ingredients) do
        if name == MC_NAME and recipe.ingredients ~= MC_RECIPE then
            for cname, cAmount in pairs(MC_RECIPE) do
                addRaw(cname, cAmount * amount)
            end
        else
            addRaw(name, amount)
        end
    end

    local targets = {}
    for name, amount in pairs(requiredPerBatch) do
        local id = growtopia.getItemID(name)
        if type(id) ~= "number" or id <= 0 then
            growtopia.notify("Unknown item: " .. name)
            return nil
        end
        idName[id] = name
        targets[id] = amount
    end
    return targets
end

-- how many full batches of `need` the inventory allows
local function batches(need)
    local k = math.huge
    for id, amt in pairs(need) do
        k = math.min(k, math.floor(count(id) / amt))
    end
    if k == math.huge then k = 0 end
    return k
end

-- limit batches so no single ingredient drop exceeds one stack (200)
local function capBatches(need, k)
    for _, amt in pairs(need) do
        k = math.min(k, math.floor(200 / amt))
    end
    return k
end

-- can we make at least one batch (crafting Mysterious Chemical first if needed)?
canMake = function(key)
    local recipe = RECIPES[key]
    local mainNeed = resolveRecipe(recipe.ingredients)
    if not mainNeed then return false end
    local mcAmount = recipe.ingredients[MC_NAME]
    if not mcAmount then return batches(mainNeed) >= 1 end

    local mcId = growtopia.getItemID(MC_NAME)
    local mcBase = resolveRecipe(MC_RECIPE)
    local others = {}
    for id, a in pairs(mainNeed) do if id ~= mcId then others[id] = a end end
    if batches(others) < 1 then return false end
    return count(mcId) >= mcAmount or batches(mcBase) >= 1
end

local function warpTo(world)
    world = trim(world):upper()
    if world == "" then
        growtopia.notify("Invalid or empty world name.")
        return false
    end

    hud.world = world

    local current = ""
    local okWorld, currentWorld = pcall(GetWorldName)
    if okWorld and type(currentWorld) == "string" then
        current = currentWorld:upper()
    end
    if current == world then return true end

    local okWarp, warpErr = pcall(function()
        growtopia.warpTo(world)
    end)
    if not okWarp then
        growtopia.notify("Warp failed for " .. world .. ": " .. tostring(warpErr))
        return false
    end

    if not waitForWorld(world, 15000) then
        growtopia.notify("World connection timed out: " .. world)
        return false
    end

    Sleep(700)
    return true
end

-- When the made item reaches DROP_THRESHOLD (or force), go to the saved drop
-- position and drop them there. Returns false if it could not (or no position is set).
local function depositIfFull(recipe, labWorld, force)
    local resultID = growtopia.getItemID(recipe.result)
    if type(resultID) ~= "number" or resultID <= 0 then return true end
    if not force and count(resultID) < DROP_THRESHOLD then return true end
    if count(resultID) <= 0 then return true end

    idName[resultID] = recipe.result

    if not dropPos then
        growtopia.notify(recipe.label .. " reached " .. DROP_THRESHOLD .. "! Press SET DROP POSITION. Stopping.")
        return false
    end

    growtopia.notify("Full stack! Going to the drop position...")
    if not warpTo(dropPos.world) then return false end
    local customX = tonumber(getValue(2, "sci_drop_x"))
    local customY = tonumber(getValue(2, "sci_drop_y"))
    
    if customX and customY then
        dropPos.x = math.floor(customX)
        dropPos.y = math.floor(customY)
    else
        growtopia.notify("Invalid drop coordinates!")
        return false
    end
    
    FindPath(dropPos.x, dropPos.y)  
    Sleep(delayf + 400)

    local ok = dropItem(resultID, math.min(count(resultID), DROP_THRESHOLD))
    Sleep(600)

    if not warpTo(labWorld) then return false end
    return ok
end

-- Makes items in BULK: drops many batches into the lab at once, punches once,
-- repeats until the inventory cannot make another batch.
-- If the recipe needs Mysterious Chemical it crafts that first (also in bulk).
-- Returns "done", "stop", "halt" or "nochem".
local function labPhase(key, labWorld)
    local recipe = RECIPES[key]
    local yield = recipe.yield or 1
    local mainNeed = resolveRecipe(recipe.ingredients)
    if not mainNeed then return "fail" end

    local resultID = growtopia.getItemID(recipe.result)
    if type(resultID) ~= "number" or resultID <= 0 then
        growtopia.notify("Unknown item: " .. recipe.result)
        return "fail"
    end

    local mcAmount = recipe.ingredients[MC_NAME]
    local mcId = mcAmount and growtopia.getItemID(MC_NAME)
    local mcBase = mcAmount and resolveRecipe(MC_RECIPE)
    local others
    if mcAmount then
        others = {}
        for id, a in pairs(mainNeed) do if id ~= mcId then others[id] = a end end
    end

    local made = 0
    while not stopRun do
        -- result stack (nearly) full => go to the drop position first
        local room = math.floor((DROP_THRESHOLD - count(resultID)) / yield)
        if room < 1 then
            if not depositIfFull(recipe, labWorld, true) then
                return stopRun and "stop" or "halt"
            end
            room = math.floor((DROP_THRESHOLD - count(resultID)) / yield)
            if room < 1 then return "halt" end
        end

        local progressed = false

        -- Mysterious Chemical first (bulk), if the recipe uses it
        if mcAmount then
            local kOthers = capBatches(others, batches(others))
            local deficit = kOthers * mcAmount - count(mcId)
            if deficit > 0 then
                local kMC = math.min(deficit, batches(mcBase))
                kMC = capBatches(mcBase, kMC)
                kMC = math.min(kMC, DROP_THRESHOLD - count(mcId))
                if kMC >= 1 then
                    growtopia.notify("Combine: " .. MC_NAME .. " x" .. kMC)
                    if not combine(mcBase, MC_NAME, kMC) then
                        return stopRun and "stop" or "halt"
                    end
                    progressed = true
                end
            end
        end

        if not progressed then
            local k = capBatches(mainNeed, batches(mainNeed))
            k = math.min(k, room)
            if k < 1 then break end

            growtopia.notify("Combine: " .. recipe.label .. " x" .. (k * yield))
            local ok, produced = combine(mainNeed, recipe.result, k)
            if not ok then return stopRun and "stop" or "halt" end
            made = made + (produced or 0)
            hud.count = hud.count + (produced or 0)
        end
        Sleep(400)
    end

    if stopRun then return "stop" end
    return made > 0 and "done" or "nochem"
end

-- Scan configured collect worlds for ONLY the selected recipe's raw chemicals.
-- As soon as enough ingredients are available, warp to the lab and craft in bulk.
-- After crafting, return to scanning only if more ingredients are needed.
-- Returns: "done", "stop", "nochem", "fail", "halt"
local function totalRaw(raw)
    local t = 0
    for id in pairs(raw) do t = t + count(id) end
    return t
end

local function cycle(key)
    local recipe = RECIPES[key]
    local raw = buildTargets(recipe)
    if not raw then return "fail" end

    local worlds = parseWorlds(getValue(2, "sci_world_list"))
    if #worlds == 0 then worlds = { GetWorldName():upper() } end
    local labWorld = parseWorlds(getValue(2, "sci_lab_world"))[1] or GetWorldName():upper()

    local madeAny = false
    local emptyRounds = 0

    -- Repeat the world list when necessary. This matters when the recipe's
    -- ingredients are spread across several worlds: after crafting, revisit
    -- earlier worlds and look ONLY for the remaining required chemicals.
    for round = 1, 100 do
        if stopRun then return "stop" end
        local collectedThisRound = false

        -- If inventory already contains a complete recipe, go straight to the lab.
        if canMake(key) then
            growtopia.notify("Recipe chemicals ready. Going to Laboratory...")
            if not warpTo(labWorld) then return "fail" end
            local r = labPhase(key, labWorld)
            if r == "stop" then return "stop" end
            if r == "halt" or r == "fail" then return r end
            if r == "done" then madeAny = true end
        end

        for wi, world in ipairs(worlds) do
            if stopRun then return "stop" end
            currentWorldIndex = wi

            if not warpTo(world) then
                growtopia.notify("Could not enter: " .. world)
            else
                local before = totalRaw(raw)
                growtopia.notify("Scanning " .. world .. " for required chemicals...")
                gatherInWorld(raw, true, key)
                if stopRun then return "stop" end

                if totalRaw(raw) > before then
                    collectedThisRound = true
                end

                -- Go to the lab immediately once at least one full batch
                -- can be made from the selected recipe's ingredients.
                if canMake(key) then
                    growtopia.notify("Required chemicals collected. Going to Laboratory...")
                    if not warpTo(labWorld) then return "fail" end
                    local r = labPhase(key, labWorld)
                    if r == "stop" then return "stop" end
                    if r == "halt" or r == "fail" then return r end
                    if r == "done" then madeAny = true end
                end
            end
        end

        -- A station can be on cooldown or its drop can appear slightly late.
        -- Retry the complete world list a few times before declaring resources
        -- exhausted; any successful pickup resets the empty-scan counter.
        if collectedThisRound then
            emptyRounds = 0
        else
            emptyRounds = emptyRounds + 1
            if emptyRounds >= 3 then break end
            growtopia.notify("No new chemicals yet. Re-scanning worlds (" .. emptyRounds .. "/3)...")
            Sleep(1400)
        end
    end

    if stopRun then return "stop" end
    return madeAny and "done" or "nochem"
end

-- Complete the selected recipe using only its required chemicals.
-- Re-scan configured worlds only when another bulk batch needs ingredients.
local function run(key)
    local d = getValue(1, "sci_delay")
    if type(d) == "number" and d >= 50 then
        delayp = d
        delayf = math.max(40, d)
    end

    local label = RECIPES[key].label
    growtopia.notify(label .. " started.")

    local result = cycle(key)
    if result == "done" then
        growtopia.notify(label .. " finished. All available chemicals processed. Total made: " .. hud.count)
    elseif result == "nochem" then
        growtopia.notify(label .. ": no complete recipe chemicals available in the selected worlds.")
    elseif result == "halt" then
        growtopia.notify(label .. " stopped: Laboratory combine failed. Check the lab/drop.")
    elseif result == "fail" then
        growtopia.notify(label .. " stopped: could not complete the laboratory cycle.")
    elseif result == "stop" then
        growtopia.notify(label .. " stopped by user.")
    end
end

-- ==========================================================
--                        UI EVENTS
-- ==========================================================
local selectedRecipes = {}

local function startSelected()
    if running then
        growtopia.notify("Auto Science is already running.")
        return
    end

    if not dropPos then
        growtopia.notify("`4Please set your drop position first!")
        return
    end

    local queue = {}    
    for _, key in ipairs(ORDER) do
        if selectedRecipes[key] then table.insert(queue, key) end
    end
    if #queue == 0 then
        growtopia.notify("Select at least one item toggle first.")
        return
    end

    running = true
    stopRun = false
    pcall(EditToggle, "ModFly", true)
    hud.count = 0
    growtopia.notify("Auto Science started for " .. #queue .. " selected item(s).")

    SNXSR_thread(function()
        for _, key in ipairs(queue) do
            if stopRun then break end
            run(key)
        end
        running = false
        pcall(EditToggle, "ModFly", false)
        currentWorldIndex = 1
        
        if stopRun then
            growtopia.notify("Auto Science stopped.")
        else
            growtopia.notify("All selected items completed.")
        end
        
        pcall(function()
            editToggle("sci_run", false)
        end)
    end)
end

addHook(function(evType, name, value)
    if name == "snxsr_license" then
        SNXSR_ENTERED_KEY = tostring(value or "")
        return
    elseif name == "snxsr_verify" then
        if SNXSR_LOGIN_OK or SNXSR_VERIFYING then return end
        local enteredKey = SNXSR_trim(SNXSR_ENTERED_KEY)
        if enteredKey == "" then
            growtopia.notify("`4Please enter your license key.")
            return
        end

        SNXSR_VERIFYING = true
        growtopia.notify("`9Checking license key...")
        SNXSR_thread(function()
            local callOK, valid, reason = pcall(SNXSR_validatePastebinKey, enteredKey)
            SNXSR_VERIFYING = false

            if not callOK or valid == nil then
                if reason == "url_missing" then
                    growtopia.notify("`4Pastebin RAW URL is not configured in the Lua file.")
                elseif reason == "fetch_unavailable" then
                    growtopia.notify("`4This Growlauncher version does not support fetch().")
                else
                    growtopia.notify("`4Could not reach Pastebin. Check your internet and try again.")
                end
                return
            end

            if valid ~= true then
                local messages = {
                    invalid = "Invalid license key.",
                    banned = "This license key has been banned.",
                    paused = "This license key is paused.",
                    expired = "This license key has expired.",
                    inactive = "This license key is not active.",
                    bad_expiration = "Invalid expiration date in the license list."
                }
                growtopia.notify("`4" .. (messages[reason] or "License verification failed."))
                return
            end

            SNXSR_LOGIN_OK = true
            if SNXSR_PREFS then
                pcall(function()
                    SNXSR_PREFS:set("last_confirmed_key", enteredKey)
                    SNXSR_PREFS:save()
                end)
            end
            growtopia.notify("`2License accepted! Key remembered. Loading SNXSR Auto Science...")
            Sleep(500)
            SNXSR_registerMainUI()
            growtopia.notify("`2SNXSR Auto Science loaded successfully!")
        end)
        return
    end

if type(name) == "string" and name:sub(1, 11) == "sci_select_" then
    if updatingRecipeToggles then return end

    local key = name:sub(12)

    if RECIPES[key] then
        if value then
            selectedRecipes[key] = true

            updatingRecipeToggles = true

            for _, otherKey in ipairs(ORDER) do
                if otherKey ~= key then
                    selectedRecipes[otherKey] = false
                    editToggle("sci_select_" .. otherKey, false)
                end
            end

            updatingRecipeToggles = false
        else
            selectedRecipes[key] = false
        end

        growtopia.notify(
            RECIPES[key].label ..
            (selectedRecipes[key] and " selected." or " deselected.")
        )
    end
    elseif name == "sci_settings" then
        growtopia.notify("Settings menu requested.")
    elseif name == "sci_run" then
        if value then
            startSelected()
        elseif running then
            stopRun = true
            growtopia.notify("Auto Science stopped.")
        end
        elseif name == "sci_setdrop" then
            local p = GetLocal()
        
            if p then
                local x = math.floor(p.posX / 32)
                local y = math.floor(p.posY / 32)
        
                dropPos = {
                    world = GetWorldName():upper(),
                    x = x,
                    y = y
                }
        
                -- Automatically update the two input fields
                editValue("sci_drop_x", tostring(x))
                editValue("sci_drop_y", tostring(y))
        
                hud.drop = dropPos.world .. " (" .. x .. ", " .. y .. ")"
        
                growtopia.notify("Drop position set: " .. hud.drop)
            end
        local p = GetLocal()
        if p then
            dropPos = { world = GetWorldName():upper(), x = math.floor(p.posX / 32), y = math.floor(p.posY / 32) }
            hud.drop = dropPos.world .. " (" .. dropPos.x .. ", " .. dropPos.y .. ")"
            growtopia.notify("Drop position set: " .. hud.drop)
        end
    end
end, "onValue")



-- Auto-load the main tab only when the remembered key passed live Pastebin verification.
if SNXSR_LOGIN_OK then
    SNXSR_thread(function()
        SNXSR_registerMainUI()
    end)
end
