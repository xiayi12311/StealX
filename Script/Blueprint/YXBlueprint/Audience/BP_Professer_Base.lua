---@class BP_Professer_Base_C:AActor
---@field Widget UWidgetComponent
---@field SkeletalMesh3 USkeletalMeshComponent
---@field SkeletalMesh2 USkeletalMeshComponent
---@field SkeletalMesh1 USkeletalMeshComponent
---@field DefaultSceneRoot USceneComponent
--Edit Below--
---@type Stage_C
-- 孵蛋围观教授：只负责让头顶的 Widget 标牌始终朝向本地玩家相机。
-- 朝向语义：Widget 组件的 **+X 轴** 指向相机（完整 LookAt，含俯仰）。
-- ⚠️ UWidgetComponent 渲染的正面是组件局部 **+X**（不是 +Y）：把 +Y 指向相机会让标牌侧面朝玩家。
-- 只转 Widget 组件的世界旋转，**不转 Actor 自身**——教授身体仍面向蛋（由 BP_Egg_Base 生成时决定）。
-- Widget 需为世界空间（World）模式：Screen 空间由引擎自动朝向相机，本逻辑无意义。
local BP_Professer_Base = {}

-- ⭐ 标牌朝向（仅客户端表现）⭐

--- 本端是否存在本地玩家
--- 不能简单按 IsServer() 早退：教授由服务端 SpawnActor 生成，Listen Server 主机上 IsServer() 为真，
--- 早退会让主机玩家看不到标牌朝向；纯 DS 则确实没有本地玩家，可以跳过。
--- 执行端：双端可用
---@return boolean 本端有本地玩家为 true
function BP_Professer_Base:HasLocalPlayerOnThisEnd()
    if not UGCGameSystem.IsServer() then
        return true
    end

    -- 服务端不能调 GetLocalPlayerController（客户端专属，会刷 API 环境错误警告）：
    -- 遍历所有 PC，找 Listen Server 主机自己的那个
    local Controllers = UGCGameSystem.GetAllPlayerController()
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

--- 让 Widget 组件的 +Y 轴指向本地玩家相机
--- 执行端：双端可用（无本地玩家的纯 DS 早退；Widget 朝向只是本地表现，不影响同步）
function BP_Professer_Base:FaceLocalCamera()
    if not self:HasLocalPlayerOnThisEnd() then
        return
    end
    if not UE.IsValid(self.Widget) then
        return
    end

    local Controller = UGCGameSystem.GetLocalPlayerController()
    if not UE.IsValid(Controller) then
        return
    end
    local Camera = Controller.PlayerCameraManager
    if not UE.IsValid(Camera) then
        return
    end

    local Location = self.Widget:K2_GetComponentLocation()
    local CameraLocation = Camera:GetCameraLocation()
    if Location == nil or CameraLocation == nil then
        return
    end

    local DX = CameraLocation.X - Location.X
    local DY = CameraLocation.Y - Location.Y
    local DZ = CameraLocation.Z - Location.Z

    -- 相机与标牌几乎重合：方向无意义，跳过
    if DX * DX + DY * DY + DZ * DZ < 1 then
        return
    end
    -- 相机几乎在标牌正上方/正下方：+X 与世界 Z 平行，MakeRotFromXZ 定不出稳定的 Z 轴，
    -- 跳过本次更新，保留上一帧朝向（否则标牌会随机翻转）
    if DX * DX + DY * DY < 1 then
        return
    end

    -- MakeRotFromXZ：X 轴精确保持（= 标牌正面指向相机的方向），Z 轴给世界上方向并由引擎微调保持正交，
    -- 这样标牌在完整 LookAt 的同时不会绕视线滚转
    local Rotation = UGCMathUtility.MakeRotFromXZ(Vector.New(DX, DY, DZ), Vector.New(0, 0, 1))
    -- 只改组件的世界旋转，不动 Actor：教授身体朝向不受影响
    self.Widget:K2_SetWorldRotation(Rotation, false, nil, false)
end

--- 引擎回调：开启 Tick 并立刻朝向一次（Widget / 相机可能晚于 BeginPlay 就绪，Tick 里会持续纠正）
--- 执行端：双端可用
function BP_Professer_Base:ReceiveBeginPlay()
    BP_Professer_Base.SuperClass.ReceiveBeginPlay(self)
    if not self:HasLocalPlayerOnThisEnd() then
        return
    end
    UGCActorComponentUtility.SetActorTickEnabled(self, true)
    self:FaceLocalCamera()
end

--- 引擎回调：每帧刷新标牌朝向，跟上相机移动与视角转动
--- 执行端：双端可用（无本地玩家时为空操作）
---@param DeltaTime number 帧间隔（秒）
function BP_Professer_Base:ReceiveTick(DeltaTime)
    BP_Professer_Base.SuperClass.ReceiveTick(self, DeltaTime)
    self:FaceLocalCamera()
end

return BP_Professer_Base
