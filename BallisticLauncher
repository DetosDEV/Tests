-- Discord: prorsole.dev | Roblox: cobra1313
-- Connected Discord-GitHub
--!strict

-- Grenade launcher system, server side
-- The client only tells the server where it's aiming, everything else happens here
-- (the arc, the flight, bounces, explosion, damage, ammo, kills) so exploiters can't fake any of it

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local Debris = game:GetService("Debris")

-- all the tuning values in one place, frozen so nothing changes them by accident
local CONFIG = table.freeze({
	MuzzleSpeed = 160, -- with normal gravity this gives around 130 studs of range
	DragCoefficient = 0.0004, -- kept low because the aim math doesn't account for drag
	MaxBounces = 2,
	Restitution = 0.5, -- how much speed it keeps after bouncing
	FuseSpeed = 12, -- if it's slower than this after a bounce it just blows up
	MaxLifetime = 5,
	BlastRadius = 14,
	MaxDamage = 65,
	MinDamage = 10,
	SelfDamageMultiplier = 0.4, -- so you can grenade jump without killing yourself
	KnockbackSpeed = 55,
	FireCooldown = 0.35,
	MagazineSize = 6,
	ReloadTime = 2,
	MaxActivePerPlayer = 4, -- stops one player from flooding the server with projectiles
	MaxAimDistance = 400,
	PoolSize = 24,
})

