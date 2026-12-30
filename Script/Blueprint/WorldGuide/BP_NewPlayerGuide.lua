---@type BP_NewPlayerGuide_C
local BP_NewPlayerGuide = {}
local Delegate = require("common.Delegate")
local Guide = UGCGameSystem.UGCRequire("Script.Common.WorldGuide.NewPlayerGuide")
local Markers = UGCGameSystem.UGCRequire("Script.Common.WorldGuide.WorldGuideMarkers")
local Monitor = UGCGameSystem.UGCRequire("Script.Common.WorldGuide.WorldGuideMonitor")
local ArchiveKey = "NewPlayerGuideVersion"

-- 仅用关卡对象路径匹配不同 Lua 包装的同一场景实例。
function BP_NewPlayerGuide.Same(a,b)
    return UE.IsValid(a) and UE.IsValid(b) and (a == b
        or UGCObjectUtility.GetObjectPathName(a) == UGCObjectUtility.GetObjectPathName(b))
end

function BP_NewPlayerGuide.PointInBox(point,box)
    if not point or not UE.IsValid(box) then return false end
    local ok,inside = pcall(function()
        local transform = UGCActorComponentUtility.GetSceneComponentWorldTransform(box)
        local extent = box:GetUnscaledBoxExtent()
        if not transform or not extent then return false end
        local p = KismetMathLibrary.InverseTransformLocation(transform,Vector.New(point.X,point.Y,point.Z))
        return math.abs(p.X)<=extent.X and math.abs(p.Y)<=extent.Y and math.abs(p.Z)<=extent.Z
    end)
    return ok and inside == true
end

function BP_NewPlayerGuide.PointInBounds(point,actor)
    local ok,center,extent = pcall(UGCActorComponentUtility.GetActorBounds,actor,true)
    if not ok or not center or not extent then return false end
    return math.abs(point.X-center.X)<=extent.X and math.abs(point.Y-center.Y)<=extent.Y
        and math.abs(point.Z-center.Z)<=extent.Z
end

