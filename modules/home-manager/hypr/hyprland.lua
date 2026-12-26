--------------------------------------------------
-- Environment Variables
--------------------------------------------------
hl.env("QT_QPA_PLATFORM", "wayland;xcb")
hl.env("QT_WAYLAND_DISABLE_WINDOWDECORATION", "1")
ctx.apply_qt_env()

--------------------------------------------------
-- Monitors
--------------------------------------------------
ctx.apply_monitors()

--------------------------------------------------
-- Autostart (exec-once)
--------------------------------------------------
-- The boot session is already locked: greetd starts Hyprland with
-- --locked-cmd (modules/nixos/hypr.nix).
hl.on("hyprland.start", function()
  hl.exec_cmd(ctx.wl_paste .. " --type text --watch " .. ctx.cliphist .. " store")
  hl.exec_cmd(ctx.wl_paste .. " --type image --watch " .. ctx.cliphist .. " store")

  hl.exec_cmd(ctx.brightnessctl .. " set 100%")
  if ctx.messaging_enabled then
    hl.exec_cmd(ctx.signal, { workspace = "10 silent" })
  end
  if ctx.sound_enabled then
    hl.exec_cmd(ctx.easyeffects, { workspace = "10 silent" })
  end
end)

--------------------------------------------------
-- General Configurations
--------------------------------------------------
hl.config({
  render = {
    cm_auto_hdr = 2,
  },
  input = {
    kb_layout = "de",
    numlock_by_default = false,
    follow_mouse = 2,
    sensitivity = 0,
    accel_profile = "flat",
    touchpad = {
      natural_scroll = false,
      disable_while_typing = false,
    },
  },
  general = {
    gaps_in = 2,
    gaps_out = 4,
    border_size = 2,
    col = {
      active_border = {
        colors = { "rgba(" .. ctx.color_accent .. "ee)", "rgba(" .. ctx.color_orange .. "ee)" },
        angle = 45,
      },
      inactive_border = "rgba(" .. ctx.color_bg3 .. "aa)",
    },
    allow_tearing = false,
    layout = "dwindle",
  },
  misc = {
    vrr = 2,
    key_press_enables_dpms = true,
    force_default_wallpaper = 0,
    background_color = "rgb(" .. ctx.color_bg_dim .. ")",
    disable_hyprland_logo = true,
    enable_swallow = true,
    swallow_regex = "^(kitty)$",
    allow_session_lock_restore = true,
    -- Honour activation requests: a link opened from a chat app brings
    -- the browser forward, even from another workspace (there is no bar
    -- to show urgency hints).
    focus_on_activate = true,
  },
  dwindle = {
    smart_split = true,
  },
  decoration = {
    rounding = 3,
    blur = {
      -- Global switch: hl.layer_rule blur is a no-op while this is false.
      enabled = ctx.layer_blur,
      size = 6,
      passes = 2,
      new_optimizations = true,
      noise = 0.015,
      contrast = 0.92,
      brightness = 0.85,
      ignore_opacity = false,
    },
    shadow = {
      enabled = false,
    },
  },
  animations = {
    enabled = true,
  },
  cursor = {
    hide_on_key_press = true,
  },
})

-- Snappy, damped curves (zero overshoot/wobble).
hl.curve("snappy", { type = "bezier", points = { { 0.16, 1.0 }, { 0.3, 1.0 } } })
hl.curve("fadeOut", { type = "bezier", points = { { 0.3, 0.0 }, { 0.8, 0.15 } } })

hl.animation({ leaf = "global", enabled = true, speed = 3.5, bezier = "snappy" })
hl.animation({ leaf = "windowsIn", enabled = true, speed = 2.6, bezier = "snappy", style = "popin 92%" })
hl.animation({ leaf = "windowsOut", enabled = true, speed = 1.8, bezier = "fadeOut", style = "popin 95%" })
hl.animation({ leaf = "windowsMove", enabled = true, speed = 2.8, bezier = "snappy" })
hl.animation({ leaf = "border", enabled = true, speed = 2.2, bezier = "snappy" })
hl.animation({ leaf = "workspaces", enabled = true, speed = 2.6, bezier = "snappy", style = "slidefade 12%" })
hl.animation({ leaf = "layersIn", enabled = true, speed = 2.0, bezier = "snappy", style = "fade" })
hl.animation({ leaf = "layersOut", enabled = true, speed = 1.4, bezier = "fadeOut", style = "fade" })

--------------------------------------------------
-- Gestures & Workspace Rules
--------------------------------------------------
hl.gesture({
  fingers = 3,
  direction = "horizontal",
  action = "workspace",
})

