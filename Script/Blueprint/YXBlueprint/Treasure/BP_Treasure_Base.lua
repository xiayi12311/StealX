---@class BP_Treasure_Base_C:AActor
---@field StaticMesh UStaticMeshComponent
---@field DefaultSceneRoot USceneComponent
--Edit Below--
-- 孵化产出的宝物：类固定就是本蓝图，外观网格在生成时由外部（蛋表 TreasurePath）指定。
-- 换网格（SetStaticMesh）不参与网络复制，所以路径本身走复制属性 TreasureMeshPath：
-- 服务端写入路径并在本端先换好，客户端在 OnRep_TreasureMeshPath 里各自换一次。
local BP_Treasure_Base = {}

-- 归属玩家 Key（孵化主人，0 = 未知）：仅服务端写入，不参与复制
BP_Treasure_Base.OwnerKey = 0

-- 外观网格路径（复制属性）
BP_Treasure_Base.TreasureMeshPath = ""

-- 外观缩放（来自蛋表 Scale，XYZ 统一）：Actor 缩放不参与网络复制，
-- 数值走复制属性，客户端在 OnRep_TreasureScale 里各自应用
BP_Treasure_Base.TreasureScale = 1

-- 携带状态：产物只有两种去处——被玩家抱着、摆在展台上（不能随手放下）
BP_Treasure_Base.STATE_FREE = 0
BP_Treasure_Base.STATE_HELD = 1
BP_Treasure_Base.STATE_PLACED = 2

-- 当前状态（复制属性）
BP_Treasure_Base.TreasureState = 0
-- 持有者玩家 Key（0 = 无人持有；复制属性）
BP_Treasure_Base.HolderKey = 0
-- 被抱在头顶时相对角色原点的 Z 偏移（角色原点在胶囊体中心，原点上方约 130 是头顶）
BP_Treasure_Base.CarryOffsetZ = 100

-- 摆放点（复制属性）：位置本来靠 bReplicateMovement 同步，但 attach/detach 期间容易错位，
-- 这里显式存一份，客户端在 OnRep_DisplaySeq 里自己贴过去
BP_Treasure_Base.DisplayX = 0
BP_Treasure_Base.DisplayY = 0
BP_Treasure_Base.DisplayZ = 0
-- 摆放序号：同一个坐标重复摆放也能触发 OnRep
BP_Treasure_Base.DisplaySeq = 0

-- 客户端位置与摆放点允许的偏差（cm）：超过就报警，便于发现「复制没跟上」
BP_Treasure_Base.SyncWarnDistance = 50

-- 网格缓存：路径 -> UStaticMesh，同一路径只 LoadObject 一次
BP_Treasure_Base.MeshCache = {}

-- Crowd 中心沿展物水平前向偏移的距离（厘米）
local CrowdDistance = 300
-- 在 Crowd 中心垂直向下探地，起点和终点分别高于、低于展物原点的距离（厘米）
local CrowdTraceUp, CrowdTraceDown = 2000, 5000
-- 下标对应 Crowd 的站位编号（1 对应 Position_01），值为资源表 Actor 行的人物 Key
local CrowdLineup = {}
for Index = 1, 5 do
    CrowdLineup[Index] = "Test_SpecialCharacter"
end

--- 引擎回调：按已同步过来的路径补一次网格（客户端初始复制不一定触发 OnRep，这里兜底）
--- 执行端：双端可用
function BP_Treasure_Base:ReceiveBeginPlay()
    BP_Treasure_Base.SuperClass.ReceiveBeginPlay(self)

    if self.TreasureMeshPath ~= nil and tostring(self.TreasureMeshPath) ~= "" then
        self:ApplyTreasureMesh(self.TreasureMeshPath)
    end

    -- 缩放同理：初始复制不一定触发 OnRep，这里按已同步的值补一次
    self:ApplyTreasureScale(self.TreasureScale)
end

--- 声明需要网络复制的属性（服务端写、客户端收）
--- 执行端：双端可用（引擎在类注册时调用）
---@return string 复制属性名列表
function BP_Treasure_Base:GetReplicatedProperties()
    return "TreasureMeshPath", "TreasureScale", "TreasureState", "HolderKey",
        "DisplayX", "DisplayY", "DisplayZ", "DisplaySeq"
end

