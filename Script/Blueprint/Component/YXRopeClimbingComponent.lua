---@class YXRopeClimbingComponent_C:ActorComponent
--Edit Below--
local YXRopeClimbingComponent = {}
local Query = UGCGameSystem.UGCRequire("Script.Common.Voxel.SdfTerrainQuery")
local VoxelRuntime = UGCGameSystem.UGCRequire("Script.Common.Voxel.SdfTerrainRuntime")
local Rope = UGCGameSystem.UGCRequire("Script.Common.Rope.SdfRope")
local Landing = UGCGameSystem.UGCRequire("Script.Common.Rope.RopeLanding")
local arrivalCheckInterval = 0.1
local inputDeadZone = 0.15
-- 归一化后容许坐标转换误差，左右两侧的分界线取相同状态。
local directionEpsilon = 0.000001
local turnLimit = math.sin(math.rad(20)) + directionEpsilon
local hoverLimit = math.sin(math.rad(40)) + directionEpsilon
local entryHoverSeconds = 0.5
local ropeFallGraceSpeed = 300
local ropeRiseMargin = 2
local ropeRiseTolerance = 0.5
local ropeAttackStates = {"PawnState.Action.MeleeAttack", "PawnState.Gun.GunFire"}

-- 返程绳逻辑停用，各入口保留旧代码但不执行；仅保留服务端坠落轨迹供进洞高速补判。
-- 悬停仍占用绳索。松手后的脱困下落只占用移动控制，不再算作攀爬。
function YXRopeClimbingComponent:IsClimbing()
    do return false end
    return self.SdfRopeRise ~= nil and not self.SdfRopeRise.bStopped
end

function YXRopeClimbingComponent:IsUsingRope()
    do return false end
    return self.SdfRopeActiveAttempt ~= nil
end

function YXRopeClimbingComponent:GetClimbDirection()
    do return 0 end
    return self:IsClimbing() and self.SdfRopeRise.direction or 0
end

function YXRopeClimbingComponent:GetCurrentRope()
    do return end
    local rise = self.SdfRopeRise
    if not rise then return end
    if UGCGameSystem.IsServer() then return Rope.GetBySerial(rise.serial) end
    local entry = self.RopeExcluded and self.RopeExcluded[rise.serial]
    if entry and UE.IsValid(entry.actor) then return entry.actor end
end

-- Pawn 被复用时清理前一任控制器留下的移动状态和轨迹。
function YXRopeClimbingComponent:BindController(controller)
    if self.RopeController ~= controller then
        self:ResetClimbing()
        self.RopeController = controller
    end
end

function YXRopeClimbingComponent:ResetClimbing(controller)
    -- 控制权已移交时，旧控制器的 EndPlay 不能取消新一轮攀爬。
    if controller and self.RopeController ~= controller then return end
    local attempt = self.SdfRopeActiveAttempt
    if self.RopeController and UGCGameSystem.IsServer() then
        local pawn = self:GetOwner()
        if UE.IsValid(pawn) then pawn.RopeTerrainId = 0 end
        self.PassageRope, self.PassageItem, self.PassageRefresh = nil,nil,nil
        if UE.IsValid(self.RopeController) and self.RopeController.PassageHint and self.RopeController.PassageHint.zone ~= 0 then
            self.RopeController.PassageHint = {zone=0}
        end
    end
    self:ClearSdfRopeArrival()
    -- 换 Pawn 时结束旧控制器的轮次，不把旧角色的位置同步给新角色。
    if attempt and UGCGameSystem.IsServer() then
        self:NotifySdfRopeRiseEnd(attempt)
    else
        self:ClearSdfRopeRise()
    end
    self.RopeController, self.RopeExcluded, self.RopeScanTime, self.RopeRetry = nil,nil,nil,nil
    self.RopePath, self.RopeLastGroundZ, self.bRopeWasAirborne = nil,nil,nil
end

function YXRopeClimbingComponent:ReceiveEndPlay()
    YXRopeClimbingComponent.SuperClass.ReceiveEndPlay(self)
end

-- 记录正常起跳、传送回退和异常中止。
function YXRopeClimbingComponent:ReportSdfRopeHold(serial,result)
    if not UGCGameSystem.IsServer() then return end
    ugcprint(string.format("[OLA] type=event module=SdfRope side=server event=hold serial=%s result=%s",tostring(serial),result))
end

-- 仅在发出请求或专服拒绝时记录，不在扫描循环中输出。request 是客户端请求号，区别于上绳轮次。
function YXRopeClimbingComponent:LogRopeEntry(pawn,serial,request,reason,actor,checkSq,radius,base,scale)
    if UGCGameSystem.IsDebug() ~= true then return end
    local bServer = UGCGameSystem.IsServer()
    local player = UGCGameSystem.GetPlayerKeyByPlayerController(self.RopeController)
    local message = string.format("[OLA] type=event module=SdfRope side=%s event=%s player=%s serial=%s request=%s",
        bServer and "server" or "client",bServer and "reject" or "request",tostring(player),tostring(serial),
        type(request) == "number" and tostring(request) or "na")
    if bServer then message = message .. " reason=" .. (reason or "unknown") end
    if bServer and not actor and reason ~= "rope_unavailable" then actor = Rope.GetBySerial(serial) end
    local info = actor and UE.IsValid(actor) and actor.SdfRopeInfo
    if info and pawn and UE.IsValid(pawn) then
        local bCarrying = pawn.bCarryingOriginalTreasure == true
        if not radius then radius,base,scale = Rope.GetAttachRadius(info,bCarrying,pawn) end
        local p,a,v = pawn:K2_GetActorLocation(),actor:K2_GetActorLocation(),pawn:GetVelocity()
        local dx,dy = a.X-p.X,a.Y-p.Y
        local distance = math.sqrt(dx*dx+dy*dy)
        local speed = math.sqrt(v.X*v.X+v.Y*v.Y)
        local angle = "na"
        if speed > 0 and distance > 0 then
            local cos = (dx*v.X+dy*v.Y)/(distance*speed)
            angle = string.format("%.2f",math.deg(math.acos(math.max(-1,math.min(1,cos)))))
        end
        local movement,cap = pawn.STCharacterMovement,pawn.CapsuleComponent
        local half = cap and UE.IsValid(cap) and cap:GetScaledCapsuleHalfHeight() or 0
        message = message .. string.format(" carrying=%s speedScale=%s baseRadiusCm=%.2f extraRadiusCm=%.2f radiusCm=%.2f distanceCm=%.2f checkDistanceCm=%s",
            tostring(bCarrying),scale and string.format("%.4f",scale) or "disabled",base,radius-base,radius,distance,
            checkSq and string.format("%.2f",math.sqrt(checkSq)) or "na")
            .. string.format(" speedCmS=%.2f angleDeg=%s limitDeg=%s zCm=%.2f minZCm=%.2f maxZCm=%.2f mode=%s groundZCm=%s zone=%s ropeZone=%s",
                speed,angle,info.bApproach and tostring(info.angle) or "disabled",p.Z,info.minimum-half,info.top+half,
                tostring(movement and UE.IsValid(movement) and movement.MovementMode or "na"),
                self.RopeLastGroundZ and string.format("%.2f",self.RopeLastGroundZ) or "na",tostring(pawn.RopeTerrainId),tostring(info.zone))
    end
    ugcprint(message)
end

-- 仅供本组件使用。键盘和摇杆共用屏幕方向，幅度只用于判定回中。
function YXRopeClimbingComponent.ResolveRopeInput(axis,x,y,bEntering,now)
    do return 0,0 end
    local length = math.sqrt(x*x + y*y)
    if length <= inputDeadZone then
        axis.upX,axis.upY,axis.hoverUntil = nil,nil,nil
        return 0,0
    end
    x,y = x/length,y/length
    -- 默认上升区始终优先。进入后本次攀爬不再继承方向。
    if y > hoverLimit then
        axis.upX,axis.upY,axis.hoverUntil = nil,nil,nil
        return 1,0
    end
    if bEntering then
        axis.upX,axis.upY = x,y
    end
    if axis.upX then
        -- 偏转达到 90° 时开始悬停，转回原方向也不再继承。
        if x*axis.upX + y*axis.upY > directionEpsilon then return 1,0 end
        axis.upX,axis.upY = nil,nil
        axis.hoverUntil = now + entryHoverSeconds
    end
    -- 距水平 20° 内可转身，20° 到 40° 只悬停。临时悬停不因转向而重新计时。
    if axis.hoverUntil and now >= axis.hoverUntil then axis.hoverUntil = nil end
    if not axis.hoverUntil and y < -hoverLimit then return -1,0 end
    if math.abs(y) <= turnLimit then return 0,x < 0 and -1 or 1 end
    return 0,0
