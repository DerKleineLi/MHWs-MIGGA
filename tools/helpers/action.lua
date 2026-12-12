-- action: read the current action, find actions by class name, change action
-- requires: core

H.LAYER_BASE = 0
H.LAYER_SUB = 1

local ACTION_ID_TYPE = sdk.find_type_definition("ace.ACTION_ID")

local function controller(hunter, layer)
    if layer == H.LAYER_SUB then return hunter:get_SubActionController() end
    return hunter:get_BaseActionController()
end

-- class name -> list of {category, index}, rebuilt when the action list object or the weapon
-- changes (switching weapons refills the same list object), and when a lookup misses (at most
-- once a second): built right after loading into the game, the list can still be unfilled
local name_index = {}
local REBUILD_AFTER = 1.0 -- seconds between rebuilds after a miss

local function names(layer, refresh)
    layer = layer or H.LAYER_BASE
    local hunter = H.master_hunter()
    local list = hunter and controller(hunter, layer):get_field("_ActionList")
    if not list then return nil end
    local weapon = hunter:get_WeaponType()
    local index = name_index[layer]
    if index and index.addr == list:get_address() and index.weapon == weapon
        and not (refresh and os.clock() - index.built >= REBUILD_AFTER) then
        return index
    end

    index = { addr = list:get_address(), weapon = weapon, built = os.clock(), by_name = {}, by_id = {} }
    for category = 0, list:call("get_Count") - 1 do
        local actions = list:call("get_Item", category)
        for i = 0, (actions and actions:get_size() or 0) - 1 do
            local action = actions:get_element(i)
            if action then
                local name = action:get_type_definition():get_full_name()
                index.by_name[name] = index.by_name[name] or {}
                table.insert(index.by_name[name], { category, i })
                index.by_id[category .. ":" .. i] = name
            end
        end
    end
    name_index[layer] = index
    return index
end

-- current action of the master hunter: category, index
function H.get_action(layer)
    local hunter = H.master_hunter()
    if not hunter then return nil end
    local id = controller(hunter, layer):get_CurrentActionID()
    return id:get_field("_Category"), id:get_field("_Index")
end

-- class full name of an action, e.g. "app.Wp10Action.cBatonVSlash"
function H.action_name(category, index, layer)
    local key = category .. ":" .. index
    local index_table = names(layer)
    if index_table and not index_table.by_id[key] and category >= 0 then
        index_table = names(layer, true)
    end
    return index_table and index_table.by_id[key]
end

-- class full name -> category, index (nth: which one if the class is used twice, default 1)
function H.find_action(name, layer, nth)
    local index_table = names(layer)
    if index_table and not index_table.by_name[name] then
        index_table = names(layer, true)
    end
    local ids = index_table and index_table.by_name[name]
    local id = ids and ids[nth or 1]
    if not id then return nil end
    return id[1], id[2]
end

-- class full names of every action of the current weapon on a layer, sorted
function H.action_names(layer)
    local index_table = names(layer)
    local list = {}
    for name in pairs(index_table and index_table.by_name or {}) do
        list[#list + 1] = name
    end
    table.sort(list)
    return list
end

-- the action object (e.g. app.Wp10Action.cBatonMoveAttack) for reading its data
function H.action_object(category, index, layer)
    local hunter = H.master_hunter()
    local list = hunter and controller(hunter, layer):get_field("_ActionList")
    local actions = list and category < list:call("get_Count") and list:call("get_Item", category)
    if not actions or index >= actions:get_size() then return nil end
    return actions:get_element(index)
end

-- action: class name or {category, index} -> category, index
function H.resolve_action(action, layer)
    if type(action) == "string" then return H.find_action(action, layer) end
    if type(action) == "table" then return action[1], action[2] end
    return nil
end

-- is the master hunter in this action (class name or {category, index})?
function H.is_action(action, layer)
    local category, index = H.get_action(layer)
    if category == nil then return false end
    if type(action) == "string" then return H.action_name(category, index, layer) == action end
    return action[1] == category and action[2] == index
end

-- request an action for the master hunter (class name or {category, index}).
-- The game starts it on a following update, together with its own motion.
function H.change_action(action, layer)
    local hunter = H.master_hunter()
    local category, index = H.resolve_action(action, layer)
    if not (hunter and category) then return false end
    local id = ValueType.new(ACTION_ID_TYPE)
    sdk.set_native_field(id, ACTION_ID_TYPE, "_Category", category)
    sdk.set_native_field(id, ACTION_ID_TYPE, "_Index", index)
    hunter:call("changeActionRequest(app.AppActionDef.LAYER, ace.ACTION_ID, System.Boolean)",
        layer or H.LAYER_BASE, id, true)
    return true
end
