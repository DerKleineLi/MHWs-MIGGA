-- core: master hunter, enums
-- requires:

-- static enum fields of a type -> { NAME = value }
function H.enum(type_name)
    local values = {}
    local td = sdk.find_type_definition(type_name)
    if not td then return values end
    for _, field in ipairs(td:get_fields()) do
        if field:is_static() then
            local ok, value = pcall(field.get_data, field, nil)
            if ok and type(value) == "number" then values[field:get_name()] = value end
        end
    end
    return values
end

function H.master_player()
    local player_manager = sdk.get_managed_singleton("app.PlayerManager")
    return player_manager and player_manager:getMasterPlayer()
end

-- the HunterCharacter of the local player
function H.master_hunter()
    local player = H.master_player()
    return player and player:get_Character()
end
