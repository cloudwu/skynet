-- Build with TLS_MODULE=ltls, then run from the repository root: ./3rd/lua/lua test/testltls.lua
-- It needs the openssl command to create a certificate.
-- OpenSSL keeps errors in a queue per thread. An error left there breaks the next read of another
-- connection, in any service that runs on the same thread.
package.cpath = "luaclib/?.so"

require "ltls.init.c".constructor()
local c = require "ltls.c"

local certfile, keyfile, otherkey = os.tmpname(), os.tmpname(), os.tmpname()

local function openssl(cmd, ...)
    assert(os.execute("openssl " .. string.format(cmd, ...) .. " 2>/dev/null"), "openssl failed")
end

local function connect(server_ctx, client_ctx)
    local server = c.newtls("server", server_ctx, nil)
    local client = c.newtls("client", client_ctx, nil)
    local to_client = server:handshake(client:handshake())
    client:handshake(to_client)
    -- write() without data returns what the last handshake step left to send
    server:handshake(client:write())
    client:read(server:write())
    assert(client:finished() and server:finished())
    return server, client
end

local function check_error(expect, f, ...)
    local ok, err = pcall(f, ...)
    assert(not ok, "an error is expected")
    assert(err:find(expect, 1, true), err)
    -- the reason, for example "error:0A000119:SSL routines::decryption failed or bad record mac"
    assert(err:find("error:%x%x%x%x%x%x%x%x:"), "no reason in: " .. err)
end

-- The last byte belongs to the authentication tag.
local function corrupt(record)
    return record:sub(1, -2) .. string.char(record:byte(-1) ~ 1)
end

local function run()
    openssl("req -x509 -newkey rsa:2048 -nodes -days 2 -subj /CN=localhost -keyout %s -out %s", keyfile, certfile)
    openssl("genrsa -out %s 2048", otherkey)

    local server_ctx, client_ctx = c.newctx(), c.newctx()
    server_ctx:set_cert(certfile, keyfile)

    local cases = 0
    -- f gets its own connection; another one must keep working after it
    local function test(name, f)
        local server, client = connect(server_ctx, client_ctx)
        local other_server, other_client = connect(server_ctx, client_ctx)
        f(server, client)
        -- this read has to wait for more data, so it looks into the error queue
        local ok, data = pcall(other_client.read, other_client)
        assert(ok, name .. ": the other connection fails with: " .. tostring(data))
        assert(data == "")
        assert(other_client:read(other_server:write("hello")) == "hello")
        assert(other_server:read(other_client:write("world")) == "world")
        cases = cases + 1
        print("PASS: " .. name)
    end

    test("a corrupted record", function(server, client)
        check_error("SSL_read error:1", server.read, server, corrupt(client:write("data")))
    end)

    test("a fatal alert from the peer", function(server, client)
        pcall(server.read, server, corrupt(client:write("data")))
        local alert = server:write()
        assert(#alert > 0)
        assert(client:read(alert) == "")
    end)

    test("a write before the handshake", function()
        local tls = c.newtls("client", client_ctx, nil)
        local ok, err = pcall(tls.write, tls, "data")
        -- SSL_ERROR_WANT_READ, there is no reason in the queue
        assert(not ok and err == "SSL_write error:2", err)
    end)

    test("a peer that does not speak tls", function()
        local tls = c.newtls("server", server_ctx, nil)
        check_error("SSL_do_handshake error:1 ret:-1", tls.handshake, tls, "GET / HTTP/1.1\r\n\r\n")
    end)

    test("a missing certificate", function()
        local ctx = c.newctx()
        check_error("SSL_CTX_use_certificate_chain_file error:0", ctx.set_cert, ctx, certfile .. ".none", keyfile)
    end)

    test("a missing private key", function()
        local ctx = c.newctx()
        check_error("SSL_CTX_use_PrivateKey_file error:0", ctx.set_cert, ctx, certfile, keyfile .. ".none")
    end)

    test("a private key of another certificate", function()
        local ctx = c.newctx()
        check_error("SSL_CTX_use_PrivateKey_file error:0", ctx.set_cert, ctx, certfile, otherkey)
    end)

    test("an unknown srtp profile", function()
        local ctx = c.newctx()
        check_error("SSL_CTX_set_tlsext_use_srtp error:1", ctx.set_ciphers, ctx, "none")
    end)

    local long_name = string.rep("a", 256)

    test("a too long host name in newtls", function()
        c.newtls("client", client_ctx, long_name)
    end)

    test("a too long host name in set_ext_host_name", function()
        local tls = c.newtls("client", client_ctx, nil)
        assert(tls:set_ext_host_name(long_name) == 0)
    end)

    print(string.format("ltls tests passed (%d cases)", cases))
end

local ok, err = xpcall(run, debug.traceback)
for _, name in ipairs { certfile, keyfile, otherkey } do
    os.remove(name)
end
assert(ok, err)
