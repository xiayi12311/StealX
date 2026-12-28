---@class BP_AreaGate_C:AActor
---@field NightMask UStaticMeshComponent
---@field Widget UWidgetComponent
---@field DefaultSceneRoot USceneComponent
--Edit Below--
local BP_AreaGate = {}

function BP_AreaGate:ReceiveBeginPlay()
    BP_AreaGate.SuperClass.ReceiveBeginPlay(self)
    if not UGCGameSystem.IsServer() and UE.IsValid(self.NightMask) then
        -- 关卡实例可能仍保留旧材质覆盖。
        self.NightMask:SetMaterial(0, nil)
    end
    self.PhaseMessage = "YX.DayNight.PhaseChanged"
    UGCGenericMessageSystem.RegisterUserDefinedMessage(self.PhaseMessage)
    UGCGenericMessageSystem.ListenUserDefinedGlobalMessage(self, self.PhaseMessage, self,
        function(...) self:OnPhaseChanged(...) end)
    -- 组件可能晚于本 Actor 就绪，先按当前阶段初始化，等下一次广播纠正
    local Component = self:GetDayNightComponent()
    self:ApplyPhase(Component and Component:GetPhase() or "Day")
    if not UGCGameSystem.IsServer() then
        self.RefreshTimer = UGCTimerUtility.CreateLuaTimer(0.5, function()
            if UE.IsValid(self) then self:RefreshCountdown() end
        end, true)
    end
end

function BP_AreaGate:ReceiveEndPlay()
    if self.RefreshTimer ~= nil then
        UGCTimerUtility.RemoveLuaTimer(self.RefreshTimer)
        self.RefreshTimer = nil
    end
    if self.PhaseMessage ~= nil then
        UGCGenericMessageSystem.UnListenUserDefinedMessage(self, self.PhaseMessage)
        self.PhaseMessage = nil
    end
    BP_AreaGate.SuperClass.ReceiveEndPlay(self)
end

function BP_AreaGate:GetDayNightComponent()
    local GameState = UGCGameSystem.GetGameState()
    if not UE.IsValid(GameState) then return nil end
    local Component = GameState.YX_DayNightComponent
    if not UE.IsValid(Component) then return nil end
    return Component
end

-- GMP 回调首参会被丢弃，真正的参数从第二个开始
function BP_AreaGate:OnPhaseChanged(_, Phase, Remain)
    self:ApplyPhase(Phase)
end

-- Night 关墙，Day 开墙；3D 倒计时由 RefreshCountdown 控制显隐
function BP_AreaGate:ApplyPhase(Phase)
    self.bNight = Phase == "Night"
    local Mask = self.NightMask
    if UE.IsValid(Mask) then
        Mask:SetCollisionEnabled(self.bNight and 3 or 0)
        if not UGCGameSystem.IsServer() then
            Mask:SetVisibility(self.bNight, false, false)
            Mask:SetHiddenInGame(not self.bNight, false)
        end
    end
    self:RefreshCountdown()
end

-- 彻底天黑（夜晚前 2 秒混入结束）后才出现，从 10 数到 1；混入期间与白天隐藏
function BP_AreaGate:RefreshCountdown()
    if UGCGameSystem.IsServer() then return end
    local Text = ""
    local bShow = false
    if self.bNight then
        local Component = self:GetDayNightComponent()
        local Seconds = math.ceil(Component and Component:GetRemainSeconds() or 0)
        if Seconds <= 10 and Seconds >= 1 then
            bShow = true
            Text = tostring(Seconds)
        end
    end
    if UE.IsValid(self.Widget) then
        self.Widget:SetVisibility(bShow)
        local UserWidget = UGCWidgetUtility.GetWidgetComponentUserWidget(self.Widget)
        if UE.IsValid(UserWidget) and UserWidget.SetCountdownText ~= nil then
            UserWidget:SetCountdownText(Text)
        end
    end
end

return BP_AreaGate
