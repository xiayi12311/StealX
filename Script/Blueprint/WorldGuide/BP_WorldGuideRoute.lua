---@class BP_WorldGuideRoute_C:AActor
---@field BlockedGuideLines UInstancedStaticMeshComponent
---@field BoxLines UInstancedStaticMeshComponent
---@field GuideSplineBranch USplineComponent
---@field GuideSplineMain USplineComponent
---@field GoalBox UBoxComponent
---@field StartBox UBoxComponent
---@field DefaultSceneRoot USceneComponent
---@field GuideId FString
---@field bPublicGuide bool
---@field EntryNode int32
---@field GoalNode int32
---@field Nodes ULuaArrayHelper<FVector>
---@field Edges ULuaArrayHelper<FString>
---@field JoinWidth float
---@field HeightTolerance float
---@field ArrivalRadius float
---@field bShowGuideBoxes bool
---@field PathTexture UTexture2D
---@field PathDisplayRadiusCm float
---@field MarkerSizeCm float
---@field AutoSpacingCm float
---@field ManualSpacingCm float
---@field bGuideEnabled bool
---@field GoalActor AActor
---@field GoalBoxOffset FVector
---@field RouteDataVersion int32
---@field StartMode FString
---@field NodeFloorIds ULuaArrayHelper<int32>
---@field StartLocationMode FString
---@field StartActor AActor
---@field StartComponentName FString
---@field StartOffset FVector
---@field StartBoxExtent FVector
---@field bFollowStartActor bool
---@field JoinMode FString
---@field bCheckJoinObstacle bool
---@field MaxConnectDistance float
---@field GuideRadiusCm float
---@field ResumeRadiusCm float
---@field OutOfRangePolicy FString
---@field RangeCheckInterval float
---@field bShowTransitionHint bool
---@field TransitionHintRadiusCm float
---@field TransitionExitRadiusCm float
---@field LandingConfirmTime float
---@field TransitionTimeout float
---@field GoalMode FString
---@field GoalComponentName FString
---@field GoalAnchorMode FString
---@field GoalOffset FVector
---@field bFollowGoalActor bool
---@field GoalRefreshInterval float
---@field GoalMoveThreshold float
---@field GoalInvalidPolicy FString
---@field GoalJoinMode FString
---@field GoalCandidateNodes ULuaArrayHelper<int32>
---@field GoalJoinRadius float
---@field GoalRepathDistance float
---@field CompletionMode FString
---@field GoalBoxExtent FVector
---@field CompletionRadius float
---@field CompletionHeightTolerance float
---@field bRepeatable bool
---@field RepeatCooldown float
---@field bDestroyAfterComplete bool
---@field bDynamicRouting bool
---@field BranchCheckInterval float
---@field SwitchDistanceAdvantage float
---@field SwitchConfirmTime float
---@field MarkerLiftCm float
---@field MarkerYawOffset float
---@field bSnapToGround bool
---@field bAlignToGround bool
---@field GroundTraceUp float
---@field GroundTraceDown float
---@field GroundCheckStepCm float
---@field MaxMarkerCount int32
---@field RefreshInterval float
---@field MinRefreshDistance float
---@field bShowEditorEdges bool
---@field bShowDebugRoute bool
---@field bEnableGuideLog bool
---@field EditorEdgeIndex int32
---@field StartBoxColor FColor
---@field GoalBoxColor FColor
---@field bEnableGuideMonitor bool
---@field bMonitorGuideJoin bool
---@field bMonitorGuidePath bool
---@field bMonitorGuideGround bool
---@field bMonitorGuideDraw bool
---@field DetectionHalfHeightCm float
---@field CandidateToleranceCm float
---@field ReselectMoveCm float
---@field BakedGuideSamples ULuaArrayHelper<FVector>
---@field EditorBlockedEdges ULuaArrayHelper<int32>
---@field EditorSampleIndex int32
---@field EditorStepCount int32
---@field PathMaterial UMaterialInterface
---@field GuidePoints ULuaArrayHelper<FST_WorldGuidePoint__pf2312618190>
---@field EditorPreviousPoints ULuaArrayHelper<FST_WorldGuidePoint__pf2312618190>
---@field EditorLocalPoints ULuaArrayHelper<FVector>
---@field EditorPointIndex int32
---@field JoinTraceHeightCm float
---@field bMonitorGuideTrace bool
---@field bEditorNeedsEntry bool
---@field EditorRayStart FVector
---@field EditorRayPass int32
---@field EditorNewPoint int32
---@field EditorFreeSlot int32
---@field EditorTakenSlots ULuaArrayHelper<int32>
---@field EditorInsertEnd int32
---@field bMonitorGuideNodes bool
---@field bMonitorGuideEdges bool
---@field bMonitorGuideLinks bool
---@field bMonitorGuideIndex bool
---@field bMonitorGuideCosts bool
---@field bMonitorGuideSurface bool
---@field bMonitorGuideLoad bool
---@field bMonitorGuideSpawn bool
---@field bMonitorGuidePool bool
---@field bMonitorGuideSample bool
---@field bMonitorGuidePose bool
---@field bMonitorGuideUpdate bool
---@field KeepHalfHeightCm float
--Edit Below--
local BP_WorldGuideRoute = {}
local Graph = UGCGameSystem.UGCRequire("Script.Common.WorldGuideGraph")
local Completion = UGCGameSystem.UGCRequire("Script.Common.WorldGuideCompletion")
local Display = UGCGameSystem.UGCRequire("Script.UI.WorldGuideDisplay")
local Markers = UGCGameSystem.UGCRequire("Script.UI.WorldGuideMarkers")