--- 声明本类可用的服务端 RPC（当前没有）
--- 执行端：双端可用（引擎在类注册时调用）
function BP_Treasure_Base:GetAvailableServerRPCs()
    return
end

-- ⭐ 外观：按外部传入的路径换静态网格 ⭐
-- 蛋表里的路径可能是三种写法，统一在这里规范化：
--   1) '/Game/Arts_Timeliness/.../CG013_2th_chicken_01.CG013_2th_chicken_01'（编辑器复制出来的引用，带引号）
--   2) /Game/...（和平精英目录资源，原样使用）
--   3) Asset/Mesh/X/X.X（项目习惯的相对路径，补工程前缀）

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
    self:ApplyTreasureMesh(self.TreasureMeshPath)
end

-- ⭐ 外观缩放：按蛋表 Scale 做 XYZ 统一缩放 ⭐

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
    self:ApplyTreasureScale(self.TreasureScale)
end

--- 取归属玩家 Key（0 = 未知）
--- 执行端：双端可用（当前只有服务端写入）
---@return number 归属玩家 Key
function BP_Treasure_Base:GetOwnerKey()
    return tonumber(self.OwnerKey) or 0
end

-- ⭐ 携带 / 陈列（状态由服务端推进，走复制属性同步）⭐
-- 产物不能随手放下：唯一的去处是展台（交互按钮「展示」）

--- 切换携带状态（复制属性，客户端自动收到）
--- 执行端：仅服务端
---@param NewState number STATE_HELD / STATE_PLACED / STATE_FREE
function BP_Treasure_Base:SetTreasureState(NewState)
    if not UGCGameSystem.IsServer() then
        return
    end

    self.TreasureState = NewState
end

--- 是否被玩家抱着
--- 执行端：双端可用
---@return boolean
function BP_Treasure_Base:IsHeld()
    return self.TreasureState == self.STATE_HELD
end

--- 是否摆在展台上
--- 执行端：双端可用
---@return boolean
function BP_Treasure_Base:IsPlaced()
    return self.TreasureState == self.STATE_PLACED
end

--- 写入持有者 Key（0 = 无人持有）
--- 执行端：仅服务端
---@param NewKey number 玩家 Key
function BP_Treasure_Base:SetHolderKey(NewKey)
    if not UGCGameSystem.IsServer() then
        return
    end

    self.HolderKey = tonumber(NewKey) or 0
end

--- 是否被指定玩家抱着
--- 执行端：双端可用
---@param PlayerKey number 玩家 Key
---@return boolean
function BP_Treasure_Base:IsHeldByKey(PlayerKey)
    local Holder = tonumber(self.HolderKey) or 0
    return Holder ~= 0 and Holder == tonumber(PlayerKey)
end

function BP_Treasure_Base:SpawnCrowd(Table)
    if not UGCGameSystem.IsServer() then return end
    if UGCObjectUtility.IsObjectValid(self.CrowdActor) then return end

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

    local Facing = { Roll = 0, Pitch = 0, Yaw = Rot.Yaw + 180 }
    local Crowd = UGCGameSystem.UGCRequire("Script.Art.Room.Crowd")
    self.CrowdActor = Crowd.SpawnCrowd(Position, Facing, CrowdLineup, true)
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

function BP_Treasure_Base:ReceiveEndPlay(Reason)
    if UGCGameSystem.IsServer() then self:RemoveCrowd(true) end
    BP_Treasure_Base.SuperClass.ReceiveEndPlay(self, Reason)
end

