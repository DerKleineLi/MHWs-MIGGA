-- core: master hunter, enums
-- requires:

-- static enum fields of a type -> { NAME = value }
function H.enum(type_name)
    local values = {}
    local enum_type = sdk.find_type_definition(type_name)
    if not enum_type then return values end
    for _, field in ipairs(enum_type:get_fields()) do
        if field:is_static() then
            local ok, number = pcall(field.get_data, field, nil)
            if ok and type(number) == "number" then
                values[field:get_name()] = number
            end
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
