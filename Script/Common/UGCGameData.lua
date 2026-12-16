UGCGameData = {}
local CrowdLineups

function UGCGameData.GetCrowdLineup(CrowdID)
    if not UGCGameSystem.IsServer() then return end
    if not CrowdID or CrowdID <= 0 then return end
    if not CrowdLineups then
        local Rows = UGCGameSystem.GetTableData("Data/Table/YX_CrowdTable")
        if not Rows then
            ugcprint("[UGCGameData] Failed to load YX_CrowdTable")
            return
        end
        CrowdLineups = {}
        for RowName, Row in pairs(Rows) do
            local ID = tonumber(RowName)
            if ID and Row.Lineup then
                local Lineup = {}
                for Index, Key in pairs(Row.Lineup) do
                    Lineup[Index] = Key
                end
                CrowdLineups[ID] = Lineup
            end
        end
    end
    local Lineup = CrowdLineups[CrowdID]
    if not Lineup or not next(Lineup) then
        ugcprint("[UGCGameData] Missing lineup CrowdID=" .. tostring(CrowdID))
        return
    end
    return Lineup
end

return UGCGameData
