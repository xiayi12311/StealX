---@class BP_Professer_Base_C:AActor
---@field ParticleSystem UParticleSystemComponent
---@field P_Team_Season1 UParticleSystemComponent
---@field P_Team_Season UParticleSystemComponent
---@field Widget2 UWidgetComponent
---@field Widget1 UWidgetComponent
---@field Widget UWidgetComponent
---@field SkeletalMesh3 USkeletalMeshComponent
---@field SkeletalMesh2 USkeletalMeshComponent
---@field SkeletalMesh1 USkeletalMeshComponent
---@field DefaultSceneRoot USceneComponent
--Edit Below--
---@type Stage_C
-- 孵蛋围观教授：三个头顶标牌（Widget / Widget1 / Widget2）的距离显隐。
-- 蓝图里三个 Widget 组件的 Space 都是 **Screen（屏幕空间）**：引擎自动正对相机、
-- 不被任何 3D 物体遮挡、不受 Actor 缩放影响（不拉伸发糊）。
-- 因此代码**不需要**再做任何朝向 / 位移 / 缩放干预，只负责按距离显隐：
-- Screen 标牌会穿透墙体，没有距离限制的话隔着墙也能看到。
-- 显隐条件：本地玩家**角色**离教授 ≤ WidgetShowDistance 时三个标牌一起显示，否则一起隐藏。
-- （按角色算而非相机：第三人称拉远视角时角色仍站在教授旁，标牌不该因此消失）
local BP_Professer_Base = {}

-- 标牌只在本地相机距教授这个距离（cm）内显示
BP_Professer_Base.WidgetShowDistance = 500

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
    for _, Component in ipairs({ self.Widget, self.Widget1, self.Widget2 }) do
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

--- 引擎回调：开启 Tick 并立刻按距离摆一次（相机可能晚于 BeginPlay 就绪，Tick 里会持续纠正）
--- 执行端：双端可用
function BP_Professer_Base:ReceiveBeginPlay()
    BP_Professer_Base.SuperClass.ReceiveBeginPlay(self)
    if not self:HasLocalPlayerOnThisEnd() then
        return
    end
    UGCActorComponentUtility.SetActorTickEnabled(self, true)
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
    self:UpdateWidgetsVisible()
end

return BP_Professer_Base
