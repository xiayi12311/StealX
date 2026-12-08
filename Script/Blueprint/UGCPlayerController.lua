---@class UGCPlayerController_C:BP_UGCPlayerController_C
---@field YXWidgetMangerComponent YXWidgetMangerComponent_C
---@field YXTerritoryComponent YXTerritoryComponent_C
---@field YXEggComponent YXEggComponent_C
---@field YXFloatTextComponent YXFloatTextComponent_C
---@field YXRunningMachineComponent YXRunningMachineComponent_C
--Edit Below--
local UGCPlayerController = {}
local Delegate = require("common.Delegate")
local Rope = UGCGameSystem.UGCRequire("Script.Common.SdfRope")
local arrivalCheckInterval = 0.1
local arrivalTimeout = 6

-- 离开跑步机委托
UGCPlayerController.LeaveRunningMachineDelegate = Delegate.New()

function UGCPlayerController:ReceiveBeginPlay()
    UGCPlayerController.SuperClass.ReceiveBeginPlay(self)
    UGCTimerUtility.CreateLuaTimer(3,
        function ()
        if UGCGameSystem.IsEnableGM(self) then
            -- 注册GM指令
            self:RegisterDefaultGMCommands()
        end
    end, false)
end

function UGCPlayerController:ReceiveTick(DeltaTime)
    UGCPlayerController.SuperClass.ReceiveTick(self, DeltaTime)
end

function UGCPlayerController:ReceiveEndPlay()
    self:ClearSdfRopeArrival()
    if UGCGameSystem.IsServer() then
        self:ClearSdfRopeHold()
        Rope.DestroyOwned(self.SdfOwnedRopeKey,self)
    end
    self.SdfOwnedRopeKey = nil
    UGCPlayerController.SuperClass.ReceiveEndPlay(self)
end

function UGCPlayerController:GetReplicatedProperties()
    return
end

function UGCPlayerController:GetAvailableServerRPCs()
    return "GM_Function", "RPC_SdfRopeHold"
end

-- 仅供返程绳交互使用。
function UGCPlayerController:ClearSdfRopeHold()
    if not UGCGameSystem.IsServer() then return end
    if self.SdfRopeTimer then UGCGameSystem.ClearTimer(self,self.SdfRopeTimer) end
    self.SdfRopeHold, self.SdfRopeTimer, self.SdfRopeTimerDelegate = nil,nil,nil
end

-- 仅供返程交互使用，记录开始、结束或失败的原因。
function UGCPlayerController:ReportSdfRopeHold(owner,serial,result)
    if not UGCGameSystem.IsServer() then return end
    print(string.format("[SdfRopeHold] owner=%s serial=%s result=%s",tostring(owner),tostring(serial),result))
end

-- C2S：以服务端控制器的玩家身份校验绳子归属和长按。
function UGCPlayerController:RPC_SdfRopeHold(action,owner,serial,attempt)
    if not UGCGameSystem.IsServer() then return end
    local playerKey = tonumber(UGCGameSystem.GetPlayerKeyByPlayerController(self))
    if not playerKey or playerKey <= 0 or owner ~= playerKey
        or type(serial) ~= "number" or serial ~= serial then return end
    local arrival = self.SdfRopeArrival
    if action == "arrived" then
        if arrival and arrival.owner == playerKey and arrival.serial == serial and arrival.attempt == attempt then
            arrival.bClientArrived = true
            self:ReportSdfRopeHold(playerKey,serial,"client_arrived")
        end
        return
    end
    if arrival then return end
    local hold = self.SdfRopeHold
    if action == "cancel" or action == "finish" then
        if not hold or hold.owner ~= owner or hold.serial ~= serial then
            if action == "finish" then
                self:ReportSdfRopeHold(owner,serial,"finish_without_active_hold")
            end
            return
        end
        if action == "cancel" then
            self:ClearSdfRopeHold()
            self:ReportSdfRopeHold(owner,serial,"released_early")
        else
            hold.bFinished = true
            self:ReportSdfRopeHold(owner,serial,"finish_received")
        end
        return
    end
    if action ~= "begin" then return end
    local game = UGCGameSystem.GetGameState()
    local ropes = UE.IsValid(game) and game.SdfActiveRopes
    local actor = ropes and ropes[playerKey]
    if not UE.IsValid(actor) or not actor.SdfRopeInfo or actor.SdfRopeInfo.serial ~= serial then
        self:ReportSdfRopeHold(owner,serial,"rope_unavailable")
        return
    end
    local pawn = UGCGameSystem.GetPlayerPawnByPlayerController(self)
    if not Rope.DistanceIfReachable(actor,pawn,playerKey) then
        self:ReportSdfRopeHold(owner,serial,"out_of_range")
        return
    end
    if hold and hold.owner == owner and hold.serial == serial then return end
    self:ClearSdfRopeHold()
    hold = {owner=playerKey,serial=serial,pawn=pawn,bFinished=false,started=game:GetServerWorldTimeSeconds()}
    self.SdfRopeHold = hold
    self.SdfRopeTimer, self.SdfRopeTimerDelegate = UGCGameSystem.SetTimer(self,function()
        self:UpdateSdfRopeHold(hold)
    end,0.1,true)
    if self.SdfRopeTimer then
        self:ReportSdfRopeHold(owner,serial,"begin")
    else
        self:ClearSdfRopeHold()
        self:ReportSdfRopeHold(owner,serial,"timer_unavailable")
    end
