--!strict
--!native

local HttpService = game:GetService("HttpService")

export type ModuleCategory = "Core" | "Service" | "Controller" | "Utility" | "Adapter"
export type ExecutionMode = "Immediate" | "Threaded" | "Deferred"

export type ModuleOptions = {
	Priority: number,
	ExecutionMode: ExecutionMode,
	LazyLoad: boolean,
	Dependencies: {string},
}

export type ModuleContext = {
	Name: string,
	Category: ModuleCategory,
	Options: ModuleOptions,
	Instance: ModuleScript,
}

export type ModuleDefinition = {
	Context: ModuleContext,
	Init: (self: ModuleDefinition, registry: ModuleRegistry) -> (),
	Start: ((self: ModuleDefinition) -> ())?,
	[any]: any
}

export type ModuleAnalysisReport = {
	Name: string,
	Category: ModuleCategory,
	LoadTimeMs: number,
	Dependencies: {string},
	LazyLoaded: boolean,
	MemoryAddress: string,
	ExportedKeys: {string},
}

export type ModuleRegistry = {
	Fetch: (self: ModuleRegistry, moduleName: string) -> any,
	GetAnalysisReport: (self: ModuleRegistry) -> {ModuleAnalysisReport}
}



local Graph = {}

function Graph.Resolve(modules: {[string]: ModuleDefinition}): {string}
	local visited: {[string]: boolean} = {}
	local temporary: {[string]: boolean} = {}
	local sorted: {string} = {}

	local function visit(nodeId: string)
		if temporary[nodeId] then error(`[Loader Error] Dependency cycle detected at: {nodeId}`) end
		if visited[nodeId] then return end

		temporary[nodeId] = true
		local target = modules[nodeId]
		if target then
			for _, depId in ipairs(target.Context.Options.Dependencies) do
				visit(depId)
			end
		end
		temporary[nodeId] = false
		visited[nodeId] = true
		table.insert(sorted, nodeId)
	end

	for id in pairs(modules) do
		if not visited[id] then visit(id) end
	end

	return sorted
end



local Loader = {}
Loader.__index = Loader

function Loader.new()
	return setmetatable({
		_modules = {} :: {[string]: ModuleDefinition},
		_initialized = {} :: {[string]: boolean},
		_telemetry = {} :: {[string]: { LoadTime: number, MemoryAddr: string }},
		_started = false
	}, Loader)
end

function Loader:Register(moduleScript: ModuleScript)
	assert(not self._started, "[Loader] Cannot register new modules after initialization has started.")

	local ok, rawModule = pcall(require, moduleScript)
	if not ok then
		warn(`[Loader] Error requiring script {moduleScript.Name}: {rawModule}`)
		return
	end

	assert(type(rawModule) == "table", `[Loader] Module {moduleScript.Name} must return a table.`)
	assert(rawModule.Context, `[Loader] Module {moduleScript.Name} is missing Context table.`)
	assert(rawModule.Context.Name, `[Loader] Context requires 'Name' property.`)
	assert(rawModule.Context.Category, `[Loader] Context requires 'Category' property.`)
	
	local options = rawModule.Context.Options or {}
	rawModule.Context.Options = {
		Priority = options.Priority or 100,
		ExecutionMode = options.ExecutionMode or "Immediate",
		LazyLoad = options.LazyLoad or false,
		Dependencies = options.Dependencies or {}
	}
	rawModule.Context.Instance = moduleScript

	local rawString = tostring(rawModule)
	local hexAddr = string.match(rawString, "table:%s*(0x%x+)") or string.match(rawString, "(0x%x+)") or "0xUNKNOWN"

	self._modules[rawModule.Context.Name] = rawModule :: ModuleDefinition
	self._telemetry[rawModule.Context.Name] = {
		LoadTime = 0,
		MemoryAddr = hexAddr
	}
end

function Loader:Discover(root: Instance)
	for _, descendant in ipairs(root:GetDescendants()) do
		if descendant:IsA("ModuleScript") then
			self:Register(descendant)
		end
	end
