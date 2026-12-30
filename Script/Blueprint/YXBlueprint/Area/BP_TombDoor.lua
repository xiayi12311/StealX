---@class BP_TombDoor_C:AActor
---@field DoorMesh UStaticMeshComponent
---@field InnerBox UBoxComponent
---@field OuterBox UBoxComponent
---@field BlockBox UBoxComponent
---@field DefaultSceneRoot USceneComponent
---@field bDoorOpen boolean
--Edit Below--
local BP_TombDoor = { bDoorOpen = false }
BP_TombDoor.DoorMoveDuration = 0.5
BP_TombDoor.AnimInterval = 0.02

function BP_TombDoor:GetReplicatedProperties()
    return "bDoorOpen"
end

function BP_TombDoor:ReceiveBeginPlay()
    BP_TombDoor.SuperClass.ReceiveBeginPlay(self)
    self.Occupants = {}
    self.bDedicated = KismetSystemLibrary.IsDedicatedServer(self)
    local base = self.DoorMesh:K2_GetComponentLocation()
    self.DoorBaseX, self.DoorBaseY, self.DoorBaseZ = base.X, base.Y, base.Z
    local extent = self.BlockBox:GetScaledBoxExtent()
    self.bSlidingCover = extent.Z < math.min(extent.X,extent.Y)
    self.DoorTravel = extent.Z * 2
    if self.bSlidingCover then
        local right = self:GetActorRightVector()
        self.SlideX, self.SlideY = right.X, right.Y
        self.SinkDepth = self.DoorTravel
        self.DoorTravel = self.SinkDepth + extent.Y * 2
        self.InnerLength = self.InnerBox:GetScaledBoxExtent().X * 2
        self.CoverTopZ = self.BlockBox:K2_GetComponentLocation().Z + extent.Z
        self.RampBottomZ = self.InnerBox:K2_GetComponentLocation().Z - self.InnerBox:GetScaledBoxExtent().Z
        self.RampTopZ = self.OuterBox:K2_GetComponentLocation().Z + self.OuterBox:GetScaledBoxExtent().Z
    end
    self.bVisualReady = true
    self:SetVisualOpen(self.bDoorOpen, true)
    for _,box in ipairs({self.InnerBox,self.OuterBox}) do
        box.OnComponentBeginOverlap:Add(self.OnEnter,self)
        box.OnComponentEndOverlap:Add(self.OnLeave,self)
    end
end

-- 用各盒自己的坐标系，门旋转或缩放后仍以门板外表面为界。
local function Coordinates(box,pawn)
    local transform = UGCActorComponentUtility.GetSceneComponentWorldTransform(box)
    local location = pawn:K2_GetActorLocation()
    return KismetMathLibrary.InverseTransformLocation(transform,location),box:GetUnscaledBoxExtent(),location.Z
end

local function Inside(box,pawn,radius)
    local p,e = Coordinates(box,pawn)
    if not radius then return math.abs(p.X)<=e.X and math.abs(p.Y)<=e.Y and math.abs(p.Z)<=e.Z end
    local scaled = box:GetScaledBoxExtent()
    return math.abs(p.X)<=e.X*(1+radius/scaled.X) and math.abs(p.Y)<=e.Y*(1+radius/scaled.Y)
        and math.abs(p.Z)<=e.Z*(1+pawn.CapsuleComponent:GetScaledCapsuleHalfHeight()/scaled.Z)
end

local function SetPass(door,rec,allow)
    if rec.pass == allow then return end
    rec.pass = allow
    local pawn = rec.pawn
    if UE.IsValid(pawn) and UE.IsValid(pawn.CapsuleComponent) then
        pawn.CapsuleComponent:IgnoreActorWhenMoving(door,allow)
    end
end

local function SetRamp(rec,inside)
    if not rec.guard or rec.ramp == inside or not UE.IsValid(rec.pawn) then return end
    rec.ramp = inside
    local pawn = rec.pawn
    pawn.TombRampCount = math.max(0,(pawn.TombRampCount or 0) + (inside and 1 or -1))
    pawn:RefreshSpecialVolumeIgnore()
end

local function Release(door,rec)
    SetPass(door,rec,false)
    SetRamp(rec,false)
end

function BP_TombDoor:OnEnter(box,pawn,component)
    if not UE.IsValid(pawn) or component ~= pawn.CapsuleComponent then return end
    local guard = pawn.RefreshSpecialVolumeIgnore ~= nil and pawn.IsSdfRopeDead ~= nil
    local key
    if guard then
        key = UGCObjectUtility.GetObjectPathName(pawn)
    else
        if box ~= self.InnerBox then return end
        local p,e = Coordinates(self.BlockBox,pawn)
        if p.X >= 0 then return end
        if self.bSlidingCover and (p.Z >= -e.Z or not Inside(box,pawn,component:GetScaledCapsuleRadius())) then return end
        if not UGCGameSystem.IsServer() and pawn ~= UGCGameSystem.GetLocalPlayerPawn() then return end
        key = tonumber(UGCGameSystem.GetPlayerKeyByPlayerPawn(pawn))
        if not key or key <= 0 then return end
    end
    local rec = self.Occupants[key]
    if rec and rec.pawn ~= pawn then Release(self,rec) rec = nil end
    if not rec then
        rec = {pawn=pawn,guard=guard,pass=false,ramp=false}
        self.Occupants[key] = rec
    end
    self:RefreshPassages()
