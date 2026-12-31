-- Mist module
-->>>---------------------------------------------------------------------------------------------<<<--

-- Package
local mistNIF = {}

-- Imports

---@module 'tew.Vapourmist.components.util'
local util = require("tew.Vapourmist.components.util")
---@fun
local debugLog = util.debugLog

---@module 'tew.Vapourmist.components.sunColour'
local sunColour = require("tew.Vapourmist.components.sunColour")

---@module 'tew.Vapourmist.config'
local config = require("tew.Vapourmist.config")

local conditionTimer, delayTimer, recolourTimer, postRainEndTimer
local postRainMist = false

-->>>---------------------------------------------------------------------------------------------<<<--
-- Constants

local RECOLOUR_INTERVAL = 0.1 -- real seconds
local TIMER_DURATION = 0.3

local CELL_SIZE = 8192

-- Identical for all three systems, so no texture outnumbers the others.
local PARTICLE_LIFESPAN = 22
local LIFESPAN_VARIANCE = 4
local BIRTHRATE = 1.5 -- per system, multiplied by draw distance
local PARTICLE_SIZE = 900
local EMITTER_DEPTH = 350

local PARTICLE_AMOUNT = 0.9   -- overall particle amount
local HORIZONTAL_SPREAD = 1.2 -- raise to cover more ground (thins the mist)

local CUTOFF_COEFF = 4

-- Lowest mist centre above water, so that no particle dips below the surface.
local WATER_CLEARANCE = PARTICLE_SIZE + EMITTER_DEPTH / 2

-- 1.0 = exactly the fog/sun blend; above 1.0 is lighter, below is darker.
local MIST_BRIGHTNESS = 0.96

local BLACK = { r = 0, g = 0, b = 0 }

-- Share of sun colour mixed into the mist colour
local SUN_STRENGTH = 0.15
local LOW_SUN_BOOST = 1.4

local HEIGHTS = { 1156, 1200, 1260, 1300 }

local wetWeathers = {
	["Rain"] = true,
	["Thunderstorm"] = true,
}

---@type niNode
local MESH = tes3.loadMesh("tew\\Vapourmist\\vapourmist.nif")

local NAME_MAIN = "tew_Mist"
local NAME_EMITTER = "tew_Mist_Emitter"
local NAME_PARTICLE_SYSTEMS = {
	"tew_Mist_ParticleSystem_1",
	"tew_Mist_ParticleSystem_2",
	"tew_Mist_ParticleSystem_3",
}

-->>>---------------------------------------------------------------------------------------------<<<--
-- Structures

local toWeather

local WtC = tes3.worldController.weatherController
local WorldC = tes3.worldController

-->>>---------------------------------------------------------------------------------------------<<<--
-- Functions


-- Helper logic

