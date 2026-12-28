-- UGCGameState 统一加载。整数接口保持非负 48 位，Decimal 接口另保留小数部分。
BigNumber = {}

-- A bounded string also keeps the replicated attribute small.
local MaxDigits = 48
local FallbackDigits = 6 -- 没有可用单位表时，超过六位就用科学计数法。

function BigNumber.Normalize(Value)
    if type(Value) ~= "string" or #Value > MaxDigits or not Value:match("^[0-9]+$") then return end
    local Digits = Value:gsub("^0+", "")
    return Digits == "" and "0" or Digits
end

-- 仅供本文件使用。拆成有效数字与十进制位移，指数受限后才允许补零。
function BigNumber.DecimalParts(Value, Limit)
    if type(Value) ~= "string" or #Value > Limit + 8 then return end
    local Mantissa, Exponent = Value:match("^([0-9.]+)[eE]([+-]?[0-9]+)$")
    if not Mantissa then Mantissa, Exponent = Value, "0" end
    local Whole, Fraction = Mantissa:match("^([0-9]+)%.([0-9]+)$")
    if not Whole then Whole, Fraction = Mantissa:match("^[0-9]+$"), "" end
    if not Whole or #Whole + #Fraction > Limit or #Exponent > 3 then return end
    local Digits = (Whole .. Fraction):gsub("^0+", "")
    if Digits == "" then return "0", 0 end
    return Digits, tonumber(Exponent) - #Fraction
end

-- 仅供本文件使用。配置和百分数移位后必须恰好是整数。
function BigNumber.ParseScaledConfig(Value, Places)
    if type(Value) ~= "string" then return end
    if Places == 0 and not Value:find("[eE]") then return BigNumber.Normalize(Value) end
    local Digits, Shift = BigNumber.DecimalParts(Value, MaxDigits)
    if not Digits then return end
    if Digits == "0" then return "0" end
    Shift = Shift + Places
    if #Digits + Shift > MaxDigits or #Digits + Shift < 1 then return end
    if Shift >= 0 then return Digits .. string.rep("0", Shift) end
    if Digits:sub(Shift):find("[^0]") then return end
    return Digits:sub(1, Shift - 1)
end

function BigNumber.ParseConfig(Value)
    return BigNumber.ParseScaledConfig(Value, 0)
end

-- 非负整数先比位数，等长时按数字字符串比较。非法输入返回 nil。
function BigNumber.Compare(Left, Right)
    Left, Right = BigNumber.Normalize(Left), BigNumber.Normalize(Right)
    if not Left or not Right then return end
    if #Left ~= #Right then return #Left < #Right and -1 or 1 end
    if Left == Right then return 0 end
    return Left < Right and -1 or 1
end

function BigNumber.IsAtLeast(Value, Minimum)
    local Order = BigNumber.Compare(Value, Minimum)
    return Order ~= nil and Order >= 0
end

function BigNumber.Add(Left, Right)
    Left, Right = BigNumber.Normalize(Left), BigNumber.Normalize(Right)
    if not Left or not Right then return end

    local Sum = BigNumber.AddDigits(Left, Right)
    if #Sum <= MaxDigits then return Sum end
end

