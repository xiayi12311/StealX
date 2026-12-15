local StrengthValue = {}

-- A bounded string also keeps the replicated attribute small.
local MaxDigits = 48

function StrengthValue.Normalize(Value)
    if type(Value) ~= "string" or #Value > MaxDigits or not Value:match("^[0-9]+$") then return end
    local Digits = Value:gsub("^0+", "")
    return Digits == "" and "0" or Digits
end

function StrengthValue.IsAtLeast(Value, Minimum)
    Value, Minimum = StrengthValue.Normalize(Value), StrengthValue.Normalize(Minimum)
    if not Value or not Minimum then return false end
    if #Value ~= #Minimum then return #Value > #Minimum end
    return Value >= Minimum
end

function StrengthValue.Add(Left, Right)
    Left, Right = StrengthValue.Normalize(Left), StrengthValue.Normalize(Right)
    if not Left or not Right then return end

    local Digits = {}
    local I, J, Carry = #Left, #Right, 0
    while I > 0 or J > 0 or Carry > 0 do
        local A = I > 0 and Left:byte(I) - 48 or 0
        local B = J > 0 and Right:byte(J) - 48 or 0
        local Sum = A + B + Carry
        Digits[#Digits + 1] = string.char(48 + Sum % 10)
        I, J, Carry = I - 1, J - 1, math.floor(Sum / 10)
    end
    if #Digits > MaxDigits then return end
    return table.concat(Digits):reverse()
end

function StrengthValue.Compact(Value)
    local Digits = StrengthValue.Normalize(Value)
    if not Digits then return "--" end

    local Length = #Digits
    if Length <= 4 then return Digits end

    local Count, Suffix
    if Length >= 17 then
        Count, Suffix = 1, "e" .. tostring(Length - 1)
    elseif Length >= 13 then
        Count, Suffix = Length - 12, "万亿"
    elseif Length >= 9 then
        Count, Suffix = Length - 8, "亿"
    else
        Count, Suffix = Length - 4, "万"
    end

    local Decimal = Digits:sub(Count + 1, Count + 2):gsub("0+$", "")
    return Digits:sub(1, Count) .. (Decimal == "" and "" or "." .. Decimal) .. Suffix
end

return StrengthValue
