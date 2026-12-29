---@class BP_Shop_C:AActor
---@field ShopBox UBoxComponent
---@field ShopMesh UStaticMeshComponent
---@field DefaultSceneRoot USceneComponent
--Edit Below--
local BP_Shop = {}

-- 商摊触发：只在客户端响应本机玩家进出 ShopBox；开店、关店和移动锁都由 PC.YXWidgetMangerComponent 负责。
-- 离开不关店；同一玩家的多个组件只触发一次，完整走出再进入才重新触发。

function BP_Shop:ReceiveBeginPlay()
    BP_Shop.SuperClass.ReceiveBeginPlay(self)
    if UGCGameSystem.IsServer() then
        return
    end
    if self.bShopBound then return end
    if not UE.IsValid(self.ShopBox) then
        ugcprint("[Shop] ShopBox 无效，未绑定重叠事件")
        return
    end
    self.bShopBound = true
    self.ShopBox.OnComponentBeginOverlap:Add(self.OnShopBoxBeginOverlap, self)
    self.ShopBox.OnComponentEndOverlap:Add(self.OnShopBoxEndOverlap, self)
    ugcprint("[Shop] 商摊触发盒已绑定")
end

function BP_Shop:ReceiveEndPlay()
    if not UGCGameSystem.IsServer() then
        if UE.IsValid(self.ShopBox) then
            self.ShopBox.OnComponentBeginOverlap:Remove(self.OnShopBoxBeginOverlap, self)
            self.ShopBox.OnComponentEndOverlap:Remove(self.OnShopBoxEndOverlap, self)
        end
        -- 商摊销毁时本次交互失效，交给管理器清理界面和锁
        local Manager = self:GetShopManager()
        if Manager then Manager:CloseCommerceShop(self) end
        self.ShopPawn = nil
        self.bShopBound = false
    end
    BP_Shop.SuperClass.ReceiveEndPlay(self)
end

-- 只认本机玩家；非玩家 Actor 取不到有效 PlayerKey
function BP_Shop:IsLocalPlayerActor(OtherActor)
    if not UE.IsValid(OtherActor) then
        return false
    end
    local PlayerKey = tonumber(UGCGameSystem.GetPlayerKeyByPlayerPawn(OtherActor))
    return PlayerKey ~= nil and PlayerKey > 0 and PlayerKey == UGCGameSystem.GetLocalPlayerKey()
end

function BP_Shop:GetShopManager()
    local PC = UGCGameSystem.GetLocalPlayerController()
    if not UE.IsValid(PC) then
        return nil
    end
    local WidgetMgr = PC.YXWidgetMangerComponent
    if not UE.IsValid(WidgetMgr) then
        return nil
    end
    return WidgetMgr
end

function BP_Shop:OnShopBoxBeginOverlap(OverlappedComponent, OtherActor, OtherComp, OtherBodyIndex, bFromSweep, SweepResult)
    if not self:IsLocalPlayerActor(OtherActor) then
        return
    end
    if self.ShopPawn == OtherActor then return end
    local Manager = self:GetShopManager()
    if not Manager then return end
    self.ShopPawn = OtherActor
    Manager:OpenCommerceShop(self)
end

function BP_Shop:OnShopBoxEndOverlap(Box, OtherActor)
    if not UE.IsValid(self.ShopPawn) then
        self.ShopPawn = nil
    elseif self.ShopPawn == OtherActor and not Box:IsOverlappingActor(OtherActor) then
        self.ShopPawn = nil
    end
end

return BP_Shop