-- unused grenades get moved up here instead of being reparented, changing CFrame is way cheaper
local PARKING_CFRAME = CFrame.new(0, 10_000, 0)
local BLAST_TWEEN = TweenInfo.new(0.35, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
local UPWARD_BIAS = Vector3.new(0, 0.6, 0) -- makes stuff fly up a bit instead of just sliding
local PROJECTILE_COLOR = Color3.fromRGB(255, 170, 60)

type PlayerState = {
	LastFire: number,
	ActiveCount: number,
	Ammo: number,
	Reloading: boolean,
}

-- usual luau OOP typing, the Impl table has the methods and works as the metatable
type PoolImpl = {
	__index: PoolImpl,
	new: (template: BasePart, size: number, container: Instance) -> Pool,
	_create: (self: Pool) -> BasePart,
	Acquire: (self: Pool) -> BasePart,
	Release: (self: Pool, part: BasePart) -> (),
}

type Pool = typeof(setmetatable(
	{} :: {
		_template: BasePart,
		_container: Instance,
		_free: { BasePart },
	},
	{} :: PoolImpl
))

type ProjectileImpl = {
	__index: ProjectileImpl,
	new: (owner: Player, origin: Vector3, direction: Vector3) -> Projectile,
	Step: (self: Projectile, dt: number) -> boolean,
	Detonate: (self: Projectile) -> (),
	Destroy: (self: Projectile) -> (),
}

type Projectile = typeof(setmetatable(
	{} :: {
		Owner: Player,
		Position: Vector3,
		Velocity: Vector3,
		Bounces: number,
		Age: number,
		Part: BasePart,
		Trail: Trail?,
		_rayParams: RaycastParams,
	},
	{} :: ProjectileImpl
))

local function createFolder(name: string, parent: Instance): Folder
	local folder = Instance.new("Folder")
	folder.Name = name
	folder.Parent = parent
	return folder
end

-- having grenades and effects in their own folders means I can ignore both in raycasts with one filter
local projectileFolder = createFolder("ActiveProjectiles", workspace)
local effectsFolder = createFolder("BlastEffects", workspace)

local remotes = createFolder("LauncherRemotes", ReplicatedStorage)
local fireRemote = Instance.new("RemoteEvent")
fireRemote.Name = "Fire"
fireRemote.Parent = remotes
local reloadRemote = Instance.new("RemoteEvent")
reloadRemote.Name = "Reload"
reloadRemote.Parent = remotes

-- made once and reused, no point creating new params on every explosion
local overlapParams = OverlapParams.new()
overlapParams.FilterType = Enum.RaycastFilterType.Exclude
overlapParams.FilterDescendantsInstances = { projectileFolder, effectsFolder }

local sightParams = RaycastParams.new()
sightParams.FilterType = Enum.RaycastFilterType.Exclude
sightParams.FilterDescendantsInstances = { projectileFolder, effectsFolder }
sightParams.IgnoreWater = true

local playerStates: { [Player]: PlayerState } = {}
local activeProjectiles: { Projectile } = {}

local function getHumanoid(instance: Instance): Humanoid?
	-- accessories aren't models, so the closest model above a hat is still the character
	local model = instance:FindFirstAncestorOfClass("Model")
	return if model then model:FindFirstChildOfClass("Humanoid") else nil
end

local function isFiniteVector(vector: Vector3): boolean
	-- NaN and inf both end up in the magnitude, and NaN is never equal to itself
	local magnitude = vector.Magnitude
	return magnitude == magnitude and magnitude ~= math.huge
end

local function getFalloff(distance: number): number
	-- 1 in the middle of the blast and 0 at the edge
	return 1 - math.clamp(distance / CONFIG.BlastRadius, 0, 1)
end

local function solveLaunchDirection(origin: Vector3, target: Vector3, speed: number, gravity: number): Vector3
	local delta = target - origin
	local flat = Vector3.new(delta.X, 0, delta.Z)
	local x = flat.Magnitude
	local y = delta.Y

	-- straight up or down, there's no angle to work out
	if x < 1e-3 then
		return if y >= 0 then Vector3.yAxis else -Vector3.yAxis
	end

	-- projectile motion formula for the angle needed to hit (x, y) at a fixed speed
	-- tan(angle) = (v^2 - sqrt(v^4 - g(g*x^2 + 2*y*v^2))) / (g*x)
	-- I use the minus version because it gives the lower arc, which feels faster
	local v2 = speed * speed
	local discriminant = v2 * v2 - gravity * (gravity * x * x + 2 * y * v2)
	-- negative means it can't reach, so just shoot at 45 which is max range
	local angle = if discriminant < 0
		then math.rad(45)
		else math.atan((v2 - math.sqrt(discriminant)) / (gravity * x))

	return (flat / x) * math.cos(angle) + Vector3.yAxis * math.sin(angle)
end

-- object pool so firing doesn't create and destroy parts every shot
local Pool = {} :: PoolImpl
Pool.__index = Pool

function Pool.new(template: BasePart, size: number, container: Instance): Pool
	local self = setmetatable({
		_template = template,
		_container = container,
		_free = table.create(size) :: { BasePart },
	}, Pool)

	-- fill it up front so the first shots aren't slower than the rest
	for _ = 1, size do
		table.insert(self._free, self:_create())
	end
	return self
end

function Pool._create(self: Pool): BasePart
	local part = self._template:Clone()
	part.CFrame = PARKING_CFRAME
	part.Parent = self._container
	return part
end

function Pool.Acquire(self: Pool): BasePart
	-- if it runs out it just makes another one instead of failing
	return table.remove(self._free) or self:_create()
end

function Pool.Release(self: Pool, part: BasePart)
	part.CFrame = PARKING_CFRAME
	table.insert(self._free, part)
end

local function buildProjectileTemplate(): BasePart
	local part = Instance.new("Part")
	part.Name = "Grenade"
	part.Size = Vector3.new(0.6, 0.6, 1.4) -- longer on Z so you can actually see it turning in the air
	part.Color = PROJECTILE_COLOR
	part.Material = Enum.Material.Neon
	-- it's only visual, the raycasts do the real collision work
	-- CanQuery off also means grenades don't hit each other
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.CastShadow = false

	local top = Instance.new("Attachment")
	top.Position = Vector3.new(0, 0.25, 0.7)
	top.Parent = part
	local bottom = Instance.new("Attachment")
	bottom.Position = Vector3.new(0, -0.25, 0.7)
	bottom.Parent = part

	local trail = Instance.new("Trail")
	trail.Attachment0 = top
	trail.Attachment1 = bottom
	trail.Lifetime = 0.25
	trail.Color = ColorSequence.new(PROJECTILE_COLOR)
	trail.Transparency = NumberSequence.new(0, 1)
	trail.Enabled = false -- off while parked or it draws a huge line when teleported
	trail.Parent = part
	return part
end

local projectilePool = Pool.new(buildProjectileTemplate(), CONFIG.PoolSize, projectileFolder)

local function awardKill(attacker: Player)
	local leaderstats = attacker:FindFirstChild("leaderstats")
	local kills = leaderstats and leaderstats:FindFirstChild("Kills")
	if kills and kills:IsA("IntValue") then
		kills.Value += 1
	end
end

local function applyDamage(humanoid: Humanoid, amount: number, attacker: Player)
	-- skip dead ones so hitting a body twice doesn't give two kills
	if humanoid.Health <= 0 then
		return
	end
	local isSelf = attacker.Character == humanoid.Parent
	-- TakeDamage respects forcefields, so spawn protection still works
	humanoid:TakeDamage(if isSelf then amount * CONFIG.SelfDamageMultiplier else amount)
	-- checking right after the damage means I don't need creator tags
	if humanoid.Health <= 0 and not isSelf then
		awardKill(attacker)
	end
end

local function hasLineOfSight(origin: Vector3, target: BasePart): boolean
	-- so you can't get hurt through walls, hitting the target's own body still counts as visible
	local character = target.Parent
	local result = workspace:Raycast(origin, target.Position - origin, sightParams)
	return result == nil or (character ~= nil and result.Instance:IsDescendantOf(character))
end

local function pushAssembly(assembly: BasePart, origin: Vector3, alpha: number)
	-- player characters are controlled by their own client, pushing them from here gets overwritten next frame
	local humanoid = getHumanoid(assembly)
	if assembly.Anchored or (humanoid and Players:GetPlayerFromCharacter(humanoid.Parent)) then
		return
	end
	-- roblox hands loose parts to the closest player's client automatically, and once that happens
	-- the server's impulse gets ignored, so I take ownership back before pushing
	if not assembly:CanSetNetworkOwnership() then
		return
	end
	assembly:SetNetworkOwner(nil)
	local offset = assembly.Position - origin
	local direction = if offset.Magnitude > 1e-3 then offset.Unit else Vector3.yAxis
	-- multiplying by mass makes light and heavy stuff move at the same speed
	local deltaVelocity = (direction + UPWARD_BIAS).Unit * CONFIG.KnockbackSpeed * alpha
	assembly:ApplyImpulse(deltaVelocity * assembly.AssemblyMass)
end

local function spawnBlastEffect(position: Vector3)
	local sphere = Instance.new("Part")
	sphere.Shape = Enum.PartType.Ball
	sphere.Size = Vector3.one
	sphere.CFrame = CFrame.new(position)
	sphere.Color = PROJECTILE_COLOR
	sphere.Material = Enum.Material.Neon
	sphere.Anchored = true
	sphere.CanCollide = false
	sphere.CanQuery = false
	sphere.CanTouch = false
	sphere.CastShadow = false
	sphere.Parent = effectsFolder

	-- grows to the real blast size so players can see how far the damage reaches
	TweenService:Create(sphere, BLAST_TWEEN, {
		Size = Vector3.one * CONFIG.BlastRadius * 2,
		Transparency = 1,
	}):Play()
	Debris:AddItem(sphere, BLAST_TWEEN.Time)
end

local function explode(position: Vector3, attacker: Player)
	spawnBlastEffect(position)

	-- a character has like 15 parts, these make sure each one only gets hit once
	local hitHumanoids: { [Humanoid]: boolean } = {}
	local hitAssemblies: { [BasePart]: boolean } = {}

	for _, part in workspace:GetPartBoundsInRadius(position, CONFIG.BlastRadius, overlapParams) do
		local assembly = part.AssemblyRootPart
		if assembly and not hitAssemblies[assembly] then
			hitAssemblies[assembly] = true
			pushAssembly(assembly, position, getFalloff((assembly.Position - position).Magnitude))
		end

		local humanoid = getHumanoid(part)
		local root = humanoid and humanoid.RootPart
		if humanoid and root and not hitHumanoids[humanoid] then
			hitHumanoids[humanoid] = true
			-- distance from the root part so damage doesn't depend on which limb got caught
			if hasLineOfSight(position, root) then
				local alpha = getFalloff((root.Position - position).Magnitude)
				applyDamage(humanoid, CONFIG.MinDamage + (CONFIG.MaxDamage - CONFIG.MinDamage) * alpha, attacker)
			end
		end
	end
end

local Projectile = {} :: ProjectileImpl
Projectile.__index = Projectile

function Projectile.new(owner: Player, origin: Vector3, direction: Vector3): Projectile
	-- each grenade has its own params because it has to ignore whoever shot it
	local rayParams = RaycastParams.new()
	rayParams.FilterType = Enum.RaycastFilterType.Exclude
	rayParams.FilterDescendantsInstances = { projectileFolder, effectsFolder, owner.Character :: Instance }
	rayParams.IgnoreWater = true

	local part = projectilePool:Acquire()
	local self = setmetatable({
		Owner = owner,
		Position = origin,
		Velocity = direction * CONFIG.MuzzleSpeed,
		Bounces = 0,
		Age = 0,
		Part = part,
		Trail = part:FindFirstChildOfClass("Trail"),
		_rayParams = rayParams,
	}, Projectile)

	part.CFrame = CFrame.lookAt(origin, origin + direction)
	if self.Trail then
		self.Trail:Clear() -- clears whatever was left from the last time this part was used
		self.Trail.Enabled = true
	end
	return self
end

function Projectile.Step(self: Projectile, dt: number): boolean
	self.Age += dt
	if self.Age >= CONFIG.MaxLifetime then
		self:Detonate()
		return false
	end

	-- velocity first then position (semi implicit euler), it's more stable than doing it the other way
	-- drag goes against the movement and gets stronger the faster it goes
	local drag = -self.Velocity * self.Velocity.Magnitude * CONFIG.DragCoefficient
	self.Velocity += (Vector3.new(0, -workspace.Gravity, 0) + drag) * dt
	local displacement = self.Velocity * dt

	-- raycasting the whole distance it moved this frame so it can't skip through thin walls like Touched can
	local result = workspace:Raycast(self.Position, displacement, self._rayParams)
	if result then
		if self.Bounces >= CONFIG.MaxBounces or getHumanoid(result.Instance) then
			-- always explode on players, bouncing off someone would feel weird
			self.Position = result.Position
			self:Detonate()
			return false
		end

		-- reflect the velocity over the surface normal, then lose some speed
		local normal = result.Normal
		self.Velocity = (self.Velocity - 2 * self.Velocity:Dot(normal) * normal) * CONFIG.Restitution
		-- push it off the surface a tiny bit so the next ray doesn't start inside the wall
		self.Position = result.Position + normal * 0.05
		self.Bounces += 1

		if self.Velocity.Magnitude < CONFIG.FuseSpeed then
			self:Detonate()
			return false
		end
	else
		self.Position += displacement
	end

	-- lookAt breaks with zero velocity (gives NaN) so there's a fallback
	local velocity = self.Velocity
	self.Part.CFrame = if velocity.Magnitude > 1e-3
		then CFrame.lookAt(self.Position, self.Position + velocity)
		else CFrame.new(self.Position)
	return true
end

function Projectile.Detonate(self: Projectile)
	explode(self.Position, self.Owner)
	self:Destroy()
end

function Projectile.Destroy(self: Projectile)
	if self.Trail then
		self.Trail.Enabled = false
	end
	projectilePool:Release(self.Part)

	-- the owner might have left while it was flying
	local state = playerStates[self.Owner]
	if state then
		state.ActiveCount -= 1
	end
end

local function startReload(player: Player, state: PlayerState)
	if state.Reloading then
		return
	end
	state.Reloading = true
	-- attributes replicate on their own so the client can show ammo without another remote
	player:SetAttribute("Reloading", true)

	task.delay(CONFIG.ReloadTime, function()
		-- player left or rejoined during the reload, so ignore it
		if playerStates[player] ~= state then
			return
		end
		state.Ammo = CONFIG.MagazineSize
		state.Reloading = false
		player:SetAttribute("Ammo", state.Ammo)
		player:SetAttribute("Reloading", false)
	end)
end

local function canFire(state: PlayerState, now: number): boolean
	return not state.Reloading
		and state.Ammo > 0
		and now - state.LastFire >= CONFIG.FireCooldown
		and state.ActiveCount < CONFIG.MaxActivePerPlayer
end

local function onFireRequest(player: Player, target: unknown)
	-- never trust what the client sends, check the type first
	if typeof(target) ~= "Vector3" or not isFiniteVector(target) then
		return
	end

	local state = playerStates[player]
	local now = os.clock()
	if not state or not canFire(state, now) then
		return
	end

	-- the start point comes from the server's copy of the character, not from the client
	local character = player.Character
	local humanoid = character and character:FindFirstChildOfClass("Humanoid")
	local head = character and character:FindFirstChild("Head")
	if not humanoid or humanoid.Health <= 0 or not head or not head:IsA("BasePart") then
		return
	end

	local origin = head.Position
	local distance = (target - origin).Magnitude
	if distance < 1 or distance > CONFIG.MaxAimDistance then
		return
	end

	state.LastFire = now
	state.Ammo -= 1
	state.ActiveCount += 1
	player:SetAttribute("Ammo", state.Ammo)

	local direction = solveLaunchDirection(origin, target, CONFIG.MuzzleSpeed, workspace.Gravity)
	table.insert(activeProjectiles, Projectile.new(player, origin, direction))

	if state.Ammo == 0 then
		startReload(player, state)
	end
end

local function onReloadRequest(player: Player)
	local state = playerStates[player]
	if state and state.Ammo < CONFIG.MagazineSize then
		startReload(player, state)
	end
end

local function onPlayerAdded(player: Player)
	-- in case the same player gets caught by both PlayerAdded and the loop at the bottom
	if playerStates[player] then
		return
	end
	local leaderstats = Instance.new("Folder")
	leaderstats.Name = "leaderstats" -- has to be this exact name to show up on the player list
	local kills = Instance.new("IntValue")
	kills.Name = "Kills"
	kills.Parent = leaderstats
	leaderstats.Parent = player

	playerStates[player] = {
		LastFire = 0,
		ActiveCount = 0,
		Ammo = CONFIG.MagazineSize,
		Reloading = false,
	}
	player:SetAttribute("Ammo", CONFIG.MagazineSize)
	player:SetAttribute("MagazineSize", CONFIG.MagazineSize)
	player:SetAttribute("Reloading", false)
end

local function onPlayerRemoving(player: Player)
	-- removing the state avoids a memory leak and cancels any reload in progress
	playerStates[player] = nil
end

Players.PlayerAdded:Connect(onPlayerAdded)
Players.PlayerRemoving:Connect(onPlayerRemoving)
-- players that joined before this ran, happens a lot when testing in studio
for _, player in Players:GetPlayers() do
	onPlayerAdded(player)
end

fireRemote.OnServerEvent:Connect(onFireRequest)
reloadRemote.OnServerEvent:Connect(onReloadRequest)

-- one Heartbeat for every grenade instead of one connection each
-- to remove one I swap it with the last and pop it, faster than table.remove and order doesn't matter here
RunService.Heartbeat:Connect(function(dt: number)
	local index = 1
	while index <= #activeProjectiles do
		if activeProjectiles[index]:Step(dt) then
			index += 1
		else
			local last = #activeProjectiles
			activeProjectiles[index] = activeProjectiles[last]
			activeProjectiles[last] = nil
		end
	end
end)
