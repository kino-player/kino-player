require "spec"
require "file_utils"
require "../src/media_session"
require "../src/player_plugin"

private def ffmpeg_available? : Bool
  Process.run("ffmpeg", ["-version"], output: Process::Redirect::Close, error: Process::Redirect::Close).success?
rescue
  false
end

private def generate_multitrack_mkv(dir : String) : String
  srt_path = File.join(dir, "en.srt")
  File.write(srt_path, <<-SRT)
  1
  00:00:00,000 --> 00:00:02,000
  Hello from English SRT
  SRT

  ass_path = File.join(dir, "styled.ass")
  File.write(ass_path, <<-ASS)
  [Script Info]
  ScriptType: v4.00+
  PlayResX: 320
  PlayResY: 180

  [V4+ Styles]
  Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
  Style: Default,Helvetica,24,&H0000FFFF,&H000000FF,&H00000000,&H80000000,1,0,0,0,100,100,0,0,1,2,1,2,10,10,10,1

  [Events]
  Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
  Dialogue: 0,0:00:00.00,0:00:02.00,Default,,0,0,0,,{\\an8}Styled ASS Track
  ASS

  out_path = File.join(dir, "sample.mkv")
  status = Process.run(
    "ffmpeg",
    [
      "-y", "-hide_banner", "-loglevel", "error",
      "-f", "lavfi", "-i", "testsrc2=size=320x180:rate=12:duration=4",
      "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000:duration=4",
      "-f", "lavfi", "-i", "sine=frequency=880:sample_rate=48000:duration=4",
      "-i", srt_path,
      "-i", ass_path,
      "-map", "0:v", "-map", "1:a", "-map", "2:a", "-map", "3:s", "-map", "4:s",
      "-c:v", "libx264", "-pix_fmt", "yuv420p", "-profile:v", "baseline", "-g", "12",
      "-c:a:0", "aac", "-b:a:0", "96k",
      "-c:a:1", "libopus", "-b:a:1", "96k",
      "-c:s:0", "srt",
      "-c:s:1", "ass",
      "-metadata:s:a:0", "language=eng",
      "-metadata:s:a:1", "language=jpn",
      "-metadata:s:s:0", "language=eng",
      "-metadata:s:s:1", "language=jpn",
      out_path,
    ],
    output: Process::Redirect::Close,
    error: Process::Redirect::Pipe,
  )
  raise "ffmpeg failed generating multitrack MKV" unless status.success?
  out_path
end

