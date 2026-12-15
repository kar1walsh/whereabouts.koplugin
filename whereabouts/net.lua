-- One HTTPS request done a little at a time with KOReader's own LuaSocket and
-- LuaSec, for devices without curl (Kobo, Android). step() does what it can
-- without waiting, then returns, so reading carries on; only the name lookup
-- can hold it up for a moment. Certificates are checked against KOReader's
-- list, and the site's name against the certificate (LuaSec does not).
--
-- M.request(opts) -> req. opts:
--   url        https:// only
--   method     "GET" (default) or "POST"
--   headers    { { name, value }, ... }
--   body       string to send
--   file       path to write a 200/206 body to (other replies stay in memory)
--   offset     bytes already in file: asks for the rest (Range) and appends
--   follow     follow redirects (only to https)
--   seconds    give up after this long ("timeout")
--   connect_seconds  give up connecting after this long ("timeout", connected false)
--   slow       { bytes = b, seconds = s }: "lost" if under b a second for s seconds
--   deps       { socket, ssl, now, cafile, capath } for the specs
-- req:step(budget) -> nil while it runs, then the result:
--   { status, headers, body (no file), bytes (of body), error, detail, sent, connected }
--   error: nil, "offline", "timeout", "insecure", "lost", "full" or "damaged".
--   sent: all of the request went out; connected: the secure connection was made.
-- req:close() stops it and closes everything.

local M = {}

local READ = 16384
local MEMORY = 8 * 1024 * 1024 -- most kept in memory; a reply over this is cut
local REDIRECTS = 5
local CA_FILES = { "data/ca-bundle.crt", "./data/ca-bundle.crt", "/etc/ssl/certs/ca-certificates.crt",
    "/etc/pki/tls/certs/ca-bundle.crt", "/etc/ssl/cert.pem" }
local CA_DIRS = { "/system/etc/security/cacerts", "/etc/ssl/certs" }

local function exists(path)
    local f = io.open(path, "rb")
    if f then f:close() return true end
    return false
end

-- Where to find the certificates that are trusted: cafile, capath.
function M.trust()
    for _, path in ipairs(CA_FILES) do
        if exists(path) then return path, nil end
    end
    for _, dir in ipairs(CA_DIRS) do
        local ok, lfs = pcall(require, "libs/libkoreader-lfs")
        if ok and lfs and lfs.attributes(dir, "mode") == "directory" then return nil, dir end
    end
end

function M.parse_url(url)
    local scheme, host, port, path = tostring(url):match("^(%a[%w+.-]*)://([^/:?#]+):?(%d*)([^#]*)")
    if not scheme then return nil end
    return { scheme = scheme:lower(), host = host:lower(), port = tonumber(port) or 443,
        path = path ~= "" and path or "/" }
end

-- Whether a name in a certificate ("*.github.com") covers host.
function M.name_matches(pattern, host)
    pattern = tostring(pattern):lower()
    if pattern == host then return true end
    local rest = pattern:match("^%*%.(.+)$")
    if not rest or not rest:find(".", 1, true) then return false end
    local first, tail = host:match("^([^.]+)%.(.+)$")
    return first ~= nil and tail == rest
end

