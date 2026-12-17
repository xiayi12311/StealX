---@class BP_Treasure_Base_C:AActor
---@field StaticMesh UStaticMeshComponent
---@field DefaultSceneRoot USceneComponent
--Edit Below--
-- 鉴定后生成的宝物：类固定就是本蓝图，外观网格在生成时由外部（宝物表 TreasurePath）指定。
-- 换网格（SetStaticMesh）不参与网络复制，所以路径本身走复制属性 TreasureMeshPath：
-- 服务端写入路径并在本端先换好，客户端在 OnRep_TreasureMeshPath 里各自换一次。
local BP_Treasure_Base = {}

-- 归属玩家 Key（鉴定者，0 = 未知）：仅服务端写入，不参与复制
BP_Treasure_Base.OwnerKey = 0
BP_Treasure_Base.CrowdID = 0
BP_Treasure_Base.CoinsPerSecond = 0

-- 外观网格路径（复制属性）
BP_Treasure_Base.TreasureMeshPath = ""

-- 外观缩放（继承原始宝物的随机尺寸，XYZ 统一）：Actor 缩放不参与网络复制，
-- 数值走复制属性，客户端在 OnRep_TreasureScale 里各自应用
BP_Treasure_Base.TreasureScale = 1

-- 携带状态：宝物只有两种去处——被玩家抱着、摆在展台上（不能随手放下）
BP_Treasure_Base.STATE_FREE = 0
BP_Treasure_Base.STATE_HELD = 1
BP_Treasure_Base.STATE_PLACED = 2

-- 当前状态（复制属性）
BP_Treasure_Base.TreasureState = 0
-- 持有者玩家 Key（0 = 无人持有；复制属性）
BP_Treasure_Base.HolderKey = 0
-- 被抱在头顶时相对角色原点的 Z 偏移（角色原点在胶囊体中心，原点上方约 130 是头顶）
BP_Treasure_Base.CarryOffsetZ = 100

-- 展台名称仅用于核对复制后的附着目标，空串表示未陈列。
BP_Treasure_Base.DisplayTableName = ""

-- 网格缓存：路径 -> UStaticMesh，同一路径只 LoadObject 一次
BP_Treasure_Base.MeshCache = {}

local CoinItemID = 8310002
local SettlementSeconds = 5
local IncomeTextHeight = 220
local IncomeTextScale = 1.0
local IncomeTextColor = { R = 1, G = 0.65, B = 0.02, A = 1 }
BP_Treasure_Base.IncomeTextData = ""

-- Crowd 中心沿展物水平前向偏移的距离（厘米）
local CrowdDistance = 300
-- 在 Crowd 中心垂直向下探地，起点和终点分别高于、低于展物原点的距离（厘米）
local CrowdTraceUp, CrowdTraceDown = 2000, 5000

local function StopIncomeText(Actor)
    if UGCGameSystem.IsServer() then return end
    if Actor.IncomeTextTimer then
        UGCTimerUtility.RemoveLuaTimer(Actor.IncomeTextTimer)
        Actor.IncomeTextTimer = nil
    end
    if Actor.IncomeLabel then
        Actor.IncomeLabel:Close()
        Actor.IncomeLabel = nil
    end
end

function BP_Treasure_Base:ApplyIncomeText(Data)
    if UGCGameSystem.IsServer() then return end
    StopIncomeText(self)
    local Owner, Amount = (Data or ""):match("^(%d+):(%d+)$")
    if not Owner then return end
    local OwnerKey = tonumber(Owner)
    local PC = UGCGameSystem.GetLocalPlayerController()
    if not UGCObjectUtility.IsObjectValid(PC) or UGCGameSystem.GetPlayerKeyByPlayerController(PC) ~= OwnerKey then return end
    local Text = "+" .. Amount .. "金币"
    self.IncomeTextTimer = UGCTimerUtility.CreateLuaTimer(1, function()
        if not UGCObjectUtility.IsObjectValid(self) or not self.IncomeTextTimer then return end
        if not UGCObjectUtility.IsObjectValid(PC) or UGCGameSystem.GetPlayerKeyByPlayerController(PC) ~= OwnerKey then
            StopIncomeText(self)
            return
        end
        local Floats = PC.YXFloatTextComponent
        if UGCObjectUtility.IsObjectValid(Floats) then
            if self.IncomeLabel then self.IncomeLabel:Close() end
            self.IncomeLabel = Floats:ShowFloatTextAt(self, IncomeTextHeight, Text, IncomeTextColor, IncomeTextScale)
        end
    end, true)
