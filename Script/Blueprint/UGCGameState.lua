---@class UGCGameState_C:BP_UGCGameState_C
---@field YX_RPCComponent YX_RPCComponent_C
---@field YX_DayNightComponent YX_DayNightComponent_C
---@field SpecialBlockingVolume TSoftObjectPtr<ABlockingVolume>
---@field NumberUnitTable UDataTable
---@field NumberDecimalPlaces int32
--Edit Below--
local UGCGameState = {}
local Delegate = require("common.Delegate")
UGCGameSystem.UGCRequire('Script.Common.ue_enum_custom')
UGCGameSystem.UGCRequire('Script.Common.YX_Res')
UGCGameSystem.UGCRequire("Script.YX_StealXConfig")
UGCGameSystem.UGCRequire('Script.Common.VectorHelper')
UGCGameSystem.UGCRequire('Script.Common.UGCGameData')
UGCGameSystem.UGCRequire('Script.Common.BigNumber')
UGCGameSystem.UGCRequire('Script.Common.PerformanceMonitor')

local RainbowInterval = 0.05  -- 天然彩虹材质的刷新间隔（秒）。0.05 即每秒约 20 次，调小更平滑。
local RainbowSpeed = 2  -- 天然彩虹颜色的相位速度（弧度/秒）。正值越大变色越快，0 固定颜色。
local RainbowCenter = 0.5  -- 天然彩虹各颜色通道的中心强度（无单位）。
local RainbowAmplitude = 0.5  -- 通道上下变化的幅度（无单位），建议不超过中心强度。
local AppraisalProgressInterval = 0.1  -- 统一刷新附近鉴定标牌的间隔（秒）。不影响服务端鉴定完成时间。


-- 数字显示配置由本局 GameState 持有，只缓存 Lua 值。蓝图或表尚未就绪时留给后续刷新重试。
function UGCGameState:GetNumberDisplayConfig()
    if self.NumberDisplayConfig then return self.NumberDisplayConfig end
    local UnitTable = self.NumberUnitTable
    if not UE.IsValid(UnitTable) then return end
    local Rows = UGCGameSystem.GetDataTableData(UnitTable)
    -- OE 返回的 TableStruct 由 pairs 枚举行，空表和无有效行都由 BuildUnits 判断。
    if not Rows then return end
    local Units = BigNumber.BuildUnits(Rows)
    if not Units then return end
    self.NumberDisplayConfig = {
        Units = Units,
        DecimalPlaces = self.NumberDecimalPlaces,
    }
    return self.NumberDisplayConfig
end

function UGCGameState:ReceiveBeginPlay()
    local parent = UGCGameState.SuperClass
    if parent and parent.ReceiveBeginPlay then parent.ReceiveBeginPlay(self) end
    if UGCGameSystem.IsServer() then
        -- 60 秒点用于存档，15 秒点用于把玩家提前返回大厅
        UGCGameSystem.SetDSCloseNotify({ 60, 15 })
        -- 仅同步公有路线的最新轮次和专服时间。私有路线由所属控制器复制。
        self.WorldGuideCompleted = self.WorldGuideCompleted or ""
    else
        self.WorldGuideCompletedChanged = self.WorldGuideCompletedChanged or Delegate.New()
    end
end

-- 专服本局的玩家入体素盒事件。区域与体素从同一个 GameState 实例取委托。
function UGCGameState:GetVoxelPawnEnteredTrigger()
    if not UGCGameSystem.IsServer() then return end
    if not self.VoxelPawnEnteredTrigger then self.VoxelPawnEnteredTrigger = Delegate.New() end
    return self.VoxelPawnEnteredTrigger
end

-- 专服本局的玩家离开墓门事件。墓门脚本在服务端广播玩家键、Pawn 与门 Actor。
function UGCGameState:GetTombExited()
    if not UGCGameSystem.IsServer() then return end
    if not self.TombExited then self.TombExited = Delegate.New() end
    return self.TombExited
end

function UGCGameState:GetReplicatedProperties()
    return "WorldGuideCompleted"
end

