-- Ziri's Toolkit: boat times
-- A few lines at the top of the screen, only when they matter:
--   standing at a dock: when each boat or zeppelin from here leaves (and
--   when it arrives, if it is still on its way)
--   on board: when you arrive
-- Everything else stays off the screen.
--
-- The times come from the DockWatch addon, which learns them and shares
-- them between players. It offers them to other addons through its public
-- DockWatchAPI. DockWatch's own map and window can be switched off in its
-- options (/dw options); this part keeps working.

local ADDON_NAME, root = ...

local Boats = {}
root.Boats = Boats

local TICK = 1
local MAX_LINES = 4
-- DockWatch only counts you as "at a dock" within 150 yards of where the
-- boat stops; a whole harbor (Stormwind's, say) is bigger than that.
local NEAR = 300 -- yards
local WEEK = 7 * 24 * 60 * 60
local SAME_BOAT = 15 -- seconds: departures this close are the same boat
local DOCK_SPOT = 60 -- yards: positions this close are the same dock

local frame, lines
local ticker

local function API()
    local api = rawget(_G, "DockWatchAPI")
    if type(api) ~= "table" or type(api.IsReady) ~= "function" then
        return nil
    end
    local ok, ready = pcall(api.IsReady)
    if not ok or not ready then
        return nil
    end
    return api
end

-- Calls a DockWatch function; nil on any error or "not ready" answer.
local function Ask(api, name, ...)
    local fn = api[name]
    if type(fn) ~= "function" then
        return nil
    end
    local ok, result = pcall(fn, ...)
    if not ok then
        return nil
    end
    return result
end

local Clock = root.Clock

local function When(seconds, approximate)
    return (approximate and "~" or "") .. Clock(seconds)
end

local VEHICLES = { boat = "Boat", zeppelin = "Zeppelin", tram = "Tram" }

local function Vehicle(route)
    local v = route and route.vehicle
    return VEHICLES[v] or (type(v) == "string" and (v:sub(1, 1):upper() .. v:sub(2))) or "Boat"
end

-- All docks DockWatch knows, by endpoint ID.
local function DocksById(api)
    local byId = {}
    local docks = Ask(api, "GetDocks")
    if type(docks) == "table" then
        for _, d in ipairs(docks) do
            if d.id then
                byId[d.id] = d
            end
        end
    end
    return byId
end

local function DockName(docks, endpointId)
    local d = endpointId and docks[endpointId]
    return d and d.name or "?"
end

-------------------------------------------------------------------------------
-- What to show
-------------------------------------------------------------------------------

-- When the servers last restarted for the weekly reset, on DockWatch's clock.
-- A restart moves every boat's schedule, so a time DockWatch last saw before
-- it is a guess that can be off by a whole trip. (DockWatch only notices a
-- restart from the shutdown warning in chat or from riding a route.)
local function LastRestart(api)
    local dt = rawget(_G, "C_DateAndTime")
    local fn = type(dt) == "table" and dt.GetSecondsUntilWeeklyReset
    local now = Ask(api, "Now")
    if type(fn) ~= "function" or type(now) ~= "number" then
        return nil
    end
    local ok, left = pcall(fn)
    if not ok or root.IsSecret(left) or type(left) ~= "number" then
        return nil
    end
    return now + left - WEEK
end

-- True for a time DockWatch has not confirmed since the last restart.
local function Outdated(info, restart)
    if type(info) ~= "table" or not info.approximate or not restart then
        return false
    end
    return type(info.confirmedAt) ~= "number" or info.confirmedAt < restart
end

-- Two dock positions on the same map, and (with `within`) that close.
local function SamePlace(a, b, within)
    if type(a) ~= "table" or type(b) ~= "table" or a.instanceId ~= b.instanceId then
        return false
    end
    if not within then
        return true
    end
    if not (a.x and a.y and b.x and b.y) then
        return false
    end
    return math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2) <= within
end

-- The tram runs in its own map, so in the cities only the area with its
-- entrance counts as being at the tram. Area name -> tram stop name.
local TRAM_ENTRANCES = {
    ["Tinker Town"] = "Ironforge",
    ["Dwarven District"] = "Stormwind",
}

