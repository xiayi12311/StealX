---@class BP_SdfReturnRope_C:AActor
---@field RopeMesh UStaticMeshComponent
---@field HookMesh UStaticMeshComponent
---@field DefaultSceneRoot USceneComponent
---@field ReturnSound UAkAudioEvent
---@field RopeMeshOptions ULuaArrayHelper<FST_SdfRopeMeshEntry__pf3488295899>
--Edit Below--
local BP_SdfReturnRope = {}

local Rope = UGCGameSystem.UGCRequire("Script.Common.Rope.SdfRope")
local outlineThickness = 3
local outlineWhite = {R=1,G=1,B=1,A=1}
local outlineDistance = 2000
local outlineRefreshInterval = 0.2
-- 返程绳停用，保留旧代码但不执行初始化、客户端注册和描边。

function BP_SdfReturnRope:GetReplicatedProperties()
    return
end

function BP_SdfReturnRope:ReceiveBeginPlay()
    do return end
    if UGCGameSystem.IsServer() then return end
    if self.SdfRopeData then self:OnRep_SdfRopeData() end
    -- 玩家会走动，描边按距离定时重判。
    self.SdfRopeOutlineTimer, self.SdfRopeOutlineDelegate = UGCGameSystem.SetTimer(self,function()
        if not UE.IsValid(self.RopeRegistryOwner) then self:UpdateClientRegistry(true) end
        self:RefreshSdfRopeOutline()
    end,outlineRefreshInterval,true)
end

function BP_SdfReturnRope:InitializeSdfRope(serial, terrain, contact, variant, radius, top, minimum, length)
    do return end
    if not UGCGameSystem.IsServer() then return end
    self.SdfRopeTerrain = terrain
    self.SdfRopeReturnPoint = contact
    local extra = math.max(0,terrain.RopeRearmExtraRadiusCm)
    local delay = math.max(0,terrain.RopeRearmDelaySeconds)
    local info = {
        serial=serial,variant=variant,radius=radius,top=top,minimum=minimum,rearmExtra=extra,rearmDelay=delay,
        zone=terrain.SdfEntryZone and terrain.SdfEntryZone.id or 0,
        carry=math.max(1,terrain.RopeCarryRadiusMultiplier or 2),
        bSpeed=terrain.bRopeSpeedAssist == true, factor=math.max(0,terrain.RopeSpeedRadiusFactor or 0.25),
        maxExtra=math.max(0,terrain.RopeMaxExtraRadiusCm or 100),
        bApproach=terrain.bRopeRequireApproach == true,
        angle=math.max(0,math.min(90,terrain.RopeApproachAngleDeg or 45)),
        bCheckPath=terrain.bRopeCheckPath == true,
        nearDistance=math.max(0,terrain.RopeNearDistanceCm or 1000),
        nearTime=math.max(0,terrain.RopeNearScanSeconds or 0.05),
        farTime=math.max(0,terrain.RopeFarScanSeconds or 0.2)
    }
    self.SdfRopeInfo = info
    -- 前八项沿用原格式。每根绳只同步静态参数，实际半径按当前玩家单独计算。
    self.SdfRopeData = string.format("%d,%d,%.6f,%.6f,%.6f,%.6f,%.6f,%.6f,%d,%.6f,%d,%.6f,%.6f,%d,%.6f,%d,%.6f,%.6f,%.6f",
        serial,variant,radius,top,minimum,length or 0,extra,delay,info.zone,info.carry,info.bSpeed and 1 or 0,
        info.factor,info.maxExtra,info.bApproach and 1 or 0,info.angle,info.bCheckPath and 1 or 0,
        info.nearDistance,info.nearTime,info.farTime)
    UnrealNetwork.RepLazyProperty(self,"SdfRopeData")
    -- 单人 PIE 下客户端回调不一定触发，服务端也按档位与绳长设置一次外观。
    self:ApplySdfRopeVisual(variant,length)
    self:ForceNetUpdate()
end

--- 按档位设置网格，并按实际绳长拉伸。
function BP_SdfReturnRope:ApplySdfRopeVisual(variant, length)
    local _, mesh = Rope.GetMeshOption(self,variant)
    if type(mesh) == "string" then mesh = UE.LoadObject(mesh) end
    if not UE.IsValid(mesh) then return end
    self.RopeMesh:SetStaticMesh(mesh)
    -- 原绳索从局部负 X 延伸；钩爪跟随同一旋转。
    local rotation = UGCMathUtility.MakeRotFromX(Vector.New(0,0,1))
    self.RopeMesh:K2_SetRelativeRotation(rotation,false,nil,true)
    self.HookMesh:K2_SetRelativeRotation(rotation,false,nil,true)
    self.HookMesh:SetHiddenInGame(false,false)
    self.RopeMesh:SetHiddenInGame(false,false)
    self:ApplySdfRopeLength(length)