end

function BP_TombDoor:OnLeave(box,pawn,component)
    if UE.IsValid(pawn) and component == pawn.CapsuleComponent then self:RefreshPassages() end
end

function BP_TombDoor:NotifyTombExited(pawn,key,pc)
    if not UGCGameSystem.IsServer() then return end
    if UE.IsValid(pc.YXTrapComponent) then pc.YXTrapComponent:OnSurfaceRestored(key) end
    UGCGameSystem.GetGameState():GetTombExited():Broadcast(key,pawn,self)
end

-- 地表守卫只有在坡顶往地下目标寻路时才可下坡。
local function HasUndergroundTarget(pawn,top)
    local goal = pawn.RecoveryLocation
    if not goal and UE.IsValid(pawn.GuardianPawn) then goal = pawn.GuardianPawn:K2_GetActorLocation() end
    if not goal and pawn:IsReturningHome() then goal = pawn:GetHomeLocation() end
    return goal ~= nil and goal.Z < top
end

-- 忽略门碰撞后重叠列表可能提前清空，按胶囊位置判断离开和折返。
function BP_TombDoor:UpdateOccupant(key,rec)
    local pawn = rec.pawn
    if not UE.IsValid(pawn) or not UE.IsValid(pawn.CapsuleComponent) then return false end
    local pc
    if rec.guard then
        if pawn:IsSdfRopeDead() then return false end
    else
        pc = UGCGameSystem.GetPlayerControllerByPlayerPawn(pawn)
        if not UE.IsValid(pc) or pc:IsGameplayPawnDead(pawn)
            or UGCGameSystem.GetPlayerPawnByPlayerController(pc) ~= pawn then return false end
    end
    local p,e,z = Coordinates(self.BlockBox,pawn)
    local radius = pawn.CapsuleComponent:GetScaledCapsuleRadius()
    local extent = self.BlockBox:GetScaledBoxExtent()
    local clearance = e.X * (1 + radius / extent.X)
    local inner = Inside(self.InnerBox,pawn,radius)
    local crossing,sideExit
    if self.bSlidingCover then
        -- 两个触发盒高度不同，已获准的胶囊在整段坡道内都要穿过固定盖板。
        local half = pawn.CapsuleComponent:GetScaledCapsuleHalfHeight()
        local withinWidth = math.abs(p.Y)<=e.Y*(1+radius/extent.Y)
        local start = -clearance - self.InnerLength*e.X/extent.X
        crossing = p.X>=start and p.X<=clearance and withinWidth
            and z+half>=self.RampBottomZ and z-half<=self.RampTopZ
        sideExit = not withinWidth and p.X>=-e.X and p.X<=clearance
        if rec.guard then
            local nearby = crossing or Inside(self.OuterBox,pawn,radius)
            local atLip = p.X>=e.X*(1-radius/extent.X) and math.abs(p.Y)<=e.Y
            local allow = nearby and (inner or pawn:IsBelowSpecialVolume()
                or (rec.pass and p.X<=clearance and withinWidth)
                or (atLip and HasUndergroundTarget(pawn,self.CoverTopZ)))
            SetRamp(rec,allow)
            SetPass(self,rec,allow)
            return nearby
        end
    else
        crossing = math.abs(p.X)<=clearance and math.abs(p.Y)<=e.Y and math.abs(p.Z)<=e.Z
    end
    if rec.guard then
        local outer = Inside(self.OuterBox,pawn,radius)
        SetRamp(rec,inner or outer or crossing)
        SetPass(self,rec,inner or outer or crossing)
        return rec.pass
    end
    if p.X > clearance or sideExit then
        SetPass(self,rec,false)
        -- 高速跨过外盒或从坡顶侧边离开也要结算，地下折返不触发。
        if UGCGameSystem.IsServer() and ((self.bSlidingCover and p.Z>=e.Z)
            or (not self.bSlidingCover and Inside(self.OuterBox,pawn))) then
            self:NotifyTombExited(pawn,key,pc)
        end
        return false
    end
    if not inner and not crossing then return false end
    SetPass(self,rec,true)
    return true
end

