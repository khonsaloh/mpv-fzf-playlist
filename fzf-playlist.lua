-- fzf-playlist.lua
-- Universal, zero-bug fzf-style playlist manager for mpv (Desktop, Termux & mpv-android)
-- Architecture: pure forced keybindings + script messages (no mp.input dependency),
-- O(1) pre-baked ASS rendering, atomic memory:// M3U loading, async yt-dlp resolution.

local mp = require("mp")
local utils = require("mp.utils")
local options = require("mp.options")

local cfg = {
    key_toggle = "SHIFT+ENTER",
    showamount = 16,
    font_size = 20,
    padding_x = 25,
    padding_y = 35,
    curtain_opacity = 0.50,
    color_normal = "DDDDDD",
    color_hover = "55FF55",
    color_playing = "55AAFF",
    color_playing_hover = "FFFF55",
    color_header = "AAAAAA",
    resolve_url_titles = true,
    ytdl_path = "yt-dlp",
    max_concurrent_resolves = 3,
    max_cache_entries = 500,
    loadfiles_on_start = false,
    playlist_savepath = "",
    extensions = "jpg,jpeg,png,webp,gif,mp3,flac,ogg,opus,m4a,wav,mkv,mp4,webm,avi,mov,flv,wmv,ts,m4v",
}

options.read_options(cfg, "fzf_playlist")

local is_windows = package.config:sub(1, 1) == "\\"

local ext_set = {}
for ext in cfg.extensions:gmatch("[^,%s]+") do
    ext_set[ext:lower()] = true
end

local overlay = mp.create_osd_overlay("ass-events")
local is_open = false
-- mode: "browse" | "save_m3u" | "load_m3u"
local ui_mode = "browse"
local items = {}
local filtered = {}
local m3u_files = {}
local cursor = 1
local query = ""

local url_title_cache = {}
local url_cache_count = 0
local active_resolves = 0
local resolving_queue = {}

local function ass_escape(s)
    return (s:gsub("\\", "\\\\"):gsub("{", "\\{"):gsub("}", "\\}"))
end

local function is_url(path)
    return path:match("^%a[%a%d+.-]*://") ~= nil
end

-- Natural alphanumeric comparison (Cap 2 < Cap 10)
local function alphanum_less(a, b)
    local function pad(s)
        return s:lower():gsub("%d+", function(d)
            return string.format("%012d", tonumber(d) or 0)
        end)
    end
    return pad(a) < pad(b)
end

local function cache_put_title(u, title)
    if not url_title_cache[u] then
        if url_cache_count >= cfg.max_cache_entries then
            url_title_cache = {}
            url_cache_count = 0
        end
        url_cache_count = url_cache_count + 1
    end
    url_title_cache[u] = title
end

local function clean_label(path, title)
    if is_url(path) then
        if url_title_cache[path] then
            return url_title_cache[path]
        end
        if title and title ~= "" and title ~= path then
            return title
        end
        return path
    end
    local _, fname = utils.split_path(path)
    return (fname and fname ~= "") and fname or path
end

local function bake_item(idx, path, title)
    local label = clean_label(path, title)
    local esc = ass_escape(label)
    local num = string.format("%02d. ", idx)
    return {
        index = idx - 1,
        path = path,
        title = title,
        label = label,
        lower = label:lower(),
        s_norm = string.format("{\\c&H%s&}  %s%s", cfg.color_normal, num, esc),
        s_hov  = string.format("{\\c&H%s&\\b1}> %s%s{\\b0}", cfg.color_hover, num, esc),
        s_play = string.format("{\\c&H%s&}* %s%s", cfg.color_playing, num, esc),
        s_phov = string.format("{\\c&H%s&\\b1}# %s%s{\\b0}", cfg.color_playing_hover, num, esc),
    }
end

local function fuzzy_match(str, q)
    if q == "" then return true end
    for word in q:gmatch("%S+") do
        if not str:find(word, 1, true) then
            local wi = 1
            local wlen = #word
            for i = 1, #str do
                if str:byte(i) == word:byte(wi) then
                    wi = wi + 1
                    if wi > wlen then break end
                end
            end
            if wi <= wlen then return false end
        end
    end
    return true