end

function Loader:_initializeModule(name: string)
	if self._initialized[name] then return end

	local mod = self._modules[name]
	if not mod then 
		warn(`[Loader Error] Requested module '{name}' does not exist in registry.`)
		return 
	end

	self._initialized[name] = true

	local dependencies = mod.Context.Options.Dependencies
	if dependencies then
		for _, depName in ipairs(dependencies) do
			if depName and depName ~= "" then
				self:_initializeModule(depName)
			end
		end
	end

	local startTime = os.clock()

	local registryInterface: ModuleRegistry = {
		Fetch = function(_, targetName: string)
			return self:Fetch(targetName)
		end,
		GetAnalysisReport = function(_)
			return self:GetAnalysisReport()
		end
	}

	if type(mod.Init) == "function" then
		local ok, err = xpcall(function()
			mod:Init(registryInterface)
		end, debug.traceback)

		if not ok then error(`[Loader Error] Critical failure in Init of [{name}]:\n{err}`) end
	end

	if self._telemetry[name] then
		self._telemetry[name].LoadTime = (os.clock() - startTime) * 1000
	end
end

function Loader:Compile()
	if self._started then return end
	self._started = true

	local initializationOrder = Graph.Resolve(self._modules)

	for _, name in ipairs(initializationOrder) do
		local mod = self._modules[name]
		if mod and not mod.Context.Options.LazyLoad then
			self:_initializeModule(name)
		end
	end

	local executionPool: {ModuleDefinition} = {}
	for name, mod in pairs(self._modules) do
		if self._initialized[name] and type(mod.Start) == "function" then
			table.insert(executionPool, mod)
		end
	end

	table.sort(executionPool, function(a, b)
		return a.Context.Options.Priority < b.Context.Options.Priority
	end)

	for _, mod in ipairs(executionPool) do
		local mode = mod.Context.Options.ExecutionMode
		local taskJob = function()
			(mod :: any):Start()
		end

		if mode == "Threaded" then
			task.spawn(taskJob)
		elseif mode == "Deferred" then
			task.defer(taskJob)
		else
			taskJob()
		end
	end
end

function Loader:Fetch(moduleName: string): any
	local mod = self._modules[moduleName]
	assert(mod, `[Loader] Invalid request: Module '{moduleName}' does not exist.`)
	
	if not self._initialized[moduleName] then
		self:_initializeModule(moduleName)
		if type(mod.Start) == "function" then
			task.spawn(function() (mod :: any):Start() end)
		end
	end
	return mod
end

function Loader:GetAnalysisReport(): {ModuleAnalysisReport}
	local report: {ModuleAnalysisReport} = {}

	local categoryOrder: {[ModuleCategory]: number} = {
		["Core"] = 1,
		["Service"] = 2,
		["Controller"] = 3,
		["Utility"] = 4,
		["Adapter"] = 5
	}

	for name, mod in pairs(self._modules) do
		local exportedKeys: {string} = {}
		for key, val in pairs(mod) do
			if key ~= "Context" and key ~= "Init" and key ~= "Start" then
				table.insert(exportedKeys, `{key} ({type(val)})`)
			end
		end

		local telemetryData = self._telemetry[name]
		table.insert(report, {
			Name = name,
			Category = mod.Context.Category,
			LoadTimeMs = telemetryData and telemetryData.LoadTime or 0,
			Dependencies = mod.Context.Options.Dependencies,
			LazyLoaded = mod.Context.Options.LazyLoad,
			MemoryAddress = telemetryData and telemetryData.MemoryAddr or "0x0",
			ExportedKeys = exportedKeys
		})
	end

	table.sort(report, function(a, b)
		local weightA = categoryOrder[a.Category] or 99
		local weightB = categoryOrder[b.Category] or 99

		if weightA == weightB then
			return a.Name < b.Name
		end

		return weightA < weightB
	end)

	return table.freeze(report) :: {ModuleAnalysisReport}
end

return Loader
