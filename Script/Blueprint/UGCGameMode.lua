---@class UGCGameMode_C:BP_UGCGameBase_C
--Edit Below--
local UGCGameMode = {};

function UGCGameMode:ReceiveBeginPlay()
    if not UGCGameSystem.IsServer() then return end
    local Parent = UGCGameMode.SuperClass
    if Parent and Parent.ReceiveBeginPlay then Parent.ReceiveBeginPlay(self) end
    if not self.bPlayerJoinStarted then
        self.bPlayerJoinStarted = true
        local Ok, Err = pcall(function()
            local Manager = require("Script.Common.YX_PlayerJoinManager")
            self.StopPlayerJoinManager = Manager.Start(self, 8)
        end)
        if not Ok then ugcprint("[PlayerJoin] startup failed: " .. tostring(Err)) end
    end
end

function UGCGameMode:ReceiveEndPlay(Reason)
    if not UGCGameSystem.IsServer() then return end
    if self.StopPlayerJoinManager then
        local Ok, Err = pcall(self.StopPlayerJoinManager)
        self.StopPlayerJoinManager = nil
        if not Ok then ugcprint("[PlayerJoin] cleanup failed: " .. tostring(Err)) end
    end
    local Parent = UGCGameMode.SuperClass
    if Parent and Parent.ReceiveEndPlay then Parent.ReceiveEndPlay(self, Reason) end
end

return UGCGameMode;
