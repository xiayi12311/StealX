---@type YXTrapComponent_C
local YXTrapComponent = {}

local Query = UGCGameSystem.UGCRequire("Script.Common.Voxel.SdfTerrainQuery")
-- 返程绳逻辑关闭，保留旧代码。
-- local Rope = UGCGameSystem.UGCRequire("Script.Common.Rope.SdfRope")
local ItemID, Capacity = 8310004, 3
local TrapPath = "Asset/Blueprint/YXBlueprint/Trap/BP_Trap.BP_Trap_C"
local TerrainPath = "Asset/Blueprint/Voxel/BP_SdfTerrain.BP_SdfTerrain_C"
local Directions = {{1,0},{-1,0},{0,1},{0,-1},{0.707,0.707},{-0.707,0.707},{0.707,-0.707},{-0.707,-0.707}}

-- 仅供本组件使用。实例持有引用，避免每次按键都加载。
function YXTrapComponent:Config()
    if not UE.IsValid(self.TrapClass) then
        self.TrapClass = UE.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(TrapPath))
    end
    if UE.IsValid(self.TrapClass) then return UGCObjectUtility.GetClassDefaultObject(self.TrapClass) end
end

-- 仅供本组件使用。进盒先于建绳，建绳失败、松手或清场都不能解锁部署。
function YXTrapComponent:BindAreaEvents()
    if not UGCGameSystem.IsServer() then return end
    if self.Entered or self.bClosing then return end
    local game = UGCGameSystem.GetGameState()
    if not UE.IsValid(game) then return end
    self.Entered = game:GetVoxelPawnEnteredTrigger()
    -- self.RopeEvents = Rope.GetEvents()
    self.Entered:Add(self.OnTerrainEntered,self)
    -- self.RopeEvents:Add(self.OnRopeEvent,self)
    UGCGenericMessageSystem.ListenGlobalMessage(self,UGCGenericMessageSystem.Messages.UGC.PlayerPawn.PawnRespawn,
        self,function(first,key)
            if UE.IsValid(self) and not self.bClosing then self:OnSurfaceRestored(tonumber(key or first)) end
        end)
end

function YXTrapComponent:ReceiveBeginPlay()
    YXTrapComponent.SuperClass.ReceiveBeginPlay(self)
    if UGCGameSystem.IsServer() then self:BindAreaEvents() end
end

-- 仅供本组件使用。跨过触发盒时取消尚未落地的放置动作。
function YXTrapComponent:OnTerrainEntered(key,pawn)
    if not UGCGameSystem.IsServer() then return end
    if not UE.IsValid(pawn) or UGCGameSystem.GetPlayerPawnByPlayerController(self:GetOwner())~=pawn then return end
    self.bUnderground = true
    if self.Pending and not self.Pending.recover then
        self.Pending = nil
        if self.ActionTimer then UGCTimerUtility.RemoveLuaTimer(self.ActionTimer) self.ActionTimer=nil end
    end
end

-- 仅供本组件使用。按控制器身份过滤全局返程与复活消息。
function YXTrapComponent:OnSurfaceRestored(key)
    if not UGCGameSystem.IsServer() then return end
    local pc = self:GetOwner()
    if key and UE.IsValid(pc) and key==tonumber(UGCGameSystem.GetPlayerKeyByPlayerController(pc)) then
        self.bUnderground = false
    end
end

-- 仅供本组件使用。
function YXTrapComponent:OnRopeEvent(kind,actor,key)
    if not UGCGameSystem.IsServer() then return end
    if kind=="returned" then self:OnSurfaceRestored(key) end
end

function YXTrapComponent:EnsureInventory()
    if not UGCGameSystem.IsServer() then return end
    local pc = self:GetOwner()
    if self.bClosing or not UE.IsValid(pc) or not UGCBackpackSystemV2.CheckInitPersistCompleted(pc) then return end
    self:BindAreaEvents()
    local count = UGCBackpackSystemV2.GetItemCountV2(pc, ItemID)
    if not count then return end
    local missing = Capacity - count - (self.PendingRefunds or 0)
    for trap in pairs(self.Placed or {}) do
        if UE.IsValid(trap) then missing = missing - 1 else self.Placed[trap] = nil end
    end
    if missing <= 0 then return end
    local added = UGCBackpackSystemV2.AddItemV2(pc, ItemID, missing, 0)
    if added ~= missing and not self.RetryGrant then
        self.RetryGrant = UGCTimerUtility.CreateLuaTimer(2, function()
            if not UE.IsValid(self) then return end
            self.RetryGrant = nil
            self:EnsureInventory()
        end, false)
    end