function BP_TombDoor:RefreshPassages()
    if self.Refreshing or not self.Occupants then return end
    self.Refreshing = true
    local open = false
    for key,rec in pairs(self.Occupants) do
        if not self:UpdateOccupant(key,rec) then
            self.Occupants[key] = nil
            Release(self,rec)
        elseif rec.pass then
            open = true
        end
    end
    local monitoring = next(self.Occupants) ~= nil
    if UGCGameSystem.IsServer() and self.bDoorOpen ~= open then
        self.bDoorOpen = open
        self:ForceNetUpdate()
        self:SetVisualOpen(open,false)
    end
    if monitoring and not self.MonitorTimer then
        self.MonitorTimer,self.MonitorDelegate = UGCGameSystem.SetTimer(self,function()
            if UE.IsValid(self) then self:RefreshPassages() end
        end,BP_TombDoor.AnimInterval,true)
    elseif not monitoring and self.MonitorTimer then
        UGCGameSystem.ClearTimer(self,self.MonitorTimer)
        self.MonitorTimer,self.MonitorDelegate = nil,nil
    end
    self.Refreshing = false
end

function BP_TombDoor:OnRep_bDoorOpen()
    if not UGCGameSystem.IsServer() then self:SetVisualOpen(self.bDoorOpen,false) end
end

function BP_TombDoor:ReceiveEndPlay(reason)
    self:StopAnimTimer()
    if self.MonitorTimer then UGCGameSystem.ClearTimer(self,self.MonitorTimer) end
    for _,box in ipairs({self.InnerBox,self.OuterBox}) do
        if UE.IsValid(box) then
            box.OnComponentBeginOverlap:Remove(self.OnEnter,self)
            box.OnComponentEndOverlap:Remove(self.OnLeave,self)
        end
    end
    for _,rec in pairs(self.Occupants or {}) do Release(self,rec) end
    self.Occupants = nil
    BP_TombDoor.SuperClass.ReceiveEndPlay(self,reason)
end

function BP_TombDoor:ApplyVisualOffset()
    if not self.bVisualReady or not UE.IsValid(self.DoorMesh) or not self.DoorBaseX then return end
    local x,y,drop = self.DoorBaseX,self.DoorBaseY,self.VisualOffset or 0
    if self.bSlidingCover then
        -- 先沉入一层板厚，关门沿原路滑回再上浮。
        local slide = math.max(0,drop-self.SinkDepth)
        x,y,drop = x+self.SlideX*slide,y+self.SlideY*slide,drop-slide
    end
    self.DoorMesh:K2_SetWorldLocation(Vector.New(x,y,self.DoorBaseZ-drop),false,nil,true)
end

-- 双端本地表现：目标开度变化时在 DoorMoveDuration 内平滑开关。
function BP_TombDoor:SetVisualOpen(bOpen, bInstant)
    if self.bDedicated or not self.bVisualReady then return end
    local Target = bOpen and (self.DoorTravel or 0) or 0
    if bInstant then
        self.VisualOffset, self.AnimTargetOffset = Target, Target
        self:StopAnimTimer()
        self:ApplyVisualOffset()
        return
    end
    if self.AnimTimer then
        if self.AnimTargetOffset == Target then return end
    elseif math.abs((self.VisualOffset or 0) - Target) < 0.01 then
        self.VisualOffset, self.AnimTargetOffset = Target, Target
        self:ApplyVisualOffset()
        return
    end
    self.AnimStartOffset = self.VisualOffset or 0
    self.AnimTargetOffset = Target
    self.AnimStartTime = UGCGameSystem.GetTimeSeconds(self)
    self:EnsureAnimTimer()
end

function BP_TombDoor:EnsureAnimTimer()
    if self.AnimTimer then return end
    self.AnimTimer, self.AnimTimerDelegate = UGCGameSystem.SetTimer(self, function()
        if UE.IsValid(self) then self:TickDoorAnim() end
    end, BP_TombDoor.AnimInterval, true)
end

function BP_TombDoor:StopAnimTimer()
    if self.AnimTimer then
        UGCGameSystem.ClearTimer(self, self.AnimTimer)
        self.AnimTimer, self.AnimTimerDelegate = nil, nil
    end
end

function BP_TombDoor:TickDoorAnim()
    if self.bDedicated or not self.bVisualReady then self:StopAnimTimer() return end
    local Now = UGCGameSystem.GetTimeSeconds(self)
    local Elapsed = Now - (self.AnimStartTime or Now)
    local Duration = BP_TombDoor.DoorMoveDuration
    local T = Duration > 0 and Elapsed / Duration or 1
    if T > 1 then T = 1 end
    local S = T * T * (3 - 2 * T)
    self.VisualOffset = self.AnimStartOffset + (self.AnimTargetOffset - self.AnimStartOffset) * S
    self:ApplyVisualOffset()
    if T >= 1 then
        self.VisualOffset = self.AnimTargetOffset
        self:ApplyVisualOffset()
        self:StopAnimTimer()
    end
end

return BP_TombDoor