hl.workspace_rule({ workspace = "w[t1]", gaps_out = 0, gaps_in = 0 })
hl.workspace_rule({ workspace = "f[1]", gaps_out = 0, gaps_in = 0 })

--------------------------------------------------
-- Window Rules
--------------------------------------------------
-- Picture-in-Picture. Browsers fire an activation request right
-- after spawn; with focus_on_activate that focuses the window and
-- warps the cursor into it, so suppress the focus half of it.
hl.window_rule({
  match = { title = "^(Picture-in-Picture)$" },
  float = true,
  pin = true,
  move = "monitor_w-window_w-10 10",
  size = { 512, 288 },
  no_initial_focus = true,
  suppress_event = "activatefocus",
  opacity = "1.0 override 1.0 override",
})

-- General
hl.window_rule({
  match = { class = ".*" },
  suppress_event = "maximize",
})

-- Smart Gaps: edge-to-edge tiled windows; floating ones keep their frame
hl.window_rule({ match = { float = false, workspace = "w[t1]" }, border_size = 0, rounding = 0 })
hl.window_rule({ match = { float = false, workspace = "f[1]" }, border_size = 0, rounding = 0 })

--------------------------------------------------
-- On-Screen Display (swayosd)
--------------------------------------------------
-- Show swayosd on the focused monitor only (it defaults to all of them).
local function osd_target()
  local mon = hl.get_active_monitor()
  local name = mon and mon.name and mon.name:gsub("[^%w%-_]", "") or ""
  return name ~= "" and (" --monitor " .. name) or ""
end

local function osd(args)
  hl.exec_cmd(ctx.swayosd_client .. osd_target() .. " " .. args)
end

-- Do not disturb (mako mode), confirmed with an OSD hint since the
-- notifications themselves are hidden while it is on.
local function toggle_dnd()
  hl.exec_cmd(string.format(
    [[if %s mode -t do-not-disturb | grep -qx do-not-disturb; then m="Do not disturb: on"; else m="Do not disturb: off"; fi; %s%s --custom-message "$m"]],
    ctx.makoctl, ctx.swayosd_client, osd_target()
  ))
end

--------------------------------------------------
-- Desktop Layers
--------------------------------------------------
if ctx.layer_blur then
  -- Background blur behind the launcher, notifications and the
  -- OSD. Only rendered while such a layer is on screen, so the
  -- cost is a few milliseconds when one of them pops up.
  hl.layer_rule({ name = "blur-launcher", match = { namespace = "^rofi$" }, blur = true, ignore_alpha = 0.2 })
  hl.layer_rule({ name = "blur-notifications", match = { namespace = "^notifications$" }, blur = true, ignore_alpha = 0.2 })
  hl.layer_rule({ name = "blur-osd", match = { namespace = "^swayosd$" }, blur = true, ignore_alpha = 0.2 })
end

--------------------------------------------------
-- Keybindings
--------------------------------------------------
local mainMod = "SUPER"

-- App shortcuts
hl.bind(mainMod .. " + Q", hl.dsp.exec_cmd(ctx.kitty))
hl.bind(mainMod .. " + W", hl.dsp.exec_cmd(ctx.rofi .. " -show drun"))
if ctx.plan_rofi_cmd then
  hl.bind(mainMod .. " + A", hl.dsp.exec_cmd(ctx.plan_rofi_cmd))
  hl.bind(mainMod .. " + SHIFT + A", hl.dsp.exec_cmd(ctx.plan_capture_cmd))
end
if ctx.dcal_toggle_cmd then
  hl.bind(mainMod .. " + C", hl.dsp.exec_cmd(ctx.dcal_toggle_cmd))
end
hl.bind(mainMod .. " + D", hl.dsp.window.close())
hl.bind(mainMod .. " + M", hl.dsp.exec_cmd(ctx.power_menu))
hl.bind(mainMod .. " + Escape", hl.dsp.exec_cmd("loginctl lock-session"))

-- Window state & focus
hl.bind(mainMod .. " + F", hl.dsp.window.fullscreen({ mode = "fullscreen" }))
hl.bind(mainMod .. " + SHIFT + F", hl.dsp.window.float({ action = "toggle" }))
hl.bind(mainMod .. " + J", hl.dsp.layout("togglesplit"))
hl.bind(mainMod .. " + Tab", hl.dsp.window.cycle_next({ next = true }))
hl.bind(mainMod .. " + SHIFT + Tab", hl.dsp.window.cycle_next({ next = false }))
hl.bind("ALT + Tab", hl.dsp.exec_cmd(ctx.window_switcher))

ctx.apply_hdr_toggle(mainMod)

