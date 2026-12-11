if type(addCategory) == "function" then
    pcall(addCategory, "SNXSR", "ViewInAr")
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

local LAVA, DOOR, CAVE, GEM = 4, 6, 14, 112
local CLEAR = {[2] = true, [10] = true, [4] = true}
local KEEP = {}
for _, id in ipairs({202, 204, 206, 242, 1796, 2408, 2950, 4428, 4802, 4994, 5260, 5814, 5980, 7188, 8470, 9640, 10410, 11550, 11586, 13200}) do KEEP[id] = true end

local punchDelay, collectOn, storageWorld, warpDelay = 300, false, "", 1500
local dropX, dropY = nil, nil
local running, token, W, H = false, 0, 100, 60
local clearWorld, arrivedVia, dropping = "", "", false
local reconnecting = false
local stuck, sentAt, collected, lavaBad, area = {}, {}, {}, {}, nil
local dropDialog, dropRefused = false, false

local function try(f, ...) local ok, r = pcall(f, ...) if ok then return r end end
local function list(f) local r = try(f) return type(r) == "table" and r or {} end
local function me() return try(GetLocal) end
local function world() return try(GetWorldName) or try(getCurrentWorldName) or "" end

local function amt(id)
    for _, o in pairs(list(GetInventory)) do if o.id == id then return o.amount end end
    return 0
end

local function tile(x, y)
    if x >= 0 and y >= 0 and x < W and y < H then return try(GetTile, x, y) end
end

local function fg(x, y) local t = tile(x, y) return t and t.fg end

local function waitFor(c, ms)
    for _ = 1, ms // 50 do
        if c() then return true end
        Sleep(50)
    end
    return c()
end

local function wname(t) return (t:match("^[^|]+") or t):upper() end
local function inWorld(t) return world():upper() == wname(t) end
local function going() return running and me() ~= nil and inWorld(clearWorld) end
local function pos() local p = me() if p then return p.posX // 32, p.posY // 32 end end
local function at(x, y) local mx, my = pos() return mx == x and my == y end

local function inReach(x, y)
    local mx, my = pos()
    return mx ~= nil and math.abs(x - mx) <= 2 and math.abs(y - my) <= 2
end

local function punch(x, y)
    local p = me()
    if p and inReach(x, y) then SendPacketRaw(false, {type = 3, value = 18, x = p.posX, y = p.posY, px = x, py = y}) end
end

local function needsBreak(x, y)
    local t = tile(x, y)
    return t ~= nil and (CLEAR[t.fg] or (t.fg == 0 and t.bg == CAVE)) or false
end

local function standFree(x, y)
    local t = tile(x, y)
    return t ~= nil and (t.fg == 0 or t.fg == DOOR or (t.fg ~= LAVA and t.collidable == false))
end

