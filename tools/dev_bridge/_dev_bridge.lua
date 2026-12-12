-- _dev_bridge.lua — development-only Lua bridge for REFramework.
-- NOT part of any released mod. Installed into reframework/autorun by `tools/ref.ps1 install-bridge`.
--
-- Protocol (all paths relative to reframework/data, the only place REFramework Lua may do file I/O):
--   _dev_bridge/in.lua        request. First line: "-- id: <id>" (optionally "-- fresh" on line 2).
--                             The client writes in.tmp and renames it, so we never read a half-written file.
--   _dev_bridge/out_<id>.json response: { id, ok, output = {lines}, result, error, elapsed_ms }
--   _dev_bridge/heartbeat.json written every ~2 s: game, REF version, frame count, time.
-- After reading a request the bridge truncates in.lua; the client deletes out_<id>.json once read.
--
-- Inside executed code these helpers are available (plus all REFramework globals):
--   print(...)            captured and returned to the client
--   T(name)               sdk.find_type_definition(name)
--   S(name)               sdk.get_managed_singleton(name)
--   dump(obj, [filter])   list fields/values of a managed object (filter = substring of field name)
--   methods(obj_or_td, [filter])  list methods of a type
--   session               persistent table shared across requests (globals you assign also persist)

local DIR = "_dev_bridge/"
local IN_FILE = DIR .. "in.lua"
local HEARTBEAT_FILE = DIR .. "heartbeat.json"
local POLL_FRAMES = 3
local HEARTBEAT_SECONDS = 2
local MAX_LINES = 2000

local frame = 0
local last_heartbeat = 0

local function safe(f, ...)
    local ok, v = pcall(f, ...)
    if ok then return v end
    return nil
end

local function ref_info()
    local r = reframework
    return {
        game = safe(function() return r:get_game_name() end),
        tag = safe(function() return r:get_tag() end),
        commit_count = safe(function() return r:get_commit_count() end),
        commit_hash = safe(function() return r:get_commit_hash() end),
    }
end

-- ── serialization ─────────────────────────────────────────────────────────────

local function managed_desc(v)
    local td = safe(function() return v:get_type_definition() end)
    if td == nil then return nil end
    local name = safe(function() return td:get_full_name() end) or "?"
    local addr = safe(function() return v:get_address() end)
    if addr then
        return string.format("<%s @0x%X>", name, addr)
    end
    return "<" .. name .. ">"
end

