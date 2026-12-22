---@class BP_Professer_Base_C:AActor
---@field WidgetBubble_3 UWidgetComponent
---@field WidgetBubble_1 UWidgetComponent
---@field WidgetBubble_2 UWidgetComponent
---@field Widget_3 UWidgetComponent
---@field Widget_1 UWidgetComponent
---@field Widget_2 UWidgetComponent
---@field ParticleSystem UParticleSystemComponent
---@field P_Team_Season1 UParticleSystemComponent
---@field P_Team_Season UParticleSystemComponent
---@field SkeletalMesh3 USkeletalMeshComponent
---@field SkeletalMesh2 USkeletalMeshComponent
---@field SkeletalMesh1 USkeletalMeshComponent
---@field DefaultSceneRoot USceneComponent
--Edit Below--
local BP_Professer_Base = {}

-- 标牌和气泡共用本地角色距离（厘米）。台词依次对应 WidgetBubble_1 到 WidgetBubble_3。
BP_Professer_Base.WidgetShowDistance = 800
BP_Professer_Base.BubbleLines = {
    { "先记录纹饰特征", "这道纹路很少见！", "看，花纹连起来了！" },
    { "让我再瞧瞧……", "这颜色真特别！", "值得好好收藏！" },
    { "听，有动静吗？", "猜猜是什么品质？", "我可得仔细看！" },
}

-- 客户端独立播放，同一组教授同时只展示一句。
function BP_Professer_Base:StopBubble()
    if UGCGameSystem.IsServer() then return end
    if UE.IsValid(self.ActiveBubble) then
        self.ActiveBubble:HideBubble()
    end
    self.ActiveBubble = nil
    self.BubbleRemaining = 0
end

