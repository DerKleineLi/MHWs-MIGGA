-- insect: the master hunter's kinsect (insect glaive), its actions by class name
-- requires: core

-- the app.Wp10Insect of the local player, nil when not using an insect glaive
function H.master_insect()
    local hunter = H.master_hunter()
    if not hunter or hunter:get_WeaponType() ~= 10 then return nil end
    return hunter:get_Wp10Insect()
end

local INSECT_ACTION_ID_TYPE = sdk.find_type_definition("ace.ACTION_ID")

-- class name -> {category, index} (the first one when a class is used twice, e.g. cBack: ordered
-- recall first, auto recall second), rebuilt when the kinsect's action list object changes, and
-- when a lookup misses (at most once a second): built right after loading into the game, the
-- list can still be unfilled (that left every kinsect action "not found" until a script reset)
local insect_index = { addr = nil, built = 0, by_name = {}, by_id = {} }
local REBUILD_AFTER = 1.0 -- seconds between rebuilds after a miss

local function insect_names(insect, refresh)
    local controller = insect and insect:call("get_ActionController")
    local list = controller and controller:get_field("_ActionList")
    if not list then return nil end
    if insect_index.addr == list:get_address()
        and not (refresh and os.clock() - insect_index.built >= REBUILD_AFTER) then
        return insect_index
    end

    local index = { addr = list:get_address(), built = os.clock(), by_name = {}, by_id = {} }
    for category = 0, list:call("get_Count") - 1 do
        local actions = list:call("get_Item", category)
        for i = 0, (actions and actions:get_size() or 0) - 1 do
            local action = actions:get_element(i)
            if action then
                local name = action:get_type_definition():get_full_name()
                index.by_name[name] = index.by_name[name] or { category, i } -- first one if used twice
                index.by_id[category .. ":" .. i] = name
            end
        end
    end
    insect_index = index
    return index
end

-- class full name of a kinsect action id, e.g. "app.Wp10InsectAction.cIdle"
function H.insect_action_name(category, index)
    local key = category .. ":" .. index
    local names = insect_names(H.master_insect())
    if names and not names.by_id[key] and category >= 0 then
        names = insect_names(H.master_insect(), true)
    end
    return names and names.by_id[key]
end

-- class full name of the kinsect's current action
function H.insect_action()
    local insect = H.master_insect()
    local controller = insect and insect:call("get_ActionController")
    if not controller then return nil end
    local id = controller:get_CurrentActionID()
    return H.insect_action_name(id:get_field("_Category"), id:get_field("_Index"))
end

-- class full name -> category, index (nil if the kinsect has no such action)
function H.find_insect_action(name)
    local index = insect_names(H.master_insect())
    if index and not index.by_name[name] then
        index = insect_names(H.master_insect(), true)
    end
    local id = index and index.by_name[name]
    if not id then return nil end
    return id[1], id[2]
end

-- ask the kinsect to start an action (class full name), like the game does
function H.change_insect_action(name)
    local insect = H.master_insect()
    local category, index = H.find_insect_action(name)
    if not (insect and category) then return false end
    local id = ValueType.new(INSECT_ACTION_ID_TYPE)
    sdk.set_native_field(id, INSECT_ACTION_ID_TYPE, "_Category", category)
    sdk.set_native_field(id, INSECT_ACTION_ID_TYPE, "_Index", index)
    insect:call("requestChangeAction(ace.ACTION_ID, System.Boolean)", id, true)
    return true
end
