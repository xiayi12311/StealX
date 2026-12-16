---@type BP_Dumbbell_C
local BP_Dumbbell = { TrainingData = "" }

function BP_Dumbbell:GetReplicatedProperties()
    return {"TrainingData", "Lazy"}
end

function BP_Dumbbell:ReceiveBeginPlay()
    BP_Dumbbell.SuperClass.ReceiveBeginPlay(self)
    if UGCGameSystem.IsServer() then return end
    self.GroundTransform = self.BarModel:GetRelativeTransform()
    self.TrainingChanged = UGCDelegateUtility.CreateLuaDelegate()
    self:RefreshTraining()
    self.TrainingChanged:Add(self.RefreshTraining, self)
end

function BP_Dumbbell:OnRep_TrainingData()
    if UGCGameSystem.IsServer() then return end
    if self.TrainingChanged then self.TrainingChanged:Broadcast() end
end

-- 仅供本模块使用。只移动模型，根节点和拾取范围保留在关卡摆放位置。
function BP_Dumbbell:RestoreModel()
    if UGCGameSystem.IsServer() then return end
    local Model = self.BarModel
    if not UE.IsValid(Model) or not UE.IsValid(self.RootComponent) or not self.GroundTransform then return end
    if Model:GetAttachParent() ~= self.RootComponent then
        local Keep = EAttachmentRule.KeepRelative
        Model:K2_AttachToComponent(self.RootComponent, "", Keep, Keep, Keep, false)
    end
    Model:K2_SetRelativeTransform(self.GroundTransform, false, nil, true)
    Model:SetVisibility(true, false)
end

-- 仅供本模块使用。同步可能先于持有者的 Pawn 到达，角色就绪后再挂接。
function BP_Dumbbell:UpdateHolder()
    if UGCGameSystem.IsServer() then return end
    local Data = self.HolderData
    if not Data then return end
    local Pawn = UGCGameSystem.GetPlayerPawnByPlayerKey(Data.Key)
    local Component = UE.IsValid(Pawn) and Pawn.YXDumbbellTrainingComponent or nil
    if self.HolderComponent ~= Component then
        if UE.IsValid(self.HolderComponent) then self.HolderComponent:ReleaseVisual(self) end
        self.HolderComponent = Component
    end
    if UE.IsValid(Component) then
        Component:ApplyTrainingState(self, Data)
    elseif UE.IsValid(self.BarModel) then
        self.BarModel:SetVisibility(false, false)
    end
end

-- 仅供本模块使用。
function BP_Dumbbell:ClearTrainingVisual()
    if UGCGameSystem.IsServer() then return end
    if self.VisualTimer then
        UGCTimerUtility.RemoveLuaTimer(self.VisualTimer)
        self.VisualTimer = nil
    end
    if UE.IsValid(self.HolderComponent) then self.HolderComponent:ReleaseVisual(self) end
    self.HolderComponent, self.HolderData = nil, nil
    self:RestoreModel()
end

-- 仅供本模块使用。放下只更新最后一轮，不重启动画或重复挂接。
function BP_Dumbbell:RefreshTraining()
    if UGCGameSystem.IsServer() then return end
    local Key, Serial, Start, Rate, Last = string.match(self.TrainingData or "", "^(%d+),(%d+),([%d%.]+),([%d%.]+),(%-?%d+)$")
    Key, Serial, Start, Rate, Last = tonumber(Key), tonumber(Serial), tonumber(Start), tonumber(Rate), tonumber(Last)
    if not Key or not Serial or not Start or not Rate or not Last then
        self:ClearTrainingVisual()
        return
    end
    local Data = self.HolderData
    if Data and Start < Data.Start then return end
    self.HolderData = {Key = Key, Serial = Serial, Start = Start, Rate = Rate, StopAfter = Last >= 0 and Last or nil}
    self:UpdateHolder()
    if not self.VisualTimer then
        self.VisualTimer = UGCTimerUtility.CreateLuaTimer(0.033, function()
            if UE.IsValid(self) then self:UpdateHolder() end
        end, true, nil, 0.033, false, false)
    end
end

function BP_Dumbbell:ReceiveEndPlay()
    if UGCGameSystem.IsServer() then
        if UE.IsValid(self.TrainingComponent) then self.TrainingComponent:FinishTraining() end
        self.TrainingComponent = nil
    else
        if self.TrainingChanged then self.TrainingChanged:Remove(self.RefreshTraining, self) end
        self.TrainingChanged = nil
        self:ClearTrainingVisual()
    end
    BP_Dumbbell.SuperClass.ReceiveEndPlay(self)
end

return BP_Dumbbell
