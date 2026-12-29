require "garnet-engine"
{% if flag?(:darwin) %}
  require "garnet-renderer-metal"
  require "appkit"
{% else %}
  require "garnet-engine/desktop"
{% end %}
require "./src/player_plugin"

# Work around a Crystal 1.22.3 codegen ICE when only a single concrete subclass
# (`ComputedTarget(String)`) of `Garnet::UI::Target(String)` is instantiated.
private TARGET_STRING_ICE_WORKAROUND = Garnet::UI::ProcTarget(String).new(
  revision: -> { nil.as(UInt64?) },
  read: -> { "" },
).as(Garnet::UI::Target(String))

{% if flag?(:darwin) %}
  # Native Metal presenter bridging `Garnet::App::Rendering` frames to `Garnet::Metal::Renderer`
  # and `AppKit::MetalWindow` (using `samples: 1` at full native physical Retina pixels).
  private class MetalPresenter < Garnet::App::Presenter
    def initialize(@window : AppKit::MetalWindow, @renderer : Garnet::Metal::Renderer)
    end

    def submit(frame : Garnet::App::Frame) : Nil
      return if frame.present_width <= 0 || frame.present_height <= 0
      @renderer.with_frame_targets do
        texture = @renderer.render(frame.drawing, Garnet::Graphics::RenderTarget.new(frame.width, frame.height), samples: 1)
        return if @renderer.aborted?
        handle = texture.to_gpu(@renderer).handle.handle
        @window.present(handle, @renderer.command_queue_handle)
      end
      @renderer.collect
    rescue Garnet::Metal::AbortedError
      nil
    end

    def readback : Garnet::Graphics::Image?
      nil
    end

    def close : Nil
    end

    def release(texture : Garnet::Graphics::Texture) : Nil
      @renderer.release(texture)
    end

    def release(mesh : Garnet::Graphics::Mesh) : Nil
      @renderer.release(mesh)
    end
  end

  @[Link(framework: "CoreFoundation")]
  private lib LibCFModalTimer
    alias CFRunLoopRef = Void*
    alias CFRunLoopTimerRef = Void*
    alias CFStringRef = Void*
    alias Callback = (CFRunLoopTimerRef, Void* -> Void)

    fun get_main_run_loop = CFRunLoopGetMain : CFRunLoopRef
    fun absolute_time_get_current = CFAbsoluteTimeGetCurrent : Float64
    fun timer_create = CFRunLoopTimerCreate(
      allocator : Void*,
      fire_date : Float64,
      interval : Float64,
      flags : UInt64,
      order : Int64,
      callout : Callback,
      context : Void*,
    ) : CFRunLoopTimerRef
    fun run_loop_add_timer = CFRunLoopAddTimer(rl : CFRunLoopRef, timer : CFRunLoopTimerRef, mode : CFStringRef) : Void
    fun timer_invalidate = CFRunLoopTimerInvalidate(timer : CFRunLoopTimerRef) : Void
    fun cf_release = CFRelease(cf : Void*) : Void
    $kCFRunLoopCommonModes : CFStringRef
  end

  private class ModalLoopTicker
    @@on_tick : Proc(Nil)? = nil

    def self.install(&block : -> Nil) : LibCFModalTimer::CFRunLoopTimerRef
      @@on_tick = block
      cb = LibCFModalTimer::Callback.new do |_timer, _info|
        ModalLoopTicker.fire
      end
      timer = LibCFModalTimer.timer_create(
        Pointer(Void).null,
        LibCFModalTimer.absolute_time_get_current + 0.016,
        1.0 / 60.0,
        0_u64,
        0_i64,
        cb,
        Pointer(Void).null,
      )
      LibCFModalTimer.run_loop_add_timer(
        LibCFModalTimer.get_main_run_loop,
        timer,
        LibCFModalTimer.kCFRunLoopCommonModes,
      )
      timer
    end

    def self.fire : Nil
      @@on_tick.try &.call
    end

    def self.uninstall(timer : LibCFModalTimer::CFRunLoopTimerRef) : Nil
      @@on_tick = nil
      return if timer.null?
      LibCFModalTimer.timer_invalidate(timer)
      LibCFModalTimer.cf_release(timer)
    end
  end

  private MAC_KEYS = {
    0x00 => Garnet::Input::Key::A, 0x01 => Garnet::Input::Key::S, 0x02 => Garnet::Input::Key::D, 0x03 => Garnet::Input::Key::F,
    0x04 => Garnet::Input::Key::H, 0x05 => Garnet::Input::Key::G, 0x06 => Garnet::Input::Key::Z, 0x07 => Garnet::Input::Key::X,
    0x08 => Garnet::Input::Key::C, 0x09 => Garnet::Input::Key::V, 0x0B => Garnet::Input::Key::B, 0x0C => Garnet::Input::Key::Q,
    0x0D => Garnet::Input::Key::W, 0x0E => Garnet::Input::Key::E, 0x0F => Garnet::Input::Key::R, 0x10 => Garnet::Input::Key::Y,
    0x11 => Garnet::Input::Key::T, 0x12 => Garnet::Input::Key::Num1, 0x13 => Garnet::Input::Key::Num2, 0x14 => Garnet::Input::Key::Num3,
    0x15 => Garnet::Input::Key::Num4, 0x16 => Garnet::Input::Key::Num6, 0x17 => Garnet::Input::Key::Num5, 0x18 => Garnet::Input::Key::Equal,
    0x19 => Garnet::Input::Key::Num9, 0x1A => Garnet::Input::Key::Num7, 0x1B => Garnet::Input::Key::Minus, 0x1C => Garnet::Input::Key::Num8,
    0x1D => Garnet::Input::Key::Num0, 0x1E => Garnet::Input::Key::RightBracket, 0x1F => Garnet::Input::Key::O, 0x20 => Garnet::Input::Key::U,
    0x21 => Garnet::Input::Key::LeftBracket, 0x22 => Garnet::Input::Key::I, 0x23 => Garnet::Input::Key::P, 0x24 => Garnet::Input::Key::Enter,
    0x25 => Garnet::Input::Key::L, 0x26 => Garnet::Input::Key::J, 0x27 => Garnet::Input::Key::Apostrophe, 0x28 => Garnet::Input::Key::K,
    0x29 => Garnet::Input::Key::Semicolon, 0x2A => Garnet::Input::Key::Backslash, 0x2B => Garnet::Input::Key::Comma, 0x2C => Garnet::Input::Key::Slash,
    0x2D => Garnet::Input::Key::N, 0x2E => Garnet::Input::Key::M, 0x2F => Garnet::Input::Key::Period, 0x30 => Garnet::Input::Key::Tab,
    0x31 => Garnet::Input::Key::Space, 0x32 => Garnet::Input::Key::GraveAccent, 0x33 => Garnet::Input::Key::Backspace, 0x35 => Garnet::Input::Key::Escape,
    0x36 => Garnet::Input::Key::RightSuper, 0x37 => Garnet::Input::Key::LeftSuper, 0x38 => Garnet::Input::Key::LeftShift, 0x39 => Garnet::Input::Key::CapsLock,
    0x3A => Garnet::Input::Key::LeftAlt, 0x3B => Garnet::Input::Key::LeftControl, 0x3C => Garnet::Input::Key::RightShift, 0x3D => Garnet::Input::Key::RightAlt,
    0x3E => Garnet::Input::Key::RightControl, 0x7B => Garnet::Input::Key::Left, 0x7C => Garnet::Input::Key::Right,
    0x7D => Garnet::Input::Key::Down, 0x7E => Garnet::Input::Key::Up,
  }

  private def feed_appkit_event(
    event : AppKit::Event,
    devices : Garnet::Input::Devices,
    viewport : Garnet::App::Viewport,
    window : AppKit::MetalWindow,
    plugin : KinoPlayer::PlayerPlugin,
  ) : Nil
    modifiers = Garnet::Input::Modifiers.new(event.modifiers.value)
    case event.kind
    in .key_down?, .key_up?, .key_repeat?
      transition = event.kind.key_down? ? Garnet::Input::Transition::Press : event.kind.key_up? ? Garnet::Input::Transition::Release : Garnet::Input::Transition::Repeat
      key = MAC_KEYS[event.key_code]? || Garnet::Input::Key::Unknown
      devices.key(key, transition, modifiers)
    in .mouse_down?, .mouse_up?
      x, y = viewport.to_logical(event.x, event.y)
      devices.mouse_move(x, y, Garnet::Input::PointerInfo::MOUSE)
      # Allow dragging the frameless edge-to-edge window from the top 36pt strip
      # (outside the traffic light buttons and outside the playlist panel).
      if event.kind.mouse_down? && event.button == 0 && y >= 0_f32 && y <= 36_f32 && x > 84_f32 && x < plugin.last_video_area_width
        window.begin_drag
        return
      end
      button = case event.button
               when 0 then Garnet::Input::MouseButton::Left
               when 1 then Garnet::Input::MouseButton::Right
               when 2 then Garnet::Input::MouseButton::Middle
               else        Garnet::Input::MouseButton.from_value?(event.button) || return
               end
      devices.mouse_button(button, event.kind.mouse_down? ? Garnet::Input::Transition::Press : Garnet::Input::Transition::Release, modifiers,
        Garnet::Input::PointerInfo::MOUSE)
    in .mouse_move?
      x, y = viewport.to_logical(event.x, event.y)
      devices.mouse_move(x, y, Garnet::Input::PointerInfo::MOUSE)
    in .scroll?
      devices.scroll(event.dx, event.dy)
    in .text?
      event.character.try { |ch| devices.text(ch) }
    in .focus_in?   then devices.focus(true)
    in .focus_out?  then devices.focus(false)
    in .mouse_exit? then devices.mouse_leave
    end
  end
{% end %}

