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

function BP_SdfReturnRope:GetReplicatedProperties()
    return {"SdfRopeData","Lazy"}
end

function BP_SdfReturnRope:ReceiveBeginPlay()
    if not UGCGameSystem.IsServer() and self.SdfRopeData then self:OnRep_SdfRopeData() end
end

function BP_SdfReturnRope:InitializeSdfRope(owner, serial, terrain, protection, contact, variant, radius, top, minimum)
    if not UGCGameSystem.IsServer() then return end
    self.SdfRopeOwner, self.SdfRopeTerrain = owner,terrain
    self.SdfRopeProtection, self.SdfRopeReturnPoint = protection,contact
    self.SdfRopeInfo = {owner=owner,serial=serial,variant=variant,radius=radius,top=top,minimum=minimum}
    self.SdfRopeData = string.format("%d,%d,%d,%.6f,%.6f,%.6f",owner,serial,variant,radius,top,minimum)
    UnrealNetwork.RepLazyProperty(self,"SdfRopeData")
    self:ForceNetUpdate()
end

function BP_SdfReturnRope:OnRep_SdfRopeData()
    if UGCGameSystem.IsServer() then return end
    local data = self.SdfRopeData
    if not data or data == "" then return end
    local parsed = {}
    for value in data:gmatch("[^,]+") do parsed[#parsed+1] = tonumber(value) end
    local owner,serial,variant,radius,top,minimum = table.unpack(parsed)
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
    self.SdfRopeInfo = {owner=owner,serial=serial,variant=variant,radius=radius,top=top,minimum=minimum}
    self:RefreshSdfRopeOutline()
end

-- 仅供返程绳使用，描边只改变本机表现。
function BP_SdfReturnRope:RefreshSdfRopeOutline()
    if UGCGameSystem.IsServer() then return end
    local localOwner = tonumber(UGCGameSystem.GetLocalPlayerKey())
    if not localOwner or localOwner <= 0 then
        if not self.SdfRopeOutlineTimer then
            self.SdfRopeOutlineTimer, self.SdfRopeOutlineDelegate = UGCGameSystem.SetTimer(self,function()
                self:RefreshSdfRopeOutline()
            end,0.2,true)
        end
        return
    end
    self:ClearSdfRopeOutlineTimer()
    local bShow = self.SdfRopeInfo ~= nil and self.SdfRopeInfo.owner == localOwner
    if bShow ~= self.bSdfRopeOutlined then
        if bShow or self.bSdfRopeOutlined then
            UGCGameSystem.DrawOutline(self,bShow,outlineThickness,outlineWhite)
        end
        self.bSdfRopeOutlined = bShow
    end
end

-- 仅供客户端描边和销毁清理使用。
function BP_SdfReturnRope:ClearSdfRopeOutlineTimer()
    if UGCGameSystem.IsServer() then return end
    if self.SdfRopeOutlineTimer then UGCGameSystem.ClearTimer(self,self.SdfRopeOutlineTimer) end
    self.SdfRopeOutlineTimer, self.SdfRopeOutlineDelegate = nil,nil
end

function BP_SdfReturnRope:ReceiveEndPlay()
    if UGCGameSystem.IsServer() then
        Rope.Unregister(self)
    else
        self:ClearSdfRopeOutlineTimer()
        if self.bSdfRopeOutlined and UE.IsValid(self) then
            UGCGameSystem.DrawOutline(self,false,outlineThickness,outlineWhite)
        end
        self.bSdfRopeOutlined = nil
    end
    self.SdfRopeInfo, self.SdfRopeReturnPoint, self.SdfRopeCreator = nil,nil,nil
end

return BP_SdfReturnRope
