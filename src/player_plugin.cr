require "garnet-ui/plugin"
require "garnet-text-system"
require "garnet-engine/app/window"
require "./media_session"
require "./audio_stream"
require "./icons"
require "./macos_menu"
require "kino-milkdrop"
require "./playlist"

module KinoPlayer
  # Tracks mouse activity and overlay visibility for auto-hiding controls.
  class OverlayController
    IDLE_HIDE_SECONDS = 2.5

    getter? visible : Bool = true
    getter idle_seconds : Float64 = 0.0
    @last_mouse_x : Float32 = -1_f32
    @last_mouse_y : Float32 = -1_f32

    def wake : Nil
      @idle_seconds = 0.0
      @visible = true
    end

    def update(
      dt : Float64,
      mouse_x : Float32,
      mouse_y : Float32,
      *,
      playing : Bool,
      pointer_over_controls : Bool,
      dropdown_open : Bool,
    ) : Bool
      if (mouse_x - @last_mouse_x).abs > 0.5_f32 || (mouse_y - @last_mouse_y).abs > 0.5_f32
        @last_mouse_x = mouse_x
        @last_mouse_y = mouse_y
        @idle_seconds = 0.0
        @visible = true
        return @visible
      end

      if !playing || pointer_over_controls || dropdown_open
        @idle_seconds = 0.0
        @visible = true
      else
        @idle_seconds += dt
        @visible = false if @idle_seconds >= IDLE_HIDE_SECONDS
      end
      @visible
    end
  end

  # Minimal Garnet media player plugin supporting:
  # - Video playback filling the content area (MP4, MOV, MKV, WebM, TS)
  # - Audio-only playback with a MilkDrop-style audio-reactive visualizer
  # - Collapsible right-side Playlist panel (reduces video area when open)
  # - M3U8 playlist load/save, auto-advance, Shuffle, and Repeat (None/All/One)
  # - Graphical Garnet::UI vector icon controls with auto-hiding overlay
  class PlayerPlugin
    include Garnet::Plugin

    SEEK_STEP_SECONDS    =    10.0
    BAR_HEIGHT           = 104_f32
    PLAYLIST_PANEL_WIDTH = 300_f32
    PLAYLIST_ROW_HEIGHT  =  34_f32

    MEDIA_EXTENSIONS = [
      "mp4", "m4v", "mov", "mkv", "webm", "ts", "m2ts", "avi", "flv", "asf", "wmv",
      "mp3", "flac", "wav", "aiff", "aif", "caf", "ogg", "opus", "aac", "m4a", "mka",
      "ac3", "eac3", "ec3", "dts", "wv", "thd", "mlp", "wma",
      "mod", "xm", "s3m", "it", "mid", "midi",
      "vgm", "vgz", "spc", "nsf", "nsfe", "sid",
      "m3u8", "m3u",
    ]
    PLAYLIST_EXTENSIONS = ["m3u8", "m3u"]
    SUBTITLE_EXTENSIONS = ["srt", "vtt", "ass", "ssa", "sup", "idx", "sub"]
    PRESET_EXTENSIONS   = ["milk"]

    getter session : MediaSession?
    getter playlist : Playlist = Playlist.new
    getter? playlist_open : Bool = false
    getter overlay : OverlayController = OverlayController.new
    getter visualizer : Milkdrop::Visualizer = Milkdrop::Visualizer.new(1280, 720)
    getter last_video_area_width : Float32 = 0_f32

    # Right edge of the draggable titlebar strip (excludes any open right-side drawer
    # so clicks on the Playlist/EQ header and its close button reach Garnet::UI).
    def titlebar_drag_right_edge : Float32
      (@playlist_open || @eq_open) ? {@last_screen_width - PLAYLIST_PANEL_WIDTH, 0_f32}.max : @last_screen_width
    end

    property on_title_change : (String -> Nil)? = nil

    @audio_output : AudioOutput? = nil
    @family : Garnet::Text::FontFamily
    @start_fullscreen : Bool
    @fixed_output_resolution : {Int32, Int32}?
    @fixed_subtitle_resolution : {Int32, Int32}?
    @hardware : Bool
    @subtitle_backend : Kino::Subtitle::Renderer::Backend
    @idle_analyzer = Milkdrop::AudioAnalyzer.new
    @gpu_renderer : Garnet::Graphics::DrawingRenderer? = nil
    @last_dt : Float64 = 1.0 / 60.0

    # UI entity references
    @ui_root : Garnet::Entity? = nil
    @world : Garnet::World? = nil
    @title_bar : Garnet::Entity? = nil
    @overlay_bar : Garnet::Entity? = nil
    @playlist_panel : Garnet::Entity? = nil
    @playlist_scroll : Garnet::Entity? = nil
    @playlist_list_host : Garnet::Entity? = nil
    @playlist_row_entities = [] of Garnet::Entity
    @playlist_row_ys = [] of Float32
    @playlist_built_revision : UInt64 = UInt64::MAX
    @drag_candidate_idx : Int32? = nil
    @drag_active : Bool = false
    @drag_source_idx : Int32 = -1
    @drag_target_idx : Int32 = -1
    @drag_start_y : Float32 = 0_f32
    @drag_pointer_y : Float32 = 0_f32
    @drag_grab_offset : Float32 = 17_f32
    @drag_current_y : Float32 = 0_f32
    @empty_prompt : Garnet::Entity? = nil
    @play_button : Garnet::Entity? = nil
    @mute_button : Garnet::Entity? = nil
    @shuffle_button : Garnet::Entity? = nil
    @repeat_button : Garnet::Entity? = nil
    @playlist_button : Garnet::Entity? = nil
    @scrubber : Garnet::Entity? = nil
    @volume_slider : Garnet::Entity? = nil
    @eq_button : Garnet::Entity? = nil
    @eq_panel : Garnet::Entity? = nil
    @eq_open : Bool = false
    @eq_preset_index : Int32 = 0
    @eq_preset_label : Garnet::Entity? = nil
    @eq_bypass_label : Garnet::Entity? = nil
    @eq_preamp_slider : Garnet::Entity? = nil
    @eq_preamp_label : Garnet::Entity? = nil
    @eq_band_sliders = [] of Garnet::Entity
    @eq_band_labels = [] of Garnet::Entity
    @last_eq_preamp : Float32 = 0_f32
    @last_eq_bands = Array(Float32).new(10, 0_f32)
    @last_eq_icon_active : Bool = false
    @playback_speed : Float64 = 1.0
    @last_chapter_title : String = ""
    @prequeued_playlist_idx : Int32? = nil
    @prequeued_session : MediaSession? = nil
    @audio_button : Garnet::Entity? = nil
    @subtitle_button : Garnet::Entity? = nil
    @audio_popup : Garnet::Entity? = nil
    @subtitle_popup : Garnet::Entity? = nil

    # Track synced UI values
    @last_scrubber_val : Float32 = 0_f32
    @last_volume_val : Float32 = 0.85_f32
    @last_playing_icon : Bool = false
    @last_muted_icon : Bool = false
    @last_shuffle_icon : Bool = false
    @last_repeat_icon : RepeatMode = RepeatMode::None
    @last_playlist_icon : Bool = false
    @last_overlay_visible : Bool = true
    @pending_open_paths = Deque(String).new
    @prefetch_lock = Atomic(Int32).new(0)
    @prefetched_presets = Deque(Milkdrop::Preset).new
    @prefetch_stop = Atomic(Bool).new(false)
    @prefetch_ctx : Fiber::ExecutionContext::Isolated? = nil
    @vis_cycle_timer : Float64 = 0.0
    @vis_loaded_first_online : Bool = false

    @context_menu_popup : Garnet::Entity? = nil
    @tooltip_popup : Garnet::Entity? = nil
    @hovered_playlist_idx : Int32? = nil
    @cover_art_cache = {} of String => Garnet::Graphics::Texture?
    @last_screen_width : Float32 = 1280_f32
    @last_screen_height : Float32 = 720_f32
    @last_stage_click_at : Time::Instant? = nil
    @last_stage_click_pos : Tuple(Float32, Float32) = {0_f32, 0_f32}
    @last_playlist_click_at : Time::Instant? = nil
    @last_playlist_click_idx : Int32 = -1
    @title_revision : UInt64 = 0_u64
    @current_title_text : String = "Kino Player"
    @title_label : Garnet::Entity? = nil
    @playlist_header_label : Garnet::Entity? = nil

    ACTIVE_ACCENT = Garnet::Color.new(0.28_f32, 0.64_f32, 1.0_f32, 1.0_f32)
    DIM_ICON      = Garnet::Color.new(0.72_f32, 0.76_f32, 0.82_f32, 0.9_f32)

    def initialize(
      @session : MediaSession? = nil,
      @family : Garnet::Text::FontFamily = Garnet::Text.system_family,
      *,
      @start_fullscreen : Bool = false,
      enable_audio_device : Bool = true,
      @fixed_output_resolution : {Int32, Int32}? = nil,
      @fixed_subtitle_resolution : {Int32, Int32}? = nil,
      @hardware : Bool = true,
      @subtitle_backend : Kino::Subtitle::Renderer::Backend = Kino::Subtitle::Renderer::Backend::Auto,
      @gpu_renderer : Garnet::Graphics::DrawingRenderer? = nil,
    )
      @audio_output = AudioOutput.new(@session) if enable_audio_device
      if s = @session
        @last_volume_val = s.volume
        @last_playing_icon = s.playing?
        @last_muted_icon = s.muted?
        idx = @playlist.add(s.path, duration: s.duration)
        @playlist.select(idx)
      end
    end

    def queue_open_file(path : String) : Nil
      @pending_open_paths << path
    end

    def toggle_playlist_panel : Bool
      self.playlist_open = !@playlist_open
    end

    def playlist_open=(open : Bool) : Bool
      return open if @playlist_open == open
      if open && @eq_open
        @eq_open = false
        @eq_panel.try { |panel| panel << Garnet::UI::Shown.new(false) }
      end
      @playlist_open = open
      unless open
        dismiss_context_menu!
        hide_playlist_tooltip!
      end
      @playlist_panel.try { |panel| panel << Garnet::UI::Shown.new(@playlist_open) }
      @overlay.wake
      open
    end

    # Opens a video, audio, subtitle, or M3U8 playlist file.
    def open_media(path : String, *, external_subtitle_path : String? = nil, add_to_playlist : Bool = true) : Bool
      ext = File.extname(path).downcase.lstrip('.')
      if SUBTITLE_EXTENSIONS.includes?(ext)
        return open_subtitle(path)
      end
      if PLAYLIST_EXTENSIONS.includes?(ext)
        return open_m3u8(path)
      end
      if PRESET_EXTENSIONS.includes?(ext)
        @visualizer.load_file(path)
        return true
      end

      if add_to_playlist
        existing = @playlist.items.index { |it| it.path == path }
        idx = existing || @playlist.add(path)
        @playlist.select(idx)
      end

      load_session_for(path, external_subtitle_path: external_subtitle_path)
    end

    # Opens an M3U/M3U8 playlist file and starts playing its first entry.
    def open_m3u8(path : String) : Bool
      count = @playlist.load_m3u8(path, replace: true)
      return false if count == 0
      self.playlist_open = true
      play_playlist_index(0)
    rescue ex
      STDERR.puts "Failed to open playlist #{path}: #{ex.message}"
      false
    end

    def save_m3u8(path : String) : Bool
      @playlist.save_m3u8(path)
      true
    rescue ex
      STDERR.puts "Failed to save playlist #{path}: #{ex.message}"
      false
    end

    def play_playlist_index(index : Int32) : Bool
      item = @playlist.select(index)
      return false unless item
      load_session_for(item.path)
    end

    def play_next_track : Bool
      if item = @playlist.next_track
        return load_session_for(item.path)
      end
      false
    end

    def play_prev_track : Bool
      if item = @playlist.prev_track
        return load_session_for(item.path)
      end
      false
    end

    def open_subtitle(path : String) : Bool
      session = @session
      return false unless session
      if session.add_external_subtitle(path)
        rebuild_track_menus!
        @overlay.wake
        true
      else
        false
      end
    end

    def build(world : Garnet::World) : Nil
      @world = world
      root, bar = build_ui
      @ui_root = root
      @overlay_bar = bar

      world.add_plugin(Garnet::UI::Plugin.new(root, Garnet::UI::Theme.dark, navigation: :none))
      world.adopt(root)

      if @gpu_renderer
        @visualizer.auto_cycle = false
        start_preset_prefetcher!
      end

      world.schedule.add(:startup, name: "kino_player.startup") do |w, _|
        if @start_fullscreen
          if window = w.resource?(Garnet::App::Window)
            window.mode = Garnet::App::Window::Mode::Borderless
          end
        end
        @audio_output.try(&.start)
      end

      world.schedule.add(:update, name: "kino_player.update") do |w, dt|
        step_player(w, dt.to_f64)
      end

      world.schedule.add(:prepare_render, -10, name: "kino_player.draw_video") do |w, _|
        draw_stage(w)
      end
    end

    def close(world : Garnet::World) : Nil
      @prefetch_stop.set(true)
      if gpu = @gpu_renderer
        @visualizer.release_gpu(gpu)
      end
      @audio_output.try(&.stop)
      @session.try(&.close)
      @session = nil
    end

    private def with_prefetch_lock(&)
      while @prefetch_lock.compare_and_set(0, 1)[1] == false
        Intrinsics.pause
      end
      begin
        yield
      ensure
        @prefetch_lock.set(0)
      end
    end

    private def start_preset_prefetcher! : Nil
      return if @prefetch_ctx
      ctx = Fiber::ExecutionContext::Isolated.new("milkdrop-prefetch") do
        begin
          cache_dir = File.join(ENV["HOME"]? || "/tmp", ".cache", "milkdrop")
          repo = Milkdrop::Repository.new(cache_dir: cache_dir)
          iter = repo.each_preset(Milkdrop::Repository::CREAM_OF_THE_CROP, shuffle: true, loop: true)
          until @prefetch_stop.get
            need_more = with_prefetch_lock { @prefetched_presets.size < 8 }
            if need_more
              nxt = iter.next
              if nxt.is_a?(Milkdrop::Preset)
                with_prefetch_lock { @prefetched_presets << nxt }
              else
                break
              end
            else
              sleep 0.2.seconds
            end
          end
        rescue ex
          STDERR.puts "MilkDrop online preset prefetcher warning: #{ex.message}"
        end
      end
      @prefetch_ctx = ctx
    end

    private def advance_visualizer_preset! : Nil
      nxt = with_prefetch_lock { @prefetched_presets.shift? }
      if nxt
        @visualizer.load_preset(nxt, replace: true)
        @vis_cycle_timer = 0.0
        STDERR.puts "MilkDrop preset: #{nxt.name}"
      else
        @visualizer.next_preset
        @vis_cycle_timer = 0.0
      end
    end

    def self.format_time(seconds : Float64) : String
      total = {seconds.round.to_i, 0}.max
      hrs = total // 3600
      mins = (total % 3600) // 60
      secs = total % 60
      if hrs > 0
        "%d:%02d:%02d" % {hrs, mins, secs}
      else
        "%02d:%02d" % {mins, secs}
      end
    end

    private def load_session_for(path : String, *, external_subtitle_path : String? = nil) : Bool
      prev_vol = @session.try(&.volume) || @last_volume_val
      prev_muted = @session.try(&.muted?) || false

      new_session = MediaSession.new(
        path,
        external_subtitle_path: external_subtitle_path,
        hardware: @hardware,
        subtitle_backend: @subtitle_backend,
        video_output_size: @fixed_output_resolution,
        subtitle_output_size: @fixed_subtitle_resolution || @fixed_output_resolution,
      )
      new_session.volume = prev_vol
      new_session.toggle_mute if prev_muted && !new_session.muted?
      new_session.playback_speed = @playback_speed

      clear_prequeued_session!
      old = @session
      @session = new_session
      @audio_output.try { |ao| ao.session = new_session }
      old.try(&.close)

      @last_scrubber_val = 0_f32
      rebuild_scrubber_range!
      rebuild_track_menus!
      @empty_prompt.try { |p| p << Garnet::UI::Shown.new(false) }
      @overlay.wake

      if item = @playlist.current_item
        sub = item.artist.empty? ? "" : " — #{item.artist}"
        @current_title_text = "#{item.display_title}#{sub}"
      else
        stem = File.basename(path, File.extname(path))
        @current_title_text = stem.empty? ? File.basename(path) : stem
      end
      @title_revision &+= 1
      @title_label.try { |lbl| lbl << Garnet::UI::LabelText.new(@current_title_text) }

      suffix = new_session.audio_only? ? " (Audio)" : ""
      @on_title_change.try(&.call("Kino Player — #{File.basename(path)}#{suffix}"))
      true
    rescue ex
      STDERR.puts "Failed to open #{path}: #{ex.message}"
      false
    end

    private def build_ui : {Garnet::Entity, Garnet::Entity}
      # Horizontal split root: [Left: Video Stage + Bottom Bar] | [Right: Collapsible Playlist Panel]
      root = Garnet::UI::Widgets.panel(
        Garnet::UI::Style.new(
          Garnet::Layout::Style.new(
            direction: Garnet::Layout::Direction::Row,
            align: Garnet::Layout::Align::Stretch,
          )
        )
      )

      bar_bg = Garnet::Color.new(0.06_f32, 0.07_f32, 0.09_f32, 0.84_f32)
      bar_border = Garnet::UI::Border.new(1_f32, Garnet::Color.new(1_f32, 1_f32, 1_f32, 0.14_f32))
      panel_bg = bar_bg
      panel_border = Garnet::UI::Border.new(1_f32, Garnet::Color.new(1_f32, 1_f32, 1_f32, 0.14_f32))

      bar : Garnet::Entity? = nil
      Garnet::UI.build(root, @family, text_size: 13_f32) do |gui|
        # Left pane: Top title overlay + Video/Visualizer stage + auto-hiding bottom control bar
        gui.column(grow: 1, justify: :end, align: :stretch) do |left|
          title_strip = left.row(
            height: 38_f32,
            padding: 8_f32,
            align: :center,
            justify: :center,
            box: Garnet::UI::BoxStyle.new(fill: Garnet::Color.new(0.04_f32, 0.05_f32, 0.07_f32, 0.42_f32)),
          ) do |tb|
            @title_label = tb.label(@current_title_text, size: 13_f32, color: Garnet::Color.new(0.95_f32, 0.96_f32, 0.98_f32, 0.92_f32))
          end
          @title_bar = title_strip

          stage = left.column(grow: 1, justify: :center, align: :center) do |st|
            prompt_box = Garnet::UI::BoxStyle.new(
              fill: Garnet::Color.new(0.08_f32, 0.09_f32, 0.12_f32, 0.78_f32),
              radius: 14_f32,
              border: bar_border,
            )
            prompt = st.column(padding: 24_f32, gap: 10_f32, align: :center, box: prompt_box) do |p|
              p.label("Kino Player", size: 22_f32, color: Garnet::Color::WHITE)
              p.label("File → Open Media… (⌘O) or drop video / audio / M3U8 files", size: 13_f32, color: Garnet::Color.new(0.75_f32, 0.80_f32, 0.88_f32, 1_f32))
              p.button("Open File…", height: 34_f32, padding: 14_f32) do |event|
                event.defer do
                  MacMenu.push_action(MacMenu::Action::OpenMedia)
                  nil
                end
              end
            end
            prompt << Garnet::UI::Shown.new(@session.nil?)
            @empty_prompt = prompt
          end
          left.on(stage, :click) do |event|
            cx = event.x
            cy = event.y
            event.defer do
              now = Time.instant
              prev_t = @last_stage_click_at
              prev_x, prev_y = @last_stage_click_pos
              if prev_t && (now - prev_t).total_seconds <= 0.35 && (cx - prev_x).abs <= 16_f32 && (cy - prev_y).abs <= 16_f32
                @last_stage_click_at = nil
                if window = @world.try(&.resource?(Garnet::App::Window))
                  window.mode = window.mode.windowed? ? Garnet::App::Window::Mode::Borderless : Garnet::App::Window::Mode::Windowed
                end
              else
                @last_stage_click_at = now
                @last_stage_click_pos = {cx, cy}
              end
              @overlay.wake
              nil
            end
          end

          bar = left.column(
            padding: 12_f32,
            gap: 8_f32,
            margin: 16_f32,
            box: Garnet::UI::BoxStyle.new(fill: bar_bg, radius: 12_f32, border: bar_border),
          ) do |col|
            # Row 1: Timeline scrubber + live timecode
            col.row(gap: 10_f32, align: :center) do |row|
              row.label(size: 12_f32, width: 52_f32) { PlayerPlugin.format_time(@session.try(&.current_time) || 0.0) }

              dur = @session.try(&.duration) || 0.0
              init_frac = dur > 0.0 ? ((@session.try(&.current_time) || 0.0) / dur).clamp(0.0, 1.0).to_f32 : 0_f32
              @scrubber = row.slider(
                init_frac,
                minimum: 0_f32,
                maximum: 1_f32,
                grow: 1,
                height: 22_f32,
              )

              row.label(size: 12_f32, width: 52_f32) { PlayerPlugin.format_time(@session.try(&.duration) || 0.0) }
            end

            # Row 2: Graphical icon controls
            icon_btn_bg = Garnet::Color.new(1_f32, 1_f32, 1_f32, 0.08_f32)
            icon_btn_border = Garnet::UI::Border.new(1_f32, Garnet::Color.new(1_f32, 1_f32, 1_f32, 0.12_f32))
            icon_btn_box = Garnet::UI::BoxStyle.new(fill: icon_btn_bg, radius: 8_f32, border: icon_btn_border)
            play_btn_box = Garnet::UI::BoxStyle.new(
              fill: Garnet::Color.new(0.20_f32, 0.52_f32, 0.88_f32, 0.95_f32),
              radius: 19_f32,
            )

            col.row(gap: 6_f32, align: :center) do |row|
              # Previous track
              prev_btn = row.button(nil, width: 32_f32, height: 32_f32, padding: 8_f32, box: icon_btn_box) do |event|
                event.defer do
                  play_prev_track
                  @overlay.wake
                  nil
                end
              end
              prev_btn << Garnet::UI::Icon.new(Icons::PREV_TRACK, Garnet::Color::WHITE)

              # Rewind (-10s)
              rw_btn = row.button(nil, width: 32_f32, height: 32_f32, padding: 8_f32, box: icon_btn_box) do |event|
                event.defer do
                  @session.try(&.seek_relative(-SEEK_STEP_SECONDS))
                  @overlay.wake
                  nil
                end
              end
              rw_btn << Garnet::UI::Icon.new(Icons::REWIND, Garnet::Color::WHITE)

              # Play / Pause primary circular button
              play_btn = row.button(nil, width: 38_f32, height: 38_f32, padding: 9_f32, box: play_btn_box) do |event|
                event.defer do
                  if s = @session
                    s.toggle_play_pause
                  elsif !@playlist.empty?
                    play_playlist_index(0)
                  else
                    MacMenu.push_action(MacMenu::Action::OpenMedia)
                  end
                  @overlay.wake
                  nil
                end
              end
              play_btn << Garnet::UI::Icon.new((@session.try(&.playing?) || false) ? Icons::PAUSE : Icons::PLAY, Garnet::Color::WHITE)
              @play_button = play_btn

              # Fast-Forward (+10s)
              ff_btn = row.button(nil, width: 32_f32, height: 32_f32, padding: 8_f32, box: icon_btn_box) do |event|
                event.defer do
                  @session.try(&.seek_relative(SEEK_STEP_SECONDS))
                  @overlay.wake
                  nil
                end
              end
              ff_btn << Garnet::UI::Icon.new(Icons::FAST_FORWARD, Garnet::Color::WHITE)

              # Next track
              next_btn = row.button(nil, width: 32_f32, height: 32_f32, padding: 8_f32, box: icon_btn_box) do |event|
                event.defer do
                  play_next_track
                  @overlay.wake
                  nil
                end
              end
              next_btn << Garnet::UI::Icon.new(Icons::NEXT_TRACK, Garnet::Color::WHITE)

              row.spacer

              # Shuffle toggle
              shuf_btn = row.button(nil, width: 32_f32, height: 32_f32, padding: 7_f32, box: icon_btn_box) do |event|
                event.defer do
                  @playlist.toggle_shuffle
                  @overlay.wake
                  nil
                end
              end
              shuf_btn << Garnet::UI::Icon.new(Icons::SHUFFLE, DIM_ICON)
              @shuffle_button = shuf_btn

              # Repeat None / All / One toggle
              rep_btn = row.button(nil, width: 32_f32, height: 32_f32, padding: 7_f32, box: icon_btn_box) do |event|
                event.defer do
                  @playlist.cycle_repeat
                  @overlay.wake
                  nil
                end
              end
              rep_btn << Garnet::UI::Icon.new(Icons::REPEAT, DIM_ICON)
              @repeat_button = rep_btn

              # Volume mute/unmute + slider
              mute_btn = row.button(nil, width: 32_f32, height: 32_f32, padding: 7_f32, box: icon_btn_box) do |event|
                event.defer do
                  @session.try(&.toggle_mute)
                  @overlay.wake
                  nil
                end
              end
              mute_btn << Garnet::UI::Icon.new((@session.try(&.muted?) || false) ? Icons::VOLUME_MUTED : Icons::VOLUME, Garnet::Color::WHITE)
              @mute_button = mute_btn

              @volume_slider = row.slider(
                @session.try(&.volume) || @last_volume_val,
                minimum: 0_f32,
                maximum: 1_f32,
                width: 88_f32,
                height: 22_f32,
              )

              # Equalizer popover toggle button
              eq_btn = row.button(nil, width: 32_f32, height: 32_f32, padding: 7_f32, box: icon_btn_box) do |event|
                event.defer do
                  toggle_eq_panel
                  @overlay.wake
                  nil
                end
              end
              eq_btn << Garnet::UI::Icon.new(Icons::EQUALIZER, DIM_ICON)
              @eq_button = eq_btn

              # Audio track dropdown button
              audio_btn = row.button(nil, width: 32_f32, height: 32_f32, padding: 7_f32, box: icon_btn_box)
              audio_btn << Garnet::UI::Icon.new(Icons::AUDIO_TRACK, Garnet::Color::WHITE)
              audio_btn[Garnet::UI::Interactive].state.on(:click) do |event|
                event.defer do
                  if pop = @audio_popup
                    pop << Garnet::UI::Shown.new(!(pop[Garnet::UI::Shown]?.try(&.value) || false))
                  end
                  @overlay.wake
                  nil
                end
              end
              @audio_button = audio_btn

              # Subtitle dropdown button
              sub_btn = row.button(nil, width: 32_f32, height: 32_f32, padding: 7_f32, box: icon_btn_box)
              sub_btn << Garnet::UI::Icon.new(Icons::SUBTITLES, Garnet::Color::WHITE)
              sub_btn[Garnet::UI::Interactive].state.on(:click) do |event|
                event.defer do
                  if pop = @subtitle_popup
                    pop << Garnet::UI::Shown.new(!(pop[Garnet::UI::Shown]?.try(&.value) || false))
                  end
                  @overlay.wake
                  nil
                end
              end
              @subtitle_button = sub_btn

              # Playlist panel toggle button
              pl_btn = row.button(nil, width: 32_f32, height: 32_f32, padding: 7_f32, box: icon_btn_box) do |event|
                event.defer do
                  toggle_playlist_panel
                  nil
                end
              end
              pl_btn << Garnet::UI::Icon.new(Icons::PLAYLIST, DIM_ICON)
              @playlist_button = pl_btn
            end
          end
        end

        # Right pane: Collapsible Playlist Panel (edge-to-edge single-line rows, live drag-reorder, right-click menu)
        pl_panel = gui.column(
          width: PLAYLIST_PANEL_WIDTH,
          min_height: 0_f32,
          padding: 0_f32,
          gap: 0_f32,
          box: Garnet::UI::BoxStyle.new(fill: panel_bg, left: panel_border),
        ) do |panel|
          hdr_border = Garnet::UI::Border.new(1_f32, Garnet::Color.new(1_f32, 1_f32, 1_f32, 0.10_f32))
          panel.row(
            height: 38_f32,
            padding_left: 12_f32,
            padding_right: 8_f32,
            padding_top: 0_f32,
            padding_bottom: 0_f32,
            gap: 6_f32,
            align: :center,
            box: Garnet::UI::BoxStyle.new(bottom: hdr_border),
          ) do |hdr|
            @playlist_header_label = hdr.label("Playlist (#{@playlist.size})", size: 13_f32, color: Garnet::Color::WHITE)
            hdr.spacer
            hdr.button("×", width: 22_f32, height: 22_f32, padding: 0_f32, align: :center, justify: :center, size: 13_f32) do |event|
              event.defer { self.playlist_open = false; nil }
            end
          end

          scroll_ent = panel.scroll(grow: 1, basis: 0_f32, min_height: 0_f32) do |scroll|
            host = scroll.panel(
              style: Garnet::UI::Style.new(
                layout: Garnet::Layout::Style.new(
                  width: Garnet::Layout::Length.percent(100_f32),
                  height: Garnet::Layout::Length.points(0_f32),
                  shrink: 0_f32,
                )
              )
            )
            @playlist_list_host = host
          end
          @playlist_scroll = scroll_ent
        end
        pl_panel << Garnet::UI::Shown.new(@playlist_open)
        @playlist_panel = pl_panel
      end

      @ui_root = root
      build_eq_panel!(root)
      rebuild_track_menus!

      bar_entity = bar || raise "Overlay bar was not created"
      bar_entity << Garnet::UI::Shown.new(true)
      {root, bar_entity}
    end

    private def rebuild_scrubber_range! : Nil
      scrubber = @scrubber
      return unless scrubber
      scrubber << Garnet::UI::Amount.new(0_f32)
      @last_scrubber_val = 0_f32
    end

    private def rebuild_track_menus! : Nil
      root = @ui_root
      return unless root

      if old_a = @audio_popup
        old_a << Garnet::UI::Shown.new(false)
        root.delete(old_a)
        @audio_popup = nil
      end
      if old_s = @subtitle_popup
        old_s << Garnet::UI::Shown.new(false)
        root.delete(old_s)
        @subtitle_popup = nil
      end

      if audio_btn = @audio_button
        labels = @session.try(&.audio_dropdown_labels) || ["Audio: None"]
        actions = labels.map_with_index do |txt, idx|
          Garnet::UI::MenuAction.new(
            Garnet::UI::Label.new(txt, @family, 12_f32, Garnet::Color::WHITE),
            -> { @session.try(&.select_audio_track(idx)); @overlay.wake; nil },
          )
        end
        @audio_popup = Garnet::UI::Widgets.menu(root, audio_btn, actions, width: 240_f32)
      end

      if sub_btn = @subtitle_button
        labels = @session.try(&.subtitle_dropdown_labels) || ["Sub: Off"]
        actions = labels.map_with_index do |txt, idx|
          Garnet::UI::MenuAction.new(
            Garnet::UI::Label.new(txt, @family, 12_f32, Garnet::Color::WHITE),
            -> { @session.try(&.select_subtitle_track(idx - 1)); @overlay.wake; nil },
          )
        end
        @subtitle_popup = Garnet::UI::Widgets.menu(root, sub_btn, actions, width: 240_f32)
      end
    end

    private def step_player(world : Garnet::World, dt : Float64) : Nil
      @last_dt = dt
      handle_menu_actions(world)
      handle_pending_open_paths

      # Automatically stream through the 9,795 shuffled Cream of the Crop presets
      # only while the visualizer is actually shown (idle or audio-only playback).
      showing_visualizer = @session.nil? || @session.not_nil!.audio_only?
      if @gpu_renderer && showing_visualizer
        if !@vis_loaded_first_online
          if first = with_prefetch_lock { @prefetched_presets.shift? }
            @vis_loaded_first_online = true
            @visualizer.load_preset(first, replace: true)
            @vis_cycle_timer = 0.0
            STDERR.puts "MilkDrop preset: #{first.name}"
          end
        else
          @vis_cycle_timer += dt
          if @vis_cycle_timer >= 20.0
            advance_visualizer_preset!
          end
        end
      end

      handle_keyboard(world)
      sync_controls_from_ui

      if s = @session
        was_ended = s.ended?
        s.advance(dt)
        maybe_prequeue_next_track(s)
        if promoted = @audio_output.try(&.take_promoted_session)
          promote_prequeued_session!(promoted)
        elsif !was_ended && s.ended?
          handle_track_ended(s)
        end
        if cur = @session
          if cur.audio_only?
            cur.analyzer.analyze(dt)
            @visualizer.update(dt, cur.analyzer) unless @gpu_renderer
          end
        end
      else
        @idle_analyzer.analyze(dt)
        @visualizer.update(dt, @idle_analyzer) unless @gpu_renderer
      end

      @audio_output.try(&.pump)
      rebuild_playlist_rows! if @playlist.revision != @playlist_built_revision
      update_playlist_drag(world, dt)
      sync_ui_from_session
      update_overlay_visibility(world, dt)
    end

    private def rebuild_playlist_rows! : Nil
      @playlist_header_label.try { |lbl| lbl << Garnet::UI::LabelText.new("Playlist (#{@playlist.size})") }
      host = @playlist_list_host
      return unless host
      @playlist_built_revision = @playlist.revision
      hide_playlist_tooltip!

      # Clear old row entities
      @playlist_row_entities.each do |ent|
        host.delete(ent)
        ent.kill! unless ent.dead?
      end
      @playlist_row_entities.clear
      @playlist_row_ys.clear
      @drag_candidate_idx = nil
      @drag_active = false
      @drag_source_idx = -1
      @drag_target_idx = -1

      total_h = @playlist.size.to_f32 * PLAYLIST_ROW_HEIGHT
      host << Garnet::UI::Style.new(
        layout: Garnet::Layout::Style.new(
          width: Garnet::Layout::Length.percent(100_f32),
          height: Garnet::Layout::Length.points(total_h),
          shrink: 0_f32,
        )
      )

      divider = Garnet::UI::Border.new(1_f32, Garnet::Color.new(1_f32, 1_f32, 1_f32, 0.07_f32))
      avail_w = PLAYLIST_PANEL_WIDTH - 24_f32

      @playlist.items.each_with_index do |item, idx|
        is_active = idx == @playlist.current_index
        row_bg = is_active ? Garnet::Color.new(0.16_f32, 0.38_f32, 0.66_f32, 0.58_f32) : Garnet::Color.new(0_f32, 0_f32, 0_f32, 0_f32)
        row_box = Garnet::UI::BoxStyle.new(fill: row_bg, bottom: divider)
        row_y = idx.to_f32 * PLAYLIST_ROW_HEIGHT

        row_ent = Garnet::UI::Widgets.panel(
          Garnet::UI::Style.new(
            layout: Garnet::Layout::Style.new(
              width: Garnet::Layout::Length.percent(100_f32),
              height: Garnet::Layout::Length.points(PLAYLIST_ROW_HEIGHT),
              absolute: true,
              x: 0_f32,
              y: row_y,
              shrink: 0_f32,
            ),
            clip: true,
          )
        )
        row_ent << row_box
        row_ent << Garnet::UI::Interactive.new
        row_ent << Garnet::UI::CursorHint.new(hover: Garnet::UI::CursorShape::Hand, drag: Garnet::UI::CursorShape::Move)

        title_str = "#{idx + 1}. #{item.display_title}"
        sub_str = item.display_subtitle
        sub_color = is_active ? Garnet::Color.new(0.80_f32, 0.87_f32, 0.96_f32, 0.85_f32) : Garnet::Color.new(0.62_f32, 0.66_f32, 0.74_f32, 0.78_f32)

        build_single_line_row_text(row_ent, title_str, sub_str, sub_color, avail_w)

        state = row_ent[Garnet::UI::Interactive].state
        state.on(:hover_enter) do |event|
          event.defer do
            show_playlist_tooltip(idx) unless @drag_active || @context_menu_popup
            nil
          end
        end
        state.on(:hover_leave) do |event|
          event.defer do
            hide_playlist_tooltip! if @hovered_playlist_idx == idx
            nil
          end
        end
        state.on(:pointer_down) do |event|
          py = event.y
          local_y = event.local_position.try(&.[1]) || (PLAYLIST_ROW_HEIGHT * 0.5_f32)
          event.defer do
            hide_playlist_tooltip!
            @drag_candidate_idx = idx
            @drag_active = false
            @drag_source_idx = idx
            @drag_target_idx = idx
            @drag_start_y = py
            @drag_pointer_y = py
            @drag_grab_offset = local_y.clamp(0_f32, PLAYLIST_ROW_HEIGHT)
            @drag_current_y = idx.to_f32 * PLAYLIST_ROW_HEIGHT
            nil
          end
        end
        state.on(:pointer_move) do |event|
          py = event.y
          event.defer do
            if @drag_candidate_idx == idx
              @drag_pointer_y = py
              if !@drag_active && (py - @drag_start_y).abs >= 4_f32
                @drag_active = true
                dismiss_context_menu!
                hide_playlist_tooltip!
                if dragged = @playlist_row_entities[idx]?
                  dragged << Garnet::Scene::Components::Z.new(-0.5_f32)
                  drag_border = Garnet::UI::Border.new(1_f32, Garnet::Color.new(0.45_f32, 0.78_f32, 1.0_f32, 0.85_f32))
                  dragged << Garnet::UI::BoxStyle.new(
                    fill: Garnet::Color.new(0.18_f32, 0.32_f32, 0.54_f32, 0.94_f32),
                    top: drag_border,
                    bottom: drag_border,
                  )
                end
              end
            end
            nil
          end
        end
        state.on(:pointer_up) do |event|
          py = event.y
          event.defer do
            if @drag_candidate_idx == idx
              @drag_pointer_y = py
              finish_playlist_drag!(idx)
            end
            nil
          end
        end
        state.on(:pointer_cancel) do |event|
          event.defer do
            if @drag_candidate_idx == idx
              finish_playlist_drag!(idx, cancel: true)
            end
            nil
          end
        end
        state.on(:context_menu) do |event|
          event.prevent_default
          mx = event.x
          my = event.y
          event.defer do
            hide_playlist_tooltip!
            show_playlist_context_menu(idx, mx, my)
            nil
          end
        end

        host << row_ent
        @playlist_row_entities << row_ent
        @playlist_row_ys << row_y
      end
    end

    private def build_single_line_row_text(
      row_ent : Garnet::Entity,
      title_str : String,
      sub_str : String,
      sub_color : Garnet::Color,
      available_width : Float32,
    ) : Nil
      title_size = 12.5_f32
      sub_size = 11.5_f32
      gap_px = sub_str.empty? ? 0_f32 : 8_f32
      line_h = 18_f32
      top_pad = (PLAYLIST_ROW_HEIGHT - line_h) * 0.5_f32

      title_w = Garnet::Text::Paragraph.layout(
        title_str,
        @family,
        Garnet::Text::ParagraphStyle.new(title_size, 1_000_000_f32),
      ).width
      sub_w = sub_str.empty? ? 0_f32 : Garnet::Text::Paragraph.layout(
        sub_str,
        @family,
        Garnet::Text::ParagraphStyle.new(sub_size, 1_000_000_f32),
      ).width

      clip_box = Garnet::UI::Widgets.panel(
        Garnet::UI::Style.new(
          layout: Garnet::Layout::Style.new(
            width: Garnet::Layout::Length.points(available_width),
            height: Garnet::Layout::Length.points(line_h),
            absolute: true,
            x: 12_f32,
            y: top_pad,
          ),
          clip: true,
        )
      )

      title_lbl = Garnet::UI::Widgets.label(
        Garnet::UI::Label.new(title_str, @family, title_size, Garnet::Color::WHITE),
        Garnet::UI::Style.new(
          layout: Garnet::Layout::Style.new(
            width: Garnet::Layout::Length.points(title_w + 4_f32),
            height: Garnet::Layout::Length.points(line_h),
            absolute: true,
            x: 0_f32,
            y: 0_f32,
          )
        ),
      )
      clip_box << title_lbl

      unless sub_str.empty?
        sub_lbl = Garnet::UI::Widgets.label(
          Garnet::UI::Label.new(sub_str, @family, sub_size, sub_color),
          Garnet::UI::Style.new(
            layout: Garnet::Layout::Style.new(
              width: Garnet::Layout::Length.points(sub_w + 4_f32),
              height: Garnet::Layout::Length.points(line_h),
              absolute: true,
              x: title_w + gap_px,
              y: 1_f32,
            )
          ),
        )
        clip_box << sub_lbl
      end

      row_ent << clip_box
    end

    private def cover_art_texture(path : String) : Garnet::Graphics::Texture?
      return @cover_art_cache[path] if @cover_art_cache.has_key?(path)
      if @cover_art_cache.size >= 64
        if first_key = @cover_art_cache.first_key?
          if old_tex = @cover_art_cache.delete(first_key)
            @gpu_renderer.try(&.release(old_tex))
          end
        end
      end

      tex = if raw = MetadataReader.read_cover_art(path)
              if rgba = CoverArtDecoder.decode_rgba(raw, 128)
                Garnet::Graphics::Texture.new(Garnet::Graphics::Image.new(128, 128, rgba))
              end
            end
      @cover_art_cache[path] = tex
      tex
    end

    private def hide_playlist_tooltip! : Nil
      @hovered_playlist_idx = nil
      if old = @tooltip_popup
        old << Garnet::UI::Shown.new(false)
        @ui_root.try(&.delete(old))
        old.kill! unless old.dead?
        @tooltip_popup = nil
      end
    end

    private def show_playlist_tooltip(index : Int32) : Nil
      root = @ui_root
      return unless root && @playlist_open
      item = @playlist.items[index]?
      return unless item

      hide_playlist_tooltip!
      @hovered_playlist_idx = index

      art_tex = cover_art_texture(item.path)
      art_size = 64_f32
      text_w = 224_f32
      tip_w = art_tex ? (art_size + 12_f32 + text_w + 20_f32) : (text_w + 20_f32)

      scroll_ent = @playlist_scroll
      scroll_top = scroll_ent.try(&.[Garnet::UI::Box]?.try(&.rect.y)) || 38_f32
      scroll_off = scroll_ent.try(&.[Garnet::UI::Scroll]?.try(&.position.offset)) || 0_f32
      row_screen_y = scroll_top + (index.to_f32 * PLAYLIST_ROW_HEIGHT) - scroll_off

      tip_x = {@last_screen_width - PLAYLIST_PANEL_WIDTH - tip_w - 8_f32, 8_f32}.max
      tip_y = row_screen_y.clamp(44_f32, {@last_screen_height - 108_f32, 44_f32}.max)

      tip_bg = Garnet::Color.new(0.09_f32, 0.10_f32, 0.14_f32, 0.96_f32)
      tip_border = Garnet::UI::Border.new(1_f32, Garnet::Color.new(1_f32, 1_f32, 1_f32, 0.18_f32))
      tip_box = Garnet::UI::BoxStyle.new(fill: tip_bg, border: tip_border, radius: 8_f32)

      tip = Garnet::UI::Widgets.panel(
        Garnet::UI::Style.new(
          layout: Garnet::Layout::Style.new(
            direction: Garnet::Layout::Direction::Row,
            align: Garnet::Layout::Align::Center,
            width: Garnet::Layout::Length.points(tip_w),
            padding: 10_f32,
            gap: 12_f32,
            absolute: true,
            x: tip_x,
            y: tip_y,
          )
        )
      )
      tip << tip_box
      tip << Garnet::UI::Shown.new(true)

      if tex = art_tex
        linear = Garnet::Graphics::Sampler.new(Garnet::Graphics::Filter::Linear)
        art_drawing = Garnet::Graphics::Drawing.record do |canvas|
          canvas.scale(art_size, art_size)
          canvas.draw_mesh(
            Garnet::Graphics::Drawing::QUAD,
            Garnet::Graphics::Material.new(Garnet::Graphics::TextureRegion.new(tex), linear),
          )
        end
        art_pic = Garnet::UI::Widgets.picture(
          art_drawing,
          Garnet::UI::Style.new(
            layout: Garnet::Layout::Style.new(
              width: Garnet::Layout::Length.points(art_size),
              height: Garnet::Layout::Length.points(art_size),
              shrink: 0_f32,
            ),
            clip: true,
          ),
        )
        art_pic << Garnet::UI::BoxStyle.new(radius: 5_f32)
        tip << art_pic
      end

      Garnet::UI.build(tip, @family, text_size: 12_f32) do |t|
        t.column(width: text_w, gap: 3_f32) do |info|
          info.label(item.display_title, size: 13_f32, color: Garnet::Color::WHITE)
          unless item.artist.empty?
            info.label(item.artist, size: 11.5_f32, color: Garnet::Color.new(0.78_f32, 0.82_f32, 0.90_f32, 0.95_f32))
          end
          unless item.album.empty?
            info.label(item.album, size: 11_f32, color: Garnet::Color.new(0.60_f32, 0.65_f32, 0.74_f32, 0.90_f32))
          end
          if item.artist.empty? && item.album.empty?
            info.label(item.display_subtitle, size: 11_f32, color: Garnet::Color.new(0.60_f32, 0.65_f32, 0.74_f32, 0.90_f32))
          end
        end
      end

      Garnet::UI::Widgets.portal(root, tip)
      @tooltip_popup = tip
    end

    private def finish_playlist_drag!(cand : Int32, *, cancel : Bool = false) : Nil
      was_active = @drag_active
      src = @drag_source_idx
      dst = @drag_target_idx
      @drag_candidate_idx = nil
      @drag_active = false
      @drag_source_idx = -1
      @drag_target_idx = -1

      if cancel
        @playlist_built_revision = UInt64::MAX if was_active
        return
      end

      if was_active
        @last_playlist_click_at = nil
        @last_playlist_click_idx = -1
        if src != dst && src >= 0 && dst >= 0
          @playlist.move(src, dst)
        else
          @playlist_built_revision = UInt64::MAX
        end
      else
        # Require double-click on a playlist entry to start playing it (avoids interfering with drag)
        now = Time.instant
        prev_t = @last_playlist_click_at
        if prev_t && @last_playlist_click_idx == cand && (now - prev_t).total_seconds <= 0.38
          @last_playlist_click_at = nil
          @last_playlist_click_idx = -1
          play_playlist_index(cand)
        else
          @last_playlist_click_at = now
          @last_playlist_click_idx = cand
        end
      end
    end

    private def update_playlist_drag(world : Garnet::World, dt : Float64) : Nil
      return unless @playlist_open && @drag_active && !@playlist_row_entities.empty?

      scroll_ent = @playlist_scroll
      scroll_top = scroll_ent.try(&.[Garnet::UI::Box]?.try(&.rect.y)) || 38_f32
      scroll_off = scroll_ent.try(&.[Garnet::UI::Scroll]?.try(&.position.offset)) || 0_f32
      list_y = @drag_pointer_y - scroll_top + scroll_off
      max_y = {@playlist_row_entities.size - 1, 0}.max.to_f32 * PLAYLIST_ROW_HEIGHT
      @drag_current_y = (list_y - @drag_grab_offset).clamp(0_f32, max_y)

      # Nearest gap based on which side has more space (midpoint crossing)
      @drag_target_idx = ((@drag_current_y + PLAYLIST_ROW_HEIGHT * 0.5_f32) / PLAYLIST_ROW_HEIGHT)
        .floor.to_i.clamp(0, {@playlist_row_entities.size - 1, 0}.max)

      # Position dragged row directly under pointer and snap surrounding rows smoothly into gaps
      lerp_t = {dt * 18.0, 1.0}.min.to_f32
      @playlist_row_entities.each_with_index do |ent, i|
        next if ent.dead?
        target_y = if i == @drag_source_idx
                     @drag_current_y
                   elsif @drag_source_idx < @drag_target_idx && i > @drag_source_idx && i <= @drag_target_idx
                     (i - 1).to_f32 * PLAYLIST_ROW_HEIGHT
                   elsif @drag_source_idx > @drag_target_idx && i >= @drag_target_idx && i < @drag_source_idx
                     (i + 1).to_f32 * PLAYLIST_ROW_HEIGHT
                   else
                     i.to_f32 * PLAYLIST_ROW_HEIGHT
                   end

        new_y = if i == @drag_source_idx
                  target_y
                else
                  cur = @playlist_row_ys[i]
                  diff = target_y - cur
                  diff.abs < 0.25_f32 ? target_y : cur + diff * lerp_t
                end
        @playlist_row_ys[i] = new_y
        style = ent[Garnet::UI::Style]
        if (style.layout.y - new_y).abs > 0.1_f32
          ent << style.with_layout(style.layout.with_position(x: 0_f32, y: new_y))
        end
      end
    end

    private def dismiss_context_menu! : Nil
      if old = @context_menu_popup
        old << Garnet::UI::Shown.new(false)
        @ui_root.try(&.delete(old))
        @context_menu_popup = nil
      end
    end

    private def show_playlist_context_menu(index : Int32, x : Float32, y : Float32) : Nil
      root = @ui_root
      return unless root
      return if index < 0 || index >= @playlist.size

      dismiss_context_menu!

      menu_w = 172_f32
      menu_h = 68_f32
      px = x.clamp(8_f32, {@last_screen_width - menu_w - 8_f32, 8_f32}.max)
      py = y.clamp(8_f32, {@last_screen_height - menu_h - 8_f32, 8_f32}.max)

      menu_bg = Garnet::Color.new(0.11_f32, 0.12_f32, 0.16_f32, 0.98_f32)
      menu_border = Garnet::UI::Border.new(1_f32, Garnet::Color.new(1_f32, 1_f32, 1_f32, 0.18_f32))
      menu_box = Garnet::UI::BoxStyle.new(fill: menu_bg, border: menu_border, radius: 7_f32)

      menu = Garnet::UI::Widgets.panel(
        Garnet::UI::Style.new(
          layout: Garnet::Layout::Style.new(
            width: Garnet::Layout::Length.points(menu_w),
            padding: 4_f32,
            gap: 2_f32,
            absolute: true,
            x: px,
            y: py,
          )
        )
      )
      menu << menu_box
      menu << Garnet::UI::Popover.new
      menu << Garnet::UI::Modal.new
      menu << Garnet::UI::Semantics.new(Garnet::UI::Role::Menu)
      menu << Garnet::UI::Shown.new(true)
      menu << Garnet::UI::Dismissible.new { dismiss_context_menu!; nil }

      Garnet::UI.build(menu, @family, text_size: 12_f32) do |m|
        m.button("Play", height: 28_f32, size: 12_f32) do |ev|
          ev.defer do
            dismiss_context_menu!
            play_playlist_index(index)
            nil
          end
        end
        m.button("Remove from Playlist", height: 28_f32, size: 12_f32, color: Garnet::Color.new(1.0_f32, 0.48_f32, 0.48_f32, 1.0_f32)) do |ev|
          ev.defer do
            dismiss_context_menu!
            @playlist.remove_at(index)
            nil
          end
        end
      end

      Garnet::UI::Widgets.portal(root, menu)
      @context_menu_popup = menu
    end

    private def handle_pending_open_paths : Nil
      return if @pending_open_paths.empty?
      paths = [] of String
      while p = @pending_open_paths.shift?
        paths << p
      end

      if paths.size == 1
        open_media(paths[0])
      else
        first_idx : Int32? = nil
        paths.each do |p|
          ext = File.extname(p).downcase.lstrip('.')
          if SUBTITLE_EXTENSIONS.includes?(ext)
            open_subtitle(p)
          elsif PLAYLIST_EXTENSIONS.includes?(ext)
            open_m3u8(p)
          else
            idx = @playlist.add(p)
            first_idx ||= idx
          end
        end
        if idx = first_idx
          play_playlist_index(idx)
        end
      end
    end

    private def handle_track_ended(finished : MediaSession) : Nil
      if @playlist.repeat_mode.one?
        finished.seek(0.0)
        finished.play
        return
      end

      if next_item = @playlist.advance_on_end
        load_session_for(next_item.path)
      end
    end

    private def handle_menu_actions(world : Garnet::World) : Nil
      MacMenu.drain_actions do |action|
        case action
        in .open_media?
          paths = MacMenu.open_files_dialog("Open Video, Audio, or Playlist", MEDIA_EXTENSIONS, multiple: true)
          paths.each { |p| @pending_open_paths << p }
        in .open_subtitle?
          if path = MacMenu.open_file_dialog("Open Subtitle File", SUBTITLE_EXTENSIONS)
            open_subtitle(path)
          end
        in .add_to_playlist?
          paths = MacMenu.open_files_dialog("Add Media to Playlist", MEDIA_EXTENSIONS, multiple: true)
          first_added : Int32? = nil
          paths.each do |p|
            ext = File.extname(p).downcase.lstrip('.')
            if PLAYLIST_EXTENSIONS.includes?(ext)
              @playlist.load_m3u8(p, replace: false)
            else
              idx = @playlist.add(p)
              first_added ||= idx
            end
          end
          if @session.nil? && (idx = first_added)
            play_playlist_index(idx)
          end
        in .open_playlist?
          if path = MacMenu.open_file_dialog("Open M3U8 Playlist", PLAYLIST_EXTENSIONS)
            open_m3u8(path)
          end
        in .save_playlist?
          if path = MacMenu.save_file_dialog("Save M3U8 Playlist", "playlist.m3u8", PLAYLIST_EXTENSIONS)
            save_m3u8(path)
          end
        in .clear_playlist?
          dismiss_context_menu!
          @playlist.clear
        in .toggle_playlist?
          toggle_playlist_panel
        in .toggle_play_pause?
          @session.try(&.toggle_play_pause)
          @overlay.wake
        in .prev_track?
          play_prev_track
          @overlay.wake
        in .next_track?
          play_next_track
          @overlay.wake
        in .seek_backward?
          @session.try(&.seek_relative(-SEEK_STEP_SECONDS))
          @overlay.wake
        in .seek_forward?
          @session.try(&.seek_relative(SEEK_STEP_SECONDS))
          @overlay.wake
        in .toggle_shuffle?
          @playlist.toggle_shuffle
          @overlay.wake
        in .cycle_repeat?
          @playlist.cycle_repeat
          @overlay.wake
        in .next_visualizer?
          advance_visualizer_preset!
          @overlay.wake
        in .open_milk_preset?
          if path = MacMenu.open_file_dialog("Open MilkDrop Preset (.milk)", PRESET_EXTENSIONS)
            begin
              @visualizer.load_file(path)
              @vis_cycle_timer = 0.0
            rescue ex
              STDERR.puts "Failed to load .milk preset #{path}: #{ex.message}"
            end
          end
        in .fetch_online_preset?
          advance_visualizer_preset!
          @overlay.wake
        in .toggle_fullscreen?
          if window = world.resource?(Garnet::App::Window)
            window.mode = window.mode.windowed? ? Garnet::App::Window::Mode::Borderless : Garnet::App::Window::Mode::Windowed
          end
          @overlay.wake
        in .toggle_equalizer?
          toggle_eq_panel
          @overlay.wake
        in .eq_preset_flat?         then apply_eq_preset(Kino::DSP::GraphicEQ::Preset::Flat)
        in .eq_preset_bass_boost?   then apply_eq_preset(Kino::DSP::GraphicEQ::Preset::BassBoost)
        in .eq_preset_vocal?        then apply_eq_preset(Kino::DSP::GraphicEQ::Preset::Vocal)
        in .eq_preset_rock?         then apply_eq_preset(Kino::DSP::GraphicEQ::Preset::Rock)
        in .eq_preset_electronic?   then apply_eq_preset(Kino::DSP::GraphicEQ::Preset::Electronic)
        in .eq_preset_classical?    then apply_eq_preset(Kino::DSP::GraphicEQ::Preset::Classical)
        in .eq_preset_jazz?         then apply_eq_preset(Kino::DSP::GraphicEQ::Preset::Jazz)
        in .eq_preset_pop?          then apply_eq_preset(Kino::DSP::GraphicEQ::Preset::Pop)
        in .eq_preset_treble_boost? then apply_eq_preset(Kino::DSP::GraphicEQ::Preset::TrebleBoost)
        in .eq_preset_loudness?     then apply_eq_preset(Kino::DSP::GraphicEQ::Preset::Loudness)
        in .replay_gain_off?
          @audio_output.try { |ao| ao.replay_gain.mode = Kino::DSP::ReplayGain::Mode::Off }
          MacMenu.set_replay_gain_checked(MacMenu::Action::ReplayGainOff)
        in .replay_gain_track?
          @audio_output.try { |ao| ao.replay_gain.mode = Kino::DSP::ReplayGain::Mode::Track }
          MacMenu.set_replay_gain_checked(MacMenu::Action::ReplayGainTrack)
        in .replay_gain_album?
          @audio_output.try { |ao| ao.replay_gain.mode = Kino::DSP::ReplayGain::Mode::Album }
          MacMenu.set_replay_gain_checked(MacMenu::Action::ReplayGainAlbum)
        in .transition_off?
          @audio_output.try { |ao| ao.gapless = false; ao.crossfade_seconds = 0.0 }
          MacMenu.set_transition_checked(MacMenu::Action::TransitionOff)
        in .transition_gapless?
          @audio_output.try { |ao| ao.gapless = true; ao.crossfade_seconds = 0.0 }
          MacMenu.set_transition_checked(MacMenu::Action::TransitionGapless)
        in .transition_crossfade2s?
          @audio_output.try { |ao| ao.gapless = true; ao.crossfade_seconds = 2.0 }
          MacMenu.set_transition_checked(MacMenu::Action::TransitionCrossfade2s)
        in .transition_crossfade4s?
          @audio_output.try { |ao| ao.gapless = true; ao.crossfade_seconds = 4.0 }
          MacMenu.set_transition_checked(MacMenu::Action::TransitionCrossfade4s)
        in .transition_crossfade6s?
          @audio_output.try { |ao| ao.gapless = true; ao.crossfade_seconds = 6.0 }
          MacMenu.set_transition_checked(MacMenu::Action::TransitionCrossfade6s)
        in .speed050? then set_playback_speed(0.5)
        in .speed075? then set_playback_speed(0.75)
        in .speed100? then set_playback_speed(1.0)
        in .speed125? then set_playback_speed(1.25)
        in .speed150? then set_playback_speed(1.5)
        in .speed200? then set_playback_speed(2.0)
        in .prev_chapter?
          @session.try(&.prev_chapter)
          @overlay.wake
        in .next_chapter?
          @session.try(&.next_chapter)
          @overlay.wake
        in .quit?
          world.exit
        end
      end
    end

    private def handle_keyboard(world : Garnet::World) : Nil
      devices = world.resource?(Garnet::Input::Devices)
      return unless devices

      kb = devices.keyboard
      if kb.pressed?(Garnet::Input::Key::Space)
        @session.try(&.toggle_play_pause)
        @overlay.wake
      elsif kb.pressed?(Garnet::Input::Key::Left)
        @session.try(&.seek_relative(-SEEK_STEP_SECONDS))
        @overlay.wake
      elsif kb.pressed?(Garnet::Input::Key::Right)
        @session.try(&.seek_relative(SEEK_STEP_SECONDS))
        @overlay.wake
      elsif kb.pressed?(Garnet::Input::Key::Up)
        if s = @session
          s.volume = s.volume + 0.05_f32
        end
        @overlay.wake
      elsif kb.pressed?(Garnet::Input::Key::Down)
        if s = @session
          s.volume = s.volume - 0.05_f32
        end
        @overlay.wake
      elsif kb.pressed?(Garnet::Input::Key::M)
        @session.try(&.toggle_mute)
        @overlay.wake
      elsif kb.pressed?(Garnet::Input::Key::V)
        advance_visualizer_preset!
        @overlay.wake
      elsif kb.pressed?(Garnet::Input::Key::L)
        toggle_playlist_panel
      elsif kb.pressed?(Garnet::Input::Key::E)
        toggle_eq_panel
        @overlay.wake
      elsif kb.pressed?(Garnet::Input::Key::LeftBracket)
        set_playback_speed((@playback_speed - 0.25).clamp(0.5, 2.0))
        @overlay.wake
      elsif kb.pressed?(Garnet::Input::Key::RightBracket)
        set_playback_speed((@playback_speed + 0.25).clamp(0.5, 2.0))
        @overlay.wake
      elsif kb.pressed?(Garnet::Input::Key::C)
        @session.try(&.next_chapter)
        @overlay.wake
      elsif kb.pressed?(Garnet::Input::Key::F)
        if window = world.resource?(Garnet::App::Window)
          window.mode = window.mode.windowed? ? Garnet::App::Window::Mode::Borderless : Garnet::App::Window::Mode::Windowed
        end
        @overlay.wake
      elsif kb.pressed?(Garnet::Input::Key::Escape)
        if @context_menu_popup
          dismiss_context_menu!
        elsif @eq_open
          toggle_eq_panel
        elsif window = world.resource?(Garnet::App::Window)
          if !window.mode.windowed?
            window.mode = Garnet::App::Window::Mode::Windowed
          end
        end
      end
    end

    private def sync_controls_from_ui : Nil
      if s = @session
        if scrubber = @scrubber
          if amount = scrubber[Garnet::UI::Amount]?
            frac = amount.value.clamp(0_f32, 1_f32)
            dur = s.duration
            if dur > 0.0 && (frac - @last_scrubber_val).abs > 0.002_f32
              s.seek(frac.to_f64 * dur)
              @last_scrubber_val = (s.current_time / dur).clamp(0.0, 1.0).to_f32
              @overlay.wake
            end
          end
        end

        if vol_slider = @volume_slider
          if amount = vol_slider[Garnet::UI::Amount]?
            val = amount.value
            if (val - @last_volume_val).abs > 0.005_f32
              s.volume = val
              @last_volume_val = s.volume
              @overlay.wake
            end
          end
        end
      end

      sync_eq_from_ui if @eq_open
    end

    private def sync_ui_from_session : Nil
      s = @session
      dur = s ? s.duration : 0.0
      cur_frac = (s && dur > 0.0) ? (s.current_time / dur).clamp(0.0, 1.0).to_f32 : 0_f32
      if scrubber = @scrubber
        if (cur_frac - @last_scrubber_val).abs > 0.0005_f32
          scrubber << Garnet::UI::Amount.new(cur_frac)
          @last_scrubber_val = cur_frac
        end
      end

      eff_vol = s ? s.effective_volume : @last_volume_val
      if vol_slider = @volume_slider
        if (eff_vol - @last_volume_val).abs > 0.005_f32
          vol_slider << Garnet::UI::Amount.new(eff_vol)
          @last_volume_val = eff_vol
        end
      end

      is_playing = s ? s.playing? : false
      if is_playing != @last_playing_icon
        @last_playing_icon = is_playing
        if btn = @play_button
          btn << Garnet::UI::Icon.new(is_playing ? Icons::PAUSE : Icons::PLAY, Garnet::Color::WHITE)
        end
      end

      is_muted = s ? (s.muted? || s.volume <= 0.001_f32) : false
      if is_muted != @last_muted_icon
        @last_muted_icon = is_muted
        if btn = @mute_button
          btn << Garnet::UI::Icon.new(is_muted ? Icons::VOLUME_MUTED : Icons::VOLUME, Garnet::Color::WHITE)
        end
      end

      if @playlist.shuffle? != @last_shuffle_icon
        @last_shuffle_icon = @playlist.shuffle?
        if btn = @shuffle_button
          btn << Garnet::UI::Icon.new(Icons::SHUFFLE, @last_shuffle_icon ? ACTIVE_ACCENT : DIM_ICON)
        end
      end

      if @playlist.repeat_mode != @last_repeat_icon
        @last_repeat_icon = @playlist.repeat_mode
        if btn = @repeat_button
          case @last_repeat_icon
          in .none?
            btn << Garnet::UI::Icon.new(Icons::REPEAT, DIM_ICON)
          in .all?
            btn << Garnet::UI::Icon.new(Icons::REPEAT, ACTIVE_ACCENT)
          in .one?
            btn << Garnet::UI::Icon.new(Icons::REPEAT_ONE, ACTIVE_ACCENT)
          end
        end
      end

      if @playlist_open != @last_playlist_icon
        @last_playlist_icon = @playlist_open
        if btn = @playlist_button
          btn << Garnet::UI::Icon.new(Icons::PLAYLIST, @last_playlist_icon ? ACTIVE_ACCENT : DIM_ICON)
        end
      end

      eq_active = @eq_open || (@audio_output.try { |ao| !ao.eq.bypassed? && (ao.eq.preamp_db.abs > 0.1 || ao.eq.gains_db.any? { |g| g.abs > 0.1 }) } || false)
      if eq_active != @last_eq_icon_active
        @last_eq_icon_active = eq_active
        @eq_button.try { |btn| btn << Garnet::UI::Icon.new(Icons::EQUALIZER, eq_active ? ACTIVE_ACCENT : DIM_ICON) }
      end

      # Reflect active chapter or non-1x speed in the titlebar when present
      ch_title = s.try(&.current_chapter).try(&.title) || ""
      if ch_title != @last_chapter_title
        @last_chapter_title = ch_title
        refresh_title_label!
      end
    end

    private def update_overlay_visibility(world : Garnet::World, dt : Float64) : Nil
      devices = world.resource?(Garnet::Input::Devices)
      screen = world.resource?(Garnet::Scene::Screen)
      mx = devices ? devices.mouse.x : -1_f32
      my = devices ? devices.mouse.y : -1_f32
      screen_h = screen ? screen.height : 720_f32

      pointer_over_bar = my >= (screen_h - BAR_HEIGHT - 24_f32) && my >= 0_f32
      dropdown_open = any_popover_open?
      is_playing = @session.try(&.playing?) || false

      visible = @overlay.update(
        dt,
        mx,
        my,
        playing: is_playing,
        pointer_over_controls: pointer_over_bar,
        dropdown_open: dropdown_open,
      )

      if visible != @last_overlay_visible
        @last_overlay_visible = visible
        @overlay_bar.try { |bar| bar << Garnet::UI::Shown.new(visible) }
        @title_bar.try { |tb| tb << Garnet::UI::Shown.new(visible) }
      end
    end

    private def any_popover_open? : Bool
      root = @ui_root
      return false unless root
      root.children.any? do |child|
        child[Garnet::UI::Popover]? && (child[Garnet::UI::Shown]?.try(&.value) || false)
      end
    end

    private def draw_stage(world : Garnet::World) : Nil
      screen = world.resource?(Garnet::Scene::Screen)
      queue = world.resource?(Garnet::Scene::RenderQueue)
      return unless screen && queue && screen.visible?

      full_w = screen.width
      sh = screen.height
      @last_screen_width = full_w
      @last_screen_height = sh
      # Render full-width edge-to-edge so the translucent top bar and right-side drawer float over the stage.
      stage_w = full_w
      @last_video_area_width = stage_w
      linear_sampler = Garnet::Graphics::Sampler.new(Garnet::Graphics::Filter::Linear)

      session = @session
      if session && !session.audio_only? && (ft = session.frame_texture)
        vw = {session.width.to_f32, 1_f32}.max
        vh = {session.height.to_f32, 1_f32}.max
        scale = {stage_w / vw, sh / vh}.min
        dw = vw * scale
        dh = vh * scale
        dx = (stage_w - dw) * 0.5_f32
        dy = (sh - dh) * 0.5_f32

        phys_w = (dw * screen.scale).round.to_i
        phys_h = (dh * screen.scale).round.to_i
        target_vw, target_vh = @fixed_output_resolution || {phys_w, phys_h}
        target_sw, target_sh = @fixed_subtitle_resolution || {target_vw, target_vh}
        session.set_output_resolution(target_vw, target_vh, subtitle_w: target_sw, subtitle_h: target_sh)

        drawing = Garnet::Graphics::Drawing.record do |canvas|
          canvas.save do
            canvas.scale(full_w, sh)
            bg_mat = Garnet::Graphics::Material.new(
              Garnet::Graphics::TextureRegion.new(Garnet::Graphics::Drawing.white),
              tint: Garnet::Color::BLACK,
            )
            canvas.draw_mesh(Garnet::Graphics::Drawing::QUAD, bg_mat)
          end

          canvas.save do
            canvas.translate(dx, dy)
            canvas.scale(dw, dh)
            canvas.draw_mesh(Garnet::Graphics::Drawing::QUAD, ft.material)
          end

          draw_subtitles_overlay(canvas, session, dx, dy, dw, dh, linear_sampler)
        end
        queue.submit(drawing, Garnet::Scene::RenderQueue::UI - 10)
      else
        phys_w = (stage_w * screen.scale).round.to_i
        phys_h = (sh * screen.scale).round.to_i
        if session
          session.set_output_resolution(phys_w, phys_h)
        end

        vis_mat = if gpu = @gpu_renderer
                    vis_w, vis_h = @fixed_output_resolution || {phys_w, phys_h}
                    active_analyzer = session ? session.analyzer : @idle_analyzer
                    @visualizer.render_gpu(gpu, vis_w, vis_h, @last_dt, active_analyzer)
                  else
                    vis_w, vis_h = @fixed_output_resolution || {stage_w.round.to_i.clamp(64, 1440), sh.round.to_i.clamp(64, 900)}
                    @visualizer.resize(vis_w, vis_h)
                    @visualizer.material
                  end

        drawing = Garnet::Graphics::Drawing.record do |canvas|
          canvas.save do
            canvas.scale(full_w, sh)
            bg_mat = Garnet::Graphics::Material.new(
              Garnet::Graphics::TextureRegion.new(Garnet::Graphics::Drawing.white),
              tint: Garnet::Color::BLACK,
            )
            canvas.draw_mesh(Garnet::Graphics::Drawing::QUAD, bg_mat)
          end

          canvas.save do
            canvas.scale(stage_w, sh)
            canvas.draw_mesh(Garnet::Graphics::Drawing::QUAD, vis_mat)
          end

          if session
            draw_subtitles_overlay(canvas, session, 0_f32, 0_f32, stage_w, sh, linear_sampler)
          end
        end
        queue.submit(drawing, Garnet::Scene::RenderQueue::UI - 10)
      end

      draw_chapter_ticks(queue)
    end

    EQ_PRESETS = [
      Kino::DSP::GraphicEQ::Preset::Flat,
      Kino::DSP::GraphicEQ::Preset::BassBoost,
      Kino::DSP::GraphicEQ::Preset::Vocal,
      Kino::DSP::GraphicEQ::Preset::Rock,
      Kino::DSP::GraphicEQ::Preset::Electronic,
      Kino::DSP::GraphicEQ::Preset::Classical,
      Kino::DSP::GraphicEQ::Preset::Jazz,
      Kino::DSP::GraphicEQ::Preset::Pop,
      Kino::DSP::GraphicEQ::Preset::TrebleBoost,
      Kino::DSP::GraphicEQ::Preset::Loudness,
    ]

    EQ_BAND_LABELS = ["31", "62", "125", "250", "500", "1k", "2k", "4k", "8k", "16k"]

    private def build_eq_panel!(root : Garnet::Entity) : Nil
      panel_bg = Garnet::Color.new(0.06_f32, 0.07_f32, 0.09_f32, 0.84_f32)
      panel_border = Garnet::UI::Border.new(1_f32, Garnet::Color.new(1_f32, 1_f32, 1_f32, 0.14_f32))
      hdr_border = Garnet::UI::Border.new(1_f32, Garnet::Color.new(1_f32, 1_f32, 1_f32, 0.10_f32))
      chip_box = Garnet::UI::BoxStyle.new(
        fill: Garnet::Color.new(1_f32, 1_f32, 1_f32, 0.08_f32),
        radius: 6_f32,
        border: Garnet::UI::Border.new(1_f32, Garnet::Color.new(1_f32, 1_f32, 1_f32, 0.12_f32)),
      )

      root_builder = Garnet::UI::Builder.new(root, @family, text_size: 12_f32, text_color: Garnet::Color::WHITE)
      panel = root_builder.column(
        width: PLAYLIST_PANEL_WIDTH,
        min_height: 0_f32,
        padding: 0_f32,
        gap: 0_f32,
        box: Garnet::UI::BoxStyle.new(fill: panel_bg, left: panel_border),
      ) do |builder|
        # Header bar identical to the playlist panel (38pt height + bottom divider + "×" close button)
        builder.row(
          height: 38_f32,
          padding_left: 12_f32,
          padding_right: 8_f32,
          padding_top: 0_f32,
          padding_bottom: 0_f32,
          gap: 6_f32,
          align: :center,
          box: Garnet::UI::BoxStyle.new(bottom: hdr_border),
        ) do |hdr|
          hdr.label("Equalizer", size: 13_f32, color: Garnet::Color::WHITE)
          hdr.spacer
          hdr.button("×", width: 22_f32, height: 22_f32, padding: 0_f32, align: :center, justify: :center, size: 13_f32) do |event|
            event.defer do
              self.eq_open = false
              @overlay.wake
              nil
            end
          end
        end

        # Body: preset/bypass/reset controls + Preamp + 10 ISO bands
        builder.column(padding: 12_f32, gap: 8_f32, grow: 1) do |body|
          body.row(gap: 6_f32, align: :center) do |bar|
            preset_btn = bar.button(nil, height: 24_f32, padding: 5_f32, box: chip_box) do |event|
              event.defer do
                cycle_eq_preset
                @overlay.wake
                nil
              end
            end
            p_lbl = Garnet::UI::Builder.new(preset_btn, @family, text_size: 11_f32, text_color: ACTIVE_ACCENT).label("Flat", size: 11_f32, color: ACTIVE_ACCENT)
            @eq_preset_label = p_lbl

            bar.spacer

            bypass_btn = bar.button(nil, height: 24_f32, padding: 5_f32, box: chip_box) do |event|
              event.defer do
                toggle_eq_bypass
                @overlay.wake
                nil
              end
            end
            b_lbl = Garnet::UI::Builder.new(bypass_btn, @family, text_size: 11_f32, text_color: Garnet::Color::WHITE).label("On", size: 11_f32, color: Garnet::Color::WHITE)
            @eq_bypass_label = b_lbl

            bar.button("Reset", height: 24_f32, padding: 5_f32, box: chip_box) do |event|
              event.defer do
                reset_eq
                @overlay.wake
                nil
              end
            end
          end

          # Preamp row
          body.row(gap: 8_f32, align: :center) do |r|
            r.label("Pre", size: 11_f32, width: 34_f32, color: DIM_ICON)
            @eq_preamp_slider = r.slider(0_f32, minimum: -12_f32, maximum: 12_f32, step: 0.5_f32, grow: 1, height: 18_f32)
            @eq_preamp_label = r.label(" 0.0 dB", size: 11_f32, width: 48_f32, color: DIM_ICON)
          end

          # 10 ISO band rows
          @eq_band_sliders.clear
          @eq_band_labels.clear
          10.times do |band|
            body.row(gap: 8_f32, align: :center) do |r|
              r.label(EQ_BAND_LABELS[band], size: 11_f32, width: 34_f32, color: DIM_ICON)
              sl = r.slider(0_f32, minimum: -12_f32, maximum: 12_f32, step: 0.5_f32, grow: 1, height: 18_f32)
              lbl = r.label(" 0.0 dB", size: 11_f32, width: 48_f32, color: DIM_ICON)
              @eq_band_sliders << sl
              @eq_band_labels << lbl
            end
          end
        end
      end

      panel << Garnet::UI::Shown.new(false)
      @eq_panel = panel
    end

    def toggle_eq_panel : Bool
      self.eq_open = !@eq_open
    end

    def eq_open=(open : Bool) : Bool
      return open if @eq_open == open
      if open && @playlist_open
        @playlist_open = false
        dismiss_context_menu!
        hide_playlist_tooltip!
        @playlist_panel.try { |panel| panel << Garnet::UI::Shown.new(false) }
      end
      @eq_open = open
      @eq_panel.try { |panel| panel << Garnet::UI::Shown.new(@eq_open) }
      sync_eq_to_ui if @eq_open
      @overlay.wake
      open
    end

    private def apply_eq_preset(preset : Kino::DSP::GraphicEQ::Preset) : Nil
      if ao = @audio_output
        ao.eq.apply_preset(preset)
        ao.eq.bypassed = false
      end
      if idx = EQ_PRESETS.index(preset)
        @eq_preset_index = idx
      end
      @eq_preset_label.try { |l| l << Garnet::UI::LabelText.new(preset.to_s) }
      @eq_bypass_label.try { |l| l << Garnet::UI::LabelText.new("On") }
      MacMenu.set_eq_preset_checked(eq_preset_menu_action(preset))
      sync_eq_to_ui
    end

    private def eq_preset_menu_action(preset : Kino::DSP::GraphicEQ::Preset) : MacMenu::Action
      case preset
      in .flat?         then MacMenu::Action::EqPresetFlat
      in .bass_boost?   then MacMenu::Action::EqPresetBassBoost
      in .vocal?        then MacMenu::Action::EqPresetVocal
      in .rock?         then MacMenu::Action::EqPresetRock
      in .electronic?   then MacMenu::Action::EqPresetElectronic
      in .classical?    then MacMenu::Action::EqPresetClassical
      in .jazz?         then MacMenu::Action::EqPresetJazz
      in .pop?          then MacMenu::Action::EqPresetPop
      in .treble_boost? then MacMenu::Action::EqPresetTrebleBoost
      in .loudness?     then MacMenu::Action::EqPresetLoudness
      end
    end

    private def cycle_eq_preset : Nil
      @eq_preset_index = (@eq_preset_index + 1) % EQ_PRESETS.size
      apply_eq_preset(EQ_PRESETS[@eq_preset_index])
    end

    private def toggle_eq_bypass : Nil
      if ao = @audio_output
        ao.eq.bypassed = !ao.eq.bypassed?
        @eq_bypass_label.try { |l| l << Garnet::UI::LabelText.new(ao.eq.bypassed? ? "Off" : "On") }
      end
    end

    private def reset_eq : Nil
      apply_eq_preset(Kino::DSP::GraphicEQ::Preset::Flat)
    end

    private def sync_eq_from_ui : Nil
      ao = @audio_output
      return unless ao
      eq = ao.eq

      if sl = @eq_preamp_slider
        if amt = sl[Garnet::UI::Amount]?
          val = amt.value
          if (val - @last_eq_preamp).abs > 0.05_f32
            @last_eq_preamp = val
            eq.preamp_db = val.to_f64
            @eq_preamp_label.try { |l| l << Garnet::UI::LabelText.new(format_db(val)) }
          end
        end
      end

      @eq_band_sliders.each_with_index do |sl, idx|
        if amt = sl[Garnet::UI::Amount]?
          val = amt.value
          if (val - @last_eq_bands[idx]).abs > 0.05_f32
            @last_eq_bands[idx] = val
            eq.set_band(idx, val.to_f64)
            @eq_band_labels[idx]?.try { |l| l << Garnet::UI::LabelText.new(format_db(val)) }
            @eq_preset_label.try { |l| l << Garnet::UI::LabelText.new("Custom") }
            MacMenu.set_eq_preset_checked(nil)
          end
        end
      end
    end

    private def sync_eq_to_ui : Nil
      ao = @audio_output
      return unless ao
      eq = ao.eq

      pre = eq.preamp_db.to_f32
      @last_eq_preamp = pre
      @eq_preamp_slider.try { |sl| sl << Garnet::UI::Amount.new(pre) }
      @eq_preamp_label.try { |l| l << Garnet::UI::LabelText.new(format_db(pre)) }

      10.times do |idx|
        g = eq.band_gain(idx).to_f32
        @last_eq_bands[idx] = g
        @eq_band_sliders[idx]?.try { |sl| sl << Garnet::UI::Amount.new(g) }
        @eq_band_labels[idx]?.try { |l| l << Garnet::UI::LabelText.new(format_db(g)) }
      end
      @eq_bypass_label.try { |l| l << Garnet::UI::LabelText.new(eq.bypassed? ? "Off" : "On") }
    end

    private def format_db(val : Float32) : String
      sign = val > 0.05_f32 ? "+" : (val < -0.05_f32 ? "" : " ")
      "#{sign}%.1f dB" % val
    end

    private def set_playback_speed(speed : Float64) : Nil
      @playback_speed = speed.clamp(0.25, 4.0)
      @session.try { |s| s.playback_speed = @playback_speed }
      speed_action = if (@playback_speed - 0.5).abs < 0.01
                       MacMenu::Action::Speed050
                     elsif (@playback_speed - 0.75).abs < 0.01
                       MacMenu::Action::Speed075
                     elsif (@playback_speed - 1.0).abs < 0.01
                       MacMenu::Action::Speed100
                     elsif (@playback_speed - 1.25).abs < 0.01
                       MacMenu::Action::Speed125
                     elsif (@playback_speed - 1.5).abs < 0.01
                       MacMenu::Action::Speed150
                     elsif (@playback_speed - 2.0).abs < 0.01
                       MacMenu::Action::Speed200
                     end
      MacMenu.set_speed_checked(speed_action)
      refresh_title_label!
    end

    private def refresh_title_label! : Nil
      base = @current_title_text
      suffix = String.build do |io|
        if !@last_chapter_title.empty?
          io << " — " << @last_chapter_title
        end
        if (@playback_speed - 1.0).abs > 0.01
          io << " [%.2gx]" % @playback_speed
        end
      end
      @title_label.try { |lbl| lbl << Garnet::UI::LabelText.new("#{base}#{suffix}") }
    end

    private def clear_prequeued_session! : Nil
      @audio_output.try(&.queue_next(nil))
      @prequeued_session.try(&.close)
      @prequeued_session = nil
      @prequeued_playlist_idx = nil
    end

    private def peek_next_playlist_index : Int32?
      return nil if @playlist.empty?
      case @playlist.repeat_mode
      in .one?
        @playlist.current_index >= 0 ? @playlist.current_index : 0
      in .all?
        return nil if @playlist.size == 0
        (@playlist.current_index + 1) % @playlist.size
      in .none?
        nxt = @playlist.current_index + 1
        nxt < @playlist.size ? nxt : nil
      end
    end

    private def maybe_prequeue_next_track(s : MediaSession) : Nil
      ao = @audio_output
      return unless ao && s.audio_only? && s.playing?
      return unless ao.gapless? || ao.crossfade_seconds > 0.0
      return if @prequeued_session || ao.has_queued_next?
      return if @playlist.shuffle? # shuffle order is randomized on advance

      dur = s.duration
      return unless dur > 0.0
      lead = {ao.crossfade_seconds + 2.5, 3.0}.max
      return unless (dur - s.current_time) <= lead

      nxt_idx = peek_next_playlist_index
      return unless nxt_idx
      item = @playlist.items[nxt_idx]?
      return unless item

      begin
        nxt_session = MediaSession.new(
          item.path,
          hardware: @hardware,
          subtitle_backend: @subtitle_backend,
          video_output_size: @fixed_output_resolution,
          subtitle_output_size: @fixed_subtitle_resolution || @fixed_output_resolution,
        )
        return unless nxt_session.audio_only?
        nxt_session.volume = s.volume
        nxt_session.toggle_mute if s.muted? && !nxt_session.muted?
        nxt_session.playback_speed = @playback_speed
        @prequeued_session = nxt_session
        @prequeued_playlist_idx = nxt_idx
        ao.queue_next(nxt_session)
      rescue
        @prequeued_session = nil
        @prequeued_playlist_idx = nil
      end
    end

    private def promote_prequeued_session!(promoted : MediaSession) : Nil
      old = @session
      @session = promoted
      if idx = @prequeued_playlist_idx
        @playlist.select(idx)
      end
      @prequeued_session = nil
      @prequeued_playlist_idx = nil
      old.try(&.close) unless old.same?(promoted)

      @last_scrubber_val = -1_f32
      @last_chapter_title = ""
      rebuild_scrubber_range!
      rebuild_track_menus!
      if item = @playlist.current_item
        sub = item.artist.empty? ? "" : " — #{item.artist}"
        @current_title_text = "#{item.display_title}#{sub}"
      else
        stem = File.basename(promoted.path, File.extname(promoted.path))
        @current_title_text = stem.empty? ? File.basename(promoted.path) : stem
      end
      @title_revision &+= 1
      refresh_title_label!
      suffix = promoted.audio_only? ? " (Audio)" : ""
      @on_title_change.try(&.call("Kino Player — #{File.basename(promoted.path)}#{suffix}"))
    end

    private def draw_chapter_ticks(queue : Garnet::Scene::RenderQueue) : Nil
      return unless @last_overlay_visible
      session = @session
      return unless session && !session.chapters.empty? && session.duration > 0.0
      scrubber = @scrubber
      return unless scrubber
      box = scrubber[Garnet::UI::Box]?
      return unless box
      rect = box.rect
      return if rect.width <= 4_f32

      dur = session.duration
      tick_mat = Garnet::Graphics::Material.new(
        Garnet::Graphics::TextureRegion.new(Garnet::Graphics::Drawing.white),
        tint: Garnet::Color.new(1_f32, 1_f32, 1_f32, 0.72_f32),
      )
      drawing = Garnet::Graphics::Drawing.record do |canvas|
        session.chapters.each do |ch|
          next if ch.start_time <= 0.0 || ch.start_time >= dur
          frac = (ch.start_time / dur).clamp(0.0, 1.0).to_f32
          tx = rect.x + frac * rect.width - 1_f32
          ty = rect.y + (rect.height - 10_f32) * 0.5_f32
          canvas.save do
            canvas.translate(tx, ty)
            canvas.scale(2_f32, 10_f32)
            canvas.draw_mesh(Garnet::Graphics::Drawing::QUAD, tick_mat)
          end
        end
      end
      queue.submit(drawing, Garnet::Scene::RenderQueue::UI + 5)
    end

    private def draw_subtitles_overlay(
      canvas : Garnet::Graphics::Recorder,
      session : MediaSession,
      dx : Float32,
      dy : Float32,
      dw : Float32,
      dh : Float32,
      linear_sampler : Garnet::Graphics::Sampler,
    ) : Nil
      if (sub_tex = session.subtitle_streaming_texture) && (rect = session.subtitle_rect)
        sx, sy, sub_w, sub_h = rect
        sub_scale_x = dw / {session.subtitle_output_width.to_f32, 1_f32}.max
        sub_scale_y = dh / {session.subtitle_output_height.to_f32, 1_f32}.max
        canvas.save do
          canvas.translate(dx + sx.to_f32 * sub_scale_x, dy + sy.to_f32 * sub_scale_y)
          canvas.scale(sub_w.to_f32 * sub_scale_x, sub_h.to_f32 * sub_scale_y)
          sub_mat = Garnet::Graphics::Material.new(sub_tex.region, linear_sampler)
          canvas.draw_mesh(Garnet::Graphics::Drawing::QUAD, sub_mat)
        end
      end
    end
  end
end
