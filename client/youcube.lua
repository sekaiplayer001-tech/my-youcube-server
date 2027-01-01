-- Modified copy of CC-YouCube/client (GPL-3.0, see LICENSE.txt):
-- audio and video are downloaded in parallel, audio is buffered and decoded in small steps.

--[[
_   _ ____ _  _ ____ _  _ ___  ____
 \_/  |  | |  | |    |  | |__] |___
  |   |__| |__| |___ |__| |__] |___

Github Repository: https://github.com/Commandcracker/YouCube
License: GPL-3.0
]]

local _VERSION = "0.0.0-poc.1.1.6"

-- Libraries - OpenLibrarieLoader v1.0.1 --

--TODO: Optional libs:
-- For something like a JSON lib that is only needed for older CC Versions or
-- optional logging.lua support

local function is_lib(libs, lib)
    for i = 1, #libs do
        local value = libs[i]
        if value == lib or value .. ".lua" == lib then
            return true, value
        end
    end
    return false
end

local libs = { "youcubeapi", "numberformatter", "semver", "argparse", "string_pack" }
local lib_paths = { ".", "./lib", "./apis", "./modules", "/", "/lib", "/apis", "/modules" }

-- LevelOS Support
if _G.lOS then
    lib_paths[#lib_paths + 1] = "/Program_Files/YouCube/lib"
end

local function load_lib(lib)
    if require then
        return require(lib:gsub(".lua", ""))
    end
    return dofile(lib)
end

for i_path = 1, #lib_paths do
    local path = lib_paths[i_path]
    if fs.exists(path) then
        local files = fs.list(path)
        for i_file = 1, #files do
            local found, lib = is_lib(libs, files[i_file])
            if found and lib ~= nil and libs[lib] == nil then
                libs[lib] = load_lib(path .. "/" .. files[i_file])
            end
        end
    end
end

for i = 1, #libs do
    local lib = libs[i]
    if libs[lib] == nil then
        error(('Library "%s" not found.'):format(lib))
    end
end

-- args --

local function get_program_name()
    if arg then
        return arg[0]
    end
    return fs.getName(shell.getRunningProgram()):gsub("[\\.].*$", "")
end

-- stylua: ignore start

local parser = libs.argparse {
    help_max_width = ({ term.getSize() })[1],
    name = get_program_name()
}
    :description "Official YouCube client for accessing media from services like YouTube"

parser:argument "URL"
    :args "*"
    :description "URL or search term."

parser:flag "-v" "--verbose"
    :description "Enables verbose output."
    :target "verbose"
    :action "store_true"

parser:option "-V" "--volume"
    :description "Sets the volume of the audio. A value from 0-100"
    :target "volume"

parser:option "-s" "--server"
    :description "The server that YC should use."
    :target "server"
    :args(1)

parser:flag "--nv" "--no-video"
    :description "Disables video."
    :target "no_video"
    :action "store_true"

parser:flag "--na" "--no-audio"
    :description "Disables audio."
    :target "no_audio"
    :action "store_true"

parser:flag "--sh" "--shuffle"
    :description "Shuffles audio before playing"
    :target "shuffle"
    :action "store_true"

parser:flag "-l" "--loop"
    :description "Loops the media."
    :target "loop"
    :action "store_true"

parser:flag "--lp" "--loop-playlist"
    :description "Loops the playlist."
    :target "loop_playlist"
    :action "store_true"

parser:option "--fps"
    :description "Force sanjuuni to use a specified frame rate"
    :target "force_fps"

parser:flag "--setup-speakers"
    :description "Choose which speakers are left and which are right"
    :target "setup_speakers"
    :action "store_true"

parser:flag "--nm" "--no-monitor"
    :description "Plays on the computer screen, even if a monitor is attached"
    :target "no_monitor"
    :action "store_true"

parser:option "--scale"
    :description "Text scale of the monitor (0.5-5): smaller is sharper, but slower"
    :target "scale"

parser:flag "--hq"
    :description "Better colours, but the server needs about 3x the video length to convert"
    :target "hq"
    :action "store_true"

-- stylua: ignore end

local args = parser:parse({ ... })

if args.force_fps then
    args.force_fps = tonumber(args.force_fps)
end

if args.volume then
    args.volume = tonumber(args.volume)
    if args.volume == nil then
        parser:error("Volume must be a number")
    end

    if args.volume > 100 then
        parser:error("Volume cant be over 100")
    end

    if args.volume < 0 then
        parser:error("Volume cant be below 0")
    end
    args.volume = args.volume / 100
end

if #args.URL > 0 then
    args.URL = table.concat(args.URL, " ")
else
    args.URL = nil
end

if args.no_video and args.no_audio then
    parser:error("Nothing will happen, when audio and video is disabled!")
end

-- CraftOS-PC support --

if periphemu then
    periphemu.create("top", "speaker")
    -- Fuck the max websocket message police
    config.set("http_max_websocket_message", 2 ^ 30)
end

local function get_audiodevices()
    local audiodevices = {}

    local speakers = { peripheral.find("speaker") }
    for i = 1, #speakers do
        audiodevices[#audiodevices + 1] = libs.youcubeapi.Speaker.new(speakers[i])
    end

    local tapes = { peripheral.find("tape_drive") }
    for i = 1, #tapes do
        audiodevices[#audiodevices + 1] = libs.youcubeapi.Tape.new(tapes[i])
    end

    if #audiodevices == 0 then
        -- Disable audio when no audiodevice is found
        args.no_audio = true
        return audiodevices
    end

    -- Validate audiodevices
    local last_error
    local valid_audiodevices = {}

    for i = 1, #audiodevices do
        local audiodevice = audiodevices[i]
        local _error = audiodevice:validate()
        if _error == nil then
            valid_audiodevices[#valid_audiodevices + 1] = audiodevice
        else
            last_error = _error
        end
    end

    if #valid_audiodevices == 0 then
        error(last_error)
    end

    return valid_audiodevices
end

-- stereo --

-- Every speaker gets a side: saved by --setup-speakers, else by its name, else they alternate
local function speaker_side(name, index)
    local saved = settings.get("youcube.speakers") or {}
    if saved[name] then
        return saved[name]
    end
    if name == "left" or name == "right" then
        return name
    end
    return index % 2 == 1 and "left" or "right"
end

local function setup_speakers()
    local speakers = { peripheral.find("speaker") }
    if #speakers == 0 then
        error("No speakers found", 0)
    end
    local sides = {}
    for i = 1, #speakers do
        local name = peripheral.getName(speakers[i])
        print(("Speaker %d/%d (%s) is beeping."):format(i, #speakers, name))
        print("L = left, R = right, Space = again")
        while true do
            speakers[i].playNote("pling", 3, 12)
            local _, key = os.pullEvent("key")
            if key == keys.l or key == keys.r then
                sides[name] = key == keys.l and "left" or "right"
                print("-> " .. sides[name])
                break
            end
        end
    end
    settings.set("youcube.speakers", sides)
    settings.save()
    print("Saved.")
end

if args.setup_speakers then
    setup_speakers()
    return
end

-- A big monitor at the smallest text has 13000 characters, far too many to redraw smoothly
local function set_monitor_scale(monitor)
    local scale = tonumber(args.scale) or settings.get("youcube.monitor_scale")
    if scale then
        monitor.setTextScale(scale)
        return
    end
    local max_cells = settings.get("youcube.max_cells") or 5000
    for half = 1, 10 do
        monitor.setTextScale(half / 2)
        local width, height = monitor.getSize()
        if width * height <= max_cells then
            return
        end
    end
end

-- main --

local youcubeapi = libs.youcubeapi.API.new()
youcubeapi.hq = args.hq or settings.get("youcube.hq") or nil
local audiodevices = get_audiodevices()

-- update check --

local function get_versions()
    local url = "https://raw.githubusercontent.com/CC-YouCube/installer/main/versions.json"

    -- Check if the URL is valid
    local ok, err = http.checkURL(url)
    if not ok then
        printError("Invalid Update URL.", '"' .. url .. '" ', err)
        return
    end

    local response, http_err = http.get(url, nil, true)
    if not response then
        printError('Failed to retreat data from update URL. "' .. url .. '" (' .. http_err .. ")")
        return
    end

    local sResponse = response.readAll()
    response.close()

    return textutils.unserialiseJSON(sResponse)
end

local function write_colored(text, color)
    term.setTextColor(color)
    term.write(text)
end

local function new_line()
    local w, h = term.getSize()
    local x, y = term.getCursorPos()
    if y + 1 <= h then
        term.setCursorPos(1, y + 1)
    else
        term.setCursorPos(1, h)
        term.scroll(1)
    end
end

local function write_outdated(current, latest)
    if libs.semver(current) ^ libs.semver(latest) then
        term.setTextColor(colors.yellow)
    else
        term.setTextColor(colors.red)
    end

    term.write(current)
    write_colored(" -> ", colors.lightGray)
    write_colored(latest, colors.lime)
    term.setTextColor(colors.white)
    new_line()
end

local function can_update(name, current, latest)
    if libs.semver(current) < libs.semver(latest) then
        term.write(name .. " ")
        write_outdated(current, latest)
    end
end

local function update_checker()
    local versions = get_versions()
    if versions == nil then
        return
    end

    can_update("youcube", _VERSION, versions.client.version)
    can_update("youcubeapi", libs.youcubeapi._VERSION, versions.client.libraries.youcubeapi.version)
    can_update("numberformatter", libs.numberformatter._VERSION, versions.client.libraries.numberformatter.version)
    can_update("semver", tostring(libs.semver._VERSION), versions.client.libraries.semver.version)
    can_update("argparse", libs.argparse.version, versions.client.libraries.argparse.version)

    local handshake = youcubeapi:handshake()

    if libs.semver(handshake.server.version) < libs.semver(versions.server.version) then
        print("Tell the server owner to update their server!")
        write_outdated(handshake.server.version, versions.server.version)
    end

    if not libs.semver(libs.youcubeapi._API_VERSION) ^ libs.semver(handshake.api.version) then
        print("Client is not compatible with server")
        write_colored(libs.youcubeapi._API_VERSION, colors.red)
        write_colored(" ^ ", colors.lightGray)
        write_colored(handshake.api.version, colors.red)
        term.setTextColor(colors.white)
        new_line()
    end

    if libs.semver(libs.youcubeapi._API_VERSION) < libs.semver(versions.api.version) then
        print("Your client is using an outdated API version")
        write_outdated(libs.youcubeapi._API_VERSION, versions.api.version)
    end

    if libs.semver(handshake.api.version) < libs.semver(versions.api.version) then
        print("The server is using an outdated API version")
        write_outdated(libs.youcubeapi._API_VERSION, versions.api.version)
    end
end

local function stop_audio()
    for i = 1, #audiodevices do
        audiodevices[i]:stop()
    end
end

local function play_audio(buffer, title, stereo)
    local make_decoder = require and require("cc.audio.dfpwm").make_decoder
    -- the decoder has a memory, so every channel needs its own
    local decoders = { make_decoder(), make_decoder() }
    local sides, speaker_count = {}, 0
    for i = 1, #audiodevices do
        local speaker = audiodevices[i].speaker
        if speaker then
            speaker_count = speaker_count + 1
            local side = speaker_side(peripheral.getName(speaker), speaker_count)
            sides[i] = side == "right" and 2 or 1
        end
    end
    for i = 1, #audiodevices do
        local audiodevice = audiodevices[i]
        audiodevice:reset()
        audiodevice:setLabel(title)
        audiodevice:setVolume(args.volume)
    end

    while true do
        local chunk = buffer:next()

        if chunk[1] == "" then
            local play_functions = {}
            for i = 1, #audiodevices do
                local audiodevice = audiodevices[i]
                play_functions[#play_functions + 1] = function()
                    audiodevice:play()
                end
            end

            parallel.waitForAll(table.unpack(play_functions))
            for i = 1, #audiodevices do
                audiodevices[i]:finish()
            end
            -- let the speakers play out what they still hold
            sleep(libs.youcubeapi.audio_remaining())
            return
        end

        local pcm = {}
        local write_functions = {}
        for i = 1, #audiodevices do
            local audiodevice = audiodevices[i]
            local channel = stereo and sides[i] or 1
            local data = chunk[channel]
            if sides[i] then
                pcm[channel] = pcm[channel] or decoders[channel](data)
                data = pcm[channel]
            elseif stereo then
                data = chunk[1]
            end
            write_functions[#write_functions + 1] = function()
                audiodevice:write(data)
            end
        end
        parallel.waitForAll(table.unpack(write_functions))
    end
end

-- #region playback controll vars
local back_buffer = {}
local max_back = settings.get("youcube.max_back") or 32
local queue = {}
local restart = false
-- #endregion

local loop = args.loop == true

-- keys
local skip_key = settings.get("youcube.keys.skip") or keys.d
local restart_key = settings.get("youcube.keys.restart") or keys.r
local back_key = settings.get("youcube.keys.back") or keys.a
local pause_key = settings.get("youcube.keys.pause") or keys.space
local loop_key = settings.get("youcube.keys.loop") or keys.l
local rewind_key = settings.get("youcube.keys.rewind") or keys.left
local forward_key = settings.get("youcube.keys.forward") or keys.right
local seek_step = settings.get("youcube.seek_step") or 10

-- 6000 bytes of DFPWM are one second, the server sends 4096 at once
local CHUNK_SECONDS = 4096 / 6000

local function format_time(seconds)
    seconds = math.floor(seconds)
    if seconds >= 3600 then
        return ("%d:%02d:%02d"):format(math.floor(seconds / 3600), math.floor(seconds / 60) % 60, seconds % 60)
    end
    return ("%d:%02d"):format(math.floor(seconds / 60), seconds % 60)
end

-- Every video frame brings its own palette: take its darkest and brightest colour
local function bar_colors()
    local dark, light, min, max = colors.black, colors.white, math.huge, -1
    for i = 0, 15 do
        local r, g, b = term.getPaletteColour(2 ^ i)
        local brightness = r * 3 + g * 6 + b
        if brightness < min then
            dark, min = 2 ^ i, brightness
        end
        if brightness > max then
            light, max = 2 ^ i, brightness
        end
    end
    return dark, light
end

local monitor_name -- set while the player is shown on a monitor

--- Screens with enough room get a progress line and a line of buttons
local function panel_height()
    local width, height = term.getSize()
    return (width >= 14 and height >= 9) and 2 or 1
end

local function paint(x, y, text, fg, bg)
    term.setCursorPos(x, y)
    term.setTextColor(fg)
    term.setBackgroundColor(bg)
    term.write(text)
end

--- Draws the controls and remembers where they are, for clicks and touches
local function draw_panel(state, y)
    local width = term.getSize()
    local dark, light = bar_colors()
    local old_x, old_y = term.getCursorPos()
    local rows = state.rows

    local time = format_time(state.position)
    local total = state.duration and format_time(state.duration) or ""
    local from = #time + 3
    local size = math.max(0, width - from - #total - 1)
    local done = 0
    if state.duration and state.duration > 0 then
        done = math.floor(size * math.min(state.position / state.duration, 1))
    end

    -- every write costs frame time: only draw when something looks different
    local look = table.concat({ time, done, dark, light, width, y, tostring(state.paused), tostring(loop) }, " ")
    if look == state.look then
        return
    end
    state.look = look

    paint(1, y, (" "):rep(width), light, dark)
    paint(2, y, time, light, dark)
    paint(from, y, (" "):rep(done), dark, light)
    paint(from + done, y, ("-"):rep(size - done), light, dark)
    paint(width - #total, y, total, light, dark)
    state.progress = { y = y, from = from, size = size }

    -- { long label, short label, action, seek offset }
    local buttons = {
        { "-" .. seek_step .. "s", "<<", "seek", -seek_step },
        { state.paused and "PLAY " or "PAUSE", state.paused and ">" or "||", "pause" },
        { "+" .. seek_step .. "s", ">>", "seek", seek_step },
        { loop and "LOOP ON" or "LOOP OFF", loop and "L+" or "L-", "loop" },
    }
    if state.has_next then
        buttons[#buttons + 1] = { "NEXT", "N", "skip" }
    end
    if rows == 1 then
        -- only one line: pause and loop sit at the ends of the progress line
        buttons = { buttons[2], buttons[4] }
    end

    local label, padding, length = 1, 1, -1
    for i = 1, #buttons do
        length = length + #buttons[i][1] + 3
    end
    if length > width or rows == 1 then
        label, padding, length = 2, 0, -1
        for i = 1, #buttons do
            length = length + #buttons[i][2] + 1
        end
    end

    local button_y = y + rows - 1
    if rows == 2 then
        paint(1, button_y, (" "):rep(width), light, dark)
    end
    local x = math.max(1, math.floor((width - length) / 2) + 1)
    state.buttons = {}
    for i = 1, #buttons do
        local text = (" "):rep(padding) .. buttons[i][label] .. (" "):rep(padding)
        local at = x
        if rows == 1 then
            at = i == 1 and 1 or width - #text + 1
        end
        paint(at, button_y, text, dark, light)
        state.buttons[i] = { from = at, to = at + #text - 1, y = button_y, action = buttons[i][3], offset = buttons[i][4] }
        x = x + #text + 1
    end
    if rows == 1 then
        -- the progress line has to fit between the two buttons
        local left, right = state.buttons[1], state.buttons[2]
        local text = " " .. time .. (total ~= "" and "/" .. total or "") .. " "
        local bar_from = left.to + #text + 1
        local bar_size = math.max(0, right.from - bar_from - 1)
        local filled = 0
        if state.duration and state.duration > 0 then
            filled = math.floor(bar_size * math.min(state.position / state.duration, 1))
        end
        paint(left.to + 1, y, (" "):rep(right.from - left.to - 1), light, dark)
        paint(left.to + 1, y, text:sub(1, right.from - left.to - 1), light, dark)
        paint(bar_from, y, (" "):rep(filled), dark, light)
        paint(bar_from + filled, y, ("-"):rep(bar_size - filled), light, dark)
        state.progress = { y = y, from = bar_from, size = bar_size }
    end

    term.setBackgroundColor(colors.black)
    term.setTextColor(colors.white)
    term.setCursorPos(old_x, old_y)
end

--- What a click or a touch at x, y means
local function press(state, x, y)
    for _, button in ipairs(state.buttons or {}) do
        if y == button.y and x >= button.from and x <= button.to then
            if button.action == "seek" then
                return "seek", state.position + button.offset
            end
            return button.action
        end
    end
    local bar = state.progress
    if bar and state.duration and y == bar.y and x >= bar.from and x < bar.from + bar.size then
        return "seek", (x - bar.from) / bar.size * state.duration
    end
end

--- Waits for a key, a click or a touch that changes the playback
-- @treturn string action
-- @treturn number|nil new position for "seek"
local function read_control(state)
    while true do
        local event, a, b, c = os.pullEvent()
        if event == "key" and not b then
            if a == skip_key then
                return "skip"
            elseif a == restart_key then
                return "seek", 0
            elseif a == pause_key then
                return "pause"
            elseif a == loop_key then
                return "loop"
            elseif a == rewind_key then
                return "seek", state.position - seek_step
            elseif a == forward_key then
                return "seek", state.position + seek_step
            end
        elseif (event == "monitor_touch" and a == monitor_name) or (event == "mouse_click" and not monitor_name) then
            local action, target = press(state, b, c)
            if action then
                return action, target
            end
        elseif event == "term_resize" or event == "monitor_resize" then
            return "resize"
        end
    end
end

local function play(url)
    restart = false
    print("Requesting media ...")

    local width, height = term.getSize()
    local rows = panel_height()
    if not args.no_video then
        height = height - rows -- the last lines are for the controls
        youcubeapi:request_media(url, width, height)
    else
        youcubeapi:request_media(url)
    end

    local data
    local x, y = term.getCursorPos()

    repeat
        data = youcubeapi:receive()
        if data.action == "status" then
            os.queueEvent("youcube:status", data)
            term.setCursorPos(x, y)
            term.clearLine()
            term.write("Status: ")
            write_colored(data.message, colors.green)
            term.setTextColor(colors.white)
        else
            new_line()
        end
    until data.action == "media" or data.action == "error"

    if data.action == "error" then
        error(data.message)
    end

    term.write("Playing: ")
    term.setTextColor(colors.lime)
    print(data.title)
    term.setTextColor(colors.white)

    if data.like_count then
        print("Likes: " .. libs.numberformatter.compact(data.like_count))
    end

    if data.view_count then
        print("Views: " .. libs.numberformatter.compact(data.view_count))
    end

    print("Space pause, arrows seek, L loop")
    if not data.seekable then
        printError("Old server: pause and seek are off")
    end

    local speaker_count = 0
    for i = 1, #audiodevices do
        if audiodevices[i].speaker then
            speaker_count = speaker_count + 1
        end
    end
    local stereo = data.stereo == true and speaker_count > 1 and not args.no_audio

    local string_unpack
    if not string.unpack then
        string_unpack = libs.string_pack.unpack
    end

    local has_video, fps = not args.no_video, nil
    if has_video then
        -- wait, that the user can see the video info
        sleep(2)
        local header = youcubeapi:get_vid(0, data.video_id or data.id, width, height).lines
        if header[1] ~= "32Vid 1.1" then
            error("Unsupported file")
        end
        fps = args.force_fps or tonumber(header[2])
        term.clear()
        if header[4] == nil or header[4] == "" then -- a still picture
            libs.youcubeapi.draw_frame(header[3], string_unpack or string.unpack)
            has_video, fps = false, nil
        end
    end

    local bar_y = not args.no_video and height + 1 or nil
    if not bar_y then
        for _ = 1, rows do
            new_line()
        end
        bar_y = select(2, term.getCursorPos()) - rows + 1
    end

    local state = {
        position = 0,
        paused = false,
        rows = rows,
        has_next = data.playlist_videos ~= nil or #queue > 0,
        duration = tonumber(data.duration),
    }

    -- Plays from state.position until the end, audio and video are requested side by side
    local function play_segment()
        local chunkindex = math.floor(state.position / CHUNK_SECONDS)
        local from = state.position
        if not args.no_audio then
            from = chunkindex * CHUNK_SECONDS -- sound can only start at a chunk
        end

        local audio_buffer, video_buffer
        local fillers, players = {}, {}

        local function fill(buffer)
            return function()
                while true do
                    if buffer:fill() then
                        os.queueEvent("youcube:fill_buffers") -- wake up the player
                    else
                        sleep(0.05)
                    end
                end
            end
        end

        if not args.no_audio then
            -- 8 chunks are about 5 s, so a slow request does not cut the sound
            audio_buffer = libs.youcubeapi.Buffer.new(
                libs.youcubeapi.AudioFiller.new(youcubeapi, data.id, chunkindex, stereo),
                8
            )
            fillers[#fillers + 1] = fill(audio_buffer)
            players[#players + 1] = function()
                os.queueEvent("youcube:audio_playing", data)
                play_audio(audio_buffer, data.title, stereo)
                os.queueEvent("youcube:audio_eof", data)
            end
        end

        local started = os.epoch("utc")
        local function update_position()
            local elapsed
            if args.no_audio then
                elapsed = (os.epoch("utc") - started) / 1000
            else
                elapsed = libs.youcubeapi.audio_position() or 0
            end
            state.position = from + elapsed
            if state.duration then
                state.position = math.min(state.position, state.duration)
            end
        end

        state.update_position = update_position

        if has_video then
            local frame = data.seekable and math.floor(from * fps + 0.5) or nil
            video_buffer = libs.youcubeapi.Buffer.new(
                libs.youcubeapi.VideoFiller.new(youcubeapi, data.video_id or data.id, width, height, frame),
                60
            )
            fillers[#fillers + 1] = fill(video_buffer)
            players[#players + 1] = function()
                os.queueEvent("youcube:vid_playing", data)
                if not data.seekable then -- the file starts with two header lines
                    video_buffer:next()
                    video_buffer:next()
                end
                libs.youcubeapi.play_vid(video_buffer, fps, string_unpack, function()
                    update_position()
                    draw_panel(state, bar_y)
                end)
                os.queueEvent("youcube:vid_eof", data)
            end
        end

        parallel.waitForAny(
            function()
                if #fillers == 0 then
                    while true do
                        os.pullEvent()
                    end
                end
                parallel.waitForAll(table.unpack(fillers))
            end,
            function()
                os.queueEvent("youcube:playing")
                parallel.waitForAll(table.unpack(players))
            end,
            function()
                while true do
                    sleep(0.5)
                    update_position()
                    draw_panel(state, bar_y)
                end
            end
        )
    end

    while true do
        local action, target
        draw_panel(state, bar_y)
        parallel.waitForAny(function()
            if state.paused then
                while true do
                    os.pullEvent("youcube:never")
                end
            end
            play_segment()
            action = "end"
        end, function()
            repeat
                action, target = read_control(state)
                -- these do not interrupt the playback
                if action == "loop" then
                    loop = not loop
                    draw_panel(state, bar_y)
                end
                if action == "resize" then
                    state.look = nil
                    draw_panel(state, bar_y)
                end
            until action ~= "loop" and action ~= "resize" and (data.seekable or action == "skip")
        end)

        if action == "end" then
            if not loop then
                break
            end
            state.position = 0
        else
            if not state.paused then
                state.update_position()
            end
            stop_audio()
            if action == "skip" then
                back_buffer[#back_buffer + 1] = url --finished playing, push the value to the back buffer
                if #back_buffer > max_back then
                    table.remove(back_buffer, 1)
                end
                break
            elseif action == "pause" then
                state.paused = not state.paused
            elseif action == "seek" then
                if state.duration then
                    target = math.min(target, state.duration - 1)
                end
                state.position = math.max(0, target)
            end
        end
    end

    if not args.no_video then
        libs.youcubeapi.reset_term()
    end

    if data.playlist_videos then
        return data.playlist_videos
    end
end

local function shuffle_playlist(playlist)
    local shuffled = {}
    for i = 1, #queue do
        local pos = math.random(1, #shuffled + 1)
        shuffled[pos] = queue[i]
    end
    return shuffled
end

local function play_playlist(playlist)
    queue = playlist
    if args.shuffle then
        queue = shuffle_playlist(queue)
    end
    while #queue ~= 0 do
        local pl = table.remove(queue)

        local function handle_back_hotkey()
            while true do
                local _, key = os.pullEvent("key")
                if key == back_key then
                    queue[#queue + 1] = pl --add the current song to upcoming
                    local prev = table.remove(back_buffer)
                    if prev then --nil/false check
                        queue[#queue + 1] = prev --add previous song to upcoming
                    end
                    stop_audio()
                    if not args.no_video then
                        libs.youcubeapi.reset_term()
                    end
                    break
                end
            end
        end

        parallel.waitForAny(handle_back_hotkey, function()
            play(pl) --play the url
        end)
    end
end

local function main()
    youcubeapi:detect_bestest_server(args.server, args.verbose)
    pcall(update_checker)

    if not args.URL then
        print("Enter Url or Search Term:")
        term.setTextColor(colors.lightGray)
        args.URL = read()
        term.setTextColor(colors.white)
    end

    local function run()
        local playlist_videos = play(args.URL)

        if playlist_videos then
            if args.loop_playlist == true then
                while true do
                    if playlist_videos then
                        play_playlist(playlist_videos)
                    end
                end
            end
            play_playlist(playlist_videos)
        end

        while restart do
            play(args.URL)
        end
    end

    local monitor = not args.no_monitor and peripheral.find("monitor")
    if not monitor then
        run()
    else
        set_monitor_scale(monitor)
        monitor.setBackgroundColor(colors.black)
        monitor.clear()
        monitor.setCursorPos(1, 1)
        monitor_name = peripheral.getName(monitor)
        print("Playing on the monitor, touch its buttons.")
        print("Keys here: space, arrows, L, R")

        local computer = term.redirect(monitor)
        local ok, err = pcall(run)
        if not ok then
            libs.youcubeapi.reset_term()
        end
        term.redirect(computer)
        if not ok then
            error(err, 0)
        end
    end

    youcubeapi.websocket.close()

    os.queueEvent("youcube:playback_ended")
end

main()