end

-- 仅供服务端定时器使用，每次检查范围，成功传送后才消耗。
function UGCPlayerController:UpdateSdfRopeHold(hold)
    if not UGCGameSystem.IsServer() then return end
    if self.SdfRopeHold ~= hold then return end
    local game, pawn = UGCGameSystem.GetGameState(), UGCGameSystem.GetPlayerPawnByPlayerController(self)
    local ropes = UE.IsValid(game) and game.SdfActiveRopes
    local playerKey = tonumber(UGCGameSystem.GetPlayerKeyByPlayerController(self))
    local actor = ropes and playerKey and ropes[playerKey]
    if playerKey ~= hold.owner or pawn ~= hold.pawn or not Rope.DistanceIfReachable(actor,pawn,playerKey)
        or actor.SdfRopeInfo.serial ~= hold.serial then
        self:ClearSdfRopeHold()
        self:ReportSdfRopeHold(hold.owner,hold.serial,"lost_pawn_or_rope_range")
        return
    end
    local elapsed = game:GetServerWorldTimeSeconds() - hold.started
    if not hold.bFinished and elapsed > Rope.HoldSeconds+4 then
        self:ClearSdfRopeHold()
        self:ReportSdfRopeHold(hold.owner,hold.serial,"finish_timeout")
        return
    end
    if not hold.bFinished or elapsed < Rope.HoldSeconds then return end

    self:ClearSdfRopeHold()
    local landing, reason = Rope.FindLanding(actor,pawn)
    if not landing then
        self:ReportSdfRopeHold(hold.owner,hold.serial,reason)
        local widgetManager = self.YXWidgetMangerComponent
        if UE.IsValid(widgetManager) then
            local message = reason == "collision_pending" and "地形正在更新，请稍后再试"
                or "返程范围内没有安全落点"
            widgetManager:ShowTipsUI_Server(message)
        end
        return
    end
    self:BeginSdfRopeArrival(hold,landing)
end

-- 仅供返程交互使用，客户端和专服分别释放本端的到达检查。
function UGCPlayerController:ClearSdfRopeArrival()
    if self.SdfRopeArrivalTimer then UGCGameSystem.ClearTimer(self,self.SdfRopeArrivalTimer) end
    self.SdfRopeArrival, self.SdfRopeArrivalTimer, self.SdfRopeArrivalDelegate = nil,nil,nil
end

-- 仅供返程交互使用，允许落地和短距离移动，仍要求高度已到达地面。
function UGCPlayerController.IsNearSdfLanding(pawn,landing)
    if not UE.IsValid(pawn) then return false end
    local location = pawn:K2_GetActorLocation()
    local dx, dy = location.X-landing.X, location.Y-landing.Y
    return dx*dx+dy*dy <= 10000 and math.abs(location.Z-landing.Z) <= 60
end

