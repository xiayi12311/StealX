---@class YXRunningMachineComponent_C:ActorComponent
--Edit Below--
local YXRunningMachineComponent = {}
-- 跑步机组件（挂在 PlayerController 上，每个玩家一份）
-- 作用：永久增加玩家的面板速度，再由面板速度按分段对数公式推算出实际移动速度倍率。
-- 规则：
--   1. 碰到跑步机 Box 即自动开始：服务端三重校验（在范围内 / 机器在自己领地内 / Pawn 存活）；
--   2. 步频随玩家当前速度倍率变化：倍率越高，步间隔越短（速度越快，获得速度越快）；
--   3. 每步增加的面板速度 = AddPanelSpeed ×（轨迹倍率 + 训练倍率 + 活动增益）×（1 + 好友加成）；
--   4. 面板速度是永久值（保存在 PlayerState 上，不挂 Pawn），死亡不会丢；
--      实际移动速度倍率由面板速度推算：M = clamp(A_i·ln(S) + B_i, 0.8, 20)，每步 Set 到 Pawn 属性上；
--   5. 倍率是面板速度的推导结果：任何来源改面板速度都要重新推算倍率，别处不要直接累加倍率属性；
--   6. 开始时把玩家吸附到机器中心（保持 Z，面朝机器 +X）并锁定移动输入，玩家走不出去；
--      吸附时先清零入射速度并短时纠偏，避免高速进入时被惯性带偏；
--      跑步期间禁止跳跃、蹲下、开火与近战，全部限制统一由 `LockPawnControl` / `UnlockPawnControl` 管理；
--      停止只有一个入口：`C2S_StopRunning`（客户端 UI 按钮接入时调它）；GM 与死亡也会停止，
--      停止时解除全部限制、解锁移动，并沿入场方向把玩家移出 Box 范围。
-- 单独的公共力量训练点使用 -1，普通跑步机继续按正数 ID 读取速度配置。
local StrengthTrainingMachineID = -1
local StrengthStepSeconds = 1
local StrengthStepAmount = "1"

-- 跑步机配置表路径
YXRunningMachineComponent.RunningMachineTablePath = 'Asset/Data/Table/YX_RunningMachineTable.YX_RunningMachineTable'

local TrackTablePath = "Asset/Data/Table/YX_TrackTable.YX_TrackTable"

-- 仅缓存本组件成功读到的配置。
YXRunningMachineComponent.RunningMachineConfig = nil
YXRunningMachineComponent.ConfigByID = nil
YXRunningMachineComponent.ConfigLoadFailedLog = false

-- 复活后检测新 Pawn 的轮询间隔（秒）
YXRunningMachineComponent.NewPawnCheckInterval = 0.5

-- 倍率监听的 Pawn 轮询间隔（秒）：Pawn 可能晚于组件生成，复活还会换新 Pawn
YXRunningMachineComponent.SpeedWatchInterval = 0.5

-- 基础步间隔（秒）：速度倍率为 1 时走一步的时长。由角色冲刺动画折算而来：
-- StandSprint 一个循环约 0.5s、含 2 步 → 单步 0.25s
YXRunningMachineComponent.BaseStepInterval = 0.25

-- 单步间隔下限（秒）：速度倍率无限增长时，防止定时器退化成每帧触发
YXRunningMachineComponent.MinStepInterval = 0.1

-- 停止时把玩家移出 Box 范围的安全余量（单位：世界坐标），在 Box 边缘外再多推一点
YXRunningMachineComponent.ExitExtraMargin = 150

-- 传送后屏蔽 overlap 抖动的时长（秒）：传送会让 Pawn 位置突变，引擎可能把 EndOverlap
-- 排到下一帧甚至更晚，用一段时间窗口才能可靠罩住抖动，不会被误判为「玩家离开」
YXRunningMachineComponent.SnapGuardDuration = 0.3

-- 吸附后纠偏窗口（秒）：锁输入的 RPC 有一个往返延迟，这期间客户端仍在跑，
-- 清速度解决不了这段位移，靠吸附后短时间内反复对齐中心把它压回来
YXRunningMachineComponent.SnapPinDuration = 0.3

-- 纠偏轮询间隔（秒）
YXRunningMachineComponent.SnapPinInterval = 0.05

-- 纠偏阈值：水平偏差超过这个距离（单位：世界坐标）才回拉，避免无意义的传送抖动
YXRunningMachineComponent.SnapPinTolerance = 20

-- 控制锁定时禁用的动作状态（GameplayTag 名）：跳跃、下蹲、开火、近战
-- 用 SetDynamicStateDisabled 做禁用计数（+1 / -1 配对），不会干扰其他系统对同一状态的禁用；
-- bInterrupt 传 true 会连同「正在跳 / 正在蹲 / 正在开火」的当前状态一起打断
YXRunningMachineComponent.BlockedStateTagNames = {
    "PawnState.Action.Jump",
    "PawnState.Action.Vault",
    "PawnState.Pose.Crouch",
    "PawnState.Gun.GunFire",
    "PawnState.Action.MeleeAttack",
}

-- 解析后的 GameplayTag（全部取到才缓存；有缺失就下次再试，避免时机没到时把空表永久缓存住）
YXRunningMachineComponent.BlockedStateTags = nil
YXRunningMachineComponent.BlockedStateTagWarned = false

-- 核心速度倍率属性名：真正影响移动速度的唯一属性（由面板速度按分段对数公式推算后写入）
YXRunningMachineComponent.CoreSpeedAttrName = "UGCGeneralMoveSpeedScale"

-- ⭐ 面板速度 → 实际速度倍率的分段对数锚点表（策划文档 3.3.1「玩家速度成长模型」）⭐
-- 每项 = { 面板速度 S, 实际倍率 M }，按 S 升序；相邻两锚点之间用 M = A·ln(S) + B
-- A、B 不用手填，由相邻两点自动算出，保证曲线过每个锚点且处处连续（斜率在锚点处会拐折）
-- 「区域」只是策划标定锚点用的命名：玩家实际速度只由自己的面板速度决定，进区域不会突变
YXRunningMachineComponent.SpeedAnchorPoints = {
    { 10, 0.80 },                -- 新手荒坟
    { 900, 1.20 },               -- 地主老坟
    { 10000, 1.90 },             -- 青铜古墓
    { 40000, 2.60 },             -- 春秋战国墓
    { 170000, 3.50 },            -- 秦始皇陵
    { 700000, 4.40 },            -- 大唐皇陵
    { 2500000, 5.20 },           -- 宋代藏宝阁
    { 17500000, 6.10 },          -- 明清皇家宝库
    { 700000000, 7.00 },         -- 西域黄金古墓
    { 2500000000, 7.80 },        -- 海底沉船墓
    { 7000000000, 8.60 },        -- 上古神话墓
    { 20000000000, 9.50 },       -- 史前外星遗迹
}

-- 实际倍率的钳制区间
YXRunningMachineComponent.MinSpeedScale = 0.8
YXRunningMachineComponent.MaxSpeedScale = 20

-- 分段系数缓存：锚点表是常量，进程内只算一次（双端各自缓存）
YXRunningMachineComponent.SpeedSegments = nil

-- 死亡状态标签（首次使用时获取并缓存）
YXRunningMachineComponent.DeadTag = nil

--- 当前服务器世界时间（秒）：取不到 GameState 时返回 nil，调用方按「不屏蔽」降级
--- 执行端：双端可用（仅服务端调用）
---@return number|nil 服务器世界时间（秒），取不到返回 nil
function YXRunningMachineComponent:GetServerTimeSeconds()
    local GameState = UGCGameSystem.GetGameState()
    if GameState == nil then
        return nil
    end
    return GameState:GetServerWorldTimeSeconds()
end