end

function BP_Treasure_Base:OnRep_IncomeTextData()
    if UGCGameSystem.IsServer() then return end
    if self.IncomeTextChanged then self.IncomeTextChanged:Broadcast(self.IncomeTextData) end
end

--- 引擎回调：按已同步过来的路径补一次网格（客户端初始复制不一定触发 OnRep，这里兜底）
--- 执行端：双端可用
function BP_Treasure_Base:ReceiveBeginPlay()
    BP_Treasure_Base.SuperClass.ReceiveBeginPlay(self)

    if self.TreasureMeshPath ~= nil and tostring(self.TreasureMeshPath) ~= "" then
        self:ApplyTreasureMesh(self.TreasureMeshPath)
    end

    -- 缩放同理：初始复制不一定触发 OnRep，这里按已同步的值补一次
    self:RefreshPresentation()
    if not UGCGameSystem.IsServer() then
        self.VisitTargetChanged = UGCDelegateUtility.CreateLuaDelegate()
        self.IncomeTextChanged = UGCDelegateUtility.CreateLuaDelegate()
        self.IncomeTextChanged:Add(self.ApplyIncomeText, self)
        self:ApplyIncomeText(self.IncomeTextData)
        self:OnRep_DisplayTableName()
    end
end

function BP_Treasure_Base:ReceiveEndPlay()
    if UGCGameSystem.IsServer() then
        self:ReleaseCarryPose()
        self:ReleaseDisplay()
        self:RemoveCrowd(true)
    else
        if self.VisitTargetChanged then
            self.VisitTargetChanged:Broadcast(false, "")
            self.VisitTargetChanged = nil
        end
        StopIncomeText(self)
        if self.IncomeTextChanged then
            self.IncomeTextChanged:Remove(self.ApplyIncomeText, self)
            self.IncomeTextChanged = nil
        end
        self:CancelDisplayCheck()
    end
    BP_Treasure_Base.SuperClass.ReceiveEndPlay(self)
end

--- 声明需要网络复制的属性（服务端写、客户端收）
--- 执行端：双端可用（引擎在类注册时调用）
---@return string 复制属性名列表
function BP_Treasure_Base:GetReplicatedProperties()
    return "TreasureMeshPath", "TreasureScale", "TreasureState", "HolderKey",
        "DisplayTableName", "IncomeTextData"
end

--- 声明本类可用的服务端 RPC（当前没有）
--- 执行端：双端可用（引擎在类注册时调用）
function BP_Treasure_Base:GetAvailableServerRPCs()
    return
end

-- ⭐ 外观：按外部传入的路径换静态网格 ⭐
-- 宝物表里的路径可能是三种写法，统一在这里规范化：
--   1) '/Game/Arts_Timeliness/.../CG013_2th_chicken_01.CG013_2th_chicken_01'（编辑器复制出来的引用，带引号）
--   2) /Game/...（和平精英目录资源，原样使用）
--   3) Asset/Mesh/X/X.X（项目习惯的相对路径，补工程前缀）

-- 宝物表旧路径修正：宝物网格已从 Asset/Mesh/Ding 迁到 Asset/Art/Treasure/Ding（对象名大小写也不同），
-- 表里仍写旧路径时按映射改到现有资源；宝物表更新后可删掉这张表
local LegacyAssetPathMap = {
    ["Asset/Mesh/Ding/DIng_2.Ding_2"] = "Asset/Art/Treasure/Ding/Ding_2.Ding_2",
    ["Asset/Mesh/Ding/Ding_original.Ding_original"] = "Asset/Art/Treasure/Ding/Ding_original.Ding_original",
}