-- 仅供返程交互使用。先安排确认，再走引擎的玩家传送入口。
function UGCPlayerController:BeginSdfRopeArrival(hold,landing)
    if not UGCGameSystem.IsServer() then return end
    local game = UGCGameSystem.GetGameState()
    self.SdfRopeAttempt = (self.SdfRopeAttempt or 0)+1
    local arrival = {owner=hold.owner,serial=hold.serial,attempt=self.SdfRopeAttempt,
        pawn=hold.pawn,landing=landing,deadline=game:GetServerWorldTimeSeconds()+arrivalTimeout,
        bClientArrived=self:IsLocalController(),checks=0}
    self.SdfRopeArrival = arrival
    self.SdfRopeArrivalTimer, self.SdfRopeArrivalDelegate = UGCGameSystem.SetTimer(self,function()
        self:UpdateSdfRopeArrival(arrival)
    end,arrivalCheckInterval,true)
    if not self.SdfRopeArrivalTimer then
        self:FailSdfRopeArrival(arrival,"arrival_timer_unavailable")
        return
    end

    local movement = hold.pawn.STCharacterMovement
    if UE.IsValid(movement) then movement:StopMovementImmediately() end
    UGCPlayerControllerSystem.TeleportTo(self,landing.X,landing.Y,landing.Z)
    self:ReportSdfRopeHold(arrival.owner,arrival.serial,"awaiting_arrival")
    if not arrival.bClientArrived then
        UnrealNetwork.CallUnrealRPC(self,self,"RPC_CheckSdfRopeArrival",arrival.owner,arrival.serial,arrival.attempt,
            landing.X,landing.Y,landing.Z)
    end
end

-- 仅供返程交互使用，目标仍有效且双端到达后才消耗同一根绳。
function UGCPlayerController:UpdateSdfRopeArrival(arrival)
    if not UGCGameSystem.IsServer() then return end
    if self.SdfRopeArrival ~= arrival then return end
    local game = UGCGameSystem.GetGameState()
    local active = UE.IsValid(game) and game.SdfActiveRopes
    local actor = active and active[arrival.owner]
    local pawn = UGCGameSystem.GetPlayerPawnByPlayerController(self)
    if tonumber(UGCGameSystem.GetPlayerKeyByPlayerController(self)) ~= arrival.owner or pawn ~= arrival.pawn
        or not UE.IsValid(actor) or not actor.SdfRopeInfo or actor.SdfRopeInfo.serial ~= arrival.serial then
        self:ClearSdfRopeArrival()
        return
    end

    if UGCPlayerController.IsNearSdfLanding(pawn,arrival.landing) then
        arrival.checks = arrival.checks+1
    else
        arrival.checks = 0
    end
    if arrival.bClientArrived and arrival.checks >= 2 then
        self:ClearSdfRopeArrival()
        local sound = actor.ReturnSound
        local soundPath = UE.IsValid(sound) and UGCObjectUtility.GetObjectPathName(sound)
        Rope.Destroy(actor)
        self:ReportSdfRopeHold(arrival.owner,arrival.serial,"teleported_confirmed")
        if soundPath then UnrealNetwork.CallUnrealRPC(self,self,"RPC_PlaySdfRopeReturnSound",soundPath) end
    elseif game:GetServerWorldTimeSeconds() >= arrival.deadline then
        self:FailSdfRopeArrival(arrival,arrival.bClientArrived and "server_arrival_timeout" or "client_arrival_timeout")
    end
end

-- 仅供返程交互使用，确认失败时允许玩家再次使用原绳。
function UGCPlayerController:FailSdfRopeArrival(arrival,reason)
    if not UGCGameSystem.IsServer() then return end
    self:ClearSdfRopeArrival()
    self:ReportSdfRopeHold(arrival.owner,arrival.serial,reason)
    local widgetManager = self.YXWidgetMangerComponent
    if UE.IsValid(widgetManager) then widgetManager:ShowTipsUI_Server("返程未确认，绳子已保留") end
end

-- S2C：本地角色到达落点后回执。客户端回执仍需专服位置复核。
function UGCPlayerController:RPC_CheckSdfRopeArrival(owner,serial,attempt,x,y,z)
    if UGCGameSystem.IsServer() then return end
    if self ~= UGCGameSystem.GetLocalPlayerController() then return end
    self:ClearSdfRopeArrival()
    local deadline = KismetSystemLibrary.GetGameTimeInSeconds(self)+arrivalTimeout-1
    local landing = Vector.New(x,y,z)
    local checks = 0
    self.SdfRopeArrivalTimer, self.SdfRopeArrivalDelegate = UGCGameSystem.SetTimer(self,function()
        local pawn = UGCGameSystem.GetPlayerPawnByPlayerController(self)
        if UGCPlayerController.IsNearSdfLanding(pawn,landing) then
            checks = checks+1
        else
            checks = 0
        end
        if checks >= 2 then
            self:ClearSdfRopeArrival()
            UnrealNetwork.CallUnrealRPC(self,self,"RPC_SdfRopeHold","arrived",owner,serial,attempt)
        elseif KismetSystemLibrary.GetGameTimeInSeconds(self) >= deadline then
            self:ClearSdfRopeArrival()
        end
    end,arrivalCheckInterval,true)
