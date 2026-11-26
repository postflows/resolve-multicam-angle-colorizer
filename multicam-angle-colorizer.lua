-- ================================================
-- Multicam Angle Colorizer
-- Part of PostFlows toolkit for DaVinci Resolve
-- https://github.com/postflows
-- ================================================

--[[
    Multicam Angle Colorizer

    Purpose:
    Colorize multicam timeline clips based on detected camera/angle index from clip names.
    Supports both video and audio tracks from multicam sources.

    UI:
    - Lists detected angles (up to 10 visible rows) with a checkbox, angle ComboBox, and color ComboBox.
    - Checked angles are colorized; unchecked angles are skipped.
    - Default: all found angles checked, unique colors from the palette (same as former Automatic).
    - Uncheck some angles to color only the selected ones (covers former Manual / Individual).
    - If more than 10 angles are found, pick any angle from the dropdown on a visible row.

    Features:
    - Only Multicam clips are processed. Timeline items whose source is not
      a Multicam clip (titles, generators, adjustment clips, Fusion comps,
      overlays, regular media, compound clips) are ignored: they never
      appear in the angle list and are never colorized.
    - Automatically detects angles from clip names using a layered strategy:
      * "<Multicam clip name> - <Angle name>" - the naming Resolve produces
        when angle naming mode is Angle/Camera/Clip/File. Everything after
        the first " - " is used as the angle name candidate, whatever it
        happens to be ("Angle 2", "Cam Left", "Drone", position/operator
        names, etc). Falls back to the whole clip name when there's no
        " - " separator (plain per-track naming: "Cam2", "Wide").
      * If that candidate text contains a known numbered keyword (Angle N,
        Cam N, Video N, Audio N, AN), the NUMBER becomes the grouping key -
        so "Angle 2", "Cam 2" and "Audio 2" are recognized as the same
        angle even though the wording differs. Otherwise the candidate
        text itself (case-insensitive) is the grouping key, which is what
        makes arbitrary/positional names ("Wide", "Close", "Stage Left")
        work alongside numbered ones on the same timeline.
    - Works with both video and audio tracks, merged into a single list.
      A fixed audio track that doesn't switch angle in sync with video
      (e.g. one continuous mix from a single camera) still lines up with
      the matching video angle when they share a camera/angle number.
    - Dynamic UI that adapts to number of found angles, showing the
      actual detected angle names (not just "Angle N").
    - Supports up to 16 Resolve clip colors

    Author: Sergey Knyazkov (sergey.kniazkov@gmail.com)
    Version: 1.4

    Notes:
    - This script runs inside DaVinci Resolve (Lua).
    - Non-numbered angle names are grouped by exact trimmed text (case-
      insensitive); clips named e.g. "Wide_01" and "Wide_02" are treated
      as different angles unless they share the exact same name.
]]


local resolve = Resolve()
local projectManager = resolve and resolve:GetProjectManager() or nil
local project = projectManager and projectManager:GetCurrentProject() or nil
local timeline = project and project:GetCurrentTimeline() or nil

if not resolve then
    print("[Error] Resolve() object is not available")
    return
end

if not project then
    print("[Error] No project open")
    return
end

if not timeline then
    print("[Error] No active timeline")
    return
end

-- Debug mode
local DEBUG_MODE = false
local function debugPrint(...)
    if DEBUG_MODE then
        print("[Debug]", ...)
    end
end

-- Color list (Resolve clip color names - from DaVinci Resolve palette)
local ALL_COLORS = {
    "Orange", "Apricot", "Yellow", "Lime", "Olive", "Green",
    "Teal", "Navy", "Blue", "Purple", "Violet", "Pink",
    "Tan", "Beige", "Brown", "Chocolate"
}

-- Maximum number of angles to display at once
local MAX_DISPLAYED_ANGLES = 10

-- Default colors per angle index (1-based)
local DEFAULT_ANGLE_COLORS = {
    [1] = "Orange",
    [2] = "Green",
    [3] = "Yellow",
    [4] = "Blue",
    [5] = "Purple",
    [6] = "Teal",
    [7] = "Pink",
    [8] = "Brown"
}

----------------------------------------------------------------------
-- Angle detection based on clip name
----------------------------------------------------------------------