private def parse_resolution(spec : String) : {Int32, Int32}
  parts = spec.downcase.split('x')
  raise ArgumentError.new("Invalid resolution #{spec.inspect}; expected WxH (e.g. 1920x1080)") unless parts.size == 2
  w = parts[0].to_i
  h = parts[1].to_i
  raise ArgumentError.new("Resolution dimensions must be positive") unless w > 0 && h > 0
  {w, h}
end

args = ARGV.dup
fullscreen = false
fixed_resolution : {Int32, Int32}? = nil
fixed_sub_resolution : {Int32, Int32}? = nil
positional = [] of String

i = 0
while i < args.size
  case args[i]
  when "--fullscreen", "-f"
    fullscreen = true
  when "--windowed", "-w"
    fullscreen = false
  when "--resolution", "-r"
    i += 1
    fixed_resolution = parse_resolution(args[i]? || raise ArgumentError.new("--resolution requires WxH"))
  when "--sub-resolution"
    i += 1
    fixed_sub_resolution = parse_resolution(args[i]? || raise ArgumentError.new("--sub-resolution requires WxH"))
  else
    positional << args[i]
  end
  i += 1
end

media_path = positional[0]?
external_sub = positional[1]?

session = if media_path
            KinoPlayer::MediaSession.new(
              media_path,
              external_subtitle_path: external_sub,
              video_output_size: fixed_resolution,
              subtitle_output_size: fixed_sub_resolution || fixed_resolution,
            )
          else
            nil
          end

