# 🚀 Roblox Unified Module Architecture

A lightweight, highly modular framework designed for Roblox environments to enforce type safety, strict execution orders, and clean server-client synchronization.

By decoupled state and behavioral logic into standalone microservices, this architecture prevents circular dependencies and streamlines game telemetry through an automated Directed Acyclic Graph (DAG) dependency resolver.

I made it as a full system in my Apocalipse game.

---

## 🏗️ Architectural Overview

The framework relies on isolated Server and Client eco-systems driven by twin dedicated loaders. Communication across the network boundary is strictly validated and handled via specialized network bridges.

### Directory Structure

```text
📂 src
 ├── 📁 ServerScriptService
 │    └── 📁 Server             # Server-side infrastructure
 │         ├── ServerLoader     # Server module runtime environment
 │         ├── SystemInspector  # Server entry-point (Bootstrapper)
 │         └── 📁 Modules       # Cores, Services, and Utilities
```

---

## 📜 Strict Module Design Rules

Every script loaded through the `ModuleLoader` must return a single table following a defined structure. To avoid memory leaks, compile issues, and unstable runtime behavior, every module **must** follow these four rules:

1. **Use `--!strict`:**
   Every module must start with LuaU’s strict typing flag to keep interfaces consistent and catch type issues during compilation.

2. **Define a `Context` Table:**
   Each module must include a `Context` dictionary containing the module identity, layer category (`Core`, `Service`, `Controller`, `Utility`, or `Adapter`), priority value, and dependency definitions.

3. **Initialize State Properly:**
   Private tables, arrays, and internal state should never remain uninitialized or be declared as raw `nil` references inside methods. Always create them upfront in the module scope or as predefined fields to avoid lifecycle and access issues during `Init`.
   
5. **Keep Lifecycle Responsibilities Separate:**
   * **`Init()`** should stay synchronous and lightweight, used only for memory setup and module references (`registry:Fetch()`). Avoid yielding operations, network calls, or long-running tasks.
   * **`Start()`** is responsible for runtime behavior such as loops, event connections (`PlayerAdded`), and asynchronous processes.


## 📝 Base Module Reference Implementation

Below is a standard reference template demonstrating example under this architecture:

```lua
--!strict
local Players = game:GetService("Players")

-- Define the module's public interface type
type ModuleRegistry = {
	Fetch: (self: ModuleRegistry, name: string) -> any
}

local PlayerCore = {
	Context = {
		Name = "PlayerCore",
		Category = "Core" :: "Core",
		Options = {
			Priority = 10,
			ExecutionMode = "Immediate" :: "Immediate",
			LazyLoad = false,
			Dependencies = {} :: {string}
		}
	},
	-- Instantiated on declaration to prevent runtime nil-pointer errors during early Init calls
	_sessionTimestamps = {} :: {[string]: { Entrou: string, Saiu: string? }}
}

-- Public API: Safely exposed to other modules
function PlayerCore:GetLastPlayerState(): (string?, { Entrou: string, Saiu: string? }?)
	local lastPlayerName: string? = nil
	local newestTime = 0

	for name, data in pairs(self._sessionTimestamps) do
		local h, m, s = string.match(data.Entrou, "(%d+):(%d+):(%d+)")
		if h and m and s then
			local totalSeconds = (tonumber(h) or 0) * 3600 + (tonumber(m) or 0) * 60 + (tonumber(s) or 0)
			if totalSeconds > newestTime then
				newestTime = totalSeconds
				lastPlayerName = name
			end
		end
	end

	if lastPlayerName then
		return lastPlayerName, self._sessionTimestamps[lastPlayerName]
	end
	return nil, nil
end

function PlayerCore:Init(registry: ModuleRegistry)
	print("👤 [PlayerCore] -> Memory initialized.")
end

function PlayerCore:Start()
	local function onPlayerAdded(player: Player)
		self._sessionTimestamps[player.Name] = {
			Entrou = os.date("%X"),
			Saiu = nil
		}
	end

	Players.PlayerAdded:Connect(onPlayerAdded)

	Players.PlayerRemoving:Connect(function(player)
		if self._sessionTimestamps[player.Name] then
			self._sessionTimestamps[player.Name].Saiu = os.date("%X")
		end
	end)

	for _, player in ipairs(Players:GetPlayers()) do
		task.spawn(onPlayerAdded, player)
	end
end

return PlayerCore

```

## 📈 Architectural Benefits

This structure improves both development and runtime behavior compared to typical nested script setups:

* **Predictable startup order:**
  Modules load in a defined dependency hierarchy instead of relying on Roblox’s default execution order. Core systems initialize first, followed by Services and Controllers, which reduces timing issues during startup.
* **Clear server/client separation:**
  Server `Services` handle authoritative logic, while client `Controllers` deal with UI and replicated state. This keeps critical logic centralized on the server and avoids inconsistent state between client and server.
* **Better visibility during debugging:**
  A central inspection layer tracks module initialization time, bottlenecks, and runtime state. This makes it easier to identify performance issues and understand what happens during boot.
* **No circular dependencies:**
  Modules resolve dependencies through a registry during `Init` instead of direct `require()` chains. This removes circular dependency problems and reduces coupling between scripts.
