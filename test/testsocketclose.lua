-- One coroutine closes a socket while another one is reading it, and the reader
-- closes the socket too after it gets the last data. Both of them must return.
local skynet = require "skynet"
local socket = require "skynet.socket"

local mode, port = ...

if mode == "client" then

skynet.start(function()
	skynet.fork(function()
		local id = assert(socket.open("127.0.0.1", tonumber(port)))
		skynet.sleep(50)
		socket.write(id, "last data")
		socket.read(id)
		socket.close(id)
		skynet.exit()
	end)
end)

else

local function busy(sec)
	local t = os.time() + sec
	while os.time() <= t do end
end

skynet.start(function()
	local reader, closer
	local listen_id, _, listen_port = socket.listen("127.0.0.1", 0)
	socket.start(listen_id, function(id)
		skynet.fork(function()
			socket.start(id)
			skynet.fork(function()
				local data = socket.read(id)
				socket.close(id)
				reader = data
			end)
			skynet.sleep(10)
			busy(1)	-- the data is queued before the close message
			socket.close(id)
			closer = true
		end)
	end)
	skynet.newservice(SERVICE_NAME, "client", listen_port)
	skynet.sleep(400)
	assert(reader == "last data", "the reader is blocked in socket.close")
	assert(closer, "the closer is blocked in socket.close")
	socket.close(listen_id)
	print("PASS: close a socket from two coroutines")
	skynet.exit()
end)

end
