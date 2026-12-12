-- ForeverEventLog: UI/MainFrame.lua
-- 主查看窗口：提供多维过滤（类型/角色/关键词）、点击表头排序（时间/类型/角色）、
-- 事件与角色双维度配色、固定22行虚拟滚动池、记录开关与清理按钮。
-- 兼容 WoW Forever (Interface 16001 / 现代 12.0 BackdropTemplate)。

local _, NS = ...
NS = NS or {}

local Constants    = NS.Constants
local ColorManager = NS.ColorManager
local QueryEngine  = NS.QueryEngine

local MainFrame = {}
MainFrame.__index = MainFrame

local ROW_COUNT = 20
local ROW_HEIGHT = 18

local BACKDROP_MAIN = {
    bgFile   = "Interface\\DialogFrame\\UI-DialogBox-Background-Dark",
    edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
    tile     = true,
    tileSize = 16,
    edgeSize = 14,
    insets   = { left = 3, right = 3, top = 3, bottom = 3 },
}

local BACKDROP_PANEL = {
    bgFile   = "Interface\\Buttons\\WHITE8x8",
    edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
    tile     = false,
    edgeSize = 10,
    insets   = { left = 2, right = 2, top = 2, bottom = 2 },
}

local function createFlatButton(parent, width, height, text)
    local btn = CreateFrame("Button", nil, parent, "BackdropTemplate")
    btn:SetSize(width, height)
    btn:SetBackdrop(BACKDROP_PANEL)
    btn:SetBackdropColor(0.16, 0.17, 0.22, 0.95)
    btn:SetBackdropBorderColor(0.35, 0.38, 0.48, 0.9)

    local fs = btn:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    fs:SetPoint("CENTER", 0, 0)
    fs:SetText(text or "")
    btn.label = fs

    btn:SetScript("OnEnter", function(self)
        self:SetBackdropBorderColor(0.65, 0.80, 1.0, 1.0)
    end)
    btn:SetScript("OnLeave", function(self)
        if self._customBorder then
            self:SetBackdropBorderColor(self._customBorder[1], self._customBorder[2], self._customBorder[3], 0.95)
        else
            self:SetBackdropBorderColor(0.35, 0.38, 0.48, 0.9)
        end
    end)
    return btn
end

function MainFrame.New(app)
    local self = setmetatable({}, MainFrame)
    self.app = app
    self.queryEngine = QueryEngine.New()
    self.dirty = true
    self.scrollOffset = 0
    self.rows = {}
    self.catButtons = {}
    self.timeButtons = {}
    self.sortHeaders = {}
    self.elapsed = 0
    self.timeFilterElapsed = 0
    self.searchPending = nil
    self.searchTimer = 0
    self.frame = nil
    self:_build()
    return self
end