function BP_Professer_Base:UpdateBubble(DeltaTime)
    if UGCGameSystem.IsServer() then return end
    if not self.bWidgetsVisible then return end

    self.NextSpeech = self.NextSpeech - DeltaTime
    if self.ActiveBubble then
        self.BubbleRemaining = self.BubbleRemaining - DeltaTime
        if self.BubbleRemaining > 0 then return end
        self:StopBubble()
    end
    if self.NextSpeech > 0 then return end

    -- Widget 可能比 Actor 晚初始化。只在准备发言时查找，未就绪时稍后再试。
    self.NextSpeech = 0.25
    local Speakers, Previous = {}, nil
    for Index, Lines in ipairs(self.BubbleLines) do
        local Component = self["WidgetBubble_" .. Index]
        if UE.IsValid(Component) and #Lines > 0 then
            local Bubble = Component:GetUserWidgetObject()
            if UE.IsValid(Bubble) and Bubble.ShowBubble then
                local Candidate = { Index = Index, Widget = Bubble, Lines = Lines }
                if Index == self.LastSpeaker then
                    Previous = Candidate
                else
                    Speakers[#Speakers + 1] = Candidate
                end
            end
        end
    end
    local Speaker = #Speakers > 0 and Speakers[math.random(#Speakers)] or Previous
    if not Speaker then return end
    local Lines = Speaker.Lines
    local Last = self.LastBubbleLines[Speaker.Index]
    local Pick
    if Last and #Lines > 1 then
        Pick = (Last - 1 + math.random(#Lines - 1)) % #Lines + 1
    else
        Pick = math.random(#Lines)
    end
    local Duration = Speaker.Widget:ShowBubble(Lines[Pick])
    if not Duration then return end
    self.ActiveBubble = Speaker.Widget
    self.LastSpeaker = Speaker.Index
    self.LastBubbleLines[Speaker.Index] = Pick
    self.BubbleRemaining = Duration
    self.NextSpeech = 2 + math.random() * 2
end

-- ⭐ 标牌距离显隐（仅客户端表现）⭐

--- 本端是否存在本地玩家
--- 不能简单按 IsServer() 早退：教授由服务端 SpawnActor 生成，Listen Server 主机上 IsServer() 为真，
--- 早退会让主机玩家看不到标牌；纯 DS 则确实没有本地玩家，可以跳过。
--- 执行端：双端可用
---@return boolean 本端有本地玩家为 true
function BP_Professer_Base:HasLocalPlayerOnThisEnd()
    if not UGCGameSystem.IsServer() then
        return true
    end

    -- 服务端不能调 GetLocalPlayerController（客户端专属，会刷 API 环境错误警告）：
    -- 遍历所有 PC，找 Listen Server 主机自己的那个
    local Controllers = UGCGameSystem.GetAllPlayerController(false)
    if Controllers == nil then
        return false
    end

    for _, Controller in ipairs(Controllers) do
        if UE.IsValid(Controller) and UGCPlayerControllerSystem.IsLocalController(Controller) then
            return true
        end
    end

    return false
end

--- 取本地玩家角色（Pawn）的世界位置
--- 按**角色**而不是相机判定距离：第三人称把视角拉远时角色仍站在教授旁，标牌不该因此消失
--- ⚠️ GetLocalPlayerPawn 是**客户端专属**，服务端路径调用会刷 API 环境错误警告：
--- 服务端（Listen Server 主机）改为遍历 PC 找 IsLocalController 的那个，再按 PlayerKey 查 Pawn
--- 执行端：双端可用（无本地玩家 / 角色无效时返回 nil）
---@return Vector|nil 角色位置
function BP_Professer_Base:GetLocalPawnLocation()
    if not self:HasLocalPlayerOnThisEnd() then
        return nil
    end

    if not UGCGameSystem.IsServer() then
        -- 客户端：直接取本地 Pawn
        local Pawn = UGCGameSystem.GetLocalPlayerPawn()
        if not UE.IsValid(Pawn) then
            return nil
        end

        return UGCActorComponentUtility.GetActorLocation(Pawn)
    end

    -- 服务端（Listen Server 主机）：遍历所有 PC 找本地那个，再按 PlayerKey 查 Pawn
    local Controllers = UGCGameSystem.GetAllPlayerController(false)
    if Controllers == nil then
        return nil
    end

    for _, Controller in ipairs(Controllers) do
        if UE.IsValid(Controller) and UGCPlayerControllerSystem.IsLocalController(Controller) then
            local PlayerKey = tonumber(UGCGameSystem.GetPlayerKeyByPlayerController(Controller)) or 0
            if PlayerKey <= 0 then
                return nil
            end

            local Pawn = UGCGameSystem.GetPlayerPawnByPlayerKey(PlayerKey)
            if not UE.IsValid(Pawn) then
                return nil
            end

            return UGCActorComponentUtility.GetActorLocation(Pawn)
        end
    end

    return nil
end

--- 本地玩家角色是否离教授足够近（标牌的显示条件）
--- 执行端：双端可用（无本地玩家时为 false）
---@return boolean 在显示距离内为 true
function BP_Professer_Base:IsLocalPawnNearSelf()
    local PawnLocation = self:GetLocalPawnLocation()
    if PawnLocation == nil then
        return false
    end

    local SelfLocation = UGCActorComponentUtility.GetActorLocation(self)
    if SelfLocation == nil then
        return false
    end

    local DX = PawnLocation.X - SelfLocation.X
    local DY = PawnLocation.Y - SelfLocation.Y
    local DZ = PawnLocation.Z - SelfLocation.Z
    local MaxDistance = tonumber(self.WidgetShowDistance) or 500

    return (DX * DX + DY * DY + DZ * DZ) <= (MaxDistance * MaxDistance)
end

--- 显示/隐藏全部头顶标牌（幂等：状态没变不重复设置）
--- 执行端：双端可用（无本地玩家时为空操作）
---@param bVisible boolean true = 显示标牌
function BP_Professer_Base:SetWidgetsVisible(bVisible)
    if not self:HasLocalPlayerOnThisEnd() then
        return
    end
    if self.bWidgetsVisible == bVisible then
        return
    end

    self.bWidgetsVisible = bVisible
    if not UGCGameSystem.IsServer() then
        self:StopBubble()
        self.NextSpeech = 0.5
        for _, Component in pairs({ self.WidgetBubble_1, self.WidgetBubble_2, self.WidgetBubble_3 }) do
            if UE.IsValid(Component) then
                UGCActorComponentUtility.SetComponentVisible(Component, bVisible)
            end
        end
    end
    for _, Component in pairs({ self.Widget_1, self.Widget_2, self.Widget_3 }) do
        if UE.IsValid(Component) then
            UGCActorComponentUtility.SetComponentVisible(Component, bVisible)
        end
    end
end

--- 每帧按距离刷新三个标牌的显隐
--- 执行端：双端可用（无本地玩家时为空操作）
function BP_Professer_Base:UpdateWidgetsVisible()
    if not self:HasLocalPlayerOnThisEnd() then
        return
    end

    self:SetWidgetsVisible(self:IsLocalPawnNearSelf())
end

-- ⭐ 生成特效（仅本地玩家端表现）⭐
-- 三个特效组件由蓝图挂在教授身上（ParticleSystem / P_Team_Season / P_Team_Season1），
-- 代码只负责在生成时激活一次；粒子模板自身的时长、是否循环完全由蓝图决定，这里不干预。

--- 激活三个特效组件（生成时播一次；蓝图里若已勾 Auto Activate，这里等于重置重播）
--- 执行端：双端可用（仅本地玩家端播放；纯 DS 无本地玩家时为空操作）
function BP_Professer_Base:PlaySpawnEffects()
    for _, Component in ipairs({ self.ParticleSystem, self.P_Team_Season, self.P_Team_Season1 }) do
        if UE.IsValid(Component) then
            Component:Activate(true)
        end
    end
end

--- 主机使用 Tick，客户端定时刷新距离和气泡。
--- 执行端：双端可用
function BP_Professer_Base:ReceiveBeginPlay()
    BP_Professer_Base.SuperClass.ReceiveBeginPlay(self)
    if not self:HasLocalPlayerOnThisEnd() then
        return
    end
    if UGCGameSystem.IsServer() then
        UGCActorComponentUtility.SetActorTickEnabled(self, true)
    elseif not self.WidgetRefreshTimer then
        local LastTime = UGCGameSystem.GetTimeSeconds(self)
        self.WidgetRefreshTimer = UGCTimerUtility.CreateLuaTimer(0.1, function()
            if not UE.IsValid(self) then return end
            local Now = UGCGameSystem.GetTimeSeconds(self)
            self:UpdateWidgetsVisible()
            self:UpdateBubble(Now - LastTime)
            LastTime = Now
        end, true)
    end
    self.LastBubbleLines = {}
    self.bWidgetsVisible = nil
    self:UpdateWidgetsVisible()
    -- 标牌先摆好再播特效：特效调用万一失败也不影响标牌显示
    self:PlaySpawnEffects()
end

--- 引擎回调：每帧刷新标牌显隐，跟上玩家走动
--- 执行端：双端可用（无本地玩家时为空操作）
---@param DeltaTime number 帧间隔（秒）
function BP_Professer_Base:ReceiveTick(DeltaTime)
    BP_Professer_Base.SuperClass.ReceiveTick(self, DeltaTime)
    if UGCGameSystem.IsServer() then self:UpdateWidgetsVisible() end
end

function BP_Professer_Base:ReceiveEndPlay(EndPlayReason)
    if not UGCGameSystem.IsServer() then
        if self.WidgetRefreshTimer then
            UGCTimerUtility.RemoveLuaTimer(self.WidgetRefreshTimer)
            self.WidgetRefreshTimer = nil
        end
        self:StopBubble()
    end
    BP_Professer_Base.SuperClass.ReceiveEndPlay(self, EndPlayReason)
end

return BP_Professer_Base