local function rowTodo(y)
    local xs = {}
    for x = 0, W - 1 do
        if not stuck[x .. "," .. y] and needsBreak(x, y) then xs[#xs + 1] = x end
    end
    return xs
end

local function walkTo(x, y)
    if at(x, y) then return true end
    local p = me()
    if not p then return false end
    local fx, fy = p.posX, p.posY
    try(FindPath, x, y)
    for i = 1, 100 do
        if at(x, y) then Sleep(200) return true end
        p = me()
        if i >= 20 and p and p.posX == fx and p.posY == fy then return false end
        Sleep(50)
    end
    return at(x, y)
end

local function warpTo(t)
    -- Do not let normal storage/world warps compete with the reconnect worker.
    while running and reconnecting do Sleep(250) end
    if not running then return false end
    if inWorld(t) and (not t:find("|", 1, true) or arrivedVia == t) then return true end
    local rejoin = inWorld(t)
    for _ = 1, 3 do
        if not pcall(growtopia.warpTo, t) then SendPacket(3, "action|join_request\nname|" .. t .. "\ninvitedWorld|0") end
        if rejoin then Sleep(2000) end
        if waitFor(function() return inWorld(t) and me() ~= nil end, 15000) then
            Sleep(warpDelay)
            arrivedVia = t
            return true
        end
    end
    return false
end

local function readWorld()
    local tiles, mx, my, door = list(GetTiles), -1, -1, false
    if not next(tiles) then tiles = list(getTiles) end
    for _, t in pairs(tiles) do
        if t.x > mx then mx = t.x end
        if t.y > my then my = t.y end
        if t.fg == DOOR then door = true end
    end
    W, H = mx + 1, my + 1
    return door
end

local function breakTiles(group, fgOnly)
    local function gone(t)
        if fgOnly then return not CLEAR[fg(t.x, t.y) or 0] end
        return not needsBreak(t.x, t.y)
    end
    local todo = {}
    for _, t in ipairs(group) do
        if inReach(t.x, t.y) and not gone(t) then todo[#todo + 1] = {x = t.x, y = t.y, hits = 0} end
    end
    while #todo > 0 and going() do
        local left = {}
        for _, t in ipairs(todo) do
            if not going() then return end
            if not gone(t) and t.hits < 40 then
                punch(t.x, t.y)
                t.hits = t.hits + 1
                left[#left + 1] = t
                Sleep(punchDelay)
            end
        end
        todo = left
    end
end

local function lavaNear(x, y)
    local n = 0
    for dy = -1, 1 do
        for dx = -1, 1 do
            if fg(x + dx, y + dy) == LAVA then n = n + 1 end
        end
    end
    return n
end

local function fixLava(x, y)
    if not inReach(x, y) then
        local mx, my = pos()
        if not mx then return end
        local spots = {}
        for dy = -2, 2 do
            for dx = -2, 2 do
                local sx, sy = x + dx, y + dy
                if standFree(sx, sy) then spots[#spots + 1] = {sx, sy, lavaNear(sx, sy), math.abs(sx - mx) + math.abs(sy - my)} end
            end
        end
        table.sort(spots, function(a, b) if a[3] ~= b[3] then return a[3] < b[3] end return a[4] < b[4] end)
        for i = 1, math.min(#spots, 5) do
            if not going() or (walkTo(spots[i][1], spots[i][2]) and inReach(x, y)) then break end
        end
    end
    if inReach(x, y) then breakTiles({{x = x, y = y}}, true) end
    if going() and fg(x, y) == LAVA then lavaBad[x .. "," .. y] = true end
end

local function lavaAround(x, y)
    for _ = 1, 9 do
        if not going() then return end
        local mx, my = pos()
        local best, bd
        for dy = -1, 1 do
            for dx = -1, 1 do
                local lx, ly = x + dx, y + dy
                if fg(lx, ly) == LAVA and not lavaBad[lx .. "," .. ly] then
                    local d = math.abs(lx - (mx or lx)) + math.abs(ly - (my or ly))
                    if not best or d < bd then best, bd = {lx, ly}, d end
                end
            end
        end
        if not best then return end
        fixLava(best[1], best[2])
    end
end

local function safeWalk(x, y)
    if at(x, y) then return true end
    lavaAround(x, y)
    if not (going() and walkTo(x, y)) then return false end
    lavaAround(x, y)
    return true
end

local function objPos(o) if o.pos then return o.pos.x, o.pos.y end return o.posX, o.posY end
local function takeable(id) return collectOn and not KEEP[id] and (id == GEM or amt(id) < 200) end

local function exists(id)
    for _, o in pairs(list(GetObjectList)) do if o.id == id then return true end end
    return false
end

local function collectTick()
    local p = me()
    if dropping or not p or not going() then return end
    local now = getTime()
    for _, o in pairs(list(GetObjectList)) do
        if dropping or not going() then return end
        local ox, oy = objPos(o)
        if math.abs(ox - p.posX) <= 112 and math.abs(oy - p.posY) <= 112
            and now - (sentAt[o.id] or -1000) >= 1000 and takeable(o.itemid) then
            SendPacketRaw(false, {type = 11, value = o.id, x = ox, y = oy})
            sentAt[o.id] = now
            Sleep(50)
        end
    end
end

local function usable(A, x, y)
    if fg(x, y) ~= 0 then return false end
    for yy = y + 1, A.y do
        if fg(x, yy) ~= 0 then return false end
    end
    return fg(x - A.dir, y) == 0
end

local function nextTile(A)
    for _ = 1, 2 do
        for _ = 1, 100 do
            local cx, tried = A.sx + A.dir * (3 + 5 * A.k), false
            for row = 0, 2 do
                for i = -2, 2 do
                    local x, y = cx + A.dir * i, A.y - row
                    if A.bad[x .. "," .. y] then
                        tried = true
                    elseif usable(A, x, y) then
                        A.tx, A.ty = x, y
                        return true
                    end
                end
            end
            if not tried then break end
            A.k = A.k + 1
        end
        if A.flipped then return false end
        A.flipped, A.dir, A.k = true, -A.dir, 0
    end
    return false
end

local function standFacing(sx, sy, dir)
    if not walkTo(sx, sy) then return false end
    local p = me()
    if p and p.isLeft == (dir < 0) then return true end
    if walkTo(sx - dir, sy) and walkTo(sx, sy) then
        p = me()
        return p ~= nil and (p.isLeft == nil or p.isLeft == (dir < 0))
    end
    return false
end

local function dropItem(id)
    local before = amt(id)
    dropDialog, dropRefused = false, false
    SendPacket(2, "action|drop\n|itemID|" .. id)
    waitFor(function() return dropDialog or dropRefused end, 1500)
    if not dropDialog then return false end
    Sleep(400)
    SendPacket(2, "action|dialog_return\ndialog_name|drop_item\nitemID|" .. id .. "|\ncount|" .. before)
    return waitFor(function() return amt(id) < before end, 6000)
end

local function dropAll(A, id, t)
    dropping = true

    -- Use the manually saved drop tile in the storage world.
    -- The coordinates represent the tile where the character stands to drop.
    while running and amt(id) > 0 do
        if dropX == nil or dropY == nil then
            dropping = false
            return false
        end

        if not warpTo(t) then
            dropping = false
            return false
        end

        if not walkTo(dropX, dropY) then
            dropping = false
            return false
        end

        if not dropItem(id) then
            dropping = false
            return false
        end
    end

    dropping = false
    return true
end

local function storeFull(min)
    if not collectOn then return true end
    local full = {}
    for id in pairs(collected) do
        if id ~= GEM and amt(id) >= min then full[#full + 1] = id end
    end
    if #full == 0 then return true end
    if not warpTo(storageWorld) then return false, "Couldn't warp to " .. storageWorld end
    if not area then
        local x, y = pos()
        if not x then return false, "Couldn't read your position" end
        area = {sx = x, y = y, dir = 1, k = 0, bad = {}}
    end
    for _, id in ipairs(full) do
        if not running then return end
        if not dropAll(area, id, storageWorld) then return false, "Couldn't drop in " .. storageWorld end
    end
    return running or nil
end

local function goStand(sx, sy)
    local mx, my = pos()
    if mx and my < sy and mx ~= sx and standFree(sx, my) then walkTo(sx, my) end
    return safeWalk(sx, sy)
end

local function clearRow(y)
    local strikes = {}

    while going() do
        -- Scan two rows
        local xs = {}
        local seen = {}

        for _, row in ipairs({y, y + 1}) do
            for _, x in ipairs(rowTodo(row)) do
                local key = x .. "," .. row
                if not seen[key] then
                    seen[key] = true
                    xs[#xs + 1] = {x = x, y = row}
                end
            end
        end

        if #xs == 0 then return true end

        -- Sort left to right
        table.sort(xs, function(a, b)
            if a.x ~= b.x then return a.x < b.x end
            return a.y < b.y
        end)

        -- Exactly 5 columns x 2 rows
        local left = math.max(0, math.min(W - 5, xs[1].x))
        local right = math.min(W - 1, left + 4)
        local cx = math.min(W - 1, left + 2)

        local group = {}
        for _, t in ipairs(xs) do
            if t.x >= left and t.x <= right then
                group[#group + 1] = t
            end
        end

        -- Position above the 5x2 area
        local stood = false

        for _, o in ipairs({
            {0, -1},
            {-1, -1},
            {1, -1},
            {-2, -1},
            {2, -1},
            {0, 0},
            {-1, 0},
            {1, 0},
            {0, 1}
        }) do
            if standFree(cx + o[1], y + o[2])
                and goStand(cx + o[1], y + o[2]) then
                stood = true
                break
            end

            if not going() then return end
        end

        if stood then
            breakTiles(group)
        end

        if not going() then return end

        for _, t in ipairs(group) do
            if needsBreak(t.x, t.y) then
                local key = t.x .. "," .. t.y

                strikes[key] = (strikes[key] or 0) + 1

                if strikes[key] >= 3 then
                    stuck[key] = true
                end
            end
        end

        local r, why = storeFull(200)
        if r ~= true then return r, why end
    end
end

local function sweepFloor()
    local skip = {}
    for _ = 1, 300 do
        if not going() then return end
        local r, why = storeFull(200)
        if r ~= true then return r, why end
        local p = me()
        if not p or not going() then return end
        local best, bd
        for _, o in pairs(list(GetObjectList)) do
            if not skip[o.id] and takeable(o.itemid) then
                local ox, oy = objPos(o)
                local d = math.abs(ox - p.posX) + math.abs(oy - p.posY)
                if not best or d < bd then best, bd = o, d end
            end
        end
        if not best then return true end
        local ox, oy = objPos(best)
        local px, py = (ox + 8) // 32, (oy + 8) // 32
        for _, o in ipairs({{0, 0}, {-1, 0}, {1, 0}, {0, -1}, {0, 1}}) do
            if standFree(px + o[1], py + o[2]) and safeWalk(px + o[1], py + o[2]) then
                sentAt[best.id] = nil
                waitFor(function() return not exists(best.id) end, 1500)
                break
            end
        end
        if exists(best.id) then skip[best.id] = true end
    end
    return true
end

local function clearAll()
    if not waitFor(readWorld, 10000) then return false, "No white door found in " .. clearWorld end
    for y = 0, H - 1 do
        if #rowTodo(y) > 0 then
            local r, why = clearRow(y)
            if r ~= true then return r, why end
        end
    end
    if not collectOn then return true end
    local r, why = sweepFloor()
    if r ~= true then return r, why end
    return storeFull(1)
end

local function stop(msg)
    running, dropping, reconnecting, token = false, false, false, token + 1
    try(editToggle, "acl_run", false)
    if msg then try(sendNotification, msg) end
end

-- Reconnect only when Growlauncher reports no local player or the world is
-- empty/EXIT. Two consecutive checks avoid reacting to brief transition gaps.
local function disconnected()
    local p = me()
    local w = tostring(world() or ""):upper()
    return p == nil or w == "" or w == "EXIT"
end

local function reconnectMonitor(tk)
    local lostChecks = 0
    while running and token == tk do
        Sleep(1500)
        if not (running and token == tk) then break end

        if disconnected() then
            lostChecks = lostChecks + 1
        else
            lostChecks = 0
        end

        if lostChecks >= 2 and clearWorld ~= "" then
            reconnecting = true
            lostChecks = 0

            while running and token == tk do
                -- Use the saved Auto Clear world; do not change clearWorld.
                local target = clearWorld
                local ok = pcall(function()
                    growtopia.warpTo(target)
                end)
                if not ok then
                    pcall(SendPacket, 3,
                        "action|join_request\nname|" .. target .. "\ninvitedWorld|0")
                end

                -- Require both the expected world and a valid local player.
                if waitFor(function()
                    return me() ~= nil and inWorld(target)
                end, 15000) then
                    Sleep(1500)
                    if me() ~= nil and inWorld(target) then break end
                end

                Sleep(2000)
            end

            reconnecting = false
        end
    end
    reconnecting = false
end

local function main(tk)
    while running and token == tk do
        -- Pause the clearing worker while the reconnect worker restores the world.
        while running and token == tk and reconnecting do Sleep(250) end
        if not (running and token == tk) then return end

        if disconnected() then
            Sleep(500)
        elseif not warpTo(clearWorld) then
            -- A failed warp is not immediately fatal; let the monitor recover
            -- actual disconnects, otherwise retry the normal world warp.
            Sleep(1500)
        else
            local r, why = clearAll()
            if not (running and token == tk) then return end
            if reconnecting or disconnected() then
                -- A clear operation may have exited early because the connection
                -- disappeared. Wait for recovery, then restart the scan safely.
                while running and token == tk and reconnecting do Sleep(250) end
            elseif r == true then
                return stop(clearWorld .. " cleared")
            elseif r == false then
                return stop(why)
            end
        end
    end
end

local function start()
    if running then return end
    local here = world():upper()
    local err = (here == "" or not me()) and "Enter the world to clear first"
        or not readWorld() and "No white door found in this world"
        or collectOn and (storageWorld == "" or wname(storageWorld) == here) and "Set a storage world (not this world)"
        or collectOn and (dropX == nil or dropY == nil) and "Set the drop position in your storage world"
    if err then return stop(err) end
    clearWorld, running, token = here, true, token + 1
    reconnecting = false
    stuck, sentAt, collected, lavaBad, area, arrivedVia = {}, {}, {}, {}, nil, ""
    try(editToggle, "ModFly", true)
    try(editToggle, "Antibounce", true)
    local tk = token
    runThread(function()
        local ok, e = pcall(main, tk)
        if not ok then stop(tostring(e)) end
    end)
    runThread(function()
        reconnectMonitor(tk)
    end)
    runThread(function()
        while running and token == tk do
            if not reconnecting and collectOn then pcall(collectTick) end
            Sleep(150)
        end
    end)
end

local ui = UserInterface.new("SNXSR Auto Clear", "CleaningServices")
ui:addLabelApp("SNXSR Auto Clear", "CleaningServices")
---ui:addLabel(" ")
ui:addToggleButton("Start / Stop", false, "acl_run")

ui:addSlider(
    "Punch Delay (ms)",
    150,
    500,
    300,
    10,
    false,
    "acl_punch"
)

ui:addTooltip(
    "AUTO DROP",
    "Collect dropped items and send full stacks to your configured storage world and drop tile.",
    "Inventory",
    false
)

-- SETTINGS
local settings = ui:addDialog(
    "⚙ SETTINGS",
    "Configure Auto Drop settings",
    {}
)

ui:addChildToggle(
    settings.menu,
    "Enable Auto Drop",
    false,
    "acl_collect",
    false
)

ui:addChildInputString(
    settings.menu,
    "Storage World",
    "",
    "World",
    "WORLD or WORLD|DOOR",
    "Warehouse",
    "acl_store"
)

ui:addChildButton(
    settings.menu,
    "Use Current World",
    "acl_current_world"
)

ui:addChildInputInt(
    settings.menu,
    "Drop X",
    "",
    "X Coordinate",
    "Enter X",
    "Move",
    "acl_drop_x"
)

ui:addChildInputInt(
    settings.menu,
    "Drop Y",
    "",
    "Y Coordinate",
    "Enter Y",
    "Move",
    "acl_drop_y"
)

ui:addChildButton(
    settings.menu,
    "SET DROP POSITION",
    "acl_drop_position"
)

ui:addChildSlider(
    settings.menu,
    "Warp Delay (ms)",
    0,
    5000,
    1500,
    100,
    false,
    "acl_warp"
)




function OnValue(vtype, name, value)
    local on = value == true or value == 1 or value == "1" or value == "true"

    if name == "acl_run" then
        if on then start() else stop() end

    elseif name == "acl_punch" then
        punchDelay = math.max(150, math.min(500, math.floor(tonumber(value) or punchDelay)))

    elseif name == "acl_collect" then
        collectOn = on

    elseif name == "acl_store" then
        storageWorld = tostring(value or ""):gsub("%s", ""):upper()

    elseif name == "acl_drop_x" then
        dropX = math.floor(tonumber(value) or dropX or 0)

    elseif name == "acl_drop_y" then
        dropY = math.floor(tonumber(value) or dropY or 0)

    elseif name == "acl_current_world" then
        local current = tostring(world() or ""):gsub("%s", ""):upper()
        if current ~= "" then
            storageWorld = current
            try(editValue, "acl_store", storageWorld)
            try(sendNotification, "Storage world set to " .. storageWorld)
        end

    elseif name == "acl_drop_position" then
        local x, y = pos()
        if x ~= nil and y ~= nil then
            dropX, dropY = x, y
            try(editValue, "acl_drop_x", tostring(dropX))
            try(editValue, "acl_drop_y", tostring(dropY))
            try(sendNotification, "Drop position set: X " .. dropX .. " / Y " .. dropY)
        else
            try(sendNotification, "Unable to read current tile position")
        end

    elseif name == "acl_warp" then
        warpDelay = math.max(0, math.min(5000, math.floor(tonumber(value) or warpDelay)))
    end
end

function OnDraw()
    removeHook("ondraw")

    runCoroutine(function()
        Sleep(6000)

        -- Register the SNXSR category first, then insert this UI module.
        addCategory("SNXSR", "CleaningServices")

        local json = ui:generateJSON()
        if type(json) ~= "string" or json == "" then
            try(sendNotification, "SNXSR Auto Clear: UI JSON generation failed")
            return
        end

        json = json:gsub(
            '"sub_name"',
            '"description":"SNXSR Auto Clear World.","sub_name"',
            1
        )

        addIntoModule(json, "SNXSR")
        try(sendNotification, "SNXSR: Script loaded successfully!")
    end)
end

local function hook(f, name)
    addHook(function(...) local ok, r = pcall(f, ...) return ok and r or false end, name)
end

hook(function(p)
    if not running or p.type ~= 11 then return false end
    for _, o in pairs(list(GetObjectList)) do
        if o.id == p.value then
            if dropping or not going() or not takeable(o.itemid) then return true end
            collected[o.itemid] = true
            return false
        end
    end
    return false
end, "onSendPacketRaw")

hook(function(v)
    local s = tostring(v.v2)
    if v.v1 == "OnDialogRequest" and s:find("drop_item", 1, true) then
        dropDialog = true
        return dropping
    end
    if v.v1 == "OnTextOverlay" and s:find("emptier spot", 1, true) then dropRefused = true end
    return false
end, "onVariant")

applyHook()
try(sendNotification, "SNXSR: Fetching configuration...")
