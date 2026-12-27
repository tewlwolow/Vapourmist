-- Clouds module
-->>>---------------------------------------------------------------------------------------------<<<--

-- Package
local clouds = {}

-- Imports
---@module 'tew.Vapourmist.components.util'
local util = require("tew.Vapourmist.components.util")
local debugLog = util.debugLog

---@module 'tew.Vapourmist.components.sunColour'
local sunColour = require("tew.Vapourmist.components.sunColour")

---@module 'tew.Vapourmist.config'
local config = require("tew.Vapourmist.config")

local conditionTimer, delayTimer, appCullTimer

-->>>---------------------------------------------------------------------------------------------<<<--
-- Constants

local TIMER_DURATION = 0.25
local CELL_SIZE = 8192

-- Identical for all four systems, so no texture outnumbers the others.
local PARTICLE_LIFESPAN = 20
local LIFESPAN_VARIANCE = 4
local BIRTHRATE = 1.0      -- per system, multiplied by draw distance
local PARTICLE_SIZE = 2700
local EMITTER_DEPTH = 1200 -- vertical scatter; keeps all clouds at roughly one height

-- Overall particle amount for every emitter.
local PARTICLE_AMOUNT = 0.6

local MIN_SPEED = 15
local CUTOFF_COEFF = 4

-- 1.0 = exactly the fog/sun blend; above 1.0 is lighter, below is darker.
local CLOUD_BRIGHTNESS = 1.1

local BLACK = { r = 0, g = 0, b = 0 }

-- How far the clouds spread horizontally, the same for every emitter.
-- 1.0 = base size; raise if you can see the edge of the cloud cover.
local HORIZONTAL_SPREAD = 1.5

-- Share of sun colour mixed into the fog colour
local SUN_STRENGTH = 0.3
local LOW_SUN_BOOST = 1.4

local HEIGHTS = { 5600, 5900, 6300, 6200, 6800, 7100, 7500, 7900, 8200, 8500, 9200, 9800 }

local CLOUD_BASE_HEIGHT_OFFSET = 0

---@type niNode
local MESH = tes3.loadMesh("tew\\Vapourmist\\vapourcloud.nif")

local NAME_MAIN = "tew_Clouds"
local NAME_EMITTER = "tew_Clouds_Emitter"

local NAME_PARTICLE_SYSTEMS = {
	"tew_Clouds_ParticleSystem_1",
	"tew_Clouds_ParticleSystem_2",
	"tew_Clouds_ParticleSystem_3",
	"tew_Clouds_ParticleSystem_4",
}

-- One entry per height level; all four systems currently share one.
local CLOUD_LAYERS = {
	{ heightOffset = 0, systems = NAME_PARTICLE_SYSTEMS },
}

-->>>---------------------------------------------------------------------------------------------<<<--
-- Structures

local toWeather, recolourRegistered

local WtC = tes3.worldController.weatherController

-->>>---------------------------------------------------------------------------------------------<<<--
-- Functions

-- Helper logic