end

-- S2C：仅在完成传送的客户端播放音效。
function UGCPlayerController:RPC_PlaySdfRopeReturnSound(soundPath)
    if UGCGameSystem.IsServer() then return end
    local sound = UE.LoadObject(soundPath)
    if UE.IsValid(sound) then UGCSoundManagerSystem.PlaySound2D(sound) end
end

function UGCPlayerController:OnLeaveRunningMachine()
    self.LeaveRunningMachineDelegate:Broadcast()
end

local GMCommandTable = {}
-- 已注册 GM 命令的原始名称（用于 GM 面板注册时补发提示）
local GMCommandNameList = {}
function UGCPlayerController:GM_Function(InFunctionName,InData)
    ugcprint("UGCPlayerController:GM_Function " .. InFunctionName .. " " ..tostring(InData))
    -- 将命令名转换为小写
    local lowerCommand = string.lower(InFunctionName)
    
    -- 查找命令表中对应的处理函数
    local commandFunc = GMCommandTable[lowerCommand]
    if commandFunc then
        -- 调用对应的处理函数
        commandFunc(self, InData)
    else
        -- 如果找不到对应的命令，输出错误信息
        ugcprint("UGCPlayerController:GM_Function Unknown command: "..InFunctionName)
    end
end

--解释器
function UGCPlayerController:ParseCommand(InString)
    local parts = {}
    for part in string.gmatch(InString, "%S+") do
        table.insert(parts, part)
    end
    
    local command = ""
    local param = {}
    
    if #parts > 0 then
        -- 第一个部分作为命令，转换为小写
        command = string.lower(parts[1])
        
        -- 剩余部分作为参数，用逗号连接
        if #parts > 1 then
            for i = 2, #parts do
                -- 自动类型转换函数
                local function autoConvertType(value)
                    -- 检查是否为数字
                    if tonumber(value) then
                        return tonumber(value)
                    -- 检查是否为布尔值 true
                    elseif value:lower() == "true" then
                        return true
                    -- 检查是否为布尔值 false
                    elseif value:lower() == "false" then
                        return false
                    -- 检查是否为nil
                    elseif value:lower() == "nil" then
                        return nil
                    -- 默认返回字符串
                    else
                        return value
                    end
                end
                
                -- 对每个参数进行自动类型转换
                local convertedValue = autoConvertType(parts[i])
                table.insert(param, convertedValue)
            end
        end
    end
    
    self:GM_Function(command,param)
end

-- 客户端注册 GM 面板：补发已注册的命令名，供输入提示
function UGCPlayerController:RegisterGMUI(GMUI)
    if UGCGameSystem.IsServer() then return end -- 仅客户端
    if GMUI == nil then return end
    self.GMUI = GMUI
    for _, CommandName in ipairs(GMCommandNameList) do
        GMUI:AddGMFunctionName(CommandName)
    end
end

-- 增强版注册函数：支持自定义命令名
function UGCPlayerController:RegisterGMCommandEx(CommandName, Function)
    if type(CommandName) == "function" then
        local functionName = ""
        local funcInfo = debug.getinfo(CommandName, "n")
        if funcInfo and funcInfo.name then
            functionName = funcInfo.name
        else
            local callerInfo = debug.getinfo(2, "n")
            if callerInfo and callerInfo.name then
                functionName = callerInfo.name
            else
                functionName = "UnknownFunction"
            end
        end        
        -- 将函数名转换为小写
        local lowerFunctionName = string.lower(functionName)        
        -- 存储到GM命令表
        GMCommandTable[lowerFunctionName] = CommandName        
        ugcprint("UGCPlayerController:RegisterGMCommand - 函数 "..functionName.." 已注册为GM命令: "..lowerFunctionName)
        return
    end
    
    -- 将命令名转换为小写
    local lowerCommandName = string.lower(CommandName)
    
    -- 存储到GM命令表
    GMCommandTable[lowerCommandName] = Function
    table.insert(GMCommandNameList, CommandName)

    if not self:HasAuthority() then
        if self.GMUI ~= nil and self.GMUI.AddGMFunctionName ~= nil then
            self.GMUI:AddGMFunctionName(CommandName)
        end
    end
    ugcprint("UGCPlayerController:RegisterGMCommandEx - 命令 "..CommandName.." 已注册为GM命令: "..lowerCommandName)