end

function YXTrapComponent:ReturnTrap(trap)
    if not UGCGameSystem.IsServer() then return end
    if not self.Placed or not self.Placed[trap] then return end
    self.Placed[trap] = nil
    -- 目标提前死亡或换 Pawn 时陷阱会提前销毁，仍需保留原来的返还时间。
    local remaining = trap.RefundAt and trap.RefundAt - UGCGameSystem.GetGameState():GetServerWorldTimeSeconds()
    if remaining and remaining > 0 then
        self.PendingRefunds = (self.PendingRefunds or 0) + 1
        UGCTimerUtility.CreateLuaTimer(remaining,function()
            if not UE.IsValid(self) or self.bClosing then return end
            self.PendingRefunds = self.PendingRefunds - 1
            self:EnsureInventory()
        end,false)
        return
    end
    self:EnsureInventory()
end

-- 仅供本组件使用。
function YXTrapComponent.DistanceSquared(a, b)
    return (a.X-b.X)^2 + (a.Y-b.Y)^2 + (a.Z-b.Z)^2
end

function YXTrapComponent:NearestTrap()
    local pc = self:GetOwner()
    local pawn = UGCGameSystem.GetPlayerPawnByPlayerController(pc)
    if not UE.IsValid(pawn) then return end
    local pos = pawn:K2_GetActorLocation()
    local best, nearest
    for trap in pairs(self.Placed or {}) do
        if UE.IsValid(trap) and trap:IsAvailable() then
            local d = YXTrapComponent.DistanceSquared(pos, trap:K2_GetActorLocation())
            if d <= trap.RecoverDistance^2 and (not best or d < best) then
                best, nearest = d, trap
            end
        end
    end
    return nearest
end

-- 每次返程搜索只收集一次，按双方胶囊表面之间的距离过滤落点。
function YXTrapComponent:MakeLandingFilter(clearanceCm)
    if not UGCGameSystem.IsServer() then return end
    local clearance = math.max(0,clearanceCm or 10)
    local zones = {}
    for _,pc in pairs(UGCGameSystem.GetAllPlayerController(false) or {}) do
        local component = UE.IsValid(pc) and pc.YXTrapComponent
        if UE.IsValid(component) then
            for trap in pairs(component.Placed or {}) do
                if UE.IsValid(trap) and trap:IsAvailable() and UE.IsValid(trap.TriggerCapsule) then
                    local capsule = trap.TriggerCapsule
                    local radius = capsule:GetScaledCapsuleRadius()
                    zones[#zones+1] = {center=capsule:K2_GetComponentLocation(),radius=radius,
                        shaft=capsule:GetScaledCapsuleHalfHeight()-radius}
                end
            end
        end
    end
    if #zones==0 then return end
    return function(point,radius,half)
        for _,zone in ipairs(zones) do
            local center = zone.center
            local dz = math.max(0,math.abs(point.Z-center.Z)-zone.shaft-(half-radius))
            if (point.X-center.X)^2+(point.Y-center.Y)^2+dz^2 <= (radius+zone.radius+clearance)^2 then
                return false
            end
        end
        return true
    end
end

-- 仅供本组件使用。射线命中的 Actor 有时是弱引用。
function YXTrapComponent.HitActor(hit)
    local actor = hit.Actor
    if actor then
        local bOk, value = pcall(UGCObjectUtility.GetObjectFromWeakObjectPtr, actor)
        if bOk then actor = value end
    end
    if not UE.IsValid(actor) and hit.Component then
        local bOk, part = pcall(UGCObjectUtility.GetObjectFromWeakObjectPtr, hit.Component)
        if not bOk then part = hit.Component end
        if UE.IsValid(part) then actor = UGCObjectUtility.GetObjectOuter(part) end
    end
    return actor
end

