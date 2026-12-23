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
UGCGameSystem.UGCRequire('Script.YX_StealXConfig')
UGCGameSystem.UGCRequire('Script.Common.VectorHelper')
UGCGameSystem.UGCRequire('Script.Common.UGCGameData')
UGCGameSystem.UGCRequire('Script.Common.BigNumber')
UGCGameSystem.UGCRequire('Script.Common.PerformanceMonitor')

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

-- function UGCGameState:ReceiveTick(DeltaTime)

-- end
-- function UGCGameState:ReceiveEndPlay()
 
-- end
return UGCGameState;
