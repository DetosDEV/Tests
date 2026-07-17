-- Discord: prorsole.dev | Roblox: cobra1313

-- HOW TO TEST THIS SCRIPT
-- Type "meteor" in the in-game chat to trigger the meteor shower. There is
-- a 5 second warning phase (the sky darkens and warning rings appear on the
-- ground) before meteors start falling directly above your character. The
-- full sequence lasts about 20-25 seconds. A 60 second cooldown applies
-- afterward before it can be triggered again.

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local Debris = game:GetService("Debris")
local TweenService = game:GetService("TweenService")
local Lighting = game:GetService("Lighting")
local Workspace = game:GetService("Workspace")

-- Centralized configuration: every tunable value lives here so the
-- system can be rebalanced without touching the logic below.
local CONFIG = {
	COOLDOWN_SECONDS = 60,
	WARNING_DURATION = 5,
	METEOR_COUNT = 14,
	METEOR_SPAWN_HEIGHT = 250,
	METEOR_FALL_TIME = 2.2,
	METEOR_SPIN_SPEED = 3,
	METEOR_IMPACT_RADIUS = 18,
	METEOR_MAX_DAMAGE = 55,
	METEOR_KNOCKBACK_FORCE = 45,
	SPAWN_RADIUS = 25,
	SPAWN_AREA_CENTER = Vector3.new(0, 0, 0),
}

-- Different meteor tiers with their own size, relative damage, and spawn
-- weight. Weight controls how common each tier is: small meteors are far
-- more likely to appear than large ones.
local METEOR_TIERS = {
	{ Name = "Small", Size = 3, DamageMultiplier = 0.6, Weight = 5 },
	{ Name = "Medium", Size = 4.5, DamageMultiplier = 1, Weight = 3 },
	{ Name = "Large", Size = 6.5, DamageMultiplier = 1.6, Weight = 1 },
}

local lastTriggerTime = -math.huge