-- 蓝图数组从 1 读取。关卡编号只在配置边界换算，绝不由边字符串猜测版本。
function BP_WorldGuideRoute:WorldGuideIndex(id)
    return id + (self.RouteDataVersion == 2 and 1 or 0)
end

function BP_WorldGuideRoute:WorldGuideNode(id)
    local i = self:WorldGuideIndex(id)
    if not self.Nodes or i < 1 or i > self.Nodes:Num() then return nil end
    return UGCMathUtility.TransformLocation(UGCActorComponentUtility.GetActorTransform(self),self.Nodes:Get(i))
end

function BP_WorldGuideRoute:ReadWorldGuideGraph(monitor)
    if UGCGameSystem.IsServer() then return nil end
    if self.GuideGraph then return self.GuideGraph end
    local stat = monitor and monitor.nodes
    local started = stat and stat.clock()
    local nodeData,floorData = self.Nodes,self.NodeFloorIds
    if not nodeData then return nil,"missing_arrays" end
    local nodes,raw,floors = {},{},{}
    -- 编辑器已将各节点同步为局部手柄。建图时只转换一次，后续路径和高度都用世界坐标。
    local trans = UGCActorComponentUtility.GetActorTransform(self)
    for i=1,nodeData:Num() do
        nodes[i] = UGCMathUtility.TransformLocation(trans,nodeData:Get(i))
    end
    if floorData then
        for i=1,floorData:Num() do floors[i]=floorData:Get(i) end
    end
    if stat then stat:Record(started) end
    stat = monitor and monitor.edges
    started = stat and stat.clock()
    local edgeData = self.Edges
    if not edgeData then return nil,"missing_arrays" end
    for i=1,edgeData:Num() do raw[i]=edgeData:Get(i) end
    local edges,reason = Graph.ParseEdges(raw,self.RouteDataVersion == 2 and 0 or 1)
    if stat then stat:Record(started) end
    if not edges then return nil,reason end
    local entry
    if self.StartMode~="External" and self.StartLocationMode=="Node" then
        if self.EntryNode==nil then return nil,"invalid_entry" end
        entry=self:WorldGuideIndex(self.EntryNode)
    end
    self.GuideGraph,reason = Graph.Build(nodes,edges,entry,self:WorldGuideIndex(self.GoalNode),floors,monitor)
    if self.GuideGraph then
        stat = monitor and monitor.surfaceRead
        started = stat and stat.clock()
        Markers.ReadSurface(self.GuideGraph,self)
        if stat then stat:Record(started) end
    end
    return self.GuideGraph,reason
end

function BP_WorldGuideRoute.ReadAnchor(actor,mode,name)
    if not UE.IsValid(actor) then return nil end
    if mode == "Component" and name and name ~= "" then
        local component = actor[name]
        if not UE.IsValid(component) or not component.K2_GetComponentLocation then return nil end
        return component:K2_GetComponentLocation()
    end
    if mode == "Bounds" then
        local origin = actor:GetActorBounds(false)
        return origin
    end
    return actor:K2_GetActorLocation()
end

-- 在服务端只解析一个权威锚点。外部覆盖仅保存在当前玩家的会话中。
function BP_WorldGuideRoute:ResolveWorldGuideGoal(pawn,options)
    local point
    if options and options.GoalLocation then
        point = options.GoalLocation
    elseif options and options.GoalActor then
        local mode = options.GoalComponentName and "Component" or self.GoalAnchorMode
        point = BP_WorldGuideRoute.ReadAnchor(options.GoalActor,mode,options.GoalComponentName or self.GoalComponentName)
    elseif self.GoalMode == "Actor" or self.GoalMode == "Component" then
        local mode = self.GoalMode == "Component" and "Component" or self.GoalAnchorMode
        point = BP_WorldGuideRoute.ReadAnchor(self.GoalActor,mode,self.GoalComponentName)
    elseif self.GoalMode == "Node" or not self.GoalMode then
        point = self:WorldGuideNode(self.GoalNode)
    end
    if not point and self.GoalInvalidPolicy == "Fallback" then point = self:WorldGuideNode(self.GoalNode) end
    if not point then return nil end
    local offset = self.GoalOffset
    if not offset then return point end
    return Vector.New(point.X+offset.X,point.Y+offset.Y,point.Z+offset.Z)