function UGCGameState:OnRep_WorldGuideCompleted()
    if UGCGameSystem.IsServer() then return end
    if self.WorldGuideCompletedChanged then self.WorldGuideCompletedChanged:Broadcast(self.WorldGuideCompleted) end
end

-- 地表特殊阻挡体积：玩家常驻忽略，怪物按需切换；体积不移动，单向忽略即可。
function UGCGameState:GetSpecialBlockingVolume()
    local cached = self.SpecialBlockingVolumeActor
    if cached ~= nil and UE.IsValid(cached) then return cached end
    local soft = self.SpecialBlockingVolume
    -- 解析必须兜住，绝不抛错中断调用方。
    local okLoad, loaded = pcall(STExtraBlueprintFunctionLibrary.LoadObjectFromSoftObjectPtr, self, soft)
    local actor = okLoad and loaded or nil
    if not UE.IsValid(actor) then actor = soft end
    if not pcall(function() return actor:K2_GetActorLocation() end) then actor = nil end
    if not UE.IsValid(actor) then
        if not self.bSpecialVolumeMissing then
            self.bSpecialVolumeMissing = true
            ugcprint('[SpecialVolume] 未取到体积，检查 GameState 的 SpecialBlockingVolume 引用')
        end
        return nil
    end
    self.SpecialBlockingVolumeActor = actor
    -- UGC 的 GetActorBounds 给的是包围盒中心，半高只能从根组件包围盒取。
    local centerZ = actor:K2_GetActorLocation().Z
    local halfZ
    local root = UGCActorComponentUtility.GetRootComponent(actor)
    if UE.IsValid(root) then
        -- 双端的翻越检测只应找到真实地形。保留阻挡体积对守卫的通道响应。
        if root:GetCollisionObjectType() == ECollisionChannel.ECC_WorldStatic then
            root:SetCollisionObjectType(ECollisionChannel.ECC_WorldDynamic)
        end
        local ok, ext = pcall(function() return root:GetBoundsBoxExtent() end)
        if ok and ext and ext.Z and ext.Z > 0 and ext.Z ~= centerZ then halfZ = ext.Z end
    end
    if not halfZ then
        local _, ext = UGCActorComponentUtility.GetActorBounds(actor, true)
        if ext and ext.Z and ext.Z > 0 and ext.Z ~= centerZ then halfZ = ext.Z end
    end
    self.SpecialBlockingVolumeTopZ = halfZ and (centerZ + halfZ) or nil
    self.SpecialBlockingVolumeBottomZ = halfZ and (centerZ - halfZ) or nil
    ugcprint('[SpecialVolume] 体积已解析 ' .. tostring(UGCObjectUtility.GetObjectName(actor))
        .. ' 中心Z=' .. tostring(centerZ) .. ' 半高=' .. tostring(halfZ)
        .. ' 底面Z=' .. tostring(self.SpecialBlockingVolumeBottomZ) .. ' 顶面Z=' .. tostring(self.SpecialBlockingVolumeTopZ))
    return actor
end

-- 体积底面高度；取不到半高时返回 nil，调用方不做位置判定。
function UGCGameState:GetSpecialBlockingVolumeBottomZ()
    if not self:GetSpecialBlockingVolume() then return nil end
    return self.SpecialBlockingVolumeBottomZ
end

-- 忽略列表是弱引用，Pawn 销毁自动清理，不需要在 EndPlay 里移除。
function UGCGameState:SetPawnIgnoreSpecialVolume(Pawn, bIgnore)
    local ok, applied = pcall(function()
        local volume = self:GetSpecialBlockingVolume()
        if not volume or not UE.IsValid(Pawn) then return false end
        local root = UGCActorComponentUtility.GetRootComponent(Pawn)
        if not root then return false end
        root:IgnoreActorWhenMoving(volume, bIgnore)
        return true
    end)
    if not ok then
        if not self.bSpecialVolumeApplyFailed then
            self.bSpecialVolumeApplyFailed = true
            ugcprint('[SpecialVolume] 设置忽略失败 ' .. tostring(applied))
        end
        return false
    end
    return applied
end