end

-- ⭐ 蛋相关 GM 测试工具（仅服务端执行）⭐
-- 类路径与 YXEggComponent / BP_SpawnEggArea_Base 内的配置保持一致
UGCPlayerController.EggAreaClassPath = 'Asset/Blueprint/YXBlueprint/Egg/BP_SpawnEggArea_Base.BP_SpawnEggArea_Base_C'
UGCPlayerController.EggClassPath = 'Asset/Blueprint/YXBlueprint/Egg/BP_Egg_Base.BP_Egg_Base_C'
UGCPlayerController.EggTablePath = 'Asset/Data/Table/YX_EggTable.YX_EggTable'

-- 按类路径取场景内全部 Actor（类加载失败返回 nil）
local function GetAllActorsByClassPath(ClassPath)
    local Class = UE.LoadClass(UGCGameSystem.GetUGCResourcesFullPath(ClassPath))
    if Class == nil then
        ugcprint("[GM] 加载类失败: " .. ClassPath)
        return nil
    end

    return UGCActorComponentUtility.GetAllActorsOfClass(UGCGameSystem.GetGameState(), Class)
end

-- GM：让所有蛋点位重新按 AreaID 生成一次蛋；AreaID 为空表示全部点位
-- 点位自身是刷新语义：生成新的同时清掉上一轮还留在点位上的蛋，重复执行不会叠加
function UGCPlayerController:GM_SpawnEggAreas(AreaID)
    if not UGCGameSystem.IsServer() then return end

    local Areas = GetAllActorsByClassPath(self.EggAreaClassPath)
    if Areas == nil then return end

    local FilterAreaID = tonumber(AreaID)
    local Count = 0
    for _, Area in ipairs(Areas) do
        if UGCObjectUtility.IsObjectValid(Area) then
            if FilterAreaID == nil or (tonumber(Area.AreaID) or 0) == FilterAreaID then
                if Area:SpawnEggByAreaID() ~= nil then
                    Count = Count + 1
                end
            end
        end
    end

    ugcprint("[GM] 蛋点位生成完成，共生成 " .. Count .. " 个蛋（AreaID=" .. tostring(FilterAreaID or "全部") .. "）")
end

-- GM：销毁场景内所有蛋（清场测试用）
function UGCPlayerController:GM_ClearEggs()
    if not UGCGameSystem.IsServer() then return end

    local Eggs = GetAllActorsByClassPath(self.EggClassPath)
    if Eggs == nil then return end

    local Count = 0
    for _, Egg in ipairs(Eggs) do
        if UGCObjectUtility.IsObjectValid(Egg) then
            UGCActorComponentUtility.DestroyActor(Egg)   -- EndPlay 里会自己清掉孵化计时器
            Count = Count + 1
        end
    end

    ugcprint("[GM] 已销毁蛋数量=" .. Count)
end

-- GM：打印蛋表全部行（排查点位 AreaID / 权重是否配置到位）
function UGCPlayerController:GM_DumpEggTable()
    if not UGCGameSystem.IsServer() then return end

    local TableData = UGCGameSystem.GetTableData(UGCGameSystem.GetUGCResourcesFullPath(self.EggTablePath))
    if TableData == nil then
        ugcprint("[GM] 加载蛋表失败: " .. self.EggTablePath)
        return
    end

    local RowCount = 0
    for RowName, Row in pairs(TableData) do
        RowCount = RowCount + 1
        ugcprint(string.format("[GM][蛋表] 行=%s AreaID=%s TypeID=%s DropWeight=%s Rarity=%s Weight=%s Name=%s PetClass=%s",
            tostring(RowName),
            tostring(Row.AreaID),
            tostring(Row.TypeID or Row.ID),
            tostring(Row.DropWeight),
            tostring(Row.Rarity),
            tostring(Row.Weight),
            tostring(Row.Name),
            tostring(Row.PetClass)))
    end

    ugcprint("[GM] 蛋表行数=" .. RowCount)
end