end

local render

local function apply_filter()
    local q = query:lower()
    if ui_mode == "save_m3u" then
        if is_open then render() end
        return
    end
    local source = (ui_mode == "load_m3u") and m3u_files or items
    filtered = {}
    for i = 1, #source do
        if fuzzy_match(source[i].lower, q) then
            filtered[#filtered + 1] = source[i]
        end
    end
    if cursor > #filtered then
        cursor = math.max(1, #filtered)
    end
    if is_open then
        render()
    end
end

local function rebuild_cache()
    local pl = mp.get_property_native("playlist") or {}
    items = {}
    for i = 1, #pl do
        local e = pl[i]
        items[i] = bake_item(i, e.filename or "", e.title)
    end
    apply_filter()
end

local function pump_resolve_queue()
    if not cfg.resolve_url_titles then return end
    while active_resolves < cfg.max_concurrent_resolves and #resolving_queue > 0 do
        local target_url = table.remove(resolving_queue, 1)
        if not url_title_cache[target_url] then
            active_resolves = active_resolves + 1
            mp.command_native_async({
                name = "subprocess",
                args = { cfg.ytdl_path, "--no-playlist", "--get-title", "--no-warnings", target_url },
                capture_stdout = true,
                playback_only = false,
            }, function(ok, res)
                active_resolves = active_resolves - 1
                if ok and res and res.status == 0 and res.stdout then
                    local t = res.stdout:gsub("[\r\n]+$", "")
                    if t ~= "" then
                        cache_put_title(target_url, t)
                        if is_open and ui_mode == "browse" then
                            rebuild_cache()
                        end
                    end
                end
                pump_resolve_queue()
            end)
        end
    end
end

local function queue_url_resolves()
    if not cfg.resolve_url_titles then return end
    local seen = {}
    for i = 1, #items do
        local p = items[i].path
        if is_url(p) and not url_title_cache[p] and not seen[p] then
            seen[p] = true
            resolving_queue[#resolving_queue + 1] = p
        end
    end
    pump_resolve_queue()
end

local function get_playlists_dir()
    if cfg.playlist_savepath and cfg.playlist_savepath ~= "" then
        if cfg.playlist_savepath:sub(1, 1) == "~" then
            local home = os.getenv("HOME") or os.getenv("USERPROFILE") or ""
            return home .. cfg.playlist_savepath:sub(2)
        end
        return cfg.playlist_savepath
    end
    local cfg_dir = mp.command_native({"expand-path", "~~home/"})
    return utils.join_path(cfg_dir, "playlists")
end

local function ensure_dir(dir)
    if utils.readdir(dir) ~= nil then return true end
    local args = is_windows and { "cmd", "/c", "mkdir", dir } or { "mkdir", "-p", dir }
    local res = mp.command_native({ name = "subprocess", args = args, capture_stdout = true })
    return res and res.status == 0
end

local function save_m3u_file(name)
    local clean_name = name:gsub("[/\\:%*%?\"<>|]", "_")
    if clean_name == "" then
        clean_name = os.date("%Y-%m-%d_%H-%M-%S")
    end
    if not clean_name:lower():match("%.m3u8?$") then
        clean_name = clean_name .. ".m3u"
    end
    local dir = get_playlists_dir()
    if not ensure_dir(dir) then
        mp.osd_message("Failed to create playlists folder")
        return
    end
    local fullpath = utils.join_path(dir, clean_name)
    local f, err = io.open(fullpath, "w")
    if not f then
        mp.osd_message("Error saving playlist: " .. (err or "unknown"))
        return
    end
    f:write("#EXTM3U\n")
    local pwd = mp.get_property("working-directory", ".")
    local pl = mp.get_property_native("playlist") or {}
    for _, entry in ipairs(pl) do
        local p = entry.filename or ""
        local title = url_title_cache[p] or entry.title
        if title and title ~= "" and title ~= p then
            f:write("#EXTINF:-1," .. title:gsub("[\r\n]", " ") .. "\n")
        end
        if not is_url(p) and not p:match("^/") and not p:match("^%a:") then
            p = utils.join_path(pwd, p)
        end
        f:write(p .. "\n")
    end
    f:close()
    mp.osd_message("Saved: " .. clean_name)
end

local function enter_load_m3u_mode()
    local dir = get_playlists_dir()
    local files = utils.readdir(dir, "files") or {}
    m3u_files = {}
    for _, fn in ipairs(files) do
        if fn:lower():match("%.m3u8?$") then
            local full = utils.join_path(dir, fn)
            local esc = ass_escape(fn)
            m3u_files[#m3u_files + 1] = {
                path = full,
                label = fn,
                lower = fn:lower(),
                s_norm = string.format("{\\c&H%s&}  %s", cfg.color_normal, esc),
                s_hov  = string.format("{\\c&H%s&\\b1}> %s{\\b0}", cfg.color_hover, esc),
            }
        end
    end
    table.sort(m3u_files, function(a, b) return alphanum_less(a.label, b.label) end)
    ui_mode = "load_m3u"
    query = ""
    cursor = 1
    apply_filter()
end

render = function()
    if not is_open then return end
    local playing_pos = mp.get_property_number("playlist-pos", -1)
    local out = {}

    if cfg.curtain_opacity > 0 then
        local alpha = string.format("%02X", math.floor((1 - math.min(1, cfg.curtain_opacity)) * 255))
        -- 2000x2000 covers any aspect ratio on mpv's 720p virtual ASS canvas without wasting raster area
        out[#out + 1] = string.format("{\\pos(0,0)\\an7\\1c&H000000&\\alpha&H%s&\\p1}m 0 0 l 2000 0 l 2000 2000 l 0 2000{\\p0}", alpha)
    end

    if ui_mode == "save_m3u" then
        out[#out + 1] = string.format(
            "{\\pos(%d,%d)\\an7\\fs%d\\c&H%s&}Save playlist as (.m3u): %s_\\N{\\fs%d}[Enter] Save  [Esc] Cancel",
            cfg.padding_x, cfg.padding_y, cfg.font_size, cfg.color_hover,
            ass_escape(query), math.max(12, cfg.font_size - 4)
        )
        overlay.data = table.concat(out, "\n")
        overlay:update()
        return
    end

    if ui_mode == "load_m3u" then
        out[#out + 1] = string.format(
            "{\\pos(%d,%d)\\an7\\fs%d\\c&H%s&}[%d/%d] Load Saved M3U: %s_\\N{\\fs%d}[Enter] Load  [Esc] Back\\N",
            cfg.padding_x, cfg.padding_y, cfg.font_size, cfg.color_header,
            #filtered, #m3u_files, ass_escape(query), math.max(12, cfg.font_size - 4)
        )
    else
        local status = active_resolves > 0 and " [Resolving...]" or ""
        out[#out + 1] = string.format(
            "{\\pos(%d,%d)\\an7\\fs%d\\c&H%s&}[%d/%d] Filter: %s_%s\\N{\\fs%d}[Enter] Play [Alt+Up/Dn] Move [Del] Del [Ctrl+L] Dir [Ctrl+O] Sort [Ctrl+S] Shuf [Ctrl+G/Y] Save/Load M3U [Esc] Close\\N",
            cfg.padding_x, cfg.padding_y, cfg.font_size, cfg.color_header,
            #filtered, #items, ass_escape(query), status, math.max(12, cfg.font_size - 4)
        )
    end

    local total = #filtered
    if total == 0 then
        out[#out + 1] = string.format("{\\fs%d\\c&H888888&}  (No matches)", cfg.font_size)
    else
        local half = math.floor(cfg.showamount / 2)
        local start_i = math.max(1, cursor - half)
        local end_i = math.min(total, start_i + cfg.showamount - 1)
        if end_i - start_i + 1 < cfg.showamount then
            start_i = math.max(1, end_i - cfg.showamount + 1)
        end

        for i = start_i, end_i do
            local it = filtered[i]
            local is_cur = (i == cursor)
            if ui_mode == "load_m3u" then
                out[#out + 1] = string.format("{\\fs%d}%s\\N", cfg.font_size, is_cur and it.s_hov or it.s_norm)
            else
                local is_play = (it.index == playing_pos)
                local line
                if is_cur and is_play then
                    line = it.s_phov
                elseif is_cur then
                    line = it.s_hov
                elseif is_play then
                    line = it.s_play
                else
                    line = it.s_norm
                end
                out[#out + 1] = string.format("{\\fs%d}%s\\N", cfg.font_size, line)
            end
        end
    end

    overlay.data = table.concat(out, "\n")
    overlay:update()
end

local function on_playlist_change()
    if is_open and ui_mode == "browse" then
        rebuild_cache()
    end
end

-- Sanitize M3U lines so relative filenames starting with '#' are not treated as M3U comments
local function load_atomic_m3u(lines, mode)
    local safe = {}
    for i = 1, #lines do
        local line = lines[i]:gsub("[\r\n]", "")
        if line:sub(1, 1) == "#" then
            line = "./" .. line
        end
        safe[i] = line
    end
    local body = "#EXTM3U\n" .. table.concat(safe, "\n")
    mp.commandv("loadlist", "memory://" .. body, mode or "replace")
end

local function load_directory_files()
    local cur_path = mp.get_property("path", "")
    local dir
    if cur_path ~= "" and not is_url(cur_path) then
        dir = utils.split_path(cur_path)
    else
        dir = mp.get_property("working-directory", ".")
    end
    local files = utils.readdir(dir, "files") or {}
    local valid = {}
    for _, f in ipairs(files) do
        local ext = f:match("%.([^%.]+)$")
        if ext and ext_set[ext:lower()] then
            valid[#valid + 1] = utils.join_path(dir, f)
        end
    end
    table.sort(valid, alphanum_less)
    if #valid == 0 then
        mp.osd_message("No media files found in directory")
        return
    end
    local cur_abs = cur_path
    if cur_abs ~= "" and not is_url(cur_abs) and not cur_abs:match("^/") and not cur_abs:match("^%a:") then
        cur_abs = utils.join_path(mp.get_property("working-directory", "."), cur_abs)
    end
    local target_idx = 0
    for i, p in ipairs(valid) do
        if p == cur_abs then
            target_idx = i - 1
            break
        end
    end
    local time_pos = mp.get_property_number("time-pos", 0)
    load_atomic_m3u(valid, "replace")
    if target_idx > 0 then
        mp.set_property_number("playlist-pos", target_idx)
        if time_pos > 1 then
            mp.add_timeout(0.15, function()
                mp.set_property_number("time-pos", time_pos)
            end)
        end
    end
    mp.osd_message("Loaded " .. #valid .. " files")
end

local function reorder_current_list(fn, label)
    local pl = mp.get_property_native("playlist") or {}
    if #pl < 2 then return end
    local cur_file = mp.get_property("path", "")
    local time_pos = mp.get_property_number("time-pos", 0)
    local list = {}
    for i = 1, #pl do
        list[i] = pl[i].filename
    end
    fn(list)
    load_atomic_m3u(list, "replace")
    for i, p in ipairs(list) do
        if p == cur_file then
            mp.set_property_number("playlist-pos", i - 1)
            if time_pos > 1 then
                mp.add_timeout(0.15, function()
                    mp.set_property_number("time-pos", time_pos)
                end)
            end
            break
        end
    end
    mp.osd_message(label)
end

local close_menu

local function move_cursor(delta)
    if #filtered == 0 or ui_mode == "save_m3u" then return end
    cursor = ((cursor - 1 + delta) % #filtered) + 1
    render()
end

local function confirm_action()
    if ui_mode == "save_m3u" then
        local name = query
        ui_mode = "browse"
        query = ""
        save_m3u_file(name)
        rebuild_cache()
        return
    elseif ui_mode == "load_m3u" then
        local it = filtered[cursor]
        close_menu()
        if it then
            mp.commandv("loadlist", it.path, "replace")
            mp.osd_message("Loaded playlist: " .. it.label)
        end
        return
    end
    local it = filtered[cursor]
    close_menu()
    if it then
        mp.set_property_number("playlist-pos", it.index)
        mp.set_property_bool("pause", false)
    end
end

local function cancel_or_close()
    if ui_mode ~= "browse" then
        ui_mode = "browse"
        query = ""
        cursor = 1
        rebuild_cache()
        return
    end
    close_menu()
end

local function move_item(delta)
    if ui_mode ~= "browse" or query ~= "" then return end
    local it = filtered[cursor]
    if not it then return end
    local target = it.index + delta
    if target < 0 or target >= #items then return end
    if delta > 0 then
        mp.commandv("playlist-move", it.index, target + 1)
    else
        mp.commandv("playlist-move", it.index, target)
    end
    -- Eagerly update local cache so rapid key repeats never desynchronize before mpv event fires
    local old_pos = cursor
    local new_pos = cursor + delta
    local a, b = items[old_pos], items[new_pos]
    items[old_pos] = bake_item(old_pos, b.path, b.title)
    items[new_pos] = bake_item(new_pos, a.path, a.title)
    filtered[old_pos] = items[old_pos]
    filtered[new_pos] = items[new_pos]
    cursor = new_pos
    render()
end

local function handle_text_input(info)
    if not info or info.event == "up" then return end
    local kname = info.key_name or ""
    if kname:match("^[Cc]trl%+") or kname:match("^[Aa]lt%+") or kname:match("^[Mm]eta%+") then
        return
    end
    local text = info.key_text
    if text and text ~= "" and text:byte(1) >= 32 then
        query = query .. text
        cursor = 1
        apply_filter()
    end
end

local function backspace_query()
    if #query == 0 then return end
    local len = #query
    while len > 0 do
        local b = query:byte(len)
        len = len - 1
        if b < 128 or b >= 192 then
            break
        end
    end
    query = query:sub(1, len)
    cursor = 1
    apply_filter()
end

local bound_keys = {
    "fzfpl_any", "fzfpl_bs", "fzfpl_ctrlu", "fzfpl_esc", "fzfpl_ctrlc",
    "fzfpl_enter", "fzfpl_up", "fzfpl_dn", "fzfpl_ctrlp", "fzfpl_ctrln",
    "fzfpl_pgup", "fzfpl_pgdn", "fzfpl_mup", "fzfpl_mdn", "fzfpl_del",
    "fzfpl_ldir", "fzfpl_sort", "fzfpl_rev", "fzfpl_shuf", "fzfpl_save", "fzfpl_load"
}

close_menu = function()
    if not is_open then return end
    is_open = false
    ui_mode = "browse"
    for _, name in ipairs(bound_keys) do
        mp.remove_key_binding(name)
    end
    mp.unobserve_property(on_playlist_change)
    overlay:remove()
    items = {}
    filtered = {}
    m3u_files = {}
    query = ""
end

local function open_menu()
    if is_open then
        close_menu()
        return
    end
    is_open = true
    ui_mode = "browse"
    query = ""
    local cur_pos = mp.get_property_number("playlist-pos", 0)
    rebuild_cache()
    cursor = math.min(math.max(1, cur_pos + 1), math.max(1, #filtered))
    queue_url_resolves()

    mp.observe_property("playlist", "native", on_playlist_change)
    mp.observe_property("playlist-pos", "number", on_playlist_change)

    mp.add_forced_key_binding("any_unicode", "fzfpl_any", handle_text_input, { repeatable = true, complex = true })
    mp.add_forced_key_binding("BS", "fzfpl_bs", backspace_query, { repeatable = true })
    mp.add_forced_key_binding("Ctrl+u", "fzfpl_ctrlu", function() query = ""; cursor = 1; apply_filter() end)
    mp.add_forced_key_binding("ESC", "fzfpl_esc", cancel_or_close)
    mp.add_forced_key_binding("Ctrl+c", "fzfpl_ctrlc", close_menu)
    mp.add_forced_key_binding("ENTER", "fzfpl_enter", confirm_action)
    mp.add_forced_key_binding("UP", "fzfpl_up", function() move_cursor(-1) end, { repeatable = true })
    mp.add_forced_key_binding("DOWN", "fzfpl_dn", function() move_cursor(1) end, { repeatable = true })
    mp.add_forced_key_binding("Ctrl+p", "fzfpl_ctrlp", function() move_cursor(-1) end, { repeatable = true })
    mp.add_forced_key_binding("Ctrl+n", "fzfpl_ctrln", function() move_cursor(1) end, { repeatable = true })
    mp.add_forced_key_binding("PGUP", "fzfpl_pgup", function() move_cursor(-math.max(1, math.floor(cfg.showamount / 2))) end, { repeatable = true })
    mp.add_forced_key_binding("PGDWN", "fzfpl_pgdn", function() move_cursor(math.max(1, math.floor(cfg.showamount / 2))) end, { repeatable = true })
    mp.add_forced_key_binding("Alt+UP", "fzfpl_mup", function() move_item(-1) end, { repeatable = true })
    mp.add_forced_key_binding("Alt+DOWN", "fzfpl_mdn", function() move_item(1) end, { repeatable = true })
    mp.add_forced_key_binding("DEL", "fzfpl_del", function()
        if ui_mode ~= "browse" then return end
        local it = filtered[cursor]
        if it then mp.commandv("playlist-remove", it.index) end
    end, { repeatable = true })
    mp.add_forced_key_binding("Ctrl+l", "fzfpl_ldir", function()
        if ui_mode == "browse" then load_directory_files() end
    end)
    mp.add_forced_key_binding("Ctrl+o", "fzfpl_sort", function()
        if ui_mode == "browse" then
            reorder_current_list(function(l) table.sort(l, alphanum_less) end, "Playlist sorted")
        end
    end)
    mp.add_forced_key_binding("Ctrl+r", "fzfpl_rev", function()
        if ui_mode == "browse" then
            reorder_current_list(function(l)
                local n = #l
                for i = 1, math.floor(n / 2) do l[i], l[n - i + 1] = l[n - i + 1], l[i] end
            end, "Playlist reversed")
        end
    end)
    mp.add_forced_key_binding("Ctrl+s", "fzfpl_shuf", function()
        if ui_mode == "browse" then
            reorder_current_list(function(l)
                math.randomseed(os.time())
                for i = #l, 2, -1 do
                    local j = math.random(i)
                    l[i], l[j] = l[j], l[i]
                end
            end, "Playlist shuffled")
        end
    end)
    mp.add_forced_key_binding("Ctrl+g", "fzfpl_save", function()
        if ui_mode == "browse" then
            ui_mode = "save_m3u"
            query = os.date("%Y-%m-%d_%H-%M")
            render()
        end
    end)
    mp.add_forced_key_binding("Ctrl+y", "fzfpl_load", function()
        if ui_mode == "browse" then
            enter_load_m3u_mode()
        end
    end)

    render()
end

mp.add_key_binding(cfg.key_toggle, "toggle", open_menu)
mp.register_script_message("toggle", open_menu)
mp.register_script_message("up", function() if is_open then move_cursor(-1) end end)
mp.register_script_message("down", function() if is_open then move_cursor(1) end end)
mp.register_script_message("select", function() if is_open then confirm_action() end end)
mp.register_script_message("close", close_menu)
mp.register_script_message("playlistmanager", function(cmd, sub)
    if cmd == "show" and (sub == "playlist" or sub == "playlist-nokeys") then
        open_menu()
    elseif cmd == "close" then
        close_menu()
    elseif cmd == "loadfiles" then
        load_directory_files()
    end
end)

if cfg.loadfiles_on_start then
    mp.register_event("file-loaded", function()
        if mp.get_property_number("playlist-count", 0) == 1 then
            load_directory_files()
        end
    end)
end