--- 取需要禁用的动作状态 Tag（全部取到才缓存；取不到的只警告一次，下次调用重试）
--- 执行端：双端可用（仅服务端调用）
---@return table GameplayTag 数组（可能不足 4 个）
function YXRunningMachineComponent:GetBlockedStateTags()
    if self.BlockedStateTags ~= nil then
        return self.BlockedStateTags
    end

    local Tags = {}
    for _, TagName in ipairs(self.BlockedStateTagNames) do
        local Tag = UGCGameplayTagSystem.RequestGameplayTag(TagName)
        if Tag ~= nil and UGCGameplayTagSystem.IsValidTag(Tag) then
            Tags[#Tags + 1] = Tag
        elseif not self.BlockedStateTagWarned then
            self.BlockedStateTagWarned = true
            ugcprint("[YXRunningMachineComponent] 取不到动作状态Tag: " .. tostring(TagName))
        end
    end

    if #Tags == #self.BlockedStateTagNames then
        self.BlockedStateTags = Tags
    end
    return Tags
end

--- 取分段系数表（首次调用时按锚点表算好并缓存）
--- 执行端：双端可用（纯计算）
---@return table 分段数组，每项 = { S1, S2, A, B }
function YXRunningMachineComponent:GetSpeedSegments()
    if self.SpeedSegments == nil then
        self.SpeedSegments = {}
        for i = 1, #self.SpeedAnchorPoints - 1 do
            local S1 = self.SpeedAnchorPoints[i][1]
            local M1 = self.SpeedAnchorPoints[i][2]
            local S2 = self.SpeedAnchorPoints[i + 1][1]
            local M2 = self.SpeedAnchorPoints[i + 1][2]
            -- 两点定一条直线（横轴取对数）：A 是斜率，B 让直线正好穿过左锚点
            local A = (M2 - M1) / math.log(S2 / S1)
            local B = M1 - A * math.log(S1)
            self.SpeedSegments[i] = { S1 = S1, S2 = S2, A = A, B = B }
        end
    end
    return self.SpeedSegments
end

-- ⭐ 面板速度 → 实际速度倍率（纯函数，双端共用）⭐
--- 分段对数换算：M = clamp(A_i·ln(S) + B_i, MinSpeedScale, MaxSpeedScale)
---   S 落在某段内 → 用该段系数；低于第一个锚点 → 用首段外推；高于最后一个锚点 → 用末段外推
---   面板速度非正时直接返回下限（ln(0) 无意义，避免报错）
--- 执行端：双端可用（纯函数，静态调用）
---@param PanelSpeed string|number 面板速度 S
---@return number 实际移动速度倍率 M（已钳制在 [MinSpeedScale, MaxSpeedScale]）
function YXRunningMachineComponent:CalcSpeedScaleByPanelSpeed(PanelSpeed)
    local S = tonumber(PanelSpeed) or 0
    if S <= 0 then
        return self.MinSpeedScale
    end

    local Segments = self:GetSpeedSegments()
    local First = Segments[1]
    local Last = Segments[#Segments]

    local Scale
    if S <= First.S1 then
        -- 低于第一个锚点：按首段公式外推（结果通常会被下限钳住）
        Scale = First.A * math.log(S) + First.B
    elseif S >= Last.S2 then
        -- 高于最后一个锚点：按末段公式外推（结果最终会被上限钳住）
        Scale = Last.A * math.log(S) + Last.B
    else
        -- 段内：左闭右开，锚点处两段算出的结果相同（连续），不会算错
        Scale = Last.A * math.log(S) + Last.B
        for i = 1, #Segments do
            local Seg = Segments[i]
            if S >= Seg.S1 and S < Seg.S2 then
                Scale = Seg.A * math.log(S) + Seg.B
                break
            end
        end
    end

    if Scale < self.MinSpeedScale then
        Scale = self.MinSpeedScale
    elseif Scale > self.MaxSpeedScale then
        Scale = self.MaxSpeedScale
    end
    return Scale
end

-- ⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐ 原地跑表现（客户端） ⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐
-- 玩家在跑步机上被锁了移动、实际速度是 0，动画蓝图只会播 Idle；这里把身体 Mesh 切到单节点循环播放奔跑序列，
-- 停止时切回动画蓝图。带着原始宝物时 Mesh 归搬运动画管（UGCPlayerPawn），这里不播也不还原。
-- 播放速率区间：倍率低于下限不放慢，高于上限不再加速（上限越高腿摆越快，过高会鬼畜）
YXRunningMachineComponent.RunAnimRateMin = 1.0
YXRunningMachineComponent.RunAnimRateMax = 4.0
-- 播放速率跟随倍率的刷新间隔（秒）：倍率每步都在涨，每步刷会一顿一顿
YXRunningMachineComponent.RunAnimRefreshInterval = 5.0
-- 服务端「正在跑的玩家列表」快照的广播间隔（秒）：给中途加入或漏收即时广播的客户端补播
YXRunningMachineComponent.RunningSnapshotInterval = 5.0
-- 本端正在播原地跑的角色：Pawn -> { Timer = 速率刷新定时器 }
YXRunningMachineComponent.RunAnimStates = {}
-- 本端正在跑步机上的角色：Pawn -> true（带原始宝物时 Mesh 归搬运动画管，这个标记仍要留着）
YXRunningMachineComponent.RunningPawns = {}
-- 服务端快照定时器与存活实例数：整个进程只起一份（每个玩家的组件实例都会 BeginPlay / EndPlay）
YXRunningMachineComponent.RunningSnapshotTimer = nil
YXRunningMachineComponent.LiveInstanceCount = 0

--- 取角色身体骨骼网格组件：原地跑动画挂在它上面
--- 执行端：双端可用
---@param Pawn UGCPlayerPawn 目标角色
---@return USkeletalMeshComponent|nil 身体 Mesh，角色无效或取不到返回 nil
local function GetPawnBodyMesh(Pawn)
    if Pawn == nil or not UGCObjectUtility.IsObjectValid(Pawn) then
        return nil
    end

    local Mesh = Pawn.Mesh
    if Mesh == nil or not UGCObjectUtility.IsObjectValid(Mesh) then
        return nil
    end
    return Mesh
end

--- 按速度倍率换算动画播放速率：倍率越高腿摆越快，越界按上下限兜底
--- 执行端：仅客户端
---@param Pawn UGCPlayerPawn 目标角色
---@return number 播放速率（YXRunningMachineComponent.RunAnimRateMin ~ YXRunningMachineComponent.RunAnimRateMax）
local function CalcRunAnimRate(Pawn)
    local Scale = 1.0
    if Pawn ~= nil and UGCObjectUtility.IsObjectValid(Pawn) then
        Scale = tonumber(UGCAttributeSystem.GetGameAttributeValue(Pawn, YXRunningMachineComponent.CoreSpeedAttrName)) or 1.0
    end

    if Scale < YXRunningMachineComponent.RunAnimRateMin then
        return YXRunningMachineComponent.RunAnimRateMin
    elseif Scale > YXRunningMachineComponent.RunAnimRateMax then
        return YXRunningMachineComponent.RunAnimRateMax
    end
    return Scale
end

--- 角色是否正带着原始宝物：搬运表现由 UGCPlayerPawn 用单节点混合空间接管 Mesh，跑步机不能再动它
function YXRunningMachineComponent.IsCarryingOriginalTreasure(Pawn)
    return Pawn ~= nil and Pawn.bCarryingOriginalTreasure == true
end

--- 角色当前是否在跑步机上（带原始宝物时跑步机不播动画，但这个标记仍在，Pawn 靠它决定跑不跑）
--- 执行端：双端可用
---@param Pawn UGCPlayerPawn 目标角色
---@return boolean 在跑步机上为 true
function YXRunningMachineComponent:IsPawnRunning(Pawn)
    return Pawn ~= nil and YXRunningMachineComponent.RunningPawns[Pawn] == true
end

--- 按速度倍率换算的原地跑播放速率（与跑步机原地跑动画共用同一套换算）
--- 执行端：仅客户端
---@param Pawn UGCPlayerPawn 目标角色
---@return number 播放速率（1 ~ 4）
function YXRunningMachineComponent:GetRunAnimRate(Pawn)
    return CalcRunAnimRate(Pawn)
end

-- 仅供本组件使用。用每个角色的记录识别过期回调，避免换装或下机后又生成拖尾。
function YXRunningMachineComponent:AttachRunningTrail(Pawn, Entry, Asset)
    if UGCGameSystem.IsServer() then return end
    if not self.RunningTrails or self.RunningTrails[Pawn] ~= Entry then return end
    Entry.bLoading = false
    local Mesh = GetPawnBodyMesh(Pawn)
    local Template = UE.IsValid(Asset) and Asset or self.RunningTrailEffect
    local Socket, Scale = self.RunningTrailSocket, self.RunningTrailScale
    if not Mesh or not UE.IsValid(Template) or not Scale or Scale <= 0
        or not Socket or Socket == "" or not Mesh:DoesSocketExist(Socket) then
        self.RunningTrails[Pawn] = nil
        return
    end
    local Offset = Vector.New(0, self.RunningTrailOffsetY, 0)
    local Trail = UGCGameSystem.SpawnEmitterAttached(Template, Mesh, Socket, Offset, Rotator.New(0, 0, 0),
        Vector.New(Scale, Scale, Scale), (EAttachLocation and EAttachLocation.KeepRelativeOffset) or 0, true)
    if UE.IsValid(Trail) then Entry.Emitter = Trail end
end

-- 先读装备行的 EffectKey。未配置或资源加载失败时保留蓝图占位特效。
function YXRunningMachineComponent:UpdateRunningTrail(Pawn, bRunning)
    if UGCGameSystem.IsServer() then return end
    local Mesh = bRunning and GetPawnBodyMesh(Pawn) or nil
    local Config = Mesh and self:GetTrackConfig(Pawn.RunningTrackID)
    local Key = Config and Config.EffectKey or ""
    local Trails = self.RunningTrails
    local Old = Trails and Trails[Pawn]
    local Emitter = Old and Old.Emitter
    if Mesh and Old and Old.Key == Key and (Old.bLoading
        or (UE.IsValid(Emitter) and Emitter:GetAttachParent() == Mesh)) then return end
    if Trails then Trails[Pawn] = nil end
    if UE.IsValid(Emitter) then
        Emitter:SetVisibility(false, false)
        Emitter:K2_DeactivateSystem()
        Old.Emitter = nil
    end
    if not Mesh or not self.RunningTrailScale or self.RunningTrailScale <= 0 then return end

    local Entry = { Key = Key, bLoading = Key ~= "" }
    self.RunningTrails = Trails or {}
    self.RunningTrails[Pawn] = Entry
    if not Entry.bLoading then
        self:AttachRunningTrail(Pawn, Entry, nil)
        return
    end
    YX_Res.GetAsync("Effect", Key, function(Asset)
        if UE.IsValid(self) then self:AttachRunningTrail(Pawn, Entry, Asset) end
    end, nil)
end

--- 在本端播放/停止某角色的原地跑表现（幂等：重复调用不会重播，主机与广播重复触发也安全）
--- PlayAnimation 会把 Mesh 切到单节点动画模式（动画蓝图停摆），停止时切回动画蓝图
--- 执行端：双端可用（主机玩家由服务端直接调用，远程客户端由 MC_RunningAnim 调用）
---@param Pawn UGCPlayerPawn 目标角色
---@param bRunning boolean true 播放原地跑，false 还原动画蓝图
function YXRunningMachineComponent:ApplyRunningAnim(Pawn, bRunning)
    local State = nil
    if Pawn ~= nil then
        State = YXRunningMachineComponent.RunAnimStates[Pawn]
        YXRunningMachineComponent.RunningPawns[Pawn] = bRunning and true or nil
        self:UpdateRunningTrail(Pawn, bRunning)
    end
    -- 带着原始宝物跑：只清掉自己的状态与定时器，不碰 Mesh（否则会把搬运的混合空间切回动画蓝图）
    if YXRunningMachineComponent.IsCarryingOriginalTreasure(Pawn) then
        if State ~= nil then
            if State.Timer ~= nil then
                UGCTimerUtility.RemoveLuaTimer(State.Timer)
                State.Timer = nil
            end
            YXRunningMachineComponent.RunAnimStates[Pawn] = nil
        end
        return
    end
    if bRunning then
        local Mesh = GetPawnBodyMesh(Pawn)
        if not Mesh then return end
        local Training = Pawn.YXDumbbellTrainingComponent
        local Combined = UE.IsValid(Training) and Training:GetRunningAnimation() or nil
        local Sprint = Pawn.ExtraAnimList and Pawn.ExtraAnimList:Get("StandSprint")
        local Asset = UE.IsValid(Combined) and Combined or Sprint
        if not UE.IsValid(Asset) or (State and State.Asset == Asset) then return end

        -- 两段跑步的步态周期相同。换片时保留脚步相位，重复快照不重置进度或重开定时器。
        local Position = State and Mesh:GetPosition() or 0
        if Asset == Combined then
            local CurlPosition = Training:EnterRunningPose()
            if not State and CurlPosition then Position = CurlPosition end
        end
        Mesh:PlayAnimation(Asset, true)
        if Position > 0 then
            local Length = Asset:GetPlayLength()
            if Length > 0 then Mesh:SetPosition(Position % Length, false) end
        end
        Mesh:SetPlayRate(CalcRunAnimRate(Pawn))
        if State then
            State.Asset = Asset
            return
        end

        State = { Asset = Asset }
        YXRunningMachineComponent.RunAnimStates[Pawn] = State

        -- 倍率每步都在涨：低频跟随刷新播放速率
        State.Timer = UGCTimerUtility.CreateLuaTimer(YXRunningMachineComponent.RunAnimRefreshInterval, function()
            if not UGCObjectUtility.IsObjectValid(Pawn) or YXRunningMachineComponent.IsCarryingOriginalTreasure(Pawn) then
                -- 角色已销毁 / 改带原始宝物（Mesh 归搬运动画管）：自清定时器与状态，避免空转
                if State.Timer ~= nil then
                    UGCTimerUtility.RemoveLuaTimer(State.Timer)
                    State.Timer = nil
                end
                YXRunningMachineComponent.RunAnimStates[Pawn] = nil
                if not UGCObjectUtility.IsObjectValid(Pawn) then
                    YXRunningMachineComponent.RunningPawns[Pawn] = nil
                    self:UpdateRunningTrail(Pawn, false)
                end
                return
            end

            local BodyMesh = GetPawnBodyMesh(Pawn)
            if BodyMesh ~= nil then
                BodyMesh:SetPlayRate(CalcRunAnimRate(Pawn))
            end
        end, true)
        return
    end

    -- 没在播：什么都不用恢复（重复停止 / 从没开始过都走这里，避免误切动画模式）
    if State == nil then
        return
    end

    -- 先清定时器（角色已销毁也要清，不能因为 Mesh 判空漏掉）
    if State.Timer ~= nil then
        UGCTimerUtility.RemoveLuaTimer(State.Timer)
        State.Timer = nil
    end
    YXRunningMachineComponent.RunAnimStates[Pawn] = nil

    local Mesh = GetPawnBodyMesh(Pawn)
    if Mesh ~= nil then
        local Training = Pawn.YXDumbbellTrainingComponent
        if UE.IsValid(Training) then Training:LeaveRunningPose(Mesh:GetPosition()) end
        Mesh:SetAnimationMode((EAnimationMode and EAnimationMode.AnimationBlueprint) or 0)
    end
end

--- 收到「原地跑表现」广播：按 Key 直接取 Pawn 并播/停（远程角色的表现只能各端自己播）
--- 必须按 Key 直接取 Pawn：PlayerController 只复制给属主，客户端拿不到其他玩家的 PC
--- 执行端：双端可用（由 RPC 组件的 MC_RunningAnim 调用）
---@param PlayerKey number 目标玩家 Key
---@param bRunning boolean true 播放原地跑，false 还原
function YXRunningMachineComponent:OnRunningAnimBroadcast(PlayerKey, bRunning)
    local Pawn = UGCGameSystem.GetPlayerPawnByPlayerKey(PlayerKey)
    if Pawn == nil or not UGCObjectUtility.IsObjectValid(Pawn) then
        ugcprint("[YXRunningMachineComponent] 找不到玩家 Pawn, Key=" .. tostring(PlayerKey))
        return
    end
    self:ApplyRunningAnim(Pawn, bRunning)
end

--- 收到「正在跑的玩家列表」快照：对列表内的玩家补播原地跑（幂等，已在播不会重播）
--- 只补播、不补停：停止由可靠的 MC_RunningAnim 负责，快照早到不会把刚开播的动画误停
--- 执行端：双端可用（由 RPC 组件的 MC_RunningAnimSnapshot 调用）
---@param KeysText string 逗号分隔的 PlayerKey 文本
function YXRunningMachineComponent:OnRunningAnimSnapshot(KeysText)
    if KeysText == nil or KeysText == "" then
        return
    end
    for KeyText in string.gmatch(tostring(KeysText), "(-?%d+)") do
        local Pawn = UGCGameSystem.GetPlayerPawnByPlayerKey(tonumber(KeyText))
        if Pawn ~= nil and UGCObjectUtility.IsObjectValid(Pawn) then
            self:ApplyRunningAnim(Pawn, true)
        end
    end
end

--- 服务端：收集当前正在跑步机上跑的玩家 Key（逗号分隔文本）
--- 执行端：仅服务端
---@return string Key 列表文本，没有玩家在跑时返回空串
local function CollectRunningPlayerKeys()
    local Keys = {}
    for _, PC in pairs(UGCGameSystem.GetAllPlayerController(false) or {}) do
        local Comp = PC.YXRunningMachineComponent
        if Comp ~= nil and Comp.ActiveMachine ~= nil then
            local Key = UGCGameSystem.GetPlayerKeyByPlayerController(PC)
            if Key ~= nil and Key ~= -1 then
                Keys[#Keys + 1] = tostring(Key)
            end
        end
    end
    return table.concat(Keys, ",")
end

--- 服务端：周期性广播「正在跑的玩家列表」，给中途加入或漏收即时广播的客户端补播
--- 执行端：仅服务端
local function BroadcastRunningSnapshot()
    local KeysText = CollectRunningPlayerKeys()
    if KeysText == "" then
        -- 没有玩家在跑就不发：快照只负责补播，停止由可靠的即时广播负责
        return
    end
    local GameState = UGCGameSystem.GetGameState()
    local RPC = GameState and GameState.YX_RPCComponent
    if RPC == nil then
        return
    end
    -- 必须走可靠广播：与停止用的 MC_RunningAnim 同一个通道，可靠 RPC 保序，
    -- 快照晚生成也一定排在对应的停止广播之后，不会把已经停下的人又播起来
    RPC:Multicast(RPC, "MC_RunningAnimSnapshot", KeysText)
end

--- 服务端：把「原地跑表现」广播给所有客户端；主机（Listen Server）玩家本机直接播，
--- 不依赖广播在本端是否执行（本端若也收到广播，ApplyRunningAnim 的幂等会挡住重复播放）
--- 执行端：仅服务端
---@param PC UGCPlayerController 目标玩家控制器
---@param bRunning boolean true 播放原地跑，false 还原
function YXRunningMachineComponent:NotifyRunningAnim(PC, bRunning)
    if not UGCGameSystem.IsServer() then
        return
    end
    if PC == nil then
        return
    end
    local PlayerKey = UGCGameSystem.GetPlayerKeyByPlayerController(PC)
    if PlayerKey == nil then
        return
    end
    if UGCPlayerControllerSystem.IsLocalController(PC) then
        self:ApplyRunningAnim(UGCGameSystem.GetPlayerPawnByPlayerController(PC), bRunning)
    end
    local GameState = UGCGameSystem.GetGameState()
    local RPC = GameState and GameState.YX_RPCComponent
    if RPC ~= nil then
        RPC:Multicast(RPC, "MC_RunningAnim", PlayerKey, bRunning)
    end
end
--- 清掉本端所有原地跑表现与速率定时器（组件销毁 / 结束对局时兜底，避免残留定时器）
--- 执行端：双端可用
function YXRunningMachineComponent:StopAllRunningAnims()
    if self.RunningTrails then
        for Pawn in pairs(self.RunningTrails) do self:UpdateRunningTrail(Pawn, false) end
        self.RunningTrails = nil
    end
    for Pawn, State in pairs(YXRunningMachineComponent.RunAnimStates) do
        if State.Timer ~= nil then
            UGCTimerUtility.RemoveLuaTimer(State.Timer)
            State.Timer = nil
        end

        local Mesh = GetPawnBodyMesh(Pawn)
        if Mesh ~= nil and not YXRunningMachineComponent.IsCarryingOriginalTreasure(Pawn) then
            Mesh:SetAnimationMode((EAnimationMode and EAnimationMode.AnimationBlueprint) or 0)
        end
    end
    YXRunningMachineComponent.RunAnimStates = {}
    YXRunningMachineComponent.RunningPawns = {}
end


--- 引擎回调：初始化本玩家跑步机的全部实例状态（当前机器、计时器、重叠计数），服务端另起倍率监听轮询
--- 执行端：双端可用（倍率监听只在服务端）
function YXRunningMachineComponent:ReceiveBeginPlay()
    YXRunningMachineComponent.SuperClass.ReceiveBeginPlay(self)
    -- 注意：必须初始化为实例级表（不能放类定义处，否则所有玩家实例共享一份数据会互相污染）

    -- 当前正在跑的那台跑步机及其状态
    self.ActiveMachine = nil       -- 当前在跑的跑步机
    self.ActivePawn = nil          -- 在这台跑步机上的玩家Pawn
    self.ActiveCfg = nil           -- 这台跑步机的配置行
    self.ActiveTimer = nil         -- 单步计时器句柄（单次定时器，回调里再排下一步）
    self.SnapGuardUntil = nil      -- 传送屏蔽期截止时间（服务器世界时间，秒）；nil 表示不在屏蔽期
    self.SnapPinTimer = nil        -- 吸附后纠偏定时器句柄
    self.SnapPinEndTime = nil      -- 吸附后纠偏截止时间（服务器世界时间，秒）
    self.bControlLocked = false    -- 是否已锁定玩家控制（移动 + 跳跃/蹲下/开火/近战），配对解除用
    self.EnterLocation = nil      -- 入场位置（停止时沿这个方向把玩家移出 Box）

    self.SpeedWatchPawn = nil
    self.bAppliedArchiveSpeed = false

    -- 玩家Pawn与各跑步机的重叠情况：同一Pawn的多个组件（胶囊体、Mesh等）会各触发一次Overlap，按组件计数
    self.OverlapCount = {}         -- [Machine] = 仍在重叠的组件数，nil 表示已完全离开

    self.DeadPawn = nil            -- 最近一次死亡的Pawn，用于识别复活后的新Pawn
    self.NewPawnCheckTimer = nil   -- 等待复活后新Pawn的轮询计时器句柄

    -- Pawn 和存档可能晚于组件就绪，复活后还会更换 Pawn。
    if UGCGameSystem.IsServer() then
        self.SpeedWatchTimer = UGCTimerUtility.CreateLuaTimer(self.SpeedWatchInterval, function()
            if UE.IsValid(self) then self:RefreshPawnSpeed() end
        end, true)
        -- 服务端「正在跑的玩家列表」快照：整个进程只起一份定时器（每个玩家的组件实例都会 BeginPlay）
        YXRunningMachineComponent.LiveInstanceCount = YXRunningMachineComponent.LiveInstanceCount + 1
        if YXRunningMachineComponent.RunningSnapshotTimer == nil then
            YXRunningMachineComponent.RunningSnapshotTimer = UGCTimerUtility.CreateLuaTimer(
                YXRunningMachineComponent.RunningSnapshotInterval, BroadcastRunningSnapshot, true)
        end
    end
end

-- function YXRunningMachineComponent:ReceiveTick(DeltaTime)
--     YXRunningMachineComponent.SuperClass.ReceiveTick(self, DeltaTime)
-- end

--- 引擎回调：清理全部计时器、兜底解除控制锁定
--- 执行端：双端可用
function YXRunningMachineComponent:ReceiveEndPlay()
    if UGCGameSystem.IsServer() then
        if self.ActiveMachine then
            local State = UGCGameSystem.GetPlayerStateByPlayerController(self:GetOwner())
            if UE.IsValid(State) then State:SetRunningMachineState(false) end
        end
        self.StrengthOverlaps = nil
        self:StopStrengthTraining()
    end
    -- 清理计时器
    self:StopMachineTimer()
    self:StopNewPawnCheck()
    self:StopSnapPin()
    -- 兜底解除控制锁定：组件销毁（玩家退出等）时限制必须全部还原
    self:UnlockPawnControl(self.ActivePawn)
    if self.SpeedWatchTimer ~= nil then
        UGCTimerUtility.RemoveLuaTimer(self.SpeedWatchTimer)
        self.SpeedWatchTimer = nil
    end
    self.SpeedWatchPawn = nil
    self.OverlapCount = {}
    -- 服务端快照定时器：最后一个实例退出时清掉
    if UGCGameSystem.IsServer() then
        YXRunningMachineComponent.LiveInstanceCount = math.max(0, YXRunningMachineComponent.LiveInstanceCount - 1)
        if YXRunningMachineComponent.LiveInstanceCount <= 0 and YXRunningMachineComponent.RunningSnapshotTimer ~= nil then
            UGCTimerUtility.RemoveLuaTimer(YXRunningMachineComponent.RunningSnapshotTimer)
            YXRunningMachineComponent.RunningSnapshotTimer = nil
        end
    end
    -- 本端所有原地跑表现与速率定时器（客户端只有本机一个实例，退出即清场）
    self:StopAllRunningAnims()
    YXRunningMachineComponent.SuperClass.ReceiveEndPlay(self)
end

-- ⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐ 面板速度同步（仅服务端） ⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐
function YXRunningMachineComponent:GetPanelSpeed()
    if not UGCGameSystem.IsServer() then return end
    local State = UGCGameSystem.GetPlayerStateByPlayerController(self:GetOwner())
    if UE.IsValid(State) then return State:GetPanelSpeed() end
end

-- 首次获得 Pawn、换 Pawn 或读档完成时重新应用倍率。
function YXRunningMachineComponent:RefreshPawnSpeed()
    if not UGCGameSystem.IsServer() then return end
    local Pawn = self:GetOwnerPawn()
    if not self:IsPawnUsable(Pawn) then return end
    if Pawn == self.SpeedWatchPawn and self.bAppliedArchiveSpeed then return end
    local State = UGCGameSystem.GetPlayerStateByPlayerController(self:GetOwner())
    if not UE.IsValid(State) then return end
    if Pawn == self.SpeedWatchPawn and not State.bArchiveInited then return end
    if self:ApplySpeedScale(Pawn) then
        self.SpeedWatchPawn = Pawn
        self.bAppliedArchiveSpeed = State.bArchiveInited == true
        -- 读档期间只保留上机意图，复用本次检查重新验证重叠、归属和角色状态。
        if self.bAppliedArchiveSpeed and self.bWaitingForTrainingArchive then
            self.bWaitingForTrainingArchive = false
            if next(self.OverlapCount) then self:TryStartRunning() end
        end
    end
end

-- ⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐ 配置加载与表数据访问相关 ⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐
--- 加载跑步机配置表（进程内只加载一次，失败只打一次日志）
--- 执行端：双端可用
---@return table|nil 配置表数据，加载失败返回 nil
function YXRunningMachineComponent:GetRunningMachineConfig()
    if self.RunningMachineConfig == nil then
        self.RunningMachineConfig = UGCGameSystem.GetTableData(UGCGameSystem.GetUGCResourcesFullPath(self.RunningMachineTablePath))
        if self.RunningMachineConfig == nil and not self.ConfigLoadFailedLog then
            self.ConfigLoadFailedLog = true
            ugcprint("[YXRunningMachineComponent] 加载表失败: YX_RunningMachineTable")
        end
    end
    return self.RunningMachineConfig
end

-- 同一机型由 ID 标识，每级一行。旧表没有 Level 列，按 1 级使用。
function YXRunningMachineComponent:GetConfigByID(InID, Level)
    local ID = tonumber(InID)
    if not ID then return end
    if not self.ConfigByID then
        local Rows = self:GetRunningMachineConfig()
        if not Rows then return end
        local ByID = {}
        for _, Row in pairs(Rows) do
            local RowID = tonumber(Row.ID)
            if RowID and RowID > 0 then
                -- OE 的旧行结构可能在访问不存在的字段时抛错，仅在建索引时探测。
                local bRead, Field = pcall(function() return Row.Level end)
                local Rank = bRead and tonumber(Field) or 1
                if Rank == 0 then Rank = 1 end
                if Rank >= 1 and Rank <= 12 and Rank % 1 == 0 then
                    local Levels = ByID[RowID] or {}
                    Levels[Rank] = Row
                    ByID[RowID] = Levels
                end
            end
        end
        if not next(ByID) then return end
        self.ConfigByID = ByID
    end
    local Levels = self.ConfigByID[ID]
    if not Levels then
        ugcprint("[OLA] type=error module=PanelSpeed side=" .. (UGCGameSystem.IsServer() and "server" or "client")
            .. " event=config reason=missing_machine id=" .. tostring(ID) .. " available=" .. self:GetConfiguredIDText())
        return
    end
    -- 等级尚未填齐时沿用该机型的基础行，不跨机型借用收益。
    local Row = Levels[Level or 1]
    if Row and self:IsValidConfig(Row) then return Row end
    return Levels[1]
end

--- 表内已配置的 ID 列表文本（仅用于日志排查，最多列 20 个）
--- 执行端：双端可用
---@return string ID 列表文本
function YXRunningMachineComponent:GetConfiguredIDText()
    if self.ConfigByID == nil then
        return "(空)"
    end

    local Texts = {}
    for ID, _ in pairs(self.ConfigByID) do
        table.insert(Texts, tostring(ID))
    end
    if #Texts == 0 then
        return "(空)"
    end

    table.sort(Texts)
    if #Texts > 20 then
        return table.concat(Texts, ",", 1, 20) .. "..."
    end
    return table.concat(Texts, ",")
end

-- 仅供本组件使用。每步基础收益 AddPanelSpeed 使用十进制或科学计数法字符串，兼容旧表的数值。
function YXRunningMachineComponent:IsValidConfig(Cfg)
    return Cfg ~= nil and BigNumber.ParseDecimal(Cfg.AddPanelSpeed) ~= nil
end

-- 仅供本组件使用。双端按同一个 ID 读取收益和外观，空表不缓存。
function YXRunningMachineComponent:GetTrackConfig(ID)
    if not ID or ID <= 0 then return end
    if not self.TracksByID then
        local Rows = UGCGameSystem.GetTableData(UGCGameSystem.GetUGCResourcesFullPath(TrackTablePath))
        local Index = {}
        for _, Row in pairs(Rows or {}) do
            local TrackID = tonumber(Row.ID)
            if TrackID and TrackID > 0 then
                Index[TrackID] = { Multiplier = tonumber(Row.TrackMultiplier), EffectKey = Row.EffectKey }
            end
        end
        if not next(Index) then return end
        self.TracksByID = Index
    end
    return self.TracksByID[ID]
end

-- 仅供本组件使用。拖尾列为完整倍率，例如灰色 1.5 倍。未装备、缺行和无效倍率沿用基础 1 倍。
function YXRunningMachineComponent:GetTrackScale(State)
    local Config = State and self:GetTrackConfig(State.TrackID)
    local Rate = Config and Config.Multiplier
    return Rate and Rate > 0 and Rate < math.huge and Rate or 1
end

-- 仅供本组件使用。购买、活动和好友加成暂留占位。
function YXRunningMachineComponent:GetTrainScale()
    return 0
end

-- 仅供本组件使用。活动加成暂为零。
function YXRunningMachineComponent:GetActivityScale()
    return 0
end

-- 仅供本组件使用。0.1 表示好友额外加成 10%。
function YXRunningMachineComponent:GetFriendBonus()
    return 0
end

-- 仅供本组件使用。只有小倍率转成万分点，基础收益和每步结果始终用十进制字符串。
function YXRunningMachineComponent:GetStepPanelSpeed(Cfg, State)
    local Base = Cfg and BigNumber.ParseDecimal(Cfg.AddPanelSpeed)
    if not Base then return end
    local Rate = self:GetTrackScale(State) + self:GetTrainScale() + self:GetActivityScale()
    local Friend = self:GetFriendBonus()
    if Rate < 0 or Friend < 0 then return end
    if Rate == 1 and Friend == 0 then return Base end
    local Gain = BigNumber.MultiplyDecimalBP(Base, math.floor(Rate * 10000 + 0.5))
    if not Gain or Friend == 0 then return Gain end
    return BigNumber.MultiplyDecimalBP(Gain, 10000 + math.floor(Friend * 10000 + 0.5))
end

--- 下一步的间隔 = BaseStepInterval ÷ 当前速度倍率（速度越快，步频越快）
--- 倍率由当前面板速度推算（不再读 Pawn 属性），非正时按基础间隔
--- 执行端：仅服务端
---@param Cfg table 跑步机配置行
---@return number 下一步间隔（秒），配置无效返回 0
function YXRunningMachineComponent:GetStepInterval(Cfg)
    if not UGCGameSystem.IsServer() then return 0 end
    if Cfg == nil then
        return 0
    end

    local Scale = self:CalcSpeedScaleByPanelSpeed(self:GetPanelSpeed())
    if Scale <= 0 then
        return self.BaseStepInterval
    end

    local Interval = self.BaseStepInterval / Scale
    if Interval < self.MinStepInterval then
        Interval = self.MinStepInterval
    end
    return Interval
end

-- ⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐ 范围与归属校验（仅服务端） ⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐
--- 指定跑步机是否仍与玩家 Pawn 重叠（按组件重叠计数判断）
--- 执行端：双端可用（仅服务端调用）
---@param Machine BP_RunningMachine_Base 跑步机 Actor
---@return boolean 仍在重叠为 true
function YXRunningMachineComponent:IsMachineInRange(Machine)
    if Machine == nil then
        return false
    end
    local Count = self.OverlapCount[Machine]
    return Count ~= nil and Count > 0
end

--- 跑步机是否属于本玩家：机器上配置的 TerritoryID 与本玩家当前领地编号一致
--- 只看编号、不看位置：机器可以摆在地图任意位置，只要编号配对就归该玩家
--- 机器 TerritoryID 为 0 / 未配置时一律不可用（不回退按位置判定，配置漏了要立刻暴露）
--- 执行端：仅服务端
---@param Machine BP_RunningMachine_Base 跑步机 Actor
---@return boolean 属于本玩家领地为 true
function YXRunningMachineComponent:IsMachineOwnedByMe(Machine)
    if Machine == nil or not UGCObjectUtility.IsObjectValid(Machine) then
        return false
    end

    local Owner = self:GetOwner()
    if Owner == nil then
        return false
    end

    -- 机器必须配了领地编号：0 或读不到都判不可用
    local MachineTerritoryID = tonumber(Machine.TerritoryID) or 0
    if MachineTerritoryID <= 0 then
        ugcprint("[YXRunningMachineComponent] 归属校验失败：跑步机未配置 TerritoryID（当前="
            .. tostring(Machine.TerritoryID) .. "）")
        return false
    end

    local TerritoryComp = Owner.YXTerritoryComponent
    if TerritoryComp == nil then
        ugcprint("[YXRunningMachineComponent] 归属校验失败：本玩家 PC 上没有 YXTerritoryComponent")
        return false
    end

    -- 还没认领到领地：一律不可用，等认领成功后再来
    local MyTerritory = TerritoryComp:GetMyTerritory()
    if MyTerritory == nil then
        ugcprint("[YXRunningMachineComponent] 归属校验失败：本地玩家尚未认领领地")
        return false
    end

    local MyTerritoryID = MyTerritory:GetTerritoryID()
    if MachineTerritoryID ~= MyTerritoryID then
        ugcprint(string.format(
            "[YXRunningMachineComponent] 归属校验失败：机器 TerritoryID=%s, 我的领地ID=%s",
            tostring(MachineTerritoryID), tostring(MyTerritoryID)))
        return false
    end

    return true
end

--- 找出范围内、且属于本玩家的跑步机
--- 执行端：仅服务端
---@return BP_RunningMachine_Base|nil 找到的跑步机，没有返回 nil
function YXRunningMachineComponent:FindMyMachineInRange()
    for Machine, Count in pairs(self.OverlapCount) do
        if Count ~= nil and Count > 0 and UGCObjectUtility.IsObjectValid(Machine) then
            if self:IsMachineOwnedByMe(Machine) then
                return Machine
            end
        end
    end
    return nil
end

-- ⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐ 开始 / 停止跑步（仅服务端） ⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐
--- 请求停止跑步（服务端入口，由 C2S_StopRunning / GM 调用）：停止、解锁并把玩家移出 Box
--- 客户端 UI 按钮接入时走 C2S_StopRunning 即可，这里是唯一的服务端停止入口
--- 执行端：仅服务端
---@return boolean 确实停止了为 true（当前没在跑步返回 false）
function YXRunningMachineComponent:TryStopRunning()
    if not UGCGameSystem.IsServer() then
        return false
    end

    if self.ActiveMachine == nil then
        return false
    end

    ugcprint("[YXRunningMachineComponent] 请求停止跑步，解锁并移出Box")
    self:StopRunning("client_request")
    return true
end

--- 交互请求开始跑步：服务端三重校验（在范围内 / 机器在自己领地内 / Pawn 存活）通过后才开始
--- 执行端：仅服务端
---@return boolean 开始成功为 true
function YXRunningMachineComponent:TryStartRunning()
    if not UGCGameSystem.IsServer() then
        return false
    end

    local Pawn = self:GetOwnerPawn()
    if not self:IsPawnUsable(Pawn) then
        ugcprint("[YXRunningMachineComponent] 开始跑步被拒绝：Pawn 不存在或已死亡")
        return false
    end

    if Pawn:IsActionRestricted() then return false end
    local Machine = self:FindMyMachineInRange()
    if Machine == nil then
        -- 区分两种情况：范围内一台机器都没有 / 有机器但都不属于自己
        local InRangeCount = 0
        for _, Count in pairs(self.OverlapCount) do
            if Count ~= nil and Count > 0 then
                InRangeCount = InRangeCount + 1
            end
        end
        if InRangeCount == 0 then
            ugcprint("[YXRunningMachineComponent] 开始跑步被拒绝：范围内没有跑步机（请先走进跑步机的 Box 范围）")
        else
            ugcprint("[YXRunningMachineComponent] 开始跑步被拒绝：范围内有 " .. InRangeCount
                .. " 台跑步机，但都不在自己的领地内（详见上方归属校验失败日志）")
        end
        return false
    end

    local PlayerState = UGCGameSystem.GetPlayerStateByPlayerPawn(Pawn)
    -- 等训练等级和拖尾就绪后再吸附、锁移动并开始计步，避免把一级收益写入预读档队列。
    if not UE.IsValid(PlayerState) or not PlayerState.bArchiveInited then
        self.bWaitingForTrainingArchive = true
        self.bAppliedArchiveSpeed = false
        return false
    end
    self.bWaitingForTrainingArchive = false

    local Cfg = self:GetConfigByID(Machine.RunningMachineID, PlayerState.RunningMachineLevel)
    if not self:IsValidConfig(Cfg) then
        ugcprint("[OLA] type=error module=PanelSpeed side=server event=start reason=invalid_step")
        return false
    end

    -- 已经在这台上跑：忽略重复请求
    if self.ActiveMachine == Machine then
        return true
    end

    -- 换台：先停掉正在跑的那台
    if self.ActiveMachine ~= nil then
        self:StopRunning("switch_machine")
    end

    if self.StrengthMachine then self:StopStrengthTraining() end
    self.ActiveMachine = Machine
    self.ActivePawn = Pawn
    self.ActiveCfg = Cfg
    self.ActiveLevel = PlayerState.RunningMachineLevel or 1
    Pawn.RunningTrackID = PlayerState.TrackID or 0

    -- 强制吸附：把玩家移到跑步机中心并锁定移动输入
    self:SnapPawnToMachine(Machine, Pawn)

    ugcprint("[YXRunningMachineComponent] 开始跑步 MachineID=" .. tostring(Machine.RunningMachineID)
        .. ", PlayerKey=" .. tostring(UGCGameSystem.GetPlayerKeyByPlayerPawn(Pawn)))

    self:ScheduleNextStep()
    self:NotifyRunningState(true)
    return true
end

-- ⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐ 强制吸附与永久锁定 ⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐
--- 开启传送屏蔽期：传送会让 Pawn 位置突变，引擎可能把 EndOverlap 排到下一帧甚至更晚
--- 用一段时间窗口罩住抖动，期间 OnPawnLeave 一律忽略，避免重叠计数被误清
--- 执行端：仅服务端
function YXRunningMachineComponent:BeginSnapGuard()
    local Now = self:GetServerTimeSeconds()
    self.SnapGuardUntil = (Now ~= nil) and (Now + self.SnapGuardDuration) or nil
end

--- 当前是否仍在传送屏蔽期内（屏蔽期内的 EndOverlap 一律忽略）
--- 执行端：仅服务端
---@return boolean 在屏蔽期内为 true
function YXRunningMachineComponent:IsSnapGuarded()
    if self.SnapGuardUntil == nil then
        return false
    end
    local Now = self:GetServerTimeSeconds()
    if Now == nil then
        return false
    end
    return Now < self.SnapGuardUntil
end

--- 清零玩家的移动速度（惯性）
--- 传送只改坐标、不清速度：角色会带着入射速度继续冲，表现为「吸附后仍偏出中心」，速度越快偏得越远
--- 玩家位置由客户端驱动，服务端清完会被移动预测覆盖回去，所以必须双端各清一次
--- （客户端那次在 YX_RPCComponent:S2C_SetControlLock 里）
--- 执行端：仅服务端（客户端由 RPC 处理器各清一次）
---@param Pawn UGCPlayerPawn 要清零速度的 Pawn
function YXRunningMachineComponent:StopPawnMovement(Pawn)
    if Pawn == nil or not UGCObjectUtility.IsObjectValid(Pawn) then
        return
    end

    local Movement = Pawn.STCharacterMovement
    if Movement ~= nil and UE.IsValid(Movement) then
        Movement:StopMovementImmediately()
    end
end

-- ⭐ 吸附后短时纠偏 ⭐
--- 启动吸附后短时纠偏：清速度只能解决「锁输入后还在滑」，锁输入的 RPC 有一个往返延迟，
--- 这期间客户端仍在全速跑，那段位移只能靠吸附后短时间内反复把玩家拉回中心来兜住
--- 只在水平偏差超过阈值时才传送，正常情况下（客户端已被清速度）一次都不会触发
--- 执行端：仅服务端
function YXRunningMachineComponent:StartSnapPin()
    self:StopSnapPin()

    local Now = self:GetServerTimeSeconds()
    if Now == nil then
        return
    end
    self.SnapPinEndTime = Now + self.SnapPinDuration

    self.SnapPinTimer = UGCTimerUtility.CreateLuaTimer(self.SnapPinInterval, function()
        self:OnSnapPinTick()
    end, true)
end

--- 停止吸附后纠偏定时器并清空截止时间
--- 执行端：仅服务端
function YXRunningMachineComponent:StopSnapPin()
    if self.SnapPinTimer ~= nil then
        UGCTimerUtility.RemoveLuaTimer(self.SnapPinTimer)
        self.SnapPinTimer = nil
    end
    self.SnapPinEndTime = nil
end

--- 纠偏一次：偏差超过阈值就把玩家拉回机器中心（水平对齐，Z 跟随当前值）
--- 执行端：仅服务端
function YXRunningMachineComponent:OnSnapPinTick()
    -- 跑步已停止 / Pawn 已失效：纠偏没有意义，直接收工
    if self.ActiveMachine == nil or not self:IsPawnUsable(self.ActivePawn) then
        self:StopSnapPin()
        return
    end

    local Now = self:GetServerTimeSeconds()
    if Now == nil or self.SnapPinEndTime == nil or Now >= self.SnapPinEndTime then
        self:StopSnapPin()
        return
    end

    local MachineLoc = UGCActorComponentUtility.GetActorLocation(self.ActiveMachine)
    local PawnLoc = UGCActorComponentUtility.GetActorLocation(self.ActivePawn)
    if MachineLoc == nil or PawnLoc == nil then
        self:StopSnapPin()
        return
    end

    local DirX = (PawnLoc.X or 0) - (MachineLoc.X or 0)
    local DirY = (PawnLoc.Y or 0) - (MachineLoc.Y or 0)
    local Dist = math.sqrt(DirX * DirX + DirY * DirY)
    if Dist <= self.SnapPinTolerance then
        return
    end

    local PC = self:GetOwner()
    if PC == nil then
        self:StopSnapPin()
        return
    end

    -- 回拉也是传送：继续屏蔽 overlap 抖动，避免被误判为离开
    self:BeginSnapGuard()
    UGCPlayerControllerSystem.TeleportTo(PC, MachineLoc.X, MachineLoc.Y, PawnLoc.Z)
end

-- ⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐ 控制锁定（对外唯一入口） ⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐
--- 锁住玩家的移动与动作：移动输入 + 跳跃 / 下蹲 / 开火 / 近战
--- 逐项单独上锁容易漏解锁，所以对外只留这两个入口：进跑步机整体上锁，停止时整体解除
--- 执行端：仅服务端（客户端靠 S2C_SetControlLock 自己锁输入）
---@param Pawn UGCPlayerPawn 要锁的 Pawn
function YXRunningMachineComponent:LockPawnControl(Pawn)
    if Pawn == nil or not self:IsPawnUsable(Pawn) then
        return
    end
    if self.bControlLocked then
        return
    end
    self.bControlLocked = true
    Pawn:SetFacingMachine(self.ActiveMachine)

    -- 锁移动输入：只对本端生效（主机玩家即本端），远程客户端靠 S2C_SetControlLock 自己锁
    local PC = self:GetOwner()
    if PC ~= nil then
        PC:SetIgnoreMoveInput(true)
    end

    -- 禁用动作状态：计数 +1，bInterrupt 把正在进行的动作一起打断
    for _, Tag in ipairs(self:GetBlockedStateTags()) do
        UGCPersistEffectSystem.SetDynamicStateDisabled(Pawn, Tag, true, true)
    end

    -- 通知客户端锁输入、清入射速度并启动本地动作压制
    self:NotifyControlLock(true)
end

--- 解除控制锁定：移动解锁 + 动作状态配对减计数
--- Pawn 已失效（死亡换 Pawn）时退回当前 Pawn：宁可多减一次计数，也不能让玩家永久被锁
--- 执行端：仅服务端
---@param Pawn UGCPlayerPawn 上锁时的 Pawn（失效时自动退回当前 Pawn）
function YXRunningMachineComponent:UnlockPawnControl(Pawn)
    if not self.bControlLocked then
        return
    end
    self.bControlLocked = nil

    if Pawn and UGCObjectUtility.IsObjectValid(Pawn) then
        Pawn:SetFacingMachine(nil)
    end

    local PC = self:GetOwner()
    if PC ~= nil then
        PC:ResetIgnoreMoveInput()
    end

    if Pawn == nil or not UGCObjectUtility.IsObjectValid(Pawn) then
        Pawn = self:GetOwnerPawn()
    end
    if Pawn ~= nil and UGCObjectUtility.IsObjectValid(Pawn) then
        -- 配对减计数（bInterrupt 传 false）：只减回自己加的那一次，不动别的系统的禁用
        for _, Tag in ipairs(self:GetBlockedStateTags()) do
            UGCPersistEffectSystem.SetDynamicStateDisabled(Pawn, Tag, false, false)
        end
    end

    self:NotifyControlLock(false)
end

--- 把玩家吸附到跑步机中心（保持 Z，面朝机器 +X），并锁住移动与全部动作
--- 玩家只能靠离开接口停止（C2S_StopRunning / GM），停止时沿入场方向把玩家移出 Box 范围
--- 执行端：仅服务端
---@param Machine BP_RunningMachine_Base 跑步机 Actor
---@param Pawn UGCPlayerPawn 要吸附的玩家 Pawn
function YXRunningMachineComponent:SnapPawnToMachine(Machine, Pawn)
    if Machine == nil or Pawn == nil then
        return
    end

    local MachineLoc = UGCActorComponentUtility.GetActorLocation(Machine)
    local PawnLoc = UGCActorComponentUtility.GetActorLocation(Pawn)
    if MachineLoc == nil or PawnLoc == nil then
        ugcprint("[YXRunningMachineComponent] 吸附失败：取不到机器或玩家位置")
        return
    end

    -- 记录入场位置：停止时沿「机器中心 → 入场点」方向把玩家移出 Box
    self.EnterLocation = { X = PawnLoc.X, Y = PawnLoc.Y, Z = PawnLoc.Z }

    -- 传送会让 Pawn 位置突变，可能引发 Box 的 overlap 抖动事件：开屏蔽期罩住 OnPawnLeave
    self:BeginSnapGuard()

    -- 先清入射速度再传送：只改坐标不清速度的话，角色会带着惯性继续冲，吸附就会偏出中心
    self:StopPawnMovement(Pawn)

    -- 用 TeleportTo 而不是 SetActorLocation：玩家角色的位置由 CharacterMovement 驱动，
    -- 服务端直接 SetActorLocation 会被客户端的移动预测覆盖回去（表现为"没吸附"）
    local PC = self:GetOwner()
    if PC ~= nil then
        UGCPlayerControllerSystem.TeleportTo(PC, MachineLoc.X, MachineLoc.Y, PawnLoc.Z)
    end

    -- 一次性锁住移动与全部动作（跳跃 / 下蹲 / 开火 / 近战），只能通过离开接口解除
    self:LockPawnControl(Pawn)

    -- 锁输入的 RPC 往返期间客户端还会继续跑，吸附后短时反复对齐中心把这段偏差压回来
    self:StartSnapPin()

    ugcprint(string.format("[YXRunningMachineComponent] 吸附到跑步机中心 (%.0f,%.0f) 保持Z=%.0f，已锁定移动",
        MachineLoc.X or 0, MachineLoc.Y or 0, PawnLoc.Z or 0))
end

--- 停止时把玩家移出 Box 范围：沿「机器中心 → 入场点」方向推到 Box 边缘外
--- 执行端：仅服务端
function YXRunningMachineComponent:MovePawnOutOfBox()
    local Machine = self.ActiveMachine
    local PC = self:GetOwner()
    if Machine == nil or PC == nil then
        return
    end

    local MachineLoc = UGCActorComponentUtility.GetActorLocation(Machine)
    local PawnLoc = UGCActorComponentUtility.GetActorLocation(self.ActivePawn)
    if MachineLoc == nil or PawnLoc == nil then
        return
    end

    -- 方向：机器中心 → 入场点；取不到入场点时退回用 Pawn 当前相对位置
    local DirX, DirY = 0, 0
    local Enter = self.EnterLocation
    if Enter ~= nil then
        DirX = (Enter.X or 0) - MachineLoc.X
        DirY = (Enter.Y or 0) - MachineLoc.Y
    else
        DirX = PawnLoc.X - MachineLoc.X
        DirY = PawnLoc.Y - MachineLoc.Y
    end

    local Len = math.sqrt(DirX * DirX + DirY * DirY)
    if Len < 1e-3 then
        -- 入场点正好在中心（几乎不可能）：默认往 +X 推
        DirX, DirY, Len = 1, 0, 1
    end
    DirX, DirY = DirX / Len, DirY / Len

    -- 距离：Box 在该方向上的半径 + 安全余量
    local Dist = self:GetBoxRadiusAlong(Machine, DirX, DirY) + self.ExitExtraMargin

    -- 传送会引发 overlap 抖动，开屏蔽期罩住 OnPawnLeave
    self:BeginSnapGuard()
    UGCPlayerControllerSystem.TeleportTo(PC,
        MachineLoc.X + DirX * Dist, MachineLoc.Y + DirY * Dist, PawnLoc.Z)

    ugcprint(string.format("[YXRunningMachineComponent] 移出Box 方向(%.2f,%.2f) 距离%.0f",
        DirX, DirY, Dist))
end

--- Box 沿指定水平方向的半径（世界坐标）：把方向转到 Box 局部空间取对应轴的半长
--- 执行端：仅服务端
---@param Machine BP_RunningMachine_Base 跑步机 Actor
---@param DirX number 方向 X 分量（已归一化）
---@param DirY number 方向 Y 分量（已归一化）
---@return number 该方向上的 Box 半径
function YXRunningMachineComponent:GetBoxRadiusAlong(Machine, DirX, DirY)
    local Box = Machine.Box
    if Box == nil then
        return 0
    end

    local Extent = Box:GetScaledBoxExtent()
    if Extent == nil then
        return 0
    end

    -- Box 未旋转时，局部轴与世界轴对齐：按方向分量加权取半径
    -- 旋转过的 Box 会有误差，但足以保证移出范围
    local HX = Extent.X or 0
    local HY = Extent.Y or 0
    local AX = math.abs(DirX)
    local AY = math.abs(DirY)
    if AX < 1e-6 then
        return HY
    end
    if AY < 1e-6 then
        return HX
    end
    -- 斜向：射线与矩形边界的交点距离
    return math.min(HX / AX, HY / AY)
end

--- 通知客户端锁定/解锁控制（移动输入 + 本地动作压制；客户端的输入只能由客户端自己锁）
--- 主机玩家不发 RPC，直接在本端起停动作压制
--- 执行端：仅服务端
---@param bLock boolean true 上锁，false 解锁
function YXRunningMachineComponent:NotifyControlLock(bLock)
    local PC = self:GetOwner()
    if PC == nil then
        return
    end

    local GameState = UGCGameSystem.GetGameState()

    -- 主机（Listen Server）玩家：服务端已在本端锁过，不发 RPC；
    -- 但动作压制跑在客户端，本端也要起一份
    if UGCPlayerControllerSystem.IsLocalController(PC) then
        if GameState ~= nil and GameState.YX_RPCComponent ~= nil then
            if bLock then
                GameState.YX_RPCComponent:StartActionGuard()
            else
                GameState.YX_RPCComponent:StopActionGuard()
            end
        end
        return
    end

    if GameState == nil or GameState.YX_RPCComponent == nil then
        return
    end
    -- 可靠：锁/解锁状态不能丢
    GameState.YX_RPCComponent:SendToClient(PC, "S2C_SetControlLock", bLock)
end

--- 停止跑步（Reason 仅用于日志）：主动请求、死亡、换台、GM 都会走这里
--- 停止时解除控制锁定并把玩家移出 Box 范围（死亡与换台除外：死亡后 Pawn 不可用，换台由新机器重新吸附）
--- 执行端：仅服务端
---@param Reason string 停止原因（client_request / pawn_dead / switch_machine 等，用于日志与分支）
function YXRunningMachineComponent:StopRunning(Reason)
    if not UGCGameSystem.IsServer() then return end
    self.bWaitingForTrainingArchive = false
    -- 纠偏定时器先停：它依赖 ActiveMachine / ActivePawn，状态清掉后再跑就没有意义了
    self:StopSnapPin()

    -- 解除控制锁定：放在早退之前兜底，状态异常时也不能让玩家永久被锁
    self:UnlockPawnControl(self.ActivePawn)

    if self.ActiveMachine == nil then
        return
    end

    ugcprint("[YXRunningMachineComponent] 停止跑步, 原因=" .. tostring(Reason))

    local Machine = self.ActiveMachine
    -- 击飞时只松开吸附，保留命中位置和真实的离开碰撞事件。
    local bMoveOut = Reason ~= "pawn_dead" and Reason ~= "switch_machine" and Reason ~= "shovel_hit"

    self:StopMachineTimer()

    -- 先移出 Box 再清状态（MovePawnOutOfBox 依赖 ActiveMachine / ActivePawn）
    if bMoveOut then
        if UE.IsValid(Machine) and UE.IsValid(self.ActivePawn) then self:MovePawnOutOfBox() end
        -- 移出传送期间 EndOverlap 被传送屏蔽期罩住了，这里手动清计数。
        -- 不清的话残留计数会让下次进入时 Count>1 早退，表现为「再次进入不吸附不开始」
        self.OverlapCount[Machine] = nil
    end

    self.ActiveMachine = nil
    self.ActivePawn = nil
    self.ActiveCfg = nil
    self.ActiveLevel = nil
    self.EnterLocation = nil

    self:NotifyRunningState(false)
end

--- 排下一步：单次定时器，回调里再排下一步（步间隔随速度变化，不能用固定间隔的循环定时器）
--- 执行端：仅服务端
function YXRunningMachineComponent:ScheduleNextStep()
    if self.ActiveMachine == nil or self.ActiveCfg == nil then
        return
    end

    local Interval = self:GetStepInterval(self.ActiveCfg)
    if Interval <= 0 then
        self:StopRunning("invalid_step_interval")
        return
    end

    self.ActiveTimer = UGCTimerUtility.CreateLuaTimer(Interval, function()
        self:OnStep()
    end, false)
end

--- 走一步：每步立即生效（永久），然后排下一步
--- 执行端：仅服务端
function YXRunningMachineComponent:OnStep()
    if not UGCGameSystem.IsServer() then return end
    if self.ActiveMachine == nil then return end
    if not UE.IsValid(self.ActiveMachine) then
        self:StopRunning("machine_removed")
        return
    end

    -- 跑步期间 Pawn 已死亡/失效：停止
    if not self:IsPawnUsable(self.ActivePawn) then
        self:StopRunning("pawn_dead")
        return
    end

    -- 不再按「是否在范围内」判停止：移动已永久锁定，只能通过离开接口停止

    local State = UGCGameSystem.GetPlayerStateByPlayerController(self:GetOwner())
    if not UE.IsValid(State) then
        self:StopRunning("missing_player_state")
        return
    end
    -- 训练中更换 PlayerState 时，未就绪的新状态不能沿用上一位玩家的配置。
    if not State.bArchiveInited then
        self:StopRunning("archive_not_ready")
        return
    end
    -- 仅等级变化时重新选行，后续每步沿用当前配置。
    local Level = State.RunningMachineLevel or 1
    if Level ~= (self.ActiveLevel or 1) then
        self.ActiveCfg = self:GetConfigByID(self.ActiveMachine.RunningMachineID, Level)
        self.ActiveLevel = Level
    end
    local TrackID = State.TrackID or 0
    if self.ActivePawn.RunningTrackID ~= TrackID then self.ActivePawn.RunningTrackID = TrackID end
    local StepPanelSpeed = self:GetStepPanelSpeed(self.ActiveCfg, State)
    if not StepPanelSpeed then
        ugcprint("[OLA] type=error module=PanelSpeed side=server event=step reason=invalid_gain")
        self:StopRunning("invalid_step")
        return
    end
    if StepPanelSpeed ~= "0" then
        if not self:ChangePanelSpeed(StepPanelSpeed, true, self.ActivePawn) then
            self:StopRunning("speed_update_failed")
            return
        end
        self:NotifyStep(StepPanelSpeed)
    end
    self:ScheduleNextStep()
end

--- 停掉并清理单步计时器
--- 执行端：仅服务端
function YXRunningMachineComponent:StopMachineTimer()
    if self.ActiveTimer ~= nil then
        UGCTimerUtility.RemoveLuaTimer(self.ActiveTimer)
        self.ActiveTimer = nil
    end
end

-- ⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐ 表现同步（服务端 → 客户端） ⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐
--- 在指定玩家的 PlayerState 上广播委托（主机 Listen Server 的本地表现路径）
--- 必须用 PC 取 PlayerState：GetLocalPlayerState/GetLocalPlayerKey/GetLocalPlayerController 都只在客户端生效，
--- 在 DS 上调用会刷「API 调用环境错误」警告
--- 执行端：仅服务端
---@param PC UGCPlayerController 目标玩家控制器
---@param DelegateName string PlayerState 上的委托字段名
---@param ... any 透传给委托的参数
function YXRunningMachineComponent:BroadcastToPlayerState(PC, DelegateName, ...)
    if PC == nil then
        return
    end
    local PlayerState = UGCGameSystem.GetPlayerStateByPlayerController(PC)
    if PlayerState == nil or not UGCObjectUtility.IsObjectValid(PlayerState) then
        return
    end
    local Delegate = PlayerState[DelegateName]
    if Delegate ~= nil then
        Delegate:Broadcast(...)
    end
end

--- 每步通知（纯表现 → 不可靠单播；主机玩家本机直接广播委托）
--- 执行端：仅服务端
---@param Amount number|string 本步增加的面板速度或精确力量值
---@param bStrength boolean|nil 是否为力量训练
function YXRunningMachineComponent:NotifyStep(Amount, bStrength)
    if not UGCGameSystem.IsServer() then return end
    local PC = self:GetOwner()
    if PC == nil then
        return
    end

    -- IsLocalController 双端可用（不能用 GetLocalPlayerKey/GetLocalPlayerController：它们只在客户端生效，DS 上调用会刷环境错误）
    -- 主机（Listen Server）玩家：本机直接广播委托，不走 RPC
    if UGCPlayerControllerSystem.IsLocalController(PC) then
        self:BroadcastToPlayerState(PC, "RunningMachineStepDelegate", Amount, bStrength)
        return
    end

    local GameState = UGCGameSystem.GetGameState()
    if GameState == nil or GameState.YX_RPCComponent == nil then
        return
    end
    local Event = bStrength and "RPC_StrengthTrainingStep" or "S2C_RunningStep"
    GameState.YX_RPCComponent:SendToClientUnreliable(PC, Event, Amount)
end

--- 开始/停止状态通知（写复制属性 bRunningMachine 供 UI 读，可靠单播通知客户端）
--- 执行端：仅服务端
---@param bRunning boolean 是否正在跑步
function YXRunningMachineComponent:NotifyRunningState(bRunning)
    if not UGCGameSystem.IsServer() then return end
    local PC = self:GetOwner()
    if PC == nil then
        return
    end

    local GameState = UGCGameSystem.GetGameState()

    -- 复制属性：UI 读它决定「离开」按钮是否可见（UI 重建也能读到正确状态）
    local PlayerState = UGCGameSystem.GetPlayerStateByPlayerController(PC)
    if PlayerState ~= nil and UGCObjectUtility.IsObjectValid(PlayerState) then
        PlayerState:SetRunningMachineState(bRunning)
    end

    local Pawn = self:GetOwnerPawn()
    local Training = UE.IsValid(Pawn) and Pawn.YXDumbbellTrainingComponent or nil
    if UE.IsValid(Training) then Training:UpdateWalkLimit(bRunning) end

    -- 原地跑表现：广播给所有客户端（主机本机由组件内部直接播），各端把该角色切到奔跑动画
    self:NotifyRunningAnim(PC, bRunning)
    -- 主机玩家（Listen Server）：本机直接广播委托，不走 RPC
    if UGCPlayerControllerSystem.IsLocalController(PC) then
        self:BroadcastToPlayerState(PC, "RunningMachineStateDelegate", bRunning)
        return
    end

    if GameState == nil or GameState.YX_RPCComponent == nil then
        return
    end
    GameState.YX_RPCComponent:SendToClient(PC, "S2C_RunningState", bRunning)
end

-- ⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐ 范围重叠（仅服务端） ⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐
--- 玩家碰到跑步机范围：按组件计数维护重叠，首次进入时补回永久速度并自动开始跑步
--- 执行端：仅服务端
---@param Machine BP_RunningMachine_Base 跑步机 Actor
---@param PlayerPawn UGCPlayerPawn 踏上的玩家 Pawn
-- 仅本模块使用。从服务端收到的重叠记录里选当前 Pawn 的训练点。
function YXRunningMachineComponent:FindStrengthMachine(Pawn)
    if not UGCGameSystem.IsServer() then return end
    for Machine, Entry in pairs(self.StrengthOverlaps or {}) do
        if Entry.Pawn == Pawn and UE.IsValid(Machine) then return Machine end
    end
end

-- 仅本模块使用。客户端只拿到能否开始以及是否正在训练。
function YXRunningMachineComponent:RefreshStrengthTrainingState()
    if not UGCGameSystem.IsServer() then return end
    local State = UGCGameSystem.GetPlayerStateByPlayerController(self:GetOwner())
    if not UE.IsValid(State) then return end

    local Pawn = self:GetOwnerPawn()
    if self.StrengthMachine then
        State.StrengthTrainingState = "active"
    elseif self:IsPawnUsable(Pawn) and self:FindStrengthMachine(Pawn) then
        State.StrengthTrainingState = "ready"
    else
        State.StrengthTrainingState = ""
    end
end

-- 仅本模块使用。分开统计力量训练点，避免进入速度跑步机的自动启动流程。
function YXRunningMachineComponent:UpdateStrengthOverlap(Machine, Pawn, Delta)
    if not UGCGameSystem.IsServer() then return end
    local Overlaps = self.StrengthOverlaps
    if not Overlaps then
        Overlaps = {}
        self.StrengthOverlaps = Overlaps
    end
    local Entry = Overlaps[Machine]
    if Delta > 0 then
        if not UE.IsValid(Machine) or self:GetOwnerPawn() ~= Pawn or not self:IsPawnUsable(Pawn) then return end
        if Entry and Entry.Pawn == Pawn then
            Entry.Count = Entry.Count + 1
            return
        end
        Overlaps[Machine] = {Pawn = Pawn, Count = 1}
    else
        if not Entry or Entry.Pawn ~= Pawn then return end
        Entry.Count = Entry.Count - 1
        if Entry.Count > 0 then return end
        Overlaps[Machine] = nil
        if self.StrengthMachine == Machine then
            self:StopStrengthTraining()
            return
        end
    end
    self:RefreshStrengthTrainingState()
end

function YXRunningMachineComponent:StartStrengthTraining()
    if not UGCGameSystem.IsServer() then return false end
    if self.StrengthMachine then return true end
    if self.ActiveMachine then return false end

    local Pawn = self:GetOwnerPawn()
    local Dumbbell = UE.IsValid(Pawn) and Pawn.YXDumbbellTrainingComponent or nil
    if UE.IsValid(Dumbbell) and Dumbbell:IsTraining() then return false end
    if not self:IsPawnUsable(Pawn) then return false end
    local Machine = self:FindStrengthMachine(Pawn)
    local State = UGCGameSystem.GetPlayerStateByPlayerPawn(Pawn)
    if not Machine or not UE.IsValid(State) or not State.bStrengthLoaded then return false end

    self.StrengthMachine = Machine
    self.StrengthTimer = UGCTimerUtility.CreateLuaTimer(StrengthStepSeconds, function()
        if not UE.IsValid(self) then return end
        local Entry = self.StrengthOverlaps and self.StrengthOverlaps[Machine]
        if self.StrengthMachine ~= Machine or not Entry or Entry.Pawn ~= Pawn
            or not UE.IsValid(Machine) or self:GetOwnerPawn() ~= Pawn or not self:IsPawnUsable(Pawn)
            or not UE.IsValid(State) or not State:AddStrength(StrengthStepAmount) then
            self:StopStrengthTraining()
            return
        end
        self:NotifyStep(StrengthStepAmount, true)
    end, true, nil, StrengthStepSeconds, false, false)
    if not self.StrengthTimer then
        self.StrengthMachine = nil
        return false
    end
    self:RefreshStrengthTrainingState()
    return true
end

function YXRunningMachineComponent:StopStrengthTraining()
    if not UGCGameSystem.IsServer() then return end
    if self.StrengthTimer then
        UGCTimerUtility.RemoveLuaTimer(self.StrengthTimer)
        self.StrengthTimer = nil
    end
    local bWasTraining = self.StrengthMachine ~= nil
    self.StrengthMachine = nil
    self:RefreshStrengthTrainingState()
    if bWasTraining then
        local State = UGCGameSystem.GetPlayerStateByPlayerController(self:GetOwner())
        if UE.IsValid(State) then State:SaveStrength() end
    end
end

function YXRunningMachineComponent:OnPawnEnter(Machine, PlayerPawn)
    if not UGCGameSystem.IsServer() then
        return
    end
    if Machine and Machine.RunningMachineID == StrengthTrainingMachineID then
        self:UpdateStrengthOverlap(Machine, PlayerPawn, 1)
        return
    end

    if Machine == nil or PlayerPawn == nil then
        return
    end

    -- 同一Pawn的多个组件（胶囊体、Mesh等）会各触发一次BeginOverlap：按组件计数，只在第一次进入时生效
    local Count = (self.OverlapCount[Machine] or 0) + 1
    self.OverlapCount[Machine] = Count
    if Count > 1 then
        return
    end

    -- 复活检测没等到新Pawn时的兜底：踩上跑步机时先按面板速度重推一次倍率
    self:ApplySpeedScale(PlayerPawn)

    -- 碰到即开始：校验通过后吸附到中心并开始跑步（不锁移动，玩家走出 Box 即停）
    self:TryStartRunning()
end

--- 玩家离开跑步机范围：只维护 overlap 计数，不作为停止条件
--- 移动已永久锁定，玩家正常走不出去；停止只由离开接口触发（C2S_StopRunning / GM / 死亡）
--- 执行端：仅服务端
---@param Machine BP_RunningMachine_Base 跑步机 Actor
---@param Pawn UGCPlayerPawn 离开的玩家 Pawn
function YXRunningMachineComponent:OnPawnLeave(Machine, Pawn)
    if not UGCGameSystem.IsServer() then
        return
    end
    if Machine and Machine.RunningMachineID == StrengthTrainingMachineID then
        self:UpdateStrengthOverlap(Machine, Pawn, -1)
        return
    end

    if Machine == nil or Pawn == nil then
        return
    end

    -- 吸附/移出传送引发的 overlap 抖动不算玩家离开（屏蔽期内的 EndOverlap 一律忽略）
    if self:IsSnapGuarded() then
        return
    end

    -- 计数必须始终维护，否则之后重新进入时计数错乱
    local Count = (self.OverlapCount[Machine] or 0) - 1
    if Count > 0 then
        self.OverlapCount[Machine] = Count
        return
    end
    self.OverlapCount[Machine] = nil
    if not next(self.OverlapCount) then self.bWaitingForTrainingArchive = false end
end

-- ⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐ 面板速度与倍率推导（仅服务端） ⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐⭐
-- 先按面板速度钳制基础倍率，再乘体型系数。存档和跑步机步频都沿用未负重的面板值。
function YXRunningMachineComponent:GetMovementScale(Speed)
    if not UGCGameSystem.IsServer() then return end
    return self:CalcSpeedScaleByPanelSpeed(Speed) * (self.TreasureSpeedMultiplier or 1)
end

function YXRunningMachineComponent:SetTreasureSpeedMultiplier(Multiplier)
    if not UGCGameSystem.IsServer() then return end
    self.TreasureSpeedMultiplier = Multiplier
    self:ApplySpeedScale()
end

--- 按当前面板速度重算倍率并 Set 到 Pawn 属性上（幂等，可重复调用）
--- 倍率是面板速度的推导结果：这里用 Set 而不是 Add，别处不要直接累加倍率属性
--- Pawn 不可用（死亡/失效）时返回 false，等复活后的新 Pawn 由 CheckNewPawn 重推
--- 执行端：仅服务端
---@param Pawn UGCPlayerPawn|nil 目标 Pawn，传 nil 时取当前 Pawn
---@return boolean 是否成功写到 Pawn 上
function YXRunningMachineComponent:ApplySpeedScale(Pawn)
    if not UGCGameSystem.IsServer() then
        return false
    end

    if Pawn == nil then
        Pawn = self:GetOwnerPawn()
    end
    if not self:IsPawnUsable(Pawn) then
        return false
    end

    local Speed = self:GetPanelSpeed()
    if Speed == nil then return false end
    local Scale = self:GetMovementScale(Speed)
    UGCAttributeSystem.SetGameAttributeValue(Pawn, self.CoreSpeedAttrName, Scale)
    return true
end

--- 在当前面板速度上增减（GM 负数减量 / 后续外部来源接入时用），并立即重算倍率
--- 结果不会低于 0（减过头就停在 0，倍率由钳制区间兜底）
--- 执行端：仅服务端
---@param Delta string|number 面板速度增量（正加负减）
function YXRunningMachineComponent:AddPanelSpeed(Delta)
    if not UGCGameSystem.IsServer() then return false end
    return self:ChangePanelSpeed(Delta, true)
end

-- 即使 Pawn 正在复活也要记录面板值。拒绝异常输入时不广播虚假收益。
function YXRunningMachineComponent:ChangePanelSpeed(Value, bAdd, Pawn)
    if not UGCGameSystem.IsServer() then return false end
    local State = UGCGameSystem.GetPlayerStateByPlayerController(self:GetOwner())
    local Speed = UE.IsValid(State) and State:ChangePanelSpeed(Value, bAdd)
    if not Speed then
        ugcprint("[OLA] type=error module=PanelSpeed side=server event=change reason=update_failed")
        return false
    end
    self:ApplySpeedScale(Pawn)
    return true, Speed
end

---@param Value string|number 非负面板速度绝对值
function YXRunningMachineComponent:SetPanelSpeed(Value)
    if not UGCGameSystem.IsServer() then return false end
    local bChanged, Speed = self:ChangePanelSpeed(Value, false)
    if not bChanged then return false end
    ugcprint(string.format("[OLA] type=event module=PanelSpeed side=server event=set speed=%s scale=%.4f",
        Speed, self:GetMovementScale(Speed)))
    return true
end

--- 玩家死亡时由 UGCPlayerPawn 调用：停止跑步，随后轮询等待复活后的新 Pawn 以补回永久速度
--- 执行端：仅服务端
---@param DeadPawn UGCPlayerPawn 死亡的 Pawn
function YXRunningMachineComponent:OnOwnerPawnDead(DeadPawn)
    if not UGCGameSystem.IsServer() then
        return
    end

    self.DeadPawn = DeadPawn
    self.TreasureSpeedMultiplier = nil
    self.StrengthOverlaps = nil
    self:StopStrengthTraining()
    self:StopRunning("pawn_dead")
    self:StartNewPawnCheck()
end

-- 复活可能复用原 Pawn。用 PlayerState 已加载的存档速度及本局最新增量恢复倍率。
function YXRunningMachineComponent:OnOwnerPawnRespawn()
    if not UGCGameSystem.IsServer() then return end
    self:StopNewPawnCheck()
    self.DeadPawn = nil
    self:ApplySpeedScale()
    -- 角色初始化可能比复活消息晚，下一次常驻轮询再应用一次，未读完档时继续等待。
    self.SpeedWatchPawn = nil
    self.bAppliedArchiveSpeed = false
end

--- 取本组件所属玩家的当前 Pawn
--- 执行端：双端可用
---@return UGCPlayerPawn|nil 取不到返回 nil
function YXRunningMachineComponent:GetOwnerPawn()
    local Owner = self:GetOwner()
    if Owner == nil then
        return nil
    end
    return UGCGameSystem.GetPlayerPawnByPlayerController(Owner)
end

--- 启动「等待复活后新 Pawn」的轮询
--- 面板速度不挂 Pawn、不会随死亡丢失，但倍率属性挂 Pawn：新 Pawn 出现后要按面板速度重推一次
--- 执行端：仅服务端
function YXRunningMachineComponent:StartNewPawnCheck()
    if self.NewPawnCheckTimer ~= nil then
        return
    end

    self.NewPawnCheckTimer = UGCTimerUtility.CreateLuaTimer(self.NewPawnCheckInterval, function()
        self:CheckNewPawn()
    end, true)
end

--- 停止「等待复活后新 Pawn」的轮询
--- 执行端：仅服务端
function YXRunningMachineComponent:StopNewPawnCheck()
    if self.NewPawnCheckTimer ~= nil then
        UGCTimerUtility.RemoveLuaTimer(self.NewPawnCheckTimer)
        self.NewPawnCheckTimer = nil
    end
end

--- 轮询一次：新 Pawn 可用且不是刚死的那个时，按面板速度重推倍率
--- 执行端：仅服务端
function YXRunningMachineComponent:CheckNewPawn()
    if not UGCGameSystem.IsServer() then return end
    local NewPawn = self:GetOwnerPawn()
    -- 还没有可用的（存活的）新Pawn：继续等
    if not self:IsPawnUsable(NewPawn) or NewPawn == self.DeadPawn then
        return
    end

    self.DeadPawn = nil
    self:RefreshPawnSpeed()
    self:StopNewPawnCheck()
end

--- Pawn 是否可以承接属性加成：存在、有效且未死亡
--- 执行端：双端可用
---@param Pawn UGCPlayerPawn 待判定的 Pawn
---@return boolean 可用为 true
function YXRunningMachineComponent:IsPawnUsable(Pawn)
    if Pawn == nil or not UGCObjectUtility.IsObjectValid(Pawn) then
        return false
    end

    if self.DeadTag == nil then
        self.DeadTag = UGCGameplayTagSystem.RequestGameplayTag("PawnState.Dead")
    end
    if self.DeadTag ~= nil and UGCGameplayTagSystem.IsValidTag(self.DeadTag) then
        return not UGCPersistEffectSystem.HasDynamicState(Pawn, self.DeadTag)
    end
    return true
end

return YXRunningMachineComponent
