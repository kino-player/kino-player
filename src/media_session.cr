require "kino"
require "garnet-video"
require "kino-milkdrop"

module KinoPlayer
  # Metadata for an audio track discovered in the media container.
  record AudioTrackOption,
    index : Int32,
    label : String,
    codec : String,
    language : String,
    channels : Int32,
    sample_rate : Int32

  # Metadata for a subtitle track (embedded in container or loaded externally).
  record SubtitleTrackOption,
    index : Int32,
    label : String,
    format : Kino::Subtitle::Format,
    language : String,
    track : Kino::Subtitle::Track

  # Manages multi-track video, audio (including audio-only files), and subtitle
  # playback for a media file, plus live FFT audio analysis for visualization.
  class MediaSession
    AUDIO_SAMPLE_RATE = 48_000
    AUDIO_CHANNELS    =      2

    AUDIO_ONLY_EXTS = Set{
      ".mp3", ".flac", ".wav", ".aiff", ".aif", ".aifc", ".caf",
      ".ogg", ".oga", ".opus", ".aac", ".adts", ".ac3", ".eac3", ".ec3",
      ".dts", ".wv", ".thd", ".mlp", ".m4a", ".mka", ".wma",
      ".mod", ".xm", ".s3m", ".it", ".mid", ".midi",
      ".vgm", ".vgz", ".spc", ".nsf", ".nsfe", ".sid",
    }

    getter path : String
    getter? audio_only : Bool = false
    getter video_decoder : Kino::Video::Decoder? = nil
    getter frame_texture : Garnet::Video::FrameTexture? = nil
    getter audio_tracks : Array(AudioTrackOption)
    getter subtitle_tracks : Array(SubtitleTrackOption)
    getter selected_audio_index : Int32 = -1
    getter selected_subtitle_index : Int32 = -1 # -1 = Off
    getter current_time : Float64 = 0.0
    getter? playing : Bool = true
    getter? ended : Bool = false
    getter volume : Float32 = 0.85_f32
    getter? muted : Bool = false
    getter playback_speed : Float64 = 1.0
    getter chapters : Array(Kino::Metadata::Chapter) = [] of Kino::Metadata::Chapter
    getter replay_gain : Kino::Metadata::ReplayGain? = nil
    getter? retro_subsongs : Bool = false
    getter analyzer : Milkdrop::AudioAnalyzer = Milkdrop::AudioAnalyzer.new

    # Configurable output resolution for video and subtitles
    getter video_output_width : Int32
    getter video_output_height : Int32
    getter subtitle_output_width : Int32
    getter subtitle_output_height : Int32

    # Subtitle texture state (updated lazily when cues or output resolution change)
    getter subtitle_streaming_texture : Garnet::Graphics::StreamingTexture? = nil
    getter subtitle_rect : {Int32, Int32, Int32, Int32}? = nil
    getter last_subtitle_texture : Kino::Subtitle::Texture? = nil

    @video_io : File? = nil
    @audio_io : File? = nil
    @audio_decoder : Kino::Audio::Decoder? = nil
    @retro_decoder : (Kino::NSF::Decoder | Kino::SID::Decoder | Kino::VGM::Decoder | Kino::SPC::Decoder)? = nil
    @speed_buf : Slice(Float32) = Slice(Float32).new(16_384, 0.0_f32)
    @audio_mutex = Mutex.new
    @audio_duration : Float64 = 0.0
    @audio_eof : Bool = false
    @next_video_frame : Kino::Video::Frame? = nil
    @current_video_frame : Kino::Video::Frame? = nil
    @presented_frame_index : Int32 = -1
    @subtitle_renderer : Kino::Subtitle::Renderer
    @last_subtitle_key : String = ""
    @closed : Bool = false

    def initialize(
      @path : String,
      *,
      external_subtitle_path : String? = nil,
      hardware : Bool = true,
      subtitle_backend : Kino::Subtitle::Renderer::Backend = Kino::Subtitle::Renderer::Backend::Auto,
      video_output_size : {Int32, Int32}? = nil,
      subtitle_output_size : {Int32, Int32}? = nil,
    )
      raise ArgumentError.new("Media file not found: #{@path}") unless File.exists?(@path)

      @subtitle_renderer = Kino::Subtitle::Renderer.new(backend: subtitle_backend)

      ext = File.extname(@path).downcase
      unless AUDIO_ONLY_EXTS.includes?(ext)
        vio = File.open(@path, "rb")
        begin
          vdec = Kino::Video::Decoder.new(vio, hardware: hardware, zero_copy: hardware)
          @video_io = vio
          @video_decoder = vdec
          @audio_only = false
        rescue
          vio.close
          @audio_only = true
        end
      else
        @audio_only = true
      end

      if vdec = @video_decoder
        native_w = {vdec.width, 1}.max
        native_h = {vdec.height, 1}.max
        @video_output_width, @video_output_height = video_output_size || {native_w, native_h}
        @subtitle_output_width, @subtitle_output_height = subtitle_output_size || {@video_output_width, @video_output_height}
        @frame_texture = Garnet::Video::FrameTexture.new(native_w, native_h, gpu_yuv: true)
      else
        @video_output_width, @video_output_height = video_output_size || {1280, 720}
        @subtitle_output_width, @subtitle_output_height = subtitle_output_size || {@video_output_width, @video_output_height}
        @audio_duration = estimate_audio_duration(@path)
      end

      @audio_tracks = discover_audio_tracks(@path)
      @subtitle_tracks = discover_subtitle_tracks(@path, external_subtitle_path)

      begin
        meta = Kino::Metadata.read(@path)
        @chapters = meta.chapters
        @replay_gain = meta.replay_gain.empty? ? nil : meta.replay_gain
      rescue
      end

      if @audio_tracks.empty? && @audio_only
        codec_label = ext.lstrip('.').upcase
        codec_label = "Audio" if codec_label.empty?
        @audio_tracks << AudioTrackOption.new(0, "Audio 1: #{codec_label}", codec_label, "und", 2, AUDIO_SAMPLE_RATE)
      end

      select_audio_track(0) unless @audio_tracks.empty?
      select_subtitle_track(0) unless @subtitle_tracks.empty?

      present_video_until(0.0) unless @audio_only
      update_subtitle_texture(force: true)
    end

    def width : Int32
      @video_decoder.try(&.width) || @video_output_width
    end

    def height : Int32
      @video_decoder.try(&.height) || @video_output_height
    end

    def duration : Float64
      if vdec = @video_decoder
        vdec.duration
      else
        @audio_duration
      end
    end

    def backend_name : String
      @video_decoder.try(&.backend_name) || "MilkDrop Visualizer"
    end

    def set_output_resolution(out_w : Int32, out_h : Int32, *, subtitle_w : Int32? = nil, subtitle_h : Int32? = nil) : Nil
      w = {out_w, 1}.max
      h = {out_h, 1}.max
      sw = {subtitle_w || w, 1}.max
      sh = {subtitle_h || h, 1}.max

      sub_changed = (sw != @subtitle_output_width || sh != @subtitle_output_height)
      @video_output_width = w
      @video_output_height = h
      @subtitle_output_width = sw
      @subtitle_output_height = sh

      update_subtitle_texture(force: true) if sub_changed
    end

    def effective_volume : Float32
      @muted ? 0.0_f32 : @volume
    end

    def volume=(value : Float32) : Float32
      @volume = value.clamp(0.0_f32, 1.0_f32)
      @muted = false if @volume > 0.0_f32
      @volume
    end

    def toggle_mute : Bool
      @muted = !@muted
    end

    def playback_speed=(value : Float64) : Float64
      @playback_speed = value.clamp(0.25, 4.0)
    end

    def current_chapter : Kino::Metadata::Chapter?
      return nil if @chapters.empty?
      found : Kino::Metadata::Chapter? = nil
      @chapters.each do |ch|
        break if ch.start_time > @current_time + 0.05
        found = ch
      end
      found
    end

    def prev_chapter : Bool
      return prev_subsong if @chapters.empty? && @retro_subsongs
      return false if @chapters.empty?
      idx = -1
      @chapters.each_with_index do |ch, i|
        idx = i if ch.start_time <= @current_time - 1.5
      end
      return false if idx < 0
      seek(@chapters[idx].start_time)
      true
    end

    def next_chapter : Bool
      return next_subsong if @chapters.empty? && @retro_subsongs
      return false if @chapters.empty?
      @chapters.each do |ch|
        if ch.start_time > @current_time + 0.25
          seek(ch.start_time)
          return true
        end
      end
      false
    end

    def prev_subsong : Bool
      return false unless @retro_subsongs && @audio_tracks.size > 1
      nxt = (@selected_audio_index - 1) % @audio_tracks.size
      select_audio_track(nxt)
    end

    def next_subsong : Bool
      return false unless @retro_subsongs && @audio_tracks.size > 1
      nxt = (@selected_audio_index + 1) % @audio_tracks.size
      select_audio_track(nxt)
    end

    def play : Nil
      if @ended
        seek(0.0)
        @ended = false
      end
      @playing = true
    end

    def pause : Nil
      @playing = false
    end

    def toggle_play_pause : Bool
      if @playing
        pause
      else
        play
      end
      @playing
    end

    def seek_relative(delta_seconds : Float64) : Nil
      seek(@current_time + delta_seconds)
    end

    def seek(seconds : Float64) : Nil
      dur = duration
      target = dur > 0.0 ? seconds.clamp(0.0, dur) : {seconds, 0.0}.max
      @current_time = target
      @ended = false
      @audio_eof = false

      if vdec = @video_decoder
        @next_video_frame = nil
        @presented_frame_index = -1
        vdec.seek(target)
        present_video_until(target)
      end

      @audio_mutex.synchronize do
        if rdec = @retro_decoder
          target_frame = (target * AUDIO_SAMPLE_RATE.to_f64).round.to_i64
          begin
            rdec.seek(target_frame)
          rescue
          end
        elsif dec = @audio_decoder
          target_frame = (target * AUDIO_SAMPLE_RATE.to_f64).round.to_i64
          begin
            dec.seek(target_frame)
          rescue
          end
        end
      end

      update_subtitle_texture(force: true)
    end

    def select_audio_track(index : Int32) : Bool
      return false if index < 0 || index >= @audio_tracks.size
      return true if index == @selected_audio_index && (@audio_decoder || @retro_decoder)

      @audio_mutex.synchronize do
        if @retro_subsongs
          if rdec = @retro_decoder
            rdec.select_track(index)
            @selected_audio_index = index
            @current_time = 0.0
            @audio_eof = false
            @ended = false
            return true
          end
          ext = File.extname(@path).downcase
          begin
            rdec = case ext
                   when ".nsf", ".nsfe" then Kino::NSF::Decoder.from_file(@path, sample_rate: AUDIO_SAMPLE_RATE)
                   when ".sid"          then Kino::SID::Decoder.from_file(@path, sample_rate: AUDIO_SAMPLE_RATE)
                   when ".vgm", ".vgz"  then Kino::VGM::Decoder.from_file(@path, sample_rate: AUDIO_SAMPLE_RATE)
                   when ".spc"          then Kino::SPC::Decoder.from_file(@path, sample_rate: AUDIO_SAMPLE_RATE)
                   else                      nil
                   end
            if rdec
              rdec.select_track(index)
              @retro_decoder = rdec
              @audio_duration = rdec.duration if rdec.duration > 0.0
              @selected_audio_index = index
              @audio_eof = false
              return true
            end
          rescue
          end
        end

        @audio_io.try(&.close)
        @audio_io = nil
        @audio_decoder = nil
        @retro_decoder = nil

        io = File.open(@path, "rb")
        begin
          dec = Kino::Audio::Decoder.new(
            io,
            sample_rate: AUDIO_SAMPLE_RATE,
            channels: AUDIO_CHANNELS,
            track_index: index,
          )
          if @current_time > 0.0
            target_frame = (@current_time * AUDIO_SAMPLE_RATE.to_f64).round.to_i64
            begin
              dec.seek(target_frame)
            rescue
            end
          end
          @audio_io = io
          @audio_decoder = dec
          @selected_audio_index = index
          @audio_eof = false
          true
        rescue
          io.close
          false
        end
      end
    end

    def select_subtitle_track(index : Int32) : Nil
      if index < 0 || index >= @subtitle_tracks.size
        @selected_subtitle_index = -1
        @subtitle_rect = nil
        @last_subtitle_texture = nil
        @last_subtitle_key = ""
        return
      end

      @selected_subtitle_index = index
      update_subtitle_texture(force: true)
    end

    # Loads an external subtitle file and activates it immediately.
    def add_external_subtitle(ext_path : String) : Bool
      return false unless File.exists?(ext_path)
      track = File.open(ext_path, "rb") { |io| Kino::Subtitle.decode(io) }
      name = File.basename(ext_path)
      idx = @subtitle_tracks.size
      @subtitle_tracks << SubtitleTrackOption.new(
        idx,
        "Sub #{idx + 1}: #{name} [#{track.format}]",
        track.format,
        "ext",
        track,
      )
      select_subtitle_track(idx)
      true
    rescue
      false
    end

    def audio_dropdown_labels : Array(String)
      return ["Audio: None"] if @audio_tracks.empty?
      @audio_tracks.map(&.label)
    end

    def subtitle_dropdown_labels : Array(String)
      labels = ["Sub: Off"]
      @subtitle_tracks.each { |track| labels << track.label }
      labels
    end

    def advance(dt : Float64) : Bool
      return false if dt < 0.0 || !@playing

      @current_time += dt * @playback_speed
      dur = duration
      if (dur > 0.0 && @current_time >= dur) || (@audio_only && @audio_eof)
        @current_time = dur if dur > 0.0
        present_video_until(@current_time) unless @audio_only
        update_subtitle_texture
        @playing = false
        @ended = true
        return true
      end

      updated = @audio_only ? false : present_video_until(@current_time)
      update_subtitle_texture
      updated
    end

    def read_audio_frames(output : Slice(Float32)) : Int32
      return 0 unless @playing

      gain = effective_volume
      speed = @playback_speed
      frames = @audio_mutex.synchronize do
        if (speed - 1.0).abs <= 1e-3
          read_raw_audio_locked(output)
        else
          out_frames = output.size // AUDIO_CHANNELS
          in_frames = {(out_frames.to_f64 * speed).ceil.to_i, 1}.max
          needed = in_frames * AUDIO_CHANNELS
          @speed_buf = Slice(Float32).new(needed, 0.0_f32) if @speed_buf.size < needed
          got_in = read_raw_audio_locked(@speed_buf[0, needed])
          if got_in <= 0
            0
          else
            produced = {(got_in.to_f64 / speed).floor.to_i, out_frames}.min
            produced = 1 if produced == 0 && got_in > 0
            produced.times do |f|
              src_pos = f.to_f64 * speed
              i0 = src_pos.to_i.clamp(0, got_in - 1)
              i1 = {i0 + 1, got_in - 1}.min
              frac = (src_pos - i0).to_f32
              l = @speed_buf[i0 * 2] * (1.0_f32 - frac) + @speed_buf[i1 * 2] * frac
              r = @speed_buf[i0 * 2 + 1] * (1.0_f32 - frac) + @speed_buf[i1 * 2 + 1] * frac
              output[f * 2] = l
              output[f * 2 + 1] = r
            end
            produced
          end
        end
      end

      if frames > 0
        # Feed raw (pre-gain) PCM to analyzer so visualization stays lively even at low volume
        @analyzer.push_stereo(output, frames)
        if (gain - 1.0_f32).abs > 1e-4_f32
          samples = frames * AUDIO_CHANNELS
          samples.times { |i| output[i] *= gain }
        end
      end
      frames
    end

    private def read_raw_audio_locked(output : Slice(Float32)) : Int32
      if rdec = @retro_decoder
        begin
          got = rdec.read(output)
          @audio_eof = true if got == 0
          return got
        rescue
          return 0
        end
      end
      dec = @audio_decoder
      return 0 unless dec
      begin
        got = dec.read(output)
        @audio_eof = true if got == 0
        got
      rescue
        0
      end
    end

    def close : Nil
      return if @closed
      @closed = true
      @video_decoder.try(&.close)
      @video_io.try(&.close)
      @audio_mutex.synchronize do
        @audio_decoder = nil
        @retro_decoder = nil
        @audio_io.try(&.close)
        @audio_io = nil
      end
    end

    private def present_video_until(target_time : Float64) : Bool
      vdec = @video_decoder
      ft = @frame_texture
      return false unless vdec && ft

      latest : Kino::Video::Frame? = nil

      loop do
        candidate = @next_video_frame || vdec.read_frame
        @next_video_frame = nil
        break unless candidate

        if @presented_frame_index < 0 && latest.nil?
          latest = candidate
          break if candidate.pts + candidate.duration > target_time
        elsif candidate.pts <= target_time + 1e-6
          latest = candidate
        else
          @next_video_frame = candidate
          break
        end
      end

      if frame = latest
        return false if frame.index == @presented_frame_index
        ft.upload(frame)
        @current_video_frame = frame
        @presented_frame_index = frame.index
        return true
      end
      false
    end

    private def update_subtitle_texture(*, force : Bool = false) : Nil
      if @selected_subtitle_index < 0 || @selected_subtitle_index >= @subtitle_tracks.size
        @subtitle_rect = nil
        @last_subtitle_texture = nil
        return
      end

      opt = @subtitle_tracks[@selected_subtitle_index]
      cues = opt.track.cues_at(@current_time)
      if cues.empty?
        @subtitle_rect = nil
        @last_subtitle_texture = nil
        @last_subtitle_key = ""
        return
      end

      animated = cues.any? { |c| !c.fade.nil? || !c.move.nil? }
      key = String.build do |io|
        io << @selected_subtitle_index << ':' << @subtitle_output_width << 'x' << @subtitle_output_height << ':'
        cues.each do |c|
          io << c.start_time.round(3) << '-' << c.end_time.round(3) << ':' << c.plain_text << '|'
        end
        if animated
          io << '@' << (@current_time * 30.0).round.to_i
        end
      end

      return if !force && key == @last_subtitle_key
      @last_subtitle_key = key

      tex = @subtitle_renderer.render(
        cues,
        @subtitle_output_width,
        @subtitle_output_height,
        time: @current_time,
        play_res_x: opt.track.play_res_x,
        play_res_y: opt.track.play_res_y,
      )
      @last_subtitle_texture = tex

      unless tex && !tex.empty?
        @subtitle_rect = nil
        return
      end

      stream_tex = @subtitle_streaming_texture
      if stream_tex.nil? || stream_tex.width != tex.width || stream_tex.height != tex.height
        stream_tex = Garnet::Graphics::StreamingTexture.new(tex.width, tex.height)
        @subtitle_streaming_texture = stream_tex
      end

      stream_tex.write do |dst|
        dst.copy_from(tex.rgba)
      end
      @subtitle_rect = {tex.x, tex.y, tex.width, tex.height}
    end

    private def estimate_audio_duration(path : String) : Float64
      magic = read_magic(path)
      if mkv_magic?(magic)
        File.open(path, "rb") { |io| return Kino::MKV::Reader.new(io).duration_seconds }
      end
      if magic.size >= 8 && String.new(magic[4, 4]) == "ftyp"
        File.open(path, "rb") do |io|
          r = Kino::MP4::Reader.new(io)
          if t = r.first_audio_track
            return t.duration_seconds
          end
        end
      end
      if magic.size >= 12 && String.new(magic[0, 4]) == "RIFF" && String.new(magic[8, 4]) == "WAVE"
        File.open(path, "rb") do |io|
          dec = Kino::WAV::Decoder.new(io)
          if (tf = dec.total_frames) && dec.sample_rate > 0
            return tf.to_f64 / dec.sample_rate.to_f64
          end
        end
      end
      if magic.size >= 4 && String.new(magic[0, 4]) == "fLaC"
        File.open(path, "rb") do |io|
          dec = Kino::FLAC::Decoder.new(io)
          if (ts = dec.total_frames) && dec.sample_rate > 0
            return ts.to_f64 / dec.sample_rate.to_f64
          end
        end
      end
      # Fallback: fast ffprobe duration query if available
      out_io = IO::Memory.new
      if Process.run("ffprobe", ["-v", "error", "-show_entries", "format=duration", "-of", "default=noprint_wrappers=1:nokey=1", path], output: out_io, error: Process::Redirect::Close).success?
        return out_io.to_s.strip.to_f64? || 0.0
      end
      0.0
    rescue
      0.0
    end

    private def discover_audio_tracks(path : String) : Array(AudioTrackOption)
      tracks = [] of AudioTrackOption
      magic = read_magic(path)

      if mkv_magic?(magic)
        File.open(path, "rb") do |io|
          reader = Kino::MKV::Reader.new(io)
          reader.audio_tracks.each_with_index do |t, idx|
            lang = t.language.empty? ? "und" : t.language
            codec = short_codec_name(t.codec_id)
            name = t.name
            title = (name.nil? || name.empty?) ? lang.upcase : "#{name} (#{lang})"
            sr = t.audio.try(&.sample_rate) || 48_000
            ch = t.audio.try(&.channels) || 2
            tracks << AudioTrackOption.new(idx, "Audio #{idx + 1}: #{title} [#{codec}]", codec, lang, ch, sr)
          end
        end
      elsif magic.size >= 8 && String.new(magic[4, 4]) == "ftyp"
        begin
          File.open(path, "rb") do |io|
            reader = Kino::MP4::Reader.new(io)
            reader.audio_tracks.each_with_index do |t, idx|
              lang = t.language.empty? ? "und" : t.language
              codec = short_codec_name(t.codec)
              tracks << AudioTrackOption.new(idx, "Audio #{idx + 1}: #{lang.upcase} [#{codec}]", codec, lang, t.channels, t.sample_rate)
            end
          end
        rescue
        end
      else
        ext = File.extname(path).downcase
        if ext.in?(".nsf", ".nsfe", ".sid", ".vgm", ".vgz", ".spc")
          begin
            rdec = case ext
                   when ".nsf", ".nsfe" then Kino::NSF::Decoder.from_file(path, sample_rate: AUDIO_SAMPLE_RATE)
                   when ".sid"          then Kino::SID::Decoder.from_file(path, sample_rate: AUDIO_SAMPLE_RATE)
                   when ".vgm", ".vgz"  then Kino::VGM::Decoder.from_file(path, sample_rate: AUDIO_SAMPLE_RATE)
                   when ".spc"          then Kino::SPC::Decoder.from_file(path, sample_rate: AUDIO_SAMPLE_RATE)
                   else                      nil
                   end
            if rdec
              @retro_subsongs = true
              count = {rdec.track_count, 1}.max
              codec_label = ext.lstrip('.').upcase
              count.times do |i|
                tracks << AudioTrackOption.new(i, "Subsong #{i + 1} / #{count} [#{codec_label}]", codec_label, "und", 2, AUDIO_SAMPLE_RATE)
              end
            end
          rescue
          end
        end
      end

      tracks
    end

    private def discover_subtitle_tracks(path : String, external_path : String?) : Array(SubtitleTrackOption)
      result = [] of SubtitleTrackOption
      magic = read_magic(path)

      if mkv_magic?(magic)
        File.open(path, "rb") do |io|
          reader = Kino::MKV::Reader.new(io)
          reader.subtitle_tracks.each do |t|
            begin
              File.open(path, "rb") do |sub_io|
                sub_reader = Kino::MKV::Reader.new(sub_io)
                track = Kino::Subtitle.from_mkv(sub_reader, t.track_number)
                lang = t.language.empty? ? "und" : t.language
                name = t.name
                title = (name.nil? || name.empty?) ? lang.upcase : "#{name} (#{lang})"
                result << SubtitleTrackOption.new(
                  result.size,
                  "Sub #{result.size + 1}: #{title} [#{track.format}]",
                  track.format,
                  lang,
                  track,
                )
              end
            rescue
            end
          end
        end
      elsif magic.size >= 8 && String.new(magic[4, 4]) == "ftyp"
        begin
          File.open(path, "rb") do |io|
            reader = Kino::MP4::Reader.new(io)
            reader.subtitle_tracks.each do |t|
              begin
                File.open(path, "rb") do |sub_io|
                  sub_reader = Kino::MP4::Reader.new(sub_io)
                  track = Kino::Subtitle.from_mp4(sub_reader, t.id)
                  lang = t.language.empty? ? "und" : t.language
                  result << SubtitleTrackOption.new(
                    result.size,
                    "Sub #{result.size + 1}: #{lang.upcase} [#{track.format}]",
                    track.format,
                    lang,
                    track,
                  )
                end
              rescue
              end
            end
          end
        rescue
        end
      end

      if ext = external_path
        if File.exists?(ext)
          begin
            track = File.open(ext, "rb") { |io| Kino::Subtitle.decode(io) }
            name = File.basename(ext)
            result << SubtitleTrackOption.new(
              result.size,
              "Sub #{result.size + 1}: #{name} [#{track.format}]",
              track.format,
              "ext",
              track,
            )
          rescue
          end
        end
      end

      result
    end

    private def read_magic(path : String) : Bytes
      buf = Bytes.new(16)
      File.open(path, "rb") do |io|
        n = io.read(buf)
        buf[0, n]
      end
    end

    private def mkv_magic?(bytes : Bytes) : Bool
      bytes.size >= 4 && bytes[0] == 0x1A_u8 && bytes[1] == 0x45_u8 && bytes[2] == 0xDF_u8 && bytes[3] == 0xA3_u8
    end

    private def short_codec_name(codec : String) : String
      case codec
      when "A_OPUS", "Opus"                       then "Opus"
      when "A_VORBIS"                             then "Vorbis"
      when "A_FLAC", "fLaC"                       then "FLAC"
      when "A_MPEG/L3", ".mp3"                    then "MP3"
      when "A_AC3", "ac-3"                        then "AC-3"
      when .starts_with?("A_AAC"), "mp4a"         then "AAC"
      when "alac"                                 then "ALAC"
      when "sowt", "twos", "lpcm", "fl32", "fl64" then "PCM"
      else                                             codec
      end
    end
  end
end