-- Picks a random meteor tier using weighted probability: each tier gets a
-- slice of a number line proportional to its Weight, then a single random
-- roll decides which slice it lands in.
local function pickMeteorTier()
	local totalWeight = 0
	for _, tier in ipairs(METEOR_TIERS) do
		totalWeight += tier.Weight
	end

	local roll = math.random() * totalWeight
	local cumulative = 0
	for _, tier in ipairs(METEOR_TIERS) do
		cumulative += tier.Weight
		if roll <= cumulative then
			return tier
		end
	end

	return METEOR_TIERS[#METEOR_TIERS]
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

-- Generates a random point inside a circle of radius SPAWN_RADIUS around
-- the given `center` position (usually the target player). Sampling the
-- radius as sqrt(random()) keeps the points evenly spread across the
-- circle's area instead of clustering near the center.
local function randomSpawnXZ(center)
	local angle = math.random() * math.pi * 2
	local distance = math.sqrt(math.random()) * CONFIG.SPAWN_RADIUS
	local x = center.X + math.cos(angle) * distance
	local z = center.Z + math.sin(angle) * distance
	return x, z
end

-- Meteor class implemented with metatables: each meteor is its own
-- instance with state (positions, tier, Parts) and behavior (falling,
-- impact), which avoids duplicating logic when many are spawned at once.
local Meteor = {}
Meteor.__index = Meteor

function Meteor.new(spawnPosition, groundPosition, tier)
	local self = setmetatable({}, Meteor)
	self.SpawnPosition = spawnPosition
	self.GroundPosition = groundPosition
	self.Tier = tier

	self.Part = Instance.new("Part")
	self.Part.Shape = Enum.PartType.Ball
	self.Part.Size = Vector3.new(tier.Size, tier.Size, tier.Size)
	self.Part.Material = Enum.Material.Neon
	self.Part.Color = Color3.fromRGB(255, 111, 30)
	self.Part.Anchored = true -- moved manually via CFrame, not by engine physics
	self.Part.CanCollide = false
	self.Part.CFrame = CFrame.new(spawnPosition)
	self.Part.Parent = Workspace

	local light = Instance.new("PointLight")
	light.Color = Color3.fromRGB(255, 140, 40)
	light.Range = tier.Size * 6
	light.Brightness = 4
	light.Parent = self.Part

	local trail = Instance.new("Trail")
	local a0, a1 = Instance.new("Attachment"), Instance.new("Attachment")
	a0.Position = Vector3.new(0, tier.Size / 2, 0)
	a1.Position = Vector3.new(0, -tier.Size / 2, 0)
	a0.Parent, a1.Parent = self.Part, self.Part
	trail.Attachment0, trail.Attachment1 = a0, a1
	trail.Lifetime = 0.4
	trail.Color = ColorSequence.new(Color3.fromRGB(255, 200, 80))
	trail.Parent = self.Part

	-- Flat ring on the ground that grows during the fall, warning players
	-- where this specific meteor is about to land.
	self.WarningRing = Instance.new("Part")
	self.WarningRing.Shape = Enum.PartType.Cylinder
	self.WarningRing.Size = Vector3.new(0.2, 1, 1)
	self.WarningRing.Anchored = true
	self.WarningRing.CanCollide = false
	self.WarningRing.Material = Enum.Material.Neon
	self.WarningRing.Color = Color3.fromRGB(255, 60, 60)
	self.WarningRing.Transparency = 0.5
	self.WarningRing.CFrame = CFrame.new(groundPosition) * CFrame.Angles(0, 0, math.rad(90))
	self.WarningRing.Parent = Workspace

	local ringDiameter = tier.Size * 2.4
	local growTween = TweenService:Create(
		self.WarningRing,
		TweenInfo.new(CONFIG.METEOR_FALL_TIME, Enum.EasingStyle.Linear),
		{ Size = Vector3.new(0.2, ringDiameter, ringDiameter) }
	)
	growTween:Play()

	return self
end

-- Interpolates the meteor between its spawn point and the ground using
-- CFrame:Lerp for position, combined with a separately accumulating spin
-- CFrame for rotation, so it both falls and tumbles at the same time. A
-- quadratic easing (alpha*alpha) on the fall makes it accelerate like
-- gravity instead of moving at a constant speed.
function Meteor:Fall(duration)
	local startCFrame = CFrame.new(self.SpawnPosition)
	local endCFrame = CFrame.new(self.GroundPosition + Vector3.new(0, self.Tier.Size / 2, 0))
	local elapsed = 0

	local connection
	connection = RunService.Heartbeat:Connect(function(deltaTime)
		elapsed += deltaTime
		local alpha = math.clamp(elapsed / duration, 0, 1)
		local easedAlpha = alpha * alpha
		local positionCFrame = startCFrame:Lerp(endCFrame, easedAlpha)
		local spinCFrame = CFrame.Angles(elapsed * CONFIG.METEOR_SPIN_SPEED, elapsed * CONFIG.METEOR_SPIN_SPEED * 0.6, 0)
		self.Part.CFrame = positionCFrame * spinCFrame

		if alpha >= 1 then
			connection:Disconnect() -- without this the connection would stay alive forever and leak memory
			self:Impact()
		end
	end)
end

-- On landing: creates a visual explosion sized by tier, computes damage
-- with distance falloff (closer to the center = more damage), pushes
-- nearby characters away with a physics impulse, and cleans up the parts.
function Meteor:Impact()
	local impactRadius = CONFIG.METEOR_IMPACT_RADIUS * (self.Tier.Size / METEOR_TIERS[2].Size)

	local explosion = Instance.new("Explosion")
	explosion.Position = self.GroundPosition
	explosion.BlastRadius = impactRadius
	explosion.BlastPressure = 0 -- we only want the visual effect, not sending props flying
	explosion.Parent = Workspace

	local partsInRadius = Workspace:GetPartBoundsInRadius(self.GroundPosition, impactRadius)

	local damagedHumanoids = {}
	for _, part in ipairs(partsInRadius) do
		local character = part:FindFirstAncestorOfClass("Model")
		local humanoid = character and character:FindFirstChildOfClass("Humanoid")
		if humanoid and not damagedHumanoids[humanoid] then
			local rootPart = character:FindFirstChild("HumanoidRootPart")
			if rootPart then
				local offset = rootPart.Position - self.GroundPosition
				local distance = offset.Magnitude
				local falloff = 1 - math.clamp(distance / impactRadius, 0, 1)

				humanoid:TakeDamage(CONFIG.METEOR_MAX_DAMAGE * self.Tier.DamageMultiplier * falloff)

				local pushDirection = (distance > 0.01) and (offset / distance) or Vector3.new(0, 1, 0)
				local knockback = pushDirection * CONFIG.METEOR_KNOCKBACK_FORCE * falloff
				rootPart.AssemblyLinearVelocity += knockback + Vector3.new(0, knockback.Magnitude * 0.3, 0)

				damagedHumanoids[humanoid] = true -- avoids double-damaging the same character from another of its parts
			end
		end
	end

	-- Expanding shockwave ring that fades out quickly, giving a visible
	-- sense of impact strength separate from the ground warning ring.
	local shockwave = Instance.new("Part")
	shockwave.Shape = Enum.PartType.Cylinder
	shockwave.Anchored = true
	shockwave.CanCollide = false
	shockwave.Material = Enum.Material.Neon
	shockwave.Color = Color3.fromRGB(255, 170, 60)
	shockwave.Transparency = 0.2
	shockwave.Size = Vector3.new(0.2, 1, 1)
	shockwave.CFrame = CFrame.new(self.GroundPosition) * CFrame.Angles(0, 0, math.rad(90))
	shockwave.Parent = Workspace

	local shockwaveTween = TweenService:Create(
		shockwave,
		TweenInfo.new(0.6, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
		{ Size = Vector3.new(0.2, impactRadius * 2.5, impactRadius * 2.5), Transparency = 1 }
	)
	shockwaveTween:Play()
	Debris:AddItem(shockwave, 0.6)

	self.WarningRing:Destroy()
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

-- Full meteor shower sequence: warning phase, sky darkening, staggered
-- meteor spawning with randomized tiers, and cleanup. Meteors always
-- spawn at a fixed height above the triggering player, tracked via their
-- HumanoidRootPart, so the shower stays centered on them regardless of
-- where they are on the map.
local function runMeteorStorm(player)
	local character = player.Character
	local rootPart = character and character:FindFirstChild("HumanoidRootPart")
	local center = rootPart and rootPart.Position or CONFIG.SPAWN_AREA_CENTER

	tweenLighting({ Brightness = 0.5, Ambient = Color3.fromRGB(60, 30, 30) }, CONFIG.WARNING_DURATION)
	task.wait(CONFIG.WARNING_DURATION)

	for _ = 1, CONFIG.METEOR_COUNT do
		local x, z = randomSpawnXZ(center)
		local spawnPosition = Vector3.new(x, center.Y + CONFIG.METEOR_SPAWN_HEIGHT, z)
		local groundPosition = findGroundPosition(spawnPosition)
		local tier = pickMeteorTier()

		local meteor = Meteor.new(spawnPosition, groundPosition, tier)
		meteor:Fall(CONFIG.METEOR_FALL_TIME)

		-- Spacing between spawns so they don't all land at the same instant
		task.wait(CONFIG.METEOR_FALL_TIME / CONFIG.METEOR_COUNT * 2)
	end

	task.wait(CONFIG.METEOR_FALL_TIME)
	tweenLighting({ Brightness = 2, Ambient = Color3.fromRGB(140, 140, 140) }, 4)
end

local function onPlayerChatted(player, message)
	if message:lower() ~= "meteor" then
		return
	end

	local now = os.clock()
	if now - lastTriggerTime < CONFIG.COOLDOWN_SECONDS then
		return
	end
	lastTriggerTime = now

	task.spawn(runMeteorStorm, player)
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