end

--- 网格资源比实际需要的绳长短时，沿长度方向拉伸到实际绳长，钩爪跟随绳底。
function BP_SdfReturnRope:ApplySdfRopeLength(length)
    if not length or length <= 0 then return end
    local extent = self.RopeMesh:GetBoundsBoxExtent()
    local meshLength = extent and extent.Z * 2 or 0
    if meshLength < 1 or meshLength >= length - 1 then return end
    local scale = length / meshLength
    self.RopeMesh:SetRelativeScale3D(Vector.New(scale,1,1))
    local hookLocation = self.HookMesh.RelativeLocation
    self.HookMesh:K2_SetRelativeLocation(Vector.New(hookLocation.X,hookLocation.Y,hookLocation.Z*scale),false,nil,true)
end

function BP_SdfReturnRope:OnRep_SdfRopeData()
    do return end
    if UGCGameSystem.IsServer() then return end
    local data = self.SdfRopeData
    if not data or data == "" then return end
    local parsed = {}
    for value in data:gmatch("[^,]+") do parsed[#parsed+1] = tonumber(value) end
    local serial,variant,radius,top,minimum,length = table.unpack(parsed)
    if not minimum or not variant then return end
    self:ApplySdfRopeVisual(variant,length)
    self:UpdateClientRegistry(false)
    self.SdfRopeInfo = {serial=serial,variant=variant,radius=radius,top=top,minimum=minimum,
        rearmExtra=parsed[7] or 50,rearmDelay=parsed[8] or 3,zone=parsed[9],carry=parsed[10],
        bSpeed=parsed[11]==1,factor=parsed[12],maxExtra=parsed[13],bApproach=parsed[14]==1,
        angle=parsed[15],bCheckPath=parsed[16]==1,nearDistance=parsed[17],nearTime=parsed[18],farTime=parsed[19]}
    self:UpdateClientRegistry(true)
    self:RefreshSdfRopeOutline()
end

-- 只在本局客户端按入洞盒编号登记。复制早于 GameState 就绪时由描边定时器补登。
function BP_SdfReturnRope:UpdateClientRegistry(bAdd)
    do return end
    if UGCGameSystem.IsServer() then return end
    local info = self.SdfRopeInfo
    if not info or not info.zone or info.zone <= 0 then return end
    local game = self.RopeRegistryOwner
    if bAdd then game = UGCGameSystem.GetGameState() end
    if not UE.IsValid(game) then return end
    if bAdd then
        game.SdfClientRopes = game.SdfClientRopes or {}
        local ropes = game.SdfClientRopes[info.zone] or {}
        game.SdfClientRopes[info.zone] = ropes
        ropes[info.serial] = self
        self.RopeRegistryOwner = game
    else
        local ropes = game.SdfClientRopes and game.SdfClientRopes[info.zone]
        if ropes and ropes[info.serial] == self then
            ropes[info.serial] = nil
            if not next(ropes) then game.SdfClientRopes[info.zone] = nil end
        end
        self.RopeRegistryOwner = nil
    end
end

-- 绳索对所有玩家可见，只描边本地玩家附近的。
function BP_SdfReturnRope:RefreshSdfRopeOutline()
    do return end
    if UGCGameSystem.IsServer() then return end
    local bShow = false
    if self.SdfRopeInfo then
        local pawn = UGCGameSystem.GetLocalPlayerPawn()
        if UE.IsValid(pawn) then
            local p, a = pawn:K2_GetActorLocation(), self:K2_GetActorLocation()
            bShow = (p.X-a.X)^2 + (p.Y-a.Y)^2 + (p.Z-a.Z)^2 <= outlineDistance^2
        end
    end
    if bShow ~= self.bSdfRopeOutlined then
        if bShow or self.bSdfRopeOutlined then
            UGCGameSystem.DrawOutline(self,bShow,outlineThickness,outlineWhite)
        end
        self.bSdfRopeOutlined = bShow
    end
end

function BP_SdfReturnRope:ReceiveEndPlay()
    do return end
    if UGCGameSystem.IsServer() then
        Rope.Unregister(self)
    else
        self:UpdateClientRegistry(false)
        if self.SdfRopeOutlineTimer then UGCGameSystem.ClearTimer(self,self.SdfRopeOutlineTimer) end
        self.SdfRopeOutlineTimer, self.SdfRopeOutlineDelegate = nil,nil
        if self.bSdfRopeOutlined and UE.IsValid(self) then
            UGCGameSystem.DrawOutline(self,false,outlineThickness,outlineWhite)
        end
    end
    self.bSdfRopeOutlined = nil
    self.SdfRopeInfo, self.SdfRopeReturnPoint = nil,nil
    self.SdfRopeTriggerTransform, self.SdfRopeTriggerExtent = nil,nil
end

return BP_SdfReturnRope