-- 示例：注册现有的GM函数
function UGCPlayerController:RegisterDefaultGMCommands()
    local function ShowFunction(InData)        
        local t1 = nil
        local t2 = nil
        if InData[1] == "GameMode" then
            t1 = UGCGameSystem.GetGameMode()
        elseif InData[1] == "GameState" then
            t1 = UGCGameSystem.GetGameState()
        elseif InData[1] == "PlayerController" then
            t1 = self
        elseif InData[1] == "PlayerState" then
            t1 = UGCGameSystem.GetPlayerStateByPlayerController(self)
        elseif InData[1] == "PlayerPawn" then
            t1 = UGCGameSystem.GetPlayerPawnByPlayerController(self)
        end

        t2 = t1[InData[2]]
        return UGCLog.Print(t2)
    end
    -- 注册GM_Function中定义的所有命令处理逻辑
    local defaultCommands = {
        ["SetGameAttributeValue"] = function(self, InData)
            if self:HasAuthority() then
                local PlayerPawn = UGCGameSystem.GetPlayerPawnByPlayerController(self)
                UGCAttributeSystem.SetGameAttributeValue(PlayerPawn, InData[1], InData[2])
            else
                UnrealNetwork.CallUnrealRPC(self, self, "GM_Function", "SetGameAttributeValue",InData)
            end
        end,
        ["AddGameAttributeValue"] = function(self, InData)
            if self:HasAuthority() then
                local PlayerPawn = UGCGameSystem.GetPlayerPawnByPlayerController(self)
                UGCAttributeSystem.AddGameAttributeValue(PlayerPawn, InData[1], InData[2])
            else
                UnrealNetwork.CallUnrealRPC(self, self, "GM_Function", "AddGameAttributeValue", InData)
            end
        end,
        ["PickEgg"] = function(self, InData)
            if self:HasAuthority() then
                self.YXEggComponent:TryPickEgg()
            else
                UnrealNetwork.CallUnrealRPC(self, self, "GM_Function", "PickEgg", InData)
            end
        end,
        ["DropEgg"] = function(self, InData)
            if self:HasAuthority() then
                self.YXEggComponent:TryDropEgg()
            else
                UnrealNetwork.CallUnrealRPC(self, self, "GM_Function", "DropEgg", InData)
            end
        end,
        ["IncubateEgg"] = function(self, InData)
            if self:HasAuthority() then
                self.YXEggComponent:TryIncubateEgg()
            else
                UnrealNetwork.CallUnrealRPC(self, self, "GM_Function", "IncubateEgg", InData)
            end
        end,
        -- 蛋点位生成测试：SpawnEggArea [AreaID]，不带参数刷全部点位
        ["SpawnEggArea"] = function(self, InData)
            if self:HasAuthority() then
                self:GM_SpawnEggAreas(InData and InData[1])
            else
                UnrealNetwork.CallUnrealRPC(self, self, "GM_Function", "SpawnEggArea", InData)
            end
        end,
        -- 蛋清场测试：销毁场景内所有蛋
        ["ClearEggs"] = function(self, InData)
            if self:HasAuthority() then
                self:GM_ClearEggs()
            else
                UnrealNetwork.CallUnrealRPC(self, self, "GM_Function", "ClearEggs", InData)
            end
        end,
        -- 蛋表内容打印（排查配置用）
        ["DumpEggTable"] = function(self, InData)
            if self:HasAuthority() then
                self:GM_DumpEggTable()
            else
                UnrealNetwork.CallUnrealRPC(self, self, "GM_Function", "DumpEggTable", InData)
            end
        end,
        -- 纯客户端表现：服务端不处理
        ["ShowTips"] = function(self, InData)
            if self:HasAuthority() then
                return
            end
            local Text = "GM Tips 测试"
            if InData ~= nil and #InData > 0 then
                local Parts = {}
                for i = 1, #InData do
                    Parts[i] = tostring(InData[i])
                end
                Text = table.concat(Parts, " ")
            end
            if self.YXWidgetMangerComponent ~= nil then
                self.YXWidgetMangerComponent:ShowTipsUI(Text)
            else
                ugcprint("[UGCPlayerController:GM ShowTips] YXWidgetMangerComponent 不存在")
            end
        end,
    }


    for commandName, func in pairs(defaultCommands) do
        self:RegisterGMCommandEx(commandName, func)
    end

end


return UGCPlayerController