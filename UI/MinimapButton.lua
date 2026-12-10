-- ForeverEventLog: UI/MinimapButton.lua
-- 零外部库依赖的小地图快捷入口按钮（左键开关窗口，右键启停记录，支持拖动）

local _, NS = ...
NS = NS or {}

local MinimapButton = {}

function MinimapButton.Create(app)
    if not Minimap then
        return nil
    end

    local btn = CreateFrame("Button", "ForeverEventLogMinimapButton", Minimap, "BackdropTemplate")
    btn:SetSize(28, 28)
    btn:SetFrameStrata("MEDIUM")
    btn:SetFrameLevel(8)
    btn:SetBackdrop({
        bgFile   = "Interface\\Buttons\\WHITE8x8",
        edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
        edgeSize = 10,
        insets   = { left = 2, right = 2, top = 2, bottom = 2 },
    })
    btn:SetBackdropColor(0.08, 0.14, 0.22, 0.92)
    btn:SetBackdropBorderColor(0.0, 0.80, 1.0, 0.95)
    btn:SetPoint("BOTTOMLEFT", Minimap, "BOTTOMLEFT", 4, 4)
    btn:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    btn:SetMovable(true)
    btn:RegisterForDrag("LeftButton")
    btn:SetScript("OnDragStart", btn.StartMoving)
    btn:SetScript("OnDragStop", btn.StopMovingOrSizing)

    local label = btn:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    label:SetPoint("CENTER", 0, 0)
    label:SetText("|cff00ccffEL|r")
    btn.label = label

    btn:SetScript("OnClick", function(_, mouseButton)
        if mouseButton == "RightButton" then
            app:ToggleRecording()
        else
            app:ToggleWindow()
        end
    end)

    btn:SetScript("OnEnter", function(self)
        if not GameTooltip then return end
        GameTooltip:SetOwner(self, "ANCHOR_LEFT")
        GameTooltip:AddLine("|cff00ccffForeverEventLog 无限服事件记录器|r")
        local state = app.collector:IsEnabled() and "|cff4ce673记录中|r" or "|cffff5c5c已暂停|r"
        GameTooltip:AddLine("状态: " .. state .. " | 已存: " .. tostring(app.ringBuffer:GetCount()) .. " 条", 1, 1, 1)
        GameTooltip:AddLine("左键: 打开/关闭事件窗口", 0.8, 0.8, 0.8)
        GameTooltip:AddLine("右键: 开启/暂停事件记录", 0.8, 0.8, 0.8)
        GameTooltip:Show()
    end)
    btn:SetScript("OnLeave", function()
        if GameTooltip then GameTooltip:Hide() end
    end)

    if app.db.showMinimapButton == false then
        btn:Hide()
    end

    return btn
end

NS.MinimapButton = MinimapButton
return MinimapButton
