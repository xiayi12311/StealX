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

-- 网格缓存：路径 -> UStaticMesh，同一路径只 LoadObject 一次
BP_Treasure_Base.MeshCache = {}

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
    return "TreasureMeshPath", "TreasureScale"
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

return BP_Treasure_Base