function BP_NewPlayerGuide:ReceiveBeginPlay()
    BP_NewPlayerGuide.SuperClass.ReceiveBeginPlay(self)
    if not self.bTutorialEnabled then return end
    local game = UGCGameSystem.GetGameState()
    if not UE.IsValid(game) or UE.IsValid(game.NewPlayerGuide) then return end
    if not UE.IsValid(self.TargetTerrain) or not UE.IsValid(self.TargetArea)
        or not UE.IsValid(self.TreasureRoute) or not UE.IsValid(self.ReturnRoute)
        or self.TreasureRoute == self.ReturnRoute then
        ugcprint("[NewPlayerGuide] invalid_scene_references")
        return
    end
    game.NewPlayerGuide = self
    if not UGCGameSystem.IsServer() then
        local ctrl = UGCGameSystem.GetLocalPlayerController()
        local state = UE.IsValid(ctrl) and ctrl.NewPlayerGuideState
        -- 出生点可能就在起点盒里，先发起异步请求，再补查触发。
        if not game.WorldGuideDisplayLoad and (type(state) ~= "table" or state.step ~= 3) then
            game.WorldGuideDisplayLoad = Markers.PreloadDisplay(game,Monitor.StartPreload(self))
        end
        Guide.Apply(ctrl)
        return
    end
    self.Players,self.Spawns = {},{}
    local points = self.TargetArea.OriginalTreasureSpawns
    for i=1,points and points:Num() or 0 do
        local spawn = points:Get(i)
        if UE.IsValid(spawn) and (not UE.IsValid(self.TreasureSpawn)
            or BP_NewPlayerGuide.Same(spawn,self.TreasureSpawn)) then
            self.Spawns[#self.Spawns+1] = spawn
        end
    end
    if #self.Spawns == 0 then
        ugcprint("[NewPlayerGuide] spawn_not_in_target_area")
        game.NewPlayerGuide = nil
        return
    end
    -- 兼容管理器晚于玩家初始化。后续玩家由 PlayerState 的进场和存档就绪事件接入。
    for _,ctrl in pairs(UGCGameSystem.GetAllPlayerController(false) or {}) do
        if UE.IsValid(ctrl) then Guide.Register(UGCGameSystem.GetPlayerStateByPlayerController(ctrl),false,ctrl) end
    end
end

function BP_NewPlayerGuide:Listen(bEnable)
    if not UGCGameSystem.IsServer() then return end
    local game = UGCGameSystem.GetGameState()
    if bEnable and not self.Events and UE.IsValid(game) then
        self.Events = Delegate.New()
        self.Events:Add(self.OnGuideEvent,self)
        game.NewPlayerGuideEvents = self.Events
        self.TombExited = game:GetTombExited()
        if self.TombExited then self.TombExited:Add(self.OnTombExited,self) end
        self.Entered = game:GetVoxelPawnEnteredTrigger()
        self.Entered:Add(self.OnTerrainEntered,self)
        local events = self.Events
        UGCGenericMessageSystem.ListenGlobalMessage(self,UGCGenericMessageSystem.Messages.UGC.PlayerPawn.PawnRespawn,
            self,function(first,key)
                -- 全局消息的业务参数只有 PlayerKey，部分回调包装会在前面传入监听对象。
                if UE.IsValid(self) and self.Events == events then self:OnPawnRespawn(tonumber(key or first)) end
            end)
    elseif not bEnable and self.Events then
        UGCGenericMessageSystem.UnListenMessage(self,UGCGenericMessageSystem.Messages.UGC.PlayerPawn.PawnRespawn)
        for _,s in pairs(self.Players) do self:ClearRespawnRetry(s) end
        if self.TombExited then self.TombExited:Remove(self.OnTombExited,self) end
        self.TombExited = nil
        self.Entered:Remove(self.OnTerrainEntered,self)
        self.Events:Remove(self.OnGuideEvent,self)
        if UE.IsValid(game) and game.NewPlayerGuideEvents == self.Events then game.NewPlayerGuideEvents = nil end
        self.Entered,self.Events = nil,nil
    end
end

-- 仅本模块使用。先撤销本轮凭据，已排队的旧回调也不会再次执行。
function BP_NewPlayerGuide:ClearRespawnRetry(s)
    if not UGCGameSystem.IsServer() then return end
    local pending = s.respawn
    s.respawn = nil
    if pending and pending.timer then UGCGameSystem.ClearTimer(self,pending.timer) end
end

-- 重生消息可能早于控制器接管 Pawn。确认归属后重算目标，同步复活序号和对应 Pawn。
function BP_NewPlayerGuide:OnPawnRespawn(key)
    if not UGCGameSystem.IsServer() then return end
    local s = self.Players and self.Players[key]
    if not s or s.step == 3 then return end
    self:ClearRespawnRetry(s)
    local game,ctrl,ps = UGCGameSystem.GetGameState(),s.ctrl,s.ps
    local pending = {remaining=10}
    s.respawn = pending
    local function resolve()
        if not UE.IsValid(self) or s.respawn ~= pending then return end
        s.respawn = nil
        pending.timer,pending.delegate = nil,nil
        if not UE.IsValid(game) or UGCGameSystem.GetGameState() ~= game or game.NewPlayerGuide ~= self
            or not self.Players or self.Players[key] ~= s or s.key ~= key or s.ctrl ~= ctrl or s.ps ~= ps
            or not UE.IsValid(ctrl) or not UE.IsValid(ps) then return end
        local currentCtrl = UGCGameSystem.GetPlayerControllerByPlayerKey(key)
        local currentPS = UGCGameSystem.GetPlayerStateByPlayerController(ctrl)
        local currentKey = tonumber(UGCGameSystem.GetPlayerKeyByPlayerState(ps)) or 0
        -- 已确认不是原玩家才放弃。归属查询暂不可用时继续使用同一重试预算。
        if (UE.IsValid(currentCtrl) and currentCtrl ~= ctrl) or (UE.IsValid(currentPS) and currentPS ~= ps)
            or (currentKey > 0 and currentKey ~= key) then return end
        if currentCtrl == ctrl and currentPS == ps and currentKey == key then
            -- 接管期间可能短暂读到旧 Pawn。仅对归属匹配的当前角色检查存活并刷新。
            local pawn = UGCGameSystem.GetPlayerPawnByPlayerController(ctrl)
            if UE.IsValid(pawn) and UGCGameSystem.GetPlayerControllerByPlayerPawn(pawn) == ctrl
                and tonumber(UGCGameSystem.GetPlayerKeyByPlayerPawn(pawn)) == key
                and not ctrl:IsGameplayPawnDead(pawn) then
                s.respawnRevision = (s.respawnRevision or 0)+1
                s.respawnPawn = pawn
                self:RefreshPlayer(s)
                return
            end
        end
        if pending.remaining <= 0 then return end
        pending.remaining = pending.remaining-1
        pending.timer,pending.delegate = UGCGameSystem.SetTimer(self,resolve,0.1,false)
        if pending.timer then s.respawn = pending end
    end
    resolve()
end

function BP_NewPlayerGuide:ReceiveEndPlay(reason)
    local game = UGCGameSystem.GetGameState()
    if UGCGameSystem.IsServer() then
        self:Listen(false)
        self.Players,self.Spawns = nil,nil
    elseif UE.IsValid(game) and game.NewPlayerGuide == self then
        local ctrl = UGCGameSystem.GetLocalPlayerController()
        if UE.IsValid(ctrl) then Guide.ClearRetry(ctrl) end
        if UE.IsValid(self.TreasureRoute) then self.TreasureRoute:StopWorldGuide() end
        if UE.IsValid(self.ReturnRoute) then self.ReturnRoute:StopWorldGuide() end
    end
    if UE.IsValid(game) and game.NewPlayerGuide == self then game.NewPlayerGuide = nil end
    BP_NewPlayerGuide.SuperClass.ReceiveEndPlay(self,reason)
end

function BP_NewPlayerGuide:ForgetPlayer(ps)
    if not UGCGameSystem.IsServer() then return end
    local key = ps.TutorialPlayerKey
    local s = key and self.Players[key]
    if not s or s.ps ~= ps then return end
    self:ClearRespawnRetry(s)
    self.Players[key],ps.TutorialPlayerKey = nil,nil
    if not next(self.Players) then self:Listen(false) end
end

function BP_NewPlayerGuide:RegisterPlayer(ps,bArchiveTimeout)
    if not UGCGameSystem.IsServer() then return end
    if not UE.IsValid(ps) or not ps.GetDataByKey then return end
    local key = tonumber(UGCGameSystem.GetPlayerKeyByPlayerState(ps))
    if not key or key <= 0 then return end
    local ctrl = UGCGameSystem.GetPlayerControllerByPlayerKey(key)
    if not UE.IsValid(ctrl) then return end
    local s = self.Players[key]
    if not s and (ps.bTutorialComplete or (type(ctrl.NewPlayerGuideState) == "table" and ctrl.NewPlayerGuideState.step == 3)) then
        ctrl.NewPlayerGuideState = {step=3}
        return
    end
    if s and (s.ps ~= ps or s.ctrl ~= ctrl) then self:ClearRespawnRetry(s) end
    if not s or s.ps ~= ps then
        s = {key=key,ps=ps,ctrl=ctrl,step=0}
        self.Players[key],ps.TutorialPlayerKey = s,key
    end
    s.ctrl = ctrl
    -- 两份记录到达顺序不固定。等待时保留进盒、拾取和已发生的存档超时。
    self:Listen(true)
    if bArchiveTimeout then s.bArchiveTimeout = true end
    if ctrl.WorldGuidePrivateCompleted == nil then
        s.bReady = false
        return
    end
    if not s.bReady and self.bSaveCompletion and not self.bIgnoreCompletion
        and not ps.bArchiveInited and not s.bArchiveTimeout then return end
    local version = math.max(1,self.TutorialVersion)
    if not s.bReady and self.bSaveCompletion and not self.bIgnoreCompletion and ps.bArchiveInited then
        if (tonumber(ps:GetDataByKey(ArchiveKey,0)) or 0) >= version then
            ctrl.NewPlayerGuideState = {step=3}
            self:ForgetPlayer(ps)
            return
        end
    end
    s.bReady = true
    local pawn = UGCGameSystem.GetPlayerPawnByPlayerController(ctrl)
    if s.step == 0 and UE.IsValid(pawn) and self.ReturnRoute:IsWorldGuideCompleted(pawn) then
        ctrl.NewPlayerGuideState = {step=3}
        self:ForgetPlayer(ps)
        return
    end
    self:RefreshPlayer(s)
end

-- 阶段、目标或复活信息变化时才重发快照。复活序号也覆盖 Pawn 复用且目标未变的情况。
function BP_NewPlayerGuide:Publish(s,goal)
    if not UGCGameSystem.IsServer() then return end
    local old = s.ctrl.NewPlayerGuideState
    local pawn = UE.IsValid(s.respawnPawn) and s.respawnPawn or nil
    local x,y,z
    if goal then x,y,z = goal.X,goal.Y,goal.Z end
    if type(old) == "table" and old.step == s.step and old.x == x and old.y == y
        and old.z == z and old.respawnRevision == s.respawnRevision
        and old.pawn == pawn then return end
    s.ctrl.NewPlayerGuideState = {step=s.step,x=x,y=y,z=z,respawnRevision=s.respawnRevision,pawn=pawn}
    if self.bLogTutorial then
        ugcprint(string.format("[NewPlayerGuide] player=%s step=%d target=%s",
            tostring(s.key),s.step,goal and string.format("%.0f,%.0f,%.0f",x,y,z) or "none"))
    end
end

function BP_NewPlayerGuide:MatchesSpawn(spawn)
    if not UGCGameSystem.IsServer() then return false end
    for _,point in ipairs(self.Spawns) do
        if BP_NewPlayerGuide.Same(point,spawn) then return true end
    end
    return false
end

function BP_NewPlayerGuide:FindTreasure(pawn,excluded)
    if not UGCGameSystem.IsServer() then return end
    local origin = pawn:K2_GetActorLocation()
    local best,dist
    for _,spawn in ipairs(self.Spawns) do
        if UE.IsValid(spawn) then
            for _,originalTreasure in ipairs(spawn.SpawnedOriginalTreasures or {}) do
                if originalTreasure ~= excluded and UE.IsValid(originalTreasure) and originalTreasure:IsFree() and not originalTreasure:IsOccupied() then
                    local p = originalTreasure:K2_GetActorLocation()
                    local d = (p.X-origin.X)^2+(p.Y-origin.Y)^2+(p.Z-origin.Z)^2
                    if not dist or d<dist then best,dist = p,d end
                end
            end
        end
    end
    return best
end

-- 返程路线终点节点放在目标墓门处，同时作为引导目标和是否对应门的匹配依据。
function BP_NewPlayerGuide:ReturnPoint()
    if not UGCGameSystem.IsServer() then return end
    if not self.ReturnRoute.GoalNode then return end
    return self.ReturnRoute:WorldGuideNode(self.ReturnRoute.GoalNode)
end

-- 门有 InnerBox/OuterBox 时按盒范围匹配，否则退回整体包围盒。
function BP_NewPlayerGuide:MatchesTombDoor(door)
    if not UGCGameSystem.IsServer() or not UE.IsValid(door) then return false end
    local point = self:ReturnPoint()
    if not point then return false end
    local inner,outer = door.InnerBox,door.OuterBox
    if UE.IsValid(inner) or UE.IsValid(outer) then
        return BP_NewPlayerGuide.PointInBox(point,inner) or BP_NewPlayerGuide.PointInBox(point,outer)
    end
    return BP_NewPlayerGuide.PointInBounds(point,door)
end

-- 0 出生入口，1 寻宝，2 持宝返回，3 完成。掉落保留返程轮次，重拾时继续。
function BP_NewPlayerGuide:RefreshPlayer(s,excluded)
    if not UGCGameSystem.IsServer() then return end
    if not s.bReady or not UE.IsValid(s.ctrl) then return end
    local pawn = UGCGameSystem.GetPlayerPawnByPlayerController(s.ctrl)
    local bHeld = UE.IsValid(s.originalTreasure) and s.originalTreasure:IsHeldByKey(s.key) and s.originalTreasure:IsHeld()
    if not bHeld then s.originalTreasure = nil end
    if not UE.IsValid(pawn) then self:Publish(s) return end
    if s.step == 0 and (s.bEntered or bHeld) then
        s.step = self.TreasureRoute:IsWorldGuideCompleted(pawn) and 2 or 1
    end
    if s.step == 1 then
        s.findRun = s.findRun or self.TreasureRoute:GetWorldGuideRunId(pawn)
        if bHeld then
            if not s.findRun or not self.TreasureRoute:CompleteWorldGuide(pawn,s.findRun) then return end
            s.step = 2
        end
    end
    local goal
    if s.step == 1 then
        goal = self:FindTreasure(pawn,excluded)
    elseif s.step == 2 and bHeld then
        s.backRun = s.backRun or self.ReturnRoute:GetWorldGuideRunId(pawn)
        goal = self:ReturnPoint()
    end
    self:Publish(s,goal)
end

function BP_NewPlayerGuide:OnTerrainEntered(key,pawn,terrain)
    if not UGCGameSystem.IsServer() then return end
    local s = self.Players[key]
    if not s or s.bEntered or not BP_NewPlayerGuide.Same(terrain,self.TargetTerrain) then return end
    if not UE.IsValid(s.ctrl) or UGCGameSystem.GetPlayerPawnByPlayerController(s.ctrl) ~= pawn then return end
    s.bEntered = true
    self:RefreshPlayer(s)
end

-- 持宝从返程路线目标节点对应的墓门离开时完成引导并写入存档。
function BP_NewPlayerGuide:Finish(s,door)
    if not UGCGameSystem.IsServer() then return end
    if not s or s.step ~= 2 or not s.backRun or not UE.IsValid(s.ctrl) or not UE.IsValid(s.ps)
        or not self:MatchesTombDoor(door)
        or not UE.IsValid(s.originalTreasure) or not s.originalTreasure:IsHeldByKey(s.key) or not s.originalTreasure:IsHeld() then return end
    local pawn = UGCGameSystem.GetPlayerPawnByPlayerController(s.ctrl)
    if not self.ReturnRoute:CompleteWorldGuide(pawn,s.backRun) then return end
    s.step = 3
    self:Publish(s)
    local ps = s.ps
    ps.bTutorialComplete = true
    if self.bSaveCompletion and not self.bIgnoreCompletion and ps.bArchiveInited then
        local version = math.max(1,self.TutorialVersion)
        if not ps:SaveDataByKey(ArchiveKey,version) then
            ps:AddArchiveFlushHandler(function(owner) owner:SaveDataByKey(ArchiveKey,version) end,ps)
        end
    end
    self:ForgetPlayer(ps)
end

function BP_NewPlayerGuide:OnTombExited(key,pawn,door)
    if not UGCGameSystem.IsServer() then return end
    key = tonumber(key)
    local s = key and self.Players[key]
    if not s or s.step ~= 2 or not UE.IsValid(s.ctrl) then return end
    if not UE.IsValid(pawn) or UGCGameSystem.GetPlayerPawnByPlayerController(s.ctrl) ~= pawn then return end
    self:Finish(s,door)
end

function BP_NewPlayerGuide:OnGuideEvent(kind,actor,key)
    if not UGCGameSystem.IsServer() then return end
    if kind ~= "originalTreasure" and kind ~= "lost" then return end
    local s = type(key) == "number" and self.Players[key]
    -- EndPlay 时宝物可能已失效，销毁通知单独传入生成点。
    local spawn = kind == "lost" and key or (UE.IsValid(actor) and actor.OriginalTreasureSpawnArea)
    if not self:MatchesSpawn(spawn) then return end
    if kind == "originalTreasure" and s and actor:IsHeldByKey(key) then s.originalTreasure = actor end
    -- 同一个生成点可能有多名新手在找。被拿走或刷新时同步撤下旧目标。
    for _,other in pairs(self.Players) do
        if other.step == 1 or other.originalTreasure == actor or other == s then
            if kind == "lost" and other.originalTreasure == actor then other.originalTreasure = nil end
            self:RefreshPlayer(other,kind == "lost" and actor or nil)
        end
    end
end

return BP_NewPlayerGuide
