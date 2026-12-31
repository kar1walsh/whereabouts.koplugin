-- One background Gemini request: a single curl call that runs on its own or, on
-- a device without curl (Kobo, Android), KOReader's own connection, moved on a
-- little at each poll (see net.lua).
-- check() tests the key, start() sends a prompt, poll() checks for the result, cancel() stops it.
-- The API key goes only into a short-lived curl config file, or without curl
-- stays in memory; never onto a command line. Certificate checks stay on
-- (never -k). No retries.

local json = require("json")
local logger = require("logger")
local net = require("whereabouts/net")

local M = {}
-- Over twice the longest useful reply seen. Gemini can get stuck repeating
-- itself, and this is where it is stopped.
M.MAX_OUTPUT = 32768

local STATUS_MARKER = "__WHEREABOUTS_HTTP__"
local MISSING_KEY = "The Gemini API key is missing. Add it in Whereabouts \226\134\146 Settings."
local UNREADABLE = "Google's answer could not be read."
local NO_TEXT_SENT = " None of the book's text was sent."
local CHECK_SECONDS = 30
-- A model asked to think sends nothing until it is done, and has taken 163 seconds.
local SECONDS, THINKING_SECONDS = 180, 420

-- Seconds between polls of a request without curl: each poll moves it on.
M.NET_POLL = 0.2

local job_counter = 0

local function trim(s)
    if type(s) ~= "string" then return "" end
    return (s:gsub("^%s*(.-)%s*$", "%1"))
end

local function shell_quote(value)
    value = tostring(value or "")
    return "'" .. value:gsub("'", "'\\''") .. "'"
end

local function curl_config_quote(value)
    value = tostring(value or "")
    value = value:gsub("\\", "\\\\"):gsub('"', '\\"')
    value = value:gsub("[\r\n]", "")
    return '"' .. value .. '"'
end

local function write_file(path, content)
    local f, err = io.open(path, "wb")
    if not f then return nil, tostring(err) end
    local ok, werr = f:write(content)
    f:close()
    if not ok then return nil, tostring(werr) end
    return true
end