describe KinoPlayer do
  describe KinoPlayer::OverlayController do
    it "auto-hides after idle timeout while playing and wakes on movement or pause" do
      ctrl = KinoPlayer::OverlayController.new
      ctrl.visible?.should be_true

      # Initial mouse position
      ctrl.update(0.1, 100_f32, 100_f32, playing: true, pointer_over_controls: false, dropdown_open: false).should be_true

      # Idle for 2.0s -> still visible
      ctrl.update(2.0, 100_f32, 100_f32, playing: true, pointer_over_controls: false, dropdown_open: false).should be_true

      # Idle past 2.5s -> hidden
      ctrl.update(0.6, 100_f32, 100_f32, playing: true, pointer_over_controls: false, dropdown_open: false).should be_false

      # Mouse moves -> wakes up
      ctrl.update(0.1, 110_f32, 100_f32, playing: true, pointer_over_controls: false, dropdown_open: false).should be_true

      # Stays visible while paused or while hovering controls or dropdown open
      ctrl.update(5.0, 110_f32, 100_f32, playing: false, pointer_over_controls: false, dropdown_open: false).should be_true
      ctrl.update(5.0, 110_f32, 100_f32, playing: true, pointer_over_controls: true, dropdown_open: false).should be_true
      ctrl.update(5.0, 110_f32, 100_f32, playing: true, pointer_over_controls: false, dropdown_open: true).should be_true
    end
  end

  describe KinoPlayer::PlayerPlugin do
    it "formats timecodes cleanly" do
      KinoPlayer::PlayerPlugin.format_time(0.0).should eq("00:00")
      KinoPlayer::PlayerPlugin.format_time(65.0).should eq("01:05")
      KinoPlayer::PlayerPlugin.format_time(3661.0).should eq("1:01:01")
    end
  end

  describe KinoPlayer::MediaSession do
    it "loads multi-track MKV, switches audio and subtitle tracks, renders subtitle textures, and seeks" do
      next unless ffmpeg_available?

      tmp_dir = File.tempname("kino_player_spec")
      Dir.mkdir_p(tmp_dir)
      begin
        mkv_path = generate_multitrack_mkv(tmp_dir)
        session = KinoPlayer::MediaSession.new(
          mkv_path,
          hardware: false,
          subtitle_backend: Kino::Subtitle::Renderer::Backend::Software,
        )
        begin
          session.width.should eq(320)
          session.height.should eq(180)
          session.audio_tracks.size.should eq(2)
          session.subtitle_tracks.size.should eq(2)

          # Dropdown labels include Off + both subtitle tracks
          session.subtitle_dropdown_labels.size.should eq(3)
          session.subtitle_dropdown_labels[0].should eq("Sub: Off")

          # Initial subtitle track 0 (SRT) renders a non-empty texture
          tex0 = session.last_subtitle_texture
          tex0.should_not be_nil
          tex0.not_nil!.empty?.should be_false

          # Switch to subtitle track 1 (ASS with \an8 top alignment)
          session.select_subtitle_track(1)
          session.selected_subtitle_index.should eq(1)
          tex1 = session.last_subtitle_texture
          tex1.should_not be_nil
          tex1.not_nil!.empty?.should be_false
          # \an8 top-aligned cue should be higher on screen than \an2 bottom-aligned SRT cue
          tex1.not_nil!.y.should be < tex0.not_nil!.y

          # Configuring a higher output resolution re-renders subtitles crisply at the larger size
          session.set_output_resolution(1280, 720)
          session.video_output_width.should eq(1280)
          session.subtitle_output_width.should eq(1280)
          tex_hd = session.last_subtitle_texture
          tex_hd.should_not be_nil
          tex_hd.not_nil!.width.should be > tex1.not_nil!.width

          # Disable subtitles
          session.select_subtitle_track(-1)
          session.last_subtitle_texture.should be_nil
          session.subtitle_rect.should be_nil

          # Read PCM from audio track 0 (AAC), then switch to audio track 1 (Opus)
          buf = Slice(Float32).new(1024 * 2)
          got0 = session.read_audio_frames(buf)
          got0.should be > 0

          session.select_audio_track(1).should be_true
          session.selected_audio_index.should eq(1)
          got1 = session.read_audio_frames(buf)
          got1.should be > 0

          # Seek forward and backward
          session.seek(1.0)
          session.current_time.should be_close(1.0, 0.05)
          session.seek_relative(-0.5)
          session.current_time.should be_close(0.5, 0.05)

          # Volume & mute
          session.volume = 0.5_f32
          session.effective_volume.should be_close(0.5_f32, 0.001_f32)
          session.toggle_mute
          session.effective_volume.should eq(0.0_f32)
        ensure
          session.close
        end
      ensure
        FileUtils.rm_rf(tmp_dir)
      end
    end

    it "builds and ticks PlayerPlugin inside a Garnet::World with Garnet::UI" do
      next unless ffmpeg_available?

      tmp_dir = File.tempname("kino_player_world_spec")
      Dir.mkdir_p(tmp_dir)
      begin
        mkv_path = generate_multitrack_mkv(tmp_dir)
        session = KinoPlayer::MediaSession.new(
          mkv_path,
          hardware: false,
          subtitle_backend: Kino::Subtitle::Renderer::Backend::Software,
        )
        world = Garnet::World.new
        world.add_plugin(Garnet::Input::Plugin.new)
        screen = world.resource(Garnet::Scene::Screen) { Garnet::Scene::Screen.new }
        screen.resize(1280_f32, 720_f32, scale: 1_f32)
        world.resource(Garnet::Scene::RenderQueue) { Garnet::Scene::RenderQueue.new }
        plugin = KinoPlayer::PlayerPlugin.new(
          session,
          start_fullscreen: false,
          enable_audio_device: false,
        )
        world.add_plugin(plugin)

        begin
          world.frame(1.0_f32 / 60.0_f32)
          world.frame(1.0_f32 / 60.0_f32)
          plugin.overlay.visible?.should be_true

          # Advance idle time past 2.5s while still playing -> overlay auto-hides
          world.frame(1.5_f32)
          world.frame(1.2_f32)
          session.playing?.should be_true
          plugin.overlay.visible?.should be_false
        ensure
          world.close
        end
      ensure
        FileUtils.rm_rf(tmp_dir)
      end
    end

    it "starts without a file, hot-swaps to an audio-only file, and drives the MilkDrop visualizer" do
      tmp_dir = File.tempname("kino_player_audio_viz_spec")
      Dir.mkdir_p(tmp_dir)
      begin
        # Generate a 2-second stereo WAV audio file
        wav_path = File.join(tmp_dir, "tone.wav")
        frames = 48_000 * 2
        samples = Slice(Float32).new(frames * 2) do |i|
          f = i // 2
          (Math.sin(2.0 * Math::PI * 110.0 * f / 48_000.0) * 0.7).to_f32
        end
        File.open(wav_path, "wb") { |io| Kino::WAV.encode(io, samples, sample_rate: 48_000, channels: 2) }

        world = Garnet::World.new
        world.add_plugin(Garnet::Input::Plugin.new)
        screen = world.resource(Garnet::Scene::Screen) { Garnet::Scene::Screen.new }
        screen.resize(1280_f32, 720_f32, scale: 1_f32)
        world.resource(Garnet::Scene::RenderQueue) { Garnet::Scene::RenderQueue.new }

        plugin = KinoPlayer::PlayerPlugin.new(
          nil,
          start_fullscreen: false,
          enable_audio_device: false,
          hardware: false,
          subtitle_backend: Kino::Subtitle::Renderer::Backend::Software,
        )
        world.add_plugin(plugin)

        begin
          # Tick with no media open (idle state)
          world.frame(1.0_f32 / 60.0_f32)
          plugin.session.should be_nil

          # Hot-swap to audio-only WAV file
          plugin.open_media(wav_path).should be_true
          s = plugin.session.not_nil!
          s.audio_only?.should be_true
          s.duration.should be_close(2.0, 0.05)

          # Read audio into analyzer and tick visualizer across all 4 presets
          buf = Slice(Float32).new(1024 * 2)
          s.read_audio_frames(buf).should eq(1024)
          4.times do
            world.frame(1.0_f32 / 60.0_f32)
            plugin.visualizer.next_preset
          end
          s.analyzer.bass.should be > 0.01_f32

          # Opening the right-side playlist panel reduces the video/visualizer area width
          plugin.last_video_area_width.should eq(1280_f32)
          plugin.toggle_playlist_panel.should be_true
          world.frame(1.0_f32 / 60.0_f32)
          plugin.last_video_area_width.should eq(1280_f32 - KinoPlayer::PlayerPlugin::PLAYLIST_PANEL_WIDTH)

          # Drag-to-reorder row 0 down to row 2 via pointer press/move/release
          plugin.playlist.add("/media/b.mp3", title: "Second")
          plugin.playlist.add("/media/c.mp3", title: "Third")
          world.frame(1.0_f32 / 60.0_f32)
          devices = world.resource(Garnet::Input::Devices)
          px = 1280_f32 - 100_f32
          row_h = KinoPlayer::PlayerPlugin::PLAYLIST_ROW_HEIGHT
          devices.mouse_move(px, 38_f32 + row_h * 0.5_f32)
          devices.mouse_button(Garnet::Input::MouseButton::Left, Garnet::Input::Transition::Press)
          world.frame(1.0_f32 / 60.0_f32)
          devices.mouse_move(px, 38_f32 + row_h * 2.5_f32)
          world.frame(1.0_f32 / 60.0_f32)
          devices.mouse_button(Garnet::Input::MouseButton::Left, Garnet::Input::Transition::Release)
          world.frame(1.0_f32 / 60.0_f32)
          plugin.playlist.items.map(&.title).should eq(["Second", "Third", "tone"])
        ensure
          world.close
        end
      ensure
        FileUtils.rm_rf(tmp_dir)
      end
    end
  end

  describe KinoPlayer::Playlist do
    it "parses and saves M3U8 playlists, manages items, and handles shuffle + repeat modes" do
      pl = KinoPlayer::Playlist.new(Random.new(42))
      pl.add("/media/track1.mp3", title: "Track One", duration: 180.0)
      pl.add("/media/track2.mp4", title: "Track Two", duration: 240.0)
      pl.add("/media/track3.flac", title: "Track Three", duration: 300.0)
      pl.size.should eq(3)

      # Reorder via drag-move & round-trip M3U8
      pl.move(2, 0).should be_true
      pl.items.map(&.title).should eq(["Track Three", "Track One", "Track Two"])
      pl.move(0, 1).should be_true
      pl.items.map(&.title).should eq(["Track One", "Track Three", "Track Two"])
      m3u = pl.to_m3u8
      m3u.should contain("#EXTM3U")
      m3u.should contain("#EXTINF:300,Track Three")

      pl2 = KinoPlayer::Playlist.new(Random.new(42))
      pl2.parse_m3u8(m3u).should eq(3)
      pl2.items.map(&.title).should eq(["Track One", "Track Three", "Track Two"])

      # Repeat::None advances through list then stops at end
      pl2.select(0)
      pl2.advance_on_end.not_nil!.title.should eq("Track Three")
      pl2.advance_on_end.not_nil!.title.should eq("Track Two")
      pl2.advance_on_end.should be_nil

      # Repeat::All wraps around
      pl2.cycle_repeat.should eq(KinoPlayer::RepeatMode::All)
      pl2.advance_on_end.not_nil!.title.should eq("Track One")

      # Repeat::One stays on current track
      pl2.cycle_repeat.should eq(KinoPlayer::RepeatMode::One)
      pl2.advance_on_end.not_nil!.title.should eq("Track One")
      pl2.advance_on_end.not_nil!.title.should eq("Track One")

      # Cycle back to None & test shuffle visits every item once before stopping
      pl2.cycle_repeat.should eq(KinoPlayer::RepeatMode::None)
      pl2.toggle_shuffle.should be_true
      seen = [pl2.current_item.not_nil!.title]
      while nxt = pl2.advance_on_end
        seen << nxt.title
      end
      seen.sort.should eq(["Track One", "Track Three", "Track Two"].sort)
    end
  end
end
