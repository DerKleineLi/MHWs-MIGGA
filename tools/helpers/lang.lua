-- lang: UI language that follows the game's text language
-- requires: core

-- app.LanguageDef.LANGUAGE_APP value -> UI language code
local app_language_to_code = {}
do
    local names = {
        ENGLISH = "en",
        JAPANESE = "jp",
        FRENCH = "fr",
        SIMPLELIFIED_CHINESE = "zh",
        TRANSITIONAL_CHINESE = "zh",
    }
    for name, language in pairs(H.enum("app.LanguageDef.LANGUAGE_APP")) do
        if names[name] then
            app_language_to_code[language] = names[name]
        end
    end
end

local get_text_language_method = nil
do
    local option_util = sdk.find_type_definition("app.OptionUtil")
    get_text_language_method = option_util and option_util:get_method("getTextLanguage()")
end

-- the game's text language as a code ("en", "zh", "jp", "fr"), "en" if unknown
function H.game_language()
    if not get_text_language_method then return "en" end
    local ok, language = pcall(get_text_language_method.call, get_text_language_method, nil)
    return ok and app_language_to_code[language] or "en"
end

-- setting: "auto" or a code; texts: { en = {...}, zh = {...} } -> the code to use
function H.ui_language(setting, texts)
    local code = setting
    if code == nil or code == "auto" then
        code = H.game_language()
    end
    if texts[code] then return code end
    return "en"
end