local function read_file(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local s = f:read("*a") or ""
    f:close()
    return s
end

local function find_curl()
    -- Local lookup only. No network traffic.
    local ok, pipe = pcall(io.popen, "command -v curl 2>/dev/null", "r")
    if not ok or not pipe then return nil end
    local path = trim(pipe:read("*l") or "")
    pcall(function() pipe:close() end)
    if path == "" then return nil end
    return path
end

local function default_dir()
    local DataStorage = require("datastorage")
    return DataStorage:getDataDir() .. "/cache/whereabouts"
end

local function job_files(job)
    return { job.cfg, job.body, job.resp, job.status, job.err, job.pid, job.done, job.stop }
end

-- Delete every file of the job (the config with the key included) and its folder.
local function clean_up(job)
    for _, path in ipairs(job_files(job)) do
        pcall(os.remove, path)
    end
    pcall(os.remove, job.folder)
end

local function decode_json(text)
    if type(text) ~= "string" or text == "" then return nil end
    if text:sub(1, 3) == "\239\187\191" then text = text:sub(4) end
    local ok, value = pcall(json.decode, text)
    if ok and type(value) == "table" then return value end
    return nil
end

-- Google's own words for an error, as it wrote them, or nil when it gave none.
-- Taken out: an API key, and anything long it quotes, which may be the book's text.
M.MAX_MESSAGE = 500
local function google_says(data, key)
    local err = data and type(data.error) == "table" and data.error or nil
    local text = trim(err and type(err.message) == "string" and err.message or "")
    if text == "" then return nil end
    if type(key) == "string" and trim(key) ~= "" then text = text:gsub(trim(key):gsub("%p", "%%%0"), "(key)") end
    text = text:gsub("AIza[%w_%-]+", "(key)"):gsub("(api_key:)[^%s'\"]+", "%1(key)")
    text = text:gsub('"([^"]*)"', function(quoted) return #quoted > 80 and '"..."' or nil end)
    text = text:gsub("[ \t\r]+", " "):gsub(" ?\n[ \n]*", "\n")
    if #text > M.MAX_MESSAGE then
        -- At a space, so never inside a character.
        text = (text:sub(1, M.MAX_MESSAGE):match("^(.*)%s") or text:sub(1, M.MAX_MESSAGE):gsub("[\192-\255]?[\128-\191]*$", "")) .. " ..."
    end
    return text, err.status
end

-- What a failure without curl is called in curl's exit codes.
local NET_CODES = { offline = 7, timeout = 28, insecure = 60 }

-- Why curl got no answer at all. sent: book text went out with the request.
local function connection_error(exit_code, stderr_text, sent)
    local text
    if exit_code == 5 or exit_code == 6 or exit_code == 7 then
        text = "Google could not be reached. Check the Wi-Fi."
    elseif exit_code == 28 then -- curl ran out of time
        text = sent and "Gemini took too long to answer." or "Google took too long to answer. Check the Wi-Fi."
    elseif exit_code == 35 or exit_code == 60 then
        text = "Not a secure connection, so nothing was sent. Check the date, time and Wi-Fi sign-in."
    else
        text = "The connection to Google was lost."
    end
    return text, "exit code " .. tostring(exit_code) .. " " .. stderr_text
end

-- Google's own words for a key it refuses speak of access tokens and login cookies.
local REFUSED_KEY = "Google refused this Gemini API key. A new key can take a minute to work. "
    .. "If it still fails, enter the whole key again under Settings \226\134\146 Gemini API Key, or make another in Google AI Studio."

-- A failed request: Google's own message when it gave one (google = true), with
-- where to put it right, else a short one of ours. detail goes to the log.
local function api_error(body, code, key)
    local said, status = google_says(decode_json(body), key)
    local out = { ok = false, http_status = code, google = said ~= nil or nil }
    if said then
        out.detail = "HTTP " .. tostring(code) .. " " .. tostring(status or "") .. ": " .. said
        if code == 401 then
            said = said .. "\n\n" .. REFUSED_KEY
        elseif code == 403 or (code == 400 and said:lower():find("api key", 1, true)) then
            said = said .. "\n\nThe key is under Settings \226\134\146 Gemini API Key."
        elseif code == 404 then
            said = said .. "\n\nLook for a newer version of Whereabouts."
        end
        out.error = said
        return out
    end
    out.detail = "HTTP " .. tostring(code) .. ", no message, " .. #(body or "") .. " bytes"
    if code == 429 then
        out.error = "This key has reached Google's limit for now. Wait a few minutes, or until tomorrow if it is the daily limit."
    elseif code == 401 then
        out.error = REFUSED_KEY
    elseif code == 403 then
        out.error = "Google did not accept this Gemini API key (HTTP " .. code .. ")."
    elseif code == 404 then
        out.error = "Google does not know this Gemini model (HTTP 404). Look for a newer version of Whereabouts."
    elseif code and code >= 500 and code <= 599 then
        out.error = "Google's service has a problem (HTTP " .. code .. "). Try again later."
    else
        out.error = "Google refused the request (HTTP " .. tostring(code or "unknown") .. ")."
    end
    return out
end

-- Visible text of a GenerateContent reply: skips thought parts, keeps part order.
local function extract_text(response)
    local pieces, finish_reason, finish_message = {}, nil, nil
    if type(response.candidates) == "table" then
        for _, candidate in ipairs(response.candidates) do
            if type(candidate) == "table" then
                finish_reason = candidate.finishReason or finish_reason
                finish_message = candidate.finishMessage or finish_message
                local content = candidate.content
                if type(content) == "table" and type(content.parts) == "table" then
                    for _, part in ipairs(content.parts) do
                        if type(part) == "table" and part.thought ~= true
                                and type(part.text) == "string" and part.text ~= "" then
                            pieces[#pieces + 1] = part.text
                        end
                    end
                end
            end
            if #pieces > 0 then break end
        end
    end
    return trim(table.concat(pieces)), finish_reason, finish_message
end

local REFUSALS = { SAFETY = true, PROHIBITED_CONTENT = true, BLOCKLIST = true, RECITATION = true, SPII = true }

local function text_result(response)
    local text, finish_reason, finish_message = extract_text(response)
    if text == "" then
        local block = type(response.promptFeedback) == "table" and response.promptFeedback.blockReason
        local reason = block or finish_reason
        if reason and reason ~= "STOP" and reason ~= "MAX_TOKENS" then
            -- refused: the same text would be refused again.
            local said = google_says({ error = { message = finish_message } })
            if said then return { ok = false, refused = true, google = true, detail = tostring(reason), error = said } end
            return { ok = false, refused = true, detail = tostring(reason), error = "Gemini refused to read this part of the book." }
        end
        return { ok = false, detail = tostring(reason), error = "Gemini's answer was empty." }
    end
    -- refused: it stopped half way for what the text says, and would do so again.
    return { ok = true, text = text, partial = (finish_reason ~= nil and finish_reason ~= "STOP"),
        refused = REFUSALS[finish_reason or ""] }
end

-- The same for a key check, which has no text to report on.
local function check_result(code, body, exit_code, stderr_text, key)
    local data = decode_json(body)
    if code == 200 and data then return { ok = true } end
    if not code then
        local text, detail = connection_error(exit_code, stderr_text, false)
        return { ok = false, error = text, detail = detail }
    end
    local out = api_error(body, code, key)
    if out.google then return out end
    if code == 200 then
        out.error = UNREADABLE .. " Check whether the Wi-Fi asks you to sign in." .. NO_TEXT_SENT
    elseif code == 400 or code == 403 then
        out.error = "Google didn't accept the API key. Enter it again in Settings \226\134\146 Gemini API Key."
    end
    return out
end

-- Turns what came back into the poll result. code: the HTTP status, or nil.
local function read_result(job, code, body, exit_code, stderr_text)

    if job.check then return check_result(code, body, exit_code, stderr_text, job.key) end
    if not code then
        -- The connection ended before an HTTP status. A readable body is kept as partial.
        local parsed = decode_json(body)
        if parsed then
            local res = text_result(parsed)
            if res.ok then
                res.partial = true
                return res
            end
        end
        local text, detail = connection_error(exit_code, stderr_text, true)
        return { ok = false, error = text, detail = detail }
    end
    if code ~= 200 then
        return api_error(body, code, job.key)
    end
    local response = decode_json(body)
    if not response or response.error then
        local out = api_error(body, 200, job.key)
        if not out.google then out.error = UNREADABLE end
        return out
    end
    return text_result(response)
end

-- Removes job folders left by an earlier run (KOReader quit mid-request), so no
-- key-bearing config outlives its request. Touches only job-<time>-<n> folders.
local function list_dir(base)
    local names = {}
    local ok, pipe = pcall(io.popen, "ls -1 " .. shell_quote(base) .. " 2>/dev/null", "r")
    if not ok or not pipe then return names end
    for line in pipe:lines() do names[#names + 1] = line end
    pcall(function() pipe:close() end)
    return names
end

local function sweep_stale(base, list)
    local names = list(base)
    for _, name in ipairs(names) do
        local stamp = name:match("^job%-(%d+)%-%d+$")
        if stamp and os.time() - tonumber(stamp) > 600 then
            local folder = base .. "/" .. name
            for _, f in ipairs({ "cfg", "body", "resp", "resp.status", "err", "pid", "done", "stop" }) do
                pcall(os.remove, folder .. "/" .. f)
            end
            pcall(os.remove, folder)
        end
    end
end

function M.new(opts)
    opts = opts or {}
    local client = {}
    local exec = opts.exec or os.execute

    -- The request body: prompt, with how long the model may think.
    -- image: { mime, data } sent after the prompt (a book's map picture), or nil.
    local function body_of(prompt, thinking, image)
        local parts = { { text = prompt } }
        if image then
            parts[2] = { inline_data = { mime_type = image.mime, data = require("whereabouts/b64").encode(image.data) } }
        end
        return json.encode({ contents = { { role = "user", parts = parts } },
            generationConfig = { responseMimeType = "application/json", maxOutputTokens = M.MAX_OUTPUT,
                thinkingConfig = thinking and { thinkingLevel = thinking } or nil } })
    end

    -- The same request without curl: it is moved on by poll. Nothing goes to disk.
    local function launch_net(api_key, model, prompt, thinking, image)
        local seconds = not prompt and CHECK_SECONDS or thinking and THINKING_SECONDS or SECONDS
        local url = "https://generativelanguage.googleapis.com/v1beta/models/" .. tostring(model)
        local headers = { { "Accept", "application/json" }, { "x-goog-api-key", api_key } }
        local body
        if prompt then
            url = url .. ":generateContent"
            headers[#headers + 1] = { "Content-Type", "application/json" }
            body = body_of(prompt, thinking, image)
        end
        local ok, req = pcall(opts.request or net.request, { url = url, method = prompt and "POST" or "GET",
            headers = headers, body = body, seconds = seconds, connect_seconds = 20 })
        if not ok then return nil, "Could not start the Gemini request. Nothing was sent. " .. tostring(req) end
        logger.dbg("Whereabouts: Gemini request started without curl")
        return { net = req, key = api_key, check = prompt == nil, seconds = seconds, poll_seconds = M.NET_POLL }
    end

    -- Sends prompt, or with none only asks whether the key and the model work.
    local function launch(api_key, model, prompt, thinking, image)
        if type(api_key) ~= "string" or trim(api_key) == "" then return nil, MISSING_KEY end
        local curl = opts.curl
        if curl == nil then curl = find_curl() end
        if not curl then return launch_net(api_key, model, prompt, thinking, image) end

        local base = opts.dir or default_dir()
        sweep_stale(base, opts.list_dir or list_dir)
        job_counter = job_counter + 1
        local folder = string.format("%s/job-%d-%d", base, os.time(), job_counter)
        -- Made directly, not through exec: exec is only for the curl and kill commands.
        -- (Without curl, nothing is written: see launch_net.)
        os.execute("mkdir -p " .. shell_quote(base) .. " && mkdir -m 700 " .. shell_quote(folder))

        local job = { folder = folder, key = api_key, check = prompt == nil, -- key: to take it out of messages
            seconds = not prompt and CHECK_SECONDS or thinking and THINKING_SECONDS or SECONDS }
        for _, name in ipairs({ "cfg", "body", "resp", "status", "err", "pid", "done", "stop" }) do
            job[name] = folder .. "/" .. name
        end
        job.status = job.resp .. ".status"

        local url = "https://generativelanguage.googleapis.com/v1beta/models/" .. tostring(model)
        local config = {
            "silent",
            "show-error",
            "header = " .. curl_config_quote("Accept: application/json"),
            "header = " .. curl_config_quote("x-goog-api-key: " .. api_key),
        }
        local ok, werr = true, nil
        if prompt then
            url = url .. ":generateContent"
            config[#config + 1] = 'request = "POST"'
            config[#config + 1] = "header = " .. curl_config_quote("Content-Type: application/json")
            config[#config + 1] = "header = " .. curl_config_quote("Expect:")
            config[#config + 1] = "data-binary = " .. curl_config_quote("@" .. job.body)
            ok, werr = write_file(job.body, body_of(prompt, thinking, image))
        end
        config[#config + 1] = "url = " .. curl_config_quote(url)
        config[#config + 1] = ""
        if ok then ok, werr = write_file(job.cfg, table.concat(config, "\n")) end
        if not ok then
            clean_up(job)
            return nil, "Could not prepare the Gemini request. Nothing was sent. " .. tostring(werr)
        end

        -- One request in the background. Its pid is saved so cancel can kill it,
        -- and the exit code is written last so poll knows it has finished.
        -- The stop file is for a cancel that comes before the pid is there.
        local stopped = "[ -e " .. shell_quote(job.stop) .. " ]"
        local command = "( umask 077; " .. stopped .. " || { " .. shell_quote(curl)
            .. " --disable --config " .. shell_quote(job.cfg)
            .. " --ipv4 --http1.1 --connect-timeout 20 --max-time " .. job.seconds
            .. " --write-out " .. shell_quote("\\n" .. STATUS_MARKER .. "%{http_code}\\n")
            .. " -o " .. shell_quote(job.resp)
            .. " >" .. shell_quote(job.status) .. " 2>" .. shell_quote(job.err)
            .. " & echo $! > " .. shell_quote(job.pid)
            .. "; " .. stopped .. " && kill $!"
            .. "; wait $!; rc=$?; rm -f " .. shell_quote(job.cfg)
            .. "; echo $rc > " .. shell_quote(job.done) .. "; }"
            .. "; " .. stopped .. " && rm -rf " .. shell_quote(folder)
            .. " ) >/dev/null 2>&1 &"
        local started, exec_err = pcall(exec, command)
        if not started then
            clean_up(job)
            return nil, "Could not start curl on this device. Nothing was sent. " .. tostring(exec_err)
        end
        logger.dbg("Whereabouts: Gemini request started")
        return job
    end

    -- thinking: how long the model may think ("low"), or nil for its own default.
    -- Models before Gemini 3 refuse the setting, so they are not given it.
    -- image: { mime, data } (raw bytes) to send with the prompt, or nil.
    function client:start(api_key, model, prompt, thinking, image)
        local version = tonumber(tostring(model):match("^gemini%-(%d+)"))
        return launch(api_key, model, tostring(prompt), version and version >= 3 and thinking or nil, image)
    end

    -- Asks Google about the model with this key: no book text goes with it.
    -- poll then gives { ok = true } or the error, as for start.
    function client:check(api_key, model)
        return launch(api_key, model, nil)
    end

    -- nil while curl runs; otherwise the result. The job's files are deleted first.
    function client:poll(job)
        if job.result then return job.result end
        if job.net then
            local r = job.net:step(0.1)
            if not r then return nil end
            local code = not r.error and r.status or nil
            -- A reply cut short still has its status, as with curl.
            if r.error and r.status then code = r.status end
            local exit_code = r.error and (NET_CODES[r.error] or 56) or 0
            job.result = read_result(job, code, r.body or "", exit_code, "(no curl) " .. tostring(r.detail or ""))
            return job.result
        end
        local done = read_file(job.done)
        if not done or trim(done) == "" then return nil end
        local status_text = read_file(job.status) or ""
        local code = tonumber(status_text:match(STATUS_MARKER .. "(%d%d%d)"))
        if code == 0 then code = nil end
        local result = read_result(job, code, read_file(job.resp) or "", tonumber(trim(done)),
            trim(read_file(job.err) or ""))
        clean_up(job)
        job.result = result
        return result
    end

    function client:cancel(job)
        if job.net then
            job.net:close()
            job.result = { ok = false, error = "The request was cancelled." }
            return
        end
        -- A finished curl has no process left to kill (its pid may be reused).
        local finished = read_file(job.done) ~= nil
        local function pid_of()
            return trim(read_file(job.pid) or ""):match("^%d+$")
        end
        local pid = pid_of()
        if not finished and not pid then
            -- curl is only just starting. Leave a stop file: the shell looks
            -- for it after saving the pid, so either it sees the file or the
            -- pid is there by now. The shell then removes the folder.
            write_file(job.stop, "1")
            pid = pid_of()
            if not pid then
                pcall(os.remove, job.cfg)
                pcall(os.remove, job.body)
            end
        end
        if not finished and pid then pcall(exec, "kill " .. pid) end
        if finished or pid then clean_up(job) end
        job.result = { ok = false, error = "The request was cancelled." }
    end

    return client
end

return M
