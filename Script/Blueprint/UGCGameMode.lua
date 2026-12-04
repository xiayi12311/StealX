---@class UGCGameMode_C:BP_UGCGameBase_C
--Edit Below--
local UGCGameMode = {}
local SdfTerrain = UGCGameSystem.UGCRequire("Script.Common.SdfTerrainRuntime")
local SdfBulletBuild = 1

function UGCGameMode:EnsureSdfBulletListener()
    if not self:HasAuthority() then return nil end
    if not self.SdfBulletListener then
        local message = UGCGenericMessageSystem.Messages.UGC.Weapon.BulletHit
        local listener = UGCGenericMessageSystem.ListenGlobalMessage(
            self, message, self, self.OnSdfBulletHit)
        if type(listener) == "number" and listener >= 1 then
            self.SdfBulletListener = listener
            print(string.format("[StealXSdfBullet] listener_ready build=%d", SdfBulletBuild))
        end
    end
    if self.SdfBulletListener then return SdfBulletBuild end
end

function UGCGameMode:OnSdfBulletHit(gun, hit)
    SdfTerrain.TryBullet(hit)
end

function UGCGameMode:ReceiveBeginPlay()
    local parent = UGCGameMode.SuperClass
    if parent and parent.ReceiveBeginPlay then parent.ReceiveBeginPlay(self) end
    self:EnsureSdfBulletListener()
end

function UGCGameMode:ReceiveEndPlay(reason)
    if self.SdfBulletListener then
        UGCGenericMessageSystem.UnListenMessage(
            self.SdfBulletListener, UGCGenericMessageSystem.Messages.UGC.Weapon.BulletHit)
        self.SdfBulletListener = nil
    end
    local parent = UGCGameMode.SuperClass
    if parent and parent.ReceiveEndPlay then parent.ReceiveEndPlay(self, reason) end
end

return UGCGameMode