local function getMistPosition(cell)
	local average = 0
	local denom = 0

	for stat in cell:iterateReferences() do
		average = average + stat.position.z
		denom = denom + 1
	end

	local height = HEIGHTS[math.random(#HEIGHTS)]

	if average == 0 or denom == 0 then
		return height
	else
		return (average / denom) + height
	end
end

-- Exteriors have water at 0; interiors behaving as exteriors may have their own level.
local function getMinimumHeight(cell)
	if cell.isInterior then
		if not cell.hasWater then return -math.huge end
		return cell.waterLevel + WATER_CLEARANCE
	end
	return WATER_CLEARANCE
end

local function isAvailable(weather, gameHour)
	local weatherName = weather.name

	local cell = tes3.getPlayerCell()
	if not cell then return end

	if config.blockedMist[weatherName] or not cell.isOrBehavesAsExterior then
		return false
	end

	local dawnOrDusk = (gameHour > WtC.sunriseHour - 1 and gameHour < WtC.sunriseHour + 1.5)
		or (gameHour >= WtC.sunsetHour - 0.4 and gameHour < WtC.sunsetHour + 2)

	return postRainMist
		or config.mistyWeathers[weatherName]
		or (dawnOrDusk and not wetWeathers[weatherName])
end

local function getParticleSystemSize(drawDistance)
	return (CELL_SIZE * drawDistance)
end

local function getCutoffDistance(drawDistance)
	return getParticleSystemSize(drawDistance) / CUTOFF_COEFF
end

local function isPlayerClouded()
	debugLog("Checking if player is clouded.")
	local mistMesh
	local vfxRoot = tes3.worldController.vfxManager.worldVFXRoot
	for _, node in pairs(vfxRoot.children) do
		if node and node.name == NAME_MAIN then
			local emitter = node:getObjectByName(NAME_EMITTER)
			if not emitter.appCulled then
				mistMesh = node
				local mp = tes3.mobilePlayer
				local playerPos = mp.position:copy()
				local drawDistance = mge.distantLandRenderConfig.drawDistance
				-- Horizontal distance only: height must not count.
				local dx = playerPos.x - mistMesh.translation.x
				local dy = playerPos.y - mistMesh.translation.y
				return math.sqrt(dx * dx + dy * dy) < getCutoffDistance(drawDistance)
			end
		end
	end
end


-- Hide/show logic

local function detach(node)
	local vfxRoot = tes3.worldController.vfxManager.worldVFXRoot
	vfxRoot:detachChild(node)
	debugLog("Mist detached.")
end

function mistNIF.detachAll()
	local vfxRoot = tes3.worldController.vfxManager.worldVFXRoot
	if not vfxRoot then return end
	debugLog("Detaching all mist...")
	for _, node in pairs(vfxRoot.children) do
		if node and node.name == NAME_MAIN then
			detach(node)
		end
	end
	debugLog("All mist detached.")
end

---@param node niNode
---@param bool boolean
local function switchAppCull(node, bool)
	local emitter = node:getObjectByName(NAME_EMITTER)
	if (emitter.appCulled ~= bool) then
		emitter.appCulled = bool
		emitter:update()
	end
end

local function appCull(node)
	local emitter = node:getObjectByName(NAME_EMITTER)
	if not (emitter.appCulled) then
		switchAppCull(node, true)
		timer.start {
			type = timer.simulate,
			duration = PARTICLE_LIFESPAN + LIFESPAN_VARIANCE,
			iterations = 1,
			persist = false,
			callback = function()
				-- Only remove the set this timer was started for.
				if node.parent then detach(node) end
			end,
		}
		debugLog("Mist appculled.")
	else
		debugLog("Mist already appculled. Skipping.")
	end
end

local function appCullAll()
	debugLog("Appculling all mist.")
	local vfxRoot = tes3.worldController.vfxManager.worldVFXRoot
	for _, node in pairs(vfxRoot.children) do
		if node and node.name == NAME_MAIN then
			appCull(node)
		end
	end
end

-- Colour logic

local function getMistColourMix(fogComp, skyComp)
	return math.lerp(fogComp, skyComp, 0.03)
end

local function getModifiedColour(comp)
	return math.clamp(math.lerp(comp, 1.0, 0.01), 0.03, 0.88)
end

-- Calculate output colours from current fog colour --
local function getOutputValues()
	local currentFogColor = WtC.currentFogColor:copy()
	local currentSkyColor = WtC.currentSkyColor:copy()
	local weatherColour = {
		r = getMistColourMix(currentFogColor.r, currentSkyColor.r),
		g = getMistColourMix(currentFogColor.g, currentSkyColor.g),
		b = getMistColourMix(currentFogColor.b, currentSkyColor.b),
	}
	weatherColour = sunColour.apply(weatherColour, SUN_STRENGTH, LOW_SUN_BOOST)
	return {
		colours = {
			r = getModifiedColour(weatherColour.r),
			g = getModifiedColour(weatherColour.g),
			b = getModifiedColour(weatherColour.b),
		},
	}
end


local function reColourAll(mistColour, angle)
	local vfxRoot = tes3.worldController.vfxManager.worldVFXRoot
	for _, node in pairs(vfxRoot.children) do
		if node and node.name == NAME_MAIN then
			for _, name in ipairs(NAME_PARTICLE_SYSTEMS) do
				local particleSystem = node:getObjectByName(name)

				local controller = particleSystem.controller
				controller.planarAngle = angle
				local colorModifier = controller.particleModifiers

				for _, key in pairs(colorModifier.colorData.keys) do
					key.color.r = 0
					key.color.g = 0
					key.color.b = 0
				end

				local materialProperty = particleSystem.materialProperty
				materialProperty.emissive = {
					r = math.min(mistColour.r * MIST_BRIGHTNESS, 1),
					g = math.min(mistColour.g * MIST_BRIGHTNESS, 1),
					b = math.min(mistColour.b * MIST_BRIGHTNESS, 1),
				}
				materialProperty.specular = BLACK
				materialProperty.diffuse = BLACK
				materialProperty.ambient = BLACK

				particleSystem:update()
				particleSystem:updateProperties()
				particleSystem:updateEffects()
			end
			node:update()
			node:updateProperties()
			node:updateEffects()
		end
	end
end

local function reColour()
	local output = getOutputValues()
	local mistColour = output.colours

	-- Drift with the wind, like the clouds.
	local wind = WtC.windVelocityCurrWeather:normalized()
	local angle = math.atan2(wind.y, wind.x) % (2 * math.pi)

	reColourAll(mistColour, angle)
end


-- NIF values logic

local function deployEmitter(particleSystem)
	local drawDistance = mge.distantLandRenderConfig.drawDistance

	local controller = particleSystem.controller

	controller.birthRate = BIRTHRATE * drawDistance * PARTICLE_AMOUNT
	controller.useBirthRate = true

	controller.lifespan = PARTICLE_LIFESPAN
	controller.lifespanVariance = LIFESPAN_VARIANCE
	controller.initialSize = PARTICLE_SIZE

	-- Never stop emitting while the mist set exists.
	controller.emitStopTime = 1000000000

	local effectSize = getParticleSystemSize(drawDistance)

	controller.emitterWidth = effectSize * HORIZONTAL_SPREAD
	controller.emitterHeight = effectSize * HORIZONTAL_SPREAD
	controller.emitterDepth = EMITTER_DEPTH

	-- Travel level with the ground (0 would be straight up).
	controller.declinationAngle = math.pi / 2
	controller.declinationAngleVariation = 0
	controller.planarAngleVariation = 0

	particleSystem:update()
	particleSystem:updateProperties()
	particleSystem:updateEffects()
	debugLog("Emitter deployed.")
end

local function addMist()
	debugLog("Adding mist.")
	local vfxRoot = tes3.worldController.vfxManager.worldVFXRoot
	local cell = tes3.getPlayerCell()

	local mp = tes3.mobilePlayer
	if not mp or not mp.position then return end

	local playerPos = mp.position:copy()

	local mistPosition = tes3vector3.new(
		playerPos.x,
		playerPos.y,
		math.max(getMistPosition(cell), getMinimumHeight(cell))
	)

	local mistMesh = MESH:clone()
	mistMesh:clearTransforms()
	mistMesh.translation = mistPosition

	-- Set up this new copy directly: older, fading copies may also be attached.
	for _, name in ipairs(NAME_PARTICLE_SYSTEMS) do
		local particleSystem = mistMesh:getObjectByName(name)
		if particleSystem then
			deployEmitter(particleSystem)
		end
	end

	mistMesh.appCulled = false
	mistMesh:update()
	mistMesh:updateProperties()
	mistMesh:updateEffects()
	vfxRoot:attachChild(mistMesh)
	reColour()
	debugLog("Mist added.")
end

-- Conditions logic

local function waitingCheck()
	debugLog("Starting waiting check.")
	local mp = tes3.mobilePlayer
	local gameHour = WorldC.hour.value

	if (not mp) or (mp and (mp.waiting or mp.sleeping or mp.traveling)) then
		toWeather = WtC.nextWeather or WtC.currentWeather
		if not (isAvailable(toWeather, gameHour)) then
			debugLog("Player waiting or travelling and mist not available.")
			mistNIF.detachAll()
		end
	end
	mistNIF.conditionCheck()
end

function mistNIF.onWaitMenu(e)
	local element = e.element
	element:registerAfter(tes3.uiEvent.destroy, function()
		waitingCheck()
	end)
end

function mistNIF.onWeatherChanged(e)
	debugLog("Starting weather check.")
	local fromWeather = e.from
	toWeather = e.to
	local gameHour = WorldC.hour.value

	if not isAvailable(toWeather, gameHour) then
		appCullAll()
	end

	if wetWeathers[fromWeather.name] and config.blockedMist[toWeather.name] ~= true then
		debugLog("Setting timer for post-rain mist.")
		-- Slight offset so it makes sense --
		util.removeTimers({ delayTimer, postRainEndTimer })
		delayTimer = timer.start {
			type = timer.game,
			iterations = 1,
			duration = 0.15,
			persist = false,
			callback = function()
				debugLog("Deploying post-rain mist.")
				postRainMist = true
				mistNIF.conditionCheck()
			end,
		}
		postRainEndTimer = timer.start {
			type = timer.game,
			iterations = 1,
			duration = 0.6,
			persist = false,
			callback = function()
				postRainMist = false
			end,
		}
	end
	mistNIF.conditionCheck()
end

function mistNIF.conditionCheck()
	local cell = tes3.getPlayerCell()
	if not cell then return end
	if not cell.isOrBehavesAsExterior then
		mistNIF.detachAll()
		return
	end

	local gameHour = WorldC.hour.value

	toWeather = WtC.nextWeather or WtC.currentWeather

	if isAvailable(toWeather, gameHour) then
		if not isPlayerClouded() then
			debugLog("Player not clouded and conditions eligible. Adding mist.")
			-- Let the old mist fade out while the new mist builds up.
			appCullAll()
			addMist()
		end
	else
		appCullAll()
	end
end

-- Time and event logic

local function startTimer()
	conditionTimer = timer.start {
		duration = TIMER_DURATION,
		callback = mistNIF.conditionCheck,
		iterations = -1,
		type = timer.game,
		persist = false,
	}
end


-- Register events, timers and reset values --
function mistNIF.onLoaded()
	if not tes3.player then return end
	debugLog("Game loaded.")
	postRainMist = false
	util.removeTimers({ recolourTimer })
	recolourTimer = timer.start {
		type = timer.simulate,
		duration = RECOLOUR_INTERVAL,
		iterations = -1,
		persist = false,
		callback = reColour,
	}
	startTimer()
	mistNIF.detachAll()
	mistNIF.conditionCheck()
end

function mistNIF.cleanup()
	mistNIF.detachAll()
	util.removeTimers({ conditionTimer, recolourTimer, delayTimer, postRainEndTimer })
	postRainMist = false
	toWeather = nil
	conditionTimer, delayTimer, recolourTimer, postRainEndTimer = nil, nil, nil, nil
end

return mistNIF
