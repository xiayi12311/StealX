---@class BP_EnemyArrowComponent_C:UActorComponent
-- 许可沿用所属项目。每个组件只负责本地视口中指向其宿主的一枚箭头。
local BP_EnemyArrowComponent = {}

-- 注册可选的本地侦测读取函数。函数接收宿主和当前玩家，返回侦测中、已锁定和 0～1 进度。
-- 传 nil 恢复距离提示；组件在退场时释放该函数。
function BP_EnemyArrowComponent:SetDetectionProvider(provider)
    self.ArrowDetectionProvider = provider
end

-- 按当前玩家取状态，使重生换 Pawn 后仍读取正确玩家的进度。
function BP_EnemyArrowComponent:ReadDetection(player)
    local provider = self.ArrowDetectionProvider
    if not provider or not player then return false, false, 0 end
    local detecting, locked, progress = provider(self:GetOwner(), player)
    if locked then return false, true, 1 end
    return detecting == true, false, math.max(0, math.min(1, progress or 0))
end

-- 使未返回的异步请求失效，同时释放已创建的控件。死亡与 EndPlay 可以先后调用。
function BP_EnemyArrowComponent:StopArrow()
    self.ArrowStopped = true
    self.ArrowDetectionProvider = nil
    if self.ArrowTimer then
        UGCTimerUtility.RemoveLuaTimer(self.ArrowTimer)
        self.ArrowTimer = nil
    end
    if self.RetreatTimer then
        UGCTimerUtility.RemoveLuaTimer(self.RetreatTimer)
        self.RetreatTimer = nil
    end
    local widget = self.ArrowWidget
    self.ArrowWidget = nil
    if KismetSystemLibrary.IsValid(widget) then
        widget:RemoveFromParent()
        UGCWidgetUtility.DestroyWidget(widget)
    end
end

-- 在有本地视口的执行端创建提示。控件的实际类路径来自蓝图引用，随项目迁移更新。
function BP_EnemyArrowComponent:ReceiveBeginPlay()
    BP_EnemyArrowComponent.SuperClass.ReceiveBeginPlay(self)
    if not self.bAutoShowArrow or KismetSystemLibrary.IsDedicatedServer(self) or self.ArrowStopped then return end
    if not self.ArrowWidgetClass or self.NearDistanceCm < 0 or self.FarDistanceCm < self.NearDistanceCm
        or self.ArrowRefreshInterval <= 0 then
        ugcprint('[EnemyArrow] Invalid widget, distance thresholds or refresh interval: '..KismetSystemLibrary.GetPathName(self))
        return
    end
    local owner = self:GetOwner()
    local path = KismetSystemLibrary.GetPathName(self.ArrowWidgetClass)
    UGCWidgetUtility.CreateWidgetAsync(path, function(widget)
        if not KismetSystemLibrary.IsValid(widget) then
            ugcprint('[EnemyArrow] Cannot create widget: '..path)
            return
        end
        if not KismetSystemLibrary.IsValid(self) or self.ArrowStopped or not KismetSystemLibrary.IsValid(owner) then
            UGCWidgetUtility.DestroyWidget(widget)
            return
        end
        self.ArrowWidget = widget
        widget:BindArrow(self, owner)
        widget:AddToViewport(self.ViewportZOrder)
        widget:Refresh()
        self.ArrowTimer = UGCTimerUtility.CreateLuaTimer(self.ArrowRefreshInterval, function()
            if KismetSystemLibrary.IsValid(widget) then widget:Refresh() else self:StopArrow() end
        end, true)
        if self.ProgressRefreshInterval > 0 and self.ProgressRetreatPerSecond > 0 then
            self.RetreatTimer = UGCTimerUtility.CreateLuaTimer(self.ProgressRefreshInterval, function()
                if KismetSystemLibrary.IsValid(widget) then widget:RetreatProgress() else self:StopArrow() end
            end, true)
        end
    end)
end

-- 在宿主销毁或离开关卡时结束本地表现。
function BP_EnemyArrowComponent:ReceiveEndPlay(reason)
    self:StopArrow()
    BP_EnemyArrowComponent.SuperClass.ReceiveEndPlay(self, reason)
end

return BP_EnemyArrowComponent
