-- Discord: prorsole.dev | Roblox: cobra1313

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local Debris = game:GetService("Debris")
local TweenService = game:GetService("TweenService")
local Lighting = game:GetService("Lighting")
local Workspace = game:GetService("Workspace")
local CollectionService = game:GetService("CollectionService")

-- Centralized configuration: every tunable value lives here so the
-- system can be rebalanced without touching the logic below.
local CONFIG = {
	COOLDOWN_SECONDS = 60,

	METEOR_WARNING_DURATION = 5,
	METEOR_COUNT = 14,
	METEOR_SPAWN_HEIGHT = 250,
	METEOR_FALL_TIME = 2.2,
	METEOR_IMPACT_RADIUS = 18,
	METEOR_MAX_DAMAGE = 55,
	SPAWN_AREA_SIZE = Vector3.new(180, 0, 180),
	SPAWN_AREA_CENTER = Vector3.new(0, 0, 0),

	EARTHQUAKE_DURATION = 6,
	EARTHQUAKE_INTENSITY = 0.6,
	EARTHQUAKE_TAG = "Shakeable",
}

local lastTriggerTime = -math.huge

-- Tracks how many times each disaster type has been triggered on the
-- current server, indexed by command name.
local disasterStats = {}

local function recordDisasterUsage(disasterName)
	disasterStats[disasterName] = (disasterStats[disasterName] or 0) + 1
end

-- Returns a readable summary of usage counts, useful for debugging
-- balance or displaying it in an admin panel later on.
local function getDisasterStatsSummary()
	local parts = {}
	for name, count in pairs(disasterStats) do
		table.insert(parts, string.format("%s: %d", name, count))
	end
	table.sort(parts)
	return table.concat(parts, ", ")
end

-- Casts a ray downward to find the real ground height at a given XZ
-- position, so meteors don't end up floating or buried if the map
-- has uneven terrain.
local function findGroundPosition(originPosition)
	local raycastParams = RaycastParams.new()
	raycastParams.FilterType = Enum.RaycastFilterType.Exclude
	raycastParams.FilterDescendantsInstances = {}

	local result = Workspace:Raycast(originPosition, Vector3.new(0, -1000, 0), raycastParams)
	if result then
		return result.Position
	end
	return Vector3.new(originPosition.X, 0, originPosition.Z)
end

-- Generates a random point inside the rectangle defined by
-- SPAWN_AREA_SIZE, centered on SPAWN_AREA_CENTER.
local function randomSpawnXZ()
	local halfX = CONFIG.SPAWN_AREA_SIZE.X / 2
	local halfZ = CONFIG.SPAWN_AREA_SIZE.Z / 2
	local x = CONFIG.SPAWN_AREA_CENTER.X + (math.random() * 2 - 1) * halfX
	local z = CONFIG.SPAWN_AREA_CENTER.Z + (math.random() * 2 - 1) * halfZ
	return x, z
end

-- Meteor class implemented with metatables: each meteor is its own
-- instance with state (positions, Part) and behavior (falling, impact),
-- which avoids duplicating logic when many are spawned at once.
local Meteor = {}
Meteor.__index = Meteor

function Meteor.new(spawnPosition, groundPosition)
	local self = setmetatable({}, Meteor)
	self.SpawnPosition = spawnPosition
	self.GroundPosition = groundPosition

	self.Part = Instance.new("Part")
	self.Part.Shape = Enum.PartType.Ball
	self.Part.Size = Vector3.new(4, 4, 4)
	self.Part.Material = Enum.Material.Neon
	self.Part.Color = Color3.fromRGB(255, 111, 30)
	self.Part.Anchored = true -- moved manually via CFrame, not by engine physics
	self.Part.CanCollide = false
	self.Part.CFrame = CFrame.new(spawnPosition)
	self.Part.Parent = Workspace

	local light = Instance.new("PointLight")
	light.Color = Color3.fromRGB(255, 140, 40)
	light.Range = 20
	light.Brightness = 4
	light.Parent = self.Part

	local trail = Instance.new("Trail")
	local a0, a1 = Instance.new("Attachment"), Instance.new("Attachment")
	a0.Position = Vector3.new(0, 2, 0)
	a1.Position = Vector3.new(0, -2, 0)
	a0.Parent, a1.Parent = self.Part, self.Part
	trail.Attachment0, trail.Attachment1 = a0, a1
	trail.Lifetime = 0.4
	trail.Color = ColorSequence.new(Color3.fromRGB(255, 200, 80))
	trail.Parent = self.Part

	return self
end

-- Interpolates the meteor between its spawn point and the ground using
-- CFrame:Lerp, with a quadratic easing (alpha*alpha) so it accelerates
-- like gravity instead of moving at a constant speed.
function Meteor:Fall(duration)
	local startCFrame = CFrame.new(self.SpawnPosition)
	local endCFrame = CFrame.new(self.GroundPosition + Vector3.new(0, 2, 0))
	local elapsed = 0

	local connection
	connection = RunService.Heartbeat:Connect(function(deltaTime)
		elapsed += deltaTime
		local alpha = math.clamp(elapsed / duration, 0, 1)
		local easedAlpha = alpha * alpha
		self.Part.CFrame = startCFrame:Lerp(endCFrame, easedAlpha)

		if alpha >= 1 then
			connection:Disconnect() -- without this the connection would stay alive forever and leak memory
			self:Impact()
		end
	end)
end