--- 规范化资源路径
--- 执行端：双端可用（服务端写入与客户端应用都走这里）
---@param Path string|nil 表里填的原始路径
---@return string|nil 规范化后的完整路径，空/无效返回 nil
local function NormalizeAssetPath(Path)
    if Path == nil then
        return nil
    end

    -- 去掉首尾空白（复制粘贴经常带空格）
    local P = string.gsub(tostring(Path), "^%s*(.-)%s*$", "%1")

    -- 复制引用文本：取引号里的路径本体，丢掉外面的表达式外壳或类名前缀
    local Quoted = string.match(P, "['\"]([^'\"]+)['\"]")
    if Quoted ~= nil then
        P = string.gsub(Quoted, "^%s*(.-)%s*$", "%1")
    end

    if P == "" or P == "None" then
        return nil
    end

    -- 旧目录/旧大小写的路径改到现有资源路径（相对与绝对写法都兼容）
    local NewPath = LegacyAssetPathMap[P]
    if NewPath == nil then
        for OldPath, MappedPath in pairs(LegacyAssetPathMap) do
            local Suffix = "/" .. OldPath
            if string.sub(P, -#Suffix) == Suffix then
                NewPath = MappedPath
                break
            end
        end
    end
    if NewPath ~= nil then
        P = NewPath
    end

    if string.sub(P, 1, 1) ~= "/" then
        P = UGCGameSystem.GetUGCResourcesFullPath(P)
    end

    return P
end

--- 写入外观网格路径并立即在本端换好；路径无效则什么都不做（保持蓝图默认网格）
--- 执行端：仅服务端
---@param MeshPath string|nil 网格资源路径
---@return boolean 换网格成功为 true
function BP_Treasure_Base:SetTreasureMeshPath(MeshPath)
    if not UGCGameSystem.IsServer() then
        return false
    end

    local Path = NormalizeAssetPath(MeshPath)
    if Path == nil then
        return false
    end

    self.TreasureMeshPath = Path
    return self:ApplyTreasureMesh(Path)
end

--- 换网格（服务端/客户端都会调用）：同一路径只加载一次，失败不再重试
--- 执行端：双端可用
---@param MeshPath string|nil 网格资源路径
---@return boolean 换网格成功为 true
function BP_Treasure_Base:ApplyTreasureMesh(MeshPath)
    if self.StaticMesh == nil then
        return false
    end

    local Path = NormalizeAssetPath(MeshPath)
    if Path == nil then
        return false
    end

    local Mesh = BP_Treasure_Base.MeshCache[Path]
    if Mesh == nil then
        Mesh = UGCObjectUtility.LoadObject(Path)
        if not UGCObjectUtility.IsObjectValid(Mesh) then
            ugcprint("[BP_Treasure_Base] 加载宝物网格失败: " .. Path)
            return false
        end
        BP_Treasure_Base.MeshCache[Path] = Mesh
    end

    self.StaticMesh:SetStaticMesh(Mesh)
    return true
end

--- 网格路径同步过来后换网格
--- 执行端：仅客户端（复制属性回调）
function BP_Treasure_Base:OnRep_TreasureMeshPath()
    if UGCGameSystem.IsServer() then return end
    self:ApplyTreasureMesh(self.TreasureMeshPath)
    self:RefreshPresentation()
end

-- ⭐ 外观缩放：沿用原始宝物的 XYZ 统一缩放 ⭐

--- 写入缩放值并立即在本端生效；没配或填了 0/负数按 1（缩放 0 会让宝物隐形、碰撞退化）
--- 执行端：仅服务端
---@param Scale number 缩放值
---@return boolean 恒为 true
function BP_Treasure_Base:SetTreasureScale(Scale)
    if not UGCGameSystem.IsServer() then
        return false
    end

    local S = tonumber(Scale)
    if S == nil or S <= 0 then
        S = 1
    end

    self.TreasureScale = S
    return self:ApplyTreasureScale(S)
end

--- 应用 XYZ 统一缩放（服务端/客户端都会调用）
--- 执行端：双端可用
---@param Scale number 缩放值（非正按 1 处理）
---@return boolean 恒为 true
function BP_Treasure_Base:ApplyTreasureScale(Scale)
    local S = tonumber(Scale)
    if S == nil or S <= 0 then
        S = 1
    end

    self:SetActorScale3D(Vector.New(S, S, S))
    return true
end

--- 缩放同步过来后应用
--- 执行端：仅客户端（复制属性回调）
function BP_Treasure_Base:OnRep_TreasureScale()
    if UGCGameSystem.IsServer() then return end
    self:RefreshPresentation()
end

--- 取归属玩家 Key（0 = 未知）
--- 执行端：双端可用（当前只有服务端写入）
---@return number 归属玩家 Key
function BP_Treasure_Base:GetOwnerKey()
    return tonumber(self.OwnerKey) or 0
end

-- ⭐ 携带 / 陈列（状态由服务端推进，走复制属性同步）⭐
-- 宝物不能随手放下：唯一的去处是展台（交互按钮「展示」）

function BP_Treasure_Base:IsHeld()
    return self.TreasureState == self.STATE_HELD
end

function BP_Treasure_Base:IsPlaced()
    return self.TreasureState == self.STATE_PLACED
end

function BP_Treasure_Base:IsHeldByKey(PlayerKey)
    local Holder = tonumber(self.HolderKey) or 0
    return self:IsHeld() and Holder ~= 0 and Holder == tonumber(PlayerKey)
end

local function SettleIncome(Treasure, Income)
    if not UGCGameSystem.IsServer() then return end
    -- 按累计整秒扣除实际到账数，避免定时器漂移和取回时重复结算。
    local Seconds = math.floor(UGCGameSystem.GetTimeSeconds(Treasure) - Income.Start)
    local Due = Seconds * Treasure.CoinsPerSecond - Income.Paid
    if Due <= 0 then return end

    local PC = UGCGameSystem.GetPlayerControllerByPlayerKey(Income.OwnerKey)
    local Added = 0
    if UGCObjectUtility.IsObjectValid(PC) and UGCBackpackSystemV2.CheckInitPersistCompleted(PC) then
        Added = PC:YXAddItem(CoinItemID, Due) or 0
        Income.Paid = Income.Paid + Added
    end
    if Added < Due and Treasure.DisplayIncome ~= Income then
        ugcprint(string.format("[BP_Treasure_Base] 展示结束仍有金币未到账 OwnerKey=%s 数量=%d",
            tostring(Income.OwnerKey), Due - Added))
    end
end

function BP_Treasure_Base:StartIncome()
    if not UGCGameSystem.IsServer() then return end
    local Key = self:GetOwnerKey()
    if Key <= 0 or self.CoinsPerSecond <= 0 or self.DisplayIncome then return end
    local Income = { OwnerKey = Key, Start = UGCGameSystem.GetTimeSeconds(self), Paid = 0 }
    self.DisplayIncome = Income
    self.IncomeTextData = string.format("%d:%d", Key, self.CoinsPerSecond)
    Income.Timer = UGCTimerUtility.CreateLuaTimer(SettlementSeconds, function()
        if UGCObjectUtility.IsObjectValid(self) and self.DisplayIncome == Income and self:IsPlaced() then
            SettleIncome(self, Income)
        end
    end, true)
end

function BP_Treasure_Base:StopIncome()
    if not UGCGameSystem.IsServer() then return end
    local Income = self.DisplayIncome
    if not Income then return end
    self.DisplayIncome = nil
    self.IncomeTextData = ""
    if Income.Timer then UGCTimerUtility.RemoveLuaTimer(Income.Timer) end
    SettleIncome(self, Income)
end

function BP_Treasure_Base:SpawnCrowd(Table)
    if not UGCGameSystem.IsServer() then return end
    if UGCObjectUtility.IsObjectValid(self.CrowdActor) then return end
    local Lineup = UGCGameData.GetCrowdLineup(self.CrowdID)
    if not Lineup then return end

    local Loc = UGCActorComponentUtility.GetActorLocation(self)
    local Rot = UGCActorComponentUtility.GetActorRotation(self)
    if not Loc or not Rot then return end

    local Angle = math.rad(Rot.Yaw)
    local Position = {
        X = Loc.X + CrowdDistance * math.cos(Angle),
        Y = Loc.Y + CrowdDistance * math.sin(Angle),
        Z = Loc.Z,
    }
    local Ignore = { Table }
    for _, Pawn in pairs(UGCGameSystem.GetAllPlayerPawn() or {}) do
        if UGCObjectUtility.IsObjectValid(Pawn) then
            Ignore[#Ignore + 1] = Pawn
        end
    end
    local Start = { X = Position.X, Y = Position.Y, Z = Loc.Z + CrowdTraceUp }
    local Finish = { X = Position.X, Y = Position.Y, Z = Loc.Z - CrowdTraceDown }
    local bHit, Hit = UGCSceneQueryUtility.QueryByLineSingle(self, Start, Finish,
        ESceneQueryType.TraceTeleport, Ignore, true)
    if bHit and Hit and not Hit.bStartPenetrating and Hit.ImpactPoint then
        Position.Z = Hit.ImpactPoint.Z
    end

    local Facing = { Roll = 0, Pitch = 0, Yaw = Rot.Yaw + 90 }
    local Crowd = UGCGameSystem.UGCRequire("Script.Art.Room.Crowd")
    self.CrowdActor = Crowd.SpawnCrowd(Position, Facing, Lineup, true)
end

function BP_Treasure_Base:RemoveCrowd(bImmediate)
    if not UGCGameSystem.IsServer() then return end
    local Actor = self.CrowdActor
    self.CrowdActor = nil
    if not UGCObjectUtility.IsObjectValid(Actor) then return end

    if bImmediate then
        Actor:DestroyCrowd()
    else
        Actor:DissolveOut(true)
    end
end

-- 复制属性可能分批到达。只刷新表现，客户端不改动服务器复制的世界坐标。
function BP_Treasure_Base:RefreshPresentation()
    self:ApplyTreasureScale(self.TreasureScale)
    if not self:IsHeld() and not self:IsPlaced() then return end
    self:SetActorHiddenInGame(false)
    local Root = UGCActorComponentUtility.GetRootComponent(self)
    if Root and UGCObjectUtility.IsObjectValid(Root) then
        Root:SetHiddenInGame(false, false)
        Root:SetVisibility(true, false, false)
    end
    local Mesh = self.StaticMesh
    if Mesh and UGCObjectUtility.IsObjectValid(Mesh) then
        Mesh:SetHiddenInGame(false, false)
        Mesh:SetVisibility(true, false, false)
    end
end

function BP_Treasure_Base:OnRep_TreasureState()
    if UGCGameSystem.IsServer() then return end
    if self.VisitTargetChanged then
        self.VisitTargetChanged:Broadcast(self:IsPlaced(), self.DisplayTableName)
    end
    self:RefreshPresentation()
end

function BP_Treasure_Base:OnRep_HolderKey()
    if UGCGameSystem.IsServer() then return end
    self:RefreshPresentation()
end

-- 等待附着和移动复制落地，再看网格实际位置与近期渲染记录。
local function LogDisplay(Treasure, Name)
    local Mesh = Treasure.StaticMesh
    if not Mesh or not UGCObjectUtility.IsObjectValid(Mesh) then return end
    local Parent = Treasure:GetAttachParentActor()
    local Center, Extent = Mesh:GetBoundsOirgin(), Mesh:GetBoundsBoxExtent()
    if not Center or not Extent then return end
    local Rendered = "server"
    if not UGCGameSystem.IsServer() then
        Rendered = tostring(Treasure:WasRecentlyRendered(0.5))
    end
    ugcprint(string.format("[BP_Treasure_Base] 展台=%s 父=%s 网格底面=(%.1f,%.1f,%.1f) 可见=%s 近期渲染=%s",
        Name, Parent and UGCObjectUtility.GetObjectName(Parent) or "nil",
        Center.X, Center.Y, Center.Z - Extent.Z, tostring(Mesh:IsVisible()), Rendered))
end

function BP_Treasure_Base:OnRep_DisplayTableName()
    if UGCGameSystem.IsServer() then return end
    self:CancelDisplayCheck()
    local Name = self.DisplayTableName
    if self.VisitTargetChanged then
        self.VisitTargetChanged:Broadcast(self:IsPlaced(), Name)
    end
    if Name and Name ~= "" then
        self.DisplayCheck = UGCTimerUtility.CreateLuaTimer(3, function()
            if not UGCObjectUtility.IsObjectValid(self) then return end
            self.DisplayCheck = nil
            if self:IsPlaced() and self.DisplayTableName == Name then
                LogDisplay(self, Name)
            end
        end, false)
    end
end

function BP_Treasure_Base:CancelDisplayCheck()
    if UGCGameSystem.IsServer() then return end
    if self.DisplayCheck then
        UGCTimerUtility.RemoveLuaTimer(self.DisplayCheck)
        self.DisplayCheck = nil
    end
end

-- 仅释放仍属于自己的槽位，防止旧宝物销毁时清掉新展品。
function BP_Treasure_Base:ReleaseDisplay()
    if not UGCGameSystem.IsServer() then return end
    self:StopIncome()
    local Table = self.DisplayTable
    if Table and UGCObjectUtility.IsObjectValid(Table) and Table.DisplayedTreasure == self then
        Table.DisplayedTreasure = nil
    end
    self.DisplayTable = nil
    self.DisplayTableName = ""
end

-- 销毁时可能已解除附着，记录成功抱起的角色，放置和销毁只扣一次。
function BP_Treasure_Base:ReleaseCarryPose()
    if not UGCGameSystem.IsServer() then return end
    local Pawn = self.CarryPawn
    self.CarryPawn = nil
    if Pawn and UGCObjectUtility.IsObjectValid(Pawn) then
        Pawn:ChangeHeldTreasureCount(-1)
    end
end

-- 鉴定完成直接抱起，展台取回则必须与当前占用者一致。
function BP_Treasure_Base:PickUpByPawn(Pawn, Table)
    if not UGCGameSystem.IsServer() then return false end
    if not Pawn or not UGCObjectUtility.IsObjectValid(Pawn) or self:IsHeld() then return false end
    if Table then
        if not UGCObjectUtility.IsObjectValid(Table) or self.DisplayTable ~= Table
            or Table.DisplayedTreasure ~= self then return false end
    elseif self:IsPlaced() then
        return false
    end

    local Key = tonumber(UGCGameSystem.GetPlayerKeyByPlayerPawn(Pawn)) or 0
    local Pos = UGCActorComponentUtility.GetActorLocation(Pawn)
    if Key == 0 or not Pos then return false end

    -- 先到头顶，再保持世界变换附着，保留已有携带高度。
    local OldPos = UGCActorComponentUtility.GetActorLocation(self)
    if Table then
        local Root = UGCActorComponentUtility.GetRootComponent(self)
        if not Root then return false end
        UGCActorComponentUtility.DetachFromParent(Root, true, false)
        if self:GetAttachParentActor() then return false end
    end
    UGCActorComponentUtility.SetActorLocation(self, Vector.New(Pos.X, Pos.Y, Pos.Z + self.CarryOffsetZ))
    local Keep = EAttachmentRule.KeepWorld
    UGCActorComponentUtility.AttachToActor(self, Pawn, Keep, Keep, Keep, "")
    if self:GetAttachParentActor() ~= Pawn then
        if OldPos then UGCActorComponentUtility.SetActorLocation(self, OldPos) end
        if Table then
            UGCActorComponentUtility.AttachToActor(self, Table, Keep, Keep, Keep, "")
        end
        ugcprint("[BP_Treasure_Base] 抱起失败，未附着到角色")
        return false
    end

    self:ReleaseDisplay()
    self.HolderKey = Key
    self.TreasureState = self.STATE_HELD
    self.CarryPawn = Pawn
    Pawn:ChangeHeldTreasureCount(1)
    self:RefreshPresentation()
    self:RemoveCrowd(false)
    return true
end

-- 先验证双方网格，再解除附着。旋转和缩放生效后，用世界包围盒底面中心对齐台面。
function BP_Treasure_Base:PlaceOnTable(Table, Top)
    if not UGCGameSystem.IsServer() then return false end
    if not self:IsHeld() or not Table or not UGCObjectUtility.IsObjectValid(Table)
        or (Table.DisplayedTreasure and UGCObjectUtility.IsObjectValid(Table.DisplayedTreasure)) then return false end

    local Name = UGCObjectUtility.GetObjectName(Table)
    local Rotation = UGCActorComponentUtility.GetActorRotation(Table)
    local Root = UGCActorComponentUtility.GetRootComponent(self)
    local Mesh = self.StaticMesh
    if not Top or not Name or Name == "" or not Rotation or not Root
        or not Mesh or not UGCObjectUtility.IsObjectValid(Mesh) then
        ugcprint("[BP_Treasure_Base] 展台或宝物组件不可用，保留手持")
        return false
    end
    local Pawn = self:GetAttachParentActor()
    local Pos = UGCActorComponentUtility.GetActorLocation(self)
    local OldRotation = UGCActorComponentUtility.GetActorRotation(self)
    if not Pawn or not Pos or not OldRotation then return false end
    local Extent = Mesh:GetBoundsBoxExtent()
    if not Extent or Extent.Z <= 0 or not Mesh:GetBoundsOirgin() then
        ugcprint("[BP_Treasure_Base] 宝物包围盒无效，保留手持")
        return false
    end

    UGCActorComponentUtility.DetachFromParent(Root, true, false)
    if self:GetAttachParentActor() then
        ugcprint("[BP_Treasure_Base] 解除附着失败，保留手持")
        return false
    end
    UGCActorComponentUtility.SetActorRotation(self, Rotation)
    self:ApplyTreasureScale(self.TreasureScale)
    local Center = Mesh:GetBoundsOirgin()
    Extent = Mesh:GetBoundsBoxExtent()
    if not Center or not Extent or Extent.Z <= 0 then
        UGCActorComponentUtility.SetActorRotation(self, OldRotation)
        local Keep = EAttachmentRule.KeepWorld
        UGCActorComponentUtility.AttachToActor(self, Pawn, Keep, Keep, Keep, "")
        ugcprint("[BP_Treasure_Base] 旋转后包围盒无效，取消摆放")
        return false
    end
    local Target = Vector.New(Top.X - (Center.X - Pos.X), Top.Y - (Center.Y - Pos.Y),
        Top.Z - (Center.Z - Pos.Z - Extent.Z))
    UGCActorComponentUtility.SetActorLocation(self, Target)

    -- 和抱持时一样保持世界变换，最终父对象改为展台。附着失败时不写入占用。
    local Keep = EAttachmentRule.KeepWorld
    UGCActorComponentUtility.AttachToActor(self, Table, Keep, Keep, Keep, "")
    if self:GetAttachParentActor() ~= Table then
        UGCActorComponentUtility.SetActorLocation(self, Pos)
        UGCActorComponentUtility.SetActorRotation(self, OldRotation)
        UGCActorComponentUtility.AttachToActor(self, Pawn, Keep, Keep, Keep, "")
        ugcprint("[BP_Treasure_Base] 无法附着到展台，取消摆放")
        return false
    end

    Table.DisplayedTreasure = self
    self.DisplayTable = Table
    self.DisplayTableName = Name
    self.HolderKey = 0
    self.TreasureState = self.STATE_PLACED
    self:ReleaseCarryPose()
    self:RefreshPresentation()
    LogDisplay(self, Name)
    self:StartIncome()
    return true
end

return BP_Treasure_Base
