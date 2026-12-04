UGCGameSystem.UGCRequire('Script.GameAttribute.game_attribute_type')
local UGCGlobalDamageCalculation = {}

function UGCGlobalDamageCalculation:GetCalculationResult(Context, ExtraResult)
    local VictimActor				= UGCAttributeSystem.GetVictimFromContext(Context)      --受害者
    local Causer					= UGCAttributeSystem.GetCauserFromContext(Context)      --枪等武器或者人(空手情况)
    local InstigatorController      = UGCAttributeSystem.GetInstigatorFromContext(Context)  --攻击者的Controller
    local CauserActor = UGCGameSystem.GetPlayerPawnByPlayerController(InstigatorController)  --攻击者角色
    print("[UGCGlobalDamageCalculation] Context CauserActor --->"..tostring(CauserActor))
    print("[UGCGlobalDamageCalculation] Context VictimActor --->"..tostring(VictimActor))  
    
    if UE.IsA(InstigatorController,UE.LoadClass(UGCGameSystem.GetUGCResourcesFullPath('Asset/Blueprint/UGCPlayerController.UGCPlayerController_C'))) and VictimActor == CauserActor then
        -- ugcprint("[UGCGlobalDamageCalculation] Self damage:"..tostring(SourceMagnitude))
        return 0
    end

    -- 传入的原始伤害数值
    local SkillAttack = UGCAttributeSystem.GetSourceMagnitudeFromContext(Context)
    print("[UGCGlobalDamageCalculation] Context SkillAttack --->"..tostring(SkillAttack))
    
    return SkillAttack, ExtraResult
end



return UGCGlobalDamageCalculation