title = media_path ? "Kino Player — #{File.basename(media_path)}" : "Kino Player"

{% if flag?(:darwin) %}
  AppKit::MetalWindow.open(1280, 720, title, visible: false) do |window|
    # Edge-to-edge full-size content view with transparent titlebar and embedded traffic lights
    # (same pattern as Prismatic).
    window.configure_unified_titlebar(38.0)
    KinoPlayer::MacMenu.configure_zoom_button(window.ns_window)
    window.dark_appearance = true
    window.min_size = {640, 360}
    window.vsync = true
    window.visible = true

    KinoPlayer::MacMenu.install

    renderer = Garnet::Metal::Renderer.new
    presenter = MetalPresenter.new(window, renderer)

    world = Garnet::World.new
    world.add_plugin(Garnet::Input::Plugin.new)
    world.add_plugin(Garnet::App::Rendering.new)
    world.add_resource(presenter.as(Garnet::App::Presenter))

    window_res = Garnet::App::Window.new(
      1280,
      720,
      mode: fullscreen ? Garnet::App::Window::Mode::Borderless : Garnet::App::Window::Mode::Windowed,
      unified_titlebar: true,
      titlebar_height: 38,
      dark_appearance: true,
    )
    window_res.titlebar_insets = {84, 0}
    world.add_resource(window_res)

    devices = world.resource(Garnet::Input::Devices)
    screen = world.resource(Garnet::Scene::Screen)
    viewport = world.resource(Garnet::App::Viewport)

    plugin = KinoPlayer::PlayerPlugin.new(
      session,
      start_fullscreen: fullscreen,
      fixed_output_resolution: fixed_resolution,
      fixed_subtitle_resolution: fixed_sub_resolution,
      gpu_renderer: renderer.as(Garnet::Graphics::DrawingRenderer),
    )
    plugin.on_title_change = ->(new_title : String) { window.title = new_title; nil }
    world.add_plugin(plugin)

    applied_mode = Garnet::App::Window::Mode::Windowed
    applied_cursor : Garnet::Input::Cursor? = nil

    apply_window_mode = -> do
      if window_res.mode != applied_mode
        window.mode = AppKit::MetalWindow::Mode.new(window_res.mode.value)
        applied_mode = window_res.mode
      end
      cursor = devices.cursor
      if cursor != applied_cursor
        window.cursor_shape = cursor.value
        applied_cursor = cursor
      end
    end

    last_time = Time.instant
    in_frame = false
    in_poll_events = false
    poll_start = Time.instant

    step_frame = -> do
      return if in_frame || window.closed? || window.close_requested? || world.exiting?
      in_frame = true
      begin
        apply_window_mode.call

        lw, lh = window.logical_size
        scale = window.scale
        fb_w = (lw * scale).round.to_i
        fb_h = (lh * scale).round.to_i
        if lw > 0 && lh > 0 && fb_w > 0 && fb_h > 0
          window.sync_layer(fb_w, fb_h, scale)
          screen.resize(lw.to_f32, lh.to_f32, scale: scale.to_f32)
          viewport.update(lw.to_f32, lh.to_f32, fb_w, fb_h)
        end

        now = Time.instant
        dt = (now - last_time).total_seconds.clamp(0.0001, 0.1).to_f32
        last_time = now

        world.frame(dt)
      ensure
        in_frame = false
      end
    end

    # Atomic live-resize frames via CAMetalLayer#presentsWithTransaction
    window.on_live_resize do
      window.begin_live_resize_frame
      begin
        step_frame.call
      ensure
        window.end_live_resize_frame
      end
    end

    modal_timer = ModalLoopTicker.install do
      if in_poll_events && !in_frame && !window.closed? && !window.close_requested? && !world.exiting? && (Time.instant - poll_start) >= 20.milliseconds
        step_frame.call
      end
    end

    begin
      frame_target = 1.0 / 60.0
      until window.closed? || window.close_requested? || world.exiting?
        frame_start = Time.instant
        poll_start = frame_start
        in_poll_events = true
        begin
          window.poll_events
          window.each_event { |ev| feed_appkit_event(ev, devices, viewport, window, plugin) }
          window.each_drop { |paths, _x, _y| paths.each { |p| plugin.queue_open_file(p) } }
        ensure
          in_poll_events = false
        end

        break if window.close_requested? || window.closed?
        step_frame.call

        elapsed = (Time.instant - frame_start).total_seconds
        remaining = frame_target - elapsed
        if remaining > 0.0015
          # Use LibC.nanosleep instead of Crystal `sleep` so the main fiber never yields
          # and can never migrate off the macOS process main thread.
          ns = ((remaining - 0.0005) * 1_000_000_000.0).to_i64
          ts = LibC::Timespec.new(tv_sec: 0, tv_nsec: ns)
          LibC.nanosleep(pointerof(ts), nil)
        end
      end
    ensure
      ModalLoopTicker.uninstall(modal_timer)
      window.clear_live_resize
      world.close
      renderer.close
    end
  end
{% else %}
  world = Garnet::World.new
  world.add_plugin(Garnet::App::Desktop.new(
    title: title,
    width: 1280,
    height: 720,
    window_mode: fullscreen ? Garnet::App::Window::Mode::Borderless : Garnet::App::Window::Mode::Windowed,
    dark_appearance: true,
  ))
  plugin = KinoPlayer::PlayerPlugin.new(
    session,
    start_fullscreen: fullscreen,
    fixed_output_resolution: fixed_resolution,
    fixed_subtitle_resolution: fixed_sub_resolution,
  )
  world.add_plugin(plugin)
  world.run
{% end %}