end

-- 仅供本组件使用。将世界空间输入还原到屏幕坐标，角色转身不改变升降方向。
function YXRopeClimbingComponent.ReadRopeInput(pc,pawn,axis,bEntering,now)
    do return 0,0 end
    if UGCGameSystem.IsServer() then return end
    local touched = pc:IsJoystickTouched()
    local bTouched = touched == true or touched == 1
    local bReleased = axis.bTouched and not bTouched
    axis.bTouched = bTouched
    if bReleased then
        axis.upX,axis.upY,axis.hoverUntil = nil,nil,nil
        return 0,0
    end
    local x,y = pawn.MoveRightInputValue or 0,pawn.MoveForwardInputValue or 0
    if bTouched or (x == 0 and y == 0) then
        local input = pawn:GetLastMovementInputVector()
        if input and (input.X ~= 0 or input.Y ~= 0) then
            local yaw = math.rad(pc:GetControlRotation().Yaw)
            local c,s = math.cos(yaw),math.sin(yaw)
            x,y = input.Y*c - input.X*s,input.X*c + input.Y*s
        end
    end
    return YXRopeClimbingComponent.ResolveRopeInput(axis,x,y,bEntering,
        now or KismetSystemLibrary.GetGameTimeInSeconds(pc))
end

-- 仅供本组件使用。
function YXRopeClimbingComponent.RopeJumpPressed(pawn)
    do return false end
    if UGCGameSystem.IsServer() then return end
    return pawn.bPressedJump == true or pawn.bPressedJump == 1
end

-- 仅供本组件使用。下绳才开始计时。超时只收缩重置半径，仍须离开内圈。
function YXRopeClimbingComponent:UpdateRopeRearm(position,now)
    if not self.RopeExcluded then return end
    for serial,entry in pairs(self.RopeExcluded) do
        if entry.rearmAt and not entry.bExited then
            local actor = entry.actor
            if not UE.IsValid(actor) or not actor.SdfRopeInfo then
                self.RopeExcluded[serial] = nil
            else
                local p = actor:K2_GetActorLocation()
                local pawn = self:GetOwner()
                local radius = Rope.GetAttachRadius(actor.SdfRopeInfo,pawn.bCarryingOriginalTreasure,pawn)
                if now < entry.rearmAt then radius = radius + entry.extra end
                if (position.X-p.X)^2 + (position.Y-p.Y)^2 > radius^2 then
                    if UGCGameSystem.IsServer() then
                        self.RopeExcluded[serial] = nil
                    else
                        -- 扫描间隔内可能已经折返，留到下次扫描时排除离开轨迹。
                        entry.bExited = true
                    end
                end
            end
        end
    end
end