local function trim(s)
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

-- Extracts the "raw" angle name from a clip name, using a layered
-- strategy so the script works regardless of naming convention:
--
-- Tier 1 - "<Multicam clip name> - <Angle name>"
--   This is how DaVinci Resolve names cut multicam angles once the
--   angle naming mode is set to Angle/Camera/Clip/File: the multicam
--   clip's own name, then " - ", then the original angle's name -
--   whatever that happens to be ("Angle 2", "Cam Left", "Drone",
--   the operator's name, etc). We split on the FIRST " - " and take
--   everything after it verbatim, so no assumption about the angle
--   name's content (digits or not) is needed.
--
-- Tier 2 - fallback: the whole clip name, trimmed. Used when there's
--   no " - " separator at all (plain per-track naming, standalone
--   clips: "Cam2", "Wide", "Video 1", etc).
local function extractRawAngleName(name)
    if not name or name == "" then
        return nil
    end

    local afterDash = name:match("^.-%s%-%s(.+)$")
    if afterDash and trim(afterDash) ~= "" then
        return trim(afterDash)
    end

    local whole = trim(name)
    if whole ~= "" then
        return whole
    end
    return nil
end

-- If the candidate angle text contains one of the common numbered
-- keywords ("Angle 2", "Cam2", "Video 3", "Audio 3", "A4"...), returns
-- that number. This is what lets a fixed audio track named e.g.
-- "Audio 3" be recognized as the SAME angle as a video cut named
-- "Angle 3" or "Cam 3" - they share a camera/angle number even though
-- the wording differs, which is the common case when audio doesn't
-- switch angle in sync with video.
local function extractNumericToken(candidate)
    local lower = string.lower(candidate)
    local n = lower:match("angle[%s%-%_]*(%d+)")
    if not n then n = lower:match("cam[%s%-%_]*(%d+)") end
    if not n then n = lower:match("video[%s%-%_]*(%d+)") end
    if not n then n = lower:match("audio[%s%-%_]*(%d+)") end
    if not n then
        n = lower:match("[_%-%s]a(%d+)")
        if not n then
            n = lower:match("^a(%d+)")
        end
    end
    if n then
        return tonumber(n)
    end
    return nil
end

-- Canonical grouping key for a candidate angle text: "#N" when a known
-- numbered keyword is found (unifying Angle/Cam/Video/Audio N regardless
-- of wording), otherwise the lower-cased candidate text itself.
local function keyForCandidate(candidate)
    local num = extractNumericToken(candidate)
    if num then
        return "#" .. tostring(num)
    end
    return string.lower(candidate)
end

-- Returns (key, display) for a clip name, or nil if nothing detected.
-- `key` is used for grouping/matching (numeric-unified where possible).
-- `display` preserves the original candidate text for the UI.
local function detectAngle(name)
    local candidate = extractRawAngleName(name)
    if not candidate then
        return nil, nil
    end
    return keyForCandidate(candidate), candidate
end

----------------------------------------------------------------------
-- Core coloring logic
----------------------------------------------------------------------

----------------------------------------------------------------------
-- Multicam-only filter
--
-- Only timeline items whose source (Media Pool item) is a Multicam clip
-- are considered. Everything else is ignored completely - it is neither
-- used for angle detection nor colorized:
--   * titles, generators, adjustment clips, Fusion comps/titles
--     (these have no Media Pool item at all)
--   * regular media: video, stills, overlays, music, SFX, etc.
--     (Media Pool item exists, but its Type is not "Multicam")
--   * compound clips / nested timelines
----------------------------------------------------------------------

-- mediaPoolItemUniqueId -> { isMulticam = bool, typeText = string }
local mediaItemInfoCache = {}
-- typeText -> count, for items that were skipped (diagnostics only)
local skippedTypes = {}
local warnedNoMulticam = false

local function readMediaItemType(mpi)
    local parts = {}
    for _, prop in ipairs({"Type", "Clip Type"}) do
        local ok, value = pcall(function() return mpi:GetClipProperty(prop) end)
        if ok and type(value) == "string" and value ~= "" then
            table.insert(parts, value)
        end
    end
    return table.concat(parts, " / ")
end

local function typeTextIsMulticam(typeText)
    local lower = string.lower(typeText or "")
    -- "Multicam", "Multicam Clip", "Multi-cam", "Multi Cam" ...
    return lower:find("multi[%s%-_]*cam") ~= nil
end

-- Returns true if the timeline item is a cut of a Multicam clip.
local function isMulticamTimelineItem(clip)
    local okMpi, mpi = pcall(function() return clip:GetMediaPoolItem() end)
    if not okMpi or not mpi then
        -- Title / generator / adjustment clip / Fusion comp: not a multicam
        debugPrint("skip (no media pool item):", clip:GetName())
        return false
    end

    local okId, uid = pcall(function() return mpi:GetUniqueId() end)
    local cacheKey = okId and uid or nil

    local info = cacheKey and mediaItemInfoCache[cacheKey] or nil
    if not info then
        local typeText = readMediaItemType(mpi)
        info = { isMulticam = typeTextIsMulticam(typeText), typeText = typeText }
        if cacheKey then
            mediaItemInfoCache[cacheKey] = info
        end
    end

    if not info.isMulticam then
        local label = (info.typeText ~= "" and info.typeText) or "(unknown)"
        skippedTypes[label] = (skippedTypes[label] or 0) + 1
        debugPrint("skip (type '" .. label .. "'):", clip:GetName())
    end

    return info.isMulticam
end

-- Calls callback(clip) for every multicam timeline item on all video and
-- audio tracks. Returns the number of multicam items visited.
local function forEachMulticamItem(callback)
    local visited = 0
    skippedTypes = {}

    for _, trackType in ipairs({"video", "audio"}) do
        local trackCount = timeline:GetTrackCount(trackType)

        for trackIndex = 1, trackCount do
            local clips = timeline:GetItemListInTrack(trackType, trackIndex)
            if clips then
                for _, clip in ipairs(clips) do
                    if isMulticamTimelineItem(clip) then
                        visited = visited + 1
                        callback(clip)
                    end
                end
            end
        end
    end

    -- Diagnostics: nothing recognized as multicam, but there is other media.
    -- Helps to see how Resolve reports the clip type on this setup.
    if visited == 0 and not warnedNoMulticam then
        local lines = {}
        for typeText, count in pairs(skippedTypes) do
            table.insert(lines, string.format("%s x%d", typeText, count))
        end
        if #lines > 0 then
            table.sort(lines)
            warnedNoMulticam = true
            print("[Warning] No multicam clips found on the timeline. Skipped clip types: "
                .. table.concat(lines, "; "))
        end
    end

    return visited
end

local function collectAnglesOnTimeline()
    local anglesFound = {}     -- key -> true
    local displayNames = {}    -- key -> display text (first one seen wins)

    forEachMulticamItem(function(clip)
        local name = clip:GetName()
        local key, display = detectAngle(name)
        if key then
            anglesFound[key] = true
            if not displayNames[key] then
                displayNames[key] = display
            end
        end
    end)

    return anglesFound, displayNames
end

-- Natural-ish sort key: if the angle key ends or starts with a number,
-- sort by that number first ("angle 2" before "angle 10"), otherwise
-- fall back to plain alphabetical order.
local function naturalSortNumber(key)
    local hashNum = key:match("^#(%d+)$")
    if hashNum then
        return tonumber(hashNum)
    end
    local n = key:match("(%d+)%s*$") or key:match("^%s*(%d+)")
    return tonumber(n)
end

-- Get sorted list of found angle keys, plus their display names.
local function getFoundAnglesList()
    local anglesFound, displayNames = collectAnglesOnTimeline()
    local anglesList = {}
    for key, _ in pairs(anglesFound) do
        table.insert(anglesList, key)
    end
    table.sort(anglesList, function(a, b)
        local an, bn = naturalSortNumber(a), naturalSortNumber(b)
        if an and bn and an ~= bn then
            return an < bn
        elseif an and not bn then
            return true
        elseif bn and not an then
            return false
        else
            return a < b
        end
    end)
    return anglesList, displayNames
end

-- Placeholder keys/display names used when nothing was detected on the
-- timeline yet (e.g. window just opened, or no matching clips found).
local function buildPlaceholderAngles()
    local keys, displayNames = {}, {}
    for i = 1, MAX_DISPLAYED_ANGLES do
        local key = string.format("angle %d", i)
        table.insert(keys, key)
        displayNames[key] = string.format("Angle %d", i)
    end
    return keys, displayNames
end

-- Build automatic color map for found angles without repeats (until ALL_COLORS is exhausted)
-- Preferred colors (DEFAULT_ANGLE_COLORS) are assigned by POSITION in the
-- sorted found-angles list (1st detected angle, 2nd, ...), since angles
-- are now arbitrary strings rather than the numeric index they used to be.
local function buildAutomaticAngleColorMap()
    local foundAngles, displayNames = getFoundAnglesList()
    debugPrint("buildAutomaticAngleColorMap: foundAngles count =", #foundAngles)
    if #foundAngles == 0 then
        foundAngles, displayNames = buildPlaceholderAngles()
    end

    local map = {}
    local used = {} -- colorName -> true
    local paletteIndex = 1

    local function nextUnusedColor()
        -- First try to find an unused color in ALL_COLORS
        for _ = 1, #ALL_COLORS do
            local c = ALL_COLORS[paletteIndex]
            paletteIndex = (paletteIndex % #ALL_COLORS) + 1
            if not used[c] then
                return c
            end
        end
        -- If we have more angles than colors, allow repeats (stable cycling)
        local c = ALL_COLORS[paletteIndex]
        paletteIndex = (paletteIndex % #ALL_COLORS) + 1
        return c
    end

    for i, angle in ipairs(foundAngles) do
        local preferred = DEFAULT_ANGLE_COLORS[i]
        local chosen = nil

        if preferred and not used[preferred] then
            chosen = preferred
        else
            chosen = nextUnusedColor()
        end

        map[angle] = chosen
        used[chosen] = true
    end

    debugPrint("buildAutomaticAngleColorMap: returning map with", #foundAngles, "angles")
    return map, displayNames
end

-- Reads the UI rows and builds { angleKey -> colorName }. angleKey is the
-- lower-cased combo box text, matching the key produced by detectAngle().
local function buildAngleColorMapFromUI(itm)
    local map = {}

    for rowIndex = 1, MAX_DISPLAYED_ANGLES do
        local row = itm["AngleRow" .. rowIndex]
        local enableBox = itm["AngleEnable" .. rowIndex]
        local angleCombo = itm["AngleNumber" .. rowIndex]
        local colorCombo = itm["AngleColor" .. rowIndex]

        if row and not row.Hidden and enableBox and enableBox.Checked and angleCombo and colorCombo then
            local selectedAngle = angleCombo.CurrentText
            local selectedColor = colorCombo.CurrentText

            if selectedAngle and selectedAngle ~= "" and selectedColor and selectedColor ~= "" then
                local angleKey = keyForCandidate(trim(selectedAngle))
                map[angleKey] = selectedColor
            end
        end
    end

    debugPrint("buildAngleColorMapFromUI: mapped angles")
    return map
end

local function dumpAngleColorMapToConsole(angleColorMap)
    if not angleColorMap then
        return
    end

    local angles = {}
    for angle, _ in pairs(angleColorMap) do
        table.insert(angles, angle)
    end
    table.sort(angles)

    local colorToAngles = {}
    local usedColors = {}

    for _, angle in ipairs(angles) do
        local color = angleColorMap[angle]
        if color and color ~= "" then
            usedColors[color] = true
            if not colorToAngles[color] then
                colorToAngles[color] = {}
            end
            table.insert(colorToAngles[color], angle)
        end
    end

    local uniqueColorCount = 0
    for _, _ in pairs(usedColors) do
        uniqueColorCount = uniqueColorCount + 1
    end

    print("[Info] Angle -> Color mapping:")
    for _, angle in ipairs(angles) do
        print(string.format("[Info]   %s -> %s", tostring(angle), tostring(angleColorMap[angle])))
    end

    local hasDuplicates = false
    for color, a in pairs(colorToAngles) do
        if #a > 1 then
            hasDuplicates = true
            table.sort(a)
            local parts = {}
            for _, v in ipairs(a) do
                table.insert(parts, tostring(v))
            end
            print(string.format("[Warning] Duplicate color '%s' for angles: %s", color, table.concat(parts, ", ")))
        end
    end

    if #angles > #ALL_COLORS then
        print(string.format("[Warning] %d angles detected but only %d colors available; repeats are unavoidable.", #angles, #ALL_COLORS))
    elseif hasDuplicates then
        print("[Warning] Duplicate colors detected; pick different colors or uncheck extra angles.")
    end

    print(string.format("[Info] %d angles mapped using %d unique colors.", #angles, uniqueColorCount))
end

local function applyColors(angleColorMap, statusLabel)
    if not angleColorMap then
        print("[Error] angleColorMap is nil")
        return
    end

    local mappedCount = 0
    for _, _ in pairs(angleColorMap) do
        mappedCount = mappedCount + 1
    end
    if mappedCount == 0 then
        local msg = "No angles selected. Check at least one angle."
        print("[Warning]", msg)
        if statusLabel then
            statusLabel.Text = msg
        end
        return
    end

    local coloredCount = 0
    debugPrint("applyColors: angleColorMap has", #angleColorMap, "entries (or is a map)")

    -- Print mapping before applying colors (helps debugging complex multicam setups)
    dumpAngleColorMapToConsole(angleColorMap)

    -- Colorize only multicam items (video and audio tracks); titles,
    -- generators, overlays and any other non-multicam clips are untouched.
    forEachMulticamItem(function(clip)
        local name = clip:GetName()
        local angleKey = detectAngle(name)
        if angleKey and angleColorMap[angleKey] then
            local ok = clip:SetClipColor(angleColorMap[angleKey])
            if ok then
                coloredCount = coloredCount + 1
            end
        end
    end)

    local msg = string.format("Colored %d clips (see Console for mapping)", coloredCount)
    print("[Info]", msg)
    if statusLabel then
        statusLabel.Text = msg
    end
end

----------------------------------------------------------------------
-- UI setup (UI Manager)
----------------------------------------------------------------------

local ui = fu.UIManager
local disp = bmd.UIDispatcher(ui)

local PRIMARY_COLOR = "#c0c0c0"
local BORDER_COLOR = "#3a6ea5"
local TEXT_COLOR = "#ebebeb"

local PRIMARY_ACTION_BUTTON_STYLE = [[
    QPushButton {
        border: 1px solid #2C6E49;
        max-height: 32px;
        border-radius: 10px;
        background-color: #4C956C;
        color: #FFFFFF;
        min-height: 26px;
        font-size: 14px;
        font-weight: bold;
    }
    QPushButton:hover {
        border: 1px solid ]] .. PRIMARY_COLOR .. [[;
        background-color: #61B15A;
    }
    QPushButton:pressed {
        border: 2px solid ]] .. PRIMARY_COLOR .. [[;
        background-color: #76C893;
    }
]]

local CHECKBOX_STYLE = [[
    QCheckBox {
        spacing: 2px;
        color: ]] .. TEXT_COLOR .. [[;
        font-size: 10px;
    }
    QCheckBox::indicator {
        width: 12px;
        height: 12px;
        border: 1px solid ]] .. BORDER_COLOR .. [[;
    }
    QCheckBox::indicator:checked {
        background-color: ]] .. PRIMARY_COLOR .. [[;
    }
    QCheckBox:disabled {
        color: #808080;
    }
    QCheckBox::indicator:disabled {
        -- border: 1px solid #5a5a5a;
        background-color: #2a2a2a;
    }
]]

local COMBOBOX_STYLE = [[
    QComboBox {
        border: 1px solid ]] .. BORDER_COLOR .. [[;
        border-radius: 5px;
        padding: 6px;
        background-color: #2A2A2A;
        color: ]] .. TEXT_COLOR .. [[;
        min-height: 24px;
    }
    QComboBox:hover {
        border-color: ]] .. PRIMARY_COLOR .. [[;
    }
]]

local SECTION_HEADER_STYLE = [[
    QLabel {
        color: ]] .. TEXT_COLOR .. [[;
        font-size: 16px;
        font-weight: bold;
        padding: 6px 0;
        letter-spacing: 0.5px;
    }
]]

local STATUS_LABEL_STYLE = [[
    QLabel {
        color: #c0c0c0;
        font-size: 11px;
        font-weight: bold;
        padding: 5px 0;
    }
]]

local ANGLE_GROUP_STYLE = [[
    QWidget {
        background-color: #1e1e1e;
        border-radius: 6px;
        padding: 5px;
    }
]]

-- Initial window size and centered position
local WINDOW_W, WINDOW_H = 420, 170
local fusionApp = fusion or fu
local screenW = fusionApp and fusionApp.GetPrefs and fusionApp:GetPrefs("Global.Main.RootWidth") or 1920
local screenH = fusionApp and fusionApp.GetPrefs and fusionApp:GetPrefs("Global.Main.RootHeight") or 1080
local WIN_X = math.max(0, math.floor((screenW - WINDOW_W) / 2))
local WIN_Y = math.max(0, math.floor((screenH - WINDOW_H) / 2))

local function makeAngleRow(rowIndex)
    return ui:HGroup{
        ID = "AngleRow" .. rowIndex,
        Spacing = 8,
        StyleSheet = ANGLE_GROUP_STYLE,
        ui:CheckBox{
            ID = "AngleEnable" .. rowIndex,
            Text = "",
            Checked = true,
            Weight = 0.0,
            MinimumSize = {24, 24},
            StyleSheet = CHECKBOX_STYLE,
        },
        ui:ComboBox{
            ID = "AngleNumber" .. rowIndex,
            StyleSheet = COMBOBOX_STYLE,
            Weight = 0.4,
        },
        ui:ComboBox{
            ID = "AngleColor" .. rowIndex,
            StyleSheet = COMBOBOX_STYLE,
            Weight = 0.6,
        },
    }
end

local win = disp:AddWindow({
    ID = 'MulticamColorWin',
    WindowTitle = 'Multicam Angle Colorizer',
    Geometry = { WIN_X, WIN_Y, WINDOW_W, WINDOW_H },
    Spacing = 10,
    MinimumSize = {420, 170},

    ui:VGroup{
        ID = 'root',
        ui:VGroup{
            ID = "AngleGroup",
            Spacing = 5,
            Weight = 1.0,
            ui:VGroup{
                ID = "AngleRowsContainer",
                Spacing = 5,
                Weight = 1.0,
                makeAngleRow(1),
                makeAngleRow(2),
                makeAngleRow(3),
                makeAngleRow(4),
                makeAngleRow(5),
                makeAngleRow(6),
                makeAngleRow(7),
                makeAngleRow(8),
                makeAngleRow(9),
                makeAngleRow(10),
            },
        },

        ui:VGap(8),

        ui:Button{
            ID = "ColorizeBtn",
            Text = "Colorize",
            StyleSheet = PRIMARY_ACTION_BUTTON_STYLE,
            Weight = 0.0,
        },

        ui:Label{
            ID = "StatusLabel",
            StyleSheet = STATUS_LABEL_STYLE,
            Alignment = {AlignCenter = true},
            Weight = 0.0,
            MaximumSize = {16777215, 24},
        },
    },
})

local itm = win:GetItems()

-- Returns the combo box option texts (real detected angle names) plus
-- the matching list of angle keys, in the same order.
local function buildAngleOptionsList()
    local foundAngles, displayNames = getFoundAnglesList()

    if #foundAngles == 0 then
        foundAngles, displayNames = buildPlaceholderAngles()
    end

    local angleOptions = {}
    for _, key in ipairs(foundAngles) do
        table.insert(angleOptions, displayNames[key] or key)
    end

    return angleOptions, foundAngles
end

local function updateRowEnabled(rowIndex)
    local enableBox = itm["AngleEnable" .. rowIndex]
    local angleNumCombo = itm["AngleNumber" .. rowIndex]
    local colorCombo = itm["AngleColor" .. rowIndex]
    local enabled = enableBox and enableBox.Checked

    if angleNumCombo then
        angleNumCombo.Enabled = enabled
    end
    if colorCombo then
        colorCombo.Enabled = enabled
    end
end

local function populateAngleRows()
    local angleOptions, foundAngleKeys = buildAngleOptionsList()
    local autoMap = buildAutomaticAngleColorMap()

    for rowIndex = 1, MAX_DISPLAYED_ANGLES do
        local enableBox = itm["AngleEnable" .. rowIndex]
        local angleNumCombo = itm["AngleNumber" .. rowIndex]
        local colorCombo = itm["AngleColor" .. rowIndex]

        if enableBox then
            enableBox.Checked = true
        end

        if angleNumCombo then
            angleNumCombo:Clear()
            if #angleOptions > 0 then
                angleNumCombo:AddItems(angleOptions)
            end

            if rowIndex <= #angleOptions then
                angleNumCombo.CurrentText = angleOptions[rowIndex]
            end
        end

        if colorCombo then
            colorCombo:Clear()
            colorCombo:AddItems(ALL_COLORS)

            local angleKey = foundAngleKeys[rowIndex]
            local color = nil
            if angleKey and autoMap[angleKey] then
                color = autoMap[angleKey]
            else
                color = DEFAULT_ANGLE_COLORS[rowIndex] or ALL_COLORS[1]
            end
            colorCombo.CurrentText = color
        end

        updateRowEnabled(rowIndex)
    end
end

-- Window sizing
local initialGeometry = win.Geometry
local BASE_W = initialGeometry[3] or WINDOW_W
local BASE_H = initialGeometry[4] or WINDOW_H
local ANGLE_ROW_HEIGHT = 40

local function set_window_size(w, h)
    local g = win.Geometry
    local x = g[1]
    local y = g[2]
    local targetW = math.max(BASE_W, w)
    local targetH = math.max(BASE_H, h)

    win.Geometry = { x, y, targetW, targetH }
    win:RecalcLayout()
    win:Update()

    pcall(function() win:Resize({ targetW, targetH + 5 }) end)
    pcall(function() win:Resize({ targetW, targetH }) end)
    win:RecalcLayout()
    win:Update()
end

local function update_angle_visibility()
    local foundAngles = getFoundAnglesList()
    local totalAngles = #foundAngles
    local visibleCount = 0

    populateAngleRows()

    local rowsToShow = MAX_DISPLAYED_ANGLES
    if totalAngles > 0 and totalAngles <= MAX_DISPLAYED_ANGLES then
        rowsToShow = totalAngles
    elseif totalAngles == 0 then
        rowsToShow = MAX_DISPLAYED_ANGLES
    end

    for rowIndex = 1, MAX_DISPLAYED_ANGLES do
        local angleRow = itm["AngleRow" .. rowIndex]
        if angleRow then
            local shouldShow = (rowIndex <= rowsToShow)
            angleRow.Hidden = not shouldShow
            if shouldShow then
                visibleCount = visibleCount + 1
            end
        end
    end

    return visibleCount
end

local function refresh_layout()
    local visibleCount = update_angle_visibility()
    local extraHeight = math.max(80, visibleCount * ANGLE_ROW_HEIGHT + 20)
    set_window_size(WINDOW_W, WINDOW_H + extraHeight)
end

----------------------------------------------------------------------
-- Event handlers
----------------------------------------------------------------------

function win.On.AngleEnable1.Clicked(ev) updateRowEnabled(1) end
function win.On.AngleEnable2.Clicked(ev) updateRowEnabled(2) end
function win.On.AngleEnable3.Clicked(ev) updateRowEnabled(3) end
function win.On.AngleEnable4.Clicked(ev) updateRowEnabled(4) end
function win.On.AngleEnable5.Clicked(ev) updateRowEnabled(5) end
function win.On.AngleEnable6.Clicked(ev) updateRowEnabled(6) end
function win.On.AngleEnable7.Clicked(ev) updateRowEnabled(7) end
function win.On.AngleEnable8.Clicked(ev) updateRowEnabled(8) end
function win.On.AngleEnable9.Clicked(ev) updateRowEnabled(9) end
function win.On.AngleEnable10.Clicked(ev) updateRowEnabled(10) end

function win.On.ColorizeBtn.Clicked(ev)
    local angleColorMap = buildAngleColorMapFromUI(itm)
    applyColors(angleColorMap, itm.StatusLabel)
end

function win.On.MulticamColorWin.Close(ev)
    disp:ExitLoop()
end

refresh_layout()

win:Show()
disp:RunLoop()
win:Hide()