local function cert_names(cert)
    local names = {}
    local ok, ext = pcall(function() return cert:extensions() end)
    if ok and type(ext) == "table" then
        for key, value in pairs(ext) do
            if (tostring(key):find("subjectAltName", 1, true) or key == "2.5.29.17") and type(value) == "table" then
                for _, name in ipairs(value.dNSName or {}) do names[#names + 1] = name end
            end
        end
    end
    if #names == 0 then
        local sok, subject = pcall(function() return cert:subject() end)
        if sok and type(subject) == "table" then
            for _, part in ipairs(subject) do
                if part.name == "CN" or part.name == "commonName" or part.oid == "2.5.4.3" then names[#names + 1] = part.value end
            end
        end
    end
    return names
end

local function clean(value) return (tostring(value or ""):gsub("[\r\n]", "")) end

local Req = {}
Req.__index = Req

function M.request(opts)
    local deps = opts.deps or {}
    local socket = deps.socket or require("socket")
    local self = setmetatable({
        opts = opts,
        socket = socket,
        ssl = deps.ssl or require("ssl"),
        now = deps.now or socket.gettime,
        redirects = 0,
        received = 0,
    }, Req)
    if deps.cafile or deps.capath then
        self.cafile, self.capath = deps.cafile, deps.capath
    else
        self.cafile, self.capath = M.trust()
    end
    self.began = self.now()
    self.window, self.window_bytes = self.began, 0
    self:begin(opts.url)
    return self
end

function Req:finish(result)
    if self.result then return end
    if self.conn then pcall(function() self.conn:close() end) end
    if self.tcp then pcall(function() self.tcp:close() end) end
    self.conn, self.tcp = nil, nil
    if self.file then
        local f = self.file
        self.file = nil
        if not f:close() and not result.error then result = { error = "full", detail = "the file could not be closed" } end
    end
    result.status = result.status or self.status
    result.headers = result.headers or self.headers
    result.bytes = self.received
    result.sent = result.sent or self.sent_all
    result.connected = result.connected or self.connected
    if not self.opts.file or not self.writing then result.body = result.body or table.concat(self.parts or {}) end
    self.result = result
end

function Req:close()
    self:finish({ error = "cancelled" })
end

-- (Re)starts at url: a redirect starts again from here.
function Req:begin(url)
    local u = M.parse_url(url)
    if not u or u.scheme ~= "https" then
        return self:finish({ error = "insecure", detail = "not an https address" })
    end
    self.url = u
    self.state = "resolve"
    self.status, self.headers, self.head = nil, nil, ""
    self.parts, self.kept = {}, 0
    self.sent, self.sent_all = 0, false
    local o = self.opts
    local lines = { (o.method or "GET") .. " " .. u.path .. " HTTP/1.1", "Host: " .. u.host,
        "User-Agent: KOReader-Whereabouts", "Accept-Encoding: identity", "Connection: close" }
    for _, h in ipairs(o.headers or {}) do lines[#lines + 1] = clean(h[1]) .. ": " .. clean(h[2]) end
    if o.offset and o.offset > 0 then lines[#lines + 1] = "Range: bytes=" .. o.offset .. "-" end
    if o.body then lines[#lines + 1] = "Content-Length: " .. #o.body end
    self.request_bytes = table.concat(lines, "\r\n") .. "\r\n\r\n" .. (o.body or "")
end

local WAIT = { wantread = true, wantwrite = true, timeout = true }

local function insecure_words(err)
    err = tostring(err):lower()
    return err:find("certif", 1, true) or err:find("verif", 1, true) or err:find("ssl", 1, true)
        or err:find("tls", 1, true) or err:find("alert", 1, true) or err:find("handshake", 1, true)
end

-- One move. true: it got somewhere and can go on; false: it waits for the network.
function Req:advance()
    local state = self.state
    if state == "resolve" then
        local ip, err = self.socket.dns.toip(self.url.host)
        if not ip then return self:finish({ error = "offline", detail = "name lookup: " .. tostring(err) }) end
        local tcp, terr = self.socket.tcp()
        if not tcp then return self:finish({ error = "offline", detail = tostring(terr) }) end
        self.tcp = tcp
        tcp:settimeout(0)
        local ok, cerr = tcp:connect(ip, self.url.port)
        if ok or cerr == "already connected" then
            self.state = "tls"
        elseif cerr == "timeout" or tostring(cerr):find("progress", 1, true) then
            self.state = "connecting"
        else
            return self:finish({ error = "offline", detail = "connect: " .. tostring(cerr) })
        end
        return true
    elseif state == "connecting" then
        local _, writable = self.socket.select(nil, { self.tcp }, 0)
        if not writable or #writable == 0 then return false end
        self.state = "tls"
        return true
    elseif state == "tls" then
        if not self.cafile and not self.capath then
            return self:finish({ error = "insecure", detail = "no list of trusted certificates on this device" })
        end
        local ok, conn = pcall(self.ssl.wrap, self.tcp, { mode = "client", protocol = "any", verify = "peer",
            cafile = self.cafile, capath = self.capath,
            options = { "all", "no_sslv2", "no_sslv3", "no_tlsv1", "no_tlsv1_1" } })
        if not ok or not conn then return self:finish({ error = "insecure", detail = "wrap: " .. tostring(conn) }) end
        self.tcp = nil -- now closed through conn
        self.conn = conn
        conn:sni(self.url.host)
        conn:settimeout(0)
        self.state = "handshake"
        return true
    elseif state == "handshake" then
        local ok, err = self.conn:dohandshake()
        if not ok then
            if WAIT[err] then return false end
            local why = insecure_words(err) and "insecure" or "offline"
            return self:finish({ error = why, detail = "handshake: " .. tostring(err) })
        end
        local verified, verr = self.conn:getpeerverification()
        if not verified then
            return self:finish({ error = "insecure", detail = "certificate: " .. tostring(type(verr) == "table" and verr[1] or verr) })
        end
        local cert = self.conn:getpeercertificate()
        local names = cert and cert_names(cert) or {}
        local matched = false
        for _, name in ipairs(names) do
            if M.name_matches(name, self.url.host) then matched = true break end
        end
        if not matched then
            return self:finish({ error = "insecure", detail = "certificate is for " .. table.concat(names, ", ") })
        end
        self.connected = true
        self.state = "send"
        return true
    elseif state == "send" then
        local data = self.request_bytes
        local last, err, partial = self.conn:send(data, self.sent + 1)
        self.sent = last or partial or self.sent
        if self.sent >= #data then
            self.sent_all = true
            self.request_bytes = nil
            self.state = "head"
            return true
        end
        if WAIT[err] then return false end
        return self:finish({ error = "lost", detail = "send: " .. tostring(err) })
    else -- "head" or "body"
        local data, err, partial = self.conn:receive(READ)
        local chunk = data or partial
        if chunk and #chunk > 0 then self:feed(chunk) end
        if self.result or self.state == "resolve" then return true end
        if err == "closed" then return self:ended() end
        if err and not WAIT[err] then return self:finish({ error = "lost", detail = "receive: " .. tostring(err) }) end
        return chunk ~= nil and #chunk > 0
    end
end

-- The server closed the connection.
function Req:ended()
    if self.state == "body" and self.mode == "close" then return self:finish({}) end
    return self:finish({ error = "lost", detail = "closed after " .. self.received .. " bytes" })
end

function Req:feed(chunk)
    if self.state == "head" then
        self.head = self.head .. chunk
        local stop = self.head:find("\r\n\r\n", 1, true)
        if not stop then
            if #self.head > 65536 then self:finish({ error = "lost", detail = "reply headers too long" }) end
            return
        end
        local head, rest = self.head:sub(1, stop - 1), self.head:sub(stop + 4)
        self.head = nil
        local status = tonumber(head:match("^HTTP/%d[%.%d]* (%d%d%d)"))
        if not status then return self:finish({ error = "lost", detail = "not an HTTP reply" }) end
        if status >= 100 and status < 200 then
            self.head = ""
            if rest ~= "" then self:feed(rest) end
            return
        end
        local headers = {}
        for line in head:gmatch("\r\n([^\r\n]+)") do
            local name, value = line:match("^([^:]+):%s*(.-)%s*$")
            if name then headers[name:lower()] = value end
        end
        self.status, self.headers = status, headers
        if self.opts.follow and (status == 301 or status == 302 or status == 303 or status == 307 or status == 308)
                and headers.location then
            return self:redirect(headers.location)
        end
        if self.opts.file and (status == 200 or status == 206) then
            local offset = self.opts.offset or 0
            local mode = "wb"
            if status == 206 then
                local from = tonumber((headers["content-range"] or ""):match("bytes%s+(%d+)%-"))
                if from ~= offset then
                    return self:finish({ error = "damaged", detail = "asked from " .. offset .. ", got " .. tostring(headers["content-range"]) })
                end
                mode = "ab"
            end
            local f = io.open(self.opts.file, mode)
            if not f then return self:finish({ error = "full", detail = "cannot write " .. self.opts.file }) end
            self.file, self.writing = f, true
        end
        if (headers["transfer-encoding"] or ""):lower():find("chunked", 1, true) then
            self.mode, self.cbuf, self.left = "chunked", "", nil
        elseif headers["content-length"] then
            self.mode, self.left = "length", tonumber(headers["content-length"])
        else
            self.mode = "close"
        end
        self.state = "body"
        if self.mode == "length" and self.left == 0 then return self:finish({}) end
        if rest ~= "" then self:feed(rest) end
        return
    end
    -- body
    if self.mode == "length" then
        if #chunk > self.left then chunk = chunk:sub(1, self.left) end
        self.left = self.left - #chunk
        self:keep(chunk)
        if self.left <= 0 and not self.result then self:finish({}) end
    elseif self.mode == "chunked" then
        self.cbuf = self.cbuf .. chunk
        while not self.result do
            if self.left == nil then
                local line_end = self.cbuf:find("\r\n", 1, true)
                if not line_end then
                    if #self.cbuf > 1024 then self:finish({ error = "lost", detail = "bad chunk" }) end
                    return
                end
                local size = tonumber(self.cbuf:sub(1, line_end - 1):match("^%s*(%x+)"), 16)
                if not size then return self:finish({ error = "lost", detail = "bad chunk size" }) end
                self.cbuf = self.cbuf:sub(line_end + 2)
                if size == 0 then return self:finish({}) end
                self.left = size
            elseif self.left > 0 then
                if self.cbuf == "" then return end
                local piece = self.cbuf:sub(1, self.left)
                self.cbuf = self.cbuf:sub(#piece + 1)
                self.left = self.left - #piece
                self:keep(piece)
            else -- the CRLF after a chunk
                if #self.cbuf < 2 then return end
                self.cbuf = self.cbuf:sub(3)
                self.left = nil
            end
        end
    else
        self:keep(chunk)
    end
end

function Req:keep(data)
    self.received = self.received + #data
    self.window_bytes = self.window_bytes + #data
    if self.writing then
        if not self.file:write(data) then return self:finish({ error = "full", detail = "the disk is full" }) end
        return
    end
    if self.kept + #data > MEMORY then
        return self:finish({ error = "lost", detail = "reply too long" })
    end
    self.kept = self.kept + #data
    self.parts[#self.parts + 1] = data
end

function Req:redirect(location)
    if self.conn then pcall(function() self.conn:close() end) end
    self.conn = nil
    self.redirects = self.redirects + 1
    if self.redirects > REDIRECTS then return self:finish({ error = "lost", detail = "too many redirects" }) end
    if location:sub(1, 1) == "/" then
        location = "https://" .. self.url.host .. (self.url.port ~= 443 and ":" .. self.url.port or "") .. location
    end
    self:begin(location)
end

function Req:check_time()
    local now, o = self.now(), self.opts
    if o.seconds and now - self.began > o.seconds then
        return self:finish({ error = "timeout", detail = "after " .. o.seconds .. " seconds" })
    end
    if not self.connected and o.connect_seconds and now - self.began > o.connect_seconds then
        return self:finish({ error = "timeout", detail = "no connection after " .. o.connect_seconds .. " seconds" })
    end
    local slow = o.slow
    if slow and self.connected and now - self.window >= slow.seconds then
        if self.window_bytes < slow.bytes * slow.seconds then
            return self:finish({ error = "lost", detail = "under " .. slow.bytes .. " bytes/sec for " .. slow.seconds .. " seconds" })
        end
        self.window, self.window_bytes = now, 0
    end
end

-- Does what it can for up to budget seconds (default 0.05) without waiting.
function Req:step(budget)
    if self.result then return self.result end
    local stop = self.now() + (budget or 0.05)
    local ok, err = pcall(function()
        while not self.result and self:advance() and self.now() < stop do end
    end)
    if not ok then self:finish({ error = "lost", detail = tostring(err) }) end
    if not self.result then self:check_time() end
    return self.result
end

return M