-- 部署、触发和承托复查共用同一套查询过滤，忽略角色可穿过的特殊阻挡层。
function YXTrapComponent:TraceIgnore(...)
    if not UGCGameSystem.IsServer() then return end
    local ignore = {...}
    local game = UGCGameSystem.GetGameState()
    local volume = UE.IsValid(game) and game:GetSpecialBlockingVolume()
    if UE.IsValid(volume) then ignore[#ignore+1] = volume end
    return ignore
end

-- 玩家和手持物不能充当承托面，也不应阻止在其他玩家脚下布置。
function YXTrapComponent:GroundIgnore(...)
    if not UGCGameSystem.IsServer() then return end
    local ignore = self:TraceIgnore(...)
    for _,pawn in pairs(UGCGameSystem.GetAllPlayerPawn() or {}) do
        if UE.IsValid(pawn) then
            ignore[#ignore+1] = pawn
            local pc = UGCGameSystem.GetPlayerControllerByPlayerPawn(pawn)
            local bag = UE.IsValid(pc) and pc.YXOriginalTreasureComponent
            local held = UE.IsValid(bag) and bag:FindMyHeldOriginalTreasure()
            if UE.IsValid(held) then ignore[#ignore+1] = held end
        end
    end
    return ignore
end

-- 仅供本组件使用。第二个返回值为真代表规则禁止，不允许再搜索附近位置。
function YXTrapComponent.FloorAt(pawn, x, y, top, bottom, ignore)
    if not UGCGameSystem.IsServer() then return end
    local hit = UGCObjectUtility.NewStruct("HitResult")
    local start, finish = Vector.New(x,y,top), Vector.New(x,y,bottom)
    if not UGCSceneQueryUtility.QueryByLineWithChannel(hit, pawn, start, finish, ignore, ECollisionChannel.ECC_Pawn)
        or not hit.bBlockingHit or hit.bStartPenetrating then return end
    local surface = YXTrapComponent.HitActor(hit)
    if not UE.IsValid(surface) then return end
    local p = hit.ImpactPoint
    if pawn:HasLobbyProtection(p) then
        return nil, true
    end
    local normal = hit.ImpactNormal
    if normal.Z < 0.72 or UGCObjectUtility.IsA(surface,UGCObjectUtility.FindClass("Pawn")) then return end
    return Vector.New(p.X,p.Y,p.Z), false, Vector.New(normal.X,normal.Y,normal.Z)
end

-- 仅供陷阱使用。部署及触发时按当前胶囊体重新校正，路径和终点都要可通过。
function YXTrapComponent:Destination(pawn, ground, ignore)
    if not UGCGameSystem.IsServer() then return end
    local capsule = pawn.CapsuleComponent
    if not UE.IsValid(capsule) then return end
    local radius, half = capsule:GetScaledCapsuleRadius(), capsule:GetScaledCapsuleHalfHeight()
    local target = Vector.New(ground.X,ground.Y,ground.Z+half+3)
    local start = pawn:K2_GetActorLocation()
    local hit = UGCObjectUtility.NewStruct("HitResult")
    if UGCSceneQueryUtility.QueryByLineWithChannel(hit,pawn,start,target,ignore,ECollisionChannel.ECC_Pawn) then return end
    local bBlocked = UGCSceneQueryUtility.QueryByCapsuleSingle(pawn,Vector.New(target.X,target.Y,target.Z+1),
        target,ESceneQueryType.PlayerPawn,radius,half,ignore,true)
    if not bBlocked then return target end
end

-- 仅供本组件使用。先取手正下方，几何不合适再沿手到脚的方向和附近一圈检查。
function YXTrapComponent:Placement(pawn, action, config)
    if not UGCGameSystem.IsServer() then return end
    local origin = pawn:K2_GetActorLocation()
    local feetZ = origin.Z - pawn.CapsuleComponent:GetScaledCapsuleHalfHeight()
    local forward = pawn:GetActorForwardVector()
    local reach = action.pose == "Prone" and 90 or 58
    local hand = action.hand or Vector.New(origin.X+forward.X*reach,origin.Y+forward.Y*reach,origin.Z)
    if not UE.IsValid(self.TerrainClass) then
        self.TerrainClass = UE.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(TerrainPath))
    end
    if not UE.IsValid(self.TerrainClass) then return nil,true end
    local terrains = UGCActorComponentUtility.GetAllActorsOfClass(pawn,self.TerrainClass)
    local triggerRadius = math.max(1,config.TriggerRadius)
    local ignore = self:GroundIgnore(pawn)
    -- 只看完整体素底面投影，和可挖盒的尺寸、是否已挖空无关。
    local feet = Vector.New(origin.X,origin.Y,feetZ)
    local function below(terrain,point)
        local p = KismetMathLibrary.InverseTransformLocation(terrain:GetTransform(),point)
        local size = terrain.CellSizeCm
        return p.Z <= -terrain.CellsZ*size and math.abs(p.X)<=terrain.CellsX*size/2
            and math.abs(p.Y)<=terrain.CellsY*size/2
    end
    for _,terrain in pairs(terrains or {}) do
        if UE.IsValid(terrain) and below(terrain,feet) then return nil,true end
    end
    local radius = math.max(0,config.FootprintRadius)
    local function candidate(x,y)
        if (x-origin.X)^2 + (y-origin.Y)^2 > config.MaxPlaceDistance^2 then return end
        local p, bForbidden, normal = YXTrapComponent.FloorAt(pawn,x,y,math.max(hand.Z+12,feetZ+45),feetZ-65,ignore)
        if bForbidden then return nil,true end
        -- 洞口可能完全没有落点，仍以原投影和脚底高度判禁放，不能经附近候选绕到边界外。
        local projection = p or Vector.New(x,y,feetZ)
        for _,terrain in pairs(terrains or {}) do
            if UE.IsValid(terrain) and (below(terrain,projection)
                or Query.OverlapsDigRegion(terrain,projection,triggerRadius,20,10)) then return nil,true end
        end
        if not p or math.abs(feetZ-p.Z)>55 then return end
        -- 底座半径只检查支撑和坡面，不决定禁放距离。
        for _,dir in ipairs(Directions) do
            local edge, bDenied = YXTrapComponent.FloorAt(pawn,x+dir[1]*radius,y+dir[2]*radius,p.Z+42,p.Z-42,ignore)
            if bDenied or not edge or math.abs(edge.Z-p.Z)>math.max(10,radius*0.75) then return nil,bDenied end
        end
        if self:Destination(pawn,p,ignore) then return p,false,normal end
    end
    local p, bDenied, normal = candidate(hand.X,hand.Y)
    if p or bDenied then return p,bDenied,normal end
    local best,score,bestNormal
    local function try(x,y)
        local d = (x-hand.X)^2+(y-hand.Y)^2
        if score and score<=d then return end
        local point, _, surfaceNormal = candidate(x,y)
        if point then best,score,bestNormal=point,d,surfaceNormal end
    end
    for _,f in ipairs({0.33,0.66,1}) do try(hand.X+(origin.X-hand.X)*f,hand.Y+(origin.Y-hand.Y)*f) end
    for _,dir in ipairs(Directions) do try(hand.X+dir[1]*40, hand.Y+dir[2]*40) end
    return best,false,bestNormal
end

-- 仅供本组件使用。施放全过程重新验证原角色及状态。
function YXTrapComponent:MayAct(pawn,bRecover)
    if not UGCGameSystem.IsServer() then return false end
    local pc = self:GetOwner()
    if not UE.IsValid(pawn) or UGCGameSystem.GetPlayerPawnByPlayerController(pc) ~= pawn
        or pc:IsGameplayPawnDead(pawn) or pawn:IsActionRestricted() or pawn:HasLobbyProtection()
        or pawn:IsShovelSwingBlocked() or not UE.IsValid(pawn.CapsuleComponent) then return false end
    if not bRecover then
        local movement = pawn.STCharacterMovement
        if self.bUnderground or not UE.IsValid(movement) or not movement:IsMovingOnGround() then return false end
    end
    local bar = pawn.YXDumbbellTrainingComponent
    local runner = pc.YXRunningMachineComponent
    return not (UE.IsValid(bar) and bar:IsTraining() or UE.IsValid(runner) and runner.ActivePawn==pawn)
end

function YXTrapComponent:StartAction(recover)
    if not UGCGameSystem.IsServer() then return end
    local pc = self:GetOwner()
    local pawn = UGCGameSystem.GetPlayerPawnByPlayerController(pc)
    local now = UGCGameSystem.GetTimeSeconds(pc)
    if self.bClosing or now < (self.BusyUntil or 0) or self.Pending then return end
    if not self:MayAct(pawn,recover~=nil) then
        if UE.IsValid(pawn) and pawn:HasLobbyProtection() and UE.IsValid(pc.YXWidgetMangerComponent) then
            pc.YXWidgetMangerComponent:ShowTipsUI_Server("大厅内禁止放置陷阱")
        elseif not recover and UE.IsValid(pc.YXWidgetMangerComponent) and UE.IsValid(pawn) then
            local movement = pawn.STCharacterMovement
            if self.bUnderground then
                pc.YXWidgetMangerComponent:ShowTipsUI_Server("请先返程到地表再放置陷阱")
            elseif not UE.IsValid(movement) or not movement:IsMovingOnGround() or pawn:IsShovelSwingBlocked() then
                pc.YXWidgetMangerComponent:ShowTipsUI_Server("请在地面上放置陷阱")
            end
        end
        return
    end
    if recover then
        if not UE.IsValid(recover) or self:NearestTrap() ~= recover then return end
    elseif now < (self.NextPlace or 0) or (UGCBackpackSystemV2.GetItemCountV2(pc,ItemID) or 0)<1 then return end
    local config = self:Config()
    if not UE.IsValid(config) then return end
    local pose = pawn:IsProning() and "Prone" or pawn:IsCrouching() and "Crouch" or "Stand"
    local delay = math.max(0,config[pose..(recover and "RecoverTime" or "PlaceTime")])
    self.Serial = (self.Serial or 0) + 1
    local action = {serial=self.Serial, pawn=pawn, recover=recover, pose=pose, delay=delay, interrupt=pawn.ShovelInterruptSerial}
    self.Pending, self.BusyUntil = action, now+math.max(1.333,delay)
    local stamp = UGCGameSystem.GetGameState():GetServerWorldTimeSeconds()
    for _,viewer in pairs(UGCGameSystem.GetAllPlayerController(false) or {}) do
        if UE.IsValid(viewer) then
            UnrealNetwork.CallUnrealRPC(viewer,viewer,"RPC_TrapGesture",pawn,pose,recover~=nil,action.serial,stamp,delay)
        end
    end
    local function finish()
        if not UE.IsValid(self) or self.Pending ~= action then return end
        self.ActionTimer = nil
        if not recover and not action.hand and not action.bWaited then
            action.bWaited = true
            self.ActionTimer = UGCTimerUtility.CreateLuaTimer(0.12,finish,false)
            return
        end
        self.Pending = nil
        if self:MayAct(pawn,recover~=nil) and action.interrupt==pawn.ShovelInterruptSerial then self:Commit(action,config) end
    end
    self.ActionTimer = UGCTimerUtility.CreateLuaTimer(math.max(0.01,delay),finish,false)
end

-- 仅接收当前动作的手部提示，服务端独立验证距离、地形及遮挡。
function YXTrapComponent:AcceptHand(serial,x,y,z)
    if not UGCGameSystem.IsServer() then return end
    local action = self.Pending
    if not action or action.recover or action.serial~=serial or action.hand or not UE.IsValid(action.pawn)
        or type(x)~="number" or type(y)~="number" or type(z)~="number" then return end
    local p = action.pawn:K2_GetActorLocation()
    if (x-p.X)^2+(y-p.Y)^2 <= 145^2 and math.abs(z-p.Z)<=155 then
        action.hand=Vector.New(x,y,z)
    end
end

-- 仅供本组件使用。一个动作只进入一次结算。
function YXTrapComponent:Commit(action,config)
    if not UGCGameSystem.IsServer() then return end
    local pc,pawn = self:GetOwner(),action.pawn
    if action.recover then
        local trap = action.recover
        if not UE.IsValid(trap) or self:NearestTrap()~=trap then return end
        local pos = trap:K2_GetActorLocation()
        local hit = UGCObjectUtility.NewStruct("HitResult")
        if not UGCSceneQueryUtility.QueryByLineWithChannel(hit,pawn,pawn:K2_GetActorLocation(),
            Vector.New(pos.X,pos.Y,pos.Z+20),self:TraceIgnore(pawn,trap),ECollisionChannel.ECC_Pawn) then
            trap:Recover(self,math.max(0.1,1.333-action.delay))
        end
        return
    end
    local p,bDenied,normal = self:Placement(pawn,action,config)
    if not p then
        if UE.IsValid(pc.YXWidgetMangerComponent) then
            pc.YXWidgetMangerComponent:ShowTipsUI_Server(bDenied and "该区域禁止放置陷阱" or "附近没有合适的落点")
        end
        return
    end
    -- 胶囊始终竖直，只有客户端的模型和特效贴合坡面。
    local rotation = Rotator.New(0,pawn:K2_GetActorRotation().Yaw,0)
    local actor = UGCActorComponentUtility.SpawnActor(pawn,self.TrapClass,p,rotation,Vector.New(1,1,1),nil)
    if not UE.IsValid(actor) then return end
    if UGCBackpackSystemV2.RemoveItemV2(pc,ItemID,1)~=1 then
        actor:K2_DestroyActor()
        return
    end
    self.Placed = self.Placed or {}
    self.Placed[actor] = true
    if UE.IsValid(pc.YXWidgetMangerComponent) then pc.YXWidgetMangerComponent:ShowTipsUI_Server("陷阱已放置") end
    self.NextPlace = UGCGameSystem.GetTimeSeconds(pc)+math.max(0,config.PlacementCooldown)
    actor:Deploy(self,pawn,math.max(0.1,1.333-action.delay),normal)
end

function YXTrapComponent:PlayGesture(pawn,pose,bRecover,serial,stamp,delay)
    if UGCGameSystem.IsServer() then return end
    local config = self:Config()
    if not UE.IsValid(pawn) or not UE.IsValid(pawn.Mesh) or not UE.IsValid(config) then return end
    local montage = config[pose.."Montage"]
    local anim = pawn.Mesh:GetAnimInstance()
    local age = math.max(0,UGCGameSystem.GetGameState():GetServerWorldTimeSeconds()-stamp)
    if UE.IsValid(montage) and UE.IsValid(anim) then
        local length = montage:GetPlayLength()
        if age < length then
            anim:Montage_Play(montage,bRecover and 1 or -1,0,bRecover and age or math.max(0,length-age-0.001))
        end
    end
    if bRecover or pawn~=UGCGameSystem.GetLocalPlayerPawn() then return end
    local pc = self:GetOwner()
    UGCTimerUtility.CreateLuaTimer(math.max(0.01,delay-age),function()
        if not UE.IsValid(pc) or not UE.IsValid(pawn) or not UE.IsValid(pawn.Mesh) then return end
        local hand = pawn.Mesh:GetSocketLocation("hand_r")
        if hand then UnrealNetwork.CallUnrealRPC(pc,pc,"RPC_TrapHand",serial,hand.X,hand.Y,hand.Z) end
    end,false)
end

function YXTrapComponent:ReceiveEndPlay()
    self.bClosing = true
    if UGCGameSystem.IsServer() and self.Entered then
        self.Entered:Remove(self.OnTerrainEntered,self)
        -- self.RopeEvents:Remove(self.OnRopeEvent,self)
        UGCGenericMessageSystem.UnListenMessage(self,UGCGenericMessageSystem.Messages.UGC.PlayerPawn.PawnRespawn)
        self.Entered,self.RopeEvents = nil,nil
    end
    if self.ActionTimer then UGCTimerUtility.RemoveLuaTimer(self.ActionTimer) end
    if self.RetryGrant then UGCTimerUtility.RemoveLuaTimer(self.RetryGrant) end
    local placed = self.Placed
    self.Placed,self.Pending = nil,nil
    if UGCGameSystem.IsServer() then
        for actor in pairs(placed or {}) do
            -- 只清理尚未触发的陷阱。已捕获的目标由陷阱自身计时释放，与放置者离场无关。
            if UE.IsValid(actor) and actor:IsAvailable() then actor:K2_DestroyActor() end
        end
    end
    YXTrapComponent.SuperClass.ReceiveEndPlay(self)
end

return YXTrapComponent
