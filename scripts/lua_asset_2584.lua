--!strict

type TaskStatus = "queued" | "running" | "completed" | "failed" | "cancelled" | "timed_out"

local TaskPool = {}
TaskPool.__index = TaskPool

export type TaskItem = {
	fn: () -> (),
	priority: number,
	timeout: number?,
	status: TaskStatus,
	thread: thread?,
	timeoutThread: thread?,
	indexInQueue: number?,
}

export type TaskToken = {
	Cancel: (self: TaskToken) -> (),
	GetStatus: (self: TaskToken) -> TaskStatus,
}

export type TaskPoolInstance = {
	maxConcurrent: number,
	activeCount: number,
	queue: { TaskItem },
	activeTasks: { [TaskItem]: boolean },
	isDestroyed: boolean,
	Enqueue: (self: TaskPoolInstance, fn: () -> (), priority: number?, timeout: number?) -> TaskToken,
	Destroy: (self: TaskPoolInstance) -> (),
}

function TaskPool.New(maxConcurrent: number): TaskPoolInstance
	local self = setmetatable({
		maxConcurrent = maxConcurrent,
		activeCount = 0,
		queue = {},
		activeTasks = {},
		isDestroyed = false,
	}, TaskPool)

	return (self :: any) :: TaskPoolInstance
end

local function binaryInsert(queue: { TaskItem }, item: TaskItem)
	local low = 1
	local high = #queue
	local priority = item.priority

	while low <= high do
		local mid = math.floor((low + high) / 2)
		if queue[mid].priority < priority then
			high = mid - 1
		else
			low = mid + 1
		end
	end

	table.insert(queue, low, item)
	item.indexInQueue = low
end

function TaskPool:ProcessQueue()
	if self.isDestroyed then
		return
	end

	while self.activeCount < self.maxConcurrent and #self.queue > 0 do
		local item = table.remove(self.queue, 1)
		if not item then
			break
		end

		item.indexInQueue = nil

		if item.status == "queued" then
			self.activeCount += 1
			self.activeTasks[item] = true
			item.status = "running"

			item.thread = task.spawn(function()
				if item.timeout and item.timeout > 0 then
					item.timeoutThread = task.delay(item.timeout, function()
						if item.status == "running" then
							item.status = "timed_out"
							if item.thread then
								task.cancel(item.thread)
							end
						end
					end)
				end

				local success, err = pcall(item.fn)

				if item.timeoutThread then
					task.cancel(item.timeoutThread)
					item.timeoutThread = nil
				end

				if item.status == "running" then
					item.status = success and "completed" or "failed"
				end

				self.activeTasks[item] = nil
				self.activeCount = math.max(0, self.activeCount - 1)
				item.thread = nil

				self:ProcessQueue()
			end)
		end
	end
end

function TaskPool:Enqueue(fn: () -> (), priority: number?, timeout: number?): TaskToken
	if self.isDestroyed then
		error("Cannot enqueue tasks into a destroyed TaskPool")
	end

	local item: TaskItem = {
		fn = fn,
		priority = priority or 0,
		timeout = timeout,
		status = "queued",
		thread = nil,
		timeoutThread = nil,
		indexInQueue = nil,
	}

	binaryInsert(self.queue, item)

	local token: TaskToken = {} :: any

	function token:Cancel()
		if item.status == "queued" then
			if item.indexInQueue and TaskPool.queue and TaskPool.queue[item.indexInQueue] == item then
				table.remove(TaskPool.queue, item.indexInQueue)
				item.indexInQueue = nil
			else
				for i, queuedItem in ipairs(TaskPool.queue) do
					if queuedItem == item then
						table.remove(TaskPool.queue, i)
						item.indexInQueue = nil
						break
					end
				end
			end
			item.status = "cancelled"
		elseif item.status == "running" then
			item.status = "cancelled"
			if item.timeoutThread then
				task.cancel(item.timeoutThread)
				item.timeoutThread = nil
			end
			if item.thread then
				task.cancel(item.thread)
				item.thread = nil
			end
			if self.activeTasks[item] then
				self.activeTasks[item] = nil
				self.activeCount = math.max(0, self.activeCount - 1)
				self:ProcessQueue()
			end
		end
	end

	function token:GetStatus(): TaskStatus
		return item.status
	end

	self:ProcessQueue()

	return token
end

function TaskPool:Destroy()
	if self.isDestroyed then
		return
	end

	self.isDestroyed = true

	for item, _ in pairs(self.activeTasks) do
		if item.timeoutThread then
			task.cancel(item.timeoutThread)
			item.timeoutThread = nil
		end
		if item.thread then
			task.cancel(item.thread)
			item.thread = nil
		end
		item.status = "cancelled"
	end

	table.clear(self.activeTasks)
	table.clear(self.queue)
	self.activeCount = 0
end

return TaskPool