end

function BP_WorldGuideRoute.ConfigureTrigger(box,bEnabled)
    if not UE.IsValid(box) then return end
    if bEnabled then
        box:SetCollisionResponseToAllChannels(0)
        box:SetCollisionResponseToChannel(2,1)
    end
    box:SetCollisionEnabled(bEnabled and 1 or 0)
end

function BP_WorldGuideRoute.PositionBox(box,point,offset,bShow)
    if not UE.IsValid(box) then return end
    if point and offset then
        box:K2_SetWorldLocation(Vector.New(point.X+offset.X,point.Y+offset.Y,point.Z+offset.Z),false,nil,true)
    end
    box:SetHiddenInGame(not (point and bShow),false)
end

function BP_WorldGuideRoute:RefreshWorldGuideEntry()
    if UGCGameSystem.IsServer() then return end
    local point
    if self.bGuideEnabled and not self.bGuideRetired and self.StartMode ~= "External" then
        if self.StartLocationMode == "Node" then
            point = self:WorldGuideNode(self.EntryNode)
        else
            point = BP_WorldGuideRoute.ReadAnchor(self.StartActor,self.StartLocationMode,self.StartComponentName)
        end
    end
    BP_WorldGuideRoute.PositionBox(self.StartBox,point,self.StartOffset,self.bShowGuideBoxes)
    if self.bGuideEntryEnabled ~= (point ~= nil) then
        self.bGuideEntryEnabled = point ~= nil
        BP_WorldGuideRoute.ConfigureTrigger(self.StartBox,self.bGuideEntryEnabled)
    end
end

function BP_WorldGuideRoute:ShowWorldGuideGoal(point)
    if UGCGameSystem.IsServer() then return end
    local bShow = not self.bGuideRetired and self.bGuideEnabled and self.bShowGuideBoxes and self.CompletionMode == "Box"
    BP_WorldGuideRoute.PositionBox(self.GoalBox,point,self.GoalBoxOffset,bShow)
end

function BP_WorldGuideRoute:DisableWorldGuideEntry()
    if UGCGameSystem.IsServer() then return end
    self.bGuideRetired = true
    if self.GuideEntryTimer then UGCGameSystem.ClearTimer(self,self.GuideEntryTimer) end
    self.GuideEntryTimer,self.GuideEntryDelegate = nil,nil
    if UE.IsValid(self.StartBox) then
        self.StartBox.OnComponentBeginOverlap:Remove(self.OnWorldGuideEntry,self)
        BP_WorldGuideRoute.ConfigureTrigger(self.StartBox,false)
        self.StartBox:SetHiddenInGame(true,false)
    end
    self:ShowWorldGuideGoal(nil)
end

function BP_WorldGuideRoute:ReceiveBeginPlay()
    local parent = BP_WorldGuideRoute.SuperClass
    if parent and parent.ReceiveBeginPlay then parent.ReceiveBeginPlay(self) end
    BP_WorldGuideRoute.ConfigureTrigger(self.StartBox,false)
    BP_WorldGuideRoute.ConfigureTrigger(self.GoalBox,false)
    if not self.bGuideEnabled then return end
    local game = UGCGameSystem.GetGameState()
    if UE.IsValid(game) then
        local id = self.GuideId ~= "" and self.GuideId or UGCObjectUtility.GetObjectName(self)
        game.WorldGuideRoutes = game.WorldGuideRoutes or {}
        if not Graph.ValidId(id) or (UE.IsValid(game.WorldGuideRoutes[id]) and game.WorldGuideRoutes[id] ~= self) then
            self.bGuideEnabled = false
            Display.Log(self,"invalid_or_duplicate_id")
            return
        end
        game.WorldGuideRoutes[id],self.RegisteredGuideId = self,id
    end
    if UGCGameSystem.IsServer() then return end
    if self.bGuideRetired then return end
    self.GuideMarkerLayout = Markers.ReadMarkerLayout(self)
    local localPawn = UGCGameSystem.GetLocalPlayerPawn()
    if not self.bRepeatable and self.bDestroyAfterComplete and UE.IsValid(localPawn) and self:IsWorldGuideCompleted(localPawn) then
        self:DisableWorldGuideEntry()
        return
    end
    self:ShowWorldGuideGoal(self:ResolveWorldGuideGoal(localPawn))
    if self.StartMode == "External" or not UE.IsValid(self.StartBox) then return end
    self.StartBox.OnComponentBeginOverlap:Add(self.OnWorldGuideEntry,self)
    self:RefreshWorldGuideEntry()
    if self.bFollowStartActor and self.StartLocationMode ~= "Node" then
        self.GuideEntryTimer,self.GuideEntryDelegate = UGCGameSystem.SetTimer(self,function()
            if UE.IsValid(self) then self:RefreshWorldGuideEntry() end
        end,math.max(0.1,self.GoalRefreshInterval),true)
    end
