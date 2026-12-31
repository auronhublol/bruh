-- Run this entry point on each place load. Other maps have no fishing setup.
local startup = {}
-- Daily restarts in Thailand time (UTC+7). All margins are seconds.
startup.schedule = {
    hours = {2, 12, 17}, blockDeparture = 300, returnCar = 180, walkHome = 120, resumeAfter = 120,
}
function startup.restartWait(lead, after)
    local seconds = (workspace:GetServerTimeNow() + 7 * 3600) % 86400
    for _, hour in ipairs(startup.schedule.hours) do
        local untilReset = hour * 3600 - seconds
        if untilReset <= lead and untilReset > -after then return untilReset + after end
    end
    return 0
end

function startup.nearRestart(lead)
    return startup.restartWait(lead, startup.schedule.resumeAfter) > 0
end

do
    local LOW_GRAPHICS = true
    local TARGET_FPS = 30
    local MAIN_MENU = 94073499984480
    local ROLEPLAY = 92008398898600
    if not game:IsLoaded() then game.Loaded:Wait() end
    if game.PlaceId ~= MAIN_MENU and game.PlaceId ~= ROLEPLAY then return end

    -- Auto-execute and a queued launch can both run during the same arrival.
    local env = type(getgenv) == "function" and getgenv() or _G
    local last = env.SaimaiRoomStartup
    if type(last) == "table" and last.job == game.JobId and last.place == game.PlaceId
        and (last.joiningMenu or math.abs(os.clock() - last.time) < 10) then return end
    env.SaimaiRoomStartup = {job = game.JobId, place = game.PlaceId, time = os.clock()}

    if type(setfpscap) == "function" then
        local ok, err = pcall(setfpscap, TARGET_FPS)
        if not ok then warn("[Graphics] FPS cap failed", err) end
    else
        warn("[Graphics] setfpscap unavailable")
    end

    if LOW_GRAPHICS then
        -- Some clients restrict graphics settings. Apply scene changes independently.
        local changed = pcall(function()
            UserSettings():GetService("UserGameSettings").SavedQualityLevel = Enum.SavedQualitySetting.QualityLevel1
        end)
        if not changed then warn("[Graphics] Set Graphics Quality to 1 manually if needed") end

        local lighting = game:GetService("Lighting")
        local function simplify(obj)
            if obj:IsA("PostEffect") or obj:IsA("ParticleEmitter") or obj:IsA("Trail")
                or obj:IsA("Beam") or obj:IsA("Smoke") or obj:IsA("Fire")
                or obj:IsA("Sparkles") or obj:IsA("Clouds") then
                obj.Enabled = false
            elseif obj:IsA("Light") then
                obj.Shadows = false
            elseif obj:IsA("Explosion") then
                obj.Visible = false
            end
        end
        local function watchScene(root)
            root.DescendantAdded:Connect(simplify)
            task.spawn(function()
                for index, obj in ipairs(root:GetDescendants()) do
                    simplify(obj)
                    if index % 500 == 0 then task.wait() end
                end
            end)
        end
        watchScene(lighting)
        watchScene(workspace)
        pcall(function() lighting.GlobalShadows = false end)
        pcall(function()
            local terrain = workspace.Terrain
            terrain.WaterWaveSize = 0
            terrain.WaterWaveSpeed = 0
            terrain.WaterReflectance = 0
        end)
    end

    -- For runners without auto-execute, reload the workspace copy on teleport.
    local queue = queue_on_teleport or queueonteleport
    if type(queue) == "function" and type(isfile) == "function" and type(readfile) == "function" then
        local ok, exists = pcall(isfile, "new.lua")
        if ok and exists then
            local queued, err = pcall(queue, [[
                if not game:IsLoaded() then game.Loaded:Wait() end
                if game.PlaceId == 94073499984480 or game.PlaceId == 92008398898600 then
                    local start, err = loadstring(readfile("new.lua"))
                    if start then start() else warn(err) end
                end
            ]])
            if not queued then warn("[Startup] Could not queue new.lua", err) end
        end
    end

    -- Shared by accounts using the same executor workspace.
    local players = game:GetService("Players")
    while not players.LocalPlayer or not players.LocalPlayer.Parent do task.wait(0.2) end
    local me = players.LocalPlayer
    local uid = me.UserId
    local folder = "SaimaiRooms"
    local path = folder .. "/" .. uid .. ".txt"

    -- One file per account keeps concurrent writes separate. The filename
    -- registers the account for roster checks even after a reservation expires.
    local function reserve(room, phase)
        writefile(path, ("%d %s %d"):format(room, phase, os.time() + 60))
    end

    local function register()
        if not isfolder(folder) then
            pcall(makefolder, folder)
            assert(isfolder(folder), "Cannot create shared room folder")
        end
        if not isfile(path) then reserve(0, "idle") end
    end

    local malformed = {}
    local function snapshot(checkPending)
        local accounts, claimed, own = {}, {}, false
        for _, file in ipairs(listfiles(folder)) do
            local id = tonumber(file:match("(%d+)%.txt$"))
            if id == uid then
                own = true
            elseif id then
                accounts[id] = true
                local room, phase, expires = readfile(file):match("^(%d+) (%a+) (%d+)$")
                if not room then
                    task.wait(0.1)
                    room, phase, expires = readfile(file):match("^(%d+) (%a+) (%d+)$")
                end
                if not room then
                    -- A crashed writer may leave an empty file. Keep the roster ID
                    -- but allow a full reservation lifetime before ignoring its claim.
                    malformed[id] = malformed[id] or os.clock()
                    assert(os.clock() - malformed[id] >= 60, "Waiting for incomplete room reservation")
                else
                    malformed[id] = nil
                end
                if room and tonumber(expires) > os.time() and (phase == "joining" or (checkPending and id < uid)) then
                    claimed[tonumber(room)] = true
                end
            end
        end
        assert(own, "Cannot verify shared room folder")
        return accounts, claimed
    end

    local retryAfter = {}
    local function menuWait()
        return startup.restartWait(startup.schedule.walkHome, startup.schedule.resumeAfter + uid % 16)
    end
    local function inMenu()
        return game.PlaceId == MAIN_MENU and players.LocalPlayer == me and me.Parent ~= nil
    end

    local function joinRoom(remote, id)
        local failure
        local deadline = os.clock() + 30
        local errors = remote.OnClientEvent:Connect(function(kind, result)
            if kind == "rpError" and type(result) == "table"
                and (not result.roomId or tonumber(result.roomId) == id) then
                failure = result.message or "Roleplay join failed"
            end
        end)
        local teleport = me.OnTeleport:Connect(function(state)
            if state == Enum.TeleportState.Failed then
                failure = "Teleport failed"
            else
                deadline = math.max(deadline, os.clock() + 45)
            end
        end)
        local failed = game:GetService("TeleportService").TeleportInitFailed:Connect(function(player, _, message)
            if player == me then failure = message or "Teleport could not start" end
        end)
        local _, err = pcall(function()
            remote:FireServer("rpJoin", {roomId = id})
            local renew = os.clock() + 20
            while inMenu() and not failure and os.clock() < deadline do
                if os.clock() >= renew then
                    pcall(reserve, id, "joining")
                    renew = os.clock() + 20
                end
                task.wait(0.25)
            end
        end)
        errors:Disconnect()
        teleport:Disconnect()
        failed:Disconnect()
        if inMenu() then
            retryAfter[id] = os.clock() + 40
            warn("[Rooms] Join failed for room", id, failure or err or "Teleport timed out")
        end
    end

    local function pickRoom()
        local remote = game:GetService("ReplicatedStorage"):WaitForChild("SaimaiRoomRemote", 15)
        assert(remote, "Room browser unavailable")

        local function request(action, event, id)
            local reply, failure
            local listener = remote.OnClientEvent:Connect(function(kind, data)
                if type(data) ~= "table" then return end
                if kind == "rpError" and (not data.roomId or tonumber(data.roomId) == id) then
                    failure = data.message or "Room request failed"
                elseif kind == event and (not id or tonumber(data.roomId) == id) then
                    reply = data
                end
            end)
            local sent, err = pcall(function()
                if id then remote:FireServer(action, {roomId = id}) else remote:FireServer(action) end
            end)
            local deadline = os.clock() + 15
            while sent and inMenu() and not reply and not failure and os.clock() < deadline do task.wait(0.1) end
            listener:Disconnect()
            assert(sent, err)
            assert(reply, failure or "Room request timed out")
            return reply
        end

        reserve(0, "idle")
        local data = request("rpRooms", "rpRoomsData")
        assert(data.status ~= "unknown" and type(data.rooms) == "table", "Room counts unavailable")
        local candidates = {}
        for _, room in ipairs(data.rooms) do
            local id, count = tonumber(room.id), tonumber(room.count)
            if id and id >= 100 and id <= 149 and room.canJoin == true
                and (retryAfter[id] or 0) <= os.clock()
                and not room.unknown and count and count >= 0 then
                table.insert(candidates, {id = id, count = count})
            end
        end
        table.sort(candidates, function(a, b)
            if a.count == b.count then return a.id < b.id end
            return a.count < b.count
        end)

        for _, room in ipairs(candidates) do
            if not inMenu() or menuWait() > 0 then return end
            -- Simultaneous claims go to the lowest user ID. A committed join
            -- always wins, including when a lower ID starts later.
            reserve(room.id, "pending")
            task.wait(0.5)
            local _, claimed = snapshot(true)
            if not claimed[room.id] then
                reserve(room.id, "joining")
                local received, roster = pcall(request, "rpRoster", "rpRosterData", room.id)
                if not received then
                    retryAfter[room.id] = os.clock() + 25
                    error(roster)
                end
                local accounts, taken = snapshot(false)
                local clear = not taken[room.id] and type(roster.players) == "table"
                    and #roster.players >= room.count
                if clear then
                    for _, member in ipairs(roster.players) do
                        local id = tonumber(member.u)
                        if not id or id <= 0 or accounts[id] then clear = false break end
                    end
                end
                if clear and inMenu() then
                    -- A roster request can cross the restart boundary.
                    if menuWait() > 0 then return end
                    print(("Joining RP room #%d | Players: %d"):format(room.id, #roster.players))
                    joinRoom(remote, room.id)
                    return
                end
                task.wait(1)
            end
        end
        reserve(0, "idle")
        warn("No verified separate RP room available in 100-149")
    end

    if game.PlaceId == MAIN_MENU then
        local run = env.SaimaiRoomStartup
        run.joiningMenu = true
        local attempts = 0
        while inMenu() do
            local _, problem = pcall(function()
                register()
                local waitTime = menuWait()
                if waitTime > 0 then
                    reserve(0, "idle")
                    print(("[Rooms] Scheduled restart. Waiting %ds before refreshing rooms"):format(math.ceil(waitTime)))
                    repeat
                        task.wait(math.min(5, waitTime))
                        waitTime = menuWait()
                    until waitTime <= 0 or not inMenu()
                    if not inMenu() then return end
                    attempts = 0
                    retryAfter = {}
                end
                pickRoom()
            end)
            if not inMenu() then break end
            pcall(reserve, 0, "idle")
            attempts = attempts + 1
            local delay = math.min(12, 2 * attempts) + math.random(1, 4)
            warn("[Rooms] Retrying in", delay, "seconds", problem or "")
            task.wait(delay)
        end
        run.joiningMenu = false
        return
    end
    local registered, err = pcall(register)
    if not registered then warn("[Rooms] Shared workspace unavailable", err) end
end

-- =========================================
-- ANTI-AFK
-- =========================================
local VirtualUser = game:GetService("VirtualUser")
local Players = game:GetService("Players")

local player = Players.LocalPlayer or Players.PlayerAdded:Wait()
local START_AUTOMATION_ENABLED = true -- Set false to start with the automation master switch OFF.
startup.point = Vector3.new(7155.531, 637.000, -192.296)
startup.arrived = false

local GT3_SLOT_OVERRIDE = nil -- For multiple GT3s, paste the full quoted slot shown in the garage log.

-- Keep routine fishing chatter out of the executor log while preserving
-- vehicle, vending, garage, and other non-fishing messages.
local nativePrint = print
local nativeWarn = warn
local function isFishingLog(...)
    local pieces = {}
    for i = 1, select("#", ...) do
        pieces[i] = tostring(select(i, ...))
    end
    local message = string.lower(table.concat(pieces, " "))
    return message:find("fish", 1, true) ~= nil
        or message:find("bait", 1, true) ~= nil
end
local function print(...)
    if not isFishingLog(...) then nativePrint(...) end
end
local function warn(...)
    if not isFishingLog(...) then nativeWarn(...) end
end

print("[FishAuto] Main build loaded: per-tap fishTap timing solver")

player.Idled:Connect(function()
    VirtualUser:CaptureController()
    VirtualUser:ClickButton2(Vector2.new(0, 0))
    print("[AntiAFK] Prevented idle kick")
end)
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local PathfindingService = game:GetService("PathfindingService")
local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")
local CombatRemote = ReplicatedStorage:WaitForChild("CombatRemote")
local HttpService = game:GetService("HttpService")

-- Each client owns its snapshot. A shared signal wakes all balance reporters.
do
    local folder, config = "SaimaiMoney", "DiscordWebhook.txt"
    local path = folder .. "/" .. player.UserId .. ".json"
    local signal = folder .. "/refresh.txt"
    local lastSignal
    local account = { name = player.Name, id = player.UserId }
    local send = request or http_request or (syn and syn.request)
    local function save()
        account.updated = os.time()
        writefile(path, HttpService:JSONEncode(account))
    end

    local function refresh()
        -- A snapshot is a reply, not a new gain notification. Preserve the
        -- timestamp of the last seller/vending balance if no live bank exists.
        local now = DateTime.now().UnixTimestampMillis
        local cash = tonumber(player:GetAttribute("Cash"))
        local bank = tonumber(player:GetAttribute("Bank"))
        if cash then account.cash, account.cashAt = cash, os.time() end
        if bank then account.bank, account.bankAt = bank, os.time() end
        account.refreshedAt = now
        save()
    end

    local function poll()
        local token = isfile(signal) and readfile(signal) or ""
        if token ~= "" and token ~= lastSignal then
            refresh()
            lastSignal = token
        elseif os.time() - (account.updated or 0) >= 15 then
            save()
        end
    end

    local function money(value)
        if not value then return "unknown" end
        local digits = tostring(math.floor(value)):reverse():gsub("(%d%d%d)", "%1,")
        return "฿" .. digits:reverse():gsub("^,", "")
    end

    local function report(gain, source)
        local url = readfile(config):match("^%s*(.-)%s*$")
        if url == "" then return end
        assert(url:match("^https://discord%.com/api/webhooks/%d+/[%w_%-]+$"), "Invalid Discord webhook URL")
        assert(type(send) == "function", "HTTP requests unavailable")
        -- A later simultaneous signal also refreshes every earlier request.
        local requestedAt = DateTime.now().UnixTimestampMillis
        writefile(signal, HttpService:GenerateGUID(false))
        refresh()
        task.wait(3)
        local rows, replies, total = {}, 0, 0
        local partial = false
        local now = os.time()
        for _, file in ipairs(listfiles(folder)) do
            if file:match("%d+%.json$") then
                local ok, entry = pcall(function() return HttpService:JSONDecode(readfile(file)) end)
                if ok and type(entry) == "table" and type(entry.name) == "string"
                    and now - (tonumber(entry.updated) or 0) <= 45 then
                    local replied = (tonumber(entry.refreshedAt) or 0) >= requestedAt
                    if replied then replies = replies + 1 end
                    local status = replied and "🟢 Online" or "🟡 Online · cached"
                    local cash, balance = tonumber(entry.cash), tonumber(entry.bank)
                    total = total + (cash or 0) + (balance or 0)
                    if not cash or not balance then partial = true end
                    local bank = money(balance)
                    if balance and tonumber(entry.bankAt) then
                        bank = bank .. " <t:" .. entry.bankAt .. ":R>"
                    end
                    local detail = ("Cash %s  •  Bank %s"):format(money(cash), bank)
                    if not replied then detail = detail .. "\nLast update <t:" .. entry.updated .. ":R>" end
                    table.insert(rows, {name = entry.name .. "  ·  " .. status, value = detail})
                end
            end
        end
        table.sort(rows, function(a, b) return a.name < b.name end)
        local body = HttpService:JSONEncode({
            embeds = {{
                title = ("%s gained %s (%s)"):format(account.name, money(gain), source),
                color = 3066993,
                description = ("%d online  •  %d refreshed"):format(#rows, replies),
                fields = rows,
                footer = {text = "Total cash + bank: " .. money(total)
                    .. (partial and " (known balances only)" or "")},
            }},
            allowed_mentions = { parse = {} },
        })
        for attempt = 1, 3 do
            local response = send({Url = url, Method = "POST", Body = body,
                Headers = {["Content-Type"] = "application/json"}})
            local status = tonumber(response.StatusCode)
            if status and status >= 200 and status < 300 then return end
            if status ~= 429 or attempt == 3 then
                warn("[Money] Discord rejected report, HTTP", status)
                return
            end
            local retry = HttpService:JSONDecode(response.Body)
            task.wait((tonumber(retry.retry_after) or 2) + math.random())
        end
    end

    function startup.money(state)
        if not account.ready or type(state) ~= "table" then return end
        local gain, source = 0, nil
        for _, key in ipairs({"cash", "bank"}) do
            local value = tonumber(state[key])
            if value then
                local previous = account[key]
                if previous then
                    gain = gain + value - previous
                    if value > previous then source = source and "cash + bank" or key end
                end
                account[key] = value
                account[key .. "At"] = os.time()
            end
        end
        if not pcall(save) then warn("[Money] Could not save account balance") end
        if gain > 0 then
            task.defer(function()
                if not pcall(report, gain, source) then
                    warn("[Money] Report failed. Check DiscordWebhook.txt and HTTP support")
                end
            end)
        end
    end

    local ok = pcall(function()
        if not isfile(config) then writefile(config, "") end
        if not isfolder(folder) then pcall(makefolder, folder) end
        assert(isfolder(folder))
        if isfile(path) then
            local valid, prior = pcall(function() return HttpService:JSONDecode(readfile(path)) end)
            if valid and type(prior) == "table" and prior.id == player.UserId then
                account.bank, account.bankAt = tonumber(prior.bank), tonumber(prior.bankAt) or 0
            end
        end
        account.ready = true
        local function balanceChanged()
            startup.money({cash = player:GetAttribute("Cash"), bank = player:GetAttribute("Bank")})
        end
        player:GetAttributeChangedSignal("Cash"):Connect(balanceChanged)
        player:GetAttributeChangedSignal("Bank"):Connect(balanceChanged)
        balanceChanged()
        task.spawn(function()
            while player.Parent do
                task.wait(0.75)
                if player.Parent then pcall(poll) end
            end
        end)
    end)
    if not ok then warn("[Money] Shared balance files unavailable") end
end

-- Discord /send runs independently of fishing, only after the Roleplay place gate.
task.spawn(function()
    if not (isfolder and makefolder and isfile and readfile and writefile) then
        return warn("[Bank] Workspace APIs unavailable, listener disabled")
    end
    local phone = ReplicatedStorage:WaitForChild("PhoneRemotes", 20)
    local bank = phone and phone:WaitForChild("BankRequest", 15)
    if not bank or not bank:IsA("RemoteFunction") then return warn("[Bank] Bank unavailable") end

    local folder = "SaimaiTransfers"
    if not isfolder(folder) then pcall(makefolder, folder) end
    local path = folder .. "/" .. player.UserId .. ".json"
    local command = folder .. "/request.json"
    local env = type(getgenv) == "function" and getgenv() or _G
    local session = HttpService:GenerateGUID(false)
    env.SaimaiBankListener = session
    local status = {session = session, name = player.Name}
    local function active()
        return player.Parent and env.SaimaiBankListener == session
    end
    local function save()
        if not active() then return end
        status.time = os.time()
        writefile(path, HttpService:JSONEncode(status))
    end

    -- A lookup may return a masked version of the requested account.
    local function matches(value, account)
        if type(value) == "number" then return value == tonumber(account) end
        if type(value) ~= "string" then return false end
        local shown = value:gsub("[%s%-]", ""):gsub("•", "*"):gsub("●", "*"):gsub("[xX]", "*")
        if shown == account then return true end
        if #shown == 5 and shown:match("^%d+$") then return account:find(shown, 1, true) ~= nil end
        if #shown ~= 10 or shown:find("[^%d*]") or #(shown:gsub("%*", "")) < 5 then return false end
        for i = 1, 10 do
            local digit = shown:sub(i, i)
            if digit ~= "*" and digit ~= account:sub(i, i) then return false end
        end
        return true
    end

    local function balance()
        local view = bank:InvokeServer("init")
        if not view or view.ready == false or not tonumber(view.bank) then return end
        local number = tostring(view.account or ""):gsub("[%s%-]", "")
        if type(view.account) == "number" then number = string.format("%010d", view.account) end
        status.source = #number == 10 and number:match("^%d+$") or nil
        -- BankApp only presents a daily allowance for nonnegative values.
        local daily = tonumber(view.dailyLeft)
        if daily and daily < 0 then daily = nil end
        return math.floor(tonumber(view.bank)), daily
    end

    local function lookup(account)
        local target = bank:InvokeServer("lookup", "account", account, "")
        if target and target.found and target.token and target.token ~= "" and tonumber(target.userId)
            and matches(target.account, account) and type(target.name) == "string" and target.name ~= "" then
            return target
        end
    end

    local pending
    local function poll()
        if not isfile(command) then return end
        local req = HttpService:JSONDecode(readfile(command))
        if type(req) ~= "table" or type(req.sessions) ~= "table"
            or req.sessions[tostring(player.UserId)] ~= session or type(req.id) ~= "string"
            or type(req.expires) ~= "number" or req.expires <= os.time()
            or type(req.account) ~= "string" or #req.account ~= 10 or not req.account:match("^%d+$")
            or (req.amount ~= "all" and (type(req.amount) ~= "number" or req.amount % 1 ~= 0
                or req.amount < 1 or req.amount > 1000000)) then return end

        if req.phase == "review" and status.id ~= req.id then
            pending = nil
            status.id, status.result = req.id, "Lookup failed"
            status.recipient, status.username, status.amount, status.sent = nil, nil, nil, 0
            local funds, daily = balance()
            if not funds then return end
            if req.source and req.source ~= status.source then status.result = "Sender changed" return end
            local amount = req.amount == "all" and (funds - 1000) or req.amount
            if amount <= 0 then status.result = "At or below reserve" return end
            if funds < amount then status.result = "Insufficient balance" return end
            if daily ~= nil and daily < amount then
                status.result = ("Daily allowance ฿%s left, ฿%s requested"):format(daily, amount)
                return
            end
            local target = lookup(req.account)
            if not target then return end
            if tonumber(target.userId) == player.UserId then status.result = "Recipient account" return end
            pending = {id=req.id, account=req.account, mode=req.amount, amount=amount, expires=req.expires, source=req.source}
            status.amount = amount
            status.recipient, status.username = tostring(target.userId), target.name
            status.result = "Ready"
            save()
        elseif req.phase == "send" and pending and pending.id == req.id and pending.account == req.account
            and pending.mode == req.amount and pending.expires > os.time() and req.source == pending.source
            and req.recipient == status.recipient and type(req.amounts) == "table"
            and req.amounts[tostring(player.UserId)] == pending.amount then
            local remaining = pending.amount
            pending = nil -- consume before yielding, including on timeout or a lost response
            while remaining > 0 do
                status.result = "Recheck failed"
                local target = lookup(req.account)
                if not target or tostring(target.userId) ~= req.recipient then return end
                local funds, daily = balance()
                if not funds or (req.source and req.source ~= status.source) or funds < remaining or (daily and daily < remaining)
                    or (req.amount == "all" and funds - remaining ~= 1000) then
                    status.result = "Balance or limit changed"
                    return
                end
                local batch = math.min(remaining, 1000000)
                if not active() or os.time() >= req.expires then status.result = "Expired" return end
                local current = HttpService:JSONDecode(readfile(command))
                if current.id ~= req.id or current.phase ~= "send" then status.result = "Expired" return end
                status.result = "Unconfirmed"
                save()
                if not active() then return end
                local result = bank:InvokeServer("transfer", target.token, target.userId, batch, "")
                if result and result.ok == false then status.result = "Rejected" return end
                if not result or not result.ok or type(result.slip) ~= "table"
                    or tonumber(result.slip.amount) ~= batch then return end
                status.sent = status.sent + batch
                remaining = remaining - batch
                status.result = remaining == 0 and "Sent" or "Sending"
                save()
                if remaining > 0 then task.wait(2) end
            end
        end
    end

    pcall(balance)
    local retrySource = os.time() + 60
    save()
    print("[Bank] Listening for owner-confirmed Discord transfers")
    while active() do
        if not status.source and os.time() >= retrySource then
            retrySource = os.time() + 60
            pcall(balance)
        end
        local before = status.result
        local ok = pcall(poll)
        if not ok then warn("[Bank] Request failed. Check transfer history before retrying.") end
        if before ~= status.result or os.time() - status.time >= 3 then pcall(save) end
        task.wait(0.75)
    end
end)

local character = player.Character or player.CharacterAdded:Wait()
local humanoid = character:WaitForChild("Humanoid")
local rootPart = character:WaitForChild("HumanoidRootPart")

-- Downed players can retain positive health and the same Humanoid.
local death = { pending = false, retryAt = 0 }
function death.paused()
    return death.pending or player:GetAttribute("SaimaiDead") == true
        or humanoid.Health <= 0 or player.Character ~= character or not rootPart.Parent
end

-- SeatPart can clear before the seat weld is removed. Only turn the character
-- once it has been physically separate from its last seat for half a second.
local onFoot = {}
do
    local lastSeat = humanoid.SeatPart
    local detachedAt = nil
    local function updateSeat()
        lastSeat = humanoid.SeatPart or lastSeat
        detachedAt = nil
    end
    local seatConnection
    function onFoot.bind()
        if seatConnection then seatConnection:Disconnect() end
        lastSeat, detachedAt = humanoid.SeatPart, nil
        seatConnection = humanoid:GetPropertyChangedSignal("SeatPart"):Connect(updateSeat)
    end
    onFoot.bind()
    function onFoot.ready()
        if death.paused() then return false end
        if humanoid.SeatPart or humanoid.Sit then
            updateSeat()
            return false
        end
        if humanoid.Health <= 0 or not rootPart.Parent then return false end
        if not lastSeat then return true end
        if lastSeat.Parent then
            local weld = lastSeat:FindFirstChild("SeatWeld")
            local assembly = rootPart.AssemblyRootPart
            if (assembly and assembly == lastSeat.AssemblyRootPart)
                or (weld and weld:IsA("JointInstance") and weld.Part1 and weld.Part1:IsDescendantOf(character)) then
                detachedAt = nil
                return false
            end
        end
        detachedAt = detachedAt or os.clock()
        if os.clock() - detachedAt < 0.5 then return false end
        lastSeat = nil
        return true
    end
    function onFoot.waitForExit()
        local deadline = os.clock() + 2
        repeat
            if onFoot.ready() then return true end
            RunService.Heartbeat:Wait()
        until os.clock() >= deadline or humanoid.Health <= 0
        warn("[Leave] Character still settling or attached, holding movement")
        return false
    end
end

local Shared = ReplicatedStorage:WaitForChild("Shared")
local RPItems = require(Shared:WaitForChild("RPItems"))
local HungerConfig = require(Shared:WaitForChild("HungerConfig"))
local SaimaiMotorPlayer = require(Shared:WaitForChild("SaimaiMotorPlayer"))
local CharacterConfig = require(Shared:WaitForChild("CharacterConfig"))
local VehicleTrunkConfig = require(Shared:WaitForChild("VehicleTrunkConfig"))
local VehicleTrunk = ReplicatedStorage:WaitForChild("VehicleTrunk")
local FarmSellConfig = require(Shared:WaitForChild("FarmSellConfig"))
local FarmSellRemote = ReplicatedStorage:WaitForChild("SaimaiFarmSell")

-- Fishing remotes/config from the decompiled RPSet2 client.
local RPSet2 = ReplicatedStorage:WaitForChild("RPSet2", 60)
if not RPSet2 then warn("[FishAuto] RPSet2 missing"); return end
local FishRequest = RPSet2:WaitForChild("Request")
local FishPush = RPSet2:WaitForChild("Push")
local RPSet2Config = require(Shared:WaitForChild("RPSet2Config"))
local FishCheckUI = require(Shared:WaitForChild("FishCheckUI"))

local VEHICLE_NAME = player.Name .. "sVehicle"
local function findPlayerVehicle()
    local found = workspace:FindFirstChild(VEHICLE_NAME, true)
    return found and found:IsA("Model") and found or nil
end

local vehicle = findPlayerVehicle()
local garage = {
    depositEpoch = 0,
    model = "SAIMAI 10F GT3",
    slot = nil, -- Resolved from the current player's cabinet.
    picco = "SAIMAI Picco",
    usePiccoFallback = true, -- Set false to use the original GT3 impound recovery.
    routeAlignRange = 300, -- Studs from the recorded start or paused position.
    poundPoint = Vector3.new(6509.446, 637.100, -283.087),
    files = {
        outbound = "garage_to_economy.json", store = "economy_to_garage.json",
        toPound = "picco_to_impound_store.json", fromPound = "gt3_impound_to_garage.json",
    },
    routes = {}, stored = false, retryAt = 0,
}

function garage.load(kind)
    local path = garage.files[kind]
    if not (isfile and readfile and isfile(path)) then return end
    local data = HttpService:JSONDecode(readfile(path))
    assert(type(data) == "table" and #data >= 3)
    local frames = {}
    for i, v in ipairs(data) do
        assert(type(v.t) == "number" and v.t >= 0 and (i == 1 or v.t > frames[i-1].t))
        assert(type(v.c) == "table" and #v.c == 12)
        for _, n in ipairs(v.c) do assert(type(n) == "number" and math.abs(n) < math.huge) end
        frames[i] = { t = v.t, cf = CFrame.new(table.unpack(v.c)) }
    end
    garage.routes[kind] = frames
    print("[Garage] Loaded", path)
end
for kind in pairs(garage.files) do
    if not pcall(garage.load, kind) then warn("[Garage] Invalid recording:", kind) end
end

function garage.storeZone()
    local seat = humanoid.SeatPart
    local folder = workspace:FindFirstChild("Vehicle_Spawners")
    if not folder or not seat or not seat:IsA("VehicleSeat") then return end
    local best, distance = nil, 18
    for _, zone in ipairs(folder:GetChildren()) do
        if zone:IsA("Model") and zone.Name:sub(1,5) == "Store" then
            local part = zone:FindFirstChild("InteractionPart") or zone.PrimaryPart
            local prompt = zone:FindFirstChild("VehicleStorePrompt", true)
            if part and part:IsA("BasePart") and prompt and prompt:IsA("ProximityPrompt")
                and prompt:GetAttribute("SaimaiServerEnabled") == true then
                local d = (part.Position - seat.Position).Magnitude
                if d <= math.min(distance, prompt.MaxActivationDistance) then
                    best, distance = zone, d
                end
            end
        end
    end
    return best
end

function garage.record(kind)
    local car = findPlayerVehicle()
    local seat = humanoid.SeatPart
    if garage.recording or not car or not seat or not seat:IsA("VehicleSeat") or not seat:IsDescendantOf(car) then
        warn("[Garage] Sit in the driver seat before recording", kind)
        return
    end
    local rec = {kind = kind, car = car, frames = {}, started = os.clock()}
    garage.recording = rec
    print("[Garage] Recording", kind, kind == "outbound" and "Press F7 at Economy" or "Press F4 in the store zone")
    task.spawn(function()
        while garage.recording == rec do
            if not car.Parent or not humanoid.SeatPart or not humanoid.SeatPart:IsDescendantOf(car) then
                garage.recording = nil
                warn("[Garage] Recording cancelled on dismount, previous file retained")
                return
            end
            table.insert(rec.frames, {t = os.clock() - rec.started, c = { car:GetPivot():GetComponents() }})
            task.wait(0.05)
        end
    end)
end

function garage.save(kind)
    local rec = garage.recording
    if not rec or rec.kind ~= kind or #rec.frames < 3 then return end
    if not rec.car.Parent or not humanoid.SeatPart or not humanoid.SeatPart:IsDescendantOf(rec.car) then
        garage.recording = nil
        warn("[Garage] Left the recorded car, previous file retained")
        return
    end
    if kind ~= "outbound" and not garage.storeZone() then
        warn("[Garage] Keep driving until the store hint appears, then press F4 again")
        return
    end
    table.insert(rec.frames, { t = os.clock() - rec.started, c = { rec.car:GetPivot():GetComponents() } })
    garage.recording = nil
    local frames = {}
    for i, v in ipairs(rec.frames) do frames[i] = {t = v.t, cf = CFrame.new(table.unpack(v.c))} end
    garage.routes[kind] = frames
    local ok = pcall(function() writefile(garage.files[kind], HttpService:JSONEncode(rec.frames)) end)
    if ok then print("[Garage] Saved", garage.files[kind]) else warn("[Garage] Saved in memory only") end
end


--------------------------------------------------------------------
-- 1. Door target (projected to a free spot outside collision)
--------------------------------------------------------------------
local function resolveDoorPart()
    if not vehicle or not vehicle.Parent then return nil end
    local body = vehicle:FindFirstChild("Body")
	if body then
		local door = body:FindFirstChild("Door_L") or body:FindFirstChild("Door_R")
		if door then
			if door:IsA("BasePart") then return door end
			local p = door:FindFirstChildWhichIsA("BasePart", true)
			if p then return p end
		end
	end
	for _, p in ipairs(vehicle:GetDescendants()) do
		if p:IsA("BasePart") and p.Name:lower():find("door") then return p end
	end
	return vehicle.PrimaryPart or vehicle:FindFirstChildWhichIsA("BasePart", true)
end

local doorPart = resolveDoorPart()

local AGENT_RADIUS = 1.4
local BODY_HEIGHTS = { 0.5, 1.5, 2.5 }

local overlapParams = OverlapParams.new()
overlapParams.FilterType = Enum.RaycastFilterType.Exclude
overlapParams.FilterDescendantsInstances = { character, vehicle }

local rayParams = RaycastParams.new()
rayParams.FilterType = Enum.RaycastFilterType.Exclude
rayParams.FilterDescendantsInstances = { character, vehicle }

local function isFree(pos)
	for _, h in ipairs(BODY_HEIGHTS) do
		local p = pos + Vector3.new(0, h, 0)
		local parts = workspace:GetPartBoundsInRadius(p, AGENT_RADIUS, overlapParams)
		for _, part in ipairs(parts) do
			if part.CanCollide then
				return false
			end
		end
	end
	return true
end

local function groundYNear(x, z, refY)
	local origin = Vector3.new(x, refY + 10, z)
	local hit = workspace:Raycast(origin, Vector3.new(0, -30, 0), rayParams)
	return hit and hit.Position.Y or refY
end

local function computeDoorEdgeTarget()
	local doorCenter = doorPart.Position
	local right = doorPart.CFrame.RightVector
	right = Vector3.new(right.X, 0, right.Z)
	right = right.Magnitude > 0.001 and right.Unit or Vector3.new(1, 0, 0)

	local center, n = Vector3.zero, 0
	for _, p in ipairs(vehicle:GetDescendants()) do
		if p:IsA("BasePart") and p.CanCollide then
			center = center + p.Position
			n += 1
		end
	end
	center = n > 0 and (center / n) or doorCenter

	local outward = ((doorCenter + right) - center).Magnitude
		>= ((doorCenter - right) - center).Magnitude and right or -right

	local thickness = math.min(doorPart.Size.X, doorPart.Size.Z)
	local baseTarget = doorCenter + outward * (thickness * 0.5 + 0.6)

	for step = 0, 8 do
		local candidate = baseTarget + outward * (step * 0.75)
		local y = groundYNear(candidate.X, candidate.Z, doorCenter.Y)
		local pos = Vector3.new(candidate.X, y, candidate.Z)
		if isFree(pos) then
			return pos, outward
		end
	end
	return baseTarget, outward
end

local TARGET_POS, OUTWARD = rootPart.Position, Vector3.new(0, 0, 1)
if doorPart then TARGET_POS, OUTWARD = computeDoorEdgeTarget() end

-- Refresh the target from the live vehicle model before protection navigation.
-- This avoids walking to an old, startup-time position if the vehicle moved.
local function refreshVehicleTarget(noWait)
    local liveVehicle = workspace:FindFirstChild(VEHICLE_NAME, true)
    if liveVehicle and (liveVehicle ~= vehicle or not doorPart or not doorPart:IsDescendantOf(liveVehicle)) then
        vehicle = liveVehicle
        doorPart = resolveDoorPart()
        overlapParams.FilterDescendantsInstances = { character, vehicle }
        rayParams.FilterDescendantsInstances = { character, vehicle }
    elseif not liveVehicle then
        -- Keep the current model reference while it is still parented; the
        -- manager will retry target resolution on its next protection pass.
        if not vehicle or not vehicle.Parent then
            if noWait then return false end
            liveVehicle = workspace:WaitForChild(VEHICLE_NAME, 5)
            if liveVehicle then
                vehicle = liveVehicle
                doorPart = resolveDoorPart()
                overlapParams.FilterDescendantsInstances = { character, vehicle }
                rayParams.FilterDescendantsInstances = { character, vehicle }
            end
        end
    end

    if not vehicle or not vehicle.Parent or not doorPart or not doorPart.Parent then
        warn("[VehicleClear] Vehicle/door target not found; will retry")
        return false
    end

    TARGET_POS, OUTWARD = computeDoorEdgeTarget()
    return true
end

-- Keep the vehicle reference and door target fresh independently of automation.
-- Recompute on meaningful movement/rotation, and always refresh on model replacement.
task.spawn(function()
    local lastDoorCF = nil
    local lastVehicle = nil
    while task.wait(0.35) do
        local liveVehicle = workspace:FindFirstChild(VEHICLE_NAME, true)
        if liveVehicle and liveVehicle ~= lastVehicle then
            lastVehicle = liveVehicle
            vehicle = liveVehicle
            doorPart = resolveDoorPart()
            overlapParams.FilterDescendantsInstances = { character, vehicle }
            rayParams.FilterDescendantsInstances = { character, vehicle }
            lastDoorCF = nil
        end

        if vehicle and vehicle.Parent and (not doorPart or not doorPart.Parent) then
            doorPart = resolveDoorPart()
            lastDoorCF = nil
        end

        if doorPart and doorPart.Parent then
            local currentCF = doorPart.CFrame
            if not lastDoorCF
                or (currentCF.Position - lastDoorCF.Position).Magnitude >= 0.15
                or currentCF.LookVector:Dot(lastDoorCF.LookVector) < 0.999 then
                local ok, newPos, newOutward = pcall(computeDoorEdgeTarget)
                if ok and newPos and newOutward then
                    TARGET_POS, OUTWARD = newPos, newOutward
                    lastDoorCF = currentCF
                end
            end
        end
    end
end)

--------------------------------------------------------------------
-- 2. Trunk point helper
--------------------------------------------------------------------
local function getTrunkPoint()
    if not vehicle or not vehicle.Parent then return TARGET_POS end

    -- Approach the physical rear edge of the live vehicle. Project each part's
    -- bounds onto the vehicle's backward axis so this still works when the
    -- model pivot is not at the center of the chassis.
    local pivot = vehicle:GetPivot()
    local chassis = vehicle:FindFirstChild("Chassis")
    local seat = chassis and chassis:FindFirstChildWhichIsA("VehicleSeat")
    if not seat then seat = vehicle:FindFirstChildWhichIsA("VehicleSeat", true) end
    -- VehicleSeat faces the front of the car more reliably than some vehicle
    -- model pivots, which may be centered or rotated for another subsystem.
    local forward = seat and seat.CFrame.LookVector or pivot.LookVector
    local rear = -forward
    rear = Vector3.new(rear.X, 0, rear.Z)
    if rear.Magnitude < 0.001 then return TARGET_POS end
    rear = rear.Unit

    local furthestBack = -math.huge
    for _, part in ipairs(vehicle:GetDescendants()) do
        if part:IsA("BasePart") then
            local relative = part.Position - pivot.Position
            local projectedRadius = math.abs(part.CFrame.RightVector:Dot(rear)) * part.Size.X * 0.5
                + math.abs(part.CFrame.UpVector:Dot(rear)) * part.Size.Y * 0.5
                + math.abs(part.CFrame.LookVector:Dot(rear)) * part.Size.Z * 0.5
            furthestBack = math.max(furthestBack, relative:Dot(rear) + projectedRadius)
        end
    end

    if furthestBack == -math.huge then return TARGET_POS end
    local rearPoint = pivot.Position + rear * (furthestBack + 1.5)
    return Vector3.new(rearPoint.X, groundYNear(rearPoint.X, rearPoint.Z, rearPoint.Y), rearPoint.Z)
end

--------------------------------------------------------------------
-- 3. PathfindingService route
--------------------------------------------------------------------
local waypoints = {}
local wpIndex = 1
local lastComputeTime = 0
local COMPUTE_COOLDOWN = 1.0
local activeGoal = TARGET_POS

local vehicleProtectionRequested = false
local vehicleClearTriggeredAt = nil
local protection = { navId = 0, epoch = 0, unlocking = false }

-- A normal caller has no deadline. Only the worker holding the active
-- deadline can move or board the character during a clear window.
function protection.owns(clearAt)
    return clearAt == vehicleClearTriggeredAt and vehicleProtectionRequested == (clearAt ~= nil)
end

local function computePath(goalPos, radiusBoost)
    local navId = protection.navId
	activeGoal = goalPos or TARGET_POS
	lastComputeTime = os.clock()
	waypoints = {}
	wpIndex = 1

    local extraRadius = tonumber(radiusBoost) or 0
    if vehicle and vehicle.Parent then
        local okBounds, boundsCF, boundsSize = pcall(function()
            return vehicle:GetBoundingBox()
        end)
        if okBounds and boundsCF and boundsSize then
            local horizontalDistance = (Vector3.new(activeGoal.X, 0, activeGoal.Z)
                - Vector3.new(boundsCF.Position.X, 0, boundsCF.Position.Z)).Magnitude
            local carRadius = math.max(boundsSize.X, boundsSize.Z) * 0.5
            if horizontalDistance <= carRadius + 8 then
                -- Preserve a reachable near-side endpoint when the goal is
                -- the vehicle's own door or trunk.
                extraRadius = math.min(extraRadius, 0.55)
            end
        end
    end

	local path = PathfindingService:CreatePath({
		AgentRadius = AGENT_RADIUS + extraRadius,
		AgentHeight = 5.0,
		AgentCanJump = true,
		WaypointSpacing = 3.0,
		Costs = {
			Danger = math.huge,
		},
	})

	local ok, err = pcall(function()
		path:ComputeAsync(rootPart.Position, activeGoal)
	end)

	if navId ~= protection.navId then return false end
	if ok and path.Status == Enum.PathStatus.Success then
		for _, wp in ipairs(path:GetWaypoints()) do
			table.insert(waypoints, wp)
		end
		print(string.format("[Nav] PathfindingService: %d waypoints", #waypoints))
		return true
	end

	warn("[Nav] PathfindingService failed:", err or path.Status)
    -- Never fall back to a straight-line target: that can send the player
    -- through parked or moving vehicles when the navmesh has no valid route.
	waypoints = {}
	return false
end

--------------------------------------------------------------------
-- 4. Boarding / leaving
--------------------------------------------------------------------
local BOARD_DONE = false

local boarding = {}

-- Chassis.driverSeat is a controller property. Prefer a named driver seat
-- when exposed on the model, otherwise use its unique VehicleSeat.
function boarding.driver(car)
    if not car or not car.Parent then return nil end
    local only, count = nil, 0
    for _, part in ipairs(car:GetDescendants()) do
        if part:IsA("VehicleSeat") then
            local name = part.Name:lower():gsub("[^a-z]", "")
            if name == "driverseat" or name == "driveseat" or name == "driver" then return part end
            only, count = part, count + 1
        end
    end
    if count == 1 then return only end
    return nil
end

function boarding.prompt(car, driver)
    local best, bestScore
    for _, prompt in ipairs(car:GetDescendants()) do
        if not prompt:IsA("ProximityPrompt") or not prompt.Enabled then continue end
        local label = (prompt.Name .. " " .. prompt.ActionText .. " " .. prompt.ObjectText):lower()
        if label:find("passenger") or label:find("ผู้โดยสาร") or label:find("trunk")
            or label:find("ท้ายรถ") or label:find("lock") then continue end
        local parent = prompt.Parent
        local pos = parent:IsA("Attachment") and parent.WorldPosition
            or parent:IsA("BasePart") and parent.Position
        if not pos or (rootPart.Position - pos).Magnitude > prompt.MaxActivationDistance then continue end
        local explicit = prompt:IsDescendantOf(driver) or label:find("driver")
            or label:find("คนขับ") or label:find("ขับรถ")
        if not explicit and not (label:find("ขึ้นรถ") or label:find("enter") or label:find("drive")) then continue end
        local score = (pos - driver.Position).Magnitude + (explicit and 0 or 100)
        if not bestScore or score < bestScore then best, bestScore = prompt, score end
    end
    return best
end

local function tryBoardVehicle(clearAt, car, driver)
    local function active()
        return protection.owns(clearAt) and not death.paused() and vehicle == car
            and car.Parent and driver:IsDescendantOf(car)
            and (not clearAt or workspace:GetServerTimeNow() < clearAt)
    end
    local function waitForSeat(seconds)
        local untilTime = os.clock() + seconds
        while active() and not humanoid.SeatPart and os.clock() < untilTime do task.wait(0.05) end
        return vehicle == car and humanoid.SeatPart == driver
    end
    if not active() or BOARD_DONE or humanoid.SeatPart then return humanoid.SeatPart == driver end
    if driver.Occupant and driver.Occupant ~= humanoid then
        warn("[Board] Driver seat occupied")
        return false
    end
    BOARD_DONE = true
    local prompt = boarding.prompt(car, driver)
    if prompt then
        print("[Board] Using driver prompt", prompt:GetFullName())
        pcall(function()
            if typeof(fireproximityprompt) == "function" then
                fireproximityprompt(prompt)
            else
                prompt:InputHoldBegin()
                task.wait(prompt.HoldDuration)
                prompt:InputHoldEnd()
            end
        end)
        if waitForSeat(0.8) then return true end
    end
    if active() and not humanoid.SeatPart and not driver.Occupant then
        pcall(function() driver:Sit(humanoid) end)
        if waitForSeat(1.2) then return true end
    end
    BOARD_DONE = false
    warn("[Board] Driver seat not confirmed")
    return false
end
local inventoryFull = false
local noBaitTripRequested = false
local noBaitTripRunning = false -- guards the Balt-only purchase loop
local sellTripRunning = false
local sellTripRetryAt = 0
local trunkDepositFailures = 0
local sellAfterTrunkFailures = false
-- Session-only progress. A route checkpoint belongs to one car and recording.
local trip = { stage = "idle", drive = nil, missingDelay = 10 }
function trip.needsCar()
    return trip.stage == "outbound" or trip.stage == "selling"
        or trip.stage == "buying" or trip.stage == "returning"
end
local noBaitRouteMissingWarned = false
local noBaitTripRetryAt = 0
local automationEnabled = START_AUTOMATION_ENABLED -- Master switch: = controls every automation below.
local messagesStorage = ReplicatedStorage:WaitForChild("ServerMessagesStorage")
local vehicleLockFolder = ReplicatedStorage:WaitForChild("Vehicle_LockV2")
local vehicleLockConfig = require(vehicleLockFolder:WaitForChild("Modules"):WaitForChild("Config"))
local vehicleLockRemote = vehicleLockFolder:WaitForChild("RemoteEvent")
local vehicleLockState = nil
local vehicleLockStateChangedAt = 0
local nextVehicleToggleAt = 0
local vehicleLockStateChanged = Instance.new("BindableEvent")
local allowNavigationDuringInventory = false

local lockNotificationEvent = ReplicatedStorage:WaitForChild("pNotifyStorage"):WaitForChild("pNotifyEvent")
lockNotificationEvent.OnClientEvent:Connect(function(...)
    local values = table.pack(...)
    local parts = {}
    for i = 1, values.n do
        parts[i] = tostring(values[i])
    end
    local text = table.concat(parts, " "):lower()

    local newState
    if text:find("ปลดล็อค") or text:find("ปลดล็อก")
        or text:find("%f[%a]unlocked%f[%A]") or text:find("%f[%a]unlock%f[%A]") then
        newState = false
    elseif text:find("ล็อครถ") or text:find("ล็อกรถ")
        or text:find("%f[%a]locked%f[%A]") or text:find("%f[%a]lock%f[%A]") then
        newState = true
    end

    if newState ~= nil then
        vehicleLockState = newState
        vehicleLockStateChangedAt = os.clock()
        vehicleLockStateChanged:Fire(newState)
        print(newState and "[VehicleLock] Server confirmed LOCKED" or "[VehicleLock] Server confirmed UNLOCKED")
    end
end)

local function toggleVehicleLock(desiredLocked, reason, clearAt)
    local car = vehicle
    -- The boarding deadline applies to unlocking. Relocking happens after cleanup.
    local deadlineAt = not desiredLocked and clearAt or nil
    for attempt = 1, 2 do
        if vehicleLockState == desiredLocked then return true end
        while os.clock() < nextVehicleToggleAt do
            if not protection.owns(clearAt) or death.paused()
                or (deadlineAt and workspace:GetServerTimeNow() >= deadlineAt) then return false end
            task.wait(0.05)
        end
        if not protection.owns(clearAt) or death.paused() then return false end
        if not car or car ~= vehicle or not car.Parent or (desiredLocked and humanoid.SeatPart) then return false end
        if deadlineAt and workspace:GetServerTimeNow() >= deadlineAt then return false end
        if vehicleLockState == desiredLocked then return true end
        local previousChange = vehicleLockStateChangedAt
        print(string.format("[VehicleLock] Requesting %s (%s, attempt %d)",
            desiredLocked and "LOCKED" or "UNLOCKED", reason or "automation", attempt))
        nextVehicleToggleAt = os.clock() + (tonumber(vehicleLockConfig.Cooldown) or 1) + 0.2
        -- A toggle invalidates the previous state until the notification arrives.
        vehicleLockState = nil
        local ok, err = pcall(function()
            vehicleLockRemote:FireServer(player.Name)
        end)
        if not ok then
            warn("[VehicleLock] Toggle request failed:", tostring(err))
            return false
        end

        local deadline = os.clock() + 4
        while os.clock() < deadline do
            if deadlineAt and workspace:GetServerTimeNow() >= deadlineAt then return false end
            if vehicleLockStateChangedAt > previousChange then
                break
            end
            task.wait(0.05)
        end

        if vehicleLockStateChangedAt <= previousChange then
            warn("[VehicleLock] No lock-state notification received; not sending another toggle")
            return false
        end
        if vehicleLockState == desiredLocked then return true end
    end

    warn(string.format("[VehicleLock] Could not confirm %s", desiredLocked and "LOCKED" or "UNLOCKED"))
    return false
end

-- A second toggle could undo an in-flight unlock. Let its notification land first.
local function ensureVehicleLockState(desiredLocked, reason, clearAt)
    while protection.unlocking do
        if not protection.owns(clearAt) or death.paused()
            or (not desiredLocked and clearAt and workspace:GetServerTimeNow() >= clearAt) then return false end
        task.wait(0.05)
    end
    if not protection.owns(clearAt) or death.paused() then return false end
    protection.unlocking = true
    local ok, result = pcall(toggleVehicleLock, desiredLocked, reason, clearAt)
    protection.unlocking = false
    if not ok then warn("[VehicleLock] Toggle failed", result) end
    return ok and result and protection.owns(clearAt) and not death.paused()
end

local function getVehicleClearRemaining()
    local clearAt = messagesStorage:GetAttribute("VehicleClearAt")
    if type(clearAt) ~= "number" then
        return nil, nil
    end
    local remaining = math.max(0, math.ceil(clearAt - workspace:GetServerTimeNow()))
    return remaining, clearAt
end

local function leaveVehicle(clearAt)
    if not protection.owns(clearAt) or death.paused() then return false end
	print("[Leave] attempting exit")
	local remotes = vehicle and vehicle:FindFirstChild("Remotes")
	local exitSeat = remotes and remotes:FindFirstChild("ExitSeat")
	if exitSeat and exitSeat:IsA("RemoteEvent") then
		if humanoid.Sit or humanoid.SeatPart then
			print("[Leave] firing ExitSeat remote")
			pcall(function() exitSeat:FireServer() end)
			task.wait(0.3)
			if not humanoid.SeatPart then
				print("[Leave] dismounted via ExitSeat remote")
				return onFoot.waitForExit()
			end
		else
			print("[Leave] not seated; nothing to do")
			return
		end
	end
    if not protection.owns(clearAt) or death.paused() then return false end
	pcall(function() humanoid.Sit = false end)
	task.wait(0.2)
	if protection.owns(clearAt) and not death.paused() and humanoid.SeatPart then
		pcall(function() humanoid.Jump = true end)
		task.wait(0.2)
	end
	print(humanoid.SeatPart and "[Leave] still seated" or "[Leave] dismounted")
	return onFoot.waitForExit()
end

--------------------------------------------------------------------
-- 5. Animation & movement helpers
--------------------------------------------------------------------
local BIND_NAME = "NavWalkToGoal"
local navBound = false

local NAV_RUN_SPEED = tonumber(CharacterConfig.RunSpeed) or 16
local automationRunStance = false

local function setAutomationRunStance(moving)
    if automationRunStance == moving then return end
    automationRunStance = moving
    pcall(function()
        CombatRemote:FireServer("stance", {
            aiming = false,
            taserBand = 0,
            moving = moving,
            stealth = false,
            locoMode = moving and "run" or "idle",
            stopAction = false,
            slopePitch = 0,
            onStairs = false,
        })
    end)
end

local function setRunAnim(speed)
	if SaimaiMotorPlayer.getLayerClipId(character, "loco") ~= "LocoRun" then
		SaimaiMotorPlayer.play(character, "loco", "LocoRun", { loop = true, blendIn = 0.12, speed = speed })
	end
end

local function setIdleAnim()
	pcall(function()
		SaimaiMotorPlayer.play(character, "loco", "LocoIdle", { loop = true, blendIn = 0.14, speed = 1 })
	end)
end

local function stopNavLoop(clearAt)
    if not protection.owns(clearAt) then return end
    protection.navId += 1
	if navBound then
		pcall(function() RunService:UnbindFromRenderStep(BIND_NAME) end)
		navBound = false
	end
	humanoid:Move(Vector3.zero, false)
	humanoid.WalkSpeed = 7.2
	setAutomationRunStance(false)
	setIdleAnim()
end

local function walkToGoal(goalPos, arriveDist, timeout, onDone, liveGoalProvider, clearAt, validLeg)
    if trip.missingSince and not trip.walkingHome and not clearAt then onDone(false) return end
    if not protection.owns(clearAt) then onDone(false) return end
    stopNavLoop(clearAt)
    local navId = protection.navId
    if not onFoot.ready() then
        if onDone then onDone(false) end
        return
    end
    -- Count path computation and replanning against the same protection budget.
    local protectionDeadline = (clearAt or validLeg) and (os.clock() + timeout)
    setAutomationRunStance(true)
    activeGoal = goalPos
    computePath(goalPos)
    if navId ~= protection.navId or not protection.owns(clearAt) then onDone(false) return end

    local pathAvailable = (#waypoints > 0)
    local ARRIVE_DIST = arriveDist or 2.2
    local WP_DIST = validLeg and 1.0 or 2.0
    local deadline = protectionDeadline or (os.clock() + (timeout or 20))
    local lastPos = rootPart.Position
    local lastProgress = os.clock()
    local attempts = 0
    local completed = false
    local liveGoalDirty = false

    navBound = true
    RunService:BindToRenderStep(BIND_NAME, Enum.RenderPriority.Last.Value - 1, function()
        if navId ~= protection.navId then return end
        if not protection.owns(clearAt)
            or (validLeg and not validLeg())
            or (not clearAt and inventoryFull and not allowNavigationDuringInventory)
            or not onFoot.ready()
            or humanoid.Health <= 0 or os.clock() >= deadline then
            stopNavLoop(clearAt)
            if onDone then onDone(false) end
            return
        end

        -- Boarding legs use a new approach after repeated stalls.
        if liveGoalProvider then
            local okGoal, latestGoal = pcall(liveGoalProvider)
            if okGoal and typeof(latestGoal) == "Vector3"
                and (latestGoal - activeGoal).Magnitude >= 0.75 then
                activeGoal = latestGoal
                liveGoalDirty = true
            end
            if liveGoalDirty and os.clock() - lastComputeTime >= COMPUTE_COOLDOWN then
                pathAvailable = computePath(activeGoal)
                if navId ~= protection.navId then return end
                liveGoalDirty = false
            end
        end

        local myPos = rootPart.Position
        local flatToGoal = Vector3.new(activeGoal.X - myPos.X, 0, activeGoal.Z - myPos.Z)
        if flatToGoal.Magnitude <= ARRIVE_DIST then
            if completed then return end
            completed = true
            stopNavLoop(clearAt)
            if onDone then onDone(true) end
            return
        end

        if validLeg and attempts >= 2 then
            stopNavLoop(clearAt)
            onDone(false)
            return
        end
        if (myPos - lastPos).Magnitude >= 0.35 then
            lastPos = myPos
            lastProgress = os.clock()
        elseif os.clock() - lastProgress >= 1.25 then
            -- If stuck, ask Roblox for a fresh ordinary path from the current spot.
            attempts += 1
            lastProgress = os.clock()
            lastPos = myPos
            if os.clock() - lastComputeTime >= COMPUTE_COOLDOWN then
                -- Each stall retries with more clearance around parked cars
                -- and other obstacles instead of repeating the tight path.
                local radiusBoost = math.min(attempts * 0.55, 2.2)
                pathAvailable = computePath(activeGoal, radiusBoost)
                if navId ~= protection.navId then return end
            end
            if not pathAvailable and attempts >= 6 then
                warn("[Nav] PathfindingService could not find a route")
                stopNavLoop(clearAt)
                if onDone then onDone(false) end
                return
            end
        end

        if not pathAvailable or #waypoints == 0 then
            humanoid:Move(Vector3.zero, false)
            if os.clock() - lastComputeTime >= COMPUTE_COOLDOWN then
                attempts += 1
                local radiusBoost = math.min(attempts * 0.55, 2.2)
                pathAvailable = computePath(activeGoal, radiusBoost)
                if navId ~= protection.navId then return end
            end
            if not pathAvailable and attempts >= 6 then
                warn("[Nav] PathfindingService could not find a route")
                stopNavLoop(clearAt)
                if onDone then onDone(false) end
            end
            return
        end

        -- Path computation can yield while the character is being seated.
        if not navBound or not onFoot.ready() or (protectionDeadline and os.clock() >= protectionDeadline) then return end
        while wpIndex <= #waypoints do
            local wpPos = waypoints[wpIndex].Position
            local d = Vector3.new(wpPos.X - myPos.X, 0, wpPos.Z - myPos.Z).Magnitude
            if d <= WP_DIST then
                if waypoints[wpIndex].Action == Enum.PathWaypointAction.Jump then
                    humanoid.Jump = true
                end
                wpIndex += 1
            else
                break
            end
        end

        local targetWp = (wpIndex <= #waypoints) and waypoints[wpIndex].Position or activeGoal
        local flat = Vector3.new(targetWp.X - myPos.X, 0, targetWp.Z - myPos.Z)
        local moveDir = flat.Magnitude > 0.05 and flat.Unit
            or (flatToGoal.Magnitude > 0.05 and flatToGoal.Unit or Vector3.zero)

        local speedScale = validLeg and flatToGoal.Magnitude < 4 and 0.55 or 1
        humanoid.WalkSpeed = NAV_RUN_SPEED * speedScale
        humanoid:Move(moveDir, false)

        local lookPos = myPos + moveDir
        local targetCF = CFrame.lookAt(myPos, Vector3.new(lookPos.X, myPos.Y, lookPos.Z))
        rootPart.CFrame = rootPart.CFrame:Lerp(targetCF, 0.2)
        setRunAnim(speedScale)
    end)
    return navId
end

local function waitWalkToGoal(goalPos, arriveDist, timeout, liveGoalProvider, allowManualWhenOff, clearAt, validLeg, canBoard)
    local finished = false
    local okResult = false

    local navId = walkToGoal(goalPos, arriveDist, timeout, function(ok)
        okResult = ok
        finished = true
    end, liveGoalProvider, clearAt, validLeg)

    local nextCheck = 0
    while not finished do
        -- Detect navigation cancellation.
        if not navBound or navId ~= protection.navId then
            return false
        end

        -- Stop if a higher-priority task takes over. F8 may explicitly allow
        -- this one seller-walk test while the master automation is OFF.
        if not protection.owns(clearAt)
            or (not clearAt and not allowManualWhenOff and (trip.stage == "selling" or trip.stage == "buying")
                and startup.nearRestart(startup.schedule.returnCar))
            or (not clearAt and inventoryFull and not allowNavigationDuringInventory)
            or (not automationEnabled and not allowManualWhenOff) then

            stopNavLoop(clearAt)
            return false
        end

        if canBoard and os.clock() >= nextCheck then
            nextCheck = os.clock() + 0.2
            if validLeg() and canBoard() then
                stopNavLoop(clearAt)
                return true
            end
        end
        task.wait(0.05)
    end

    return okResult
end


--------------------------------------------------------------------
-- 6. Trunk flow: open -> wait -> put -> close (with rate-limit retry)
--------------------------------------------------------------------
local trunkTiming = { cooldown = 2, nextAt = 0, busy = false }

-- A delayed server response cannot be cancelled. Let the manager recover
-- without applying a late reply or sending a second checkout in parallel.
function trip.invoke(remote, ...)
    if not trip.needsCar() then return remote:InvokeServer(...) end
    if (trip.stage == "selling" or trip.stage == "buying") and select(1, ...) ~= "close"
        and startup.nearRestart(startup.schedule.returnCar) then error("Restart approaching") end
    if trip.missingSince then error("Economy vehicle missing") end
    local checkout = select(1, ...) == "buy"
    if checkout and trip.checkoutPending then error("Previous checkout still pending") end
    if checkout then trip.checkoutPending = true end
    local response
    task.spawn(function(...)
        response = table.pack(pcall(remote.InvokeServer, remote, ...))
        if checkout then trip.checkoutPending = false end
    end, ...)
    while not response do
        if death.paused() or not automationEnabled or not trip.needsCar()
            or (trip.missingSince and os.clock() - trip.missingSince >= trip.missingDelay) then
            error("Vehicle missing while waiting for Economy response")
        end
        task.wait(0.1)
    end
    if not response[1] then error(response[2]) end
    return response[2]
end

-- Space all cabinet and live trunk actions from the previous response.
local function trunkAction(action)
    while trunkTiming.busy or os.clock() < trunkTiming.nextAt do
        if death.paused() or vehicleProtectionRequested or not automationEnabled then return false end
        task.wait(0.05)
    end
    if death.paused() or vehicleProtectionRequested or not automationEnabled then return false end
    trunkTiming.busy = true
    local ok, result = pcall(action)
    trunkTiming.nextAt = os.clock() + trunkTiming.cooldown
    trunkTiming.busy = false
    return ok, result
end

local function invokeTrunkWithRetry(args, maxAttempts)
	maxAttempts = maxAttempts or 6

	for attempt = 1, maxAttempts do
		local ok, res = trunkAction(function()
			return trip.invoke(VehicleTrunk, table.unpack(args))
		end)
		if trip.missingSince or death.paused() or vehicleProtectionRequested or not automationEnabled then return false, nil end
		if args[1] == "close" then return ok, res end

		if ok and type(res) == "table" then
			if res.ok then
				return true, res
			end

			local msg = tostring(res.msg or "")
			local isRateLimit = msg:find("เร็วเกินไป", 1, true)
				or msg:lower():find("cooldown")
				or msg:lower():find("rate")

			if not isRateLimit then
				return false, res
			end

			warn(string.format("[Trunk] rate-limited (%s), retry %d/%d", msg, attempt, maxAttempts))
		else
			warn(string.format("[Trunk] invoke error, retry %d/%d", attempt, maxAttempts))
		end

	end

	return false, nil
end

-- Project the live car onto its own axes. Leave room for the avatar's
-- radius at the door, and take both outside corners from the far side.
function boarding.plan(car, driver, attempt)
    local look = driver.CFrame.LookVector
    local forward = Vector3.new(look.X, 0, look.Z)
    if forward.Magnitude < 0.01 then return nil end
    forward = forward.Unit
    local right = Vector3.new(-forward.Z, 0, forward.X)
    local origin = driver.Position
    local xmin, xmax, zmin, zmax = math.huge, -math.huge, math.huge, -math.huge
    local function radius(p, axis)
        return (math.abs(p.CFrame.RightVector:Dot(axis)) * p.Size.X
            + math.abs(p.CFrame.UpVector:Dot(axis)) * p.Size.Y
            + math.abs(p.CFrame.LookVector:Dot(axis)) * p.Size.Z) * 0.5
    end
    for _, p in ipairs(car:GetDescendants()) do
        if p:IsA("BasePart") and (p.CanCollide or p.Transparency < 1) then
            local d = p.Position - origin
            local x, z = d:Dot(right), d:Dot(forward)
            local rx, rz = radius(p, right), radius(p, forward)
            xmin, xmax = math.min(xmin,x-rx), math.max(xmax,x+rx)
            zmin, zmax = math.min(zmin,z-rz), math.max(zmax,z+rz)
        end
    end
    if xmax <= xmin or zmax <= zmin then return nil end
    local side = (xmin + xmax) > 0 and -1 or 1
    if math.abs(xmin + xmax) < 0.4 and doorPart then
        side = (doorPart.Position - origin):Dot(right) < 0 and -1 or 1
    end
    local edge = side == 1 and xmax or xmin
    local opposite = side == 1 and xmin or xmax
    local rel = rootPart.Position - origin
    local x, z = rel:Dot(right), rel:Dot(forward)
    local margin = AGENT_RADIUS + 1.7
    local front, rear = zmax + margin, zmin - margin
    local frontFirst = math.abs(front-z) < math.abs(rear-z)
    local route = {}
    local function point(lateral, length)
        local pos = origin + right*lateral + forward*length
        local hit = workspace:Raycast(pos + Vector3.new(0, 4, 0), Vector3.new(0, -12, 0), rayParams)
        if not hit or hit.Normal.Y < 0.6 or math.abs(hit.Position.Y - origin.Y) > 5 then return nil end
        return hit.Position
    end
    local clearance = (x-edge)*side
    if clearance < 0 or (clearance < AGENT_RADIUS and (z <= zmin or z >= zmax)) then
        -- If already beyond a bumper, stay on that end of the car.
        if z > zmin and z < zmax then
            if attempt % 2 == 0 then frontFirst = not frontFirst end
            local corner = point(opposite - side*margin, frontFirst and front or rear)
            if not corner then return nil end
            table.insert(route, corner)
        end
        local corner = point(edge + side*margin, frontFirst and front or rear)
        if not corner then return nil end
        table.insert(route, corner)
    end
    local offsets = { 0, 1.6, -1.6, 0, 2.8, -2.8 }
    local gap = AGENT_RADIUS + (attempt <= 3 and 0.65 or 1.8)
    local goal = point(edge + side*gap, offsets[attempt])
    local function inRange()
        local d = rootPart.Position - driver.Position
        if os.clock() < (boarding.retryPromptAt or 0) or d.Magnitude > 9 or math.abs(d.Y) > 5 or (d:Dot(right)-edge)*side < 0
            or math.abs(d:Dot(forward)) > 3.5 or not onFoot.ready() then return false end
        local hit = workspace:Raycast(rootPart.Position, -d, rayParams)
        return not hit and boarding.prompt(car, driver) ~= nil
    end
    if not goal then return nil, inRange end
    table.insert(route, goal)
    return route, inRange
end

-- Try a short grounded detour away from the blocked leg, alternating sides.
function boarding.detour(goal, attempt, deadline, clearAt, valid)
    local origin = rootPart.Position
    local d = goal - origin
    local flat = Vector3.new(d.X, 0, d.Z)
    if flat.Magnitude < 0.1 then return end
    local forward = flat.Unit
    local side = Vector3.new(-forward.Z, 0, forward.X) * (attempt % 2 == 0 and -1 or 1)
    local params = RaycastParams.new()
    params.FilterType = Enum.RaycastFilterType.Exclude
    params.FilterDescendantsInstances = {character}
    params.RespectCanCollide = true
    if deadline - os.clock() >= 3 and valid() and onFoot.ready() then
        local low = workspace:Raycast(origin - Vector3.new(0,1.7,0), forward*2.5, params)
        if low and math.abs(low.Normal.Y) < 0.5 and not low.Instance:IsDescendantOf(vehicle)
            and not workspace:Raycast(origin, forward*3, params)
            and not workspace:Raycast(origin, Vector3.new(0,5,0), params) then
            humanoid.Jump = true
            return
        end
    end
    for _, offset in ipairs({side*3 - forward*2, -side*3 - forward*2, -forward*3}) do
        local remaining = deadline - os.clock()
        if remaining < 3 or not valid() or not onFoot.ready() then return end
        local floor = workspace:Raycast(origin + offset, Vector3.new(0,-6,0), params)
        if floor and floor.Normal.Y >= 0.7 and not floor.Instance:IsDescendantOf(vehicle)
            and not workspace:Raycast(origin, offset, params) then
            print("[Board] Trying a short detour before replanning")
            waitWalkToGoal(floor.Position, 1.25, 2, nil, false, clearAt, valid)
            return
        end
    end
end

function boarding.approach(car, driver, budget, clearAt)
    local deadline = os.clock() + budget
    for attempt = 1, 6 do
        if not automationEnabled or os.clock() >= deadline
            or (clearAt and workspace:GetServerTimeNow() >= clearAt) then return nil end
        if not protection.owns(clearAt) or death.paused() or vehicle ~= car or not car.Parent
            or not driver:IsDescendantOf(car) or humanoid.SeatPart or trip.missingSince then return nil end
        local startCF = driver.CFrame
        local route, inRange = boarding.plan(car, driver, attempt)
        if inRange and inRange() then return rootPart.Position end
        if route then
            local function unchanged()
                return automationEnabled and protection.owns(clearAt) and not death.paused()
                    and not trip.missingSince and os.clock() < deadline
                    and (not clearAt or workspace:GetServerTimeNow() < clearAt)
                    and vehicle == car and car.Parent and driver:IsDescendantOf(car)
                    and (driver.Position - startCF.Position).Magnitude < 1.5
                    and driver.CFrame.LookVector:Dot(startCF.LookVector) > 0.985
            end
            for i, goal in ipairs(route) do
                if not protection.owns(clearAt) or death.paused() or not unchanged() then break end
                local final = i == #route
                local tolerance = final and 1.7 or 1.2
                local delta = goal - rootPart.Position
                if Vector3.new(delta.X, 0, delta.Z).Magnitude > tolerance then
                    local remaining = deadline - os.clock()
                    if remaining <= 0 then return nil end
                    local timeout = math.min(remaining, 5 + delta.Magnitude / math.max(5, NAV_RUN_SPEED * 0.5))
                    local reached = waitWalkToGoal(goal, tolerance, timeout, nil, false, clearAt, unchanged, inRange)
                    if not unchanged() then break end
                    if inRange() then return rootPart.Position end
                    if not reached then
                        local left = (goal - rootPart.Position).Magnitude
                        warn(string.format("[Board] Approach %d leg %d/%d stalled, %.1f studs from goal",
                            attempt, i, #route, left))
                        if attempt < 6 and attempt % 2 == 0 then
                            boarding.detour(goal, attempt / 2, deadline, clearAt, unchanged)
                        end
                        break
                    end
                end
                if final and unchanged() and math.abs(goal.Y - rootPart.Position.Y) <= 5 then
                    print("[Board] Reached driver side on approach", attempt)
                    return goal
                end
            end
        end
        if os.clock() >= deadline then break end
    end
    return nil
end

local function faceDriverDoor(clearAt, goal, driver)
    if not protection.owns(clearAt) or not onFoot.ready() then return false end
    local delta = goal - rootPart.Position
    if Vector3.new(delta.X, 0, delta.Z).Magnitude > 1.7 or math.abs(delta.Y) > 5 then return false end
    humanoid:Move(Vector3.zero, false)
    local pos = rootPart.Position
    local target = Vector3.new(driver.Position.X, pos.Y, driver.Position.Z)
    if (target-pos).Magnitude > 0.1 then rootPart.CFrame = CFrame.lookAt(pos, target) end
    return true
end

-- Every fish stack is managed independently. Each type may hold up to 25
-- in the player's inventory; extra stock stays in the vehicle trunk.
local MANAGED_ITEMS = {
    "Fish",
    "Mackerel",
    "Tuna",
    "Squid",
    "Crab",
}

-- Only these item types are deposited during inventory management.
-- MANAGED_ITEMS stays broader so Economy selling can still process every fish.
local TRUNK_DEPOSIT_ITEMS = {
    "Fish",
    "Squid",
    "Mackerel",
}

local ITEM_LIMIT = 25

local function readPlayerItemCounts()
	local playerData = player:WaitForChild("PlayerData")
	local counts = {}

	for _, itemId in ipairs(MANAGED_ITEMS) do
		local valueObject = playerData:FindFirstChild(itemId)
		local count = 0
		if valueObject and valueObject:IsA("ValueBase") then
			count = math.max(0, math.floor(tonumber(valueObject.Value) or 0))
		else
			warn("[Trunk] PlayerData value missing:", itemId)
		end
		counts[itemId] = count
	end

	return counts
end

local function printTrunkContents(state)
	if type(state) ~= "table" then
		warn("[Trunk] Cannot inspect trunk: state is missing")
		return
	end

	local cap = tonumber(state.cap) or 0
	local used = tonumber(state.used) or 0
	local items = type(state.items) == "table" and state.items or {}

	print(string.format("[Trunk] Capacity: %.2f / %.2f (free %.2f)", used, cap, math.max(0, cap - used)))
	print("[Trunk] Current contents:")

	local found = false
	for _, itemId in ipairs(MANAGED_ITEMS) do
		local quantity = tonumber(items[itemId]) or 0
		if quantity > 0 then
			found = true
			print(string.format("  %s x%d", itemId, quantity))
		end
	end
	if not found then
		print("  (none of the managed items)")
	end

	-- Also show other trunk items without assuming they are managed by this script.
	for itemId, quantity in pairs(items) do
		local managed = false
		for _, managedId in ipairs(MANAGED_ITEMS) do
			if itemId == managedId then
				managed = true
				break
			end
		end
		if not managed and type(quantity) == "number" and quantity > 0 then
			print(string.format("  %s x%d [not managed]", tostring(itemId), quantity))
		end
	end
end

local function getFreeTrunkCapacity(state)
	if type(state) ~= "table" then
		return 0
	end
	local cap = tonumber(state.cap)
	local used = tonumber(state.used)
	if not cap or not used then
		return 0
	end
	return math.max(0, cap - used)
end

function garage.ready()
    return automationEnabled and not vehicleProtectionRequested and not death.paused()
end

function garage.walk(pos, radius)
    if not garage.ready() or not onFoot.ready() then return false end
    local previous = allowNavigationDuringInventory
    allowNavigationDuringInventory = true
    local ok, reached = pcall(waitWalkToGoal, pos, radius, 90)
    allowNavigationDuringInventory = previous
    return ok and reached and garage.ready()
end

function garage.resolveSlot(cars)
    local slots, piccos = {}, {}
    for _, car in pairs(cars) do
        if type(car) ~= "table" or type(car.model) ~= "string" or car.model == "" then return end
        if car.model == garage.model then
            if type(car.slot) ~= "string" or not car.slot:find("%S") then
                warn("[Garage] GT3 entry is missing its slot, waiting for a complete list")
                return
            end
            table.insert(slots, car.slot)
        elseif car.model == garage.picco and type(car.slot) == "string" and car.slot:find("%S") then
            table.insert(piccos, car.slot)
        end
    end
    -- Keep using the same Picco until its cargo has been sold.
    if garage.usePiccoFallback then
        if garage.cargoPicco and table.find(piccos, garage.cargoPicco) then
            return garage.cargoPicco, #piccos == 1, garage.picco
        end
        if #slots == 0 then
            if #piccos == 1 then return piccos[1], true, garage.picco end
            warn("[Garage] No GT3 and no unique stored Picco available")
            return
        end
    end
    if #slots == 0 then
        warn("[Garage] No stored GT3 found in this cabinet")
        return
    end
    if GT3_SLOT_OVERRIDE ~= nil then
        if table.find(slots, GT3_SLOT_OVERRIDE) then return GT3_SLOT_OVERRIDE, #slots == 1 end
        warn("[Garage] Configured GT3 slot missing. Available GT3 slots:", table.concat(slots, ", "))
        return
    end
    if #slots > 1 then
        warn("[Garage] Multiple GT3s. Set GT3_SLOT_OVERRIDE to one of:", table.concat(slots, ", "))
        return
    end
    return slots[1], true
end

function garage.checkRecovery(cars)
    if trip.stage ~= "idle" or findPlayerVehicle() or not garage.ready() then return end
    local picco
    for _, car in pairs(cars) do
        if type(car) ~= "table" or type(car.model) ~= "string" or car.model == ""
            or car.model == garage.model then return end
        if car.model == garage.picco then
            if picco or type(car.slot) ~= "string" or not car.slot:find("%S") then return end
            picco = car.slot
        end
    end
    if not picco then garage.missingCheck = nil return end
    if garage.reclaimPending then
        warn("[Recovery] Previous reclaim still unverified. Check the GT3 before another paid request.")
        return
    end
    if not garage.routes.toPound or not garage.routes.fromPound then
        warn("[Recovery] Record both recovery routes before sending the Picco")
        return
    end
    if garage.missingCheck ~= picco then
        garage.missingCheck = picco
        warn("[Recovery] GT3 missing, waiting for a second cabinet check")
        return
    end
    garage.missingCheck = nil
    garage.piccoSlot = picco
    trip.stage = "piccoSpawn"
    print("[Recovery] GT3 absent twice, retrieving the Picco")
end

function garage.cabinet()
    garage.slot, garage.unique, garage.stored = nil, false, false
    local best, prompt, point, distance
    for _, model in ipairs(workspace:GetChildren()) do
        if model.Name == "SAIMAI_Cabinet" and model:IsA("Model") then
            for _, obj in ipairs(model:GetDescendants()) do
                if obj:IsA("ProximityPrompt") and obj.Name == "SaimaiGarageTrunkPrompt" then
                    local center = model:GetBoundingBox().Position
                    local d = (rootPart.Position - center).Magnitude
                    if not distance or d < distance then
                        best, prompt, point, distance = model, obj, center, d
                    end
                end
            end
        end
    end
    if not best then warn("[Garage] No cabinet loaded nearby") return end
    local range = math.min(10, prompt.MaxActivationDistance)
    if distance > range then
        local delta = (rootPart.Position - point) * Vector3.new(1,0,1)
        if delta.Magnitude < 0.01 then return end
        local goal = point + delta.Unit * math.min(5, range * 0.6)
        if not garage.walk(Vector3.new(goal.X, groundYNear(goal.X,goal.Z,goal.Y),goal.Z), 1.5) then return end
    end
    if not garage.ready() or not best.Parent or (rootPart.Position - point).Magnitude > range then return end
    local ok, res = invokeTrunkWithRetry({"listGarage", best}, 1)
    if (not ok or type(res.cars) ~= "table") and garage.ready() then
        local update = ReplicatedStorage:FindFirstChild("VehicleTrunkUpdate")
        if not update then return end
        local pending
        local connection = update.OnClientEvent:Connect(function(data)
            if type(data) == "table" and data.kind == "cabinetPicker" and data.cabinet == best then
                pending = data
            end
        end)
        local triggered = trunkAction(function()
            if typeof(fireproximityprompt) == "function" then
                fireproximityprompt(prompt)
            else
                prompt:InputHoldBegin()
                task.wait(prompt.HoldDuration)
                prompt:InputHoldEnd()
            end
        end)
        local deadline = os.clock() + 5
        while triggered and not pending and garage.ready() and os.clock() < deadline do task.wait(0.1) end
        connection:Disconnect()
        res = pending
    end
    if not res or type(res.cars) ~= "table" then
        garage.missingCheck = nil
        warn("[Garage] Could not read cabinet vehicle list")
        return
    end
    local slot, unique, fallback = garage.resolveSlot(res.cars)
    if not slot then
        if not garage.usePiccoFallback and garage.ready() then garage.checkRecovery(res.cars) end
        return
    end
    garage.farmModel = fallback or garage.model
    if fallback then garage.cargoPicco = slot end
    garage.missingCheck = nil
    garage.reclaimPending = false
    garage.slot, garage.unique = slot, unique
    garage.stored = true
    return best
end

local function putManagedItemsInTrunk()
    if startup.nearRestart(startup.schedule.walkHome) then return false end
    local cabinet = garage.cabinet()
    if not cabinet or not garage.ready() or findPlayerVehicle() then return false end
    local ok, result = invokeTrunkWithRetry({"openGarage", cabinet, garage.slot}, 2)
    if not ok or type(result.state) ~= "table" then return false end
    local state = result.state
    local counts = readPlayerItemCounts()
    local priority = table.clone(TRUNK_DEPOSIT_ITEMS)
    table.sort(priority, function(a,b) return counts[a] > counts[b] end)
    for _, id in ipairs(priority) do
        if not garage.ready() or not cabinet.Parent or findPlayerVehicle()
            or startup.nearRestart(startup.schedule.walkHome) then break end
        local qty = math.min(counts[id], math.floor(getFreeTrunkCapacity(state)))
        if qty > 0 then
            -- Never repeat an ambiguous deposit. Re-read live counts on the next visit.
            local moved, res = invokeTrunkWithRetry({"putGarage", cabinet, garage.slot, id, qty}, 1)
            if not moved or type(res.state) ~= "table" then
                warn("[Garage] Deposit unconfirmed, refreshing inventory on retry")
                break
            end
            state = res.state
        end
    end
    invokeTrunkWithRetry({"close"}, 1)
    local after = readPlayerItemCounts()
    for _, id in ipairs(priority) do
        if after[id] >= ITEM_LIMIT then
            if getFreeTrunkCapacity(state) < 1 then warn("[Garage] Trunk full:", garage.farmModel) end
            return false
        end
    end
    return true
end

--------------------------------------------------------------------
-- 7. Fishing spot + fishing automation
--------------------------------------------------------------------
local FISH_SPOT = nil
local FISH_LOOK = nil
-- Forward declaration: saving a new spot must cancel any active cast/navigation.
local stopFishing
local fishStatus = "idle" -- idle, wait, bite, game, result, manual
local fishBusy = false
local fishStopped = true
local fishingEnabled = false
local fishGeneration = 0
local cokeUseBusy = false
local function drinking()
    local char = player.Character
    local eatEnd = char and tonumber(char:GetAttribute("SM_B_EatEnd")) or 0
    return cokeUseBusy or eatEnd > workspace:GetServerTimeNow()
end

local FISH_SPOT_FILE = "fishing_spot.json"

local function getFishingCharacter()
    local char = player.Character
    if not char then return nil, nil, nil end
    return char, char:FindFirstChild("HumanoidRootPart"), char:FindFirstChildOfClass("Humanoid")
end

local function isFishingZone(pos)
    local ok, result = pcall(function()
        return RPSet2Config.inFishingZone(pos)
    end)
    return ok and result == true
end

-- Mirror the updated RPSet2Client cast precheck so automation only requests a
-- cast when the character is facing reachable water from a valid fishing spot.
local function canStartFishingCast()
    if ReplicatedStorage:GetAttribute("SaimaiStoryRoom") == true then
        return false, "fishing is disabled in the Story Room"
    end

    local char, castRoot, castHumanoid = getFishingCharacter()
    if not char or not castRoot or not castHumanoid or castHumanoid.Health <= 0 then
        return false, "character/root is unavailable"
    end
    if castHumanoid.SeatPart or castHumanoid:GetState() == Enum.HumanoidStateType.Swimming then
        return false, "character is seated or swimming"
    end
    if player:GetAttribute("SaimaiCuffed") == true then
        return false, "character is cuffed"
    end
    if not isFishingZone(castRoot.Position) then
        return false, "character is outside the fishing zone"
    end

    local fishingConfig = RPSet2Config.Fishing
    local waterConfig = type(fishingConfig) == "table" and fishingConfig.Water or nil
    if type(waterConfig) ~= "table" then
        return false, "RPSet2Config.Fishing.Water is unavailable"
    end
    local minDist = tonumber(waterConfig.minDist)
    local maxDist = tonumber(waterConfig.maxDist)
    local maxDrop = tonumber(waterConfig.maxDrop)
    if not minDist or not maxDist or not maxDrop or maxDist < minDist then
        return false, "fishing water settings are invalid"
    end

    local look = castRoot.CFrame.LookVector
    local flatLook = Vector3.new(look.X, 0, look.Z)
    if flatLook.Magnitude < 0.1 then
        return false, "saved facing direction is invalid"
    end
    local direction = flatLook.Unit
    local params = RaycastParams.new()
    params.FilterType = Enum.RaycastFilterType.Exclude
    params.FilterDescendantsInstances = { char }
    params.IgnoreWater = false

    local feetY = castRoot.Position.Y - castHumanoid.HipHeight - castRoot.Size.Y / 2
    local distance = minDist
    while distance <= maxDist do
        local hit = workspace:Raycast(
            castRoot.Position + direction * distance + Vector3.new(0, 3, 0),
            Vector3.new(0, -(maxDrop + 6), 0),
            params
        )
        if hit and hit.Material == Enum.Material.Water and feetY - hit.Position.Y <= maxDrop then
            return true
        end
        distance += 1.5
    end
    return false, "no reachable water detected in the facing direction"
end

-- Save exact position and horizontal facing. Do not block the cast with a
-- custom client ray test; it can disagree with the game's fishing validator.
local function saveFishingSpot()
    local _, root, hum = getFishingCharacter()
    if not (root and hum and hum.Health > 0) then
        warn("[FishAuto] Cannot save spot: character/root unavailable")
        return
    end

    local look = root.CFrame.LookVector
    local flat = Vector3.new(look.X, 0, look.Z)
    if flat.Magnitude < 0.1 then
        warn("[FishAuto] Cannot save facing direction; turn toward the water first")
        return
    end

    -- Cancel any old fishing cycle/path before replacing its destination.
    -- Otherwise the previous cast loop can keep using the old spot/generation.
    if automationEnabled then
        stopNavLoop()
        if stopFishing then
            stopFishing("fishing spot updated")
        end
    end

    FISH_SPOT = root.Position
    FISH_LOOK = flat.Unit
    if type(writefile) == "function" then
        local payload = {
            position = { FISH_SPOT.X, FISH_SPOT.Y, FISH_SPOT.Z },
            look = { FISH_LOOK.X, FISH_LOOK.Y, FISH_LOOK.Z },
        }
        local ok, err = pcall(function()
            writefile(FISH_SPOT_FILE, game:GetService("HttpService"):JSONEncode(payload))
        end)
        if ok then
            print("[FishAuto] Fishing spot saved to " .. FISH_SPOT_FILE)
        else
            warn("[FishAuto] Could not save fishing spot file:", tostring(err))
        end
    else
        warn("[FishAuto] File APIs unavailable; fishing spot is saved for this session only")
    end
    print(string.format(
        "[FishAuto] SAVED position X=%.3f Y=%.3f Z=%.3f | zoneAtSavedPos=%s | facing=(%.3f, %.3f)",
        FISH_SPOT.X, FISH_SPOT.Y, FISH_SPOT.Z,
        tostring(isFishingZone(FISH_SPOT)), FISH_LOOK.X, FISH_LOOK.Z
    ))
    print("[FishAuto] Press = to start/stop fishing.")
end

local function loadFishingSpot()
    if type(isfile) ~= "function" or type(readfile) ~= "function" then
        print("[FishAuto] File loading unavailable; press F2 to save a fishing spot")
        return
    end
    local ok, decoded = pcall(function()
        if not isfile(FISH_SPOT_FILE) then return nil end
        return game:GetService("HttpService"):JSONDecode(readfile(FISH_SPOT_FILE))
    end)
    if not ok then
        warn("[FishAuto] Could not read saved fishing spot:", tostring(decoded))
        return
    end
    if type(decoded) ~= "table" or type(decoded.position) ~= "table"
        or type(decoded.look) ~= "table" or #decoded.position ~= 3 or #decoded.look ~= 3 then
        if decoded ~= nil then warn("[FishAuto] Saved fishing spot file is invalid; press F2 to replace it") end
        return
    end
    for i = 1, 3 do
        if type(decoded.position[i]) ~= "number" or type(decoded.look[i]) ~= "number" then
            warn("[FishAuto] Saved fishing spot values are invalid; press F2 to replace it")
            return
        end
    end
    local look = Vector3.new(decoded.look[1], decoded.look[2], decoded.look[3])
    if look.Magnitude < 0.1 then
        warn("[FishAuto] Saved facing direction is invalid; press F2 to replace it")
        return
    end
    FISH_SPOT = Vector3.new(decoded.position[1], decoded.position[2], decoded.position[3])
    FISH_LOOK = look.Unit
    print(string.format("[FishAuto] Loaded fishing spot from %s (%.2f, %.2f, %.2f)",
        FISH_SPOT_FILE, FISH_SPOT.X, FISH_SPOT.Y, FISH_SPOT.Z))
end

loadFishingSpot()

-- Restore the saved horizontal facing direction after reaching the spot.
local function faceFishingDirection()
    if not onFoot.ready() or vehicleProtectionRequested then return false end
    if not FISH_LOOK then
        warn("[FishAuto] Cannot face saved direction: no direction saved")
        return false
    end

    local _, root = getFishingCharacter()
    if not root then
        warn("[FishAuto] Cannot face saved direction: character/root unavailable")
        return false
    end

    local position = root.Position
    root.CFrame = CFrame.lookAt(position, position + FISH_LOOK)
    return true
end

local function fishCall(action, ...)
    if death.paused() or (vehicleProtectionRequested and action ~= "fishStop") then return {ok = false, msg = "paused"} end
    local args = table.pack(...)
    local ok, result = pcall(function()
        return FishRequest:InvokeServer(action, table.unpack(args, 1, args.n))
    end)
    if not ok or type(result) ~= "table" then
        return { ok = false, msg = tostring(result or "fish request failed") }
    end
    return result
end

-- Read the three digits in the server's 54 x 22 FishCheck bitmap.
local fishCheckGlyphs = {
    ["0"] = {14, 17, 17, 17, 17, 17, 14},
    ["1"] = {4, 12, 4, 4, 4, 4, 14},
    ["2"] = {14, 17, 1, 2, 4, 8, 31},
    ["3"] = {30, 1, 1, 14, 1, 1, 30},
    ["4"] = {2, 6, 10, 18, 31, 2, 2},
    ["5"] = {31, 16, 16, 30, 1, 17, 14},
    ["6"] = {6, 8, 16, 30, 17, 17, 14},
    ["7"] = {31, 1, 2, 4, 8, 8, 8},
    ["8"] = {14, 17, 17, 14, 17, 17, 14},
    ["9"] = {14, 17, 17, 15, 1, 2, 12},
}
local fishCheckMasks = {}
for digit, glyphRows in pairs(fishCheckGlyphs) do
    local mask = {}
    for y, bits in ipairs(glyphRows) do
        for x = 0, 4 do
            if math.floor(bits / (2 ^ (4 - x))) % 2 == 1 then
                for dy = 0, 1 do
                    for dx = 0, 1 do
                        mask[#mask + 1] = {x * 2 + dx, (y - 1) * 2 + dy}
                    end
                end
            end
        end
    end
    fishCheckMasks[digit] = mask
end

local function readFishCheckDigits(rows)
    if type(rows) ~= "table" or #rows ~= 22 then return nil end
    local grid = {}
    for y, row in ipairs(rows) do
        if type(row) ~= "string" or #row ~= 54 or row:find("[^01]") then return nil end
        grid[y] = {}
        for x = 1, 54 do grid[y][x] = row:byte(x) == 49 and 1 or 0 end
    end
    local code, alternatives = "", {}
    for left = 1, 37, 18 do
        local ink = 0
        for y = 1, 22 do
            for x = left, left + 17 do ink += grid[y][x] end
        end
        if ink == 0 then return nil end
        local ranked = {}
        for digit, mask in pairs(fishCheckMasks) do
            local best = -1
            for y = 1, 9 do
                for x = left, left + 8 do
                    local hits, band, counts = 0, -1, {0, 0, 0}
                    for _, p in ipairs(mask) do
                        local b = math.floor(p[2] / 2)
                        if band ~= b then
                            hits += math.max(counts[1], counts[2], counts[3])
                            band, counts = b, {0, 0, 0}
                        end
                        for dx = -1, 1 do
                            local col = x + p[1] + dx
                            if col >= left and col < left + 18 then
                                counts[dx + 2] += grid[y + p[2]][col]
                            end
                        end
                    end
                    hits += math.max(counts[1], counts[2], counts[3])
                    best = math.max(best, 2 * hits / (ink + #mask))
                end
            end
            ranked[#ranked + 1] = {digit = digit, score = best}
        end
        table.sort(ranked, function(a, b)
            if a.score == b.score then return a.digit < b.digit end
            return a.score > b.score
        end)
        code ..= ranked[1].digit
        alternatives[#alternatives + 1] = {
            slot = #alternatives + 1,
            digit = ranked[2].digit,
            gap = ranked[1].score - ranked[2].score,
        }
    end
    table.sort(alternatives, function(a, b) return a.gap < b.gap end)
    return code, alternatives
end

-- FishCheck can appear between a cast and the E timing game. Complete the
-- check through the UI callbacks so the client can resume its normal flow.
local originalFishCheckOpen = FishCheckUI.open
local fishCheckOpenSerial = 0
FishCheckUI.open = function(parent, data, submit, onSuccess, onMsg)
    fishCheckOpenSerial += 1
    local openSerial = fishCheckOpenSerial
    local attempted = {}
    local submitted = {}
    local submitCounts = {}
    local guessesByImage = {}
    local active = true
    local function complete()
        if not active then return end
        active = false
        pcall(FishCheckUI.close)
        if onSuccess then onSuccess() end
    end
    local submitCheck
    local function wrappedSubmit(token, code)
        attempted[token] = true
        submitted[token] = true
        submitCounts[token] = (submitCounts[token] or 0) + 1
        local response = submit(token, code)
        if type(response) == "table" and type(response.check) == "table" then
            -- The UI handles its own refresh for manual entry. Schedule the
            -- next automatic guess from the same server response.
            submitCheck(response.check)
        end
        return response
    end
    submitCheck = function(check, afterPopupOpen)
        if not active or type(check) ~= "table" or not check.token or attempted[check.token] then return end
        local code, alternatives = readFishCheckDigits(check.rows)
        if not code then
            nativeWarn("[FishCheck] Could not read the bitmap; manual entry is available")
            return
        end
        local image = table.concat(check.rows, "")
        local previousGuesses = guessesByImage[image] or {}
        if previousGuesses[code] then
            local nextCode
            for _, alternative in ipairs(alternatives) do
                local candidate = code:sub(1, alternative.slot - 1)
                    .. alternative.digit .. code:sub(alternative.slot + 1)
                if not previousGuesses[candidate] then
                    nextCode = candidate
                    break
                end
            end
            if not nextCode then
                nativeWarn("[FishCheck] No unused guess for this bitmap; manual entry is available")
                return
            end
            code = nextCode
        end
        guessesByImage[image] = previousGuesses
        previousGuesses[code] = true
        attempted[check.token] = true
        local submitDelay = afterPopupOpen and (math.random(100, 200) / 100) or 0.25
        local attemptSubmit
        attemptSubmit = function(delaySeconds, retriesLeft, expectedCount)
            task.delay(delaySeconds, function()
                if not active or openSerial ~= fishCheckOpenSerial
                    or player:GetAttribute("SaimaiFishCheckOpen") == false then return end
                if expectedCount then
                    if submitCounts[check.token] ~= expectedCount then return end
                elseif submitted[check.token] then
                    return
                end
                if death.paused() or not automationEnabled or fishStopped then return end
                local ok, response = pcall(wrappedSubmit, check.token, code)
                if not ok then
                    nativeWarn("[FishCheck] Submit failed:", tostring(response))
                elseif type(response) == "table" and response.ok then
                    complete()
                elseif type(response) == "table" and type(response.check) == "table" then
                    -- wrappedSubmit already queued the refreshed check.
                else
                    local message = type(response) == "table" and tostring(response.msg or "") or ""
                    local tooFast = message:find("เร็วเกินไป", 1, true)
                        or message:lower():find("too fast", 1, true)
                    if tooFast and retriesLeft > 0 then
                        local retryDelay = math.random(200, 300) / 100
                        nativeWarn("[FishCheck] Server requested a pause; retrying in", retryDelay, "seconds")
                        attemptSubmit(retryDelay, retriesLeft - 1, submitCounts[check.token])
                    else
                        nativeWarn("[FishCheck] Submission was rejected:", message)
                    end
                end
            end)
        end
        attemptSubmit(submitDelay, 3, nil)
    end
    local function wrappedSuccess(...)
        if not active then return end
        active = false
        if onSuccess then onSuccess(...) end
    end
    local result = originalFishCheckOpen(parent, data, wrappedSubmit, wrappedSuccess, onMsg)
    if automationEnabled and not fishStopped then submitCheck(data, true) end
    return result
end

local function timeToCrossing(elapsed, period, target)
    local cur = ((elapsed % period) + period) % period
    local rise = target * (period / 2)
    local fall = period - rise
    local best = math.huge
    for _, crossing in ipairs({ rise, rise + period, fall, fall + period }) do
        local d = crossing - cur
        if d <= 0 then d += period end
        if d < best then best = d end
    end
    return best
end

local function runTimingGame(spec, generation)
    if type(spec.periods) ~= "table" or type(spec.centers) ~= "table"
        or type(spec.startsAt) ~= "number" or type(spec.token) ~= "string" then
        warn("[FishAuto] Updated timing spec is missing periods, centers, startsAt, or token")
        return false
    end

    local period = tonumber(spec.periods[1])
    local center = tonumber(spec.centers[1])
    local timeLimit = tonumber(spec.timeLimit) or 0
    local zone = tonumber(spec.zone) or 0
    local phase = tonumber(spec.phase) or 0
    if not period or period <= 0 or not center or timeLimit <= 0 then
        warn("[FishAuto] Updated timing spec has invalid period, center, or time limit")
        return false
    end

    local halfWindow = zone / 2 + 0.03
    local windowSeconds = halfWindow * period / 2
    local lead = math.max(0, math.min(0.035, windowSeconds - 0.02))
    local token = spec.token
    local lastTapAt = -math.huge
    print("[FishAuto] Timing minigame uses server fishTap tokens")

    while token do
        if death.paused() or not automationEnabled or fishStopped or generation ~= fishGeneration or vehicleProtectionRequested or inventoryFull then
            return false
        end
        local elapsed = workspace:GetServerTimeNow() - spec.startsAt
        if elapsed >= timeLimit then
            warn("[FishAuto] Timing minigame expired before fishTap token finished")
            return false
        end

        if elapsed < 0 then
            task.wait(math.min(0.03, -elapsed))
        else
            local dt = timeToCrossing(elapsed + phase, period, center)
            local remaining = dt - lead
            if remaining > 0.006 then
                task.wait(math.clamp(remaining - 0.004, 0.003, 0.04))
            else
                local tapAt = workspace:GetServerTimeNow() - spec.startsAt
                if tapAt - lastTapAt < 0.15 then
                    task.wait(math.clamp(0.15 - (tapAt - lastTapAt), 0.003, 0.04))
                else
                    local needle = RPSet2Config.fishNeedle(tapAt + phase, period)
                    local difference = math.abs(needle - center)
                    if difference <= halfWindow then
                        lastTapAt = tapAt
                        local tapResult = fishCall("fishTap", token)
                        if tapResult.ok then
                            token = tapResult.retry
                            print(string.format("[FishAuto] fishTap accepted (offset %.4f, misses %s, retry token %s)",
                                difference, tostring(tapResult.miss or 0), token and "ready" or "finished"))
                        else
                            warn("[FishAuto] fishTap rejected:", tostring(tapResult.msg))
                            task.wait(0.15)
                        end
                    else
                        task.wait(0.003)
                    end
                end
            end
        end
    end

    if generation ~= fishGeneration or not fishBusy then return false end
    fishStatus = "result"
    print("[FishAuto] Timing fishTap sequence finished; waiting for server catch result")
    return true
end

FishPush.OnClientEvent:Connect(function(msg)
    if death.paused() or vehicleProtectionRequested or not startup.arrived or type(msg) ~= "table" then return end
    if not automationEnabled or not fishingEnabled or fishStopped then return end
    -- A cast started by the client after FishCheck can deliver fishGame before
    -- our own cast request sets fishBusy. Do not discard that minigame.
    if not fishBusy and msg.kind ~= "fishGame" then return end

    if msg.kind == "fishCast" then
        if fishStatus ~= "game" then
            fishBusy = true
            fishStatus = "wait"
            print("[FishAuto] cast confirmed; waiting for bite")
        end

    elseif msg.kind == "fishGame" and type(msg.spec) == "table" then
        fishBusy = true
        fishStatus = "game"
        fishGeneration += 1
        local generation = fishGeneration
        nativePrint("[FishAuto] fish bite; minigame:", tostring(msg.spec.id))

        if msg.spec.id == "timing" then
            task.spawn(function()
                local ok = runTimingGame(msg.spec, generation)
                if not ok and generation == fishGeneration then
                    nativeWarn("[FishAuto] timing game did not complete automatically")
                end
            end)
        else
            -- The decompiled client also has keys/track minigames. They need
            -- their own spec-specific input solver; do not submit fake results.
            fishStatus = "manual"
            nativeWarn("[FishAuto] Unsupported minigame type; manual input required:", tostring(msg.spec.id))
        end

    elseif msg.kind == "fishGameEnd" then
        fishStatus = "result"

    elseif msg.kind == "fishCatch" then
        fishGeneration += 1
        fishStatus = "idle"
        fishBusy = false
        print("[FishAuto] catch cycle finished; missed=" .. tostring(msg.missed == true))

    elseif msg.kind == "fishStop" then
        fishGeneration += 1
        fishStatus = "idle"
        fishBusy = false
    end
end)

stopFishing = function(reason)
    -- The manager checks the zero-Balt state frequently. If fishing is already
    -- fully stopped, do not keep invalidating generations or spamming the log.
    if fishStopped and fishStatus == "idle" and not fishBusy then
        return
    end

    fishStopped = true
    fishGeneration += 1
    local shouldStop = fishStatus ~= "idle" or fishBusy
    fishStatus = "idle"
    fishBusy = false
    if shouldStop then pcall(function() fishCall("fishStop") end) end
    print("[FishAuto] stopped:", reason or "requested")
end


local function readBaltCount()
    local playerData = player:FindFirstChild("PlayerData")
    if not playerData then
        return nil
    end

    local baitValue = playerData:FindFirstChild("Balt")
    if not (baitValue and baitValue:IsA("ValueBase")) then
        return nil
    end

    return math.max(0, math.floor(tonumber(baitValue.Value) or 0))
end

function startup.enableFishing()
    local startupBalt = readBaltCount()
    fishingEnabled = startupBalt ~= nil and startupBalt > 0
    fishStopped = not fishingEnabled
    if not fishingEnabled then
        warn("[Master] Fishing starts paused because Balt is missing or 0; inventory and vehicle protection remain enabled")
    elseif not FISH_SPOT or not FISH_LOOK then
        warn("[Master] No fishing spot saved yet; stand at a working spot, face the water, and press F2")
    end
end

-- Both recordings are driven forward, with independent world-space endpoints.
local ECONOMY_ROUTE = garage.routes.outbound or {}
function garage.routesReady()
    local outbound, back = garage.routes.outbound, garage.routes.store
    if not outbound or not back then return false end
    local gap = (outbound[#outbound].cf.Position - back[1].cf.Position).Magnitude
    if gap > 12 then
        warn(string.format("[Garage] Economy endpoints are %.1f studs apart. Start F10 within 12 studs of the F7 stop.", gap))
        return false
    end
    return true
end
local economyRouteSaved = garage.routesReady()
local economyTripCancelled = false
local PARKING_MARKER_NAME = "EconomyRouteParkingMarker"
local VENDING_STAND_FILE = "vending_stand_position.json"
local VENDING_STAND_POSITION = nil

local function getLiveVehicle()
    local found = workspace:FindFirstChild(VEHICLE_NAME, true)
    if found and found:IsA("Model") then vehicle = found end
    return vehicle and vehicle.Parent and vehicle or nil
end

local function zeroVehicleMotion(model)
    if not model then return end
    for _, part in ipairs(model:GetDescendants()) do
        if part:IsA("BasePart") then
            pcall(function()
                part.AssemblyLinearVelocity = Vector3.zero
                part.AssemblyAngularVelocity = Vector3.zero
            end)
        end
    end
end


local function updateParkingMarker()
    local route = garage.routes.store
    if not route then return end
    local startCF = route[#route].cf
    if typeof(startCF) ~= "CFrame" then return end

    local marker = workspace:FindFirstChild(PARKING_MARKER_NAME)
    if not marker then
        marker = Instance.new("Part")
        marker.Name = PARKING_MARKER_NAME
        marker.Shape = Enum.PartType.Cylinder
        marker.Size = Vector3.new(0.18, 9, 9)
        marker.Anchored = true
        marker.CanCollide = false
        marker.CanTouch = false
        marker.CanQuery = false
        marker.Material = Enum.Material.Neon
        marker.Color = Color3.fromRGB(35, 255, 70)
        marker.Transparency = 0.28
        marker.Parent = workspace

        local billboard = Instance.new("BillboardGui")
        billboard.Name = "ParkingLabel"
        billboard.Size = UDim2.fromOffset(180, 42)
        billboard.StudsOffset = Vector3.new(0, 3.5, 0)
        billboard.AlwaysOnTop = true
        billboard.Parent = marker

        local label = Instance.new("TextLabel")
        label.Size = UDim2.fromScale(1, 1)
        label.BackgroundTransparency = 1
        label.Text = "PARK HERE"
        label.TextColor3 = Color3.fromRGB(80, 255, 100)
        label.TextStrokeTransparency = 0.15
        label.TextScaled = true
        label.Font = Enum.Font.GothamBold
        label.Parent = billboard
    end

    -- Put the disc just above the ground at the route's saved parking point.
    local groundY = groundYNear(startCF.Position.X, startCF.Position.Z, startCF.Position.Y)
    marker.CFrame = CFrame.new(startCF.Position.X, groundY + 0.12, startCF.Position.Z)
        * CFrame.Angles(0, 0, math.rad(90))
end

updateParkingMarker()

function garage.finishRecording(kind)
    garage.save(kind)
    ECONOMY_ROUTE = garage.routes.outbound or {}
    economyRouteSaved = garage.routesReady()
    updateParkingMarker()
    noBaitRouteMissingWarned = false
end

local function routePoseAt(route, elapsed)
    local t = math.clamp(elapsed, route[1].t, route[#route].t)
    local lo, hi = 1, #route
    while hi - lo > 1 do
        local mid = math.floor((lo + hi) / 2)
        if route[mid].t <= t then lo = mid else hi = mid end
    end
    local a, b = route[lo], route[hi]
    return a.cf:Lerp(b.cf, (t - a.t) / math.max(0.0001, b.t - a.t))
end


local function playEconomyRoute(returning, manualTest, recoveryKind)
    local route = garage.routes[recoveryKind or (returning and "store" or "outbound")]
    if (not recoveryKind and not economyRouteSaved) or not route or #route < 3 then
        warn("[EconomyRoute] Both garage routes must be recorded.")
        return false
    end

    local model = getLiveVehicle()
    if not model or not humanoid.SeatPart or humanoid.SeatPart ~= boarding.driver(model) then
        warn("[EconomyRoute] Player must be seated before route playback")
        return false
    end

    economyTripCancelled = false
    local driveSeat = humanoid.SeatPart
    local firstFrame = route[1]
    local lastFrame = route[#route]
    local routeStartPose = firstFrame.cf
    local checkpoint = trip.drive
    if checkpoint then
        if manualTest or checkpoint.model ~= model or checkpoint.route ~= route
            or checkpoint.returning ~= returning then
            warn("[EconomyRoute] Saved progress belongs to a different car, route or direction")
            return false
        end
        routeStartPose = checkpoint.pose
        print(string.format("[EconomyRoute] Resuming %s at %.2fs", trip.stage, checkpoint.elapsed))
    end
    local currentPivot = model:GetPivot()
    local startDistance = (currentPivot.Position - routeStartPose.Position).Magnitude
    local relative = routeStartPose:ToObjectSpace(currentPivot)
    local _, startAngle = relative:ToAxisAngle()

    -- Allow the same recovery distance after parking, boarding or resuming.
    if startDistance > garage.routeAlignRange then
        warn(string.format(
            "[EconomyRoute] Vehicle is %.1f studs from the %s (limit %.1f studs)",
            startDistance, checkpoint and "paused position" or "route start", garage.routeAlignRange
        ))
        return false
    end

    local function canDrive()
        return not death.paused() and not vehicleProtectionRequested and not economyTripCancelled
            and (manualTest or automationEnabled) and humanoid.Health > 0
            and model.Parent and humanoid.SeatPart == driveSeat and driveSeat:IsDescendantOf(model)
    end
    if startDistance > 0.75 or math.abs(startAngle) > math.rad(2) then
        -- Keep the same easing and average speed even beyond 100 studs.
        local alignDuration = math.max(0.45, startDistance / 8, math.abs(startAngle) / math.rad(60))
        local alignStarted = os.clock()
        print(string.format("[EconomyRoute] Sliding to saved route start (%.1f studs, %.0f° over %.1fs)",
            startDistance, math.deg(math.abs(startAngle)), alignDuration))
        while os.clock() - alignStarted < alignDuration do
            if not canDrive() then
                zeroVehicleMotion(model)
                warn(vehicleProtectionRequested
                    and "[EconomyRoute] Start slide stopped for vehicle protection"
                    or "[EconomyRoute] Start slide cancelled")
                return false
            end
            local alpha = math.clamp((os.clock() - alignStarted) / alignDuration, 0, 1)
            alpha = alpha * alpha * (3 - 2 * alpha)
            model:PivotTo(currentPivot:Lerp(routeStartPose, alpha))
            zeroVehicleMotion(model)
            RunService.Heartbeat:Wait()
        end
        if not canDrive() then return false end
        model:PivotTo(routeStartPose)
        zeroVehicleMotion(model)
    end

    local duration = lastFrame.t
    if not manualTest and not checkpoint then
        checkpoint = { model = model, route = route, returning = returning,
            elapsed = 0, pose = routeStartPose }
        trip.drive = checkpoint
    end
    local started = os.clock() - (checkpoint and checkpoint.elapsed or 0)
    print("[Route] Playing", recoveryKind or (returning and "store" or "outbound"))

    while os.clock() - started <= duration do
        if not canDrive() then
            zeroVehicleMotion(model)
            warn(vehicleProtectionRequested
                and "[EconomyRoute] Playback stopped for vehicle protection"
                or "[EconomyRoute] Playback cancelled")
            return false
        end

        local elapsed = os.clock() - started
        local pose = routePoseAt(route, elapsed)
        if pose then
            model:PivotTo(pose)
            if checkpoint then
                checkpoint.elapsed = elapsed
                checkpoint.pose = pose
            end
            zeroVehicleMotion(model)
        end
        RunService.Heartbeat:Wait()
    end

    -- Apply the exact final recorded endpoint once, avoiding an interpolation
    -- timing gap at the end of the replay.
    if not canDrive() then return false end
    local finalPose = lastFrame.cf
    model:PivotTo(finalPose)
    zeroVehicleMotion(model)
    if not manualTest then
        trip.drive = nil
        trip.stage = recoveryKind == "toPound" and "piccoStore"
            or recoveryKind == "fromPound" and "gt3Store"
            or returning and "parked" or "selling"
    end
    task.wait(0.2)
    if vehicleProtectionRequested or economyTripCancelled or (not manualTest and not automationEnabled) then return false end
    print("[Route] Reached endpoint", recoveryKind or (returning and "store" or "outbound"))
    return true
end

local function playOutboundFromCurrentPosition()
    if trip.drive then return playEconomyRoute(false) end
    local model = getLiveVehicle()
    if not model then
        warn("[EconomyRoute] Vehicle model missing")
        return false
    end
    local currentPosition = model:GetPivot().Position
    local sellerPosition = ECONOMY_ROUTE[#ECONOMY_ROUTE].cf.Position
    local distanceToSeller = (currentPosition - sellerPosition).Magnitude
    if distanceToSeller <= 35 then
        print(string.format("[EconomyRoute] Already at Economy endpoint (%.1f studs); skipping outbound replay.", distanceToSeller))
        return true
    end
    return playEconomyRoute(false)
end

local function sellFishingCategoryAtSeller()
    if death.paused() or vehicleProtectionRequested then
        warn("[EconomyTrip] Sale paused for vehicle-clear protection")
        return false
    end
    -- Only the cabinet fallback can sell while bait remains.
    local baltBeforeSale = readBaltCount()
    if baltBeforeSale == nil then
        warn("[EconomyTrip] Cannot verify Balt count; refusing to sell")
        return false
    end
    if baltBeforeSale ~= 0 and not sellAfterTrunkFailures then
        warn(string.format("[EconomyTrip] Refusing to sell: Balt must be 0 (currently %d)", baltBeforeSale))
        return false
    end

    local playerRoot = character and character:FindFirstChild("HumanoidRootPart")
    if humanoid.SeatPart or not playerRoot then
        warn("[EconomyTrip] Must be on foot at the seller to open Economy")
        return false
    end

    local promptRange = tonumber(FarmSellConfig.PromptRange) or 10
    local inSellerRange = false
    local okRange = pcall(function()
        inSellerRange = FarmSellConfig.nearSeller(playerRoot.Position, promptRange)
    end)
    if not okRange or not inSellerRange then
        warn("[EconomyTrip] Reached the NPC area but player is outside Economy prompt range")
        return false
    end

    local fishingCategory
    for _, tab in ipairs(FarmSellConfig.Tabs or {}) do
        local id = tostring(tab.id or ""):lower()
        if id == "fish" then
            fishingCategory = tab.id
            break
        end
    end
    if not fishingCategory then
        warn("[EconomyTrip] Could not find Fishing category id 'fish' in FarmSellConfig.Tabs")
        return false
    end

    -- FarmSellClient now uses a quote -> confirmation flow. The first
    -- sellAll request does NOT sell anything; it returns quote.token.
    local okOpen, openResult = pcall(function()
        if death.paused() then return nil end
        return trip.invoke(FarmSellRemote, "open")
    end)
    if not okOpen or type(openResult) ~= "table" or openResult.ok ~= true or type(openResult.state) ~= "table" then
        warn("[EconomyTrip] Seller open failed:", okOpen and tostring(openResult and openResult.msg) or tostring(openResult))
        return false
    end

    startup.money(openResult.state)
    task.wait(0.25)
    if death.paused() or vehicleProtectionRequested then
        warn("[EconomyTrip] Sale quote paused for vehicle-clear protection")
        return false
    end
    local okQuote, quoteResult = pcall(function()
        if death.paused() then return nil end
        return trip.invoke(FarmSellRemote, "sellAll", fishingCategory)
    end)
    if not okQuote or type(quoteResult) ~= "table" then
        warn("[EconomyTrip] Fishing sale quote request failed:", tostring(quoteResult))
        return false
    end

    startup.money(quoteResult.state)
    local quote = quoteResult.quote
    if type(quote) ~= "table" then
        warn("[EconomyTrip] Server did not return a sale quote:", tostring(quoteResult.msg or quoteResult.reason or quoteResult.ok))
        return false
    end
    if type(quote.token) ~= "string" or quote.token == "" then
        warn("[EconomyTrip] Sale quote has no confirmation token")
        return false
    end
    if type(quote.rows) ~= "table" or #quote.rows == 0 then
        print("[EconomyTrip] Sale quote contains no fish rows; nothing to sell")
        return true
    end

    local quotedItems = tonumber(quote.items) or 0
    local quotedTotal = tonumber(quote.total) or 0
    print(string.format("[EconomyTrip] Quote received: %d item(s), estimated ฿%d; confirming with server token",
        quotedItems, math.floor(quotedTotal)))

    -- Match FarmSellClient's confirmSale callback exactly:
    -- u58("sellAll", category, nil, quote.token)
    task.wait(0.15)
    if death.paused() or vehicleProtectionRequested then
        warn("[EconomyTrip] Sale confirmation paused for vehicle-clear protection")
        return false
    end
    local okConfirm, confirmResult = pcall(function()
        if death.paused() then return nil end
        return trip.invoke(FarmSellRemote, "sellAll", fishingCategory, nil, quote.token)
    end)
    if not okConfirm or type(confirmResult) ~= "table" then
        warn("[EconomyTrip] Fishing sale confirmation request failed:", tostring(confirmResult))
        return false
    end
    if confirmResult.ok ~= true then
        warn("[EconomyTrip] Server rejected fishing sale confirmation:", tostring(confirmResult.msg or confirmResult.reason or "ok was not true"))
        return false
    end

    startup.money(confirmResult.state or confirmResult)
    print("[EconomyTrip] Fishing category sale confirmed:", tostring(confirmResult.msg or "success"))
    task.wait(0.35)
    return true
end

-- Find the actual Economy seller NPC using the same proximity predicate
-- that FarmSellClient uses. Prefer an NPC HumanoidRootPart near the recorded
-- route endpoint, rather than stopping beside the car and invoking the remote.
local function findEconomySellerPosition()
    local endpoint = ECONOMY_ROUTE[#ECONOMY_ROUTE].cf.Position
    local promptRange = tonumber(FarmSellConfig.PromptRange) or 18
    local bestPos, bestDistance

    for _, obj in ipairs(workspace:GetDescendants()) do
        if obj:IsA("Model") and obj ~= character and not obj:IsDescendantOf(vehicle) then
            local npcHumanoid = obj:FindFirstChildOfClass("Humanoid")
            local npcRoot = obj:FindFirstChild("HumanoidRootPart") or obj.PrimaryPart
            if npcHumanoid and npcRoot and npcRoot:IsA("BasePart") then
                local ok, inRange = pcall(function()
                    return FarmSellConfig.nearSeller(npcRoot.Position, promptRange * 0.75)
                end)
                if ok and inRange then
                    local d = (npcRoot.Position - endpoint).Magnitude
                    if not bestDistance or d < bestDistance then
                        bestPos, bestDistance = npcRoot.Position, d
                    end
                end
            end
        end
    end

    -- Fallback for seller rigs without a Humanoid: look for named Economy /
    -- Seller parts that satisfy FarmSellConfig's exact proximity check.
    if not bestPos then
        for _, obj in ipairs(workspace:GetDescendants()) do
            if obj:IsA("BasePart") then
                local n = obj.Name:lower()
                if n:find("economy", 1, true) or n:find("seller", 1, true) or n:find("farm", 1, true) then
                    local ok, inRange = pcall(function()
                        return FarmSellConfig.nearSeller(obj.Position, promptRange * 0.75)
                    end)
                    if ok and inRange then
                        local d = (obj.Position - endpoint).Magnitude
                        if not bestDistance or d < bestDistance then
                            bestPos, bestDistance = obj.Position, d
                        end
                    end
                end
            end
        end
    end

    return bestPos
end

local function walkToEconomySeller(manualTest)
    local sellerPos = findEconomySellerPosition()
    if not sellerPos then
        warn("[EconomyTrip] Could not locate Economy seller NPC. Check FarmSellConfig.nearSeller and seller NPC in Workspace.")
        return false
    end

    print("[EconomyTrip] Walking from the car to Economy seller NPC...")
    -- Stop a few studs in front of the NPC so the character does not try to
    -- path directly into the NPC's collision body, while staying in prompt range.
    local towardCar = Vector3.new(ECONOMY_ROUTE[#ECONOMY_ROUTE].cf.Position.X - sellerPos.X, 0,
        ECONOMY_ROUTE[#ECONOMY_ROUTE].cf.Position.Z - sellerPos.Z)
    local offset = towardCar.Magnitude > 0.01 and towardCar.Unit * 3 or Vector3.zero
    local walkPos = sellerPos + offset
    local goal = Vector3.new(walkPos.X, groundYNear(walkPos.X, walkPos.Z, walkPos.Y), walkPos.Z)
    local oldAllowInventory = allowNavigationDuringInventory
    allowNavigationDuringInventory = true
    local reached = waitWalkToGoal(goal, 2.5, 45, nil, manualTest == true)
    allowNavigationDuringInventory = oldAllowInventory
    if not reached then
        warn("[EconomyTrip] Could not reach seller NPC on foot")
        return false
    end
    task.wait(0.25)
    return true
end

-- Read fish counts from the player's inventory without treating the trunk
-- contents as inventory. Every item type has its own 25-item ceiling.
local function hasManagedFishInBag()
    local counts = readPlayerItemCounts()
    for _, itemId in ipairs(MANAGED_ITEMS) do
        if (counts[itemId] or 0) > 0 then
            return true
        end
    end
    return false
end

local function trunkHasManagedFish(state)
    local items = type(state) == "table" and type(state.items) == "table" and state.items or {}
    for _, itemId in ipairs(MANAGED_ITEMS) do
        if (tonumber(items[itemId]) or 0) > 0 then
            return true
        end
    end
    return false
end

-- At the Economy stop, walk back to the vehicle trunk and take only enough
-- of each fish type to bring that inventory stack up to 25.
local function walkToTrunkAndTakeManagedFish()
    if death.paused() or vehicleProtectionRequested then return false, nil end
    if not refreshVehicleTarget() then
        warn("[TrunkTake] Vehicle target unavailable")
        return false, nil
    end

    local oldAllowInventory = allowNavigationDuringInventory
    allowNavigationDuringInventory = true

    local function finish(ok, hasMore)
        allowNavigationDuringInventory = oldAllowInventory
        return ok, hasMore
    end

    local trunkPos = getTrunkPoint()
    if not trunkPos then
        warn("[TrunkTake] Could not resolve trunk position")
        return finish(false, nil)
    end

    local function liveTrunkGoal()
        return getTrunkPoint()
    end

    local trunkDistance = (rootPart.Position - trunkPos).Magnitude
    if trunkDistance > 2.5 then
        print(string.format("[TrunkTake] Walking directly to rear of vehicle for another fish batch (%.1f studs)...", trunkDistance))
        local reached = waitWalkToGoal(
            trunkPos,
            1.5,
            25,
            liveTrunkGoal
        )
        humanoid:Move(Vector3.zero, false)
        setIdleAnim()
        if not reached then
            warn("[TrunkTake] Could not reach vehicle trunk")
            return finish(false, nil)
        end
    end

    if death.paused() or vehicleProtectionRequested then return finish(false, nil) end

    local okOpen, openRes = invokeTrunkWithRetry({ "open", vehicle }, 4)
    if not okOpen or type(openRes) ~= "table" or not openRes.ok or type(openRes.state) ~= "table" then
        warn("[TrunkTake] Could not open trunk")
        return finish(false, nil)
    end

    local state = openRes.state
    local totalTaken = 0
    local expectedCounts = {}

    for _, itemId in ipairs(MANAGED_ITEMS) do
        if death.paused() or vehicleProtectionRequested then break end

        -- Recheck this item's live stack. A full stack of another fish must
        -- never prevent taking an item that still has room.
        local inBag = tonumber(readPlayerItemCounts()[itemId]) or 0
        local inTrunk = tonumber(state.items and state.items[itemId]) or 0
        local room = math.max(0, ITEM_LIMIT - inBag)
        local takeQty = math.min(room, inTrunk)

        if takeQty > 0 then
            local okTake, takeRes = invokeTrunkWithRetry(
                { "take", vehicle, itemId, takeQty },
                4
            )

            if okTake and type(takeRes) == "table" and takeRes.ok then
                if type(takeRes.state) == "table" then
                    state = takeRes.state
                else
                    warn("[TrunkTake] Take succeeded without refreshed state; stopping further withdrawals")
                    break
                end
                local afterTrunk = tonumber(state.items and state.items[itemId]) or 0
                local received = math.max(0, math.min(takeQty, inTrunk - afterTrunk))
                local afterCount = tonumber(readPlayerItemCounts()[itemId]) or inBag
                totalTaken += received
                if received > 0 then expectedCounts[itemId] = inBag + received end
                print(string.format("[TrunkTake] Took %s x%d (inventory reports %d / %d)",
                    itemId, received, afterCount, ITEM_LIMIT))
            else
                warn(string.format("[TrunkTake] Could not take %s x%d: %s",
                    itemId, takeQty, tostring(takeRes and takeRes.msg or "unknown error")))
            end
        end
    end

    invokeTrunkWithRetry({"close"}, 1)

    if totalTaken > 0 then
        local deadline = os.clock() + 2
        repeat
            local liveCounts = readPlayerItemCounts()
            local replicated = true
            for itemId, expected in pairs(expectedCounts) do
                if (liveCounts[itemId] or 0) < expected then
                    replicated = false
                    break
                end
            end
            if replicated then break end
            task.wait(0.1)
        until os.clock() >= deadline
    end

    local hasMore = trunkHasManagedFish(state)
    print(string.format("[TrunkTake] Retrieved %d fish item(s); more fish in trunk: %s",
        totalTaken, tostring(hasMore)))
    return finish(totalTaken > 0, hasMore)
end

local function secureEconomyStop(clearAt)
    if death.paused() or not protection.owns(clearAt) then return false end
    local car = vehicle
    if not car or not car.Parent then return false end
    if humanoid.SeatPart then
        if not humanoid.SeatPart:IsDescendantOf(car) or not leaveVehicle(clearAt) then return false end
    end
    if not onFoot.ready() and not onFoot.waitForExit() then return false end
    if vehicle ~= car or not car.Parent or not protection.owns(clearAt) then return false end
    return ensureVehicleLockState(true, "parked at Economy", clearAt)
end

local function reboardEconomyVehicle(clearAt, returning)
    if not protection.owns(clearAt) or death.paused() then return false end
    if clearAt and workspace:GetServerTimeNow() >= clearAt then return false end
    local car = findPlayerVehicle()
    local driver = boarding.driver(car)
    if not driver then
        warn("[Board] Cannot identify a unique driver seat, waiting for vehicle")
        return false
    end
    if car ~= vehicle then refreshVehicleTarget(true) end
    if car ~= vehicle then return false end
    if humanoid.SeatPart then
        if humanoid.SeatPart == driver then
            return not returning or ensureVehicleLockState(false, "returning from Economy")
        end
        if clearAt or not humanoid.SeatPart:IsDescendantOf(car) then return false end
        warn("[Board] Passenger seat detected, exiting before driver approach")
        if not leaveVehicle() then return false end
    end

    local timeLeft = clearAt and math.max(0, clearAt - workspace:GetServerTimeNow())
    local budget = timeLeft and math.max(0, timeLeft - math.clamp(timeLeft * 0.2, 1, 4)) or 45
    local previous = allowNavigationDuringInventory
    if not clearAt then allowNavigationDuringInventory = true end
    local ok, goal = pcall(boarding.approach, car, driver, budget, clearAt)
    if not clearAt then allowNavigationDuringInventory = previous end
    if not protection.owns(clearAt) or death.paused() or vehicle ~= car or not car.Parent then return false end
    if humanoid.SeatPart then return humanoid.SeatPart == driver end
    if not ok or not goal then
        warn("[Board] Driver approach failed", ok and "no reachable stop" or tostring(goal))
        return false
    end
    if not faceDriverDoor(clearAt, goal, driver) then return false end
    local parkedPose = driver.CFrame

    if returning then
        if not ensureVehicleLockState(false, "boarding at Economy") then
            warn("[VehicleLock] Economy unlock unconfirmed, boarding paused")
            return false
        end
        task.wait(0.25)
    elseif clearAt then
        while protection.unlocking and protection.owns(clearAt) and workspace:GetServerTimeNow() < clearAt do
            task.wait(0.05)
        end
    end

    if not protection.owns(clearAt) or death.paused() or car ~= vehicle or not car.Parent then return false end
    if humanoid.SeatPart then return humanoid.SeatPart == driver end
    if (clearAt or returning) and vehicleLockState ~= false then return false end
    local boarded = false
    local delta = goal - rootPart.Position
    if driver:IsDescendantOf(car) and (driver.Position - parkedPose.Position).Magnitude < 1.5
        and driver.CFrame.LookVector:Dot(parkedPose.LookVector) > 0.985
        and Vector3.new(delta.X, 0, delta.Z).Magnitude <= 1.7
        and math.abs(delta.Y) <= 5 and (driver.Position - rootPart.Position).Magnitude <= 9 then
        BOARD_DONE = false
        boarded = tryBoardVehicle(clearAt, car, driver)
        if not boarded then boarding.retryPromptAt = os.clock() + 10 end
    end
    if returning and not boarded and protection.owns(clearAt) and not death.paused()
        and vehicle == car and (not humanoid.SeatPart or humanoid.SeatPart:IsDescendantOf(car)) then
        warn("[Board] Driver seat not confirmed, securing car before retry")
        secureEconomyStop()
    end
    return boarded
end

local function runEconomyRouteTest()
    if not playEconomyRoute(false, true) then return false end
    if not secureEconomyStop() then
        warn("[EconomyRoute] Could not confirm exit and lock at seller")
        return false
    end
    if not walkToEconomySeller(true) then return false end
    if not sellFishingCategoryAtSeller() then
        warn("[EconomyRoute] Seller did not accept Fishing category sale")
        return false
    end
    print("[EconomyRoute] Sale complete; returning to vehicle...")
    if not reboardEconomyVehicle(nil, true) then
        warn("[EconomyRoute] Could not reboard vehicle after sale")
        return false
    end
    return playEconomyRoute(true, true)
end

local function getVendingPromptPart(prompt)
    local parent = prompt and prompt.Parent
    if parent and parent:IsA("Attachment") then
        return parent, parent.WorldPosition
    end
    local part = parent and (parent:IsA("BasePart") and parent
        or parent:FindFirstChildWhichIsA("BasePart", true))
    return part, part and part.Position or nil
end

local selectedVendingPrompt = nil
local selectedVendingOwner = nil
local selectedVendingPromptPosition = nil

local function saveVendingStandPosition()
    if not rootPart or not rootPart.Parent or humanoid.SeatPart then
        warn("[Vending] Stand on foot at the desired purchase position before pressing F3")
        return false
    end
    VENDING_STAND_POSITION = rootPart.Position
    selectedVendingPrompt = nil
    selectedVendingOwner = nil
    selectedVendingPromptPosition = nil
    if type(writefile) == "function" then
        local ok, err = pcall(function()
            writefile(VENDING_STAND_FILE, HttpService:JSONEncode({
                x = VENDING_STAND_POSITION.X,
                y = VENDING_STAND_POSITION.Y,
                z = VENDING_STAND_POSITION.Z,
            }))
        end)
        if not ok then
            warn("[Vending] Could not save stand position to file:", tostring(err))
        end
    end
    print(string.format("[Vending] Saved purchase stand position: %.2f, %.2f, %.2f",
        VENDING_STAND_POSITION.X, VENDING_STAND_POSITION.Y, VENDING_STAND_POSITION.Z))
    return true
end

local function loadVendingStandPosition()
    if type(isfile) ~= "function" or type(readfile) ~= "function" then return end
    local ok, data = pcall(function()
        if not isfile(VENDING_STAND_FILE) then return nil end
        return HttpService:JSONDecode(readfile(VENDING_STAND_FILE))
    end)
    if ok and type(data) == "table"
        and type(data.x) == "number" and type(data.y) == "number" and type(data.z) == "number" then
        VENDING_STAND_POSITION = Vector3.new(data.x, data.y, data.z)
        print(string.format("[Vending] Loaded purchase stand position: %.2f, %.2f, %.2f",
            data.x, data.y, data.z))
    end
end

local function findClosestVendingPrompt(referencePosition)
    local config = require(Shared:WaitForChild("VendingConfig"))
    local modelName = tostring(config.ModelName or "SaimaiVendingMachine")
    referencePosition = referencePosition or rootPart.Position
    local bestPrompt, bestPart, bestPosition, bestOwner = nil, nil, nil, nil
    local bestDistance = math.huge

    for _, obj in ipairs(workspace:GetDescendants()) do
        if obj:IsA("ProximityPrompt") then
            local ancestor = obj.Parent
            local owner = nil
            while ancestor and ancestor ~= workspace do
                if ancestor.Name == modelName and (ancestor:IsA("Model") or ancestor:IsA("BasePart")) then
                    owner = ancestor
                    break
                end
                ancestor = ancestor.Parent
            end

            if owner then
                local part, position = getVendingPromptPart(obj)
                if position then
                    local distance = (position - referencePosition).Magnitude
                    if distance < bestDistance then
                        bestPrompt, bestPart, bestPosition, bestOwner = obj, part, position, owner
                        bestDistance = distance
                    end
                end
            end
        end
    end

    if not bestPrompt then
        warn("[Vending] No vending prompt found in the workspace for:", modelName)
        return nil
    end
    print(string.format("[Vending] Closest prompt to player: %s (owner %s, %.2f studs)",
        bestPrompt:GetFullName(), bestOwner:GetFullName(), bestDistance))
    return bestPrompt, bestPart, bestPosition, bestOwner
end

local function walkToVendingMachine(manualTest)
    if not VENDING_STAND_POSITION then
        warn("[Vending] No saved stand position. Stand at the desired purchase spot and press F3")
        return false
    end
    local bestPrompt, _, promptPosition, owner = findClosestVendingPrompt(VENDING_STAND_POSITION)
    if not promptPosition then
        return false
    end
    selectedVendingPrompt = bestPrompt
    selectedVendingOwner = owner
    selectedVendingPromptPosition = promptPosition

    local machinePosition = owner:IsA("Model") and owner:GetPivot().Position or owner.Position
    local oldAllowInventory = allowNavigationDuringInventory
    allowNavigationDuringInventory = true
    print(string.format("[Vending] Walking to saved stand position for selected machine %s; prompt at %s...",
        tostring(machinePosition), tostring(promptPosition)))
    local reached = waitWalkToGoal(VENDING_STAND_POSITION, 0.65, 45, nil, manualTest == true)
    allowNavigationDuringInventory = oldAllowInventory
    if not reached then
        warn("[Vending] Could not reach stand point beside the selected vending prompt")
        return false
    end
    task.wait(0.25)
    local promptDistance = (rootPart.Position - promptPosition).Magnitude
    local activationRange = tonumber(bestPrompt.MaxActivationDistance) or 2
    if promptDistance > activationRange then
        warn(string.format("[Vending] Saved stand spot is %.2f studs from prompt (limit %.2f); skipping checkout",
            promptDistance, activationRange))
        return false
    end
    local machineDistance = (rootPart.Position - machinePosition).Magnitude
    print(string.format("[Vending] At selected machine; player-to-prompt %.2f studs, player-to-machine %.2f studs",
        promptDistance, machineDistance))
    return true
end

loadVendingStandPosition()

local vendingOpenState = nil
local vendingOpenConnection = nil

local function ensureVendingOpenListener()
    if vendingOpenConnection then return true end

    local folder = ReplicatedStorage:FindFirstChild("SaimaiVending")
    local openEvent = folder and folder:FindFirstChild("Open")
    if not openEvent or not openEvent:IsA("RemoteEvent") then
        warn("[Vending] SaimaiVending.Open RemoteEvent not found")
        return false
    end

    vendingOpenConnection = openEvent.OnClientEvent:Connect(function(state)
        if type(state) == "table" then
            vendingOpenState = state
            startup.money(state)
        end
    end)
    return true
end

local function getVendingPrompt()
    local bestPrompt = selectedVendingPrompt
    local promptPosition = selectedVendingPromptPosition
    local owner = selectedVendingOwner
    if not (bestPrompt and bestPrompt.Parent and owner and owner.Parent and promptPosition) then
        bestPrompt, _, promptPosition, owner = findClosestVendingPrompt(
            VENDING_STAND_POSITION or rootPart.Position)
        selectedVendingPrompt = bestPrompt
        selectedVendingOwner = owner
        selectedVendingPromptPosition = promptPosition
    end
    if not bestPrompt or not promptPosition then return nil end
    local bestPromptDistance = (promptPosition - rootPart.Position).Magnitude
    local machinePosition = owner:IsA("Model") and owner:GetPivot().Position or owner.Position
    local machineDistance = (machinePosition - rootPart.Position).Magnitude
    print(string.format("[Vending] Checkout range check: prompt %.2f studs, machine %.2f studs",
        bestPromptDistance, machineDistance))

    if not bestPrompt then
        warn("[Vending] No ProximityPrompt found inside selected machine")
        return nil
    end
    if bestPromptDistance > bestPrompt.MaxActivationDistance then
        warn(string.format(
            "[Vending] Too far from vending prompt (%.1f / %.1f studs); walk closer",
            bestPromptDistance,
            bestPrompt.MaxActivationDistance
        ))
        return nil
    end

    print(string.format("[Vending] Selected anchored prompt: %s (player distance %.2f studs)",
        bestPrompt:GetFullName(), bestPromptDistance))
    return bestPrompt
end

local function openVendingClientForReceipt()
    if death.paused() or vehicleProtectionRequested or not automationEnabled then return false end
    if not ensureVendingOpenListener() then return false end

    vendingOpenState = nil
    local prompt = getVendingPrompt()
    if not prompt then return false end

    print("[Vending] Activating the actual SAIMAI vending-machine prompt...")
    local fired = false
    if typeof(fireproximityprompt) == "function" then
        fired = pcall(function()
            fireproximityprompt(prompt)
        end)
    else
        local oldHold = prompt.HoldDuration
        local ok = pcall(function()
            prompt.HoldDuration = 0
            prompt:InputHoldBegin()
            task.wait(0.15)
            prompt:InputHoldEnd()
            prompt.HoldDuration = oldHold
        end)
        fired = ok
    end

    if not fired then
        warn("[Vending] Could not activate the vending-machine prompt")
        return false
    end

    local deadline = os.clock() + 7
    while os.clock() < deadline do
        if death.paused() or vehicleProtectionRequested or not automationEnabled then return false end
        local state = vendingOpenState
        if type(state) == "table"
            and type(state.receipt) == "string" and state.receipt ~= ""
            and type(state.cash) == "number" and type(state.bank) == "number" then
            print("[Vending] Received fresh server receipt and account balances")
            return true
        end
        task.wait(0.1)
    end

    warn("[Vending] No valid Open event/receipt received. Check that the prompt opened the SAIMAI shop.")
    return false
end

local function closeVendingClientUI()
    local playerGui = player:FindFirstChildOfClass("PlayerGui")
    local gui = playerGui and playerGui:FindFirstChild("SaimaiVendingGui")
    if not gui or not gui.Enabled then return true end

    -- VendingClient's EscCloseBtn invokes its own close handler and clears
    -- SaimaiVendingOpen, so use the game's UI action instead of only hiding it.
    local closeButton = gui:FindFirstChild("EscCloseBtn", true)
    if closeButton and closeButton:IsA("GuiButton") then
        local ok, err = pcall(function()
            firesignal(closeButton.Activated)
        end)
        if not ok then
            warn("[Vending] Could not activate the vending UI close button:", tostring(err))
            return false
        end
    else
        warn("[Vending] Vending UI close button was not found")
        return false
    end

    local deadline = os.clock() + 2
    while os.clock() < deadline do
        if not gui.Parent or not gui.Enabled
            or player:GetAttribute("SaimaiVendingOpen") ~= true then
            print("[Vending] Shop UI closed after purchase")
            return true
        end
        task.wait(0.05)
    end
    warn("[Vending] Shop UI did not confirm closing")
    return false
end

local function getCokeItemDefinition()
    if type(RPItems.getSkinItem) ~= "function" then return nil end
    local ok, item = pcall(function()
        return RPItems.getSkinItem("Coke")
    end)
    return ok and type(item) == "table" and item or nil
end

local function readCokeCount(fallbackCounts)
    local item = getCokeItemDefinition()
    if item then
        if type(RPItems.getItemCountFromPlayer) == "function" then
            local ok, count = pcall(function()
                return RPItems.getItemCountFromPlayer(player, item.id)
            end)
            if ok and tonumber(count) ~= nil then
                return math.max(0, math.floor(tonumber(count)))
            end
        end
        if type(RPItems.itemAttrName) == "function" then
            local ok, attrName = pcall(function()
                return RPItems.itemAttrName(item.id)
            end)
            local count = ok and attrName and player:GetAttribute(attrName) or nil
            if tonumber(count) ~= nil then
                return math.max(0, math.floor(tonumber(count)))
            end
        end
    end
    local fallback = type(fallbackCounts) == "table" and fallbackCounts.Coke or nil
    return tonumber(fallback) and math.max(0, math.floor(tonumber(fallback))) or nil
end

local cokePurchaseBlockedUntil = 0
local BALT_INVENTORY_LIMIT = 99
local function buyBaltAtVendingMachine()
    local BALT_PRICE = 20
    local COKE_TARGET_QTY = 6
    local COKE_PRICE = 100
    local config = require(Shared:WaitForChild("VendingConfig"))
    local MAX_PER_REQUEST = math.max(1, math.floor(tonumber(config.MaxQuantity) or 99))
    local cokeCarryLimit = 20
    for _, itemConfig in ipairs(config.Items or {}) do
        if itemConfig.id == "Coke" then
            COKE_PRICE = math.max(1, math.floor(tonumber(itemConfig.price) or COKE_PRICE))
            cokeCarryLimit = math.max(0, math.floor(tonumber(itemConfig.max) or cokeCarryLimit))
            break
        end
    end

    local folder = ReplicatedStorage:FindFirstChild("SaimaiVending")
    local request = folder and folder:FindFirstChild("Request")
    if not request or not request:IsA("RemoteFunction") then
        warn("[Vending] SaimaiVending.Request RemoteFunction not found")
        return false
    end

    -- Each visit must request a new receipt from the nearest prompt. A prior
    -- checkout response can contain a receipt and position that are stale by
    -- the time the next Economy trip arrives at a vending machine.
    vendingOpenState = nil
    if not openVendingClientForReceipt() then
        warn("[Vending] Could not obtain a fresh receipt for this visit")
        return false
    end

    -- Target 99 Balt so one checkout can fill an empty inventory.
    -- The server cart limit is also 99; smaller remaining amounts are calculated automatically.
    for purchaseIndex = 1, 3 do
        if death.paused() or vehicleProtectionRequested or not automationEnabled then return false end
        local currentBalt = readBaltCount()
        if currentBalt == nil then
            warn("[Vending] Cannot read PlayerData.Balt; purchase cancelled")
            return false
        end
        if currentBalt >= BALT_INVENTORY_LIMIT then
            closeVendingClientUI()
            return true
        end
        local cachedState = vendingOpenState
        local hasFreshCheckoutState = type(cachedState) == "table"
            and type(cachedState.receipt) == "string" and cachedState.receipt ~= ""
            and type(cachedState.cash) == "number" and type(cachedState.bank) == "number"
        if not hasFreshCheckoutState then
            if not openVendingClientForReceipt() then
                return false
            end
        end

        local state = vendingOpenState
        -- The Open receipt carries the server's authoritative vending point.
        -- The prompt attachment can be close while this point is still outside
        -- the server's configured 14-stud purchase range.
        local serverVendingPosition = state and state.pos
        if typeof(serverVendingPosition) == "Vector3" then
            local allowedRange = tonumber(config.Range) or 14
            local currentDistance = (rootPart.Position - serverVendingPosition).Magnitude
            print(string.format("[Vending] Saved stand spot is %.2f studs from server vending position (range %.1f)",
                currentDistance, allowedRange))
            if currentDistance > allowedRange then
                warn(string.format(
                    "[Vending] Saved stand spot is outside the server purchase range (%.2f / %.2f studs); purchase skipped without moving closer",
                    currentDistance,
                    allowedRange
                ))
                return false
            end
        else
            warn("[Vending] Open receipt has no server position; purchase range cannot be verified")
            return false
        end

        local cash = math.max(0, tonumber(state.cash) or 0)
        local bank = math.max(0, tonumber(state.bank) or 0)
        local receipt = state.receipt
        local remaining = BALT_INVENTORY_LIMIT - currentBalt
        local maxQty = math.min(remaining, MAX_PER_REQUEST)

        -- Add six Coke to the first Balt cart, unless the carried stack has
        -- less than six free spaces. Follow-up Balt batches never rebuy Coke.
        local currentCoke = readCokeCount(state.counts)
        local cokeQty = 0
        if purchaseIndex == 1 and not trip.cokePurchased then
            if currentCoke == nil then
                warn("[Vending] Coke count unavailable, buying Balt only")
            else
                cokeQty = math.min(COKE_TARGET_QTY, math.max(0, cokeCarryLimit - currentCoke))
            end
        end

        -- Reserve enough for every remaining Balt batch before adding Coke.
        local account = "bank"
        local affordableCoke = math.min(cokeQty, math.floor(math.max(0, bank - remaining * BALT_PRICE) / COKE_PRICE))
        local qty = math.min(maxQty, math.floor(bank / BALT_PRICE))

        if qty <= 0 then
            warn(string.format(
                "[Vending] Not enough bank balance for the cart. Balt costs %d and Coke costs %d; bank=%d (cash=%d is intentionally unused)",
                BALT_PRICE,
                COKE_PRICE,
                bank,
                cash
            ))
            return false
        end

        local cart = {}
        if qty > 0 then table.insert(cart, { id = "Balt", qty = qty }) end
        if affordableCoke > 0 then table.insert(cart, { id = "Coke", qty = affordableCoke }) end
        if affordableCoke < cokeQty then
            warn(string.format("[Vending] Bank balance only covers Coke x%d of requested x%d", affordableCoke, cokeQty))
        end
        print(string.format("[Vending] Checkout %d: Balt x%d + Coke x%d for %d using %s (cash=%d, bank=%d)",
            purchaseIndex, qty, affordableCoke, qty * BALT_PRICE + affordableCoke * COKE_PRICE,
            account, cash, bank))

        if affordableCoke > 0 then
            local drinkWaitDeadline = os.clock() + 5
            while cokeUseBusy and os.clock() < drinkWaitDeadline do
                if death.paused() or vehicleProtectionRequested or not automationEnabled then return false end
                task.wait(0.1)
            end
            if cokeUseBusy then
                warn("[Vending] Coke use is still in progress; delaying checkout to avoid a stock race")
                return false
            end
            -- Prevent the hunger watcher from consuming a newly delivered
            -- Coke while this checkout is still being verified.
            cokePurchaseBlockedUntil = os.clock() + 10
        end
        if death.paused() or vehicleProtectionRequested or not automationEnabled then return false end
        if readBaltCount() ~= currentBalt then
            warn("[Vending] Inventory changed during checkout preparation, rechecking before purchase")
            return false
        end
        local ok, result = pcall(function()
            return trip.invoke(request,
                "buy",
                cart,
                account,
                receipt
            )
        end)

        if not ok then
            warn("[Vending] Purchase remote failed:", tostring(result))
            return false
        end
        if type(result) ~= "table" then
            warn("[Vending] Server returned an unexpected purchase response")
            return false
        end
        if result.ok ~= true then
            warn("[Vending] Purchase rejected:", tostring(result.msg or "server did not confirm purchase"))
            return false
        end
        if affordableCoke > 0 then trip.cokePurchased = true end

        -- VendingClient.applyState(result) replaces its receipt/balances from
        -- the checkout response. Preserve those fresh values for the next cart.
        local updatedState = type(vendingOpenState) == "table" and vendingOpenState or {}
        for _, key in ipairs({ "cash", "bank", "receipt", "counts", "pos" }) do
            if result[key] ~= nil then
                updatedState[key] = result[key]
            end
        end
        if type(result.receipt) ~= "string" or result.receipt == "" then
            updatedState.receipt = nil -- next pass must request a fresh Open event
        end
        vendingOpenState = updatedState
        startup.money(result)

        task.wait(0.8)
        local after = readBaltCount()
        if qty > 0 and (after == nil or after < currentBalt + qty) then
            warn("[Vending] Server accepted checkout but PlayerData.Balt did not increase; stopping to avoid duplicate charge")
            return false
        end

        if qty > 0 then
            print(string.format("[Vending] Balt purchase verified: %d -> %d", currentBalt, after))
        end
        if affordableCoke > 0 then
            local cokeTarget = currentCoke + affordableCoke
            local afterCoke = nil
            local cokeVerifyDeadline = os.clock() + 4
            repeat
                local responseCount = type(updatedState.counts) == "table"
                    and tonumber(updatedState.counts.Coke) or nil
                local liveCount = readCokeCount()
                if responseCount and responseCount >= cokeTarget then
                    afterCoke = responseCount
                elseif liveCount and liveCount >= cokeTarget then
                    afterCoke = liveCount
                else
                    task.wait(0.2)
                end
            until afterCoke ~= nil or os.clock() >= cokeVerifyDeadline or vehicleProtectionRequested

            if afterCoke == nil then
                warn("[Vending] Checkout returned but Coke inventory did not verify; stopping to avoid duplicate charge")
                return false
            end
            cokePurchaseBlockedUntil = os.clock() + 1.5
            print(string.format("[Vending] Coke purchase verified: %d -> %d", currentCoke, afterCoke))
        end
        if after ~= nil and after >= BALT_INVENTORY_LIMIT then
            closeVendingClientUI()
            return true
        end

        -- If inventory is still below 99, the next pass buys the remaining amount.
        -- A fresh receipt is required if the checkout response did not provide one.
        if type(vendingOpenState) ~= "table" then
            task.wait(0.35)
        end
    end

    local finalBalt = readBaltCount()
    return finalBalt ~= nil and finalBalt >= BALT_INVENTORY_LIMIT
end

local cokeUseRetryAt = 0
local function tryDrinkCokeForHunger()
    if vehicleProtectionRequested then return end
    local hungerAttribute = HungerConfig.Attr or "SaimaiHunger"
    local hunger = tonumber(player:GetAttribute(hungerAttribute))
    if hunger == nil or hunger >= 30 or os.clock() < cokeUseRetryAt
        or os.clock() < cokePurchaseBlockedUntil or cokeUseBusy then
        return
    end

    local item = getCokeItemDefinition()
    if not item or type(RPItems.getItemCountFromPlayer) ~= "function" then
        warn("[Hunger] Coke item definition/count helper unavailable; cannot auto-drink")
        cokeUseRetryAt = os.clock() + 30
        return
    end
    local okCount, count = pcall(function()
        return RPItems.getItemCountFromPlayer(player, item.id)
    end)
    count = okCount and math.max(0, math.floor(tonumber(count) or 0)) or 0
    if count <= 0 then
        return
    end

    local liveCharacter = player.Character
    if not liveCharacter or liveCharacter:GetAttribute("SaimaiRagdoll") == true
        or player:GetAttribute("SaimaiCuffed") == true
        or player:GetAttribute("SaimaiBusy") == true
        or fishBusy
        or (tonumber(liveCharacter:GetAttribute("SM_B_EatEnd")) or 0) > workspace:GetServerTimeNow() then
        return
    end

    local rainbowRemotes = ReplicatedStorage:FindFirstChild("RainbowRemotes")
    local useItem = rainbowRemotes and rainbowRemotes:FindFirstChild("UseSkinItem")
    if not useItem or not useItem:IsA("RemoteFunction") then
        warn("[Hunger] RainbowRemotes.UseSkinItem is unavailable; cannot auto-drink Coke")
        cokeUseRetryAt = os.clock() + 30
        return
    end

    if death.paused() or vehicleProtectionRequested or not automationEnabled
        or fishBusy or drinking() or os.clock() < cokePurchaseBlockedUntil then return end
    cokeUseBusy = true
    cokeUseRetryAt = os.clock() + 8
    local beforeHunger = hunger
    local invokeOk, result = pcall(function()
        return useItem:InvokeServer(item.id)
    end)
    if not invokeOk or type(result) ~= "table" or result.ok ~= true then
        cokeUseBusy = false
        warn("[Hunger] Coke use was rejected:", tostring(type(result) == "table" and result.msg or result))
        return
    end

    -- Item acceptance can precede both the eating animation and the hunger update.
    -- Wait for a quiet interval before handing casting back to the manager.
    local readyAt = os.clock() + 0.6
    local busyDeadline = os.clock() + 8
    local afterHunger = tonumber(player:GetAttribute(hungerAttribute))
    local hungerVerifyDeadline = os.clock() + 3
    while player.Character == liveCharacter and automationEnabled and not death.paused() do
        local now = os.clock()
        local eatEnd = tonumber(liveCharacter:GetAttribute("SM_B_EatEnd")) or 0
        -- SaimaiBusy also covers unrelated actions. Only the actual eating
        -- deadline can extend this pause indefinitely.
        if eatEnd > workspace:GetServerTimeNow()
            or (now < busyDeadline and player:GetAttribute("SaimaiBusy") == true) then
            readyAt = now + 0.25
        end
        afterHunger = tonumber(player:GetAttribute(hungerAttribute))
        if now >= readyAt and ((afterHunger and afterHunger > beforeHunger) or now >= hungerVerifyDeadline) then
            break
        end
        task.wait(0.1)
    end
    cokeUseBusy = false
    if player.Character ~= liveCharacter or not automationEnabled or death.paused() then return end
    if afterHunger and afterHunger > beforeHunger then
        print(string.format("[Hunger] Drank Coke at %.1f; hunger is now %.1f%%", beforeHunger, afterHunger))
    else
        warn("[Hunger] Coke use returned success, but hunger did not increase; will check again later")
    end
end

task.spawn(function()
    while player.Parent do
        if automationEnabled and startup.arrived and not death.paused() then
            local ok, err = pcall(tryDrinkCokeForHunger)
            if not ok then
                cokeUseBusy = false
                cokeUseRetryAt = os.clock() + 8
                warn("[Hunger] Coke monitor error:", tostring(err))
            end
        end
        task.wait(2)
    end
end)

-- Only use the model name alone when the cabinet and UI agree it is unique.
function garage.spawnRow(scrolling, model, slot, unique)
    local candidate, count = nil, 0
    for _, row in ipairs(scrolling:GetChildren()) do
        if row.Name == model then
            candidate, count = row, count + 1
            for _, value in pairs(row:GetAttributes()) do
                if slot and value == slot then return row end
            end
        end
    end
    if unique and count == 1 then return candidate end
end

function garage.approachPrompt(impound)
    if impound then
        if not garage.walk(garage.poundPoint, 2) then return end
        local folder = workspace:FindFirstChild("Vehicle_Spawners")
        local zone = folder and folder:FindFirstChild("Impound5")
        local part = zone and zone:FindFirstChild("InteractionPart")
        local anchor = part and part:FindFirstChild("PromptAnchor")
        local prompt = anchor and anchor:FindFirstChild("VehicleImpoundPrompt")
        local position = anchor and (anchor:IsA("Attachment") and anchor.WorldPosition
            or anchor:IsA("BasePart") and anchor.Position)
        if position and prompt and prompt:IsA("ProximityPrompt")
            and (position - rootPart.Position).Magnitude <= prompt.MaxActivationDistance then
            return prompt
        end
        warn("[Recovery] Impound5 prompt unavailable or outside interaction range")
        return
    end
    local spawners = workspace:WaitForChild("Vehicle_Spawners", 10)
    local spawner = spawners and spawners:WaitForChild("Spawner4", 10)
    local meshPart = spawner and spawner:WaitForChild("MeshPart", 10)
    local spawnPrompt = meshPart and meshPart:WaitForChild("VehicleSpawnerPrompt", 10)

    if not (spawner and meshPart and spawnPrompt and spawnPrompt:IsA("ProximityPrompt")) then
        warn("[GarageSpawn] Spawner4 MeshPart prompt was not found; stopping startup")
        return
    end

    -- Stop in front of the exact MeshPart that owns the vehicle-spawner prompt.
    local towardPlayer = Vector3.new(rootPart.Position.X - meshPart.Position.X, 0,
        rootPart.Position.Z - meshPart.Position.Z)
    towardPlayer = towardPlayer.Magnitude > 0.1 and towardPlayer.Unit or Vector3.new(0, 0, 1)
    local standPoint = meshPart.Position + towardPlayer * 3.5
    local groundRayParams = RaycastParams.new()
    groundRayParams.FilterType = Enum.RaycastFilterType.Exclude
    groundRayParams.FilterDescendantsInstances = { character, spawners }
    local groundHit = workspace:Raycast(standPoint + Vector3.new(0, 8, 0), Vector3.new(0, -30, 0), groundRayParams)
    if groundHit then standPoint = Vector3.new(standPoint.X, groundHit.Position.Y, standPoint.Z) end
    if not garage.walk(standPoint, 2) or findPlayerVehicle() then return end
    if (rootPart.Position - meshPart.Position).Magnitude > spawnPrompt.MaxActivationDistance then return end
    return spawnPrompt
end

function garage.spawn()
    local stage = trip.stage
    local impound, picco = stage == "reclaim", stage == "piccoSpawn"
    local model, slot, unique = garage.farmModel or garage.model, garage.slot, garage.unique
    if picco then
        model, slot, unique = garage.picco, garage.piccoSlot, true
    elseif impound then
        model, slot, unique = garage.model, GT3_SLOT_OVERRIDE, GT3_SLOT_OVERRIDE == nil
    elseif not VENDING_STAND_POSITION and (readBaltCount() or 0) < BALT_INVENTORY_LIMIT then
        warn("[Garage] Save the vending stand spot with F3 before departure")
        return
    elseif not garage.slot or not garage.stored then
        return
    end
    if findPlayerVehicle() then return end
    local spawnPrompt = garage.approachPrompt(impound)
    if not spawnPrompt or not garage.ready() or trip.stage ~= stage or findPlayerVehicle() then return end
    local guiName = impound and "Vehicle Impound" or "Vehicle Spawner"
    print("[GarageSpawn] Opening", guiName, model)
    if typeof(fireproximityprompt) == "function" then
        pcall(function() fireproximityprompt(spawnPrompt) end)
    else
        spawnPrompt:InputHoldBegin()
        task.wait(spawnPrompt.HoldDuration)
        spawnPrompt:InputHoldEnd()
    end

    local playerGui = player:WaitForChild("PlayerGui")
    local spawnerGui = playerGui:WaitForChild(guiName, 10)
    if not spawnerGui then
        warn("[GarageSpawn] UI did not open", guiName)
        return
    end
    local guiDeadline = os.clock() + 5
    while not spawnerGui.Enabled and os.clock() < guiDeadline do task.wait(0.1) end

    if not spawnerGui.Enabled then return end
    local background = spawnerGui:WaitForChild("Background", 5)
    local scrolling = background and background:WaitForChild("Scrolling", 5)
    if not scrolling or not scrolling:WaitForChild(model, 10) then
        warn("[GarageSpawn] Vehicle missing from list", guiName, model)
        return
    end
    local carRow = garage.spawnRow(scrolling, model, slot, unique)
    if not carRow then
        warn("[GarageSpawn] Cannot verify slot for", model)
        return
    end
    local selectHit = carRow and carRow:WaitForChild("SelectHit", 5)
    local spawnAction = spawnerGui:FindFirstChild("SpawnActionBtn", true)
    if not (selectHit and selectHit:IsA("GuiButton") and spawnAction and spawnAction:IsA("GuiButton")) then
        warn(string.format("[GarageSpawn] UI buttons unavailable (row=%s, select=%s, spawn=%s)",
            tostring(carRow ~= nil), tostring(selectHit ~= nil), tostring(spawnAction ~= nil)))
        return
    end

    local function clickGuiButton(button)
        if typeof(firesignal) == "function" then
            local ok = pcall(function() firesignal(button.Activated) end)
            if ok then return true end
        end

        local ok = pcall(function()
            local input = game:GetService("VirtualInputManager")
            local x = button.AbsolutePosition.X + button.AbsoluteSize.X * 0.5
            local y = button.AbsolutePosition.Y + button.AbsoluteSize.Y * 0.5
            input:SendMouseButtonEvent(x, y, 0, true, game, 0)
            task.wait(0.05)
            input:SendMouseButtonEvent(x, y, 0, false, game, 0)
        end)
        return ok
    end

    if trip.stage ~= stage or not garage.ready() or not spawnerGui.Enabled or not selectHit.Visible or not clickGuiButton(selectHit) then
        warn("[GarageSpawn] Could not select", model)
        return
    end
    task.wait(0.25)
    local function actionReady()
        if not spawnAction.Visible or not spawnAction.Interactable or not spawnAction.Active then return false end
        if not impound then return true end
        -- A failed selection must never reclaim a different vehicle by default.
        local multiple = false
        for _, row in ipairs(scrolling:GetChildren()) do
            if row ~= carRow and row:FindFirstChild("SelectHit") then multiple = true break end
        end
        if multiple then
            local hero = background:FindFirstChild("HeroStage")
            local confirmed = false
            for _, obj in ipairs(hero and hero:GetDescendants() or {}) do
                if obj:IsA("TextLabel") and obj.Visible and obj.Text == model then confirmed = true break end
            end
            if not confirmed then return false end
        end
        local label = spawnAction:FindFirstChild("Label")
        local fee = label and label:IsA("TextLabel") and label.Text:gsub(",", ""):match("฿%s*(%d+)%s*$")
        return tonumber(fee) == 1000
    end
    local deadline = os.clock() + 6
    while not actionReady() and os.clock() < deadline and garage.ready() do task.wait(0.1) end
    if not actionReady() then
        warn("[GarageSpawn] Action still loading or unexpected reclaim fee, skipping", model)
        return
    end
    if not garage.ready() or trip.stage ~= stage or findPlayerVehicle() or not spawnerGui.Enabled
        or garage.spawnRow(scrolling, model, slot, unique) ~= carRow then return end
    if stage == "idle" and startup.nearRestart(startup.schedule.blockDeparture) then return end
    if impound then garage.reclaimPending = true end
    if impound then trip.stage = "awaitReclaim"
    elseif picco then trip.stage = "awaitPicco" end
    if not clickGuiButton(spawnAction) then
        warn("[GarageSpawn] Button activation unconfirmed", model)
        return
    end
    print("[GarageSpawn] Requested", model, guiName)

    local spawnDeadline = os.clock() + 20
    while os.clock() < spawnDeadline do
        vehicle = findPlayerVehicle()
        if vehicle then break end
        task.wait(0.2)
    end
    if not vehicle then
        warn(impound and "[Recovery] Reclaim unconfirmed, waiting without another charge" or "[GarageSpawn] Spawn timed out")
        return
    end
    if trip.stage ~= (impound and "awaitReclaim" or picco and "awaitPicco" or stage) then return end
    print("[GarageSpawn] Vehicle appeared:", vehicle:GetFullName())
    local closeButton = spawnerGui:FindFirstChild("EscCloseBtn", true)
    if closeButton and typeof(firesignal) == "function" then
        pcall(function() firesignal(closeButton.Activated) end)
    end
    refreshVehicleTarget(true)
    garage.live = vehicle
    garage.stored = false
    vehicleLockState = nil
    if impound then garage.reclaimPending = false end
    trip.stage = impound and "fromPound" or picco and "toPound" or "outbound"
    noBaitTripRequested = trip.stage == "outbound"
    if not humanoid.SeatPart then task.wait(1) end
    return true
end


function garage.storeCar()
    local stage = trip.stage
    local car = findPlayerVehicle()
    if not car and (stage == "piccoStore" or stage == "gt3Store") then
        warn("[Recovery] Vehicle disappeared before storage could be confirmed")
        return false
    end
    if not car then
        if not onFoot.ready() then return false end
        if not garage.cabinet() then return false end
        garage.live = nil
        vehicleLockState = nil
        trip.stage = "idle"
        noBaitTripRetryAt = 0
        print("[Garage] Confirmed in storage:", garage.farmModel)
        return true
    end
    if garage.live ~= car then
        -- Player-owned models share a name. Verify the selected slot.
        local matches = false
        for _, value in pairs(car:GetAttributes()) do
            if value == garage.slot then matches = true end
        end
        if not matches then
            warn("[Garage] Active vehicle slot unknown. Store the vehicle manually once")
            return false
        end
        garage.live = car
    end
    garage.stored = false
    if not humanoid.SeatPart then
        if not ensureVehicleLockState(false, "store at garage") or not reboardEconomyVehicle() then return false end
    end
    if not garage.ready() or not humanoid.SeatPart or not humanoid.SeatPart:IsDescendantOf(car) then return false end
    local zone = garage.storeZone()
    if not zone then
        warn("[Garage] Drive into the storage zone until the E hint appears")
        return false
    end
    local remote = ReplicatedStorage:FindFirstChild("VehicleGarageAction")
    if not remote then return false end
    remote:FireServer("store", zone)
    local deadline = os.clock() + 8
    while car.Parent and os.clock() < deadline and trip.stage == stage do task.wait(0.15) end
    if car.Parent or trip.stage ~= stage then return false end
    garage.live = nil
    vehicleLockState = nil
    trip.stage = stage == "piccoStore" and "reclaim" or "idle"
    garage.missingCheck = nil
    return onFoot.waitForExit()
end

function garage.isRecovery()
    local stage = trip.stage
    return stage == "piccoSpawn" or stage == "awaitPicco" or stage == "toPound" or stage == "piccoStore"
        or stage == "reclaim" or stage == "awaitReclaim" or stage == "fromPound" or stage == "gt3Store"
end

function garage.recover()
    local stage = trip.stage
    if stage == "piccoSpawn" or stage == "reclaim" then
        if not onFoot.ready() then return false end
        return garage.spawn()
    end
    if stage == "awaitReclaim" or stage == "awaitPicco" then
        local car = findPlayerVehicle()
        if not car then
            if stage == "awaitPicco" then trip.stage = "piccoSpawn" end
            return false
        end
        garage.live, vehicleLockState = car, nil
        refreshVehicleTarget(true)
        if stage == "awaitReclaim" then garage.reclaimPending = false end
        trip.stage = stage == "awaitPicco" and "toPound" or "fromPound"
        return true
    end
    if stage == "piccoStore" or stage == "gt3Store" then return garage.storeCar() end
    local car = findPlayerVehicle()
    if not car or garage.live ~= car then
        warn("[Recovery] Expected vehicle missing, holding route", stage)
        return false
    end
    if not humanoid.SeatPart then
        if not ensureVehicleLockState(false, "recovery boarding") or not reboardEconomyVehicle() then return false end
    end
    if not garage.ready() or trip.stage ~= stage or not humanoid.SeatPart
        or not humanoid.SeatPart:IsA("VehicleSeat") then return false end
    return playEconomyRoute(false, false, stage)
end

function garage.manage(balt)
    if os.clock() < garage.retryAt then return end
    local ok, done = pcall(function()
        if garage.isRecovery() then return garage.recover() end
        if findPlayerVehicle() or not garage.stored then return garage.storeCar() end
        if (balt == 0 or sellAfterTrunkFailures) and economyRouteSaved
            and not startup.nearRestart(startup.schedule.blockDeparture) then return garage.spawn() end
        return true
    end)
    if not ok then warn("[Garage] Recovery paused", tostring(done)) end
    if not done or not ok then garage.retryAt = os.clock() + (vehicleProtectionRequested and 0 or 8) end
end

local function runEconomySellTrip()
    local epoch = protection.epoch
    if death.paused() or vehicleProtectionRequested or sellTripRunning or os.clock() < sellTripRetryAt then return false end

    local baltAtStart = readBaltCount()
    if baltAtStart == nil then
        warn("[SellTrip] Cannot read Balt; refusing to start a sale")
        return false
    end
    if baltAtStart ~= 0 and not sellAfterTrunkFailures then
        warn(string.format("[SellTrip] Waiting: NPC selling is locked until Balt is 0 (currently %d)", baltAtStart))
        return false
    end

    if not economyRouteSaved or #ECONOMY_ROUTE < 3 then
        warn("[SellTrip] No Economy route saved. Record both routes with F6/F7 and F10/F4.")
        return false
    end

    if trip.stage == "outbound" and not ensureVehicleLockState(false, "starting Economy sell trip") then
        warn("[SellTrip] Vehicle unlock was not confirmed; cancelling trip before boarding/driving")
        return false
    end

    sellTripRunning = true
    stopFishing(sellAfterTrunkFailures and "cabinet deposit retries; sell trip" or "Balt is 0; sell trip")
    stopNavLoop()
    local success = false
    local saleCount = 0

    local function tripBody()
        if not refreshVehicleTarget() then error("vehicle/door target unavailable") end
        if trip.stage == "outbound" then
            if not reboardEconomyVehicle() then error("could not board vehicle") end
            if vehicleProtectionRequested then error("protection before departure") end
            if not playOutboundFromCurrentPosition() then error("outbound drive paused") end
            trip.stage = "selling"
        end
        if startup.nearRestart(startup.schedule.returnCar) then return end
        if death.paused() or vehicleProtectionRequested or not automationEnabled then error("selling paused") end
        if not secureEconomyStop() then error("Economy exit or door lock not confirmed") end

        -- Combined Economy cycle:
        -- 1) Always visit the seller first and sell fish already in the bag.
        -- 2) Walk to the trunk, withdraw only enough to keep each fish type <= 25.
        -- 3) Return to the seller and sell that batch.
        -- 4) Repeat until the trunk has no managed fish left.
        if not walkToEconomySeller(false) then
            error("could not reach Economy seller for the first sale")
        end

        local baltNow = readBaltCount()
        if baltNow == nil or (baltNow ~= 0 and not sellAfterTrunkFailures) then
            error("Balt must be exactly 0 before starting NPC sales")
        end

        if hasManagedFishInBag() then
            if not sellFishingCategoryAtSeller() then
                error("dealer rejected initial Fishing category sale")
            end
            saleCount += 1
            task.wait(0.6)
        else
            print("[SellTrip] Player inventory is empty; checking trunk after reaching seller first.")
        end

        local maxBatches = 100
        for batch = 1, maxBatches do
            if startup.nearRestart(startup.schedule.returnCar) then return end
            if vehicleProtectionRequested or epoch ~= protection.epoch then
                error("vehicle protection interrupted sell trip")
            end

            baltNow = readBaltCount()
            if baltNow == nil or (baltNow ~= 0 and not sellAfterTrunkFailures) then
                error("Balt is no longer 0; refusing further NPC sales")
            end

            -- Always visit the trunk after the seller sale, then bring one
            -- max-25-per-type batch back to the seller.
            local tookFish, hasMore = walkToTrunkAndTakeManagedFish()
            if vehicleProtectionRequested then error("trunk interrupted for protection") end
            if not tookFish and hasMore ~= false then error("could not verify an empty trunk") end
            if not tookFish then
                if garage.farmModel == garage.picco then garage.cargoPicco = nil end
                print("[SellTrip] No more managed fish available in the vehicle trunk")
                break
            end

            if not hasManagedFishInBag() then
                error("waiting for withdrawn items to appear in inventory")
            end

            if not walkToEconomySeller(false) then
                error("could not walk back to Economy dealer")
            end

            baltNow = readBaltCount()
            if baltNow == nil or (baltNow ~= 0 and not sellAfterTrunkFailures) then
                error("Balt must remain 0 immediately before NPC sale")
            end

            if not sellFishingCategoryAtSeller() then
                error("dealer rejected Fishing category sale")
            end

            saleCount += 1
            task.wait(0.6)
        end

        -- The next phase tops up Balt before the return drive.
        if vehicleProtectionRequested then
            error("vehicle-clear protection interrupted the Economy sell phase")
        end
        success = true
        print("[SellTrip] Selling phase complete. Checking Balt before returning.")
    end

    local ok, err = pcall(tripBody)
    allowNavigationDuringInventory = false
    stopNavLoop()
    local model = getLiveVehicle()
    if model and not vehicleProtectionRequested then zeroVehicleMotion(model) end
    sellTripRunning = false

    if epoch ~= protection.epoch then return false end
    if ok and success then
        sellAfterTrunkFailures = false
        trunkDepositFailures = 0
        task.wait(1.0)
        local counts = readPlayerItemCounts()
        local stillFull = false
        for _, itemId in ipairs(TRUNK_DEPOSIT_ITEMS) do
            if counts[itemId] >= ITEM_LIMIT then
                stillFull = true
                break
            end
        end
        inventoryFull = stillFull
        sellTripRetryAt = stillFull and (os.clock() + 15) or 0
        print(string.format("[SellTrip] Completed %d NPC sale batch(es). Balt=%s.",
            saleCount, tostring(readBaltCount())))
        return true
    else
        warn("[SellTrip] Failed:", tostring(err))
        -- Protection owns the next step. Once it finishes, retry the Economy
        -- phase immediately from the live car position instead of leaving the
        -- automation idle behind a normal failure cooldown.
        sellTripRetryAt = (vehicleProtectionRequested or epoch ~= protection.epoch) and 0 or (os.clock() + 15)
        return false
    end
end

-- Keep the return leg independent of checkout. Balt may replicate while
-- protection is active, even if checkout verification timed out.
local function runBaltBuyTrip()
    local epoch = protection.epoch
    if death.paused() or vehicleProtectionRequested or noBaitTripRunning or os.clock() < noBaitTripRetryAt then return end
    local function tripBody()
        if trip.stage == "buying" then
            local balt = readBaltCount()
            if balt == nil then error("waiting for inventory") end
            if balt < BALT_INVENTORY_LIMIT then
                if not secureEconomyStop() then error("Economy door lock not confirmed") end
                if not walkToVendingMachine(false) then error("could not reach vending machine") end
                if death.paused() or vehicleProtectionRequested or not automationEnabled then return end
                balt = readBaltCount()
                if balt == nil then error("waiting for inventory") end
                if balt < BALT_INVENTORY_LIMIT and not buyBaltAtVendingMachine() then
                    error("checkout incomplete, checking inventory before retry")
                end
            end
            if vehicleProtectionRequested or epoch ~= protection.epoch then return end
            if (readBaltCount() or 0) < BALT_INVENTORY_LIMIT then error("waiting for Balt delivery") end
            trip.cokePurchased = nil
            trip.stage = "returning"
            print("[BaltBuy] Balt full, return drive pending")
        end
        if trip.stage == "returning" then
            if death.paused() or vehicleProtectionRequested or not automationEnabled then return end
            if player:GetAttribute("SaimaiVendingOpen") then closeVendingClientUI() end
            if death.paused() or vehicleProtectionRequested or not automationEnabled then return end
            if not reboardEconomyVehicle(nil, true) then
                warn("[Board] Retrying Economy return in 2s")
                noBaitTripRetryAt = vehicleProtectionRequested and 0 or os.clock() + 2
                return
            end
            if death.paused() or vehicleProtectionRequested or not automationEnabled then return end
            if not playEconomyRoute(true) then error("return drive paused") end
        end
        -- Remain in the driver's seat until the drive-in storage action finishes.
        -- The manager verifies storage at the cabinet before resuming.
    end

    noBaitTripRunning = true
    local ok, err = pcall(tripBody)
    noBaitTripRunning = false
    allowNavigationDuringInventory = false
    stopNavLoop()
    if not ok then
        if not vehicleProtectionRequested then warn("[EconomyRoute]", trip.stage, tostring(err)) end
        noBaitTripRetryAt = (vehicleProtectionRequested or epoch ~= protection.epoch) and 0 or os.clock() + 15
    end
end

local function stopForNoBait(source)
    local baitCount = readBaltCount()
    if baitCount == nil then
        warn("[FishAuto] Cannot read PlayerData.Balt; bait check unavailable")
        return false
    end

    if baitCount <= 0 then
        fishingEnabled = false
        stopFishing("Balt bait is 0")
        stopNavLoop()
        if automationEnabled then
            if economyRouteSaved then
                noBaitTripRequested = true
            elseif not noBaitRouteMissingWarned then
                noBaitRouteMissingWarned = true
                warn("[EconomyTrip] Balt is 0. Record Spawner4 to Economy with F6/F7 and Economy to storage with F10/F4.")
            end
        end
        warn(string.format("[FishAuto] STOPPED: Balt bait is 0 (%s)", source or "bait check"))
        return true
    end

    return false
end

local fishCastCheckWarnAt = 0
local function startOneCast()
    if not onFoot.ready() or vehicleProtectionRequested or drinking() then return false end
    if fishBusy or fishStatus ~= "idle" then return false end
    local castAllowed, reason = canStartFishingCast()
    if not castAllowed and os.clock() >= fishCastCheckWarnAt then
        fishCastCheckWarnAt = os.clock() + 10
        warn("[FishAuto] Client cast hint says:", tostring(reason), "— sending fishCast for the server to validate")
    end
    if drinking() or fishStopped or not automationEnabled or vehicleProtectionRequested then return false end
    local generation = fishGeneration
    fishBusy = true
    local result = fishCall("fishCast")
    if generation ~= fishGeneration or not fishBusy then return false end
    if not result.ok then
        fishBusy = false
        warn("[FishAuto] fishCast failed:", tostring(result.msg))
        task.wait(1.5)
        return false
    end

    if fishStatus == "idle" then fishStatus = "wait" end
    print("[FishAuto] cast request accepted")
    return true
end

local function isAwayFromFishingSpot(maxDistance)
    if not FISH_SPOT then return false end
    local currentRoot = player.Character and player.Character:FindFirstChild("HumanoidRootPart")
    if not currentRoot then return false end

    local current = currentRoot.Position
    local distance = (Vector3.new(current.X, 0, current.Z)
        - Vector3.new(FISH_SPOT.X, 0, FISH_SPOT.Z)).Magnitude
    return distance > (maxDistance or 1.5), distance
end

local function waitForFishCycle()
    local deadline = os.clock() + 90
    while os.clock() < deadline do
        if startup.nearRestart(startup.schedule.walkHome) then return false end
        if drinking() then
            if fishBusy or fishStatus ~= "idle" then stopFishing("drink interrupted cast") end
            return false
        end
        -- If the player is moved/pushed away during a cast or bite wait,
        -- leave the fishing loop so the manager can navigate back to FISH_SPOT.
        local movedAway, distance = isAwayFromFishingSpot(1.5)
        if movedAway then
            print(string.format("[FishAuto] Player moved %.1f studs from saved spot; returning to navigation manager", distance))
            stopFishing("player moved away from fishing spot")
            return false
        end

        if death.paused() or not automationEnabled or vehicleProtectionRequested or inventoryFull or fishStopped then
            return false
        end
        if fishStatus == "idle" and not fishBusy then
            return true
        end
        if fishStatus == "manual" then
            warn("[FishAuto] waiting for manual minigame to finish")
        end
        task.wait(0.1)
    end
    warn("[FishAuto] fish cycle watchdog expired; resetting fishing state")
    stopFishing("fish cycle watchdog")
    return false
end

local function runFishingUntilFull()
    while not death.paused() and automationEnabled and fishingEnabled and not fishStopped and not vehicleProtectionRequested do
        if startup.nearRestart(startup.schedule.walkHome) then return end
        if drinking() then return end
        if not onFoot.ready() then
            stopFishing("waiting for dismount")
            return
        end
        if stopForNoBait("fishing loop") then
            return
        end

        local counts = readPlayerItemCounts()
        for _, itemId in ipairs(TRUNK_DEPOSIT_ITEMS) do
            if counts[itemId] >= ITEM_LIMIT then
                inventoryFull = true
                print("[FishAuto] inventory full:", itemId)
                stopFishing("inventory full")
                return
            end
        end

        local movedAway, distance = isAwayFromFishingSpot(1.5)
        if movedAway then
            print(string.format("[FishAuto] Player is %.1f studs from saved spot; pausing casts for return navigation", distance))
            stopFishing("player moved away from fishing spot")
            return
        end

        if fishStatus == "idle" and not fishBusy then
            startOneCast()
        end

        local cycleCompleted = waitForFishCycle()
        if not cycleCompleted then
            local stillAway = isAwayFromFishingSpot(1.5)
            if stillAway then
                return -- manager's idle branch navigates back to the saved spot
            end
        end
        task.wait(0.1)
    end
end

-- Controls:
-- F2 saves the current fishing position/facing to fishing_spot.json.
-- = enables/disables the WHOLE script: fishing, inventory/trunk management,
--   and vehicle anti-delete protection.
UserInputService.InputBegan:Connect(function(input, processed)
    -- Route hotkeys should still work when Roblox marks input as processed by UI.
    if (death.paused() or vehicleProtectionRequested) and input.KeyCode ~= Enum.KeyCode.Equals then return end
    local shift = UserInputService:IsKeyDown(Enum.KeyCode.LeftShift) or UserInputService:IsKeyDown(Enum.KeyCode.RightShift)
    if shift and (input.KeyCode == Enum.KeyCode.F6 or input.KeyCode == Enum.KeyCode.F10) then
        if automationEnabled then warn("[Recovery] Disable automation with = before recording") return end
        garage.record(input.KeyCode == Enum.KeyCode.F6 and "toPound" or "fromPound")
        return
    elseif input.KeyCode == Enum.KeyCode.F2 then
        saveFishingSpot()
        return
    elseif input.KeyCode == Enum.KeyCode.F3 then
        saveVendingStandPosition()
        return
    elseif input.KeyCode == Enum.KeyCode.F10 then
        if not automationEnabled then garage.record("store") else warn("[Garage] Turn automation off with = to record") end
        return
    elseif input.KeyCode == Enum.KeyCode.F4 then
        local rec = garage.recording
        if rec and rec.kind ~= "outbound" then garage.finishRecording(rec.kind) end
        return
    elseif input.KeyCode == Enum.KeyCode.F5 then
        local prompt, _, position, owner = findClosestVendingPrompt(
            VENDING_STAND_POSITION or rootPart.Position)
        if prompt and position and owner then
            print(string.format("[Vending] Nearest machine: %s at %s",
                owner:GetFullName(), tostring(position)))
        end
        return
    elseif input.KeyCode == Enum.KeyCode.F6 then
        if not automationEnabled then garage.record("outbound") else warn("[Garage] Turn automation off with = to record") end
        return
    elseif input.KeyCode == Enum.KeyCode.F7 then
        garage.finishRecording("outbound")
        return
    elseif input.KeyCode == Enum.KeyCode.F8 then
        if automationEnabled or garage.recording or trip.stage ~= "idle" or vehicleProtectionRequested then return end
        task.spawn(function()
            if not humanoid.SeatPart then
                warn("[EconomyRoute] Sit in the car before F8 test")
                return
            end
            runEconomyRouteTest()
        end)
        return
    elseif input.KeyCode == Enum.KeyCode.F9 then
        trip.missingSince, trip.walkingHome = nil, nil
        economyTripCancelled = true
        trip.drive = nil
        trip.stage = "idle"
        garage.depositEpoch += 1
        trip.cokePurchased = nil
        trunkDepositFailures, sellAfterTrunkFailures = 0, false
        garage.recording = nil
        garage.missingCheck, garage.piccoSlot = nil, nil
        stopNavLoop()
        print("[EconomyRoute] Cancel requested")
        return
    end

    if processed then return end

    if input.KeyCode == Enum.KeyCode.RightBracket then
        saveFishingSpot()
        return
    end

    if input.KeyCode == Enum.KeyCode.Equals then
        if garage.recording then warn("[Garage] Finish recording or cancel with F9 first") return end
        automationEnabled = not automationEnabled

        if not automationEnabled then
            garage.depositEpoch += 1
            trunkDepositFailures = 0
            -- Pausing keeps the active trip and its reason for selling.
            if trip.stage == "idle" then sellAfterTrunkFailures = false end
            fishingEnabled = false
            fishStopped = true
            inventoryFull = false
            vehicleProtectionRequested = false
            vehicleClearTriggeredAt = nil
            noBaitTripRequested = false
            allowNavigationDuringInventory = false
            stopFishing("master switch OFF")
            stopNavLoop()
            print("[Master] OFF: fishing, inventory management, and vehicle protection disabled")
            return
        end

        if death.paused() then return end
        if not startup.arrived then
            print("[Startup] Enabled, heading to the startup point first")
            return
        end
        local baitCount = readBaltCount()
        -- Master automation still enables inventory and vehicle protection
        -- even when bait is missing; only the fishing sub-feature stays off.
        if baitCount ~= nil and baitCount > 0 then
            noBaitTripRequested = false
            noBaitRouteMissingWarned = false
            noBaitTripRetryAt = 0
        end
        fishingEnabled = baitCount ~= nil and baitCount > 0
        fishStopped = not fishingEnabled
        print("[Master] ON: inventory management and vehicle anti-delete are enabled")
        if fishingEnabled then
            print("[Master] Fishing is enabled too")
            if not FISH_SPOT or not FISH_LOOK then
                warn("[Master] No fishing spot saved. Stand at a working spot, face the water, and press F2 first.")
            end
        else
            warn("[Master] Fishing paused (Balt missing or 0); inventory and vehicle protection remain active")
            if baitCount == 0 and economyRouteSaved then
                noBaitTripRequested = true
            elseif baitCount == 0 and not economyRouteSaved and not noBaitRouteMissingWarned then
                noBaitRouteMissingWarned = true
                warn("[EconomyTrip] Balt is 0. Record Spawner4 to Economy with F6/F7 and Economy to storage with F10/F4.")
            end
        end
    end
end)

--------------------------------------------------------------------
-- 8. Continuous state manager
-- Priority: vehicle-clear protection > full inventory/trunk > fishing.
--------------------------------------------------------------------
-- Leave trip.stage and trip.drive intact while the character is down.
function death.pause()
    if death.pending then return end
    trip.missingSince, trip.walkingHome = nil, nil
    death.pending = true
    death.car = (trip.drive and trip.drive.model) or garage.live or findPlayerVehicle()
    death.deadline, death.retryAt, death.blocked, death.aliveAt = nil, 0, false, nil
    garage.recording = nil
    vehicleProtectionRequested, vehicleClearTriggeredAt, BOARD_DONE = false, nil, false
    fishGeneration, fishStatus, fishBusy = fishGeneration + 1, "idle", false
    fishingEnabled, fishStopped = false, true
    if navBound then stopNavLoop() end
    print("[Death] Paused at", trip.stage)
end

function death.status(kind, data)
    if not death.pending then return end
    if kind == "cooldown" then
        local remaining = type(data) == "table" and tonumber(data.remain) or 1
        death.retryAt = workspace:GetServerTimeNow() + math.max(1, remaining or 1)
    elseif kind == "revived" then
        -- Allow the player attributes and character to replicate before retrying.
        death.retryAt = workspace:GetServerTimeNow() + 6
    elseif kind == "loopOnly" or kind == "match5v5Block" or kind == "storeRaidBlock"
        or kind == "airdropBlock" or kind == "loopFail" then
        death.blocked = true
        warn("[Death] Same-place revival unavailable, waiting for normal respawn", kind)
    end
end

function death.waitForRevive()
    local deadline = player:GetAttribute("SaimaiDeathDeadline")
    if type(deadline) ~= "number" or player:GetAttribute("SaimaiInLobby") then return end
    local now = workspace:GetServerTimeNow()
    if deadline ~= death.deadline then
        death.deadline, death.retryAt, death.blocked = deadline, deadline, false
        print("[Death] Seconds until revival", math.max(0, math.ceil(deadline - now)))
    end
    if not automationEnabled or death.blocked or now < math.max(deadline, death.retryAt)
        or player:GetAttribute("SaimaiLoopDeath") ~= nil
        or (workspace:GetAttribute("SaimaiStoreRaid") ~= nil and player:GetAttribute("SaimaiStoreIn") ~= nil)
        or (workspace:GetAttribute("SaimaiAirdropRoom") ~= nil and player:GetAttribute("SaimaiAirdropIn") ~= nil) then return end
    local remote = ReplicatedStorage:FindFirstChild("SaimaiDeathRemote")
    if not remote or not remote:IsA("RemoteEvent") then return end
    if remote ~= death.remote then
        if death.connection then death.connection:Disconnect() end
        death.remote = remote
        death.connection = remote.OnClientEvent:Connect(death.status)
    end
    if player:GetAttribute("SaimaiDead") ~= true or player:GetAttribute("SaimaiDeathDeadline") ~= deadline then return end
    death.retryAt = now + 6
    print("[Death] Requesting same-place revival")
    remote:FireServer("revive", deadline)
end

function death.resume()
    local car = findPlayerVehicle()
    -- Give the character and nearby vehicle time to replicate after revival.
    death.aliveAt = death.aliveAt or os.clock()
    if os.clock() - death.aliveAt < (car and 1 or 5) then return false end
    if not humanoid.SeatPart and humanoid.FloorMaterial == Enum.Material.Air then return false end
    local previous = death.car
    death.pending, death.car, death.aliveAt = false, nil, nil
    vehicleProtectionRequested, vehicleClearTriggeredAt, BOARD_DONE = false, nil, false
    allowNavigationDuringInventory = false
    noBaitTripRetryAt, sellTripRetryAt, garage.retryAt = 0, 0, 0
    inventoryFull, fishingEnabled, fishStopped = false, false, true
    fishGeneration, fishStatus, fishBusy = fishGeneration + 1, "idle", false
    garage.missingCheck = nil
    if car and (car == previous or car == garage.live or trip.stage == "awaitReclaim"
        or trip.stage == "awaitPicco") and (not trip.drive or trip.drive.model == car) then
        refreshVehicleTarget(true)
        garage.stored = false
        startup.arrived = true
        print("[Death] Vehicle present, resuming", trip.stage)
        return true
    end

    trip.stage, trip.drive = "idle", nil
    noBaitTripRequested = false
    garage.live, garage.stored, garage.piccoSlot = nil, false, nil
    vehicleLockState = nil
    if car then
        -- Never assign a previous checkpoint to a different vehicle.
        startup.arrived = true
        warn("[Death] Vehicle changed, checking its identity before storage")
    else
        garage.slot, garage.unique = nil, false
        vehicle, doorPart = nil, nil
        overlapParams.FilterDescendantsInstances = {character}
        rayParams.FilterDescendantsInstances = {character}
        startup.arrived = false
        print("[Death] No live vehicle, returning to the garage cabinet")
    end
    return true
end

player:GetAttributeChangedSignal("SaimaiDead"):Connect(function()
    if player:GetAttribute("SaimaiDead") == true then
        death.pause()
        death.aliveAt = nil
    end
end)

function startup.characterReady()
    if player:GetAttribute("SaimaiDead") == true then
        death.pause()
        death.aliveAt = nil
        death.waitForRevive()
        return false
    end
    local current = player.Character
    local hum = current and current:FindFirstChildOfClass("Humanoid")
    local root = current and current:FindFirstChild("HumanoidRootPart")
    if not current or not current.Parent or not hum or hum.Health <= 0 or not root
        or player:GetAttribute("SaimaiInLobby") then
        death.pause()
        death.aliveAt = nil
        return false
    end
    if current ~= character or hum ~= humanoid or root ~= rootPart then
        death.pause()
        character, humanoid, rootPart = current, hum, root
        onFoot.bind()
        overlapParams.FilterDescendantsInstances = { character, vehicle }
        rayParams.FilterDescendantsInstances = { character, vehicle }
        death.aliveAt = nil
    end
    if death.pending then return death.resume() end
    return true
end

function startup.approach(recovering, exactPoint)
    if humanoid.SeatPart or humanoid.Sit then
        if vehicle and humanoid.SeatPart and humanoid.SeatPart:IsDescendantOf(vehicle) then
            leaveVehicle()
        else
            humanoid.Sit = false
        end
        return
    end
    if not onFoot.ready() or humanoid.FloorMaterial == Enum.Material.Air then return end
    -- Prefer a loaded home cabinet. The saved point gets distant spawns into streaming range.
    local offset = startup.point - rootPart.Position
    if offset.Magnitude <= 3 or (not exactPoint and offset.Magnitude <= 100 and workspace:FindFirstChild("SAIMAI_Cabinet")) then
        if recovering then return true end
        startup.enableFishing()
        startup.arrived = true
        print("[Startup] Checking the garage cabinet first")
        return
    end
    local goal = startup.point
    -- Break long walks into shorter paths and verify the actual destination on each pass.
    if offset.Magnitude > 1500 then
        local step = rootPart.Position + offset.Unit * 1000
        goal = Vector3.new(step.X, groundYNear(step.X, step.Z, step.Y), step.Z)
    end
    print(string.format("[Startup] Running to startup point (%.1f studs remaining)", offset.Magnitude))
    local reached = garage.walk(goal, 2)
    if automationEnabled and humanoid.Health > 0 and (not reached or
        (goal == startup.point and (rootPart.Position - startup.point).Magnitude > 3)) then
        warn("[Startup] Destination not reached, retrying in 3 seconds")
        task.wait(3)
    end
end

-- A brief streaming gap isn't proof that the server removed the GT3.
-- Keep the interrupted stage until the player reaches the home garage.
function trip.checkMissing()
    if not automationEnabled or not startup.arrived or death.paused() or not trip.needsCar() then
        trip.missingSince, trip.walkingHome = nil, nil
        return
    end
    local car = findPlayerVehicle()
    if car then
        if not trip.missingSince then return end
        if trip.walkingHome and not vehicleProtectionRequested then stopNavLoop() end
        trip.missingSince, trip.walkingHome = nil, nil
        sellTripRetryAt, noBaitTripRetryAt = 0, 0
        if car ~= garage.live then
            vehicleLockState = nil
            if trip.drive and trip.drive.model ~= car then
                -- A replacement model must never inherit a different vehicle's route.
                trip.stage, trip.drive = "idle", nil
                garage.stored = false
                warn("[Recovery] Vehicle changed, checking identity before storage")
                return
            end
        end
        refreshVehicleTarget(true)
        print("[Recovery] Vehicle visible again, resuming", trip.stage)
        return
    end
    if not trip.missingSince then
        trip.missingSince = os.clock()
        local _, clearAt = getVehicleClearRemaining()
        warn("[Recovery] Vehicle missing during", trip.stage, "clear deadline", vehicleClearTriggeredAt or clearAt or "none",
            "protection active", vehicleProtectionRequested)
    end
    if not trip.walkingHome and not vehicleProtectionRequested and navBound then stopNavLoop() end
end

function trip.recoverMissing()
    if not trip.missingSince or os.clock() - trip.missingSince < trip.missingDelay then return end
    if not garage.ready() or not trip.needsCar() or findPlayerVehicle() then return end
    if not trip.walkingHome then
        trip.walkingHome = true
        warn("[Recovery] Vehicle missing for 10 seconds, running home to verify storage")
        if player:GetAttribute("SaimaiVendingOpen") then task.spawn(closeVendingClientUI) end
    end
    if not startup.approach(true) then return end
    if not trip.walkingHome or not garage.ready() or findPlayerVehicle() then return end
    trip.stage, trip.drive, trip.missingSince, trip.walkingHome = "idle", nil, nil, nil
    garage.live, garage.stored, garage.slot, garage.unique = nil, false, nil, false
    garage.missingCheck, garage.piccoSlot, garage.retryAt = nil, nil, 0
    vehicle, doorPart, vehicleLockState, BOARD_DONE = nil, nil, nil, false
    overlapParams.FilterDescendantsInstances = { character }
    rayParams.FilterDescendantsInstances = { character }
    noBaitTripRequested, noBaitTripRetryAt, sellTripRetryAt = false, 0, 0
    inventoryFull, fishingEnabled, fishStopped = false, false, true
    print("[Recovery] Back near garage, checking cabinet before continuing")
end

task.spawn(function()
    while player.Parent do
        local ok, err = pcall(trip.checkMissing)
        if not ok then warn("[Recovery] Vehicle check failed", err) end
        task.wait(0.35)
    end
end)

-- The monitor owns movement during cleanup. Never wait here for a shop,
-- trunk, or seller request to return before starting the walk.
function protection.begin(clearAt, remaining, holdSeconds)
    local window = {
        deadline = clearAt, releaseAt = clearAt + holdSeconds, car = vehicle,
        nextAttempt = 0, attempts = 0, stage = trip.stage,
    }
    protection.window = window
    protection.epoch += 1
    vehicleClearTriggeredAt, vehicleProtectionRequested = clearAt, true
    stopNavLoop(clearAt)
    print(string.format("[VehicleClear] %ds left, pausing %s through cleanup +%ds",
        remaining, window.stage, holdSeconds))
    task.spawn(stopFishing, "vehicle clear protection")
    return window
end

function protection.release(window)
    if protection.window ~= window or not protection.owns(window.deadline) then return end
    stopNavLoop(window.deadline)
    protection.window = nil
    vehicleProtectionRequested, vehicleClearTriggeredAt, BOARD_DONE = false, nil, false
    sellTripRetryAt, noBaitTripRetryAt, garage.retryAt = 0, 0, 0
    if fishingEnabled then fishStopped = false end
    print("[VehicleClear] Window ended, resuming", trip.stage)
end

function protection.tick()
    if not automationEnabled or not startup.arrived or death.paused() then return end
    local now = workspace:GetServerTimeNow()
    local window = protection.window
    if not vehicleProtectionRequested then
        local remaining, deadline = getVehicleClearRemaining()
        -- The return stage starts on foot at the vending machine. Once the
        -- return drive has a checkpoint, use the normal driving window.
        local atEconomy = trip.stage == "selling" or trip.stage == "buying"
            or (trip.stage == "returning" and not trip.drive)
        local lead = atEconomy and 60 or 25
        if not vehicle or not vehicle.Parent or not remaining or remaining > lead or deadline <= now then return end
        window = protection.begin(deadline, remaining, atEconomy and 5 or 2)
    end
    if not window or not protection.owns(window.deadline) then return end
    local clearAt = window.deadline
    local seat = humanoid.SeatPart
    local present = window.car:IsDescendantOf(workspace)
    local seated = present and seat ~= nil and seat:IsDescendantOf(window.car)
    if now < clearAt then
        window.lastSeated = seated
    elseif not window.logged then
        window.logged = true
        print(string.format("[VehicleClear] Scheduled cleanup | stage=%s | seatedBefore=%s | seatedNow=%s | vehiclePresent=%s | attempts=%d",
            window.stage, tostring(window.lastSeated), tostring(seated), tostring(present), window.attempts))
    end
    if now < window.releaseAt then
        if (window.stage == "buying" or window.stage == "returning")
            and player:GetAttribute("SaimaiVendingOpen") and now >= (window.closeAfter or 0) then
            window.closeAfter = now + 2.5
            task.spawn(closeVendingClientUI)
        end
        if seated then
            if not window.seated then
                window.seated = true
                print("[VehicleClear] Seated, holding through cleanup")
            end
            return
        end
        if window.seated then
            warn("[VehicleClear] Lost seat during protection, seconds to cleanup:", math.ceil(clearAt - now))
        end
        window.seated = false
        if now >= clearAt or seat or window.boarding or now < window.nextAttempt
            or vehicle ~= window.car or not present then return end
        window.boarding = true
        window.attempts += 1
        -- Start navigation without waiting for the lock notification.
        if vehicleLockState ~= false and not protection.unlocking then
            task.spawn(ensureVehicleLockState, false, "vehicle-clear protection boarding", clearAt)
        end
        task.spawn(function()
            local ok, err = pcall(reboardEconomyVehicle, clearAt)
            window.boarding = false
            window.nextAttempt = workspace:GetServerTimeNow() + 0.35
            if not ok then warn("[VehicleClear] Boarding failed", err) end
        end)
        return
    end

    if not window.holdLogged then
        window.holdLogged = true
        print(string.format("[VehicleClear] Hold finished | seated=%s | vehiclePresent=%s",
            tostring(seated), tostring(present)))
    end
    local staySeated = garage.isRecovery() or trip.stage == "outbound"
        or trip.stage == "returning" or trip.stage == "parked"
    if seated and not staySeated then
        if now < window.nextAttempt then return end
        window.nextAttempt = now + 1
        leaveVehicle(clearAt)
        if humanoid.SeatPart then return end
    elseif not seated then
        warn("[VehicleClear] Window expired without confirmed boarding")
    end
    if (trip.stage == "selling" or trip.stage == "buying") and vehicle == window.car and window.car.Parent then
        if not secureEconomyStop(clearAt) then
            warn("[VehicleClear] Economy lock unconfirmed, retrying before continuing")
        end
    end
    protection.release(window)
end

task.spawn(function()
    while player.Parent do
        local ok, err = pcall(protection.tick)
        if not ok then warn("[VehicleClear] Monitor error", err) end
        task.wait(ok and 0.1 or 0.5)
    end
end)

task.spawn(function()
    print("[Recovery] Shift+F6 Picco to pound storage | Shift+F10 GT3 to home storage | F4 save")
    print("[Manager] = automation | F2 water | F3 vending | F6/F7 Spawner4 to Economy | F10/F4 Economy to store | F9 cancel")
    print(automationEnabled and "[Master] Startup setting is ON" or "[Master] Startup setting is OFF; press = to enable")

    while player.Parent do
        if not startup.characterReady() or not automationEnabled then
            if navBound then stopNavLoop() end
            task.wait(0.25)
            continue
        end
        if trip.stage == "idle" and not vehicleProtectionRequested and startup.nearRestart(startup.schedule.walkHome) then
            if not startup.holding then
                startup.holding = true
                fishingEnabled = false
                stopFishing("scheduled restart")
                stopNavLoop()
                print("[Restart] Returning to the starting point and waiting for restart")
            end
            startup.approach(true, true)
            task.wait(0.5)
            continue
        end
        startup.holding = false
        if not startup.arrived then
            startup.approach()
            task.wait(0.25)
            continue
        end

        if vehicleProtectionRequested then
            task.wait(0.1)
            continue
        end
        if trip.missingSince then
            trip.recoverMissing()
            task.wait(0.25)
            continue
        end
        local currentBalt = readBaltCount()
        local holdSale = startup.nearRestart(startup.schedule.blockDeparture)
        if (trip.stage == "selling" or trip.stage == "buying") and startup.nearRestart(startup.schedule.returnCar) then
            -- Keep the existing zero-bait or failed-deposit trigger for a later trip.
            trip.stage = "returning"
            noBaitTripRetryAt = 0
            print("[Restart] Returning the vehicle before restart")
        end
        if trip.stage == "idle" and holdSale and (currentBalt == 0 or sellAfterTrunkFailures) then
            fishingEnabled = false
            stopFishing("scheduled restart")
            startup.approach(true, true)
            task.wait(0.5)
            continue
        end
        if trip.stage == "idle" and not vehicleProtectionRequested and currentBalt and currentBalt > 0 then
            fishingEnabled = true
        end
        if currentBalt ~= nil and currentBalt <= 0 and trip.stage == "idle" then
            if fishingEnabled then
                stopForNoBait("manager monitor")
                print("[Manager] Fishing disabled because Balt bait ran out")
            elseif economyRouteSaved and os.clock() >= noBaitTripRetryAt then
                noBaitTripRequested = true
            elseif not economyRouteSaved and not noBaitRouteMissingWarned then
                noBaitRouteMissingWarned = true
                warn("[EconomyTrip] Balt is 0. Record Spawner4 to Economy with F6/F7 and Economy to storage with F10/F4.")
            end
        end

        -- Detect a full stack even before a fishing spot has been saved.
        if not inventoryFull and not vehicleProtectionRequested then
            local counts = readPlayerItemCounts()
            for _, itemId in ipairs(TRUNK_DEPOSIT_ITEMS) do
                if counts[itemId] >= ITEM_LIMIT then
                    inventoryFull = true
                    print("[Manager] Inventory full detected:", itemId, "- starting vehicle/trunk management")
                    break
                end
            end
        end

        if vehicleProtectionRequested then
            continue
        elseif garage.isRecovery() or trip.stage == "parked" or (trip.stage == "idle" and (not garage.stored
            or (vehicle and vehicle.Parent) or ((currentBalt == 0 or sellAfterTrunkFailures) and economyRouteSaved))) then
            stopFishing("garage management")
            stopNavLoop()
            garage.manage(currentBalt)
            task.wait(0.3)

        elseif trip.stage ~= "idle" then
            fishingEnabled = false
            noBaitTripRequested = true
            stopFishing("Economy trip")
            if trip.stage == "outbound" or trip.stage == "selling" then
                if runEconomySellTrip() then trip.stage = "buying" end
            else
                runBaltBuyTrip()
            end
            task.wait(0.2)

        elseif inventoryFull and currentBalt ~= nil and currentBalt > 0 then
            stopFishing("cabinet deposit")
            stopNavLoop()
            if os.clock() >= garage.retryAt then
                local depositEpoch = garage.depositEpoch
                local ok, deposited = pcall(putManagedItemsInTrunk)
                if depositEpoch ~= garage.depositEpoch or not garage.ready() or trip.stage ~= "idle"
                    or startup.nearRestart(startup.schedule.walkHome) then
                    -- A cancelled or interrupted deposit cannot trigger a sale.
                    continue
                elseif ok and deposited then
                    trunkDepositFailures = 0
                    inventoryFull = false
                    fishStopped = false
                else
                    trunkDepositFailures += 1
                    if trunkDepositFailures > 6 and economyRouteSaved and #ECONOMY_ROUTE >= 3 then
                        sellAfterTrunkFailures = true
                        garage.retryAt = 0
                        warn("[Garage] Cabinet deposit failed seven times; trying Economy seller now")
                    else
                        garage.retryAt = os.clock() + trunkTiming.cooldown
                        warn("[Garage] Cabinet deposit paused, checking again in 2s", tostring(deposited))
                    end
                end
            end
            task.wait(0.3)

        elseif not automationEnabled or not fishingEnabled then
            stopNavLoop()
            task.wait(0.25)

        elseif drinking() or not FISH_SPOT or not onFoot.ready() then
            task.wait(0.25)

        else
            -- A player-drift stop is temporary: resume the return-to-spot
            -- behavior once inventory and vehicle events are clear.
            if fishStopped and not inventoryFull and not vehicleProtectionRequested then
                fishStopped = false
            end

            local current = rootPart.Position
            local distance = (Vector3.new(current.X, 0, current.Z) - Vector3.new(FISH_SPOT.X, 0, FISH_SPOT.Z)).Magnitude
            if distance > 1.25 then
                print(string.format("[Manager] Navigating to fishing spot (%.1f studs)", distance))
                local reached = waitWalkToGoal(FISH_SPOT, 1.0, 45)
                if reached and faceFishingDirection() then
                    task.wait(0.2)
                    print("[Manager] Reached saved spot; server will validate the fishing cast")
                    runFishingUntilFull()
                else
                    warn("[Manager] Could not reach fishing spot; retrying")
                    task.wait(1)
                end
            elseif faceFishingDirection() then
                runFishingUntilFull()
            end
        end

        task.wait(0.2)
    end
end)