--- 被玩家抱起：附着到角色身上，摆到头顶，进入 HELD
--- 执行端：仅服务端
---@param Pawn UGCPlayerPawn 抱起的玩家
---@return boolean 成功为 true
function BP_Treasure_Base:PickUpByPawn(Pawn)
    if not UGCGameSystem.IsServer() then
        return false
    end

    if Pawn == nil or not UGCObjectUtility.IsObjectValid(Pawn) then
        return false
    end

    -- 取不到 Key 就不进 HELD，否则会留下“状态是抱着、HolderKey 却是 0”的死产物
    local HolderKey = tonumber(UGCGameSystem.GetPlayerKeyByPlayerPawn(Pawn)) or 0
    if HolderKey == 0 then
        ugcprint("[BP_Treasure_Base] 拿起失败：取不到玩家 Key")
        return false
    end

    -- ⚠️ 顺序很重要：**先把 Actor 摆到头顶，再附着**（KeepWorld）。
    -- 反过来（先 Attach 再 SetActorLocation）时，附着关系复制给客户端的是「附着那一刻」的相对变换(0,0,0)，
    -- 随后那次位移不会跟着复制，客户端就只能看到产物贴在角色原点而不是头顶（实测症状：抱起后位置完全没变）。
    local OffsetZ = tonumber(self.CarryOffsetZ) or 100
    local PawnLoc = UGCActorComponentUtility.GetActorLocation(Pawn)
    if PawnLoc ~= nil then
        UGCActorComponentUtility.SetActorLocation(self, Vector.New(PawnLoc.X, PawnLoc.Y, PawnLoc.Z + OffsetZ))
    end

    -- KeepWorld(1)：附着瞬间保持世界变换，于是相对变换正好是「角色头顶」
    UGCActorComponentUtility.AttachToActor(self, Pawn, 1, 1, 1, "")

    self:SetHolderKey(HolderKey)
    self:SetTreasureState(self.STATE_HELD)
    self:RemoveCrowd(false)

    local NowLoc = UGCActorComponentUtility.GetActorLocation(self)
    ugcprint(string.format("[BP_Treasure_Base] 产物已被抱起 HolderKey=%s 位置=(%.0f,%.0f,%.0f)",
        tostring(HolderKey),
        NowLoc and NowLoc.X or -1, NowLoc and NowLoc.Y or -1, NowLoc and NowLoc.Z or -1))
    return true
end

--- 摆到展台上：脱离携带，落在展台 STCustomMesh 的摆放点，进入 PLACED
--- 执行端：仅服务端
---@param Table BP_DisplayTable_Base 目标展台
---@return boolean 成功为 true
function BP_Treasure_Base:PlaceOnTable(Table)
    if not UGCGameSystem.IsServer() then
        return false
    end

    if Table == nil or not UGCObjectUtility.IsObjectValid(Table) then
        return false
    end

    local Loc = Table:GetDisplayLocation()
    if Loc == nil then
        ugcprint("[BP_Treasure_Base] 展台没有可用的摆放点，放置失败")
        return false
    end

    local Root = UGCActorComponentUtility.GetRootComponent(self)
    if Root ~= nil then
        UGCActorComponentUtility.DetachFromParent(Root, true, false)
    end

    UGCActorComponentUtility.SetActorLocation(self, Loc)
    self:SetHolderKey(0)

    -- 显式同步摆放点：客户端不依赖移动复制，收到序号后自己贴过来
    self.DisplayX = Loc.X
    self.DisplayY = Loc.Y
    self.DisplayZ = Loc.Z
    self.DisplaySeq = (tonumber(self.DisplaySeq) or 0) + 1

    self:SetTreasureState(self.STATE_PLACED)
    self:SpawnCrowd(Table)

    -- 打点：摆放点与实际落位，排查「产物不见了」时看这三个坐标
    local FinalLoc = UGCActorComponentUtility.GetActorLocation(self)
    ugcprint(string.format("[BP_Treasure_Base] 产物已摆到展台 展台=%s 摆放点=(%.0f,%.0f,%.0f) 实际=(%.0f,%.0f,%.0f)",
        tostring(UGCActorComponentUtility.ToString and UGCActorComponentUtility.ToString(Table) or Table),
        Loc.X, Loc.Y, Loc.Z,
        FinalLoc and FinalLoc.X or -1, FinalLoc and FinalLoc.Y or -1, FinalLoc and FinalLoc.Z or -1))

    -- 尺寸打点：判断产物是否被埋在展台模型里（半尺寸小 + 摆放点在模型内部 = 看不到）
    local TableOrigin, TableExtent = UGCActorComponentUtility.GetActorBounds(Table, false)
    local PetOrigin, PetExtent = UGCActorComponentUtility.GetActorBounds(self, false)
    ugcprint(string.format("[BP_Treasure_Base] 尺寸 展台原点=%s 展台半尺寸=%s 产物原点=%s 产物半尺寸=%s 缩放=%s",
        self:BoundsToString(TableOrigin), self:BoundsToString(TableExtent),
        self:BoundsToString(PetOrigin), self:BoundsToString(PetExtent),
        tostring(self.TreasureScale)))

    return true
end