local serialize
serialize = function(v, depth, seen)
    depth = depth or 0
    seen = seen or {}
    local t = type(v)
    if t == "nil" or t == "boolean" or t == "number" then
        return tostring(v)
    elseif t == "string" then
        return string.format("%q", v)
    elseif t == "table" then
        if seen[v] then return "<cycle>" end
        if depth >= 3 then return "{...}" end
        seen[v] = true
        local parts, n = {}, 0
        local indent = string.rep("  ", depth + 1)
        for k, val in pairs(v) do
            n = n + 1
            if n > 200 then
                parts[#parts + 1] = indent .. "..."
                break
            end
            local key = type(k) == "string" and k or ("[" .. tostring(k) .. "]")
            parts[#parts + 1] = indent .. key .. " = " .. serialize(val, depth + 1, seen)
        end
        seen[v] = nil
        if #parts == 0 then return "{}" end
        return "{\n" .. table.concat(parts, ",\n") .. "\n" .. string.rep("  ", depth) .. "}"
    elseif t == "userdata" then
        return managed_desc(v) or ("<userdata " .. tostring(v) .. ">")
    else
        return "<" .. tostring(v) .. ">"
    end
end

local function fmt_args(...)
    local n = select("#", ...)
    local parts = {}
    for i = 1, n do
        local a = select(i, ...)
        parts[i] = type(a) == "string" and a or serialize(a)
    end
    return table.concat(parts, "\t")
end

-- ── helpers exposed to executed code ──────────────────────────────────────────

local function to_td(x)
    if type(x) == "string" then return sdk.find_type_definition(x) end
    local td = safe(function() return x:get_type_definition() end)
    if td then return td end
    return x
end

local function make_helpers(out)
    local h = {}
    h.T = function(name) return sdk.find_type_definition(name) end
    h.S = function(name) return sdk.get_managed_singleton(name) end

    h.dump = function(obj, filter)
        if obj == nil then out("dump: nil"); return end
        local td = to_td(obj)
        if td == nil then out("dump: no type definition"); return end
        out(managed_desc(obj) or tostring(obj))
        while td ~= nil do
            local tname = safe(function() return td:get_full_name() end) or "?"
            local fields = safe(function() return td:get_fields() end) or {}
            for _, f in ipairs(fields) do
                local fname = f:get_name()
                if filter == nil or fname:lower():find(filter:lower(), 1, true) then
                    local is_static = safe(function() return f:is_static() end)
                    local ftype = safe(function() return f:get_type():get_full_name() end) or "?"
                    local val
                    if is_static then
                        val = safe(function() return f:get_data(nil) end)
                    elseif type(obj) == "userdata" then
                        val = safe(function() return f:get_data(obj) end)
                    end
                    out(string.format("  %s%s : %s = %s   (%s)", is_static and "static " or "", fname, ftype, serialize(val, 2), tname))
                end
            end
            td = safe(function() return td:get_parent_type() end)
            if td and (td:get_full_name() == "System.Object" or td:get_full_name() == "via.clr.ManagedObject") then break end
        end
    end

    h.methods = function(obj, filter)
        local td = to_td(obj)
        if td == nil then out("methods: no type definition"); return end
        while td ~= nil do
            local tname = safe(function() return td:get_full_name() end) or "?"
            for _, m in ipairs(safe(function() return td:get_methods() end) or {}) do
                local mname = m:get_name()
                if filter == nil or mname:lower():find(filter:lower(), 1, true) then
                    local params = {}
                    for i, pt in ipairs(safe(function() return m:get_param_types() end) or {}) do
                        local pn = (safe(function() return m:get_param_names() end) or {})[i] or ("p" .. i)
                        params[#params + 1] = (safe(function() return pt:get_full_name() end) or "?") .. " " .. pn
                    end
                    local ret = safe(function() return m:get_return_type():get_full_name() end) or "?"
                    out(string.format("  %s%s %s(%s)   (%s)", m:is_static() and "static " or "", ret, mname, table.concat(params, ", "), tname))
                end
            end
            td = safe(function() return td:get_parent_type() end)
            if td and (td:get_full_name() == "System.Object" or td:get_full_name() == "via.clr.ManagedObject") then break end
        end
    end
    return h
end

-- ── execution ─────────────────────────────────────────────────────────────────

local session = {}
local env

local function new_env()
    session = {}
    env = setmetatable({ session = session }, { __index = _G })
end
new_env()

local function execute(id, source, fresh)
    if fresh then new_env() end
    local lines = {}
    local function out(s)
        if #lines < MAX_LINES then
            lines[#lines + 1] = s
        elseif #lines == MAX_LINES then
            lines[#lines + 1] = "... (output truncated)"
        end
    end
    env.print = function(...) out(fmt_args(...)) end
    for k, v in pairs(make_helpers(out)) do env[k] = v end

    local start = os.clock()
    -- Try as an expression first (REPL convenience), then as a chunk.
    local chunk, err = load("return " .. source, "=ref_exec", "t", env)
    if chunk == nil then
        chunk, err = load(source, "=ref_exec", "t", env)
    end

    local resp = { id = id, ok = false, output = lines }
    if chunk == nil then
        resp.error = "syntax error: " .. tostring(err)
    else
        local results = table.pack(xpcall(chunk, debug.traceback))
        if results[1] then
            resp.ok = true
            if results.n > 1 then
                local parts = {}
                for i = 2, results.n do parts[#parts + 1] = serialize(results[i]) end
                resp.result = table.concat(parts, "\t")
            end
        else
            resp.error = tostring(results[2])
        end
    end
    resp.elapsed_ms = math.floor((os.clock() - start) * 1000 + 0.5)

    local okj, encoded = pcall(json.dump_string, resp, 0)
    if not okj or encoded == nil then
        encoded = json.dump_string({ id = id, ok = false, output = {}, error = "bridge: could not encode response: " .. tostring(encoded) }, 0)
    end
    local f = io.open(DIR .. "out_" .. id .. ".json", "w")
    if f then
        f:write(encoded)
        f:close()
    end
end

local function poll()
    local f = io.open(IN_FILE, "r")
    if f == nil then return end
    local source = f:read("a")
    f:close()
    if source == nil or source == "" then return end

    -- consume the request
    local w = io.open(IN_FILE, "w")
    if w then w:close() end

    local id = source:match("^%-%- id: ([%w_%-]+)")
    if id == nil then
        log.warn("[dev_bridge] request without id ignored")
        return
    end
    local fresh = source:find("\n%-%- fresh", 1, false) ~= nil
    -- strip the header lines so line numbers in errors match the user's code
    source = source:gsub("^%-%- id:[^\n]*\n", "", 1):gsub("^%-%- fresh\n", "", 1)
    log.info("[dev_bridge] exec " .. id)
    execute(id, source, fresh)
end

local function heartbeat()
    local now = os.time()
    if now - last_heartbeat < HEARTBEAT_SECONDS then return end
    last_heartbeat = now
    local info = ref_info()
    info.time = now
    info.frame = frame
    local f = io.open(HEARTBEAT_FILE, "w")
    if f then
        f:write(json.dump_string(info, 0))
        f:close()
    end
end

-- make sure the directory exists (json.dump_file creates intermediate dirs)
json.dump_file(DIR .. "started.json", { info = ref_info(), time = os.time() })
log.info("[dev_bridge] started")

re.on_frame(function()
    frame = frame + 1
    if frame % POLL_FRAMES == 0 then
        local ok, err = pcall(poll)
        if not ok then log.error("[dev_bridge] poll failed: " .. tostring(err)) end
    end
    pcall(heartbeat)
end)
