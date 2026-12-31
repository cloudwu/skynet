-- Run from the repository root: ./3rd/lua/lua test/testtlshelper.lua
-- Isolate OpenSSL and the socket layer; check who closes the connection when a handshake fails.
local FD = 7

local function new_fixture(opt)
    local state = { closed = {}, tls_closed = 0, written = {}, rounds = 0 }
    local tls_ctx = {}

    function tls_ctx:finished()
        return state.rounds >= 2
    end

    function tls_ctx:handshake(data)
        assert(state.tls_closed == 0, "context is closed")
        if data == "bad" then
            error("SSL_do_handshake error:1 ret:-1")
        end
        state.rounds = state.rounds + 1
        return "handshake" .. state.rounds
    end

    function tls_ctx:set_ext_host_name(name)
        state.hostname = name
    end

    function tls_ctx:write()
        return "tail"
    end

    function tls_ctx:close()
        state.tls_closed = state.tls_closed + 1
    end

    local modules = {
        ["ltls.c"] = {},
        ["http.sockethelper"] = {
            readfunc = function(fd)
                assert(fd == FD)
                return function()
                    if opt.read_error then
                        error(opt.read_error)
                    end
                    return opt.input or "good"
                end
            end,
            writefunc = function(fd)
                assert(fd == FD)
                return function(data)
                    if opt.write_error then
                        error(opt.write_error)
                    end
                    table.insert(state.written, data)
                end
            end,
            close = function(fd)
                table.insert(state.closed, fd)
            end,
        },
    }
    local env = setmetatable({
        require = function(name) return assert(modules[name], name) end,
    }, { __index = _G })
    local tlshelper = assert(loadfile("lualib/http/tlshelper.lua", "t", env))()
    return tlshelper, tls_ctx, state
end

local cases = 0
local function test(name, f)
    f()
    cases = cases + 1
    print("PASS: " .. name)
end

for _, side in ipairs { "init_requestfunc", "init_responsefunc" } do
    local function run(opt)
        local tlshelper, tls_ctx, state = new_fixture(opt)
        local ok, err = pcall(tlshelper[side](FD, tls_ctx), opt.hostname)
        return ok, err, state
    end

    local function check_closed(state)
        assert(#state.closed == 1 and state.closed[1] == FD, "the socket must be closed once")
        assert(state.tls_closed == 1, "the tls context must be closed once")
    end

    test(side .. " closes the connection when the peer does not speak tls", function()
        local ok, err, state = run { input = "bad" }
        assert(not ok and err:find("SSL_do_handshake error:1 ret:-1", 1, true), err)
        check_closed(state)
    end)

    test(side .. " closes the connection when the peer disconnects", function()
        local socket_error = {}
        local ok, err, state = run { read_error = socket_error }
        -- callers compare the error with sockethelper.socket_error
        assert(not ok and err == socket_error)
        check_closed(state)
    end)

    test(side .. " closes the connection when a write fails", function()
        local socket_error = {}
        local ok, err, state = run { write_error = socket_error }
        assert(not ok and err == socket_error)
        check_closed(state)
    end)

    test(side .. " keeps the connection after a successful handshake", function()
        local ok, err, state = run {}
        assert(ok, err)
        assert(#state.closed == 0 and state.tls_closed == 0)
        assert(#state.written > 0)
    end)
end

test("init_requestfunc passes the host name", function()
    local tlshelper, tls_ctx, state = new_fixture {}
    tlshelper.init_requestfunc(FD, tls_ctx)("example.com")
    assert(state.hostname == "example.com")
end)

print(string.format("tls handshake tests passed (%d cases)", cases))