local function IsTram(api, dock)
    local route = dock.routeId and Ask(api, "GetRoute", dock.routeId)
    return type(route) == "table" and route.vehicle == "tram"
end

-- The docks you are at: DockWatch's own answer, plus any dock within NEAR
-- yards or named like the part of the zone you are in (on the same map, so
-- the tram's "Ironforge" stop doesn't match the whole city), plus the tram
-- from its entrance areas. Nearest first.
local function NearbyDocks(api, docks, context)
    local found, list = {}, {}
    local function add(id, distance)
        if not found[id] then
            found[id] = { id = id, distance = distance or 0 }
            list[#list + 1] = found[id]
        elseif distance and distance < found[id].distance then
            found[id].distance = distance
        end
    end
    if type(context.atEndpoints) == "table" then
        for _, id in ipairs(context.atEndpoints) do
            add(id, 0)
        end
    end
    local ok, p1, p2, _, instance = pcall(UnitPosition, "player")
    if not ok or root.IsSecret(p1) or root.IsSecret(p2) or root.IsSecret(instance) then
        p1 = nil
    end
    local subzone = GetSubZoneText and GetSubZoneText()
    if root.IsSecret(subzone) or subzone == "" then
        subzone = nil
    end
    local tramStop = subzone and TRAM_ENTRANCES[subzone]
    for id, d in pairs(docks) do
        local pos = d.position
        local sameMap = type(p1) == "number" and type(p2) == "number" and type(pos) == "table"
            and pos.instanceId == instance
        if sameMap and pos.x and pos.y then
            local distance = math.sqrt((pos.x - p1) ^ 2 + (pos.y - p2) ^ 2)
            if distance <= NEAR then
                add(id, distance)
            end
        end
        if sameMap and subzone and d.name == subzone then
            add(id, NEAR)
        end
        if tramStop and d.name == tramStop and IsTram(api, d) then
            add(id, NEAR)
        end
    end
    table.sort(list, function(a, b)
        if a.distance ~= b.distance then
            return a.distance < b.distance
        end
        return a.id < b.id
    end)
    return list
end

-- Returns the lines to show right now (may be empty).
function Boats.Lines()
    local api = API()
    if not api then
        return {}
    end
    local out = {}

    -- On board: the arrival countdown. Once it reaches 0:00 the boat is in,
    -- and the dock's own times show (DockWatch keeps you "aboard" for up to
    -- 20 seconds after that, until you stand still or walk off).
    local ride = Ask(api, "GetCurrentRide")
    if type(ride) == "table" and not (ride.arrivesIn and ride.arrivesIn <= 0) then
        local to = DockName(DocksById(api), ride.to)
        if ride.arrivesIn then
            out[1] = ("Arriving at %s in %s"):format(to, Clock(ride.arrivesIn))
        else
            out[1] = ("On the way to %s"):format(to)
        end
        return out
    end

    local context = Ask(api, "GetPlayerContext")
    if type(context) ~= "table" then
        return out
    end
    local docks = DocksById(api)
    local restart = LastRestart(api)
    local rows = {}
    for _, near in ipairs(NearbyDocks(api, docks, context)) do
        local endpointId = near.id
        local dock = docks[endpointId]
        local route = dock and dock.routeId and Ask(api, "GetRoute", dock.routeId)
        local direction
        if type(route) == "table" and type(route.directions) == "table" then
            for _, dir in ipairs(route.directions) do
                -- (not a leg the boat never sails, like Southshore to
                -- Menethil on the Auberdine circuit)
                if dir.from == endpointId and dir.departs ~= false then
                    direction = dir
                end
            end
        end
        if direction then
            local name = ("%s to %s"):format(Vehicle(route), DockName(docks, direction.to))
            local dep = Ask(api, "GetNextDeparture", direction.id)
            local arr = Ask(api, "GetNextArrival", endpointId)
            local leaves = type(dep) == "table" and dep.departsIn
            local arrives = type(arr) == "table" and arr.underway and arr.arrivesIn
            -- The tram has only DockWatch's built-in timetable until someone
            -- rides it, and comes every minute or so: its guess is shown.
            local tram = type(route) == "table" and route.vehicle == "tram"
            -- Two trams share the line, and DockWatch's arrival can belong to
            -- the other one. The tram that leaves next pulls in one platform
            -- wait before it leaves.
            if tram then
                arrives = nil
                local wait = tonumber(direction.wait)
                if leaves and wait and leaves - wait > 0 then
                    arrives = leaves - wait
                    arr = { approximate = dep.approximate }
                end
            end
            local outdated = not tram
                and ((leaves and Outdated(dep, restart)) or (arrives and Outdated(arr, restart)))
            local track = leaves and type(dep.laneName) == "string" and (" (" .. dep.laneName .. ")") or ""
            local text
            if outdated then
                text = ("%s: not seen since the server restart, time unknown"):format(name)
            elseif arrives and leaves then
                text = ("%s: arrives in %s, leaves in %s%s"):format(name,
                    When(arrives, arr.approximate), When(leaves, dep.approximate), track)
            elseif leaves then
                text = ("%s leaves in %s%s"):format(name, When(leaves, dep.approximate), track)
            elseif arrives then
                text = ("%s arrives in %s"):format(name, When(arrives, arr.approximate))
            else
                text = ("%s: time not known yet"):format(name)
            end
            local to = docks[direction.to]
            rows[#rows + 1] = { text = text, name = name, track = track, leaves = leaves,
                stable = route.stable, period = tonumber(direction.period),
                approximate = type(dep) == "table" and dep.approximate,
                confirmed = type(dep) == "table" and tonumber(dep.confirmedAt) or nil,
                from = dock.position, to = to and to.position }
        end
    end
    -- DockWatch can also learn a second route for a built-in one (someone
    -- got off further along the shore), sometimes with half the real loop
    -- time, so every other departure it shows is a boat that isn't there.
    -- Same dock, same continent, and its departures land on the built-in
    -- boat's: the same boat, and only the built-in route is shown. If the
    -- copy was seen more recently, that sighting times the built-in route,
    -- counted in the built-in loop time (the copy's own loop can be wrong).
    for _, row in ipairs(rows) do
        if not row.stable and row.leaves then
            for _, other in ipairs(rows) do
                if other.stable and other.leaves
                    and SamePlace(row.from, other.from, DOCK_SPOT)
                    and SamePlace(row.to, other.to, nil) then
                    local gap = math.abs(other.leaves - row.leaves)
                    if row.period and row.period > SAME_BOAT * 2 then
                        gap = gap % row.period
                        gap = math.min(gap, row.period - gap)
                    end
                    if gap <= SAME_BOAT then
                        row.duplicate = true
                        if other.approximate and other.period and row.confirmed
                            and row.confirmed > (other.confirmed or 0)
                            and row.confirmed > ((other.seen and other.seen.confirmed) or 0) then
                            other.seen = row
                        end
                    end
                end
            end
        end
    end
    local now = Ask(api, "Now")
    for _, row in ipairs(rows) do
        local seen = row.seen
        if seen and type(now) == "number" then
            local nextAt = seen.confirmed + math.ceil((now - seen.confirmed) / row.period) * row.period
            if nextAt < now then
                nextAt = nextAt + row.period
            end
            row.text = ("%s leaves in %s%s"):format(row.name, When(nextAt - now, seen.approximate), row.track)
        end
        if not row.duplicate and #out < MAX_LINES then
            out[#out + 1] = row.text
        end
    end
    return out
end

-------------------------------------------------------------------------------
-- Display
-------------------------------------------------------------------------------

local function CreateDisplay()
    frame = CreateFrame("Frame", "ZirisToolkitBoats", UIParent)
    frame:SetSize(400, MAX_LINES * 16)
    frame:SetPoint("TOP", UIParent, "TOP", 0, -40)
    frame:SetFrameStrata("LOW")
    frame:EnableMouse(false) -- never in the way of clicks
    lines = {}
    for i = 1, MAX_LINES do
        local fs = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        fs:SetPoint("TOP", frame, "TOP", 0, -(i - 1) * 16)
        fs:SetShadowOffset(1, -1)
        lines[i] = fs
    end
    frame:Hide()
end

local errorShown

local function Update()
    if not frame then
        return
    end
    local ok, text = pcall(Boats.Lines)
    if not ok and not errorShown then
        errorShown = true
        root.Print("boat times: " .. tostring(text))
    end
    if not ok or type(text) ~= "table" or #text == 0 then
        frame:Hide()
        return
    end
    for i = 1, MAX_LINES do
        lines[i]:SetText(text[i] or "")
    end
    frame:Show()
end

local function Start()
    -- DockWatch loads before us when it is installed; without it there is
    -- nothing to show, so nothing runs.
    if type(rawget(_G, "DockWatchAPI")) ~= "table" then
        return
    end
    if not frame then
        CreateDisplay()
    end
    if not ticker and C_Timer and C_Timer.NewTicker then
        ticker = C_Timer.NewTicker(TICK, Update)
    end
    Update()
end

local function Stop()
    if ticker then
        ticker:Cancel()
        ticker = nil
    end
    if frame then
        frame:Hide()
    end
end

function Boats.Refresh()
    if root.ModuleOn("boats") then
        Start()
    else
        Stop()
    end
end

-- /zt boats: what the display sees right here, for checking.
function Boats.Report()
    local meta = C_AddOns and C_AddOns.GetAddOnMetadata or GetAddOnMetadata
    root.Print(("boat times, toolkit %s"):format(tostring(meta and meta(ADDON_NAME, "Version"))))
    local api = API()
    if not api then
        root.Print(Boats.HasDockWatch() and "DockWatch is not ready yet" or "DockWatch is not installed")
        return
    end
    local ride = Ask(api, "GetCurrentRide")
    root.Print(("ride: %s"):format(type(ride) == "table"
        and ("to " .. tostring(ride.to) .. ", arrives in " .. tostring(ride.arrivesIn)) or "none"))
    local context = Ask(api, "GetPlayerContext")
    if type(context) == "table" then
        local at = type(context.atEndpoints) == "table" and table.concat(context.atEndpoints, ", ") or "?"
        root.Print(("DockWatch: aboard %s, at docks: %s"):format(tostring(context.riding), at ~= "" and at or "none"))
    end
    local ok, p1, p2, _, instance = pcall(UnitPosition, "player")
    local known = ok and not root.IsSecret(p1) and not root.IsSecret(p2) and not root.IsSecret(instance)
        and type(p1) == "number" and type(p2) == "number"
    local subzone = GetSubZoneText and GetSubZoneText()
    if root.IsSecret(subzone) then
        subzone = "(hidden)"
    end
    root.Print(("you: %s, area \"%s\""):format(
        known and ("%.0f, %.0f in %s"):format(p1, p2, tostring(instance)) or "position hidden",
        tostring(subzone)))
    local list = {}
    for _, d in pairs(DocksById(api)) do
        local pos = d.position
        local distance
        if known and type(pos) == "table" and pos.instanceId == instance and pos.x and pos.y then
            distance = math.sqrt((pos.x - p1) ^ 2 + (pos.y - p2) ^ 2)
        end
        if distance or d.name == subzone then
            list[#list + 1] = { d = d, distance = distance or math.huge }
        end
    end
    table.sort(list, function(a, b) return a.distance < b.distance end)
    for i = 1, math.min(3, #list) do
        local e = list[i]
        root.Print(("  dock %s (%s): %s"):format(tostring(e.d.name), tostring(e.d.id),
            e.distance < math.huge and ("%.0f yards"):format(e.distance) or "same area name"))
    end
    if #list == 0 then
        root.Print("  no dock on this continent")
    end
    local fine, text = pcall(Boats.Lines)
    if not fine then
        root.Print("error: " .. tostring(text))
    elseif #text == 0 then
        root.Print("shows: nothing")
    else
        for _, line in ipairs(text) do
            root.Print("shows: " .. line)
        end
    end
end

-- True if DockWatch is installed and loaded.
function Boats.HasDockWatch()
    return type(rawget(_G, "DockWatchAPI")) == "table"
end

root.OnModuleChanged("boats", function()
    Boats.Refresh()
end)

local events = CreateFrame("Frame")
events:RegisterEvent("PLAYER_LOGIN")
events:SetScript("OnEvent", function()
    local ok, err = pcall(Boats.Refresh)
    if not ok then
        root.Print("boat times: " .. tostring(err))
    end
end)
