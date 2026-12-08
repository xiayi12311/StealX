---@class BP_SdfReturnRope_C:AActor
---@field RopeMesh UStaticMeshComponent
---@field HookMesh UStaticMeshComponent
---@field DefaultSceneRoot USceneComponent
---@field ReturnSound UAkAudioEvent
---@field RopeMeshOptions ULuaArrayHelper<FST_SdfRopeMeshEntry__pf3488295899>
--Edit Below--
local BP_SdfReturnRope = {}

local Rope = UGCGameSystem.UGCRequire("Script.Common.SdfRope")
local outlineThickness = 3
local outlineWhite = {R=1,G=1,B=1,A=1}
local outlineDistance = 2000
local outlineRefreshInterval = 0.2

function BP_SdfReturnRope:GetReplicatedProperties()
    return {"SdfRopeData","Lazy"}
end

function BP_SdfReturnRope:ReceiveBeginPlay()
    if UGCGameSystem.IsServer() then return end
    if self.SdfRopeData then self:OnRep_SdfRopeData() end
    -- 玩家会走动，描边按距离定时重判。
    self.SdfRopeOutlineTimer, self.SdfRopeOutlineDelegate = UGCGameSystem.SetTimer(self,function()
        self:RefreshSdfRopeOutline()
    end,outlineRefreshInterval,true)
end

function BP_SdfReturnRope:InitializeSdfRope(serial, terrain, protection, contact, variant, radius, top, minimum)
    if not UGCGameSystem.IsServer() then return end
    self.SdfRopeTerrain = terrain
    self.SdfRopeProtection, self.SdfRopeReturnPoint = protection,contact
    self.SdfRopeInfo = {serial=serial,variant=variant,radius=radius,top=top,minimum=minimum}
    self.SdfRopeData = string.format("%d,%d,%.6f,%.6f,%.6f",serial,variant,radius,top,minimum)
    UnrealNetwork.RepLazyProperty(self,"SdfRopeData")
    self:ForceNetUpdate()
end

function BP_SdfReturnRope:OnRep_SdfRopeData()
    if UGCGameSystem.IsServer() then return end
    local data = self.SdfRopeData
    if not data or data == "" then return end
    local parsed = {}
    for value in data:gmatch("[^,]+") do parsed[#parsed+1] = tonumber(value) end
    local serial,variant,radius,top,minimum = table.unpack(parsed)
    if not minimum or not variant then return end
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
    self.SdfRopeInfo = {serial=serial,variant=variant,radius=radius,top=top,minimum=minimum}
    self:RefreshSdfRopeOutline()
end

-- 绳索对所有玩家可见，只描边本地玩家附近的。
function BP_SdfReturnRope:RefreshSdfRopeOutline()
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
    if UGCGameSystem.IsServer() then
        Rope.Unregister(self)
    else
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