-- On landing: creates a visual explosion, computes damage with distance
-- falloff (closer to the center = more damage), and cleans up the part.
function Meteor:Impact()
	local explosion = Instance.new("Explosion")
	explosion.Position = self.GroundPosition
	explosion.BlastRadius = CONFIG.METEOR_IMPACT_RADIUS
	explosion.BlastPressure = 0 -- we only want the visual effect, not sending props flying
	explosion.Parent = Workspace

	local partsInRadius = Workspace:GetPartBoundsInRadius(self.GroundPosition, CONFIG.METEOR_IMPACT_RADIUS)

	local damagedHumanoids = {}
	for _, part in ipairs(partsInRadius) do
		local character = part:FindFirstAncestorOfClass("Model")
		local humanoid = character and character:FindFirstChildOfClass("Humanoid")
		if humanoid and not damagedHumanoids[humanoid] then
			local rootPart = character:FindFirstChild("HumanoidRootPart")
			if rootPart then
				local distance = (rootPart.Position - self.GroundPosition).Magnitude
				local falloff = 1 - math.clamp(distance / CONFIG.METEOR_IMPACT_RADIUS, 0, 1)
				humanoid:TakeDamage(CONFIG.METEOR_MAX_DAMAGE * falloff)
				damagedHumanoids[humanoid] = true -- avoids double-damaging the same character from another of its parts
			end
		end
	end

	self.Part.Transparency = 1
	Debris:AddItem(self.Part, 1)
end

-- Tweens a Lighting property (brightness, ambient, etc.) over `duration`
-- seconds. Reused both to darken the sky and to restore it afterward.
local function tweenLighting(targetProperties, duration)
	local tween = TweenService:Create(Lighting, TweenInfo.new(duration, Enum.EasingStyle.Sine), targetProperties)
	tween:Play()
	return tween
end

local function broadcastSystemMessage(text)
	print("[Desastres]", text)
end

-- Full "meteor shower" disaster sequence: warning phase, sky darkening,
-- staggered meteor spawning, and cleanup.
local function runMeteorStorm()
	broadcastSystemMessage("Se detectan meteoritos cayendo del cielo.")
	tweenLighting({ Brightness = 0.5, Ambient = Color3.fromRGB(60, 30, 30) }, CONFIG.METEOR_WARNING_DURATION)
	task.wait(CONFIG.METEOR_WARNING_DURATION)

	broadcastSystemMessage("Lluvia de meteoritos en curso.")

	for _ = 1, CONFIG.METEOR_COUNT do
		local x, z = randomSpawnXZ()
		local spawnPosition = Vector3.new(x, CONFIG.METEOR_SPAWN_HEIGHT, z)
		local groundPosition = findGroundPosition(spawnPosition)

		local meteor = Meteor.new(spawnPosition, groundPosition)
		meteor:Fall(CONFIG.METEOR_FALL_TIME)

		-- Spacing between spawns so they don't all land at the same instant
		task.wait(CONFIG.METEOR_FALL_TIME / CONFIG.METEOR_COUNT * 2)
	end

	task.wait(CONFIG.METEOR_FALL_TIME)
	tweenLighting({ Brightness = 2, Ambient = Color3.fromRGB(140, 140, 140) }, 4)
	broadcastSystemMessage("El cielo se ha calmado.")
end

-- "Earthquake" disaster sequence: takes every part tagged via
-- CollectionService and shakes it by applying small random offsets on top
-- of its original CFrame, restoring it exactly at the end so displacement
-- doesn't accumulate across successive quakes.
local function runEarthquake()
	local shakeableParts = CollectionService:GetTagged(CONFIG.EARTHQUAKE_TAG)
	if #shakeableParts == 0 then
		broadcastSystemMessage("No hay parts marcadas con el tag '" .. CONFIG.EARTHQUAKE_TAG .. "'.")
		return
	end

	broadcastSystemMessage("¡Terremoto en curso!")

	local originalCFrames = {}
	for _, part in ipairs(shakeableParts) do
		originalCFrames[part] = part.CFrame
	end

	local elapsed = 0
	local connection
	connection = RunService.Heartbeat:Connect(function(deltaTime)
		elapsed += deltaTime
		for part, originalCFrame in pairs(originalCFrames) do
			local offset = Vector3.new(
				(math.random() * 2 - 1) * CONFIG.EARTHQUAKE_INTENSITY,
				0,
				(math.random() * 2 - 1) * CONFIG.EARTHQUAKE_INTENSITY
			)
			part.CFrame = originalCFrame + offset
		end

		if elapsed >= CONFIG.EARTHQUAKE_DURATION then
			connection:Disconnect()
			for part, originalCFrame in pairs(originalCFrames) do
				part.CFrame = originalCFrame
			end
			broadcastSystemMessage("El terremoto ha terminado.")
		end
	end)
end

-- Dispatch table: maps the word typed in chat to the function that should
-- run. Using a table instead of an if/elseif chain makes it trivial to
-- add new disasters without touching the detection logic.
local DISASTER_HANDLERS = {
	meteor = runMeteorStorm,
	temblor = runEarthquake,
}

local function onPlayerChatted(player, message)
	local handler = DISASTER_HANDLERS[message:lower()]
	if not handler then
		return
	end

	local now = os.clock()
	if now - lastTriggerTime < CONFIG.COOLDOWN_SECONDS then
		local remaining = math.ceil(CONFIG.COOLDOWN_SECONDS - (now - lastTriggerTime))
		broadcastSystemMessage(("Enfriamiento activo: %ds restantes."):format(remaining))
		return
	end
	lastTriggerTime = now

	recordDisasterUsage(message:lower())
	broadcastSystemMessage("Estadísticas del servidor: " .. getDisasterStatsSummary())

	task.spawn(handler)
end

local function onPlayerAdded(player)
	player.Chatted:Connect(function(message)
		onPlayerChatted(player, message)
	end)
end

Players.PlayerAdded:Connect(onPlayerAdded)
for _, existingPlayer in ipairs(Players:GetPlayers()) do
	onPlayerAdded(existingPlayer)
end
