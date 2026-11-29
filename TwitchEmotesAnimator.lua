-- Animated emotes are sprite sheets; TwitchEmotes_animation_metadata
-- (Emotes.lua) maps each sheet's texture path to its frame layout. ClassicAPI's
-- inline-texture renderer supports the extended
-- |Tpath:w:h:0:0:imgW:imgH:left:right:top:bottom|t form (sprite-sheet crop), so
-- we animate by re-SetText-ing each visible FontString ~30fps with the current
-- frame's crop. On 1.12 a ScrollingMessageFrame's visible lines are real
-- CSimpleFontStrings exposed as the ChatFrame's FontString regions, so they can
-- be rewritten in place — the same way the retail TwitchEmotesAnimator does it.

local TWITCHEMOTES_T = 0
local sinceUpdate = 0

local function GetCurrentFrameNum(animdata)
    if animdata.pingpong then
        local v = math.floor((TWITCHEMOTES_T * animdata.framerate) % ((animdata.nFrames * 2) - 1))
        if v > animdata.nFrames then
            v = animdata.nFrames - (v % animdata.nFrames)
        end
        return v
    end
    return math.floor((TWITCHEMOTES_T * animdata.framerate) % animdata.nFrames)
end

-- Frames run row-major across however many columns the sheet is wide, since a
-- run longer than 32 frames outgrows the 1024px decode scratch as one strip.
-- Older sheets are packed more densely than that: before ClassicAPI's texture
-- dimension gate a sheet skinnier than 16:1 drew nothing, so runs wrapped at 16
-- frames. Deriving the column count from the sheet handles either.
local function GetFrameRect(animdata, framenum)
    local cols = math.floor(animdata.imageWidth / animdata.frameWidth)
    if cols < 1 then cols = 1 end
    local left = (framenum % cols) * animdata.frameWidth
    local top = math.floor(framenum / cols) * animdata.frameHeight
    return left, left + animdata.frameWidth, top, top + animdata.frameHeight
end

-- Crop a Texture (not inline text) to its animdata's current frame.
local function CropToCurrentFrame(tex, animdata)
    local left, right, top, bottom = GetFrameRect(animdata, GetCurrentFrameNum(animdata))
    tex:SetTexCoord(left / animdata.imageWidth, right / animdata.imageWidth,
                    top / animdata.imageHeight, bottom / animdata.imageHeight)
end

-- The crop bounds are texel offsets, so emit them as integers rather than
-- letting a float from the frame maths stringify into the payload.
local function BuildFrameString(imagepath, animdata, framenum, size)
    local left, right, top, bottom = GetFrameRect(animdata, framenum)
    return ("|T%s:%d:%d:0:0:%d:%d:%d:%d:%d:%d|t"):format(imagepath, size, size,
                         animdata.imageWidth, animdata.imageHeight,
                         left, right, top, bottom)
end

-- Every frame's escape string is built once and kept, so steady-state
-- animation formats nothing. The set is bounded: sizes x sheets x frames.
-- Kept strings also make the engine's GetText() result and the gsub captures
-- below hit Lua's string table instead of allocating.
local frameStrings = {}  -- size -> animdata -> framenum -> escape string

local function GetFrameString(imagepath, animdata, size)
    local bySheet = frameStrings[size]
    if not bySheet then
        bySheet = {}
        frameStrings[size] = bySheet
    end
    local byFrame = bySheet[animdata]
    if not byFrame then
        byFrame = {}
        bySheet[animdata] = byFrame
    end
    local framenum = GetCurrentFrameNum(animdata)
    local str = byFrame[framenum]
    if not str then
        str = BuildFrameString(imagepath, animdata, framenum, size)
        byFrame[framenum] = str
    end
    return str
end

local EMOTE_PREFIX = "|TInterface\\AddOns\\TwitchEmotes\\Emotes"
local EMOTE_PATTERN = "(|T(Interface\\AddOns\\TwitchEmotes\\Emotes[^:|]-%.tga)[^|]*|t)"