-- Utilities
hl.bind("PRINT", hl.dsp.exec_cmd(ctx.hyprshot_cmd))
hl.bind(mainMod .. " + V", hl.dsp.exec_cmd(string.format([[sel="$(%s list | %s -dmenu -theme-str 'window { width: 760px; height: 470px; } listview { columns: 1; lines: 10; fixed-height: false; } element { orientation: horizontal; children: [ element-text ]; padding: 10px 14px; } element-text { horizontal-align: 0.0; margin: 0px; }')" && [ -n "$sel" ] && printf '%%s' "$sel" | %s decode | %s]], ctx.cliphist, ctx.rofi, ctx.cliphist, ctx.wl_copy)))
hl.bind(mainMod .. " + T", hl.dsp.exec_cmd(ctx.time_pulse_cmd))
hl.bind(mainMod .. " + N", toggle_dnd)

-- Media, Volume & Brightness (swayosd: applies the change and shows an
-- OSD on the focused monitor; with repeat and lockscreen support)
local function osd_bind(keys, args, opts)
  hl.bind(keys, function() osd(args) end, opts)
end
osd_bind("F8", "--playerctl play-pause", { locked = true })
osd_bind("F9", "--output-volume=-2", { repeating = true, locked = true })
osd_bind("F10", "--output-volume=+2", { repeating = true, locked = true })

osd_bind("XF86AudioRaiseVolume", "--output-volume=+2", { repeating = true, locked = true })
osd_bind("XF86AudioLowerVolume", "--output-volume=-2", { repeating = true, locked = true })
osd_bind("XF86AudioMute", "--output-volume mute-toggle", { locked = true })
osd_bind("XF86AudioMicMute", "--input-volume mute-toggle", { locked = true })
osd_bind("XF86AudioPlay", "--playerctl play-pause", { locked = true })
osd_bind("XF86AudioNext", "--playerctl next", { locked = true })
osd_bind("XF86AudioPrev", "--playerctl prev", { locked = true })
osd_bind("XF86AudioStop", "--playerctl stop", { locked = true })
osd_bind("XF86MonBrightnessUp", "--brightness=+10", { repeating = true, locked = true })
osd_bind("XF86MonBrightnessDown", "--brightness=-10", { repeating = true, locked = true })

-- Directional Navigation & Movement
local directions = { left = "l", right = "r", up = "u", down = "d" }
for key, dir in pairs(directions) do
  hl.bind(mainMod .. " + " .. key, hl.dsp.focus({ direction = dir }))
  hl.bind(mainMod .. " + SHIFT + " .. key, hl.dsp.window.move({ direction = dir }))
end

-- Workspaces 1 - 10
for i = 1, 10 do
  local key = tostring(i % 10)
  hl.bind(mainMod .. " + " .. key, hl.dsp.focus({ workspace = tostring(i) }))
  hl.bind(mainMod .. " + SHIFT + " .. key, hl.dsp.window.move({ workspace = tostring(i), follow = false }))
end

-- Special Workspace & Scrolling
hl.bind(mainMod .. " + S", hl.dsp.workspace.toggle_special("magic"))
hl.bind(mainMod .. " + SHIFT + S", hl.dsp.window.move({ workspace = "special:magic" }))
hl.bind(mainMod .. " + mouse_down", hl.dsp.focus({ workspace = "e-1" }))
hl.bind(mainMod .. " + mouse_up", hl.dsp.focus({ workspace = "e+1" }))

-- Window Resizing & Moving (Relative offsets)
hl.bind(mainMod .. " + CTRL + left", hl.dsp.window.resize({ x = -40, y = 0, relative = true }), { repeating = true })
hl.bind(mainMod .. " + CTRL + right", hl.dsp.window.resize({ x = 40, y = 0, relative = true }), { repeating = true })
hl.bind(mainMod .. " + CTRL + up", hl.dsp.window.resize({ x = 0, y = -40, relative = true }), { repeating = true })
hl.bind(mainMod .. " + CTRL + down", hl.dsp.window.resize({ x = 0, y = 40, relative = true }), { repeating = true })

hl.bind(mainMod .. " + ALT + left", hl.dsp.window.move({ x = -40, y = 0, relative = true }), { repeating = true })
hl.bind(mainMod .. " + ALT + right", hl.dsp.window.move({ x = 40, y = 0, relative = true }), { repeating = true })
hl.bind(mainMod .. " + ALT + up", hl.dsp.window.move({ x = 0, y = -40, relative = true }), { repeating = true })
hl.bind(mainMod .. " + ALT + down", hl.dsp.window.move({ x = 0, y = 40, relative = true }), { repeating = true })

-- Mouse drag & resize
hl.bind(mainMod .. " + mouse:272", hl.dsp.window.drag(), { mouse = true })
hl.bind(mainMod .. " + mouse:273", hl.dsp.window.resize(), { mouse = true })
