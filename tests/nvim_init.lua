-- Minimal init for cross-editor test. Adds the nvim plugin to rtp.
-- The plugin itself (plugin/teamtype.lua) reads TEAMTYPE_BINARY from env.
local test_dir = debug.getinfo(1, "S").source:match("@(.*/)") or "./emacs/tests/"
local plugin_dir = vim.fn.fnamemodify(test_dir .. "../../nvim", ":p")
vim.opt.runtimepath:prepend(plugin_dir)
