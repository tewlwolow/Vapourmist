-- Approximates the sun tint from XE Mod Sky.fx for mesh and shader recolouring
-- Save as: tew/Vapourmist/components/sunColour.lua
local sunColour = {}

local WorldC = tes3.worldController

local function lerp(a, b, t)
	return a + (b - a) * t
end

local function mix(a, b, t)
	return { r = lerp(a.r, b.r, t), g = lerp(a.g, b.g, t), b = lerp(a.b, b.b, t) }
end

-- Night -> twilight colour -> day, peaking at the middle of the transition window
local function throughWindow(hour, start, stop, from, peak, to)
	local mid = (start + stop) / 2
	if hour < mid then
		return mix(from, peak, (hour - start) / (mid - start)), (hour - start) / (mid - start)
	end
	return mix(peak, to, (hour - mid) / (stop - mid)), (stop - hour) / (stop - mid)
end

-- Returns the sun colour for one weather, and how low the sun is (0 to 1)
local function forWeather(WtC, weather, hour)
	local riseStart = WtC.sunriseHour - WtC.sunPreSunriseTime
	local riseStop = WtC.sunriseHour + WtC.sunriseDuration + WtC.sunPostSunriseTime
	local setStart = WtC.sunsetHour - WtC.sunPreSunsetTime
	local setStop = WtC.sunsetHour + WtC.sunsetDuration + WtC.sunPostSunsetTime

	if hour >= riseStart and hour < riseStop then
		return throughWindow(hour, riseStart, riseStop,
			weather.sunNightColor, weather.sunSunriseColor, weather.sunDayColor)
	elseif hour >= setStart and hour < setStop then
		return throughWindow(hour, setStart, setStop,
			weather.sunDayColor, weather.sunSunsetColor, weather.sunNightColor)
	elseif hour >= riseStop and hour < setStart then
		return weather.sunDayColor, 0
	end
	return weather.sunNightColor, 0
end

-- base: {r, g, b}. strength: share of sun colour under a bright sun.
-- lowSunBoost: extra weight at dawn and dusk.
function sunColour.apply(base, strength, lowSunBoost)
	local WtC = WorldC.weatherController
	local hour = WorldC.hour.value

	local sun, lowSun = forWeather(WtC, WtC.currentWeather, hour)

	if WtC.nextWeather then
		local nextSun = forWeather(WtC, WtC.nextWeather, hour)
		sun = mix(sun, nextSun, math.clamp(WtC.transitionScalar, 0, 1))
	end

	-- Dim suns (night, overcast, storms) barely tint, as in the sky shader
	local luminance = sun.r * 0.299 + sun.g * 0.587 + sun.b * 0.114
	local weight = strength * math.clamp(luminance * 1.5, 0, 1)
	weight = math.clamp(weight * lerp(1, lowSunBoost, lowSun), 0, 1)

	return mix(base, sun, weight)
end

return sunColour