--- 携带状态同步过来：打一行客户端实测坐标，便于排查「看不到产物」
--- 执行端：仅客户端（复制属性回调）
function BP_Treasure_Base:OnRep_TreasureState()
    local Loc = UGCActorComponentUtility.GetActorLocation(self)

    -- 抱着的时候顺便核对「有没有跟到头顶」：差值应≈(0,0,CarryOffsetZ)。
    -- 差值≈(0,0,0) = 客户端贴在角色原点（附着复制了但相对变换没带上）；查不到角色 = 本端是服务端
    local Extra = ""
    local Pawn = nil
    if self.TreasureState == self.STATE_HELD and not UGCGameSystem.IsServer() then
        Pawn = UGCGameSystem.GetLocalPlayerPawn()
    end
    local PawnLoc = nil
    if Pawn ~= nil and UGCObjectUtility.IsObjectValid(Pawn) then
        PawnLoc = UGCActorComponentUtility.GetActorLocation(Pawn)
    end
    if PawnLoc ~= nil and Loc ~= nil then
        Extra = string.format(" 角色=(%.0f,%.0f,%.0f) 差=(%.0f,%.0f,%.0f)",
            PawnLoc.X, PawnLoc.Y, PawnLoc.Z,
            Loc.X - PawnLoc.X, Loc.Y - PawnLoc.Y, Loc.Z - PawnLoc.Z)
    end

    ugcprint(string.format("[BP_Treasure_Base] 客户端状态=%s 位置=(%.0f,%.0f,%.0f)%s",
        tostring(self.TreasureState),
        Loc and Loc.X or -1, Loc and Loc.Y or -1, Loc and Loc.Z or -1,
        Extra))
end

--- 摆放点同步过来：客户端只做核对与打点
--- ⚠️ 客户端不能移动 Actor（UGCActorComponentUtility.SetActorLocation 仅服务器生效，
---    Actor 类上也没有 SetActorLocation 方法），位置靠 bReplicateMovement 复制过来
--- 执行端：仅客户端（复制属性回调）
function BP_Treasure_Base:OnRep_DisplaySeq()
    local Loc = UGCActorComponentUtility.GetActorLocation(self)
    local DX = (Loc and Loc.X or 0) - self.DisplayX
    local DY = (Loc and Loc.Y or 0) - self.DisplayY
    local DZ = (Loc and Loc.Z or 0) - self.DisplayZ
    local Dist = math.sqrt(DX * DX + DY * DY + DZ * DZ)

    -- seq 还是 0 说明这次 OnRep 是 spawn 时的初始同步（摆放点尚未写入），不该报警
    if (tonumber(self.DisplaySeq) or 0) > 0 and Dist > self.SyncWarnDistance then
        ugcprint(string.format("[BP_Treasure_Base] ⚠️ 客户端位置与服务端摆放点不一致 差=%.0fcm 摆放点=(%.0f,%.0f,%.0f) 客户端=(%.0f,%.0f,%.0f)",
            Dist, self.DisplayX, self.DisplayY, self.DisplayZ,
            Loc and Loc.X or -1, Loc and Loc.Y or -1, Loc and Loc.Z or -1))
    end

    -- 定位「看不到」：可见性 + 包围盒（原点与半尺寸）+ 网格是否有效
    local BoundsOrigin, BoundsExtent = UGCActorComponentUtility.GetActorBounds(self, false)
    ugcprint(string.format("[BP_Treasure_Base] 客户端摆放 可见=%s 网格=%s 位置=(%.0f,%.0f,%.0f) 包围盒原点=%s 半尺寸=%s 路径=%s",
        tostring(UGCActorComponentUtility.IsActorVisible(self)),
        tostring(self.StaticMesh ~= nil),
        Loc and Loc.X or -1, Loc and Loc.Y or -1, Loc and Loc.Z or -1,
        self:BoundsToString(BoundsOrigin), self:BoundsToString(BoundsExtent),
        tostring(self.TreasureMeshPath)))
end

--- 把包围盒返回值打成文本（不同版本可能给 Origin+Extent 或只给 Extent）
--- 执行端：双端可用
---@param V Vector|nil 包围盒相关向量
---@return string 文本形式
function BP_Treasure_Base:BoundsToString(V)
    if V == nil then
        return "nil"
    end

    return string.format("(%.0f,%.0f,%.0f)", tonumber(V.X) or 0, tonumber(V.Y) or 0, tonumber(V.Z) or 0)
end

return BP_Treasure_Base