local function getCloudPosition(cell)
	local average = 0
	local denom = 0

	for stat in cell:iterateReferences() do
		average = average + stat.position.z
		denom = denom + 1
	end

	local height = HEIGHTS[math.random(#HEIGHTS)]

	if denom == 0 then
		return height
	end

	return (average / denom) + height
end

local function isAvailable(weather)
	local cell = tes3.getPlayerCell()
	if not cell then return end

	local weatherName = weather.name

	return not config.blockedCloud[weatherName]
		and config.cloudyWeathers[weatherName]
		and cell.isOrBehavesAsExterior
end

local function getParticleSystemSize(drawDistance)
	return (CELL_SIZE * drawDistance) * 1.5
end

local function getCutoffDistance(drawDistance)
	return getParticleSystemSize(drawDistance) / CUTOFF_COEFF
end

local function isPlayerClouded()
	debugLog("Checking if player is clouded.")

	local vfxRoot = tes3.worldController.vfxManager.worldVFXRoot

	for _, node in pairs(vfxRoot.children) do
		if node and node.name == NAME_MAIN then
			local emitter = node:getObjectByName(NAME_EMITTER)

			if emitter and not emitter.appCulled then
				local playerPos = tes3.mobilePlayer.position:copy()
				local drawDistance = mge.distantLandRenderConfig.drawDistance

				-- Horizontal distance only: layer height must not count.
				local dx = playerPos.x - node.translation.x
				local dy = playerPos.y - node.translation.y

				return math.sqrt(dx * dx + dy * dy)
					< getCutoffDistance(drawDistance)
			end
		end
	end
end

-- Hide/show logic

local function detach(node)
	local vfxRoot = tes3.worldController.vfxManager.worldVFXRoot
	vfxRoot:detachChild(node)
	debugLog("Cloud detached.")
end

function clouds.detachAll()
	local vfxRoot = tes3.worldController.vfxManager.worldVFXRoot
	if not vfxRoot then return end

	debugLog("Detaching all clouds...")

	for _, node in pairs(vfxRoot.children) do
		if node and node.name == NAME_MAIN then
			detach(node)
		end
	end

	debugLog("All clouds detached.")
end

local function detachAppCulled(state)
	local vfxRoot = tes3.worldController.vfxManager.worldVFXRoot
	if not vfxRoot then return end

	debugLog("Detaching clouds with appCulled state: " .. tostring(state))

	for _, node in pairs(vfxRoot.children) do
		if node and node.name == NAME_MAIN then
			local emitter = node:getObjectByName(NAME_EMITTER)

			if emitter and emitter.appCulled == state then
				detach(node)
			end
		end
	end

	debugLog("Clouds with appCulled state: " .. tostring(state) .. " detached.")
end

---@param node niNode
---@param bool boolean
local function switchAppCull(node, bool)
	local emitter = node:getObjectByName(NAME_EMITTER)

	if emitter and emitter.appCulled ~= bool then
		emitter.appCulled = bool
		emitter:update()
	end
end

local function appCull(node)
	local emitter = node:getObjectByName(NAME_EMITTER)
	if not emitter then return end

	if not emitter.appCulled then
		switchAppCull(node, true)

		appCullTimer = timer.start {
			type = timer.simulate,
			duration = PARTICLE_LIFESPAN + LIFESPAN_VARIANCE,
			iterations = 1,
			persistent = false,
			callback = function()
				detachAppCulled(true)
			end,
		}

		debugLog("Clouds appculled.")
	else
		debugLog("Clouds already appculled. Skipping.")
	end
end

local function appCullAll()
	debugLog("Appculling all clouds.")

	local vfxRoot = tes3.worldController.vfxManager.worldVFXRoot
	if not vfxRoot then return end

	for _, node in pairs(vfxRoot.children) do
		if node and node.name == NAME_MAIN then
			appCull(node)
		end
	end
end

-- Colour logic

local function getOutputValues()
	local currentFogColor = WtC.currentFogColor:copy()

	local weatherColour = sunColour.apply(currentFogColor, SUN_STRENGTH, LOW_SUN_BOOST)

	local wind = WtC.windVelocityCurrWeather:normalized():copy()

	return {
		colours = weatherColour,
		angle = math.atan2(wind.y, wind.x) % (2 * math.pi),
		speed = math.max(WtC.currentWeather.cloudsSpeed * 5 * config.speedCoefficient, MIN_SPEED),
	}
end

local function reColourAll(cloudColour, speed, angle)
	local vfxRoot = tes3.worldController.vfxManager.worldVFXRoot
	if not vfxRoot then return end

	for _, node in pairs(vfxRoot.children) do
		if node and node.name == NAME_MAIN then
			for _, name in ipairs(NAME_PARTICLE_SYSTEMS) do
				local particleSystem = node:getObjectByName(name)

				if particleSystem and particleSystem.controller then
					local controller = particleSystem.controller
					local colorModifier = controller.particleModifiers

					controller.speed = speed
					controller.planarAngle = angle

					if colorModifier and colorModifier.colorData then
						for _, key in pairs(colorModifier.colorData.keys) do
							key.color.r = 0
							key.color.g = 0
							key.color.b = 0
						end
					end

					local materialProperty = particleSystem.materialProperty

					if materialProperty then
						materialProperty.emissive = {
							r = math.min(cloudColour.r * CLOUD_BRIGHTNESS, 1),
							g = math.min(cloudColour.g * CLOUD_BRIGHTNESS, 1),
							b = math.min(cloudColour.b * CLOUD_BRIGHTNESS, 1),
						}
						materialProperty.specular = BLACK
						materialProperty.diffuse = BLACK
						materialProperty.ambient = BLACK
					end

					particleSystem:update()
					particleSystem:updateProperties()
					particleSystem:updateEffects()
					node:update()
					node:updateProperties()
					node:updateEffects()
				end
			end
		end
	end
end

local function reColour()
	local output = getOutputValues()
	reColourAll(output.colours, output.speed, output.angle)
end

-- NIF values logic

local function deployEmitter(particleSystem, name, drawDistance)
	local controller = particleSystem.controller
	if not controller then
		debugLog("No controller found for particle system: " .. name)
		return
	end

	controller.birthRate = BIRTHRATE * drawDistance * PARTICLE_AMOUNT
	controller.useBirthRate = true

	controller.lifespan = PARTICLE_LIFESPAN
	controller.lifespanVariance = LIFESPAN_VARIANCE
	controller.initialSize = PARTICLE_SIZE

	-- Never stop emitting while the cloud set exists.
	controller.emitStopTime = 1000000000

	local effectSize = getParticleSystemSize(drawDistance)

	-- Width and height are the two horizontal sides: keep them equal.
	controller.emitterWidth = effectSize * HORIZONTAL_SPREAD
	controller.emitterHeight = effectSize * HORIZONTAL_SPREAD
	controller.emitterDepth = EMITTER_DEPTH

	-- Travel horizontally (0 = straight up, pi/2 = level with the ground).
	controller.declinationAngle = math.pi / 2
	controller.declinationAngleVariation = 0
	controller.planarAngleVariation = 0

	debugLog("Emitter: " .. name)
	debugLog("Emitter width: " .. controller.emitterWidth)
	debugLog("Emitter height: " .. controller.emitterHeight)
	debugLog("Emitter depth: " .. controller.emitterDepth)

	particleSystem:update()
	particleSystem:updateProperties()
	particleSystem:updateEffects()
end

---@param position tes3vector3
local function addLayer(layer, position, drawDistance)
	local vfxRoot = tes3.worldController.vfxManager.worldVFXRoot
	if not vfxRoot then return end

	local wanted = {}
	for _, name in ipairs(layer.systems) do
		wanted[name] = true
	end

	---@type niNode
	local cloudMesh = MESH:clone()

	cloudMesh:clearTransforms()
	cloudMesh.translation = position

	local cloudNode = cloudMesh:getObjectByName(NAME_MAIN) or cloudMesh

	for _, name in ipairs(NAME_PARTICLE_SYSTEMS) do
		local particleSystem = cloudNode:getObjectByName(name)

		if not particleSystem then
			debugLog("Particle system not found: " .. name)
		elseif wanted[name] then
			deployEmitter(particleSystem, name, drawDistance)
		else
			particleSystem.parent:detachChild(particleSystem)
		end
	end

	cloudMesh.appCulled = false
	cloudMesh:update()
	cloudMesh:updateProperties()
	cloudMesh:updateEffects()

	vfxRoot:attachChild(cloudMesh)
end

local function addClouds()
	debugLog("Adding clouds.")

	local cell = tes3.getPlayerCell()
	if not cell then return end

	local mp = tes3.mobilePlayer
	if not mp or not mp.position then return end

	local playerPos = mp.position:copy()
	local drawDistance = mge.distantLandRenderConfig.drawDistance

	-- Picked once, so the gap between layers stays the same.
	local baseHeight = getCloudPosition(cell) + CLOUD_BASE_HEIGHT_OFFSET

	for _, layer in ipairs(CLOUD_LAYERS) do
		local position = tes3vector3.new(
			playerPos.x,
			playerPos.y,
			baseHeight + layer.heightOffset
		)
		addLayer(layer, position, drawDistance)
	end

	-- Apply wind direction and colour straight away.
	reColour()

	debugLog("Clouds added.")
end

-- Conditions logic

local function waitingCheck()
	debugLog("Starting waiting check.")

	local mp = tes3.mobilePlayer

	if (not mp) or (mp and (mp.waiting or mp.sleeping or mp.traveling)) then
		toWeather = WtC.nextWeather or WtC.currentWeather

		if not isAvailable(toWeather) then
			debugLog("Player waiting or travelling and clouds not available.")
			clouds.detachAll()
		end
	end

	clouds.conditionCheck()
end

function clouds.onWaitMenu(e)
	local element = e.element

	element:registerAfter(tes3.uiEvent.destroy, function()
		waitingCheck()
	end)
end

function clouds.onWeatherChanged()
	debugLog("Starting weather check.")

	toWeather = WtC.nextWeather or WtC.currentWeather

	if not isAvailable(toWeather) then
		appCullAll()
		return
	end

	if WtC.nextWeather and WtC.transitionScalar < 0.6 then
		debugLog("Weather transition in progress. Adding clouds in a bit.")

		delayTimer = timer.start {
			type = timer.game,
			iterations = 1,
			duration = 0.2,
			callback = clouds.onWeatherChanged,
		}
	else
		clouds.conditionCheck()
	end
end

function clouds.conditionCheck()
	local cell = tes3.getPlayerCell()
	if not cell or not cell.isOrBehavesAsExterior then return end

	toWeather = WtC.nextWeather or WtC.currentWeather

	if isAvailable(toWeather) then
		if not isPlayerClouded() then
			debugLog("Player not clouded and conditions eligible. Adding clouds.")
			-- Let the old clouds fade out while the new ones build up.
			appCullAll()
			addClouds()
		end
	else
		appCullAll()
	end
end

-- Time and event logic

local function startTimer()
	conditionTimer = timer.start {
		duration = TIMER_DURATION,
		callback = clouds.conditionCheck,
		iterations = -1,
		type = timer.game,
		persist = false,
	}
end

-- Register events, timers and reset values --

function clouds.onLoaded()
	if not tes3.player then return end

	debugLog("Game loaded.")

	if not recolourRegistered then
		event.register(tes3.event.simulate, reColour)
		recolourRegistered = true
	end

	startTimer()
	clouds.detachAll()
	clouds.conditionCheck()
end

function clouds.cleanup()
	clouds.detachAll()
	util.removeTimers({ conditionTimer, appCullTimer, delayTimer })

	if recolourRegistered then
		event.unregister(tes3.event.simulate, reColour)
		recolourRegistered = false
	end

	conditionTimer, delayTimer, appCullTimer = nil, nil, nil
end

return clouds