-- 仅供本文件使用。小数对齐后按整数运算，恢复小数点再检查位数。
function BigNumber.AddDigits(Left, Right)
    local Digits = {}
    local I, J, Carry = #Left, #Right, 0
    while I > 0 or J > 0 or Carry > 0 do
        local A = I > 0 and Left:byte(I) - 48 or 0
        local B = J > 0 and Right:byte(J) - 48 or 0
        local Sum = A + B + Carry
        Digits[#Digits + 1] = string.char(48 + Sum % 10)
        I, J, Carry = I - 1, J - 1, math.floor(Sum / 10)
    end
    return table.concat(Digits):reverse()
end

-- 差值为负时返回 nil，扣到恰好为零时返回 "0"。
function BigNumber.Subtract(Left, Right)
    Left, Right = BigNumber.Normalize(Left), BigNumber.Normalize(Right)
    if not Left or not Right then return end

    return BigNumber.SubtractDigits(Left, Right)
end

-- 仅供本文件使用。两端均为已校验的无符号数字串。
function BigNumber.SubtractDigits(Left, Right)
    if #Left < #Right then return end
    local Digits, Borrow = {}, 0
    for I = #Left, 1, -1 do
        local J = I - #Left + #Right
        local Diff = Left:byte(I) - 48 - Borrow - (J > 0 and Right:byte(J) - 48 or 0)
        Borrow = Diff < 0 and 1 or 0
        Digits[#Digits + 1] = string.char(48 + Diff + 10 * Borrow)
    end
    if Borrow ~= 0 then return end
    local Result = table.concat(Digits):reverse():gsub("^0+", "")
    return Result == "" and "0" or Result
end

-- 仅供本文件使用。逐位乘加，每步都在双精度整数安全区间内。先保留中间进位，除完万分比再检查位数。
local MaxFactor = 900719925474099
function BigNumber.ProductDigits(Digits, Factor, Carry)
    if not Digits or type(Factor) ~= "number" or Factor < 0 or Factor > MaxFactor or Factor % 1 ~= 0 then return end
    if Factor == 0 or Digits == "0" then return string.format("%.0f", Carry) end
    local Result = {}
    for I = #Digits, 1, -1 do
        local Product = (Digits:byte(I) - 48) * Factor + Carry
        Result[#Result + 1] = string.char(48 + Product % 10)
        Carry = math.floor(Product / 10)
    end
    while Carry > 0 do
        Result[#Result + 1] = string.char(48 + Carry % 10)
        Carry = math.floor(Carry / 10)
    end
    return table.concat(Result):reverse()
end

function BigNumber.MultiplyInt(Value, Factor)
    local Product = BigNumber.ProductDigits(BigNumber.Normalize(Value), Factor, 0)
    if Product and #Product <= MaxDigits then return Product end
end

-- 仅倍率沿用浮点公式。拆成十进制有效数字和指数，金额逐位相乘，最后一次向上取整。
function BigNumber.MultiplyCeil(Value, Factor)
    local Base = BigNumber.Normalize(Value)
    if not Base or type(Factor) ~= "number" or Factor < 0 or Factor >= math.huge then return end
    if Factor % 1 == 0 and Factor <= MaxFactor then return BigNumber.MultiplyInt(Base, Factor) end
    local Digits, Shift = BigNumber.DecimalParts(string.format("%.15g", Factor), MaxDigits)
    if not Digits then return end
    local Product = BigNumber.ProductDigits(Base, tonumber(Digits:sub(1, 14)), 0)
    if #Digits == 15 then
        Product = BigNumber.AddDigits(Product .. "0", BigNumber.ProductDigits(Base, tonumber(Digits:sub(15)), 0))
    end
    if Base == "0" then return "0" end
    if Shift >= 0 then return BigNumber.Normalize(Product .. string.rep("0", Shift)) end
    local Count = #Product + Shift
    if Count <= 0 then return "1" end
    local Whole = Product:sub(1, Count)
    if Product:find("[1-9]", Count + 1) then Whole = BigNumber.AddDigits(Whole, "1") end
    return BigNumber.Normalize(Whole)
end

-- 百分数转为万分数，34.56 表示 34.56%，即 3456 个万分点。
function BigNumber.PercentToBP(Value)
    if type(Value) == "number" then Value = tostring(Value) end
    local Digits = BigNumber.ParseScaledConfig(Value, 2)
    local Rate = Digits and tonumber(Digits)
    if Rate and Rate <= MaxFactor then return Rate end
end

-- Rate 为总倍率的万分数，10000 表示一倍。调用方把返回的余量带入下次结算。
function BigNumber.MultiplyRatio(Value, Rate, Remainder)
    if Remainder == nil then Remainder = 0 end
    if type(Remainder) ~= "number" or Remainder < 0 or Remainder >= 10000 or Remainder % 1 ~= 0 then return end
    local Product = BigNumber.ProductDigits(BigNumber.Normalize(Value), Rate, Remainder)
    if not Product or #Product > MaxDigits + 4 then return end
    local Whole = #Product > 4 and Product:sub(1, -5) or "0"
    return Whole, tonumber(Product:sub(-4))
end

-- 仅供本文件使用。速度存档与复制使用普通十进制，整数和小数部分各限 48 位。
function BigNumber.DecimalText(Digits, Shift)
    if Digits == "0" then return "0" end
    local Point = #Digits + Shift
    if Point > MaxDigits or Point <= -MaxDigits then return end
    if Shift >= 0 then return Digits .. string.rep("0", Shift) end
    local Whole = Point > 0 and Digits:sub(1, Point) or "0"
    local Fraction = Point > 0 and Digits:sub(Point + 1) or string.rep("0", -Point) .. Digits
    Fraction = Fraction:gsub("0+$", "")
    if #Fraction > MaxDigits then return end
    return Fraction == "" and Whole or Whole .. "." .. Fraction
end

-- 可读旧版科学计数法存档。仅增减量允许负号，非法值不替换已有余额。
function BigNumber.ParseDecimal(Value, bSigned)
    if type(Value) == "number" then Value = tostring(Value) end
    if type(Value) ~= "string" or #Value > 2 * MaxDigits + 8 then return end
    if #Value <= MaxDigits and Value:match("^%d+$") then return BigNumber.Normalize(Value) end
    local Sign = Value:sub(1, 1)
    if Sign == "-" and not bSigned then return end
    if Sign == "-" or Sign == "+" then Value = Value:sub(2) end
    if Value:match("^%.%d") then Value = "0" .. Value end
    if Value:match("^%d+%.$") then Value = Value:sub(1, -2) end
    local Digits, Shift = BigNumber.DecimalParts(Value, 2 * MaxDigits)
    if not Digits then return end
    local Text = BigNumber.DecimalText(Digits, Shift)
    if Text and Sign == "-" and Text ~= "0" then return "-" .. Text end
    return Text
end

-- 输入为 ParseDecimal 返回的余额和有符号增量。扣减至多归零，正向溢出返回 nil。
function BigNumber.AdjustDecimal(Current, Delta)
    if type(Current) ~= "string" or type(Delta) ~= "string" then return end
    local bSubtract = Delta:sub(1, 1) == "-"
    if bSubtract then Delta = Delta:sub(2) end
    if not Current:find(".", 1, true) and not Delta:find(".", 1, true) then
        if bSubtract then
            local Order = BigNumber.Compare(Current, Delta)
            if not Order then return end
            if Order <= 0 then return "0" end
            return BigNumber.Subtract(Current, Delta)
        end
        return BigNumber.Add(Current, Delta)
    end
    local Left, A = BigNumber.DecimalParts(Current, 2 * MaxDigits)
    local Right, B = BigNumber.DecimalParts(Delta, 2 * MaxDigits)
    if not Left or not Right then return end
    if Right == "0" then return Current end
    if Left == "0" then return bSubtract and "0" or Delta end
    local Shift = math.min(A, B)
    Left = Left .. string.rep("0", A - Shift)
    Right = Right .. string.rep("0", B - Shift)
    local Result
    if bSubtract then
        Result = BigNumber.SubtractDigits(Left, Right) or "0"
    else
        Result = BigNumber.AddDigits(Left, Right)
    end
    return BigNumber.DecimalText(Result, Shift)
end

-- 对十进制数乘以万分倍率，小数随总值一并保存，跨步、跨局均不丢余量。
function BigNumber.MultiplyDecimalBP(Value, Rate)
    local Digits, Shift = BigNumber.DecimalParts(Value, 2 * MaxDigits)
    if not Digits then return end
    local Product = BigNumber.ProductDigits(Digits, Rate, 0)
    if Product then return BigNumber.DecimalText(Product, Shift - 4) end
end

-- 每局只整理一次单位表。按指数降序查找，表行顺序不影响结果。
function BigNumber.BuildUnits(Rows)
    local KeysByPower = {}
    for Key, Row in pairs(Rows) do
        local Power, Suffix = Row.Exponent, Row.Suffix
        if type(Suffix) == "string" and Suffix ~= "" and type(Power) == "number"
            and Power > 0 and Power < MaxDigits and Power % 1 == 0 then
            -- 同一档优先采用标准行名（如 E12），否则按行名排序，避免依赖遍历顺序。
            local Existing = KeysByPower[Power]
            local Standard = string.format("E%d", Power)
            if Existing == nil or Key == Standard or (Existing ~= Standard and tostring(Key) < tostring(Existing)) then
                KeysByPower[Power] = Key
            end
        end
    end
    local Units = {}
    for Power, Key in pairs(KeysByPower) do
        Units[#Units + 1] = { Power = Power, Suffix = Rows[Key].Suffix }
    end
    if #Units == 0 then return end
    table.sort(Units, function(A, B) return A.Power > B.Power end)
    -- 最高单位再往上一档时采用科学计数法，档距取末两档的指数差。
    local Step = Units[2] and Units[1].Power - Units[2].Power or Units[1].Power
    Units.ScientificAt = Units[1].Power + Step
    return Units
end

-- 只用于显示。显式参数优先，截断小数并去尾零，原始大数不转浮点数。
function BigNumber.Compact(Value, DecimalPlaces, CustomUnits)
    local Digits = BigNumber.Normalize(Value)
    if not Digits then return "--" end
    local State = UGCGameSystem and UGCGameSystem.GetGameState()
    local Config = State and UE.IsValid(State) and State:GetNumberDisplayConfig()
    local Units = CustomUnits or (Config and Config.Units)
    local Power, Suffix
    if #Digits > (Units and Units.ScientificAt or FallbackDigits) then
        Power = #Digits - 1
        Suffix = "e" .. tostring(Power)
    elseif Units then
        for _, Unit in ipairs(Units) do
            if #Digits > Unit.Power then
                Power, Suffix = Unit.Power, Unit.Suffix
                break
            end
        end
    end
    if not Power then return Digits end

    local Places = DecimalPlaces or (Config and Config.DecimalPlaces) or 2
    Places = math.max(0, math.min(Power, math.floor(Places)))
    local Count = #Digits - Power
    local Decimal = Digits:sub(Count + 1, Count + Places):gsub("0+$", "")
    return Digits:sub(1, Count) .. (Decimal == "" and "" or "." .. Decimal) .. Suffix
end

return BigNumber