-- 每局、每端各自维护稠密列表。交换末项删除，交互查询只读此列表。
--- 登记场景中的原始宝物。
--- 执行端：双端可用
---@param Actor BP_OriginalTreasure_Base_C 原始宝物实例
function UGCGameState:RegisterOriginalTreasure(Actor)
    if self.bTreasureClosing then return end
    self.OriginalTreasures = self.OriginalTreasures or {}
    self.OriginalTreasureIndices = self.OriginalTreasureIndices or {}
    if self.OriginalTreasureIndices[Actor] then return end
    local List = self.OriginalTreasures
    List[#List + 1] = Actor
    self.OriginalTreasureIndices[Actor] = #List
    self.TreasureRevision = (self.TreasureRevision or 0) + 1
end

--- 移除原始宝物登记。
--- 执行端：双端可用
---@param Actor BP_OriginalTreasure_Base_C 原始宝物实例
function UGCGameState:UnregisterOriginalTreasure(Actor)
    local Index = self.OriginalTreasureIndices and self.OriginalTreasureIndices[Actor]
    if not Index then return end
    self:SetAppraisalActive(Actor, false)
    local List = self.OriginalTreasures
    local Last = List[#List]
    List[Index] = Last
    self.OriginalTreasureIndices[Last] = Index
    List[#List] = nil
    self.OriginalTreasureIndices[Actor] = nil
    self.TreasureRevision = self.TreasureRevision + 1
end

-- 仅专服在登记通路或上绳时查询本区实际刷出的原始宝物，包含被带离出生点的野外宝物。
function UGCGameState:GetAreaTreasureRadius(AreaID, Axis)
    if not UGCGameSystem.IsServer() or not AreaID or AreaID <= 0 then return end
    local Largest
    for _,Item in ipairs(self.OriginalTreasures or {}) do
        if Item and UE.IsValid(Item) and not Item.BagSlot and not Item.bStoredInBag and not Item.bStoringInBag then
            local Spawn = Item.OriginalTreasureSpawnArea
            if Spawn and UE.IsValid(Spawn) and Spawn.AreaID == AreaID then
                local Radius = Item:GetPassageRadius(Axis)
                if not Radius then return end
                Largest = math.max(Largest or 0, Radius)
            end
        end
    end
    return Largest
end

--- 停止鉴定展示刷新。
--- 执行端：双端可用
function UGCGameState:StopAppraisalDisplay()
    if self.AppraisalDisplayTimer then
        UGCTimerUtility.RemoveLuaTimer(self.AppraisalDisplayTimer)
        self.AppraisalDisplayTimer = nil
    end
    self.AppraisalHost = nil
end

-- 专服只负责鉴定结算。主机和客户端仅在有鉴定任务时刷新标牌。
--- 更新宝物的鉴定展示状态。
--- 执行端：双端可用
---@param Actor BP_OriginalTreasure_Base_C 原始宝物实例
---@param bActive boolean 是否启用鉴定展示
function UGCGameState:SetAppraisalActive(Actor, bActive)
    if self.bTreasureClosing then return end
    if not bActive then
        if self.AppraisalDisplays then
            self.AppraisalDisplays[Actor] = nil
            if not next(self.AppraisalDisplays) then self:StopAppraisalDisplay() end
        end
        return
    end
    if UGCGameSystem.IsServer() then
        if self.bAppraisalDedicated == nil then
            self.bAppraisalDedicated = KismetSystemLibrary.IsDedicatedServer(self)
        end
        if self.bAppraisalDedicated then return end
    end
    self.AppraisalDisplays = self.AppraisalDisplays or {}
    self.AppraisalDisplays[Actor] = true
    if not self.AppraisalDisplayTimer then
        self.AppraisalDisplayTimer = UGCTimerUtility.CreateLuaTimer(AppraisalProgressInterval, function()
            if UE.IsValid(self) and self.AppraisalDisplayTimer then self:RefreshAppraisalDisplays() end
        end, true)
        if not self.AppraisalDisplayTimer then
            ugcprint("[UGCGameState] 鉴定标牌定时器创建失败，刷新间隔=" .. tostring(AppraisalProgressInterval))
        end
    end
end

--- 查找观察鉴定进度的角色。
--- 执行端：双端可用（客户端取本地角色，主机取房主角色）
---@return UGCPlayerPawn_C|nil 当前观察者
function UGCGameState:GetAppraisalViewer()
    if not UGCGameSystem.IsServer() then return UGCGameSystem.GetLocalPlayerPawn() end
    if not UE.IsValid(self.AppraisalHost) then
        for _, PC in ipairs(UGCGameSystem.GetAllPlayerController(false) or {}) do
            if UE.IsValid(PC) and UGCPlayerControllerSystem.IsLocalController(PC) then
                self.AppraisalHost = PC
                break
            end
        end
    end
    if not UE.IsValid(self.AppraisalHost) then return end
    local Key = tonumber(UGCGameSystem.GetPlayerKeyByPlayerController(self.AppraisalHost))
    if Key and Key > 0 then return UGCGameSystem.GetPlayerPawnByPlayerKey(Key) end
end

--- 刷新各宝物的鉴定展示。
--- 执行端：双端可用（客户端和主机刷新，专服不启动刷新）
function UGCGameState:RefreshAppraisalDisplays()
    local Pawn = self:GetAppraisalViewer()
    local Origin = UE.IsValid(Pawn) and UGCActorComponentUtility.GetActorLocation(Pawn)
    local Now = self:GetServerWorldTimeSeconds()
    for Actor in pairs(self.AppraisalDisplays) do
        if UE.IsValid(Actor) and Actor:IsIncubating() then
            Actor:TickIncubateWidget(Origin, Now)
        else
            self.AppraisalDisplays[Actor] = nil
        end
    end
    if not next(self.AppraisalDisplays) then self:StopAppraisalDisplay() end
end

-- 展台预摆，注册时去重，销毁时移出。两个展台蓝图共用这份列表。
--- 登记领地展台。
--- 执行端：双端可用
---@param Stand AActor 领地展台实例
function UGCGameState:RegisterDisplayTable(Stand)
    if self.bTreasureClosing or Stand.DisplayRegistry == self then return end
    self.DisplayStands = self.DisplayStands or {}
    table.insert(self.DisplayStands, Stand)
    Stand.DisplayRegistry = self
end

--- 移除展台登记。
--- 执行端：双端可用
---@param Stand AActor 领地展台实例
function UGCGameState:UnregisterDisplayTable(Stand)
    for I, Item in ipairs(self.DisplayStands or {}) do
        if Item == Stand then
            table.remove(self.DisplayStands, I)
            break
        end
    end
    Stand.DisplayRegistry = nil
end

-- 成品按实例登记。换抱时新旧宝物可能短暂同属一个玩家，注销只清自己的索引。
--- 登记成品宝物。
--- 执行端：双端可用
---@param Actor BP_Treasure_Base_C 成品宝物实例
function UGCGameState:RegisterFinishedTreasure(Actor)
    if self.bTreasureClosing then return end
    self.FinishedTreasures = self.FinishedTreasures or {}
    self.FinishedTreasures[Actor] = true
    self.HeldTreasures = self.HeldTreasures or {}
    self:UpdateHeldTreasure(Actor)
end

--- 更新手持宝物索引。
--- 执行端：双端可用
---@param Actor BP_Treasure_Base_C 成品宝物实例
---@param bRemoving boolean 是否移除手持记录
function UGCGameState:UpdateHeldTreasure(Actor, bRemoving)
    if not self.FinishedTreasures or not self.FinishedTreasures[Actor] then return end
    local bPublic = not bRemoving and Actor:IsCoffinDrop()
    if bPublic or (self.CoffinDrops and self.CoffinDrops[Actor]) then
        self.CoffinDrops = self.CoffinDrops or {}
        self.CoffinDrops[Actor] = bPublic or nil
        self.TreasureRevision = (self.TreasureRevision or 0) + 1
    end
    local Old = Actor.IndexedHolderKey
    local Key = not bRemoving and Actor:IsHeld() and tonumber(Actor.HolderKey) or 0
    if Key <= 0 then Key = nil end
    if Old ~= Key then
        local Previous = Old and self.HeldTreasures[Old]
        if Previous then
            for I = #Previous, 1, -1 do
                if Previous[I] == Actor then table.remove(Previous, I) break end
            end
            if #Previous == 0 then self.HeldTreasures[Old] = nil end
        end
        Actor.IndexedHolderKey = Key
        if Key then
            local Held = self.HeldTreasures[Key] or {}
            Held[#Held + 1] = Actor
            self.HeldTreasures[Key] = Held
        end
    end
    if bRemoving then self.FinishedTreasures[Actor] = nil end
end

-- 所有彩虹使用相同相位，一轮只生成一个颜色。
--- 停止彩虹材质刷新定时器。
--- 执行端：仅客户端
function UGCGameState:StopRainbowTimer()
    if UGCGameSystem.IsServer() then return end
    if self.RainbowTimer then
        UGCTimerUtility.RemoveLuaTimer(self.RainbowTimer)
        self.RainbowTimer = nil
    end
    self.RainbowColor = nil
end

--- 刷新已登记的彩虹材质。
--- 执行端：仅客户端
function UGCGameState:RefreshRainbowMaterials()
    if UGCGameSystem.IsServer() then return end
    local T = UGCGameSystem.GetTimeSeconds(self) * RainbowSpeed
    local Phase = 2 * math.pi / 3
    local Center, Amplitude = RainbowCenter, RainbowAmplitude
    self.RainbowColor = KismetMathLibrary.MakeColor(
        Center + Amplitude * math.sin(T), Center + Amplitude * math.sin(T + Phase),
        Center + Amplitude * math.sin(T + 2 * Phase), 1)
    for Actor, Material in pairs(self.RainbowMaterials) do
        if UE.IsValid(Actor) and UE.IsValid(Material) then
            Material:SetVectorParameterValue("Tint1", self.RainbowColor)
        else
            self.RainbowMaterials[Actor] = nil
        end
    end
    if not next(self.RainbowMaterials) then self:StopRainbowTimer() end
end

--- 更新宝物的彩虹材质登记。
--- 执行端：仅客户端
---@param Actor BP_Treasure_Base_C 成品宝物实例
---@param Material UMaterialInstanceDynamic|nil 彩虹动态材质，传 nil 时取消登记
function UGCGameState:SetRainbowMaterial(Actor, Material)
    if UGCGameSystem.IsServer() or self.bTreasureClosing then return end
    if not UE.IsValid(Material) then
        if self.RainbowMaterials then
            self.RainbowMaterials[Actor] = nil
            if not next(self.RainbowMaterials) then self:StopRainbowTimer() end
        end
        return
    end
    self.RainbowMaterials = self.RainbowMaterials or {}
    self.RainbowMaterials[Actor] = Material
    if self.RainbowTimer then
        Material:SetVectorParameterValue("Tint1", self.RainbowColor)
        return
    end
    self:RefreshRainbowMaterials()
    self.RainbowTimer = UGCTimerUtility.CreateLuaTimer(RainbowInterval, function()
        if UE.IsValid(self) and self.RainbowTimer then self:RefreshRainbowMaterials() end
    end, true)
end

--- 结束游戏并清理刷新任务。
--- 执行端：双端可用
function UGCGameState:ReceiveEndPlay()
    self.bTreasureClosing = true
    if not UGCGameSystem.IsServer() then self:StopRainbowTimer() end
    self.RainbowMaterials = nil
    self.CoffinDrops = nil
    self.FinishedTreasures = nil
    self.HeldTreasures = nil
    self.DisplayStands = nil
    self.FloatCamera = nil
    self:StopAppraisalDisplay()
    self.AppraisalDisplays = nil
    self.OriginalTreasureIndices = nil
    self.OriginalTreasures = nil
    self.AppraisalClasses = nil
    local Parent = UGCGameState.SuperClass
    if Parent and Parent.ReceiveEndPlay then Parent.ReceiveEndPlay(self) end
end

return UGCGameState;