function MainFrame:_build()
    local cfg = self.app.db
    local f = CreateFrame("Frame", "ForeverEventLogMainFrame", UIParent, "BackdropTemplate")
    f:SetSize(cfg.window.width or 860, math.max(cfg.window.height or 552, 552))
    f:SetPoint(cfg.window.point or "CENTER", UIParent, cfg.window.point or "CENTER", cfg.window.x or 0, cfg.window.y or 0)
    f:SetBackdrop(BACKDROP_MAIN)
    f:SetBackdropColor(0.07, 0.08, 0.11, 0.95)
    f:SetBackdropBorderColor(0.28, 0.52, 0.72, 0.95)
    f:SetFrameStrata("DIALOG")
    f:SetClampedToScreen(true)
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", function(frame)
        frame:StopMovingOrSizing()
        local point, _, _, x, y = frame:GetPoint()
        cfg.window.point = point or "CENTER"
        cfg.window.x = math.floor((x or 0) + 0.5)
        cfg.window.y = math.floor((y or 0) + 0.5)
    end)
    f:Hide()

    -- 允许按 ESC 关闭窗口
    if type(UISpecialFrames) == "table" then
        local exists = false
        for i = 1, #UISpecialFrames do
            if UISpecialFrames[i] == "ForeverEventLogMainFrame" then
                exists = true
                break
            end
        end
        if not exists then
            table.insert(UISpecialFrames, "ForeverEventLogMainFrame")
        end
    end

    self.frame = f

    -- ===== 标题栏 =====
    local title = f:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    title:SetPoint("TOPLEFT", 14, -10)
    title:SetText("|cff00ccffForeverEventLog|r |cff8899aa无线服事件记录器 v" .. Constants.VERSION .. "|r")

    local closeBtn = CreateFrame("Button", nil, f, "UIPanelCloseButton")
    closeBtn:SetPoint("TOPRIGHT", -4, -4)

    -- ===== 顶部控制栏：记录开关 / 清空 / 角色筛选 / 关键词搜索 / 重置 =====
    local topY = -36

    local toggleBtn = createFlatButton(f, 96, 24, "")
    toggleBtn:SetPoint("TOPLEFT", 12, topY)
    toggleBtn:SetScript("OnClick", function()
        self.app:ToggleRecording()
        self:UpdateRecordButton()
    end)
    self.toggleBtn = toggleBtn

    local clearBtn = createFlatButton(f, 76, 24, "|cffff7777清空记录|r")
    clearBtn:SetPoint("LEFT", toggleBtn, "RIGHT", 6, 0)
    clearBtn:SetScript("OnClick", function()
        self:PromptClear()
    end)
    self.clearBtn = clearBtn

    local actorBtn = createFlatButton(f, 130, 24, "角色: 全部")
    actorBtn:SetPoint("LEFT", clearBtn, "RIGHT", 8, 0)
    actorBtn:SetScript("OnClick", function()
        self:CycleActorFilter()
    end)
    self.actorBtn = actorBtn

    -- 搜索框
    local searchLabel = f:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    searchLabel:SetPoint("LEFT", actorBtn, "RIGHT", 10, 0)
    searchLabel:SetText("搜索:")

    local searchBox = CreateFrame("EditBox", nil, f, "BackdropTemplate")
    searchBox:SetSize(200, 22)
    searchBox:SetPoint("LEFT", searchLabel, "RIGHT", 6, 0)
    searchBox:SetBackdrop(BACKDROP_PANEL)
    searchBox:SetBackdropColor(0.05, 0.06, 0.08, 0.95)
    searchBox:SetBackdropBorderColor(0.35, 0.38, 0.48, 0.9)
    searchBox:SetFontObject("GameFontHighlightSmall")
    searchBox:SetTextInsets(6, 6, 0, 0)
    searchBox:SetAutoFocus(false)
    searchBox:SetText(cfg.filters.search or "")
    searchBox:SetScript("OnEscapePressed", function(eb) eb:ClearFocus() end)
    searchBox:SetScript("OnEnterPressed", function(eb)
        eb:ClearFocus()
        cfg.filters.search = eb:GetText() or ""
        self.searchPending = nil
        self:MarkDirty(true)
    end)
    searchBox:SetScript("OnTextChanged", function(eb)
        self.searchPending = eb:GetText() or ""
        self.searchTimer = 0.2 -- 200ms 防抖
    end)
    self.searchBox = searchBox

    local resetBtn = createFlatButton(f, 68, 24, "重置过滤")
    resetBtn:SetPoint("LEFT", searchBox, "RIGHT", 6, 0)
    resetBtn:SetScript("OnClick", function()
        self:ResetFilters()
    end)

    local diagBtn = createFlatButton(f, 68, 24, "诊断日志")
    diagBtn:SetPoint("TOPRIGHT", -14, topY)
    diagBtn:SetScript("OnClick", function()
        self.app:PrintDiagnostics()
    end)

    local settingsBtn = createFlatButton(f, 54, 24, "设置")
    settingsBtn:SetPoint("RIGHT", diagBtn, "LEFT", -6, 0)
    settingsBtn:SetScript("OnClick", function()
        self:ToggleSettings()
    end)
    self.settingsBtn = settingsBtn

    -- ===== 分类多选过滤栏 =====
    local catY = -68
    local prevCat = nil
    for i = 1, #Constants.CATEGORY_ORDER do
        local cat = Constants.CATEGORY_ORDER[i]
        local label = Constants.CATEGORY_LABELS[cat] or cat
        local btn = createFlatButton(f, 64, 22, label)
        if not prevCat then
            btn:SetPoint("TOPLEFT", 12, catY)
        else
            btn:SetPoint("LEFT", prevCat, "RIGHT", 4, 0)
        end
        btn.category = cat
        btn:SetScript("OnClick", function(b)
            local cur = cfg.filters.categories[b.category]
            cfg.filters.categories[b.category] = not cur
            self:UpdateCategoryButtons()
            self:MarkDirty(true)
        end)
        self.catButtons[cat] = btn
        prevCat = btn
    end

    local allCatBtn = createFlatButton(f, 48, 22, "全选")
    allCatBtn:SetPoint("LEFT", prevCat, "RIGHT", 10, 0)
    allCatBtn:SetScript("OnClick", function()
        for i = 1, #Constants.CATEGORY_ORDER do
            cfg.filters.categories[Constants.CATEGORY_ORDER[i]] = true
        end
        self:UpdateCategoryButtons()
        self:MarkDirty(true)
    end)

    local noneCatBtn = createFlatButton(f, 48, 22, "全清")
    noneCatBtn:SetPoint("LEFT", allCatBtn, "RIGHT", 4, 0)
    noneCatBtn:SetScript("OnClick", function()
        for i = 1, #Constants.CATEGORY_ORDER do
            cfg.filters.categories[Constants.CATEGORY_ORDER[i]] = false
        end
        self:UpdateCategoryButtons()
        self:MarkDirty(true)
    end)

    -- ===== 时间过滤栏（预设快捷按钮 + 自定义时间段） =====
    local timeY = -96
    local timeLabel = f:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    timeLabel:SetPoint("TOPLEFT", 14, timeY - 5)
    timeLabel:SetText("时间:")

    local prevTimeBtn = nil
    local presets = Constants.TIME_PRESETS or {}
    for i = 1, #presets do
        local p = presets[i]
        local w = (string.len(p.label) >= 7) and 56 or 48
        local btn = createFlatButton(f, w, 22, p.label)
        if not prevTimeBtn then
            btn:SetPoint("LEFT", timeLabel, "RIGHT", 6, 0)
        else
            btn:SetPoint("LEFT", prevTimeBtn, "RIGHT", 4, 0)
        end
        btn.presetSeconds = p.seconds
        btn.presetLabel = p.label
        btn:SetScript("OnClick", function(b)
            cfg.filters.timeRangeSec = b.presetSeconds
            cfg.filters.timeStart = ""
            cfg.filters.timeEnd = ""
            if self.timeStartBox then self.timeStartBox:SetText("") end
            if self.timeEndBox then self.timeEndBox:SetText("") end
            self:UpdateTimeFilterUI()
            self:MarkDirty(true)
        end)
        self.timeButtons[#self.timeButtons + 1] = btn
        prevTimeBtn = btn
    end

    local customLabel = f:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    customLabel:SetPoint("LEFT", prevTimeBtn, "RIGHT", 12, 0)
    customLabel:SetText("时段:")

    local function createTimeEditBox(anchorTo, relPoint, offsetX, initialText, tooltipHint)
        local eb = CreateFrame("EditBox", nil, f, "BackdropTemplate")
        eb:SetSize(64, 22)
        eb:SetPoint("LEFT", anchorTo, relPoint, offsetX, 0)
        eb:SetBackdrop(BACKDROP_PANEL)
        eb:SetBackdropColor(0.05, 0.06, 0.08, 0.95)
        eb:SetBackdropBorderColor(0.35, 0.38, 0.48, 0.9)
        eb:SetFontObject("GameFontHighlightSmall")
        eb:SetTextInsets(5, 5, 0, 0)
        eb:SetAutoFocus(false)
        eb:SetMaxLetters(8)
        eb:SetText(initialText or "")
        eb:SetScript("OnEscapePressed", function(box) box:ClearFocus() end)
        eb:SetScript("OnEnterPressed", function(box)
            box:ClearFocus()
            self:ApplyCustomTimeRange()
        end)
        eb:SetScript("OnEnter", function(box)
            if GameTooltip then
                GameTooltip:SetOwner(box, "ANCHOR_TOP")
                GameTooltip:AddLine(tooltipHint, 0.9, 0.95, 1.0)
                GameTooltip:AddLine("格式: HH:MM 或 HH:MM:SS（例如 20:10）", 0.75, 0.75, 0.75)
                GameTooltip:Show()
            end
        end)
        eb:SetScript("OnLeave", function()
            if GameTooltip then GameTooltip:Hide() end
        end)
        return eb
    end

    local timeStartBox = createTimeEditBox(customLabel, "RIGHT", 4, cfg.filters.timeStart, "起始时间")
    self.timeStartBox = timeStartBox

    local tildeLabel = f:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    tildeLabel:SetPoint("LEFT", timeStartBox, "RIGHT", 4, 0)
    tildeLabel:SetText("~")

    local timeEndBox = createTimeEditBox(tildeLabel, "RIGHT", 4, cfg.filters.timeEnd, "结束时间")
    self.timeEndBox = timeEndBox

    local applyTimeBtn = createFlatButton(f, 44, 22, "应用")
    applyTimeBtn:SetPoint("LEFT", timeEndBox, "RIGHT", 4, 0)
    applyTimeBtn:SetScript("OnClick", function()
        self:ApplyCustomTimeRange()
    end)

    -- ===== 可排序表头栏 =====
    local headerY = -126
    local headerBar = CreateFrame("Frame", nil, f, "BackdropTemplate")
    headerBar:SetPoint("TOPLEFT", 12, headerY)
    headerBar:SetPoint("TOPRIGHT", -30, headerY)
    headerBar:SetHeight(22)
    headerBar:SetBackdrop(BACKDROP_PANEL)
    headerBar:SetBackdropColor(0.12, 0.14, 0.19, 0.98)
    headerBar:SetBackdropBorderColor(0.28, 0.34, 0.45, 0.9)

    local cols = {
        { field = Constants.SORT_FIELD.TIME,     label = "时间",     width = 74,  sortable = true },
        { field = Constants.SORT_FIELD.CATEGORY, label = "类型",     width = 66,  sortable = true },
        { field = Constants.SORT_FIELD.ACTOR,    label = "角色",     width = 128, sortable = true },
        { field = nil,                           label = "事件内容", width = 520, sortable = false },
    }

    local colX = 4
    for i = 1, #cols do
        local col = cols[i]
        local hBtn = CreateFrame("Button", nil, headerBar)
        hBtn:SetPoint("LEFT", headerBar, "LEFT", colX, 0)
        hBtn:SetSize(col.width, 20)
        local fs = hBtn:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        fs:SetPoint("LEFT", 4, 0)
        fs:SetJustifyH("LEFT")
        fs:SetText(col.label)
        hBtn.label = fs
        hBtn.baseLabel = col.label
        hBtn.field = col.field

        if col.sortable then
            hBtn:SetScript("OnClick", function(b)
                if cfg.sort.field == b.field then
                    cfg.sort.ascending = not cfg.sort.ascending
                else
                    cfg.sort.field = b.field
                    cfg.sort.ascending = (b.field ~= Constants.SORT_FIELD.TIME)
                end
                self:UpdateSortHeaders()
                self:MarkDirty(true)
            end)
            self.sortHeaders[col.field] = hBtn
        end
        colX = colX + col.width
    end

    -- ===== 虚拟滚动列表容器（固定 22 行复用池） =====
    local listFrame = CreateFrame("Frame", nil, f, "BackdropTemplate")
    listFrame:SetPoint("TOPLEFT", 12, headerY - 24)
    listFrame:SetPoint("BOTTOMRIGHT", -30, 30)
    listFrame:SetBackdrop(BACKDROP_PANEL)
    listFrame:SetBackdropColor(0.04, 0.05, 0.07, 0.96)
    listFrame:SetBackdropBorderColor(0.25, 0.28, 0.36, 0.9)
    listFrame:EnableMouseWheel(true)
    listFrame:SetScript("OnMouseWheel", function(_, delta)
        self:ScrollBy(-delta * 3)
    end)
    self.listFrame = listFrame

    for i = 1, ROW_COUNT do
        local row = CreateFrame("Button", nil, listFrame)
        row:SetPoint("TOPLEFT", 4, -4 - (i - 1) * ROW_HEIGHT)
        row:SetPoint("TOPRIGHT", -4, -4 - (i - 1) * ROW_HEIGHT)
        row:SetHeight(ROW_HEIGHT)

        local bg = row:CreateTexture(nil, "BACKGROUND")
        bg:SetAllPoints(true)
        if i % 2 == 0 then
            bg:SetColorTexture(1, 1, 1, 0.03)
        else
            bg:SetColorTexture(0, 0, 0, 0)
        end
        row.bg = bg

        local hl = row:CreateTexture(nil, "HIGHLIGHT")
        hl:SetAllPoints(true)
        hl:SetColorTexture(0.25, 0.55, 0.85, 0.18)

        local fsTime = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        fsTime:SetPoint("LEFT", 4, 0)
        fsTime:SetWidth(70)
        fsTime:SetJustifyH("LEFT")
        fsTime:SetTextColor(0.68, 0.72, 0.78)
        row.fsTime = fsTime

        local fsCat = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        fsCat:SetPoint("LEFT", fsTime, "RIGHT", 4, 0)
        fsCat:SetWidth(62)
        fsCat:SetJustifyH("LEFT")
        row.fsCat = fsCat

        local fsActor = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        fsActor:SetPoint("LEFT", fsCat, "RIGHT", 4, 0)
        fsActor:SetWidth(124)
        fsActor:SetJustifyH("LEFT")
        row.fsActor = fsActor

        local fsSummary = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        fsSummary:SetPoint("LEFT", fsActor, "RIGHT", 6, 0)
        fsSummary:SetPoint("RIGHT", row, "RIGHT", -4, 0)
        fsSummary:SetJustifyH("LEFT")
        fsSummary:SetWordWrap(false)
        row.fsSummary = fsSummary

        -- 鼠标悬停显示完整详情 Tooltip
        row:SetScript("OnEnter", function(r)
            local rec = r.record
            if not rec or not GameTooltip then return end
            GameTooltip:SetOwner(r, "ANCHOR_RIGHT")
            local catLabel = Constants.CATEGORY_LABELS[rec.category] or rec.category
            GameTooltip:AddLine(ColorManager.ColorizeCategory(rec.category, "[" .. catLabel .. "] ") ..
                ColorManager.ColorizeActor(rec.actor, rec.actorClass))
            GameTooltip:AddLine("时间: " .. tostring(rec.timeStr or ""), 0.8, 0.8, 0.8)
            if rec.subType and rec.subType ~= "" then
                GameTooltip:AddLine("子类型: " .. tostring(rec.subType), 0.7, 0.85, 1.0)
            end
            if rec.target and rec.target ~= "" then
                GameTooltip:AddLine("目标: " .. tostring(rec.target), 1.0, 0.85, 0.5)
            end
            GameTooltip:AddLine("摘要: " .. tostring(rec.summary or ""), 1, 1, 1, true)
            if rec.detail and rec.detail ~= "" then
                GameTooltip:AddLine("详情: " .. tostring(rec.detail), 0.75, 0.75, 0.75, true)
            end
            GameTooltip:Show()
        end)
        row:SetScript("OnLeave", function()
            if GameTooltip then GameTooltip:Hide() end
        end)

        row:Hide()
        self.rows[i] = row
    end

    -- ===== 垂直滚动条 =====
    local slider = CreateFrame("Slider", nil, f, "BackdropTemplate")
    slider:SetOrientation("VERTICAL")
    slider:SetPoint("TOPLEFT", listFrame, "TOPRIGHT", 3, -2)
    slider:SetPoint("BOTTOMLEFT", listFrame, "BOTTOMRIGHT", 3, 2)
    slider:SetWidth(14)
    slider:SetBackdrop(BACKDROP_PANEL)
    slider:SetBackdropColor(0.08, 0.09, 0.12, 0.9)
    slider:SetBackdropBorderColor(0.25, 0.28, 0.36, 0.9)
    slider:SetMinMaxValues(0, 0)
    slider:SetValueStep(1)
    slider:SetValue(0)
    local thumb = slider:CreateTexture(nil, "OVERLAY")
    thumb:SetSize(10, 28)
    thumb:SetColorTexture(0.35, 0.60, 0.85, 0.85)
    slider:SetThumbTexture(thumb)
    slider:SetScript("OnValueChanged", function(_, value)
        local off = math.floor(value + 0.5)
        if off ~= self.scrollOffset then
            self.scrollOffset = off
            self:RenderVisibleRows()
        end
    end)
    self.slider = slider

    -- ===== 底部状态栏 =====
    local statusText = f:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    statusText:SetPoint("BOTTOMLEFT", 14, 10)
    statusText:SetJustifyH("LEFT")
    self.statusText = statusText

    local memText = f:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    memText:SetPoint("BOTTOMRIGHT", -16, 10)
    memText:SetJustifyH("RIGHT")
    self.memText = memText

    -- ===== 节流刷新 OnUpdate（仅在窗口可见时运行，零后台开销） =====
    f:SetScript("OnUpdate", function(_, dt)
        if self.searchPending ~= nil then
            self.searchTimer = self.searchTimer - dt
            if self.searchTimer <= 0 then
                cfg.filters.search = self.searchPending
                self.searchPending = nil
                self:MarkDirty(true)
            end
        end

        self.elapsed = self.elapsed + dt
        if (cfg.filters.timeRangeSec or 0) > 0 then
            self.timeFilterElapsed = self.timeFilterElapsed + dt
            if self.timeFilterElapsed >= 5.0 then
                self.timeFilterElapsed = 0
                self.dirty = true
            end
        else
            self.timeFilterElapsed = 0
        end

        local interval = cfg.uiRefreshInterval or 0.15
        if self.dirty and self.elapsed >= interval then
            self.elapsed = 0
            self:RefreshNow()
        end
    end)

    f:SetScript("OnShow", function()
        self:UpdateRecordButton()
        self:UpdateCategoryButtons()
        self:UpdateTimeFilterUI()
        self:UpdateSortHeaders()
        self:UpdateActorButton()
        self:MarkDirty(false)
        self:RefreshNow()
    end)

    -- 注册清空确认弹窗
    if type(StaticPopupDialogs) == "table" and not StaticPopupDialogs["FOREVER_EVENT_LOG_CLEAR"] then
        StaticPopupDialogs["FOREVER_EVENT_LOG_CLEAR"] = {
            text = "确定要清空当前所有已记录的事件吗？（此操作不可撤销）",
            button1 = "确认清空",
            button2 = "取消",
            OnAccept = function()
                self.app:ClearRecords(false)
            end,
            timeout = 0,
            whileDead = true,
            hideOnEscape = true,
            preferredIndex = 3,
        }
    end
end

function MainFrame:PromptClear()
    if type(StaticPopup_Show) == "function" then
        StaticPopup_Show("FOREVER_EVENT_LOG_CLEAR")
    else
        self.app:ClearRecords(false)
    end
end

function MainFrame:UpdateRecordButton()
    if not self.toggleBtn then return end
    if self.app.collector:IsEnabled() then
        self.toggleBtn.label:SetText("|cff4ce673● 记录中|r")
        self.toggleBtn._customBorder = { 0.25, 0.75, 0.38 }
        self.toggleBtn:SetBackdropBorderColor(0.25, 0.75, 0.38, 0.95)
    else
        self.toggleBtn.label:SetText("|cffff5c5c■ 已暂停|r")
        self.toggleBtn._customBorder = { 0.85, 0.30, 0.30 }
        self.toggleBtn:SetBackdropBorderColor(0.85, 0.30, 0.30, 0.95)
    end
end

function MainFrame:UpdateCategoryButtons()
    local cats = self.app.db.filters.categories
    for cat, btn in pairs(self.catButtons) do
        local active = cats[cat] ~= false
        local col = ColorManager.GetCategoryColor(cat)
        local label = Constants.CATEGORY_LABELS[cat] or cat
        if active then
            btn.label:SetText(ColorManager.Colorize(label, col))
            btn:SetBackdropColor(col.r * 0.22, col.g * 0.22, col.b * 0.22, 0.95)
            btn._customBorder = { col.r * 0.85, col.g * 0.85, col.b * 0.85 }
            btn:SetBackdropBorderColor(col.r * 0.85, col.g * 0.85, col.b * 0.85, 0.95)
        else
            btn.label:SetText("|cff666666" .. label .. "|r")
            btn:SetBackdropColor(0.10, 0.10, 0.12, 0.7)
            btn._customBorder = { 0.25, 0.25, 0.28 }
            btn:SetBackdropBorderColor(0.25, 0.25, 0.28, 0.7)
        end
    end
end

function MainFrame:UpdateSortHeaders()
    local sortCfg = self.app.db.sort
    for field, btn in pairs(self.sortHeaders) do
        if field == sortCfg.field then
            local arrow = sortCfg.ascending and " ▲" or " ▼"
            btn.label:SetText("|cff00ccff" .. btn.baseLabel .. arrow .. "|r")
        else
            btn.label:SetText(btn.baseLabel)
        end
    end
end

function MainFrame:UpdateActorButton()
    local actor = self.app.db.filters.actor or "ALL"
    if actor == "ALL" then
        self.actorBtn.label:SetText("角色: 全部")
    elseif actor == "PLAYER" then
        self.actorBtn.label:SetText("角色: 仅自己")
    else
        self.actorBtn.label:SetText("角色: " .. actor)
    end
end

function MainFrame:CycleActorFilter()
    local actors = QueryEngine.CollectActors(self.app.ringBuffer)
    local options = { "ALL", "PLAYER" }
    local pName = self.app.roster:GetPlayerName()
    for i = 1, #actors do
        if actors[i].name ~= pName then
            options[#options + 1] = actors[i].name
        end
    end

    local cur = self.app.db.filters.actor or "ALL"
    local nextIdx = 1
    for i = 1, #options do
        if options[i] == cur then
            nextIdx = (i % #options) + 1
            break
        end
    end
    self.app.db.filters.actor = options[nextIdx]
    self:UpdateActorButton()
    self:MarkDirty(true)
end

function MainFrame:UpdateTimeFilterUI()
    local filters = self.app.db.filters
    local hasCustom = (filters.timeStart and filters.timeStart ~= "")
        or (filters.timeEnd and filters.timeEnd ~= "")
    local curSec = tonumber(filters.timeRangeSec) or 0

    for i = 1, #self.timeButtons do
        local btn = self.timeButtons[i]
        local active = (not hasCustom) and (btn.presetSeconds == curSec)
        if active then
            btn.label:SetText("|cff00ccff" .. btn.presetLabel .. "|r")
            btn:SetBackdropColor(0.08, 0.22, 0.32, 0.95)
            btn._customBorder = { 0.20, 0.72, 0.95 }
            btn:SetBackdropBorderColor(0.20, 0.72, 0.95, 0.95)
        else
            btn.label:SetText("|cffb0b8c4" .. btn.presetLabel .. "|r")
            btn:SetBackdropColor(0.12, 0.13, 0.17, 0.85)
            btn._customBorder = { 0.30, 0.33, 0.42 }
            btn:SetBackdropBorderColor(0.30, 0.33, 0.42, 0.85)
        end
    end
end

function MainFrame:ApplyCustomTimeRange()
    local filters = self.app.db.filters
    local rawStart = self.timeStartBox and (self.timeStartBox:GetText() or "") or ""
    local rawEnd = self.timeEndBox and (self.timeEndBox:GetText() or "") or ""
    rawStart = string.match(rawStart, "^%s*(.-)%s*$")
    rawEnd = string.match(rawEnd, "^%s*(.-)%s*$")

    local validStart = (rawStart == "") or (QueryEngine.NormalizeTimeInput(rawStart, false) ~= nil)
    local validEnd = (rawEnd == "") or (QueryEngine.NormalizeTimeInput(rawEnd, true) ~= nil)

    if self.timeStartBox then
        if validStart then
            self.timeStartBox:SetBackdropBorderColor(0.35, 0.38, 0.48, 0.9)
        else
            self.timeStartBox:SetBackdropBorderColor(0.95, 0.30, 0.30, 1.0)
        end
    end
    if self.timeEndBox then
        if validEnd then
            self.timeEndBox:SetBackdropBorderColor(0.35, 0.38, 0.48, 0.9)
        else
            self.timeEndBox:SetBackdropBorderColor(0.95, 0.30, 0.30, 1.0)
        end
    end
    if not validStart or not validEnd then
        return
    end

    filters.timeStart = rawStart
    filters.timeEnd = rawEnd
    if rawStart ~= "" or rawEnd ~= "" then
        filters.timeRangeSec = 0
    end
    self:UpdateTimeFilterUI()
    self:MarkDirty(true)
end

function MainFrame:ResetFilters()
    local filters = self.app.db.filters
    for i = 1, #Constants.CATEGORY_ORDER do
        filters.categories[Constants.CATEGORY_ORDER[i]] = true
    end
    filters.actor = "ALL"
    filters.search = ""
    filters.timeRangeSec = 0
    filters.timeStart = ""
    filters.timeEnd = ""
    if self.searchBox then
        self.searchBox:SetText("")
    end
    if self.timeStartBox then
        self.timeStartBox:SetText("")
        self.timeStartBox:SetBackdropBorderColor(0.35, 0.38, 0.48, 0.9)
    end
    if self.timeEndBox then
        self.timeEndBox:SetText("")
        self.timeEndBox:SetBackdropBorderColor(0.35, 0.38, 0.48, 0.9)
    end
    self.searchPending = nil
    self:UpdateCategoryButtons()
    self:UpdateTimeFilterUI()
    self:UpdateActorButton()
    self:MarkDirty(true)
end

function MainFrame:MarkDirty(resetScroll)
    self.dirty = true
    if resetScroll then
        self.scrollOffset = 0
    end
end

function MainFrame:ScrollBy(delta)
    local _, total = self.queryEngine:GetLastResults()
    local maxOffset = math.max(0, total - ROW_COUNT)
    local nextOff = self.scrollOffset + delta
    if nextOff < 0 then nextOff = 0 elseif nextOff > maxOffset then nextOff = maxOffset end
    self.scrollOffset = nextOff
    if self.slider then
        self.slider:SetValue(nextOff)
    end
    self:RenderVisibleRows()
end

function MainFrame:RefreshNow()
    self.dirty = false
    local cfg = self.app.db
    local filter = {
        categories   = cfg.filters.categories,
        actor        = cfg.filters.actor,
        playerName   = self.app.roster:GetPlayerName(),
        search       = cfg.filters.search,
        timeRangeSec = cfg.filters.timeRangeSec,
        timeStart    = cfg.filters.timeStart,
        timeEnd      = cfg.filters.timeEnd,
    }
    local _, count = self.queryEngine:Execute(self.app.ringBuffer, filter, cfg.sort)

    local maxOffset = math.max(0, count - ROW_COUNT)
    if self.scrollOffset > maxOffset then
        self.scrollOffset = maxOffset
    end
    if self.slider then
        self.slider:SetMinMaxValues(0, maxOffset)
        self.slider:SetValue(self.scrollOffset)
    end

    self:RenderVisibleRows()
    self:UpdateStatusBar(count)
end

function MainFrame:RenderVisibleRows()
    local results, total = self.queryEngine:GetLastResults()
    local offset = self.scrollOffset

    for i = 1, ROW_COUNT do
        local row = self.rows[i]
        local rec = results[offset + i]
        if rec then
            row.record = rec
            row.fsTime:SetText(rec.timeStr or "")

            local catLabel = Constants.CATEGORY_LABELS[rec.category] or rec.category
            local catCol = ColorManager.GetCategoryColor(rec.category)
            row.fsCat:SetText(ColorManager.Colorize("[" .. catLabel .. "]", catCol))

            local actorCol = ColorManager.GetActorColor(rec.actor, rec.actorClass)
            row.fsActor:SetText(ColorManager.Colorize(rec.actor or "未知", actorCol))

            row.fsSummary:SetText(rec.summary or "")
            row.fsSummary:SetTextColor(
                0.75 + catCol.r * 0.25,
                0.75 + catCol.g * 0.25,
                0.75 + catCol.b * 0.25
            )
            row:Show()
        else
            row.record = nil
            row:Hide()
        end
    end
end

function MainFrame:UpdateStatusBar(filteredCount)
    local rb = self.app.ringBuffer
    local total = rb:GetCount()
    local cap = rb:GetCapacity()
    local evicted = rb:GetEvictedCount()
    self.statusText:SetText(string.format(
        "显示 %d / %d 条 (上限 %d, 已滚动淘汰 %d) | 队伍: %s (%d人)",
        filteredCount or 0, total, cap, evicted, self.app.roster.groupType, self.app.roster.memberCount
    ))

    local memKB = 0
    if type(UpdateAddOnMemoryUsage) == "function" and type(GetAddOnMemoryUsage) == "function" then
        pcall(UpdateAddOnMemoryUsage)
        local ok, m = pcall(GetAddOnMemoryUsage, Constants.ADDON_NAME)
        if ok and m then memKB = m end
    end
    self.memText:SetText(string.format("插件内存: %.1f KB | Secret拦截: %d",
        memKB, NS.SecretGuard.stats.totalBlocked))
end

function MainFrame:Toggle()
    if self.frame:IsShown() then
        self.frame:Hide()
    else
        self.frame:Show()
    end
end

function MainFrame:_ensureSettingsFrame()
    if self.settingsFrame then
        return self.settingsFrame
    end

    local minRec = Constants.MAX_RECORDS_MIN or 200
    local maxRec = Constants.MAX_RECORDS_MAX or 100000

    local sf = CreateFrame("Frame", "ForeverEventLogSettingsFrame", UIParent, "BackdropTemplate")
    sf:SetSize(380, 176)
    sf:SetPoint("CENTER", UIParent, "CENTER", 0, 40)
    sf:SetBackdrop(BACKDROP_MAIN)
    sf:SetBackdropColor(0.08, 0.09, 0.13, 0.98)
    sf:SetBackdropBorderColor(0.28, 0.52, 0.72, 0.98)
    sf:SetFrameStrata("FULLSCREEN_DIALOG")
    sf:SetClampedToScreen(true)
    sf:SetMovable(true)
    sf:EnableMouse(true)
    sf:RegisterForDrag("LeftButton")
    sf:SetScript("OnDragStart", sf.StartMoving)
    sf:SetScript("OnDragStop", sf.StopMovingOrSizing)
    sf:Hide()

    if type(UISpecialFrames) == "table" then
        local exists = false
        for i = 1, #UISpecialFrames do
            if UISpecialFrames[i] == "ForeverEventLogSettingsFrame" then
                exists = true
                break
            end
        end
        if not exists then
            table.insert(UISpecialFrames, "ForeverEventLogSettingsFrame")
        end
    end

    local title = sf:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    title:SetPoint("TOPLEFT", 14, -12)
    title:SetText("|cff00ccffForeverEventLog|r 设置")

    local closeBtn = CreateFrame("Button", nil, sf, "UIPanelCloseButton")
    closeBtn:SetPoint("TOPRIGHT", -4, -4)

    -- 设置项：事件记录总数上限
    local maxLabel = sf:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    maxLabel:SetPoint("TOPLEFT", 16, -54)
    maxLabel:SetText("事件记录上限:")

    local maxBox = CreateFrame("EditBox", nil, sf, "BackdropTemplate")
    maxBox:SetSize(100, 24)
    maxBox:SetPoint("LEFT", maxLabel, "RIGHT", 8, 0)
    maxBox:SetBackdrop(BACKDROP_PANEL)
    maxBox:SetBackdropColor(0.05, 0.06, 0.08, 0.95)
    maxBox:SetBackdropBorderColor(0.35, 0.38, 0.48, 0.9)
    maxBox:SetFontObject("GameFontHighlightSmall")
    maxBox:SetTextInsets(6, 6, 0, 0)
    maxBox:SetAutoFocus(false)
    maxBox:SetNumeric(true)
    maxBox:SetMaxLetters(6)
    sf.maxBox = maxBox

    local rangeHint = sf:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    rangeHint:SetPoint("LEFT", maxBox, "RIGHT", 8, 0)
    rangeHint:SetText(string.format("范围: %d - %d", minRec, maxRec))

    local defaultTip = "超出上限时将自动淘汰最早的事件，数值越大内存占用越高。"
    local feedback = sf:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    feedback:SetPoint("TOPLEFT", 16, -86)
    feedback:SetPoint("TOPRIGHT", -16, -86)
    feedback:SetJustifyH("LEFT")
    feedback:SetText(defaultTip)
    sf.feedback = feedback

    local function saveSettings()
        local raw = maxBox:GetText() or ""
        local val = tonumber(raw)
        if not val or val < minRec or val > maxRec then
            maxBox:SetBackdropBorderColor(0.95, 0.30, 0.30, 1.0)
            feedback:SetText(string.format("|cffff5c5c请输入 %d 到 %d 之间的整数！|r", minRec, maxRec))
            return
        end
        local ok, errMsg = self.app:SetMaxRecords(val)
        if ok then
            maxBox:SetBackdropBorderColor(0.35, 0.38, 0.48, 0.9)
            feedback:SetText(defaultTip)
            sf:Hide()
        else
            maxBox:SetBackdropBorderColor(0.95, 0.30, 0.30, 1.0)
            feedback:SetText("|cffff5c5c" .. tostring(errMsg or "设置失败") .. "|r")
        end
    end

    maxBox:SetScript("OnEnterPressed", function(eb)
        eb:ClearFocus()
        saveSettings()
    end)
    maxBox:SetScript("OnEscapePressed", function(eb)
        eb:ClearFocus()
        sf:Hide()
    end)

    local cancelBtn = createFlatButton(sf, 76, 24, "取消")
    cancelBtn:SetPoint("BOTTOMRIGHT", -16, 14)
    cancelBtn:SetScript("OnClick", function()
        sf:Hide()
    end)

    local saveBtn = createFlatButton(sf, 76, 24, "|cff4ce673保存|r")
    saveBtn:SetPoint("RIGHT", cancelBtn, "LEFT", -8, 0)
    saveBtn:SetScript("OnClick", saveSettings)

    sf:SetScript("OnShow", function()
        maxBox:SetText(tostring(self.app.db.maxRecords or Constants.DEFAULT_CONFIG.maxRecords))
        maxBox:SetBackdropBorderColor(0.35, 0.38, 0.48, 0.9)
        feedback:SetText(defaultTip)
    end)

    self.settingsFrame = sf
    return sf
end

function MainFrame:ToggleSettings()
    local sf = self:_ensureSettingsFrame()
    if sf:IsShown() then
        sf:Hide()
    else
        sf:Show()
    end
end

function MainFrame:Show()
    self.frame:Show()
end

function MainFrame:Hide()
    self.frame:Hide()
end

NS.MainFrame = MainFrame
return MainFrame
