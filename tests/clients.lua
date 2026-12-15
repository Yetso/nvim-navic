-- Run from the repository root with Neovim 0.13+:
-- nvim --headless -u NONE -i NONE --cmd 'set rtp^=.' -l tests/clients.lua
local navic = require("nvim-navic")
navic.setup({ lsp = { auto_attach = true, preference = { "preferred" } } })

-- In-process servers that answer documentSymbol requests only when told to
local pending = {}
local function server(name)
	return function(dispatchers)
		local closing = false
		local next_id = 0
		return {
			request = function(method, _, callback)
				next_id = next_id + 1
				if method == "initialize" then
					callback(nil, { capabilities = { documentSymbolProvider = true } })
				elseif method == "textDocument/documentSymbol" then
					pending[name] = callback
				elseif method == "shutdown" then
					callback(nil, nil)
				end
				return true, next_id
			end,
			notify = function(method)
				if method == "exit" then
					dispatchers.on_exit(0, 15)
				end
			end,
			is_closing = function()
				return closing
			end,
			terminate = function()
				closing = true
			end,
		}
	end
end

-- Answer the pending request of a server with one symbol covering the file
local function reply(name, symbol)
	assert(vim.wait(1000, function()
		return pending[name] ~= nil
	end), name .. " did not request symbols")
	local callback = pending[name]
	pending[name] = nil
	local function range()
		return { start = { line = 0, character = 0 }, ["end"] = { line = 9, character = 0 } }
	end
	callback(nil, { { name = symbol, kind = 12, range = range(), selectionRange = range() } })
	-- Let the client run the response handler
	vim.wait(20)
end

local function context(bufnr)
	local data = navic.get_data(bufnr) or {}
	return data[1] and data[1].name
end

local function start(name, bufnr)
	local id = vim.lsp.start({ name = name, cmd = server(name) }, { bufnr = bufnr })
	assert(vim.wait(1000, function()
		return vim.b[bufnr].navic_client_name == name
	end), "navic did not attach to " .. name)
	return id
end

local bufnr = vim.api.nvim_get_current_buf()
vim.api.nvim_buf_set_name(bufnr, vim.fn.tempname() .. ".lua")
vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "local function f()", "end" })

-- A late answer from the client navic was replaced with is ignored
start("other", bufnr)
local preferred = start("preferred", bufnr)
reply("preferred", "from preferred")
reply("other", "from other")
assert(context(bufnr) == "from preferred", "used the symbols of the replaced client")

-- When it detaches, navic falls back to the other client
vim.lsp.buf_detach_client(bufnr, preferred)
assert(vim.b[bufnr].navic_client_name == "other", "did not fall back to the other client")
reply("other", "from other")
assert(context(bufnr) == "from other", "did not use the symbols of the other client")

-- Also when the server stops
preferred = start("preferred", bufnr)
reply("preferred", "from preferred")
vim.lsp.get_client_by_id(preferred):stop()
assert(vim.wait(1000, function()
	return vim.b[bufnr].navic_client_name == "other"
end), "did not fall back to the other client after the server stopped")

-- Symbols that arrive while another buffer is current are shown on return
local other_buf = vim.api.nvim_create_buf(true, false)
vim.api.nvim_set_current_buf(other_buf)
reply("other", "from background")
vim.api.nvim_set_current_buf(bufnr)
assert(context(bufnr) == "from background", "context not updated when entering the buffer")

print("PASS: navic follows the clients attached to the buffer")