-- One gsub pass per line with a file-scope replacer, so no closure is made
-- per call. ClassicAPI's gsub deletes a match whose replacer returns nil, so
-- a static emote returns its own escape to stay in the text.
local replaceSize
local function ReplaceEmote(escape, imagepath)
    local animdata = TwitchEmotes_animation_metadata[imagepath]
    if not animdata then return escape end
    return GetFrameString(imagepath, animdata, replaceSize)
end

-- Rewrite every animated emote escape in the fontstring to its current frame.
local function UpdateFontString(fontstring, size)
    local txt = fontstring:GetText()
    if not txt or not txt:find(EMOTE_PREFIX, 1, true) then return end
    replaceSize = size
    local newTxt = txt:gsub(EMOTE_PATTERN, ReplaceEmote)
    -- Strings are interned, so this is a pointer compare: no frame moved on.
    if newTxt ~= txt then
        fontstring:SetText(newTxt)
    end
end

-- Regions are never destroyed, so an unchanged count means an unchanged set.
-- The FontString list is rebuilt only when a frame gains regions (a chat frame
-- resized to show more lines), not every tick.
local fontStringLists = {}  -- frame -> { numRegions = n, fontstrings... }

local function GetFontStrings(frame)
    local n = frame:GetNumRegions()
    local list = fontStringLists[frame]
    if not list or list.numRegions ~= n then
        list = { numRegions = n }
        for _, region in ipairs({ frame:GetRegions() }) do
            if region:GetObjectType() == "FontString" then
                table.insert(list, region)
            end
        end
        fontStringLists[frame] = list
    end
    return list
end

local anim = CreateFrame("Frame")
anim:SetScript("OnUpdate", function(self, elapsed)
    TWITCHEMOTES_T = TWITCHEMOTES_T + elapsed
    sinceUpdate = sinceUpdate + elapsed
    if sinceUpdate < 0.033 then return end   -- ~30fps
    sinceUpdate = 0

    for i = 1, (NUM_CHAT_WINDOWS or 10) do
        local cf = _G["ChatFrame" .. i]
        if cf and cf:IsShown() then
            for _, fs in ipairs(GetFontStrings(cf)) do
                UpdateFontString(fs, 28)
            end
        end
    end

    -- Autocomplete suggestion icons are Textures, not inline text: crop each
    -- animated one's current frame via SetTexCoord.
    local ac = TwitchEmotesACPopup
    if ac and ac:IsShown() and ac.btns then
        for _, b in ipairs(ac.btns) do
            if b:IsShown() and b.animdata then
                CropToCurrentFrame(b.ico, b.animdata)
            end
        end
    end

    -- Open dropdown menus: emote rows are inline-text FontStrings.
    for level = 1, (UIDROPDOWNMENU_MAXLEVELS or 3) do
        local list = _G["DropDownList" .. level]
        if list and list:IsShown() then
            for i = 1, (UIDROPDOWNMENU_MAXBUTTONS or 40) do
                local btn = _G["DropDownList" .. level .. "Button" .. i]
                if btn and btn:IsShown() then
                    local fs = btn:GetFontString()
                    if fs then UpdateFontString(fs, 28) end
                end
            end
        end
    end

    -- Chat bubbles: our own overlay FontString carries the emote text. The
    -- overlays are listed once at creation; GetAllChatBubbles() would build a
    -- new table every tick.
    for _, ov in ipairs(TwitchEmotes_bubbleOverlays) do
        if ov:IsVisible() then
            UpdateFontString(ov, 28)
        end
    end

    -- Stats screen: featured emotes are Textures; the sent/seen lists are
    -- inline-text FontString regions of the frame.
    local sw = TwitchEmotesStatsFrame
    if sw and sw:IsShown() then
        if sw.topSentTex and sw.topSentTex.animdata then CropToCurrentFrame(sw.topSentTex, sw.topSentTex.animdata) end
        if sw.topSeenTex and sw.topSeenTex.animdata then CropToCurrentFrame(sw.topSeenTex, sw.topSeenTex.animdata) end
        for _, fs in ipairs(GetFontStrings(sw)) do
            UpdateFontString(fs, 16)
        end
    end
end)