-- 仅供本组件使用。落地帧先保留离地前的高度，避免把地表跳洞误判为洞内起跳。
function YXRopeClimbingComponent:TrackRopeGround(pawn)
    local pc = self.RopeController
    local movement = pawn.STCharacterMovement
    if not UE.IsValid(movement) or pc:IsGameplayPawnDead(pawn) then
        self.RopePath, self.RopeLastGroundZ, self.bRopeWasAirborne, self.RopeExcluded = nil,nil,nil,nil
        return
    end
    local position = pawn:K2_GetActorLocation()
    local bGrounded = movement:IsMovingOnGround()
    local bFalling = not bGrounded and movement:IsFalling()
    local bLanded = bGrounded and self.bRopeWasAirborne == true
    local lastZ = self.RopeLastGroundZ
    self.bRopeWasAirborne = not bGrounded
    if bGrounded then
        local capsule = pawn.CapsuleComponent
        self.RopeLastGroundZ = UE.IsValid(capsule)
            and position.Z - capsule:GetScaledCapsuleHalfHeight() or nil
    elseif not bFalling then
        self.RopeLastGroundZ = nil
        lastZ = nil
    end
    local path = self.RopePath
    local bTeleported = movement.bJustTeleported == true or movement.bJustTeleported == 1
    if bTeleported or (not bGrounded and not bFalling) then
        path = nil
    end
    local now = KismetSystemLibrary.GetGameTimeInSeconds(pc)
    self:UpdateRopeRearm(position,now)
    if not path then
        path = {}
    elseif UGCGameSystem.IsServer() then
        -- 保留跨过扫描窗口起点的那一段，供服务端独立复核。
        while #path > 1 and path[2].time < now - arrivalCheckInterval do
            table.remove(path,1)
        end
    end
    self.RopePath = path
    path[#path+1] = {X=position.X,Y=position.Y,Z=position.Z,time=now,
        bAirborne=not bGrounded or bLanded,groundZ=lastZ}
    -- 下落时复用服务端移动轨迹。传送会清空 path，落地帧仍可补查穿过的薄盒。
    if (bFalling or bLanded) and not bTeleported and UGCGameSystem.IsServer() then
        local previous = path[#path-1]
        if previous and previous.Z > position.Z then
            Rope.CheckEntryBoxes(pawn,previous,position)
        elseif not previous and bFalling and pawn:GetVelocity().Z < -1 then
            Rope.CheckEntryBoxes(pawn,position,position)
        end
    end
    return bGrounded,bLanded,lastZ
end

-- 仅供本组件使用。下绳后的排除单独计时，从地表跳落的排除仍须离开交互范围。
function YXRopeClimbingComponent:FindRopeToAttach(pawn,bAirborne,groundZ)
    do return end
    if UGCGameSystem.IsServer() then return end
    local excluded = self.RopeExcluded or {}
    self.RopeExcluded = excluded
    local exited
    for serial,entry in pairs(excluded) do
        if not entry.rearmAt or entry.bExited then
            local info = UE.IsValid(entry.actor) and entry.actor.SdfRopeInfo
            local radius = info and Rope.GetAttachRadius(info,pawn.bCarryingOriginalTreasure,pawn)
            local distanceSq = radius and Rope.DistanceIfReachable(entry.actor,pawn,pawn.bCarryingOriginalTreasure,nil,radius)
            if not distanceSq then
                exited = exited or {}
                exited[serial] = true
                excluded[serial] = nil
            elseif entry.bExited then
                excluded[serial] = nil
            end
        end
    end
    return Rope.GetReachable(pawn,excluded,bAirborne,groundZ,self.RopePath,exited)
end

-- 仅供本组件使用。
function YXRopeClimbingComponent:CheckRopeEntry(dt)
    do return end
    if UGCGameSystem.IsServer() then return end
    if self.RopeController ~= UGCGameSystem.GetLocalPlayerController() or self:IsUsingRope() then return end
    local pawn = self:GetOwner()
    if not UE.IsValid(pawn) or UGCGameSystem.GetLocalPlayerPawn() ~= pawn then return end
    if not pawn.RopeTerrainId or pawn.RopeTerrainId <= 0 then
        self.RopePath = nil
        self:UpdateRopeRearm(pawn:K2_GetActorLocation(),KismetSystemLibrary.GetGameTimeInSeconds(self.RopeController))
        return
    end
    local game = UGCGameSystem.GetGameState()
    local net = UE.IsValid(game) and game.YX_RPCComponent
    local training = pawn.YXDumbbellTrainingComponent
    if not UE.IsValid(net) or net.bShovelLocked or net.bTrapLocked or (UE.IsValid(training) and training:IsTraining()) then
        self.RopePath = nil
        return
    end
    -- 等待专服确认期间也要跟踪回中、转入默认上升区和临时悬停。
    if self.RopeExcluded then
        for _,entry in pairs(self.RopeExcluded) do
            if entry.request and entry.axis and (entry.axis.upX or entry.axis.hoverUntil) then
                YXRopeClimbingComponent.ReadRopeInput(self.RopeController,pawn,entry.axis)
            end
        end
    end
    local bGrounded,bLanded,groundZ = self:TrackRopeGround(pawn)
    if bGrounded == nil then return end
    -- 落地帧补查，避免最后一段下落短于扫描间隔。
    self.RopeScanTime = (self.RopeScanTime or 0) - dt
    if not bLanded and self.RopeScanTime > 0 then return end
    local actor,interval,checkSq = self:FindRopeToAttach(pawn,not bGrounded or bLanded,groundZ)
    self.RopeScanTime = interval or arrivalCheckInterval
    self.RopePath = {self.RopePath[#self.RopePath]}
    local retry = self.RopeRetry
    self.RopeRetry = nil
    if not actor then return end
    local serial = actor.SdfRopeInfo.serial
    local axis = {}
    local input = YXRopeClimbingComponent.ReadRopeInput(self.RopeController,pawn,axis,true)
    -- begin 携带本机请求号，move 和 release 仍使用专服确认的攀爬轮次。
    self.RopeEntryRequest = (self.RopeEntryRequest or 0) + 1
    self.RopeExcluded[serial] = {actor=actor,axis=axis,request=self.RopeEntryRequest,bRetried=retry==actor}
    net:SendToServerWithKey("C2S_RopeInput","begin",serial,self.RopeEntryRequest,input,0)
    self:LogRopeEntry(pawn,serial,self.RopeEntryRequest,nil,actor,checkSq)
end

-- 仅撤销被拒绝的请求，保留主动松手和重新进圈后产生的排除项。
function YXRopeClimbingComponent:RetryRejectedEntry(serial,request)
    do return end
    if UGCGameSystem.IsServer() then return end
    local entry = self.RopeExcluded and self.RopeExcluded[serial]
    if not entry or not entry.request or entry.request ~= request or self:IsUsingRope() then return end
    -- 距离采样短暂不一致时允许一次补发，连续拒绝则离圈后再尝试。
    if entry.bRetried then
        self.RopeExcluded[serial] = {actor=entry.actor}
        return
    end
    self.RopeRetry = entry.actor
    self.RopeExcluded[serial] = nil
    self.RopeScanTime = arrivalCheckInterval
end

-- 仅供本组件使用。升降共用同一个动画，只有进出悬停时需要切换。
function YXRopeClimbingComponent.ApplyRopeInput(rise,pawn,direction,turn)
    do return end
    rise.turn = turn
    if rise.direction ~= direction then
        local bRefresh = rise.direction == nil or rise.direction == 0 or direction == 0
        rise.direction = direction
        if bRefresh then pawn:SetRopeClimbing(true,direction) end
    end
end

-- 仅供本组件使用。只撤销同一次请求，避免双端距离或时钟差让客户端永久禁用这根绳。
function YXRopeClimbingComponent:RejectRopeEntry(pawn,serial,request)
    do return end
    if not UGCGameSystem.IsServer() then return end
    local game = UGCGameSystem.GetGameState()
    local net = UE.IsValid(game) and game.YX_RPCComponent
    if UE.IsValid(net) and UE.IsValid(self.RopeController) and type(request) == "number" then
        net:SendToClient(self.RopeController,"RPC_RopeEntryRejected",pawn,serial,request)
    end
end

function YXRopeClimbingComponent:HandleRopeInput(action,serial,attempt,input,turn)
    do return end
    if not UGCGameSystem.IsServer() then return end
    if input ~= 0 and input ~= 1 and input ~= -1 then return end
    if turn == nil then turn = 0 end
    if turn ~= 0 and (input ~= 0 or (turn ~= 1 and turn ~= -1)) then return end
    if type(serial) ~= "number" or serial ~= serial then return end
    local arrival = self.SdfRopeArrival
    if action == "move" then
        local rise = self.SdfRopeRise
        if arrival and rise and arrival.serial == serial and arrival.attempt == attempt
            and not rise.bStopped and UE.IsValid(arrival.pawn) then
            YXRopeClimbingComponent.ApplyRopeInput(rise,arrival.pawn,input,turn)
        end
        return
    end
    if action == "release" then
        if arrival and not self.SdfRopeJump and arrival.serial == serial and arrival.attempt == attempt then
            self:ReleaseSdfRopeArrival(arrival)
        end
        return
    end
    if action ~= "begin" then return end
    local pawn = self:GetOwner()
    if not UE.IsValid(pawn) then return end
    if arrival or self:IsUsingRope() then
        self:LogRopeEntry(pawn,serial,attempt,"already_using")
        return
    end
    if self.RopeExcluded and self.RopeExcluded[serial] then
        self:UpdateRopeRearm(pawn:K2_GetActorLocation(),KismetSystemLibrary.GetGameTimeInSeconds(self.RopeController))
    end
    local bRestricted = pawn:IsActionRestricted()
    if bRestricted or (self.RopeExcluded and self.RopeExcluded[serial]) then
        self:LogRopeEntry(pawn,serial,attempt,bRestricted and "restricted" or "rearm")
        self:RejectRopeEntry(pawn,serial,attempt)
        return
    end
    local training = pawn.YXDumbbellTrainingComponent
    if UE.IsValid(training) and training:IsTraining() then
        self:LogRopeEntry(pawn,serial,attempt,"training")
        return
    end
    local actor = Rope.GetBySerial(serial)
    if not actor then
        self:LogRopeEntry(pawn,serial,attempt,"rope_unavailable")
        return
    end
    local distanceSq,radius,base,scale,reason,nearestSq = Rope.PlayerDistance(actor,pawn,self.RopePath)
    if distanceSq then
        local movement = pawn.STCharacterMovement
        if not UE.IsValid(movement) then
            reason = "no_movement"
        elseif not movement:IsMovingOnGround() then
            if not movement:IsFalling() then reason = "movement_mode"
            elseif not Rope.CanAttachFromAir(actor,self.RopeLastGroundZ) then reason = "air_entry" end
        end
    end
    if not distanceSq or reason then
        self:LogRopeEntry(pawn,serial,attempt,reason,actor,distanceSq or nearestSq,radius,base,scale)
        self:RejectRopeEntry(pawn,serial,attempt)
        return
    end
    local landing,landingReason = self:FindPlayerLanding(actor,pawn)
    if not landing then
        self:LogRopeEntry(pawn,serial,attempt,landingReason,actor,distanceSq,radius,base,scale)
        local widgetManager = self.RopeController.YXWidgetMangerComponent
        if UE.IsValid(widgetManager) then
            local message = landingReason == "collision_pending" and "地形正在更新，请稍后再试"
                or "返程范围内没有安全落点"
            widgetManager:ShowTipsUI_Server(message)
        end
        return
    end
    local ropePosition = actor:K2_GetActorLocation()
    self:BeginSdfRopeArrival(serial,pawn,landing,actor.SdfRopeTerrain,ropePosition,input)
    if UGCGameSystem.IsDebug() ~= true then return end
    if not self.SdfRopeArrival or not self:IsClimbing() then
        self:LogRopeEntry(pawn,serial,attempt,"start_failed",actor,distanceSq,radius,base,scale)
        return
    end
    -- 高速穿圈时，判定采用轨迹上的最近距离，角色对齐前可能已经跑出圈。
    local current = self.SdfRopeArrival
    local dx,dy = current.start.X-ropePosition.X,current.start.Y-ropePosition.Y
    local player = UGCGameSystem.GetPlayerKeyByPlayerController(self.RopeController)
    ugcprint(string.format("[OLA] type=event module=SdfRope side=server event=attach player=%s serial=%s operation=%s carrying=%s speedScale=%s baseRadiusCm=%.2f extraRadiusCm=%.2f radiusCm=%.2f distanceCm=%.2f checkDistanceCm=%.2f request=%s",
        tostring(player),tostring(serial),tostring(current.attempt),tostring(pawn.bCarryingOriginalTreasure == true),
        scale and string.format("%.4f",scale) or "disabled",base,radius-base,radius,math.sqrt(dx*dx+dy*dy),math.sqrt(distanceSq),type(attempt) == "number" and tostring(attempt) or "na"))
end

-- 仅供本组件使用。服务端只取视角的水平朝向，未指定时由落点模块按大厅方向处理。
function YXRopeClimbingComponent:GetLandingDirection(terrain)
    if not UGCGameSystem.IsServer() then return end
    if not terrain.bRopeLandTowardView then return end
    local rotation = self.RopeController:GetControlRotation()
    if not rotation then return end
    local yaw = math.rad(rotation.Yaw)
    return Vector.New(math.cos(yaw),math.sin(yaw),0)
end

-- 仅供本组件使用。上绳、到顶和备用落点都重新取方向与过滤器。
function YXRopeClimbingComponent:FindPlayerLanding(actor,pawn,preferred,flatFilter)
    if not UGCGameSystem.IsServer() then return end
    local terrain = actor.SdfRopeTerrain
    if not UE.IsValid(terrain) then return nil,"terrain_unavailable" end
    local options = {
        direction = self:GetLandingDirection(terrain),
        distanceCm = terrain.RopeLandingDistanceCm,
    }
    if terrain.bRopeAvoidTraps ~= false then
        local traps = self.RopeController.YXTrapComponent
        if UE.IsValid(traps) then options.acceptLanding = traps:MakeLandingFilter(terrain.RopeTrapClearanceCm) end
    end
    if flatFilter then
        local safe = options.acceptLanding
        options.acceptLanding = function(point,radius,half)
            return (not safe or safe(point,radius,half)) and flatFilter(point)
        end
    end
    return Landing.FindLanding(actor,pawn,preferred,options)
end

-- 仅供本组件使用。到达校验由 Pawn 的 Tick 统一驱动。
function YXRopeClimbingComponent:ClearSdfRopeArrival()
    self.SdfRopeArrival = nil
end

-- 仅供返程交互使用。双端竖直上升，到顶再决定跳跃或传送。
function YXRopeClimbingComponent:BeginSdfRopeArrival(serial,pawn,landing,terrain,ropePosition,input)
    do return end
    if not UGCGameSystem.IsServer() then return end
    -- 切换到飞行模式前取一次移动上限，双端在本轮上绳期间使用相同的厘米每秒值。
    local movement = pawn:GetCharacterMovementComponent()
    local riseSpeed = UE.IsValid(movement) and movement:GetMaxSpeed()
    if not (riseSpeed and riseSpeed > 0 and riseSpeed < math.huge) then return end
    local attempt = self.RopeController:NextRopeAttempt()
    local start = pawn:K2_GetActorLocation()
    local arrival = {serial=serial,attempt=attempt,
        pawn=pawn,terrain=terrain,start=start,landing=landing}
    self.SdfRopeArrival = arrival
    if terrain and UE.IsValid(terrain) and terrain.bEnablePassageCheck and terrain.bPassageAxisZ then
        local actor = Rope.GetBySerial(serial)
        if UE.IsValid(actor) then
            self.PassageRope = actor
            arrival.entryZ = Query.RegisterPassage(terrain,serial,actor.SdfRopeReturnPoint or ropePosition)
        end
    end
    self:BeginSdfRopeRise(arrival.serial,arrival.attempt,landing.Z,terrain,ropePosition.X,ropePosition.Y,input,riseSpeed)
    if arrival.entryZ and self.SdfRopeArrival == arrival and self.SdfRopeRise then
        self:CheckTreasurePassage(arrival,false)
    end
    -- S2C 同时发送本轮所属的 Pawn，控制器切换后忽略迟到的开始消息。
    local controller = self.RopeController
    if self.SdfRopeArrival == arrival and UE.IsValid(controller) and UE.IsValid(pawn)
        and not controller:IsLocalController() then
        UnrealNetwork.CallUnrealRPC(controller,controller,"RPC_BeginSdfRopeRise",arrival.serial,
            arrival.attempt,landing.Z,terrain,ropePosition.X,ropePosition.Y,input,riseSpeed,pawn)
    end
end

-- 仅供返程交互使用，悬停不限时，仅检查异常中断。
function YXRopeClimbingComponent:UpdateSdfRopeArrival(arrival)
    if not UGCGameSystem.IsServer() then return end
    if self.SdfRopeArrival ~= arrival then return end
    local pawn = self:GetOwner()
    if pawn ~= arrival.pawn or not Rope.GetBySerial(arrival.serial) or self.RopeController:IsGameplayPawnDead(pawn) then
        self:AbortSdfRopeArrival(arrival,"interrupted")
        return
    end
end

-- 仅供返程交互使用，被打断时中止上升并恢复输入。
function YXRopeClimbingComponent:AbortSdfRopeArrival(arrival,reason,position)
    if not UGCGameSystem.IsServer() then return end
    if self.SdfRopeArrival ~= arrival then return end
    self:ClearSdfRopeArrival()
    self:NotifySdfRopeRiseEnd(arrival.attempt,position)
    self:ReportSdfRopeHold(arrival.serial,reason)
end

-- 陷阱已验证捕获落点，直接恢复碰撞并结束攀爬，不等待下落，也不结算返程。
function YXRopeClimbingComponent:DetachForTrap()
    do return end
    if not UGCGameSystem.IsServer() then return end
    local attempt = self.SdfRopeActiveAttempt
    if not attempt then return end
    self:ClearSdfRopeArrival()
    self:NotifySdfRopeRiseEnd(attempt)
end

-- 通用受击入口。返回 true 表示已接管后续动作，脱困时等恢复地形碰撞后再调用。
function YXRopeClimbingComponent:InterruptClimbing(onReleased)
    do return false end
    if not UGCGameSystem.IsServer() then return false end
    local arrival = self.SdfRopeArrival
    if not arrival and not self.SdfRopeFall then return false end
    local pawn = self:GetOwner()
    if not UE.IsValid(pawn) or not UE.IsValid(self.RopeController)
        or self.RopeController:IsGameplayPawnDead(pawn) then return false end
    if arrival then
        if arrival.pawn ~= pawn then return false end
        if not self.SdfRopeJump and Query.IntersectsCapsule(arrival.terrain, pawn, pawn:K2_GetActorLocation()) then
            self:ReleaseSdfRopeArrival(arrival)
        else
            -- 不发送落点，避免客户端用旧位置和 StopMovementImmediately 覆盖击飞。
            self:AbortSdfRopeArrival(arrival, "interrupted")
        end
    end
    if self.SdfRopeFall then
        if onReleased then self.SdfRopeFall.onReleased = onReleased end
    elseif onReleased then
        onReleased()
    end
    return true
end

-- 仅供返程交互使用。松手后由服务端决定直接结束还是进入脱困下落。
function YXRopeClimbingComponent:ReleaseSdfRopeArrival(arrival)
    do return end
    if not UGCGameSystem.IsServer() then return end
    local pawn = self:GetOwner()
    if pawn ~= arrival.pawn or self.RopeController:IsGameplayPawnDead(pawn) then
        self:AbortSdfRopeArrival(arrival,"interrupted")
        return
    end
    local location = pawn:K2_GetActorLocation()
    if not Query.IntersectsCapsule(arrival.terrain,pawn,location) then
        self:AbortSdfRopeArrival(arrival,"released",location)
        return
    end

    self:ClearSdfRopeArrival()
    local fall = self:BeginSdfRopeFall(arrival.terrain)
    if not fall then
        self:FinishSdfRopeFall(arrival,pawn,true)
        return
    end
    fall.arrival = arrival
    fall.deadline = KismetSystemLibrary.GetGameTimeInSeconds(self.RopeController) + ropeRiseMargin
        + math.max(0,location.Z-arrival.start.Z)/ropeFallGraceSpeed
    if not self.RopeController:IsLocalController() then
        UnrealNetwork.CallUnrealRPC(self.RopeController,self.RopeController,"RPC_BeginSdfRopeFall",arrival.terrain,arrival.attempt)
    end
end

-- 仅供返程交互使用。传送后复核实际位置和体素净空。
function YXRopeClimbingComponent:TryTeleportSdfRopePawn(pawn,terrain,landing)
    if not UGCGameSystem.IsServer() then return end
    UGCPlayerControllerSystem.TeleportTo(self.RopeController,landing.X,landing.Y,landing.Z)
    local position = pawn:K2_GetActorLocation()
    local errorSquared = (position.X-landing.X)^2 + (position.Y-landing.Y)^2 + (position.Z-landing.Z)^2
    if errorSquared <= 25 and not Query.IntersectsCapsule(terrain,pawn,position) then return position end
end

-- 仅供返程交互使用。脱困失败时先尝试起爬点，未落稳再搜索备用落点。
function YXRopeClimbingComponent:FinishSdfRopeFall(arrival,pawn,bFallback)
    if not UGCGameSystem.IsServer() then return end
    local onReleased = self.SdfRopeFall and self.SdfRopeFall.onReleased
    self:ClearSdfRopeRise()
    local position
    if bFallback then
        local start = arrival.start
        if not Query.IntersectsCapsule(arrival.terrain,pawn,start) then
            position = self:TryTeleportSdfRopePawn(pawn,arrival.terrain,start)
        end
        if not position then
            local actor = Rope.GetBySerial(arrival.serial)
            local landing = actor and self:FindPlayerLanding(actor,pawn,arrival.landing)
            if landing then position = self:TryTeleportSdfRopePawn(pawn,arrival.terrain,landing) end
        end
    end
    local bFallbackApplied = position ~= nil
    position = position or pawn:K2_GetActorLocation()
    local bClear = bFallbackApplied or not Query.IntersectsCapsule(arrival.terrain,pawn,position)
    self:NotifySdfRopeRiseEnd(arrival.attempt,bClear and position or nil)
    if bClear and onReleased then onReleased() end
    if not bClear then self:ReportSdfRopeHold(arrival.serial,"release_fallback_blocked") end
end

-- 专服与当前角色的客户端各执行一次。保留攀爬轮次，松手请求不能取消已经起跳的返程。
function YXRopeClimbingComponent:BeginRopeJump(attempt,velocity)
    do return false end
    local pawn,rise = self:GetOwner(),self.SdfRopeRise
    if not rise or rise.attempt ~= attempt or self.SdfRopeActiveAttempt ~= attempt
        or pawn ~= self.SdfRopeFlightPawn or not UE.IsValid(pawn) then return false end
    local movement = pawn.STCharacterMovement
    if not UE.IsValid(movement) or not pawn.LaunchCharacter then return false end
    self.SdfRopeRise = nil
    self.SdfRopeJump = {started=KismetSystemLibrary.GetGameTimeInSeconds(self.RopeController), bAirPose=true}
    pawn:SetRopeClimbing(false,nil,true)
    -- 持续按住前进也不能在空中改变服务器选定的避陷阱方向。
    if self.RopeController:IsLocalController() and self.RopeController.SetIgnoreMoveInput then
        self.SdfRopeJump.controller = self.RopeController
        self.RopeController:SetIgnoreMoveInput(true)
    end
    movement:StopMovementImmediately()
    movement:SetMovementMode(EMovementMode.MOVE_Falling,0)
    pawn:LaunchCharacter(velocity,true,true)
    return true
end

-- 仅供本组件使用。真实落地后再解除地下限制，受击和陷阱可以在空中打断本轮。
function YXRopeClimbingComponent:UpdateRopeJump(arrival,jump)
    if not UGCGameSystem.IsServer() then return end
    local pawn = self:GetOwner()
    local actor = Rope.GetBySerial(arrival.serial)
    if pawn ~= arrival.pawn or self.RopeController:IsGameplayPawnDead(pawn) or not UE.IsValid(actor) then
        self:AbortSdfRopeArrival(arrival,"interrupted")
        return
    end
    local elapsed = KismetSystemLibrary.GetGameTimeInSeconds(self.RopeController)-jump.started
    local movement = pawn.STCharacterMovement
    if not UE.IsValid(movement) or elapsed > 2 then
        self:AbortSdfRopeArrival(arrival,"jump_timeout")
    elseif movement:IsMovingOnGround() then
        local location = pawn:K2_GetActorLocation()
        if not Landing.IsSurfaceArrival(arrival.terrain,pawn,location) then
            self:AbortSdfRopeArrival(arrival,"jump_off_surface")
            return
        end
        self:FinishRopeReturn(arrival,actor,nil,"jump_landed")
    end
end

-- 仅供专服返程使用。手持物变化时才查一次，避免每帧遍历场上的宝物。
function YXRopeClimbingComponent:CheckTreasurePassage(arrival, bLeaving)
    do return end
    if not UGCGameSystem.IsServer() then return end
    if not arrival or not arrival.entryZ then return end
    local pawn, terrain, pc = arrival.pawn, arrival.terrain, self.RopeController
    if not UE.IsValid(terrain) or not UE.IsValid(pawn) or not UE.IsValid(pc) then return end
    local component = pc.YXOriginalTreasureComponent
    if not UE.IsValid(component) then return end
    -- 下降再拾取可能发生在两次上升检查之间，不能只依赖是否空手或 Actor 是否变化。
    local serial = component.WorldPickupSerial
    if arrival.bPassageChecked and arrival.pickupSerial == serial then return end
    local bCarrying = pawn.bCarryingOriginalTreasure == true
    if arrival.pickupSerial ~= serial or arrival.bCarrying ~= bCarrying or (arrival.item and
        (not UE.IsValid(arrival.item) or arrival.item:GetAttachParentActor() ~= pawn)) then
        arrival.pickupSerial, arrival.bCarrying, arrival.bPassageChecked = serial, bCarrying, false
        arrival.item, arrival.itemRadius, arrival.itemHeight = component:GetHeldPassageSize(pawn)
        if arrival.itemRadius then Query.GetPassageRadius(terrain,arrival.serial,3,arrival.itemRadius) end
    end
    local item = arrival.item
    if not arrival.itemRadius or not UE.IsValid(item) or item:GetAttachParentActor() ~= pawn then return end
    if not bLeaving then
        local p = pawn:K2_GetActorLocation()
        local top = Vector.New(p.X,p.Y,p.Z+arrival.itemHeight)
        if KismetMathLibrary.InverseTransformLocation(terrain:GetTransform(),top).Z < arrival.entryZ then return end
    end
    if not item:CanDropInWorld() then return end
    local size = item:GetPassageRadius()
    if not size then return end
    local radius,bFree,path,limit,areaMax = Query.GetPassageRadius(terrain,arrival.serial,3,size)
    arrival.bPassageChecked = true
    local result = not radius and "unbound" or bFree and "free" or "pass"
    if radius and not bFree and size > radius then
        -- 先按绳底寻找安全落点，再由宝物所属区域决定守卫是否回收。
        local bDropped = component:ForceDropOriginalTreasure(pawn,pawn:K2_GetActorLocation(),true)
        result = bDropped and "dropped" or "drop_failed"
        if bDropped and UE.IsValid(pc.YXWidgetMangerComponent) then
            pc.YXWidgetMangerComponent:ShowTipsUI_Server("宝物超过洞口大小，已掉落")
        end
    end
    if UGCGameSystem.IsDebug() == true then
        ugcprint(string.format("[OLA] type=event module=SdfPassage side=server event=check rope=%s attempt=%s treasure_cm=%.2f radius_cm=%.2f limit_cm=%.2f area_max_cm=%.2f result=%s",
            tostring(arrival.serial),tostring(arrival.attempt),size,radius or -1,limit or 0,areaMax or 0,result))
        if path then
            local points = {}
            for i=1,math.min(16,#path) do
                local v = path[i]
                local p = KismetMathLibrary.TransformLocation(terrain:GetTransform(),Vector.New(v[1],v[2],v[3]))
                points[i] = string.format("%.1f,%.1f,%.1f,%.1f",p.X,p.Y,p.Z,v[4])
            end
            UnrealNetwork.CallUnrealRPC(pc,pc,"RPC_ShowPassage",table.concat(points,";"),size,radius or -1,result)
        end
    end
end

-- 传送可能清空加速度。专服从角色移动取输入，主控端用本地世界方向。
local function ReadExitInput(pawn, controller, rise)
    local movement = pawn.STCharacterMovement
    local zero = Vector.New(0,0,0)
    if not rise or rise.bStopped or not UE.IsValid(movement) or not UE.IsValid(controller)
        or pawn:IsMoveInputIgnored() then return zero end
    if not controller:IsLocalController() then
        local accel, limit = movement:GetCurrentAcceleration(), movement:GetMaxAcceleration()
        if not accel or not (limit > 0) then return zero end
        return Vector.New(accel.X/limit,accel.Y/limit,0)
    end
    local touched = controller:IsJoystickTouched()
    if touched ~= true and touched ~= 1 then
        if rise.axis and rise.axis.bTouched then return zero end
        local x,y = pawn.MoveRightInputValue or 0,pawn.MoveForwardInputValue or 0
        if x == 0 and y == 0 and rise.direction == 0 then return zero end
        if x ~= 0 or y ~= 0 then
            local yaw = math.rad(controller:GetControlRotation().Yaw)
            local c,s = math.cos(yaw),math.sin(yaw)
            return Vector.New(y*c-x*s,y*s+x*c,0)
        end
    end
    return pawn:GetLastMovementInputVector() or zero
end

-- 仅供返程交互使用。重查安全落点，上方有实体或弧线受阻时保留原传送路径。
function YXRopeClimbingComponent:CompleteSdfRopeArrival(arrival,reason)
    do return end
    if not UGCGameSystem.IsServer() then return end
    if self.SdfRopeArrival ~= arrival or self.SdfRopeJump then return end
    local pawn, actor = self:GetOwner(), Rope.GetBySerial(arrival.serial)
    if pawn ~= arrival.pawn or self.RopeController:IsGameplayPawnDead(pawn) or not UE.IsValid(actor) then
        self:AbortSdfRopeArrival(arrival,"interrupted")
        return
    end
    local landing, landingReason = self:FindPlayerLanding(actor,pawn,arrival.landing)
    if not landing then
        self:ReportSdfRopeHold(arrival.serial,landingReason)
        self:ReleaseSdfRopeArrival(arrival)
        return
    end
    if arrival.entryZ then self:CheckTreasurePassage(arrival,true) end
    local rise = self.SdfRopeRise
    if reason == "server_arrived" and rise then
        local velocity,result = Landing.PlanJump(arrival.terrain,pawn,pawn:K2_GetActorLocation(),landing,rise.riseSpeed)
        if velocity and self:BeginRopeJump(arrival.attempt,velocity) then
            local pc = self.RopeController
            if not pc:IsLocalController() then
                UnrealNetwork.CallUnrealRPC(pc,pc,"RPC_BeginSdfRopeJump",arrival.attempt,velocity.X,velocity.Y,velocity.Z)
            end
            self:ReportSdfRopeHold(arrival.serial,"jump_started")
            return
        end
        reason = velocity and "jump_unavailable" or result
    end
    local exitInput = ReadExitInput(pawn,self.RopeController,rise)
    local forward = exitInput.X^2+exitInput.Y^2 > inputDeadZone^2 and exitInput or self:GetLandingDirection(arrival.terrain)
    local flat = Landing.MakeFlatFilter(arrival.terrain,pawn,actor:K2_GetActorLocation(),forward)
    if not flat(landing) then
        landing = self:FindPlayerLanding(actor,pawn,arrival.landing,flat) or landing
    end
    local position = self:TryTeleportSdfRopePawn(pawn,arrival.terrain,landing)
    if self.SdfRopeArrival ~= arrival then return end
    if not position then
        self:ReportSdfRopeHold(arrival.serial,"landing_not_applied")
        self:ReleaseSdfRopeArrival(arrival)
        return
    end
    self:FinishRopeReturn(arrival,actor,position,"teleport_"..reason,exitInput)
end

-- 仅供本组件使用。只有传送需要同步终点，正常跳跃交给角色移动组件落地。
function YXRopeClimbingComponent:FinishRopeReturn(arrival,actor,position,result,exitInput)
    do return end
    if not UGCGameSystem.IsServer() then return end
    if self.SdfRopeArrival ~= arrival then return end
    if UE.IsValid(arrival.pawn) then arrival.pawn.RopeTerrainId = 0 end
    self:ClearSdfRopeArrival()
    self:NotifySdfRopeRiseEnd(arrival.attempt,position,exitInput)
    self:ReportSdfRopeHold(arrival.serial,result)
    Rope.Notify("returned",actor,tonumber(UGCGameSystem.GetPlayerKeyByPlayerController(self.RopeController)))
    local sound = UE.IsValid(actor) and actor.ReturnSound
    local soundPath = UE.IsValid(sound) and UGCObjectUtility.GetObjectPathName(sound)
    if soundPath then UnrealNetwork.CallUnrealRPC(self.RopeController,self.RopeController,"RPC_PlaySdfRopeReturnSound",soundPath) end
end

-- 仅供本组件使用。S2C 通知原控制器结束攀爬，控制器已销毁时只恢复本端移动。
function YXRopeClimbingComponent:NotifySdfRopeRiseEnd(attempt,position,exitInput)
    do return end
    if not UGCGameSystem.IsServer() then return end
    local controller = self.RopeController
    self:ClearSdfRopeRise(exitInput)
    if not UE.IsValid(controller) or controller:IsLocalController() then return end
    if position then
        UnrealNetwork.CallUnrealRPC(controller,controller,"RPC_EndSdfRopeRise",attempt,position.X,position.Y,position.Z,exitInput ~= nil)
    else
        UnrealNetwork.CallUnrealRPC(controller,controller,"RPC_EndSdfRopeRise",attempt)
    end
end

-- S2C：按服务端世界坐标结束返程，避免依赖客户端未解析的区块移动基座。
function YXRopeClimbingComponent:ApplyRiseEnd(attempt,x,y,z,bLanded)
    do return end
    if UGCGameSystem.IsServer() then return end
    if self.SdfRopeActiveAttempt ~= attempt then return end
    local pawn = self:GetOwner()
    local exitInput
    if x and UE.IsValid(pawn) and pawn == self.SdfRopeFlightPawn then
        local movement = pawn.STCharacterMovement
        if bLanded == true or bLanded == 1 then
            exitInput = ReadExitInput(pawn,self.RopeController,self.SdfRopeRise)
        elseif UE.IsValid(movement) then
            movement:StopMovementImmediately()
        end
        pawn:K2_SetActorLocation(Vector.New(x,y,z),false,nil,true)
        if self.SdfRopeActiveAttempt ~= attempt then return end
    end
    self:ClearSdfRopeRise(exitInput)
end

-- 只改变移动扫掠，不改 Pawn 通道、受击查询或场景碰撞。记录已有忽略项，退出时保留。
function YXRopeClimbingComponent:SetRopePeer(other,bIgnore)
    local peers = self.RopePeers
    if not bIgnore then
        if not peers then return end
        local capsule = peers[other]
        peers[other] = nil
        if capsule and UE.IsValid(capsule) and UE.IsValid(other) then capsule:IgnoreActorWhenMoving(other,false) end
        return
    end
    if peers and peers[other] ~= nil then return end
    local capsule = self:GetOwner().CapsuleComponent
    if not UE.IsValid(capsule) then return end
    peers = peers or {}
    self.RopePeers = peers
    for _,actor in ipairs(capsule:CopyArrayOfMoveIgnoreActors() or {}) do
        if actor == other then peers[other] = false return end
    end
    capsule:IgnoreActorWhenMoving(other,true)
    peers[other] = capsule
end

-- 仅供本组件使用。双方同时攀爬时，最后一人离绳才恢复这对角色的移动碰撞。
function YXRopeClimbingComponent:RefreshRopePeers(pawn,dt)
    self.PeerRefresh = (self.PeerRefresh or 0) - dt
    if self.PeerRefresh > 0 then return end
    self.PeerRefresh = 0.25
    for _,other in pairs(UGCGameSystem.GetAllPlayerPawn() or {}) do
        if other ~= pawn and UE.IsValid(other) and UE.IsValid(other.YXRopeClimbingComponent) then
            self:SetRopePeer(other,true)
            other.YXRopeClimbingComponent:SetRopePeer(pawn,true)
        end
    end
end

-- 仅供本组件使用。松手、受击、角色切换和销毁都走同一清理路径。
function YXRopeClimbingComponent:RestoreRopePeers()
    if not self.PeerRefresh then return end
    self.PeerRefresh = nil
    local pawn = self:GetOwner()
    for other in pairs(self.RopePeers or {}) do
        local peer = UE.IsValid(other) and other.YXRopeClimbingComponent
        if not peer or not UE.IsValid(peer) or not peer.PeerRefresh then
            self:SetRopePeer(other,false)
            if peer and UE.IsValid(peer) and pawn then peer:SetRopePeer(pawn,false) end
        end
    end
end

-- 仅供本组件使用。禁攻随返程轮次持有，起跳或脱困时停播爬绳动画不提前解锁。
function YXRopeClimbingComponent:BlockRopeAttacks(pawn)
    if not UGCGameSystem.IsServer() or self.RopeAttackTags then return end
    self.RopeAttackTags = {}
    for _,name in ipairs(ropeAttackStates) do
        local tag = UGCGameplayTagSystem.RequestGameplayTag(name)
        if tag and UGCGameplayTagSystem.IsValidTag(tag) then
            self.RopeAttackTags[#self.RopeAttackTags+1] = tag
            UGCPersistEffectSystem.SetDynamicStateDisabled(pawn,tag,true,true)
        end
    end
end

-- 仅供返程交互使用，进入上升状态并锁定移动输入（双端各自驱动）。
function YXRopeClimbingComponent:BeginSdfRopeRise(serial,attempt,targetZ,terrain,ropeX,ropeY,input,riseSpeed)
    do return end
    if self:IsUsingRope() then self:ClearSdfRopeRise() end
    local pawn = self:GetOwner()
    if not UE.IsValid(pawn) then return end
    local movement = pawn.STCharacterMovement
    if UE.IsValid(movement) then
        movement:StopMovementImmediately()
        movement:SetMovementMode(EMovementMode.MOVE_Flying,0)
    end
    self.RopePath = nil
    self.RopeLastGroundZ, self.bRopeWasAirborne = nil, nil
    self.SdfRopeActiveAttempt, self.SdfRopeFlightPawn = attempt,pawn
    self:BlockRopeAttacks(pawn)
    if UE.IsValid(self.RopeController) then self.RopeController:InterruptShovelSwing(pawn) end
    if self.SdfRopeActiveAttempt ~= attempt or not UE.IsValid(pawn) then return end
    self:RefreshRopePeers(pawn,0)
    local startZ = pawn:K2_GetActorLocation().Z
    pawn:K2_SetActorLocation(Vector.New(ropeX,ropeY,startZ),false,nil,true)
    if self.SdfRopeActiveAttempt ~= attempt or not UE.IsValid(pawn) then return end
    local rise = {serial=serial,attempt=attempt,targetZ=targetZ,terrain=terrain,
        riseSpeed=riseSpeed, bounds=Query.GetCapsuleBounds(terrain,pawn),plannedZ=startZ,lastZ=startZ,
        lastUpdateAt=KismetSystemLibrary.GetGameTimeInSeconds(self.RopeController)}
    self.SdfRopeRise, self.RopeMovementBackup = rise,rise
    rise.actor = self:GetCurrentRope()
    YXRopeClimbingComponent.ApplyRopeInput(rise,pawn,input,0)
    -- 保留原始移动输入，只禁掉飞行模式本身产生的位移。
    if UE.IsValid(movement) then
        rise.maxFlySpeed = movement.MaxFlySpeed
        movement.MaxFlySpeed = 0
    end
    if not UGCGameSystem.IsServer() then
        local entry = self.RopeExcluded and self.RopeExcluded[serial]
        if entry then entry.request = nil end
        rise.axis = entry and entry.axis or {}
        rise.bJumpHeld = YXRopeClimbingComponent.RopeJumpPressed(pawn)
    end
end

function YXRopeClimbingComponent:ApplyFall(terrain,attempt)
    do return end
    if UGCGameSystem.IsServer() then return end
    if self.SdfRopeActiveAttempt == attempt and self.SdfRopeRise then self:BeginSdfRopeFall(terrain) end
end

-- 仅供返程交互使用。只在当前角色上临时忽略目标地形的区块，其他碰撞仍生效。
function YXRopeClimbingComponent:BeginSdfRopeFall(terrain)
    do return end
    local pawn = self:GetOwner()
    if not UE.IsValid(pawn) then return end
    local capsule, movement = pawn.CapsuleComponent, pawn.STCharacterMovement
    if not UE.IsValid(movement) then return end
    local added = VoxelRuntime.IgnoreTerrainCollision(terrain,capsule)
    if not added then return end
    self.SdfRopeRise = nil
    self.SdfRopeFall = {pawn=pawn,capsule=capsule,ignored=added}
    pawn:SetRopeClimbing(false)
    movement:StopMovementImmediately()
    movement:SetMovementMode(EMovementMode.MOVE_Falling,0)
    return self.SdfRopeFall
end

-- 仅供返程交互使用，离开体素后恢复角色碰撞和移动输入。
function YXRopeClimbingComponent:ClearSdfRopeRise(exitInput)
    self:RestoreRopePeers()
    local fall, pawn, stats = self.SdfRopeFall, self.SdfRopeFlightPawn, self.RopeMovementBackup
    if stats and UE.IsValid(pawn) and UE.IsValid(stats.actor) and UE.IsValid(self.RopeController) then
        local info = stats.actor.SdfRopeInfo
        if info then
            self.RopeExcluded = self.RopeExcluded or {}
            self.RopeExcluded[stats.serial] = {
                actor=stats.actor,
                extra=info.rearmExtra or 50,
                rearmAt=KismetSystemLibrary.GetGameTimeInSeconds(self.RopeController)+(info.rearmDelay or 3)
            }
        end
    end
    local controller = self.SdfRopeJump and self.SdfRopeJump.controller
    if UE.IsValid(controller) then controller:SetIgnoreMoveInput(false) end
    self.SdfRopeJump = nil
    self.SdfRopeRise, self.SdfRopeFall, self.RopeMovementBackup = nil,nil,nil
    if UE.IsValid(pawn) then pawn:SetRopeClimbing(false) end
    self.SdfRopeActiveAttempt, self.SdfRopeFlightPawn = nil, nil
    local tags = self.RopeAttackTags
    self.RopeAttackTags = nil
    if tags and UGCGameSystem.IsServer() and UE.IsValid(pawn) then
        for _,tag in ipairs(tags) do
            UGCPersistEffectSystem.SetDynamicStateDisabled(pawn,tag,false,false)
        end
    end
    local movement = UE.IsValid(pawn) and pawn.STCharacterMovement
    if stats and stats.maxFlySpeed and movement and UE.IsValid(movement) then movement.MaxFlySpeed = stats.maxFlySpeed end
    if exitInput and UE.IsValid(movement) then
        movement:SetMovementMode(EMovementMode.MOVE_Walking,0)
        local x,y = exitInput.X,exitInput.Y
        local length = math.sqrt(x*x+y*y)
        local scale = length > inputDeadZone and movement:GetMaxSpeed()/math.max(1,length) or 0
        movement.Velocity = Vector.New(x*scale,y*scale,0)
    elseif UE.IsValid(movement) and movement.MovementMode == EMovementMode.MOVE_Flying then
        movement:SetMovementMode(EMovementMode.MOVE_Falling,0)
    end
    if fall then VoxelRuntime.RestoreTerrainCollision(fall.capsule,fall.ignored) end
end

-- 仅供 Pawn Tick 使用，服务端确认胶囊脱离体素后才解除下落状态。
function YXRopeClimbingComponent:UpdateSdfRopeFall(fall)
    if not UGCGameSystem.IsServer() then return end
    local pawn, arrival = self:GetOwner(), fall.arrival
    if pawn ~= fall.pawn or self.RopeController:IsGameplayPawnDead(pawn) then
        self:NotifySdfRopeRiseEnd(arrival.attempt)
        return
    end
    local location = pawn:K2_GetActorLocation()
    if not Query.IntersectsCapsule(arrival.terrain,pawn,location) then
        self:FinishSdfRopeFall(arrival,pawn,false)
    elseif location.Z <= arrival.start.Z or KismetSystemLibrary.GetGameTimeInSeconds(self.RopeController) >= fall.deadline then
        self:FinishSdfRopeFall(arrival,pawn,true)
    end
end

function YXRopeClimbingComponent:OnRopeAction(action,bIsRelease)
    do return end
    if UGCGameSystem.IsServer() then return end
    local rise = self.SdfRopeRise
    if rise and action == EInputActionType.InputAction_Jump and not bIsRelease then
        rise.bJumpRequested = true
    end
end

-- 仅供本组件使用。
function YXRopeClimbingComponent:UpdateRopeInput(rise,pawn)
    do return end
    if UGCGameSystem.IsServer() then return end
    local bJump = YXRopeClimbingComponent.RopeJumpPressed(pawn)
    local bRelease = rise.bJumpRequested or (bJump and not rise.bJumpHeld)
    rise.bJumpHeld = bJump
    local input,turn = YXRopeClimbingComponent.ReadRopeInput(self.RopeController,pawn,rise.axis,false,rise.lastUpdateAt)
    if not bRelease and input == rise.direction and turn == rise.turn then return end
    local game = UGCGameSystem.GetGameState()
    local net = UE.IsValid(game) and game.YX_RPCComponent
    if not UE.IsValid(net) then return end
    if bRelease then
        rise.bStopped = true
        pawn:SetRopeClimbing(false)
        net:SendToServerWithKey("C2S_RopeInput","release",rise.serial,rise.attempt,0,0)
        return
    end
    YXRopeClimbingComponent.ApplyRopeInput(rise,pawn,input,turn)
    net:SendToServerWithKey("C2S_RopeInput","move",rise.serial,rise.attempt,input,turn)
end

-- 仅供本组件在专服使用。分帧计算与上绳结算共用同一根绳，客户端只接收自己可见的整数半径。
function YXRopeClimbingComponent:UpdatePassageHint(dt,pc,pawn)
    do return end
    local zone = pawn.RopeTerrainId or 0
    local old = pc.PassageHint
    if zone <= 0 then
        self.PassageRope, self.PassageItem, self.PassageRefresh = nil,nil,nil
        if old and old.zone ~= 0 then pc.PassageHint = {zone=0} end
        return
    end
    self.PassageRefresh = (self.PassageRefresh or 0)-dt
    if self.PassageRefresh > 0 then return end
    self.PassageRefresh = arrivalCheckInterval
    local actor = self.PassageRope
    local info = UE.IsValid(actor) and actor.SdfRopeInfo
    if not info or info.zone ~= zone then
        self.PassageRope, self.PassageItem = nil,nil
        if old and old.zone ~= 0 then pc.PassageHint = {zone=0} end
        return
    end
    -- 换宝物、掉落或入包后不能沿用旧物尺寸。只在持有对象变化时重新查背包组件。
    local size
    if pawn.bCarryingOriginalTreasure and (pc.HeldOriginalTreasureSlot or 0) == 0 then
        local item = self.PassageItem
        if UE.IsValid(item) and item:GetAttachParentActor() == pawn and item:CanDropInWorld() then
            size = item:GetPassageRadius()
        elseif UE.IsValid(pc.YXOriginalTreasureComponent) then
            self.PassageItem,size = pc.YXOriginalTreasureComponent:GetHeldPassageSize(pawn)
        end
    else
        self.PassageItem = nil
    end
    local radius,bFree = Query.PeekPassageRadius(actor.SdfRopeTerrain,info.serial,size)
    if not radius then
        if old and old.zone ~= 0 then pc.PassageHint = {zone=0} end
        return
    end
    local treasure = size and math.ceil(size) or 0
    local hole = math.floor(radius)
    if size and size <= radius then hole = math.max(hole,treasure) end
    if bFree then hole = 0 end
    if old and old.zone == zone and old.hole == hole and old.treasure == treasure and old.bFree == bFree then return end
    pc.PassageHint = {zone=zone,hole=hole,treasure=treasure,bFree=bFree}
end

-- 复用 Pawn Tick。远端模拟角色只消费动画复制，不重复扫描或驱动移动。
function YXRopeClimbingComponent:UpdateClimbing(dt,controller)
    do return end
    local pawn = self:GetOwner()
    if not UE.IsValid(controller) or not UE.IsValid(pawn)
        or (not UGCGameSystem.IsServer() and controller ~= UGCGameSystem.GetLocalPlayerController())
        or UGCGameSystem.GetPlayerPawnByPlayerController(controller) ~= pawn then
        if self.RopeController then self:ResetClimbing() end
        -- 远端角色不驱动攀爬，只让本地移动也能经过正在爬绳的队友。
        if not UGCGameSystem.IsServer() and UE.IsValid(pawn) and (pawn.RopeAnimState == 1 or pawn.RopeAnimState == 2)
            and pawn ~= UGCGameSystem.GetLocalPlayerPawn() then
            self:RefreshRopePeers(pawn,dt)
        elseif self.PeerRefresh then
            self:RestoreRopePeers()
        end
        return
    end
    self:BindController(controller)
    if UGCGameSystem.IsServer() and (self.PassageRope or (controller.PassageHint and controller.PassageHint.zone ~= 0)) then
        self:UpdatePassageHint(dt,controller,pawn)
    end
    if self.PeerRefresh then self:RefreshRopePeers(pawn,dt) end
    local arrival = self.SdfRopeArrival
    local jump = self.SdfRopeJump
    if jump then
        -- LaunchCharacter 在下一次移动更新才生效。到顶点后只恢复原版下落姿势，不提前结束返程。
        if jump.bAirPose then
            local elapsed = KismetSystemLibrary.GetGameTimeInSeconds(controller) - jump.started
            if elapsed >= 0.90 or (elapsed >= 0.06 and pawn:GetVelocity().Z <= 0) then
                jump.bAirPose = nil
                pawn:SetRopeClimbing(false)
            end
        end
        if arrival then self:UpdateRopeJump(arrival,jump) end
        return
    end
    if arrival and UGCGameSystem.IsServer() then
        arrival.checkIn = (arrival.checkIn or arrivalCheckInterval) - dt
        if arrival.checkIn <= 0 then
            arrival.checkIn = arrivalCheckInterval
            self:UpdateSdfRopeArrival(arrival)
            if self.SdfRopeArrival ~= arrival then return end
        end
    end
    local fall = self.SdfRopeFall
    if fall then
        self:UpdateSdfRopeFall(fall)
        return
    end
    local rise = self.SdfRopeRise
    if not rise then
        if UGCGameSystem.IsServer() then
            self:TrackRopeGround(pawn)
        else
            self:CheckRopeEntry(dt)
        end
        return
    end
    if rise.bStopped then return end
    if pawn ~= self.SdfRopeFlightPawn then
        self:ClearSdfRopeRise()
        return
    end
    local now = KismetSystemLibrary.GetGameTimeInSeconds(self.RopeController)
    local deltaSeconds = math.max(0,now-rise.lastUpdateAt)
    rise.lastUpdateAt = now
    if not UGCGameSystem.IsServer() then self:UpdateRopeInput(rise,pawn) end
    if rise.bStopped then return end
    if rise.turn ~= 0 then pawn:UpdateRopeFacing(self.RopeController,rise.turn,deltaSeconds) end
    if rise.direction == 0 then
        rise.lastDirection = 0
        return
    end
    local location = pawn:K2_GetActorLocation()
    rise.lastZ = location.Z
    if rise.lastDirection ~= rise.direction then
        rise.plannedZ = location.Z
        rise.lastDirection = rise.direction
    end
    local z = rise.plannedZ + rise.direction*rise.riseSpeed*deltaSeconds
    if rise.direction > 0 then z = math.min(z,rise.targetZ) end
    local distance = z-location.Z
    local bBlocked = false
    if distance*rise.direction > 0 then
        if not rise.bounds then rise.bounds = Query.GetCapsuleBounds(rise.terrain,pawn) end
        local bNearTerrain = Query.MayIntersectVerticalSweep(rise.bounds,location,distance)
        if bNearTerrain and not Query.IsVerticalSweepReady(rise.terrain,rise.bounds,location,distance) then
            return
        end

        pawn:K2_SetActorLocation(Vector.New(location.X,location.Y,z),true,nil,false)
        -- 移动扫掠可同步触发陷阱，脱绳后不能再用旧的上升位置校正玩家。
        if self.SdfRopeRise~=rise then return end
        local after = pawn:K2_GetActorLocation()
        rise.lastZ = after.Z
        bBlocked = (z-after.Z)*rise.direction > ropeRiseTolerance
        if bBlocked then
            if bNearTerrain then
                if Query.IntersectsCapsule(rise.terrain,pawn,after) then
                    pawn:K2_SetActorLocation(location,false,nil,true)
                    rise.lastZ = pawn:K2_GetActorLocation().Z
                end
            end
        end
    end
    rise.plannedZ = bBlocked and rise.lastZ or z
    if rise.direction < 0 then
        if bBlocked and UGCGameSystem.IsServer() and self.SdfRopeArrival then
            self:ReleaseSdfRopeArrival(self.SdfRopeArrival)
        end
        return
    end
    -- 客户端始终接受反向和跳跃输入，结束由服务端确认。
    if not UGCGameSystem.IsServer() then return end
    local active = self.SdfRopeArrival
    if active and active.entryZ then
        self:CheckTreasurePassage(active,false)
    end
    if bBlocked then
        -- 只查实际停留点的胶囊。长帧中计划位移触及地形，不能证明玩家已爬到那里。
        if not rise.bounds or not Query.MayIntersectVerticalSweep(rise.bounds,pawn:K2_GetActorLocation(),0) then return end
    elseif rise.lastZ+ropeRiseTolerance < rise.targetZ then
        return
    end
    local arrival = self.SdfRopeArrival
    if arrival then self:CompleteSdfRopeArrival(arrival,bBlocked and "rise_blocked" or "server_arrived") end
end

return YXRopeClimbingComponent