end

function BP_WorldGuideRoute:ReceiveEndPlay(reason)
    local game = UGCGameSystem.GetGameState()
    if UE.IsValid(game) and game.WorldGuideRoutes and game.WorldGuideRoutes[self.RegisteredGuideId] == self then
        game.WorldGuideRoutes[self.RegisteredGuideId] = nil
    end
    if not UGCGameSystem.IsServer() then
        self:DisableWorldGuideEntry()
        self:StopWorldGuide()
    end
    self.GuideGraph = nil
    local parent = BP_WorldGuideRoute.SuperClass
    if parent and parent.ReceiveEndPlay then parent.ReceiveEndPlay(self,reason) end
end

function BP_WorldGuideRoute:OnWorldGuideEntry(_,pawn,component)
    if UGCGameSystem.IsServer() then return end
    if not UE.IsValid(pawn) or pawn ~= UGCGameSystem.GetLocalPlayerPawn() or component ~= pawn.CapsuleComponent then return end
    local game = UGCGameSystem.GetGameState()
    local guide = UE.IsValid(game) and game.NewPlayerGuide
    if UE.IsValid(guide) and guide.EntryRoute == self then
        local ctrl = UGCGameSystem.GetLocalPlayerController()
        local state = UE.IsValid(ctrl) and ctrl.NewPlayerGuideState
        if type(state) ~= "table" or state.step ~= 0 then return end
    end
    Display.Log(self,"entry_triggered")
    self:StartWorldGuide(pawn)
end

-- 仅预留跨层表现接口。参数为本地角色、边类型、入口、出口和是否显示。
function BP_WorldGuideRoute:OnWorldGuideTransition(pawn,kind,fromPoint,toPoint,bVisible)
end

function BP_WorldGuideRoute:StartWorldGuide(pawn,options)
    if UGCGameSystem.IsServer() then return false end
    return Display.Start(UGCGameSystem.GetLocalPlayerController(),self,pawn,options)
end

function BP_WorldGuideRoute:IsWorldGuideActive(pawn)
    if UGCGameSystem.IsServer() then return false end
    local ctrl = UGCGameSystem.GetLocalPlayerController()
    local session = UE.IsValid(ctrl) and ctrl.WorldGuide
    return session and session.route == self and (not pawn or session.pawn == pawn) or false
end

function BP_WorldGuideRoute:UpdateWorldGuideTarget(pawn,options)
    if UGCGameSystem.IsServer() then return false end
    if not self:IsWorldGuideActive(pawn) then return false end
    return Display.UpdateTarget(UGCGameSystem.GetLocalPlayerController().WorldGuide,options)
end

-- 掉落或目标失效时由业务事件恢复，不保留周期刷新。
function BP_WorldGuideRoute:PauseWorldGuideUntilTarget()
    if UGCGameSystem.IsServer() then return end
    if not self:IsWorldGuideActive() then return end
    Display.Pause(UGCGameSystem.GetLocalPlayerController().WorldGuide,"waiting_for_target")
end

function BP_WorldGuideRoute:StopWorldGuide(pawn)
    if UGCGameSystem.IsServer() then return false end
    if not self:IsWorldGuideActive(pawn) then return false end
    Display.Stop(UGCGameSystem.GetLocalPlayerController())
    return true
end

function BP_WorldGuideRoute:GetWorldGuideCompletionKey(pawn)
    return Completion.GetKey(self,pawn)
end

function BP_WorldGuideRoute:IsWorldGuideCompleted(pawn)
    return Completion.IsRouteCompleted(self,pawn)
end

function BP_WorldGuideRoute:GetWorldGuideRunId(pawn)
    return Completion.NextRun(self,pawn)
end

-- 异步任务领取时保存 GetWorldGuideRunId，结算时传回同一轮次。
function BP_WorldGuideRoute:CompleteWorldGuide(pawn,runId)
    if not UGCGameSystem.IsServer() then return false end
    return Completion.Complete(self,pawn,runId or Completion.NextRun(self,pawn))
end

return BP_WorldGuideRoute
